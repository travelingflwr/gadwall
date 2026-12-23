#include "backend.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QSaveFile>
#include <QStandardPaths>
#include <QSysInfo>
#include <QUrl>
#include <QUrlQuery>
#include <algorithm>
#include <signal.h>

#include "conversation.h"
#include "machine.h"

Backend::Backend(const QString &stateDirectory, const QString &agentpad, const QString &gad, QObject *parent)
    : QObject(parent), m_directory(stateDirectory), m_machinesFile(stateDirectory + "/machines.json"), m_agentpad(agentpad), m_gad(gad) {
    if (m_directory.isEmpty()) {
        const QString state = qEnvironmentVariable("XDG_STATE_HOME", QDir::homePath() + "/.local/state");
        m_directory = state + "/agentpad";
        m_machinesFile = state + "/gadwall/machines.json";
    }
    const auto find = [](QString &program, const QString &name) {
        if (program.isEmpty())
            program = QStandardPaths::findExecutable(name);
        if (program.isEmpty())
            program = QStandardPaths::findExecutable(name, {QDir::homePath() + "/.local/bin"});
    };
    find(m_agentpad, "agentpad");
    find(m_gad, "gad");
    m_network.setProxy(QNetworkProxy::NoProxy);

    m_finding.setSingleShot(true);
    connect(&m_finding, &QTimer::timeout, this, &Backend::look);
    connect(&m_watcher, &QFileSystemWatcher::directoryChanged, this, [this] {
        if (link() == "off")
            m_finding.start(200);
    });
    // The transcript is written a moment after the event about it.
    m_settle.setSingleShot(true);
    m_settle.setInterval(700);
    connect(&m_settle, &QTimer::timeout, this, &Backend::fetchTurns);
    // The bridge doesn't announce a new device, so ask while a code is up.
    m_pairingCheck.setInterval(2000);
    connect(&m_pairingCheck, &QTimer::timeout, this, &Backend::loadDevices);

    connect(&m_starting, &QProcess::stateChanged, this, &Backend::startingChanged);
    connect(&m_starting, &QProcess::finished, this, [this](int code) {
        if (code != 0)
            setProblem(QString::fromUtf8(m_starting.readAllStandardError()).trimmed());
        else
            m_finding.start(200);
    });
    connect(&m_starting, &QProcess::errorOccurred, this, [this] { setProblem(m_starting.errorString()); });

    connect(&m_places, &QProcess::finished, this, [this] {
        QStringList paths;
        for (const auto &row : QJsonDocument::fromJson(m_places.readAllStandardOutput()).array())
            paths << row.toObject()["id"].toString();
        addFolders(paths);
    });
    connect(&m_opening, &QProcess::finished, this, [this](int code) {
        const QString block = QJsonDocument::fromJson(m_opening.readAllStandardOutput()).object()["block_id"].toString();
        if (code != 0 || block.isEmpty())
            setThread({}, QString::fromUtf8(m_opening.readAllStandardError()).trimmed());
        else
            setThread(block, {});
        rebuild();
    });
    connect(&m_opening, &QProcess::errorOccurred, this, [this] { setThread({}, m_opening.errorString()); });

    // A bridge can be gone for a moment, as when an update restarts it, or
    // for good: look() decides, and the watcher takes over from there.
    connect(add({}), &Machine::lost, this, [this] { m_finding.start(1000); });
    loadMachines();
    look();
}

Backend::~Backend() {
    m_starting.disconnect(this);
    m_places.disconnect(this);
    m_opening.disconnect(this);
    if (m_fetch)
        m_fetch->disconnect(this);
    for (Machine *machine : std::as_const(m_machines))
        machine->disconnect(this);
    qDeleteAll(m_machines);
}

Machine *Backend::add(const QString &id) {
    auto *machine = new Machine(&m_network, id);
    m_machines << machine;
    connect(machine, &Machine::changed, this, &Backend::rebuild);
    return machine;
}

// An agent's key is its session, after its machine when that's another one.
Machine *Backend::machineOf(const QString &key) const {
    const QString id = key.contains('/') ? key.section('/', 0, 0) : QString();
    for (Machine *machine : m_machines)
        if (machine->id() == id)
            return machine;
    return nullptr;
}

QString Backend::sessionOf(const QString &key) { return QUrl::toPercentEncoding(key.section('/', -1)); }

QString Backend::link() const {
    static const QStringList names{"off", "connecting", "on"};
    return names[m_machines.first()->link()];
}

bool Backend::ready() const {
    return std::any_of(m_machines.begin(), m_machines.end(), [](Machine *m) { return m->link() == Machine::On; });
}

// look finds this computer's bridge, or waits for one: the watcher sees
// serve.json arrive. Until its directory exists, the nearest one that does
// is watched.
void Backend::look() {
    if (link() != "off")
        return;
    QDir directory(m_directory);
    while (!directory.exists() && directory.path() != directory.rootPath())
        directory.setPath(QFileInfo(directory.path()).path());
    if (!m_watcher.directories().contains(directory.path())) {
        if (!m_watcher.directories().isEmpty())
            m_watcher.removePaths(m_watcher.directories());
        m_watcher.addPath(directory.path());
    }

    QFile info(m_directory + "/serve.json"), token(m_directory + "/local-token");
    if (!info.open(QIODevice::ReadOnly) || !token.open(QIODevice::ReadOnly))
        return;
    const QJsonObject bridge = QJsonDocument::fromJson(info.readAll()).object();
    const int pid = bridge["pid"].toInt(), port = bridge["port"].toInt();
    const QByteArray secret = token.readAll().trimmed();
    // A bridge that was killed leaves its file behind, and its port to anyone.
    if (pid <= 0 || ::kill(pid, 0) != 0 || port <= 0 || port > 65535 || secret.isEmpty())
        return;
    m_ownAddress = bridge["tls_host"].toString();
    m_machines.first()->follow(QUrl(QString("http://127.0.0.1:%1").arg(port)), secret);
}

// rebuild puts every machine's agents in one list.
void Backend::rebuild() {
    QList<QVariantMap> all;
    for (Machine *machine : std::as_const(m_machines))
        if (machine->link() == Machine::On)
            all << conversation::agentRows(machine->snapshot(), machine->id(), m_machines.size() > 1 ? machine->name() : QString(),
                                           machine->canType());
    conversation::sortRows(all);

    QVariantMap counts, now;
    QList<QVariantMap> shown;
    for (const auto &row : std::as_const(all)) {
        const QString state = row["state"].toString();
        counts[state] = counts[state].toInt() + 1;
        const bool selected = row["key"].toString() == m_selected;
        if (selected)
            now = row;
        if (state != "ended" || m_showEnded || selected)
            shown << row;
    }
    m_agents.setRows(shown);
    if (!m_openedBlock.isEmpty()) {
        for (const auto &row : std::as_const(shown)) {
            if (row["block"].toString() != m_openedBlock || !row["device"].toString().isEmpty())
                continue;
            setThread({}, {});
            select(row["key"].toString());
            emit threadStarted();
            return rebuild();
        }
    }
    if (counts != m_counts) {
        m_counts = counts;
        emit countsChanged();
    }

    if (link() != m_wasLink || ready() != m_wasReady) {
        const bool found = link() == "on" && m_wasLink != "on";
        m_wasLink = link();
        m_wasReady = ready();
        emit linkChanged();
        if (found && m_isLooking)
            tellLooking();
        if (!m_wasReady)
            setAnswering({});
    }
    if (const QVariantList list = machines(); list != m_wasMachines) {
        m_wasMachines = list;
        emit machinesChanged();
    }

    if (m_countsOnly)
        return;
    Machine *machine = machineOf(m_selected);
    if (now.isEmpty() && !m_selected.isEmpty() && machine && machine->link() != Machine::On) {
        // Its machine is away: what was said stays readable.
        now = m_current;
        now["reachable"] = false;
        now["why"] = "away";
        now["request"] = QVariantMap();
    } else if (now.isEmpty()) {
        select(shown.isEmpty() ? QString() : shown.first()["key"].toString());
        return;
    }
    if (now != m_current) {
        m_current = now;
        emit currentChanged();
        fetchTurns();
        m_settle.start();
    }
}

void Backend::setShowEnded(bool show) {
    if (m_showEnded == show)
        return;
    m_showEnded = show;
    emit countsChanged();
    rebuild();
}

void Backend::select(const QString &key) {
    if (key == m_selected)
        return;
    m_selected = key;
    m_current.clear();
    for (const auto &row : m_agents.rows())
        if (row["key"].toString() == key)
            m_current = row;
    m_turns.setRows({});
    setProblem({});
    emit currentChanged();
    setLoading(!key.isEmpty());
    fetchTurns();
}

void Backend::step(int by) {
    const auto &rows = m_agents.rows();
    if (rows.isEmpty())
        return;
    int at = 0;
    for (int i = 0; i < rows.size(); ++i)
        if (rows[i]["key"].toString() == m_selected)
            at = i;
    select(rows[qBound(0, at + by, int(rows.size()) - 1)]["key"].toString());
}

void Backend::fetchTurns() {
    if (m_fetch) {
        m_fetch->disconnect(this);
        m_fetch->abort();
        m_fetch->deleteLater();
        m_fetch = nullptr;
    }
    Machine *machine = machineOf(m_selected);
    if (m_selected.isEmpty() || !machine || machine->link() != Machine::On)
        return;
    m_fetch = machine->get("/v1/agents/" + sessionOf(m_selected) + (machine->local() ? "?whole=1" : ""));
    connect(m_fetch, &QNetworkReply::finished, this, [this, reply = m_fetch.data()] {
        reply->deleteLater();
        m_fetch = nullptr;
        setLoading(false);
        const QByteArray body = reply->readAll();
        if (reply->error() != QNetworkReply::NoError) {
            setProblem(Machine::problemOf(reply, body));
            return;
        }
        const QJsonObject answer = QJsonDocument::fromJson(body).object();
        m_turns.setRows(conversation::turnRows(answer["turns"].toArray(), answer["first"].toInt()));
    });
}

void Backend::send(const QString &text) {
    Machine *machine = machineOf(m_selected);
    if (m_sending || m_selected.isEmpty() || text.trimmed().isEmpty() || !machine || machine->link() != Machine::On)
        return;
    m_sending = true;
    emit sendingChanged();
    setProblem({});
    QNetworkReply *reply = machine->send("POST", "/v1/agents/" + sessionOf(m_selected) + "/send", {{"text", text}});
    connect(reply, &QNetworkReply::finished, this, [this, reply, text, key = m_selected] {
        reply->deleteLater();
        m_sending = false;
        emit sendingChanged();
        const QByteArray body = reply->readAll();
        if (reply->error() != QNetworkReply::NoError) {
            setProblem(Machine::problemOf(reply, body));
            return;
        }
        emit sent(key, text);
        m_settle.start();
    });
}

void Backend::stop() {
    Machine *machine = machineOf(m_selected);
    if (m_current["state"].toString() != "working" || !machine || machine->link() != Machine::On)
        return;
    QNetworkReply *reply = machine->send("POST", "/v1/agents/" + sessionOf(m_selected) + "/interrupt");
    connect(reply, &QNetworkReply::finished, this, [this, reply] {
        reply->deleteLater();
        if (reply->error() != QNetworkReply::NoError)
            setProblem(Machine::problemOf(reply, reply->readAll()));
    });
}

void Backend::answer(const QString &id, const QString &decision, bool confirmed, const QVariantMap &answers) {
    Machine *machine = machineOf(m_selected);
    if (id.isEmpty() || id == m_answering || !machine || machine->link() != Machine::On)
        return;
    setAnswering(id);
    setProblem({});
    QJsonObject body{{"decision", decision}, {"confirm", confirmed}};
    if (!answers.isEmpty())
        body["answers"] = QJsonObject::fromVariantMap(answers);
    QNetworkReply *reply = machine->send("POST", "/v1/requests/" + QUrl::toPercentEncoding(id) + "/answer", body);
    connect(reply, &QNetworkReply::finished, this, [this, reply, id] {
        reply->deleteLater();
        if (reply->error() == QNetworkReply::NoError)
            return; // it stays answered until the bridge takes it off the list
        setProblem(Machine::problemOf(reply, reply->readAll()));
        if (m_answering == id)
            setAnswering({});
    });
}

void Backend::setLooking(bool looking) {
    if (m_isLooking == looking)
        return;
    m_isLooking = looking;
    emit lookingChanged();
    tellLooking();
    // You may have been away letting this computer type on another.
    if (looking)
        for (Machine *machine : std::as_const(m_machines))
            machine->askWhoIAm();
}

void Backend::tellLooking() {
    if (link() != "on")
        return;
    // An older bridge doesn't know this; questions then stay in the terminal.
    QNetworkReply *reply = m_machines.first()->send("PUT", "/v1/looking", {{"looking", m_isLooking}});
    connect(reply, &QNetworkReply::finished, reply, &QObject::deleteLater);
}

// startBridge has agentpad run its bridge as a service of this user's, now
// and at each login.
void Backend::startBridge() {
    if (starting())
        return;
    setProblem({});
    if (m_agentpad.isEmpty()) {
        setProblem(tr("agentpad isn't installed"));
        return;
    }
    m_starting.start(m_agentpad, {"serve", "install"});
}

// --- new threads --------------------------------------------------------------

// Where agents have worked lately, then Gadwall's places.
void Backend::loadFolders() {
    if (!threadStarting())
        setThread({}, {});
    m_folders.clear();
    emit foldersChanged();
    const auto places = [this] {
        if (!m_gad.isEmpty() && m_places.state() == QProcess::NotRunning)
            m_places.start(m_gad, {"threads", "places"});
    };
    if (link() != "on")
        return places();
    QNetworkReply *reply = m_machines.first()->get("/v1/folders");
    connect(reply, &QNetworkReply::finished, this, [this, reply, places] {
        reply->deleteLater();
        QStringList paths;
        for (const auto &folder : QJsonDocument::fromJson(reply->readAll()).object()["folders"].toArray())
            paths << folder.toObject()["path"].toString();
        addFolders(paths);
        places();
    });
}

void Backend::addFolders(const QStringList &paths) {
    for (const QString &path : paths) {
        const bool known = std::any_of(m_folders.cbegin(), m_folders.cend(), [&](const QVariant &f) { return f.toMap()["path"] == path; });
        if (path.isEmpty() || known)
            continue;
        const QString home = QDir::homePath();
        const QString shown = path == home || path.startsWith(home + "/") ? "~" + path.mid(home.size()) : path;
        m_folders << QVariantMap{{"path", path}, {"name", QFileInfo(path).fileName()}, {"shown", shown}};
    }
    emit foldersChanged();
}

void Backend::startThread(const QString &folder) {
    if (m_opening.state() != QProcess::NotRunning)
        return;
    QString path = folder;
    if (path == "~" || path.startsWith("~/"))
        path.replace(0, 1, QDir::homePath());
    path = QDir::cleanPath(path);
    if (m_gad.isEmpty())
        return setThread({}, tr("gad isn't installed"));
    if (!QFileInfo(path).isDir())
        return setThread({}, tr("There's no folder %1").arg(path));
    // The topic is the Rex session the tab goes in, made if there's none.
    QString topic = QFileInfo(path).fileName();
    while (topic.startsWith('.') || topic.startsWith('-'))
        topic.remove(0, 1);
    m_threadProblem.clear();
    m_openedBlock.clear();
    m_opening.start(m_gad, {"threads", "new", "--dir", path, "--topic", topic.isEmpty() ? "home" : topic, "--agent", "claude"});
    emit threadChanged();
}

void Backend::setThread(const QString &openedBlock, const QString &problem) {
    m_openedBlock = openedBlock;
    m_threadProblem = problem;
    emit threadChanged();
}

// --- devices that reach this computer ---------------------------------------

void Backend::takeDevices(QNetworkReply *reply) {
    connect(reply, &QNetworkReply::finished, this, [this, reply] {
        reply->deleteLater();
        const QByteArray body = reply->readAll();
        if (reply->error() != QNetworkReply::NoError) {
            setDevicesProblem(Machine::problemOf(reply, body));
            return;
        }
        const QVariantList devices = QJsonDocument::fromJson(body).object()["devices"].toArray().toVariantList();
        // One more than when the code went up: it has been used.
        if (!m_pairing.isEmpty() && devices.size() > m_pairing["before"].toInt())
            stopPairing();
        m_devices = devices;
        emit devicesChanged();
    });
}

void Backend::loadDevices() {
    if (link() == "on")
        takeDevices(m_machines.first()->get("/v1/devices"));
}

void Backend::trust(const QString &device, bool canType) {
    setDevicesProblem({});
    takeDevices(m_machines.first()->send("POST", "/v1/devices/" + QUrl::toPercentEncoding(device) + "/trust", {{"can_type", canType}}));
}

void Backend::unpair(const QString &device) {
    setDevicesProblem({});
    takeDevices(m_machines.first()->send("DELETE", "/v1/devices/" + QUrl::toPercentEncoding(device)));
}

void Backend::startPairing() {
    setDevicesProblem({});
    QNetworkReply *reply = m_machines.first()->send("POST", "/v1/pairing");
    connect(reply, &QNetworkReply::finished, this, [this, reply] {
        reply->deleteLater();
        const QByteArray body = reply->readAll();
        if (reply->error() != QNetworkReply::NoError) {
            setDevicesProblem(Machine::problemOf(reply, body));
            return;
        }
        m_pairing = QJsonDocument::fromJson(body).object().toVariantMap();
        m_pairing["before"] = m_devices.size();
        m_pairingCheck.start();
        emit devicesChanged();
    });
}

void Backend::stopPairing() {
    m_pairingCheck.stop();
    if (m_pairing.isEmpty())
        return;
    m_pairing.clear();
    emit devicesChanged();
}

// --- other computers ----------------------------------------------------------

QVariantList Backend::machines() const {
    QVariantList list;
    for (Machine *machine : m_machines)
        if (!machine->local())
            list << QVariantMap{{"id", machine->id()},
                                {"name", machine->name()},
                                {"on", machine->link() == Machine::On},
                                {"canType", machine->canType()},
                                {"trouble", machine->trouble()}};
    return list;
}

void Backend::loadMachines() {
    QFile file(m_machinesFile);
    if (!file.open(QIODevice::ReadOnly))
        return;
    for (const auto &value : QJsonDocument::fromJson(file.readAll()).array()) {
        const QJsonObject saved = value.toObject();
        const QString id = saved["id"].toString();
        if (id.isEmpty() || id.contains('/'))
            continue;
        Machine *machine = add(id);
        machine->setName(saved["name"].toString());
        machine->follow(QUrl(saved["address"].toString()), saved["token"].toString().toUtf8());
    }
}

// The tokens open other computers' agents, so the file is only this user's.
void Backend::saveMachines() {
    QJsonArray list;
    for (Machine *machine : std::as_const(m_machines))
        if (!machine->local())
            list << QJsonObject{{"id", machine->id()},
                                {"name", machine->name()},
                                {"address", machine->address().toString()},
                                {"token", QString::fromUtf8(machine->token())}};
    QDir().mkpath(QFileInfo(m_machinesFile).path());
    QSaveFile file(m_machinesFile);
    file.setDirectWriteFallback(false);
    if (!file.open(QIODevice::WriteOnly) || !file.setPermissions(QFile::ReadOwner | QFile::WriteOwner)
        || file.write(QJsonDocument(list).toJson()) < 0 || !file.commit())
        setDevicesProblem(file.errorString());
}

void Backend::join(const QString &link) {
    if (m_joining)
        return;
    setDevicesProblem({});
    const QUrl url(link.trimmed());
    const QUrlQuery query(url);
    const auto part = [&](const char *key) { return query.queryItemValue(QLatin1String(key), QUrl::FullyDecoded); };
    QUrl base;
    base.setScheme(part("s") == "1" ? "https" : "http");
    base.setHost(part("h"));
    base.setPort(part("p").toInt());
    if (url.scheme() != "nod" || url.host() != "pair" || base.host().isEmpty() || base.port() <= 0 || part("c").isEmpty()) {
        setDevicesProblem(tr("That isn't a pairing link. It starts with nod://pair"));
        return;
    }
    if (!Machine::privateAddress(base)) {
        setDevicesProblem(tr("That link isn't encrypted and isn't on Tailscale, so it's not safe to use"));
        return;
    }
    if (!m_ownAddress.isEmpty() && base.host().compare(m_ownAddress, Qt::CaseInsensitive) == 0) {
        setDevicesProblem(tr("That link is for this computer. Make one on the computer you want to follow"));
        return;
    }
    m_joining = true;
    emit devicesChanged();
    // Not a Machine yet: the code in the body is all that proves who we are.
    QNetworkRequest request(QUrl(base.toString() + "/v1/pair"));
    request.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    request.setTransferTimeout(20000);
    const QJsonObject body{{"code", part("c")}, {"device_name", "Gadwall on " + QSysInfo::machineHostName().section('.', 0, 0)}};
    QNetworkReply *reply = m_network.post(request, QJsonDocument(body).toJson(QJsonDocument::Compact));
    connect(reply, &QNetworkReply::finished, this, [this, reply, base] {
        reply->deleteLater();
        m_joining = false;
        emit devicesChanged();
        const QByteArray said = reply->readAll();
        const QJsonObject paired = QJsonDocument::fromJson(said).object();
        const QString id = paired["device_id"].toString(), token = paired["token"].toString();
        if (reply->error() != QNetworkReply::NoError || id.isEmpty() || id.contains('/') || token.isEmpty()) {
            setDevicesProblem(Machine::problemOf(reply, said));
            return;
        }
        // Paired again: the new token takes the old one's place.
        for (Machine *old : QList<Machine *>(m_machines))
            if (!old->local() && old->address() == base)
                leave(old->id());
        Machine *machine = add(id);
        machine->setName(paired["host"].toString());
        machine->follow(base, token.toUtf8());
        saveMachines();
        rebuild();
    });
}

void Backend::leave(const QString &id) {
    for (Machine *machine : std::as_const(m_machines)) {
        if (machine->local() || machine->id() != id)
            continue;
        // Tell it to forget this computer; if it's away, it keeps a token
        // that nobody has any more.
        QNetworkReply *reply = machine->send("DELETE", "/v1/devices/self");
        connect(reply, &QNetworkReply::finished, reply, &QObject::deleteLater);
        m_machines.removeOne(machine);
        machine->disconnect(this);
        machine->deleteLater();
        saveMachines();
        rebuild();
        return;
    }
}

// --- what changed ---------------------------------------------------------------

void Backend::setAnswering(const QString &request) {
    if (m_answering == request)
        return;
    m_answering = request;
    emit answeringChanged();
}

void Backend::setProblem(const QString &problem) {
    if (m_problem == problem)
        return;
    m_problem = problem;
    emit problemChanged();
}

void Backend::setDevicesProblem(const QString &problem) {
    if (m_devicesProblem == problem)
        return;
    m_devicesProblem = problem;
    emit devicesChanged();
}

void Backend::setLoading(bool loading) {
    if (m_loading == loading)
        return;
    m_loading = loading;
    emit loadingChanged();
}

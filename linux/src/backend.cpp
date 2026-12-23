#include "backend.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkProxy>
#include <QNetworkReply>
#include <QStandardPaths>
#include <QUrl>
#include <signal.h>

#include "conversation.h"

// A snapshot of every agent is well under this; more means it isn't one.
static constexpr qsizetype maxEvent = 32 * 1024 * 1024;

Backend::Backend(const QString &stateDirectory, const QString &agentpad, QObject *parent)
    : QObject(parent), m_directory(stateDirectory), m_agentpad(agentpad) {
    if (m_directory.isEmpty())
        m_directory = qEnvironmentVariable("XDG_STATE_HOME", QDir::homePath() + "/.local/state") + "/agentpad";
    if (m_agentpad.isEmpty())
        m_agentpad = QStandardPaths::findExecutable("agentpad");
    if (m_agentpad.isEmpty())
        m_agentpad = QStandardPaths::findExecutable("agentpad", {QDir::homePath() + "/.local/bin"});
    m_network.setProxy(QNetworkProxy::NoProxy);

    m_looking.setSingleShot(true);
    connect(&m_looking, &QTimer::timeout, this, &Backend::look);
    connect(&m_watcher, &QFileSystemWatcher::directoryChanged, this, [this] {
        if (m_link == "off")
            m_looking.start(200);
    });
    // The transcript is written a moment after the event about it.
    m_settle.setSingleShot(true);
    m_settle.setInterval(700);
    connect(&m_settle, &QTimer::timeout, this, &Backend::fetchTurns);

    connect(&m_starting, &QProcess::stateChanged, this, &Backend::startingChanged);
    connect(&m_starting, &QProcess::finished, this, [this](int code) {
        if (code != 0)
            setProblem(QString::fromUtf8(m_starting.readAllStandardError()).trimmed());
        else
            m_looking.start(200);
    });
    connect(&m_starting, &QProcess::errorOccurred, this, [this] { setProblem(m_starting.errorString()); });
    look();
}

Backend::~Backend() {
    m_starting.disconnect(this);
    for (QNetworkReply *reply : {m_events.data(), m_fetch.data()}) {
        if (reply) {
            reply->disconnect(this);
            reply->abort();
        }
    }
}

// look finds the bridge, or waits for one: the watcher sees serve.json
// arrive. Until its directory exists, the nearest one that does is watched.
void Backend::look() {
    if (m_events)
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
    if (!info.open(QIODevice::ReadOnly) || !token.open(QIODevice::ReadOnly)) {
        setLink("off");
        return;
    }
    const QJsonObject bridge = QJsonDocument::fromJson(info.readAll()).object();
    const int pid = bridge["pid"].toInt();
    m_port = bridge["port"].toInt();
    m_token = token.readAll().trimmed();
    // A bridge that was killed leaves its file behind, and its port to anyone.
    if (pid <= 0 || ::kill(pid, 0) != 0 || m_port <= 0 || m_port > 65535 || m_token.isEmpty()) {
        setLink("off");
        return;
    }
    connectToBridge();
}

QNetworkRequest Backend::request(const QString &path) const {
    QNetworkRequest request(QUrl(QString("http://127.0.0.1:%1%2").arg(m_port).arg(path)));
    request.setRawHeader("Authorization", "Bearer " + m_token);
    // The token goes to the bridge and nowhere it might point.
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    return request;
}

void Backend::connectToBridge() {
    setLink("connecting");
    m_buffer.clear();
    m_events = m_network.get(request("/v1/events?answers=1"));
    connect(m_events, &QNetworkReply::readyRead, this, &Backend::readEvents);
    connect(m_events, &QNetworkReply::finished, this, [this, reply = m_events.data()] {
        reply->deleteLater();
        m_events = nullptr;
        setLink("off");
        // Gone for a moment (an update restarting it) or for good: look()
        // decides, and the watcher takes over from there.
        m_looking.start(1000);
    });
}

void Backend::readEvents() {
    if (m_events->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt() != 200)
        return;
    m_buffer += m_events->readAll();
    qsizetype end;
    while ((end = m_buffer.indexOf("\n\n")) >= 0) {
        const QByteArray event = m_buffer.left(end);
        m_buffer.remove(0, end + 2);
        if (!event.startsWith("event: state\ndata: "))
            continue;
        const QJsonDocument snapshot = QJsonDocument::fromJson(event.mid(19));
        if (snapshot.isObject()) {
            setLink("on");
            take(snapshot.object());
        }
    }
    if (m_buffer.size() > maxEvent)
        m_events->abort();
}

void Backend::take(const QJsonObject &snapshot) {
    m_agents.setRows(conversation::agentRows(snapshot));
    QVariantMap now;
    for (const auto &row : m_agents.rows())
        if (row["key"].toString() == m_selected)
            now = row;
    if (now.isEmpty()) {
        select(m_agents.rows().isEmpty() ? QString() : m_agents.rows().first()["key"].toString());
        return;
    }
    if (now != m_current) {
        m_current = now;
        emit currentChanged();
        fetchTurns();
        m_settle.start();
    }
}

void Backend::select(const QString &id) {
    if (id == m_selected)
        return;
    m_selected = id;
    m_current.clear();
    for (const auto &row : m_agents.rows())
        if (row["key"].toString() == id)
            m_current = row;
    m_turns.setRows({});
    setProblem({});
    emit currentChanged();
    setLoading(!id.isEmpty());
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
    if (m_selected.isEmpty() || m_link != "on")
        return;
    m_fetch = m_network.get(request("/v1/agents/" + QUrl::toPercentEncoding(m_selected) + "?whole=1"));
    connect(m_fetch, &QNetworkReply::finished, this, [this, reply = m_fetch.data()] {
        reply->deleteLater();
        m_fetch = nullptr;
        setLoading(false);
        const QByteArray body = reply->readAll();
        if (reply->error() != QNetworkReply::NoError) {
            setProblem(problemOf(reply, body));
            return;
        }
        const QJsonObject answer = QJsonDocument::fromJson(body).object();
        m_turns.setRows(conversation::turnRows(answer["turns"].toArray(), answer["first"].toInt()));
    });
}

QNetworkReply *Backend::post(const QString &path, const QJsonObject &body) {
    QNetworkRequest to = request(path);
    to.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
    to.setTransferTimeout(30000);
    return m_network.post(to, QJsonDocument(body).toJson(QJsonDocument::Compact));
}

void Backend::send(const QString &text) {
    if (m_sending || m_selected.isEmpty() || text.trimmed().isEmpty() || m_link != "on")
        return;
    m_sending = true;
    emit sendingChanged();
    setProblem({});
    QNetworkReply *reply = post("/v1/agents/" + QUrl::toPercentEncoding(m_selected) + "/send", {{"text", text}});
    connect(reply, &QNetworkReply::finished, this, [this, reply, text, id = m_selected] {
        reply->deleteLater();
        m_sending = false;
        emit sendingChanged();
        const QByteArray body = reply->readAll();
        if (reply->error() != QNetworkReply::NoError) {
            setProblem(problemOf(reply, body));
            return;
        }
        emit sent(id, text);
        m_settle.start();
    });
}

void Backend::stop() {
    if (m_current["state"].toString() != "working" || m_link != "on")
        return;
    QNetworkReply *reply = post("/v1/agents/" + QUrl::toPercentEncoding(m_selected) + "/interrupt", {});
    connect(reply, &QNetworkReply::finished, this, [this, reply] {
        reply->deleteLater();
        if (reply->error() != QNetworkReply::NoError)
            setProblem(problemOf(reply, reply->readAll()));
    });
}

void Backend::answer(const QString &id, const QString &decision, bool confirmed, const QVariantMap &answers) {
    if (id.isEmpty() || id == m_answering || m_link != "on")
        return;
    setAnswering(id);
    setProblem({});
    QJsonObject body{{"decision", decision}, {"confirm", confirmed}};
    if (!answers.isEmpty())
        body["answers"] = QJsonObject::fromVariantMap(answers);
    QNetworkReply *reply = post("/v1/requests/" + QUrl::toPercentEncoding(id) + "/answer", body);
    connect(reply, &QNetworkReply::finished, this, [this, reply, id] {
        reply->deleteLater();
        if (reply->error() == QNetworkReply::NoError)
            return; // it stays answered until the bridge takes it off the list
        setProblem(problemOf(reply, reply->readAll()));
        if (m_answering == id)
            setAnswering({});
    });
}

void Backend::setAnswering(const QString &request) {
    if (m_answering == request)
        return;
    m_answering = request;
    emit answeringChanged();
}

void Backend::setLooking(bool looking) {
    if (m_looking_at == looking)
        return;
    m_looking_at = looking;
    emit lookingChanged();
    tellLooking();
}

void Backend::tellLooking() {
    if (m_link != "on")
        return;
    QNetworkRequest to = request("/v1/looking");
    to.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
    to.setTransferTimeout(5000);
    // An older bridge doesn't know this; questions then stay in the terminal.
    QNetworkReply *reply = m_network.put(to, m_looking_at ? R"({"looking":true})" : R"({"looking":false})");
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

QString Backend::problemOf(QNetworkReply *reply, const QByteArray &body) {
    const QString said = QJsonDocument::fromJson(body).object()["error"].toString();
    return said.isEmpty() ? reply->errorString() : said;
}

void Backend::setLink(const QString &link) {
    if (m_link == link)
        return;
    const bool on = link == "on";
    m_link = link;
    emit linkChanged();
    if (on) {
        fetchTurns();
        tellLooking();
    } else {
        setAnswering({});
    }
}

void Backend::setProblem(const QString &problem) {
    if (m_problem == problem)
        return;
    m_problem = problem;
    emit problemChanged();
}

void Backend::setLoading(bool loading) {
    if (m_loading == loading)
        return;
    m_loading = loading;
    emit loadingChanged();
}

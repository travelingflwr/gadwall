#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocalServer>
#include <QLocalSocket>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickItem>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QRegularExpression>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QTextBlock>
#include <QTextDocument>
#include <QtTest>

#include "backend.h"
#include "conversation.h"
#include "dresser.h"
#include "offline.h"
#include "theme.h"
#include "translator.h"

namespace {

bool write(const QString &path, const QByteArray &contents) {
    QFile file(path);
    return file.open(QIODevice::WriteOnly) && file.write(contents) == contents.size();
}

int lines(const QString &path) {
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll().count('\n') : 0;
}

// The window's item with this objectName. What a Repeater, ListView or Loader
// makes isn't a QObject child of the window, so findChild never finds it; walk
// the items instead. Popups aren't items: find those with findChild.
QQuickItem *item(QQuickItem *from, const QString &name) {
    for (auto *child : from->childItems()) {
        if (child->objectName() == name)
            return child;
        if (auto *found = item(child, name))
            return found;
    }
    return nullptr;
}

// A hyprctl that answers with response.json beside it and counts its calls.
QString fakeHyprctl(const QString &directory) {
    const QString command = directory + "/hyprctl";
    write(command, "#!/bin/bash\necho >> '" + directory.toUtf8() + "/calls'\ncat '" + directory.toUtf8()
                       + "/response.json'\n");
    QFile::setPermissions(command, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
    return command;
}

QJsonObject readCatalog(const QString &path) {
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? QJsonDocument::fromJson(file.readAll()).object() : QJsonObject();
}

// The placeholders in a text, sorted: %1 to %99, and the count (%n, %Ln).
QStringList placeholders(const QString &text) {
    static const QRegularExpression placeholder("%L?(?:[1-9][0-9]?|n)");
    QStringList found;
    for (auto it = placeholder.globalMatch(text); it.hasNext();)
        found << it.next().captured();
    found.sort();
    return found;
}

// Every text the sources hand to qsTr() or tr(), and whether a call passes it
// a count. It walks the code a token at a time, so a string never hides a
// comment or the other way round, C++'s adjacent literals join, and QML's
// single quotes count. A text that isn't a literal can't be in a catalog.
QMap<QString, bool> translatables(const QString &folder, QStringList *problems) {
    QMap<QString, bool> found;
    for (const QFileInfo &info : QDir(folder).entryInfoList({"*.qml", "*.js", "*.cpp", "*.h"}, QDir::Files)) {
        QFile file(info.filePath());
        if (!file.open(QIODevice::ReadOnly))
            continue;
        const QString code = QString::fromUtf8(file.readAll());
        qsizetype i = 0;
        auto literal = [&](QString *text) {
            const QChar quote = code[i++];
            for (; i < code.size() && code[i] != quote; ++i) {
                if (code[i] == '\\' && i + 1 < code.size()) {
                    const QChar escaped = code[++i];
                    const int digits = escaped == 'u' ? 4 : escaped == 'x' ? 2 : 0;
                    bool hex = false;
                    const ushort unit = code.mid(i + 1, digits).toUShort(&hex, 16);
                    if (digits && hex) {
                        *text += QChar(unit);
                        i += digits;
                    } else {
                        *text += escaped == 'n' ? QChar('\n') : escaped == 't' ? QChar('\t') : escaped;
                    }
                } else {
                    *text += code[i];
                }
            }
            ++i;
        };
        auto skipSpace = [&] {
            while (i < code.size() && code[i].isSpace())
                ++i;
        };
        while (i < code.size()) {
            const QChar c = code[i];
            if (code.mid(i, 2) == "//") {
                i = code.indexOf('\n', i);
                if (i < 0)
                    break;
            } else if (code.mid(i, 2) == "/*") {
                i = code.indexOf("*/", i + 2);
                if (i < 0)
                    break;
                i += 2;
            } else if (c == '"' || c == '\'') {
                QString skipped;
                literal(&skipped);
            } else if (c.isLetter() || c == '_') {
                const qsizetype start = i;
                while (i < code.size() && (code[i].isLetterOrNumber() || code[i] == '_'))
                    ++i;
                const QString word = code.mid(start, i - start);
                skipSpace();
                if ((word != "qsTr" && word != "tr") || i >= code.size() || code[i] != '(')
                    continue;
                ++i;
                skipSpace();
                if (i >= code.size() || (code[i] != '"' && code[i] != '\'')) {
                    *problems << info.fileName() + ": not a literal: " + code.mid(start, 40);
                    continue;
                }
                QString text;
                do {
                    literal(&text);
                    skipSpace();
                } while (i < code.size() && code[i] == '"');
                // The arguments after the text, to the call's closing parenthesis.
                int depth = 0, commas = 0;
                while (i < code.size()) {
                    const QChar d = code[i];
                    if (d == '"' || d == '\'') {
                        QString skipped;
                        literal(&skipped);
                        continue;
                    }
                    if (d == '(' || d == '[' || d == '{')
                        ++depth;
                    else if ((d == ')' || d == ']' || d == '}') && depth-- == 0)
                        break;
                    else if (d == ',' && depth == 0)
                        ++commas;
                    ++i;
                }
                found[text] = found.value(text) || commas >= 2;
            } else {
                ++i;
            }
        }
    }
    return found;
}

// A bridge that serves what a test gives it, and keeps what it's sent.
class FakeBridge {
public:
    QTemporaryDir dir;
    QTcpServer server;
    QByteArray snapshot, turns = R"({"turns":[],"first":0})";
    QByteArray answer = R"({"ok":true})";
    int code = 200;
    QStringList requests; // "METHOD path body"
    QMap<QString, QByteArray> says; // by "METHOD path", for anything else
    QByteArray token = "secret";
    QPointer<QTcpSocket> stream;

    FakeBridge() {
        server.listen(QHostAddress::LocalHost);
        QObject::connect(&server, &QTcpServer::newConnection, &server, [this] {
            while (QTcpSocket *socket = server.nextPendingConnection()) {
                auto *buffer = new QByteArray;
                QObject::connect(socket, &QObject::destroyed, [buffer] { delete buffer; });
                QObject::connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
                QObject::connect(socket, &QTcpSocket::readyRead, socket, [this, socket, buffer] {
                    *buffer += socket->readAll();
                    serve(socket, *buffer);
                });
            }
        });
    }
    void announce() {
        write(dir.filePath("local-token"), token);
        write(dir.filePath("serve.json"), QString(R"({"pid":%1,"port":%2})").arg(QCoreApplication::applicationPid())
                                              .arg(server.serverPort()).toUtf8());
    }
    void push(const QByteArray &state) {
        snapshot = state;
        if (stream)
            stream->write("event: state\ndata: " + state + "\n\n");
    }

private:
    void serve(QTcpSocket *socket, QByteArray &buffer) {
        const qsizetype end = buffer.indexOf("\r\n\r\n");
        if (end < 0)
            return;
        const QByteArray head = buffer.left(end);
        qsizetype length = 0;
        for (const QByteArray &line : head.split('\n'))
            if (line.toLower().startsWith("content-length:"))
                length = line.mid(15).trimmed().toLongLong();
        if (buffer.size() < end + 4 + length)
            return;
        const QByteArray body = buffer.mid(end + 4, length);
        buffer.clear();
        const QList<QByteArray> first = head.left(head.indexOf('\r')).split(' ');
        requests << QString::fromUtf8(first[0] + " " + first[1] + " " + body).trimmed();
        if (const QString what = QString::fromUtf8(first[0] + " " + first[1]); what == "POST /v1/pair") {
            reply(socket, says.contains(what) ? 200 : 401, says.value(what, R"({"error":"That code has expired"})"));
        } else if (says.contains(what) && head.contains("Bearer " + token)) {
            reply(socket, 200, says[what]);
        } else if (!head.contains("Bearer " + token)) {
            reply(socket, 401, R"({"error":"not paired"})");
        } else if (first[1].startsWith("/v1/events")) {
            stream = socket;
            socket->write("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n");
            push(snapshot);
        } else if (first[0] == "GET") {
            reply(socket, 200, turns);
        } else {
            reply(socket, code, answer);
        }
    }
    static void reply(QTcpSocket *socket, int code, const QByteArray &body) {
        socket->write("HTTP/1.1 " + QByteArray::number(code) + " X\r\nContent-Length: " + QByteArray::number(body.size())
                      + "\r\n\r\n" + body);
    }
};

const QByteArray twoAgents = R"({"agents":[
    {"session_id":"a","project":"alpha","state":"idle","prompt":"First thing","rex_block":"b1","updated":"2026-01-01T10:00:00Z"},
    {"session_id":"b","project":"beta","state":"working","activity":"Running tests","prompt":"Second thing","rex_block":"b2","updated":"2026-01-01T11:00:00Z"}
],"requests":[]})";

QStringList keysOf(const QList<QVariantMap> &rows) {
    QStringList keys;
    for (const auto &row : rows)
        keys << row["key"].toString();
    return keys;
}

} // namespace

class GadwallTests : public QObject {
    Q_OBJECT

private slots:
    void initTestCase() { QQuickStyle::setStyle("Material"); }

    void whoNeedsYouComesFirst() {
        const auto snapshot = QJsonDocument::fromJson(R"({"agents":[
            {"session_id":"empty","state":"ended","project":"p"},
            {"session_id":"ended","state":"ended","project":"p","title":"Old","prompt":"x","updated":"2026-01-01T12:00:00Z"},
            {"session_id":"working","state":"working","project":"p","updated":"2026-01-01T12:00:00Z"},
            {"session_id":"old","state":"idle","project":"p","updated":"2026-01-01T09:00:00Z"},
            {"session_id":"new","state":"idle","project":"p","updated":"2026-01-01T10:00:00Z"},
            {"session_id":"broke","state":"idle","project":"p","card":{"points":[{"kind":"error"}]}},
            {"session_id":"asks","state":"working","needs_you":true,"project":"p","rex_block":"b"}
        ],"requests":[{"session_id":"asks","label":"Wants to run","text":"make  test"}]})").object();
        const auto rows = conversation::agentRows(snapshot);
        QCOMPARE(keysOf(rows), QStringList({"asks", "broke", "new", "old", "working", "ended"}));
        QCOMPARE(rows[0]["words"].toString(), QString("Wants to run: make test"));
        QCOMPARE(rows[0]["title"].toString(), QString());
        QCOMPARE(rows[5]["title"].toString(), QString("Old"));
        QCOMPARE(rows[5]["words"].toString(), QString("x"));
        QVERIFY(rows[0]["reachable"].toBool());
        QVERIFY(!rows[1]["reachable"].toBool());
    }

    void stepsFoldIntoOneRow() {
        const auto turns = QJsonDocument::fromJson(R"([
            {"kind":"you","text":"Hi <b>"}, {"kind":"tool","text":"Read a"}, {"kind":"tool","text":"Run b","error":true},
            {"kind":"claude","text":"Done <i>"}, {"kind":"tool","text":"Read c"}])").array();
        const auto rows = conversation::turnRows(turns, 7);
        QCOMPARE(keysOf(rows), QStringList({"11", "10", "8", "7"}));
        QCOMPARE(rows[2]["count"].toInt(), 2);
        QCOMPARE(rows[2]["failed"].toInt(), 1);
        QCOMPARE(rows[2]["text"].toString(), QString("Run b"));
        QCOMPARE(rows[1]["text"].toString(), QString("Done &lt;i>"));
        QCOMPARE(rows[3]["text"].toString(), QString("Hi <b>"));
    }

    void hiddenCharactersAreSpelledOut() {
        QCOMPARE(conversation::visible(QString::fromUtf8("rm \u202efdp.txt\n\tok\x1b")), QString::fromUtf8("rm ⟨U+202E⟩fdp.txt\n\tok⟨U+001B⟩"));
        const auto card = conversation::requestCard(QJsonDocument::fromJson(R"({"id":"r","kind":"question","questions":[
            {"question":"A?","options":[{"label":"x"},{"label":"y"}]},{"question":"B?","multi":true,"options":[{"label":"z"}]}]})").object());
        QVERIFY(card["question"].toBool());
        const auto second = card["questions"].toList()[1].toMap();
        QCOMPARE(second["options"].toList()[0].toMap()["number"].toInt(), 3);
    }

    void endedSessionsAreFoldedAway() {
        FakeBridge bridge;
        bridge.snapshot = R"({"agents":[{"session_id":"a","state":"idle","prompt":"A","rex_block":"b"},{"session_id":"z","state":"ended","prompt":"Z"}]})";
        bridge.announce();
        Backend backend(bridge.dir.path(), "/nonexistent");
        QTRY_COMPARE(backend.link(), QString("on"));
        QCOMPARE(keysOf(backend.agents()->rows()), QStringList("a"));
        QCOMPARE(backend.counts()["ended"].toInt(), 1);
        backend.setShowEnded(true);
        QCOMPARE(keysOf(backend.agents()->rows()), QStringList({"a", "z"}));
        backend.setShowEnded(false);
        // The one you're reading stays when it ends.
        bridge.push(R"({"agents":[{"session_id":"a","state":"ended","prompt":"A"},{"session_id":"z","state":"ended","prompt":"Z"}]})");
        QTRY_COMPARE(backend.counts()["ended"].toInt(), 2);
        QCOMPARE(keysOf(backend.agents()->rows()), QStringList("a"));
        QCOMPARE(backend.current()["why"].toString(), QString("ended"));
    }

    void anotherComputersAgentsJoinTheList() {
        FakeBridge here, there;
        here.snapshot = R"({"host":"here","agents":[{"session_id":"a","state":"idle","prompt":"A","rex_block":"b"}]})";
        there.token = "theirs";
        there.snapshot = R"({"host":"nova","agents":[{"session_id":"a","state":"waiting","prompt":"B","rex_block":"b"}],
            "requests":[{"id":"q","session_id":"a","kind":"command","title":"Run"}]})";
        here.announce();
        const QString link = QString("nod://pair?h=127.0.0.1&p=%1&c=code%2B1&n=nova").arg(there.server.serverPort());
        QString key;
        {
            Backend backend(here.dir.path(), "/nonexistent");
            QTRY_COMPARE(backend.link(), QString("on"));
            backend.join("https://example.com");
            QVERIFY(backend.devicesProblem().contains("nod://pair"));
            backend.join("nod://pair?h=203.0.113.9&p=7391&c=x"); // a token in the clear
            QVERIFY(!backend.devicesProblem().isEmpty());
            QVERIFY(!backend.joining());
            backend.join(link);
            QTRY_COMPARE(backend.devicesProblem(), QString("That code has expired"));
            there.says["POST /v1/pair"] = R"({"device_id":"d1","token":"theirs","host":"nova"})";
            there.says["GET /v1/me"] = R"({"can_type":false})";
            backend.join(link);
            QTRY_COMPARE(backend.agents()->rows().size(), 2);
            QVERIFY(there.requests.filter("POST /v1/pair").last().contains(R"("code":"code+1")"));

            const QVariantMap theirs = backend.agents()->rows()[0]; // it wants you, so it's first
            key = theirs["key"].toString();
            QCOMPARE(key, QString("d1/a"));
            QCOMPARE(theirs["machine"].toString(), QString("nova"));
            QCOMPARE(theirs["why"].toString(), QString("trust"));
            backend.select(key);
            QTRY_VERIFY(there.requests.contains("GET /v1/agents/a"));
            backend.answer("q", "allow", false);
            QTRY_VERIFY(!there.requests.filter("POST /v1/requests/q/answer").isEmpty());
            QVERIFY(here.requests.filter("POST").isEmpty());

            // Allowed on the other computer while you were away from here.
            there.says["GET /v1/me"] = R"({"can_type":true})";
            backend.setLooking(true);
            QTRY_VERIFY(backend.current()["reachable"].toBool());
            backend.send("hi");
            QTRY_VERIFY(there.requests.contains(R"(POST /v1/agents/a/send {"text":"hi"})"));

            const QFileInfo saved(here.dir.filePath("machines.json"));
            QCOMPARE(saved.permissions() & (QFile::ReadGroup | QFile::WriteGroup | QFile::ReadOther | QFile::WriteOther), QFile::Permissions());
        }
        // Remembered, and still readable while it's away.
        Backend backend(here.dir.path(), "/nonexistent");
        QTRY_COMPARE(backend.agents()->rows().size(), 2);
        backend.select(key);
        there.stream->disconnectFromHost();
        QTRY_COMPARE(backend.current()["why"].toString(), QString("away"));
        QCOMPARE(backend.selected(), key);
        QTRY_COMPARE_WITH_TIMEOUT(backend.agents()->rows().size(), 2, 6000); // and it comes back
        backend.leave("d1");
        QTRY_VERIFY(!there.requests.filter("DELETE /v1/devices/self").isEmpty());
        QCOMPARE(keysOf(backend.agents()->rows()), QStringList("a"));
        QVERIFY(backend.machines().isEmpty());
        QFile file(here.dir.filePath("machines.json"));
        QVERIFY(file.open(QIODevice::ReadOnly));
        QVERIFY(!file.readAll().contains("theirs"));
    }

    void devicesArePairedAndUnpaired() {
        FakeBridge bridge;
        bridge.snapshot = twoAgents;
        bridge.announce();
        Backend backend(bridge.dir.path(), "/nonexistent");
        QTRY_COMPARE(backend.link(), QString("on"));
        bridge.says["GET /v1/devices"] = R"({"devices":[]})";
        bridge.says["POST /v1/pairing"] = R"({"link":"nod://pair?c=1","qr":["10","01"]})";
        backend.loadDevices();
        backend.startPairing();
        QTRY_COMPARE(backend.pairing()["link"].toString(), QString("nod://pair?c=1"));
        // The code goes once it has been used.
        bridge.says["GET /v1/devices"] = R"({"devices":[{"id":"p","name":"iPhone","can_type":false}]})";
        QTRY_COMPARE(backend.devices().size(), 1);
        QVERIFY(backend.pairing().isEmpty());
        bridge.says["POST /v1/devices/p/trust"] = R"({"devices":[{"id":"p","name":"iPhone","can_type":true}]})";
        backend.trust("p", true);
        QTRY_VERIFY(backend.devices()[0].toMap()["can_type"].toBool());
        QVERIFY(bridge.requests.contains(R"(POST /v1/devices/p/trust {"can_type":true})"));
        bridge.says["DELETE /v1/devices/p"] = R"({"devices":[]})";
        backend.unpair("p");
        QTRY_VERIFY(backend.devices().isEmpty());
    }

    void theBarOnlyCounts() {
        FakeBridge bridge;
        bridge.snapshot = R"({"agents":[{"session_id":"a","state":"waiting","rex_block":"b"},{"session_id":"x","state":""}]})";
        bridge.announce();
        Backend backend(bridge.dir.path(), "/nonexistent");
        backend.watchCounts();
        QTRY_VERIFY(backend.ready());
        QCOMPARE(backend.counts(), (QVariantMap{{"blocked", 1}})); // x said nothing and isn't in Rex
        QTest::qWait(100);
        QCOMPARE(bridge.requests.filter("/v1/agents").size(), 0);
        QCOMPARE(bridge.requests.filter("/v1/looking").size(), 0); // that's the window's to say
    }

    void aNewThreadOpensInRexAndIsSelected() {
        FakeBridge bridge;
        bridge.snapshot = twoAgents;
        bridge.says["GET /v1/folders"] = "{\"folders\":[{\"path\":\"/tmp\"}]}";
        bridge.announce();
        const QString gad = bridge.dir.filePath("gad"), log = bridge.dir.filePath("gad.log");
        QFile script(gad);
        QVERIFY(script.open(QIODevice::WriteOnly));
        script.write("#!/bin/sh\nif [ \"$2\" = places ]; then echo '[{\"id\":\"/tmp\"},{\"id\":\"/usr\"}]'; exit; fi\n"
                     "echo \"$@\" >>" + log.toUtf8() + "\n[ \"$4\" = /usr ] && { echo 'Rex is away' >&2; exit 1; }\n"
                     "echo '{\"block_id\":\"block:new\"}'\n");
        script.close();
        script.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        Backend backend(bridge.dir.path(), "/nonexistent", gad);
        QTRY_COMPARE(backend.link(), QString("on"));
        backend.loadFolders();
        QTRY_COMPARE(backend.folders().size(), 2); // each folder once
        QCOMPARE(backend.folders()[0].toMap()["path"].toString(), QString("/tmp"));

        backend.startThread("/no/such/folder");
        QVERIFY(backend.threadProblem().contains("/no/such/folder"));
        backend.startThread("/usr");
        QTRY_COMPARE(backend.threadProblem(), QString("Rex is away"));

        QSignalSpy started(&backend, &Backend::threadStarted);
        backend.startThread("/tmp");
        QTRY_VERIFY(QFile::exists(log));
        QTRY_VERIFY(backend.threadStarting());
        QCOMPARE(started.size(), 0);
        bridge.push(R"({"agents":[{"session_id":"a","state":"idle","prompt":"A"},{"session_id":"n","state":"","rex_block":"block:new"}]})");
        QTRY_COMPARE(started.size(), 1);
        QCOMPARE(backend.selected(), QString("n"));
        QCOMPARE(backend.current()["state"].toString(), QString("idle")); // open, so not folded away
        QVERIFY(backend.current()["reachable"].toBool());
        QVERIFY(!backend.threadStarting());
        QFile said(log);
        QVERIFY(said.open(QIODevice::ReadOnly));
        QVERIFY(said.readAll().contains("threads new --dir /tmp --topic tmp --agent claude"));
    }

    void theBridgeHearsWhereYouLook() {
        FakeBridge bridge;
        bridge.snapshot = twoAgents;
        bridge.announce();
        Backend backend(bridge.dir.path(), "/nonexistent");
        backend.setLooking(true);
        QTRY_VERIFY(bridge.requests.contains(R"(PUT /v1/looking {"looking":true})"));
        backend.setLooking(false);
        QTRY_VERIFY(bridge.requests.contains(R"(PUT /v1/looking {"looking":false})"));
    }

    void markdownNeverBecomesHtmlOrAnImage() {
        using conversation::markdown;
        QCOMPARE(markdown("a <img src=x> b"), QString("a &lt;img src=x> b"));
        QCOMPARE(markdown("see ![alt](http://x/y.png)"), QString("see [alt](http://x/y.png)"));
        QCOMPARE(markdown("`a<b` and <c>"), QString("`a<b` and &lt;c>"));
        QCOMPARE(markdown("```\n#include <x>\n```\n<y>"), QString("```\n#include <x>\n```\n&lt;y>"));
        QCOMPARE(markdown("open ` <z>"), QString("open ` &lt;z>"));
    }

    void codeWrapsAndLinksTakeTheTheme() {
        QTextDocument document;
        document.setMarkdown("Some [link](https://example.com).\n\n```go\none\ntwo\n```\n\nAfter");
        const QString before = document.toPlainText();
        Dresser::dress(&document, QColor("#112233"), QColor("#445566"));
        QCOMPARE(document.toPlainText(), before);
        int links = 0, code = 0;
        for (QTextBlock block = document.begin(); block.isValid(); block = block.next()) {
            QVERIFY(!block.blockFormat().nonBreakableLines());
            for (auto it = block.begin(); !it.atEnd(); ++it) {
                links += it.fragment().charFormat().foreground().color() == QColor("#112233");
                code += it.fragment().charFormat().foreground().color() == QColor("#445566");
            }
        }
        QCOMPARE(links, 1);
        QCOMPARE(code, 2);
    }

    void rowsChangeInPlace() {
        RowsModel model;
        const auto row = [](const char *key, int n) { return QVariantMap{{"key", key}, {"n", n}}; };
        model.setRows({row("a", 1), row("b", 1), row("c", 1)});
        QSignalSpy resets(&model, &QAbstractItemModel::modelReset), moved(&model, &QAbstractItemModel::rowsMoved),
            removed(&model, &QAbstractItemModel::rowsRemoved), changed(&model, &QAbstractItemModel::dataChanged);
        const QList<QVariantMap> next{row("c", 2), row("a", 1), row("d", 1)};
        model.setRows(next);
        QCOMPARE(model.rows(), next);
        QCOMPARE(resets.size(), 0);
        QCOMPARE(moved.size(), 1);
        QCOMPARE(removed.size(), 1);
        QCOMPARE(changed.size(), 1);
    }

    void bridgeIsFoundWhenItStartsAndAgain() {
        FakeBridge bridge;
        bridge.snapshot = twoAgents;
        Backend backend(bridge.dir.path(), "/nonexistent");
        QCOMPARE(backend.link(), QString("off"));
        bridge.announce();
        QTRY_COMPARE(backend.link(), QString("on"));
        QCOMPARE(backend.selected(), QString("a"));
        QTRY_VERIFY(bridge.requests.contains("GET /v1/agents/a?whole=1"));

        bridge.stream->disconnectFromHost();
        QTRY_VERIFY(backend.link() != "on");
        QTRY_COMPARE(backend.link(), QString("on"));
    }

    void aDeadBridgesFileIsIgnored() {
        FakeBridge bridge;
        write(bridge.dir.filePath("local-token"), "secret");
        write(bridge.dir.filePath("serve.json"), QString(R"({"pid":99999999,"port":%1})").arg(bridge.server.serverPort()).toUtf8());
        Backend backend(bridge.dir.path(), "/nonexistent");
        QTest::qWait(300);
        QCOMPARE(backend.link(), QString("off"));
        QVERIFY(bridge.requests.isEmpty());
    }

    void messagesGoToTheSelectedAgent() {
        FakeBridge bridge;
        bridge.snapshot = twoAgents;
        bridge.announce();
        Backend backend(bridge.dir.path(), "/nonexistent");
        QTRY_COMPARE(backend.link(), QString("on"));
        backend.select("b");
        QSignalSpy sent(&backend, &Backend::sent);
        backend.send("  ");
        QVERIFY(!backend.sending());
        backend.send("Hello");
        backend.send("Hello"); // a second Enter doesn't send it twice
        QTRY_COMPARE(sent.size(), 1);
        QCOMPARE(bridge.requests.filter("POST"), QStringList(R"(POST /v1/agents/b/send {"text":"Hello"})"));

        bridge.code = 409;
        bridge.answer = R"({"error":"It's asking you something first"})";
        backend.send("Again");
        QTRY_COMPARE(backend.problem(), QString("It's asking you something first"));
        QCOMPARE(sent.size(), 1);

        bridge.code = 200;
        backend.stop();
        QTRY_VERIFY(bridge.requests.last().startsWith("POST /v1/agents/b/interrupt"));
    }

    void startingTheBridgeSaysWhatWentWrong() {
        QTemporaryDir dir;
        const QString command = dir.filePath("agentpad");
        QVERIFY(write(command, "#!/bin/bash\necho \"$@\" > \"$(dirname \"$0\")/args\"\necho 'no systemd here' >&2\nexit 1\n"));
        QFile::setPermissions(command, QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        Backend backend(dir.path(), command);
        backend.startBridge();
        QTRY_COMPARE(backend.problem(), QString("no systemd here"));
        QFile args(dir.filePath("args"));
        QVERIFY(args.open(QIODevice::ReadOnly));
        QCOMPARE(args.readAll(), QByteArray("serve install\n"));
    }

    void themeFallsBack() {
        QTemporaryDir dir;
        Theme theme(dir.path());
        QCOMPARE(theme.accent(), QColor("#FFD60A"));
        QCOMPARE(theme.accentForeground(), QColor("black"));
        QVERIFY(!theme.light());
        QCOMPARE(theme.radius(), 0);
    }

    void themeReadsThePalette() {
        QTemporaryDir dir;
        QVERIFY(QDir(dir.path()).mkpath("theme"));
        QVERIFY(write(dir.path() + "/theme/colors.toml", "mode = \"light\"\n"
                                                         "theme_type = \"dark\"\n"
                                                         "accent = \"#112233\"\n"
                                                         "bg = #fafafa # paper\n"
                                                         "foreground = '#202020'\n"
                                                         "color1 = \"#aa0000\"\n"));

        Theme theme(dir.path());
        QCOMPARE(theme.accent(), QColor("#112233"));
        QCOMPARE(theme.accentForeground(), QColor("white"));
        QCOMPARE(theme.background(), QColor("#fafafa"));
        QCOMPARE(theme.foreground(), QColor("#202020"));
        QCOMPARE(theme.colors().value("red").value<QColor>(), QColor("#aa0000"));
        QVERIFY(theme.light());
    }

    void themeAsksHyprlandAgainOnlyWhenItReloads() {
        // The fake Hyprland lives outside the theme directory, whose changes
        // the Theme also follows.
        QTemporaryDir dir, hypr;
        const QString command = fakeHyprctl(hypr.path());
        QVERIFY(write(hypr.filePath("response.json"), "{\"int\":4}"));
        QLocalServer events;
        QVERIFY(events.listen(hypr.filePath("events.sock")));

        // Once on start, and once more when the event socket connects.
        Theme theme(dir.path(), nullptr, command, events.fullServerName());
        QTRY_VERIFY(events.hasPendingConnections());
        QLocalSocket *hyprland = events.nextPendingConnection();
        QTRY_COMPARE(lines(hypr.filePath("calls")), 2);
        QTRY_COMPARE(theme.radius(), 4);

        QVERIFY(write(hypr.filePath("response.json"), "{\"int\":10}"));
        QTest::qWait(300);
        QCOMPARE(lines(hypr.filePath("calls")), 2);
        // Events arrive in pieces; only a whole configreloaded line counts.
        hyprland->write("activewindow>>kitty,~\nconfigrel");
        hyprland->flush();
        QTest::qWait(100);
        QCOMPARE(lines(hypr.filePath("calls")), 2);
        hyprland->write("oaded>>\n");
        QTRY_COMPARE(theme.radius(), 10);
        QCOMPARE(lines(hypr.filePath("calls")), 3);
    }

    void themeReachesHyprlandOnceItListens() {
        QTemporaryDir dir, hypr;
        const QString command = fakeHyprctl(hypr.path());
        QVERIFY(write(hypr.filePath("response.json"), "{\"int\":4}"));
        Theme theme(dir.path(), nullptr, command, hypr.filePath("events.sock"));
        QTRY_COMPARE(theme.radius(), 4);

        QVERIFY(write(hypr.filePath("response.json"), "{\"int\":8}"));
        QLocalServer events;
        QVERIFY(events.listen(hypr.filePath("events.sock")));
        QTRY_VERIFY_WITH_TIMEOUT(events.hasPendingConnections(), 5000);
        QTRY_COMPARE(theme.radius(), 8);
    }

    void translatorFallsBackToEnglish() {
        QTemporaryDir dir;
        Translator translator(dir.path() + "/language", dir.path());
        QCOMPARE(translator.language(), QString("en"));
        QVERIFY(translator.translate("Main", "Save").isNull());
    }

    void translatorFollowsTheLanguageFile() {
        QTemporaryDir dir;
        QVERIFY(write(dir.path() + "/language", "pt-BR\n"));
        QVERIFY(write(dir.path() + "/pt.json", R"({"Save": "Guardar", "Open": "Abrir"})"));
        QVERIFY(write(dir.path() + "/pt-BR.json", R"({"Save": "Salvar"})"));

        Translator translator(dir.path() + "/language", dir.path());
        QCOMPARE(translator.language(), QString("pt-BR"));
        QCOMPARE(translator.translate("Main", "Save"), QString("Salvar"));
        QCOMPARE(translator.translate("Main", "Open"), QString("Abrir"));
        QVERIFY(translator.translate("Main", "Quit").isNull());
    }

    void translatorSeesAFirstPick() {
        // Before the first pick there is no ~/.config/omarchy to watch.
        QTemporaryDir dir;
        QVERIFY(write(dir.path() + "/da.json", R"({"Save": "Gem"})"));
        Translator translator(dir.path() + "/omarchy/language", dir.path());
        QVERIFY(QDir(dir.path()).mkpath("omarchy"));
        QVERIFY(write(dir.path() + "/omarchy/language", "da\n"));
        QTRY_COMPARE(translator.translate("Main", "Save"), QString("Gem"));
    }

    void translatorPicksPluralForms() {
        QTemporaryDir dir;
        QVERIFY(write(dir.path() + "/language", "ru\n"));
        QVERIFY(write(dir.path() + "/en.json", R"({"%n clips": {"one": "%n clip", "other": "%n clips"},
                                                   "%n files": {"one": "%n file", "other": "%n files"}})"));
        QVERIFY(write(dir.path() + "/ru.json", R"({"%n clips": {"one": "%n клип", "few": "%n клипа", "many": "%n клипов", "other": "%n клипа"}})"));

        Translator translator(dir.path() + "/language", dir.path());
        QCOMPARE(translator.translate("Main", "%n clips", nullptr, 21), QString("%n клип"));
        QCOMPARE(translator.translate("Main", "%n clips", nullptr, 22), QString("%n клипа"));
        QCOMPARE(translator.translate("Main", "%n clips", nullptr, 25), QString("%n клипов"));
        // An untranslated counted string falls back to English, with English rules.
        QCOMPARE(translator.translate("Main", "%n files", nullptr, 21), QString("%n files"));
    }

    void englishCatalogListsEveryString() {
        // en.json is what translators work from: every text the sources
        // translate is in it, as itself or, when counted, as its English
        // plural forms, and nothing else is.
        const QString sources = QFileInfo(QFINDTESTDATA("../src/Main.qml")).absolutePath();
        QStringList problems;
        const QMap<QString, bool> used = translatables(sources, &problems);
        const QJsonObject english = readCatalog(sources + "/i18n/en.json");
        for (auto it = used.begin(); it != used.end(); ++it) {
            const QJsonValue value = english.value(it.key());
            if (value.isUndefined())
                problems << "missing from en.json: " + it.key();
            else if (it.value() && (value.toObject().keys() != QStringList{"one", "other"}
                                    || value.toObject().value("other").toString() != it.key()))
                problems << "counted, so needs its one and other forms: " + it.key();
            else if (!it.value() && value.toString() != it.key())
                problems << "should be itself: " + it.key();
        }
        for (const QString &key : english.keys())
            if (!used.contains(key))
                problems << "in en.json but no source translates it: " + key;
        QVERIFY2(problems.isEmpty(), qPrintable(problems.join('\n')));
    }

    void catalogsMatchTheEnglishOne() {
        // A catalog may lack a string (it shows in English meanwhile), but what
        // it has translates something in en.json, with the same placeholders,
        // and a counted string has every form its language uses.
        const QString folder = QFileInfo(QFINDTESTDATA("../src/i18n/en.json")).absolutePath();
        const QJsonObject english = readCatalog(folder + "/en.json");
        QStringList problems;
        for (const QFileInfo &file : QDir(folder).entryInfoList({"*.json"}, QDir::Files)) {
            const QString code = file.completeBaseName();
            const QJsonObject catalog = readCatalog(file.filePath());
            if (catalog.isEmpty())
                problems << code + ": not a JSON object, or empty";
            // Some languages reach a form only at a million ("many" in French).
            QSet<QString> categories{"other", Translator::pluralCategory(code, 1000000)};
            for (long long n = 0; n <= 1000; ++n)
                categories << Translator::pluralCategory(code, n);
            for (auto it = catalog.begin(); it != catalog.end(); ++it) {
                const QString where = code + ": " + it.key() + ": ";
                const QJsonValue source = english.value(it.key());
                if (source.isUndefined()) {
                    problems << where + "not in en.json";
                } else if (source.isString()) {
                    if (!it.value().isString() || it.value().toString().isEmpty())
                        problems << where + "needs a translation";
                    else if (placeholders(it.value().toString()) != placeholders(it.key()))
                        problems << where + "has other placeholders than the English";
                } else {
                    const QJsonObject forms = it.value().toObject();
                    const QStringList wanted = placeholders(source.toObject().value("other").toString());
                    for (const QString &category : categories)
                        if (forms.value(category).toString().isEmpty())
                            problems << where + "needs its " + category + " form";
                    // A form other than "other" may say its number in words.
                    for (auto form = forms.begin(); form != forms.end(); ++form) {
                        const QStringList has = placeholders(form.value().toString());
                        QStringList needed = wanted;
                        if (form.key() != "other")
                            needed.removeIf([&](const QString &p) { return p.endsWith('n') && !has.contains(p); });
                        if (has != needed)
                            problems << where + form.key() + " has other placeholders than the English";
                    }
                }
            }
        }
        QVERIFY2(problems.isEmpty(), qPrintable(problems.join('\n')));
    }

    void windowAnswersRequests() {
        QTemporaryDir dir;
        Translator translator(dir.path() + "/language");
        QCoreApplication::installTranslator(&translator);
        Theme theme(dir.path());
        FakeBridge bridge;
        const auto asking = [](const QByteArray &request) {
            return R"({"agents":[{"session_id":"a","project":"alpha","state":"waiting","needs_you":true,"rex_block":"b1"}],"requests":[)"
                   + request + "]}";
        };
        bridge.snapshot = asking(R"({"id":"r1","session_id":"a","kind":"command","title":"Run a command","lines":[{"op":" ","text":"make"}]})");
        bridge.announce();
        Backend backend(bridge.dir.path(), "/nonexistent");
        Dresser dresser;
        QQmlApplicationEngine engine;
        QStringList warnings;
        connect(&engine, &QQmlEngine::warnings, this, [&](const QList<QQmlError> &errors) {
            for (const auto &error : errors)
                warnings << error.toString();
        });
        engine.rootContext()->setContextProperty("translator", &translator);
        engine.rootContext()->setContextProperty("theme", &theme);
        engine.rootContext()->setContextProperty("backend", &backend);
        engine.rootContext()->setContextProperty("dresser", &dresser);
        engine.load(QUrl("qrc:/Main.qml"));
        QVERIFY(!engine.rootObjects().isEmpty());
        auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
        QVERIFY(QTest::qWaitForWindowExposed(window));
        window->requestActivate();
        QVERIFY(QTest::qWaitForWindowActive(window));
        QTRY_VERIFY(item(window->contentItem(), "request"));
        auto *card = item(window->contentItem(), "request");
        const auto key = [&](Qt::Key k) { QTest::keyClick(window, k, Qt::ControlModifier); };
        const auto posts = [&] { return bridge.requests.filter("POST"); };
        const auto ready = [&](const char *id) {
            return card->isVisible() && card->property("id_").toString() == QLatin1String(id) && card->property("armed").toBool();
        };

        // Keys that land as it appears answer nothing.
        QTRY_VERIFY(card->isVisible());
        key(Qt::Key_Y);
        QVERIFY(posts().isEmpty());
        QTRY_VERIFY(ready("r1"));
        key(Qt::Key_Y);
        key(Qt::Key_Y);
        QTRY_COMPARE(posts(), QStringList(R"(POST /v1/requests/r1/answer {"confirm":false,"decision":"allow"})"));

        // A long one has to be read to the end before it's allowed.
        QByteArray lines;
        for (int i = 0; i < 80; ++i)
            lines += QByteArray(i ? "," : "") + R"({"op":"+","text":"line"})";
        bridge.requests.clear();
        bridge.push(asking(R"({"id":"r2","session_id":"a","kind":"edit","title":"Edit","always":"edits in this session","lines":[)" + lines + "]}"));
        QTRY_VERIFY(ready("r2"));
        QVERIFY(!card->property("seen").toBool());
        QVERIFY(!item(window->contentItem(), "yes")->isEnabled());
        key(Qt::Key_Y);
        QTest::qWait(50);
        QVERIFY(posts().isEmpty());
        for (int i = 0; i < 20 && !card->property("seen").toBool(); ++i)
            key(Qt::Key_Y);
        QVERIFY(card->property("seen").toBool());
        QVERIFY(posts().isEmpty());
        // What's remembered takes a second yes, and Back takes the first away.
        QMetaObject::invokeMethod(card, "ask", Q_ARG(QVariant, "always"));
        QTRY_VERIFY(ready("r2"));
        key(Qt::Key_D);
        QCOMPARE(card->property("confirming").toString(), QString());
        QVERIFY(posts().isEmpty());
        QMetaObject::invokeMethod(card, "ask", Q_ARG(QVariant, "always"));
        key(Qt::Key_Y); // too soon
        QVERIFY(posts().isEmpty());
        QTRY_VERIFY(ready("r2"));
        key(Qt::Key_Y);
        QTRY_COMPARE(posts(), QStringList(R"(POST /v1/requests/r2/answer {"confirm":true,"decision":"always"})"));

        // What destroys things waits longer, then asks again.
        bridge.requests.clear();
        bridge.push(asking(R"({"id":"r3","session_id":"a","kind":"command","title":"Destroy","danger":true,"act":"Destroy 2","confirm":"Destroy 2 things?","text":"tofu destroy"})"));
        QTRY_VERIFY(card->property("id_").toString() == "r3");
        QTest::qWait(1000);
        QVERIFY(!card->property("armed").toBool());
        QTRY_VERIFY(ready("r3"));
        key(Qt::Key_Y);
        QCOMPARE(card->property("confirming").toString(), QString("allow"));
        QVERIFY(posts().isEmpty());
        QTRY_VERIFY(ready("r3"));
        key(Qt::Key_Y);
        QTRY_COMPARE(posts(), QStringList(R"(POST /v1/requests/r3/answer {"confirm":true,"decision":"allow"})"));

        // One too long to show can only be denied.
        bridge.requests.clear();
        bridge.push(asking(R"({"id":"r4","session_id":"a","kind":"command","title":"Run","truncated":true,"text":"x"})"));
        QTRY_VERIFY(ready("r4"));
        key(Qt::Key_Y);
        QTest::qWait(50);
        QVERIFY(posts().isEmpty());
        key(Qt::Key_D);
        QTRY_COMPARE(posts(), QStringList(R"(POST /v1/requests/r4/answer {"confirm":false,"decision":"deny"})"));

        // Questions: every one needs an answer, and a refusal can be tried again.
        bridge.requests.clear();
        bridge.code = 409;
        bridge.answer = R"({"error":"Already answered"})";
        bridge.push(asking(R"({"id":"r5","session_id":"a","kind":"question","title":"Claude asks","questions":[
            {"question":"Units?","options":[{"label":"Metric"},{"label":"US"}]},
            {"question":"Extras?","multi":true,"options":[{"label":"Cups"},{"label":"Spoons"}]}]})"));
        QTRY_VERIFY(ready("r5"));
        key(Qt::Key_1);
        key(Qt::Key_2);
        key(Qt::Key_Y);
        QTest::qWait(50);
        QVERIFY(posts().isEmpty());
        key(Qt::Key_4);
        key(Qt::Key_3);
        key(Qt::Key_Y);
        QTRY_COMPARE(posts(), QStringList(R"(POST /v1/requests/r5/answer {"answers":{"Extras?":"Cups, Spoons","Units?":"US"},"confirm":false,"decision":"answer"})"));
        QTRY_COMPARE(backend.problem(), QString("Already answered"));
        QVERIFY(!card->property("done").toBool());

        // Answered: the card goes and you can type again.
        bridge.push(twoAgents);
        QTRY_VERIFY(!card->isVisible());
        QVERIFY(item(window->contentItem(), "composer")->isEnabled());
        QVERIFY2(warnings.isEmpty(), qPrintable(warnings.join('\n')));
        QCoreApplication::removeTranslator(&translator);
    }

    void windowTalksToAnAgent() {
        // A temp language and theme, so the test never depends on the desktop's.
        QTemporaryDir dir;
        Translator translator(dir.path() + "/language");
        QCoreApplication::installTranslator(&translator);
        Theme theme(dir.path());
        FakeBridge bridge;
        bridge.snapshot = twoAgents;
        bridge.turns = R"j({"first":0,"turns":[{"kind":"you","text":"Hello"},{"kind":"tool","text":"Read a.go"},
            {"kind":"tool","text":"Run tests"},{"kind":"claude","text":"All **good** ![x](ADDRESS)"},
            {"kind":"note","text":"Interrupted"}]})j";
        // Apart from the literal, where moc would take // for a comment.
        bridge.turns.replace("ADDRESS", "http://127.0.0.1:9/x.png");
        Backend backend(bridge.dir.path(), "/nonexistent");

        OfflineFactory offline;
        QQmlApplicationEngine engine;
        engine.setNetworkAccessManagerFactory(&offline);
        QStringList warnings;
        connect(&engine, &QQmlEngine::warnings, this, [&](const QList<QQmlError> &errors) {
            for (const auto &error : errors)
                warnings << error.toString();
        });
        engine.rootContext()->setContextProperty("translator", &translator);
        engine.rootContext()->setContextProperty("theme", &theme);
        engine.rootContext()->setContextProperty("backend", &backend);
        Dresser dresser;
        engine.rootContext()->setContextProperty("dresser", &dresser);
        engine.load(QUrl("qrc:/Main.qml"));
        QVERIFY(!engine.rootObjects().isEmpty());
        auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
        QVERIFY(window);
        QVERIFY(QTest::qWaitForWindowExposed(window));
        window->requestActivate();
        QVERIFY(QTest::qWaitForWindowActive(window));
        QVERIFY(item(window->contentItem(), "startBridge")->isVisible());

        bridge.announce();
        QTRY_COMPARE(backend.link(), QString("on"));
        QTRY_VERIFY(item(window->contentItem(), "stepsText"));
        QCOMPARE(item(window->contentItem(), "stepsText")->property("text").toString(), QString("2 steps · Run tests"));
        QCOMPARE(item(window->contentItem(), "youText")->property("text").toString(), QString("Hello"));

        // The age stays on its card however long the title is.
        bridge.push(QByteArray(twoAgents).replace("First thing", QByteArray(150, 'w')));
        QTRY_VERIFY(backend.current()["title"].toString().startsWith("www"));
        auto *card = item(window->contentItem(), "card-a");
        auto *age = item(card, "cardAge");
        QTRY_VERIFY(age->mapToItem(card, QPointF(age->width(), 0)).x() <= card->width() - 8);

        // Each agent keeps its own draft.
        auto *composer = item(window->contentItem(), "composer");
        QVERIFY(composer);
        composer->forceActiveFocus();
        const auto type = [&](const char *text) {
            for (const char *c = text; *c; ++c)
                QTest::keyClick(window, *c);
        };
        type("one");
        QTest::keyClick(window, Qt::Key_Down, Qt::ControlModifier);
        QCOMPARE(backend.selected(), QString("b"));
        QCOMPARE(composer->property("text").toString(), QString());
        type("two");
        QTest::keyClick(window, Qt::Key_Return, Qt::ShiftModifier);
        type("lines");
        QCOMPARE(composer->property("text").toString(), QString("two\nlines"));
        QTest::keyClick(window, Qt::Key_Return);
        QTRY_COMPARE(composer->property("text").toString(), QString());
        QCOMPARE(bridge.requests.filter("POST"), QStringList(R"(POST /v1/agents/b/send {"text":"two\nlines"})"));
        QTest::keyClick(window, Qt::Key_Up, Qt::ControlModifier);
        QCOMPARE(composer->property("text").toString(), QString("one"));

        // A refused message stays where it was typed.
        bridge.code = 409;
        bridge.answer = R"({"error":"That session has ended"})";
        QTest::keyClick(window, Qt::Key_Return);
        QTRY_COMPARE(item(window->contentItem(), "status")->property("text").toString(), QString("That session has ended"));
        QCOMPARE(composer->property("text").toString(), QString("one"));

        auto *fresh = window->findChild<QObject *>("newThread");
        QTest::keyClick(window, Qt::Key_N, Qt::ControlModifier);
        QTRY_VERIFY(fresh->property("opened").toBool());
        QTest::keyClick(window, Qt::Key_Escape);
        QTRY_VERIFY(!fresh->property("visible").toBool());

        auto *devices = window->findChild<QObject *>("devices");
        QTest::keyClick(window, Qt::Key_P, Qt::ControlModifier);
        QTRY_VERIFY(devices->property("opened").toBool());
        QTest::keyClick(window, Qt::Key_Escape);
        QTRY_VERIFY(!devices->property("visible").toBool());

        auto *help = window->findChild<QObject *>("help");
        QTest::keyClick(window, Qt::Key_F1);
        QTRY_VERIFY(help->property("opened").toBool());
        QTest::keyClick(window, Qt::Key_Escape);
        QTRY_VERIFY(!help->property("visible").toBool());

        QVERIFY2(warnings.isEmpty(), qPrintable(warnings.join('\n')));
        QCoreApplication::removeTranslator(&translator);
    }
};

QTEST_MAIN(GadwallTests)
#include "gadwall_tests.moc"

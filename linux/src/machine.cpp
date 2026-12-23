#include "machine.h"

#include <QHostAddress>
#include <QJsonDocument>
#include <QNetworkReply>

// A snapshot of every agent is well under this; more means it isn't one.
static constexpr qsizetype maxEvent = 32 * 1024 * 1024;

Machine::Machine(QNetworkAccessManager *network, const QString &id, QObject *parent)
    : QObject(parent), m_network(network), m_id(id), m_canType(id.isEmpty()) {
    // The bridge says something every 15 seconds. Silence means the network
    // went away under the connection, as it does when a laptop sleeps.
    m_silence.setSingleShot(true);
    m_silence.setInterval(40000);
    connect(&m_silence, &QTimer::timeout, this, [this] {
        if (m_events)
            m_events->abort();
    });
    m_retry.setSingleShot(true);
    connect(&m_retry, &QTimer::timeout, this, &Machine::connectNow);
}

Machine::~Machine() {
    if (m_events) {
        m_events->disconnect(this);
        m_events->abort();
    }
}

bool Machine::privateAddress(const QUrl &base) {
    if (base.scheme() == "https")
        return true;
    const QHostAddress address(base.host());
    return address.isLoopback() || address.isInSubnet(QHostAddress("100.64.0.0"), 10);
}

QNetworkRequest Machine::request(const QString &path) const {
    QNetworkRequest request(QUrl(m_base.toString(QUrl::RemovePath) + path));
    request.setRawHeader("Authorization", "Bearer " + m_token);
    // The token goes to the bridge and nowhere it might point.
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    return request;
}

QNetworkReply *Machine::send(const QByteArray &verb, const QString &path, const QJsonObject &body) {
    QNetworkRequest to = request(path);
    to.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
    to.setTransferTimeout(30000);
    return m_network->sendCustomRequest(to, verb, QJsonDocument(body).toJson(QJsonDocument::Compact));
}

void Machine::follow(const QUrl &base, const QByteArray &token) {
    m_base = base;
    m_token = token;
    connectNow();
}

void Machine::connectNow() {
    if (m_events || !privateAddress(m_base))
        return;
    setLink(Connecting, m_trouble);
    m_buffer.clear();
    m_events = get(local() ? "/v1/events?answers=1" : "/v1/events");
    m_silence.start();
    connect(m_events, &QNetworkReply::readyRead, this, &Machine::read);
    connect(m_events, &QNetworkReply::finished, this, [this, reply = m_events.data()] {
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QString said = status == 200 ? QString() : problemOf(reply, reply->readAll());
        reply->deleteLater();
        m_events = nullptr;
        m_silence.stop();
        setLink(Off, said);
        emit lost();
        // This computer's bridge is found through its file. Another's is
        // tried again, less and less often, unless it turned us away.
        if (!local() && status != 401 && status != 403) {
            m_retry.start(m_wait);
            m_wait = qMin(m_wait * 2, 60000);
        }
    });
}

void Machine::read() {
    if (m_events->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt() != 200)
        return;
    m_silence.start();
    m_buffer += m_events->readAll();
    qsizetype end;
    while ((end = m_buffer.indexOf("\n\n")) >= 0) {
        const QByteArray event = m_buffer.left(end);
        m_buffer.remove(0, end + 2);
        if (!event.startsWith("event: state\ndata: "))
            continue;
        const QJsonDocument snapshot = QJsonDocument::fromJson(event.mid(19));
        if (!snapshot.isObject())
            continue;
        m_snapshot = snapshot.object();
        if (const QString host = m_snapshot["host"].toString(); !host.isEmpty())
            m_name = host;
        m_wait = 2000;
        if (m_link == On) {
            emit changed();
        } else {
            setLink(On);
            askWhoIAm();
        }
    }
    if (m_buffer.size() > maxEvent)
        m_events->abort();
}

void Machine::askWhoIAm() {
    if (local() || m_link != On)
        return;
    QNetworkReply *reply = get("/v1/me");
    connect(reply, &QNetworkReply::finished, this, [this, reply] {
        reply->deleteLater();
        if (reply->error() != QNetworkReply::NoError)
            return;
        const bool can = QJsonDocument::fromJson(reply->readAll()).object()["can_type"].toBool();
        if (can != m_canType) {
            m_canType = can;
            emit changed();
        }
    });
}

void Machine::setLink(Link link, const QString &trouble) {
    if (m_link == link && m_trouble == trouble)
        return;
    m_link = link;
    m_trouble = trouble;
    emit changed();
}

QString Machine::problemOf(QNetworkReply *reply, const QByteArray &body) {
    const QString said = QJsonDocument::fromJson(body).object()["error"].toString();
    return said.isEmpty() ? reply->errorString() : said;
}

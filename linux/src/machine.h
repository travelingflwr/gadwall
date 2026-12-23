#pragma once

#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkRequest>
#include <QObject>
#include <QPointer>
#include <QTimer>
#include <QUrl>

// One computer's bridge: follows its agents as they change, and asks it for
// things. It reconnects by itself once it knows where the bridge is.
class Machine : public QObject {
    Q_OBJECT

public:
    enum Link { Off, Connecting, On };

    // The empty id is this computer.
    Machine(QNetworkAccessManager *network, const QString &id, QObject *parent = nullptr);
    ~Machine() override;

    bool local() const { return m_id.isEmpty(); }
    QString id() const { return m_id; }
    QString name() const { return m_name; }
    QUrl address() const { return m_base; }
    QByteArray token() const { return m_token; }
    Link link() const { return m_link; }
    bool canType() const { return m_canType; }
    QString trouble() const { return m_trouble; }
    const QJsonObject &snapshot() const { return m_snapshot; }

    void setName(const QString &name) { m_name = name; }
    // Follows the bridge at this address from now on.
    void follow(const QUrl &base, const QByteArray &token);
    void askWhoIAm();

    QNetworkReply *get(const QString &path) { return m_network->get(request(path)); }
    QNetworkReply *send(const QByteArray &verb, const QString &path, const QJsonObject &body = {});

    // What the bridge or the network said went wrong.
    static QString problemOf(QNetworkReply *reply, const QByteArray &body);
    // A token may go out unencrypted only inside this computer or Tailscale.
    static bool privateAddress(const QUrl &base);

signals:
    void changed();
    // The connection ended; this computer's bridge may come back elsewhere.
    void lost();

private:
    void connectNow();
    void read();
    void setLink(Link link, const QString &trouble = {});
    QNetworkRequest request(const QString &path) const;

    QNetworkAccessManager *m_network;
    QString m_id, m_name, m_trouble;
    QUrl m_base;
    QByteArray m_token, m_buffer;
    QPointer<QNetworkReply> m_events;
    QTimer m_silence, m_retry;
    int m_wait = 2000;
    Link m_link = Off;
    bool m_canType = false;
    QJsonObject m_snapshot;
};

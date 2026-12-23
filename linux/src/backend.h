#pragma once

#include <QFileSystemWatcher>
#include <QHash>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QObject>
#include <QPointer>
#include <QProcess>
#include <QTimer>
#include <QVariantMap>

#include "rowsmodel.h"

class QNetworkReply;

// Talks to agentpad's bridge on this machine: the agents as they change, the
// selected one's conversation, and messages to it. The bridge writes where it
// listens to serve.json and a token only this user can read beside it.
class Backend : public QObject {
    Q_OBJECT
    // "off" (no bridge), "connecting" or "on".
    Q_PROPERTY(QString link READ link NOTIFY linkChanged)
    Q_PROPERTY(RowsModel *agents READ agents CONSTANT)
    Q_PROPERTY(RowsModel *turns READ turns CONSTANT)
    Q_PROPERTY(QString selected READ selected NOTIFY currentChanged)
    Q_PROPERTY(QVariantMap current READ current NOTIFY currentChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY loadingChanged)
    Q_PROPERTY(bool sending READ sending NOTIFY sendingChanged)
    Q_PROPERTY(bool starting READ starting NOTIFY startingChanged)
    // Whether you're looking at the window: Claude's questions come here then.
    Q_PROPERTY(bool looking READ looking WRITE setLooking NOTIFY lookingChanged)
    // The request an answer is on its way to, or has reached.
    Q_PROPERTY(QString answering READ answering NOTIFY answeringChanged)
    // What went wrong last, in the bridge's or the system's own words.
    Q_PROPERTY(QString problem READ problem NOTIFY problemChanged)

public:
    // Tests pass their own state directory and agentpad.
    explicit Backend(const QString &stateDirectory = {}, const QString &agentpad = {}, QObject *parent = nullptr);
    ~Backend() override;

    QString link() const { return m_link; }
    RowsModel *agents() { return &m_agents; }
    RowsModel *turns() { return &m_turns; }
    QString selected() const { return m_selected; }
    QVariantMap current() const { return m_current; }
    bool loading() const { return m_loading; }
    bool sending() const { return m_sending; }
    bool starting() const { return m_starting.state() != QProcess::NotRunning; }
    bool looking() const { return m_looking_at; }
    void setLooking(bool looking);
    QString answering() const { return m_answering; }
    QString problem() const { return m_problem; }

    Q_INVOKABLE void select(const QString &id);
    Q_INVOKABLE void step(int by);
    Q_INVOKABLE void send(const QString &text);
    Q_INVOKABLE void stop();
    // decision is allow, always, deny or answer; confirmed says a second,
    // deliberate yes was given where the request needs one.
    Q_INVOKABLE void answer(const QString &request, const QString &decision, bool confirmed,
                            const QVariantMap &answers = {});
    Q_INVOKABLE void startBridge();
    Q_INVOKABLE void dismissProblem() { setProblem({}); }

signals:
    void linkChanged();
    void currentChanged();
    void loadingChanged();
    void sendingChanged();
    void startingChanged();
    void problemChanged();
    void lookingChanged();
    void answeringChanged();
    // The message reached the agent, so its draft can go.
    void sent(const QString &id, const QString &text);

private:
    void look();
    void connectToBridge();
    void readEvents();
    void take(const QJsonObject &snapshot);
    void fetchTurns();
    void setLink(const QString &link);
    void setProblem(const QString &problem);
    void setLoading(bool loading);
    QNetworkRequest request(const QString &path) const;
    void tellLooking();
    void setAnswering(const QString &request);
    QNetworkReply *post(const QString &path, const QJsonObject &body);
    static QString problemOf(QNetworkReply *reply, const QByteArray &body);

    QString m_directory, m_agentpad;
    QFileSystemWatcher m_watcher;
    QTimer m_looking, m_settle;
    QNetworkAccessManager m_network;
    QPointer<QNetworkReply> m_events, m_fetch;
    QByteArray m_buffer, m_token;
    int m_port = 0;

    QString m_link = "off", m_selected, m_problem;
    RowsModel m_agents, m_turns;
    QVariantMap m_current;
    QString m_answering;
    bool m_loading = false, m_sending = false, m_looking_at = false;
    QProcess m_starting;
};

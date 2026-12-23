#pragma once

#include <QFileSystemWatcher>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QObject>
#include <QPointer>
#include <QProcess>
#include <QTimer>
#include <QVariantMap>

#include "rowsmodel.h"

class Machine;
class QNetworkReply;

// The agents of every computer this one follows, the selected one's
// conversation, and messages and answers to it. This computer's bridge
// (agentpad) writes where it listens to serve.json, and a token only this
// user can read beside it; the others were paired with a link.
class Backend : public QObject {
    Q_OBJECT
    // This computer's bridge: "off", "connecting" or "on".
    Q_PROPERTY(QString link READ link NOTIFY linkChanged)
    // Whether any bridge answers, so there is something to show.
    Q_PROPERTY(bool ready READ ready NOTIFY linkChanged)
    Q_PROPERTY(RowsModel *agents READ agents CONSTANT)
    Q_PROPERTY(RowsModel *turns READ turns CONSTANT)
    // How many agents are in each state.
    Q_PROPERTY(QVariantMap counts READ counts NOTIFY countsChanged)
    // Ended sessions are folded away unless asked for.
    Q_PROPERTY(bool showEnded READ showEnded WRITE setShowEnded NOTIFY countsChanged)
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

    // The other computers this one follows.
    Q_PROPERTY(QVariantList machines READ machines NOTIFY machinesChanged)
    // The devices that may reach this computer's agents, the code that pairs
    // another (with its "qr" rows and "link"), and what went wrong with any
    // of it.
    Q_PROPERTY(QVariantList devices READ devices NOTIFY devicesChanged)
    Q_PROPERTY(QVariantMap pairing READ pairing NOTIFY devicesChanged)
    Q_PROPERTY(QString devicesProblem READ devicesProblem NOTIFY devicesChanged)
    // Where a new thread can start, whether one is on its way, and why not.
    Q_PROPERTY(QVariantList folders READ folders NOTIFY foldersChanged)
    Q_PROPERTY(bool threadStarting READ threadStarting NOTIFY threadChanged)
    Q_PROPERTY(QString threadProblem READ threadProblem NOTIFY threadChanged)
    Q_PROPERTY(bool joining READ joining NOTIFY devicesChanged)

public:
    // Tests pass their own state directory, which then also holds the list of
    // machines, and their own agentpad and gad.
    explicit Backend(const QString &stateDirectory = {}, const QString &agentpad = {}, const QString &gad = {}, QObject *parent = nullptr);
    ~Backend() override;

    QString link() const;
    bool ready() const;
    RowsModel *agents() { return &m_agents; }
    RowsModel *turns() { return &m_turns; }
    QVariantMap counts() const { return m_counts; }
    bool showEnded() const { return m_showEnded; }
    void setShowEnded(bool show);
    QString selected() const { return m_selected; }
    QVariantMap current() const { return m_current; }
    bool loading() const { return m_loading; }
    bool sending() const { return m_sending; }
    bool starting() const { return m_starting.state() != QProcess::NotRunning; }
    bool looking() const { return m_isLooking; }
    void setLooking(bool looking);
    // Only the counts, for the bar: no conversation is picked or read.
    void watchCounts() { m_countsOnly = true; }
    QString answering() const { return m_answering; }
    QString problem() const { return m_problem; }
    QVariantList machines() const;
    QVariantList devices() const { return m_devices; }
    QVariantMap pairing() const { return m_pairing; }
    QString devicesProblem() const { return m_devicesProblem; }
    QVariantList folders() const { return m_folders; }
    bool threadStarting() const { return m_opening.state() != QProcess::NotRunning || !m_openedBlock.isEmpty(); }
    QString threadProblem() const { return m_threadProblem; }
    bool joining() const { return m_joining; }

    Q_INVOKABLE void select(const QString &key);
    Q_INVOKABLE void step(int by);
    Q_INVOKABLE void send(const QString &text);
    Q_INVOKABLE void stop();
    // decision is allow, always, deny or answer; confirmed says a second,
    // deliberate yes was given where the request needs one.
    Q_INVOKABLE void answer(const QString &request, const QString &decision, bool confirmed,
                            const QVariantMap &answers = {});
    Q_INVOKABLE void startBridge();

    Q_INVOKABLE void loadFolders();
    // Opens a Rex tab in this folder and types claude into it. The thread is
    // selected once its session says hello.
    Q_INVOKABLE void startThread(const QString &folder);

    Q_INVOKABLE void loadDevices();
    Q_INVOKABLE void startPairing();
    Q_INVOKABLE void stopPairing();
    Q_INVOKABLE void trust(const QString &device, bool canType);
    Q_INVOKABLE void unpair(const QString &device);
    // Follows another computer, from the link its `agentpad serve pair` prints.
    Q_INVOKABLE void join(const QString &link);
    Q_INVOKABLE void leave(const QString &machine);

signals:
    void linkChanged();
    void countsChanged();
    void currentChanged();
    void loadingChanged();
    void sendingChanged();
    void startingChanged();
    void lookingChanged();
    void answeringChanged();
    void problemChanged();
    void machinesChanged();
    void devicesChanged();
    void foldersChanged();
    void threadChanged();
    void threadStarted();
    // The message reached the agent, so its draft can go.
    void sent(const QString &key, const QString &text);

private:
    void look();
    Machine *add(const QString &id);
    Machine *machineOf(const QString &key) const;
    static QString sessionOf(const QString &key);
    void loadMachines();
    void saveMachines();
    void rebuild();
    void fetchTurns();
    void tellLooking();
    void addFolders(const QStringList &paths);
    void setThread(const QString &openedBlock, const QString &problem);
    void takeDevices(QNetworkReply *reply);
    void setProblem(const QString &problem);
    void setDevicesProblem(const QString &problem);
    void setLoading(bool loading);
    void setAnswering(const QString &request);

    QString m_directory, m_machinesFile, m_agentpad, m_gad;
    QString m_openedBlock, m_threadProblem; // the new thread's pane in Rex
    QString m_ownAddress; // what another computer calls this one's bridge
    QFileSystemWatcher m_watcher;
    QTimer m_finding, m_settle, m_pairingCheck;
    QNetworkAccessManager m_network;
    QList<Machine *> m_machines; // this computer first
    QPointer<QNetworkReply> m_fetch;

    QString m_selected, m_problem, m_answering, m_devicesProblem, m_wasLink = "off";
    RowsModel m_agents, m_turns;
    QVariantMap m_current, m_counts, m_pairing;
    QVariantList m_devices, m_wasMachines, m_folders;
    bool m_loading = false, m_sending = false, m_isLooking = false, m_showEnded = false, m_joining = false;
    bool m_wasReady = false, m_countsOnly = false;
    QProcess m_starting, m_places, m_opening;
};

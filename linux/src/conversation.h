#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QList>
#include <QString>
#include <QVariantMap>

// What the bridge says, as the window shows it.
namespace conversation {

// One of Plumage's five states: blocked, trouble, done, working or idle.
QString stateOf(const QJsonObject &agent);

// A machine's agents. The machine's id goes in their keys, and its name is
// given only when there's more than one to tell apart.
QList<QVariantMap> agentRows(const QJsonObject &snapshot, const QString &machine = {}, const QString &machineName = {},
                             bool canType = true);

// What wants a person first, and then the newest.
void sortRows(QList<QVariantMap> &rows);

// What an agent asks to do, or asks you, ready to show.
QVariantMap requestCard(const QJsonObject &request);

// Text exactly as it is, with what a reader couldn't see spelled out: a
// control character, or one that reorders or hides the text around it.
QString visible(const QString &text);

// A conversation, newest first, with each run of tool calls as one row.
QList<QVariantMap> turnRows(const QJsonArray &turns, int first);

// An agent's Markdown, made safe and whole to show: a tag outside code is
// text rather than HTML, and an image is a link rather than something to load.
QString markdown(const QString &text);

} // namespace conversation

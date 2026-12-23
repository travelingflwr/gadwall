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

// The agents, what wants a person first and then the newest.
QList<QVariantMap> agentRows(const QJsonObject &snapshot);

// A conversation, newest first, with each run of tool calls as one row.
QList<QVariantMap> turnRows(const QJsonArray &turns, int first);

// An agent's Markdown, made safe and whole to show: a tag outside code is
// text rather than HTML, and an image is a link rather than something to load.
QString markdown(const QString &text);

} // namespace conversation

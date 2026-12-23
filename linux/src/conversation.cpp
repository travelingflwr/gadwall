#include "conversation.h"

#include <QDateTime>
#include <QStringList>
#include <algorithm>

namespace conversation {

QString stateOf(const QJsonObject &agent) {
    if (agent["needs_you"].toBool() || agent["state"].toString() == "waiting")
        return "blocked";
    if (agent["state"].toString() == "working")
        return "working";
    if (agent["state"].toString() == "idle") {
        for (const auto &point : agent["card"].toObject()["points"].toArray())
            if (point.toObject()["kind"].toString() == "error")
                return "trouble";
        return "done";
    }
    return agent["state"].toString() == "ended" ? "ended" : "idle";
}

static QString oneLine(const QString &text) { return text.simplified().left(200); }

QString visible(const QString &text) {
    QString out;
    for (const QChar c : text) {
        const ushort u = c.unicode();
        const bool hidden = (u < 0x20 && c != '\n' && c != '\t') || (u >= 0x7f && u < 0xa0) || u == 0xad || u == 0x61c
                            || (u >= 0x200b && u <= 0x200f) || (u >= 0x2028 && u <= 0x202e) || (u >= 0x2060 && u <= 0x206f)
                            || u == 0xfeff;
        if (hidden)
            out += QString("⟨U+%1⟩").arg(u, 4, 16, QChar('0')).toUpper();
        else
            out += c;
    }
    return out;
}

QVariantMap requestCard(const QJsonObject &request) {
    const auto text = [&](const char *key) { return visible(request[QLatin1String(key)].toString()); };
    const auto time = [&](const char *key) {
        return QDateTime::fromString(request[QLatin1String(key)].toString(), Qt::ISODateWithMs).toMSecsSinceEpoch();
    };
    QVariantList lines, questions;
    for (const auto &value : request["lines"].toArray()) {
        const QJsonObject line = value.toObject();
        lines << QVariantMap{{"op", line["op"].toString()}, {"text", visible(line["text"].toString())}};
    }
    int number = 0;
    for (const auto &value : request["questions"].toArray()) {
        const QJsonObject question = value.toObject();
        QVariantList options;
        for (const auto &choice : question["options"].toArray()) {
            const QJsonObject option = choice.toObject();
            // The label goes back as it came; numbers run through every question.
            options << QVariantMap{{"label", option["label"].toString()},
                                   {"description", option["description"].toString()},
                                   {"number", ++number}};
        }
        questions << QVariantMap{{"question", question["question"].toString()},
                                 {"multi", question["multi"].toBool()},
                                 {"options", options}};
    }
    return {
        {"id", request["id"].toString()},
        {"question", request["kind"].toString() == "question"},
        {"title", text("title")},
        {"detail", text("detail")},
        {"text", lines.isEmpty() ? text("text") : QString()},
        {"prose", text("prose")},
        {"lines", lines},
        {"questions", questions},
        {"always", text("always")},
        {"danger", request["danger"].toBool()},
        {"act", text("act")},
        {"warning", text("warning")},
        {"confirm", text("confirm")},
        {"truncated", request["truncated"].toBool()},
        {"subagent", request["subagent"].toBool()},
        {"armedAt", time("armed_at")},
    };
}

QList<QVariantMap> agentRows(const QJsonObject &snapshot, const QString &machine, const QString &machineName, bool canType) {
    QHash<QString, QJsonObject> requests;
    for (const auto &value : snapshot["requests"].toArray()) {
        const QJsonObject request = value.toObject();
        if (!requests.contains(request["session_id"].toString()))
            requests.insert(request["session_id"].toString(), request);
    }
    QList<QVariantMap> rows;
    for (const auto &value : snapshot["agents"].toArray()) {
        const QJsonObject agent = value.toObject();
        const QString id = agent["session_id"].toString();
        if (id.isEmpty())
            continue;
        const QString state = stateOf(agent);
        const QJsonObject request = requests.value(id);
        const bool ended = agent["state"].toString() == "ended";
        const QString prompt = oneLine(agent["prompt"].toString()), name = oneLine(agent["title"].toString());
        const bool inRex = agent["owned"].toBool() || !agent["rex_block"].toString().isEmpty();
        // Nothing was said, and nothing can be from here.
        if (prompt.isEmpty() && name.isEmpty() && (ended || (state == "idle" && !inRex)))
            continue;
        const QString title = !name.isEmpty() ? name : prompt;
        // One quiet line: what it asks, what it's doing, or what you said last.
        QString words = prompt == title ? QString() : prompt;
        if (!request.isEmpty())
            words = oneLine(request["label"].toString() + ": " + request["text"].toString());
        else if (state == "working" || state == "blocked")
            words = oneLine(agent["activity"].toString());
        const QString why = ended ? "ended" : !inRex ? "rex" : !canType ? "trust" : "";
        rows << QVariantMap{
            {"key", machine.isEmpty() ? id : machine + "/" + id},
            {"state", state},
            {"title", title},
            {"project", agent["project"].toString()},
            {"branch", agent["branch"].toString()},
            {"machine", machineName},
            {"device", machine},
            {"words", words},
            {"activity", oneLine(agent["activity"].toString())},
            {"block", agent["rex_block"].toString()},
            {"request", request.isEmpty() ? QVariantMap() : requestCard(request)},
            {"updated", QDateTime::fromString(agent["updated"].toString(), Qt::ISODateWithMs).toMSecsSinceEpoch()},
            // A message is typed into the agent's pane, so it needs one, and
            // another machine has to have said this one may type.
            {"reachable", why.isEmpty()},
            {"why", why},
        };
    }
    sortRows(rows);
    return rows;
}

void sortRows(QList<QVariantMap> &rows) {
    static const QStringList order{"blocked", "trouble", "done", "working", "idle", "ended"};
    std::stable_sort(rows.begin(), rows.end(), [](const QVariantMap &a, const QVariantMap &b) {
        const auto rank = [](const QVariantMap &row) { return order.indexOf(row["state"].toString()); };
        if (rank(a) != rank(b))
            return rank(a) < rank(b);
        return a["updated"].toLongLong() > b["updated"].toLongLong();
    });
}

QList<QVariantMap> turnRows(const QJsonArray &turns, int first) {
    QList<QVariantMap> rows;
    for (int i = 0; i < turns.size(); ++i) {
        const QJsonObject turn = turns[i].toObject();
        const QString kind = turn["kind"].toString(), text = turn["text"].toString();
        const QString key = QString::number(first + i);
        if (kind == "tool") {
            const bool failed = turn["error"].toBool();
            if (rows.isEmpty() || rows.last()["kind"].toString() != "steps")
                rows << QVariantMap{{"key", key}, {"kind", "steps"}, {"count", 0}, {"failed", 0}, {"steps", QVariantList()}};
            QVariantMap &run = rows.last();
            QVariantList steps = run["steps"].toList();
            steps << QVariantMap{{"text", oneLine(text)}, {"failed", failed}};
            run["steps"] = steps;
            run["count"] = run["count"].toInt() + 1;
            run["failed"] = run["failed"].toInt() + (failed ? 1 : 0);
            run["text"] = oneLine(text);
            continue;
        }
        if (text.trimmed().isEmpty())
            continue;
        rows << QVariantMap{{"key", key}, {"kind", kind}, {"text", kind == "claude" ? markdown(text) : text}};
    }
    std::reverse(rows.begin(), rows.end());
    return rows;
}

QString markdown(const QString &text) {
    QString out;
    QString fence;
    const QStringList lines = text.split('\n');
    for (qsizetype n = 0; n < lines.size(); ++n) {
        const QString &line = lines[n];
        if (n > 0)
            out += '\n';
        const QString start = line.trimmed();
        if (!fence.isEmpty()) {
            if (start.startsWith(fence) && start.count(fence[0]) == start.size())
                fence.clear();
            out += line;
            continue;
        }
        if (start.startsWith("```") || start.startsWith("~~~")) {
            int length = 0;
            while (length < start.size() && start[length] == start[0])
                ++length;
            fence = start.left(length);
            out += line;
            continue;
        }
        for (qsizetype i = 0; i < line.size(); ++i) {
            if (line[i] == '`') {
                qsizetype ticks = 1;
                while (i + ticks < line.size() && line[i + ticks] == '`')
                    ++ticks;
                const qsizetype end = line.indexOf(QString(ticks, '`'), i + ticks);
                const qsizetype stop = end < 0 ? i + ticks : end + ticks;
                out += line.mid(i, stop - i);
                i = stop - 1;
            } else if (line[i] == '<') {
                out += "&lt;";
            } else if (line[i] == '!' && i + 1 < line.size() && line[i + 1] == '[') {
                continue; // ![alt](address) becomes [alt](address)
            } else {
                out += line[i];
            }
        }
    }
    return out;
}

} // namespace conversation

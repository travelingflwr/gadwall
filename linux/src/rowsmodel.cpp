#include "rowsmodel.h"

#include <QSet>

QVariant RowsModel::data(const QModelIndex &index, int role) const {
    if (role != Qt::UserRole || index.row() < 0 || index.row() >= m_rows.size())
        return {};
    return m_rows[index.row()];
}

void RowsModel::setRows(const QList<QVariantMap> &rows) {
    QSet<QString> wanted;
    for (const auto &row : rows)
        wanted << row.value("key").toString();
    for (int i = int(m_rows.size()) - 1; i >= 0; --i) {
        if (!wanted.contains(m_rows[i].value("key").toString())) {
            beginRemoveRows({}, i, i);
            m_rows.removeAt(i);
            endRemoveRows();
        }
    }
    for (int i = 0; i < rows.size(); ++i) {
        const QString key = rows[i].value("key").toString();
        int at = i;
        while (at < m_rows.size() && m_rows[at].value("key").toString() != key)
            ++at;
        if (at == m_rows.size()) {
            beginInsertRows({}, i, i);
            m_rows.insert(i, rows[i]);
            endInsertRows();
            continue;
        }
        if (at != i) {
            beginMoveRows({}, at, at, {}, i);
            m_rows.move(at, i);
            endMoveRows();
        }
        if (m_rows[i] != rows[i]) {
            m_rows[i] = rows[i];
            emit dataChanged(index(i), index(i));
        }
    }
}

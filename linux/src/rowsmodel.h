#pragma once

#include <QAbstractListModel>
#include <QVariantMap>

// A list of maps, each with a "key" of its own. setRows() turns the old list
// into the new one with moves, inserts and removals, so a view keeps its
// place and its delegates when only one row has changed. A row's "state" is
// also a role of its own, for a view's sections.
class RowsModel : public QAbstractListModel {
    Q_OBJECT

public:
    using QAbstractListModel::QAbstractListModel;

    int rowCount(const QModelIndex &parent = {}) const override { return parent.isValid() ? 0 : int(m_rows.size()); }
    QVariant data(const QModelIndex &index, int role) const override;
    QHash<int, QByteArray> roleNames() const override { return {{Qt::UserRole, "row"}, {Qt::UserRole + 1, "group"}}; }

    void setRows(const QList<QVariantMap> &rows);
    Q_INVOKABLE int find(const QString &key) const;
    const QList<QVariantMap> &rows() const { return m_rows; }

private:
    QList<QVariantMap> m_rows;
};

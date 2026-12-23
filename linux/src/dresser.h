#pragma once

#include <QColor>
#include <QObject>

class QQuickTextDocument;
class QTextDocument;

// Qt's Markdown leaves no room between paragraphs, never wraps code, and
// draws links in a blue of its own. This lays a document out for reading
// while it stays one text, so a selection can run through all of it.
class Dresser : public QObject {
    Q_OBJECT

public:
    using QObject::QObject;
    Q_INVOKABLE void dress(QQuickTextDocument *document, const QColor &link, const QColor &code) const;
    static void dress(QTextDocument *document, const QColor &link, const QColor &code);
};

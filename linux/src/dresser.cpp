#include "dresser.h"

#include <QQuickTextDocument>
#include <QTextBlock>
#include <QTextCursor>
#include <QTextDocument>
#include <QTextList>
#include <QTextTable>

void Dresser::dress(QQuickTextDocument *document, const QColor &link, const QColor &code) const {
    if (document && document->textDocument())
        dress(document->textDocument(), link, code);
}

void Dresser::dress(QTextDocument *document, const QColor &link, const QColor &code) {
    const auto isCode = [](const QTextBlock &block) {
        return block.isValid()
               && (block.blockFormat().hasProperty(QTextFormat::BlockCodeFence)
                   || block.blockFormat().hasProperty(QTextFormat::BlockCodeLanguage)
                   || block.blockFormat().nonBreakableLines());
    };
    // Asked before anything changes: wrapping code takes away what marks it.
    QList<bool> codes;
    for (QTextBlock block = document->begin(); block.isValid(); block = block.next())
        codes << isCode(block);

    QTextCursor cursor(document);
    cursor.beginEditBlock();
    for (QTextBlock block = document->begin(); block.isValid(); block = block.next()) {
        const int n = block.blockNumber();
        const bool last = n + 1 >= codes.size();
        QTextBlockFormat format = block.blockFormat();
        cursor.setPosition(block.position());
        const bool inTable = cursor.currentTable() != nullptr;
        qreal below = 10;
        if (last || inTable || (codes[n] && codes[n + 1]))
            below = 0;
        else if (block.textList() && block.next().textList())
            below = 3;
        format.setTopMargin(format.headingLevel() > 0 && n > 0 ? 8 : 0);
        format.setBottomMargin(below);
        if (codes[n]) {
            format.setNonBreakableLines(false);
            format.setLeftMargin(12);
        }
        cursor.setBlockFormat(format);

        for (auto it = block.begin(); !it.atEnd(); ++it) {
            const QTextFragment piece = it.fragment();
            QTextCharFormat look;
            if (piece.charFormat().isAnchor())
                look.setForeground(link);
            else if (codes[n] || piece.charFormat().fontFixedPitch())
                look.setForeground(code);
            else
                continue;
            cursor.setPosition(piece.position());
            cursor.setPosition(piece.position() + piece.length(), QTextCursor::KeepAnchor);
            cursor.mergeCharFormat(look);
        }
    }
    cursor.endEditBlock();
}

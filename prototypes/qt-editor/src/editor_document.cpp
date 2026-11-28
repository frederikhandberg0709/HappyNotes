#include "editor_document.h"
#include "notes-qt-editor/src/editor.cxxqt.h"

#include <QClipboard>
#include <QContextMenuEvent>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QMetaObject>
#include <QMouseEvent>
#include <QPointer>
#include <QQuickItem>
#include <QQuickTextDocument>
#include <QSaveFile>
#include <QSyntaxHighlighter>
#include <QTextBlock>
#include <QTextCursor>
#include <QTextLayout>
#include <algorithm>
#include <cmath>
#include <unordered_map>
#include <vector>

namespace {
QTextDocument *editorDocument(const QVariant &document)
{
    auto *quickDocument = document.value<QQuickTextDocument *>();
    return quickDocument ? quickDocument->textDocument() : nullptr;
}

class MarkdownHighlighter : public QSyntaxHighlighter {
public:
    using QSyntaxHighlighter::QSyntaxHighlighter;

    void update(const FormattingRanges &ranges, const QColor &markerColor, const QColor &linkColor)
    {
        const auto baseFont = document()->defaultFont();
        if (matches(ranges.headings, headings_) && matches(ranges.tables, tables_)
            && matches(ranges.table_pipes, tablePipes_) && matches(ranges.bold, bold_)
            && matches(ranges.italic, italic_) && matches(ranges.highlight, highlight_)
            && matches(ranges.strikethrough, strikethrough_) && matches(ranges.links, links_)
            && matches(ranges.revealed, revealed_) && matches(ranges.hidden, hidden_)
            && markerColor == markerColor_ && linkColor == linkColor_ && baseFont == baseFont_)
            return;

        if (baseFont != baseFont_)
            spacerFontCache_.clear();

        headings_.assign(ranges.headings.begin(), ranges.headings.end());
        tables_.assign(ranges.tables.begin(), ranges.tables.end());
        tablePipes_.assign(ranges.table_pipes.begin(), ranges.table_pipes.end());
        bold_.assign(ranges.bold.begin(), ranges.bold.end());
        italic_.assign(ranges.italic.begin(), ranges.italic.end());
        highlight_.assign(ranges.highlight.begin(), ranges.highlight.end());
        strikethrough_.assign(ranges.strikethrough.begin(), ranges.strikethrough.end());
        links_.assign(ranges.links.begin(), ranges.links.end());
        revealed_.assign(ranges.revealed.begin(), ranges.revealed.end());
        hidden_.assign(ranges.hidden.begin(), ranges.hidden.end());
        markerColor_ = markerColor;
        linkColor_ = linkColor;
        baseFont_ = baseFont;
        rehighlight();
    }

protected:
    void highlightBlock(const QString &text) override
    {
        const int length = text.size();
        const int blockStart = currentBlock().position();

        // Inactive tables are covered by the rendered table overlay; keep their
        // underlying blocks transparent and sized to the overlay's exact height.
        if (formatInactiveTableBlock(blockStart, length))
            return;

        formatHeadings(length);
        formatActiveTables(blockStart, length);

        QTextCharFormat bold;
        bold.setFontWeight(QFont::Bold);
        mergeStyle(bold_, length, bold);

        QTextCharFormat italic;
        italic.setFontItalic(true);
        mergeStyle(italic_, length, italic);

        QTextCharFormat highlight;
        highlight.setBackground(QColor(255, 196, 32, 102));
        mergeStyle(highlight_, length, highlight);

        QTextCharFormat strikethrough;
        strikethrough.setFontStrikeOut(true);
        mergeStyle(strikethrough_, length, strikethrough);

        QTextCharFormat link;
        link.setForeground(linkColor_);
        link.setFontUnderline(true);
        mergeStyle(links_, length, link);

        QTextCharFormat revealed;
        revealed.setForeground(markerColor_);
        mergeStyle(tablePipes_, length, revealed);
        mergeStyle(revealed_, length, revealed);

        const auto hidden = hiddenCharFormat();
        forEachRange(hidden_, length, [&](int start, int end) {
            setFormat(start, end - start, hidden);
        });
    }

private:
    template <typename T>
    static bool matches(rust::Slice<const T> incoming, const std::vector<T> &stored)
    {
        return std::equal(incoming.begin(), incoming.end(), stored.begin(), stored.end());
    }

    QTextCharFormat hiddenCharFormat() const
    {
        QTextCharFormat hidden;
        hidden.setForeground(Qt::transparent);
        // Keep the actual source characters in the document for native undo
        // and input methods, while minimizing the space used by their glyphs.
        QFont markerFont = baseFont_;
        markerFont.setPixelSize(1);
        markerFont.setLetterSpacing(QFont::PercentageSpacing, 1);
        hidden.setFont(markerFont);
        return hidden;
    }

    QFont fixedFont() const
    {
        QFont mono = QFontDatabase::systemFont(QFontDatabase::FixedFont);
        if (baseFont_.pixelSize() > 0)
            mono.setPixelSize(baseFont_.pixelSize());
        else if (baseFont_.pointSizeF() > 0)
            mono.setPointSizeF(baseFont_.pointSizeF());
        return mono;
    }

    static qreal measureLineHeight(const QFont &font)
    {
        QTextLayout probe(QStringLiteral(" "), font);
        probe.beginLayout();
        QTextLine line = probe.createLine();
        probe.endLayout();
        return line.isValid() ? line.height() : 1.0;
    }

    QFont spacerFontForHeight(int targetPx)
    {
        targetPx = std::max(1, targetPx);
        auto it = spacerFontCache_.find(targetPx);
        if (it != spacerFontCache_.end())
            return it->second;

        QFont font = baseFont_;
        font.setLetterSpacing(QFont::PercentageSpacing, 1);
        if (targetPx <= 1) {
            font.setPixelSize(1);
            spacerFontCache_.emplace(targetPx, font);
            return font;
        }

        int lo = 1;
        int hi = std::max(2, targetPx * 2);
        int bestSize = 1;
        qreal bestDiff = 1e9;
        while (lo <= hi) {
            const int mid = (lo + hi) / 2;
            font.setPixelSize(mid);
            const qreal h = measureLineHeight(font);
            const qreal diff = std::abs(h - targetPx);
            if (diff < bestDiff) {
                bestDiff = diff;
                bestSize = mid;
            }
            if (h < targetPx)
                lo = mid + 1;
            else if (h > targetPx)
                hi = mid - 1;
            else
                break;
        }
        font.setPixelSize(bestSize);
        spacerFontCache_.emplace(targetPx, font);
        return font;
    }

    bool formatInactiveTableBlock(int blockStart, int length)
    {
        const int blockEnd = blockStart + length;
        for (const auto &table : tables_) {
            if (table.active)
                continue;
            if (blockEnd < table.start || blockStart > table.end)
                continue;

            const QTextBlock firstBlock = document()->findBlock(table.start);
            const QTextBlock lastBlock = document()->findBlock(std::max(table.start, table.end - 1));
            if (!firstBlock.isValid() || !lastBlock.isValid())
                continue;

            const int currentNumber = currentBlock().blockNumber();
            const int firstNumber = firstBlock.blockNumber();
            const int lastNumber = lastBlock.blockNumber();
            if (currentNumber < firstNumber || currentNumber > lastNumber)
                continue;

            const int numBlocks = std::max(1, lastNumber - firstNumber + 1);
            const int blockIndex = currentNumber - firstNumber;
            const int totalHeight = table.rendered_height > 0
                ? table.rendered_height
                : std::max(36, (numBlocks - 1) * 34 + 6);
            const int y0 = (blockIndex * totalHeight) / numBlocks;
            const int y1 = ((blockIndex + 1) * totalHeight) / numBlocks;
            const int targetHeight = std::max(1, y1 - y0);

            if (length > 0) {
                QTextCharFormat spacer;
                spacer.setForeground(Qt::transparent);
                spacer.setFont(spacerFontForHeight(targetHeight));
                setFormat(0, 1, spacer);
                if (length > 1)
                    setFormat(1, length - 1, hiddenCharFormat());
            }
            return true;
        }
        return false;
    }

    void formatActiveTables(int blockStart, int length)
    {
        const int blockEnd = blockStart + length;
        const QFont mono = fixedFont();

        for (const auto &table : tables_) {
            if (!table.active)
                continue;
            const int start = std::max(table.start, blockStart);
            const int end = std::min(table.end, blockEnd);
            if (start >= end)
                continue;

            QTextCharFormat tableStyle;
            tableStyle.setFont(mono);
            setFormat(start - blockStart, end - start, tableStyle);

            const int headerStart = std::max(table.header_start, blockStart);
            const int headerEnd = std::min(table.header_end, blockEnd);
            if (headerStart < headerEnd) {
                QTextCharFormat headerStyle = tableStyle;
                headerStyle.setFontWeight(QFont::Bold);
                setFormat(headerStart - blockStart, headerEnd - headerStart, headerStyle);
            }

            const int delimStart = std::max(table.delimiter_start, blockStart);
            const int delimEnd = std::min(table.delimiter_end, blockEnd);
            if (delimStart < delimEnd) {
                QTextCharFormat delimStyle = tableStyle;
                delimStyle.setForeground(markerColor_);
                setFormat(delimStart - blockStart, delimEnd - delimStart, delimStyle);
            }
        }
    }

    void formatHeadings(int length)
    {
        // Match the heading scale in the macOS editor.
        constexpr qreal scales[] = {2.0, 1.5, 1.17, 1.0, 0.83, 0.67};
        const int blockStart = currentBlock().position();
        for (const auto &heading : headings_) {
            const int start = std::max(heading.start - blockStart, 0);
            const int end = std::min(heading.end - blockStart, length);
            if (start >= end)
                continue;

            const qreal scale = scales[heading.level - 1];
            QTextCharFormat style;
            style.setFontWeight(QFont::Bold);
            if (baseFont_.pixelSize() > 0) {
                const int size = std::max(1, static_cast<int>(std::lround(baseFont_.pixelSize() * scale)));
                style.setProperty(QTextFormat::FontPixelSize, size);
            } else {
                style.setFontPointSize(baseFont_.pointSizeF() * scale);
            }
            setFormat(start, end - start, style);
        }
    }

    void mergeStyle(const std::vector<std::int32_t> &ranges, int length,
                    const QTextCharFormat &style)
    {
        forEachRange(ranges, length, [&](int start, int end) {
            for (int position = start; position < end; ++position) {
                auto combined = format(position);
                combined.merge(style);
                setFormat(position, 1, combined);
            }
        });
    }

    template <typename Apply>
    void forEachRange(const std::vector<std::int32_t> &ranges, int length, Apply apply)
    {
        const int blockStart = currentBlock().position();
        const int blockEnd = blockStart + length;
        for (std::size_t i = 0; i < ranges.size(); i += 2) {
            const int start = std::max(blockStart, ranges[i]);
            const int end = std::min(blockEnd, ranges[i + 1]);
            if (start < end)
                apply(start - blockStart, end - blockStart);
        }
    }

    std::vector<HeadingFormat> headings_;
    std::vector<TableBlockFormat> tables_;
    std::vector<std::int32_t> tablePipes_;
    std::vector<std::int32_t> bold_;
    std::vector<std::int32_t> italic_;
    std::vector<std::int32_t> highlight_;
    std::vector<std::int32_t> strikethrough_;
    std::vector<std::int32_t> links_;
    std::vector<std::int32_t> revealed_;
    std::vector<std::int32_t> hidden_;
    std::unordered_map<int, QFont> spacerFontCache_;
    QColor markerColor_;
    QColor linkColor_;
    QFont baseFont_;
};
} // namespace

QString noteText(const QVariant &document)
{
    auto *textDocument = editorDocument(document);
    if (!textDocument)
        return {};

    // Qt's plain-text conversion also replaces nonbreaking spaces.
    auto source = textDocument->toRawText();
    return source.replace(QChar::ParagraphSeparator, QLatin1Char('\n'));
}

QString writeNoteFile(const QString &path, const QByteArray &bytes)
{
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly) || file.write(bytes) != bytes.size() || !file.commit())
        return file.errorString();

    return {};
}

bool replaceDocumentRange(const QVariant &document, std::int32_t start,
                          std::int32_t end, const QString &replacement)
{
    auto *textDocument = editorDocument(document);
    if (!textDocument)
        return false;

    const int length = textDocument->toRawText().size();
    if (start < 0 || end < start || end > length)
        return false;

    QTextCursor cursor(textDocument);
    cursor.beginEditBlock();
    cursor.setPosition(start);
    cursor.setPosition(end, QTextCursor::KeepAnchor);
    cursor.insertText(replacement);
    cursor.endEditBlock();
    return true;
}

void setClipboardText(const QString &text)
{
    if (auto *clipboard = QGuiApplication::clipboard())
        clipboard->setText(text);
}

std::int32_t visualLineStart(const QVariant &document, std::int32_t position)
{
    auto *textDocument = editorDocument(document);
    if (!textDocument || position < 0 || position >= textDocument->characterCount())
        return position;

    QTextCursor cursor(textDocument);
    cursor.setPosition(position);
    cursor.movePosition(QTextCursor::StartOfLine);
    return cursor.position();
}

bool isOnFirstVisualLine(const QVariant &document, std::int32_t position)
{
    auto *textDocument = editorDocument(document);
    if (!textDocument || position < 0 || position >= textDocument->characterCount())
        return true;

    const QTextBlock block = textDocument->findBlock(position);
    if (!block.isValid() || !block.layout())
        return true;
    const QTextLine line = block.layout()->lineForTextPosition(position - block.position());
    return !line.isValid() || line.lineNumber() == 0;
}

bool isOnLastVisualLine(const QVariant &document, std::int32_t position)
{
    auto *textDocument = editorDocument(document);
    if (!textDocument || position < 0 || position >= textDocument->characterCount())
        return true;

    const QTextBlock block = textDocument->findBlock(position);
    if (!block.isValid() || !block.layout())
        return true;
    const QTextLine line = block.layout()->lineForTextPosition(position - block.position());
    return !line.isValid() || line.lineNumber() + 1 >= block.layout()->lineCount();
}

ContextMenuHit hitTestDocument(const QVariant &document, std::int32_t caretPosition,
                               double clickX, double clickY,
                               double caretX, double caretY, double caretHeight)
{
    auto *textDocument = editorDocument(document);
    if (!textDocument)
        return ContextMenuHit{false, caretPosition};

    const int docLen = textDocument->toRawText().size();
    const int clampedPos = std::clamp(static_cast<int>(caretPosition), 0, docLen);

    if (caretHeight <= 0.0 || clickY < caretY || clickY > caretY + caretHeight)
        return ContextMenuHit{false, clampedPos};

    const QTextBlock block = textDocument->findBlock(clampedPos);
    if (!block.isValid() || !block.layout())
        return ContextMenuHit{false, clampedPos};

    const int relPos = clampedPos - block.position();
    const QTextLine line = block.layout()->lineForTextPosition(relPos);
    if (!line.isValid() || line.textLength() <= 0)
        return ContextMenuHit{false, clampedPos};

    const qreal originX = caretX - line.cursorToX(relPos);
    const qreal lineClickX = clickX - originX;
    const QRectF naturalRect = line.naturalTextRect();
    if (lineClickX < naturalRect.left() || lineClickX > naturalRect.right())
        return ContextMenuHit{false, clampedPos};

    int charRel = line.xToCursor(lineClickX, QTextLine::CursorOnCharacter);
    const int lineEndRel = line.textStart() + line.textLength();
    if (charRel >= lineEndRel)
        charRel = block.layout()->previousCursorPosition(lineEndRel, QTextLayout::SkipCharacters);
    if (charRel < line.textStart())
        charRel = line.textStart();

    return ContextMenuHit{true, block.position() + charRel};
}

namespace {
class EditorContextMenuFilter : public QObject {
public:
    explicit EditorContextMenuFilter(QQuickItem *item)
        : QObject(item)
        , item_(item)
    {
        item->installEventFilter(this);
    }

protected:
    bool eventFilter(QObject *watched, QEvent *event) override
    {
        if (watched != item_ || !item_)
            return false;

#ifdef Q_OS_MACOS
        // Prevent macOS Ctrl+Click (which Qt delivers as LeftButton + MetaModifier)
        // from clearing an existing selection before the ContextMenu event arrives.
        if (event->type() == QEvent::MouseButtonPress
            || event->type() == QEvent::MouseButtonRelease) {
            auto *mouse = static_cast<QMouseEvent *>(event);
            if (mouse->button() == Qt::LeftButton
                && (mouse->modifiers() & Qt::MetaModifier)) {
                event->accept();
                return true;
            }
        }
#endif

        if (event->type() != QEvent::ContextMenu)
            return false;

        // Intercept QContextMenuEvent before QQuickTextEditPrivate::handleContextMenuEvent
        // replaces the click coordinates with the old caret's cursorRect().center().
        auto *ctxEvent = static_cast<QContextMenuEvent *>(event);
        const bool fromPointer = ctxEvent->reason() != QContextMenuEvent::Keyboard;
        const QPointF scenePos(ctxEvent->pos());
        const QPointF localPos = item_->mapFromScene(scenePos);

        const bool invoked = QMetaObject::invokeMethod(
            item_,
            "handleContextMenu",
            Qt::DirectConnection,
            Q_ARG(QVariant, localPos.x()),
            Q_ARG(QVariant, localPos.y()),
            Q_ARG(QVariant, scenePos.x()),
            Q_ARG(QVariant, scenePos.y()),
            Q_ARG(QVariant, fromPointer));

        if (invoked) {
            ctxEvent->accept();
            return true;
        }
        return false;
    }

private:
    QPointer<QQuickItem> item_;
};
} // namespace

void installContextMenuFilter(const QVariant &item)
{
    auto *quickItem = qobject_cast<QQuickItem *>(item.value<QObject *>());
    if (!quickItem)
        return;

    for (auto *child : quickItem->children()) {
        if (dynamic_cast<EditorContextMenuFilter *>(child))
            return;
    }
    new EditorContextMenuFilter(quickItem);
}

void applyMarkdownFormatting(const QVariant &document, const FormattingRanges &ranges,
                             const QColor &markerColor, const QColor &linkColor)
{
    auto *textDocument = editorDocument(document);
    if (!textDocument)
        return;

    for (auto *child : textDocument->children()) {
        if (auto *highlighter = dynamic_cast<MarkdownHighlighter *>(child)) {
            highlighter->update(ranges, markerColor, linkColor);
            return;
        }
    }
    auto *highlighter = new MarkdownHighlighter(textDocument);
    highlighter->update(ranges, markerColor, linkColor);
}

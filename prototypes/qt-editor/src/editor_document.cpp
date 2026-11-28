#include "editor_document.h"
#include "notes-qt-editor/src/editor.cxxqt.h"

#include <QClipboard>
#include <QGuiApplication>
#include <QQuickTextDocument>
#include <QSaveFile>
#include <QSyntaxHighlighter>
#include <QTextBlock>
#include <QTextCursor>
#include <algorithm>
#include <cmath>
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
        if (matches(ranges.headings, headings_) && matches(ranges.bold, bold_)
            && matches(ranges.italic, italic_) && matches(ranges.highlight, highlight_)
            && matches(ranges.strikethrough, strikethrough_)
            && matches(ranges.links, links_)
            && matches(ranges.revealed, revealed_) && matches(ranges.hidden, hidden_)
            && markerColor == markerColor_ && linkColor == linkColor_ && baseFont == baseFont_)
            return;

        headings_.assign(ranges.headings.begin(), ranges.headings.end());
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
        formatHeadings(text.size());

        QTextCharFormat bold;
        bold.setFontWeight(QFont::Bold);
        mergeStyle(bold_, text.size(), bold);

        QTextCharFormat italic;
        italic.setFontItalic(true);
        mergeStyle(italic_, text.size(), italic);

        QTextCharFormat highlight;
        highlight.setBackground(QColor(255, 196, 32, 102));
        mergeStyle(highlight_, text.size(), highlight);

        QTextCharFormat strikethrough;
        strikethrough.setFontStrikeOut(true);
        mergeStyle(strikethrough_, text.size(), strikethrough);

        QTextCharFormat link;
        link.setForeground(linkColor_);
        link.setFontUnderline(true);
        mergeStyle(links_, text.size(), link);

        QTextCharFormat revealed;
        revealed.setForeground(markerColor_);
        mergeStyle(revealed_, text.size(), revealed);

        QTextCharFormat hidden;
        hidden.setForeground(Qt::transparent);
        // Keep the actual source characters in the document for native undo
        // and input methods, while minimizing the space used by their glyphs.
        QFont markerFont = document()->defaultFont();
        markerFont.setPixelSize(1);
        markerFont.setLetterSpacing(QFont::PercentageSpacing, 1);
        hidden.setFont(markerFont);
        forEachRange(hidden_, text.size(), [&](int start, int end) {
            setFormat(start, end - start, hidden);
        });
    }

private:
    template <typename T>
    static bool matches(rust::Slice<const T> incoming, const std::vector<T> &stored)
    {
        return std::equal(incoming.begin(), incoming.end(), stored.begin(), stored.end());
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
    std::vector<std::int32_t> bold_;
    std::vector<std::int32_t> italic_;
    std::vector<std::int32_t> highlight_;
    std::vector<std::int32_t> strikethrough_;
    std::vector<std::int32_t> links_;
    std::vector<std::int32_t> revealed_;
    std::vector<std::int32_t> hidden_;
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

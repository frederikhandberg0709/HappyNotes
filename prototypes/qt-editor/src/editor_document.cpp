#include "editor_document.h"

#include <QQuickTextDocument>
#include <QSyntaxHighlighter>
#include <QTextBlock>
#include <QTextCursor>
#include <algorithm>
#include <vector>

namespace {
QTextDocument *editorDocument(const QVariant &document)
{
    auto *quickDocument = document.value<QQuickTextDocument *>();
    return quickDocument ? quickDocument->textDocument() : nullptr;
}

class EmphasisHighlighter : public QSyntaxHighlighter {
public:
    using QSyntaxHighlighter::QSyntaxHighlighter;

    void update(rust::Slice<const std::int32_t> bold, rust::Slice<const std::int32_t> italic,
                rust::Slice<const std::int32_t> highlight,
                rust::Slice<const std::int32_t> strikethrough,
                rust::Slice<const std::int32_t> revealed,
                rust::Slice<const std::int32_t> hidden, const QColor &markerColor)
    {
        if (std::equal(bold.begin(), bold.end(), bold_.begin(), bold_.end())
            && std::equal(italic.begin(), italic.end(), italic_.begin(), italic_.end())
            && std::equal(highlight.begin(), highlight.end(), highlight_.begin(), highlight_.end())
            && std::equal(strikethrough.begin(), strikethrough.end(),
                          strikethrough_.begin(), strikethrough_.end())
            && std::equal(revealed.begin(), revealed.end(), revealed_.begin(), revealed_.end())
            && std::equal(hidden.begin(), hidden.end(), hidden_.begin(), hidden_.end())
            && markerColor == markerColor_)
            return;

        bold_.assign(bold.begin(), bold.end());
        italic_.assign(italic.begin(), italic.end());
        highlight_.assign(highlight.begin(), highlight.end());
        strikethrough_.assign(strikethrough.begin(), strikethrough.end());
        revealed_.assign(revealed.begin(), revealed.end());
        hidden_.assign(hidden.begin(), hidden.end());
        markerColor_ = markerColor;
        rehighlight();
    }

protected:
    void highlightBlock(const QString &text) override
    {
        QTextCharFormat bold;
        bold.setFontWeight(QFont::Bold);
        forEachRange(bold_, text.size(), [&](int start, int end) {
            setFormat(start, end - start, bold);
        });

        QTextCharFormat italic;
        italic.setFontItalic(true);
        mergeStyle(italic_, text.size(), italic);

        QTextCharFormat highlight;
        highlight.setBackground(QColor(255, 196, 32, 102));
        mergeStyle(highlight_, text.size(), highlight);

        QTextCharFormat strikethrough;
        strikethrough.setFontStrikeOut(true);
        mergeStyle(strikethrough_, text.size(), strikethrough);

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

    std::vector<std::int32_t> bold_;
    std::vector<std::int32_t> italic_;
    std::vector<std::int32_t> highlight_;
    std::vector<std::int32_t> strikethrough_;
    std::vector<std::int32_t> revealed_;
    std::vector<std::int32_t> hidden_;
    QColor markerColor_;
};
} // namespace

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

void applyEmphasisFormatting(const QVariant &document, rust::Slice<const std::int32_t> bold,
                             rust::Slice<const std::int32_t> italic,
                             rust::Slice<const std::int32_t> highlight,
                             rust::Slice<const std::int32_t> strikethrough,
                             rust::Slice<const std::int32_t> revealed,
                             rust::Slice<const std::int32_t> hidden, const QColor &markerColor)
{
    auto *textDocument = editorDocument(document);
    if (!textDocument)
        return;

    for (auto *child : textDocument->children()) {
        if (auto *highlighter = dynamic_cast<EmphasisHighlighter *>(child)) {
            highlighter->update(bold, italic, highlight, strikethrough, revealed, hidden, markerColor);
            return;
        }
    }
    auto *highlighter = new EmphasisHighlighter(textDocument);
    highlighter->update(bold, italic, highlight, strikethrough, revealed, hidden, markerColor);
}

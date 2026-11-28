#include "emphasis_highlighter.h"

#include <QQuickTextDocument>
#include <QSyntaxHighlighter>
#include <QTextBlock>
#include <algorithm>
#include <vector>

namespace {
class EmphasisHighlighter : public QSyntaxHighlighter {
public:
    using QSyntaxHighlighter::QSyntaxHighlighter;

    void update(rust::Slice<const std::int32_t> bold, rust::Slice<const std::int32_t> italic,
                rust::Slice<const std::int32_t> hidden)
    {
        if (std::equal(bold.begin(), bold.end(), bold_.begin(), bold_.end())
            && std::equal(italic.begin(), italic.end(), italic_.begin(), italic_.end())
            && std::equal(hidden.begin(), hidden.end(), hidden_.begin(), hidden_.end()))
            return;

        bold_.assign(bold.begin(), bold.end());
        italic_.assign(italic.begin(), italic.end());
        hidden_.assign(hidden.begin(), hidden.end());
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
        forEachRange(italic_, text.size(), [&](int start, int end) {
            for (int position = start; position < end; ++position) {
                auto combined = format(position);
                combined.setFontItalic(true);
                setFormat(position, 1, combined);
            }
        });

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
    std::vector<std::int32_t> hidden_;
};
} // namespace

void applyEmphasisFormatting(const QVariant &document, rust::Slice<const std::int32_t> bold,
                             rust::Slice<const std::int32_t> italic,
                             rust::Slice<const std::int32_t> hidden)
{
    auto *quickDocument = document.value<QQuickTextDocument *>();
    if (!quickDocument || !quickDocument->textDocument())
        return;

    auto *textDocument = quickDocument->textDocument();
    for (auto *child : textDocument->children()) {
        if (auto *highlighter = dynamic_cast<EmphasisHighlighter *>(child)) {
            highlighter->update(bold, italic, hidden);
            return;
        }
    }
    auto *highlighter = new EmphasisHighlighter(textDocument);
    highlighter->update(bold, italic, hidden);
}

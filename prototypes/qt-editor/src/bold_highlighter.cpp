#include "bold_highlighter.h"

#include <QQuickTextDocument>
#include <QSyntaxHighlighter>
#include <QTextBlock>
#include <algorithm>
#include <vector>

namespace {
class BoldHighlighter : public QSyntaxHighlighter {
public:
    using QSyntaxHighlighter::QSyntaxHighlighter;

    void update(rust::Slice<const std::int32_t> bold, rust::Slice<const std::int32_t> hidden)
    {
        if (std::equal(bold.begin(), bold.end(), bold_.begin(), bold_.end())
            && std::equal(hidden.begin(), hidden.end(), hidden_.begin(), hidden_.end()))
            return;

        bold_.assign(bold.begin(), bold.end());
        hidden_.assign(hidden.begin(), hidden.end());
        rehighlight();
    }

protected:
    void highlightBlock(const QString &text) override
    {
        QTextCharFormat bold;
        bold.setFontWeight(QFont::Bold);
        applyRanges(bold_, text.size(), bold);

        QTextCharFormat hidden;
        hidden.setForeground(Qt::transparent);
        // Keep the actual source characters in the document for native undo
        // and input methods, while minimizing the space used by their glyphs.
        QFont markerFont = document()->defaultFont();
        markerFont.setPixelSize(1);
        markerFont.setLetterSpacing(QFont::PercentageSpacing, 1);
        hidden.setFont(markerFont);
        applyRanges(hidden_, text.size(), hidden);
    }

private:
    void applyRanges(const std::vector<std::int32_t> &ranges, int length,
                     const QTextCharFormat &format)
    {
        const int blockStart = currentBlock().position();
        const int blockEnd = blockStart + length;
        for (std::size_t i = 0; i < ranges.size(); i += 2) {
            const int start = std::max(blockStart, ranges[i]);
            const int end = std::min(blockEnd, ranges[i + 1]);
            if (start < end)
                setFormat(start - blockStart, end - start, format);
        }
    }

    std::vector<std::int32_t> bold_;
    std::vector<std::int32_t> hidden_;
};
} // namespace

void applyBoldFormatting(const QVariant &document, rust::Slice<const std::int32_t> bold,
                         rust::Slice<const std::int32_t> hidden)
{
    auto *quickDocument = document.value<QQuickTextDocument *>();
    if (!quickDocument || !quickDocument->textDocument())
        return;

    auto *textDocument = quickDocument->textDocument();
    for (auto *child : textDocument->children()) {
        if (auto *highlighter = dynamic_cast<BoldHighlighter *>(child)) {
            highlighter->update(bold, hidden);
            return;
        }
    }
    auto *highlighter = new BoldHighlighter(textDocument);
    highlighter->update(bold, hidden);
}

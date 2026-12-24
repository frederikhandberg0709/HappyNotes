#include "editor_document.h"
#include "notes-desktop/src/editor.cxxqt.h"

#include <QAbstractAnimation>
#include <QBuffer>
#include <QClipboard>
#include <QContextMenuEvent>
#include <QCryptographicHash>
#include <QCursor>
#include <QElapsedTimer>
#include <QEasingCurve>
#include <QFontDatabase>
#include <QFontMetricsF>
#include <QGuiApplication>
#include <QImageReader>
#include <QKeyEvent>
#include <QKeySequence>
#include <QMetaObject>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QPointer>
#include <QQuickItem>
#include <QQuickTextDocument>
#include <QSaveFile>
#include <QSyntaxHighlighter>
#include <QTextBlock>
#include <QTextCursor>
#include <QTextFrame>
#include <QTextLayout>
#include <QVariantAnimation>
#include <QWheelEvent>
#include <algorithm>
#include <cmath>
#include <functional>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace {
QTextCharFormat syntaxStyle(std::uint8_t kind, bool darkMode, const QColor &markerColor)
{
    QTextCharFormat fmt;
    switch (kind) {
    case 1: // Keyword
        fmt.setForeground(darkMode ? QColor(0xC6, 0x78, 0xDD) : QColor(0xA6, 0x26, 0xA4));
        break;
    case 2: // Type
        fmt.setForeground(darkMode ? QColor(0x56, 0xB6, 0xC2) : QColor(0x0B, 0x72, 0x85));
        break;
    case 3: // String
        fmt.setForeground(darkMode ? QColor(0x98, 0xC3, 0x79) : QColor(0x2A, 0x7E, 0x3B));
        break;
    case 4: // Number
        fmt.setForeground(darkMode ? QColor(0xD1, 0x9A, 0x66) : QColor(0xB7, 0x53, 0x01));
        break;
    case 5: // Comment
        fmt.setForeground(darkMode ? QColor(0x7F, 0x84, 0x8E) : QColor(0x6E, 0x77, 0x81));
        fmt.setFontItalic(true);
        break;
    case 6: // Function
        fmt.setForeground(darkMode ? QColor(0x61, 0xAF, 0xEF) : QColor(0x28, 0x57, 0xA4));
        break;
    case 7: // Property
        fmt.setForeground(darkMode ? QColor(0xE0, 0x6C, 0x75) : QColor(0x95, 0x38, 0x00));
        break;
    case 8: // Operator
        fmt.setForeground(darkMode ? QColor(0x56, 0xB6, 0xC2) : QColor(0x01, 0x84, 0xBC));
        break;
    case 9: // Macro / Attribute / Decorator
        fmt.setForeground(darkMode ? QColor(0xE5, 0xC0, 0x7B) : QColor(0x8A, 0x4B, 0x08));
        break;
    case 10: // Constant
        fmt.setForeground(darkMode ? QColor(0xD1, 0x9A, 0x66) : QColor(0x05, 0x50, 0xAE));
        break;
    case 11: // Tag
        fmt.setForeground(darkMode ? QColor(0xE0, 0x6C, 0x75) : QColor(0xC8, 0x37, 0x37));
        break;
    case 12: // DiffAdded
        fmt.setForeground(darkMode ? QColor(0x73, 0xC9, 0x91) : QColor(0x1A, 0x7F, 0x37));
        break;
    case 13: // DiffRemoved
        fmt.setForeground(darkMode ? QColor(0xF4, 0x87, 0x71) : QColor(0xCF, 0x22, 0x2E));
        break;
    case 14: // Delimiter
        fmt.setForeground(markerColor);
        break;
    default:
        break;
    }
    return fmt;
}

QTextDocument *editorDocument(const QVariant &document)
{
    auto *quickDocument = document.value<QQuickTextDocument *>();
    return quickDocument ? quickDocument->textDocument() : nullptr;
}

QString rawDocumentText(QTextDocument *doc)
{
    if (!doc)
        return {};
    auto source = doc->toRawText();
    return source.replace(QChar::ParagraphSeparator, QLatin1Char('\n'));
}

// Owns a text-only undo/redo history so presentation-only QTextBlockFormat /
// QTextFrameFormat margin updates never pollute the user's edit history.
class DocumentUndoController : public QObject {
public:
    explicit DocumentUndoController(QTextDocument *doc)
        : QObject(doc)
        , doc_(doc)
    {
        doc_->setUndoRedoEnabled(false);
        lastText_ = rawDocumentText(doc_);
        connect(doc_, &QTextDocument::contentsChange, this, &DocumentUndoController::onContentsChange);
    }

    struct ScopedSuppress {
        DocumentUndoController *controller;
        bool prev;
        explicit ScopedSuppress(DocumentUndoController *c)
            : controller(c)
            , prev(c ? c->suppressDepth_ > 0 : false)
        {
            if (controller)
                controller->suppressDepth_ += 1;
        }
        ~ScopedSuppress()
        {
            if (controller && controller->suppressDepth_ > 0)
                controller->suppressDepth_ -= 1;
        }
    };

    ScopedSuppress suppress() { return ScopedSuppress(this); }

    void markBoundary() { forceBoundary_ = true; }

    void reset()
    {
        undoStack_.clear();
        redoStack_.clear();
        lastText_ = rawDocumentText(doc_);
        forceBoundary_ = true;
    }

    bool canUndo() const { return !undoStack_.empty(); }
    bool canRedo() const { return !redoStack_.empty(); }

    std::int32_t undo()
    {
        if (!doc_ || undoStack_.empty())
            return -1;

        const UndoEntry entry = std::move(undoStack_.back());
        undoStack_.pop_back();

        {
            auto guard = suppress();
            QTextCursor cursor(doc_);
            const int endPos = std::min<int>(
                entry.pos + entry.added.size(),
                static_cast<int>(doc_->toRawText().size()));
            const int startPos = std::clamp(entry.pos, 0, endPos);
            cursor.setPosition(startPos);
            cursor.setPosition(endPos, QTextCursor::KeepAnchor);
            cursor.insertText(entry.removed);
        }

        lastText_ = rawDocumentText(doc_);
        const int caret = entry.pos + entry.removed.size();
        redoStack_.push_back(entry);
        forceBoundary_ = true;
        return caret;
    }

    std::int32_t redo()
    {
        if (!doc_ || redoStack_.empty())
            return -1;

        const UndoEntry entry = std::move(redoStack_.back());
        redoStack_.pop_back();

        {
            auto guard = suppress();
            QTextCursor cursor(doc_);
            const int endPos = std::min<int>(
                entry.pos + entry.removed.size(),
                static_cast<int>(doc_->toRawText().size()));
            const int startPos = std::clamp(entry.pos, 0, endPos);
            cursor.setPosition(startPos);
            cursor.setPosition(endPos, QTextCursor::KeepAnchor);
            cursor.insertText(entry.added);
        }

        lastText_ = rawDocumentText(doc_);
        const int caret = entry.pos + entry.added.size();
        undoStack_.push_back(entry);
        forceBoundary_ = true;
        return caret;
    }

private:
    struct UndoEntry {
        int pos = 0;
        QString removed;
        QString added;
    };

    static constexpr std::size_t kMaxHistory = 500;
    static constexpr qint64 kCoalesceWindowMs = 750;

    void onContentsChange(int /*position*/, int /*charsRemoved*/, int /*charsAdded*/)
    {
        if (!doc_ || suppressDepth_ > 0)
            return;

        const QString current = rawDocumentText(doc_);
        if (current == lastText_)
            return;

        // Compute minimal changed slice between lastText_ and current.
        const qsizetype oldLen = lastText_.size();
        const qsizetype newLen = current.size();
        qsizetype prefix = 0;
        const qsizetype minLen = std::min(oldLen, newLen);
        while (prefix < minLen && lastText_[prefix] == current[prefix])
            ++prefix;

        qsizetype oldEnd = oldLen;
        qsizetype newEnd = newLen;
        while (oldEnd > prefix && newEnd > prefix && lastText_[oldEnd - 1] == current[newEnd - 1]) {
            --oldEnd;
            --newEnd;
        }

        const int diffPos = static_cast<int>(prefix);
        const QString removed = lastText_.mid(prefix, oldEnd - prefix);
        const QString added = current.mid(prefix, newEnd - prefix);

        const bool withinWindow = !forceBoundary_ && timer_.isValid()
                                  && timer_.elapsed() <= kCoalesceWindowMs
                                  && !undoStack_.empty();
        bool coalesced = false;
        if (withinWindow) {
            auto &prev = undoStack_.back();
            // Coalesce contiguous single-character non-whitespace typing.
            if (removed.isEmpty() && added.size() == 1 && !added[0].isSpace()
                && prev.removed.isEmpty() && prev.pos + prev.added.size() == diffPos) {
                prev.added.append(added);
                coalesced = true;
            } else if (added.isEmpty() && removed.size() == 1
                       && prev.added.isEmpty() && diffPos + 1 == prev.pos) {
                // Coalesce contiguous single-character backspaces.
                prev.removed.prepend(removed);
                prev.pos = diffPos;
                coalesced = true;
            }
        }

        if (!coalesced) {
            if (undoStack_.size() >= kMaxHistory)
                undoStack_.erase(undoStack_.begin());
            undoStack_.push_back(UndoEntry{diffPos, removed, added});
        }
        redoStack_.clear();
        lastText_ = current;
        forceBoundary_ = false;
        timer_.restart();
    }

    QPointer<QTextDocument> doc_;
    QString lastText_;
    std::vector<UndoEntry> undoStack_;
    std::vector<UndoEntry> redoStack_;
    QElapsedTimer timer_;
    int suppressDepth_ = 0;
    bool forceBoundary_ = true;
};

DocumentUndoController *ensureUndoController(QTextDocument *doc)
{
    if (!doc)
        return nullptr;
    for (auto *child : doc->children()) {
        if (auto *controller = dynamic_cast<DocumentUndoController *>(child))
            return controller;
    }
    return new DocumentUndoController(doc);
}

const QString &hiddenSyntaxFamily()
{
    static const QString family = [] {
        const int id = QFontDatabase::addApplicationFont(
            QStringLiteral(":/qt/qml/Notes/Editor/assets/hidden-syntax.ttf"));
        return QFontDatabase::applicationFontFamilies(id).value(0);
    }();
    return family;
}

class MarkdownHighlighter : public QSyntaxHighlighter {
public:
    explicit MarkdownHighlighter(QTextDocument *doc)
        : QSyntaxHighlighter(static_cast<QObject *>(doc))
    {
        // QSyntaxHighlighter restyles edited blocks as soon as the document changes, so connect
        // first to move the ranges along with the text.
        connect(doc, &QTextDocument::contentsChange, this, &MarkdownHighlighter::shiftRanges);
        setDocument(doc);

        focusFade_.setDuration(150);
        focusFade_.setStartValue(0.0);
        focusFade_.setEndValue(1.0);
        focusFade_.setEasingCurve(QEasingCurve::OutCubic);
        connect(&focusFade_, &QVariantAnimation::valueChanged, this, [this](const QVariant &value) {
            focusProgress_ = value.toReal();
            for (auto block : fadingBlocks_) {
                if (!block.isValid())
                    continue;
                if (focusProgress_ >= 1.0)
                    block.setUserData(nullptr);
                rehighlightBlock(block);
            }
            if (focusProgress_ >= 1.0)
                fadingBlocks_.clear();
        });
    }

    void invalidateCache()
    {
        lastBlockCount_ = -1;
    }

    void update(const FormattingRanges &ranges, const QColor &markerColor,
                const QColor &linkColor, bool darkMode, bool readingMode)
    {
        const auto baseFont = document()->defaultFont();
        const qreal documentMargin = document()->documentMargin();
        const int blockCount = document()->blockCount();
        const bool sameData = blockCount == lastBlockCount_
                              && matches(ranges.headings, headings_)
                              && matches(ranges.list_blocks, listBlocks_)
                              && matches(ranges.tables, tables_)
                              && matches(ranges.media, media_)
                              && matches(ranges.code_blocks, codeBlocks_)
                              && matches(ranges.syntax_tokens, syntaxTokens_)
                              && matches(ranges.inline_code, inlineCode_)
                              && matches(ranges.inline_math, inlineMath_)
                              && matches(ranges.math_source, mathSource_)
                              && matches(ranges.math_tokens, mathTokens_)
                              && matches(ranges.table_pipes, tablePipes_)
                              && matches(ranges.bold, bold_)
                              && matches(ranges.italic, italic_)
                              && matches(ranges.highlight, highlight_)
                              && matches(ranges.strikethrough, strikethrough_)
                              && matches(ranges.checked_tasks, checkedTasks_)
                              && matches(ranges.links, links_)
                              && matches(ranges.broken_links, brokenLinks_)
                              && matches(ranges.revealed, revealed_)
                              && matches(ranges.hidden, hidden_)
                              && matches(ranges.collapsed_ranges, collapsedRanges_)
                              && matches(ranges.quotes, quotes_)
                              && markerColor == markerColor_
                              && linkColor == linkColor_
                              && darkMode == darkMode_
                              && readingMode == readingMode_
                              && baseFont == baseFont_
                              && documentMargin == documentMargin_;
        if (sameData)
            return;

        if (baseFont != baseFont_ || readingMode != readingMode_)
            spacerFontCache_.clear();

        headings_.assign(ranges.headings.begin(), ranges.headings.end());
        listBlocks_.assign(ranges.list_blocks.begin(), ranges.list_blocks.end());
        tables_.assign(ranges.tables.begin(), ranges.tables.end());
        media_.assign(ranges.media.begin(), ranges.media.end());
        codeBlocks_.assign(ranges.code_blocks.begin(), ranges.code_blocks.end());
        syntaxTokens_.assign(ranges.syntax_tokens.begin(), ranges.syntax_tokens.end());
        inlineCode_.assign(ranges.inline_code.begin(), ranges.inline_code.end());
        inlineMath_.assign(ranges.inline_math.begin(), ranges.inline_math.end());
        mathSource_.assign(ranges.math_source.begin(), ranges.math_source.end());
        mathTokens_.assign(ranges.math_tokens.begin(), ranges.math_tokens.end());
        tablePipes_.assign(ranges.table_pipes.begin(), ranges.table_pipes.end());
        bold_.assign(ranges.bold.begin(), ranges.bold.end());
        italic_.assign(ranges.italic.begin(), ranges.italic.end());
        highlight_.assign(ranges.highlight.begin(), ranges.highlight.end());
        strikethrough_.assign(ranges.strikethrough.begin(), ranges.strikethrough.end());
        checkedTasks_.assign(ranges.checked_tasks.begin(), ranges.checked_tasks.end());
        links_.assign(ranges.links.begin(), ranges.links.end());
        brokenLinks_.assign(ranges.broken_links.begin(), ranges.broken_links.end());
        revealed_.assign(ranges.revealed.begin(), ranges.revealed.end());
        hidden_.assign(ranges.hidden.begin(), ranges.hidden.end());
        collapsedRanges_.assign(ranges.collapsed_ranges.begin(), ranges.collapsed_ranges.end());
        quotes_.assign(ranges.quotes.begin(), ranges.quotes.end());
        markerColor_ = markerColor;
        linkColor_ = linkColor;
        darkMode_ = darkMode;
        readingMode_ = readingMode;
        baseFont_ = baseFont;
        documentMargin_ = documentMargin;
        lastBlockCount_ = blockCount;

        applyBlockFormats();
        rehighlight();
    }

    void setParagraphFocus(int start, int end, const QColor &textColor)
    {
        const auto first = start >= 0 ? document()->findBlock(start) : QTextBlock();
        const auto last = end >= 0 ? document()->findBlock(end) : QTextBlock();
        const bool colorChanged = focusTextColor_ != textColor;
        focusTextColor_ = textColor;
        if (first == focusFirst_ && last == focusLast_) {
            if (colorChanged && (first.isValid() || !fadingBlocks_.empty()))
                rehighlight();
            return;
        }

        // Retarget each changed block from the opacity it currently displays.
        focusFade_.stop();
        fadingBlocks_.clear();
        for (auto block = document()->begin(); block.isValid(); block = block.next()) {
            const auto from = focusOpacity(block);
            const auto to = targetOpacity(block, first, last);
            if (from != to) {
                block.setUserData(new FocusFade(from, to));
                fadingBlocks_.push_back(block);
            } else if (block.userData()) {
                block.setUserData(nullptr);
            }
        }
        focusFirst_ = first;
        focusLast_ = last;
        focusProgress_ = 0.0;
        if (colorChanged)
            rehighlight();
        if (!fadingBlocks_.empty())
            focusFade_.start();
    }

    void setSearchHighlights(rust::Slice<const std::int32_t> matchRanges,
                             rust::Slice<const std::int32_t> activeRanges,
                             const QColor &matchBackground,
                             const QColor &activeBackground,
                             const QColor &activeForeground)
    {
        const bool matchesSame = matches(matchRanges, searchMatches_)
                                 && matchBackground == searchMatchBg_;
        const bool activeSame = matches(activeRanges, activeSearchMatches_)
                                && activeBackground == activeSearchBg_
                                && activeForeground == activeSearchFg_;
        if (matchesSame && activeSame)
            return;

        std::vector<std::int32_t> oldMatches;
        std::vector<std::int32_t> oldActive;
        if (!matchesSame) {
            oldMatches = std::move(searchMatches_);
            searchMatches_.assign(matchRanges.begin(), matchRanges.end());
            searchMatchBg_ = matchBackground;
        }
        if (!activeSame) {
            oldActive = std::move(activeSearchMatches_);
            activeSearchMatches_.assign(activeRanges.begin(), activeRanges.end());
            activeSearchBg_ = activeBackground;
            activeSearchFg_ = activeForeground;
        }

        auto *doc = document();
        if (!doc)
            return;

        constexpr std::size_t kMaxIncrementalBlocks = 64;
        std::unordered_set<int> dirtyBlocks;
        bool fullRehighlight = false;
        const auto markRanges = [&](const std::vector<std::int32_t> &ranges) {
            if (fullRehighlight)
                return;
            const int docLen = std::max(0, doc->characterCount() - 1);
            for (std::size_t i = 0; i + 1 < ranges.size(); i += 2) {
                const int start = std::clamp(ranges[i], 0, docLen);
                const int end = std::clamp(ranges[i + 1], start, docLen);
                QTextBlock block = doc->findBlock(start);
                while (block.isValid() && block.position() <= end) {
                    dirtyBlocks.insert(block.blockNumber());
                    if (dirtyBlocks.size() > kMaxIncrementalBlocks) {
                        fullRehighlight = true;
                        return;
                    }
                    if (block.position() + block.length() > end)
                        break;
                    block = block.next();
                }
            }
        };

        if (!matchesSame) {
            markRanges(oldMatches);
            markRanges(searchMatches_);
        }
        if (!activeSame) {
            markRanges(oldActive);
            markRanges(activeSearchMatches_);
        }

        if (fullRehighlight) {
            rehighlight();
        } else {
            for (int blockNum : dirtyBlocks) {
                QTextBlock block = doc->findBlockByNumber(blockNum);
                if (block.isValid() && block.isVisible())
                    rehighlightBlock(block);
            }
        }
    }

protected:
    void highlightBlock(const QString &text) override
    {
        if (!currentBlock().isVisible())
            return;

        const int blockStart = currentBlock().position();
        const int length = text.size();
        highlightMarkdown(blockStart, length);
        const auto opacity = focusOpacity(currentBlock());
        if (opacity < 1.0)
            dimBlock(length, opacity);
    }

private:
    struct FocusFade : QTextBlockUserData {
        FocusFade(qreal from, qreal to) : from(from), to(to) {}
        qreal from;
        qreal to;
    };

    // Keep ranges on the text they describe until the next update() replaces them. Stale
    // offsets could style edited text as part of a neighboring table or image.
    void shiftRanges(int position, int removed, int added)
    {
        // Format-only changes report equal lengths.
        if (removed == added)
            return;
        const int removedEnd = position + removed;
        const auto shiftStart = [&](std::int32_t &offset) {
            if (offset < position || (offset == position && removed > 0))
                return;
            offset = offset >= removedEnd ? offset + added - removed : position + added;
        };
        const auto shiftEnd = [&](std::int32_t &offset) {
            if (offset <= position)
                return;
            offset = offset >= removedEnd ? offset + added - removed : position;
        };
        for (auto *ranges : {&inlineCode_, &mathSource_, &tablePipes_, &bold_, &italic_, &highlight_,
                             &strikethrough_, &checkedTasks_, &links_, &brokenLinks_, &revealed_,
                             &hidden_, &collapsedRanges_, &quotes_, &searchMatches_, &activeSearchMatches_}) {
            for (std::size_t i = 0; i + 1 < ranges->size(); i += 2) {
                auto &start = (*ranges)[i];
                auto &end = (*ranges)[i + 1];
                shiftStart(start);
                shiftEnd(end);
                end = std::max(start, end);
            }
        }
        // Drop blocks whose source was removed.
        const auto shiftAll = [&](auto &items) {
            for (auto &item : items) {
                shiftStart(item.start);
                shiftEnd(item.end);
            }
            items.erase(std::remove_if(items.begin(), items.end(),
                                       [](const auto &item) { return item.end <= item.start; }),
                        items.end());
        };
        for (auto &item : listBlocks_)
            shiftStart(item.separator_pos);
        for (auto &table : tables_) {
            shiftStart(table.header_start);
            shiftEnd(table.header_end);
            shiftStart(table.delimiter_start);
            shiftEnd(table.delimiter_end);
        }
        for (auto &block : codeBlocks_) {
            shiftStart(block.opening_start);
            shiftEnd(block.opening_end);
            shiftStart(block.closing_start);
            shiftEnd(block.closing_end);
        }
        shiftAll(headings_);
        shiftAll(listBlocks_);
        shiftAll(tables_);
        shiftAll(media_);
        shiftAll(codeBlocks_);
        shiftAll(syntaxTokens_);
        shiftAll(inlineMath_);
        shiftAll(mathTokens_);
        // Edited blocks can inherit margins, so the next update must run in full.
        invalidateCache();
    }

    static qreal targetOpacity(const QTextBlock &block, const QTextBlock &first, const QTextBlock &last)
    {
        return first.isValid() && (block.position() < first.position() || block.position() > last.position())
            ? 0.3 : 1.0;
    }

    qreal focusOpacity(const QTextBlock &block) const
    {
        if (const auto *fade = static_cast<FocusFade *>(block.userData()))
            return fade->from + (fade->to - fade->from) * focusProgress_;
        return targetOpacity(block, focusFirst_, focusLast_);
    }

    void dimBlock(int length, qreal opacity)
    {
        const auto dimmed = [opacity](QColor color) {
            color.setAlphaF(color.alphaF() * opacity);
            return color;
        };
        for (int position = 0; position < length; ++position) {
            auto styled = format(position);
            const auto ink = styled.hasProperty(QTextFormat::ForegroundBrush)
                ? styled.foreground().color() : focusTextColor_;
            styled.setForeground(dimmed(ink));
            if (styled.hasProperty(QTextFormat::BackgroundBrush))
                styled.setBackground(dimmed(styled.background().color()));
            setFormat(position, 1, styled);
        }
    }

    void highlightMarkdown(int blockStart, int length)
    {
        // Inactive tables are covered by the rendered table overlay; keep their
        // underlying blocks transparent and sized to the overlay's exact height.
        if (formatInactiveTableBlock(blockStart, length))
            return;

        // Collapsed media blocks reserve the preview height via a transparent spacer
        // glyph (with top/bottom padding applied on the block format).
        if (formatCollapsedMediaBlock(blockStart, length))
            return;

        // Fenced code blocks use monospace + semantic syntax highlighting and hide
        // inactive opening/closing fences inside a card drawn behind the text layer.
        if (formatCodeBlock(blockStart, length))
            return;

        formatHeadings(length);
        formatActiveTables(blockStart, length);

        if (!inlineCode_.empty()) {
            QTextCharFormat inlineCode;
            inlineCode.setFontFamilies(codeFont().families());
            mergeStyle(inlineCode_, length, inlineCode);
        }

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

        QTextCharFormat checkedTask;
        checkedTask.setForeground(markerColor_);
        checkedTask.setFontStrikeOut(true);
        mergeStyle(checkedTasks_, length, checkedTask);

        QTextCharFormat link;
        link.setForeground(linkColor_);
        link.setFontUnderline(true);
        mergeStyle(links_, length, link);

        if (!brokenLinks_.empty()) {
            const QColor brokenColor = darkMode_ ? QColor(QStringLiteral("#fbbf24"))
                                                 : QColor(QStringLiteral("#d97706"));
            QTextCharFormat brokenLink;
            brokenLink.setForeground(brokenColor);
            brokenLink.setUnderlineStyle(QTextCharFormat::DashUnderline);
            brokenLink.setUnderlineColor(brokenColor);
            mergeStyle(brokenLinks_, length, brokenLink);
        }

        formatMathSource(blockStart, length);

        QTextCharFormat revealed;
        revealed.setForeground(markerColor_);
        mergeStyle(tablePipes_, length, revealed);
        mergeStyle(revealed_, length, revealed);

        applySearchHighlights(length);

        const auto hidden = hiddenCharFormat();
        forEachRange(hidden_, length, [&](int start, int end) {
            setFormat(start, end - start, hidden);
        });

        // Keep the trailing separator space of rendered list prefixes at baseFont_
        // height so empty list items keep normal line height, baseline, and caret height.
        const auto hiddenSeparator = hiddenLineHeightCharFormat();
        const int blockEnd = blockStart + length;
        for (const auto &listBlock : listBlocks_) {
            if (listBlock.separator_pos >= blockStart && listBlock.separator_pos < blockEnd) {
                setFormat(listBlock.separator_pos - blockStart, 1, hiddenSeparator);
            }
        }
        // Likewise for quote lines with nothing after their markers.
        if (length > 0 && coversLine(quotes_, blockStart, blockEnd)
            && coversLine(hidden_, blockStart, blockEnd)) {
            setFormat(length - 1, 1, hiddenSeparator);
        }
        formatInlineMath(blockStart, length);
    }

    template <typename T>
    static bool matches(rust::Slice<const T> incoming, const std::vector<T> &stored)
    {
        return std::equal(incoming.begin(), incoming.end(), stored.begin(), stored.end());
    }

    static bool coversLine(const std::vector<std::int32_t> &ranges, int start, int end)
    {
        for (std::size_t i = 0; i + 1 < ranges.size(); i += 2) {
            if (ranges[i] <= start && end <= ranges[i + 1])
                return true;
        }
        return false;
    }

    bool isBlockCollapsed(const QTextBlock &block, int docLen) const
    {
        if (collapsedRanges_.empty())
            return false;
        const int pos = block.position();
        for (std::size_t i = 0; i + 1 < collapsedRanges_.size(); i += 2) {
            const int start = collapsedRanges_[i];
            const int end = collapsedRanges_[i + 1];
            if ((pos >= start && pos < end)
                || (end >= docLen && pos >= docLen && pos > start)) {
                return true;
            }
        }
        return false;
    }

    void applyBlockFormats()
    {
        auto *doc = document();
        if (!doc)
            return;

        auto *undoController = ensureUndoController(doc);
        auto guard = undoController->suppress();

        const int docLen = static_cast<int>(doc->toRawText().size());
        int lastVisibleBlockNumber = -1;
        for (QTextBlock b = doc->lastBlock(); b.isValid(); b = b.previous()) {
            if (!isBlockCollapsed(b, docLen)) {
                lastVisibleBlockNumber = b.blockNumber();
                break;
            }
        }
        std::unordered_map<int, qreal> desiredTopMargins;
        std::unordered_map<int, qreal> desiredBottomMargins;
        std::unordered_map<int, qreal> desiredLeftMargins;
        std::unordered_map<int, qreal> desiredRightMargins;
        std::unordered_map<int, qreal> desiredTextIndents;
        std::unordered_set<int> codeBodyBlocks;
        qreal tailMargin = 0.0;

        for (const auto &heading : headings_) {
            const QTextBlock block = doc->findBlock(heading.start);
            if (!block.isValid())
                continue;
            const int blockNum = block.blockNumber();
            if (blockNum > 0 && heading.top_margin > 0) {
                desiredTopMargins[blockNum] =
                    std::max(desiredTopMargins[blockNum], static_cast<qreal>(heading.top_margin));
            }
            if (heading.bottom_margin > 0) {
                const qreal margin = static_cast<qreal>(heading.bottom_margin);
                if (blockNum == lastVisibleBlockNumber) {
                    tailMargin = std::max(tailMargin, margin);
                } else {
                    desiredBottomMargins[blockNum] = std::max(desiredBottomMargins[blockNum], margin);
                }
            }
        }

        for (const auto &item : media_) {
            const QTextBlock firstBlock = doc->findBlock(item.start);
            const QTextBlock lastBlock = doc->findBlock(std::max(item.start, item.end - 1));
            if (firstBlock.isValid() && item.top_margin > 0) {
                const int firstBlockNum = firstBlock.blockNumber();
                if (firstBlockNum > 0) {
                    desiredTopMargins[firstBlockNum] =
                        std::max(desiredTopMargins[firstBlockNum], static_cast<qreal>(item.top_margin));
                }
            }
            if (lastBlock.isValid() && item.bottom_margin > 0) {
                const int lastBlockNum = lastBlock.blockNumber();
                const qreal margin = static_cast<qreal>(item.bottom_margin);
                if (lastBlockNum == lastVisibleBlockNumber) {
                    tailMargin = std::max(tailMargin, margin);
                } else {
                    desiredBottomMargins[lastBlockNum] =
                        std::max(desiredBottomMargins[lastBlockNum], margin);
                }
            }
        }

        for (const auto &cb : codeBlocks_) {
            const QTextBlock firstBlock = doc->findBlock(cb.opening_start);
            const QTextBlock lastBlock = doc->findBlock(std::max(cb.start, cb.end - 1));
            if (!firstBlock.isValid() || !lastBlock.isValid())
                continue;
            const int firstNum = firstBlock.blockNumber();
            const int lastNum = lastBlock.blockNumber();
            const int bodyEndNum = (cb.closing_start >= 0) ? (lastNum - 1) : lastNum;
            for (int b = firstNum + 1; b <= bodyEndNum; ++b) {
                codeBodyBlocks.insert(b);
            }
            if (!cb.has_card)
                continue;
            for (int b = firstNum; b <= lastNum; ++b) {
                desiredLeftMargins[b] = std::max(desiredLeftMargins[b], 12.0);
                desiredRightMargins[b] = std::max(desiredRightMargins[b], 12.0);
            }
            // Reserve 30px header bar + 4px top inner gap (+ 8px outer gap when not first block).
            const qreal topReserve = (firstNum == 0) ? 34.0 : 42.0;
            desiredTopMargins[firstNum] = std::max(desiredTopMargins[firstNum], topReserve);
            if (!cb.opening_active && firstNum < lastNum) {
                desiredBottomMargins[firstNum] = std::max(desiredBottomMargins[firstNum], 4.0);
            }
            const qreal bottomMargin = (cb.closing_start >= 0 && !cb.closing_active) ? 8.0 : 16.0;
            if (lastNum == lastVisibleBlockNumber) {
                tailMargin = std::max(tailMargin, bottomMargin);
            } else {
                desiredBottomMargins[lastNum] = std::max(desiredBottomMargins[lastNum], bottomMargin);
            }
        }

        const qreal separatorAdvance = measureSpaceAdvance(hiddenLineHeightCharFormat().font());
        for (const auto &listBlock : listBlocks_) {
            const QTextBlock block = doc->findBlock(listBlock.start);
            if (!block.isValid())
                continue;
            const int blockNum = block.blockNumber();
            if (listBlock.left_margin > 0) {
                desiredLeftMargins[blockNum] = static_cast<qreal>(listBlock.left_margin);
            }
            if (listBlock.separator_pos >= 0 && separatorAdvance > 0.0) {
                desiredTextIndents[blockNum] = -separatorAdvance;
            }
        }

        // Each level of quoting makes room for its bar, drawn by NoteTabView.qml.
        constexpr qreal kQuoteIndent = 14.0;
        for (std::size_t i = 0; i + 1 < quotes_.size(); i += 2) {
            for (QTextBlock block = doc->findBlock(quotes_[i]);
                 block.isValid() && block.position() <= quotes_[i + 1]; block = block.next()) {
                desiredLeftMargins[block.blockNumber()] += kQuoteIndent;
            }
        }

        constexpr int kCodeBodyCharProp = QTextFormat::UserProperty + 101;
        QTextCharFormat desiredCodeCharFmt;
        desiredCodeCharFmt.setFont(codeFont());
        desiredCodeCharFmt.setProperty(kCodeBodyCharProp, true);

        bool visibilityChanged = false;
        int dirtyStart = doc->characterCount();

        // Scan blocks so block visibility, margins, and code-body baseline font stay synchronized.
        for (QTextBlock block = doc->begin(); block.isValid(); block = block.next()) {
            const bool targetVisible = !isBlockCollapsed(block, docLen);
            if (block.isVisible() != targetVisible) {
                block.setVisible(targetVisible);
                visibilityChanged = true;
                dirtyStart = std::min(dirtyStart, block.position());
            }

            const int blockNum = block.blockNumber();
            const bool isCodeBody = targetVisible && codeBodyBlocks.count(blockNum) > 0;
            const QTextCharFormat currentCharFmt = block.charFormat();
            if (isCodeBody) {
                if (!currentCharFmt.boolProperty(kCodeBodyCharProp)
                    || currentCharFmt.font() != desiredCodeCharFmt.font()) {
                    QTextCursor cursor(block);
                    cursor.setBlockCharFormat(desiredCodeCharFmt);
                }
            } else if (currentCharFmt.boolProperty(kCodeBodyCharProp)) {
                QTextCursor cursor(block);
                cursor.setBlockCharFormat(QTextCharFormat{});
                if (block.length() > 1) {
                    cursor.setPosition(block.position());
                    cursor.setPosition(block.position() + block.length() - 1, QTextCursor::KeepAnchor);
                    cursor.setCharFormat(QTextCharFormat{});
                }
            }
            const auto topIt = desiredTopMargins.find(blockNum);
            const qreal targetTop = (targetVisible && topIt != desiredTopMargins.end()) ? topIt->second : 0.0;

            const auto bottomIt = desiredBottomMargins.find(blockNum);
            const qreal targetBottom = (targetVisible && bottomIt != desiredBottomMargins.end()) ? bottomIt->second : 0.0;

            const auto leftIt = desiredLeftMargins.find(blockNum);
            const qreal targetLeft = (targetVisible && leftIt != desiredLeftMargins.end()) ? leftIt->second : 0.0;

            const auto rightIt = desiredRightMargins.find(blockNum);
            const qreal targetRight = (targetVisible && rightIt != desiredRightMargins.end()) ? rightIt->second : 0.0;

            const auto indentIt = desiredTextIndents.find(blockNum);
            const qreal targetIndent = (targetVisible && indentIt != desiredTextIndents.end()) ? indentIt->second : 0.0;

            const QTextBlockFormat currentFmt = block.blockFormat();
            const bool topDiff = !qFuzzyCompare(currentFmt.topMargin() + 1.0, targetTop + 1.0);
            const bool bottomDiff = !qFuzzyCompare(currentFmt.bottomMargin() + 1.0, targetBottom + 1.0);
            const bool leftDiff = !qFuzzyCompare(currentFmt.leftMargin() + 1.0, targetLeft + 1.0);
            const bool rightDiff = !qFuzzyCompare(currentFmt.rightMargin() + 1.0, targetRight + 1.0);
            const bool indentDiff = !qFuzzyCompare(currentFmt.textIndent() + 1.0, targetIndent + 1.0);

            if (topDiff || bottomDiff || leftDiff || rightDiff || indentDiff) {
                QTextCursor cursor(block);
                QTextBlockFormat fmt = currentFmt;
                fmt.setTopMargin(targetTop);
                fmt.setBottomMargin(targetBottom);
                fmt.setLeftMargin(targetLeft);
                fmt.setRightMargin(targetRight);
                fmt.setTextIndent(targetIndent);
                cursor.setBlockFormat(fmt);
            }
        }

        // QTextDocumentLayout does not include the last block's bottomMargin in
        // documentSize().height(), so reserve tail margin on rootFrame.
        const qreal desiredRootBottom = documentMargin_ + tailMargin;
        if (auto *root = doc->rootFrame()) {
            QTextFrameFormat rf = root->frameFormat();
            if (!qFuzzyCompare(rf.bottomMargin() + 1.0, desiredRootBottom + 1.0)) {
                rf.setBottomMargin(desiredRootBottom);
                root->setFrameFormat(rf);
            }
        }

        if (visibilityChanged) {
            const int totalChars = std::max(1, doc->characterCount());
            const int clampedStart = std::clamp(dirtyStart, 0, totalChars - 1);
            doc->markContentsDirty(clampedStart, std::max(1, totalChars - clampedStart));
            // Trigger QQuickTextEdit's cached contentHeight/implicitHeight update:
            // markContentsDirty updates QTextDocumentLayout but does not always
            // notify QQuickTextEdit to recompute contentHeight on its own.
            const QTextBlock firstBlock = doc->begin();
            if (firstBlock.isValid()) {
                QTextCursor cursor(firstBlock);
                cursor.setBlockFormat(firstBlock.blockFormat());
            }
        }
    }

    QFont hiddenSyntaxFont(bool hideDuringSelection = false) const
    {
        if (!readingMode_ && !hideDuringSelection)
            return baseFont_;

        // Qt Quick paints selected glyphs with the selection foreground, even
        // if the highlighter made them transparent. Use an outline-free font
        // for markers and block spacers so selection can't expose raw syntax.
        const auto &family = hiddenSyntaxFamily();
        QFont font = baseFont_;
        if (!family.isEmpty()) {
            font.setFamily(family);
            font.setStyleStrategy(QFont::NoFontMerging);
        }
        return font;
    }

    QTextCharFormat hiddenCharFormat(bool hideDuringSelection = false) const
    {
        QTextCharFormat hidden;
        hidden.setForeground(Qt::transparent);
        // Keep the actual source characters in the document for native undo
        // and input methods, while minimizing the space used by their glyphs.
        QFont markerFont = hiddenSyntaxFont(hideDuringSelection);
        markerFont.setPixelSize(1);
        markerFont.setLetterSpacing(QFont::PercentageSpacing, 1);
        hidden.setFont(markerFont);
        return hidden;
    }

    void formatInlineMath(int blockStart, int length)
    {
        const auto first = std::lower_bound(inlineMath_.begin(), inlineMath_.end(), blockStart,
            [](const InlineMathFormat &math, int pos) { return math.start < pos; });
        for (auto it = first; it != inlineMath_.end() && it->end <= blockStart + length; ++it) {
            const int start = it->start - blockStart;
            auto hidden = hiddenCharFormat(true);
            setFormat(start + 1, it->end - it->start - 1, hidden);

            // The first dollar reserves the SVG's advance without changing the source buffer.
            auto font = hiddenSyntaxFont(true);
            const QFontMetricsF baseMetrics(font);
            const qreal scale = std::max({1.0, it->ascent / std::max(1.0, baseMetrics.ascent()),
                it->descent / std::max(1.0, baseMetrics.descent())});
            if (scale > 1.0) {
                if (font.pixelSize() > 0)
                    font.setPixelSize(std::ceil(font.pixelSize() * scale));
                else
                    font.setPointSizeF(std::ceil(font.pointSizeF() * scale));
            }
            const qreal glyphAdvance = QFontMetricsF(font).horizontalAdvance(u'$');
            font.setLetterSpacing(QFont::AbsoluteSpacing, it->width - glyphAdvance);
            hidden.setFont(font);
            setFormat(start, 1, hidden);
        }
    }

    QTextCharFormat hiddenLineHeightCharFormat() const
    {
        QTextCharFormat hidden;
        hidden.setForeground(Qt::transparent);
        QFont markerFont = hiddenSyntaxFont();
        markerFont.setLetterSpacing(QFont::PercentageSpacing, 1);
        markerFont.setStretch(1);
        hidden.setFont(markerFont);
        return hidden;
    }

    static qreal measureSpaceAdvance(const QFont &font)
    {
        QTextLayout probe(QStringLiteral(" "), font);
        probe.beginLayout();
        QTextLine line = probe.createLine();
        probe.endLayout();
        return line.isValid() ? line.cursorToX(1) : 0.0;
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

    QFont codeFont() const
    {
        QFont mono = QFontDatabase::systemFont(QFontDatabase::FixedFont);
        if (baseFont_.pixelSize() > 0)
            mono.setPixelSize(std::max(10, baseFont_.pixelSize() - 1));
        else if (baseFont_.pointSizeF() > 0)
            mono.setPointSizeF(std::max(9.0, baseFont_.pointSizeF() * 0.92));
        return mono;
    }


    void formatMathSource(int blockStart, int length)
    {
        if (mathSource_.empty())
            return;
        QTextCharFormat sourceFont;
        sourceFont.setFontFamilies(fixedFont().families());
        sourceFont.setFontFixedPitch(true);
        sourceFont.setFontStyleHint(QFont::Monospace);
        mergeStyle(mathSource_, length, sourceFont);

        const int blockEnd = blockStart + length;
        auto it = std::lower_bound(mathTokens_.begin(), mathTokens_.end(), blockStart,
            [](const SyntaxHighlightSpan &token, int pos) { return token.end <= pos; });
        for (; it != mathTokens_.end() && it->start < blockEnd; ++it) {
            const int start = std::max(blockStart, it->start) - blockStart;
            const int end = std::min(blockEnd, it->end) - blockStart;
            auto styled = format(start);
            styled.merge(syntaxStyle(it->kind, darkMode_, markerColor_));
            setFormat(start, end - start, styled);
        }
    }

    bool formatCodeBlock(int blockStart, int length)
    {
        if (codeBlocks_.empty())
            return false;
        const int currentNumber = currentBlock().blockNumber();
        for (const auto &cb : codeBlocks_) {
            const QTextBlock firstBlock = document()->findBlock(cb.opening_start);
            const QTextBlock lastBlock = document()->findBlock(std::max(cb.start, cb.end - 1));
            if (!firstBlock.isValid() || !lastBlock.isValid())
                continue;

            const int firstNum = firstBlock.blockNumber();
            const int lastNum = lastBlock.blockNumber();
            if (currentNumber < firstNum || currentNumber > lastNum)
                continue;

            const QFont mono = codeFont();
            if (currentNumber == firstNum) {
                if (length > 0) {
                    if (cb.opening_active) {
                        QTextCharFormat fenceFmt;
                        fenceFmt.setFont(mono);
                        fenceFmt.setForeground(markerColor_);
                        setFormat(0, length, fenceFmt);
                        applySearchHighlights(length);
                    } else {
                        setFormat(0, length, hiddenCharFormat());
                    }
                }
                return true;
            }

            if (cb.closing_start >= 0 && currentNumber == lastNum) {
                if (length > 0) {
                    if (cb.closing_active) {
                        QTextCharFormat fenceFmt;
                        fenceFmt.setFont(mono);
                        fenceFmt.setForeground(markerColor_);
                        setFormat(0, length, fenceFmt);
                        applySearchHighlights(length);
                    } else {
                        QTextCharFormat spacer;
                        spacer.setForeground(Qt::transparent);
                        spacer.setFont(spacerFontForHeight(10));
                        setFormat(0, 1, spacer);
                        if (length > 1)
                            setFormat(1, length - 1, hiddenCharFormat());
                    }
                }
                return true;
            }

            if (length > 0) {
                QTextCharFormat baseCodeFmt;
                baseCodeFmt.setFont(mono);
                setFormat(0, length, baseCodeFmt);

                const int blockEnd = blockStart + length;
                auto it = std::lower_bound(
                    syntaxTokens_.begin(), syntaxTokens_.end(), blockStart,
                    [](const SyntaxHighlightSpan &tok, int pos) { return tok.end <= pos; });
                for (; it != syntaxTokens_.end() && it->start < blockEnd; ++it) {
                    const int s = std::max(blockStart, it->start);
                    const int e = std::min(blockEnd, it->end);
                    if (s < e) {
                        auto styled = baseCodeFmt;
                        styled.merge(syntaxStyle(it->kind, darkMode_, markerColor_));
                        setFormat(s - blockStart, e - s, styled);
                    }
                }
                applySearchHighlights(length);
            }
            return true;
        }
        return false;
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

        QFont font = hiddenSyntaxFont();
        font.setLetterSpacing(QFont::PercentageSpacing, 1);
        font.setStretch(1);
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

    bool formatCollapsedMediaBlock(int blockStart, int length)
    {
        const int blockEnd = blockStart + length;
        for (const auto &item : media_) {
            if (item.active || item.reserved_height <= 0)
                continue;
            if (blockEnd < item.start || blockStart > item.end)
                continue;

            const QTextBlock firstBlock = document()->findBlock(item.start);
            const QTextBlock lastBlock = document()->findBlock(std::max(item.start, item.end - 1));
            if (!firstBlock.isValid() || !lastBlock.isValid())
                continue;

            const int currentNumber = currentBlock().blockNumber();
            if (currentNumber < firstBlock.blockNumber() || currentNumber > lastBlock.blockNumber())
                continue;

            if (length > 0) {
                if (currentNumber == firstBlock.blockNumber()) {
                    QTextCharFormat spacer;
                    spacer.setForeground(Qt::transparent);
                    spacer.setFont(spacerFontForHeight(item.reserved_height));
                    setFormat(0, 1, spacer);
                    if (length > 1)
                        setFormat(1, length - 1, hiddenCharFormat());
                } else {
                    setFormat(0, length, hiddenCharFormat());
                }
            }
            return true;
        }
        return false;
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

            const int levelIdx = std::clamp<int>(heading.level, 1, 6) - 1;
            const qreal scale = scales[levelIdx];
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

    void applySearchHighlights(int length)
    {
        if (searchMatches_.empty() && activeSearchMatches_.empty())
            return;
        if (!searchMatches_.empty() && searchMatchBg_.isValid()) {
            QTextCharFormat matchFmt;
            matchFmt.setBackground(searchMatchBg_);
            mergeSortedRanges(searchMatches_, length, matchFmt);
        }
        if (!activeSearchMatches_.empty() && activeSearchBg_.isValid()) {
            QTextCharFormat activeFmt;
            activeFmt.setBackground(activeSearchBg_);
            if (activeSearchFg_.isValid())
                activeFmt.setForeground(activeSearchFg_);
            mergeSortedRanges(activeSearchMatches_, length, activeFmt);
        }
    }

    void mergeSortedRanges(const std::vector<std::int32_t> &ranges, int length,
                           const QTextCharFormat &style)
    {
        const std::size_t pairCount = ranges.size() / 2;
        if (pairCount == 0)
            return;
        const int blockStart = currentBlock().position();
        const int blockEnd = blockStart + length;
        std::size_t lo = 0;
        std::size_t hi = pairCount;
        while (lo < hi) {
            const std::size_t mid = lo + (hi - lo) / 2;
            if (ranges[mid * 2 + 1] <= blockStart)
                lo = mid + 1;
            else
                hi = mid;
        }
        for (std::size_t idx = lo; idx < pairCount; ++idx) {
            const int rStart = ranges[idx * 2];
            if (rStart >= blockEnd)
                break;
            const int rEnd = ranges[idx * 2 + 1];
            const int start = std::max(blockStart, rStart) - blockStart;
            const int end = std::min(blockEnd, rEnd) - blockStart;
            for (int position = start; position < end; ++position) {
                auto combined = format(position);
                combined.merge(style);
                setFormat(position, 1, combined);
            }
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
    std::vector<ListBlockFormat> listBlocks_;
    std::vector<TableBlockFormat> tables_;
    std::vector<MediaBlockFormat> media_;
    std::vector<CodeBlockFormat> codeBlocks_;
    std::vector<SyntaxHighlightSpan> syntaxTokens_;
    std::vector<std::int32_t> inlineCode_;
    std::vector<InlineMathFormat> inlineMath_;
    std::vector<std::int32_t> mathSource_;
    std::vector<SyntaxHighlightSpan> mathTokens_;
    std::vector<std::int32_t> tablePipes_;
    std::vector<std::int32_t> bold_;
    std::vector<std::int32_t> italic_;
    std::vector<std::int32_t> highlight_;
    std::vector<std::int32_t> strikethrough_;
    std::vector<std::int32_t> checkedTasks_;
    std::vector<std::int32_t> links_;
    std::vector<std::int32_t> brokenLinks_;
    std::vector<std::int32_t> revealed_;
    std::vector<std::int32_t> hidden_;
    // One pair per blockquote; nested quotes overlap the ones around them.
    std::vector<std::int32_t> quotes_;
    std::vector<std::int32_t> collapsedRanges_;
    std::vector<std::int32_t> searchMatches_;
    std::vector<std::int32_t> activeSearchMatches_;
    QColor searchMatchBg_;
    QColor activeSearchBg_;
    QColor activeSearchFg_;
    std::unordered_map<int, QFont> spacerFontCache_;
    QColor markerColor_;
    QColor linkColor_;
    QColor focusTextColor_;
    QTextBlock focusFirst_;
    QTextBlock focusLast_;
    QVariantAnimation focusFade_;
    std::vector<QTextBlock> fadingBlocks_;
    qreal focusProgress_ = 0.0;
    bool darkMode_ = false;
    bool readingMode_ = false;
    QFont baseFont_;
    qreal documentMargin_ = 0;
    int lastBlockCount_ = -1;
};

MarkdownHighlighter *markdownHighlighter(QTextDocument *document)
{
    for (auto *child : document->children()) {
        if (auto *highlighter = dynamic_cast<MarkdownHighlighter *>(child))
            return highlighter;
    }
    return new MarkdownHighlighter(document);
}
} // namespace

QString noteText(const QVariant &document)
{
    return rawDocumentText(editorDocument(document));
}

QString readSnapshotMetadata(const QString &path)
{
    QImageReader reader(path, "png");
    const QSize size = reader.size();
    if (!size.isValid() || size.width() > 1024 || size.height() > 1024)
        return {};
    return reader.text(QStringLiteral("HappyNotes"));
}

QByteArray encodeSnapshot(const QImage &image, const QString &metadata,
                          std::int32_t width, std::int32_t height, double cornerRadius)
{
    const QSize size(width, height);
    QImage snapshot = image.size() == size
        ? image : image.scaled(size, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
    if (cornerRadius > 0 && !snapshot.isNull()) {
        QImage page(size, QImage::Format_ARGB32_Premultiplied);
        page.fill(Qt::transparent);
        const qreal radius = std::min({cornerRadius, width / 2.0, height / 2.0});
        QPainterPath outline;
        outline.addRoundedRect(QRectF(0, 0, width, height), radius, radius);
        QPainter painter(&page);
        painter.setRenderHint(QPainter::Antialiasing);
        painter.fillPath(outline, Qt::white);
        painter.setCompositionMode(QPainter::CompositionMode_SourceIn);
        // Draw the full raster once, regardless of the capture's device pixel ratio.
        painter.drawImage(page.rect(), snapshot, snapshot.rect());
        painter.end();
        snapshot = std::move(page);
    }
    snapshot.setText(QStringLiteral("HappyNotes"), metadata);
    QByteArray bytes;
    QBuffer buffer(&bytes);
    if (!buffer.open(QIODevice::WriteOnly) || !snapshot.save(&buffer, "PNG"))
        return {};
    return bytes;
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

    if (auto *undo = ensureUndoController(textDocument))
        undo->markBoundary();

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

void copyReadingSelection(const QVariant &document, std::int32_t start, std::int32_t end)
{
    auto *doc = editorDocument(document);
    const auto &family = hiddenSyntaxFamily();
    if (!doc || start < 0 || end <= start || end >= doc->characterCount() || family.isEmpty())
        return;

    QStringList lines;
    for (QTextBlock block = doc->findBlock(start);
         block.isValid() && block.position() <= end;
         block = block.next()) {
        if (!block.isVisible())
            continue;
        const QString text = block.text();
        int from = std::clamp(start - block.position(), 0, static_cast<int>(text.size()));
        const int to = std::clamp(end - block.position(), from, static_cast<int>(text.size()));
        QString line;
        for (const auto &run : block.layout()->formats()) {
            if (run.format.fontFamilies().toStringList().value(0) != family)
                continue;
            const int hiddenStart = std::clamp(run.start, from, to);
            line += text.mid(from, hiddenStart - from);
            from = std::clamp(run.start + run.length, hiddenStart, to);
        }
        line += text.mid(from, to - from);
        if (!line.isEmpty() || text.isEmpty() || from == 0)
            lines.append(line);
    }
    const QString selected = lines.join(u'\n');
    if (!selected.isEmpty())
        setClipboardText(selected);
}

void initDocumentUndo(const QVariant &document)
{
    ensureUndoController(editorDocument(document));
}

void resetDocumentUndo(const QVariant &document)
{
    auto *textDocument = editorDocument(document);
    if (auto *undo = ensureUndoController(textDocument))
        undo->reset();
    if (textDocument) {
        for (auto *child : textDocument->children()) {
            if (auto *highlighter = dynamic_cast<MarkdownHighlighter *>(child))
                highlighter->invalidateCache();
        }
    }
}

bool canUndoDocument(const QVariant &document)
{
    auto *undo = ensureUndoController(editorDocument(document));
    return undo && undo->canUndo();
}

bool canRedoDocument(const QVariant &document)
{
    auto *undo = ensureUndoController(editorDocument(document));
    return undo && undo->canRedo();
}

std::int32_t undoDocument(const QVariant &document)
{
    auto *undo = ensureUndoController(editorDocument(document));
    return undo ? undo->undo() : -1;
}

std::int32_t redoDocument(const QVariant &document)
{
    auto *undo = ensureUndoController(editorDocument(document));
    return undo ? undo->redo() : -1;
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

double mathLineAscent(const QVariant &document, std::int32_t position)
{
    auto *doc = editorDocument(document);
    if (!doc)
        return 0;
    const QTextBlock block = doc->findBlock(position);
    if (!block.isValid() || !block.layout())
        return 0;
    const QTextLine line = block.layout()->lineForTextPosition(position - block.position());
    return line.isValid() ? line.ascent() : 0;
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

double mediaSourceHeight(const QVariant &document, std::int32_t position)
{
    auto *textDocument = editorDocument(document);
    if (!textDocument || position < 0 || position >= textDocument->characterCount())
        return 0.0;

    const QTextBlock block = textDocument->findBlock(position);
    if (!block.isValid() || !block.layout() || block.layout()->lineCount() <= 0)
        return 0.0;

    const QTextLayout *layout = block.layout();
    const QTextLine first = layout->lineAt(0);
    const QTextLine last = layout->lineAt(layout->lineCount() - 1);
    if (!first.isValid() || !last.isValid())
        return 0.0;
    return std::max<double>(0.0, (last.y() + last.height()) - first.y());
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

        if (event->type() == QEvent::KeyPress) {
            auto *keyEvent = static_cast<QKeyEvent *>(event);
            if (keyEvent->matches(QKeySequence::Undo)) {
                if (QMetaObject::invokeMethod(item_, "performUndo", Qt::DirectConnection)) {
                    keyEvent->accept();
                    return true;
                }
            } else if (keyEvent->matches(QKeySequence::Redo)) {
                if (QMetaObject::invokeMethod(item_, "performRedo", Qt::DirectConnection)) {
                    keyEvent->accept();
                    return true;
                }
            }
        }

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

class SpringReboundAnimation final : public QAbstractAnimation {
public:
    explicit SpringReboundAnimation(QObject *parent, std::function<void(int)> onTick)
        : QAbstractAnimation(parent)
        , onTick_(std::move(onTick))
    {
    }

    int duration() const override { return -1; }

protected:
    void updateCurrentTime(int currentTime) override
    {
        if (onTick_)
            onTick_(currentTime);
    }

private:
    std::function<void(int)> onTick_;
};

// Provides native macOS-style elastic rubber-band overscroll and VSync-driven
// critically-damped spring rebound for phased trackpad scroll gestures on a
// Qt Quick Flickable, while leaving discrete mouse-wheel scrolling untouched.
class EditorOverscrollFilter final : public QObject {
public:
    static constexpr double kRubberBandCoefficient = 0.55;
    static constexpr double kMinRubberBandDim = 80.0;
    static constexpr double kMaxRubberBandDim = 640.0;
    static constexpr double kSpringOmega = 12.0; // rad/s; momentum peak at ~83ms
    static constexpr double kBoundEpsilon = 0.01;
    static constexpr double kSettleEpsilonPx = 0.30;
    static constexpr double kSettleEpsilonVel = 8.0;
    static constexpr double kMaxReboundSeconds = 1.6;
    static constexpr double kVelocityStaleMs = 45.0;
    static constexpr double kMaxMomentumOvershootRatio = 0.30;

    explicit EditorOverscrollFilter(QQuickItem *flickable)
        : QObject(flickable)
        , flickable_(flickable)
        , reboundAnim_(this, [this](int elapsedMs) { stepRebound(elapsedMs); })
    {
        flickable_->installEventFilter(this);

        QObject::connect(flickable_, &QQuickItem::visibleChanged, this, [this]() {
            if (!flickable_ || flickable_->isVisible())
                return;
            stopRebound();
            inMomentum_ = false;
            inMomentumOvershoot_ = false;
            gestureActive_ = false;
            rawOverscroll_ = 0.0;
            clampContentYToBounds();
        });

        if (auto *contentItem = flickable_->property("contentItem").value<QQuickItem *>()) {
            QObject::connect(contentItem, &QQuickItem::yChanged, this, [this]() {
                if (updatingContentY_)
                    return;
                stopRebound();
                inMomentumOvershoot_ = false;
                rawOverscroll_ = 0.0;
            });
        }
    }

protected:
    bool eventFilter(QObject *watched, QEvent *event) override
    {
        if (watched != flickable_ || !flickable_ || event->type() != QEvent::Wheel)
            return false;
        if (!flickable_->isVisible() || !flickable_->isEnabled())
            return false;

        auto *wheel = static_cast<QWheelEvent *>(event);
        const Qt::ScrollPhase phase = wheel->phase();

        // Leave discrete scroll wheels (NoScrollPhase) to QQuickFlickable when interactive.
        // Non-interactive desktop flickables (e.g. Files panel list, where click-drag is
        // reserved for drag-and-drop) still need discrete wheel scrolling handled here.
        if (phase == Qt::NoScrollPhase) {
            if (isRebounding() || isOverscrolled()) {
                stopRebound();
                inMomentum_ = false;
                inMomentumOvershoot_ = false;
                gestureActive_ = false;
                rawOverscroll_ = 0.0;
                clampContentYToBounds();
            }
            if (!flickable_->property("interactive").toBool()) {
                double deltaY = 0.0;
                if (!wheel->pixelDelta().isNull()) {
                    deltaY = static_cast<double>(wheel->pixelDelta().y());
                } else if (!wheel->angleDelta().isNull()) {
                    deltaY = static_cast<double>(wheel->angleDelta().y()) * 0.4;
                }
                if (deltaY != 0.0) {
                    const double minY = minContentY();
                    const double maxY = maxContentY();
                    if (maxY > minY) {
                        const double nextY = std::clamp(currentContentY() - deltaY, minY, maxY);
                        if (nextY != currentContentY())
                            setContentY(nextY);
                        wheel->accept();
                        return true;
                    }
                }
            }
            return false;
        }

        // Stop any internal QQuickFlickable kinetic timeline so it never fights us.
        QMetaObject::invokeMethod(flickable_, "cancelFlick", Qt::DirectConnection);

        double deltaY = 0.0;
        if (!wheel->pixelDelta().isNull()) {
            deltaY = static_cast<double>(wheel->pixelDelta().y());
        } else if (!wheel->angleDelta().isNull()) {
            deltaY = static_cast<double>(wheel->angleDelta().y()) * 0.5;
        }
        const double stepY = -deltaY;

        switch (phase) {
        case Qt::ScrollBegin:
            stopRebound();
            inMomentum_ = false;
            inMomentumOvershoot_ = false;
            gestureActive_ = true;
            resetVelocity();
            syncRawOverscrollFromCurrentY();
            if (stepY != 0.0) {
                recordVelocity(stepY, wheel->timestamp());
                applyTrackpadDelta(stepY);
            }
            wheel->accept();
            return true;

        case Qt::ScrollUpdate:
            if (!gestureActive_) {
                stopRebound();
                inMomentum_ = false;
                inMomentumOvershoot_ = false;
                gestureActive_ = true;
                resetVelocity();
                syncRawOverscrollFromCurrentY();
            } else if (isRebounding()) {
                stopRebound();
                syncRawOverscrollFromCurrentY();
            }
            if (stepY != 0.0) {
                recordVelocity(stepY, wheel->timestamp());
                applyTrackpadDelta(stepY);
            }
            wheel->accept();
            return true;

        case Qt::ScrollMomentum:
            handleMomentum(stepY, wheel->timestamp());
            wheel->accept();
            return true;

        case Qt::ScrollEnd:
            handleScrollEnd(wheel->timestamp());
            wheel->accept();
            return true;

        case Qt::NoScrollPhase:
            break;
        }

        return false;
    }

private:
    static double rubberBand(double rawDistance, double dim)
    {
        if (rawDistance <= 0.0 || dim <= 0.0)
            return 0.0;
        return (rawDistance * dim * kRubberBandCoefficient)
            / (dim + kRubberBandCoefficient * rawDistance);
    }

    static double inverseRubberBand(double visualOffset, double dim)
    {
        if (visualOffset <= 0.0 || dim <= 0.0)
            return 0.0;
        const double clamped = std::min(visualOffset, dim * 0.95);
        return (clamped * dim) / (kRubberBandCoefficient * (dim - clamped));
    }

    static double rubberBandSlope(double rawDistance, double dim)
    {
        if (dim <= 0.0)
            return 0.0;
        const double r = std::max(0.0, rawDistance);
        const double denom = dim + kRubberBandCoefficient * r;
        return (kRubberBandCoefficient * dim * dim) / (denom * denom);
    }

    double rubberBandDim() const
    {
        const double h = flickable_ ? flickable_->height() : 480.0;
        if (h <= 0.0)
            return 480.0;
        return std::clamp(h, kMinRubberBandDim, kMaxRubberBandDim);
    }

    double currentContentY() const
    {
        return flickable_ ? flickable_->property("contentY").toDouble() : 0.0;
    }

    double minContentY() const
    {
        if (!flickable_)
            return 0.0;
        const double originY = flickable_->property("originY").toDouble();
        const double topMargin = flickable_->property("topMargin").toDouble();
        return originY - topMargin;
    }

    double maxContentY() const
    {
        if (!flickable_)
            return 0.0;
        const double originY = flickable_->property("originY").toDouble();
        const double topMargin = flickable_->property("topMargin").toDouble();
        const double bottomMargin = flickable_->property("bottomMargin").toDouble();
        const double contentH = flickable_->property("contentHeight").toDouble();
        const double viewH = flickable_->height();
        const double minY = originY - topMargin;
        return std::max(minY, originY + contentH + bottomMargin - viewH);
    }

    void setContentY(double y)
    {
        if (!flickable_)
            return;
        updatingContentY_ = true;
        flickable_->setProperty("contentY", y);
        lastWrittenContentY_ = currentContentY();
        hasLastWrittenContentY_ = true;
        updatingContentY_ = false;
    }

    bool isOverscrolled() const
    {
        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        return y < minY - kBoundEpsilon || y > maxY + kBoundEpsilon;
    }

    bool isRebounding() const
    {
        return reboundAnim_.state() == QAbstractAnimation::Running;
    }

    void stopRebound()
    {
        if (isRebounding()) {
            stoppingRebound_ = true;
            reboundAnim_.stop();
            stoppingRebound_ = false;
        }
    }

    void clampContentYToBounds()
    {
        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        if (y < minY)
            setContentY(minY);
        else if (y > maxY)
            setContentY(maxY);
    }

    void resetVelocity()
    {
        recentVelocityY_ = 0.0;
        hasLastEventTimestamp_ = false;
        lastEventTimestamp_ = 0;
        lastMoveTimer_.invalidate();
    }

    void recordVelocity(double stepY, quint64 eventTimestamp)
    {
        double dtMs = 1000.0 / 60.0;
        bool hadPrevious = lastMoveTimer_.isValid() || hasLastEventTimestamp_;
        if (hasLastEventTimestamp_ && eventTimestamp > lastEventTimestamp_) {
            dtMs = static_cast<double>(eventTimestamp - lastEventTimestamp_);
        } else if (lastMoveTimer_.isValid()) {
            dtMs = static_cast<double>(lastMoveTimer_.elapsed());
        }

        const double dtSec = std::clamp(dtMs / 1000.0, 0.004, 0.1);
        const double instantVel = stepY / dtSec;

        if (!hadPrevious || dtMs > 80.0) {
            recentVelocityY_ = instantVel;
        } else {
            recentVelocityY_ = 0.65 * instantVel + 0.35 * recentVelocityY_;
        }

        if (eventTimestamp > 0) {
            lastEventTimestamp_ = eventTimestamp;
            hasLastEventTimestamp_ = true;
        }
        lastMoveTimer_.restart();
    }

    bool isVelocityStale(quint64 eventTimestamp) const
    {
        if (!lastMoveTimer_.isValid() && !hasLastEventTimestamp_)
            return true;
        double idleMs = lastMoveTimer_.isValid()
            ? static_cast<double>(lastMoveTimer_.elapsed())
            : 0.0;
        if (hasLastEventTimestamp_ && eventTimestamp > 0 && eventTimestamp >= lastEventTimestamp_) {
            idleMs = std::max(idleMs, static_cast<double>(eventTimestamp - lastEventTimestamp_));
        }
        return idleMs > kVelocityStaleMs;
    }

    void syncRawOverscrollFromCurrentY()
    {
        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        const double dim = rubberBandDim();
        if (y < minY - kBoundEpsilon) {
            rawOverscroll_ = -inverseRubberBand(minY - y, dim);
        } else if (y > maxY + kBoundEpsilon) {
            rawOverscroll_ = inverseRubberBand(y - maxY, dim);
        } else {
            rawOverscroll_ = 0.0;
        }
    }

    void applyTrackpadDelta(double stepY)
    {
        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        const double dim = rubberBandDim();
        double nextY = y;

        if (rawOverscroll_ < 0.0 || y < minY - kBoundEpsilon) {
            if (rawOverscroll_ >= 0.0)
                rawOverscroll_ = -inverseRubberBand(minY - y, dim);
            rawOverscroll_ += stepY;
            if (rawOverscroll_ < 0.0) {
                nextY = minY - rubberBand(-rawOverscroll_, dim);
            } else {
                const double excess = rawOverscroll_;
                rawOverscroll_ = 0.0;
                if (minY + excess <= maxY) {
                    nextY = minY + excess;
                } else {
                    rawOverscroll_ = (minY + excess) - maxY;
                    nextY = maxY + rubberBand(rawOverscroll_, dim);
                }
            }
        } else if (rawOverscroll_ > 0.0 || y > maxY + kBoundEpsilon) {
            if (rawOverscroll_ <= 0.0)
                rawOverscroll_ = inverseRubberBand(y - maxY, dim);
            rawOverscroll_ += stepY;
            if (rawOverscroll_ > 0.0) {
                nextY = maxY + rubberBand(rawOverscroll_, dim);
            } else {
                const double leftover = rawOverscroll_;
                rawOverscroll_ = 0.0;
                if (maxY + leftover >= minY) {
                    nextY = maxY + leftover;
                } else {
                    rawOverscroll_ = (maxY + leftover) - minY;
                    nextY = minY - rubberBand(-rawOverscroll_, dim);
                }
            }
        } else {
            const double candidate = y + stepY;
            if (candidate < minY) {
                rawOverscroll_ = candidate - minY;
                nextY = minY - rubberBand(-rawOverscroll_, dim);
            } else if (candidate > maxY) {
                rawOverscroll_ = candidate - maxY;
                nextY = maxY + rubberBand(rawOverscroll_, dim);
            } else {
                rawOverscroll_ = 0.0;
                nextY = candidate;
            }
        }

        setContentY(nextY);
    }

    void startRebound(bool isTop, double initialOffset, double initialVelocity)
    {
        stopRebound();

        const double dim = rubberBandDim();
        const double maxPeak = std::min(150.0, dim * kMaxMomentumOvershootRatio);
        const double maxOutwardVel = maxPeak * std::exp(1.0) * kSpringOmega;

        double v0 = initialVelocity;
        if (isTop) {
            // Keep initialOffset <= 0; prevent inward velocity from crossing past 0
            // and cap outward velocity so bounce stays comfortably within viewport.
            initialOffset = std::min(0.0, initialOffset);
            v0 = std::clamp(v0, -maxOutwardVel, -kSpringOmega * initialOffset);
        } else {
            initialOffset = std::max(0.0, initialOffset);
            v0 = std::clamp(v0, -kSpringOmega * initialOffset, maxOutwardVel);
        }

        const double boundY = isTop ? minContentY() : maxContentY();
        if (std::abs(initialOffset) < kSettleEpsilonPx && std::abs(v0) < kSettleEpsilonVel) {
            rawOverscroll_ = 0.0;
            setContentY(boundY);
            return;
        }

        reboundIsTop_ = isTop;
        reboundX0_ = initialOffset;
        reboundV0_ = v0;
        rawOverscroll_ = 0.0;
        lastWrittenContentY_ = currentContentY();
        hasLastWrittenContentY_ = true;
        reboundAnim_.start();
    }

    void stepRebound(int elapsedMs)
    {
        if (stoppingRebound_ || !flickable_) {
            if (!stoppingRebound_)
                stopRebound();
            return;
        }
        if (hasLastWrittenContentY_
            && std::abs(currentContentY() - lastWrittenContentY_) > kBoundEpsilon) {
            stopRebound();
            inMomentumOvershoot_ = false;
            rawOverscroll_ = 0.0;
            return;
        }
        const double t = static_cast<double>(elapsedMs) / 1000.0;
        const double boundY = reboundIsTop_ ? minContentY() : maxContentY();
        const double decay = std::exp(-kSpringOmega * t);
        const double c1 = reboundV0_ + kSpringOmega * reboundX0_;
        const double offset = (reboundX0_ + c1 * t) * decay;
        const double velocity = (reboundV0_ - kSpringOmega * c1 * t) * decay;

        if (t >= kMaxReboundSeconds
            || (t > 0.0 && std::abs(offset) < kSettleEpsilonPx
                && std::abs(velocity) < kSettleEpsilonVel)) {
            setContentY(boundY);
            stopRebound();
            return;
        }

        setContentY(boundY + offset);
    }

    void handleMomentum(double stepY, quint64 eventTimestamp)
    {
        gestureActive_ = false;
        inMomentum_ = true;

        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        const bool aboveTop = (y < minY - kBoundEpsilon);
        const bool belowBottom = (y > maxY + kBoundEpsilon);

        if (inMomentumOvershoot_) {
            // If momentum is pushing back inward toward bounds, cancel the overshoot
            // suppression and scroll seamlessly back into the document.
            if ((aboveTop && stepY > 0.0) || (belowBottom && stepY < 0.0)) {
                inMomentumOvershoot_ = false;
                stopRebound();
                syncRawOverscrollFromCurrentY();
                recordVelocity(stepY, eventTimestamp);
                applyTrackpadDelta(stepY);
            }
            return;
        }

        if (stepY == 0.0)
            return;

        if (aboveTop) {
            if (stepY > 0.0) {
                stopRebound();
                syncRawOverscrollFromCurrentY();
                recordVelocity(stepY, eventTimestamp);
                applyTrackpadDelta(stepY);
            } else {
                recordVelocity(stepY, eventTimestamp);
                if (!isRebounding()) {
                    const double dim = rubberBandDim();
                    const double rawDist = inverseRubberBand(minY - y, dim);
                    const double visualVel = rubberBandSlope(rawDist, dim) * recentVelocityY_;
                    startRebound(true, y - minY, visualVel);
                }
                inMomentumOvershoot_ = true;
            }
            return;
        }

        if (belowBottom) {
            if (stepY < 0.0) {
                stopRebound();
                syncRawOverscrollFromCurrentY();
                recordVelocity(stepY, eventTimestamp);
                applyTrackpadDelta(stepY);
            } else {
                recordVelocity(stepY, eventTimestamp);
                if (!isRebounding()) {
                    const double dim = rubberBandDim();
                    const double rawDist = inverseRubberBand(y - maxY, dim);
                    const double visualVel = rubberBandSlope(rawDist, dim) * recentVelocityY_;
                    startRebound(false, y - maxY, visualVel);
                }
                inMomentumOvershoot_ = true;
            }
            return;
        }

        // In bounds during momentum scrolling.
        recordVelocity(stepY, eventTimestamp);
        const double candidate = y + stepY;
        if (candidate < minY) {
            const double dim = rubberBandDim();
            const double excess = minY - candidate;
            const double initialOffset = -rubberBand(excess, dim);
            const double impactVel = rubberBandSlope(excess, dim) * recentVelocityY_;
            setContentY(minY + initialOffset);
            rawOverscroll_ = 0.0;
            startRebound(true, initialOffset, impactVel);
            inMomentumOvershoot_ = true;
        } else if (candidate > maxY) {
            const double dim = rubberBandDim();
            const double excess = candidate - maxY;
            const double initialOffset = rubberBand(excess, dim);
            const double impactVel = rubberBandSlope(excess, dim) * recentVelocityY_;
            setContentY(maxY + initialOffset);
            rawOverscroll_ = 0.0;
            startRebound(false, initialOffset, impactVel);
            inMomentumOvershoot_ = true;
        } else {
            setContentY(candidate);
        }
    }

    void handleScrollEnd(quint64 eventTimestamp)
    {
        const bool wasGesture = gestureActive_;
        gestureActive_ = false;
        inMomentum_ = false;

        const double y = currentContentY();
        const double minY = minContentY();
        const double maxY = maxContentY();
        const bool aboveTop = (y < minY - kBoundEpsilon);
        const bool belowBottom = (y > maxY + kBoundEpsilon);

        if (aboveTop || belowBottom) {
            if (!isRebounding()) {
                const bool isTop = aboveTop;
                const double offset = isTop ? (y - minY) : (y - maxY);
                double launchVel = 0.0;
                if (wasGesture && !isVelocityStale(eventTimestamp)) {
                    const double dim = rubberBandDim();
                    const double rawDist = inverseRubberBand(std::abs(offset), dim);
                    launchVel = rubberBandSlope(rawDist, dim) * recentVelocityY_;
                    if ((isTop && launchVel > 0.0) || (!isTop && launchVel < 0.0))
                        launchVel = 0.0;
                }
                startRebound(isTop, offset, launchVel);
                if (wasGesture)
                    inMomentumOvershoot_ = true;
            } else {
                inMomentumOvershoot_ = false;
            }
        } else {
            inMomentumOvershoot_ = false;
            rawOverscroll_ = 0.0;
        }
    }

    QPointer<QQuickItem> flickable_;
    SpringReboundAnimation reboundAnim_;
    bool updatingContentY_ = false;
    bool stoppingRebound_ = false;
    bool hasLastWrittenContentY_ = false;
    double lastWrittenContentY_ = 0.0;
    bool gestureActive_ = false;
    bool inMomentum_ = false;
    bool inMomentumOvershoot_ = false;
    double rawOverscroll_ = 0.0;
    double recentVelocityY_ = 0.0;
    bool hasLastEventTimestamp_ = false;
    quint64 lastEventTimestamp_ = 0;
    QElapsedTimer lastMoveTimer_;
    bool reboundIsTop_ = true;
    double reboundX0_ = 0.0;
    double reboundV0_ = 0.0;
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

void installOverscrollFilter(const QVariant &item)
{
    auto *quickItem = qobject_cast<QQuickItem *>(item.value<QObject *>());
    if (!quickItem)
        return;

    for (auto *child : quickItem->children()) {
        if (dynamic_cast<EditorOverscrollFilter *>(child))
            return;
    }
    new EditorOverscrollFilter(quickItem);
}

double layoutDocument(const QVariant &document, double pageHeight)
{
    auto *doc = editorDocument(document);
    if (!doc)
        return 0;

    // TextEdit resets the page height when its wrap width changes.
    const QSizeF size(doc->textWidth(), pageHeight);
    if (doc->pageSize() != size)
        doc->setPageSize(size);
    // TextEdit's cached contentHeight can lag when only the page height changes.
    return doc->size().height();
}

void applyMarkdownFormatting(const QVariant &document, const FormattingRanges &ranges,
                             const QColor &markerColor, const QColor &linkColor,
                             bool darkMode, bool readingMode)
{
    auto *textDocument = editorDocument(document);
    if (!textDocument)
        return;

    ensureUndoController(textDocument);

    markdownHighlighter(textDocument)->update(ranges, markerColor, linkColor, darkMode, readingMode);
}

void setParagraphFocus(const QVariant &document, std::int32_t start, std::int32_t end,
                       const QColor &textColor)
{
    if (auto *textDocument = editorDocument(document))
        markdownHighlighter(textDocument)->setParagraphFocus(start, end, textColor);
}

void setSearchHighlights(const QVariant &document,
                         rust::Slice<const std::int32_t> matchRanges,
                         rust::Slice<const std::int32_t> activeRanges,
                         const QColor &matchBackground,
                         const QColor &activeBackground,
                         const QColor &activeForeground)
{
    if (auto *textDocument = editorDocument(document)) {
        markdownHighlighter(textDocument)->setSearchHighlights(
            matchRanges, activeRanges, matchBackground, activeBackground, activeForeground);
    }
}

void setClosedHandOverrideCursor(bool active)
{
    static bool overrideActive = false;
    if (active == overrideActive)
        return;
    if (!QGuiApplication::instance()) {
        overrideActive = active;
        return;
    }
    if (active) {
        QGuiApplication::setOverrideCursor(QCursor(Qt::ClosedHandCursor));
        overrideActive = true;
    } else {
        QGuiApplication::restoreOverrideCursor();
        overrideActive = false;
    }
}

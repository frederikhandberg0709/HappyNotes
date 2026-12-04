#pragma once

#include <QByteArray>
#include <QColor>
#include <QString>
#include <QVariant>
#include "rust/cxx.h"
#include <cstdint>

std::int32_t visualLineStart(const QVariant &document, std::int32_t position);
bool isOnFirstVisualLine(const QVariant &document, std::int32_t position);
bool isOnLastVisualLine(const QVariant &document, std::int32_t position);
double mediaSourceHeight(const QVariant &document, std::int32_t position);
double mathLineAscent(const QVariant &document, std::int32_t position);
QString noteText(const QVariant &document);
QString renderMarkdownPreview(const QString &source, std::int32_t attachmentCount);
struct SyntaxHighlightSpan;
QVariant renderCodePreview(const QString &language, const QString &code,
                           rust::Slice<const SyntaxHighlightSpan> tokens,
                           std::int32_t width, double devicePixelRatio,
                           const QColor &background, const QColor &foreground, bool truncate);
QString writeNoteFile(const QString &path, const QByteArray &bytes);
class QImage;
QString canvasSnapshotKey(const QString &relativePath);
QString readCanvasSnapshotMetadata(const QString &path);
QByteArray encodeCanvasSnapshot(const QImage &image, const QString &metadata,
                               std::int32_t width, std::int32_t height);
bool replaceDocumentRange(const QVariant &document, std::int32_t start,
                          std::int32_t end, const QString &replacement);
void setClipboardText(const QString &text);
void copyReadingSelection(const QVariant &document, std::int32_t start, std::int32_t end);
void setClosedHandOverrideCursor(bool active);

void initDocumentUndo(const QVariant &document);
void resetDocumentUndo(const QVariant &document);
bool canUndoDocument(const QVariant &document);
bool canRedoDocument(const QVariant &document);
std::int32_t undoDocument(const QVariant &document);
std::int32_t redoDocument(const QVariant &document);

struct ContextMenuHit;
ContextMenuHit hitTestDocument(const QVariant &document, std::int32_t caretPosition,
                               double clickX, double clickY,
                               double caretX, double caretY, double caretHeight);
void installContextMenuFilter(const QVariant &item);
void installOverscrollFilter(const QVariant &item);
double layoutDocument(const QVariant &document, double pageHeight);

struct FormattingRanges;
void applyMarkdownFormatting(const QVariant &document, const FormattingRanges &ranges,
                             const QColor &markerColor, const QColor &linkColor,
                             bool darkMode, bool readingMode);
void setParagraphFocus(const QVariant &document, std::int32_t start, std::int32_t end,
                       const QColor &textColor);

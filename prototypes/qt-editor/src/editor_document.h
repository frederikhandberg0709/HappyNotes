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
QString writeNoteFile(const QString &path, const QByteArray &bytes);
class QImage;
QString snapshotContentHash(const QByteArray &bytes);
QString readSnapshotMetadata(const QString &path);
QByteArray encodeSnapshot(const QImage &image, const QString &metadata,
                          std::int32_t width, std::int32_t height, double cornerRadius);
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
void setSearchHighlights(const QVariant &document,
                         rust::Slice<const std::int32_t> matchRanges,
                         rust::Slice<const std::int32_t> activeRanges,
                         const QColor &matchBackground,
                         const QColor &activeBackground,
                         const QColor &activeForeground);

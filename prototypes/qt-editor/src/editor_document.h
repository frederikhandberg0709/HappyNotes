#pragma once

#include <QByteArray>
#include <QColor>
#include <QString>
#include <QVariant>
#include <cstdint>

std::int32_t visualLineStart(const QVariant &document, std::int32_t position);
bool isOnFirstVisualLine(const QVariant &document, std::int32_t position);
bool isOnLastVisualLine(const QVariant &document, std::int32_t position);
QString noteText(const QVariant &document);
QString writeNoteFile(const QString &path, const QByteArray &bytes);
bool replaceDocumentRange(const QVariant &document, std::int32_t start,
                          std::int32_t end, const QString &replacement);
void setClipboardText(const QString &text);

struct FormattingRanges;
void applyMarkdownFormatting(const QVariant &document, const FormattingRanges &ranges,
                             const QColor &markerColor, const QColor &linkColor);

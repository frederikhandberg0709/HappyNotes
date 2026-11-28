#pragma once

#include <QByteArray>
#include <QColor>
#include <QString>
#include <QVariant>
#include <cstdint>

std::int32_t visualLineStart(const QVariant &document, std::int32_t position);
QString noteText(const QVariant &document);
QString writeNoteFile(const QString &path, const QByteArray &bytes);

struct FormattingRanges;
void applyMarkdownFormatting(const QVariant &document, const FormattingRanges &ranges,
                             const QColor &markerColor, const QColor &linkColor);

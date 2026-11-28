#pragma once

#include <QColor>
#include <QVariant>
#include <cstdint>

std::int32_t visualLineStart(const QVariant &document, std::int32_t position);

struct FormattingRanges;
void applyMarkdownFormatting(const QVariant &document, const FormattingRanges &ranges,
                             const QColor &markerColor, const QColor &linkColor);

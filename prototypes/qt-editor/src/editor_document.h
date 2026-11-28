#pragma once

#include <QColor>
#include <QVariant>
#include "rust/cxx.h"

std::int32_t visualLineStart(const QVariant &document, std::int32_t position);

void applyEmphasisFormatting(const QVariant &document, rust::Slice<const std::int32_t> bold,
                             rust::Slice<const std::int32_t> italic,
                             rust::Slice<const std::int32_t> highlight,
                             rust::Slice<const std::int32_t> strikethrough,
                             rust::Slice<const std::int32_t> revealed,
                             rust::Slice<const std::int32_t> hidden, const QColor &markerColor);

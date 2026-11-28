#pragma once

#include <QVariant>
#include "rust/cxx.h"

void applyEmphasisFormatting(const QVariant &document, rust::Slice<const std::int32_t> bold,
                             rust::Slice<const std::int32_t> italic,
                             rust::Slice<const std::int32_t> hidden);

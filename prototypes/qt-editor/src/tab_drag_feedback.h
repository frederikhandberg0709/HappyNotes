#pragma once

#include <QtGlobal>

#ifdef Q_OS_MACOS
void performTabDragHaptic(bool snapped);
#else
inline void performTabDragHaptic(bool) {}
#endif

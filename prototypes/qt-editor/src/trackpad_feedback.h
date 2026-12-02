#pragma once

#include <QtGlobal>

#ifdef Q_OS_MACOS
void performTrackpadHaptic(bool alignment);
#else
inline void performTrackpadHaptic(bool) {}
#endif

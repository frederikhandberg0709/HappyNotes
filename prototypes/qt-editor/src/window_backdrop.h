#pragma once

#include <QtGlobal>

class QWindow;

#ifdef Q_OS_MACOS
bool nativeWindowBlurAvailable();
bool nativeLiquidGlassAvailable();
void applyNativeWindowBackdrop(QWindow *window, bool enabled, int strength, bool glass, bool dark);
#else
inline bool nativeWindowBlurAvailable() { return false; }
inline bool nativeLiquidGlassAvailable() { return false; }
inline void applyNativeWindowBackdrop(QWindow *, bool, int, bool, bool) {}
#endif

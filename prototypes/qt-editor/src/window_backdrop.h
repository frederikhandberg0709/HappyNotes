#pragma once

#include <QtGlobal>

class QWindow;

enum class WindowBackdrop { None, Blur, FrostedGlass, LiquidGlass };

bool nativeWindowBlurAvailable();
void applyNativeWindowBackdrop(QWindow *window, WindowBackdrop backdrop, qreal glassTint, bool dark);

#ifdef Q_OS_MACOS
bool nativeLiquidGlassAvailable();
void hideNativeWindowTitle(QWindow *window);
#else
inline bool nativeLiquidGlassAvailable() { return false; }
inline void hideNativeWindowTitle(QWindow *) {}
#endif

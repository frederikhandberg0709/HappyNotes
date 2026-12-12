#pragma once

#include <QRectF>
#include <QtGlobal>

class QWindow;

enum class WindowBackdrop { None, Blur, FrostedGlass, LiquidGlass };

bool nativeWindowBlurAvailable();
void applyNativeWindowBackdrop(QWindow *window, WindowBackdrop backdrop, qreal glassTint, bool dark);

#ifdef Q_OS_MACOS
bool nativeLiquidGlassAvailable();
void hideNativeWindowTitle(QWindow *window);
// Blurs what is behind the window under one part of it, such as a floating sidebar.
// key identifies the region; rect is in the window's logical coordinates.
void setNativeBlurRegion(QWindow *window, const void *key, const QRectF &rect, qreal cornerRadius,
                         qreal blurRadius, bool dark);
void removeNativeBlurRegion(QWindow *window, const void *key);
#else
inline bool nativeLiquidGlassAvailable() { return false; }
inline void hideNativeWindowTitle(QWindow *) {}
inline void setNativeBlurRegion(QWindow *, const void *, const QRectF &, qreal, qreal, bool) {}
inline void removeNativeBlurRegion(QWindow *, const void *) {}
#endif

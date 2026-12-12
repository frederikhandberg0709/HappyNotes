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
// Sizes the transparent title bar of a window drawn under its title bar
// (Qt::ExpandedClientAreaHint) so the traffic lights center in a toolbar row:
// 40 points tall by default, 52 when tall is set. Disabling restores the plain title bar.
void setNativeTitleBarToolbar(QWindow *window, bool enabled, bool tall);
// The traffic lights' bounds in the window's logical coordinates, or empty without them.
QRectF nativeWindowControlsRect(QWindow *window);
// Zooms or minimizes like a title bar double-click, following the system setting.
void performNativeTitleBarDoubleClick(QWindow *window);
#else
inline bool nativeLiquidGlassAvailable() { return false; }
inline void hideNativeWindowTitle(QWindow *) {}
inline void setNativeBlurRegion(QWindow *, const void *, const QRectF &, qreal, qreal, bool) {}
inline void removeNativeBlurRegion(QWindow *, const void *) {}
inline void setNativeTitleBarToolbar(QWindow *, bool, bool) {}
inline QRectF nativeWindowControlsRect(QWindow *) { return {}; }
inline void performNativeTitleBarDoubleClick(QWindow *) {}
#endif

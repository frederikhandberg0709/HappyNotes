#include "window_title_bar.h"
#include "window_backdrop.h"

#include <QPlatformSurfaceEvent>
#include <QTimer>

WindowTitleBar::WindowTitleBar(QObject *parent)
    : QObject(parent)
{
}

void WindowTitleBar::setWindow(QQuickWindow *window)
{
    if (window_ == window)
        return;
    if (window_) {
        window_->removeEventFilter(this);
        disconnect(window_, nullptr, this, nullptr);
    }
    window_ = window;
    if (window_) {
        window_->installEventFilter(this);
        // The traffic lights return to their place after leaving full screen.
        connect(window_, &QWindow::windowStateChanged, this, [this] {
            QTimer::singleShot(0, this, &WindowTitleBar::refreshControlsRect);
        });
        connect(window_, &QWindow::visibleChanged, this, &WindowTitleBar::apply);
    }
    apply();
    emit windowChanged();
}

void WindowTitleBar::setEnabled(bool enabled)
{
    if (enabled_ == enabled)
        return;
    enabled_ = enabled;
    apply();
    emit enabledChanged();
}

void WindowTitleBar::setTall(bool tall)
{
    if (tall_ == tall)
        return;
    tall_ = tall;
    apply();
    emit tallChanged();
}

void WindowTitleBar::performDoubleClickAction()
{
    if (window_)
        performNativeTitleBarDoubleClick(window_);
}

bool WindowTitleBar::eventFilter(QObject *watched, QEvent *event)
{
    if (watched == window_ && event->type() == QEvent::PlatformSurface
        && static_cast<QPlatformSurfaceEvent *>(event)->surfaceEventType()
            == QPlatformSurfaceEvent::SurfaceCreated) {
        // The native window exists once the surface does.
        QTimer::singleShot(0, this, &WindowTitleBar::apply);
    }
    return QObject::eventFilter(watched, event);
}

void WindowTitleBar::apply()
{
    if (!window_ || !window_->handle())
        return;
    setNativeTitleBarToolbar(window_, enabled_, tall_);
    refreshControlsRect();
}

void WindowTitleBar::refreshControlsRect()
{
    // Reported even while disabled, for windows that keep the native title bar height
    // but draw their own title beside the traffic lights.
    const QRectF rect = window_ && window_->handle() ? nativeWindowControlsRect(window_) : QRectF();
    if (rect == controlsRect_)
        return;
    controlsRect_ = rect;
    emit controlsRectChanged();
}

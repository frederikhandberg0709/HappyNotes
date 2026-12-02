#include "media_viewer_scroll.h"
#include "trackpad_feedback.h"

#include <QGuiApplication>
#include <QWheelEvent>

MediaViewerScroll::MediaViewerScroll()
{
#ifdef Q_OS_MACOS
    if (QGuiApplication::platformName() == QLatin1String("cocoa"))
        QCoreApplication::instance()->installNativeEventFilter(this);
#endif
}

void MediaViewerScroll::setWindow(QQuickWindow *window)
{
    if (window_ == window)
        return;
    if (window_)
        window_->removeEventFilter(this);
    window_ = window;
    if (window_)
        window_->installEventFilter(this);
    captured_ = false;
    if (tracking_) {
        tracking_ = false;
        emit scrollFinished(true);
    }
    emit windowChanged();
}

void MediaViewerScroll::setEnabled(bool enabled)
{
    if (enabled_ == enabled)
        return;
    enabled_ = enabled;
    if (!enabled_ && tracking_) {
        tracking_ = false;
        emit scrollFinished(true);
    }
    emit enabledChanged();
}

void MediaViewerScroll::thresholdHaptic() const
{
    performTrackpadHaptic(true);
}

bool MediaViewerScroll::eventFilter(QObject *watched, QEvent *event)
{
    if (watched != window_ || event->type() != QEvent::Wheel)
        return false;

    auto *wheel = static_cast<QWheelEvent *>(event);
    const QPointF delta(wheel->pixelDelta());
    const bool handled = handleScroll(wheel->phase(), wheel->inverted() ? delta : -delta);
    if (wheel->phase() == Qt::ScrollEnd)
        captured_ = false;
    if (!handled)
        return false;
    wheel->accept();
    return true;
}

bool MediaViewerScroll::handleScroll(Qt::ScrollPhase phase, const QPointF &delta, bool canceled)
{
    switch (phase) {
    case Qt::NoScrollPhase:
        return false;
    case Qt::ScrollBegin:
        captured_ = enabled_;
        tracking_ = captured_;
        if (tracking_)
            emit scrollStarted();
        [[fallthrough]];
    case Qt::ScrollUpdate:
        if (tracking_ && !delta.isNull())
            emit scrollMoved(delta.x(), delta.y());
        break;
    case Qt::ScrollMomentum:
    case Qt::ScrollEnd:
        if (tracking_) {
            tracking_ = false;
            emit scrollFinished(canceled);
        }
        break;
    }

    // Keep consuming momentum from this gesture even if its release closed the viewer.
    return captured_;
}

#ifndef Q_OS_MACOS
bool MediaViewerScroll::nativeEventFilter(const QByteArray &, void *, qintptr *)
{
    return false;
}
#endif

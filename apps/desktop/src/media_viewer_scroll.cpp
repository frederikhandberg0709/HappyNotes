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
    const QPointF pixels(wheel->pixelDelta());
    const QPointF delta = wheel->inverted() ? pixels : -pixels;
    const bool handled = wheel->phase() == Qt::ScrollBegin
        ? startScroll(wheel->position(), delta)
        : handleScroll(wheel->phase(), delta);
    if (wheel->phase() == Qt::ScrollEnd)
        captured_ = false;
    if (!handled)
        return false;
    wheel->accept();
    return true;
}

bool MediaViewerScroll::canStartScroll(const QPointF &position) const
{
    return enabled_ && area_ && area_->contains(area_->mapFromScene(position));
}

bool MediaViewerScroll::startScroll(const QPointF &position, const QPointF &delta)
{
    captured_ = canStartScroll(position);
    return handleScroll(Qt::ScrollBegin, delta);
}

bool MediaViewerScroll::handleScroll(Qt::ScrollPhase phase, const QPointF &delta, bool canceled)
{
    switch (phase) {
    case Qt::NoScrollPhase:
        return false;
    case Qt::ScrollBegin:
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

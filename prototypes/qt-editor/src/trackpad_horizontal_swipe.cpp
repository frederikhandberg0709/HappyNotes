#include "trackpad_horizontal_swipe.h"
#include "trackpad_feedback.h"

#include <QCoreApplication>
#include <QGuiApplication>
#include <QWheelEvent>

#include <algorithm>
#include <cmath>

namespace {
constexpr qreal kAxisLockThresholdPx = 5.0;
constexpr qreal kHorizontalDominanceRatio = 1.25;
constexpr qreal kMinVelocityDtSec = 0.004;
constexpr qreal kMaxVelocityDtMs = 120.0;
constexpr qint64 kVelocityStaleMs = 90;
} // namespace

TrackpadHorizontalSwipe::TrackpadHorizontalSwipe()
{
    timer_.start();
#ifdef Q_OS_MACOS
    if (QGuiApplication::platformName() == QLatin1String("cocoa")) {
        if (auto *app = QCoreApplication::instance()) {
            app->installNativeEventFilter(this);
            nativeFilterInstalled_ = true;
        }
    }
#endif
}

TrackpadHorizontalSwipe::~TrackpadHorizontalSwipe()
{
    if (nativeFilterInstalled_) {
        if (auto *app = QCoreApplication::instance())
            app->removeNativeEventFilter(this);
        nativeFilterInstalled_ = false;
    }
    if (window_)
        window_->removeEventFilter(this);
}

void TrackpadHorizontalSwipe::setWindow(QQuickWindow *window)
{
    if (window_ == window)
        return;
    if (window_ && !nativeFilterInstalled_)
        window_->removeEventFilter(this);
    window_ = window;
    if (window_ && !nativeFilterInstalled_)
        window_->installEventFilter(this);
    cancelActiveSwipe();
    emit windowChanged();
}

void TrackpadHorizontalSwipe::setArea(QQuickItem *area)
{
    if (area_ == area)
        return;
    area_ = area;
    if (!area_)
        cancelActiveSwipe();
    emit areaChanged();
}

void TrackpadHorizontalSwipe::setExcludedAreas(const QVariantList &areas)
{
    excludedAreas_ = areas;
    excludedItems_.clear();
    excludedItems_.reserve(areas.size());
    for (const QVariant &entry : areas) {
        if (auto *item = qobject_cast<QQuickItem *>(entry.value<QObject *>()))
            excludedItems_.append(item);
    }
    emit excludedAreasChanged();
}

void TrackpadHorizontalSwipe::setEnabled(bool enabled)
{
    if (enabled_ == enabled)
        return;
    enabled_ = enabled;
    if (!enabled_)
        cancelActiveSwipe();
    emit enabledChanged();
}

void TrackpadHorizontalSwipe::thresholdHaptic() const
{
    performTrackpadHaptic(true);
}

void TrackpadHorizontalSwipe::cancelActiveSwipe()
{
    const bool wasHorizontal = (axisState_ == AxisState::Horizontal);
    axisState_ = AxisState::Idle;
    consumeMomentum_ = false;
    accumX_ = 0.0;
    accumY_ = 0.0;
    velocityX_ = 0.0;
    hasVelocity_ = false;
    lastMoveMs_ = 0;
    if (wasHorizontal)
        emit swipeFinished(true, 0.0);
}

bool TrackpadHorizontalSwipe::canStartAt(const QPointF &position) const
{
    if (!enabled_ || !window_ || !area_ || !area_->isVisible())
        return false;
    if (!area_->contains(area_->mapFromScene(position)))
        return false;
    for (const QPointer<QQuickItem> &excluded : excludedItems_) {
        if (excluded && excluded->isVisible() && excluded->contains(excluded->mapFromScene(position)))
            return false;
    }
    return true;
}

void TrackpadHorizontalSwipe::recordHorizontalVelocity(qreal dx)
{
    if (dx == 0.0)
        return;
    const qint64 now = timer_.elapsed();
    if (lastMoveMs_ > 0) {
        const qreal dtMs = static_cast<qreal>(now - lastMoveMs_);
        if (dtMs > kMaxVelocityDtMs) {
            velocityX_ = 0.0;
            hasVelocity_ = false;
        } else {
            const qreal dtSec = std::max<qreal>(kMinVelocityDtSec, dtMs / 1000.0);
            const qreal instantVel = dx / dtSec;
            velocityX_ = hasVelocity_ ? (0.45 * velocityX_ + 0.55 * instantVel) : instantVel;
            hasVelocity_ = true;
        }
    }
    lastMoveMs_ = now;
}

qreal TrackpadHorizontalSwipe::currentReleaseVelocity() const
{
    if (!hasVelocity_ || lastMoveMs_ <= 0)
        return 0.0;
    if (timer_.elapsed() - lastMoveMs_ > kVelocityStaleMs)
        return 0.0;
    return velocityX_;
}

bool TrackpadHorizontalSwipe::handleMayBegin(const QPointF &position)
{
    consumeMomentum_ = false;
    if (canStartAt(position) && axisState_ != AxisState::Horizontal)
        axisState_ = AxisState::Idle;
    return false;
}

bool TrackpadHorizontalSwipe::handleScrollBegin(const QPointF &position, const QPointF &delta)
{
    consumeMomentum_ = false;
    if (axisState_ == AxisState::Horizontal)
        cancelActiveSwipe();

    accumX_ = 0.0;
    accumY_ = 0.0;
    velocityX_ = 0.0;
    hasVelocity_ = false;
    lastMoveMs_ = 0;

    if (!canStartAt(position)) {
        axisState_ = AxisState::Idle;
        return false;
    }

    axisState_ = AxisState::Undecided;
    return handleScrollUpdate(delta);
}

bool TrackpadHorizontalSwipe::handleScrollUpdate(const QPointF &delta)
{
    if (axisState_ == AxisState::Idle || axisState_ == AxisState::Vertical)
        return false;

    if (axisState_ == AxisState::Undecided) {
        accumX_ += delta.x();
        accumY_ += delta.y();
        recordHorizontalVelocity(delta.x());

        const qreal absX = std::abs(accumX_);
        const qreal absY = std::abs(accumY_);
        if (absX >= kAxisLockThresholdPx && absX >= kHorizontalDominanceRatio * absY) {
            axisState_ = AxisState::Horizontal;
            emit swipeStarted();
            if (accumX_ != 0.0)
                emit swipeMoved(accumX_);
            return true;
        }
        if (absY >= kAxisLockThresholdPx && (absY > absX || std::max(absX, absY) >= 12.0)) {
            axisState_ = AxisState::Vertical;
            return false;
        }
        // Hold tiny horizontal-leaning deltas until axis lock resolves so vertical lists don't jitter.
        return absX > absY;
    }

    recordHorizontalVelocity(delta.x());
    if (delta.x() != 0.0)
        emit swipeMoved(delta.x());
    return true;
}

bool TrackpadHorizontalSwipe::handleScrollEnd(bool canceled)
{
    if (axisState_ == AxisState::Horizontal) {
        const qreal vel = canceled ? 0.0 : currentReleaseVelocity();
        axisState_ = AxisState::Idle;
        consumeMomentum_ = !canceled;
        emit swipeFinished(canceled, vel);
        return true;
    }

    const bool wasHoldingUndecided =
        (axisState_ == AxisState::Undecided && std::abs(accumX_) > std::abs(accumY_));
    axisState_ = AxisState::Idle;
    consumeMomentum_ = false;
    return wasHoldingUndecided;
}

bool TrackpadHorizontalSwipe::handleMomentum(bool ended)
{
    if (axisState_ == AxisState::Horizontal) {
        const qreal vel = currentReleaseVelocity();
        axisState_ = AxisState::Idle;
        consumeMomentum_ = !ended;
        emit swipeFinished(false, vel);
        return true;
    }

    if (consumeMomentum_) {
        if (ended)
            consumeMomentum_ = false;
        return true;
    }

    return false;
}

bool TrackpadHorizontalSwipe::handleDiscreteSwipe(const QPointF &position, qreal deltaX)
{
    if (deltaX == 0.0 || !canStartAt(position))
        return false;
    // AppKit NSEventTypeSwipe: deltaX > 0 is left-to-right (previous view), deltaX < 0 is right-to-left (next view).
    emit discreteSwipe(deltaX < 0.0 ? 1 : -1);
    return true;
}

bool TrackpadHorizontalSwipe::eventFilter(QObject *watched, QEvent *event)
{
    if (watched != window_ || event->type() != QEvent::Wheel)
        return false;

    auto *wheel = static_cast<QWheelEvent *>(event);
    const Qt::ScrollPhase phase = wheel->phase();
    if (phase == Qt::NoScrollPhase)
        return false;

    const QPointF pixels(wheel->pixelDelta());
    const QPointF delta = wheel->inverted() ? pixels : -pixels;
    bool handled = false;
    switch (phase) {
    case Qt::ScrollBegin:
        handled = handleScrollBegin(wheel->position(), delta);
        break;
    case Qt::ScrollUpdate:
        handled = handleScrollUpdate(delta);
        break;
    case Qt::ScrollMomentum:
        handled = handleMomentum(false);
        break;
    case Qt::ScrollEnd:
        handled = consumeMomentum_ ? handleMomentum(true) : handleScrollEnd(false);
        break;
    case Qt::NoScrollPhase:
        break;
    }

    if (!handled)
        return false;
    wheel->accept();
    return true;
}

#ifndef Q_OS_MACOS
bool TrackpadHorizontalSwipe::nativeEventFilter(const QByteArray &, void *, qintptr *)
{
    return false;
}
#endif

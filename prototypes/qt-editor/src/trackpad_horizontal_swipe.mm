#include "trackpad_horizontal_swipe.h"

#import <AppKit/AppKit.h>

bool TrackpadHorizontalSwipe::nativeEventFilter(const QByteArray &eventType, void *message, qintptr *)
{
    if (eventType != "mac_generic_NSEvent" || !window_ || !window_->handle())
        return false;

    NSEvent *event = static_cast<NSEvent *>(message);
    NSView *view = reinterpret_cast<NSView *>(window_->winId());
    if (!view || event.window != view.window)
        return false;

    if (event.type == NSEventTypeSwipe) {
        const NSPoint local = [view convertPoint:event.locationInWindow fromView:nil];
        const QPointF position(local.x, view.isFlipped ? local.y : NSHeight(view.bounds) - local.y);
        return handleDiscreteSwipe(position, event.deltaX);
    }

    if (event.type != NSEventTypeScrollWheel || !event.hasPreciseScrollingDeltas)
        return false;

    if (event.momentumPhase != NSEventPhaseNone) {
        const bool ended = event.momentumPhase == NSEventPhaseEnded
            || event.momentumPhase == NSEventPhaseCancelled;
        return handleMomentum(ended);
    }

    // Follow the fingers in either scroll direction setting.
    const qreal direction = event.isDirectionInvertedFromDevice ? 1.0 : -1.0;
    const QPointF delta(direction * event.scrollingDeltaX, direction * event.scrollingDeltaY);
    switch (event.phase) {
    case NSEventPhaseMayBegin: {
        const NSPoint local = [view convertPoint:event.locationInWindow fromView:nil];
        const QPointF position(local.x, view.isFlipped ? local.y : NSHeight(view.bounds) - local.y);
        return handleMayBegin(position);
    }
    case NSEventPhaseBegan: {
        const NSPoint local = [view convertPoint:event.locationInWindow fromView:nil];
        const QPointF position(local.x, view.isFlipped ? local.y : NSHeight(view.bounds) - local.y);
        return handleScrollBegin(position, delta);
    }
    case NSEventPhaseChanged:
    case NSEventPhaseStationary:
        return handleScrollUpdate(delta);
    case NSEventPhaseEnded:
        return handleScrollEnd(false);
    case NSEventPhaseCancelled:
        return handleScrollEnd(true);
    default:
        return false;
    }
}

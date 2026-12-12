#include "media_viewer_scroll.h"

#import <AppKit/AppKit.h>

bool MediaViewerScroll::nativeEventFilter(const QByteArray &eventType, void *message, qintptr *)
{
    if (eventType != "mac_generic_NSEvent" || !window_ || !window_->handle())
        return false;

    NSEvent *event = static_cast<NSEvent *>(message);
    if (event.type != NSEventTypeScrollWheel || !event.hasPreciseScrollingDeltas)
        return false;
    NSView *view = reinterpret_cast<NSView *>(window_->winId());
    if (event.window != view.window)
        return false;

    // Cocoa reports finger release before momentum. Qt can combine both into one scroll sequence.
    if (event.momentumPhase != NSEventPhaseNone) {
        const bool handled = handleScroll(Qt::ScrollMomentum);
        if (event.momentumPhase == NSEventPhaseEnded || event.momentumPhase == NSEventPhaseCancelled)
            captured_ = false;
        return handled;
    }

    // Follow the fingers in either scroll direction setting.
    const qreal direction = event.isDirectionInvertedFromDevice ? 1 : -1;
    const QPointF delta(direction * event.scrollingDeltaX, direction * event.scrollingDeltaY);
    switch (event.phase) {
    case NSEventPhaseMayBegin:
    case NSEventPhaseBegan: {
        const NSPoint local = [view convertPoint:event.locationInWindow fromView:nil];
        const QPointF position(local.x, view.isFlipped ? local.y : NSHeight(view.bounds) - local.y);
        return event.phase == NSEventPhaseBegan ? startScroll(position, delta) : canStartScroll(position);
    }
    case NSEventPhaseChanged:
    case NSEventPhaseStationary:
        return handleScroll(Qt::ScrollUpdate, delta);
    case NSEventPhaseEnded:
        return handleScroll(Qt::ScrollEnd);
    case NSEventPhaseCancelled:
        return handleScroll(Qt::ScrollEnd, {}, true);
    default:
        return false;
    }
}

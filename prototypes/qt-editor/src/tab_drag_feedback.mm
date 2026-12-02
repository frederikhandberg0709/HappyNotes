#include "tab_drag_feedback.h"

#import <AppKit/AppKit.h>

#include <QGuiApplication>

void performTabDragHaptic(bool snapped)
{
    if (QGuiApplication::platformName() != QLatin1String("cocoa"))
        return;

    [[NSHapticFeedbackManager defaultPerformer]
        performFeedbackPattern:snapped ? NSHapticFeedbackPatternAlignment
                                       : NSHapticFeedbackPatternGeneric
        performanceTime:NSHapticFeedbackPerformanceTimeNow];
}

#include "trackpad_feedback.h"

#import <AppKit/AppKit.h>

#include <QGuiApplication>

void performTrackpadHaptic(bool alignment)
{
    if (QGuiApplication::platformName() != QLatin1String("cocoa"))
        return;

    [[NSHapticFeedbackManager defaultPerformer]
        performFeedbackPattern:alignment ? NSHapticFeedbackPatternAlignment
                                         : NSHapticFeedbackPatternGeneric
        performanceTime:NSHapticFeedbackPerformanceTimeNow];
}

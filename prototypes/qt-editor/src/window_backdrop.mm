#import <AppKit/AppKit.h>
#import <objc/runtime.h>

#include <QGuiApplication>
#include <QWindow>

#include "window_backdrop.h"

@interface NotesBackdropView : NSView
@property(nonatomic, readonly) NSVisualEffectView *blurView;
@end

@implementation NotesBackdropView

- (instancetype)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        _blurView = [[[NSVisualEffectView alloc] initWithFrame:self.bounds] autorelease];
        _blurView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
        _blurView.state = NSVisualEffectStateActive;
        _blurView.material = NSVisualEffectMaterialUnderWindowBackground;
        _blurView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [self addSubview:_blurView];
    }
    return self;
}

- (NSView *)hitTest:(NSPoint)point
{
    Q_UNUSED(point);
    return nil;
}
@end

namespace {
char backdropKey;
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
char glassKey;
#endif
}

bool nativeWindowBlurAvailable()
{
    return QGuiApplication::platformName() == QLatin1String("cocoa");
}

bool nativeLiquidGlassAvailable()
{
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
    if (@available(macOS 26.0, *))
        return nativeWindowBlurAvailable() && NSClassFromString(@"NSGlassEffectView") != Nil;
#endif
    return false;
}

void applyNativeWindowBackdrop(QWindow *window, bool enabled, int strength, bool glass, bool dark)
{
    if (!nativeWindowBlurAvailable())
        return;

    @autoreleasepool {
        // Keep Qt's NSView as the window content view. Cocoa's Qt backend uses
        // that identity when managing focus, fullscreen and window recreation.
        NSView *host = reinterpret_cast<NSView *>(window->winId());
        NotesBackdropView *backdrop = objc_getAssociatedObject(host, &backdropKey);
        if (!enabled) {
            [backdrop removeFromSuperview];
            objc_setAssociatedObject(host, &backdropKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }

        NSView *frame = host.superview;
        if (!frame)
            return;

        if (!backdrop) {
            backdrop = [[[NotesBackdropView alloc] initWithFrame:host.frame] autorelease];
            backdrop.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            objc_setAssociatedObject(host, &backdropKey, backdrop, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (backdrop.superview != frame)
            [frame addSubview:backdrop positioned:NSWindowBelow relativeTo:host];

        backdrop.frame = host.frame;
        backdrop.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua
                                                                  : NSAppearanceNameAqua];
        backdrop.blurView.alphaValue = strength / 100.0;

#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
        if (@available(macOS 26.0, *)) {
            NSGlassEffectView *glassView = objc_getAssociatedObject(backdrop, &glassKey);
            if (glass && !glassView) {
                Class glassClass = NSClassFromString(@"NSGlassEffectView");
                glassView = [[[glassClass alloc] initWithFrame:backdrop.bounds] autorelease];
                glassView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
                glassView.style = NSGlassEffectViewStyleRegular;
                glassView.cornerRadius = 12;
                [backdrop addSubview:glassView];
                objc_setAssociatedObject(backdrop, &glassKey, glassView, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            } else if (glassView && !glass) {
                [glassView removeFromSuperview];
                objc_setAssociatedObject(backdrop, &glassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
#endif
    }
}

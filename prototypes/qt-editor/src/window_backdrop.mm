#import <AppKit/AppKit.h>
#import <objc/runtime.h>

#include <QGuiApplication>
#include <QWindow>

#include "window_backdrop.h"

namespace {

char backdropKey;
char backgroundColorKey;

NSView *nativeView(QWindow *window)
{
    return reinterpret_cast<NSView *>(window->winId());
}

} // namespace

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

void hideNativeWindowTitle(QWindow *window)
{
    if (nativeWindowBlurAvailable())
        nativeView(window).window.titleVisibility = NSWindowTitleHidden;
}

void applyNativeWindowBackdrop(QWindow *window, WindowBackdrop backdrop, qreal glassTint, bool dark)
{
    if (!nativeWindowBlurAvailable())
        return;

    @autoreleasepool {
        // Qt uses the identity of the Cocoa content view for focus and fullscreen.
        // Install the material as its sibling in the window frame.
        NSView *host = nativeView(window);
        NSWindow *nativeWindow = host.window;
        NSView *frameView = host.superview;
        if (!nativeWindow || !frameView)
            return;

        NSView *material = objc_getAssociatedObject(host, &backdropKey);
        NSColor *originalBackground = objc_getAssociatedObject(nativeWindow, &backgroundColorKey);
        if (backdrop == WindowBackdrop::None) {
            [material removeFromSuperview];
            objc_setAssociatedObject(host, &backdropKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (originalBackground) {
                nativeWindow.backgroundColor = originalBackground;
                objc_setAssociatedObject(nativeWindow, &backgroundColorKey, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            return;
        }

        if (!originalBackground)
            objc_setAssociatedObject(nativeWindow, &backgroundColorKey, nativeWindow.backgroundColor,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        nativeWindow.backgroundColor = NSColor.clearColor;
        nativeWindow.opaque = NO;

        const bool glass = backdrop == WindowBackdrop::LiquidGlass && nativeLiquidGlassAvailable();
        const bool hasGlass = material && ![material isKindOfClass:NSVisualEffectView.class];
        if (material && hasGlass != glass) {
            [material removeFromSuperview];
            material = nil;
        }
        if (!material) {
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
            if (glass) {
                Class glassClass = NSClassFromString(@"NSGlassEffectView");
                material = [[[glassClass alloc] initWithFrame:frameView.bounds] autorelease];
            } else
#endif
            {
                auto *effect = [[[NSVisualEffectView alloc] initWithFrame:frameView.bounds] autorelease];
                effect.blendingMode = NSVisualEffectBlendingModeBehindWindow;
                effect.state = NSVisualEffectStateActive;
                material = effect;
            }
            material.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            objc_setAssociatedObject(host, &backdropKey, material, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (material.superview != frameView)
            [frameView addSubview:material positioned:NSWindowBelow relativeTo:host];

        material.frame = frameView.bounds;
        material.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua
                                                                  : NSAppearanceNameAqua];
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 260000
        if (@available(macOS 26.0, *)) {
            if (glass) {
                auto *effect = (NSGlassEffectView *)material;
                effect.style = NSGlassEffectViewStyleRegular;
                effect.cornerRadius = 12;
                effect.tintColor = [NSColor.blackColor colorWithAlphaComponent:glassTint];
                return;
            }
        }
#endif
        auto *effect = (NSVisualEffectView *)material;
        effect.material = backdrop == WindowBackdrop::FrostedGlass
            ? NSVisualEffectMaterialWindowBackground : NSVisualEffectMaterialUnderWindowBackground;
    }
}

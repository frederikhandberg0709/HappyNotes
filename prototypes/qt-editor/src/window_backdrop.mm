#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#include <QGuiApplication>
#include <QWindow>

#include "window_backdrop.h"

// Behind-window blur under one region of the window. Its blur radius follows the
// in-app blur it sits beneath, which AppKit only exposes through the backdrop layer.
@interface HappyNotesBlurRegionView : NSVisualEffectView
@property(nonatomic) CGFloat happyNotesBlurRadius;
@property(nonatomic) CGFloat happyNotesCornerRadius;
- (void)happyNotesApplyBlurRadius;
- (void)happyNotesScheduleBlurRadius;
@end

@implementation HappyNotesBlurRegionView

- (void)dealloc
{
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [super dealloc];
}

- (CALayer *)happyNotesBackdropLayer:(CALayer *)layer depth:(int)depth
{
    if ([NSStringFromClass(layer.class) containsString:@"Backdrop"])
        return layer;
    if (depth >= 4)
        return nil;
    for (CALayer *sublayer in layer.sublayers) {
        if (CALayer *found = [self happyNotesBackdropLayer:sublayer depth:depth + 1])
            return found;
    }
    return nil;
}

- (void)happyNotesApplyBlurRadius
{
    if (self.happyNotesBlurRadius <= 0 || !self.layer)
        return;
    CALayer *backdrop = [self happyNotesBackdropLayer:self.layer depth:0];
    NSArray *filters = backdrop.filters;
    if (!filters.count)
        return;

    NSNumber *radius = @(self.happyNotesBlurRadius);
    NSMutableArray *updated = nil;
    @try {
        for (NSUInteger i = 0; i < filters.count; ++i) {
            id filter = filters[i];
            if (![filter respondsToSelector:@selector(name)]
                || ![[filter valueForKey:@"name"] isEqual:@"gaussianBlur"])
                continue;
            if ([[filter valueForKey:@"inputRadius"] isEqual:radius])
                continue;
            if (!updated)
                updated = [[filters mutableCopy] autorelease];
            id copy = [[filter copy] autorelease];
            [copy setValue:radius forKey:@"inputRadius"];
            updated[i] = copy;
        }
    } @catch (NSException *) {
        return;
    }
    if (updated) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        backdrop.filters = updated;
        [CATransaction commit];
    }
}

- (void)happyNotesScheduleBlurRadius
{
    // AppKit rebuilds the material's filters after these changes.
    [self happyNotesApplyBlurRadius];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self happyNotesApplyBlurRadius];
    });
}

- (void)updateLayer
{
    [super updateLayer];
    [self happyNotesApplyBlurRadius];
}

- (void)layout
{
    [super layout];
    [self happyNotesApplyBlurRadius];
}

- (void)viewDidChangeEffectiveAppearance
{
    [super viewDidChangeEffectiveAppearance];
    [self happyNotesScheduleBlurRadius];
}

- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center removeObserver:self];
    if (NSWindow *window = self.window) {
        for (NSNotificationName name in @[NSWindowDidBecomeKeyNotification,
                                          NSWindowDidResignKeyNotification,
                                          NSWindowDidChangeBackingPropertiesNotification,
                                          NSWindowDidChangeOcclusionStateNotification]) {
            [center addObserver:self selector:@selector(happyNotesWindowChanged:) name:name
                         object:window];
        }
        [self happyNotesScheduleBlurRadius];
    }
}

- (void)happyNotesWindowChanged:(NSNotification *)notification
{
    [self happyNotesScheduleBlurRadius];
}

@end

// Matches the Qt content view so regions use its top-left logical coordinates.
@interface HappyNotesBlurRegionContainer : NSView
@property(nonatomic, readonly) NSMutableDictionary<NSValue *, HappyNotesBlurRegionView *> *regions;
@end

@implementation HappyNotesBlurRegionContainer

- (instancetype)initWithFrame:(NSRect)frame
{
    if ((self = [super initWithFrame:frame]))
        _regions = [[NSMutableDictionary alloc] init];
    return self;
}

- (void)dealloc
{
    [_regions release];
    [super dealloc];
}

- (BOOL)isFlipped
{
    return YES;
}

- (NSView *)hitTest:(NSPoint)point
{
    return nil;
}

@end

namespace {

char backdropKey;
char backgroundColorKey;
char blurRegionsKey;

NSView *nativeView(QWindow *window)
{
    return reinterpret_cast<NSView *>(window->winId());
}

NSImage *roundedMask(CGFloat radius)
{
    if (radius <= 0)
        return nil;
    const CGFloat side = radius * 2 + 1;
    NSImage *mask = [NSImage imageWithSize:NSMakeSize(side, side) flipped:NO
                            drawingHandler:^BOOL(NSRect rect) {
        [NSColor.blackColor setFill];
        [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
        return YES;
    }];
    mask.capInsets = NSEdgeInsetsMake(radius, radius, radius, radius);
    mask.resizingMode = NSImageResizingModeStretch;
    return mask;
}

// Keeps the region container above the window material and below the Qt content view.
void placeBlurRegions(NSView *host)
{
    NSView *container = objc_getAssociatedObject(host, &blurRegionsKey);
    NSView *frameView = host.superview;
    if (!container || !frameView)
        return;
    if (container.superview != frameView)
        [frameView addSubview:container positioned:NSWindowBelow relativeTo:host];
    NSView *material = objc_getAssociatedObject(host, &backdropKey);
    NSArray *subviews = frameView.subviews;
    const NSUInteger containerIndex = [subviews indexOfObjectIdenticalTo:container];
    const NSUInteger hostIndex = [subviews indexOfObjectIdenticalTo:host];
    const NSUInteger materialIndex = material ? [subviews indexOfObjectIdenticalTo:material] : NSNotFound;
    if (containerIndex > hostIndex
        || (materialIndex != NSNotFound && containerIndex < materialIndex))
        [frameView addSubview:container positioned:NSWindowBelow relativeTo:host];
    if (!NSEqualRects(container.frame, host.frame))
        container.frame = host.frame;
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
        placeBlurRegions(host);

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

void setNativeBlurRegion(QWindow *window, const void *key, const QRectF &rect, qreal cornerRadius,
                         qreal blurRadius, bool dark)
{
    if (!nativeWindowBlurAvailable() || !window->handle())
        return;

    @autoreleasepool {
        NSView *host = nativeView(window);
        if (!host.superview)
            return;

        auto *container = (HappyNotesBlurRegionContainer *)objc_getAssociatedObject(host, &blurRegionsKey);
        if (!container) {
            container = [[[HappyNotesBlurRegionContainer alloc] initWithFrame:host.frame] autorelease];
            container.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            objc_setAssociatedObject(host, &blurRegionsKey, container, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        placeBlurRegions(host);

        NSValue *regionKey = [NSValue valueWithPointer:key];
        HappyNotesBlurRegionView *region = container.regions[regionKey];
        if (!region) {
            region = [[[HappyNotesBlurRegionView alloc] initWithFrame:NSZeroRect] autorelease];
            region.blendingMode = NSVisualEffectBlendingModeBehindWindow;
            region.material = NSVisualEffectMaterialUnderWindowBackground;
            region.state = NSVisualEffectStateActive;
            region.happyNotesCornerRadius = -1;
            container.regions[regionKey] = region;
            [container addSubview:region];
        }

        const NSRect frame = NSMakeRect(rect.x(), rect.y(), rect.width(), rect.height());
        if (!NSEqualRects(region.frame, frame))
            region.frame = frame;
        if (region.happyNotesCornerRadius != cornerRadius) {
            region.happyNotesCornerRadius = cornerRadius;
            region.maskImage = roundedMask(cornerRadius);
        }
        NSAppearance *appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua
                                                                      : NSAppearanceNameAqua];
        if (![region.appearance.name isEqualToString:appearance.name])
            region.appearance = appearance;
        if (region.happyNotesBlurRadius != blurRadius) {
            region.happyNotesBlurRadius = blurRadius;
            [region happyNotesScheduleBlurRadius];
        }
    }
}

void removeNativeBlurRegion(QWindow *window, const void *key)
{
    if (!nativeWindowBlurAvailable() || !window->handle())
        return;

    @autoreleasepool {
        NSView *host = nativeView(window);
        auto *container = (HappyNotesBlurRegionContainer *)objc_getAssociatedObject(host, &blurRegionsKey);
        NSValue *regionKey = [NSValue valueWithPointer:key];
        [container.regions[regionKey] removeFromSuperview];
        [container.regions removeObjectForKey:regionKey];
    }
}

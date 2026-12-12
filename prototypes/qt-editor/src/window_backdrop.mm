#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#include <QGuiApplication>
#include <QWindow>

#include "window_backdrop.h"

// Behind-window blur that AppKit's material layers can be tuned on. AppKit only
// exposes them through the private layer tree, so each adjustment is best effort and
// leaves the stock material in place when the tree looks different.
@interface HappyNotesBlurView : NSVisualEffectView
// Gaussian blur radius in points; 0 keeps the material's own radius.
@property(nonatomic) CGFloat happyNotesBlurRadius;
// Hides the material's fill and tone layers so only the blur remains and the
// window color drawn by Qt alone decides how light or dark the window is.
@property(nonatomic) BOOL happyNotesBlurOnly;
@property(nonatomic) CGFloat happyNotesCornerRadius;
// Sidebar regions must not move the window. The window material keeps AppKit's default
// so a window's transparent standard title bar, which shows it, stays draggable.
@property(nonatomic) BOOL happyNotesKeepsWindowStill;
- (void)happyNotesApplyAdjustments;
- (void)happyNotesScheduleAdjustments;
@end

@implementation HappyNotesBlurView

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

- (void)happyNotesApplyBlurRadius:(CALayer *)backdrop
{
    NSArray *filters = backdrop.filters;
    if (self.happyNotesBlurRadius <= 0 || !filters.count)
        return;

    NSNumber *radius = @(self.happyNotesBlurRadius);
    NSMutableArray *updated = nil;
    @try {
        for (NSUInteger i = 0; i < filters.count; ++i) {
            id filter = filters[i];
            // AppKit renames the filter ("gaussianBlur 2") when it rebuilds it.
            if (![[filter valueForKey:@"type"] isEqual:@"gaussianBlur"])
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
    if (updated)
        backdrop.filters = updated;
}

- (void)happyNotesApplyTint:(CALayer *)backdrop
{
    // The fill, tone (lighten blend) and desktop tint layers sit beside the backdrop.
    // The lighten blend keeps the window from ever getting darker than its gray tone.
    for (CALayer *sibling in backdrop.superlayer.sublayers) {
        if (sibling != backdrop && sibling.hidden != self.happyNotesBlurOnly)
            sibling.hidden = self.happyNotesBlurOnly;
    }
}

- (void)happyNotesApplyAdjustments
{
    if (!self.layer)
        return;
    CALayer *backdrop = [self happyNotesBackdropLayer:self.layer depth:0];
    if (!backdrop)
        return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self happyNotesApplyBlurRadius:backdrop];
    [self happyNotesApplyTint:backdrop];
    [CATransaction commit];
}

- (void)happyNotesScheduleAdjustments
{
    // AppKit rebuilds the material's layers after these changes.
    [self happyNotesApplyAdjustments];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self happyNotesApplyAdjustments];
    });
}

- (BOOL)mouseDownCanMoveWindow
{
    return self.happyNotesKeepsWindowStill ? NO : [super mouseDownCanMoveWindow];
}

- (void)updateLayer
{
    [super updateLayer];
    [self happyNotesApplyAdjustments];
}

- (void)layout
{
    [super layout];
    [self happyNotesApplyAdjustments];
}

- (void)viewDidChangeEffectiveAppearance
{
    [super viewDidChangeEffectiveAppearance];
    [self happyNotesScheduleAdjustments];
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
        [self happyNotesScheduleAdjustments];
    }
}

- (void)happyNotesWindowChanged:(NSNotification *)notification
{
    [self happyNotesScheduleAdjustments];
}

@end

// Matches the Qt content view so regions use its top-left logical coordinates.
@interface HappyNotesBlurRegionContainer : NSView
@property(nonatomic, readonly) NSMutableDictionary<NSValue *, HappyNotesBlurView *> *regions;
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

- (BOOL)mouseDownCanMoveWindow
{
    return NO;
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

BOOL cannotMoveWindow(id, SEL)
{
    return NO;
}

// Content drawn under a transparent title bar must not move the window on its own:
// AppKit lets any view that is not opaque, such as Qt's in a translucent window, drag
// the window from the title bar area before Qt sees the press, so tabs could not be
// dragged there. Window drags start from WindowDragArea instead.
void keepContentFromMovingWindow(NSView *host)
{
    Class viewClass = host.class;
    SEL selector = @selector(mouseDownCanMoveWindow);
    Method method = class_getInstanceMethod(viewClass, selector);
    if (method && method_getImplementation(method) != (IMP)cannotMoveWindow)
        class_replaceMethod(viewClass, selector, (IMP)cannotMoveWindow, method_getTypeEncoding(method));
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
                auto *effect = [[[HappyNotesBlurView alloc] initWithFrame:frameView.bounds] autorelease];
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
        auto *effect = (HappyNotesBlurView *)material;
        effect.material = backdrop == WindowBackdrop::FrostedGlass
            ? NSVisualEffectMaterialWindowBackground : NSVisualEffectMaterialUnderWindowBackground;
        // In Blur style the backdrop opacity setting alone tints the window, so the
        // window color can stay dark however transparent it is.
        const BOOL blurOnly = backdrop == WindowBackdrop::Blur;
        if (effect.happyNotesBlurOnly != blurOnly) {
            effect.happyNotesBlurOnly = blurOnly;
            [effect happyNotesScheduleAdjustments];
        }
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
        HappyNotesBlurView *region = container.regions[regionKey];
        if (!region) {
            region = [[[HappyNotesBlurView alloc] initWithFrame:NSZeroRect] autorelease];
            region.blendingMode = NSVisualEffectBlendingModeBehindWindow;
            region.material = NSVisualEffectMaterialUnderWindowBackground;
            region.state = NSVisualEffectStateActive;
            region.happyNotesCornerRadius = -1;
            // The sidebar draws its own tint, controlled by the Sidebar opacity setting.
            region.happyNotesBlurOnly = YES;
            region.happyNotesKeepsWindowStill = YES;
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
            [region happyNotesScheduleAdjustments];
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

void setNativeTitleBarToolbar(QWindow *window, bool enabled, bool tall)
{
    if (!nativeWindowBlurAvailable() || !window->handle())
        return;

    @autoreleasepool {
        NSView *host = nativeView(window);
        NSWindow *nativeWindow = host.window;
        if (!nativeWindow)
            return;
        if (!enabled) {
            nativeWindow.toolbar = nil;
            return;
        }
        keepContentFromMovingWindow(host);
        // An empty toolbar only sets the title bar height; clicks still reach Qt below it.
        if (!nativeWindow.toolbar) {
            auto *toolbar = [[[NSToolbar alloc] initWithIdentifier:@"HappyNotesTitleBar"] autorelease];
            toolbar.allowsUserCustomization = NO;
            nativeWindow.toolbar = toolbar;
        }
        nativeWindow.toolbarStyle = tall ? NSWindowToolbarStyleUnified : NSWindowToolbarStyleUnifiedCompact;
        nativeWindow.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
        nativeWindow.titleVisibility = NSWindowTitleHidden;
        [nativeWindow layoutIfNeeded];
    }
}

QRectF nativeWindowControlsRect(QWindow *window)
{
    if (!nativeWindowBlurAvailable() || !window->handle())
        return {};

    @autoreleasepool {
        NSView *host = nativeView(window);
        NSWindow *nativeWindow = host.window;
        if (!nativeWindow)
            return {};
        NSRect bounds = NSZeroRect;
        for (NSWindowButton kind : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton}) {
            NSButton *button = [nativeWindow standardWindowButton:kind];
            if (!button || button.hidden || !button.superview)
                continue;
            const NSRect rect = [host convertRect:button.bounds fromView:button];
            bounds = NSIsEmptyRect(bounds) ? rect : NSUnionRect(bounds, rect);
        }
        if (NSIsEmptyRect(bounds))
            return {};
        // QNSView is flipped, so this is already top-left based.
        return QRectF(bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height);
    }
}

void performNativeTitleBarDoubleClick(QWindow *window)
{
    if (!nativeWindowBlurAvailable() || !window->handle())
        return;

    @autoreleasepool {
        NSWindow *nativeWindow = nativeView(window).window;
        NSString *action = [NSUserDefaults.standardUserDefaults stringForKey:@"AppleActionOnDoubleClick"];
        if ([action isEqualToString:@"None"])
            return;
        if ([action isEqualToString:@"Minimize"])
            [nativeWindow performMiniaturize:nil];
        else
            [nativeWindow performZoom:nil];
    }
}

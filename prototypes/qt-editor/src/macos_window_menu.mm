#include "macos_window_menu.h"
#include "appearance_settings.h"

#import <AppKit/AppKit.h>

#include <QGuiApplication>
#include <QMetaObject>
#include <QTimer>

@interface NotesApplicationMenuActions : NSObject
- (void)openSettings:(id)sender;
@end

@implementation NotesApplicationMenuActions
- (void)openSettings:(id)sender
{
    Q_UNUSED(sender);
    requestAppearanceSettings();
}
@end

namespace {

static bool gInstalled = false;
static bool gSyncing = false;
static NSMenu *gWindowsMenu = nil;
static NSMenuItem *gWindowMenuItem = nil;
static id gAppObserverTokens[7] = {nil, nil, nil, nil, nil, nil, nil};

bool isCocoaPlatform()
{
    return qApp != nullptr && QGuiApplication::platformName() == QLatin1String("cocoa");
}

void ensureNativeWindowMenuCreated()
{
    if (gWindowsMenu != nil && gWindowMenuItem != nil)
        return;

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Window"];

    NSMenuItem *minimizeItem = [[NSMenuItem alloc] initWithTitle:@"Minimize"
                                                          action:@selector(performMiniaturize:)
                                                   keyEquivalent:@"m"];
    [minimizeItem setKeyEquivalentModifierMask:NSEventModifierFlagCommand];
    [menu addItem:minimizeItem];
    [minimizeItem release];

    NSMenuItem *zoomItem = [[NSMenuItem alloc] initWithTitle:@"Zoom"
                                                      action:@selector(performZoom:)
                                               keyEquivalent:@""];
    [menu addItem:zoomItem];
    [zoomItem release];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *bringAllItem = [[NSMenuItem alloc] initWithTitle:@"Bring All to Front"
                                                          action:@selector(arrangeInFront:)
                                                   keyEquivalent:@""];
    [menu addItem:bringAllItem];
    [bringAllItem release];

    NSMenuItem *topItem = [[NSMenuItem alloc] initWithTitle:@"Window"
                                                     action:nil
                                              keyEquivalent:@""];
    [topItem setSubmenu:menu];

    gWindowsMenu = menu;
    gWindowMenuItem = topItem;
}

void syncNativeSettingsItem(NSMenu *mainMenu)
{
    NSMenu *applicationMenu = [mainMenu itemAtIndex:0].submenu;
    if (!applicationMenu)
        return;

    static auto *target = [[NotesApplicationMenuActions alloc] init];
    static NSMenuItem *settingsItem = [[NSMenuItem alloc] initWithTitle:@"Settings…"
                                                                action:@selector(openSettings:)
                                                         keyEquivalent:@","];
    settingsItem.target = target;
    settingsItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    if (@available(macOS 11.0, *)) {
        if (settingsItem.image == nil) {
            settingsItem.image = [NSImage imageWithSystemSymbolName:@"gear"
                                           accessibilityDescription:nil];
        }
    }

    for (NSMenuItem *item in applicationMenu.itemArray) {
        if (item == settingsItem || item.isSeparatorItem)
            continue;
        NSString *title = item.title;
        if ([title isEqualToString:@"Preferences…"]
            || [title isEqualToString:@"Preferences..."]) {
            item.hidden = YES;
        }
    }

    if (settingsItem.menu != applicationMenu) {
        [settingsItem.menu removeItem:settingsItem];
        NSInteger position = 0;
        while (position < applicationMenu.numberOfItems
               && ![applicationMenu itemAtIndex:position].isSeparatorItem)
            ++position;
        if (position < applicationMenu.numberOfItems)
            ++position;
        [applicationMenu insertItem:settingsItem atIndex:position];
    }
}

NSMenu *findHelpSubmenu(NSMenu *mainMenu)
{
    const NSInteger count = [mainMenu numberOfItems];
    for (NSInteger i = 0; i < count; ++i) {
        NSMenuItem *item = [mainMenu itemAtIndex:i];
        if (item == gWindowMenuItem)
            continue;
        NSMenu *sub = [item submenu];
        NSString *title = sub ? [sub title] : [item title];
        if ([title isEqualToString:@"Help"])
            return sub;
    }
    return nil;
}

NSInteger targetInsertIndex(NSMenu *mainMenu)
{
    const NSInteger count = [mainMenu numberOfItems];
    for (NSInteger i = 0; i < count; ++i) {
        NSMenuItem *item = [mainMenu itemAtIndex:i];
        if (item == gWindowMenuItem)
            continue;
        NSMenu *sub = [item submenu];
        NSString *title = sub ? [sub title] : [item title];
        if ([title isEqualToString:@"Help"])
            return i;
    }
    return count;
}

void scheduleDeferredSync()
{
    if (qApp == nullptr)
        return;
    QTimer::singleShot(0, qApp, []() { syncNativeMacOSWindowMenu(); });
}

} // namespace

void syncNativeMacOSWindowMenu()
{
    if (!isCocoaPlatform() || NSApp == nil || gSyncing)
        return;

    gSyncing = true;
    @autoreleasepool {
        ensureNativeWindowMenuCreated();

        NSMenu *mainMenu = [NSApp mainMenu];
        if (mainMenu.numberOfItems > 0) {
            syncNativeSettingsItem(mainMenu);
            NSMenu *currentParent = [gWindowMenuItem menu];
            if (currentParent != nil && currentParent != mainMenu)
                [currentParent removeItem:gWindowMenuItem];

            const NSInteger desiredIndex = targetInsertIndex(mainMenu);
            if ([gWindowMenuItem menu] != mainMenu) {
                [mainMenu insertItem:gWindowMenuItem atIndex:desiredIndex];
            } else {
                const NSInteger currentIndex = [mainMenu indexOfItem:gWindowMenuItem];
                const NSInteger adjustedTarget =
                    (currentIndex < desiredIndex) ? (desiredIndex - 1) : desiredIndex;
                if (currentIndex != adjustedTarget) {
                    [mainMenu removeItem:gWindowMenuItem];
                    [mainMenu insertItem:gWindowMenuItem atIndex:adjustedTarget];
                }
            }

            if ([NSApp windowsMenu] != gWindowsMenu)
                [NSApp setWindowsMenu:gWindowsMenu];

            NSMenu *helpMenu = findHelpSubmenu(mainMenu);
            if (helpMenu != nil && [NSApp helpMenu] != helpMenu)
                [NSApp setHelpMenu:helpMenu];
        }
    }
    gSyncing = false;
}

void installNativeMacOSWindowMenu()
{
    if (gInstalled || !isCocoaPlatform())
        return;
    gInstalled = true;

    @autoreleasepool {
        ensureNativeWindowMenuCreated();

        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        NSNotificationName names[7] = {
            NSApplicationDidFinishLaunchingNotification,
            NSApplicationDidBecomeActiveNotification,
            NSWindowDidBecomeKeyNotification,
            NSWindowDidBecomeMainNotification,
            NSWindowDidMiniaturizeNotification,
            NSWindowDidDeminiaturizeNotification,
            NSWindowWillCloseNotification,
        };
        for (int i = 0; i < 7; ++i) {
            gAppObserverTokens[i] = [[center
                addObserverForName:names[i]
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(NSNotification *) {
                            syncNativeMacOSWindowMenu();
                            scheduleDeferredSync();
                        }] retain];
        }
    }

    QObject::connect(qApp, &QGuiApplication::focusWindowChanged, qApp, [](QWindow *) {
        syncNativeMacOSWindowMenu();
        scheduleDeferredSync();
    });

    syncNativeMacOSWindowMenu();
    scheduleDeferredSync();
}

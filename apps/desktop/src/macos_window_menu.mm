#include "macos_window_menu.h"
#include "app_lifecycle.h"
#include "appearance_settings.h"

#import <AppKit/AppKit.h>
#import <objc/runtime.h>

#include <QGuiApplication>
#include <QMetaObject>
#include <QTimer>

@interface NotesApplicationMenuActions : NSObject
- (void)openSettings:(id)sender;
- (void)openAbout:(id)sender;
- (void)newWindow:(id)sender;
- (void)showAllSpaces:(id)sender;
- (void)openFile:(id)sender;
- (void)openFolder:(id)sender;
@end

@implementation NotesApplicationMenuActions
- (void)openSettings:(id)sender
{
    Q_UNUSED(sender);
    requestAppearanceSettings();
}

- (void)openAbout:(id)sender
{
    Q_UNUSED(sender);
    requestAppearanceAbout();
}

- (void)newWindow:(id)sender
{
    Q_UNUSED(sender);
    requestAppNewWindow();
}

- (void)showAllSpaces:(id)sender
{
    Q_UNUSED(sender);
    requestAppShowAllSpaces();
}

- (void)openFile:(id)sender
{
    Q_UNUSED(sender);
    requestAppOpenFile();
}

- (void)openFolder:(id)sender
{
    Q_UNUSED(sender);
    requestAppOpenFolder();
}
@end

namespace {

using ReopenImp = BOOL (*)(id, SEL, NSApplication *, BOOL);

static bool gInstalled = false;
static bool gReopenInstalled = false;
static bool gSyncing = false;
static bool gDeferredSyncPending = false;
static ReopenImp gOriginalReopenImp = nullptr;
static NotesApplicationMenuActions *gMenuActions = nil;
static NSMenu *gWindowsMenu = nil;
static NSMenuItem *gWindowMenuItem = nil;
static NSMenuItem *gFallbackFileMenuItem = nil;
static NSMenuItem *gFallbackAboutItem = nil;
static id gAppObserverTokens[7] = {nil, nil, nil, nil, nil, nil, nil};

bool isCocoaPlatform()
{
    return qApp != nullptr && QGuiApplication::platformName() == QLatin1String("cocoa");
}

NotesApplicationMenuActions *menuActionsTarget()
{
    if (gMenuActions == nil)
        gMenuActions = [[NotesApplicationMenuActions alloc] init];
    return gMenuActions;
}

BOOL notesApplicationShouldHandleReopen(
    id self, SEL _cmd, NSApplication *sender, BOOL hasVisibleWindows)
{
    BOOL result = YES;
    if (gOriginalReopenImp != nullptr)
        result = gOriginalReopenImp(self, _cmd, sender, hasVisibleWindows);
    if (!hasVisibleWindows)
        requestAppReopen();
    return result;
}

void installReopenHandler()
{
    if (gReopenInstalled || NSApp == nil)
        return;

    id delegate = [NSApp delegate];
    if (delegate == nil)
        return;
    Class delegateClass = object_getClass(delegate);
    if (delegateClass == Nil)
        return;

    SEL reopenSel = @selector(applicationShouldHandleReopen:hasVisibleWindows:);
    if (Method method = class_getInstanceMethod(delegateClass, reopenSel)) {
        gOriginalReopenImp = reinterpret_cast<ReopenImp>(
            method_setImplementation(method, reinterpret_cast<IMP>(notesApplicationShouldHandleReopen)));
    } else {
        NSString *types = [NSString stringWithFormat:@"%s@:@%s", @encode(BOOL), @encode(BOOL)];
        class_addMethod(
            delegateClass,
            reopenSel,
            reinterpret_cast<IMP>(notesApplicationShouldHandleReopen),
            [types UTF8String]);
    }
    gReopenInstalled = true;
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

void ensureFallbackMenusCreated()
{
    NotesApplicationMenuActions *target = menuActionsTarget();

    if (gFallbackAboutItem == nil) {
        gFallbackAboutItem = [[NSMenuItem alloc] initWithTitle:@"About HappyNotes"
                                                        action:@selector(openAbout:)
                                                 keyEquivalent:@""];
        gFallbackAboutItem.target = target;
    }

    if (gFallbackFileMenuItem != nil)
        return;

    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:@"File"];

    NSMenuItem *newWindowItem = [[NSMenuItem alloc] initWithTitle:@"New Window"
                                                           action:@selector(newWindow:)
                                                    keyEquivalent:@"n"];
    newWindowItem.target = target;
    newWindowItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [fileMenu addItem:newWindowItem];
    [newWindowItem release];

    NSMenuItem *showAllSpacesItem = [[NSMenuItem alloc] initWithTitle:@"Show All Spaces…"
                                                               action:@selector(showAllSpaces:)
                                                        keyEquivalent:@"n"];
    showAllSpacesItem.target = target;
    showAllSpacesItem.keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [fileMenu addItem:showAllSpacesItem];
    [showAllSpacesItem release];

    [fileMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *openItem = [[NSMenuItem alloc] initWithTitle:@"Open…"
                                                      action:@selector(openFile:)
                                               keyEquivalent:@"o"];
    openItem.target = target;
    openItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [fileMenu addItem:openItem];
    [openItem release];

    NSMenuItem *openFolderItem = [[NSMenuItem alloc] initWithTitle:@"Open Folder…"
                                                            action:@selector(openFolder:)
                                                     keyEquivalent:@"o"];
    openFolderItem.target = target;
    openFolderItem.keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagShift;
    [fileMenu addItem:openFolderItem];
    [openFolderItem release];

    [fileMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *closeWindowItem = [[NSMenuItem alloc] initWithTitle:@"Close Window"
                                                             action:@selector(performClose:)
                                                      keyEquivalent:@"w"];
    closeWindowItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [fileMenu addItem:closeWindowItem];
    [closeWindowItem release];

    NSMenuItem *topItem = [[NSMenuItem alloc] initWithTitle:@"File"
                                                     action:nil
                                              keyEquivalent:@""];
    [topItem setSubmenu:fileMenu];
    [fileMenu release];

    gFallbackFileMenuItem = topItem;
}

void syncNativeApplicationMenuItems(NSMenu *mainMenu)
{
    NSMenu *applicationMenu = [mainMenu itemAtIndex:0].submenu;
    if (!applicationMenu)
        return;

    NotesApplicationMenuActions *target = menuActionsTarget();
    static NSMenuItem *settingsItem = [[NSMenuItem alloc] initWithTitle:@"Settings…"
                                                                action:@selector(openSettings:)
                                                         keyEquivalent:@","];
    settingsItem.target = target;
    settingsItem.keyEquivalentModifierMask = NSEventModifierFlagCommand;

    bool hasForeignAboutItem = false;
    for (NSMenuItem *item in applicationMenu.itemArray) {
        if (item == settingsItem || item == gFallbackAboutItem || item.isSeparatorItem)
            continue;
        NSString *title = item.title;
        if ([title isEqualToString:@"Preferences…"]
            || [title isEqualToString:@"Preferences..."]) {
            item.hidden = YES;
        } else if (!item.hidden
                   && [title rangeOfString:@"About"
                                   options:(NSCaseInsensitiveSearch | NSAnchoredSearch)].location != NSNotFound) {
            hasForeignAboutItem = true;
        }
    }

    if (hasForeignAboutItem) {
        if (gFallbackAboutItem.menu != nil)
            [gFallbackAboutItem.menu removeItem:gFallbackAboutItem];
    } else if (gFallbackAboutItem.menu != applicationMenu) {
        if (gFallbackAboutItem.menu != nil)
            [gFallbackAboutItem.menu removeItem:gFallbackAboutItem];
        [applicationMenu insertItem:gFallbackAboutItem atIndex:0];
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

bool hasForeignFileMenu(NSMenu *mainMenu)
{
    const NSInteger count = [mainMenu numberOfItems];
    for (NSInteger i = 1; i < count; ++i) {
        NSMenuItem *item = [mainMenu itemAtIndex:i];
        if (item == gFallbackFileMenuItem || item == gWindowMenuItem)
            continue;
        NSMenu *sub = [item submenu];
        NSString *title = sub ? [sub title] : [item title];
        if ([title isEqualToString:@"File"])
            return true;
    }
    return false;
}

void syncFallbackFileMenu(NSMenu *mainMenu)
{
    if (hasForeignFileMenu(mainMenu)) {
        if (gFallbackFileMenuItem.menu != nil)
            [gFallbackFileMenuItem.menu removeItem:gFallbackFileMenuItem];
        return;
    }

    if (gFallbackFileMenuItem.menu != mainMenu) {
        if (gFallbackFileMenuItem.menu != nil)
            [gFallbackFileMenuItem.menu removeItem:gFallbackFileMenuItem];
        const NSInteger insertIndex = mainMenu.numberOfItems > 0 ? 1 : 0;
        [mainMenu insertItem:gFallbackFileMenuItem atIndex:insertIndex];
    } else if ([mainMenu indexOfItem:gFallbackFileMenuItem] != 1 && mainMenu.numberOfItems > 1) {
        [mainMenu removeItem:gFallbackFileMenuItem];
        [mainMenu insertItem:gFallbackFileMenuItem atIndex:1];
    }
}

NSMenu *findHelpSubmenu(NSMenu *mainMenu)
{
    const NSInteger count = [mainMenu numberOfItems];
    for (NSInteger i = 0; i < count; ++i) {
        NSMenuItem *item = [mainMenu itemAtIndex:i];
        if (item == gWindowMenuItem || item == gFallbackFileMenuItem)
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

void syncNativeMacOSWindowMenuNow()
{
    if (!isCocoaPlatform() || NSApp == nil || gSyncing)
        return;

    gSyncing = true;
    @autoreleasepool {
        installReopenHandler();
        ensureNativeWindowMenuCreated();
        ensureFallbackMenusCreated();

        NSMenu *mainMenu = [NSApp mainMenu];
        if (mainMenu.numberOfItems > 0) {
            syncNativeApplicationMenuItems(mainMenu);
            syncFallbackFileMenu(mainMenu);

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

void scheduleDeferredSync()
{
    if (qApp == nullptr || gDeferredSyncPending)
        return;
    gDeferredSyncPending = true;
    QTimer::singleShot(0, qApp, []() {
        gDeferredSyncPending = false;
        syncNativeMacOSWindowMenuNow();
    });
}

} // namespace

void syncNativeMacOSWindowMenu()
{
    syncNativeMacOSWindowMenuNow();
    scheduleDeferredSync();
}

void installNativeMacOSWindowMenu()
{
    if (gInstalled || !isCocoaPlatform())
        return;
    gInstalled = true;

    @autoreleasepool {
        installReopenHandler();
        ensureNativeWindowMenuCreated();
        ensureFallbackMenusCreated();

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
                            syncNativeMacOSWindowMenuNow();
                            scheduleDeferredSync();
                        }] retain];
        }
    }

    QObject::connect(qApp, &QGuiApplication::focusWindowChanged, qApp, [](QWindow *) {
        syncNativeMacOSWindowMenuNow();
        scheduleDeferredSync();
    });

    syncNativeMacOSWindowMenuNow();
    scheduleDeferredSync();
}

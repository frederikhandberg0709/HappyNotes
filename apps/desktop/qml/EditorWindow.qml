import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs as NativeDialogs
import QtQuick.Effects
import QtQuick.Layouts
import Notes.Editor

AppearanceWindow {
    id: window
    width: 860
    height: 480
    visible: false
    // On macOS the content runs under a transparent title bar and the tab bar takes its place.
    flags: macTitleBar ? (Qt.Window | Qt.ExpandedClientAreaHint | Qt.NoTitleBarBackgroundHint) : Qt.Window
    hideNativeTitle: macTitleBar
    // ApplicationWindow insets its content by the title bar's safe area; the layout keeps
    // clear of the traffic lights itself instead.
    topPadding: 0
    leftPadding: 0
    rightPadding: 0
    bottomPadding: 0
    title: {
        const wsSuffix = (workspace && workspace.name) ? " — " + workspace.name : "";
        let prefix = qsTr("Home");
        if (!tabManager.isHomeSelected && activeTabInfo) {
            const mod = activeTabInfo.modified ? "*" : "";
            prefix = mod + (activeTabInfo.displayTitle || activeTabInfo.title || qsTr("Untitled"));
        }
        return prefix + wsSuffix + " — " + qsTr("HappyNotes");
    }

    property int windowId: 0
    property string editorLayoutMode: "page"
    property bool paragraphFocusEnabled: false
    readonly property bool showsPageOutline: editorLayoutMode !== "continuous"
    readonly property bool fullWidthToolbar: GeneralSettings.fullWidthToolbar
    readonly property bool floatingSidebars: GeneralSettings.floatingSidebars
    // Experimental: Space switcher pinned to the bottom of the left sidebar (below any docked
    // panels) whenever that sidebar has panels; it falls back to the tab bar while the sidebar is closed.
    readonly property bool spaceSwitcherInSidebar: GeneralSettings.spaceSwitcherInSidebar && leftSidebarAvailable
    readonly property bool spaceSwitcherInSidebarFooter: spaceSwitcherInSidebar && sidebarOpen
    readonly property int floatingSidebarInset: floatingSidebars ? 8 : 0
    readonly property bool macTitleBar: Qt.platform.os === "osx"
    // Floating sidebars beside the tab bar put their 40 point header 6 points down, so the
    // top row and the traffic lights center 26 points down instead of 20.
    readonly property bool tallTitleBar: macTitleBar && floatingSidebars && !fullWidthToolbar
    readonly property int sidebarTopInset: floatingSidebars ? (tallTitleBar ? 6 : floatingSidebarInset) : 0
    // Gap between the tab bar and floating sidebar cards; the editor page uses the
    // same gap so its top edge lines up with the cards.
    readonly property int floatingToolbarGap: 4
    readonly property real editorPageTopGap: floatingSidebars ? floatingToolbarGap : 30
    // Leading space in the top row that keeps clear of the traffic lights, in window coordinates.
    readonly property real titleBarControlsReserve: macTitleBar && visibility !== Window.FullScreen
        && titleBarIntegration.controlsRect.width > 0
        ? titleBarIntegration.controlsRect.x + titleBarIntegration.controlsRect.width + 10 : 0
    readonly property real floatingSidebarRadius: floatingSidebars ? 12 : 0
    readonly property bool sidebarBlur: floatingSidebars && GeneralSettings.sidebarBlur
        && GraphicsInfo.api !== GraphicsInfo.Software
    // With a full-width toolbar the toggles stay in the toolbar; otherwise an open sidebar
    // hosts its own toggle in the top corner facing the editor.
    readonly property bool sidebarTogglesInsideSidebars: !fullWidthToolbar
    readonly property real sidebarToggleTitleReserve: 34
    readonly property real leftSidebarOccupiedWidth:
        (window.leftSidebarWidth + window.floatingSidebarInset + sidebarDivider.dividerWidth) * sidebarViewport.openProgress
    readonly property real rightSidebarOccupiedWidth:
        (rightSidebarContainer.width + window.floatingSidebarInset + rightSidebarDivider.dividerWidth) * rightSidebarViewport.openProgress
    readonly property real editorLeftInset: window.floatingSidebars ? window.leftSidebarOccupiedWidth : 0
    readonly property real editorRightInset: window.floatingSidebars ? window.rightSidebarOccupiedWidth : 0
    onFullWidthToolbarChanged: {
        if (spaceSwitcherOverlay.isOpen)
            Qt.callLater(spaceSwitcherOverlay.syncAnchorPosition);
    }
    onFloatingSidebarsChanged: {
        if (spaceSwitcherOverlay.isOpen)
            Qt.callLater(spaceSwitcherOverlay.syncAnchorPosition);
    }
    property var windowMenuEntries: []
    property url workspaceFolder
    property var workspace: null
    // App-wide SpaceRegistry (owned by Main.qml).
    property var spaceRegistry: null
    // Known Spaces; re-read whenever the registry's revision changes.
    readonly property var spaceList: spaceRegistry ? (spaceRegistry.revision, spaceRegistry.spaces()) : []
    readonly property var currentSpaceInfo: {
        if (!spaceRegistry || workspaceFolder.toString().length === 0)
            return null;
        void spaceRegistry.revision;
        return spaceRegistry.spaceInfo(workspaceFolder);
    }
    readonly property string currentSpaceName:
        (workspace && workspace.name) ? workspace.name
            : (currentSpaceInfo && currentSpaceInfo.name ? currentSpaceInfo.name : "")
    readonly property string currentSpaceIconKind:
        currentSpaceInfo && currentSpaceInfo.iconKind ? currentSpaceInfo.iconKind : ""
    readonly property string currentSpaceIconValue:
        currentSpaceInfo && currentSpaceInfo.iconValue ? currentSpaceInfo.iconValue : ""
    property string workspaceDirectory: ""
    property bool sidebarShown: true
    property bool explorerOpen: true
    property string explorerDockSide: "left" // "none" | "left" | "right"
    property bool attachmentsOpen: false
    property string attachmentsDockSide: "none"
    property string searchDockSide: "none"
    property bool outlineOpen: false
    property string outlineDockSide: "none"
    property bool globalSearchOpen: false
    property string globalSearchDockSide: "none"
    property bool bookmarksOpen: false
    property string bookmarksDockSide: "none"

    readonly property bool explorerDockedLeft: explorerDockSide === "left"
    readonly property bool explorerDockedRight: explorerDockSide === "right"
    readonly property bool attachmentsDocked: attachmentsDockSide !== "none"
    readonly property bool searchDocked: searchDockSide !== "none"
    readonly property bool outlineDocked: outlineDockSide !== "none"
    readonly property bool globalSearchDocked: globalSearchDockSide !== "none"

    // Floating & symmetric left/right dockable panels (Files + Attachments + Document Search + Global Search + Outline + Bookmarks).
    property bool restoringPanels: false
    property bool restoringSessionTabs: false
    property double lastFolderRefreshMs: 0
    property string activeLeftSidebarPanel: "explorer"
    property var leftSidebarPanelOrder: ["explorer"]
    property bool rightSidebarShown: true
    property string activeRightSidebarPanel: "attachments"
    property var rightSidebarPanelOrder: []
    property int preferredRightSidebarWidth: 0

    function filterEffectivePanelOrder(order) {
        return (order || []).filter(p => {
            if (p === "globalSearch")
                return true;
            if (p === "explorer" || p === "bookmarks")
                return workspace !== null;
            if (p === "attachments")
                return activeAttachmentsView !== null;
            return activeNoteView !== null;
        });
    }

    readonly property var effectiveLeftSidebarPanelOrder: filterEffectivePanelOrder(leftSidebarPanelOrder)
    readonly property string effectiveActiveLeftSidebarPanel: {
        const order = effectiveLeftSidebarPanelOrder;
        if (order.indexOf(activeLeftSidebarPanel) >= 0)
            return activeLeftSidebarPanel;
        return order.length > 0 ? order[0] : "";
    }
    readonly property bool leftSidebarAvailable: effectiveLeftSidebarPanelOrder.length > 0
    readonly property bool sidebarOpen: sidebarShown && leftSidebarAvailable
    readonly property bool sidebarReady: sidebarOpen && sidebarViewport.openProgress === 1
    readonly property int leftSidebarWidth: sidebarDivider.boundedWidth(
        sidebarResizeHandle.dragWidth || sidebarDivider.resetWidth
        || AppearanceSettings.preferredSidebarWidth || sidebarDivider.defaultSidebarWidth)

    readonly property var effectiveRightSidebarPanelOrder: filterEffectivePanelOrder(rightSidebarPanelOrder)
    readonly property string effectiveActiveRightSidebarPanel: {
        const order = effectiveRightSidebarPanelOrder;
        if (order.indexOf(activeRightSidebarPanel) >= 0)
            return activeRightSidebarPanel;
        return order.length > 0 ? order[0] : "";
    }
    readonly property bool rightSidebarAvailable: effectiveRightSidebarPanelOrder.length > 0
    readonly property bool rightSidebarOpen: rightSidebarAvailable && rightSidebarShown
    readonly property bool rightSidebarReady: rightSidebarOpen && rightSidebarViewport.openProgress === 1

    readonly property bool searchPanelActive: activeNoteView !== null && !!activeNoteView.canSearch && !!activeNoteView.searchOpened
    readonly property bool explorerFloatingVisible: workspace !== null && explorerOpen && explorerDockSide === "none"
    readonly property bool attachmentsFloatingVisible: activeAttachmentsView !== null && attachmentsOpen && attachmentsDockSide === "none"
    readonly property bool searchFloatingVisible: searchPanelActive && searchDockSide === "none"
    readonly property bool outlineFloatingVisible: activeNoteView !== null && outlineOpen && outlineDockSide === "none"
    readonly property bool globalSearchFloatingVisible: globalSearchOpen && globalSearchDockSide === "none"
    readonly property bool bookmarksFloatingVisible: workspace !== null && bookmarksOpen && bookmarksDockSide === "none"

    function isPanelShownInSidebar(panelId, dockSide) {
        if (dockSide === "left")
            return sidebarOpen && effectiveActiveLeftSidebarPanel === panelId;
        if (dockSide === "right")
            return rightSidebarOpen && effectiveActiveRightSidebarPanel === panelId;
        return true;
    }

    readonly property bool explorerShownInUi: workspace !== null && explorerOpen && isPanelShownInSidebar("explorer", explorerDockSide)
    readonly property bool explorerReady: explorerShownInUi
        && (explorerDockSide !== "left" || sidebarViewport.openProgress === 1)
        && (explorerDockSide !== "right" || rightSidebarViewport.openProgress === 1)
    readonly property bool attachmentsShownInUi: activeAttachmentsView !== null && attachmentsOpen && isPanelShownInSidebar("attachments", attachmentsDockSide)
    readonly property bool attachmentsReady: attachmentsShownInUi
        && !activeAttachmentsView?.mediaViewer.opened
        && (attachmentsDockSide !== "left" || sidebarViewport.openProgress === 1)
        && (attachmentsDockSide !== "right" || rightSidebarViewport.openProgress === 1)
    readonly property bool searchShownInUi: searchPanelActive && isPanelShownInSidebar("search", searchDockSide)
    readonly property bool outlineShownInUi: activeNoteView !== null && outlineOpen && isPanelShownInSidebar("outline", outlineDockSide)
    readonly property bool globalSearchShownInUi: globalSearchOpen && isPanelShownInSidebar("globalSearch", globalSearchDockSide)
    readonly property bool bookmarksShownInUi: workspace !== null && bookmarksOpen && isPanelShownInSidebar("bookmarks", bookmarksDockSide)

    onExplorerFloatingVisibleChanged: if (explorerFloatingVisible) ensureExplorerFloatingPosition()
    onAttachmentsFloatingVisibleChanged: if (attachmentsFloatingVisible) ensureAttachmentsFloatingPosition()
    onSearchFloatingVisibleChanged: if (searchFloatingVisible) ensureSearchFloatingPosition()
    onOutlineFloatingVisibleChanged: if (outlineFloatingVisible) ensureOutlineFloatingPosition()
    onGlobalSearchFloatingVisibleChanged: if (globalSearchFloatingVisible) ensureGlobalSearchFloatingPosition()
    onBookmarksFloatingVisibleChanged: if (bookmarksFloatingVisible) ensureBookmarksFloatingPosition()
    onExplorerOpenChanged: notifyPanelsSessionChanged(true)
    onExplorerDockSideChanged: notifyPanelsSessionChanged(true)
    onAttachmentsOpenChanged: notifyPanelsSessionChanged(true)
    onAttachmentsDockSideChanged: notifyPanelsSessionChanged(true)
    onSearchDockSideChanged: notifyPanelsSessionChanged(true)
    onSearchPanelActiveChanged: notifyPanelsSessionChanged(true)
    onOutlineOpenChanged: notifyPanelsSessionChanged(true)
    onOutlineDockSideChanged: notifyPanelsSessionChanged(true)
    onGlobalSearchOpenChanged: notifyPanelsSessionChanged(true)
    onGlobalSearchDockSideChanged: notifyPanelsSessionChanged(true)
    onBookmarksOpenChanged: notifyPanelsSessionChanged(true)
    onBookmarksDockSideChanged: notifyPanelsSessionChanged(true)
    onActiveLeftSidebarPanelChanged: notifyPanelsSessionChanged(true)
    onLeftSidebarPanelOrderChanged: notifyPanelsSessionChanged(true)
    onRightSidebarShownChanged: notifyPanelsSessionChanged(true)
    onActiveRightSidebarPanelChanged: notifyPanelsSessionChanged(true)
    onRightSidebarPanelOrderChanged: notifyPanelsSessionChanged(true)
    onPreferredRightSidebarWidthChanged: notifyPanelsSessionChanged(true)
    onTopFloatingPanelChanged: notifyPanelsSessionChanged(true)

    property string topFloatingPanel: "search"
    property var floatingPanelOrder: ["explorer", "attachments", "outline", "bookmarks", "globalSearch", "search"]
    property bool explorerPosInitialized: false
    property real explorerFloatX: 0
    property real explorerFloatY: 0
    property real explorerFloatWidth: 260
    property real explorerFloatHeight: 460
    property bool attachmentsPosInitialized: false
    property real attachmentsFloatX: 0
    property real attachmentsFloatY: 0
    property real attachmentsFloatWidth: 308
    property real attachmentsFloatHeight: 430
    property bool searchPosInitialized: false
    property real searchFloatX: 0
    property real searchFloatY: 0
    property bool outlinePosInitialized: false
    property real outlineFloatX: 0
    property real outlineFloatY: 0
    property real outlineFloatWidth: 276
    property real outlineFloatHeight: 420
    property bool globalSearchPosInitialized: false
    property real globalSearchFloatX: 0
    property real globalSearchFloatY: 0
    property real globalSearchFloatWidth: 340
    property real globalSearchFloatHeight: 460
    property bool bookmarksPosInitialized: false
    property real bookmarksFloatX: 0
    property real bookmarksFloatY: 0
    property real bookmarksFloatWidth: 280
    property real bookmarksFloatHeight: 420
    property string draggingPanel: "" // "" | "explorer" | "attachments" | "search" | "outline" | "globalSearch" | "bookmarks"
    property bool leftDockDropArmed: false
    property bool rightDockDropArmed: false
    property bool allowClose: false
    property bool closedNotified: false
    property var lastNormalGeometry: null

    required property var tabViewFactory
    readonly property alias tabRegistry: tabManager
    readonly property alias tabViewContainer: tabContentContainer
    readonly property alias tabScrollBarOverlay: editorScrollBarOverlay
    readonly property alias tabBarHeight: tabBar.height
    readonly property alias tabNavigation: tabBar
    property bool tornOffWindow: false

    // Live tab views keyed by this window's tab IDs.
    property var tabViews: ({})
    property var tabsList: []
    property var recentFilesList: []
    readonly property var backHistory: {
        tabManager.revision;
        return tabManager.historyEntries(false);
    }
    readonly property var forwardHistory: {
        tabManager.revision;
        return tabManager.historyEntries(true);
    }
    property var activeTabInfo: null
    property var activeTabView: null
    // Callbacks of files opened while they download from the cloud, run once they are open.
    property var pendingOpenCallbacks: ({})
    // The selected note or canvas is still downloading from the cloud.
    readonly property bool activeTabDownloading: !activeTabView && !!activeTabInfo && !!activeTabInfo.fileUrl
        && CloudFiles.pendingCount >= 0 && CloudFiles.isDownloading(activeTabInfo.fileUrl)
    onActiveTabViewChanged: {
        if (toastOverlay.replacesBottomControls)
            toastOverlay.dismiss();
    }
    readonly property bool actionPromptActive: toastOverlay.replacesBottomControls
    readonly property bool dragCursorActive: (active && activeTabView?.cardMoveActive === true)
        || tabBar.dragActive
        || (!noteSidebar.isMobilePlatform && noteSidebar.dragActive && !noteSidebar.dropTargetForbidden)
    onDragCursorActiveChanged: tabManager.setDragCursorActive(dragCursorActive)
    readonly property var activeDocumentView: activeTabView?.isEditableDocument ? activeTabView : null
    readonly property var diskWarningView: {
        if (activeDocumentView?.diskWarning)
            return activeDocumentView;
        const inlineNote = activeDocumentView?.isCanvasTab ? activeDocumentView.markdownEditor : null;
        return inlineNote?.diskWarning ? inlineNote : null;
    }
    readonly property var activeNoteView: (activeTabView && activeTabView.isNoteTab) ? activeTabView : null
    readonly property var activeAttachmentsView: activeNoteView ?? (activeTabView?.isCanvasTab ? activeTabView : null)
    readonly property string activeFileUrl: (!tabManager.isHomeSelected && activeTabInfo && activeTabInfo.fileUrl) ? activeTabInfo.fileUrl : ""
    readonly property bool activeTabIsEmpty: !tabManager.isHomeSelected && activeTabInfo !== null && activeTabInfo.kind === "empty"
    readonly property bool otherModalBlocked: unsavedDialog.opened || closeWindowConfirmDialog.opened
        || renameDialog.opened || trashConfirmDialog.opened || errorDialog.visible || saveDialog.visible
        || helpDialogs.anyOpened || !!activeTabView?.hasOpenDialog || spaceSwitcherOverlay.dialogOpen
    readonly property bool modalBlocked: otherModalBlocked || openQuicklyOverlay.isOpen

    // Hover preview state shared across Files sidebar and Tab bar (independent acceleration per surface).
    property var pendingPreview: null
    property var activePreview: null
    readonly property string activeSidebarPreviewUrl: (activePreview && activePreview.source === "sidebar") ? activePreview.url : ""
    readonly property string activeAttachmentsPreviewKey: (activePreview && activePreview.source === "attachments") ? activePreview.key : ""
    readonly property int activeTabPreviewId: (activePreview && activePreview.source === "tab") ? activePreview.tabId : 0

    onOtherModalBlockedChanged: {
        if (otherModalBlocked && openQuicklyOverlay.isOpen)
            openQuicklyOverlay.close(false);
    }

    onModalBlockedChanged: {
        if (modalBlocked) {
            if (spaceSwitcherOverlay.isOpen && !spaceSwitcherOverlay.dialogOpen)
                spaceSwitcherOverlay.close(false);
            noteSidebar.cancelDrag();
            tabBar.cancelDrag(false);
            dismissHoverPreview("all", true, false);
        }
    }

    onXChanged: recordNormalGeometry()
    onYChanged: recordNormalGeometry()
    onWidthChanged: {
        repositionActivePreview();
        if (explorerPosInitialized) {
            const pt = clampFloatingPosition("explorer", explorerFloatX, explorerFloatY);
            explorerFloatX = pt.x;
            explorerFloatY = pt.y;
        }
        if (attachmentsPosInitialized) {
            const pt = clampFloatingPosition("attachments", attachmentsFloatX, attachmentsFloatY);
            attachmentsFloatX = pt.x;
            attachmentsFloatY = pt.y;
        }
        if (searchPosInitialized) {
            const pt = clampFloatingPosition("search", searchFloatX, searchFloatY);
            searchFloatX = pt.x;
            searchFloatY = pt.y;
        }
        if (outlinePosInitialized) {
            const pt = clampFloatingPosition("outline", outlineFloatX, outlineFloatY);
            outlineFloatX = pt.x;
            outlineFloatY = pt.y;
        }
        if (globalSearchPosInitialized) {
            const pt = clampFloatingPosition("globalSearch", globalSearchFloatX, globalSearchFloatY);
            globalSearchFloatX = pt.x;
            globalSearchFloatY = pt.y;
        }
        if (bookmarksPosInitialized) {
            const pt = clampFloatingPosition("bookmarks", bookmarksFloatX, bookmarksFloatY);
            bookmarksFloatX = pt.x;
            bookmarksFloatY = pt.y;
        }
        recordNormalGeometry();
    }
    onHeightChanged: {
        repositionActivePreview();
        if (explorerPosInitialized) {
            const pt = clampFloatingPosition("explorer", explorerFloatX, explorerFloatY);
            explorerFloatX = pt.x;
            explorerFloatY = pt.y;
        }
        if (attachmentsPosInitialized) {
            const pt = clampFloatingPosition("attachments", attachmentsFloatX, attachmentsFloatY);
            attachmentsFloatX = pt.x;
            attachmentsFloatY = pt.y;
        }
        if (searchPosInitialized) {
            const pt = clampFloatingPosition("search", searchFloatX, searchFloatY);
            searchFloatX = pt.x;
            searchFloatY = pt.y;
        }
        if (outlinePosInitialized) {
            const pt = clampFloatingPosition("outline", outlineFloatX, outlineFloatY);
            outlineFloatX = pt.x;
            outlineFloatY = pt.y;
        }
        if (globalSearchPosInitialized) {
            const pt = clampFloatingPosition("globalSearch", globalSearchFloatX, globalSearchFloatY);
            globalSearchFloatX = pt.x;
            globalSearchFloatY = pt.y;
        }
        if (bookmarksPosInitialized) {
            const pt = clampFloatingPosition("bookmarks", bookmarksFloatX, bookmarksFloatY);
            bookmarksFloatX = pt.x;
            bookmarksFloatY = pt.y;
        }
        recordNormalGeometry();
    }
    onVisibilityChanged: recordNormalGeometry()

    function recordNormalGeometry() {
        if (!window.visible || window.visibility !== Window.Windowed)
            return;
        const w = Math.round(window.width);
        const h = Math.round(window.height);
        if (w < 320 || h < 240)
            return;
        const nextX = Math.round(window.x);
        const nextY = Math.round(window.y);
        if (lastNormalGeometry && lastNormalGeometry.x === nextX && lastNormalGeometry.y === nextY && lastNormalGeometry.width === w && lastNormalGeometry.height === h) {
            return;
        }
        lastNormalGeometry = {
            x: nextX,
            y: nextY,
            width: w,
            height: h
        };
        if (windowId > 0)
            geometrySessionChanged(windowId, true, nextX, nextY, w, h);
    }

    function currentNormalGeometry() {
        if (window.visible && window.visibility === Window.Windowed && window.width >= 320 && window.height >= 240) {
            return {
                x: Math.round(window.x),
                y: Math.round(window.y),
                width: Math.round(window.width),
                height: Math.round(window.height)
            };
        }
        return lastNormalGeometry;
    }

    function currentTabsSessionJson() {
        return tabManager.serializeSessionTabs();
    }

    function currentPanelsSessionJson() {
        return JSON.stringify({
            explorerOpen: !!explorerOpen,
            explorerDockSide: explorerDockSide || "left",
            attachmentsOpen: !!attachmentsOpen,
            attachmentsDockSide: attachmentsDockSide || "none",
            searchOpen: !!searchPanelActive,
            searchDockSide: searchDockSide || "none",
            outlineOpen: !!outlineOpen,
            outlineDockSide: outlineDockSide || "none",
            globalSearchOpen: !!globalSearchOpen,
            globalSearchDockSide: globalSearchDockSide || "none",
            bookmarksOpen: !!bookmarksOpen,
            bookmarksDockSide: bookmarksDockSide || "none",
            activeLeftSidebarPanel: activeLeftSidebarPanel || "explorer",
            leftSidebarPanelOrder: Array.isArray(leftSidebarPanelOrder) ? leftSidebarPanelOrder.slice() : [],
            rightSidebarShown: !!rightSidebarShown,
            activeRightSidebarPanel: activeRightSidebarPanel || "attachments",
            rightSidebarPanelOrder: Array.isArray(rightSidebarPanelOrder) ? rightSidebarPanelOrder.slice() : [],
            preferredRightSidebarWidth: Math.max(0, Math.round(preferredRightSidebarWidth || 0)),
            topFloatingPanel: topFloatingPanel || "search",
            explorerFloat: explorerPosInitialized ? {
                x: Math.round(explorerFloatX),
                y: Math.round(explorerFloatY),
                width: Math.round(explorerFloatWidth),
                height: Math.round(explorerFloatHeight)
            } : null,
            attachmentsFloat: attachmentsPosInitialized ? {
                x: Math.round(attachmentsFloatX),
                y: Math.round(attachmentsFloatY),
                width: Math.round(attachmentsFloatWidth),
                height: Math.round(attachmentsFloatHeight)
            } : null,
            searchFloat: searchPosInitialized ? {
                x: Math.round(searchFloatX),
                y: Math.round(searchFloatY)
            } : null,
            outlineFloat: outlinePosInitialized ? {
                x: Math.round(outlineFloatX),
                y: Math.round(outlineFloatY),
                width: Math.round(outlineFloatWidth),
                height: Math.round(outlineFloatHeight)
            } : null,
            globalSearchFloat: globalSearchPosInitialized ? {
                x: Math.round(globalSearchFloatX),
                y: Math.round(globalSearchFloatY),
                width: Math.round(globalSearchFloatWidth),
                height: Math.round(globalSearchFloatHeight)
            } : null,
            bookmarksFloat: bookmarksPosInitialized ? {
                x: Math.round(bookmarksFloatX),
                y: Math.round(bookmarksFloatY),
                width: Math.round(bookmarksFloatWidth),
                height: Math.round(bookmarksFloatHeight)
            } : null
        });
    }

    function notifyPanelsSessionChanged(persistNow) {
        if (restoringPanels || windowId <= 0)
            return;
        panelsSessionChanged(windowId, currentPanelsSessionJson(), !!persistNow);
    }

    function restoreSessionPanels(panels) {
        if (!panels)
            return;
        restoringPanels = true;
        try {
            function normalizeSide(raw, fallback) {
                if (raw === "left" || raw === "right")
                    return raw;
                if (raw === "none" || raw === "floating")
                    return "none";
                return fallback;
            }
            function buildSideOrder(rawList, side) {
                const list = Array.isArray(rawList) ? rawList : [];
                const out = [];
                const all = ["explorer", "attachments", "search", "outline", "globalSearch", "bookmarks"];
                for (let i = 0; i < list.length; ++i) {
                    const name = list[i];
                    if (panelDockSide(name) === side && out.indexOf(name) < 0)
                        out.push(name);
                }
                for (let i = 0; i < all.length; ++i) {
                    const name = all[i];
                    if (panelDockSide(name) === side && out.indexOf(name) < 0)
                        out.push(name);
                }
                return out;
            }

            preferredRightSidebarWidth = Math.max(0, Math.round(panels.preferredRightSidebarWidth || 0));
            explorerDockSide = normalizeSide(panels.explorerDockSide, "left");
            attachmentsDockSide = normalizeSide(panels.attachmentsDockSide, "none");
            searchDockSide = normalizeSide(panels.searchDockSide, "none");
            outlineDockSide = normalizeSide(panels.outlineDockSide, "none");
            globalSearchDockSide = normalizeSide(panels.globalSearchDockSide, "none");
            bookmarksDockSide = normalizeSide(panels.bookmarksDockSide, "none");

            const nextLeftOrder = buildSideOrder(panels.leftSidebarPanelOrder, "left");
            leftSidebarPanelOrder = nextLeftOrder;
            if (nextLeftOrder.indexOf(panels.activeLeftSidebarPanel) >= 0)
                activeLeftSidebarPanel = panels.activeLeftSidebarPanel;
            else if (nextLeftOrder.length > 0)
                activeLeftSidebarPanel = nextLeftOrder[0];
            else
                activeLeftSidebarPanel = "explorer";

            const nextRightOrder = buildSideOrder(panels.rightSidebarPanelOrder, "right");
            rightSidebarPanelOrder = nextRightOrder;
            if (nextRightOrder.indexOf(panels.activeRightSidebarPanel) >= 0)
                activeRightSidebarPanel = panels.activeRightSidebarPanel;
            else if (nextRightOrder.length > 0)
                activeRightSidebarPanel = nextRightOrder[0];
            else
                activeRightSidebarPanel = "attachments";

            rightSidebarShown = panels.rightSidebarShown !== false;
            const savedTop = (floatingPanelOrder || []).indexOf(panels.topFloatingPanel) >= 0
                ? panels.topFloatingPanel
                : "search";
            raiseFloatingPanel(savedTop);

            if (panels.hasExplorerFloat) {
                explorerFloatWidth = Math.max(220, Math.min(480, Math.round(panels.explorerFloatWidth || 260)));
                explorerFloatHeight = Math.max(220, Math.min(window.height - 16, Math.round(panels.explorerFloatHeight || 460)));
                const expPt = clampFloatingPosition("explorer", panels.explorerFloatX || 0, panels.explorerFloatY || 0);
                explorerFloatX = expPt.x;
                explorerFloatY = expPt.y;
                explorerPosInitialized = true;
            }
            if (panels.hasAttachmentsFloat) {
                attachmentsFloatWidth = Math.max(250, Math.min(480, Math.round(panels.attachmentsFloatWidth || 308)));
                attachmentsFloatHeight = Math.max(220, Math.min(window.height - 16, Math.round(panels.attachmentsFloatHeight || 430)));
                const attPt = clampFloatingPosition("attachments", panels.attachmentsFloatX || 0, panels.attachmentsFloatY || 0);
                attachmentsFloatX = attPt.x;
                attachmentsFloatY = attPt.y;
                attachmentsPosInitialized = true;
            }
            if (panels.hasSearchFloat) {
                const searchPt = clampFloatingPosition("search", panels.searchFloatX || 0, panels.searchFloatY || 0);
                searchFloatX = searchPt.x;
                searchFloatY = searchPt.y;
                searchPosInitialized = true;
            }
            if (panels.hasOutlineFloat) {
                outlineFloatWidth = Math.max(220, Math.min(440, Math.round(panels.outlineFloatWidth || 276)));
                outlineFloatHeight = Math.max(200, Math.min(window.height - 16, Math.round(panels.outlineFloatHeight || 420)));
                const outPt = clampFloatingPosition("outline", panels.outlineFloatX || 0, panels.outlineFloatY || 0);
                outlineFloatX = outPt.x;
                outlineFloatY = outPt.y;
                outlinePosInitialized = true;
            }
            if (panels.hasGlobalSearchFloat) {
                globalSearchFloatWidth = Math.max(260, Math.min(520, Math.round(panels.globalSearchFloatWidth || 340)));
                globalSearchFloatHeight = Math.max(240, Math.min(window.height - 16, Math.round(panels.globalSearchFloatHeight || 460)));
                const gsPt = clampFloatingPosition("globalSearch", panels.globalSearchFloatX || 0, panels.globalSearchFloatY || 0);
                globalSearchFloatX = gsPt.x;
                globalSearchFloatY = gsPt.y;
                globalSearchPosInitialized = true;
            }
            if (panels.hasBookmarksFloat) {
                bookmarksFloatWidth = Math.max(220, Math.min(480, Math.round(panels.bookmarksFloatWidth || 280)));
                bookmarksFloatHeight = Math.max(200, Math.min(window.height - 16, Math.round(panels.bookmarksFloatHeight || 420)));
                const bmPt = clampFloatingPosition("bookmarks", panels.bookmarksFloatX || 0, panels.bookmarksFloatY || 0);
                bookmarksFloatX = bmPt.x;
                bookmarksFloatY = bmPt.y;
                bookmarksPosInitialized = true;
            }

            explorerOpen = panels.explorerOpen !== false
                || (explorerDockSide === "left" && sidebarShown && activeLeftSidebarPanel === "explorer")
                || (explorerDockSide === "right" && rightSidebarShown && activeRightSidebarPanel === "explorer");

            attachmentsOpen = !!panels.attachmentsOpen
                || (attachmentsDockSide === "left" && sidebarShown && activeLeftSidebarPanel === "attachments")
                || (attachmentsDockSide === "right" && rightSidebarShown && activeRightSidebarPanel === "attachments");
            if (attachmentsOpen && activeAttachmentsView)
                activeAttachmentsView.refreshAttachments();

            outlineOpen = !!panels.outlineOpen
                || (outlineDockSide === "left" && sidebarShown && activeLeftSidebarPanel === "outline")
                || (outlineDockSide === "right" && rightSidebarShown && activeRightSidebarPanel === "outline");
            if (outlineOpen && activeNoteView)
                activeNoteView.refreshOutline();

            globalSearchOpen = !!panels.globalSearchOpen
                || (globalSearchDockSide === "left" && sidebarShown && activeLeftSidebarPanel === "globalSearch")
                || (globalSearchDockSide === "right" && rightSidebarShown && activeRightSidebarPanel === "globalSearch");

            bookmarksOpen = !!panels.bookmarksOpen
                || (bookmarksDockSide === "left" && sidebarShown && activeLeftSidebarPanel === "bookmarks")
                || (bookmarksDockSide === "right" && rightSidebarShown && activeRightSidebarPanel === "bookmarks");

            const shouldOpenSearch = !!panels.searchOpen
                || (searchDockSide === "left" && sidebarShown && activeLeftSidebarPanel === "search")
                || (searchDockSide === "right" && rightSidebarShown && activeRightSidebarPanel === "search");
            if (shouldOpenSearch && activeNoteView && activeNoteView.canSearch)
                activeNoteView.searchOpened = true;
        } finally {
            restoringPanels = false;
            leftSidebarContentHost.snapToActivePanel();
            rightSidebarContentHost.snapToActivePanel();
        }
    }

    function hasModifiedTabs() {
        syncAllModifiedStates(true);
        const modifiedIds = tabManager.modifiedTabIds() || [];
        return modifiedIds.length > 0;
    }

    signal newWindowRequested(int sourceWindowId)
    signal launchWindowRequested
    signal openFileInNewWindowRequested(int sourceWindowId, var entry)
    signal itemRenamedGlobally(int sourceWindowId, string oldUrl, string newUrl, string newName, bool isDir)
    signal itemsMovedGlobally(int sourceWindowId, var movedItems)
    signal itemTrashedGlobally(int sourceWindowId, string targetUrl, bool isDir)
    signal bookmarksChangedGlobally(int sourceWindowId)
    signal windowActivated(int windowId)
    signal folderChanged(int windowId, url folderUrl)
    // Emitted before the window stops showing a Space, with the tabs to remember for it.
    signal spaceLeaving(int windowId, string spaceUrl, string tabsJson)
    // Asks Main.qml to open a Space here (or in a new window), or to focus a window showing it.
    signal spaceSwitchRequested(int windowId, string spaceUrl, bool newWindow)
    signal windowClosed(int windowId)
    signal tabsSessionChanged(int windowId, string tabsJson)
    signal panelsSessionChanged(int windowId, string panelsJson, bool persistNow)
    signal geometrySessionChanged(int windowId, bool hasGeometry, int x, int y, int width, int height)
    signal quitRequested
    signal editorLayoutModeRequested(string mode)
    signal bringAllToFrontRequested
    signal activateWindowRequested(int windowId, bool isLaunch)

    onEditorLayoutModeChanged: {
        paginatedLayoutAction.checked = (editorLayoutMode === "page");
        singlePageLayoutAction.checked = (editorLayoutMode === "singlePage");
        fullWidthLayoutAction.checked = (editorLayoutMode === "continuous");
    }

    ActionGroup {
        id: editorLayoutActionGroup
        exclusive: true
    }

    TabManager {
        id: tabManager
    }
    LocalNote {
        id: workspaceNote
    }
    HoverPreviewController {
        id: sidebarPreviewController
    }
    HoverPreviewController {
        id: attachmentsPreviewController
    }
    HoverPreviewController {
        id: tabPreviewController
    }
    HoverPreviewController {
        id: editorPreviewController
        initialDelayMs: 500
    }
    MediaImageStore {
        id: previewThumbnailStore
        onThumbnailUpdated: function (fileUrl) {
            window.handlePreviewThumbnailUpdated(fileUrl);
        }
    }
    Timer {
        id: hoverPreviewTimer
        repeat: false
        onTriggered: window.triggerHoverPreview()
    }
    Timer {
        id: hoverPreviewLoadingTimer
        interval: 150
        repeat: false
        onTriggered: window.showHoverLoadingPlaceholder()
    }
    Timer {
        id: snapshotWarmup
        interval: 180
        onTriggered: {
            const target = window.pendingPreview;
            if (target && window.isPreviewTargetStillEligible(target))
                fileSnapshots.queueCapture(target.url, target.kind, true);
        }
    }
    WorkspaceWatcher {
        id: workspaceWatcher
        onChanged: {
            if (window.workspace !== null && window.workspaceFolder.toString().length > 0)
                window.refreshFolder(window.workspaceFolder, false, true);
        }
    }

    Connections {
        target: tabManager
        function onRevisionChanged() {
            window.syncTabState();
        }
    }

    Connections {
        target: CloudFiles
        function onFileDownloaded(file, ok) {
            window.handleCloudFileDownloaded(file, ok);
        }
    }

    Connections {
        target: window.activeNoteView
        function onSearchFocusRequested(focusReplace) {
            window.handleSearchFocusRequested(focusReplace);
        }
    }

    Binding {
        target: window.activeNoteView
        property: "searchOverlayClearance"
        when: window.activeNoteView !== null
        value: window.searchFloatingVisible && window.searchFloatY < tabBar.height + 90
            ? (documentSearchPanel.floatingHeight + 22)
            : 0
    }

    onActiveChanged: {
        if (active) {
            if (windowId > 0)
                windowActivated(windowId);
            if (workspace !== null && workspaceFolder.toString().length > 0
                    && Date.now() - lastFolderRefreshMs >= 500)
                refreshFolder(workspaceFolder, false, true);
        } else {
            if (spaceSwitcherOverlay.isOpen && !spaceSwitcherOverlay.dialogOpen)
                spaceSwitcherOverlay.close(false);
            noteSidebar.cancelDrag();
            dismissHoverPreview("all", true, false);
        }
    }

    function sidebarFileDropTarget(source, x, y, entries) {
        const view = activeDocumentView;
        if (modalBlocked || !view?.acceptsSidebarFileDrop)
            return null;

        const point = view.mapFromItem(source, x, y);
        if (point.x < 0 || point.x >= view.width || point.y < view.topInset || point.y >= view.height)
            return null;

        const urls = entries.filter(entry => !entry.isDir && view.sidebarDropKinds.includes(entry.kind))
            .map(entry => entry.url);
        return urls.length ? { view, point, urls } : null;
    }

    function previewControllerFor(source) {
        if (source === "attachments")
            return attachmentsPreviewController;
        if (source === "tab")
            return tabPreviewController;
        if (source === "editor")
            return editorPreviewController;
        return sidebarPreviewController;
    }

    function isPreviewTargetStillEligible(target) {
        const allowQuickOpenTooltip = target && target.kind === "button-tooltip" && target.key && target.key.startsWith("button:quick-open-");
        const blocked = allowQuickOpenTooltip ? window.otherModalBlocked : window.modalBlocked;
        if (!target || !target.anchorItem || !window.active || blocked)
            return false;
        if (target.kind === "button-tooltip")
            return target.anchorItem.hovered;
        if (target.source === "sidebar") {
            return window.explorerReady && !noteSidebar.dragActive && !noteSidebar.contextMenuOpen && !!target.anchorItem.hovered;
        }
        if (target.source === "attachments") {
            return window.attachmentsReady && !attachmentsPanel.contextMenuOpen && !!target.anchorItem.hovered;
        }
        if (target.source === "tab") {
            return tabBar.visible && !tabBar.dragActive && !!target.anchorItem.hovered && !target.anchorItem.selected && !target.anchorItem.closing;
        }
        if (target.source === "editor") {
            return !!target.anchorItem.visible
                && typeof target.anchorItem.isSourceMediaHoverActive === "function"
                && target.anchorItem.isSourceMediaHoverActive(target.key);
        }
        return false;
    }

    function anchorRectForPreviewTarget(target) {
        if (!target || !target.anchorItem)
            return null;
        if (target.source === "sidebar") {
            if (!window.explorerReady || noteSidebar.dragActive || !noteSidebar.rowVisibleInList(target.anchorItem))
                return null;
            const mapped = target.anchorItem.mapToItem(window.contentItem, 0, 0);
            const panelOrigin = noteSidebar.mapToItem(window.contentItem, 0, 0);
            return {
                x: panelOrigin.x,
                y: mapped.y,
                width: noteSidebar.width,
                height: target.anchorItem.height
            };
        }
        if (target.source === "attachments") {
            if (!window.attachmentsReady || attachmentsPanel.contextMenuOpen || !attachmentsPanel.itemVisibleInView(target.anchorItem))
                return null;
            const mapped = target.anchorItem.mapToItem(window.contentItem, 0, 0);
            const panelOrigin = attachmentsPanel.mapToItem(window.contentItem, 0, 0);
            return {
                x: panelOrigin.x,
                y: mapped.y,
                width: attachmentsPanel.width,
                height: target.anchorItem.height
            };
        }
        if (target.source === "tab") {
            if (!tabBar.visible || tabBar.dragActive || target.anchorItem.closing || target.anchorItem.selected || !tabBar.tabVisibleInBar(target.anchorItem)) {
                return null;
            }
            const mapped = target.anchorItem.mapToItem(window.contentItem, target.anchorItem.mouseAreaX, 0);
            return {
                x: mapped.x,
                y: mapped.y,
                width: target.anchorItem.targetWidth,
                height: target.anchorItem.height
            };
        }
        if (target.source === "editor") {
            if (!target.anchorItem.visible || typeof target.anchorItem.sourceMediaAnchorRect !== "function")
                return null;
            return target.anchorItem.sourceMediaAnchorRect(target.key, window.contentItem);
        }
        return null;
    }

    function hideActiveOverlay(preview, immediate) {
        if (preview && preview.kind === "folder")
            folderTooltipOverlay.hideTooltip(!!immediate);
        else if (preview && preview.kind === "button-tooltip")
            preview.anchorItem.shown = false;
        else
            hoverPreviewOverlay.hideOverlay(!!immediate);
    }

    function repositionActivePreview() {
        if (!activePreview)
            return;
        if (activePreview.kind === "folder") {
            if (!folderTooltipOverlay.isOpen)
                return;
            const tooltipAnchor = anchorRectForPreviewTarget(activePreview);
            if (!tooltipAnchor) {
                dismissHoverPreview(activePreview.source, true, false);
                return;
            }
            const layout = sidebarPreviewController.tooltipPosition(tooltipAnchor.x, tooltipAnchor.y, tooltipAnchor.width, tooltipAnchor.height, activePreview.width, activePreview.height, window.width, window.height, folderTooltipOverlay.cornerRadius, folderTooltipOverlay.arrowHalfHeight);
            folderTooltipOverlay.updateLayout(activePreview.width, activePreview.height, layout.x, layout.y, layout.arrowSide, layout.arrowCenterY);
            return;
        }
        if (!hoverPreviewOverlay.isOpen)
            return;
        const anchor = anchorRectForPreviewTarget(activePreview);
        if (!anchor) {
            dismissHoverPreview(activePreview.source, true, false);
            return;
        }
        const controller = previewControllerFor(activePreview.source);
        const pos = controller.overlayPosition(anchor.x, anchor.y, anchor.width, anchor.height, activePreview.width, activePreview.height, window.width, window.height, activePreview.preferredEdge);
        hoverPreviewOverlay.updatePosition(pos.x, pos.y);
    }

    function formatFolderTooltipSummary(fileCount, folderCount) {
        const files = Math.max(0, Number(fileCount) || 0);
        const folders = Math.max(0, Number(folderCount) || 0);
        const filesLabel = files === 1 ? qsTr("1 file") : qsTr("%1 files").arg(files);
        const foldersLabel = folders === 1 ? qsTr("1 folder") : qsTr("%1 folders").arg(folders);
        return qsTr("%1, %2").arg(filesLabel).arg(foldersLabel);
    }

    function presentFolderTooltip(target, recordShown) {
        if (!isPreviewTargetStillEligible(target))
            return;
        const controller = previewControllerFor(target.source);
        if (recordShown && !controller.markPreviewShown(target.key))
            return;
        const anchor = anchorRectForPreviewTarget(target);
        if (!anchor) {
            dismissHoverPreview(target.source, true, false);
            return;
        }
        const stats = workspaceNote.folderStats(target.url);
        if (!stats || stats.error) {
            dismissHoverPreview(target.source, true, false);
            return;
        }
        const summary = formatFolderTooltipSummary(stats.fileCount, stats.folderCount);
        const measured = folderTooltipOverlay.measureSize(summary);
        const layout = controller.tooltipPosition(anchor.x, anchor.y, anchor.width, anchor.height, measured.width, measured.height, window.width, window.height, folderTooltipOverlay.cornerRadius, folderTooltipOverlay.arrowHalfHeight);
        hoverPreviewOverlay.hideOverlay(true);
        activePreview = {
            source: target.source,
            key: target.key,
            url: target.url,
            kind: "folder",
            tabId: 0,
            anchorItem: target.anchorItem,
            preferredEdge: target.preferredEdge,
            width: measured.width,
            height: measured.height
        };
        folderTooltipOverlay.showTooltip(target.url, summary, measured.width, measured.height, layout.x, layout.y, layout.arrowSide, layout.arrowCenterY);
    }

    function handleHoverEntered(source, key, url, kind, tabId, anchorItem, preferredEdge, options) {
        const allowQuickOpenTooltip = kind === "button-tooltip" && key && key.startsWith("button:quick-open-");
        const blocked = allowQuickOpenTooltip ? window.otherModalBlocked : window.modalBlocked;
        if (!window.active || blocked || sidebarResizeHandle.pressed || rightSidebarResizeHandle.pressed || !anchorItem)
            return;
        if (source === "sidebar" && (!window.explorerReady || noteSidebar.dragActive || noteSidebar.contextMenuOpen))
            return;
        if (source === "attachments" && (!window.attachmentsReady || attachmentsPanel.contextMenuOpen))
            return;
        if (source === "tab" && (!tabBar.visible || tabBar.dragActive))
            return;
        if (pendingPreview && pendingPreview.source !== source)
            dismissHoverPreview(pendingPreview.source, false, true);
        if (activePreview && activePreview.source !== source)
            dismissHoverPreview(activePreview.source, false, true);

        const controller = previewControllerFor(source);
        const decision = controller.hoverEnter(key || "", kind || "", Date.now());
        hoverPreviewTimer.stop();
        hoverPreviewLoadingTimer.stop();
        snapshotWarmup.stop();

        if (pendingPreview && pendingPreview.source === source && pendingPreview.kind === "video" && pendingPreview.url !== (url || "")) {
            previewThumbnailStore.cancelVideoThumbnails();
        }

        if (decision.dismissCurrent && activePreview && activePreview.source === source) {
            hideActiveOverlay(activePreview, false);
            activePreview = null;
        }

        if (decision.shouldSchedule) {
            pendingPreview = {
                source: source,
                key: key,
                url: url || "",
                kind: kind || "",
                tabId: tabId || 0,
                anchorItem: anchorItem,
                preferredEdge: preferredEdge || "right",
                isMissing: !!(options && options.isMissing),
                isRemote: !!(options && options.isRemote),
                useDirectImage: !!(options && (options.useDirectImage || options.isRemote))
            };
            if (options && options.immediate) {
                triggerHoverPreview();
            } else {
                hoverPreviewTimer.interval = Math.max(1, decision.delayMs);
                hoverPreviewTimer.restart();
                if ((kind === "canvas" || kind === "markdown") && decision.delayMs > snapshotWarmup.interval)
                    snapshotWarmup.restart();
            }
        } else if (pendingPreview && pendingPreview.source === source && pendingPreview.key !== (key || "")) {
            if (pendingPreview.kind === "video")
                previewThumbnailStore.cancelVideoThumbnails();
            pendingPreview = null;
        }
    }

    function handleHoverExited(source, key, anchorItem) {
        if (!key)
            return;
        if (anchorItem) {
            const matchesPending = pendingPreview && pendingPreview.source === source && pendingPreview.anchorItem === anchorItem;
            const matchesActive = activePreview && activePreview.source === source && activePreview.anchorItem === anchorItem;
            if (!matchesPending && !matchesActive)
                return;
        }
        const controller = previewControllerFor(source);
        const decision = controller.hoverExit(key, Date.now());
        if (decision.cancelTimer && pendingPreview && pendingPreview.source === source) {
            hoverPreviewTimer.stop();
            hoverPreviewLoadingTimer.stop();
            if (pendingPreview.kind === "video")
                previewThumbnailStore.cancelVideoThumbnails();
            if (pendingPreview.useDirectImage && pendingPreview.kind === "image")
                remotePreviewProbe.source = "";
            pendingPreview = null;
        }
        if (decision.shouldDismiss && activePreview && activePreview.source === source) {
            if (activePreview.kind === "video")
                previewThumbnailStore.cancelVideoThumbnails();
            if (activePreview.useDirectImage && activePreview.kind === "image")
                remotePreviewProbe.source = "";
            hideActiveOverlay(activePreview, false);
            activePreview = null;
        }
    }

    function dismissHoverPreview(source, immediate, recordAcceleration) {
        const now = Date.now();
        if (source === "all") {
            hoverPreviewTimer.stop();
            hoverPreviewLoadingTimer.stop();
            previewThumbnailStore.cancelVideoThumbnails();
            remotePreviewProbe.source = "";
            pendingPreview = null;
            sidebarPreviewController.dismiss(now, !!recordAcceleration);
            attachmentsPreviewController.dismiss(now, !!recordAcceleration);
            tabPreviewController.dismiss(now, !!recordAcceleration);
            editorPreviewController.dismiss(now, !!recordAcceleration);
            hoverPreviewOverlay.hideOverlay(!!immediate);
            folderTooltipOverlay.hideTooltip(!!immediate);
            if (activePreview && activePreview.kind === "button-tooltip")
                hideActiveOverlay(activePreview, immediate);
            activePreview = null;
            return;
        }

        previewControllerFor(source).dismiss(now, !!recordAcceleration);
        if (pendingPreview && pendingPreview.source === source) {
            hoverPreviewTimer.stop();
            hoverPreviewLoadingTimer.stop();
            if (pendingPreview.kind === "video")
                previewThumbnailStore.cancelVideoThumbnails();
            if (pendingPreview.useDirectImage && pendingPreview.kind === "image")
                remotePreviewProbe.source = "";
            pendingPreview = null;
        }
        if (activePreview && activePreview.source === source) {
            if (activePreview.kind === "video")
                previewThumbnailStore.cancelVideoThumbnails();
            if (activePreview.useDirectImage && activePreview.kind === "image")
                remotePreviewProbe.source = "";
            hideActiveOverlay(activePreview, immediate);
            activePreview = null;
        }
    }

    function presentHoverPreview(target, status, cacheKey, width, height, content, errorMessage) {
        if (!isPreviewTargetStillEligible(target))
            return;
        const controller = previewControllerFor(target.source);
        if (!controller.markPreviewShown(target.key))
            return;
        const anchor = anchorRectForPreviewTarget(target);
        if (!anchor) {
            dismissHoverPreview(target.source, true, false);
            return;
        }
        const pos = controller.overlayPosition(anchor.x, anchor.y, anchor.width, anchor.height, width, height, window.width, window.height, target.preferredEdge);
        folderTooltipOverlay.hideTooltip(true);
        activePreview = {
            source: target.source,
            key: target.key,
            url: target.url,
            kind: target.kind,
            tabId: target.tabId,
            anchorItem: target.anchorItem,
            preferredEdge: target.preferredEdge,
            isMissing: !!target.isMissing,
            isRemote: !!target.isRemote,
            useDirectImage: !!target.useDirectImage,
            width: width,
            height: height
        };
        hoverPreviewOverlay.showOverlay(target.source + ":" + target.key, target.kind, status, cacheKey, width, height, pos.x, pos.y, content, errorMessage || "");
    }

    function triggerHoverPreview() {
        const target = pendingPreview;
        if (!isPreviewTargetStillEligible(target)) {
            pendingPreview = null;
            return;
        }

        if (target.kind === "folder") {
            pendingPreview = null;
            presentFolderTooltip(target, true);
            return;
        }

        if (target.kind === "button-tooltip") {
            pendingPreview = null;
            if (previewControllerFor(target.source).markPreviewShown(target.key)) {
                activePreview = target;
                target.anchorItem.shown = true;
            }
            return;
        }

        if (target.kind === "markdown" || target.kind === "canvas") {
            pendingPreview = null;
            presentFileSnapshot(target, fileSnapshots.preview(target.url, target.kind));
            return;
        }

        if (target.kind === "image" || target.kind === "video") {
            if (target.isMissing) {
                pendingPreview = null;
                const msg = target.kind === "video"
                    ? qsTr("Video not found")
                    : qsTr("Image not found");
                const size = hoverPreviewOverlay.measureTooltipSize(msg);
                presentHoverPreview(target, "tooltip", "", size.width, size.height, null, msg);
                return;
            }

            if (target.kind === "image" && target.useDirectImage) {
                if (remotePreviewProbe.source.toString() !== target.url) {
                    remotePreviewProbe.source = "";
                    remotePreviewProbe.source = target.url;
                    if (pendingPreview !== target)
                        return;
                }
                if (remotePreviewProbe.status === Image.Ready) {
                    const size = previewControllerFor(target.source).imagePreviewSize(
                        remotePreviewProbe.sourceSize.width, remotePreviewProbe.sourceSize.height);
                    pendingPreview = null;
                    presentHoverPreview(target, "ready", "", size.width, size.height, { remoteImageUrl: target.url });
                } else if (remotePreviewProbe.status === Image.Error) {
                    pendingPreview = null;
                    presentHoverPreview(target, "failed", "", 200, 140, null, qsTr("Failed to load image"));
                } else {
                    hoverPreviewLoadingTimer.restart();
                }
                return;
            }

            const dpr = window.screen ? window.screen.devicePixelRatio : 1.0;
            const res = previewThumbnailStore.requestThumbnail(target.url, dpr, target.kind === "video");
            if (res.status === "ready") {
                pendingPreview = null;
                presentHoverPreview(target, "ready", res.cacheKey || "", res.previewWidth, res.previewHeight);
            } else if (res.status === "failed") {
                pendingPreview = null;
                presentHoverPreview(target, "failed", "", res.previewWidth, res.previewHeight);
            } else {
                // Fast local decodes finish in a few milliseconds; delay showing
                // the loading spinner briefly to avoid an unnecessary placeholder flash.
                hoverPreviewLoadingTimer.restart();
            }
        }
    }

    function presentFileSnapshot(target, snapshot) {
        const markdown = target.kind === "markdown";
        const inset = markdown ? 0 : 2 * hoverPreviewOverlay.contentInset;
        const width = snapshot.status === "ready" ? snapshot.pixelWidth / fileSnapshots.pixelRatio + inset
            : markdown ? fileSnapshots.markdownPreviewWidth : 200;
        const height = snapshot.status === "ready" ? snapshot.pixelHeight / fileSnapshots.pixelRatio + inset
            : markdown ? fileSnapshots.markdownPreviewHeight : 200;
        presentHoverPreview(target, snapshot.status, "", width, height, snapshot);
    }

    function showHoverLoadingPlaceholder() {
        const target = pendingPreview;
        if (!isPreviewTargetStillEligible(target))
            return;
        presentHoverPreview(target, "loading", "", 200, 250);
    }

    function handleRemotePreviewProbeStatusChanged() {
        const url = remotePreviewProbe.source.toString();
        if (!url || (remotePreviewProbe.status !== Image.Ready && remotePreviewProbe.status !== Image.Error))
            return;
        const target = (pendingPreview && pendingPreview.useDirectImage && pendingPreview.kind === "image" && pendingPreview.url === url)
            ? pendingPreview
            : ((activePreview && activePreview.useDirectImage && activePreview.kind === "image" && activePreview.url === url)
                ? activePreview
                : null);
        if (!target)
            return;
        hoverPreviewLoadingTimer.stop();
        if (!isPreviewTargetStillEligible(target))
            return;
        if (pendingPreview === target)
            pendingPreview = null;
        if (remotePreviewProbe.status === Image.Ready) {
            const size = previewControllerFor(target.source).imagePreviewSize(
                remotePreviewProbe.sourceSize.width, remotePreviewProbe.sourceSize.height);
            presentHoverPreview(target, "ready", "", size.width, size.height, { remoteImageUrl: url });
        } else {
            presentHoverPreview(target, "failed", "", 200, 140, null, qsTr("Failed to load image"));
        }
    }

    function handlePreviewThumbnailUpdated(fileUrl) {
        if (!fileUrl)
            return;
        const target = (pendingPreview && pendingPreview.url === fileUrl) ? pendingPreview : ((activePreview && activePreview.url === fileUrl) ? activePreview : null);
        if (!target || (target.kind !== "image" && target.kind !== "video"))
            return;
        hoverPreviewLoadingTimer.stop();
        if (!isPreviewTargetStillEligible(target))
            return;
        const dpr = window.screen ? window.screen.devicePixelRatio : 1.0;
        const res = previewThumbnailStore.requestThumbnail(fileUrl, dpr, target.kind === "video");
        if (res.status === "ready") {
            if (pendingPreview === target)
                pendingPreview = null;
            presentHoverPreview(target, "ready", res.cacheKey || "", res.previewWidth, res.previewHeight);
        } else if (res.status === "failed") {
            if (pendingPreview === target)
                pendingPreview = null;
            presentHoverPreview(target, "failed", "", res.previewWidth, res.previewHeight);
        }
    }

    function handleSidebarRowHoverEntered(entry, rowItem) {
        if (!entry)
            return;
        const preferredEdge = explorerDockedRight ? "left" : "right";
        handleHoverEntered("sidebar", entry.url || "", entry.url || "", entry.isDir ? "folder" : (entry.kind || ""), 0, rowItem, preferredEdge);
    }

    function handleSidebarRowHoverExited(url) {
        handleHoverExited("sidebar", url);
    }

    function attachmentsPreferredPreviewEdge() {
        if (attachmentsDockSide === "right")
            return "left";
        if (attachmentsDockSide === "left")
            return "right";
        const panelOrigin = attachmentsPanel.mapToItem(window.contentItem, 0, 0);
        return (panelOrigin.x + attachmentsPanel.width * 0.5) > (window.width * 0.5) ? "left" : "right";
    }

    function handleAttachmentsItemHoverEntered(attachment, rowItem) {
        if (!attachment)
            return;
        const hasFile = !attachment.isMissing && !!(attachment.fileUrl && attachment.fileUrl.length > 0);
        // Notes and canvases preview from their snapshot, like in the Files panel.
        const documentKind = hasFile && !attachment.isRemote && !attachment.isImage && !attachment.isVideo
            ? workspaceNote.fileKind(attachment.fileUrl) : "";
        const isDocument = documentKind === "markdown" || documentKind === "canvas";
        const canPreview = hasFile && (isDocument
            || ((!attachment.isRemote || attachmentsPanel.allowRemoteMedia) && (attachment.isImage || attachment.isVideo)));
        const kind = !canPreview ? "" : isDocument ? documentKind : (attachment.isVideo ? "video" : "image");
        const key = attachment.id || attachment.fileUrl || "";
        handleHoverEntered("attachments", key, canPreview ? (attachment.fileUrl || "") : "", kind, 0, rowItem, attachmentsPreferredPreviewEdge(), {
            isRemote: !!attachment.isRemote,
            useDirectImage: !!attachment.isImage && (!!attachment.isRemote || attachment.format === "SVG")
        });
    }

    function handleAttachmentsItemHoverExited(key, rowItem) {
        handleHoverExited("attachments", key, rowItem);
    }

    function handleTabHoverEntered(tabInfo, tabItem) {
        if (!tabInfo || !tabInfo.tabId)
            return;
        const url = tabInfo.url || "";
        let kind = tabInfo.kind || "";
        if (kind === "note" && url && workspaceNote.fileKind(url) === "markdown")
            kind = "markdown";
        handleHoverEntered("tab", "tab:" + tabInfo.tabId, url, kind, tabInfo.tabId, tabItem, "below");
    }

    function handleTabHoverExited(tabId) {
        if (!tabId)
            return;
        handleHoverExited("tab", "tab:" + tabId);
    }

    function handleEditorMediaHoverEntered(key, url, kind, isMissing, isRemote, noteView, immediate) {
        if (!key || !noteView)
            return;
        handleHoverEntered("editor", key, url || "", kind || "image", 0, noteView, "below", {
            isMissing: !!isMissing,
            isRemote: !!isRemote,
            immediate: !!immediate
        });
    }

    function handleEditorMediaHoverExited(key) {
        if (!key)
            return;
        handleHoverExited("editor", key);
    }

    function promoteEditorMediaHoverImmediate(key) {
        if (!key)
            return false;
        if (activePreview && activePreview.source === "editor" && activePreview.key === key)
            return true;
        if (pendingPreview && pendingPreview.source === "editor" && pendingPreview.key === key) {
            hoverPreviewTimer.stop();
            triggerHoverPreview();
            return true;
        }
        return false;
    }

    function dismissEditorMediaPreview(immediate, recordAcceleration) {
        dismissHoverPreview("editor", !!immediate, !!recordAcceleration);
    }

    function updateButtonTooltipHover(tooltip) {
        if (tooltip.hovered)
            handleHoverEntered(tooltip.hoverSource, tooltip.hoverKey, "", "button-tooltip", 0, tooltip, "");
        else
            handleHoverExited(tooltip.hoverSource, tooltip.hoverKey);
    }

    function tabsEqual(first, second) {
        if (!first || !second || first.length !== second.length)
            return false;
        for (let i = 0; i < first.length; ++i) {
            const a = first[i];
            const b = second[i];
            if (a.id !== b.id || a.kind !== b.kind || a.title !== b.title || a.baseName !== b.baseName || a.visibleExtension !== b.visibleExtension || a.displayTitle !== b.displayTitle || a.fileUrl !== b.fileUrl || !!a.modified !== !!b.modified)
                return false;
        }
        return true;
    }

    function syncTabState() {
        const nextTabs = tabManager.tabs() || [];
        if (!tabsEqual(tabsList, nextTabs))
            tabsList = nextTabs;
        recentFilesList = tabManager.recentFiles() || [];
        activeTabInfo = tabManager.isHomeSelected ? null : (tabManager.selectedTab() || null);

        const selectedId = tabManager.isHomeSelected ? 0 : tabManager.selectedTabId;
        if (!restoringSessionTabs && selectedId > 0 && !tabViews[selectedId]
                && activeTabInfo && activeTabInfo.fileUrl && activeTabInfo.fileUrl.length > 0
                && fileReadyToOpen(activeTabInfo.fileUrl, fileTabKind(activeTabInfo.fileUrl, activeTabInfo.kind))) {
            const kind = fileTabKind(activeTabInfo.fileUrl, activeTabInfo.kind);
            const view = prepareFileTabView(activeTabInfo.fileUrl, activeTabInfo.title || "", kind, false);
            if (view) {
                view.tabId = selectedId;
                if (!view.isEditableDocument) {
                    view.fileUrl = activeTabInfo.fileUrl;
                    view.fileName = activeTabInfo.title || "";
                }
                tabViews[selectedId] = view;
                if (view.isEditableDocument) {
                    if (view.fileName !== activeTabInfo.title || (view.fileUrl && view.fileUrl !== activeTabInfo.fileUrl))
                        tabManager.updateTab(selectedId, view.fileName, view.fileUrl || activeTabInfo.fileUrl, view.modified);
                    Qt.callLater(view.focusEditor);
                }
            } else {
                tabManager.closeTab(selectedId);
                return;
            }
        }

        const keys = Object.keys(tabViews);
        for (let i = 0; i < keys.length; ++i) {
            const key = keys[i];
            const view = tabViews[key];
            if (!view)
                continue;
            const isCurrent = selectedId > 0 && Number(key) === selectedId;
            view.visible = isCurrent;
            view.isCurrentTab = isCurrent;
        }

        activeTabView = (selectedId > 0 && tabViews[selectedId]) ? tabViews[selectedId] : null;
        if (windowId > 0)
            tabsSessionChanged(windowId, tabManager.serializeSessionTabs());
    }

    function syncAllModifiedStates(flushAutoSave = false) {
        const keys = Object.keys(tabViews);
        for (let i = 0; i < keys.length; ++i) {
            const view = tabViews[keys[i]];
            if (view && view.isEditableDocument) {
                if (flushAutoSave)
                    view.flushAutoSave();
                else
                    view.updateModified();
                tabManager.setTabModified(view.tabId, view.modified);
            }
        }
    }

    function destroyTabView(tabId) {
        const view = tabViews[tabId];
        if (!view)
            return;
        delete tabViews[tabId];
        if (activeTabView === view)
            activeTabView = null;
        view.visible = false;
        view.destroy();
    }

    function destroyAllTabViews() {
        const keys = Object.keys(tabViews);
        for (let i = 0; i < keys.length; ++i) {
            const view = tabViews[keys[i]];
            if (view) {
                view.visible = false;
                view.destroy();
            }
        }
        tabViews = ({});
        activeTabView = null;
    }

    function revealSavedTabFile(url) {
        if (workspace && workspaceFolder.toString().length > 0) {
            refreshFolder(workspaceFolder, false, true);
            noteSidebar.revealFile(url, true);
        }
    }

    function queueCanvasSnapshot(url) {
        fileSnapshots.queueCapture(url, "canvas");
    }

    function queueMarkdownSnapshot(url) {
        if (url && workspaceNote.fileKind(url) === "markdown")
            fileSnapshots.queueCapture(url, "markdown");
    }

    function refreshNoteFromCanvas(url) {
        queueMarkdownSnapshot(url);
        const view = tabViews[tabManager.findTabIdByUrl(url)];
        if (view?.isNoteTab)
            view.checkDiskForChanges();
    }

    function createNoteTabView(tabId) {
        return tabViewFactory.createTabView("note", window, tabId);
    }

    // Notes and canvases are read as soon as their tab view is made, which would freeze the
    // app while a cloud provider downloads the file. Such a tab shows a loading indicator
    // until the file is local, and gets its view then.
    function fileReadyToOpen(url, kind) {
        return (kind !== "note" && kind !== "canvas") || CloudFiles.ensureLocal(url);
    }

    function handleCloudFileDownloaded(url, ok) {
        const tabId = tabManager.findTabIdByUrl(url);
        const onOpened = pendingOpenCallbacks[url];
        delete pendingOpenCallbacks[url];
        // Other tabs without a view try again when they are selected.
        if (tabId <= 0 || tabViews[tabId] || tabManager.isHomeSelected || tabId !== tabManager.selectedTabId)
            return;
        if (!ok) {
            const info = tabManager.tabById(tabId);
            performCloseTab(tabId);
            showFileError(qsTr("Could not open file"),
                qsTr("“%1” could not be downloaded. Check your internet connection and try again.")
                    .arg(info?.title || decodeURIComponent(url.split("/").pop())));
            return;
        }
        syncTabState();
        if (onOpened && tabViews[tabId])
            onOpened();
    }

    function prepareFileTabView(url, name, kind, silent) {
        const view = tabViewFactory.createTabView(kind, window, 0, url, name);
        if (view && view.isEditableDocument && !view.loadFile(url, silent)) {
            view.destroy();
            return null;
        }
        return view;
    }

    function installFileTabView(tabId, view) {
        dismissHoverPreview("all", true, false);
        destroyTabView(tabId);
        view.tabId = tabId;
        if (!view.isEditableDocument) {
            const info = tabManager.tabById(tabId);
            view.fileUrl = info.fileUrl;
            view.fileName = info.title;
        }
        tabViews[tabId] = view;
        syncTabState();
        if (view.isEditableDocument)
            Qt.callLater(view.focusEditor);
    }

    function moveTabTo(target, tabId, index) {
        if (target === window || !target || closedNotified || target.closedNotified)
            return false;
        const view = tabViews[tabId];
        if (view && view.isEditableDocument) {
            view.updateModified();
            tabManager.setTabModified(tabId, view.modified);
        }

        const newId = target.tabRegistry.importTab(tabManager, tabId, index);
        if (newId <= 0)
            return false;

        delete tabViews[tabId];
        if (view) {
            view.visible = false;
            view.isCurrentTab = false;
            view.parent = target.tabViewContainer;
            view.tabId = newId;
            view.tabHost = target;
            target.tabViews[newId] = view;
        }
        tabManager.closeTab(tabId);
        target.syncTabState();
        return true;
    }

    function refreshFolder(url, resetExpansion, silent) {
        const result = workspaceNote.listFolder(url);
        if (result.error) {
            if (!silent)
                showFileError(qsTr("Could not read folder"), result.error);
            return false;
        }
        workspace = result;
        lastFolderRefreshMs = Date.now();
        workspaceDirectory = workspaceNote.workspaceDirectory();
        noteSidebar.setWorkspace(result, !!resetExpansion);
        if (activeAttachmentsView)
            activeAttachmentsView.refreshAttachments();
        if (activeNoteView && typeof activeNoteView.refreshMediaStatus === "function")
            activeNoteView.refreshMediaStatus();
        globalSearchPanel.refreshResults();
        // Re-check bookmark targets (files may have been added or removed outside the app).
        bookmarkStore.reload();
        if (activePreview && activePreview.kind === "folder" && folderTooltipOverlay.isOpen)
            presentFolderTooltip(activePreview, false);
        return true;
    }

    function openFolder(url) {
        if (!refreshFolder(url, true, false))
            return false;

        workspaceFolder = url;
        openDialog.currentFolder = url;
        saveDialog.currentFolder = url;
        if (windowId > 0)
            folderChanged(windowId, url);
        if (sidebarOpen && effectiveActiveLeftSidebarPanel === "explorer")
            noteSidebar.focusFiles();
        return true;
    }

    function requestSwitchSpace(url, newWindow) {
        if (modalBlocked || !url || url.toString().length === 0)
            return;
        spaceSwitchRequested(windowId, url.toString(), !!newWindow);
    }

    function noteLeavingSpace() {
        const current = workspaceFolder.toString();
        if (current.length > 0 && windowId > 0)
            spaceLeaving(windowId, current, tabManager.serializeSessionTabs());
    }

    // Replaces this window's Space with `url` (already validated by Main.qml). Unsaved tabs are
    // prompted for, the current Space's tabs are remembered and closed, and the tabs last open
    // in the new Space are restored. A window without a Space keeps its tabs.
    function switchSpace(url) {
        if (modalBlocked)
            return;
        const current = workspaceFolder.toString();
        if (current.length > 0 && spaceRegistry && spaceRegistry.sameFolder(current, url))
            return;
        if (current.length === 0) {
            openFolder(url);
            return;
        }

        syncAllModifiedStates(true);
        promptUnsavedTabsForQuit(function () {
            noteLeavingSpace();
            const ids = tabManager.allTabIds() || [];
            for (let i = 0; i < ids.length; ++i)
                performCloseTab(ids[i]);
            selectHomeTab();
            if (!openFolder(url))
                return;
            const saved = spaceRegistry ? spaceRegistry.savedTabs(url) : null;
            if (saved && saved.tabs && saved.tabs.length > 0)
                restoreSessionTabs(saved.tabs, saved.selectedTabIndex);
        }, null);
    }

    function setSidebarShown(shown) {
        if (!shown) {
            if (noteSidebar.activeFocus) {
                if (activeDocumentView)
                    activeDocumentView.focusEditor();
                else
                    workspaceArea.forceActiveFocus();
            }
            noteSidebar.cancelDrag();
        }
        dismissHoverPreview("all", true, false);
        sidebarShown = shown;
        AppearanceSettings.sidebarShown = shown;
    }

    function openEmptyTab() {
        if (modalBlocked)
            return;
        tabManager.openEmptyTab();
    }

    function startBlankNoteInCurrentEmptyTab() {
        if (!activeTabIsEmpty || !activeTabInfo)
            return;
        const tabId = activeTabInfo.id;
        if (!tabManager.convertEmptyTabToUntitled(tabId, qsTr("Untitled")))
            return;
        const view = createNoteTabView(tabId);
        if (!view)
            return;
        tabViews[tabId] = view;
        syncTabState();
        Qt.callLater(view.focusEditor);
    }

    function restoreSessionTabs(savedTabs, selectedTabIndex) {
        const list = savedTabs || [];
        const restoredEntries = [];

        restoringSessionTabs = true;
        try {
            for (let i = 0; i < list.length; ++i) {
                const item = list[i];
                if (!item || !item.kind)
                    continue;
                if (item.kind === "empty") {
                    const tabId = tabManager.openEmptyTab();
                    if (tabId > 0)
                        restoredEntries.push({
                            origIndex: i,
                            tabId: tabId
                        });
                } else if (item.kind === "untitled") {
                    const tabId = tabManager.openUntitledTab(item.title || qsTr("Untitled"));
                    const view = tabId > 0 ? createNoteTabView(tabId) : null;
                    if (view) {
                        tabViews[tabId] = view;
                        restoredEntries.push({
                            origIndex: i,
                            tabId: tabId
                        });
                    } else if (tabId > 0) {
                        tabManager.closeTab(tabId);
                    }
                } else if (item.fileUrl && item.fileUrl.length > 0) {
                    const kind = fileTabKind(item.fileUrl, item.kind);
                    const res = tabManager.appendFileTab(item.fileUrl, item.title || "", kind);
                    if (!res || !res.tabId)
                        continue;
                    restoredEntries.push({
                        origIndex: i,
                        tabId: res.tabId
                    });
                }
            }
        } finally {
            restoringSessionTabs = false;
        }

        if (selectedTabIndex >= 0 && restoredEntries.length > 0) {
            let targetTabId = 0;
            for (let i = 0; i < restoredEntries.length; ++i) {
                if (restoredEntries[i].origIndex === selectedTabIndex) {
                    targetTabId = restoredEntries[i].tabId;
                    break;
                }
            }
            if (targetTabId <= 0) {
                for (let i = restoredEntries.length - 1; i >= 0; --i) {
                    if (restoredEntries[i].origIndex < selectedTabIndex) {
                        targetTabId = restoredEntries[i].tabId;
                        break;
                    }
                }
            }
            if (targetTabId <= 0)
                targetTabId = restoredEntries[0].tabId;
            selectTabById(targetTabId);
            syncTabState();
        } else {
            selectHomeTab();
        }
        tabManager.resetHistory();
    }

    function requestOpenFile(entry) {
        if (entry && entry.url)
            openFileInTab(entry.url, entry.name || "", entry.kind || "note");
    }

    function fileTabKind(url, kind) {
        if (kind === "image" || kind === "video" || kind === "canvas")
            return kind;
        const detected = workspaceNote.fileKind(url);
        return detected === "canvas" || detected === "image" || detected === "video" ? detected : "note";
    }

    function openFileInTab(url, name, kind, onOpened) {
        kind = fileTabKind(url, kind);
        const existingId = tabManager.findTabIdByUrl(url);
        if (existingId > 0) {
            selectTabById(existingId);
            if (onOpened)
                onOpened();
            return;
        }

        if (!fileReadyToOpen(url, kind)) {
            // The tab opens right away and loads once the file has downloaded.
            const pending = tabManager.openFileTab(url, name, kind);
            if (pending && pending.tabId > 0 && onOpened)
                pendingOpenCallbacks[url] = onOpened;
            return;
        }

        const view = prepareFileTabView(url, name, kind, false);
        if (!view)
            return;
        const result = tabManager.openFileTab(view.isEditableDocument ? view.fileUrl : url,
            view.isEditableDocument ? view.fileName : name, kind);
        if (!result || !result.tabId) {
            view.destroy();
            return;
        }
        if (result.reusedExisting && tabViews[result.tabId]) {
            view.destroy();
            selectTabById(result.tabId);
        } else {
            installFileTabView(result.tabId, view);
        }
        if (onOpened)
            onOpened();
    }

    function requestHistoryNavigation(forward, index) {
        if (modalBlocked)
            return;
        const entry = (forward ? forwardHistory : backHistory)[index];
        if (!entry)
            return;

        let view = null;
        // A file still downloading gets its view once it is local, like a newly opened one.
        if (entry.tabId < 0 && fileReadyToOpen(entry.url, fileTabKind(entry.url, entry.kind))) {
            view = prepareFileTabView(entry.url, entry.name, entry.kind, false);
            if (!view)
                return;
        }

        const tabId = tabManager.jumpToHistoryEntry(forward, index);
        if (tabId < 0) {
            if (view)
                view.destroy();
            return;
        }
        if (view) {
            installFileTabView(tabId, view);
        } else {
            syncTabState();
            dismissHoverPreview("all", true, false);
            if (activeDocumentView)
                Qt.callLater(activeDocumentView.focusEditor);
        }
    }

    function selectHomeTab() {
        tabManager.selectHome();
    }

    function selectTabById(tabId) {
        if (!tabManager.selectTab(tabId))
            return;
        if (activeDocumentView)
            Qt.callLater(activeDocumentView.focusEditor);
    }

    function performCloseTab(tabId) {
        const result = tabManager.closeTab(tabId);
        destroyTabView(tabId);
        syncTabState();
        if (result && result.closed && activeDocumentView)
            Qt.callLater(activeDocumentView.focusEditor);
    }

    function requestCloseTab(tabId, afterClose) {
        const view = tabViews[tabId];
        if (view && view.isEditableDocument) {
            view.flushAutoSave();
            tabManager.setTabModified(tabId, view.modified);
            if (view.modified) {
                tabManager.selectTab(tabId);
                unsavedDialog.targetTabId = tabId;
                unsavedDialog.targetTitle = view.fileName || qsTr("Untitled");
                unsavedDialog.onProceed = function () {
                    performCloseTab(tabId);
                    if (afterClose)
                        afterClose();
                };
                unsavedDialog.onCancel = null;
                unsavedDialog.open();
                return;
            }
        }
        performCloseTab(tabId);
        if (afterClose)
            afterClose();
    }

    function requestCloseTabsSequence(tabIds, index) {
        if (!tabIds || index >= tabIds.length)
            return;
        const tabId = tabIds[index];
        if (!tabManager.tabById(tabId)) {
            requestCloseTabsSequence(tabIds, index + 1);
            return;
        }
        requestCloseTab(tabId, function () {
            requestCloseTabsSequence(tabIds, index + 1);
        });
    }

    function requestCloseOtherTabs(keepTabId) {
        const ids = tabManager.otherTabIds(keepTabId) || [];
        requestCloseTabsSequence(ids, 0);
    }

    function requestCloseAllTabs() {
        const ids = tabManager.allTabIds() || [];
        requestCloseTabsSequence(ids, 0);
    }

    function requestOpenTabInNewWindow(tabId) {
        const info = tabManager.tabById(tabId);
        if (!info || !info.fileUrl || info.fileUrl.length === 0)
            return;
        const finishMoveToNewWindow = function () {
            const latest = tabManager.tabById(tabId);
            if (!latest || !latest.fileUrl || latest.fileUrl.length === 0)
                return;
            window.openFileInNewWindowRequested(window.windowId, {
                url: latest.fileUrl,
                name: latest.title || "",
                kind: latest.kind || "note"
            });
            performCloseTab(tabId);
        };

        const view = tabViews[tabId];
        if (view && view.isEditableDocument) {
            view.flushAutoSave();
            tabManager.setTabModified(tabId, view.modified);
            if (view.modified) {
                tabManager.selectTab(tabId);
                unsavedDialog.targetTabId = tabId;
                unsavedDialog.targetTitle = view.fileName || qsTr("Untitled");
                unsavedDialog.onProceed = finishMoveToNewWindow;
                unsavedDialog.onCancel = null;
                unsavedDialog.open();
                return;
            }
        }

        finishMoveToNewWindow();
    }

    function revealTabInFileManager(tabId) {
        const info = tabManager.tabById(tabId);
        if (!info || !info.fileUrl || info.fileUrl.length === 0)
            return;
        revealUrlInFileManager(info.fileUrl);
    }

    function revealUrlInFileManager(url) {
        if (!url || url.toString().length === 0)
            return;
        const err = workspaceNote.revealInFileManager(url);
        if (err && err.length > 0)
            showFileError(qsTr("Could not reveal item"), err);
    }

    function copyFileToClipboard(entry) {
        if (!entry || !entry.url)
            return;
        const err = workspaceNote.copyFileToClipboard(entry.url);
        if (err && err.length > 0)
            showFileError(qsTr("Could not copy file"), err);
    }

    function copyPathToClipboard(url) {
        if (!url)
            return;
        const path = workspaceNote.localFilePath(url);
        if (path && path.length > 0)
            workspaceNote.copyTextToClipboard(path);
    }

    function createFileInFolder(folderUrl, kind) {
        if (!folderUrl)
            return;
        const result = kind === "canvas" ? workspaceNote.createCanvasFile(folderUrl)
            : workspaceNote.createMarkdownFile(folderUrl);
        if (!result || result.error) {
            showFileError(qsTr("Could not create file"), (result && result.error) || qsTr("An error occurred."));
            return;
        }
        if (noteSidebar.folderUrl.length > 0 && folderUrl !== noteSidebar.folderUrl)
            noteSidebar.expandFolder(folderUrl, false);
        if (workspace !== null && workspaceFolder.toString().length > 0)
            refreshFolder(workspaceFolder, false, true);
        openFileInTab(result.url, "", kind, function () {
            noteSidebar.selectUrl(result.url);
            openRenameDialog(result);
        });
    }

    function createFolderInFolder(parentUrl) {
        if (!parentUrl)
            return;
        const result = workspaceNote.createFolder(parentUrl);
        if (!result || result.error) {
            showFileError(qsTr("Could not create folder"), (result && result.error) || qsTr("An error occurred."));
            return;
        }
        if (noteSidebar.folderUrl.length > 0 && parentUrl !== noteSidebar.folderUrl)
            noteSidebar.expandFolder(parentUrl, false);
        if (workspace !== null && workspaceFolder.toString().length > 0)
            refreshFolder(workspaceFolder, false, true);
        noteSidebar.selectUrl(result.url);
        openRenameDialog(result);
    }

    function duplicateSidebarItem(entry) {
        if (!entry || !entry.url)
            return;
        const result = workspaceNote.duplicateItem(entry.url);
        if (!result || result.error) {
            showFileError(qsTr("Could not duplicate"), (result && result.error) || qsTr("An error occurred."));
            return;
        }
        if (workspace !== null && workspaceFolder.toString().length > 0)
            refreshFolder(workspaceFolder, false, true);
        noteSidebar.selectUrl(result.url);
    }

    function openRenameDialog(entry) {
        if (!entry || !entry.url)
            return;
        renameDialog.openForItem(entry);
    }

    // Takes one entry or a list of entries (a sidebar multi-selection). A list that
    // crossed a `var` signal is a sequence, not a JS array, so Array.isArray() is false.
    function openTrashConfirmDialog(entries) {
        if (!entries)
            return;
        const list = entries.url !== undefined ? [entries] : entries;
        const targets = [];
        for (let i = 0; i < list.length; ++i) {
            const entry = list[i];
            if (entry && entry.url)
                targets.push({ url: entry.url, name: entry.name || "", isDir: !!entry.isDir });
        }
        if (!targets.length)
            return;
        trashConfirmDialog.targets = targets;
        trashConfirmDialog.open();
    }

    function performTrashItems(targets) {
        if (!targets || !targets.length)
            return;
        const errors = [];
        let trashedAny = false;
        for (const target of targets) {
            const result = workspaceNote.trashItem(target.url);
            if (!result || result.error) {
                const reason = (result && result.error) || qsTr("An error occurred.");
                errors.push(targets.length > 1 ? qsTr("“%1”: %2").arg(target.name).arg(reason) : reason);
                continue;
            }
            const resolvedUrl = result.url || target.url;
            const resolvedIsDir = result.isDir !== undefined ? !!result.isDir : target.isDir;
            applyItemTrashed(resolvedUrl, resolvedIsDir, true);
            itemTrashedGlobally(window.windowId, resolvedUrl, resolvedIsDir);
            trashedAny = true;
        }
        // The refresh drops trashed rows from the sidebar selection; failed ones stay selected.
        if (trashedAny && workspace !== null && workspaceFolder.toString().length > 0)
            refreshFolder(workspaceFolder, false, true);
        if (errors.length)
            showFileError(qsTr("Could not move to Trash"), errors.join("\n"));
    }

    function openCanvasFileUrls() {
        const urls = [];
        for (const tabId in tabViews) {
            const view = tabViews[tabId];
            if (view?.isCanvasTab && view.fileUrl && view.fileUrl.length > 0)
                urls.push(view.fileUrl);
        }
        return urls;
    }

    function rewriteClosedCanvasesForRelocations(relocations, skipCanvasUrls) {
        if (!workspaceFolder || !workspaceFolder.toString().length || !relocations || !relocations.length)
            return 0;
        return workspaceNote.rewriteClosedCanvases(
            workspaceFolder, JSON.stringify(relocations), skipCanvasUrls || []);
    }

    function applyItemRelocation(oldUrl, newUrl, newName, isDir) {
        if (!oldUrl || !newUrl)
            return;
        bookmarkStore.relocate(oldUrl, newUrl, !!isDir);
        if (isDir) {
            noteSidebar.relocateExpandedFolder(oldUrl, newUrl);
            const relocated = tabManager.relocateFolder(oldUrl, newUrl) || [];
            for (let i = 0; i < relocated.length; ++i) {
                const tab = relocated[i];
                const view = tabViews[tab.id];
                if (!view)
                    continue;
                if (view.isEditableDocument) {
                    view.relocateFile(tab.fileUrl);
                } else {
                    view.fileUrl = tab.fileUrl;
                    view.fileName = tab.title;
                }
            }
        } else {
            const relocated = tabManager.relocateFile(oldUrl, newUrl, newName);
            if (relocated && relocated.id) {
                const view = tabViews[relocated.id];
                if (view) {
                    if (view.isEditableDocument) {
                        view.relocateFile(relocated.fileUrl);
                    } else {
                        view.fileUrl = relocated.fileUrl;
                        view.fileName = relocated.title;
                    }
                }
            }
        }
        for (const tabId in tabViews) {
            const view = tabViews[tabId];
            if (view?.isCanvasTab)
                view.relocateReference(oldUrl, newUrl, !!isDir);
        }
    }

    function applyItemRenamed(oldUrl, newUrl, newName, isDir) {
        if (!oldUrl || !newUrl)
            return;
        applyItemRelocation(oldUrl, newUrl, newName, isDir);
        if (workspace !== null && workspaceFolder.toString().length > 0)
            refreshFolder(workspaceFolder, false, true);
    }

    function handleCanvasItemRenamed(oldUrl, newUrl, newName, isDir) {
        if (!oldUrl || !newUrl)
            return;
        applyItemRenamed(oldUrl, newUrl, newName, !!isDir);
        itemRenamedGlobally(window.windowId, oldUrl, newUrl, newName, !!isDir);
    }

    function applyItemsMoved(movedItems) {
        if (!movedItems || !movedItems.length)
            return;
        for (let i = 0; i < movedItems.length; ++i) {
            const item = movedItems[i];
            if (!item || !item.oldUrl || !item.url)
                continue;
            applyItemRelocation(item.oldUrl, item.url, item.name || "", !!item.isDir);
        }
        if (workspace !== null && workspaceFolder.toString().length > 0)
            refreshFolder(workspaceFolder, false, true);
    }

    function moveSidebarItems(sourceUrls, destinationFolderUrl, wasMultiSelection) {
        if (!sourceUrls || !sourceUrls.length || !destinationFolderUrl)
            return;
        const result = workspaceNote.moveItems(sourceUrls, destinationFolderUrl);
        const moved = (result && result.moved) ? result.moved : [];
        if (moved.length > 0) {
            if (noteSidebar.folderUrl.length > 0 && destinationFolderUrl !== noteSidebar.folderUrl)
                noteSidebar.expandFolder(destinationFolderUrl, false, false);
            applyItemsMoved(moved);
            itemsMovedGlobally(window.windowId, moved);

            if (noteSidebar.mobileSelectionMode) {
                noteSidebar.exitMobileSelectionMode();
            } else if (wasMultiSelection || moved.length > 1) {
                const newUrls = [];
                for (let i = 0; i < moved.length; ++i) {
                    if (moved[i] && moved[i].url)
                        newUrls.push(moved[i].url);
                }
                noteSidebar.setSelectedUrls(newUrls);
                if (newUrls.length > 0)
                    noteSidebar.selectUrl(newUrls[0]);
            } else if (moved[0] && moved[0].url) {
                noteSidebar.selectUrl(moved[0].url);
            }
        }
        if (result && result.error && result.error.length > 0)
            showFileError(qsTr("Could not move items"), result.error);
    }

    function applyItemTrashed(targetUrl, isDir, skipRefresh) {
        if (!targetUrl)
            return;
        bookmarkStore.removeTrashed(targetUrl, !!isDir);
        const affectedTabIds = tabManager.handleItemTrashed(targetUrl, !!isDir) || [];
        for (const tabId of affectedTabIds)
            destroyTabView(tabId);
        if (affectedTabIds.length > 0 && activeDocumentView)
            Qt.callLater(activeDocumentView.focusEditor);
        if (!skipRefresh && workspace !== null && workspaceFolder.toString().length > 0)
            refreshFolder(workspaceFolder, false, true);
    }

    function requestSaveForTab(tabId, afterSave, onCancel) {
        const view = tabViews[tabId];
        if (!view || !view.isEditableDocument) {
            if (onCancel)
                onCancel();
            return;
        }
        if (!view.fileName) {
            openSaveDialog(tabId, afterSave, onCancel);
        } else if (view.saveDocument()) {
            if (afterSave)
                afterSave();
        } else if (onCancel) {
            onCancel();
        }
    }

    function requestSaveActive(afterSave) {
        if (activeDocumentView)
            requestSaveForTab(activeDocumentView.tabId, afterSave);
    }

    function openSaveDialog(tabId, afterSave, onCancel) {
        saveDialog.targetTabId = tabId;
        saveDialog.afterSave = afterSave || null;
        saveDialog.onCancel = onCancel || null;
        saveDialog.forCanvas = !!tabViews[tabId]?.isCanvasTab;
        saveDialog.open();
    }

    function handleCloseShortcut() {
        if (modalBlocked)
            return;
        const viewer = activeTabView?.mediaViewer;
        if (viewer?.opened) {
            viewer.close();
            return;
        }

        syncAllModifiedStates();
        const action = tabManager.closeShortcutAction();
        if (action === "close_tab") {
            requestCloseTab(tabManager.selectedTabId);
        } else if (action === "confirm_close_window") {
            openCloseWindowConfirmation();
        } else {
            window.close();
        }
    }

    function openCloseWindowConfirmation() {
        syncAllModifiedStates(true);
        const count = tabManager.tabCount;
        const modCount = tabManager.modifiedTabCount();
        let msg = count === 1 ? qsTr("This window has 1 open tab. Are you sure you want to close it?") : qsTr("This window has %1 open tabs. Are you sure you want to close it?").arg(count);
        if (modCount === 1)
            msg += "\n" + qsTr("1 tab has unsaved changes.");
        else if (modCount > 1)
            msg += "\n" + qsTr("%1 tabs have unsaved changes.").arg(modCount);

        closeWindowConfirmDialog.messageText = msg;
        closeWindowConfirmDialog.open();
    }

    function promptUnsavedTabsForWindowClose(modifiedIds, index) {
        if (!modifiedIds || index >= modifiedIds.length) {
            allowClose = true;
            Qt.callLater(function () {
                window.close();
            });
            return;
        }
        const tabId = modifiedIds[index];
        const view = tabViews[tabId];
        if (!view || !view.isEditableDocument) {
            promptUnsavedTabsForWindowClose(modifiedIds, index + 1);
            return;
        }
        view.updateModified();
        if (!view.modified) {
            promptUnsavedTabsForWindowClose(modifiedIds, index + 1);
            return;
        }
        tabManager.selectTab(tabId);
        unsavedDialog.targetTabId = tabId;
        unsavedDialog.targetTitle = view.fileName || qsTr("Untitled");
        unsavedDialog.onProceed = function () {
            promptUnsavedTabsForWindowClose(modifiedIds, index + 1);
        };
        unsavedDialog.onCancel = null;
        unsavedDialog.open();
    }

    function promptUnsavedTabsForQuit(onApproved, onCancelled) {
        syncAllModifiedStates();
        const modifiedIds = tabManager.modifiedTabIds() || [];
        promptUnsavedTabsForQuitStep(modifiedIds, 0, onApproved, onCancelled);
    }

    function promptUnsavedTabsForQuitStep(modifiedIds, index, onApproved, onCancelled) {
        if (!modifiedIds || index >= modifiedIds.length) {
            if (onApproved)
                onApproved();
            return;
        }
        const tabId = modifiedIds[index];
        const view = tabViews[tabId];
        if (!view || !view.isEditableDocument) {
            promptUnsavedTabsForQuitStep(modifiedIds, index + 1, onApproved, onCancelled);
            return;
        }
        view.updateModified();
        if (!view.modified) {
            promptUnsavedTabsForQuitStep(modifiedIds, index + 1, onApproved, onCancelled);
            return;
        }
        tabManager.selectTab(tabId);
        unsavedDialog.targetTabId = tabId;
        unsavedDialog.targetTitle = view.fileName || qsTr("Untitled");
        unsavedDialog.onProceed = function () {
            promptUnsavedTabsForQuitStep(modifiedIds, index + 1, onApproved, onCancelled);
        };
        unsavedDialog.onCancel = function () {
            if (onCancelled)
                onCancelled();
        };
        unsavedDialog.open();
    }

    function showFileError(heading, message, fileName = "", fileExtension = "") {
        errorDialog.title = heading;
        errorDialog.fileName = fileName || "";
        errorDialog.fileExtension = fileExtension || "";
        errorDialog.message = message;
        errorDialog.open();
    }

    function showToast(heading, message, isError) {
        toastOverlay.show(heading, message, isError !== false);
    }

    function showActionToast(heading, message, actionLabel, onConfirm, onDismiss, iconName) {
        toastOverlay.showAction(heading, message, actionLabel, onConfirm, onDismiss, iconName);
    }

    function confirmActionToast() {
        toastOverlay.triggerAction();
    }

    function dismissActionToast() {
        if (toastOverlay.replacesBottomControls)
            toastOverlay.dismiss();
    }

    function toggleOpenQuickly() {
        if (otherModalBlocked)
            return;
        dismissHoverPreview("all", true, false);
        openQuicklyOverlay.toggle();
    }

    function revealFileInSidebar(url) {
        if (!url || !workspace)
            return;
        if (!sidebarOpen)
            setSidebarShown(true);
        noteSidebar.revealFile(url, true);
        noteSidebar.selectUrl(url);
    }

    function restoreFocusAfterOpenQuickly() {
        if (activeDocumentView)
            Qt.callLater(activeDocumentView.focusEditor);
        else
            workspaceArea.forceActiveFocus();
    }

    Shortcut {
        sequence: "Ctrl+P"
        enabled: window.active && !window.otherModalBlocked
        onActivated: window.toggleOpenQuickly()
    }

    Shortcut {
        sequence: "Ctrl+Shift+M"
        enabled: window.active && !window.modalBlocked && window.activeNoteView !== null && window.activeNoteView.canSwitchDisplayMode
        onActivated: window.activeNoteView.setDisplayMode(window.activeNoteView.sourceMode ? "live" : "source")
    }

    Shortcut {
        sequence: "Ctrl+Alt+F"
        enabled: Qt.platform.os !== "osx" && window.active && !window.modalBlocked
            && !!window.activeNoteView?.canSearch && !window.activeNoteView.readingMode
        onActivated: window.activeNoteView.openFindReplace()
    }

    Shortcut {
        sequences: [StandardKey.FindNext]
        enabled: window.active && !window.modalBlocked && !!window.activeNoteView?.searchOpened
        onActivated: window.activeNoteView.findNext()
    }

    Shortcut {
        sequences: [StandardKey.FindPrevious]
        enabled: window.active && !window.modalBlocked && !!window.activeNoteView?.searchOpened
        onActivated: window.activeNoteView.findPrevious()
    }

    function canFormatEditor() {
        return window.active && activeNoteView !== null && activeNoteView.canFormat && !modalBlocked
            && !noteSidebar.activeFocus && !attachmentsPanel.activeFocus
            && !documentSearchPanel.activeFocus && !outlinePanel.activeFocus
            && !globalSearchPanel.activeFocus && !bookmarksPanel.activeFocus;
    }

    function raiseFloatingPanel(panelName) {
        const next = (floatingPanelOrder || []).filter(p => p !== panelName);
        next.push(panelName);
        floatingPanelOrder = next;
        topFloatingPanel = panelName;
    }

    function floatingPanelZ(panelName) {
        const idx = (floatingPanelOrder || []).indexOf(panelName);
        return idx >= 0 ? (idx + 1) : 1;
    }

    function panelDockSide(panelName) {
        if (panelName === "explorer")
            return explorerDockSide;
        if (panelName === "attachments")
            return attachmentsDockSide;
        if (panelName === "search")
            return searchDockSide;
        if (panelName === "outline")
            return outlineDockSide;
        if (panelName === "globalSearch")
            return globalSearchDockSide;
        if (panelName === "bookmarks")
            return bookmarksDockSide;
        return "none";
    }

    function setPanelDockSide(panelName, side) {
        if (panelName === "explorer")
            explorerDockSide = side;
        else if (panelName === "attachments")
            attachmentsDockSide = side;
        else if (panelName === "search")
            searchDockSide = side;
        else if (panelName === "outline")
            outlineDockSide = side;
        else if (panelName === "globalSearch")
            globalSearchDockSide = side;
        else if (panelName === "bookmarks")
            bookmarksDockSide = side;
    }

    function isPanelDockedOnSide(panelName, side) {
        return panelDockSide(panelName) === side;
    }

    function isPanelOpen(panelName) {
        if (panelName === "explorer")
            return explorerOpen;
        if (panelName === "attachments")
            return attachmentsOpen;
        if (panelName === "search")
            return searchPanelActive;
        if (panelName === "outline")
            return outlineOpen;
        if (panelName === "globalSearch")
            return globalSearchOpen;
        if (panelName === "bookmarks")
            return bookmarksOpen;
        return false;
    }

    function effectiveOrderForSide(side) {
        return side === "left" ? (effectiveLeftSidebarPanelOrder || []) : (effectiveRightSidebarPanelOrder || []);
    }

    function fullOrderForSide(side) {
        return side === "left" ? (leftSidebarPanelOrder || []) : (rightSidebarPanelOrder || []);
    }

    function setFullOrderForSide(side, nextOrder) {
        if (side === "left")
            leftSidebarPanelOrder = nextOrder;
        else
            rightSidebarPanelOrder = nextOrder;
    }

    function firstOtherDockedOpenPanel(side, excludePanel) {
        const order = effectiveOrderForSide(side);
        for (let i = 0; i < order.length; ++i) {
            const name = order[i];
            if (name !== excludePanel && isPanelDockedOnSide(name, side) && isPanelOpen(name))
                return name;
        }
        return "";
    }

    function firstDockedPanel(side, excludePanel) {
        const order = effectiveOrderForSide(side);
        for (let i = 0; i < order.length; ++i) {
            const name = order[i];
            if (name !== excludePanel && isPanelDockedOnSide(name, side))
                return name;
        }
        const full = fullOrderForSide(side);
        for (let i = 0; i < full.length; ++i) {
            const name = full[i];
            if (name !== excludePanel && isPanelDockedOnSide(name, side))
                return name;
        }
        return "";
    }

    function clampFloatingPosition(panelName, rawX, rawY) {
        let panelW;
        let panelH;
        if (panelName === "explorer") {
            panelW = Math.min(explorerFloatWidth, Math.max(220, window.width - 32));
            panelH = Math.min(explorerFloatHeight, Math.max(220, window.height - 16));
        } else if (panelName === "attachments") {
            panelW = Math.min(attachmentsFloatWidth, Math.max(240, window.width - 32));
            panelH = Math.min(attachmentsFloatHeight, Math.max(220, window.height - 16));
        } else if (panelName === "outline") {
            panelW = Math.min(outlineFloatWidth, Math.max(220, window.width - 32));
            panelH = Math.min(outlineFloatHeight, Math.max(200, window.height - 16));
        } else if (panelName === "globalSearch") {
            panelW = Math.min(globalSearchFloatWidth, Math.max(260, window.width - 32));
            panelH = Math.min(globalSearchFloatHeight, Math.max(240, window.height - 16));
        } else if (panelName === "bookmarks") {
            panelW = Math.min(bookmarksFloatWidth, Math.max(220, window.width - 32));
            panelH = Math.min(bookmarksFloatHeight, Math.max(200, window.height - 16));
        } else {
            panelW = Math.min(documentSearchPanel.floatingWidth, Math.max(280, window.width - 32));
            panelH = documentSearchPanel.floatingHeight;
        }
        const minX = 8;
        const maxX = Math.max(minX, window.width - panelW - 8);
        const minY = 6;
        const maxY = Math.max(minY, window.height - Math.min(panelH, 120) - 8);
        return Qt.point(
            Math.max(minX, Math.min(maxX, Math.round(rawX))),
            Math.max(minY, Math.min(maxY, Math.round(rawY)))
        );
    }

    function ensureExplorerFloatingPosition() {
        if (explorerPosInitialized)
            return;
        const pt = clampFloatingPosition("explorer", 16, tabBar.height + 12);
        explorerFloatX = pt.x;
        explorerFloatY = pt.y;
        explorerPosInitialized = true;
    }

    function ensureAttachmentsFloatingPosition() {
        if (attachmentsPosInitialized)
            return;
        const w = Math.min(attachmentsFloatWidth, Math.max(240, window.width - 32));
        const defaultX = workspaceArea.x + workspaceArea.width - w - 16;
        const defaultY = tabBar.height + (searchFloatingVisible ? Math.min(120, documentSearchPanel.floatingHeight + 20) : 12);
        const pt = clampFloatingPosition("attachments", defaultX, defaultY);
        attachmentsFloatX = pt.x;
        attachmentsFloatY = pt.y;
        attachmentsPosInitialized = true;
    }

    function ensureSearchFloatingPosition() {
        if (searchPosInitialized)
            return;
        const w = Math.min(documentSearchPanel.floatingWidth, Math.max(280, window.width - 32));
        const defaultX = workspaceArea.x + workspaceArea.width - w - 16;
        const defaultY = tabBar.height + 10;
        const pt = clampFloatingPosition("search", defaultX, defaultY);
        searchFloatX = pt.x;
        searchFloatY = pt.y;
        searchPosInitialized = true;
    }

    function ensureOutlineFloatingPosition() {
        if (outlinePosInitialized)
            return;
        const w = Math.min(outlineFloatWidth, Math.max(220, window.width - 32));
        const defaultX = workspaceArea.x + workspaceArea.width - w - 16;
        const offsetY = (searchFloatingVisible ? Math.min(120, documentSearchPanel.floatingHeight + 20) : 12)
            + (attachmentsFloatingVisible ? 24 : 0);
        const pt = clampFloatingPosition("outline", defaultX, tabBar.height + offsetY);
        outlineFloatX = pt.x;
        outlineFloatY = pt.y;
        outlinePosInitialized = true;
    }

    function ensureGlobalSearchFloatingPosition() {
        if (globalSearchPosInitialized)
            return;
        const w = Math.min(globalSearchFloatWidth, Math.max(260, window.width - 32));
        const defaultX = workspaceArea.x + workspaceArea.width - w - 16;
        const offsetY = (searchFloatingVisible ? Math.min(120, documentSearchPanel.floatingHeight + 20) : 12)
            + (attachmentsFloatingVisible ? 20 : 0)
            + (outlineFloatingVisible ? 20 : 0);
        const pt = clampFloatingPosition("globalSearch", defaultX, tabBar.height + offsetY);
        globalSearchFloatX = pt.x;
        globalSearchFloatY = pt.y;
        globalSearchPosInitialized = true;
    }

    function ensureBookmarksFloatingPosition() {
        if (bookmarksPosInitialized)
            return;
        // Mirror the Files panel: bookmarks are a navigation panel, so default to the left edge.
        const pt = clampFloatingPosition("bookmarks", 16 + (explorerFloatingVisible ? 24 : 0),
            tabBar.height + 12 + (explorerFloatingVisible ? 24 : 0));
        bookmarksFloatX = pt.x;
        bookmarksFloatY = pt.y;
        bookmarksPosInitialized = true;
    }

    function activateDockedPanelOnSide(panelName, side) {
        if (side === "left") {
            activeLeftSidebarPanel = panelName;
            setSidebarShown(true);
        } else if (side === "right") {
            activeRightSidebarPanel = panelName;
            rightSidebarShown = true;
        }
    }

    function addPanelToSidebarOrder(side, panelName) {
        const order = fullOrderForSide(side);
        if (order.indexOf(panelName) >= 0)
            return;
        const next = order.slice();
        next.push(panelName);
        setFullOrderForSide(side, next);
    }

    function removePanelFromSidebarOrder(side, panelName) {
        const order = fullOrderForSide(side);
        const idx = order.indexOf(panelName);
        if (idx < 0)
            return;
        const next = order.slice();
        next.splice(idx, 1);
        setFullOrderForSide(side, next);
    }

    function reorderSidebarPanels(side, visibleNextOrder) {
        const full = fullOrderForSide(side);
        if (!visibleNextOrder || visibleNextOrder.length === 0)
            return;
        const visibleSet = ({});
        for (let i = 0; i < visibleNextOrder.length; ++i)
            visibleSet[visibleNextOrder[i]] = true;
        const merged = [];
        let visIdx = 0;
        for (let i = 0; i < full.length; ++i) {
            if (visibleSet[full[i]]) {
                if (visIdx < visibleNextOrder.length)
                    merged.push(visibleNextOrder[visIdx++]);
            } else {
                merged.push(full[i]);
            }
        }
        while (visIdx < visibleNextOrder.length)
            merged.push(visibleNextOrder[visIdx++]);
        setFullOrderForSide(side, merged);
    }

    function reconcileSidebarAfterRemoval(side, removedPanel) {
        const remainingOpen = firstOtherDockedOpenPanel(side, removedPanel);
        const remainingAny = firstDockedPanel(side, removedPanel);
        if (side === "left") {
            if (remainingOpen.length > 0) {
                activeLeftSidebarPanel = remainingOpen;
            } else if (remainingAny.length > 0) {
                activeLeftSidebarPanel = remainingAny;
                setSidebarShown(false);
            } else {
                setSidebarShown(false);
            }
            leftSidebarContentHost.snapToActivePanel();
        } else {
            if (remainingOpen.length > 0) {
                activeRightSidebarPanel = remainingOpen;
            } else if (remainingAny.length > 0) {
                activeRightSidebarPanel = remainingAny;
                rightSidebarShown = false;
            } else {
                rightSidebarShown = false;
            }
            rightSidebarContentHost.snapToActivePanel();
        }
    }

    // A left sidebar's toggle sits at its trailing (right) edge, a right sidebar's at its
    // leading (left) edge, so docked panel titlebars leave room on that side.
    function sidebarToggleTitleInset(dockSide, edge) {
        // A left sidebar beside the tab bar holds the traffic lights in its header row.
        if (edge === "leading" && dockSide === "left" && !fullWidthToolbar)
            return Math.max(0, titleBarControlsReserve - floatingSidebarInset - 12);
        if (!sidebarTogglesInsideSidebars)
            return 0;
        if (edge === "trailing" && dockSide === "left")
            return sidebarToggleTitleReserve;
        if (edge === "leading" && dockSide === "right")
            return sidebarToggleTitleReserve;
        return 0;
    }

    function closeSidebar(side) {
        dismissHoverPreview("all", true, false);
        const docked = fullOrderForSide(side).slice();
        setFullOrderForSide(side, []);
        for (let i = 0; i < docked.length; ++i) {
            const name = docked[i];
            setPanelDockSide(name, "none");
            if (name === "explorer") {
                noteSidebar.cancelDrag();
                explorerOpen = false;
            } else if (name === "attachments") {
                attachmentsOpen = false;
            } else if (name === "outline") {
                outlineOpen = false;
            } else if (name === "globalSearch") {
                globalSearchOpen = false;
            } else if (name === "bookmarks") {
                bookmarksOpen = false;
            } else if (name === "search") {
                if (activeNoteView && activeNoteView.searchOpened)
                    activeNoteView.dismissSearch(true);
            }
        }
        if (side === "left") {
            setSidebarShown(false);
            leftSidebarContentHost.snapToActivePanel();
        } else {
            rightSidebarShown = false;
            rightSidebarContentHost.snapToActivePanel();
        }
        if (docked.length > 0 && activeDocumentView)
            Qt.callLater(activeDocumentView.focusEditor);
    }

    function setExplorerPanelShown(shown) {
        const next = !!shown;
        dismissHoverPreview("all", true, false);
        if (next) {
            explorerOpen = true;
            if (explorerDockSide === "left" || explorerDockSide === "right") {
                activateDockedPanelOnSide("explorer", explorerDockSide);
            } else {
                ensureExplorerFloatingPosition();
                raiseFloatingPanel("explorer");
            }
        } else {
            if (noteSidebar.activeFocus) {
                if (activeDocumentView)
                    activeDocumentView.focusEditor();
                else
                    workspaceArea.forceActiveFocus();
            }
            noteSidebar.cancelDrag();
            const side = explorerDockSide;
            explorerOpen = false;
            if (side === "left" || side === "right") {
                explorerDockSide = "none";
                removePanelFromSidebarOrder(side, "explorer");
                reconcileSidebarAfterRemoval(side, "explorer");
            }
        }
    }

    function setGlobalSearchPanelShown(shown) {
        const next = !!shown;
        dismissHoverPreview("all", true, false);
        if (next) {
            globalSearchOpen = true;
            if (globalSearchDockSide === "left" || globalSearchDockSide === "right") {
                activateDockedPanelOnSide("globalSearch", globalSearchDockSide);
            } else {
                ensureGlobalSearchFloatingPosition();
                raiseFloatingPanel("globalSearch");
            }
            globalSearchPanel.focusSearchInput();
        } else {
            const side = globalSearchDockSide;
            globalSearchOpen = false;
            if (side === "left" || side === "right") {
                globalSearchDockSide = "none";
                removePanelFromSidebarOrder(side, "globalSearch");
                reconcileSidebarAfterRemoval(side, "globalSearch");
            }
            if (globalSearchPanel.activeFocus && activeDocumentView)
                Qt.callLater(activeDocumentView.focusEditor);
        }
    }

    function setBookmarksPanelShown(shown) {
        const next = !!shown;
        dismissHoverPreview("all", true, false);
        if (next) {
            bookmarksOpen = true;
            if (bookmarksDockSide === "left" || bookmarksDockSide === "right") {
                activateDockedPanelOnSide("bookmarks", bookmarksDockSide);
            } else {
                ensureBookmarksFloatingPosition();
                raiseFloatingPanel("bookmarks");
            }
        } else {
            const side = bookmarksDockSide;
            const hadFocus = bookmarksPanel.activeFocus;
            bookmarksOpen = false;
            if (side === "left" || side === "right") {
                bookmarksDockSide = "none";
                removePanelFromSidebarOrder(side, "bookmarks");
                reconcileSidebarAfterRemoval(side, "bookmarks");
            }
            if (hadFocus && activeDocumentView)
                Qt.callLater(activeDocumentView.focusEditor);
        }
    }

    function reloadBookmarks() {
        bookmarkStore.reload();
    }

    function notifyBookmarksChanged(error) {
        if (error && error.length > 0) {
            showFileError(qsTr("Could not update bookmarks"), error);
            return;
        }
        bookmarksChangedGlobally(window.windowId);
    }

    function addBookmark(entry) {
        if (!entry || !entry.url || entry.isDir)
            return;
        notifyBookmarksChanged(bookmarkStore.addBookmark(entry.url));
    }

    function removeBookmark(entry) {
        if (!entry || !entry.url)
            return;
        notifyBookmarksChanged(bookmarkStore.removeBookmark(entry.url));
    }

    function openBookmark(entry) {
        if (!entry || !entry.url)
            return;
        if (!entry.exists) {
            showFileError(qsTr("Could not open bookmark"), qsTr("“%1” no longer exists.").arg(entry.path || entry.name || ""));
            return;
        }
        if (bookmarksDockSide === "left" && sidebarOpen)
            activeLeftSidebarPanel = "bookmarks";
        else if (bookmarksDockSide === "right" && rightSidebarShown)
            activeRightSidebarPanel = "bookmarks";
        openFileInTab(entry.url, entry.name || "", entry.kind || "note");
    }

    function openGlobalSearch() {
        if (otherModalBlocked)
            return;
        if (openQuicklyOverlay.isOpen)
            openQuicklyOverlay.close(false);
        dismissHoverPreview("all", true, false);
        const prefill = activeNoteView ? activeNoteView.selectedTextForGlobalSearch() : "";
        globalSearchOpen = true;
        if (globalSearchDockSide === "left" || globalSearchDockSide === "right") {
            activateDockedPanelOnSide("globalSearch", globalSearchDockSide);
        } else {
            ensureGlobalSearchFloatingPosition();
            raiseFloatingPanel("globalSearch");
        }
        globalSearchPanel.openWithPrefill(prefill);
    }

    function globalSearchOpenTabsJson() {
        const list = tabsList || [];
        const payload = [];
        for (let i = 0; i < list.length; ++i) {
            const tab = list[i];
            if (!tab || tab.kind === "empty")
                continue;
            const entry = {
                id: tab.id || 0,
                kind: tab.kind || "note",
                title: tab.title || "",
                fileUrl: tab.fileUrl || ""
            };
            const view = tabViews[tab.id];
            if (view && view.isNoteTab && typeof view.documentSourceText === "function")
                entry.text = view.documentSourceText();
            payload.push(entry);
        }
        return JSON.stringify(payload);
    }

    function openGlobalSearchMatch(entry) {
        if (!entry)
            return;
        if (globalSearchDockSide === "left" && sidebarOpen)
            activeLeftSidebarPanel = "globalSearch";
        else if (globalSearchDockSide === "right" && rightSidebarShown)
            activeRightSidebarPanel = "globalSearch";
        const start = entry.utf16Start !== undefined ? entry.utf16Start : 0;
        const end = entry.utf16End !== undefined ? entry.utf16End : start;
        const cardId = entry.cardId || "";

        if ((!entry.url || entry.url.length === 0) && entry.tabId > 0) {
            selectTabById(entry.tabId);
            Qt.callLater(function () {
                const view = tabViews[entry.tabId];
                if (view && view.isNoteTab)
                    view.jumpToGlobalSearchMatch(start, end);
            });
            return;
        }
        if (!entry.url || entry.url.length === 0)
            return;

        openFileInTab(entry.url, entry.name || "", entry.kind || "note", function () {
            Qt.callLater(function () {
                if (activeTabView && activeTabView.isNoteTab)
                    activeTabView.jumpToGlobalSearchMatch(start, end);
                else if (activeTabView && activeTabView.isCanvasTab && cardId.length > 0)
                    activeTabView.focusCardById(cardId);
            });
        });
    }

    function openGlobalSearchFile(entry) {
        if (!entry)
            return;
        if (globalSearchDockSide === "left" && sidebarOpen)
            activeLeftSidebarPanel = "globalSearch";
        else if (globalSearchDockSide === "right" && rightSidebarShown)
            activeRightSidebarPanel = "globalSearch";
        if ((!entry.url || entry.url.length === 0) && entry.tabId > 0) {
            selectTabById(entry.tabId);
            return;
        }
        if (entry.url && entry.url.length > 0)
            openFileInTab(entry.url, entry.name || "", entry.kind || "note");
    }

    function setAttachmentsPanelShown(shown) {
        const next = !!shown;
        dismissHoverPreview("all", true, false);
        if (next) {
            attachmentsOpen = true;
            if (activeAttachmentsView)
                activeAttachmentsView.refreshAttachments();
            if (attachmentsDockSide === "left" || attachmentsDockSide === "right") {
                activateDockedPanelOnSide("attachments", attachmentsDockSide);
            } else {
                ensureAttachmentsFloatingPosition();
                raiseFloatingPanel("attachments");
            }
        } else {
            const side = attachmentsDockSide;
            attachmentsOpen = false;
            if (side === "left" || side === "right") {
                attachmentsDockSide = "none";
                removePanelFromSidebarOrder(side, "attachments");
                reconcileSidebarAfterRemoval(side, "attachments");
            }
        }
    }

    function setOutlinePanelShown(shown) {
        const next = !!shown;
        dismissHoverPreview("all", true, false);
        if (next) {
            outlineOpen = true;
            if (activeNoteView)
                activeNoteView.refreshOutline();
            if (outlineDockSide === "left" || outlineDockSide === "right") {
                activateDockedPanelOnSide("outline", outlineDockSide);
            } else {
                ensureOutlineFloatingPosition();
                raiseFloatingPanel("outline");
            }
        } else {
            const side = outlineDockSide;
            outlineOpen = false;
            if (side === "left" || side === "right") {
                outlineDockSide = "none";
                removePanelFromSidebarOrder(side, "outline");
                reconcileSidebarAfterRemoval(side, "outline");
            }
        }
    }

    function setDocumentSearchShown(shown, expandReplace) {
        if (!activeNoteView || !activeNoteView.canSearch)
            return;
        dismissHoverPreview("all", true, false);
        if (shown) {
            if (expandReplace && !activeNoteView.readingMode)
                activeNoteView.openFindReplace();
            else
                activeNoteView.openFind();
        } else {
            closeDocumentSearch(true);
        }
    }

    function closeDocumentSearch(restoreFocus) {
        if (activeNoteView && activeNoteView.searchOpened)
            activeNoteView.dismissSearch(restoreFocus !== false);
        const side = searchDockSide;
        if (side === "left" || side === "right") {
            searchDockSide = "none";
            removePanelFromSidebarOrder(side, "search");
            reconcileSidebarAfterRemoval(side, "search");
        }
    }

    function handleSearchFocusRequested(focusReplace) {
        if (!activeNoteView || !activeNoteView.canSearch)
            return;
        if (searchDockSide === "left" || searchDockSide === "right") {
            activateDockedPanelOnSide("search", searchDockSide);
        } else {
            ensureSearchFloatingPosition();
            raiseFloatingPanel("search");
        }
        if (focusReplace)
            documentSearchPanel.focusReplaceInput();
        else
            documentSearchPanel.focusSearchInput();
    }

    function ensureSidebarPanelActiveContent(panelName) {
        if (panelName === "explorer") {
            explorerOpen = true;
        } else if (panelName === "attachments") {
            attachmentsOpen = true;
            if (activeAttachmentsView)
                activeAttachmentsView.refreshAttachments();
        } else if (panelName === "outline") {
            outlineOpen = true;
            if (activeNoteView)
                activeNoteView.refreshOutline();
        } else if (panelName === "globalSearch") {
            globalSearchOpen = true;
            globalSearchPanel.focusSearchInput();
        } else if (panelName === "bookmarks") {
            bookmarksOpen = true;
        } else if (panelName === "search" && activeNoteView && activeNoteView.canSearch) {
            if (!activeNoteView.searchOpened)
                activeNoteView.openFind();
            else
                documentSearchPanel.focusSearchInput();
        }
    }

    function setLeftSidebarVisible(shown) {
        if (!leftSidebarAvailable)
            return;
        const next = !!shown;
        setSidebarShown(next);
        if (next) {
            if (effectiveLeftSidebarPanelOrder.indexOf(activeLeftSidebarPanel) < 0) {
                const fallback = firstDockedPanel("left", "");
                if (fallback.length > 0)
                    activeLeftSidebarPanel = fallback;
            }
            ensureSidebarPanelActiveContent(effectiveActiveLeftSidebarPanel);
        }
    }

    function setRightSidebarShown(shown) {
        if (!rightSidebarAvailable)
            return;
        const next = !!shown;
        dismissHoverPreview("all", true, false);
        rightSidebarShown = next;
        if (next) {
            if (effectiveRightSidebarPanelOrder.indexOf(activeRightSidebarPanel) < 0) {
                const fallback = firstDockedPanel("right", "");
                if (fallback.length > 0)
                    activeRightSidebarPanel = fallback;
            }
            ensureSidebarPanelActiveContent(effectiveActiveRightSidebarPanel);
        }
    }

    function selectSidebarPanel(side, panelName) {
        dismissHoverPreview("all", true, false);
        if (panelName !== "search" && documentSearchPanel.activeFocus)
            documentSearchPanel.focus = false;
        if (panelName !== "globalSearch" && globalSearchPanel.activeFocus)
            globalSearchPanel.focus = false;
        if (side === "left")
            activeLeftSidebarPanel = panelName;
        else
            activeRightSidebarPanel = panelName;
        ensureSidebarPanelActiveContent(panelName);
    }

    function closeSidebarPanel(panelName) {
        if (panelName === "explorer")
            setExplorerPanelShown(false);
        else if (panelName === "attachments")
            setAttachmentsPanelShown(false);
        else if (panelName === "outline")
            setOutlinePanelShown(false);
        else if (panelName === "globalSearch")
            setGlobalSearchPanelShown(false);
        else if (panelName === "bookmarks")
            setBookmarksPanelShown(false);
        else if (panelName === "search")
            closeDocumentSearch(true);
    }

    function dockPanelToSidebar(panelName, targetSide) {
        if (targetSide !== "left" && targetSide !== "right")
            return;
        dismissHoverPreview("all", true, false);
        const prevSide = panelDockSide(panelName);
        if (prevSide !== "none" && prevSide !== targetSide)
            removePanelFromSidebarOrder(prevSide, panelName);
        setPanelDockSide(panelName, targetSide);
        addPanelToSidebarOrder(targetSide, panelName);
        activateDockedPanelOnSide(panelName, targetSide);
        ensureSidebarPanelActiveContent(panelName);
        if (prevSide !== "none" && prevSide !== targetSide)
            reconcileSidebarAfterRemoval(prevSide, panelName);
        if (targetSide === "left")
            leftSidebarContentHost.snapToActivePanel();
        else
            rightSidebarContentHost.snapToActivePanel();
    }

    function undockPanelFromSidebar(panelName, targetX, targetY) {
        dismissHoverPreview("all", true, false);
        const prevSide = panelDockSide(panelName);
        if (prevSide === "left" || prevSide === "right")
            removePanelFromSidebarOrder(prevSide, panelName);
        setPanelDockSide(panelName, "none");

        const hasTarget = targetX !== undefined && targetY !== undefined;
        if (panelName === "explorer") {
            explorerOpen = true;
            if (hasTarget) {
                const pt = clampFloatingPosition("explorer", targetX, targetY);
                explorerFloatX = pt.x;
                explorerFloatY = pt.y;
                explorerPosInitialized = true;
            } else {
                explorerPosInitialized = false;
                ensureExplorerFloatingPosition();
            }
        } else if (panelName === "attachments") {
            attachmentsOpen = true;
            if (hasTarget) {
                const pt = clampFloatingPosition("attachments", targetX, targetY);
                attachmentsFloatX = pt.x;
                attachmentsFloatY = pt.y;
                attachmentsPosInitialized = true;
            } else {
                attachmentsPosInitialized = false;
                ensureAttachmentsFloatingPosition();
            }
        } else if (panelName === "outline") {
            outlineOpen = true;
            if (hasTarget) {
                const pt = clampFloatingPosition("outline", targetX, targetY);
                outlineFloatX = pt.x;
                outlineFloatY = pt.y;
                outlinePosInitialized = true;
            } else {
                outlinePosInitialized = false;
                ensureOutlineFloatingPosition();
            }
        } else if (panelName === "globalSearch") {
            globalSearchOpen = true;
            if (hasTarget) {
                const pt = clampFloatingPosition("globalSearch", targetX, targetY);
                globalSearchFloatX = pt.x;
                globalSearchFloatY = pt.y;
                globalSearchPosInitialized = true;
            } else {
                globalSearchPosInitialized = false;
                ensureGlobalSearchFloatingPosition();
            }
            globalSearchPanel.focusSearchInput();
        } else if (panelName === "bookmarks") {
            bookmarksOpen = true;
            if (hasTarget) {
                const pt = clampFloatingPosition("bookmarks", targetX, targetY);
                bookmarksFloatX = pt.x;
                bookmarksFloatY = pt.y;
                bookmarksPosInitialized = true;
            } else {
                bookmarksPosInitialized = false;
                ensureBookmarksFloatingPosition();
            }
        } else if (panelName === "search") {
            if (hasTarget) {
                const pt = clampFloatingPosition("search", targetX, targetY);
                searchFloatX = pt.x;
                searchFloatY = pt.y;
                searchPosInitialized = true;
            } else {
                searchPosInitialized = false;
                ensureSearchFloatingPosition();
            }
            if (activeNoteView && activeNoteView.searchOpened)
                documentSearchPanel.focusSearchInput();
        }
        raiseFloatingPanel(panelName);
        if (prevSide === "left" || prevSide === "right")
            reconcileSidebarAfterRemoval(prevSide, panelName);
    }

    function handlePanelDragStarted(panelName, fromDockSide, targetX, targetY) {
        dismissHoverPreview("all", true, false);
        if (fromDockSide === "left" || fromDockSide === "right")
            undockPanelFromSidebar(panelName, targetX, targetY);
        raiseFloatingPanel(panelName);
        draggingPanel = panelName;
        leftDockDropArmed = false;
        rightDockDropArmed = false;
    }

    function handlePanelDragMoved(panelName, targetX, targetY, sceneX, sceneY) {
        const pt = clampFloatingPosition(panelName, targetX, targetY);
        if (panelName === "explorer") {
            explorerFloatX = pt.x;
            explorerFloatY = pt.y;
            explorerPosInitialized = true;
        } else if (panelName === "attachments") {
            attachmentsFloatX = pt.x;
            attachmentsFloatY = pt.y;
            attachmentsPosInitialized = true;
        } else if (panelName === "outline") {
            outlineFloatX = pt.x;
            outlineFloatY = pt.y;
            outlinePosInitialized = true;
        } else if (panelName === "globalSearch") {
            globalSearchFloatX = pt.x;
            globalSearchFloatY = pt.y;
            globalSearchPosInitialized = true;
        } else if (panelName === "bookmarks") {
            bookmarksFloatX = pt.x;
            bookmarksFloatY = pt.y;
            bookmarksPosInitialized = true;
        } else if (panelName === "search") {
            searchFloatX = pt.x;
            searchFloatY = pt.y;
            searchPosInitialized = true;
        }
        // Only arm edge docking when the cursor itself reaches the very edge of the window,
        // allowing floating panels to be freely positioned over either sidebar and the tab bar.
        leftDockDropArmed = (sceneX <= 24);
        rightDockDropArmed = (sceneX >= window.width - 24);
    }

    function handlePanelDragFinished(panelName, canceled) {
        const shouldDockLeft = !canceled && leftDockDropArmed && draggingPanel === panelName;
        const shouldDockRight = !canceled && rightDockDropArmed && draggingPanel === panelName;
        draggingPanel = "";
        leftDockDropArmed = false;
        rightDockDropArmed = false;
        if (shouldDockLeft)
            dockPanelToSidebar(panelName, "left");
        else if (shouldDockRight)
            dockPanelToSidebar(panelName, "right");
        else
            notifyPanelsSessionChanged(true);
    }

    function openAttachmentItem(attachment) {
        if (!attachment || attachment.isMissing || !attachment.fileUrl)
            return;
        if (attachment.isRemote || !attachmentsPanel.canOpenInAppTab(attachment)) {
            Qt.openUrlExternally(attachment.fileUrl);
            return;
        }
        const kind = attachment.isImage
            ? "image"
            : (attachment.isVideo ? "video" : (attachment.format === "CANVAS" ? "canvas" : "note"));
        openFileInTab(attachment.fileUrl, attachment.fileName || "", kind);
    }

    Component.onCompleted: {
        if (Qt.platform.os !== "osx") {
            const menu = windowMenuComponent.createObject(appMenuBar);
            if (menu)
                appMenuBar.insertMenu(Math.max(0, appMenuBar.count - 1), menu);
            const sep = quitSeparatorComponent.createObject(fileMenu);
            if (sep)
                fileMenu.addItem(sep);
            const quitAction = quitActionComponent.createObject(fileMenu);
            if (quitAction)
                fileMenu.addAction(quitAction);
        }
        syncTabState();
    }

    onClosing: function (event) {
        if (!allowClose) {
            syncAllModifiedStates(true);
            const modifiedIds = tabManager.modifiedTabIds() || [];
            if (modifiedIds.length > 0) {
                event.accepted = false;
                promptUnsavedTabsForWindowClose(modifiedIds, 0);
                return;
            }
        }
        if (!closedNotified) {
            closedNotified = true;
            noteSidebar.cancelDrag();
            tabBar.cancelDrag(false);
            dismissHoverPreview("all", true, false);
            workspaceWatcher.clear();
            noteLeavingSpace();
            destroyAllTabViews();
            windowClosed(windowId);
        }
    }

    menuBar: MenuBar {
        id: appMenuBar
        Menu {
            id: fileMenu
            title: qsTr("&File")

            Instantiator {
                active: Qt.platform.os !== "osx"
                onObjectAdded: (index, item) => fileMenu.insertItem(index, item)
                onObjectRemoved: (index, item) => fileMenu.removeItem(item)

                delegate: MenuItem {
                    action: Action {
                        text: qsTr("Settings…")
                        shortcut: "Ctrl+,"
                        enabled: window.active && !window.modalBlocked
                        onTriggered: AppearanceSettings.requestOpen()
                    }
                }
            }

            Action {
                text: qsTr("New &Window")
                shortcut: StandardKey.New
                enabled: window.active
                onTriggered: window.newWindowRequested(window.windowId)
            }
            Action {
                text: qsTr("Show All &Spaces…")
                shortcut: "Ctrl+Shift+N"
                enabled: window.active
                onTriggered: window.launchWindowRequested()
            }
            SpaceMenu {
                title: qsTr("Switch S&pace")
                enabled: window.active && !window.modalBlocked
                showActions: false
                spaceRegistry: window.spaceRegistry
                spaces: window.spaceList
                currentSpaceUrl: window.workspaceFolder.toString()
                onSpaceChosen: url => window.requestSwitchSpace(url, false)
            }
            Action {
                id: newTabMenuAction
                text: qsTr("New &Tab")
                shortcut: "Ctrl+T"
                enabled: window.active && !window.modalBlocked
                onTriggered: window.openEmptyTab()
            }
            MenuSeparator {}
            Action {
                text: qsTr("New &Canvas…")
                enabled: window.active && !window.modalBlocked
                onTriggered: {
                    if (window.workspaceFolder.toString().length > 0)
                        window.createFileInFolder(window.workspaceFolder, "canvas");
                    else
                        canvasFolderDialog.open();
                }
            }
            Action {
                id: openQuicklyAction
                text: qsTr("Open &Quickly…")
                shortcut: "Ctrl+K"
                enabled: window.active && !window.otherModalBlocked
                onTriggered: window.toggleOpenQuickly()
            }
            Action {
                id: globalSearchAction
                text: qsTr("Global &Search…")
                shortcut: "Ctrl+Shift+F"
                enabled: window.active && !window.otherModalBlocked
                onTriggered: window.openGlobalSearch()
            }
            Action {
                text: qsTr("&Open…")
                shortcut: StandardKey.Open
                enabled: window.active && !window.modalBlocked
                onTriggered: openDialog.open()
            }
            Action {
                text: qsTr("Open &Folder…")
                shortcut: "Ctrl+Shift+O"
                enabled: window.active && !window.modalBlocked
                onTriggered: folderDialog.open()
            }
            Action {
                text: qsTr("&Save")
                shortcut: StandardKey.Save
                enabled: window.active && window.activeDocumentView !== null && !window.modalBlocked
                onTriggered: window.requestSaveActive()
            }
            Action {
                text: qsTr("Save &As…")
                shortcut: StandardKey.SaveAs
                enabled: window.active && window.activeDocumentView !== null && !window.modalBlocked
                onTriggered: window.openSaveDialog(window.activeDocumentView.tabId)
            }
            MenuSeparator {}
            Menu {
                title: qsTr("Select Tab")

                Action {
                    text: qsTr("Select Home")
                    shortcut: "Ctrl+1"
                    enabled: window.active && !window.modalBlocked
                    onTriggered: tabManager.switchToShortcutIndex(0)
                }
                Action {
                    text: qsTr("Select Tab 1")
                    shortcut: "Ctrl+2"
                    enabled: window.active && !window.modalBlocked
                    onTriggered: {
                        tabManager.switchToShortcutIndex(1);
                        if (window.activeDocumentView)
                            Qt.callLater(window.activeDocumentView.focusEditor);
                    }
                }
                Action {
                    text: qsTr("Select Tab 2")
                    shortcut: "Ctrl+3"
                    enabled: window.active && !window.modalBlocked
                    onTriggered: {
                        tabManager.switchToShortcutIndex(2);
                        if (window.activeDocumentView)
                            Qt.callLater(window.activeDocumentView.focusEditor);
                    }
                }
                Action {
                    text: qsTr("Select Tab 3")
                    shortcut: "Ctrl+4"
                    enabled: window.active && !window.modalBlocked
                    onTriggered: {
                        tabManager.switchToShortcutIndex(3);
                        if (window.activeDocumentView)
                            Qt.callLater(window.activeDocumentView.focusEditor);
                    }
                }
                Action {
                    text: qsTr("Select Tab 4")
                    shortcut: "Ctrl+5"
                    enabled: window.active && !window.modalBlocked
                    onTriggered: {
                        tabManager.switchToShortcutIndex(4);
                        if (window.activeDocumentView)
                            Qt.callLater(window.activeDocumentView.focusEditor);
                    }
                }
                Action {
                    text: qsTr("Select Tab 5")
                    shortcut: "Ctrl+6"
                    enabled: window.active && !window.modalBlocked
                    onTriggered: {
                        tabManager.switchToShortcutIndex(5);
                        if (window.activeDocumentView)
                            Qt.callLater(window.activeDocumentView.focusEditor);
                    }
                }
                Action {
                    text: qsTr("Select Tab 6")
                    shortcut: "Ctrl+7"
                    enabled: window.active && !window.modalBlocked
                    onTriggered: {
                        tabManager.switchToShortcutIndex(6);
                        if (window.activeDocumentView)
                            Qt.callLater(window.activeDocumentView.focusEditor);
                    }
                }
                Action {
                    text: qsTr("Select Tab 7")
                    shortcut: "Ctrl+8"
                    enabled: window.active && !window.modalBlocked
                    onTriggered: {
                        tabManager.switchToShortcutIndex(7);
                        if (window.activeDocumentView)
                            Qt.callLater(window.activeDocumentView.focusEditor);
                    }
                }
                Action {
                    text: qsTr("Select Tab 8")
                    shortcut: "Ctrl+9"
                    enabled: window.active && !window.modalBlocked
                    onTriggered: {
                        tabManager.switchToShortcutIndex(8);
                        if (window.activeDocumentView)
                            Qt.callLater(window.activeDocumentView.focusEditor);
                    }
                }
                MenuSeparator {}
                Action {
                    text: qsTr("Previous Tab")
                    shortcut: "Ctrl+Alt+Left"
                    enabled: window.active && !window.modalBlocked && tabManager.tabCount > 0
                    onTriggered: {
                        tabManager.switchToPreviousTab();
                        if (window.activeDocumentView)
                            Qt.callLater(window.activeDocumentView.focusEditor);
                    }
                }
                Action {
                    text: qsTr("Next Tab")
                    shortcut: "Ctrl+Alt+Right"
                    enabled: window.active && !window.modalBlocked && tabManager.tabCount > 0
                    onTriggered: {
                        tabManager.switchToNextTab();
                        if (window.activeDocumentView)
                            Qt.callLater(window.activeDocumentView.focusEditor);
                    }
                }
            }
            MenuSeparator {}
            Action {
                text: qsTr("&Close Tab")
                shortcut: "Ctrl+W"
                enabled: window.active
                onTriggered: window.handleCloseShortcut()
            }
            Action {
                text: qsTr("Close &Window")
                shortcut: "Ctrl+Shift+W"
                enabled: window.active
                onTriggered: window.close()
            }
        }
        Menu {
            title: qsTr("&Markdown")

            Menu {
                title: qsTr("Display &Mode")
                enabled: window.active && !window.modalBlocked && window.activeNoteView !== null && window.activeNoteView.canSwitchDisplayMode

                ActionGroup {
                    id: displayModeActions
                }

                Action {
                    ActionGroup.group: displayModeActions
                    text: qsTr("&Live Preview")
                    checkable: true
                    checked: window.activeNoteView !== null && window.activeNoteView.displayMode === "live"
                    onTriggered: window.activeNoteView.setDisplayMode("live")
                }
                Action {
                    ActionGroup.group: displayModeActions
                    text: qsTr("&Source Mode")
                    checkable: true
                    checked: window.activeNoteView !== null && window.activeNoteView.sourceMode
                    onTriggered: window.activeNoteView.setDisplayMode("source")
                }
                Action {
                    ActionGroup.group: displayModeActions
                    text: qsTr("&Reading")
                    checkable: true
                    checked: window.activeNoteView !== null && window.activeNoteView.readingMode
                    onTriggered: window.activeNoteView.setDisplayMode("reading")
                }
            }
            Action {
                text: qsTr("&Paragraph Focus")
                checkable: true
                checked: window.paragraphFocusEnabled
                enabled: window.active && !window.modalBlocked && !!window.activeNoteView?.canFormat
                onTriggered: window.paragraphFocusEnabled = checked
            }
            MenuSeparator {}
            Action {
                text: qsTr("&Find…")
                shortcut: StandardKey.Find
                enabled: window.active && !window.modalBlocked && !!window.activeNoteView?.canSearch
                onTriggered: if (window.activeNoteView)
                    window.activeNoteView.openFind()
            }
            Action {
                text: qsTr("Find && &Replace…")
                shortcut: Qt.platform.os === "osx" ? "Ctrl+Alt+F" : "Ctrl+H"
                enabled: window.active && !window.modalBlocked && !!window.activeNoteView?.canSearch
                    && !window.activeNoteView.readingMode
                onTriggered: if (window.activeNoteView)
                    window.activeNoteView.openFindReplace()
            }
            MenuSeparator {}

            Menu {
                title: qsTr("F&ormat")

                Action {
                    text: qsTr("&Bold")
                    shortcut: StandardKey.Bold
                    enabled: window.canFormatEditor()
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.toggleBold()
                }
                Action {
                    text: qsTr("&Italic")
                    shortcut: StandardKey.Italic
                    enabled: window.canFormatEditor()
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.toggleItalic()
                }
                MenuSeparator {}
                Action {
                    text: qsTr("Bulleted &List")
                    shortcut: "Ctrl+Shift+8"
                    enabled: window.canFormatEditor() && window.activeNoteView && !window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.toggleBulletList()
                }
                Action {
                    text: qsTr("&Numbered List")
                    shortcut: "Ctrl+Shift+7"
                    enabled: window.canFormatEditor() && window.activeNoteView && !window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.toggleNumberedList()
                }
                Action {
                    text: qsTr("&Checklist")
                    shortcut: "Ctrl+Shift+9"
                    enabled: window.canFormatEditor() && window.activeNoteView && !window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.toggleChecklist()
                }
                Action {
                    text: qsTr("Toggle Check&box")
                    shortcut: "Ctrl+L"
                    enabled: window.canFormatEditor() && window.activeNoteView && !window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.toggleTaskCompletion()
                }
                MenuSeparator {}
                Action {
                    text: qsTr("Code &Block")
                    shortcut: "Ctrl+Alt+C"
                    enabled: window.canFormatEditor() && window.activeNoteView && !window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.insertCodeBlock()
                }
            }
            Menu {
                title: qsTr("&Table")

                Action {
                    text: qsTr("&Insert Table")
                    shortcut: "Ctrl+Alt+T"
                    enabled: window.canFormatEditor()
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.insertTable()
                }
                MenuSeparator {}
                Action {
                    text: qsTr("Add Row &Above")
                    enabled: window.canFormatEditor() && window.activeNoteView && window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.tableAddRowAbove()
                }
                Action {
                    text: qsTr("Add Row &Below")
                    enabled: window.canFormatEditor() && window.activeNoteView && window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.tableAddRowBelow()
                }
                Action {
                    text: qsTr("&Delete Row")
                    enabled: window.canFormatEditor() && window.activeNoteView && window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.tableDeleteRow()
                }
                MenuSeparator {}
                Action {
                    text: qsTr("Add Column &Left")
                    enabled: window.canFormatEditor() && window.activeNoteView && window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.tableAddColumnLeft()
                }
                Action {
                    text: qsTr("Add Column &Right")
                    enabled: window.canFormatEditor() && window.activeNoteView && window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.tableAddColumnRight()
                }
                Action {
                    text: qsTr("Delete &Column")
                    enabled: window.canFormatEditor() && window.activeNoteView && window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.tableDeleteColumn()
                }
                MenuSeparator {}
                Action {
                    text: qsTr("&Format Table")
                    enabled: window.canFormatEditor() && window.activeNoteView && window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.formatTable()
                }
                Action {
                    text: qsTr("Delete Table")
                    enabled: window.canFormatEditor() && window.activeNoteView && window.activeNoteView.inTable
                    onTriggered: if (window.activeNoteView)
                        window.activeNoteView.tableDeleteTable()
                }
            }
            MenuSeparator {}
            Action {
                id: paginatedLayoutAction
                text: qsTr("&Paginated")
                checkable: true
                checked: window.editorLayoutMode === "page"
                ActionGroup.group: editorLayoutActionGroup
                enabled: window.active && !window.modalBlocked
                onTriggered: window.editorLayoutModeRequested("page")
            }
            Action {
                id: singlePageLayoutAction
                text: qsTr("&Single Page")
                checkable: true
                checked: window.editorLayoutMode === "singlePage"
                ActionGroup.group: editorLayoutActionGroup
                enabled: window.active && !window.modalBlocked
                onTriggered: window.editorLayoutModeRequested("singlePage")
            }
            Action {
                id: fullWidthLayoutAction
                text: qsTr("&Full Width")
                checkable: true
                checked: window.editorLayoutMode === "continuous"
                ActionGroup.group: editorLayoutActionGroup
                enabled: window.active && !window.modalBlocked
                onTriggered: window.editorLayoutModeRequested("continuous")
            }
        }
        Menu {
            title: qsTr("&Canvas")

            Action {
                text: qsTr("Show Object Guidelines")
                enabled: window.active && !window.modalBlocked
                checkable: true
                checked: AppearanceSettings.canvasObjectGuidelines
                onTriggered: AppearanceSettings.canvasObjectGuidelines = checked
            }
            Action {
                text: qsTr("Show Grid Dots")
                enabled: window.active && !window.modalBlocked
                checkable: true
                checked: AppearanceSettings.canvasGridDots
                onTriggered: AppearanceSettings.canvasGridDots = checked
            }
            Action {
                text: qsTr("Show Minimap")
                enabled: window.active && !window.modalBlocked
                checkable: true
                checked: GeneralSettings.canvasMinimap
                onTriggered: GeneralSettings.canvasMinimap = checked
            }
            MenuSeparator {}
            Action {
                text: qsTr("Show File Details on Hover")
                enabled: window.active && !window.modalBlocked
                checkable: true
                checked: AppearanceSettings.canvasHoverLabels
                onTriggered: AppearanceSettings.canvasHoverLabels = checked
            }
            Action {
                text: qsTr("Enlarge Objects on Hover")
                enabled: window.active && !window.modalBlocked
                checkable: true
                checked: AppearanceSettings.canvasHoverScale
                onTriggered: AppearanceSettings.canvasHoverScale = checked
            }
            MenuSeparator {}
            Action {
                text: qsTr("Show Markdown Syntax in Text")
                enabled: window.active && !window.modalBlocked
                checkable: true
                checked: AppearanceSettings.canvasMarkdownSyntax
                onTriggered: AppearanceSettings.canvasMarkdownSyntax = checked
            }
        }
        Menu {
            title: qsTr("&View")

            Action {
                id: navigateBackAction
                text: qsTr("Back")
                shortcut: Qt.platform.os === "osx" ? "Ctrl+[" : "Alt+Left"
                enabled: window.active && !window.modalBlocked && window.backHistory.length > 0
                onTriggered: window.requestHistoryNavigation(false, 0)
            }
            Action {
                id: navigateForwardAction
                text: qsTr("Forward")
                shortcut: Qt.platform.os === "osx" ? "Ctrl+]" : "Alt+Right"
                enabled: window.active && !window.modalBlocked && window.forwardHistory.length > 0
                onTriggered: window.requestHistoryNavigation(true, 0)
            }
            MenuSeparator {}

            Action {
                id: toggleSidebarAction
                text: qsTr("Show &Left Sidebar")
                checkable: true
                checked: window.sidebarOpen
                enabled: window.active && !window.modalBlocked && window.leftSidebarAvailable
                onTriggered: window.setLeftSidebarVisible(checked)
            }
            Action {
                id: toggleRightSidebarAction
                text: qsTr("Show &Right Sidebar")
                checkable: true
                checked: window.rightSidebarOpen
                enabled: window.active && !window.modalBlocked && window.rightSidebarAvailable
                onTriggered: window.setRightSidebarShown(checked)
            }
            MenuSeparator {}
            Action {
                id: toggleExplorerAction
                text: qsTr("Show &Files")
                checkable: true
                checked: window.explorerShownInUi
                enabled: window.active && !window.modalBlocked && window.workspace !== null
                onTriggered: window.setExplorerPanelShown(checked)
            }
            Action {
                id: toggleDocumentSearchAction
                text: qsTr("Show &Document Search")
                checkable: true
                checked: window.searchShownInUi
                enabled: window.active && !window.modalBlocked && !!window.activeNoteView?.canSearch
                onTriggered: window.setDocumentSearchShown(checked, false)
            }
            Action {
                id: toggleGlobalSearchAction
                text: qsTr("Show &Global Search")
                checkable: true
                checked: window.globalSearchShownInUi
                enabled: window.active && !window.modalBlocked
                onTriggered: window.setGlobalSearchPanelShown(checked)
            }
            Action {
                id: toggleBookmarksAction
                text: qsTr("Show &Bookmarks")
                checkable: true
                checked: window.bookmarksShownInUi
                enabled: window.active && !window.modalBlocked && window.workspace !== null
                onTriggered: window.setBookmarksPanelShown(checked)
            }
            Action {
                id: toggleAttachmentsAction
                text: qsTr("Show &Attachments")
                shortcut: "Ctrl+Shift+A"
                checkable: true
                checked: window.attachmentsShownInUi
                enabled: window.active && !window.modalBlocked && window.activeAttachmentsView !== null
                onTriggered: window.setAttachmentsPanelShown(checked)
            }
            Action {
                id: toggleOutlineAction
                text: qsTr("Show &Outline")
                shortcut: "Ctrl+Alt+O"
                checkable: true
                checked: window.outlineShownInUi
                enabled: window.active && !window.modalBlocked && window.activeNoteView !== null
                onTriggered: window.setOutlinePanelShown(checked)
            }
        }
        HelpMenu {
            targetWindow: window
            modalBlocked: window.modalBlocked
            onKeyboardShortcutsRequested: helpDialogs.openKeyboardShortcuts()
            onMarkdownReferenceRequested: helpDialogs.openMarkdownReference()
            onAboutRequested: AppearanceSettings.requestOpenAbout()
        }
    }

    HelpDialogs {
        id: helpDialogs
        parentWindow: window
    }

    Component {
        id: windowMenuComponent
        WindowMenu {
            targetWindow: window
            modalBlocked: window.modalBlocked
            windowList: window.windowMenuEntries
            onBringAllToFrontRequested: window.bringAllToFrontRequested()
            onActivateWindowRequested: function (targetId, isLaunch) {
                window.activateWindowRequested(targetId, isLaunch);
            }
        }
    }

    Component {
        id: quitSeparatorComponent
        MenuSeparator {}
    }

    Component {
        id: quitActionComponent
        Action {
            text: qsTr("&Quit")
            shortcut: StandardKey.Quit
            enabled: window.active
            onTriggered: window.quitRequested()
        }
    }

    Item {
        anchors.fill: parent
        z: 1100

        // Keep history clicks above the content without taking over its hover cursor.
        TapHandler {
            acceptedButtons: Qt.BackButton | Qt.ForwardButton
            enabled: window.active && !window.modalBlocked
            gesturePolicy: TapHandler.ReleaseWithinBounds
            onTapped: (eventPoint, button) => window.requestHistoryNavigation(button === Qt.ForwardButton, 0)
        }
    }

    NativeDialogs.FolderDialog {
        id: folderDialog
        title: qsTr("Open Folder as Space")
        onAccepted: window.requestSwitchSpace(selectedFolder, false)
    }

    NativeDialogs.FolderDialog {
        id: canvasFolderDialog
        title: qsTr("Choose a folder for the new canvas")
        onAccepted: window.createFileInFolder(selectedFolder, "canvas")
    }

    NativeDialogs.FileDialog {
        id: openDialog
        title: qsTr("Open File")
        nameFilters: [qsTr("Notes and canvases (*.md *.markdown *.canvas.json)"), qsTr("All files (*)")]
        onAccepted: {
            const folder = currentFolder;
            window.openFileInTab(selectedFile, "", workspaceNote.fileKind(selectedFile),
                function () { saveDialog.currentFolder = folder; });
        }
    }

    NativeDialogs.FileDialog {
        id: saveDialog
        property int targetTabId: 0
        property var afterSave: null
        property var onCancel: null
        property bool forCanvas: false

        title: forCanvas ? qsTr("Save Canvas File") : qsTr("Save Markdown File")
        fileMode: NativeDialogs.FileDialog.SaveFile
        nameFilters: forCanvas ? [qsTr("Canvas files (*.canvas.json)")]
            : [qsTr("Markdown files (*.md *.markdown)"), qsTr("All files (*)")]
        defaultSuffix: forCanvas ? "" : "md"
        onRejected: {
            const cancel = onCancel;
            targetTabId = 0;
            afterSave = null;
            onCancel = null;
            if (cancel)
                Qt.callLater(cancel);
        }
        onAccepted: {
            const tabId = targetTabId;
            const proceed = afterSave;
            const cancel = onCancel;
            targetTabId = 0;
            afterSave = null;
            onCancel = null;
            const view = window.tabViews[tabId];
            if (view?.isCanvasTab) {
                const destination = view.saveDestination(selectedFile);
                const existing = destination ? tabManager.findTabIdByUrl(destination) : 0;
                if (existing > 0 && existing !== tabId) {
                    window.showFileError(qsTr("Could not save canvas"), qsTr("That canvas is already open in another tab."));
                    if (cancel)
                        Qt.callLater(cancel);
                    return;
                }
            }
            if (view && view.isEditableDocument && view.saveDocument(selectedFile)) {
                openDialog.currentFolder = currentFolder;
                if (proceed)
                    proceed();
            } else if (cancel) {
                Qt.callLater(cancel);
            }
        }
    }

    ModalDialog {
        id: unsavedDialog
        property int targetTabId: 0
        property string targetTitle: ""
        property var onProceed: null
        property var onCancel: null

        backdropSource: windowBackdropTarget
        title: qsTr("Save changes?")
        message: targetTitle.length > 0
            ? qsTr("“%1” has unsaved changes.").arg(targetTitle)
            : qsTr("This document has unsaved changes.")
        acceptText: qsTr("Save")
        discardText: qsTr("Don't Save")

        onAccepted: {
            const tabId = targetTabId;
            const proceed = onProceed;
            const cancel = onCancel;
            onProceed = null;
            onCancel = null;
            Qt.callLater(window.requestSaveForTab, tabId, proceed, cancel);
        }
        onDiscarded: {
            const proceed = onProceed;
            onProceed = null;
            onCancel = null;
            close();
            if (proceed)
                Qt.callLater(proceed);
        }
        onRejected: {
            const cancel = onCancel;
            onProceed = null;
            onCancel = null;
            if (cancel)
                Qt.callLater(cancel);
        }
    }

    ModalDialog {
        id: closeWindowConfirmDialog
        property string messageText: ""

        backdropSource: windowBackdropTarget
        title: qsTr("Close window?")
        message: messageText
        acceptText: qsTr("Close Window")

        onAccepted: {
            Qt.callLater(function () {
                window.close();
            });
        }
    }

    Dialog {
        id: renameDialog
        property string targetUrl: ""
        property bool isDir: false
        property string originalName: ""
        property string extensionSuffix: ""
        property string visibleExtensionSuffix: ""
        property string errorMessage: ""

        anchors.centerIn: Overlay.overlay
        implicitWidth: Math.min(400, Math.max(300, window.width - 64))
        title: isDir ? qsTr("Rename Folder") : qsTr("Rename File")
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape

        function openForItem(entry) {
            targetUrl = entry.url || "";
            isDir = !!entry.isDir;
            originalName = entry.name || "";
            errorMessage = "";
            if (isDir) {
                extensionSuffix = "";
                visibleExtensionSuffix = "";
                renameField.text = originalName;
            } else {
                const parts = workspaceNote.splitFileName(originalName);
                extensionSuffix = (parts && parts.extension) ? parts.extension : "";
                visibleExtensionSuffix = (parts && parts.visibleExtension) ? parts.visibleExtension : "";
                renameField.text = (parts && parts.baseName !== undefined) ? parts.baseName : originalName;
            }
            open();
            Qt.callLater(function () {
                renameField.forceActiveFocus();
                renameField.selectAll();
            });
        }

        function attemptCommit() {
            const trimmed = renameField.text.trim();
            if (trimmed.length === 0)
                return;
            const fullName = (!isDir && extensionSuffix.length > 0) ? (trimmed + "." + extensionSuffix) : trimmed;
            const result = workspaceNote.renameItem(targetUrl, fullName);
            if (!result || result.error) {
                errorMessage = (result && result.error) || qsTr("Could not rename item.");
                return;
            }
            const oldUrl = result.oldUrl || targetUrl;
            const newUrl = result.url || targetUrl;
            const newName = result.name || fullName;
            const itemIsDir = result.isDir !== undefined ? !!result.isDir : isDir;
            const unchanged = !!result.unchanged;
            accept();
            if (!unchanged) {
                window.applyItemRenamed(oldUrl, newUrl, newName, itemIsDir);
                window.itemRenamedGlobally(window.windowId, oldUrl, newUrl, newName, itemIsDir);
                noteSidebar.selectUrl(newUrl);
            }
        }

        contentItem: ColumnLayout {
            spacing: 8

            RowLayout {
                Layout.fillWidth: true
                spacing: 4

                TextField {
                    id: renameField
                    Layout.fillWidth: true
                    selectByMouse: true
                    onTextEdited: renameDialog.errorMessage = ""
                    onAccepted: renameDialog.attemptCommit()
                }

                Label {
                    visible: !renameDialog.isDir && renameDialog.visibleExtensionSuffix.length > 0
                    text: renameDialog.visibleExtensionSuffix
                    textFormat: Text.PlainText
                    color: Qt.alpha(window.palette.windowText, 0.42)
                }
            }

            Label {
                Layout.fillWidth: true
                visible: renameDialog.errorMessage.length > 0
                text: renameDialog.errorMessage
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                color: "#ef4444"
                font.pixelSize: 12
            }
        }

        footer: DialogButtonBox {
            Button {
                text: qsTr("Cancel")
                DialogButtonBox.buttonRole: DialogButtonBox.RejectRole
                onClicked: renameDialog.reject()
            }
            Button {
                text: qsTr("Rename")
                highlighted: true
                enabled: renameField.text.trim().length > 0
                DialogButtonBox.buttonRole: DialogButtonBox.ActionRole
                onClicked: renameDialog.attemptCommit()
            }
        }
    }

    ModalDialog {
        id: trashConfirmDialog
        property var targets: []
        readonly property var firstTarget: targets.length ? targets[0] : null

        backdropSource: windowBackdropTarget
        title: qsTr("Move to Trash")
        message: targets.length > 1
            ? qsTr("Are you sure you want to move %1 items to the Trash?").arg(targets.length)
            : firstTarget && firstTarget.isDir
                ? qsTr("Are you sure you want to move “%1” and all its contents to the Trash?").arg(firstTarget.name)
                : qsTr("Are you sure you want to move “%1” to the Trash?").arg(firstTarget ? firstTarget.name : "")
        iconName: "trash-2"
        destructive: true
        acceptText: qsTr("Move to Trash")

        onAccepted: {
            const pending = targets;
            Qt.callLater(window.performTrashItems, pending);
        }
    }

    ModalDialog {
        id: errorDialog
        backdropSource: windowBackdropTarget
        iconName: "triangle-alert"
        warning: true
        rejectText: ""
    }

    component SidebarPagerHost: Item {
        id: pagerHost
        property string side: "right"
        property var panelOrder: []
        property string activePanel: ""
        property bool sidebarOpen: false
        property bool sidebarReady: false
        property real viewportOpenProgress: 0
        property Item containerItem: null
        property bool toolbarDragActive: false
        property bool toolbarContextMenuOpen: false

        signal panelSelected(string panelId)

        property real pagePosition: 0
        property bool swipeActive: false
        property real swipeStartPage: 0
        property real swipeTotalX: 0
        property bool swipeThresholdArmed: false
        property int swipeThresholdDir: 0
        property bool pendingTrackpadSettle: false
        property real pendingTrackpadVelocity: 0

        clip: true

        onActivePanelChanged: handleActivePanelChanged()
        onPanelOrderChanged: snapToActivePanel()
        Component.onCompleted: snapToActivePanel()

        function currentActiveIndex() {
            const order = panelOrder;
            const idx = order ? order.indexOf(activePanel) : -1;
            return idx >= 0 ? idx : 0;
        }

        function panelSlideX(panelId, order, pagePos, hostWidth) {
            if (!order || order.length <= 1)
                return 0;
            const slot = order.indexOf(panelId);
            if (slot < 0)
                return 0;
            return (slot - pagePos) * hostWidth;
        }

        function isPanelVisibleInPager(panelId, order, pagePos) {
            if (!order || order.length <= 1)
                return false;
            const slot = order.indexOf(panelId);
            if (slot < 0)
                return false;
            return Math.abs(slot - pagePos) < 0.999;
        }

        function snapToActivePanel() {
            slideAnimation.stop();
            swipeActive = false;
            swipeThresholdArmed = false;
            swipeThresholdDir = 0;
            pendingTrackpadSettle = false;
            pendingTrackpadVelocity = 0;
            pagePosition = currentActiveIndex();
        }

        function animateToIndex(targetIdx, fromTrackpad, velocityX) {
            const order = panelOrder || [];
            const maxIdx = Math.max(0, order.length - 1);
            const clampedTarget = Math.max(0, Math.min(maxIdx, targetIdx));
            slideAnimation.stop();
            const remaining = Math.abs(clampedTarget - pagePosition);
            if (remaining < 0.0005) {
                pagePosition = clampedTarget;
                return;
            }
            let duration;
            if (fromTrackpad) {
                const speedFactor = Math.min(1.0, Math.abs(velocityX || 0) / 900.0);
                duration = Math.round((150 + 90 * Math.min(1.0, remaining)) * (1.0 - 0.30 * speedFactor));
            } else {
                duration = Math.round(180 + 75 * Math.min(2.0, remaining));
            }
            slideAnimation.to = clampedTarget;
            slideAnimation.duration = Math.max(110, duration);
            slideAnimation.start();
        }

        function handleActivePanelChanged() {
            const fromTrackpad = pendingTrackpadSettle;
            const velocity = pendingTrackpadVelocity;
            pendingTrackpadSettle = false;
            pendingTrackpadVelocity = 0;

            if (window.restoringPanels || !sidebarOpen
                    || viewportOpenProgress <= 0.5
                    || !panelOrder || panelOrder.length <= 1) {
                snapToActivePanel();
                return;
            }
            animateToIndex(currentActiveIndex(), fromTrackpad, velocity);
        }

        function swipeDistanceThreshold() {
            return Math.max(44, Math.min(88, width * 0.25));
        }

        function beginSwipe() {
            if (!panelOrder || panelOrder.length <= 1)
                return;
            slideAnimation.stop();
            swipeActive = true;
            swipeStartPage = pagePosition;
            swipeTotalX = 0;
            swipeThresholdArmed = false;
            swipeThresholdDir = 0;
        }

        function updateSwipe(dx) {
            if (!swipeActive || !panelOrder || panelOrder.length <= 1)
                return;
            swipeTotalX += dx;
            const w = Math.max(1, width);
            const maxPage = Math.max(0, panelOrder.length - 1);
            const rawPage = swipeStartPage - swipeTotalX / w;
            if (rawPage < 0) {
                const overflow = -rawPage;
                pagePosition = -(0.35 * overflow / (1.0 + 1.4 * overflow));
            } else if (rawPage > maxPage) {
                const overflow = rawPage - maxPage;
                pagePosition = maxPage + (0.35 * overflow / (1.0 + 1.4 * overflow));
            } else {
                pagePosition = rawPage;
            }

            const step = swipeTotalX < 0 ? 1 : (swipeTotalX > 0 ? -1 : 0);
            const neighbor = currentActiveIndex() + step;
            const hasNeighbor = step !== 0 && neighbor >= 0 && neighbor <= maxPage;
            const threshold = swipeDistanceThreshold();
            const wasArmed = swipeThresholdArmed && swipeThresholdDir === step;
            const nowArmed = hasNeighbor && Math.abs(swipeTotalX) >= (wasArmed ? threshold * 0.85 : threshold);
            if (nowArmed && !wasArmed)
                sidebarSwipe.thresholdHaptic();
            swipeThresholdArmed = nowArmed;
            swipeThresholdDir = nowArmed ? step : 0;
        }

        function finishSwipe(canceled, velocityX) {
            if (!swipeActive)
                return;
            swipeActive = false;
            swipeThresholdArmed = false;
            swipeThresholdDir = 0;

            const order = panelOrder || [];
            const maxIdx = Math.max(0, order.length - 1);
            const currentIdx = currentActiveIndex();
            if (canceled || order.length <= 1) {
                animateToIndex(currentIdx, true, 0);
                return;
            }

            const distThreshold = swipeDistanceThreshold();
            const flickVelThreshold = 260;
            const opposingFlick = Math.abs(velocityX) >= flickVelThreshold
                && swipeTotalX !== 0
                && Math.sign(velocityX) !== Math.sign(swipeTotalX);
            const forwardFlick = Math.abs(swipeTotalX) >= 12
                && Math.abs(velocityX) >= flickVelThreshold
                && Math.sign(velocityX) === Math.sign(swipeTotalX);

            let targetIdx = Math.max(0, Math.min(maxIdx, Math.round(pagePosition)));
            if (targetIdx !== currentIdx && opposingFlick) {
                targetIdx = currentIdx;
            } else if (targetIdx === currentIdx) {
                const draggedEnough = Math.abs(swipeTotalX) >= distThreshold && !opposingFlick;
                if (draggedEnough || forwardFlick) {
                    const step = swipeTotalX < 0 ? 1 : -1;
                    targetIdx = Math.max(0, Math.min(maxIdx, currentIdx + step));
                }
            }

            if (targetIdx !== currentIdx && targetIdx >= 0 && targetIdx < order.length) {
                pendingTrackpadSettle = true;
                pendingTrackpadVelocity = velocityX;
                pagerHost.panelSelected(order[targetIdx]);
                pendingTrackpadSettle = false;
                pendingTrackpadVelocity = 0;
                const settledIdx = currentActiveIndex();
                if (!slideAnimation.running && Math.abs(pagePosition - settledIdx) > 0.0005)
                    animateToIndex(settledIdx, true, velocityX);
            } else {
                animateToIndex(currentIdx, true, velocityX);
            }
        }

        function stepByDirection(direction) {
            const order = panelOrder || [];
            if (order.length <= 1 || direction === 0)
                return;
            const nextIdx = currentActiveIndex() + (direction > 0 ? 1 : -1);
            if (nextIdx >= 0 && nextIdx < order.length)
                pagerHost.panelSelected(order[nextIdx]);
        }

        NumberAnimation {
            id: slideAnimation
            target: pagerHost
            property: "pagePosition"
            easing.type: Easing.OutCubic
        }

        TrackpadHorizontalSwipe {
            id: sidebarSwipe
            window: pagerHost.containerItem ? pagerHost.containerItem.Window.window : null
            area: pagerHost.containerItem
            excludedAreas: (window.attachmentsDockSide === pagerHost.side && attachmentsPanel.horizontalScrollExcludedItem)
                ? [attachmentsPanel.horizontalScrollExcludedItem]
                : []
            enabled: pagerHost.sidebarReady
                && pagerHost.panelOrder.length > 1
                && window.active
                && !window.modalBlocked
                && !noteSidebar.contextMenuOpen
                && !noteSidebar.dragActive
                && !attachmentsPanel.contextMenuOpen
                && !documentSearchPanel.contextMenuOpen
                && !outlinePanel.contextMenuOpen
                && !globalSearchPanel.contextMenuOpen
                && !bookmarksPanel.contextMenuOpen
                && !pagerHost.toolbarDragActive
                && !pagerHost.toolbarContextMenuOpen
                && window.draggingPanel === ""
            onSwipeStarted: {
                window.dismissHoverPreview("all", true, false);
                if (window.attachmentsDockSide === pagerHost.side && window.activeAttachmentsView)
                    window.activeAttachmentsView.refreshAttachments();
                if (window.outlineDockSide === pagerHost.side && window.activeNoteView)
                    window.activeNoteView.refreshOutline();
                pagerHost.beginSwipe();
            }
            onSwipeMoved: dx => pagerHost.updateSwipe(dx)
            onSwipeFinished: (canceled, velocityX) => pagerHost.finishSwipe(canceled, velocityX)
            onDiscreteSwipe: direction => pagerHost.stepByDirection(direction)
        }
    }

    WindowTitleBar {
        id: titleBarIntegration
        window: window
        enabled: window.macTitleBar
        tall: window.tallTitleBar
    }

    // Backdrop container wrapping the main window chrome so floating glass overlays
    // (such as Open Quickly) can sample and blur the live content behind them.
    Item {
        id: windowBackdropTarget
        anchors.fill: parent

        Rectangle {
            anchors.fill: parent
            visible: !AppearanceSettings.translucent
            color: window.palette.window
            z: -10
        }

    Item {
        id: sidebarViewport
        property real openProgress: window.sidebarOpen ? 1 : 0

        anchors.left: parent.left
        anchors.leftMargin: window.floatingSidebarInset
        anchors.top: parent.top
        anchors.topMargin: window.fullWidthToolbar
            ? (window.floatingSidebars ? tabBar.height + window.floatingToolbarGap : tabBar.height)
            : window.sidebarTopInset
        anchors.bottom: parent.bottom
        anchors.bottomMargin: window.floatingSidebarInset
        width: window.leftSidebarWidth * openProgress
        visible: width > 0
        z: window.floatingSidebars ? 6 : 0
        clip: !window.floatingSidebars || openProgress < 0.995
        onWidthChanged: {
            if (spaceSwitcherOverlay.isOpen)
                spaceSwitcherOverlay.syncAnchorPosition();
        }

        Behavior on openProgress {
            enabled: window.visible
            NumberAnimation {
                duration: 260
                easing.type: Easing.OutCubic
            }
        }

        // Translucent window styles show the desktop through the sidebar, so blur it natively too.
        NativeBlurRegion {
            anchors.fill: parent
            active: window.sidebarBlur && AppearanceSettings.translucent
            cornerRadius: window.floatingSidebarRadius
            blurRadius: GeneralSettings.sidebarBlurRadius
            dark: AppearanceSettings.darkTheme
        }

        MouseArea {
            anchors.fill: parent
            z: 1
            visible: !window.sidebarOpen
            acceptedButtons: Qt.AllButtons
            onWheel: wheel => wheel.accepted = true
        }

        // Sits behind the panels: wheel events they leave unhandled (empty areas, lists and
        // scrollers at their bounds) stop here instead of falling through to the canvas below.
        MouseArea {
            anchors.fill: parent
            z: -1
            acceptedButtons: Qt.NoButton
            onWheel: wheel => wheel.accepted = true
        }
    }

    Item {
        id: leftSidebarContainer
        parent: sidebarViewport
        x: sidebarViewport.width - width
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: window.leftSidebarWidth

        HoverHandler {
            id: leftSidebarHover
        }

        // Translucent window styles keep the card area empty so the desktop shows through.
        FloatingCardShadow {
            anchors.fill: parent
            visible: window.floatingSidebars && sidebarViewport.openProgress > 0.05
            opacity: sidebarViewport.openProgress
            cornerRadius: window.floatingSidebarRadius
            fillColor: AppearanceSettings.darkTheme ? "#121216" : "#ffffff"
            hollow: AppearanceSettings.translucent
            shadowColor: Qt.alpha("#000000", AppearanceSettings.darkTheme ? 0.42 : 0.14)
            shadowBlur: 0.78
            blurMax: 24
            shadowVerticalOffset: 6
        }

        SidebarBlurBackdrop {
            anchors.fill: parent
            active: window.sidebarBlur
            sourceItem: workspaceArea
            sourceX: sidebarViewport.x + leftSidebarContainer.x - workspaceArea.x
            sourceY: sidebarViewport.y - workspaceArea.y
            blurRadius: GeneralSettings.sidebarBlurRadius
            cornerRadius: window.floatingSidebarRadius
            devicePixelRatio: window.screen ? window.screen.devicePixelRatio : 1.0
        }

        SidebarBackground {
            anchors.fill: parent
            baseColor: window.palette.window
            accentColor: window.palette.highlight
            cornerRadius: window.floatingSidebarRadius
            floatingStyle: window.floatingSidebars
            blurBehind: window.sidebarBlur
            hovered: leftSidebarHover.hovered || sidebarResizeHandle.containsMouse || sidebarResizeHandle.pressed
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0
            opacity: sidebarViewport.openProgress

            SidebarPagerHost {
                id: leftSidebarContentHost
                Layout.fillWidth: true
                Layout.fillHeight: true
                side: "left"
                panelOrder: window.effectiveLeftSidebarPanelOrder
                activePanel: window.effectiveActiveLeftSidebarPanel
                sidebarOpen: window.sidebarOpen
                sidebarReady: window.sidebarReady
                viewportOpenProgress: sidebarViewport.openProgress
                containerItem: leftSidebarContainer
                toolbarDragActive: leftSidebarToolbar.dragActive
                toolbarContextMenuOpen: leftSidebarToolbar.contextMenuOpen
                onPanelSelected: panelId => window.selectSidebarPanel("left", panelId)
            }

            RightSidebarToolbar {
                id: leftSidebarToolbar
                side: "left"
                visible: window.effectiveLeftSidebarPanelOrder.length > 1
                    || (window.effectiveLeftSidebarPanelOrder.length === 1
                        && window.effectiveLeftSidebarPanelOrder[0] !== "explorer")
                Layout.fillWidth: true
                Layout.preferredHeight: 40
                editorHost: window
                panelOrder: window.effectiveLeftSidebarPanelOrder
                activePanel: window.effectiveActiveLeftSidebarPanel
                activePosition: leftSidebarContentHost.pagePosition
                missingAttachmentCount: window.activeAttachmentsView?.missingAttachmentCount ?? 0
                tooltipsEnabled: window.active && !window.modalBlocked && window.sidebarReady && !leftSidebarContentHost.swipeActive
                onPanelSelected: panelId => window.selectSidebarPanel("left", panelId)
                onPanelReorderRequested: nextOrder => window.reorderSidebarPanels("left", nextOrder)
                onPanelFloatRequested: panelId => window.undockPanelFromSidebar(panelId)
                onPanelMoveOtherSideRequested: panelId => window.dockPanelToSidebar(panelId, "right")
                onPanelCloseRequested: panelId => window.closeSidebarPanel(panelId)
                onCloseSidebarRequested: window.closeSidebar("left")
            }

            Item {
                id: leftSidebarSpaceFooter
                visible: window.spaceSwitcherInSidebar
                Layout.fillWidth: true
                Layout.preferredHeight: 44

                Rectangle {
                    visible: !leftSidebarToolbar.visible
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: 1
                    color: Qt.alpha(window.palette.windowText, AppearanceSettings.darkTheme ? 0.09 : 0.08)
                }

                SpaceSwitcherButton {
                    id: sidebarSpaceSwitcherButton
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    stretch: true
                    tooltipAbove: true
                    tooltipHost: window
                    tooltipAllowed: window.sidebarReady && !leftSidebarContentHost.swipeActive
                        && !leftSidebarToolbar.dragActive && !leftSidebarToolbar.contextMenuOpen
                    menuOpen: spaceSwitcherOverlay.isOpen && window.spaceSwitcherInSidebarFooter
                    spaceName: window.currentSpaceName
                    iconKind: window.currentSpaceIconKind
                    iconValue: window.currentSpaceIconValue
                    onToggleRequested: {
                        window.dismissHoverPreview("tab", true, false)
                        spaceSwitcherOverlay.toggle()
                    }
                }
            }
        }

        // The traffic lights sit in this corner of the header; the space around them drags the window.
        WindowDragArea {
            visible: window.macTitleBar && !window.fullWidthToolbar && width > 0
            width: Math.max(0, Math.min(parent.width, window.titleBarControlsReserve - window.floatingSidebarInset))
            height: 40
            z: 2
            titleBar: titleBarIntegration
        }

        // Hide toggle in the top-right corner, aligned with the docked panel titlebar.
        SidebarToggleButton {
            id: leftSidebarInnerToggle
            visible: window.sidebarTogglesInsideSidebars && window.leftSidebarAvailable
                && sidebarViewport.openProgress > 0.05
            opacity: sidebarViewport.openProgress
            x: parent.width - width - 4
            y: Math.round((40 - height) / 2)
            z: 2
            action: toggleSidebarAction
            tooltipHost: window
            tooltipSource: "tab"
            tooltipAllowed: window.sidebarReady && !leftSidebarContentHost.swipeActive
        }
    }

    NoteSidebar {
        id: noteSidebar
        editorHost: window
        dragOverlay: window.contentItem
        dragCoordinateSpace: window.contentItem
        dockSide: window.explorerDockSide
        titleBarLeadingInset: window.sidebarToggleTitleInset(dockSide, "leading")
        titleBarTrailingInset: window.sidebarToggleTitleInset(dockSide, "trailing")
        preferredFloatingWidth: window.explorerFloatWidth
        parent: dockSide === "left"
            ? leftSidebarContentHost
            : (dockSide === "right" ? rightSidebarContentHost : floatingPanelsLayer)
        visible: dockSide === "left"
            ? (sidebarViewport.visible && window.workspace !== null
               && (window.effectiveActiveLeftSidebarPanel === "explorer"
                   || leftSidebarContentHost.isPanelVisibleInPager("explorer", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition)))
            : (dockSide === "right"
                ? (rightSidebarViewport.visible && window.workspace !== null
                   && (window.effectiveActiveRightSidebarPanel === "explorer"
                       || rightSidebarContentHost.isPanelVisibleInPager("explorer", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition)))
                : window.explorerFloatingVisible)
        x: dockSide === "left"
            ? leftSidebarContentHost.panelSlideX("explorer", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition, leftSidebarContentHost.width)
            : (dockSide === "right"
                ? rightSidebarContentHost.panelSlideX("explorer", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition, rightSidebarContentHost.width)
                : window.explorerFloatX)
        y: dockSide !== "none" ? 0 : window.explorerFloatY
        width: dockSide === "left"
            ? leftSidebarContentHost.width
            : (dockSide === "right"
                ? rightSidebarContentHost.width
                : Math.min(window.explorerFloatWidth, Math.max(220, window.width - 32)))
        height: dockSide === "left"
            ? leftSidebarContentHost.height
            : (dockSide === "right"
                ? rightSidebarContentHost.height
                : Math.min(window.explorerFloatHeight, Math.max(220, window.height - 16)))
        z: dockSide !== "none" ? 0 : window.floatingPanelZ("explorer")
        contentOpacity: dockSide === "left"
            ? sidebarViewport.openProgress
            : (dockSide === "right" ? rightSidebarViewport.openProgress : 1.0)
        localNote: workspaceNote
        activeFile: window.activeFileUrl
        activePreviewUrl: window.activeSidebarPreviewUrl
        onFileRequested: entry => window.requestOpenFile(entry)
        onFolderError: (heading, message) => window.showFileError(heading, message)
        onWatchedFoldersChanged: urls => workspaceWatcher.setWatchedUrls(urls)
        onOpenFileInNewWindowRequested: entry => window.openFileInNewWindowRequested(window.windowId, entry)
        onRenameItemRequested: entry => window.openRenameDialog(entry)
        onCopyFileRequested: entry => window.copyFileToClipboard(entry)
        onDuplicateItemRequested: entry => window.duplicateSidebarItem(entry)
        onRevealItemRequested: url => window.revealUrlInFileManager(url)
        onTrashItemsRequested: entries => window.openTrashConfirmDialog(entries)
        bookmarkStore: bookmarkStore
        onBookmarkRequested: entry => window.addBookmark(entry)
        onRemoveBookmarkRequested: entry => window.removeBookmark(entry)
        onCreateMarkdownFileRequested: folderUrl => window.createFileInFolder(folderUrl, "note")
        onCreateCanvasFileRequested: folderUrl => window.createFileInFolder(folderUrl, "canvas")
        onCreateFolderRequested: parentUrl => window.createFolderInFolder(parentUrl)
        onCopyTextRequested: text => workspaceNote.copyTextToClipboard(text)
        onCopyPathRequested: url => window.copyPathToClipboard(url)
        onMoveItemsRequested: (sourceUrls, destinationFolderUrl, wasMultiSelection) => window.moveSidebarItems(sourceUrls, destinationFolderUrl, wasMultiSelection)
        onRowHoverEntered: (entry, rowItem) => window.handleSidebarRowHoverEntered(entry, rowItem)
        onRowHoverExited: url => window.handleSidebarRowHoverExited(url)
        onHoverPreviewDismissRequested: (immediate, recordAcceleration) => window.dismissHoverPreview("sidebar", immediate, recordAcceleration)
        onCloseRequested: window.setExplorerPanelShown(false)
        onRaised: window.raiseFloatingPanel("explorer")
        onDragStarted: (fromDockSide, targetX, targetY) => window.handlePanelDragStarted("explorer", fromDockSide, targetX, targetY)
        onDragMoved: (targetX, targetY, sceneX, sceneY) => window.handlePanelDragMoved("explorer", targetX, targetY, sceneX, sceneY)
        onDragFinished: canceled => window.handlePanelDragFinished("explorer", canceled)
        onDockLeftRequested: window.dockPanelToSidebar("explorer", "left")
        onDockRightRequested: window.dockPanelToSidebar("explorer", "right")
        onUndockRequested: window.undockPanelFromSidebar("explorer")
        onFloatingResized: (nextW, nextH) => {
            window.explorerFloatWidth = Math.max(220, Math.min(480, Math.round(nextW)));
            window.explorerFloatHeight = Math.max(220, Math.min(window.height - 16, Math.round(nextH)));
            const pt = window.clampFloatingPosition("explorer", window.explorerFloatX, window.explorerFloatY);
            window.explorerFloatX = pt.x;
            window.explorerFloatY = pt.y;
            window.notifyPanelsSessionChanged(false);
        }
    }

    Rectangle {
        id: sidebarDivider
        readonly property int dividerWidth: 2
        readonly property int defaultSidebarWidth: Math.min(240, Math.round(parent.width * 0.36))
        readonly property int minimumSidebarWidth: Math.min(160, Math.round(parent.width * 0.30))
        readonly property int maximumSidebarWidth: Math.min(480, Math.max(defaultSidebarWidth, Math.floor(parent.width - dividerWidth - 320)))
        property real resetStartWidth: 0
        property real resetProgress: 1
        readonly property real resetWidth: resetProgress < 1 ? resetStartWidth + (defaultSidebarWidth - resetStartWidth) * resetProgress : 0

        function boundedWidth(width) {
            return Math.max(minimumSidebarWidth, Math.min(maximumSidebarWidth, width));
        }

        anchors.left: sidebarViewport.right
        anchors.top: parent.top
        // Floating sidebars: keep the line on the straight part of the card's edge so it
        // doesn't overshoot the rounded corners.
        anchors.topMargin: sidebarViewport.anchors.topMargin + window.floatingSidebarRadius
        anchors.bottom: parent.bottom
        anchors.bottomMargin: sidebarViewport.anchors.bottomMargin + window.floatingSidebarRadius
        width: dividerWidth * sidebarViewport.openProgress
        radius: window.floatingSidebars ? 1 : 0
        z: window.floatingSidebars ? 7 : 1
        color: window.floatingSidebars
            ? Qt.alpha(AppearanceSettings.primaryColor, sidebarResizeHandle.pressed ? 0.85 : (sidebarResizeHandle.containsMouse ? 0.55 : 0))
            : Qt.tint(window.palette.mid, Qt.alpha(AppearanceSettings.primaryColor, sidebarResizeHandle.pressed ? 0.85 : (sidebarResizeHandle.containsMouse ? 0.55 : 0)))

        Behavior on color {
            ColorAnimation {
                duration: 140
                easing.type: Easing.OutCubic
            }
        }

        NumberAnimation {
            id: sidebarResetAnimation
            target: sidebarDivider
            property: "resetProgress"
            from: 0
            to: 1
            duration: 220
            easing.type: Easing.OutCubic
            onStopped: sidebarDivider.resetProgress = 1
        }

        MouseArea {
            id: sidebarResizeHandle
            property real pressX: 0
            property int pressWidth: 0
            property int dragWidth: 0

            anchors.fill: parent
            anchors.leftMargin: -4
            anchors.rightMargin: -4
            visible: window.sidebarReady
            enabled: window.active && !window.modalBlocked
                && !noteSidebar.contextMenuOpen && !noteSidebar.dragActive
                && !attachmentsPanel.contextMenuOpen
                && !documentSearchPanel.contextMenuOpen
                && !outlinePanel.contextMenuOpen
                && !globalSearchPanel.contextMenuOpen
                && !bookmarksPanel.contextMenuOpen
                && !tabBar.dragActive
            hoverEnabled: true
            preventStealing: true
            cursorShape: Qt.SplitHCursor

            onPressed: mouse => {
                if (sidebarResetAnimation.running)
                    sidebarResetAnimation.pause();
                pressX = mapToItem(window.contentItem, mouse.x, mouse.y).x;
                pressWidth = Math.round(window.leftSidebarWidth);
                window.dismissHoverPreview("all", true, false);
            }

            onPositionChanged: mouse => {
                if (!pressed)
                    return;

                // Use a stationary coordinate space as the handle moves with the divider.
                const delta = mapToItem(window.contentItem, mouse.x, mouse.y).x - pressX;
                if (dragWidth === 0 && Math.abs(delta) < 3)
                    return;
                dragWidth = sidebarDivider.boundedWidth(Math.round(pressWidth + delta));
                sidebarResetAnimation.stop();
            }

            onReleased: {
                if (dragWidth > 0 && dragWidth !== pressWidth)
                    AppearanceSettings.preferredSidebarWidth = dragWidth;
                dragWidth = 0;
                if (sidebarResetAnimation.paused)
                    sidebarResetAnimation.resume();
            }

            onCanceled: {
                dragWidth = 0;
                if (sidebarResetAnimation.paused)
                    sidebarResetAnimation.resume();
            }

            onDoubleClicked: {
                const startWidth = window.leftSidebarWidth;
                sidebarResetAnimation.stop();
                sidebarDivider.resetStartWidth = startWidth;
                sidebarDivider.resetProgress = 0;
                AppearanceSettings.preferredSidebarWidth = 0;
                sidebarResetAnimation.start();
            }
        }
    }

    Item {
        id: workspaceArea
        anchors.left: parent.left
        // Move the workspace once per frame using the combined sidebar and divider width,
        // or let it span edge-to-edge underneath when floating sidebars are enabled.
        anchors.leftMargin: window.floatingSidebars ? 0 : window.leftSidebarOccupiedWidth
        anchors.right: parent.right
        anchors.rightMargin: window.floatingSidebars ? 0 : window.rightSidebarOccupiedWidth
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        onXChanged: window.repositionActivePreview()
        onWidthChanged: window.repositionActivePreview()

        Item {
            id: tabContentContainer
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: diskWarningBanner.top
            z: 0

            // Keep the capture opaque in solid modes for the tab bar's blur.
            Rectangle {
                anchors.fill: parent
                visible: !AppearanceSettings.translucent
                color: window.palette.window
                z: -1
            }

            HomeTabView {
                id: homeTabView
                anchors.fill: parent
                topInset: tabBar.height
                leftInset: window.editorLeftInset
                rightInset: window.editorRightInset
                scrollBarOverlay: editorScrollBarOverlay
                visible: tabManager.isHomeSelected
                workspaceName: window.workspace ? (window.workspace.name || "") : ""
                hasWorkspace: window.workspace !== null
                recentFiles: window.recentFilesList
                openTabCount: tabManager.tabCount
                onOpenRecentRequested: entry => window.requestOpenFile(entry)
                onOpenFolderRequested: window.workspace ? window.launchWindowRequested() : folderDialog.open()
                onOpenFileRequested: openDialog.open()
                onNewTabRequested: window.openEmptyTab()
            }

            // A note or canvas that is downloading from the cloud before it can open.
            ColumnLayout {
                anchors.centerIn: parent
                anchors.verticalCenterOffset: tabBar.height / 2
                spacing: 10
                visible: window.activeTabDownloading

                BusyIndicator {
                    Layout.alignment: Qt.AlignHCenter
                    implicitWidth: 28
                    implicitHeight: 28
                    running: parent.visible
                }

                FileDisplayNameLabel {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: Math.min(implicitWidth, 360)
                    baseName: window.activeTabInfo?.baseName ?? ""
                    visibleExtension: window.activeTabInfo?.visibleExtension ?? ""
                    font.pixelSize: 13
                }

                Label {
                    Layout.alignment: Qt.AlignHCenter
                    text: qsTr("Downloading…")
                    font.pixelSize: 11
                    color: Qt.alpha(window.palette.windowText, 0.6)
                }
            }

            EmptyTabView {
                id: emptyTabView
                anchors.fill: parent
                topInset: tabBar.height
                leftInset: window.editorLeftInset
                rightInset: window.editorRightInset
                scrollBarOverlay: editorScrollBarOverlay
                visible: window.activeTabIsEmpty
                recentFiles: window.recentFilesList
                onOpenRecentRequested: entry => window.requestOpenFile(entry)
                onOpenFileRequested: openDialog.open()
                onStartBlankNoteRequested: window.startBlankNoteInCurrentEmptyTab()
            }
        }

        // In translucent window styles the tab content is not opaque, so the nav
        // blur cannot simply be drawn over it: the sharp content would show
        // through the blur and translucent panels would be composited twice.
        // Render the content through a layer that hides the strip under the
        // nav blur, which then replaces that strip with its blurred copy.
        ShaderEffectSource {
            id: tabContentLayer
            readonly property bool active: AppearanceSettings.translucent
                && navBlur.activeCapture && GraphicsInfo.api !== GraphicsInfo.Software
            x: tabContentContainer.x
            y: tabContentContainer.y
            width: tabContentContainer.width
            height: tabContentContainer.height
            visible: false
            sourceItem: active ? tabContentContainer : null
            // Full device-pixel resolution keeps text crisp through the layer.
            textureSize: Qt.size(
                Math.max(1, Math.round(width * navBlur.devicePixelRatio)),
                Math.max(1, Math.round(height * navBlur.devicePixelRatio)))
            hideSource: true
            live: true
            smooth: true
        }

        ShaderEffect {
            id: tabContentMask
            x: tabContentContainer.x
            y: tabContentContainer.y
            width: tabContentContainer.width
            height: tabContentContainer.height
            z: tabContentContainer.z
            visible: tabContentLayer.active
            property variant source: tabContentLayer
            property real maskHeight: height > 0 ? Math.min(1, (navBlur.y + navBlur.height - y) / height) : 0
            // The nav blur fully replaces the strip whenever it shows and fades by
            // blending toward the sharp capture, so the two never stack translucently.
            property real maskStrength: navBlur.visible ? 1 : 0
            fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/content_mask.frag.qsb"
        }

        Rectangle {
            id: diskWarningBanner
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            visible: window.diskWarningView !== null
            height: visible ? warningLayout.implicitHeight + 16 : 0
            color: window.palette.alternateBase
            z: 9

            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                height: 1
                color: Qt.alpha(window.palette.windowText, 0.18)
            }

            RowLayout {
                id: warningLayout
                anchors.fill: parent
                anchors.leftMargin: 14
                anchors.rightMargin: 14
                anchors.topMargin: 8
                anchors.bottomMargin: 8

                Label {
                    Layout.fillWidth: true
                    text: window.diskWarningView?.diskWarning ?? ""
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    Accessible.role: Accessible.AlertMessage
                }

                Button {
                    visible: window.diskWarningView === window.activeDocumentView
                    text: qsTr("Save As…")
                    enabled: !window.modalBlocked
                    onClicked: window.openSaveDialog(window.activeDocumentView.tabId)
                }
            }
        }

        ProgressiveBlurOverlay {
            id: navBlur
            readonly property var viewer: window.activeTabView?.mediaViewer
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: tabBar.height + 28
            z: 5
            // Scroll offset of whatever is showing under the tab bar. Views without
            // one (canvas, image, video) keep the blur fully on.
            readonly property real scrollOffset: tabManager.isHomeSelected ? homeTabView.topScrollOffset
                : window.activeTabIsEmpty ? emptyTabView.topScrollOffset
                : (window.activeTabView?.topScrollOffset ?? scrollFadeDistance)
            // The blur fades in over the first stretch of scrolling instead of
            // sitting over content that is still at rest.
            readonly property real scrollFadeDistance: 36
            readonly property real scrollTarget: {
                const t = Math.max(0, Math.min(1, scrollOffset / scrollFadeDistance))
                return t * t * (3 - 2 * t)
            }
            // Eases toward the scroll-linked target so jumps (tab switches,
            // scroll-to-top, outline navigation) glide rather than pop.
            property real scrollProgress: scrollTarget
            Behavior on scrollProgress {
                SmoothedAnimation { velocity: -1; duration: 220 }
            }
            opacity: (viewer?.visible ? viewer.topBlurOpacity : 1) * scrollProgress
            visible: opacity > 0.001
            sourceItem: tabContentContainer
            devicePixelRatio: window.screen ? window.screen.devicePixelRatio : 1.0
            tintColor: Qt.alpha(window.activeNoteView !== null && !window.showsPageOutline ? Qt.tint(window.palette.window, Qt.alpha(window.palette.base, AppearanceSettings.panelBackgroundOpacity)) : window.palette.window, AppearanceSettings.translucent ? 0.38 : 1)
            replacesContent: tabContentMask.visible
        }

        Item {
            id: editorScrollBarOverlay
            anchors.fill: parent
            z: 8
        }
    }

    // Full-width toolbar backdrop above docked (non-floating) sidebars when enabled.
    Item {
        id: fullWidthToolbarChrome
        visible: window.fullWidthToolbar && !window.floatingSidebars
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: tabBar.height
        z: 9

        SidebarBackground {
            visible: workspaceArea.anchors.leftMargin > 0
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: workspaceArea.anchors.leftMargin
            baseColor: window.palette.window
            accentColor: window.palette.highlight
        }

        SidebarBackground {
            visible: workspaceArea.anchors.rightMargin > 0
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: workspaceArea.anchors.rightMargin
            baseColor: window.palette.window
            accentColor: window.palette.highlight
        }
    }

    TabBarView {
        id: tabBar
        editorHost: window
        x: window.fullWidthToolbar ? 0 : window.leftSidebarOccupiedWidth
        y: 0
        width: window.fullWidthToolbar
            ? windowBackdropTarget.width
            : Math.max(0, windowBackdropTarget.width - window.leftSidebarOccupiedWidth - window.rightSidebarOccupiedWidth)
        height: window.tallTitleBar ? 52 : 40
        leadingInset: Math.max(0, window.titleBarControlsReserve - x)
        titleBar: window.macTitleBar ? titleBarIntegration : null
        z: 10
        sidebarAction: toggleSidebarAction
        showLeftSidebarToggle: window.leftSidebarAvailable
            && (!window.sidebarTogglesInsideSidebars || !window.sidebarOpen)
        rightSidebarAction: toggleRightSidebarAction
        showRightSidebarToggle: window.rightSidebarAvailable
            && (!window.sidebarTogglesInsideSidebars || !window.rightSidebarOpen)
        spaceName: window.currentSpaceName
        spaceIconKind: window.currentSpaceIconKind
        spaceIconValue: window.currentSpaceIconValue
        spaceSwitcherOpen: spaceSwitcherOverlay.isOpen
        showSpaceSwitcher: !window.spaceSwitcherInSidebarFooter
        onSpaceSwitcherToggleRequested: spaceSwitcherOverlay.toggle()
        backAction: navigateBackAction
        forwardAction: navigateForwardAction
        backHistory: window.backHistory
        forwardHistory: window.forwardHistory
        onHistoryEntryRequested: (forward, index) => window.requestHistoryNavigation(forward, index)
        newTabAction: newTabMenuAction
        tabs: window.tabsList
        isHomeSelected: tabManager.isHomeSelected
        selectedTabId: tabManager.selectedTabId
        activePreviewTabId: window.activeTabPreviewId
        onHomeSelected: window.selectHomeTab()
        onTabSelected: tabId => window.selectTabById(tabId)
        onTabCloseRequested: tabId => window.requestCloseTab(tabId)
        onTabMoveRequested: (fromIndex, toIndex) => tabManager.moveTab(fromIndex, toIndex)
        onNewTabRequested: window.openEmptyTab()
        onCloseOtherTabsRequested: tabId => window.requestCloseOtherTabs(tabId)
        onCloseAllTabsRequested: window.requestCloseAllTabs()
        onOpenTabInNewWindowRequested: tabId => window.requestOpenTabInNewWindow(tabId)
        onRevealTabInFileManagerRequested: tabId => window.revealTabInFileManager(tabId)
        onTabHoverEntered: (tabInfo, tabItem) => window.handleTabHoverEntered(tabInfo, tabItem)
        onTabHoverExited: tabId => window.handleTabHoverExited(tabId)
        onHoverPreviewDismissRequested: (immediate, recordAcceleration) => window.dismissHoverPreview("tab", immediate, recordAcceleration)
    }

    Rectangle {
        id: rightSidebarDivider
        readonly property int dividerWidth: 2
        readonly property int defaultPanelWidth: Math.min(284, Math.max(220, Math.round(parent.width * 0.30)))
        readonly property int minimumPanelWidth: Math.min(210, Math.round(parent.width * 0.28))
        readonly property int maximumPanelWidth: Math.min(440, Math.max(defaultPanelWidth,
            Math.floor(parent.width - workspaceArea.anchors.leftMargin - dividerWidth - 320)))
        property real resetStartWidth: 0
        property real resetProgress: 1
        readonly property real resetWidth: resetProgress < 1
            ? resetStartWidth + (defaultPanelWidth - resetStartWidth) * resetProgress
            : 0

        function boundedWidth(width) {
            return Math.max(minimumPanelWidth, Math.min(maximumPanelWidth, width));
        }

        anchors.right: rightSidebarViewport.left
        anchors.top: parent.top
        // Floating sidebars: keep the line on the straight part of the card's edge so it
        // doesn't overshoot the rounded corners.
        anchors.topMargin: rightSidebarViewport.anchors.topMargin + window.floatingSidebarRadius
        anchors.bottom: parent.bottom
        anchors.bottomMargin: rightSidebarViewport.anchors.bottomMargin + window.floatingSidebarRadius
        width: dividerWidth * rightSidebarViewport.openProgress
        radius: window.floatingSidebars ? 1 : 0
        z: window.floatingSidebars ? 7 : 1
        color: window.floatingSidebars
            ? Qt.alpha(AppearanceSettings.primaryColor,
                rightSidebarResizeHandle.pressed ? 0.85 : (rightSidebarResizeHandle.containsMouse ? 0.55 : 0))
            : Qt.tint(window.palette.mid, Qt.alpha(AppearanceSettings.primaryColor,
                rightSidebarResizeHandle.pressed ? 0.85 : (rightSidebarResizeHandle.containsMouse ? 0.55 : 0)))

        Behavior on color {
            ColorAnimation {
                duration: 140
                easing.type: Easing.OutCubic
            }
        }

        NumberAnimation {
            id: rightSidebarResetAnimation
            target: rightSidebarDivider
            property: "resetProgress"
            from: 0
            to: 1
            duration: 220
            easing.type: Easing.OutCubic
            onStopped: rightSidebarDivider.resetProgress = 1
        }

        MouseArea {
            id: rightSidebarResizeHandle
            property real pressX: 0
            property int pressWidth: 0
            property int dragWidth: 0

            anchors.fill: parent
            anchors.leftMargin: -4
            anchors.rightMargin: -4
            visible: window.rightSidebarReady
            enabled: window.active && !window.modalBlocked && !attachmentsPanel.contextMenuOpen && !globalSearchPanel.contextMenuOpen && !bookmarksPanel.contextMenuOpen && !noteSidebar.dragActive && !tabBar.dragActive
            hoverEnabled: true
            preventStealing: true
            cursorShape: Qt.SplitHCursor

            onPressed: mouse => {
                if (rightSidebarResetAnimation.running)
                    rightSidebarResetAnimation.pause();
                pressX = mapToItem(window.contentItem, mouse.x, mouse.y).x;
                pressWidth = Math.round(rightSidebarContainer.width);
                window.dismissHoverPreview("all", true, false);
            }

            onPositionChanged: mouse => {
                if (!pressed)
                    return;
                const delta = pressX - mapToItem(window.contentItem, mouse.x, mouse.y).x;
                if (dragWidth === 0 && Math.abs(delta) < 3)
                    return;
                dragWidth = rightSidebarDivider.boundedWidth(Math.round(pressWidth + delta));
                rightSidebarResetAnimation.stop();
            }

            onReleased: {
                if (dragWidth > 0 && dragWidth !== pressWidth)
                    window.preferredRightSidebarWidth = dragWidth;
                dragWidth = 0;
                if (rightSidebarResetAnimation.paused)
                    rightSidebarResetAnimation.resume();
            }

            onCanceled: {
                dragWidth = 0;
                if (rightSidebarResetAnimation.paused)
                    rightSidebarResetAnimation.resume();
            }

            onDoubleClicked: {
                const startWidth = rightSidebarContainer.width;
                rightSidebarResetAnimation.stop();
                rightSidebarDivider.resetStartWidth = startWidth;
                rightSidebarDivider.resetProgress = 0;
                window.preferredRightSidebarWidth = 0;
                rightSidebarResetAnimation.start();
            }
        }
    }

    Item {
        id: rightSidebarViewport
        property real openProgress: window.rightSidebarOpen ? 1 : 0

        anchors.right: parent.right
        anchors.rightMargin: window.floatingSidebarInset
        anchors.top: parent.top
        anchors.topMargin: window.fullWidthToolbar
            ? (window.floatingSidebars ? tabBar.height + window.floatingToolbarGap : tabBar.height)
            : window.sidebarTopInset
        anchors.bottom: parent.bottom
        anchors.bottomMargin: window.floatingSidebarInset
        width: rightSidebarContainer.width * openProgress
        visible: width > 0
        z: window.floatingSidebars ? 6 : 0
        clip: !window.floatingSidebars || openProgress < 0.995

        Behavior on openProgress {
            enabled: window.visible
            NumberAnimation {
                duration: 260
                easing.type: Easing.OutCubic
            }
        }

        // Translucent window styles show the desktop through the sidebar, so blur it natively too.
        NativeBlurRegion {
            anchors.fill: parent
            active: window.sidebarBlur && AppearanceSettings.translucent
            cornerRadius: window.floatingSidebarRadius
            blurRadius: GeneralSettings.sidebarBlurRadius
            dark: AppearanceSettings.darkTheme
        }

        MouseArea {
            anchors.fill: parent
            z: 1
            visible: !window.rightSidebarOpen
            acceptedButtons: Qt.AllButtons
            onWheel: wheel => wheel.accepted = true
        }

        // Sits behind the panels: wheel events they leave unhandled (empty areas, lists and
        // scrollers at their bounds) stop here instead of falling through to the canvas below.
        MouseArea {
            anchors.fill: parent
            z: -1
            acceptedButtons: Qt.NoButton
            onWheel: wheel => wheel.accepted = true
        }
    }

    Item {
        id: rightSidebarContainer
        parent: rightSidebarViewport
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: rightSidebarDivider.boundedWidth(rightSidebarResizeHandle.dragWidth || rightSidebarDivider.resetWidth || window.preferredRightSidebarWidth || rightSidebarDivider.defaultPanelWidth)

        HoverHandler {
            id: rightSidebarHover
        }

        // Translucent window styles keep the card area empty so the desktop shows through.
        FloatingCardShadow {
            anchors.fill: parent
            visible: window.floatingSidebars && rightSidebarViewport.openProgress > 0.05
            opacity: rightSidebarViewport.openProgress
            cornerRadius: window.floatingSidebarRadius
            fillColor: AppearanceSettings.darkTheme ? "#121216" : "#ffffff"
            hollow: AppearanceSettings.translucent
            shadowColor: Qt.alpha("#000000", AppearanceSettings.darkTheme ? 0.42 : 0.14)
            shadowBlur: 0.78
            blurMax: 24
            shadowVerticalOffset: 6
        }

        SidebarBlurBackdrop {
            anchors.fill: parent
            active: window.sidebarBlur
            sourceItem: workspaceArea
            sourceX: rightSidebarViewport.x + rightSidebarContainer.x - workspaceArea.x
            sourceY: rightSidebarViewport.y - workspaceArea.y
            blurRadius: GeneralSettings.sidebarBlurRadius
            cornerRadius: window.floatingSidebarRadius
            devicePixelRatio: window.screen ? window.screen.devicePixelRatio : 1.0
        }

        SidebarBackground {
            anchors.fill: parent
            baseColor: window.palette.window
            accentColor: window.palette.highlight
            cornerRadius: window.floatingSidebarRadius
            floatingStyle: window.floatingSidebars
            blurBehind: window.sidebarBlur
            hovered: rightSidebarHover.hovered || rightSidebarResizeHandle.containsMouse || rightSidebarResizeHandle.pressed
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0
            opacity: rightSidebarViewport.openProgress

            SidebarPagerHost {
                id: rightSidebarContentHost
                Layout.fillWidth: true
                Layout.fillHeight: true
                side: "right"
                panelOrder: window.effectiveRightSidebarPanelOrder
                activePanel: window.effectiveActiveRightSidebarPanel
                sidebarOpen: window.rightSidebarOpen
                sidebarReady: window.rightSidebarReady
                viewportOpenProgress: rightSidebarViewport.openProgress
                containerItem: rightSidebarContainer
                toolbarDragActive: rightSidebarToolbar.dragActive
                toolbarContextMenuOpen: rightSidebarToolbar.contextMenuOpen
                onPanelSelected: panelId => window.selectSidebarPanel("right", panelId)
            }

            RightSidebarToolbar {
                id: rightSidebarToolbar
                side: "right"
                visible: window.effectiveRightSidebarPanelOrder.length > 0
                Layout.fillWidth: true
                Layout.preferredHeight: 40
                editorHost: window
                panelOrder: window.effectiveRightSidebarPanelOrder
                activePanel: window.effectiveActiveRightSidebarPanel
                activePosition: rightSidebarContentHost.pagePosition
                missingAttachmentCount: window.activeAttachmentsView?.missingAttachmentCount ?? 0
                tooltipsEnabled: window.active && !window.modalBlocked && window.rightSidebarReady && !rightSidebarContentHost.swipeActive
                onPanelSelected: panelId => window.selectSidebarPanel("right", panelId)
                onPanelReorderRequested: nextOrder => window.reorderSidebarPanels("right", nextOrder)
                onPanelFloatRequested: panelId => window.undockPanelFromSidebar(panelId)
                onPanelMoveOtherSideRequested: panelId => window.dockPanelToSidebar(panelId, "left")
                onPanelCloseRequested: panelId => window.closeSidebarPanel(panelId)
                onCloseSidebarRequested: window.closeSidebar("right")
            }
        }

        // Hide toggle in the top-left corner, aligned with the docked panel titlebar.
        SidebarToggleButton {
            id: rightSidebarInnerToggle
            rightSide: true
            visible: window.sidebarTogglesInsideSidebars && window.rightSidebarAvailable
                && rightSidebarViewport.openProgress > 0.05
            opacity: rightSidebarViewport.openProgress
            x: 4
            y: Math.round((40 - height) / 2)
            z: 2
            action: toggleRightSidebarAction
            tooltipHost: window
            tooltipSource: "tab"
            tooltipAllowed: window.rightSidebarReady && !rightSidebarContentHost.swipeActive
        }
    }

    // Floating layer for undocked Attachments, Document Search, and Outline panels.
    Item {
        id: floatingPanelsLayer
        anchors.fill: parent
        z: 20
        visible: !(window.activeTabView && window.activeTabView.mediaViewer && window.activeTabView.mediaViewer.opened)
    }

    // Left-edge drop zone preview when dragging any panel to dock in the left sidebar.
    Item {
        id: leftDockDropOverlay
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.margins: 8
        anchors.topMargin: window.fullWidthToolbar ? tabBar.height + 8 : 8
        width: Math.min(window.leftSidebarWidth, Math.max(200, parent.width * 0.28))
        z: 25
        visible: opacity > 0.005
        opacity: (window.draggingPanel.length > 0 && window.leftDockDropArmed) ? 1.0 : 0.0
        enabled: false

        Behavior on opacity {
            NumberAnimation {
                duration: 140
                easing.type: Easing.OutCubic
            }
        }

        Rectangle {
            anchors.fill: parent
            radius: 12
            antialiasing: true
            color: Qt.alpha(AppearanceSettings.primaryColor, AppearanceSettings.darkTheme ? 0.16 : 0.12)
            border.width: 2
            border.color: Qt.alpha(AppearanceSettings.primaryColor, AppearanceSettings.darkTheme ? 0.72 : 0.62)

            Rectangle {
                anchors.centerIn: parent
                width: leftDropLabel.implicitWidth + 24
                height: leftDropLabel.implicitHeight + 12
                radius: height / 2
                color: AppearanceSettings.darkTheme
                    ? Qt.alpha("#141418", 0.86)
                    : Qt.alpha("#ffffff", 0.92)
                border.width: 1
                border.color: Qt.alpha(AppearanceSettings.primaryColor, 0.45)

                Text {
                    id: leftDropLabel
                    anchors.centerIn: parent
                    text: qsTr("Dock to Left Sidebar")
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    color: window.palette.windowText
                }
            }
        }
    }

    // Right-edge drop zone preview when dragging a floating panel to dock as a sidebar.
    Item {
        id: rightDockDropOverlay
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.margins: 8
        anchors.topMargin: window.fullWidthToolbar ? tabBar.height + 8 : 8
        width: Math.min(rightSidebarDivider.defaultPanelWidth, Math.max(200, parent.width * 0.28))
        z: 25
        visible: opacity > 0.005
        opacity: (window.draggingPanel.length > 0 && window.rightDockDropArmed) ? 1.0 : 0.0
        enabled: false

        Behavior on opacity {
            NumberAnimation {
                duration: 140
                easing.type: Easing.OutCubic
            }
        }

        Rectangle {
            anchors.fill: parent
            radius: 12
            antialiasing: true
            color: Qt.alpha(AppearanceSettings.primaryColor, AppearanceSettings.darkTheme ? 0.16 : 0.12)
            border.width: 2
            border.color: Qt.alpha(AppearanceSettings.primaryColor, AppearanceSettings.darkTheme ? 0.72 : 0.62)

            Rectangle {
                anchors.centerIn: parent
                width: dropLabel.implicitWidth + 24
                height: dropLabel.implicitHeight + 12
                radius: height / 2
                color: AppearanceSettings.darkTheme
                    ? Qt.alpha("#141418", 0.86)
                    : Qt.alpha("#ffffff", 0.92)
                border.width: 1
                border.color: Qt.alpha(AppearanceSettings.primaryColor, 0.45)

                Text {
                    id: dropLabel
                    anchors.centerIn: parent
                    text: qsTr("Dock to Right Sidebar")
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    color: window.palette.windowText
                }
            }
        }
    }
    }

    // Deselecting the card on the canvas deselects its row in the Attachments panel.
    Connections {
        target: window.activeNoteView === null ? window.activeAttachmentsView : null
        ignoreUnknownSignals: true
        function onSelectedIdsChanged() {
            const view = window.activeAttachmentsView;
            attachmentsPanel.syncSelectionWithCanvas(cardId => view.isCardSelected(cardId));
        }
    }

    AttachmentsPanel {
        id: attachmentsPanel
        editorHost: window
        dragCoordinateSpace: window.contentItem
        dockSide: window.attachmentsDockSide
        titleBarLeadingInset: window.sidebarToggleTitleInset(dockSide, "leading")
        titleBarTrailingInset: window.sidebarToggleTitleInset(dockSide, "trailing")
        parent: dockSide === "left"
            ? leftSidebarContentHost
            : (dockSide === "right" ? rightSidebarContentHost : floatingPanelsLayer)
        visible: dockSide === "left"
            ? (sidebarViewport.visible && window.activeAttachmentsView !== null
               && (window.effectiveActiveLeftSidebarPanel === "attachments"
                   || leftSidebarContentHost.isPanelVisibleInPager("attachments", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition)))
            : (dockSide === "right"
                ? (rightSidebarViewport.visible && window.activeAttachmentsView !== null
                   && (window.effectiveActiveRightSidebarPanel === "attachments"
                       || rightSidebarContentHost.isPanelVisibleInPager("attachments", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition)))
                : window.attachmentsFloatingVisible)
        x: dockSide === "left"
            ? leftSidebarContentHost.panelSlideX("attachments", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition, leftSidebarContentHost.width)
            : (dockSide === "right"
                ? rightSidebarContentHost.panelSlideX("attachments", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition, rightSidebarContentHost.width)
                : window.attachmentsFloatX)
        y: dockSide !== "none" ? 0 : window.attachmentsFloatY
        width: dockSide === "left"
            ? leftSidebarContentHost.width
            : (dockSide === "right"
                ? rightSidebarContentHost.width
                : Math.min(window.attachmentsFloatWidth, Math.max(240, window.width - 32)))
        height: dockSide === "left"
            ? leftSidebarContentHost.height
            : (dockSide === "right"
                ? rightSidebarContentHost.height
                : Math.min(window.attachmentsFloatHeight, Math.max(220, window.height - 16)))
        z: dockSide !== "none" ? 0 : window.floatingPanelZ("attachments")
        preferredFloatingWidth: window.attachmentsFloatWidth
        contentOpacity: dockSide === "left"
            ? sidebarViewport.openProgress
            : (dockSide === "right" ? rightSidebarViewport.openProgress : 1.0)
        devicePixelRatio: window.screen ? window.screen.devicePixelRatio : 1.0
        noteKey: window.activeAttachmentsView
            ? (window.activeAttachmentsView.tabId + "|" + (window.activeAttachmentsView.noteUrl ?? window.activeAttachmentsView.fileUrl))
            : ""
        canvasDocument: window.activeAttachmentsView !== null && window.activeNoteView === null
        attachments: window.activeAttachmentsView?.documentAttachments ?? []
        videoThumbnailStore: window.activeNoteView ? window.activeNoteView.attachmentVideoStore : null
        videoThumbnailGeneration: window.activeNoteView ? window.activeNoteView.noteGeneration : 0
        fileSnapshots: fileSnapshots
        missingCount: window.activeAttachmentsView?.missingAttachmentCount ?? 0
        allowRemoteMedia: window.activeNoteView ? window.activeNoteView.allowRemoteMedia : true
        activePreviewKey: window.activeAttachmentsPreviewKey
        onJumpRequested: occurrence => {
            const view = window.activeAttachmentsView;
            view?.jumpToAttachmentOccurrence(occurrence);
            // A jump that could not select the card (e.g. an unsaved Markdown edit) drops the row selection too.
            if (view && window.activeNoteView === null)
                attachmentsPanel.syncSelectionWithCanvas(cardId => view.isCardSelected(cardId));
        }
        onPreviewRequested: (attachment, sequence) => window.activeAttachmentsView?.previewAttachment(attachment, sequence)
        onOpenFileRequested: attachment => window.openAttachmentItem(attachment)
        onLocateMissingCardRequested: cardId => {
            const view = window.activeAttachmentsView;
            if (view && view.isCanvasTab)
                view.promptRelinkCard(cardId);
        }
        onCopyTextRequested: text => workspaceNote.copyTextToClipboard(text)
        onRevealRequested: url => window.revealUrlInFileManager(url)
        onItemHoverEntered: (attachment, rowItem) => window.handleAttachmentsItemHoverEntered(attachment, rowItem)
        onItemHoverExited: (key, rowItem) => window.handleAttachmentsItemHoverExited(key, rowItem)
        onHoverPreviewDismissRequested: (immediate, recordAcceleration) => window.dismissHoverPreview("attachments", immediate, recordAcceleration)
        onCloseRequested: window.setAttachmentsPanelShown(false)
        onRaised: window.raiseFloatingPanel("attachments")
        onDragStarted: (fromDockSide, targetX, targetY) => window.handlePanelDragStarted("attachments", fromDockSide, targetX, targetY)
        onDragMoved: (targetX, targetY, sceneX, sceneY) => window.handlePanelDragMoved("attachments", targetX, targetY, sceneX, sceneY)
        onDragFinished: canceled => window.handlePanelDragFinished("attachments", canceled)
        onDockLeftRequested: window.dockPanelToSidebar("attachments", "left")
        onDockRightRequested: window.dockPanelToSidebar("attachments", "right")
        onUndockRequested: window.undockPanelFromSidebar("attachments")
        onFloatingResized: (nextW, nextH) => {
            window.attachmentsFloatWidth = Math.max(250, Math.min(480, Math.round(nextW)));
            window.attachmentsFloatHeight = Math.max(220, Math.min(window.height - 16, Math.round(nextH)));
            const pt = window.clampFloatingPosition("attachments", window.attachmentsFloatX, window.attachmentsFloatY);
            window.attachmentsFloatX = pt.x;
            window.attachmentsFloatY = pt.y;
            window.notifyPanelsSessionChanged(false);
        }
    }

    DocumentSearchBar {
        id: documentSearchPanel
        dragCoordinateSpace: window.contentItem
        dockSide: window.searchDockSide
        titleBarLeadingInset: window.sidebarToggleTitleInset(dockSide, "leading")
        titleBarTrailingInset: window.sidebarToggleTitleInset(dockSide, "trailing")
        parent: dockSide === "left"
            ? leftSidebarContentHost
            : (dockSide === "right" ? rightSidebarContentHost : floatingPanelsLayer)
        visible: dockSide === "left"
            ? (sidebarViewport.visible && window.activeNoteView !== null
               && (window.effectiveActiveLeftSidebarPanel === "search"
                   || leftSidebarContentHost.isPanelVisibleInPager("search", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition)))
            : (dockSide === "right"
                ? (rightSidebarViewport.visible && window.activeNoteView !== null
                   && (window.effectiveActiveRightSidebarPanel === "search"
                       || rightSidebarContentHost.isPanelVisibleInPager("search", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition)))
                : window.searchFloatingVisible)
        opened: window.searchPanelActive
        x: dockSide === "left"
            ? leftSidebarContentHost.panelSlideX("search", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition, leftSidebarContentHost.width)
            : (dockSide === "right"
                ? rightSidebarContentHost.panelSlideX("search", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition, rightSidebarContentHost.width)
                : window.searchFloatX)
        y: dockSide !== "none" ? 0 : window.searchFloatY
        width: dockSide === "left"
            ? leftSidebarContentHost.width
            : (dockSide === "right"
                ? rightSidebarContentHost.width
                : Math.min(floatingWidth, Math.max(280, window.width - 32)))
        height: dockSide === "left"
            ? leftSidebarContentHost.height
            : (dockSide === "right" ? rightSidebarContentHost.height : floatingHeight)
        z: dockSide !== "none" ? 0 : window.floatingPanelZ("search")
        readOnly: window.activeNoteView ? window.activeNoteView.editorReadOnly : true
        darkMode: window.activeNoteView ? window.activeNoteView.editorDarkMode : AppearanceSettings.darkTheme
        surfaceColor: window.activeNoteView ? window.activeNoteView.editorSurfaceColor : window.palette.base
        inkColor: window.activeNoteView ? window.activeNoteView.editorInkColor : window.palette.text
        accentColor: window.activeNoteView ? window.activeNoteView.editorAccentColor : window.palette.highlight
        tooltipHost: window
        tooltipKeyPrefix: "button:search:" + (window.activeNoteView ? window.activeNoteView.tabId : 0) + ":"
        tooltipsEnabled: window.active && !window.modalBlocked && !(window.activeNoteView && window.activeNoteView.mediaViewer.opened)
        query: window.activeNoteView ? window.activeNoteView.searchQuery : ""
        replacement: window.activeNoteView ? window.activeNoteView.searchReplacement : ""
        caseSensitive: window.activeNoteView ? window.activeNoteView.searchCaseSensitive : false
        wholeWord: window.activeNoteView ? window.activeNoteView.searchWholeWord : false
        useRegex: window.activeNoteView ? window.activeNoteView.searchUseRegex : false
        replaceExpanded: window.activeNoteView ? window.activeNoteView.searchReplaceExpanded : false
        matchCount: window.activeNoteView ? window.activeNoteView.searchMatchCount : 0
        activeIndex: window.activeNoteView ? window.activeNoteView.searchActiveIndex : -1
        regexError: window.activeNoteView ? window.activeNoteView.searchRegexError : ""
        onSearchParametersEdited: (q, cs, ww, rx) => {
            if (window.activeNoteView)
                window.activeNoteView.setSearchParameters(q, cs, ww, rx);
        }
        onReplacementEdited: rep => {
            if (window.activeNoteView)
                window.activeNoteView.searchReplacement = rep;
        }
        onReplaceExpandedToggled: exp => {
            if (window.activeNoteView)
                window.activeNoteView.searchReplaceExpanded = exp;
        }
        onFindNextRequested: if (window.activeNoteView) window.activeNoteView.findNext()
        onFindPreviousRequested: if (window.activeNoteView) window.activeNoteView.findPrevious()
        onReplaceRequested: if (window.activeNoteView) window.activeNoteView.replaceActiveSearchMatch()
        onReplaceAllRequested: if (window.activeNoteView) window.activeNoteView.replaceAllSearchMatches()
        onCloseRequested: window.closeDocumentSearch(true)
        onEditorFocusRequested: if (window.activeNoteView) window.activeNoteView.focusEditor()
        onUndoRequested: if (window.activeNoteView) window.activeNoteView.performUndo()
        onRedoRequested: if (window.activeNoteView) window.activeNoteView.performRedo()
        onRaised: window.raiseFloatingPanel("search")
        onDragStarted: (fromDockSide, targetX, targetY) => window.handlePanelDragStarted("search", fromDockSide, targetX, targetY)
        onDragMoved: (targetX, targetY, sceneX, sceneY) => window.handlePanelDragMoved("search", targetX, targetY, sceneX, sceneY)
        onDragFinished: canceled => window.handlePanelDragFinished("search", canceled)
        onDockLeftRequested: window.dockPanelToSidebar("search", "left")
        onDockRightRequested: window.dockPanelToSidebar("search", "right")
        onUndockRequested: window.undockPanelFromSidebar("search")
    }

    OutlinePanel {
        id: outlinePanel
        editorHost: window
        dragCoordinateSpace: window.contentItem
        dockSide: window.outlineDockSide
        titleBarLeadingInset: window.sidebarToggleTitleInset(dockSide, "leading")
        titleBarTrailingInset: window.sidebarToggleTitleInset(dockSide, "trailing")
        parent: dockSide === "left"
            ? leftSidebarContentHost
            : (dockSide === "right" ? rightSidebarContentHost : floatingPanelsLayer)
        visible: dockSide === "left"
            ? (sidebarViewport.visible && window.activeNoteView !== null
               && (window.effectiveActiveLeftSidebarPanel === "outline"
                   || leftSidebarContentHost.isPanelVisibleInPager("outline", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition)))
            : (dockSide === "right"
                ? (rightSidebarViewport.visible && window.activeNoteView !== null
                   && (window.effectiveActiveRightSidebarPanel === "outline"
                       || rightSidebarContentHost.isPanelVisibleInPager("outline", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition)))
                : window.outlineFloatingVisible)
        x: dockSide === "left"
            ? leftSidebarContentHost.panelSlideX("outline", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition, leftSidebarContentHost.width)
            : (dockSide === "right"
                ? rightSidebarContentHost.panelSlideX("outline", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition, rightSidebarContentHost.width)
                : window.outlineFloatX)
        y: dockSide !== "none" ? 0 : window.outlineFloatY
        width: dockSide === "left"
            ? leftSidebarContentHost.width
            : (dockSide === "right"
                ? rightSidebarContentHost.width
                : Math.min(window.outlineFloatWidth, Math.max(220, window.width - 32)))
        height: dockSide === "left"
            ? leftSidebarContentHost.height
            : (dockSide === "right"
                ? rightSidebarContentHost.height
                : Math.min(window.outlineFloatHeight, Math.max(200, window.height - 16)))
        z: dockSide !== "none" ? 0 : window.floatingPanelZ("outline")
        preferredFloatingWidth: window.outlineFloatWidth
        contentOpacity: dockSide === "left"
            ? sidebarViewport.openProgress
            : (dockSide === "right" ? rightSidebarViewport.openProgress : 1.0)
        noteKey: window.activeNoteView ? (window.activeNoteView.tabId + "|" + window.activeNoteView.noteUrl) : ""
        headings: window.activeNoteView ? window.activeNoteView.documentOutline : []
        activeHeadingKey: window.activeNoteView ? window.activeNoteView.activeOutlineKey : ""
        sourceMode: window.activeNoteView ? window.activeNoteView.sourceMode : false
        onJumpRequested: heading => {
            if (window.activeNoteView)
                window.activeNoteView.jumpToOutlineHeading(heading);
        }
        onToggleSectionCollapseRequested: headingIndex => {
            if (window.activeNoteView)
                window.activeNoteView.toggleOutlineHeadingCollapse(headingIndex);
        }
        onCopyTextRequested: text => workspaceNote.copyTextToClipboard(text)
        onCloseRequested: window.setOutlinePanelShown(false)
        onRaised: window.raiseFloatingPanel("outline")
        onDragStarted: (fromDockSide, targetX, targetY) => window.handlePanelDragStarted("outline", fromDockSide, targetX, targetY)
        onDragMoved: (targetX, targetY, sceneX, sceneY) => window.handlePanelDragMoved("outline", targetX, targetY, sceneX, sceneY)
        onDragFinished: canceled => window.handlePanelDragFinished("outline", canceled)
        onDockLeftRequested: window.dockPanelToSidebar("outline", "left")
        onDockRightRequested: window.dockPanelToSidebar("outline", "right")
        onUndockRequested: window.undockPanelFromSidebar("outline")
        onFloatingResized: (nextW, nextH) => {
            window.outlineFloatWidth = Math.max(220, Math.min(440, Math.round(nextW)));
            window.outlineFloatHeight = Math.max(200, Math.min(window.height - 16, Math.round(nextH)));
            const pt = window.clampFloatingPosition("outline", window.outlineFloatX, window.outlineFloatY);
            window.outlineFloatX = pt.x;
            window.outlineFloatY = pt.y;
            window.notifyPanelsSessionChanged(false);
        }
    }

    GlobalSearchPanel {
        id: globalSearchPanel
        editorHost: window
        dragCoordinateSpace: window.contentItem
        dockSide: window.globalSearchDockSide
        titleBarLeadingInset: window.sidebarToggleTitleInset(dockSide, "leading")
        titleBarTrailingInset: window.sidebarToggleTitleInset(dockSide, "trailing")
        parent: dockSide === "left"
            ? leftSidebarContentHost
            : (dockSide === "right" ? rightSidebarContentHost : floatingPanelsLayer)
        visible: dockSide === "left"
            ? (sidebarViewport.visible
               && (window.effectiveActiveLeftSidebarPanel === "globalSearch"
                   || leftSidebarContentHost.isPanelVisibleInPager("globalSearch", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition)))
            : (dockSide === "right"
                ? (rightSidebarViewport.visible
                   && (window.effectiveActiveRightSidebarPanel === "globalSearch"
                       || rightSidebarContentHost.isPanelVisibleInPager("globalSearch", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition)))
                : window.globalSearchFloatingVisible)
        x: dockSide === "left"
            ? leftSidebarContentHost.panelSlideX("globalSearch", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition, leftSidebarContentHost.width)
            : (dockSide === "right"
                ? rightSidebarContentHost.panelSlideX("globalSearch", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition, rightSidebarContentHost.width)
                : window.globalSearchFloatX)
        y: dockSide !== "none" ? 0 : window.globalSearchFloatY
        width: dockSide === "left"
            ? leftSidebarContentHost.width
            : (dockSide === "right"
                ? rightSidebarContentHost.width
                : Math.min(window.globalSearchFloatWidth, Math.max(260, window.width - 32)))
        height: dockSide === "left"
            ? leftSidebarContentHost.height
            : (dockSide === "right"
                ? rightSidebarContentHost.height
                : Math.min(window.globalSearchFloatHeight, Math.max(240, window.height - 16)))
        z: dockSide !== "none" ? 0 : window.floatingPanelZ("globalSearch")
        preferredFloatingWidth: window.globalSearchFloatWidth
        contentOpacity: dockSide === "left"
            ? sidebarViewport.openProgress
            : (dockSide === "right" ? rightSidebarViewport.openProgress : 1.0)
        workspaceFolder: window.workspaceFolder
        workspaceName: window.workspace ? (window.workspace.name || "") : ""
        hasWorkspace: window.workspace !== null
        activeFileUrl: window.activeFileUrl
        tooltipsEnabled: window.active && !window.modalBlocked && !(window.activeTabView && window.activeTabView.mediaViewer && window.activeTabView.mediaViewer.opened)
        onMatchActivated: entry => window.openGlobalSearchMatch(entry)
        onFileOpenRequested: entry => window.openGlobalSearchFile(entry)
        onOpenInNewWindowRequested: entry => window.openFileInNewWindowRequested(window.windowId, entry)
        onRevealInFileManagerRequested: url => window.revealUrlInFileManager(url)
        onCopyTextRequested: text => workspaceNote.copyTextToClipboard(text)
        onCopyPathRequested: url => window.copyPathToClipboard(url)
        onCloseRequested: window.setGlobalSearchPanelShown(false)
        onRaised: window.raiseFloatingPanel("globalSearch")
        onDragStarted: (fromDockSide, targetX, targetY) => window.handlePanelDragStarted("globalSearch", fromDockSide, targetX, targetY)
        onDragMoved: (targetX, targetY, sceneX, sceneY) => window.handlePanelDragMoved("globalSearch", targetX, targetY, sceneX, sceneY)
        onDragFinished: canceled => window.handlePanelDragFinished("globalSearch", canceled)
        onDockLeftRequested: window.dockPanelToSidebar("globalSearch", "left")
        onDockRightRequested: window.dockPanelToSidebar("globalSearch", "right")
        onUndockRequested: window.undockPanelFromSidebar("globalSearch")
        onFloatingResized: (nextW, nextH) => {
            window.globalSearchFloatWidth = Math.max(260, Math.min(520, Math.round(nextW)));
            window.globalSearchFloatHeight = Math.max(240, Math.min(window.height - 16, Math.round(nextH)));
            const pt = window.clampFloatingPosition("globalSearch", window.globalSearchFloatX, window.globalSearchFloatY);
            window.globalSearchFloatX = pt.x;
            window.globalSearchFloatY = pt.y;
            window.notifyPanelsSessionChanged(false);
        }
    }

    BookmarkStore {
        id: bookmarkStore
        Component.onCompleted: setWorkspace(window.workspaceFolder.toString())
    }

    // Keep the store pointed at this window's workspace folder.
    Connections {
        target: window
        function onWorkspaceFolderChanged() {
            bookmarkStore.setWorkspace(window.workspaceFolder.toString());
        }
    }

    BookmarksPanel {
        id: bookmarksPanel
        editorHost: window
        dragCoordinateSpace: window.contentItem
        dockSide: window.bookmarksDockSide
        titleBarLeadingInset: window.sidebarToggleTitleInset(dockSide, "leading")
        titleBarTrailingInset: window.sidebarToggleTitleInset(dockSide, "trailing")
        parent: dockSide === "left"
            ? leftSidebarContentHost
            : (dockSide === "right" ? rightSidebarContentHost : floatingPanelsLayer)
        visible: dockSide === "left"
            ? (sidebarViewport.visible && window.workspace !== null
               && (window.effectiveActiveLeftSidebarPanel === "bookmarks"
                   || leftSidebarContentHost.isPanelVisibleInPager("bookmarks", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition)))
            : (dockSide === "right"
                ? (rightSidebarViewport.visible && window.workspace !== null
                   && (window.effectiveActiveRightSidebarPanel === "bookmarks"
                       || rightSidebarContentHost.isPanelVisibleInPager("bookmarks", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition)))
                : window.bookmarksFloatingVisible)
        x: dockSide === "left"
            ? leftSidebarContentHost.panelSlideX("bookmarks", window.effectiveLeftSidebarPanelOrder, leftSidebarContentHost.pagePosition, leftSidebarContentHost.width)
            : (dockSide === "right"
                ? rightSidebarContentHost.panelSlideX("bookmarks", window.effectiveRightSidebarPanelOrder, rightSidebarContentHost.pagePosition, rightSidebarContentHost.width)
                : window.bookmarksFloatX)
        y: dockSide !== "none" ? 0 : window.bookmarksFloatY
        width: dockSide === "left"
            ? leftSidebarContentHost.width
            : (dockSide === "right"
                ? rightSidebarContentHost.width
                : Math.min(window.bookmarksFloatWidth, Math.max(220, window.width - 32)))
        height: dockSide === "left"
            ? leftSidebarContentHost.height
            : (dockSide === "right"
                ? rightSidebarContentHost.height
                : Math.min(window.bookmarksFloatHeight, Math.max(200, window.height - 16)))
        z: dockSide !== "none" ? 0 : window.floatingPanelZ("bookmarks")
        preferredFloatingWidth: window.bookmarksFloatWidth
        contentOpacity: dockSide === "left"
            ? sidebarViewport.openProgress
            : (dockSide === "right" ? rightSidebarViewport.openProgress : 1.0)
        hasWorkspace: window.workspace !== null
        bookmarks: {
            bookmarkStore.revision;
            return bookmarkStore.bookmarks();
        }
        activeFileUrl: window.activeFileUrl
        onOpenRequested: entry => window.openBookmark(entry)
        onOpenInNewWindowRequested: entry => window.openFileInNewWindowRequested(window.windowId, entry)
        onRemoveRequested: entry => window.removeBookmark(entry)
        onRevealRequested: url => window.revealUrlInFileManager(url)
        onCopyPathRequested: url => window.copyPathToClipboard(url)
        onCloseRequested: window.setBookmarksPanelShown(false)
        onRaised: window.raiseFloatingPanel("bookmarks")
        onDragStarted: (fromDockSide, targetX, targetY) => window.handlePanelDragStarted("bookmarks", fromDockSide, targetX, targetY)
        onDragMoved: (targetX, targetY, sceneX, sceneY) => window.handlePanelDragMoved("bookmarks", targetX, targetY, sceneX, sceneY)
        onDragFinished: canceled => window.handlePanelDragFinished("bookmarks", canceled)
        onDockLeftRequested: window.dockPanelToSidebar("bookmarks", "left")
        onDockRightRequested: window.dockPanelToSidebar("bookmarks", "right")
        onUndockRequested: window.undockPanelFromSidebar("bookmarks")
        onFloatingResized: (nextW, nextH) => {
            window.bookmarksFloatWidth = Math.max(220, Math.min(480, Math.round(nextW)));
            window.bookmarksFloatHeight = Math.max(200, Math.min(window.height - 16, Math.round(nextH)));
            const pt = window.clampFloatingPosition("bookmarks", window.bookmarksFloatX, window.bookmarksFloatY);
            window.bookmarksFloatX = pt.x;
            window.bookmarksFloatY = pt.y;
            window.notifyPanelsSessionChanged(false);
        }
    }

    Image {
        id: remotePreviewProbe
        visible: false
        width: 0
        height: 0
        asynchronous: true
        autoTransform: true
        cache: true
        onStatusChanged: window.handleRemotePreviewProbeStatusChanged()
    }

    PreviewOverlay {
        id: hoverPreviewOverlay
        z: 1000
        imageStore: previewThumbnailStore
    }

    FileSnapshots {
        id: fileSnapshots
        workspaceFolder: window.workspaceFolder
        workspaceDirectory: window.workspaceDirectory
        textBaseFontSize: window.font.pointSize
        editorLayoutMode: window.editorLayoutMode
        onSnapshotReady: (url, kind, snapshot) => {
            const target = window.activePreview;
            if (target?.kind === kind && target.url === url)
                window.presentFileSnapshot(target, snapshot);
        }
    }

    FolderTooltipOverlay {
        id: folderTooltipOverlay
        z: 1000
    }

    SpaceSwitcherOverlay {
        id: spaceSwitcherOverlay
        anchors.fill: parent
        z: 1150
        anchorItem: window.spaceSwitcherInSidebarFooter ? sidebarSpaceSwitcherButton : tabBar.spaceSwitcherAnchor
        openUpward: window.spaceSwitcherInSidebarFooter
        backdropSource: windowBackdropTarget
        devicePixelRatio: window.screen ? window.screen.devicePixelRatio : 1.0
        spaceRegistry: window.spaceRegistry
        spaces: window.spaceList
        currentSpaceUrl: window.workspaceFolder.toString()
        currentSpaceName: window.currentSpaceName
        currentIconKind: window.currentSpaceIconKind
        currentIconValue: window.currentSpaceIconValue
        onSpaceChosen: url => window.requestSwitchSpace(url, false)
        onOpenFolderRequested: folderDialog.open()
        onShowAllSpacesRequested: window.launchWindowRequested()
        onDismissed: window.restoreFocusAfterOpenQuickly()
    }

    OpenQuicklyOverlay {
        id: openQuicklyOverlay
        anchors.fill: parent
        z: 1200
        editorHost: window
        backdropSource: windowBackdropTarget
        fileSnapshots: fileSnapshots
        thumbnailStore: previewThumbnailStore
        devicePixelRatio: window.screen ? window.screen.devicePixelRatio : 1.0
        workspaceName: window.workspace ? (window.workspace.name || "") : ""
        workspaceFolder: window.workspaceFolder
        openTabs: window.tabsList
        recentFiles: window.recentFilesList
        activeTabId: tabManager.isHomeSelected ? 0 : tabManager.selectedTabId
        activeFileUrl: window.activeFileUrl
        onOpenFileRequested: entry => window.requestOpenFile(entry)
        onSelectTabRequested: tabId => window.selectTabById(tabId)
        onOpenInNewWindowRequested: entry => window.openFileInNewWindowRequested(window.windowId, entry)
        onRevealInFileManagerRequested: url => window.revealUrlInFileManager(url)
        onRevealInSidebarRequested: url => window.revealFileInSidebar(url)
        onCopyFileRequested: entry => window.copyFileToClipboard(entry)
        onCopyPathRequested: url => window.copyPathToClipboard(url)
        onRenameItemRequested: entry => window.openRenameDialog(entry)
        onDuplicateItemRequested: entry => window.duplicateSidebarItem(entry)
        onTrashItemRequested: entry => window.openTrashConfirmDialog(entry)
        onDismissed: window.restoreFocusAfterOpenQuickly()
    }

    ToastOverlay {
        id: toastOverlay
        z: 1300
        anchors.leftMargin: window.leftSidebarOccupiedWidth
        anchors.rightMargin: window.rightSidebarOccupiedWidth
        bottomOffset: diskWarningBanner.height
            + (displayedHasAction
                ? 16
                : Math.max(22, (window.activeTabView?.bottomControlsHeight ?? 0) + 12))
        held: !displayedHasAction && (window.activeNoteView?.formattingMenuOpen ?? false)
        shortcutsEnabled: window.active && !window.modalBlocked
        backdropSource: windowBackdropTarget
        devicePixelRatio: window.screen ? window.screen.devicePixelRatio : 1.0
    }
}

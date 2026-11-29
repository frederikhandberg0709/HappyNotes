import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Pane {
    id: sidebar

    property var localNote: null
    property string folderName: ""
    property string folderUrl: ""
    property var rootEntries: []
    property string activeFile: ""

    property var expandedFolders: ({})
    property var folderChildren: ({})
    property var visibleItems: []
    property var contextMenuItem: null
    property string activePreviewUrl: ""
    readonly property int folderAnimDuration: 200
    // CoreAnimation CAMediaTimingFunction(.easeInEaseOut): cubic-bezier(0.42, 0, 0.58, 1)
    readonly property var folderAnimBezier: [0.42, 0.0, 0.58, 1.0, 1.0, 1.0]
    readonly property bool contextMenuOpen:
        fileContextMenu.visible || folderContextMenu.visible || rootContextMenu.visible

    ListModel {
        id: visibleItemsModel
    }

    Timer {
        id: collapseBoundsTimer
        interval: sidebar.folderAnimDuration + 20
        repeat: false
        onTriggered: {
            const minY = fileList.originY
            const maxY = minY + Math.max(0, fileList.contentHeight - fileList.height)
            const clampedY = Math.max(minY, Math.min(fileList.contentY, maxY))
            if (Math.abs(fileList.contentY - clampedY) > 0.5) {
                scrollBoundsAnim.stop()
                scrollBoundsAnim.from = fileList.contentY
                scrollBoundsAnim.to = clampedY
                scrollBoundsAnim.start()
            }
        }
    }

    NumberAnimation {
        id: scrollBoundsAnim
        target: fileList
        property: "contentY"
        duration: 150
        easing.type: Easing.OutCubic
    }

    readonly property string revealMenuLabel: Qt.platform.os === "osx"
        ? qsTr("Reveal in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show in File Explorer") : qsTr("Show in File Manager"))
    readonly property string revealFolderMenuLabel: Qt.platform.os === "osx"
        ? qsTr("Reveal Folder in Finder")
        : (Qt.platform.os === "windows" ? qsTr("Show Folder in File Explorer") : qsTr("Show Folder in File Manager"))

    signal fileRequested(var entry)
    signal folderError(string heading, string message)
    signal watchedFoldersChanged(var urls)
    signal openFileInNewWindowRequested(var entry)
    signal renameItemRequested(var entry)
    signal copyFileRequested(var entry)
    signal duplicateItemRequested(var entry)
    signal revealItemRequested(string url)
    signal trashItemRequested(var entry)
    signal createMarkdownFileRequested(string folderUrl)
    signal createFolderRequested(string parentUrl)
    signal copyTextRequested(string text)
    signal copyPathRequested(string url)
    signal rowHoverEntered(var entry, var rowItem)
    signal rowHoverExited(string url)
    signal hoverPreviewDismissRequested(bool immediate, bool recordAcceleration)

    function rowVisibleInList(rowItem) {
        if (!rowItem || !fileList.visible || fileList.height <= 0)
            return false
        const topLeft = rowItem.mapToItem(fileList, 0, 0)
        return topLeft.y + rowItem.height > 0 && topLeft.y < fileList.height
    }

    function openItemContextMenu(anchorItem, entry, position) {
        if (!entry)
            return
        hoverPreviewDismissRequested(true, false)
        contextMenuItem = entry
        const menu = entry.isDir ? folderContextMenu : fileContextMenu
        if (position)
            menu.popup(anchorItem, position.x, position.y)
        else
            menu.popup(anchorItem, 0, anchorItem.height)
    }

    function openRootContextMenu(anchorItem, position) {
        if (!folderUrl)
            return
        hoverPreviewDismissRequested(true, false)
        contextMenuItem = null
        if (position)
            rootContextMenu.popup(anchorItem, position.x, position.y)
        else
            rootContextMenu.popup(anchorItem, 0, anchorItem.height)
    }

    function selectUrl(url) {
        if (!url || !visibleItems.length)
            return
        const idx = visibleItems.findIndex(item => item.url === url)
        if (idx >= 0)
            fileList.currentIndex = idx
    }

    function relocateExpandedFolder(oldUrl, newUrl) {
        if (!oldUrl || !newUrl || oldUrl === newUrl)
            return
        const prefix = oldUrl.endsWith("/") ? oldUrl : oldUrl + "/"
        const nextExpanded = ({})
        const keys = Object.keys(expandedFolders)
        let changed = false
        for (let i = 0; i < keys.length; ++i) {
            const key = keys[i]
            if (!expandedFolders[key])
                continue
            if (key === oldUrl) {
                nextExpanded[newUrl] = true
                changed = true
            } else if (key.startsWith(prefix)) {
                const suffix = key.slice(oldUrl.length)
                nextExpanded[newUrl + suffix] = true
                changed = true
            } else {
                nextExpanded[key] = true
            }
        }
        if (changed)
            expandedFolders = nextExpanded
    }

    Menu {
        id: fileContextMenu
        popupType: Popup.Native

        MenuItem {
            text: qsTr("Open in New Window")
            onTriggered: if (sidebar.contextMenuItem) sidebar.openFileInNewWindowRequested(sidebar.contextMenuItem)
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Rename")
            onTriggered: if (sidebar.contextMenuItem) sidebar.renameItemRequested(sidebar.contextMenuItem)
        }
        MenuItem {
            text: qsTr("Copy")
            onTriggered: if (sidebar.contextMenuItem) sidebar.copyFileRequested(sidebar.contextMenuItem)
        }
        MenuItem {
            text: qsTr("Duplicate")
            onTriggered: if (sidebar.contextMenuItem) sidebar.duplicateItemRequested(sidebar.contextMenuItem)
        }
        MenuItem {
            text: sidebar.revealMenuLabel
            onTriggered: if (sidebar.contextMenuItem) sidebar.revealItemRequested(sidebar.contextMenuItem.url)
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Move to Trash")
            onTriggered: if (sidebar.contextMenuItem) sidebar.trashItemRequested(sidebar.contextMenuItem)
        }
    }

    Menu {
        id: folderContextMenu
        popupType: Popup.Native

        Menu {
            title: qsTr("New")

            MenuItem {
                text: qsTr("Markdown file")
                onTriggered: if (sidebar.contextMenuItem) sidebar.createMarkdownFileRequested(sidebar.contextMenuItem.url)
            }
            MenuItem {
                text: qsTr("Folder")
                onTriggered: if (sidebar.contextMenuItem) sidebar.createFolderRequested(sidebar.contextMenuItem.url)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Duplicate")
            onTriggered: if (sidebar.contextMenuItem) sidebar.duplicateItemRequested(sidebar.contextMenuItem)
        }
        MenuItem {
            text: qsTr("Rename")
            onTriggered: if (sidebar.contextMenuItem) sidebar.renameItemRequested(sidebar.contextMenuItem)
        }
        MenuItem {
            text: sidebar.revealMenuLabel
            onTriggered: if (sidebar.contextMenuItem) sidebar.revealItemRequested(sidebar.contextMenuItem.url)
        }

        MenuSeparator {}

        Menu {
            title: qsTr("Copy")

            MenuItem {
                text: qsTr("Copy Name")
                onTriggered: if (sidebar.contextMenuItem) sidebar.copyTextRequested(sidebar.contextMenuItem.name)
            }
            MenuItem {
                text: qsTr("Copy Path")
                onTriggered: if (sidebar.contextMenuItem) sidebar.copyPathRequested(sidebar.contextMenuItem.url)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: qsTr("Move to Trash")
            onTriggered: if (sidebar.contextMenuItem) sidebar.trashItemRequested(sidebar.contextMenuItem)
        }
    }

    Menu {
        id: rootContextMenu
        popupType: Popup.Native

        Menu {
            title: qsTr("New")

            MenuItem {
                text: qsTr("Markdown file")
                onTriggered: if (sidebar.folderUrl) sidebar.createMarkdownFileRequested(sidebar.folderUrl)
            }
            MenuItem {
                text: qsTr("Folder")
                onTriggered: if (sidebar.folderUrl) sidebar.createFolderRequested(sidebar.folderUrl)
            }
        }

        MenuSeparator {}

        MenuItem {
            text: sidebar.revealFolderMenuLabel
            onTriggered: if (sidebar.folderUrl) sidebar.revealItemRequested(sidebar.folderUrl)
        }
    }

    function watchedFolderUrls() {
        if (!folderUrl)
            return []
        const urls = [folderUrl]
        for (let i = 0; i < visibleItems.length; ++i) {
            const item = visibleItems[i]
            if (item.isDir && item.expanded)
                urls.push(item.url)
        }
        return urls
    }

    function syncWatchedFolders() {
        watchedFoldersChanged(watchedFolderUrls())
    }

    function entryEqual(a, b) {
        return a.url === b.url
            && a.name === b.name
            && a.baseName === b.baseName
            && a.visibleExtension === b.visibleExtension
            && a.parentUrl === b.parentUrl
            && a.isDir === b.isDir
            && a.kind === b.kind
            && a.depth === b.depth
            && a.expanded === b.expanded
    }

    function itemsEqual(first, second) {
        if (!first || !second || first.length !== second.length)
            return false
        for (let i = 0; i < first.length; ++i) {
            if (!entryEqual(first[i], second[i]))
                return false
        }
        return true
    }

    function makeModelEntry(entry, animateInsert, expandStartY) {
        return {
            name: String(entry.name || ""),
            baseName: String(entry.baseName !== undefined ? entry.baseName : (entry.name || "")),
            visibleExtension: String(entry.visibleExtension || ""),
            url: String(entry.url || ""),
            parentUrl: String(entry.parentUrl || ""),
            isDir: !!entry.isDir,
            kind: String(entry.kind || (entry.isDir ? "folder" : "file")),
            depth: Number(entry.depth || 0),
            expanded: !!entry.expanded,
            animateInsert: !!animateInsert,
            expandStartY: Number(expandStartY || 0)
        }
    }

    function updateModelItem(idx, entry) {
        const existing = visibleItemsModel.get(idx)
        if (!existing)
            return
        if (existing.name !== entry.name)
            visibleItemsModel.setProperty(idx, "name", entry.name)
        if (existing.baseName !== entry.baseName)
            visibleItemsModel.setProperty(idx, "baseName", entry.baseName)
        if (existing.visibleExtension !== entry.visibleExtension)
            visibleItemsModel.setProperty(idx, "visibleExtension", entry.visibleExtension)
        if (existing.parentUrl !== entry.parentUrl)
            visibleItemsModel.setProperty(idx, "parentUrl", entry.parentUrl)
        if (existing.isDir !== entry.isDir)
            visibleItemsModel.setProperty(idx, "isDir", entry.isDir)
        if (existing.kind !== entry.kind)
            visibleItemsModel.setProperty(idx, "kind", entry.kind)
        if (existing.depth !== entry.depth)
            visibleItemsModel.setProperty(idx, "depth", entry.depth)
        if (existing.expanded !== entry.expanded)
            visibleItemsModel.setProperty(idx, "expanded", entry.expanded)
        if (existing.animateInsert !== false)
            visibleItemsModel.setProperty(idx, "animateInsert", false)
    }

    function flushListLayout() {
        if (fileList.visible && fileList.width > 0 && fileList.height > 0)
            fileList.forceLayout()
    }

    function clearModel() {
        collapseBoundsTimer.stop()
        scrollBoundsAnim.stop()
        fileList.animateFolderTransition = false
        fileList.animatingFolderUrl = ""
        for (let i = 0; i < visibleItemsModel.count; ++i) {
            const delegateItem = fileList.itemAtIndex(i)
            if (delegateItem)
                delegateItem.collapsing = false
        }
        visibleItemsModel.clear()
        flushListLayout()
    }

    function tryAnimatedFolderTransition(previous, next, toggledFolderUrl) {
        if (!toggledFolderUrl || !previous.length || visibleItemsModel.count !== previous.length)
            return false

        const folderIdx = previous.findIndex(item => item.url === toggledFolderUrl)
        if (folderIdx < 0 || folderIdx >= next.length)
            return false

        const prevFolder = previous[folderIdx]
        const nextFolder = next[folderIdx]
        if (!prevFolder.isDir || !nextFolder.isDir || nextFolder.url !== toggledFolderUrl)
            return false
        if (prevFolder.expanded === nextFolder.expanded)
            return false

        for (let i = 0; i < folderIdx; ++i) {
            if (!entryEqual(previous[i], next[i]))
                return false
        }

        if (!prevFolder.expanded && nextFolder.expanded) {
            let insertedCount = 0
            while (folderIdx + 1 + insertedCount < next.length
                   && next[folderIdx + 1 + insertedCount].depth > nextFolder.depth) {
                insertedCount += 1
            }
            if (previous.length + insertedCount !== next.length)
                return false
            for (let i = folderIdx + 1; i < previous.length; ++i) {
                if (!entryEqual(previous[i], next[i + insertedCount]))
                    return false
            }

            updateModelItem(folderIdx, nextFolder)
            if (insertedCount > 0) {
                const folderItem = fileList.itemAtIndex(folderIdx)
                const startY = folderItem
                    ? (folderItem.y + folderItem.height)
                    : fileList.contentY
                fileList.animatingFolderUrl = toggledFolderUrl
                fileList.animateFolderTransition = true
                for (let k = 0; k < insertedCount; ++k) {
                    visibleItemsModel.insert(
                        folderIdx + 1 + k,
                        makeModelEntry(next[folderIdx + 1 + k], true, startY)
                    )
                }
                flushListLayout()
            }
            return true
        }

        if (prevFolder.expanded && !nextFolder.expanded) {
            let removedCount = 0
            while (folderIdx + 1 + removedCount < previous.length
                   && previous[folderIdx + 1 + removedCount].depth > prevFolder.depth) {
                removedCount += 1
            }
            if (previous.length - removedCount !== next.length)
                return false
            for (let i = folderIdx + 1 + removedCount; i < previous.length; ++i) {
                if (!entryEqual(previous[i], next[i - removedCount]))
                    return false
            }

            updateModelItem(folderIdx, nextFolder)
            if (removedCount > 0) {
                const folderItem = fileList.itemAtIndex(folderIdx)
                const endY = folderItem
                    ? (folderItem.y + folderItem.height - 8)
                    : (fileList.contentY - 8)
                fileList.animatingFolderUrl = toggledFolderUrl
                fileList.animateFolderTransition = true
                for (let k = 0; k < removedCount; ++k) {
                    const childItem = fileList.itemAtIndex(folderIdx + 1 + k)
                    if (childItem) {
                        childItem.collapseTargetY = endY
                        childItem.collapsing = true
                    }
                }
                visibleItemsModel.remove(folderIdx + 1, removedCount)
                flushListLayout()
                collapseBoundsTimer.restart()
            }
            return true
        }

        return false
    }

    function syncVisibleItemsModel(previous, next, animated, toggledFolderUrl, resetModel) {
        if (animated && !resetModel && tryAnimatedFolderTransition(previous, next, toggledFolderUrl)) {
            scrollBoundsAnim.stop()
            return true
        }

        collapseBoundsTimer.stop()
        scrollBoundsAnim.stop()
        fileList.animateFolderTransition = false
        fileList.animatingFolderUrl = ""

        if (!next.length) {
            clearModel()
            return false
        }

        if (resetModel || visibleItemsModel.count === 0) {
            clearModel()
            for (let i = 0; i < next.length; ++i)
                visibleItemsModel.append(makeModelEntry(next[i], false, 0))
            flushListLayout()
            return false
        }

        const nextUrls = ({})
        for (let i = 0; i < next.length; ++i)
            nextUrls[next[i].url] = true

        for (let i = visibleItemsModel.count - 1; i >= 0; --i) {
            const url = visibleItemsModel.get(i).url
            if (!nextUrls[url]) {
                const childItem = fileList.itemAtIndex(i)
                if (childItem)
                    childItem.collapsing = false
                visibleItemsModel.remove(i, 1)
            }
        }

        for (let i = 0; i < next.length; ++i) {
            const target = next[i]
            if (i < visibleItemsModel.count && visibleItemsModel.get(i).url === target.url) {
                updateModelItem(i, target)
            } else {
                let existingIdx = -1
                for (let j = i + 1; j < visibleItemsModel.count; ++j) {
                    if (visibleItemsModel.get(j).url === target.url) {
                        existingIdx = j
                        break
                    }
                }
                if (existingIdx >= 0) {
                    visibleItemsModel.move(existingIdx, i, 1)
                    updateModelItem(i, target)
                } else {
                    visibleItemsModel.insert(i, makeModelEntry(target, false, 0))
                }
            }
        }
        flushListLayout()
        return false
    }

    function focusFiles() {
        if (visibleItems.length)
            fileList.forceActiveFocus()
    }

    function syncCurrentIndex() {
        if (!visibleItems.length) {
            fileList.currentIndex = -1
            return
        }
        if (activeFile) {
            const index = visibleItems.findIndex(item => item.url === activeFile)
            if (index >= 0) {
                fileList.currentIndex = index
                return
            }
        }
        if (fileList.currentIndex < 0 || fileList.currentIndex >= visibleItems.length)
            fileList.currentIndex = 0
    }

    function rebuildVisibleItems(preferredUrl, animated, toggledFolderUrl, resetModel) {
        const previousIndex = fileList.currentIndex
        const selectedUrl = preferredUrl !== undefined
            ? preferredUrl
            : (previousIndex >= 0 && previousIndex < visibleItems.length
                ? visibleItems[previousIndex].url
                : activeFile)

        const flattened = []
        function appendEntries(entries, depth, parentUrl, ancestors) {
            if (!entries)
                return
            for (let i = 0; i < entries.length; ++i) {
                const entry = entries[i]
                const isDir = !!entry.isDir
                const expanded = isDir && !!expandedFolders[entry.url]
                flattened.push({
                    name: entry.name,
                    baseName: isDir ? entry.name : (entry.baseName !== undefined ? entry.baseName : entry.name),
                    visibleExtension: isDir ? "" : (entry.visibleExtension || ""),
                    url: entry.url,
                    parentUrl: parentUrl,
                    isDir: isDir,
                    kind: entry.kind || (isDir ? "folder" : "file"),
                    depth: depth,
                    expanded: expanded
                })
                if (expanded && !ancestors[entry.url]) {
                    const nextAncestors = Object.assign({}, ancestors)
                    nextAncestors[entry.url] = true
                    appendEntries(folderChildren[entry.url] || [], depth + 1, entry.url, nextAncestors)
                }
            }
        }

        const rootAncestors = ({})
        if (folderUrl)
            rootAncestors[folderUrl] = true
        appendEntries(rootEntries, 0, folderUrl, rootAncestors)

        if (!itemsEqual(visibleItems, flattened)) {
            const savedY = fileList.contentY
            const previousItems = visibleItems
            const didAnimate = syncVisibleItemsModel(
                previousItems, flattened, !!animated, toggledFolderUrl || "", !!resetModel)
            visibleItems = flattened

            if (!visibleItems.length) {
                fileList.currentIndex = -1
            } else {
                const idx = selectedUrl ? visibleItems.findIndex(item => item.url === selectedUrl) : -1
                if (idx >= 0) {
                    fileList.currentIndex = idx
                } else if (activeFile) {
                    const activeIdx = visibleItems.findIndex(item => item.url === activeFile)
                    fileList.currentIndex = activeIdx >= 0
                        ? activeIdx
                        : Math.max(0, Math.min(previousIndex >= 0 ? previousIndex : 0, visibleItems.length - 1))
                } else {
                    fileList.currentIndex = Math.max(
                        0, Math.min(previousIndex >= 0 ? previousIndex : 0, visibleItems.length - 1))
                }
            }

            if (!didAnimate) {
                Qt.callLater(function() {
                    const minY = fileList.originY
                    const maxY = minY + Math.max(0, fileList.contentHeight - fileList.height)
                    fileList.contentY = Math.max(minY, Math.min(savedY, maxY))
                })
            }

            if (activePreviewUrl.length > 0
                    && visibleItems.findIndex(item => item.url === activePreviewUrl) < 0) {
                hoverPreviewDismissRequested(true, false)
            }
        } else if (preferredUrl !== undefined && visibleItems.length) {
            const idx = visibleItems.findIndex(item => item.url === preferredUrl)
            if (idx >= 0)
                fileList.currentIndex = idx
        }

        syncWatchedFolders()
    }

    function refreshSubtree(url, visited, nextChildren, nextExpanded, reportError) {
        if (!localNote || !url || visited[url])
            return false
        visited[url] = true

        const result = localNote.listDirectory(url)
        if (!result || result.error) {
            if (reportError && result && result.error)
                folderError(qsTr("Could not read folder"), result.error)
            return false
        }

        const entries = result.entries || []
        nextChildren[url] = entries
        nextExpanded[url] = true

        for (let i = 0; i < entries.length; ++i) {
            const child = entries[i]
            if (child.isDir && expandedFolders[child.url]) {
                if (!refreshSubtree(child.url, visited, nextChildren, nextExpanded, false))
                    delete nextExpanded[child.url]
            }
        }
        return true
    }

    function setWorkspace(workspaceData, resetState) {
        if (!workspaceData) {
            hoverPreviewDismissRequested(true, false)
            folderName = ""
            folderUrl = ""
            rootEntries = []
            expandedFolders = ({})
            folderChildren = ({})
            clearModel()
            visibleItems = []
            syncWatchedFolders()
            return
        }

        const nextUrl = workspaceData.url || ""
        const sameWorkspace = !resetState && folderUrl === nextUrl
        if (!sameWorkspace)
            hoverPreviewDismissRequested(true, false)
        folderName = workspaceData.name || ""
        folderUrl = nextUrl
        rootEntries = workspaceData.entries || []

        if (!sameWorkspace) {
            expandedFolders = ({})
            folderChildren = ({})
            if (activeFile)
                revealFile(activeFile, false)
        } else {
            refreshExpandedFolders(false)
        }

        rebuildVisibleItems(sameWorkspace ? undefined : activeFile, false, "", !sameWorkspace)
    }

    function refreshExpandedFolders(shouldRebuild) {
        if (!localNote)
            return
        const nextExpanded = ({})
        const nextChildren = ({})
        const urls = Object.keys(expandedFolders)
        for (let i = 0; i < urls.length; ++i) {
            const url = urls[i]
            if (!expandedFolders[url])
                continue
            const result = localNote.listDirectory(url)
            if (result && !result.error) {
                nextExpanded[url] = true
                nextChildren[url] = result.entries || []
            }
        }
        expandedFolders = nextExpanded
        folderChildren = nextChildren
        if (shouldRebuild !== false)
            rebuildVisibleItems(undefined, false, "", false)
    }

    function expandFolder(url, shouldRebuild, animated) {
        if (!localNote || !url)
            return false
        const nextChildren = Object.assign({}, folderChildren)
        const nextExpanded = Object.assign({}, expandedFolders)
        const visited = ({})
        if (!refreshSubtree(url, visited, nextChildren, nextExpanded, true))
            return false

        folderChildren = nextChildren
        expandedFolders = nextExpanded

        if (shouldRebuild !== false)
            rebuildVisibleItems(url, animated !== false, url, false)
        return true
    }

    function collapseFolder(url, shouldRebuild, animated) {
        if (!expandedFolders[url])
            return
        const nextExpanded = Object.assign({}, expandedFolders)
        delete nextExpanded[url]
        expandedFolders = nextExpanded
        if (shouldRebuild !== false)
            rebuildVisibleItems(url, animated !== false, url, false)
    }

    function toggleFolder(url) {
        if (expandedFolders[url])
            collapseFolder(url, true, true)
        else
            expandFolder(url, true, true)
    }

    function revealFile(fileUrl, shouldRebuild) {
        if (!localNote || !folderUrl || !fileUrl)
            return
        const ancestors = localNote.ancestorFolders(fileUrl)
        if (!ancestors || !ancestors.length)
            return
        let changed = false
        for (let i = 0; i < ancestors.length; ++i) {
            const dirUrl = ancestors[i]
            if (!expandedFolders[dirUrl]) {
                if (expandFolder(dirUrl, false, false))
                    changed = true
                else
                    break
            }
        }
        if (changed && shouldRebuild !== false)
            rebuildVisibleItems(fileUrl, false, "", false)
    }

    onActiveFileChanged: {
        if (activeFile && folderUrl)
            revealFile(activeFile, true)
        Qt.callLater(syncCurrentIndex)
    }

    contentItem: ColumnLayout {
        spacing: 8

        FileDisplayNameLabel {
            id: folderTitle
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            baseName: sidebar.folderName
            visibleExtension: ""
            font.bold: true
            elideMode: Text.ElideMiddle
            slideActive: folderTitleHover.hovered && !sidebar.contextMenuOpen
            Accessible.name: sidebar.folderName

            HoverHandler { id: folderTitleHover }

            ContextMenu.onRequested: function(position) {
                sidebar.openRootContextMenu(folderTitle, position)
            }
        }

        Label {
            id: emptyFolderLabel
            Layout.fillWidth: true
            visible: !sidebar.visibleItems.length
            text: qsTr("This folder is empty.")
            wrapMode: Text.WordWrap

            ContextMenu.onRequested: function(position) {
                sidebar.openRootContextMenu(emptyFolderLabel, position)
            }
        }

        ListView {
            id: fileList
            property real lastScrollY: 0
            property bool animateFolderTransition: false
            property string animatingFolderUrl: ""
            property bool keyboardNavigationActive: false
            Layout.fillWidth: true
            Layout.fillHeight: true
            activeFocusOnTab: sidebar.visibleItems.length > 0
            keyNavigationEnabled: true
            Accessible.name: qsTr("Files")
            clip: true
            spacing: 2
            model: visibleItemsModel

            onActiveFocusChanged: {
                if (!activeFocus)
                    keyboardNavigationActive = false
            }

            add: Transition {
                id: addTransition
                SequentialAnimation {
                    PropertyAction {
                        property: "expandingIn"
                        value: addTransition.ViewTransition.item
                               && addTransition.ViewTransition.item.animateInsert
                    }
                    ParallelAnimation {
                        NumberAnimation {
                            property: "y"
                            from: addTransition.ViewTransition.item
                                  && addTransition.ViewTransition.item.animateInsert
                                  ? addTransition.ViewTransition.item.expandStartY
                                  : addTransition.ViewTransition.destination.y
                            to: addTransition.ViewTransition.destination.y
                            duration: addTransition.ViewTransition.item
                                      && addTransition.ViewTransition.item.animateInsert
                                      ? sidebar.folderAnimDuration : 0
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: sidebar.folderAnimBezier
                        }
                        NumberAnimation {
                            property: "opacity"
                            from: addTransition.ViewTransition.item
                                  && addTransition.ViewTransition.item.animateInsert
                                  ? 0.0 : 1.0
                            to: 1.0
                            duration: addTransition.ViewTransition.item
                                      && addTransition.ViewTransition.item.animateInsert
                                      ? sidebar.folderAnimDuration : 0
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: sidebar.folderAnimBezier
                        }
                    }
                    PropertyAction {
                        property: "expandingIn"
                        value: false
                    }
                }
            }

            addDisplaced: Transition {
                NumberAnimation {
                    properties: "y"
                    duration: fileList.animateFolderTransition ? sidebar.folderAnimDuration : 0
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: sidebar.folderAnimBezier
                }
            }

            remove: Transition {
                id: removeTransition
                ParallelAnimation {
                    NumberAnimation {
                        property: "y"
                        to: removeTransition.ViewTransition.item
                            ? removeTransition.ViewTransition.item.collapseTargetY
                            : removeTransition.ViewTransition.destination.y
                        duration: removeTransition.ViewTransition.item
                                  && removeTransition.ViewTransition.item.collapsing
                                  ? sidebar.folderAnimDuration : 0
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: sidebar.folderAnimBezier
                    }
                    NumberAnimation {
                        property: "opacity"
                        to: 0.0
                        duration: removeTransition.ViewTransition.item
                                  && removeTransition.ViewTransition.item.collapsing
                                  ? sidebar.folderAnimDuration : 0
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: sidebar.folderAnimBezier
                    }
                }
            }

            removeDisplaced: Transition {
                NumberAnimation {
                    properties: "y"
                    duration: fileList.animateFolderTransition ? sidebar.folderAnimDuration : 0
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: sidebar.folderAnimBezier
                }
            }

            onDraggingChanged: if (dragging) scrollBoundsAnim.stop()
            onFlickStarted: scrollBoundsAnim.stop()

            onContentYChanged: {
                if (Math.abs(contentY - lastScrollY) > 0.5) {
                    lastScrollY = contentY
                    sidebar.hoverPreviewDismissRequested(false, true)
                }
            }

            ScrollBar.vertical: OverlayScrollBar {}

            ContextMenu.onRequested: function(position) {
                sidebar.openRootContextMenu(fileList, position)
            }

            function activateCurrentItem() {
                if (currentIndex < 0 || currentIndex >= sidebar.visibleItems.length)
                    return
                const item = sidebar.visibleItems[currentIndex]
                if (item.isDir)
                    sidebar.toggleFolder(item.url)
                else
                    sidebar.fileRequested(item)
            }

            Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Up || event.key === Qt.Key_Down
                        || event.key === Qt.Key_Home || event.key === Qt.Key_End
                        || event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown) {
                    keyboardNavigationActive = true
                }
            }
            Keys.onReturnPressed: activateCurrentItem()
            Keys.onEnterPressed: activateCurrentItem()
            Keys.onSpacePressed: activateCurrentItem()
            Keys.onMenuPressed: function(event) {
                if (currentIndex >= 0 && currentIndex < sidebar.visibleItems.length && currentItem) {
                    sidebar.openItemContextMenu(currentItem, sidebar.visibleItems[currentIndex], null)
                    event.accepted = true
                }
            }

            Keys.onRightPressed: function(event) {
                keyboardNavigationActive = true
                if (currentIndex < 0 || currentIndex >= sidebar.visibleItems.length)
                    return
                const item = sidebar.visibleItems[currentIndex]
                if (!item.isDir)
                    return
                if (!item.expanded) {
                    sidebar.expandFolder(item.url, true, true)
                } else if (currentIndex + 1 < sidebar.visibleItems.length
                           && sidebar.visibleItems[currentIndex + 1].depth > item.depth) {
                    currentIndex = currentIndex + 1
                }
                event.accepted = true
            }

            Keys.onLeftPressed: function(event) {
                keyboardNavigationActive = true
                if (currentIndex < 0 || currentIndex >= sidebar.visibleItems.length)
                    return
                const item = sidebar.visibleItems[currentIndex]
                if (item.isDir && item.expanded) {
                    sidebar.collapseFolder(item.url, true, true)
                    event.accepted = true
                } else if (item.depth > 0 && item.parentUrl) {
                    const parentIdx = sidebar.visibleItems.findIndex(entry => entry.url === item.parentUrl)
                    if (parentIdx >= 0) {
                        currentIndex = parentIdx
                        event.accepted = true
                    }
                }
            }

            delegate: ItemDelegate {
                id: delegateItem
                required property int index
                required property string url
                required property string name
                required property string baseName
                required property string visibleExtension
                required property string parentUrl
                required property bool isDir
                required property string kind
                required property int depth
                required property bool expanded
                required property bool animateInsert
                required property real expandStartY

                property bool expandingIn: false
                property bool collapsing: false
                property real collapseTargetY: 0
                property bool chevronAnimReady: false

                readonly property bool opened: !isDir && url === sidebar.activeFile
                readonly property bool effectiveHovered: hovered && !collapsing
                readonly property bool contextMenuOpen:
                    (fileContextMenu.visible || folderContextMenu.visible)
                    && sidebar.contextMenuItem !== null
                    && sidebar.contextMenuItem.url === url
                readonly property real bgAlpha: highlighted
                    ? (down ? 0.20 : (effectiveHovered ? 0.16 : 0.12))
                    : (down ? 0.10 : (effectiveHovered ? 0.06 : 0.0))

                function toEntry() {
                    return {
                        name: name,
                        baseName: baseName,
                        visibleExtension: visibleExtension,
                        url: url,
                        parentUrl: parentUrl,
                        isDir: isDir,
                        kind: kind,
                        depth: depth,
                        expanded: expanded
                    }
                }

                width: fileList.width
                z: (collapsing || expandingIn)
                   ? 0
                   : (isDir && url === fileList.animatingFolderUrl ? 3 : 1)
                padding: 0
                enabled: !collapsing
                hoverEnabled: !collapsing
                highlighted: !collapsing && (opened || (fileList.activeFocus && fileList.keyboardNavigationActive && ListView.isCurrentItem))
                Accessible.name: isDir
                    ? qsTr("%1, folder, %2").arg(name).arg(
                        expanded ? qsTr("expanded") : qsTr("collapsed"))
                    : name
                Accessible.selected: opened
                activeFocusOnTab: false

                property string lastHoveredUrl: ""

                Component.onCompleted: chevronAnimReady = true

                onCollapsingChanged: {
                    if (collapsing && lastHoveredUrl.length > 0) {
                        const exitedUrl = lastHoveredUrl
                        lastHoveredUrl = ""
                        sidebar.rowHoverExited(exitedUrl)
                    }
                }

                onHoveredChanged: {
                    if (hovered && !collapsing && url.length > 0 && !sidebar.contextMenuOpen) {
                        lastHoveredUrl = url
                        sidebar.rowHoverEntered(toEntry(), delegateItem)
                    } else if (!hovered) {
                        const exitedUrl = lastHoveredUrl.length > 0 ? lastHoveredUrl : url
                        lastHoveredUrl = ""
                        if (exitedUrl.length > 0)
                            sidebar.rowHoverExited(exitedUrl)
                    }
                }

                onUrlChanged: {
                    if (lastHoveredUrl.length > 0 && url !== lastHoveredUrl) {
                        const exitedUrl = lastHoveredUrl
                        lastHoveredUrl = ""
                        sidebar.rowHoverExited(exitedUrl)
                        if (hovered && !collapsing && url.length > 0 && !sidebar.contextMenuOpen) {
                            lastHoveredUrl = url
                            sidebar.rowHoverEntered(toEntry(), delegateItem)
                        }
                    }
                }

                onDownChanged: {
                    if (down)
                        sidebar.hoverPreviewDismissRequested(true, false)
                }

                Component.onDestruction: {
                    if (lastHoveredUrl.length > 0)
                        sidebar.rowHoverExited(lastHoveredUrl)
                }

                HoverHandler {
                    enabled: !delegateItem.collapsing
                    cursorShape: Qt.PointingHandCursor
                }

                ContextMenu.onRequested: function(position) {
                    if (collapsing)
                        return
                    fileList.currentIndex = index
                    sidebar.openItemContextMenu(delegateItem, toEntry(), position)
                }

                background: Item {}

                contentItem: Item {
                    id: rowContent
                    implicitWidth: rowLayout.implicitWidth + 16 + delegateItem.depth * 14
                    implicitHeight: rowLayout.implicitHeight + 10
                    scale: delegateItem.down ? 0.97 : 1.0
                    transformOrigin: Item.Center

                    Behavior on scale {
                        NumberAnimation {
                            duration: 120
                            easing.type: Easing.OutCubic
                        }
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: 6
                        color: Qt.alpha(delegateItem.palette.windowText, delegateItem.bgAlpha)
                        border.width: delegateItem.contextMenuOpen ? 1.5 : (delegateItem.highlighted ? 1 : 0)
                        border.color: delegateItem.contextMenuOpen
                                      ? delegateItem.palette.highlight
                                      : Qt.alpha(delegateItem.palette.windowText, 0.14)

                        Behavior on color {
                            ColorAnimation {
                                duration: 150
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    RowLayout {
                        id: rowLayout
                        anchors.fill: parent
                        anchors.leftMargin: 8 + delegateItem.depth * 14
                        anchors.rightMargin: 8
                        anchors.topMargin: 5
                        anchors.bottomMargin: 5
                        spacing: 5

                        Label {
                            id: chevronLabel
                            Layout.preferredWidth: 12
                            Layout.preferredHeight: 12
                            Layout.alignment: Qt.AlignVCenter
                            text: delegateItem.isDir ? "\u25B8" : ""
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            font.pixelSize: 10
                            rotation: delegateItem.isDir && delegateItem.expanded ? 90 : 0
                            transformOrigin: Item.Center
                            color: delegateItem.highlighted || delegateItem.effectiveHovered
                                   ? Qt.alpha(delegateItem.palette.windowText, 0.85)
                                   : Qt.alpha(delegateItem.palette.windowText, 0.6)

                            Behavior on rotation {
                                enabled: delegateItem.chevronAnimReady
                                NumberAnimation {
                                    duration: sidebar.folderAnimDuration
                                    easing.type: Easing.BezierSpline
                                    easing.bezierCurve: sidebar.folderAnimBezier
                                }
                            }
                        }

                        Item {
                            visible: delegateItem.isDir
                            Layout.preferredWidth: 14
                            Layout.preferredHeight: 12
                            Layout.alignment: Qt.AlignVCenter
                            readonly property color iconColor: delegateItem.highlighted || delegateItem.effectiveHovered
                                ? Qt.alpha(delegateItem.palette.windowText, 0.85)
                                : Qt.alpha(delegateItem.palette.windowText, 0.65)

                            Rectangle {
                                x: 1
                                y: 1
                                width: 6
                                height: 3
                                radius: 1
                                color: "transparent"
                                border.color: parent.iconColor
                                border.width: 1
                            }

                            Rectangle {
                                x: 1
                                y: 3
                                width: 12
                                height: 8
                                radius: 1.5
                                color: delegateItem.highlighted
                                    ? Qt.alpha(delegateItem.palette.windowText, 0.14)
                                    : Qt.alpha(delegateItem.palette.windowText, 0.08)
                                border.color: parent.iconColor
                                border.width: 1
                            }
                        }

                        FileDisplayNameLabel {
                            id: nameLabel
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            baseName: delegateItem.baseName
                            visibleExtension: delegateItem.visibleExtension
                            elideMode: Text.ElideMiddle
                            font.bold: delegateItem.opened
                            slideActive: delegateItem.effectiveHovered
                                         && !delegateItem.down
                                         && !sidebar.contextMenuOpen
                                         && !fileList.moving
                            baseColor: delegateItem.highlighted || delegateItem.effectiveHovered
                                       ? delegateItem.palette.windowText
                                       : Qt.alpha(delegateItem.palette.windowText, 0.85)
                            extensionColor: Qt.alpha(
                                delegateItem.palette.windowText,
                                delegateItem.highlighted ? 0.5 : 0.4)
                        }
                    }
                }

                onPressed: {
                    fileList.keyboardNavigationActive = false
                }

                onClicked: {
                    if (collapsing)
                        return
                    fileList.keyboardNavigationActive = false
                    sidebar.hoverPreviewDismissRequested(true, false)
                    fileList.currentIndex = index
                    if (isDir)
                        sidebar.toggleFolder(url)
                    else
                        sidebar.fileRequested(toEntry())
                }
            }
        }
    }
}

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

    signal fileRequested(var entry)
    signal folderError(string heading, string message)
    signal refreshRequested()
    signal watchedFoldersChanged(var urls)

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

    function itemsEqual(first, second) {
        if (!first || !second || first.length !== second.length)
            return false
        for (let i = 0; i < first.length; ++i) {
            const a = first[i]
            const b = second[i]
            if (a.url !== b.url
                    || a.name !== b.name
                    || a.parentUrl !== b.parentUrl
                    || a.isDir !== b.isDir
                    || a.kind !== b.kind
                    || a.depth !== b.depth
                    || a.expanded !== b.expanded)
                return false
        }
        return true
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

    function rebuildVisibleItems(preferredUrl) {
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

            Qt.callLater(function() {
                const maxY = Math.max(0, fileList.contentHeight - fileList.height)
                fileList.contentY = Math.max(0, Math.min(savedY, maxY))
            })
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
            folderName = ""
            folderUrl = ""
            rootEntries = []
            expandedFolders = ({})
            folderChildren = ({})
            visibleItems = []
            syncWatchedFolders()
            return
        }

        const nextUrl = workspaceData.url || ""
        const sameWorkspace = !resetState && folderUrl === nextUrl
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

        rebuildVisibleItems(sameWorkspace ? undefined : activeFile)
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
            rebuildVisibleItems()
    }

    function expandFolder(url, shouldRebuild) {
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
            rebuildVisibleItems(url)
        return true
    }

    function collapseFolder(url, shouldRebuild) {
        if (!expandedFolders[url])
            return
        const nextExpanded = Object.assign({}, expandedFolders)
        delete nextExpanded[url]
        expandedFolders = nextExpanded
        if (shouldRebuild !== false)
            rebuildVisibleItems(url)
    }

    function toggleFolder(url) {
        if (expandedFolders[url])
            collapseFolder(url)
        else
            expandFolder(url)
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
                if (expandFolder(dirUrl, false))
                    changed = true
                else
                    break
            }
        }
        if (changed && shouldRebuild !== false)
            rebuildVisibleItems(fileUrl)
    }

    onActiveFileChanged: {
        if (activeFile && folderUrl)
            revealFile(activeFile, true)
        Qt.callLater(syncCurrentIndex)
    }

    contentItem: ColumnLayout {
        spacing: 8

        RowLayout {
            Layout.fillWidth: true
            spacing: 4

            Label {
                id: folderTitle
                Layout.fillWidth: true
                text: sidebar.folderName
                textFormat: Text.PlainText
                font.bold: true
                elide: Text.ElideRight
                ToolTip.visible: folderTitleHover.hovered && truncated
                ToolTip.text: sidebar.folderName

                HoverHandler { id: folderTitleHover }
            }

            ToolButton {
                text: "\u21BB"
                visible: sidebar.folderUrl.length > 0
                focusPolicy: Qt.NoFocus
                padding: 4
                Accessible.name: qsTr("Refresh files")
                ToolTip.visible: hovered
                ToolTip.text: qsTr("Refresh files")
                onClicked: sidebar.refreshRequested()
            }
        }

        Label {
            Layout.fillWidth: true
            visible: !sidebar.visibleItems.length
            text: qsTr("This folder is empty.")
            wrapMode: Text.WordWrap
        }

        ListView {
            id: fileList
            Layout.fillWidth: true
            Layout.fillHeight: true
            activeFocusOnTab: sidebar.visibleItems.length > 0
            keyNavigationEnabled: true
            Accessible.name: qsTr("Files")
            clip: true
            model: sidebar.visibleItems

            ScrollBar.vertical: ScrollBar {}

            function activateCurrentItem() {
                if (currentIndex < 0 || currentIndex >= sidebar.visibleItems.length)
                    return
                const item = sidebar.visibleItems[currentIndex]
                if (item.isDir)
                    sidebar.toggleFolder(item.url)
                else
                    sidebar.fileRequested(item)
            }

            Keys.onReturnPressed: activateCurrentItem()
            Keys.onEnterPressed: activateCurrentItem()
            Keys.onSpacePressed: activateCurrentItem()

            Keys.onRightPressed: function(event) {
                if (currentIndex < 0 || currentIndex >= sidebar.visibleItems.length)
                    return
                const item = sidebar.visibleItems[currentIndex]
                if (!item.isDir)
                    return
                if (!item.expanded) {
                    sidebar.expandFolder(item.url)
                } else if (currentIndex + 1 < sidebar.visibleItems.length
                           && sidebar.visibleItems[currentIndex + 1].depth > item.depth) {
                    currentIndex = currentIndex + 1
                }
                event.accepted = true
            }

            Keys.onLeftPressed: function(event) {
                if (currentIndex < 0 || currentIndex >= sidebar.visibleItems.length)
                    return
                const item = sidebar.visibleItems[currentIndex]
                if (item.isDir && item.expanded) {
                    sidebar.collapseFolder(item.url)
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
                required property var modelData
                readonly property bool opened: !modelData.isDir && modelData.url === sidebar.activeFile

                width: ListView.view.width
                leftPadding: 8 + modelData.depth * 14
                rightPadding: 8
                topPadding: 5
                bottomPadding: 5
                highlighted: opened || (fileList.activeFocus && ListView.isCurrentItem)
                Accessible.name: modelData.isDir
                    ? qsTr("%1, folder, %2").arg(modelData.name).arg(
                        modelData.expanded ? qsTr("expanded") : qsTr("collapsed"))
                    : modelData.name
                Accessible.selected: opened
                activeFocusOnTab: false
                ToolTip.visible: hovered && nameLabel.truncated
                ToolTip.text: modelData.name

                contentItem: RowLayout {
                    spacing: 5

                    Label {
                        Layout.preferredWidth: 12
                        Layout.alignment: Qt.AlignVCenter
                        text: delegateItem.modelData.isDir
                              ? (delegateItem.modelData.expanded ? "\u25BE" : "\u25B8")
                              : ""
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        font.pixelSize: 10
                        color: delegateItem.highlighted
                               ? delegateItem.palette.highlightedText
                               : Qt.alpha(delegateItem.palette.windowText, 0.65)
                    }

                    Item {
                        visible: delegateItem.modelData.isDir
                        Layout.preferredWidth: 14
                        Layout.preferredHeight: 12
                        Layout.alignment: Qt.AlignVCenter
                        readonly property color iconColor: delegateItem.highlighted
                            ? delegateItem.palette.highlightedText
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
                                ? Qt.alpha(delegateItem.palette.highlightedText, 0.15)
                                : Qt.alpha(delegateItem.palette.windowText, 0.08)
                            border.color: parent.iconColor
                            border.width: 1
                        }
                    }

                    Label {
                        id: nameLabel
                        Layout.fillWidth: true
                        text: delegateItem.modelData.name
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        font.bold: delegateItem.opened
                        color: delegateItem.highlighted
                               ? delegateItem.palette.highlightedText
                               : delegateItem.palette.windowText
                    }
                }

                onClicked: {
                    fileList.currentIndex = index
                    if (modelData.isDir)
                        sidebar.toggleFolder(modelData.url)
                    else
                        sidebar.fileRequested(modelData)
                }
            }
        }
    }
}

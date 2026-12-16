pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Dialogs as NativeDialogs
import QtQuick.Layouts
import Notes.Editor

AppearanceWindow {
    id: window
    width: 720
    height: 460
    minimumWidth: 560
    minimumHeight: 360
    visible: false
    title: qsTr("HappyNotes")
    flags: macTitleBar ? (Qt.Window | Qt.ExpandedClientAreaHint | Qt.NoTitleBarBackgroundHint) : Qt.Window
    // AppKit's title label sits above the content and takes presses without moving the
    // window, so the title is drawn in the drag area below instead.
    hideNativeTitle: macTitleBar
    // On macOS the content runs under a transparent title bar, so the window color
    // reaches the top edge. ApplicationWindow would inset the content by the title
    // bar's safe area; the layout below keeps clear of it with titleBarInset instead.
    readonly property bool macTitleBar: Qt.platform.os === "osx"
    readonly property real titleBarInset: titleBarProbe.SafeArea.margins.top
    topPadding: 0
    leftPadding: 0
    rightPadding: 0
    bottomPadding: 0

    property bool closedNotified: false
    property var windowMenuEntries: []
    // App-wide SpaceRegistry (owned by Main.qml).
    property var spaceRegistry: null
    readonly property var spaceList: spaceRegistry ? (spaceRegistry.revision, spaceRegistry.spaces()) : []
    readonly property bool darkMode: AppearanceSettings.darkTheme
    property string filterQuery: ""
    readonly property var visibleSpaces: {
        const query = filterQuery.trim().toLowerCase()
        if (query.length === 0)
            return spaceList
        return spaceList.filter(function(space) {
            return space.name.toLowerCase().indexOf(query) >= 0
                || space.path.toLowerCase().indexOf(query) >= 0
        })
    }
    property var contextSpace: null

    signal spaceRequested(string spaceUrl)
    signal fileRequested(url fileUrl)
    signal windowClosed()
    signal quitRequested()
    signal bringAllToFrontRequested()
    signal activateWindowRequested(int windowId, bool isLaunch)

    function centerOnScreen() {
        const availW = Screen.desktopAvailableWidth
        const availH = Screen.desktopAvailableHeight
        if (availW > 0 && availH > 0) {
            x = Screen.virtualX + Math.round((availW - width) / 2)
            y = Screen.virtualY + Math.round((availH - height) / 2)
        }
    }

    function raiseAndActivate() {
        if (visibility === Window.Minimized)
            showNormal()
        else
            show()
        raise()
        requestActivate()
    }

    function showError(heading, message) {
        errorDialog.title = heading
        errorDialog.message = message
        errorDialog.open()
    }

    readonly property bool modalBlocked: errorDialog.visible || helpDialogs.anyOpened || newSpaceDialog.visible

    function openSpace(space) {
        if (!space)
            return
        if (space.missing) {
            locateDialog.targetUrl = space.url
            locateDialog.open()
            return
        }
        window.spaceRequested(space.url)
    }

    function openSpaceAt(index) {
        if (index >= 0 && index < visibleSpaces.length)
            openSpace(visibleSpaces[index])
    }

    function moveSelection(delta) {
        const count = visibleSpaces.length
        if (count === 0)
            return
        if (spaceListView.currentIndex < 0)
            spaceListView.currentIndex = delta >= 0 ? 0 : count - 1
        else
            spaceListView.currentIndex = Math.max(0, Math.min(count - 1, spaceListView.currentIndex + delta))
        spaceListView.positionViewAtIndex(spaceListView.currentIndex, ListView.Contain)
    }

    function openContextMenu(space, item, position) {
        contextSpace = space
        spaceContextMenu.popup(item, position.x, position.y)
    }

    function relativeTime(ms) {
        if (!ms)
            return ""
        const diff = Date.now() - ms
        const minute = 60 * 1000
        const hour = 60 * minute
        const day = 24 * hour
        if (diff < minute)
            return qsTr("Just now")
        if (diff < hour)
            return qsTr("%1 min ago").arg(Math.floor(diff / minute))
        if (diff < day)
            return qsTr("%1 h ago").arg(Math.floor(diff / hour))
        if (diff < 2 * day)
            return qsTr("Yesterday")
        if (diff < 7 * day)
            return qsTr("%1 days ago").arg(Math.floor(diff / day))
        return new Date(ms).toLocaleDateString(Qt.locale(), Locale.ShortFormat)
    }

    onVisibleChanged: {
        if (visible)
            spaceListView.currentIndex = -1
    }

    onVisibleSpacesChanged: {
        if (spaceListView.currentIndex >= visibleSpaces.length)
            spaceListView.currentIndex = -1
    }

    Component.onCompleted: {
        if (Qt.platform.os !== "osx") {
            const menu = windowMenuComponent.createObject(appMenuBar)
            if (menu)
                appMenuBar.insertMenu(Math.max(0, appMenuBar.count - 1), menu)
            const sep = quitSeparatorComponent.createObject(fileMenu)
            if (sep)
                fileMenu.addItem(sep)
            const quitAction = quitActionComponent.createObject(fileMenu)
            if (quitAction)
                fileMenu.addAction(quitAction)
        }
    }

    onClosing: {
        if (!closedNotified) {
            closedNotified = true
            windowClosed()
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
                enabled: false
            }
            Action {
                text: qsTr("Show All &Spaces…")
                shortcut: "Ctrl+Shift+N"
                enabled: window.active && !window.modalBlocked
                onTriggered: window.raiseAndActivate()
            }
            MenuSeparator {}
            Action {
                text: qsTr("New S&pace…")
                enabled: window.active && !window.modalBlocked
                onTriggered: newSpaceDialog.openDialog()
            }
            Action {
                text: qsTr("&Open…")
                shortcut: StandardKey.Open
                enabled: window.active && !window.modalBlocked
                onTriggered: fileDialog.open()
            }
            Action {
                text: qsTr("Open &Folder…")
                shortcut: "Ctrl+Shift+O"
                enabled: window.active && !window.modalBlocked
                onTriggered: folderDialog.open()
            }
            MenuSeparator {}
            Action {
                text: qsTr("&Close Window")
                shortcut: "Ctrl+W"
                enabled: window.active
                onTriggered: window.close()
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
            onActivateWindowRequested: function(targetId, isLaunch) {
                window.activateWindowRequested(targetId, isLaunch)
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

    LocalNote {
        id: fileOps
    }

    SelectionColors {
        id: selectionColors
        accent: window.palette.highlight
    }

    NativeDialogs.FolderDialog {
        id: folderDialog
        title: qsTr("Open Folder as Space")
        onAccepted: window.spaceRequested(selectedFolder.toString())
    }

    NativeDialogs.FileDialog {
        id: fileDialog
        title: qsTr("Open File")
        nameFilters: [qsTr("Notes and canvases (*.md *.markdown *.canvas.json)"), qsTr("All files (*)")]
        onAccepted: window.fileRequested(selectedFile)
    }

    NativeDialogs.FolderDialog {
        id: locateDialog
        property string targetUrl: ""
        title: qsTr("Locate Space")
        onAccepted: {
            const error = window.spaceRegistry ? window.spaceRegistry.relocate(targetUrl, selectedFolder) : ""
            if (error.length > 0)
                window.showError(qsTr("Could not locate Space"), error)
        }
    }

    NativeDialogs.FolderDialog {
        id: newSpaceLocationDialog
        title: qsTr("Choose Where to Create the Space")
        onAccepted: newSpaceDialog.parentUrl = selectedFolder.toString()
    }

    ModalDialog {
        id: errorDialog
        iconName: "triangle-alert"
        warning: true
        rejectText: ""
    }

    Menu {
        id: spaceContextMenu
        popupType: Popup.Native
        readonly property var space: window.contextSpace
        readonly property bool missing: !!(space && space.missing)

        MenuItem {
            text: spaceContextMenu.missing ? qsTr("Locate…") : qsTr("Open")
            onTriggered: window.openSpace(spaceContextMenu.space)
        }
        MenuSeparator {}
        MenuItem {
            text: spaceContextMenu.space && spaceContextMenu.space.pinned ? qsTr("Unpin") : qsTr("Pin to Top")
            onTriggered: {
                const space = spaceContextMenu.space
                if (space && window.spaceRegistry)
                    window.spaceRegistry.setPinned(space.url, !space.pinned)
            }
        }
        MenuItem {
            text: Qt.platform.os === "osx" ? qsTr("Reveal in Finder") : qsTr("Show in File Manager")
            enabled: !spaceContextMenu.missing
            onTriggered: {
                const space = spaceContextMenu.space
                if (!space)
                    return
                const error = fileOps.revealInFileManager(space.url)
                if (error.length > 0)
                    window.showError(qsTr("Could not reveal folder"), error)
            }
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Remove from List")
            onTriggered: {
                const space = spaceContextMenu.space
                if (space && window.spaceRegistry)
                    window.spaceRegistry.remove(space.url)
            }
        }
    }

    Dialog {
        id: newSpaceDialog
        property string parentUrl: ""
        property string errorMessage: ""

        anchors.centerIn: Overlay.overlay
        implicitWidth: Math.min(420, Math.max(320, window.width - 64))
        title: qsTr("New Space")
        modal: true
        focus: true
        closePolicy: Popup.CloseOnEscape

        function openDialog() {
            parentUrl = window.spaceRegistry ? window.spaceRegistry.defaultParentFolder() : ""
            errorMessage = ""
            newSpaceNameField.text = ""
            open()
            Qt.callLater(function() { newSpaceNameField.forceActiveFocus() })
        }

        function attemptCreate() {
            if (!window.spaceRegistry || newSpaceNameField.text.trim().length === 0)
                return
            const result = window.spaceRegistry.createSpace(parentUrl, newSpaceNameField.text)
            if (!result || !result.ok) {
                errorMessage = (result && result.error) || qsTr("Could not create the Space.")
                return
            }
            accept()
            window.spaceRequested(result.url)
        }

        contentItem: ColumnLayout {
            spacing: 10

            Label {
                text: qsTr("Name")
                font.pixelSize: 12
                color: Qt.alpha(window.palette.windowText, 0.7)
            }

            TextField {
                id: newSpaceNameField
                Layout.fillWidth: true
                selectByMouse: true
                placeholderText: qsTr("My Notes")
                onTextEdited: newSpaceDialog.errorMessage = ""
                onAccepted: newSpaceDialog.attemptCreate()
            }

            Label {
                Layout.topMargin: 4
                text: qsTr("Location")
                font.pixelSize: 12
                color: Qt.alpha(window.palette.windowText, 0.7)
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Label {
                    Layout.fillWidth: true
                    text: window.spaceRegistry && newSpaceDialog.parentUrl.length > 0
                        ? window.spaceRegistry.displayPath(newSpaceDialog.parentUrl)
                        : qsTr("Choose a location")
                    textFormat: Text.PlainText
                    elide: Text.ElideMiddle
                }

                Button {
                    text: qsTr("Change…")
                    onClicked: {
                        if (newSpaceDialog.parentUrl.length > 0)
                            newSpaceLocationDialog.currentFolder = newSpaceDialog.parentUrl
                        newSpaceLocationDialog.open()
                    }
                }
            }

            Label {
                Layout.fillWidth: true
                visible: newSpaceDialog.errorMessage.length > 0
                text: newSpaceDialog.errorMessage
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
                onClicked: newSpaceDialog.reject()
            }
            Button {
                text: qsTr("Create")
                highlighted: true
                enabled: newSpaceNameField.text.trim().length > 0 && newSpaceDialog.parentUrl.length > 0
                DialogButtonBox.buttonRole: DialogButtonBox.ActionRole
                onClicked: newSpaceDialog.attemptCreate()
            }
        }
    }

    // Pill-shaped action button (icon + label) for the left column.
    component LaunchAction: AbstractButton {
        id: action
        property url iconSource
        // Accent-filled with a "+" glyph instead of an icon.
        property bool primary: false
        readonly property color inkColor: primary ? "#ffffff" : window.palette.windowText

        Layout.fillWidth: true
        Layout.maximumWidth: 260
        implicitHeight: 40
        leftPadding: 16
        rightPadding: 16
        hoverEnabled: true
        focusPolicy: Qt.TabFocus
        Accessible.name: text

        background: Rectangle {
            radius: height / 2
            antialiasing: true
            color: {
                if (action.primary) {
                    const base = window.palette.highlight
                    if (action.down)
                        return Qt.darker(base, 1.18)
                    return action.hovered ? Qt.lighter(base, 1.12) : base
                }
                if (action.down)
                    return Qt.alpha(window.palette.windowText, 0.2)
                return Qt.alpha(window.palette.windowText, action.hovered ? 0.14 : 0.08)
            }
            border.width: action.visualFocus ? 2 : 0
            border.color: Qt.alpha(window.palette.highlight, 0.7)
            scale: action.down ? 0.98 : 1

            Behavior on color { ColorAnimation { duration: 110; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 110; easing.type: Easing.OutCubic } }
        }

        contentItem: Item {
            implicitWidth: contentRow.implicitWidth
            implicitHeight: contentRow.implicitHeight

            RowLayout {
                id: contentRow
                anchors.centerIn: parent
                width: Math.min(implicitWidth, parent.width)
                spacing: 10

                Item {
                    Layout.preferredWidth: 16
                    Layout.preferredHeight: 16
                    Layout.alignment: Qt.AlignVCenter

                    ControlsImpl.ColorImage {
                        visible: !action.primary
                        anchors.fill: parent
                        source: action.iconSource
                        sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
                        sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
                        color: action.inkColor
                        opacity: action.hovered ? 0.95 : 0.75
                    }

                    Rectangle {
                        visible: action.primary
                        anchors.centerIn: parent
                        width: 14
                        height: 2
                        radius: 1
                        color: action.inkColor
                    }
                    Rectangle {
                        visible: action.primary
                        anchors.centerIn: parent
                        width: 2
                        height: 14
                        radius: 1
                        color: action.inkColor
                    }
                }

                Label {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    text: action.text
                    textFormat: Text.PlainText
                    font.pixelSize: 13
                    font.weight: action.primary ? Font.DemiBold : Font.Medium
                    color: action.inkColor
                    elide: Text.ElideRight
                }
            }
        }
    }

    // Spans the whole window, so its top safe area margin is the title bar's height.
    Item {
        id: titleBarProbe
        anchors.fill: parent
    }

    WindowTitleBar {
        id: titleBarIntegration
        window: window
        // Keeps the native title bar height; only the double-click action is used.
        enabled: false
    }

    // The empty title bar strip moves the window and zooms it on double-click.
    WindowDragArea {
        visible: window.macTitleBar && window.titleBarInset > 0
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: window.titleBarInset
        z: 2
        titleBar: titleBarIntegration

        // Stands in for the hidden native title; presses on it move the window.
        Text {
            readonly property rect controls: titleBarIntegration.controlsRect
            x: controls.width > 0 ? controls.x + controls.width + 14 : 78
            anchors.verticalCenter: parent.verticalCenter
            width: Math.max(0, parent.width - x - 12)
            text: window.title
            textFormat: Text.PlainText
            elide: Text.ElideRight
            font.pixelSize: 13
            font.weight: Font.Bold
            color: Qt.alpha(window.palette.windowText, window.active ? 0.55 : 0.3)
        }
    }

    Item {
        anchors.fill: parent
        anchors.topMargin: window.titleBarInset
        focus: true

        Keys.onEscapePressed: window.close()

        RowLayout {
            id: launchColumns
            anchors.fill: parent
            spacing: 0

            // Half of the window; each column's margins sit inside its half.
            readonly property real halfWidth: Math.floor(width / 2)

            // Left column: identity and actions.
            ColumnLayout {
                readonly property real horizontalMargins: Layout.leftMargin + Layout.rightMargin
                Layout.preferredWidth: launchColumns.halfWidth - horizontalMargins
                Layout.minimumWidth: launchColumns.halfWidth - horizontalMargins
                Layout.maximumWidth: launchColumns.halfWidth - horizontalMargins
                Layout.fillHeight: true
                Layout.leftMargin: 24
                Layout.rightMargin: 24
                Layout.topMargin: 20
                Layout.bottomMargin: 20
                spacing: 0

                Item { Layout.fillHeight: true }

                Image {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 64
                    Layout.preferredHeight: 64
                    source: "qrc:/qt/qml/Notes/Editor/assets/happynotes-logo.svg"
                    sourceSize.width: Math.ceil(64 * Screen.devicePixelRatio)
                    sourceSize.height: Math.ceil(64 * Screen.devicePixelRatio)
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                    mipmap: true
                    Accessible.role: Accessible.Graphic
                    Accessible.name: qsTr("HappyNotes logo")
                }

                Label {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 14
                    text: qsTr("HappyNotes")
                    horizontalAlignment: Text.AlignHCenter
                    font.pixelSize: 22
                    font.bold: true
                }

                Label {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 4
                    Layout.fillWidth: true
                    Layout.maximumWidth: 260
                    text: qsTr("A Space is a folder of notes. Pick one to continue, or start a new one.")
                    horizontalAlignment: Text.AlignHCenter
                    color: Qt.alpha(window.palette.windowText, 0.6)
                    font.pixelSize: 12
                    wrapMode: Text.WordWrap
                }

                Item { Layout.preferredHeight: 22 }

                ColumnLayout {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.fillWidth: true
                    Layout.maximumWidth: 260
                    spacing: 8

                    LaunchAction {
                        text: qsTr("New Space…")
                        primary: true
                        onClicked: newSpaceDialog.openDialog()
                    }
                    LaunchAction {
                        text: qsTr("Open Folder…")
                        iconSource: "qrc:/qt/qml/Notes/Editor/assets/lucide/folder.svg"
                        onClicked: folderDialog.open()
                    }
                    LaunchAction {
                        text: qsTr("Open File…")
                        iconSource: "qrc:/qt/qml/Notes/Editor/assets/lucide/file-text.svg"
                        onClicked: fileDialog.open()
                    }
                }

                Item { Layout.fillHeight: true }
            }

            // Right column: Your Spaces.
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 0

                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: 20
                    Layout.rightMargin: 16
                    Layout.topMargin: 22
                    Layout.bottomMargin: 10
                    spacing: 10

                    Label {
                        text: qsTr("Your Spaces")
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                    }

                    Item { Layout.fillWidth: true }

                    SearchField {
                        id: filterField
                        visible: window.spaceList.length > 6
                        Layout.preferredWidth: 180
                        darkMode: window.darkMode
                        placeholderText: qsTr("Filter Spaces…")
                        text: window.filterQuery
                        onTextChanged: window.filterQuery = text
                        Keys.onUpPressed: window.moveSelection(-1)
                        Keys.onDownPressed: window.moveSelection(1)
                        Keys.onReturnPressed: window.openSpaceAt(spaceListView.currentIndex)
                        Keys.onEnterPressed: window.openSpaceAt(spaceListView.currentIndex)
                        Keys.onEscapePressed: function(event) {
                            if (text.length > 0) {
                                text = ""
                                event.accepted = true
                            } else {
                                event.accepted = false
                            }
                        }
                    }
                }

                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    ScrollEdgeHairline {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        z: 1
                        flickable: spaceListView
                        darkMode: window.darkMode
                        baseColor: window.palette.windowText
                    }

                    // Empty states.
                    Column {
                        visible: window.visibleSpaces.length === 0
                        anchors.centerIn: parent
                        width: Math.min(parent.width - 48, 260)
                        spacing: 6

                        Label {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: window.spaceList.length === 0 ? qsTr("No Spaces yet") : qsTr("No matching Spaces")
                            font.pixelSize: 13
                            font.weight: Font.Medium
                            color: Qt.alpha(window.palette.windowText, 0.75)
                        }
                        Label {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            visible: window.spaceList.length === 0
                            text: qsTr("Create a new Space or open an existing folder of notes.")
                            wrapMode: Text.WordWrap
                            font.pixelSize: 12
                            color: Qt.alpha(window.palette.windowText, 0.5)
                        }
                    }

                    ListView {
                        id: spaceListView
                        anchors.fill: parent
                        visible: window.visibleSpaces.length > 0
                        clip: true
                        focus: !filterField.visible
                        topMargin: 4
                        bottomMargin: 12
                        boundsBehavior: Flickable.StopAtBounds
                        keyNavigationEnabled: true
                        highlightFollowsCurrentItem: false
                        currentIndex: -1
                        model: window.visibleSpaces

                        Keys.onReturnPressed: window.openSpaceAt(currentIndex)
                        Keys.onEnterPressed: window.openSpaceAt(currentIndex)

                        SpanInspector { id: listOverscrollInspector }
                        Component.onCompleted: listOverscrollInspector.installOverscrollFilter(spaceListView)

                        ScrollBar.vertical: OverlayScrollBar {
                            policy: spaceListView.contentHeight + spaceListView.topMargin + spaceListView.bottomMargin > spaceListView.height + 0.5
                                ? ScrollBar.AsNeeded
                                : ScrollBar.AlwaysOff
                        }

                        delegate: Item {
                            id: spaceRow
                            required property int index
                            required property var modelData

                            readonly property var space: modelData
                            readonly property bool isCurrent: ListView.isCurrentItem
                            readonly property bool isContextOpen: spaceContextMenu.visible
                                && window.contextSpace && window.contextSpace.url === space.url

                            width: spaceListView.width
                            height: 50

                            Accessible.role: Accessible.ListItem
                            Accessible.name: space.missing
                                ? qsTr("%1, missing").arg(space.name)
                                : qsTr("%1, %2").arg(space.name).arg(space.path)
                            Accessible.onPressAction: window.openSpace(space)

                            HoverHandler { id: rowHover }

                            ContextMenu.onRequested: function(position) {
                                window.openContextMenu(spaceRow.space, spaceRow, position)
                            }

                            Rectangle {
                                id: rowCard
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 10
                                anchors.bottomMargin: 2
                                radius: 8
                                antialiasing: true
                                color: {
                                    if (rowMouse.containsPress)
                                        return Qt.alpha(window.palette.windowText, AppearanceSettings.pressedBackgroundOpacity)
                                    if (rowHover.hovered || spaceRow.isContextOpen
                                            || (spaceRow.isCurrent && spaceListView.activeFocus))
                                        return Qt.alpha(window.palette.windowText, AppearanceSettings.hoverBackgroundOpacity)
                                    return "transparent"
                                }
                                border.width: spaceRow.isContextOpen
                                    ? 1.5
                                    : (spaceRow.isCurrent && (spaceListView.activeFocus || filterField.activeFocus) ? 1 : 0)
                                border.color: spaceRow.isContextOpen ? window.palette.highlight : selectionColors.border

                                Behavior on color {
                                    ColorAnimation { duration: 110; easing.type: Easing.OutCubic }
                                }
                            }

                            MouseArea {
                                id: rowMouse
                                anchors.fill: rowCard
                                acceptedButtons: Qt.LeftButton
                                cursorShape: Qt.PointingHandCursor
                                onClicked: function(mouse) {
                                    if (Qt.platform.os === "osx" && (mouse.modifiers & Qt.MetaModifier)) {
                                        window.openContextMenu(spaceRow.space, spaceRow, Qt.point(mouse.x + 10, mouse.y))
                                        return
                                    }
                                    spaceListView.currentIndex = spaceRow.index
                                    window.openSpace(spaceRow.space)
                                }
                            }

                            RowLayout {
                                anchors.fill: rowCard
                                anchors.leftMargin: 12
                                anchors.rightMargin: 12
                                spacing: 10

                                SpaceLogo {
                                    Layout.alignment: Qt.AlignVCenter
                                    size: 26
                                    cornerRadius: 7
                                    iconKind: spaceRow.space.iconKind || ""
                                    iconValue: spaceRow.space.iconValue || ""
                                    spaceName: spaceRow.space.name || ""
                                    missing: !!spaceRow.space.missing
                                    darkMode: window.darkMode
                                    accentColor: window.palette.highlight
                                    foregroundColor: window.palette.windowText
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    Layout.alignment: Qt.AlignVCenter
                                    spacing: 2

                                    Label {
                                        Layout.fillWidth: true
                                        text: spaceRow.space.name
                                        textFormat: Text.PlainText
                                        font.pixelSize: 13
                                        font.weight: Font.Medium
                                        elide: Text.ElideRight
                                        color: Qt.alpha(window.palette.windowText, spaceRow.space.missing ? 0.5 : 1)
                                    }
                                    Label {
                                        Layout.fillWidth: true
                                        text: spaceRow.space.missing
                                            ? qsTr("Folder not found — click to locate")
                                            : spaceRow.space.parentPath
                                        textFormat: Text.PlainText
                                        font.pixelSize: 11
                                        elide: Text.ElideMiddle
                                        color: spaceRow.space.missing
                                            ? "#d97706"
                                            : Qt.alpha(window.palette.windowText, 0.5)
                                    }
                                }

                                Label {
                                    Layout.alignment: Qt.AlignVCenter
                                    text: spaceRow.space.pinned
                                        ? qsTr("Pinned")
                                        : window.relativeTime(spaceRow.space.lastOpenedMs)
                                    textFormat: Text.PlainText
                                    font.pixelSize: 11
                                    font.weight: spaceRow.space.pinned ? Font.Medium : Font.Normal
                                    color: spaceRow.space.pinned
                                        ? window.palette.highlight
                                        : Qt.alpha(window.palette.windowText, 0.45)
                                }
                            }
                        }
                    }
                }
            }
        }

        Component.onCompleted: {
            if (filterField.visible)
                filterField.forceActiveFocus()
            else
                spaceListView.forceActiveFocus()
        }
    }
}

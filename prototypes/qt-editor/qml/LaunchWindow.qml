pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs as NativeDialogs
import QtQuick.Layouts
import Notes.Editor

ApplicationWindow {
    id: window
    width: 460
    height: 360
    minimumWidth: 380
    minimumHeight: 300
    visible: false
    color: Qt.alpha(palette.window, AppearanceSettings.backgroundOpacity)
    opacity: AppearanceSettings.windowOpacity / 100
    title: qsTr("Notes")

    property bool closedNotified: false
    property var windowMenuEntries: []

    signal folderSelected(url folderUrl)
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
        errorDialog.text = message
        errorDialog.open()
    }

    readonly property bool modalBlocked: errorDialog.visible || helpDialogs.anyOpened

    Component.onCompleted: {
        AppearanceSettings.watchWindow(window)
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

            MenuItem {
                visible: Qt.platform.os !== "osx"
                action: Action {
                    text: qsTr("Settings…")
                    shortcut: "Ctrl+,"
                    enabled: Qt.platform.os !== "osx" && window.active && !window.modalBlocked
                    onTriggered: AppearanceSettings.requestOpen()
                }
            }

            Action {
                text: qsTr("New &Window")
                shortcut: StandardKey.New
                enabled: false
            }
            Action {
                text: qsTr("Open &Launch Window…")
                shortcut: "Ctrl+Shift+N"
                enabled: window.active && !window.modalBlocked
                onTriggered: window.raiseAndActivate()
            }
            MenuSeparator {}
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
            onAboutRequested: helpDialogs.openAbout()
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

    NativeDialogs.FolderDialog {
        id: folderDialog
        title: qsTr("Open Notes Folder")
        onAccepted: window.folderSelected(selectedFolder)
    }

    NativeDialogs.MessageDialog {
        id: errorDialog
        buttons: NativeDialogs.MessageDialog.Ok
    }

    Item {
        anchors.fill: parent
        focus: true

        Keys.onEscapePressed: window.close()

        ColumnLayout {
            anchors.centerIn: parent
            width: Math.min(parent.width - 64, 320)
            spacing: 20

            // Minimal document mark matching the AppKit launch screen's note glyph.
            Item {
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: 72
                Layout.preferredHeight: 84

                Rectangle {
                    anchors.fill: parent
                    radius: 10
                    color: Qt.alpha(window.palette.windowText, 0.06)
                    border.width: 2
                    border.color: Qt.alpha(window.palette.windowText, 0.35)

                    Column {
                        anchors.fill: parent
                        anchors.margins: 14
                        spacing: 9

                        Rectangle {
                            width: parent.width * 0.65
                            height: 4
                            radius: 2
                            color: Qt.alpha(window.palette.windowText, 0.55)
                        }
                        Rectangle {
                            width: parent.width
                            height: 3
                            radius: 1.5
                            color: Qt.alpha(window.palette.windowText, 0.32)
                        }
                        Rectangle {
                            width: parent.width * 0.88
                            height: 3
                            radius: 1.5
                            color: Qt.alpha(window.palette.windowText, 0.32)
                        }
                        Rectangle {
                            width: parent.width * 0.72
                            height: 3
                            radius: 1.5
                            color: Qt.alpha(window.palette.windowText, 0.32)
                        }
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6

                Label {
                    Layout.alignment: Qt.AlignHCenter
                    text: qsTr("Notes")
                    font.pixelSize: 22
                    font.bold: true
                }

                Label {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: qsTr("Choose a folder to open in a new window.")
                    color: Qt.alpha(window.palette.windowText, 0.65)
                    wrapMode: Text.WordWrap
                }
            }

            Button {
                id: openFolderButton
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: 220
                Layout.preferredHeight: 38
                text: qsTr("Open Folder…")
                highlighted: true
                focus: true
                onClicked: folderDialog.open()
            }
        }
    }
}

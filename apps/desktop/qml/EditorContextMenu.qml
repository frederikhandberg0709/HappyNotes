import QtQuick
import QtQuick.Controls

Menu {
    id: root

    required property TextEdit target
    property bool canUndo: target ? target.canUndo : false
    property bool canRedo: target ? target.canRedo : false
    property bool canPasteMedia: false
    property bool allowListActions: false
    property var copySelection: null
    property var pasteAction: null

    signal undoTriggered()
    signal redoTriggered()
    signal boldTriggered()
    signal italicTriggered()
    signal bulletListTriggered()
    signal numberedListTriggered()
    signal checklistTriggered()
    signal toggleCheckboxTriggered()
    signal codeBlockTriggered()

    // Use the operating system's native context menu (NSMenu on macOS, Win32 menu
    // on Windows, native GTK3 menu on Linux). Qt falls back automatically when a
    // platform plugin does not provide a native QPlatformMenu.
    popupType: Popup.Native

    readonly property bool hasSelection: target !== null && target.selectedText.length > 0
    readonly property bool editable: target !== null && !target.readOnly && !target.inputMethodComposing

    MenuItem {
        text: qsTr("&Undo")
        enabled: root.editable && root.canUndo
        onTriggered: root.undoTriggered()
    }
    MenuItem {
        text: qsTr("&Redo")
        enabled: root.editable && root.canRedo
        onTriggered: root.redoTriggered()
    }

    MenuSeparator {}

    MenuItem {
        text: qsTr("Cu&t")
        enabled: root.editable && root.hasSelection
        onTriggered: root.target.cut()
    }
    MenuItem {
        text: qsTr("&Copy")
        enabled: root.hasSelection
        onTriggered: root.copySelection ? root.copySelection() : root.target.copy()
    }
    MenuItem {
        text: qsTr("&Paste")
        enabled: root.editable && (root.target.canPaste || root.canPasteMedia)
        onTriggered: root.pasteAction ? root.pasteAction() : root.target.paste()
    }
    MenuItem {
        text: qsTr("&Delete")
        enabled: root.editable && root.hasSelection
        onTriggered: root.target.remove(root.target.selectionStart, root.target.selectionEnd)
    }

    MenuSeparator {}

    MenuItem {
        text: qsTr("Select &All")
        enabled: root.target !== null && root.target.length > 0
        onTriggered: root.target.selectAll()
    }

    MenuSeparator {}

    Menu {
        title: qsTr("F&ormat")
        enabled: root.editable

        MenuItem {
            text: qsTr("&Bold")
            enabled: root.editable
            onTriggered: root.boldTriggered()
        }
        MenuItem {
            text: qsTr("&Italic")
            enabled: root.editable
            onTriggered: root.italicTriggered()
        }
        MenuSeparator {
            visible: root.allowListActions
        }
        MenuItem {
            text: qsTr("Bulleted &List")
            visible: root.allowListActions
            enabled: root.editable && root.allowListActions
            onTriggered: root.bulletListTriggered()
        }
        MenuItem {
            text: qsTr("&Numbered List")
            visible: root.allowListActions
            enabled: root.editable && root.allowListActions
            onTriggered: root.numberedListTriggered()
        }
        MenuItem {
            text: qsTr("&Checklist")
            visible: root.allowListActions
            enabled: root.editable && root.allowListActions
            onTriggered: root.checklistTriggered()
        }
        MenuItem {
            text: qsTr("Toggle Check&box")
            visible: root.allowListActions
            enabled: root.editable && root.allowListActions
            onTriggered: root.toggleCheckboxTriggered()
        }
        MenuSeparator {
            visible: root.allowListActions
        }
        MenuItem {
            text: qsTr("Code &Block")
            visible: root.allowListActions
            enabled: root.editable && root.allowListActions
            onTriggered: root.codeBlockTriggered()
        }
    }
}

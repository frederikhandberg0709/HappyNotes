pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root
    visible: false

    property var parentWindow: null
    readonly property bool isMac: Qt.platform.os === "osx"
    readonly property string cmdKey: isMac ? "⌘" : "Ctrl+"
    readonly property string altKey: isMac ? "⌥" : "Alt+"
    readonly property string shiftKey: isMac ? "⇧" : "Shift+"
    readonly property bool anyOpened:
        shortcutsDialog.opened || markdownDialog.opened || aboutDialog.opened

    function openKeyboardShortcuts() {
        markdownDialog.close()
        aboutDialog.close()
        shortcutsDialog.open()
    }

    function openMarkdownReference() {
        shortcutsDialog.close()
        aboutDialog.close()
        markdownDialog.open()
    }

    function openAbout() {
        shortcutsDialog.close()
        markdownDialog.close()
        aboutDialog.open()
    }

    readonly property var shortcutSections: [
        {
            heading: qsTr("Files & Windows"),
            rows: [
                { label: qsTr("New Window"), keys: cmdKey + "N" },
                { label: qsTr("Open Launch Window"), keys: shiftKey + cmdKey + "N" },
                { label: qsTr("New Tab"), keys: cmdKey + "T" },
                { label: qsTr("Open Quickly"), keys: cmdKey + "K" },
                { label: qsTr("Open File"), keys: cmdKey + "O" },
                { label: qsTr("Open Folder"), keys: shiftKey + cmdKey + "O" },
                { label: qsTr("Save"), keys: cmdKey + "S" },
                { label: qsTr("Save As"), keys: shiftKey + cmdKey + "S" },
                { label: qsTr("Close Tab"), keys: cmdKey + "W" },
                { label: qsTr("Close Window"), keys: shiftKey + cmdKey + "W" },
                { label: qsTr("Minimize Window"), keys: cmdKey + "M" }
            ]
        },
        {
            heading: qsTr("Tabs"),
            rows: [
                { label: qsTr("Select Home"), keys: cmdKey + "1" },
                { label: qsTr("Select Tab 1–8"), keys: cmdKey + "2–9" },
                { label: qsTr("Previous / Next Tab"), keys: altKey + cmdKey + "← / →" },
                { label: qsTr("Back / Forward"), keys: isMac ? cmdKey + "[ / " + cmdKey + "]" : altKey + "← / " + altKey + "→" }
            ]
        },
        {
            heading: qsTr("Formatting & Lists"),
            rows: [
                { label: qsTr("Bold"), keys: cmdKey + "B" },
                { label: qsTr("Italic"), keys: cmdKey + "I" },
                { label: qsTr("Bulleted List"), keys: shiftKey + cmdKey + "8" },
                { label: qsTr("Numbered List"), keys: shiftKey + cmdKey + "7" },
                { label: qsTr("Checklist"), keys: shiftKey + cmdKey + "9" },
                { label: qsTr("Toggle Checkbox"), keys: cmdKey + "L" },
                { label: qsTr("Insert Code Block"), keys: altKey + cmdKey + "C" },
                { label: qsTr("Indent / Outdent List or Code"), keys: "Tab / " + shiftKey + "Tab" }
            ]
        },
        {
            heading: qsTr("Editing & Tables"),
            rows: [
                { label: qsTr("Find in Document"), keys: cmdKey + "F" },
                { label: qsTr("Find & Replace"), keys: isMac ? altKey + cmdKey + "F" : cmdKey + "H" },
                { label: qsTr("Global Search"), keys: shiftKey + cmdKey + "F" },
                { label: qsTr("Toggle Attachments Panel"), keys: shiftKey + cmdKey + "A" },
                { label: qsTr("Toggle Outline Panel"), keys: altKey + cmdKey + "O" },
                { label: qsTr("Insert Table"), keys: altKey + cmdKey + "T" },
                { label: qsTr("Insert Line Below"), keys: cmdKey + "Enter" },
                { label: qsTr("Insert Line Above"), keys: shiftKey + cmdKey + "Enter" },
                { label: qsTr("Move Paragraph Up / Down"), keys: altKey + "↑ / ↓" },
                { label: qsTr("Duplicate Paragraph Up / Down"), keys: altKey + cmdKey + "↑ / ↓" },
                { label: qsTr("Unfocus Editor"), keys: "Esc" }
            ]
        }
    ]

    readonly property var markdownRows: [
        { syntax: "# Heading", description: qsTr("Headings (# through ######)") },
        { syntax: "**bold**", description: qsTr("Bold text") },
        { syntax: "*italic*", description: qsTr("Italic text") },
        { syntax: "==highlight==", description: qsTr("Highlighted text") },
        { syntax: "~~strikethrough~~", description: qsTr("Strikethrough text") },
        { syntax: "[label](https://…)", description: qsTr("Inline links & autolinks") },
        { syntax: "- item / 1. item", description: qsTr("Bulleted and numbered lists") },
        { syntax: "- [ ] task", description: qsTr("Interactive checklist") },
        { syntax: "![alt](image.png)", description: qsTr("Inline image or video embed") },
        { syntax: "![[media.png|300]]", description: qsTr("Wiki-style media embed with optional width") },
        { syntax: "| A | B |", description: qsTr("Interactive GFM table") },
        { syntax: "```rust … ```", description: qsTr("Syntax-highlighted code block with language picker") }
    ]

    Dialog {
        id: shortcutsDialog
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(460, Math.max(300, (root.parentWindow ? root.parentWindow.width : 460) - 48))
        height: Math.min(440, Math.max(240, (root.parentWindow ? root.parentWindow.height : 360) - 48))
        title: qsTr("Keyboard Shortcuts")
        modal: true
        focus: true
        standardButtons: Dialog.Close
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        ScrollView {
            anchors.fill: parent
            clip: true
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

            ColumnLayout {
                width: shortcutsDialog.availableWidth
                spacing: 14

                Repeater {
                    model: root.shortcutSections

                    delegate: ColumnLayout {
                        id: sectionDelegate
                        required property var modelData
                        Layout.fillWidth: true
                        spacing: 6

                        Label {
                            text: sectionDelegate.modelData.heading
                            font.bold: true
                            font.pixelSize: 12
                            opacity: 0.72
                        }

                        Repeater {
                            model: sectionDelegate.modelData.rows

                            delegate: RowLayout {
                                id: shortcutRow
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: 12

                                Label {
                                    Layout.fillWidth: true
                                    text: shortcutRow.modelData.label
                                    elide: Text.ElideRight
                                }

                                Label {
                                    text: shortcutRow.modelData.keys
                                    font.family: Qt.platform.os === "osx" ? "SF Mono" : "monospace"
                                    font.pixelSize: 12
                                    opacity: 0.78
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    Dialog {
        id: markdownDialog
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(480, Math.max(300, (root.parentWindow ? root.parentWindow.width : 460) - 48))
        height: Math.min(400, Math.max(240, (root.parentWindow ? root.parentWindow.height : 360) - 48))
        title: qsTr("Markdown Reference")
        modal: true
        focus: true
        standardButtons: Dialog.Close
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        ScrollView {
            anchors.fill: parent
            clip: true
            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

            ColumnLayout {
                width: markdownDialog.availableWidth
                spacing: 8

                Label {
                    Layout.fillWidth: true
                    text: qsTr("Syntax hides automatically until the caret enters a span or selects across it.")
                    wrapMode: Text.WordWrap
                    opacity: 0.75
                    font.pixelSize: 12
                }

                Repeater {
                    model: root.markdownRows

                    delegate: RowLayout {
                        id: markdownRow
                        required property var modelData
                        Layout.fillWidth: true
                        spacing: 12

                        Label {
                            Layout.preferredWidth: 165
                            text: markdownRow.modelData.syntax
                            font.family: Qt.platform.os === "osx" ? "SF Mono" : "monospace"
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: markdownRow.modelData.description
                            wrapMode: Text.WordWrap
                            opacity: 0.85
                        }
                    }
                }
            }
        }
    }

    Dialog {
        id: aboutDialog
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(360, Math.max(280, (root.parentWindow ? root.parentWindow.width : 400) - 48))
        title: qsTr("About Notes")
        modal: true
        focus: true
        standardButtons: Dialog.Close
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        ColumnLayout {
            width: aboutDialog.availableWidth
            spacing: 8

            Label {
                Layout.fillWidth: true
                text: qsTr("Notes")
                font.bold: true
                font.pixelSize: 16
            }
            Label {
                Layout.fillWidth: true
                text: qsTr("Version 0.1.0")
                opacity: 0.72
                font.pixelSize: 12
            }
            Label {
                Layout.fillWidth: true
                text: qsTr("Local-first cross-platform Markdown notes editor built with Rust and Qt Quick.")
                wrapMode: Text.WordWrap
            }
        }
    }
}

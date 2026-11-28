import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Pane {
    id: sidebar

    property string folderName
    property var notes: []
    property string activeNote
    signal noteRequested(string noteUrl)

    function focusNotes() {
        if (notes.length)
            noteList.forceActiveFocus()
    }

    function syncCurrentIndex() {
        const index = notes.findIndex(note => note.url === activeNote)
        noteList.currentIndex = notes.length ? Math.max(0, index) : -1
    }

    onNotesChanged: Qt.callLater(syncCurrentIndex)
    onActiveNoteChanged: Qt.callLater(syncCurrentIndex)

    contentItem: ColumnLayout {
        spacing: 8

        Label {
            Layout.fillWidth: true
            text: sidebar.folderName
            textFormat: Text.PlainText
            font.bold: true
            elide: Text.ElideRight
        }

        Label {
            Layout.fillWidth: true
            visible: !sidebar.notes.length
            text: qsTr("No Markdown files in this folder.")
            wrapMode: Text.WordWrap
        }

        ListView {
            id: noteList
            Layout.fillWidth: true
            Layout.fillHeight: true
            activeFocusOnTab: sidebar.notes.length > 0
            keyNavigationEnabled: true
            Accessible.name: qsTr("Markdown notes")
            clip: true
            model: sidebar.notes

            ScrollBar.vertical: ScrollBar {}

            function openCurrentNote() {
                if (currentIndex >= 0)
                    sidebar.noteRequested(sidebar.notes[currentIndex].url)
            }

            Keys.onReturnPressed: openCurrentNote()
            Keys.onEnterPressed: openCurrentNote()

            delegate: ItemDelegate {
                required property var modelData
                readonly property bool opened: modelData.url === sidebar.activeNote

                width: ListView.view.width
                text: modelData.name
                font.bold: opened
                highlighted: opened || (noteList.activeFocus && ListView.isCurrentItem)
                Accessible.selected: opened
                activeFocusOnTab: false
                ToolTip.visible: hovered && implicitContentWidth > availableWidth
                ToolTip.text: text
                onClicked: sidebar.noteRequested(modelData.url)
            }
        }
    }
}

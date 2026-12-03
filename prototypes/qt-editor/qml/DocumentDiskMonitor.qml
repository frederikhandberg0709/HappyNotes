import QtQuick
import Notes.Editor

DocumentWatcher {
    required property string fileName
    required property bool modified
    required property bool reloadBlocked
    required property var diskChanged
    required property var hasLocalEdits
    required property var reloadFromDisk

    enum State { Current, Conflict, Unavailable }
    property int state: DocumentDiskMonitor.Current
    property bool reloadPending: false
    readonly property string warning: {
        if (state === DocumentDiskMonitor.Conflict)
            return qsTr("“%1” changed on disk. Your unsaved edits are still open.").arg(fileName)
        if (state === DocumentDiskMonitor.Unavailable)
            return qsTr("“%1” could not be reloaded. You’re viewing the last available version.").arg(fileName)
        return ""
    }

    onChanged: check()
    onFileUrlChanged: {
        state = DocumentDiskMonitor.Current
        reloadPending = false
    }
    onReloadBlockedChanged: if (!reloadBlocked && reloadPending) Qt.callLater(check)
    onModifiedChanged: if (state !== DocumentDiskMonitor.Current) Qt.callLater(check)

    function check() {
        reloadPending = false
        if (!fileUrl.length || !diskChanged()) {
            state = DocumentDiskMonitor.Current
        } else if (hasLocalEdits()) {
            state = DocumentDiskMonitor.Conflict
        } else if (reloadBlocked) {
            reloadPending = true
        } else {
            state = reloadFromDisk() ? DocumentDiskMonitor.Current : DocumentDiskMonitor.Unavailable
        }
    }
}

import QtQuick
import Notes.Editor

Timer {
    required property bool pending
    required property bool paused
    required property var writeDocument
    readonly property bool enabled: GeneralSettings.autoSave
    readonly property bool ready: enabled && pending && !paused
    property bool failed: false
    property bool reportedError: false

    interval: 600
    onTriggered: flush(true)

    onReadyChanged: {
        if (ready && !failed)
            restart()
        else
            stop()
    }

    onPendingChanged: {
        if (!pending) {
            failed = false
            reportedError = false
        }
    }

    onEnabledChanged: if (enabled) documentEdited()

    function documentEdited() {
        failed = false
        if (ready)
            restart()
    }

    function flush(interactive = false) {
        if (!ready)
            return
        stop()
        const showError = interactive && !reportedError
        failed = !writeDocument(showError)
        if (failed && showError)
            reportedError = true
    }
}

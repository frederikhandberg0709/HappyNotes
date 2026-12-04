pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Templates as T
import Notes.Editor

FocusScope {
    id: bar

    property bool opened: false
    property bool docked: false
    property bool showHeader: true
    property bool replaceExpanded: false
    property bool readOnly: false
    property bool darkMode: false
    property color surfaceColor: palette.base
    property color inkColor: palette.text
    property color accentColor: palette.highlight
    property var tooltipHost: null
    property Item dragCoordinateSpace: null
    property string tooltipKeyPrefix: "button:search:"
    property bool tooltipsEnabled: true

    property string query: ""
    property string replacement: ""
    property bool caseSensitive: false
    property bool wholeWord: false
    property bool useRegex: false

    property int matchCount: 0
    property int activeIndex: -1
    property string regexError: ""
    property bool syncingExternal: false

    readonly property bool showReplaceRow: !readOnly && replaceExpanded
    readonly property bool hasQuery: query.length > 0
    readonly property bool hasRegexError: regexError.length > 0
    readonly property bool hasMatches: matchCount > 0 && !hasRegexError
    readonly property bool hasNoResults: hasQuery && !hasRegexError && matchCount === 0
    readonly property string replaceShortcut: Qt.platform.os === "osx" ? "Ctrl+Alt+F" : "Ctrl+H"
    readonly property string replaceAllShortcut: Qt.platform.os === "osx" ? "Ctrl+Return" : "Ctrl+Alt+Return"
    readonly property real floatingWidth: 420
    readonly property real floatingHeight: floatingCardContent.implicitHeight + 16

    signal searchParametersEdited(string query, bool caseSensitive, bool wholeWord, bool useRegex)
    signal replacementEdited(string replacement)
    signal replaceExpandedToggled(bool expanded)
    signal findNextRequested()
    signal findPreviousRequested()
    signal replaceRequested()
    signal replaceAllRequested()
    signal closeRequested()
    signal undoRequested()
    signal redoRequested()
    signal raised()
    signal dragStarted(bool fromDocked, real targetX, real targetY)
    signal dragMoved(real targetX, real targetY, real sceneX, real sceneY)
    signal dragFinished(bool canceled)
    signal dockRequested()
    signal undockRequested()

    implicitWidth: docked ? 260 : floatingWidth
    implicitHeight: docked ? dockedCardContent.implicitHeight + 16 : floatingHeight

    onQueryChanged: {
        syncingExternal = true
        if (floatingSearchField.text !== query)
            floatingSearchField.text = query
        if (dockedSearchField.text !== query)
            dockedSearchField.text = query
        syncingExternal = false
    }

    onReplacementChanged: {
        syncingExternal = true
        if (floatingReplaceField.text !== replacement)
            floatingReplaceField.text = replacement
        if (dockedReplaceField.text !== replacement)
            dockedReplaceField.text = replacement
        syncingExternal = false
    }

    onReadOnlyChanged: {
        if (readOnly && (floatingReplaceField.activeFocus || dockedReplaceField.activeFocus) && opened)
            focusSearchInput()
    }

    function activeSearchField() {
        return docked ? dockedSearchField : floatingSearchField
    }

    function activeReplaceField() {
        return docked ? dockedReplaceField : floatingReplaceField
    }

    function focusSearchInput() {
        Qt.callLater(function() {
            if (!bar.visible)
                return
            const field = activeSearchField()
            field.forceActiveFocus()
            field.selectAll()
        })
    }

    function focusReplaceInput() {
        if (readOnly)
            return
        if (!replaceExpanded)
            replaceExpandedToggled(true)
        Qt.callLater(function() {
            if (!bar.visible || bar.readOnly)
                return
            const field = activeReplaceField()
            field.forceActiveFocus()
            field.selectAll()
        })
    }

    function emitQueryEdit(text) {
        if (syncingExternal)
            return
        searchParametersEdited(text, caseSensitive, wholeWord, useRegex)
    }

    function emitOptionToggle(nextCase, nextWord, nextRegex) {
        searchParametersEdited(query, nextCase, nextWord, nextRegex)
    }

    function handleSearchKey(event, field) {
        if (field.inputMethodComposing)
            return
        const mods = event.modifiers & ~Qt.KeypadModifier
        if (event.key === Qt.Key_Escape && mods === Qt.NoModifier) {
            event.accepted = true
            bar.closeRequested()
        } else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                && mods === Qt.NoModifier) {
            event.accepted = true
            bar.findNextRequested()
        } else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                && mods === Qt.ShiftModifier) {
            event.accepted = true
            bar.findPreviousRequested()
        } else if (event.key === Qt.Key_Down && mods === Qt.NoModifier) {
            event.accepted = true
            bar.findNextRequested()
        } else if (event.key === Qt.Key_Up && mods === Qt.NoModifier) {
            event.accepted = true
            bar.findPreviousRequested()
        } else if (event.key === Qt.Key_Tab && mods === Qt.NoModifier && bar.showReplaceRow) {
            event.accepted = true
            const rf = bar.activeReplaceField()
            rf.forceActiveFocus()
            rf.selectAll()
        }
    }

    function handleReplaceKey(event, field) {
        if (field.inputMethodComposing)
            return
        const mods = event.modifiers & ~Qt.KeypadModifier
        if (event.key === Qt.Key_Escape && mods === Qt.NoModifier) {
            event.accepted = true
            bar.closeRequested()
        } else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                && mods === Qt.NoModifier) {
            event.accepted = true
            if (bar.hasMatches)
                bar.replaceRequested()
        } else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                && (mods === Qt.ControlModifier || mods === (Qt.ControlModifier | Qt.AltModifier))) {
            event.accepted = true
            if (bar.hasMatches)
                bar.replaceAllRequested()
        } else if (event.key === Qt.Key_Backtab
                || (event.key === Qt.Key_Tab && mods === Qt.ShiftModifier)) {
            event.accepted = true
            const sf = bar.activeSearchField()
            sf.forceActiveFocus()
            sf.selectAll()
        }
    }

    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape && (event.modifiers & ~Qt.KeypadModifier) === Qt.NoModifier) {
            event.accepted = true
            closeRequested()
            return
        }
        const inField = floatingSearchField.activeFocus || floatingReplaceField.activeFocus
            || dockedSearchField.activeFocus || dockedReplaceField.activeFocus
        if (!inField) {
            if (event.matches(StandardKey.Undo)) {
                event.accepted = true
                undoRequested()
            } else if (event.matches(StandardKey.Redo)) {
                event.accepted = true
                redoRequested()
            }
        }
    }

    Menu {
        id: headerContextMenu
        popupType: Popup.Native

        MenuItem {
            text: bar.docked ? qsTr("Float Panel") : qsTr("Dock to Right Sidebar")
            onTriggered: {
                if (bar.docked)
                    bar.undockRequested()
                else
                    bar.dockRequested()
            }
        }
        MenuSeparator {}
        MenuItem {
            text: qsTr("Close Search")
            onTriggered: bar.closeRequested()
        }
    }

    // Floating card backdrop + soft drop shadow (hidden when docked in right sidebar).
    Rectangle {
        id: cardBackdrop
        anchors.fill: parent
        visible: !bar.docked
        radius: 10
        color: bar.darkMode
            ? Qt.tint(bar.palette.window, Qt.alpha("#ffffff", 0.06))
            : bar.surfaceColor
        border.width: 1
        border.color: Qt.alpha(bar.inkColor, bar.darkMode ? 0.16 : 0.14)
        antialiasing: true
    }

    MultiEffect {
        anchors.fill: cardBackdrop
        source: cardBackdrop
        visible: !bar.docked && bar.visible
        autoPaddingEnabled: true
        shadowEnabled: true
        shadowColor: Qt.alpha("#000000", bar.darkMode ? 0.42 : 0.16)
        shadowOpacity: 1.0
        shadowBlur: 0.7
        blurMax: 24
        shadowHorizontalOffset: 0
        shadowVerticalOffset: 5
        shadowScale: 1.0
    }

    // Consume pointer events inside the floating bar so clicks/scrolls don't pass through to the editor.
    MouseArea {
        anchors.fill: parent
        visible: !bar.docked
        acceptedButtons: Qt.AllButtons
        onPressed: function(mouse) {
            bar.raised()
            mouse.accepted = true
        }
        onWheel: function(wheel) { wheel.accepted = true }
    }

    // =========================================================================
    // Floating layout (compact card with slim draggable header)
    // =========================================================================
    ColumnLayout {
        id: floatingCardContent
        visible: !bar.docked
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: 8
        anchors.rightMargin: 8
        anchors.topMargin: 5
        anchors.bottomMargin: 8
        spacing: 5

        // Slim draggable header bar.
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 22

            DragHeaderArea {
                anchors.fill: parent
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 4
                anchors.rightMargin: 0
                spacing: 6

                GripDots {}

                Text {
                    text: bar.showReplaceRow ? qsTr("Find & Replace") : qsTr("Find")
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    color: Qt.alpha(bar.inkColor, 0.72)
                    Layout.alignment: Qt.AlignVCenter
                }

                Item { Layout.fillWidth: true }

                SearchIconButton {
                    id: floatCloseButton
                    Layout.preferredWidth: 22
                    Layout.preferredHeight: 22
                    tooltipId: "close"
                    tooltipShortcut: "Escape"
                    Accessible.name: qsTr("Close Search")
                    onClicked: bar.closeRequested()

                    Shape {
                        anchors.centerIn: parent
                        width: 9
                        height: 9
                        ShapePath {
                            fillColor: "transparent"
                            strokeColor: floatCloseButton.hovered
                                ? bar.inkColor
                                : Qt.alpha(bar.inkColor, 0.62)
                            strokeWidth: 1.45
                            capStyle: ShapePath.RoundCap
                            PathSvg { path: "M 1.8 1.8 L 7.2 7.2 M 7.2 1.8 L 1.8 7.2" }
                        }
                    }
                }
            }
        }

        // Row 1: Expand Replace toggle + Find input + match counter + Prev/Next.
        RowLayout {
            Layout.fillWidth: true
            spacing: 4

            SearchIconButton {
                id: replaceToggleButton
                visible: !bar.readOnly
                Layout.preferredWidth: 22
                Layout.preferredHeight: 28
                tooltipId: "toggleReplace"
                tooltipShortcut: bar.replaceShortcut
                Accessible.name: bar.replaceExpanded ? qsTr("Hide Replace") : qsTr("Show Replace")
                onClicked: {
                    const next = !bar.replaceExpanded
                    bar.replaceExpandedToggled(next)
                    if (next)
                        bar.focusReplaceInput()
                    else
                        bar.focusSearchInput()
                }

                Shape {
                    anchors.centerIn: parent
                    width: 10
                    height: 10
                    rotation: bar.replaceExpanded ? 90 : 0
                    Behavior on rotation {
                        NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                    }

                    ShapePath {
                        fillColor: "transparent"
                        strokeColor: replaceToggleButton.hovered
                            ? bar.inkColor
                            : Qt.alpha(bar.inkColor, 0.62)
                        strokeWidth: 1.5
                        capStyle: ShapePath.RoundCap
                        joinStyle: ShapePath.RoundJoin
                        PathSvg { path: "M 3.2 1.8 L 7.0 5.0 L 3.2 8.2" }
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.minimumWidth: 120
                Layout.preferredHeight: 28
                radius: 6
                antialiasing: true
                color: Qt.alpha(bar.inkColor, bar.darkMode ? 0.08 : 0.05)
                border.width: 1
                border.color: bar.hasRegexError
                    ? "#ef4444"
                    : (floatingSearchField.activeFocus
                        ? Qt.alpha(bar.accentColor, 0.72)
                        : Qt.alpha(bar.inkColor, bar.darkMode ? 0.14 : 0.12))

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 7
                    anchors.rightMargin: 3
                    spacing: 2

                    T.TextField {
                        id: floatingSearchField
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        placeholderText: qsTr("Find…")
                        font.pixelSize: 13
                        selectByMouse: true
                        leftPadding: 1
                        rightPadding: 2
                        topPadding: 0
                        bottomPadding: 0
                        verticalAlignment: TextInput.AlignVCenter
                        color: bar.inkColor
                        selectionColor: bar.accentColor
                        selectedTextColor: bar.palette.highlightedText
                        placeholderTextColor: Qt.alpha(bar.inkColor, 0.44)
                        Accessible.name: qsTr("Find in document")

                        onTextEdited: bar.emitQueryEdit(text)
                        onActiveFocusChanged: if (activeFocus) bar.raised()

                        Text {
                            visible: floatingSearchField.text.length === 0 && !floatingSearchField.preeditText
                            anchors.fill: parent
                            anchors.leftMargin: floatingSearchField.leftPadding
                            anchors.rightMargin: floatingSearchField.rightPadding
                            text: floatingSearchField.placeholderText
                            font: floatingSearchField.font
                            color: floatingSearchField.placeholderTextColor
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                        }

                        Keys.onPressed: function(event) { bar.handleSearchKey(event, floatingSearchField) }
                    }

                    OptionToggleButton {
                        label: "Aa"
                        active: bar.caseSensitive
                        tooltipId: "caseSensitive"
                        Accessible.name: qsTr("Case Sensitive")
                        onClicked: bar.emitOptionToggle(!bar.caseSensitive, bar.wholeWord, bar.useRegex)
                    }

                    OptionToggleButton {
                        label: "\\b"
                        mono: true
                        active: bar.wholeWord
                        tooltipId: "wholeWord"
                        Accessible.name: qsTr("Whole Word")
                        onClicked: bar.emitOptionToggle(bar.caseSensitive, !bar.wholeWord, bar.useRegex)
                    }

                    OptionToggleButton {
                        label: ".*"
                        mono: true
                        active: bar.useRegex
                        tooltipId: "useRegex"
                        Accessible.name: qsTr("Regular Expression")
                        onClicked: bar.emitOptionToggle(bar.caseSensitive, bar.wholeWord, !bar.useRegex)
                    }
                }
            }

            Text {
                visible: bar.hasQuery
                Layout.minimumWidth: visible ? Math.min(72, implicitWidth) : 0
                Layout.preferredWidth: visible ? Math.max(implicitWidth + 4, 48) : 0
                horizontalAlignment: Text.AlignRight
                verticalAlignment: Text.AlignVCenter
                textFormat: Text.PlainText
                font.pixelSize: 12
                font.weight: bar.hasNoResults || bar.hasRegexError ? Font.Medium : Font.Normal
                elide: Text.ElideRight
                text: bar.hasRegexError
                    ? qsTr("Invalid")
                    : (bar.matchCount === 0
                        ? qsTr("No results")
                        : qsTr("%1 of %2").arg(bar.activeIndex + 1).arg(bar.matchCount))
                color: bar.hasRegexError
                    ? "#ef4444"
                    : (bar.hasNoResults
                        ? Qt.alpha(bar.inkColor, 0.48)
                        : Qt.alpha(bar.inkColor, 0.68))
            }

            SearchIconButton {
                id: prevButton
                enabled: bar.hasMatches
                tooltipId: "prevMatch"
                tooltipShortcut: "Shift+Return"
                Accessible.name: qsTr("Previous Match")
                onClicked: bar.findPreviousRequested()

                Shape {
                    anchors.centerIn: parent
                    width: 12
                    height: 12
                    ShapePath {
                        fillColor: "transparent"
                        strokeColor: prevButton.enabled
                            ? (prevButton.hovered ? bar.inkColor : Qt.alpha(bar.inkColor, 0.74))
                            : Qt.alpha(bar.inkColor, 0.28)
                        strokeWidth: 1.5
                        capStyle: ShapePath.RoundCap
                        joinStyle: ShapePath.RoundJoin
                        PathSvg { path: "M 6 9.5 L 6 2.5 M 2.8 5.5 L 6 2.3 L 9.2 5.5" }
                    }
                }
            }

            SearchIconButton {
                id: nextButton
                enabled: bar.hasMatches
                tooltipId: "nextMatch"
                tooltipShortcut: "Return"
                Accessible.name: qsTr("Next Match")
                onClicked: bar.findNextRequested()

                Shape {
                    anchors.centerIn: parent
                    width: 12
                    height: 12
                    ShapePath {
                        fillColor: "transparent"
                        strokeColor: nextButton.enabled
                            ? (nextButton.hovered ? bar.inkColor : Qt.alpha(bar.inkColor, 0.74))
                            : Qt.alpha(bar.inkColor, 0.28)
                        strokeWidth: 1.5
                        capStyle: ShapePath.RoundCap
                        joinStyle: ShapePath.RoundJoin
                        PathSvg { path: "M 6 2.5 L 6 9.5 M 2.8 6.5 L 6 9.7 L 9.2 6.5" }
                    }
                }
            }
        }

        // Row 2: Replace input + Replace + Replace All.
        RowLayout {
            visible: bar.showReplaceRow
            Layout.fillWidth: true
            spacing: 4

            Item {
                Layout.preferredWidth: 22
                Layout.preferredHeight: 1
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.minimumWidth: 120
                Layout.preferredHeight: 28
                radius: 6
                antialiasing: true
                color: Qt.alpha(bar.inkColor, bar.darkMode ? 0.08 : 0.05)
                border.width: 1
                border.color: floatingReplaceField.activeFocus
                    ? Qt.alpha(bar.accentColor, 0.72)
                    : Qt.alpha(bar.inkColor, bar.darkMode ? 0.14 : 0.12)

                T.TextField {
                    id: floatingReplaceField
                    anchors.fill: parent
                    anchors.leftMargin: 7
                    anchors.rightMargin: 7
                    placeholderText: qsTr("Replace…")
                    font.pixelSize: 13
                    selectByMouse: true
                    leftPadding: 1
                    rightPadding: 1
                    topPadding: 0
                    bottomPadding: 0
                    verticalAlignment: TextInput.AlignVCenter
                    color: bar.inkColor
                    selectionColor: bar.accentColor
                    selectedTextColor: bar.palette.highlightedText
                    placeholderTextColor: Qt.alpha(bar.inkColor, 0.44)
                    Accessible.name: qsTr("Replace with")

                    onTextEdited: if (!bar.syncingExternal) bar.replacementEdited(text)
                    onActiveFocusChanged: if (activeFocus) bar.raised()

                    Text {
                        visible: floatingReplaceField.text.length === 0 && !floatingReplaceField.preeditText
                        anchors.fill: parent
                        anchors.leftMargin: floatingReplaceField.leftPadding
                        anchors.rightMargin: floatingReplaceField.rightPadding
                        text: floatingReplaceField.placeholderText
                        font: floatingReplaceField.font
                        color: floatingReplaceField.placeholderTextColor
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }

                    Keys.onPressed: function(event) { bar.handleReplaceKey(event, floatingReplaceField) }
                }
            }

            ActionPillButton {
                text: qsTr("Replace")
                enabled: bar.hasMatches
                tooltipId: "replaceOne"
                tooltipShortcut: "Return"
                Accessible.name: qsTr("Replace Match")
                onClicked: bar.replaceRequested()
            }

            ActionPillButton {
                text: qsTr("Replace All")
                enabled: bar.hasMatches
                tooltipId: "replaceAll"
                tooltipShortcut: bar.replaceAllShortcut
                Accessible.name: qsTr("Replace All Matches")
                onClicked: bar.replaceAllRequested()
            }
        }

        Text {
            visible: bar.hasRegexError
            Layout.fillWidth: true
            Layout.leftMargin: bar.readOnly ? 4 : 28
            Layout.rightMargin: 4
            text: bar.regexError
            textFormat: Text.PlainText
            font.pixelSize: 11
            color: "#ef4444"
            elide: Text.ElideRight
        }
    }

    // =========================================================================
    // Docked Right Sidebar layout (vertical, fits cleanly at narrow widths)
    // =========================================================================
    ColumnLayout {
        id: dockedCardContent
        visible: bar.docked
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: 0

        // Docked header (draggable left to undock back to floating).
        Item {
            visible: bar.showHeader
            Layout.fillWidth: true
            Layout.preferredHeight: 40

            DragHeaderArea {
                anchors.fill: parent
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 8
                spacing: 6

                GripDots {}

                Text {
                    text: qsTr("Document Search")
                    textFormat: Text.PlainText
                    font.pixelSize: 13
                    font.weight: Font.DemiBold
                    color: bar.inkColor
                    Layout.alignment: Qt.AlignVCenter
                }

                Item { Layout.fillWidth: true }

                SearchIconButton {
                    id: dockedCloseButton
                    Layout.preferredWidth: 26
                    Layout.preferredHeight: 26
                    tooltipId: "close-docked"
                    tooltipShortcut: "Escape"
                    Accessible.name: qsTr("Close Search")
                    onClicked: bar.closeRequested()

                    Shape {
                        anchors.centerIn: parent
                        width: 9
                        height: 9
                        ShapePath {
                            fillColor: "transparent"
                            strokeColor: dockedCloseButton.hovered
                                ? bar.inkColor
                                : Qt.alpha(bar.inkColor, 0.58)
                            strokeWidth: 1.45
                            capStyle: ShapePath.RoundCap
                            PathSvg { path: "M 1.5 1.5 L 7.5 7.5 M 7.5 1.5 L 1.5 7.5" }
                        }
                    }
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 10
            Layout.rightMargin: 10
            Layout.topMargin: bar.showHeader ? 2 : 10
            Layout.bottomMargin: 10
            spacing: 8

            // Full-width search input + inline Aa / \b / .* option toggles.
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 30
                radius: 7
                antialiasing: true
                color: Qt.alpha(bar.inkColor, bar.darkMode ? 0.08 : 0.055)
                border.width: 1
                border.color: bar.hasRegexError
                    ? "#ef4444"
                    : (dockedSearchField.activeFocus
                        ? Qt.alpha(bar.accentColor, 0.72)
                        : Qt.alpha(bar.inkColor, bar.darkMode ? 0.12 : 0.10))

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 4
                    spacing: 2

                    T.TextField {
                        id: dockedSearchField
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        placeholderText: qsTr("Find in document…")
                        font.pixelSize: 13
                        selectByMouse: true
                        leftPadding: 1
                        rightPadding: 2
                        topPadding: 0
                        bottomPadding: 0
                        verticalAlignment: TextInput.AlignVCenter
                        color: bar.inkColor
                        selectionColor: bar.accentColor
                        selectedTextColor: bar.palette.highlightedText
                        placeholderTextColor: Qt.alpha(bar.inkColor, 0.44)
                        Accessible.name: qsTr("Find in document")

                        onTextEdited: bar.emitQueryEdit(text)

                        Text {
                            visible: dockedSearchField.text.length === 0 && !dockedSearchField.preeditText
                            anchors.fill: parent
                            anchors.leftMargin: dockedSearchField.leftPadding
                            anchors.rightMargin: dockedSearchField.rightPadding
                            text: dockedSearchField.placeholderText
                            font: dockedSearchField.font
                            color: dockedSearchField.placeholderTextColor
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                        }

                        Keys.onPressed: function(event) { bar.handleSearchKey(event, dockedSearchField) }
                    }

                    OptionToggleButton {
                        label: "Aa"
                        active: bar.caseSensitive
                        tooltipId: "dockedCaseSensitive"
                        Accessible.name: qsTr("Case Sensitive")
                        onClicked: bar.emitOptionToggle(!bar.caseSensitive, bar.wholeWord, bar.useRegex)
                    }

                    OptionToggleButton {
                        label: "\\b"
                        mono: true
                        active: bar.wholeWord
                        tooltipId: "dockedWholeWord"
                        Accessible.name: qsTr("Whole Word")
                        onClicked: bar.emitOptionToggle(bar.caseSensitive, !bar.wholeWord, bar.useRegex)
                    }

                    OptionToggleButton {
                        label: ".*"
                        mono: true
                        active: bar.useRegex
                        tooltipId: "dockedUseRegex"
                        Accessible.name: qsTr("Regular Expression")
                        onClicked: bar.emitOptionToggle(bar.caseSensitive, bar.wholeWord, !bar.useRegex)
                    }
                }
            }

            // Match count + Previous / Next + Replace toggle row.
            RowLayout {
                Layout.fillWidth: true
                spacing: 4

                Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    font.weight: bar.hasNoResults || bar.hasRegexError ? Font.Medium : Font.Normal
                    elide: Text.ElideRight
                    text: {
                        if (!bar.hasQuery)
                            return qsTr("Type to search")
                        if (bar.hasRegexError)
                            return qsTr("Invalid regex")
                        if (bar.matchCount === 0)
                            return qsTr("No results")
                        return qsTr("%1 of %2 matches").arg(bar.activeIndex + 1).arg(bar.matchCount)
                    }
                    color: bar.hasRegexError
                        ? "#ef4444"
                        : (!bar.hasQuery || bar.hasNoResults
                            ? Qt.alpha(bar.inkColor, 0.48)
                            : Qt.alpha(bar.inkColor, 0.72))
                }

                SearchIconButton {
                    id: dockedPrevButton
                    enabled: bar.hasMatches
                    tooltipId: "dockedPrevMatch"
                    tooltipShortcut: "Shift+Return"
                    Accessible.name: qsTr("Previous Match")
                    onClicked: bar.findPreviousRequested()

                    Shape {
                        anchors.centerIn: parent
                        width: 12
                        height: 12
                        ShapePath {
                            fillColor: "transparent"
                            strokeColor: dockedPrevButton.enabled
                                ? (dockedPrevButton.hovered ? bar.inkColor : Qt.alpha(bar.inkColor, 0.74))
                                : Qt.alpha(bar.inkColor, 0.28)
                            strokeWidth: 1.5
                            capStyle: ShapePath.RoundCap
                            joinStyle: ShapePath.RoundJoin
                            PathSvg { path: "M 6 9.5 L 6 2.5 M 2.8 5.5 L 6 2.3 L 9.2 5.5" }
                        }
                    }
                }

                SearchIconButton {
                    id: dockedNextButton
                    enabled: bar.hasMatches
                    tooltipId: "dockedNextMatch"
                    tooltipShortcut: "Return"
                    Accessible.name: qsTr("Next Match")
                    onClicked: bar.findNextRequested()

                    Shape {
                        anchors.centerIn: parent
                        width: 12
                        height: 12
                        ShapePath {
                            fillColor: "transparent"
                            strokeColor: dockedNextButton.enabled
                                ? (dockedNextButton.hovered ? bar.inkColor : Qt.alpha(bar.inkColor, 0.74))
                                : Qt.alpha(bar.inkColor, 0.28)
                            strokeWidth: 1.5
                            capStyle: ShapePath.RoundCap
                            joinStyle: ShapePath.RoundJoin
                            PathSvg { path: "M 6 2.5 L 6 9.5 M 2.8 6.5 L 6 9.7 L 9.2 6.5" }
                        }
                    }
                }
            }

            // Replace section toggle + Replace input & actions.
            Rectangle {
                visible: !bar.readOnly
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: Qt.alpha(bar.inkColor, bar.darkMode ? 0.08 : 0.07)
            }

            Item {
                visible: !bar.readOnly
                Layout.fillWidth: true
                Layout.preferredHeight: 22

                RowLayout {
                    anchors.fill: parent
                    spacing: 5

                    Shape {
                        Layout.preferredWidth: 10
                        Layout.preferredHeight: 10
                        Layout.alignment: Qt.AlignVCenter
                        rotation: bar.replaceExpanded ? 90 : 0
                        Behavior on rotation {
                            NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                        }
                        ShapePath {
                            fillColor: "transparent"
                            strokeColor: Qt.alpha(bar.inkColor, dockedReplaceToggleMouse.containsMouse ? 0.9 : 0.58)
                            strokeWidth: 1.4
                            capStyle: ShapePath.RoundCap
                            joinStyle: ShapePath.RoundJoin
                            PathSvg { path: "M 3.2 1.8 L 7.0 5.0 L 3.2 8.2" }
                        }
                    }

                    Text {
                        text: qsTr("Replace")
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: Qt.alpha(bar.inkColor, dockedReplaceToggleMouse.containsMouse ? 0.92 : 0.68)
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Item { Layout.fillWidth: true }
                }

                MouseArea {
                    id: dockedReplaceToggleMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        const next = !bar.replaceExpanded
                        bar.replaceExpandedToggled(next)
                        if (next)
                            bar.focusReplaceInput()
                        else
                            bar.focusSearchInput()
                    }
                }
            }

            Rectangle {
                visible: bar.showReplaceRow
                Layout.fillWidth: true
                Layout.preferredHeight: 30
                radius: 7
                antialiasing: true
                color: Qt.alpha(bar.inkColor, bar.darkMode ? 0.08 : 0.055)
                border.width: 1
                border.color: dockedReplaceField.activeFocus
                    ? Qt.alpha(bar.accentColor, 0.72)
                    : Qt.alpha(bar.inkColor, bar.darkMode ? 0.12 : 0.10)

                T.TextField {
                    id: dockedReplaceField
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    placeholderText: qsTr("Replace with…")
                    font.pixelSize: 13
                    selectByMouse: true
                    leftPadding: 1
                    rightPadding: 1
                    topPadding: 0
                    bottomPadding: 0
                    verticalAlignment: TextInput.AlignVCenter
                    color: bar.inkColor
                    selectionColor: bar.accentColor
                    selectedTextColor: bar.palette.highlightedText
                    placeholderTextColor: Qt.alpha(bar.inkColor, 0.44)
                    Accessible.name: qsTr("Replace with")

                    onTextEdited: if (!bar.syncingExternal) bar.replacementEdited(text)

                    Text {
                        visible: dockedReplaceField.text.length === 0 && !dockedReplaceField.preeditText
                        anchors.fill: parent
                        anchors.leftMargin: dockedReplaceField.leftPadding
                        anchors.rightMargin: dockedReplaceField.rightPadding
                        text: dockedReplaceField.placeholderText
                        font: dockedReplaceField.font
                        color: dockedReplaceField.placeholderTextColor
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }

                    Keys.onPressed: function(event) { bar.handleReplaceKey(event, dockedReplaceField) }
                }
            }

            RowLayout {
                visible: bar.showReplaceRow
                Layout.fillWidth: true
                spacing: 6

                ActionPillButton {
                    Layout.fillWidth: true
                    text: qsTr("Replace")
                    enabled: bar.hasMatches
                    tooltipId: "dockedReplaceOne"
                    tooltipShortcut: "Return"
                    Accessible.name: qsTr("Replace Match")
                    onClicked: bar.replaceRequested()
                }

                ActionPillButton {
                    Layout.fillWidth: true
                    text: qsTr("Replace All")
                    enabled: bar.hasMatches
                    tooltipId: "dockedReplaceAll"
                    tooltipShortcut: bar.replaceAllShortcut
                    Accessible.name: qsTr("Replace All Matches")
                    onClicked: bar.replaceAllRequested()
                }
            }

            Text {
                visible: bar.hasRegexError
                Layout.fillWidth: true
                text: bar.regexError
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                font.pixelSize: 11
                color: "#ef4444"
            }
        }
    }

    component GripDots: Grid {
        columns: 2
        spacing: 2
        Layout.alignment: Qt.AlignVCenter
        opacity: 0.42
        Repeater {
            model: 6
            Rectangle {
                width: 2
                height: 2
                radius: 1
                color: bar.inkColor
            }
        }
    }

    component DragHeaderArea: MouseArea {
        id: dragArea
        property point pressScene: Qt.point(0, 0)
        property real grabOffsetX: 0
        property real grabOffsetY: 0
        property bool dragActive: false
        property bool startedDocked: false

        acceptedButtons: Qt.LeftButton | Qt.RightButton
        hoverEnabled: true
        preventStealing: true
        cursorShape: dragActive ? Qt.ClosedHandCursor : Qt.OpenHandCursor

        function scenePoint(mouse) {
            return bar.dragCoordinateSpace
                ? dragArea.mapToItem(bar.dragCoordinateSpace, mouse.x, mouse.y)
                : Qt.point(mouse.x, mouse.y)
        }

        onPressed: function(mouse) {
            if (mouse.button === Qt.RightButton) {
                headerContextMenu.popup(dragArea, mouse.x, mouse.y)
                mouse.accepted = true
                return
            }
            if (!bar.docked)
                bar.raised()
            pressScene = scenePoint(mouse)
            startedDocked = bar.docked
            dragActive = false
            if (startedDocked) {
                grabOffsetX = Math.min(bar.floatingWidth - 48, Math.max(24, mouse.x))
                grabOffsetY = 14
            } else {
                grabOffsetX = pressScene.x - bar.x
                grabOffsetY = pressScene.y - bar.y
            }
            mouse.accepted = true
        }

        onPositionChanged: function(mouse) {
            if (!(mouse.buttons & Qt.LeftButton))
                return
            const cur = scenePoint(mouse)
            if (!dragActive) {
                if (startedDocked) {
                    if (pressScene.x - cur.x < 20)
                        return
                } else {
                    if (Math.hypot(cur.x - pressScene.x, cur.y - pressScene.y) < 5)
                        return
                }
                dragActive = true
                bar.dragStarted(startedDocked, cur.x - grabOffsetX, cur.y - grabOffsetY)
            }
            bar.dragMoved(cur.x - grabOffsetX, cur.y - grabOffsetY, cur.x, cur.y)
        }

        onReleased: function(mouse) {
            if (mouse.button !== Qt.LeftButton)
                return
            if (dragActive) {
                dragActive = false
                bar.dragFinished(false)
            }
        }

        onCanceled: {
            if (dragActive) {
                dragActive = false
                bar.dragFinished(true)
            }
        }
    }

    component OptionToggleButton: T.AbstractButton {
        id: optBtn
        required property string label
        required property string tooltipId
        property bool active: false
        property bool mono: false

        checkable: false
        focusPolicy: Qt.NoFocus
        hoverEnabled: true
        Accessible.checkable: true
        Accessible.checked: optBtn.active
        Layout.preferredWidth: 22
        Layout.preferredHeight: 22

        background: Rectangle {
            radius: 4
            antialiasing: true
            color: optBtn.active
                ? Qt.alpha(bar.accentColor, bar.darkMode ? 0.30 : 0.20)
                : (optBtn.down
                    ? Qt.alpha(bar.inkColor, bar.darkMode ? 0.16 : 0.12)
                    : (optBtn.hovered ? Qt.alpha(bar.inkColor, bar.darkMode ? 0.10 : 0.08) : "transparent"))
            border.width: optBtn.active ? 1 : 0
            border.color: Qt.alpha(bar.accentColor, bar.darkMode ? 0.65 : 0.55)
        }

        contentItem: Text {
            text: optBtn.label
            textFormat: Text.PlainText
            font.pixelSize: optBtn.mono ? 10 : 11
            font.family: optBtn.mono ? (Qt.platform.os === "osx" ? "SF Mono" : "monospace") : optBtn.font.family
            font.weight: optBtn.active ? Font.DemiBold : Font.Medium
            color: optBtn.active
                ? bar.inkColor
                : (optBtn.hovered ? bar.inkColor : Qt.alpha(bar.inkColor, 0.58))
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }

        HoverHandler { cursorShape: Qt.PointingHandCursor }

        ButtonTooltip {
            anchorItem: optBtn
            hoverHost: bar.tooltipHost
            hoverSource: "tab"
            hoverKey: bar.tooltipKeyPrefix + optBtn.tooltipId
            hovered: bar.tooltipsEnabled && !!hoverHost?.active && optBtn.visible && optBtn.enabled && optBtn.hovered
            text: optBtn.Accessible.name
        }
    }

    component SearchIconButton: T.AbstractButton {
        id: iconBtn
        required property string tooltipId
        property string tooltipShortcut: ""

        focusPolicy: Qt.NoFocus
        hoverEnabled: true
        Layout.preferredWidth: 24
        Layout.preferredHeight: 26

        background: Rectangle {
            radius: 5
            antialiasing: true
            color: !iconBtn.enabled
                ? "transparent"
                : (iconBtn.down
                    ? Qt.alpha(bar.inkColor, bar.darkMode ? 0.16 : 0.12)
                    : (iconBtn.hovered ? Qt.alpha(bar.inkColor, bar.darkMode ? 0.10 : 0.07) : "transparent"))
        }

        HoverHandler { cursorShape: iconBtn.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor }

        ButtonTooltip {
            anchorItem: iconBtn
            hoverHost: bar.tooltipHost
            hoverSource: "tab"
            hoverKey: bar.tooltipKeyPrefix + iconBtn.tooltipId
            hovered: bar.tooltipsEnabled && !!hoverHost?.active && iconBtn.visible && iconBtn.enabled && iconBtn.hovered
            text: iconBtn.Accessible.name
            shortcut: iconBtn.tooltipShortcut
        }
    }

    component ActionPillButton: T.AbstractButton {
        id: pillBtn
        required property string tooltipId
        property string tooltipShortcut: ""

        focusPolicy: Qt.NoFocus
        hoverEnabled: true
        implicitWidth: pillLabel.implicitWidth + 14
        implicitHeight: 28
        Layout.preferredHeight: 28

        background: Rectangle {
            radius: 6
            antialiasing: true
            color: !pillBtn.enabled
                ? Qt.alpha(bar.inkColor, bar.darkMode ? 0.04 : 0.03)
                : (pillBtn.down
                    ? Qt.alpha(bar.inkColor, bar.darkMode ? 0.18 : 0.14)
                    : (pillBtn.hovered
                        ? Qt.alpha(bar.inkColor, bar.darkMode ? 0.13 : 0.09)
                        : Qt.alpha(bar.inkColor, bar.darkMode ? 0.08 : 0.05)))
            border.width: 1
            border.color: Qt.alpha(bar.inkColor, pillBtn.enabled ? (bar.darkMode ? 0.14 : 0.12) : 0.06)
        }

        contentItem: Text {
            id: pillLabel
            text: pillBtn.text
            textFormat: Text.PlainText
            font.pixelSize: 12
            font.weight: Font.Medium
            color: pillBtn.enabled
                ? bar.inkColor
                : Qt.alpha(bar.inkColor, 0.34)
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }

        HoverHandler { cursorShape: pillBtn.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor }

        ButtonTooltip {
            anchorItem: pillBtn
            hoverHost: bar.tooltipHost
            hoverSource: "tab"
            hoverKey: bar.tooltipKeyPrefix + pillBtn.tooltipId
            hovered: bar.tooltipsEnabled && !!hoverHost?.active && pillBtn.visible && pillBtn.enabled && pillBtn.hovered
            text: pillBtn.Accessible.name
            shortcut: pillBtn.tooltipShortcut
        }
    }
}

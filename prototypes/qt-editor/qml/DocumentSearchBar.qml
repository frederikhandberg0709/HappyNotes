pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Templates as T
import Notes.Editor

FocusScope {
    id: bar

    property bool opened: false
    property bool replaceExpanded: false
    property bool readOnly: false
    property bool darkMode: false
    property color surfaceColor: palette.base
    property color inkColor: palette.text
    property color accentColor: palette.highlight
    property var tooltipHost: null
    property string tooltipKeyPrefix: "button:search:"
    property bool tooltipsEnabled: true

    property alias query: searchField.text
    property alias replacement: replaceField.text
    property bool caseSensitive: false
    property bool wholeWord: false
    property bool useRegex: false

    property int matchCount: 0
    property int activeIndex: -1
    property string regexError: ""

    readonly property bool showReplaceRow: !readOnly && replaceExpanded
    readonly property bool hasQuery: query.length > 0
    readonly property bool hasRegexError: regexError.length > 0
    readonly property bool hasMatches: matchCount > 0 && !hasRegexError
    readonly property bool hasNoResults: hasQuery && !hasRegexError && matchCount === 0
    readonly property string replaceShortcut: Qt.platform.os === "osx" ? "Ctrl+Alt+F" : "Ctrl+H"
    readonly property string replaceAllShortcut: Qt.platform.os === "osx" ? "Ctrl+Return" : "Ctrl+Alt+Return"

    signal searchParametersChanged()
    signal findNextRequested()
    signal findPreviousRequested()
    signal replaceRequested()
    signal replaceAllRequested()
    signal closeRequested()
    signal undoRequested()
    signal redoRequested()

    implicitWidth: Math.min(448, parent ? Math.max(280, parent.width - 32) : 448)
    implicitHeight: cardContent.implicitHeight + 16
    width: implicitWidth
    height: implicitHeight

    visible: opened || opacity > 0.005
    opacity: opened ? 1.0 : 0.0
    y: topAnchorY + (opened ? 0 : -6)

    property real topAnchorY: 10

    Behavior on opacity {
        NumberAnimation {
            duration: bar.opened ? 130 : 90
            easing.type: bar.opened ? Easing.OutCubic : Easing.InQuad
        }
    }

    Behavior on y {
        NumberAnimation {
            duration: bar.opened ? 130 : 90
            easing.type: bar.opened ? Easing.OutCubic : Easing.InQuad
        }
    }

    onReadOnlyChanged: {
        if (readOnly && replaceField.activeFocus && opened)
            searchField.forceActiveFocus()
    }

    function openFind(prefillText, expandReplace) {
        opened = true
        if (expandReplace && !readOnly)
            replaceExpanded = true
        if (prefillText !== undefined && prefillText !== null && prefillText.length > 0)
            searchField.text = prefillText
        Qt.callLater(function() {
            if (!bar.opened)
                return
            if (expandReplace && !bar.readOnly && searchField.text.length > 0 && !prefillText) {
                replaceField.forceActiveFocus()
                replaceField.selectAll()
            } else {
                searchField.forceActiveFocus()
                searchField.selectAll()
            }
        })
    }

    function focusSearchInput() {
        searchField.forceActiveFocus()
        searchField.selectAll()
    }

    function focusReplaceInput() {
        if (readOnly)
            return
        replaceExpanded = true
        Qt.callLater(function() {
            if (!bar.opened || bar.readOnly)
                return
            replaceField.forceActiveFocus()
            replaceField.selectAll()
        })
    }

    Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape && (event.modifiers & ~Qt.KeypadModifier) === Qt.NoModifier) {
            event.accepted = true
            closeRequested()
            return
        }
        if (!searchField.activeFocus && !replaceField.activeFocus) {
            if (event.matches(StandardKey.Undo)) {
                event.accepted = true
                undoRequested()
            } else if (event.matches(StandardKey.Redo)) {
                event.accepted = true
                redoRequested()
            }
        }
    }

    // Floating card backdrop + soft unclipped drop shadow.
    Rectangle {
        id: cardBackdrop
        anchors.fill: parent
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
        visible: bar.visible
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
        acceptedButtons: Qt.AllButtons
        onWheel: function(wheel) { wheel.accepted = true }
    }

    ColumnLayout {
        id: cardContent
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 8
        spacing: 6

        // Row 1: Expand Replace toggle + Find input (with inline option toggles) + match counter + Prev/Next + Close.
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
                    bar.replaceExpanded = !bar.replaceExpanded
                    if (bar.replaceExpanded)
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
                        NumberAnimation {
                            duration: 120
                            easing.type: Easing.OutCubic
                        }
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

            // Search input container with inline Aa / \b / .* option toggles.
            Rectangle {
                id: searchBox
                Layout.fillWidth: true
                Layout.minimumWidth: 120
                Layout.preferredHeight: 28
                radius: 6
                antialiasing: true
                color: Qt.alpha(bar.inkColor, bar.darkMode ? 0.08 : 0.05)
                border.width: 1
                border.color: bar.hasRegexError
                    ? "#ef4444"
                    : (searchField.activeFocus
                        ? Qt.alpha(bar.accentColor, 0.72)
                        : Qt.alpha(bar.inkColor, bar.darkMode ? 0.14 : 0.12))

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 7
                    anchors.rightMargin: 3
                    spacing: 2

                    T.TextField {
                        id: searchField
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

                        onTextChanged: bar.searchParametersChanged()

                        Text {
                            visible: searchField.text.length === 0 && !searchField.preeditText
                            anchors.fill: parent
                            anchors.leftMargin: searchField.leftPadding
                            anchors.rightMargin: searchField.rightPadding
                            text: searchField.placeholderText
                            font: searchField.font
                            color: searchField.placeholderTextColor
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                        }

                        Keys.onPressed: function(event) {
                            if (inputMethodComposing)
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
                            } else if (event.key === Qt.Key_Tab && mods === Qt.NoModifier
                                    && bar.showReplaceRow) {
                                event.accepted = true
                                replaceField.forceActiveFocus()
                                replaceField.selectAll()
                            }
                        }
                    }

                    OptionToggleButton {
                        label: "Aa"
                        active: bar.caseSensitive
                        tooltipId: "caseSensitive"
                        Accessible.name: qsTr("Case Sensitive")
                        onClicked: {
                            bar.caseSensitive = !bar.caseSensitive
                            bar.searchParametersChanged()
                        }
                    }

                    OptionToggleButton {
                        label: "\\b"
                        mono: true
                        active: bar.wholeWord
                        tooltipId: "wholeWord"
                        Accessible.name: qsTr("Whole Word")
                        onClicked: {
                            bar.wholeWord = !bar.wholeWord
                            bar.searchParametersChanged()
                        }
                    }

                    OptionToggleButton {
                        label: ".*"
                        mono: true
                        active: bar.useRegex
                        tooltipId: "useRegex"
                        Accessible.name: qsTr("Regular Expression")
                        onClicked: {
                            bar.useRegex = !bar.useRegex
                            bar.searchParametersChanged()
                        }
                    }
                }
            }

            // Live match counter.
            Text {
                id: matchCounter
                visible: bar.hasQuery
                Layout.minimumWidth: visible ? Math.min(72, implicitWidth) : 0
                Layout.preferredWidth: visible ? Math.max(implicitWidth + 4, 48) : 0
                horizontalAlignment: Text.AlignRight
                verticalAlignment: Text.AlignVCenter
                textFormat: Text.PlainText
                font.pixelSize: 12
                font.weight: bar.hasNoResults || bar.hasRegexError ? Font.Medium : Font.Normal
                elide: Text.ElideRight
                text: {
                    if (bar.hasRegexError)
                        return qsTr("Invalid")
                    if (bar.matchCount === 0)
                        return qsTr("No results")
                    return qsTr("%1 of %2").arg(bar.activeIndex + 1).arg(bar.matchCount)
                }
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

            SearchIconButton {
                id: closeButton
                tooltipId: "close"
                tooltipShortcut: "Escape"
                Accessible.name: qsTr("Close Search")
                onClicked: bar.closeRequested()

                Shape {
                    anchors.centerIn: parent
                    width: 10
                    height: 10
                    ShapePath {
                        fillColor: "transparent"
                        strokeColor: closeButton.hovered
                            ? bar.inkColor
                            : Qt.alpha(bar.inkColor, 0.66)
                        strokeWidth: 1.5
                        capStyle: ShapePath.RoundCap
                        PathSvg { path: "M 2 2 L 8 8 M 8 2 L 2 8" }
                    }
                }
            }
        }

        // Row 2: Replace input + Replace + Replace All (editable modes only).
        RowLayout {
            visible: bar.showReplaceRow
            Layout.fillWidth: true
            spacing: 4

            // Align left edge with the search input box.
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
                border.color: replaceField.activeFocus
                    ? Qt.alpha(bar.accentColor, 0.72)
                    : Qt.alpha(bar.inkColor, bar.darkMode ? 0.14 : 0.12)

                T.TextField {
                    id: replaceField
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

                    Text {
                        visible: replaceField.text.length === 0 && !replaceField.preeditText
                        anchors.fill: parent
                        anchors.leftMargin: replaceField.leftPadding
                        anchors.rightMargin: replaceField.rightPadding
                        text: replaceField.placeholderText
                        font: replaceField.font
                        color: replaceField.placeholderTextColor
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }

                    Keys.onPressed: function(event) {
                        if (inputMethodComposing)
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
                            searchField.forceActiveFocus()
                            searchField.selectAll()
                        }
                    }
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

        // Inline regex syntax error message when regular expression compilation fails.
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

        HoverHandler {
            cursorShape: Qt.PointingHandCursor
        }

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

        HoverHandler {
            cursorShape: iconBtn.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        }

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

        HoverHandler {
            cursorShape: pillBtn.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        }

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

import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Dialogs as NativeDialogs
import QtQuick.Layouts

FocusScope {
    id: toolbar

    property Item card
    required property real availableWidth
    required property var tooltipHost
    required property string tooltipKey
    readonly property bool showFormatting: card?.editingText ?? false
    readonly property bool showColors: card?.textCard ?? false
    readonly property int activeFormats: showFormatting ? card?.textEditor?.canvasActiveFormats ?? 0 : 0
    readonly property bool colorDialogOpen: colorDialog.visible
    readonly property bool busy: alignmentMenu.visible || colorMenu.visible || colorDialogOpen
    readonly property int minFontSize: 1
    readonly property int maxFontSize: 1000

    signal formatRequested(string action)
    signal appearanceRequested(string key, var value)
    signal returnFocusRequested()

    width: Math.min(availableWidth, fontSizeField.width + 10
        + (showColors ? colorsRow.width + controls.spacing : 0)
        + (showFormatting ? stylesRow.width + alignmentButton.width + 2 * controls.spacing : 0))
    height: controls.implicitHeight + 10

    function requestAppearance(key, value) {
        if (card && card.appearance[key] !== value)
            appearanceRequested(key, value)
        if (!fontSizeField.activeFocus)
            Qt.callLater(returnFocusRequested)
    }

    function commitFontSize() {
        const text = fontSizeField.text.trim()
        if (text === fontSizeField.displayedSize) {
            // Unchanged.
        } else if (text === "") {
            requestAppearance("fontSizePoints", null)
        } else {
            const size = Number(text)
            if (Number.isFinite(size))
                requestAppearance("fontSizePoints",
                    Math.round(Math.max(minFontSize, Math.min(maxFontSize, size))))
        }
        fontSizeField.text = Qt.binding(() => fontSizeField.displayedSize)
    }

    function stepFontSize(delta) {
        const current = Number(fontSizeField.text) || (card?.fontSizePoints ?? 12)
        requestAppearance("fontSizePoints", Math.round(Math.max(minFontSize, Math.min(maxFontSize, current + delta))))
        fontSizeField.text = Qt.binding(() => fontSizeField.displayedSize)
        fontSizeField.selectAll()
    }

    function alignmentIcon(alignment) {
        const base = "qrc:/qt/qml/Notes/Editor/assets/lucide/"
        switch (alignment) {
        case "center": return base + "text-align-center.svg"
        case "right": return base + "text-align-end.svg"
        default: return base + "text-align-start.svg"
        }
    }

    SystemPalette { id: colors }

    Rectangle {
        anchors.fill: parent
        radius: 9
        color: colors.window
        border.color: Qt.tint(color, Qt.alpha(colors.windowText, 0.22))
    }

    Flow {
        id: controls
        x: 5
        y: 5
        width: Math.max(0, parent.width - 10)
        spacing: 6

        Row {
            id: stylesRow
            visible: toolbar.showFormatting
            spacing: 1

            Repeater {
                model: [
                    { action: "toggleBold", glyph: "B", label: qsTr("Bold"), shortcut: "Ctrl+B", flag: 1 },
                    { action: "toggleItalic", glyph: "I", label: qsTr("Italic"), shortcut: "Ctrl+I", flag: 2 },
                    { action: "toggleBulletList", glyph: "•", label: qsTr("Bullet list"), flag: 4 },
                    { action: "toggleNumberedList", glyph: "1.", label: qsTr("Numbered list"), flag: 8 },
                    { action: "toggleChecklist", glyph: "☐", label: qsTr("Checklist"), flag: 16 }
                ]
                delegate: FormatButton {
                    required property var modelData
                    text: modelData.glyph
                    Accessible.name: modelData.label
                    tooltipId: modelData.action
                    tooltipShortcut: modelData.shortcut || ""
                    implicitWidth: 29
                    highlighted: (toolbar.activeFormats & modelData.flag) !== 0
                    Accessible.checkable: true
                    Accessible.checked: highlighted
                    font.bold: modelData.action === "toggleBold"
                    font.italic: modelData.action === "toggleItalic"
                    onClicked: toolbar.formatRequested(modelData.action)
                }
            }
        }

        FormatButton {
            id: alignmentButton
            visible: toolbar.showFormatting
            Accessible.name: qsTr("Text alignment")
            tooltipId: "alignment"
            implicitWidth: 29
            highlighted: alignmentMenu.visible

            contentItem: Item {
                ControlsImpl.ColorImage {
                    anchors.centerIn: parent
                    width: 16
                    height: 16
                    color: colors.windowText
                    source: toolbar.alignmentIcon(toolbar.card?.appearance.alignment)
                }
            }

            onClicked: alignmentMenu.popup(alignmentButton, 0, height + 5)
        }

        TextField {
            id: fontSizeField
            readonly property string displayedSize: {
                const size = toolbar.card?.fontSizePoints
                return size == null ? "" : String(Math.round(size * 10) / 10)
            }
            implicitWidth: 52
            implicitHeight: 28
            leftPadding: 6
            rightPadding: 6
            topPadding: 0
            bottomPadding: 0
            text: displayedSize
            horizontalAlignment: TextInput.AlignHCenter
            verticalAlignment: TextInput.AlignVCenter
            selectByMouse: true
            inputMethodHints: Qt.ImhDigitsOnly
            // Empty input is accepted and resets the card to the default size.
            validator: RegularExpressionValidator { regularExpression: /^\d{0,4}$/ }
            Accessible.name: qsTr("Font size")
            color: colors.windowText
            selectionColor: colors.highlight
            selectedTextColor: colors.highlightedText

            background: Rectangle {
                radius: 5
                color: fontSizeField.activeFocus ? colors.base
                    : fontSizeHover.hovered ? Qt.alpha(colors.windowText, 0.10) : "transparent"
                border.width: fontSizeField.activeFocus ? 1 : 0
                border.color: colors.highlight
            }

            HoverHandler { id: fontSizeHover }

            ButtonTooltip {
                anchorItem: fontSizeField
                hoverHost: toolbar.tooltipHost
                hoverSource: "tab"
                hoverKey: toolbar.tooltipKey + ":fontSize"
                hovered: !!hoverHost?.active && fontSizeField.visible && fontSizeHover.hovered
                    && !fontSizeField.activeFocus && !toolbar.busy
                text: fontSizeField.Accessible.name
                aboveAnchor: true
            }

            onActiveFocusChanged: if (activeFocus) selectAll()
            onEditingFinished: toolbar.commitFontSize()
            onAccepted: toolbar.returnFocusRequested()
            Keys.onUpPressed: toolbar.stepFontSize(1)
            Keys.onDownPressed: toolbar.stepFontSize(-1)
            Keys.onEscapePressed: {
                text = Qt.binding(() => displayedSize)
                toolbar.returnFocusRequested()
            }
        }

        Row {
            id: colorsRow
            visible: toolbar.showColors
            spacing: 1

            Repeater {
                model: [
                    { key: "backgroundColor", label: qsTr("Fill"), accessibleName: qsTr("Background color") },
                    { key: "borderColor", label: qsTr("Border"), accessibleName: qsTr("Border color") }
                ]
                delegate: FormatButton {
                    id: colorButton
                    required property var modelData
                    text: modelData.label
                    Accessible.name: modelData.accessibleName
                    tooltipId: modelData.key

                    contentItem: Row {
                        spacing: 5
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: 12
                            height: 12
                            radius: 3
                            border.color: Qt.alpha(colors.windowText, 0.45)
                            color: toolbar.card?.appearance[colorButton.modelData.key]
                                ?? (colorButton.modelData.key === "backgroundColor" ? colors.base
                                    : Qt.tint(colors.base, Qt.alpha(colors.windowText, 0.2)))
                        }
                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            text: colorButton.text
                            font: colorButton.font
                            color: colors.windowText
                        }
                    }

                    onClicked: {
                        colorMenu.key = modelData.key
                        colorMenu.popup(colorButton, 0, height + 5)
                    }
                }
            }
        }
    }

    // Consume presses in the toolbar's padding and between controls.
    MouseArea {
        anchors.fill: parent
        z: -1
        acceptedButtons: Qt.AllButtons
    }

    Menu {
        id: alignmentMenu
        onClosed: Qt.callLater(toolbar.returnFocusRequested)
        Repeater {
            model: [
                { value: "left", label: qsTr("Align left") },
                { value: "center", label: qsTr("Align center") },
                { value: "right", label: qsTr("Align right") }
            ]
            delegate: MenuItem {
                required property var modelData
                text: modelData.label
                icon.source: toolbar.alignmentIcon(modelData.value)
                icon.color: colors.windowText
                checkable: true
                checked: toolbar.card?.appearance.alignment === modelData.value
                onTriggered: toolbar.requestAppearance("alignment", modelData.value)
            }
        }
    }

    Menu {
        id: colorMenu
        property string key: ""
        onClosed: Qt.callLater(() => {
            if (!colorDialog.visible)
                toolbar.returnFocusRequested()
        })
        MenuItem {
            text: qsTr("Choose color…")
            onTriggered: {
                const key = colorMenu.key
                colorDialog.targetCard = toolbar.card
                colorDialog.key = key
                colorDialog.selectedColor = toolbar.card.appearance[key]
                    ?? (key === "backgroundColor" ? colors.base : Qt.tint(colors.base, Qt.alpha(colors.windowText, 0.2)))
                colorDialog.open()
            }
        }
        MenuItem {
            text: qsTr("Transparent")
            onTriggered: toolbar.requestAppearance(colorMenu.key, "#00000000")
        }
        MenuItem {
            text: qsTr("Default")
            onTriggered: toolbar.requestAppearance(colorMenu.key, null)
        }
    }

    NativeDialogs.ColorDialog {
        id: colorDialog
        property Item targetCard
        property string key: ""
        title: key === "backgroundColor" ? qsTr("Background color") : qsTr("Border color")
        options: NativeDialogs.ColorDialog.ShowAlphaChannel

        onAccepted: {
            if (targetCard && toolbar.card === targetCard)
                toolbar.requestAppearance(key, selectedColor.toString())
        }
        onRejected: Qt.callLater(toolbar.returnFocusRequested)
    }

    component FormatButton: ToolButton {
        id: button
        required property string tooltipId
        property string tooltipShortcut
        implicitHeight: 28
        padding: 5
        focusPolicy: Qt.TabFocus
        hoverEnabled: true

        background: Rectangle {
            radius: 5
            color: button.highlighted || button.down ? Qt.alpha(colors.highlight, 0.22)
                : button.hovered || button.visualFocus ? Qt.alpha(colors.windowText, 0.10) : "transparent"
            border.width: button.visualFocus ? 1 : 0
            border.color: colors.highlight
        }

        ButtonTooltip {
            anchorItem: button
            hoverHost: toolbar.tooltipHost
            hoverSource: "tab"
            hoverKey: toolbar.tooltipKey + ":" + button.tooltipId
            hovered: !!hoverHost?.active && button.visible && button.enabled && button.hovered && !toolbar.busy
            text: button.Accessible.name
            shortcut: button.tooltipShortcut
            aboveAnchor: true
        }
    }
}

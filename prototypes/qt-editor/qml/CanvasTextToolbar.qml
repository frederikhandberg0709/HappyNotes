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
    readonly property bool colorDialogOpen: colorDialog.visible
    readonly property bool busy: fontSizePopup.visible || alignmentMenu.visible || colorMenu.visible || colorDialogOpen
    property var draggedFontSize: null
    onCardChanged: {
        draggedFontSize = null
        fontSizePopup.close()
    }
    onVisibleChanged: if (!visible) fontSizePopup.close()

    signal formatRequested(string action)
    signal appearanceRequested(string key, var value)
    signal returnFocusRequested()

    width: Math.min(availableWidth, fontSizeButton.width + colorsRow.width + controls.spacing + 10
        + (showFormatting ? stylesRow.width + alignmentButton.width + 2 * controls.spacing : 0))
    height: controls.implicitHeight + 10

    function requestAppearance(key, value) {
        if (card && card.appearance[key] !== value)
            appearanceRequested(key, value)
        if (!fontSizePopup.visible)
            Qt.callLater(returnFocusRequested)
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
                    { action: "toggleBold", glyph: "B", label: qsTr("Bold"), shortcut: "Ctrl+B" },
                    { action: "toggleItalic", glyph: "I", label: qsTr("Italic"), shortcut: "Ctrl+I" },
                    { action: "toggleBulletList", glyph: "•", label: qsTr("Bullet list") },
                    { action: "toggleNumberedList", glyph: "1.", label: qsTr("Numbered list") },
                    { action: "toggleChecklist", glyph: "☐", label: qsTr("Checklist") }
                ]
                delegate: FormatButton {
                    required property var modelData
                    text: modelData.glyph
                    Accessible.name: modelData.label
                    tooltipId: modelData.action
                    tooltipShortcut: modelData.shortcut || ""
                    implicitWidth: 29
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

        FormatButton {
            id: fontSizeButton
            text: qsTr("Font size")
            Accessible.name: text
            tooltipId: "fontSize"
            highlighted: fontSizePopup.visible
            onClicked: fontSizePopup.open()
        }

        Row {
            id: colorsRow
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

    Popup {
        id: fontSizePopup
        parent: fontSizeButton
        x: (fontSizeButton.width - width) / 2
        y: fontSizeButton.height + 5
        width: Math.min(232, toolbar.availableWidth)
        padding: 10
        margins: 8
        modal: true
        dim: false
        focus: true

        onOpened: fontSizeSlider.forceActiveFocus()
        onClosed: {
            toolbar.draggedFontSize = null
            Qt.callLater(toolbar.returnFocusRequested)
        }

        contentItem: ColumnLayout {
            spacing: 6

            RowLayout {
                Layout.fillWidth: true

                Label {
                    Layout.fillWidth: true
                    text: qsTr("%1 pt").arg(toolbar.draggedFontSize ?? toolbar.card?.fontSizePoints ?? fontSizeSlider.value)
                }

                Button {
                    text: qsTr("Reset")
                    Accessible.name: qsTr("Reset font size")
                    enabled: toolbar.card?.appearance.fontSizePoints != null
                    focusPolicy: Qt.TabFocus
                    onClicked: toolbar.requestAppearance("fontSizePoints", null)
                }
            }

            Slider {
                id: fontSizeSlider
                Layout.fillWidth: true
                from: 8
                to: 72
                stepSize: 1
                snapMode: Slider.SnapAlways
                value: toolbar.card?.fontSizePoints ?? from
                Accessible.name: qsTr("Font size")
                onMoved: {
                    if (pressed && !toolbar.showFormatting)
                        toolbar.draggedFontSize = value
                    else
                        toolbar.requestAppearance("fontSizePoints", value)
                }
                onPressedChanged: {
                    if (!pressed && toolbar.draggedFontSize !== null) {
                        toolbar.requestAppearance("fontSizePoints", toolbar.draggedFontSize)
                        toolbar.draggedFontSize = null
                    }
                }
            }
        }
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

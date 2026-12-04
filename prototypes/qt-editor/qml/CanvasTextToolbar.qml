import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs as NativeDialogs

FocusScope {
    id: toolbar

    property Item card
    required property real availableWidth
    required property var tooltipHost
    required property string tooltipKey
    readonly property Item editor: card?.textEditor ?? null
    readonly property bool colorDialogOpen: colorDialog.visible
    readonly property bool busy: sizeMenu.visible || alignmentMenu.visible || colorMenu.visible || colorDialogOpen

    signal styleRequested(string style)
    signal appearanceRequested(string key, var value)
    signal returnFocusRequested()

    width: Math.min(availableWidth, stylesRow.width + typeRow.width + colorsRow.width + 22)
    height: controls.implicitHeight + 10

    function requestAppearance(key, value) {
        if (card && card.appearance[key] !== value)
            appearanceRequested(key, value)
        Qt.callLater(returnFocusRequested)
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
            spacing: 1

            Repeater {
                model: [
                    { style: "bold", glyph: "B", label: qsTr("Bold") },
                    { style: "italic", glyph: "I", label: qsTr("Italic") },
                    { style: "underline", glyph: "U", label: qsTr("Underline") },
                    { style: "strikethrough", glyph: "S", label: qsTr("Strikethrough") }
                ]
                delegate: FormatButton {
                    required property var modelData
                    text: modelData.glyph
                    Accessible.name: modelData.label
                    tooltipId: modelData.style
                    implicitWidth: 29
                    font.bold: modelData.style === "bold"
                    font.italic: modelData.style === "italic"
                    font.underline: modelData.style === "underline"
                    font.strikeout: modelData.style === "strikethrough"
                    enabled: !!toolbar.card?.modelData.editable && toolbar.editor?.length > 0
                    highlighted: toolbar.editor?.activeStyles.includes(modelData.style) ?? false
                    Accessible.checkable: true
                    Accessible.checked: highlighted
                    onClicked: toolbar.styleRequested(modelData.style)
                }
            }
        }

        Row {
            id: typeRow
            spacing: 1

            FormatButton {
                id: sizeButton
                text: qsTr("%1 px").arg(toolbar.card?.appearance.fontSize ?? 16)
                Accessible.name: qsTr("Text size")
                tooltipId: "size"
                implicitWidth: 55
                onClicked: sizeMenu.popup(sizeButton, 0, height + 5)
            }

            FormatButton {
                id: alignmentButton
                text: {
                    switch (toolbar.card?.appearance.alignment) {
                    case "center": return qsTr("Center")
                    case "right": return qsTr("Right")
                    default: return qsTr("Left")
                    }
                }
                Accessible.name: qsTr("Text alignment")
                tooltipId: "alignment"
                implicitWidth: 60
                onClicked: alignmentMenu.popup(alignmentButton, 0, height + 5)
            }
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

    Menu {
        id: sizeMenu
        onClosed: Qt.callLater(toolbar.returnFocusRequested)
        Repeater {
            model: [8, 10, 12, 14, 16, 18, 20, 24, 28, 32, 36, 48, 64, 96, 144]
            delegate: MenuItem {
                required property int modelData
                text: qsTr("%1 px").arg(modelData)
                checkable: true
                checked: toolbar.card?.appearance.fontSize === modelData
                onTriggered: toolbar.requestAppearance("fontSize", modelData)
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
            aboveAnchor: true
        }
    }
}

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Notes.Editor

ApplicationWindow {
    id: window
    title: qsTr("Settings")
    width: 510
    height: 300
    minimumWidth: 450
    minimumHeight: 295
    flags: Qt.Dialog
    color: Qt.alpha(palette.window, AppearanceSettings.backgroundOpacity)
    opacity: AppearanceSettings.windowOpacity / 100

    Component.onCompleted: AppearanceSettings.watchWindow(window)

    Shortcut {
        sequences: [StandardKey.Close]
        onActivated: window.close()
    }

    header: TabBar {
        id: tabs
        TabButton { text: qsTr("Appearance") }
    }

    StackLayout {
        anchors.fill: parent
        anchors.margins: 24
        currentIndex: tabs.currentIndex

        ColumnLayout {
            spacing: 16

            GridLayout {
                columns: 3
                columnSpacing: 12
                rowSpacing: 16
                Layout.fillWidth: true

                Label { text: qsTr("Background mode") }
                ComboBox {
                    id: modePicker
                    Layout.columnSpan: 2
                    Layout.fillWidth: true
                    Accessible.name: qsTr("Background mode")
                    textRole: "label"
                    valueRole: "mode"
                    model: [
                        { label: qsTr("Light"), mode: AppearanceSettings.Light },
                        { label: qsTr("Dark"), mode: AppearanceSettings.Dark },
                        { label: qsTr("Blur"), mode: AppearanceSettings.Blur },
                        { label: qsTr("Glass"), mode: AppearanceSettings.Glass }
                    ]
                    currentIndex: AppearanceSettings.mode
                    onActivated: AppearanceSettings.mode = currentValue
                }

                Label { text: qsTr("Window opacity") }
                Slider {
                    id: opacitySlider
                    Layout.fillWidth: true
                    Accessible.name: qsTr("Window opacity")
                    from: 85
                    to: 100
                    stepSize: 1
                    value: AppearanceSettings.windowOpacity
                    onMoved: AppearanceSettings.windowOpacity = value
                }
                Label {
                    Layout.preferredWidth: 44
                    horizontalAlignment: Text.AlignRight
                    text: qsTr("%1%").arg(opacitySlider.value)
                }

                Label {
                    text: qsTr("Window blur")
                    enabled: blurSlider.enabled
                }
                Slider {
                    id: blurSlider
                    Layout.fillWidth: true
                    Accessible.name: qsTr("Window blur")
                    enabled: AppearanceSettings.translucent && AppearanceSettings.nativeBlurAvailable
                    from: 0
                    to: 100
                    stepSize: 1
                    value: AppearanceSettings.blurStrength
                    onMoved: AppearanceSettings.blurStrength = value
                }
                Label {
                    Layout.preferredWidth: 44
                    horizontalAlignment: Text.AlignRight
                    text: qsTr("%1%").arg(blurSlider.value)
                    enabled: blurSlider.enabled
                }
            }

            Label {
                Layout.fillWidth: true
                visible: AppearanceSettings.translucent && !AppearanceSettings.nativeBlurAvailable
                wrapMode: Text.WordWrap
                color: palette.placeholderText
                text: qsTr("Window blur requires macOS.")
            }

            ColumnLayout {
                spacing: 3

                Switch {
                    text: qsTr("Use macOS Liquid Glass")
                    enabled: AppearanceSettings.liquidGlassAvailable
                             && AppearanceSettings.mode === AppearanceSettings.Glass
                    checked: AppearanceSettings.liquidGlass
                    onToggled: AppearanceSettings.liquidGlass = checked
                }

                Label {
                    Layout.fillWidth: true
                    visible: !AppearanceSettings.liquidGlassAvailable
                             || AppearanceSettings.mode !== AppearanceSettings.Glass
                    wrapMode: Text.WordWrap
                    color: palette.placeholderText
                    text: AppearanceSettings.liquidGlassAvailable
                          ? qsTr("Available in Glass mode.")
                          : qsTr("Liquid Glass requires macOS 26 or later.")
                }
            }

            Item { Layout.fillHeight: true }
        }
    }
}

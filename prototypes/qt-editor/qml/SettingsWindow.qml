import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Notes.Editor

AppearanceWindow {
    id: window
    title: qsTr("Settings")
    width: 640
    height: 355
    minimumWidth: 560
    minimumHeight: 295
    flags: Qt.Dialog
    hideNativeTitle: true

    required property string editorLayoutMode
    signal editorLayoutModeRequested(string mode)

    Shortcut {
        sequences: [StandardKey.Close]
        onActivated: window.close()
    }

    header: TabBar {
        id: tabs
        TabButton { text: qsTr("Appearance") }
        TabButton { text: qsTr("Markdown Editor") }
    }

    component SettingRow: RowLayout {
        id: row
        required property string title
        required property string description
        default property alias controls: controlLayout.data

        Layout.fillWidth: true
        spacing: 24

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 4

            Label {
                Layout.fillWidth: true
                text: row.title
                font.weight: Font.Medium
                wrapMode: Text.WordWrap
            }

            Label {
                Layout.fillWidth: true
                text: row.description
                font.pixelSize: 11
                color: palette.placeholderText
                wrapMode: Text.WordWrap
            }
        }

        RowLayout {
            id: controlLayout
            Layout.preferredWidth: 290
            Layout.minimumWidth: 290
            spacing: 8
        }
    }

    component ChoiceButtons: RowLayout {
        id: choices
        required property var labels
        required property int currentIndex
        signal activated(int index)

        Layout.fillWidth: true
        spacing: 2

        ButtonGroup { id: choiceGroup }

        Repeater {
            model: choices.labels
            delegate: Button {
                required property int index
                required property string modelData

                Layout.fillWidth: true
                text: modelData
                checkable: true
                checked: index === choices.currentIndex
                ButtonGroup.group: choiceGroup
                onClicked: choices.activated(index)
            }
        }
    }

    StackLayout {
        anchors.fill: parent
        currentIndex: tabs.currentIndex

        ScrollView {
            id: appearancePage
            contentWidth: availableWidth
            contentHeight: settingsRows.implicitHeight + 48
            clip: true

            ColumnLayout {
                id: settingsRows
                width: appearancePage.availableWidth - 48
                x: 24
                y: 24
                spacing: 18

                SettingRow {
                    title: qsTr("Window style")
                    description: qsTr("Controls the material used behind app windows.")

                    ChoiceButtons {
                        labels: [qsTr("Solid"), qsTr("Blur"), qsTr("Liquid Glass")]
                        currentIndex: AppearanceSettings.windowStyle
                        onActivated: index => AppearanceSettings.windowStyle = index
                    }
                }

                SettingRow {
                    id: blurBackgroundRow
                    title: qsTr("Theme background opacity")
                    description: qsTr("Adjusts how much of the theme background color covers the backdrop.")
                    visible: AppearanceSettings.windowStyle === AppearanceSettings.Blur

                    Slider {
                        id: blurBackgroundOpacity
                        Layout.fillWidth: true
                        Accessible.name: blurBackgroundRow.title
                        value: AppearanceSettings.blurBackgroundOpacity
                        stepSize: 0.01
                        snapMode: Slider.SnapAlways
                        onMoved: AppearanceSettings.blurBackgroundOpacity = value
                    }

                    Label {
                        Layout.preferredWidth: 44
                        horizontalAlignment: Text.AlignRight
                        text: qsTr("%1%").arg(Math.round(blurBackgroundOpacity.value * 100))
                    }
                }

                SettingRow {
                    title: qsTr("Glass tint")
                    description: qsTr("Adjusts the dark tint strength for Liquid Glass windows.")
                    visible: AppearanceSettings.windowStyle === AppearanceSettings.LiquidGlass

                    Slider {
                        id: glassTint
                        Layout.fillWidth: true
                        Accessible.name: qsTr("Glass tint")
                        from: 0
                        to: 1
                        value: AppearanceSettings.glassTint
                        onMoved: AppearanceSettings.glassTint = value
                    }

                    Label {
                        Layout.preferredWidth: 44
                        horizontalAlignment: Text.AlignRight
                        text: qsTr("%1%").arg(Math.floor(glassTint.value * 100))
                    }
                }

                SettingRow {
                    title: qsTr("Hover background opacity")
                    description: qsTr("Adjusts hover backgrounds for file rows, tabs, and navigation buttons.")

                    Slider {
                        id: hoverOpacity
                        Layout.fillWidth: true
                        Accessible.name: qsTr("Hover background opacity")
                        from: 0
                        to: 1
                        value: AppearanceSettings.hoverBackgroundOpacity
                        onMoved: AppearanceSettings.hoverBackgroundOpacity = value
                    }

                    Label {
                        Layout.preferredWidth: 44
                        horizontalAlignment: Text.AlignRight
                        text: qsTr("%1%").arg(Math.round(hoverOpacity.value * 100))
                    }
                }

                SettingRow {
                    id: clickOpacityRow
                    title: qsTr("Click background intensity")
                    description: qsTr("Adds background tint while pressing a file row, tab, or navigation button.")

                    Slider {
                        id: clickOpacity
                        Layout.fillWidth: true
                        Accessible.name: clickOpacityRow.title
                        stepSize: 0.01
                        snapMode: Slider.SnapAlways
                        value: AppearanceSettings.clickBackgroundOpacity
                        onMoved: AppearanceSettings.clickBackgroundOpacity = value
                    }

                    Label {
                        Layout.preferredWidth: 44
                        horizontalAlignment: Text.AlignRight
                        text: qsTr("%1%").arg(Math.round(clickOpacity.value * 100))
                    }
                }

                SettingRow {
                    title: qsTr("Theme")
                    description: qsTr("Chooses whether the app follows the system or uses a fixed theme.")

                    ChoiceButtons {
                        labels: [qsTr("System"), qsTr("Light"), qsTr("Dark")]
                        currentIndex: AppearanceSettings.theme
                        onActivated: index => AppearanceSettings.theme = index
                    }
                }
            }
        }

        ScrollView {
            id: markdownEditorPage
            contentWidth: availableWidth
            contentHeight: markdownEditorRows.implicitHeight + 48
            clip: true

            ColumnLayout {
                id: markdownEditorRows
                width: markdownEditorPage.availableWidth - 48
                x: 24
                y: 24
                spacing: 18

                SettingRow {
                    title: qsTr("Editor layout")
                    description: qsTr("Use separate pages, one long page, or the full editor width.")

                    ChoiceButtons {
                        readonly property var modes: ["page", "singlePage", "continuous"]
                        labels: [qsTr("Paginated"), qsTr("Single Page"), qsTr("Full Width")]
                        currentIndex: modes.indexOf(window.editorLayoutMode)
                        onActivated: index => window.editorLayoutModeRequested(modes[index])
                    }
                }

                SettingRow {
                    id: textSizeRow
                    title: qsTr("Font size")
                    description: qsTr("Scale text in the Markdown editor.")

                    Slider {
                        id: textScale
                        Layout.fillWidth: true
                        Accessible.name: textSizeRow.title
                        from: 0.75
                        to: 2.0
                        stepSize: 0.05
                        snapMode: Slider.SnapAlways
                        value: MarkdownEditorSettings.textScale
                        onMoved: MarkdownEditorSettings.textScale = value
                    }

                    Label {
                        Layout.preferredWidth: 44
                        horizontalAlignment: Text.AlignRight
                        text: qsTr("%1%").arg(Math.round(textScale.value * 100))
                    }
                }

                SettingRow {
                    title: qsTr("Default editing mode")
                    description: qsTr("Choose how Markdown files open.")

                    ChoiceButtons {
                        labels: [qsTr("Live Preview"), qsTr("Source Mode")]
                        currentIndex: MarkdownEditorSettings.defaultSourceMode ? 1 : 0
                        onActivated: index => MarkdownEditorSettings.defaultSourceMode = index === 1
                    }
                }
            }
        }
    }
}

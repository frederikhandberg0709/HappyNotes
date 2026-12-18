import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Basic as Basic
import QtQuick.Controls.impl as ControlsImpl
import QtQuick.Dialogs as NativeDialogs
import QtQuick.Layouts
import QtQuick.Shapes
import Notes.Editor

AppearanceWindow {
    id: window

    title: qsTr("Settings")
    width: 860
    height: 610
    minimumWidth: 660
    minimumHeight: 380
    flags: macTitleBar ? (Qt.Dialog | Qt.ExpandedClientAreaHint | Qt.NoTitleBarBackgroundHint) : Qt.Dialog
    hideNativeTitle: true
    // On macOS the content runs under a transparent title bar, so the window color
    // reaches the top edge. ApplicationWindow would inset the content by the title
    // bar's safe area; the layout below keeps clear of it with titleBarInset instead.
    readonly property bool macTitleBar: Qt.platform.os === "osx"
    readonly property real titleBarInset: titleBarProbe.SafeArea.margins.top
    topPadding: 0
    leftPadding: 0
    rightPadding: 0
    bottomPadding: 0

    required property string editorLayoutMode
    property string activeWorkspaceFolder: ""
    property string mediaFolderError: ""
    signal editorLayoutModeRequested(string mode)

    enum Page { General, Appearance, MarkdownEditor, Canvas, Experimental, About }
    property int currentPage: SettingsWindow.General
    readonly property var pages: [
        {
            title: qsTr("General"),
            icon: "sliders-horizontal.svg"
        },
        {
            title: qsTr("Appearance"),
            icon: "sun.svg"
        },
        {
            title: qsTr("Markdown Editor"),
            icon: "file-text.svg"
        },
        {
            title: qsTr("Canvas"),
            icon: "layout-dashboard.svg"
        },
        {
            title: qsTr("Experimental"),
            icon: "flask-conical.svg"
        },
        {
            title: qsTr("About"),
            icon: "info.svg"
        }
    ]

    readonly property var searchTerms: searchField.text.trim().toLowerCase().split(/\s+/).filter(Boolean)
    readonly property bool searching: searchTerms.length > 0
    readonly property bool hasResults: groups.children.some(group => group.displayed)
    readonly property bool dark: AppearanceSettings.darkTheme
    readonly property color ink: palette.windowText
    readonly property color secondaryInk: Qt.alpha(ink, 0.73)
    readonly property color accent: palette.highlight
    readonly property color selectedPageInk: AppearanceSettings.usesGrayscale ? "white" : accent
    readonly property color rule: Qt.alpha(ink, 0.12)
    readonly property color controlFill: Qt.alpha(ink, 0.055)
    readonly property color errorInk: dark ? "#e5484d" : "#dc3e42"
    // Shared column widths so resettable slider rows line up vertically.
    readonly property int defaultButtonWidth: 58
    readonly property int resettableValueWidth: 56
    readonly property int resettableSliderWidth: 320
    property ButtonTooltip hoveredTooltip: null

    function showPage(page) {
        searchField.clear()
        currentPage = page
    }

    function commitMediaFolderField() {
        const raw = mediaFolderField.text.trim()
        if (!raw.length) {
            mediaFolderError = ""
            GeneralSettings.mediaFolderPath = GeneralSettings.defaultMediaFolderPath
            mediaFolderField.text = GeneralSettings.mediaFolderPath
            return
        }
        const validation = GeneralSettings.validateMediaFolderPath(mediaFolderField.text)
        if (validation.ok) {
            mediaFolderError = ""
            GeneralSettings.mediaFolderPath = validation.normalized
            mediaFolderField.text = GeneralSettings.mediaFolderPath
        } else {
            mediaFolderError = validation.error || qsTr("Invalid folder path.")
        }
    }

    onVisibleChanged: {
        if (visible) {
            mediaFolderError = ""
            mediaFolderField.text = GeneralSettings.mediaFolderPath
        } else {
            commitMediaFolderField()
        }
    }

    onCurrentPageChanged: scroller.contentY = 0

    onActiveChanged: {
        if (!active) {
            tooltipTimer.stop();
            tooltipController.dismiss(Date.now(), false);
            if (hoveredTooltip)
                hoveredTooltip.shown = false;
            hoveredTooltip = null;
        }
    }

    HoverPreviewController {
        id: tooltipController
        initialDelayMs: 450
    }

    Timer {
        id: tooltipTimer
        onTriggered: {
            const tooltip = window.hoveredTooltip;
            if (tooltip && tooltip.hovered && tooltipController.markPreviewShown(tooltip.hoverKey))
                tooltip.shown = true;
        }
    }

    function updateButtonTooltipHover(tooltip) {
        const now = Date.now();
        if (tooltip.hovered) {
            const decision = tooltipController.hoverEnter(tooltip.hoverKey, "button-tooltip", now);
            if (decision.dismissCurrent && hoveredTooltip)
                hoveredTooltip.shown = false;
            if (decision.shouldSchedule) {
                hoveredTooltip = tooltip;
                tooltipTimer.interval = Math.max(1, decision.delayMs);
                tooltipTimer.restart();
            }
        } else {
            const decision = tooltipController.hoverExit(tooltip.hoverKey, now);
            if (decision.shouldDismiss)
                tooltip.shown = false;
            if (decision.cancelTimer) {
                tooltipTimer.stop();
                hoveredTooltip = null;
            }
        }
    }

    Shortcut {
        sequences: [StandardKey.Close]
        onActivated: window.close()
    }

    Shortcut {
        sequences: [StandardKey.Find]
        onActivated: {
            searchField.forceActiveFocus(Qt.ShortcutFocusReason)
            searchField.selectAll()
        }
    }

    Shortcut {
        id: saveShortcut
        sequences: [StandardKey.Save]
        enabled: false
    }

    Shortcut {
        sequence: "Escape"
        enabled: searchField.activeFocus || searchField.length > 0
        onActivated: {
            searchField.clear()
            searchField.focus = false
        }
    }

    component Glyph: Shape {
        id: glyph

        required property string path
        required property color tint
        implicitWidth: 16
        implicitHeight: 16

        ShapePath {
            fillColor: "transparent"
            strokeColor: glyph.tint
            strokeWidth: 1.45
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathSvg { path: glyph.path }
        }
    }

    component Metadata: Label {
        color: window.secondaryInk
        font.pixelSize: 13
        wrapMode: Text.Wrap
    }

    component SettingsRows: ColumnLayout {
        required property string searchContext
        spacing: 0
    }

    component SettingsGroup: ColumnLayout {
        id: group

        required property int page
        required property string title
        default property alias settings: rows.data
        readonly property string pageTitle: window.pages[page].title
        readonly property bool displayed: (window.searching || window.currentPage === page)
                                          && rows.children.some(row => row.matchesSearch)

        visible: displayed
        Layout.fillWidth: true
        spacing: 9

        Label {
            Layout.fillWidth: true
            Layout.leftMargin: 2
            text: window.searching ? qsTr("%1 · %2").arg(group.pageTitle).arg(group.title) : group.title
            color: window.ink
            font.pixelSize: 13
            font.weight: Font.DemiBold
            wrapMode: Text.Wrap
            Accessible.role: Accessible.Heading
        }

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: rows.implicitHeight + 2
            radius: 11
            color: Qt.alpha(window.palette.base, AppearanceSettings.panelBackgroundOpacity)
            border.color: window.rule

            SettingsRows {
                id: rows
                anchors.fill: parent
                anchors.margins: 1
                searchContext: group.pageTitle + " " + group.title
            }
        }
    }

    component SettingRow: Item {
        id: row

        required property string title
        required property string description
        property string searchKeywords: ""
        property bool available: true
        property int controlWidth: 248
        default property alias controls: controlLayout.data

        readonly property SettingsRows section: parent as SettingsRows
        readonly property string searchText: [
            section?.searchContext, title, description, searchKeywords
        ].join(" ").toLowerCase()
        readonly property bool matchesSearch: available && (!window.searching
            || window.searchTerms.every(term => searchText.includes(term)))

        visible: matchesSearch
        Layout.fillWidth: true
        implicitHeight: rowLayout.implicitHeight + 28

        Rectangle {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: 15
            anchors.rightMargin: 15
            height: 1
            color: window.rule
            visible: row.section && row.section.children.find(item => item.matchesSearch) !== row
        }

        GridLayout {
            id: rowLayout
            anchors.fill: parent
            anchors.leftMargin: 15
            anchors.rightMargin: 15
            anchors.topMargin: 14
            anchors.bottomMargin: 14
            columns: width < row.controlWidth + 160 ? 1 : 2
            columnSpacing: 18
            rowSpacing: 10

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4

                Label {
                    Layout.fillWidth: true
                    text: row.title
                    font.pixelSize: 14
                    font.weight: Font.Medium
                    color: window.ink
                    wrapMode: Text.Wrap
                }

                Metadata {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: row.description
                }
            }

            RowLayout {
                id: controlLayout
                Layout.minimumWidth: row.controlWidth
                Layout.preferredWidth: row.controlWidth
                Layout.maximumWidth: row.controlWidth
                Layout.alignment: rowLayout.columns === 1 ? Qt.AlignLeft : Qt.AlignRight
                spacing: 9
            }
        }
    }

    component SettingsButton: Basic.Button {
        id: button

        hoverEnabled: true
        padding: 8
        implicitHeight: 32
        font.pixelSize: 12
        font.weight: Font.Medium

        contentItem: Label {
            text: button.text
            font: button.font
            color: button.enabled ? window.ink : window.secondaryInk
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }

        background: Rectangle {
            radius: 6
            color: button.down || button.hovered ? window.rule : window.controlFill
            border.color: button.visualFocus ? window.accent : window.rule
        }
    }

    component ChoiceMenu: SettingsButton {
        id: choice

        required property string label
        required property var labels
        required property int currentIndex
        signal activated(int index)

        Layout.fillWidth: true
        text: labels[currentIndex] ?? ""
        Accessible.name: qsTr("%1, %2").arg(label).arg(text)
        onClicked: options.popup(choice, 0, choice.height)
        Keys.onDownPressed: options.popup(choice, 0, choice.height)

        contentItem: RowLayout {
            spacing: 6

            Label {
                Layout.fillWidth: true
                text: choice.text
                font: choice.font
                color: window.ink
                elide: Text.ElideRight
            }

            Glyph {
                tint: window.secondaryInk
                path: "M5 6L8 3L11 6 M5 10L8 13L11 10"
            }
        }

        Menu {
            id: options

            width: choice.width
            popupType: Qt.platform.os === "osx" ? Popup.Native : Popup.Item

            Instantiator {
                model: choice.labels
                onObjectAdded: (index, item) => options.insertItem(index, item)
                onObjectRemoved: (index, item) => options.removeItem(item)

                delegate: MenuItem {
                    required property int index
                    required property string modelData

                    text: modelData
                    checkable: true
                    autoExclusive: true
                    checked: index === choice.currentIndex
                    onTriggered: choice.activated(index)
                }
            }
        }
    }

    component ValueSlider: RowLayout {
        id: sliderRow

        required property string label
        property alias from: slider.from
        property alias to: slider.to
        property alias stepSize: slider.stepSize
        property alias snapMode: slider.snapMode
        property alias value: slider.value
        property int percentage: Math.round(value * 100)
        property bool showPercentage: true
        property string valueText: qsTr("%1%").arg(percentage)
        property real valueTextWidth: 44
        // Shows a trailing Default button that restores defaultValue.
        property bool resettable: false
        property real defaultValue: 0
        signal moved()
        signal resetRequested()

        Layout.fillWidth: true
        spacing: 10

        Slider {
            id: slider

            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Accessible.name: sliderRow.label
            onMoved: sliderRow.moved()
        }

        // Value bubble above the handle while hovering or dragging. Parented to
        // the window so the settings scroller doesn't clip it.
        Rectangle {
            id: valueTooltip

            readonly property Item anchorItem: slider.handle ? slider.handle : slider
            readonly property bool shown: sliderRow.visible && slider.enabled
                                          && (slider.hovered || slider.pressed)
            // Walk the parent chain so the bubble follows scrolling and dragging.
            readonly property point anchorPosition: {
                let x = 0;
                let y = 0;
                for (let item = anchorItem; item && item !== parent; item = item.parent) {
                    x += item.x;
                    y += item.y;
                }
                return Qt.point(x, y);
            }

            parent: slider.Window.window ? slider.Window.window.contentItem : null
            z: 1001
            x: parent ? Math.round(Math.max(8, Math.min(anchorPosition.x + (anchorItem.width - width) / 2,
                                                         parent.width - width - 8))) : 0
            y: Math.round(anchorPosition.y - height - 6)
            width: valueTooltipText.implicitWidth + 16
            height: Math.max(24, valueTooltipText.implicitHeight + 8)
            radius: height / 2
            color: palette.window.hslLightness < 0.5 ? "#0e0e10" : "#1c1c1e"
            border.color: Qt.alpha("white", 0.12)
            enabled: false
            visible: shown || opacity > 0
            transformOrigin: Item.Bottom
            opacity: shown ? 1 : 0
            scale: shown ? 1 : 0.96

            Behavior on opacity {
                NumberAnimation {
                    duration: valueTooltip.shown ? 130 : 100
                    easing.type: valueTooltip.shown ? Easing.OutCubic : Easing.InQuad
                }
            }

            Behavior on scale {
                NumberAnimation {
                    duration: valueTooltip.shown ? 130 : 100
                    easing.type: valueTooltip.shown ? Easing.OutCubic : Easing.InQuad
                }
            }

            Text {
                id: valueTooltipText
                anchors.centerIn: parent
                text: sliderRow.valueText
                textFormat: Text.PlainText
                color: "#f5f5f7"
                font.pixelSize: 12
                font.weight: Font.Medium
                font.features: { "tnum": 1 }
            }
        }

        Metadata {
            visible: sliderRow.showPercentage
            Layout.minimumWidth: sliderRow.valueTextWidth
            Layout.preferredWidth: sliderRow.valueTextWidth
            Layout.maximumWidth: sliderRow.valueTextWidth
            Layout.alignment: Qt.AlignVCenter
            horizontalAlignment: Text.AlignRight
            text: sliderRow.valueText
        }

        DefaultButton {
            visible: sliderRow.resettable
            Layout.alignment: Qt.AlignVCenter
            label: sliderRow.label
            enabled: Math.abs(sliderRow.value - sliderRow.defaultValue) > sliderRow.stepSize / 2
            onClicked: sliderRow.resetRequested()
        }
    }

    component EditorWidthRow: SettingRow {
        id: widthRow

        required property real value
        required property real defaultValue
        // Full Width uses the slider's maximum to mean "no limit".
        property bool maximumMeansFull: false
        signal moved(real value)

        controlWidth: window.resettableSliderWidth
        searchKeywords: qsTr("editor layout page width wide narrow column line length measure reset default")

        ValueSlider {
            label: widthRow.title
            from: MarkdownEditorSettings.minimumEditorWidth
            to: MarkdownEditorSettings.maximumEditorWidth
            stepSize: MarkdownEditorSettings.editorWidthStep
            snapMode: Slider.SnapAlways
            value: widthRow.value
            valueText: widthRow.maximumMeansFull && value >= to ? qsTr("Full") : qsTr("%1 px").arg(Math.round(value))
            valueTextWidth: window.resettableValueWidth
            resettable: true
            defaultValue: widthRow.defaultValue
            onMoved: widthRow.moved(value)
            onResetRequested: widthRow.moved(widthRow.defaultValue)
        }
    }

    component DefaultButton: Basic.Button {
        id: defaultButton

        required property string label

        text: qsTr("Default")
        hoverEnabled: true
        focusPolicy: Qt.TabFocus
        implicitWidth: window.defaultButtonWidth
        implicitHeight: 22
        leftPadding: 0
        rightPadding: 0
        topPadding: 0
        bottomPadding: 0
        font.pixelSize: 12
        font.weight: Font.Medium
        Accessible.name: qsTr("Reset %1 to default").arg(label)

        contentItem: Label {
            text: defaultButton.text
            font: defaultButton.font
            color: window.secondaryInk
            opacity: defaultButton.enabled ? 1 : 0.45
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter

            Behavior on opacity { NumberAnimation { duration: 120 } }
        }

        background: Rectangle {
            radius: height / 2
            color: !defaultButton.enabled ? "transparent"
                : defaultButton.down ? window.rule
                : defaultButton.hovered ? window.controlFill : "transparent"
            border.color: defaultButton.visualFocus ? window.accent
                : defaultButton.enabled ? window.rule : "transparent"

            Behavior on color { ColorAnimation { duration: 120 } }
        }
    }

    component BackgroundSlider: ColumnLayout {
        id: shadeSlider

        required property string label
        required property int shade
        required property color backgroundColor
        property bool canMatchApp: false
        signal shadeSelected(int shade)

        Layout.fillWidth: true
        spacing: 4

        ValueSlider {
            label: shadeSlider.label
            from: AppearanceSettings.minimumBackgroundShade
            to: AppearanceSettings.maximumBackgroundShade
            stepSize: 1
            snapMode: Slider.SnapAlways
            showPercentage: false
            // Shades are 0–255 gray levels; report them as lightness.
            percentage: Math.round(value / 255 * 100)
            value: shadeSlider.shade >= 0 ? shadeSlider.shade
                                          : Math.round(shadeSlider.backgroundColor.hslLightness * 255)
            onMoved: shadeSlider.shadeSelected(Math.round(value))
        }

        RowLayout {
            Layout.alignment: Qt.AlignRight
            spacing: 6

            SettingsButton {
                text: qsTr("Match Window")
                visible: shadeSlider.canMatchApp
                enabled: shadeSlider.shade !== AppearanceSettings.MatchAppShade
                onClicked: shadeSlider.shadeSelected(AppearanceSettings.MatchAppShade)
            }

            SettingsButton {
                text: qsTr("Theme Default")
                Accessible.name: qsTr("Reset %1 to theme default").arg(shadeSlider.label)
                enabled: shadeSlider.shade !== AppearanceSettings.ThemeShade
                onClicked: shadeSlider.shadeSelected(AppearanceSettings.ThemeShade)
            }
        }
    }

    Item {
        anchors.fill: parent
        z: 1

        PointHandler {
            onActiveChanged: {
                if (active && searchField.activeFocus
                        && !searchField.contains(searchField.mapFromItem(null, point.scenePosition)))
                    searchField.focus = false
                if (active && mediaFolderField.activeFocus
                        && !mediaFolderField.contains(mediaFolderField.mapFromItem(null, point.scenePosition)))
                    mediaFolderField.focus = false
            }
        }
    }

    NativeDialogs.FolderDialog {
        id: mediaFolderDialog
        title: qsTr("Choose Media Folder")
        onAccepted: {
            const result = GeneralSettings.resolveChosenMediaFolder(
                window.activeWorkspaceFolder, selectedFolder)
            if (!result.ok) {
                window.mediaFolderError = result.error || qsTr("Choose a folder inside the current Space.")
                return
            }
            window.mediaFolderError = ""
            if (result.isSpaceRoot) {
                GeneralSettings.mediaFolderMode = GeneralSettings.SpaceRoot
            } else {
                GeneralSettings.mediaFolderMode = GeneralSettings.SpaceSubfolder
                GeneralSettings.mediaFolderPath = result.relativePath
                mediaFolderField.text = GeneralSettings.mediaFolderPath
            }
        }
    }

    Connections {
        target: GeneralSettings
        function onMediaFolderPathChanged() {
            if (!mediaFolderField.activeFocus)
                mediaFolderField.text = GeneralSettings.mediaFolderPath
        }
    }

    // Spans the whole window, so its top safe area margin is the title bar's height.
    Item {
        id: titleBarProbe
        anchors.fill: parent
    }

    WindowTitleBar {
        id: titleBarIntegration
        window: window
        // Keeps the native title bar height; only the double-click action is used.
        enabled: false
    }

    // The empty title bar strip moves the window and zooms it on double-click.
    WindowDragArea {
        visible: window.macTitleBar && window.titleBarInset > 0
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: window.titleBarInset
        z: 2
        titleBar: titleBarIntegration
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // Runs up under the title bar; its contents start below it.
        SidebarBackground {
            id: settingsSidebarBackground

            Layout.fillHeight: true
            Layout.preferredWidth: 204
            baseColor: window.palette.window
            accentColor: window.accent

            Rectangle {
                anchors.right: parent.right
                height: parent.height
                width: 1
                color: window.rule
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 16
                anchors.topMargin: window.titleBarInset + 22
                spacing: 16

                Label {
                    Layout.leftMargin: 8
                    color: window.ink
                    text: window.title
                    font.pixelSize: 21
                    font.weight: Font.DemiBold
                    Accessible.role: Accessible.Heading
                }

                Basic.TextField {
                    id: searchField

                    Layout.fillWidth: true
                    implicitHeight: 35
                    leftPadding: 32
                    rightPadding: clearButton.visible ? 32 : 9
                    font.pixelSize: 13
                    color: window.ink
                    hoverEnabled: true
                    selectByMouse: true
                    placeholderText: qsTr("Search settings")
                    placeholderTextColor: window.secondaryInk
                    Accessible.name: placeholderText
                    onTextChanged: scroller.contentY = 0

                    background: Rectangle {
                        radius: 8
                        color: searchField.hovered || clearButton.hovered
                               ? Qt.alpha(window.ink, 0.10) : window.controlFill
                        border.color: searchField.activeFocus ? window.accent : window.rule

                        Behavior on color {
                            ColorAnimation { duration: 150; easing.type: Easing.OutCubic }
                        }
                    }

                    Glyph {
                        anchors.left: parent.left
                        anchors.leftMargin: 9
                        anchors.verticalCenter: parent.verticalCenter
                        tint: window.secondaryInk
                        path: "M10.8 6.6A4.2 4.2 0 1 1 2.4 6.6A4.2 4.2 0 1 1 10.8 6.6 M9.7 9.7L13.5 13.5"
                    }

                    Basic.ToolButton {
                        id: clearButton

                        visible: searchField.length > 0
                        anchors.right: parent.right
                        anchors.rightMargin: 3
                        anchors.verticalCenter: parent.verticalCenter
                        width: 27
                        height: 27
                        hoverEnabled: true
                        Accessible.name: qsTr("Clear search")
                        onClicked: {
                            searchField.clear()
                            searchField.forceActiveFocus()
                        }

                        background: Rectangle {
                            radius: 6
                            color: clearButton.hovered || clearButton.down ? window.rule : "transparent"
                            border.color: clearButton.visualFocus ? window.accent : "transparent"
                        }

                        Glyph {
                            anchors.centerIn: parent
                            tint: window.secondaryInk
                            path: "M4.5 4.5L11.5 11.5 M11.5 4.5L4.5 11.5"
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 3

                    Repeater {
                        model: window.pages
                        delegate: Basic.ItemDelegate {
                            id: pageButton

                            required property int index
                            required property var modelData

                            readonly property real selectionAlpha: highlighted ? AppearanceSettings.selectedBackgroundOpacity : 0.0
                            readonly property real interactionAlpha: down ? AppearanceSettings.pressedBackgroundOpacity
                                : hovered ? AppearanceSettings.hoverBackgroundOpacity : 0.0
                            readonly property real backgroundAlpha: selectionAlpha + (1.0 - selectionAlpha) * interactionAlpha

                            Layout.fillWidth: true
                            implicitHeight: 39
                            padding: 0
                            hoverEnabled: true
                            text: modelData.title
                            highlighted: index === window.currentPage && !window.searching
                            Accessible.selected: highlighted
                            onClicked: {
                                window.currentPage = index
                                searchField.clear()
                            }

                            background: Item {}

                            contentItem: Item {
                                scale: pageButton.down ? 0.97 : 1.0
                                transformOrigin: Item.Center

                                Behavior on scale {
                                    NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                                }

                                Rectangle {
                                    anchors.fill: parent
                                    radius: 8
                                    color: Qt.alpha(pageButton.highlighted ? window.accent : window.ink,
                                                    pageButton.backgroundAlpha)
                                    border.width: pageButton.visualFocus || pageButton.highlighted ? 1 : 0
                                    border.color: pageButton.visualFocus ? window.accent : settingsSidebarBackground.selectionBorderColor

                                    Behavior on color {
                                        ColorAnimation { duration: 150; easing.type: Easing.OutCubic }
                                    }
                                }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 8
                                    spacing: 9

                                    ControlsImpl.ColorImage {
                                        Layout.preferredWidth: 16
                                        Layout.preferredHeight: 16
                                        Layout.alignment: Qt.AlignVCenter
                                        source: "qrc:/qt/qml/Notes/Editor/assets/lucide/" + pageButton.modelData.icon
                                        color: pageButton.highlighted ? window.selectedPageInk : window.secondaryInk
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: pageButton.text
                                        color: pageButton.highlighted ? window.selectedPageInk : window.ink
                                        font.pixelSize: 13
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }
                }

                Item { Layout.fillHeight: true }
            }
        }

        ScrollView {
            id: settingsScrollView

            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: window.titleBarInset
            clip: true

            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
            ScrollBar.vertical: OverlayScrollBar {
                parent: settingsScrollView
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.right: parent.right
            }

            Flickable {
                id: scroller

                contentWidth: width
                contentHeight: pageContent.implicitHeight + 56
                flickableDirection: Flickable.VerticalFlick
                boundsBehavior: Flickable.StopAtBounds

                SpanInspector { id: overscrollInspector }

                Component.onCompleted: overscrollInspector.installOverscrollFilter(scroller)

                ColumnLayout {
                    id: pageContent

                    width: Math.min(scroller.width - 56, 730)
                    x: Math.round((scroller.width - width) / 2)
                    y: 28
                    spacing: 24

                    Label {
                        Layout.fillWidth: true
                        color: window.ink
                        text: window.searching ? qsTr("Search results") : window.pages[window.currentPage].title
                        font.pixelSize: 27
                        font.weight: Font.DemiBold
                        wrapMode: Text.Wrap
                        Accessible.role: Accessible.Heading
                    }

                    ColumnLayout {
                        id: groups

                        visible: window.hasResults
                        Layout.fillWidth: true
                        spacing: 20

                        SettingsGroup {
                            page: SettingsWindow.General
                            title: qsTr("Saving")

                            SettingRow {
                                id: autoSaveRow
                                title: qsTr("Auto Save")
                                description: qsTr("Automatically save changes to existing notes and canvases. When off, press %1 to save manually.")
                                    .arg(saveShortcut.nativeText)
                                searchKeywords: qsTr("autosave manual save shortcut")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: GeneralSettings.autoSave
                                    Accessible.name: autoSaveRow.title
                                    onToggled: GeneralSettings.autoSave = checked
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.General
                            title: qsTr("Media")

                            SettingRow {
                                id: mediaLocationRow
                                title: qsTr("Save media to")
                                description: qsTr("Choose where dropped, pasted, and imported images and videos are saved.")
                                searchKeywords: qsTr("media attachments images videos folder location save path space root subfolder")
                                                + " " + mediaLocationChoices.labels.join(" ")

                                ChoiceMenu {
                                    id: mediaLocationChoices
                                    label: mediaLocationRow.title
                                    labels: [
                                        qsTr("Subfolder in Space"),
                                        qsTr("Space folder"),
                                        qsTr("Same folder as current file"),
                                        qsTr("Subfolder in current file's folder")
                                    ]
                                    currentIndex: GeneralSettings.mediaFolderMode
                                    onActivated: index => {
                                        window.mediaFolderError = ""
                                        GeneralSettings.mediaFolderMode = index
                                    }
                                }
                            }

                            SettingRow {
                                id: mediaFolderPathRow
                                title: qsTr("Media folder")
                                description: GeneralSettings.mediaFolderMode === GeneralSettings.SpaceSubfolder
                                    ? qsTr("Folder inside your Space (for example, Media or Assets/Images). Created automatically when needed.")
                                    : qsTr("Subfolder created next to the current note or canvas (for example, Media or Assets).")
                                searchKeywords: qsTr("media folder path attachments images videos subfolder directory choose browse reset default")
                                available: GeneralSettings.mediaFolderMode === GeneralSettings.SpaceSubfolder
                                           || GeneralSettings.mediaFolderMode === GeneralSettings.CurrentFileSubfolder
                                controlWidth: window.resettableSliderWidth

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 6

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8

                                        Basic.TextField {
                                            id: mediaFolderField

                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            implicitHeight: 32
                                            leftPadding: 10
                                            rightPadding: 10
                                            font.pixelSize: 13
                                            color: window.ink
                                            hoverEnabled: true
                                            selectByMouse: true
                                            placeholderText: GeneralSettings.defaultMediaFolderPath
                                            placeholderTextColor: window.secondaryInk
                                            Accessible.name: mediaFolderPathRow.title
                                            Component.onCompleted: text = GeneralSettings.mediaFolderPath

                                            background: Rectangle {
                                                radius: 6
                                                color: mediaFolderField.hovered
                                                       ? Qt.alpha(window.ink, 0.10) : window.controlFill
                                                border.color: window.mediaFolderError.length > 0 ? window.errorInk
                                                    : mediaFolderField.activeFocus ? window.accent : window.rule

                                                Behavior on color {
                                                    ColorAnimation { duration: 150; easing.type: Easing.OutCubic }
                                                }
                                            }

                                            onTextEdited: {
                                                const raw = text.trim()
                                                if (!raw.length) {
                                                    window.mediaFolderError = ""
                                                    return
                                                }
                                                const validation = GeneralSettings.validateMediaFolderPath(text)
                                                if (validation.ok) {
                                                    window.mediaFolderError = ""
                                                    GeneralSettings.mediaFolderPath = validation.normalized
                                                } else {
                                                    window.mediaFolderError = validation.error || qsTr("Invalid folder path.")
                                                }
                                            }

                                            onEditingFinished: window.commitMediaFolderField()
                                            onActiveFocusChanged: {
                                                if (!activeFocus)
                                                    window.commitMediaFolderField()
                                            }
                                            Keys.onEscapePressed: {
                                                window.mediaFolderError = ""
                                                text = GeneralSettings.mediaFolderPath
                                                focus = false
                                            }
                                        }

                                        SettingsButton {
                                            id: chooseMediaFolderButton
                                            visible: GeneralSettings.mediaFolderMode === GeneralSettings.SpaceSubfolder
                                                     && window.activeWorkspaceFolder.length > 0
                                            text: qsTr("Choose…")
                                            Accessible.name: qsTr("Choose media folder in current Space")
                                            onClicked: {
                                                window.mediaFolderError = ""
                                                mediaFolderDialog.currentFolder = window.activeWorkspaceFolder
                                                mediaFolderDialog.open()
                                            }
                                        }

                                        DefaultButton {
                                            Layout.alignment: Qt.AlignVCenter
                                            label: mediaFolderPathRow.title
                                            enabled: GeneralSettings.mediaFolderPath !== GeneralSettings.defaultMediaFolderPath
                                                     || mediaFolderField.text !== GeneralSettings.defaultMediaFolderPath
                                                     || window.mediaFolderError.length > 0
                                            onClicked: {
                                                window.mediaFolderError = ""
                                                GeneralSettings.mediaFolderPath = GeneralSettings.defaultMediaFolderPath
                                                mediaFolderField.text = GeneralSettings.mediaFolderPath
                                            }
                                        }
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        visible: window.mediaFolderError.length > 0
                                        text: window.mediaFolderError
                                        color: window.errorInk
                                        font.pixelSize: 12
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.General
                            title: qsTr("Startup")

                            SettingRow {
                                id: loginRow
                                title: qsTr("Open at login")
                                description: qsTr("Launch HappyNotes when you sign in. Coming in a future release.")
                                searchKeywords: qsTr("open on startup boot login item start automatically")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    enabled: false
                                    Accessible.name: loginRow.title
                                }
                            }

                            SettingRow {
                                id: restoreRow
                                title: qsTr("Restore previous windows")
                                description: qsTr("HappyNotes reopens your last workspace and tabs. A preference is planned.")
                                searchKeywords: qsTr("session reopen")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    enabled: false
                                    checked: true
                                    Accessible.name: restoreRow.title
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Appearance
                            title: qsTr("Theme and color")

                            SettingRow {
                                id: themeRow
                                title: qsTr("Theme")
                                description: qsTr("Follow your system or choose a light or dark theme.")
                                searchKeywords: themeChoices.labels.join(" ")

                                ChoiceMenu {
                                    id: themeChoices
                                    label: themeRow.title
                                    labels: [qsTr("System"), qsTr("Light"), qsTr("Dark")]
                                    currentIndex: AppearanceSettings.theme
                                    onActivated: index => AppearanceSettings.theme = index
                                }
                            }

                            SettingRow {
                                id: primaryColorRow
                                title: qsTr("Accent color")
                                description: qsTr("Choose the accent color used for highlights, links, and selections.")
                                searchKeywords: qsTr("primary colour tint gray grey monochrome") + " "
                                                + AppearanceSettings.primaryColorPresets.map(preset => preset.name).join(" ")

                                RowLayout {
                                    spacing: 4

                                    Repeater {
                                        model: AppearanceSettings.primaryColorPresets

                                        Basic.RadioButton {
                                            id: swatch

                                            required property var modelData
                                            implicitWidth: 24
                                            implicitHeight: 32
                                            padding: 0
                                            hoverEnabled: true
                                            checked: Qt.colorEqual(AppearanceSettings.primaryColor, modelData.color)
                                            Accessible.name: modelData.name
                                            onClicked: AppearanceSettings.primaryColor = modelData.color

                                            ButtonTooltip {
                                                anchorItem: swatch
                                                hoverHost: window
                                                hoverKey: swatch.modelData.color.toString()
                                                hovered: window.active && window.visible && swatch.visible
                                                         && swatch.hovered && !swatch.down
                                                text: swatch.modelData.name
                                            }

                                            indicator: Rectangle {
                                                anchors.centerIn: parent
                                                width: 24
                                                height: 24
                                                radius: width / 2
                                                color: "transparent"
                                                border.width: swatch.visualFocus ? 2 : 1
                                                border.color: swatch.checked || swatch.visualFocus ? window.ink
                                                    : swatch.hovered ? window.rule : "transparent"

                                                Rectangle {
                                                    anchors.centerIn: parent
                                                    width: 18
                                                    height: 18
                                                    radius: width / 2
                                                    color: swatch.modelData.color
                                                    border.color: Qt.alpha(window.ink, 0.18)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Appearance
                            title: qsTr("Window style")

                            SettingRow {
                                id: styleRow
                                title: qsTr("Window style")
                                description: qsTr("Choose the material behind app windows.")
                                searchKeywords: styleChoices.labels.join(" ")

                                ChoiceMenu {
                                    id: styleChoices
                                    label: styleRow.title
                                    labels: [qsTr("Solid"), qsTr("Blur"), qsTr("Liquid Glass")]
                                    currentIndex: AppearanceSettings.windowStyle
                                    onActivated: index => AppearanceSettings.windowStyle = index
                                }
                            }

                            SettingRow {
                                id: blurBackgroundRow
                                title: qsTr("Backdrop opacity")
                                description: qsTr("Adjust how much window background color covers the Blur backdrop.")
                                searchKeywords: qsTr("theme background blur transparency translucent reset default")
                                available: AppearanceSettings.windowStyle === AppearanceSettings.Blur
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: blurBackgroundRow.title
                                    value: AppearanceSettings.blurBackgroundOpacity
                                    stepSize: 0.01
                                    snapMode: Slider.SnapAlways
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: AppearanceSettings.defaultBlurBackgroundOpacity
                                    onMoved: AppearanceSettings.blurBackgroundOpacity = value
                                    onResetRequested: AppearanceSettings.blurBackgroundOpacity = defaultValue
                                }
                            }

                            SettingRow {
                                id: glassTintRow
                                title: qsTr("Glass tint")
                                description: qsTr("Adjust the dark tint strength for Liquid Glass windows.")
                                searchKeywords: qsTr("liquid glass tint dark opacity reset default")
                                available: AppearanceSettings.windowStyle === AppearanceSettings.LiquidGlass
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: glassTintRow.title
                                    value: AppearanceSettings.glassTint
                                    stepSize: 0.01
                                    snapMode: Slider.SnapAlways
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: AppearanceSettings.defaultGlassTint
                                    onMoved: AppearanceSettings.glassTint = value
                                    onResetRequested: AppearanceSettings.glassTint = defaultValue
                                }
                            }

                            SettingRow {
                                id: panelOpacityRow
                                title: qsTr("Panel opacity")
                                description: qsTr("Adjust how opaque editor pages and panels are over the Blur or Liquid Glass backdrop.")
                                searchKeywords: qsTr("editor panels transparency translucent background reset default")
                                available: AppearanceSettings.translucent
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: panelOpacityRow.title
                                    value: AppearanceSettings.panelBackgroundOpacity
                                    stepSize: 0.01
                                    snapMode: Slider.SnapAlways
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: AppearanceSettings.defaultPanelBackgroundOpacity
                                    onMoved: AppearanceSettings.panelBackgroundOpacity = value
                                    onResetRequested: AppearanceSettings.panelBackgroundOpacity = defaultValue
                                }
                            }

                            SettingRow {
                                id: sidebarOpacityRow
                                title: qsTr("Sidebar opacity")
                                description: qsTr("Adjust how much window color covers sidebars. Lower values let more of the backdrop and blurred content behind them show through.")
                                searchKeywords: qsTr("sidebar docked floating opacity transparency translucent background tint reset default")
                                // Sidebars have something to show through them in translucent window
                                // styles, or with floating sidebar blur; otherwise they stay near-opaque.
                                available: AppearanceSettings.translucent
                                    || (GeneralSettings.floatingSidebars && GeneralSettings.sidebarBlur)
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: sidebarOpacityRow.title
                                    value: GeneralSettings.sidebarOpacity
                                    stepSize: 0.01
                                    snapMode: Slider.SnapAlways
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: GeneralSettings.defaultSidebarOpacity
                                    onMoved: GeneralSettings.sidebarOpacity = value
                                    onResetRequested: GeneralSettings.sidebarOpacity = defaultValue
                                }
                            }

                            SettingRow {
                                id: sidebarBorderOpacityRow
                                title: qsTr("Sidebar border opacity")
                                description: qsTr("Adjust how visible the outline of floating sidebars is. It brightens a little while the pointer is over a sidebar.")
                                searchKeywords: qsTr("sidebar floating border outline stroke edge opacity hover reset default")
                                available: GeneralSettings.floatingSidebars
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: sidebarBorderOpacityRow.title
                                    value: GeneralSettings.sidebarBorderOpacity
                                    stepSize: 0.01
                                    snapMode: Slider.SnapAlways
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: GeneralSettings.defaultSidebarBorderOpacity
                                    onMoved: GeneralSettings.sidebarBorderOpacity = value
                                    onResetRequested: GeneralSettings.sidebarBorderOpacity = defaultValue
                                }
                            }

                            SettingRow {
                                id: sidebarBlurRadiusRow
                                title: qsTr("Blur intensity")
                                description: qsTr("How strongly content behind sidebars and canvas zoom buttons is blurred.")
                                searchKeywords: qsTr("sidebar floating blur radius intensity strength amount frosted glass translucent zoom buttons canvas reset default")
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: sidebarBlurRadiusRow.title
                                    from: GeneralSettings.minimumSidebarBlurRadius
                                    to: GeneralSettings.maximumSidebarBlurRadius
                                    stepSize: 1
                                    snapMode: Slider.SnapAlways
                                    value: GeneralSettings.sidebarBlurRadius
                                    valueText: qsTr("%1 px").arg(Math.round(value))
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: GeneralSettings.defaultSidebarBlurRadius
                                    onMoved: GeneralSettings.sidebarBlurRadius = Math.round(value)
                                    onResetRequested: GeneralSettings.sidebarBlurRadius = defaultValue
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Appearance
                            title: qsTr("Backgrounds")

                            SettingRow {
                                id: appBackgroundRow
                                title: qsTr("Window background")
                                description: window.dark ? qsTr("Background shade for the dark theme.")
                                                         : qsTr("Background shade for the light theme.")
                                searchKeywords: qsTr("app shade color charcoal pure black gray white theme default")

                                BackgroundSlider {
                                    label: appBackgroundRow.title
                                    shade: AppearanceSettings.appBackgroundShade
                                    backgroundColor: window.palette.window
                                    onShadeSelected: shade => AppearanceSettings.appBackgroundShade = shade
                                }
                            }

                            SettingRow {
                                id: panelBackgroundRow
                                title: qsTr("Editor and panel background")
                                description: window.dark
                                    ? qsTr("Background shade for editor pages, continuous layout, and settings panels in the dark theme.")
                                    : qsTr("Background shade for editor pages, continuous layout, and settings panels in the light theme.")
                                searchKeywords: qsTr("panels shade color match window match app theme default")

                                BackgroundSlider {
                                    label: panelBackgroundRow.title
                                    shade: AppearanceSettings.panelBackgroundShade
                                    backgroundColor: window.palette.base
                                    canMatchApp: true
                                    onShadeSelected: shade => AppearanceSettings.panelBackgroundShade = shade
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Appearance
                            title: qsTr("Interaction feedback")

                            SettingRow {
                                id: selectedOpacityRow
                                title: qsTr("Selected background opacity")
                                description: qsTr("Adjust the background tint for active tabs, selected file rows, and the active settings page.")
                                searchKeywords: qsTr("active selection highlight reset default")
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: selectedOpacityRow.title
                                    stepSize: 0.01
                                    snapMode: Slider.SnapAlways
                                    value: AppearanceSettings.selectedBackgroundOpacity
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: AppearanceSettings.defaultSelectedBackgroundOpacity
                                    onMoved: AppearanceSettings.selectedBackgroundOpacity = value
                                    onResetRequested: AppearanceSettings.selectedBackgroundOpacity = defaultValue
                                }
                            }

                            SettingRow {
                                id: hoverOpacityRow
                                title: qsTr("Hover background opacity")
                                description: qsTr("Adjust hover backgrounds for file rows, tabs, and navigation buttons.")
                                searchKeywords: qsTr("pointer mouse reset default")
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: hoverOpacityRow.title
                                    stepSize: 0.01
                                    snapMode: Slider.SnapAlways
                                    value: AppearanceSettings.hoverBackgroundOpacity
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: AppearanceSettings.defaultHoverBackgroundOpacity
                                    onMoved: AppearanceSettings.hoverBackgroundOpacity = value
                                    onResetRequested: AppearanceSettings.hoverBackgroundOpacity = defaultValue
                                }
                            }

                            SettingRow {
                                id: clickOpacityRow
                                title: qsTr("Pressed background opacity")
                                description: qsTr("Adjust the background tint while pressing a file row, tab, or navigation button.")
                                searchKeywords: qsTr("click intensity pointer mouse reset default")
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: clickOpacityRow.title
                                    stepSize: 0.01
                                    snapMode: Slider.SnapAlways
                                    value: AppearanceSettings.clickBackgroundOpacity
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: AppearanceSettings.defaultClickBackgroundOpacity
                                    onMoved: AppearanceSettings.clickBackgroundOpacity = value
                                    onResetRequested: AppearanceSettings.clickBackgroundOpacity = defaultValue
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.MarkdownEditor
                            title: qsTr("Layout and text")

                            SettingRow {
                                id: layoutRow
                                title: qsTr("Editor layout")
                                description: qsTr("Use separate pages, one long page, or the full editor width.")
                                searchKeywords: layoutChoices.labels.join(" ")

                                ChoiceMenu {
                                    id: layoutChoices
                                    label: layoutRow.title

                                    readonly property var modes: ["page", "singlePage", "continuous"]
                                    labels: [qsTr("Paginated"), qsTr("Single Page"), qsTr("Full Width")]
                                    currentIndex: modes.indexOf(window.editorLayoutMode)
                                    onActivated: index => window.editorLayoutModeRequested(modes[index])
                                }
                            }

                            EditorWidthRow {
                                title: qsTr("Paginated width")
                                description: qsTr("Page width for the Paginated layout.")
                                value: MarkdownEditorSettings.paginatedEditorWidth
                                defaultValue: MarkdownEditorSettings.defaultPageEditorWidth
                                onMoved: value => MarkdownEditorSettings.paginatedEditorWidth = value
                            }

                            EditorWidthRow {
                                title: qsTr("Single Page width")
                                description: qsTr("Page width for the Single Page layout.")
                                value: MarkdownEditorSettings.singlePageEditorWidth
                                defaultValue: MarkdownEditorSettings.defaultPageEditorWidth
                                onMoved: value => MarkdownEditorSettings.singlePageEditorWidth = value
                            }

                            EditorWidthRow {
                                title: qsTr("Full Width text width")
                                description: qsTr("Text width limit for the Full Width layout.")
                                maximumMeansFull: true
                                value: MarkdownEditorSettings.fullWidthEditorWidth
                                defaultValue: MarkdownEditorSettings.defaultFullWidthEditorWidth
                                onMoved: value => MarkdownEditorSettings.fullWidthEditorWidth = value
                            }

                            SettingRow {
                                id: textSizeRow
                                title: qsTr("Font size")
                                description: qsTr("Scale text in the Markdown editor.")
                                searchKeywords: qsTr("text size zoom typography reset default")
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: textSizeRow.title
                                    from: MarkdownEditorSettings.minimumTextScale
                                    to: MarkdownEditorSettings.maximumTextScale
                                    stepSize: MarkdownEditorSettings.textScaleStep
                                    snapMode: Slider.SnapAlways
                                    value: MarkdownEditorSettings.textScale
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: MarkdownEditorSettings.defaultTextScale
                                    onMoved: MarkdownEditorSettings.textScale = value
                                    onResetRequested: MarkdownEditorSettings.textScale = defaultValue
                                }
                            }

                            SettingRow {
                                id: mediaAlignmentRow
                                title: qsTr("Media alignment")
                                description: qsTr("Align images and videos to the left or center of the page.")
                                searchKeywords: qsTr("image video photo picture media center left") + " "
                                                + mediaAlignmentChoices.labels.join(" ")

                                ChoiceMenu {
                                    id: mediaAlignmentChoices
                                    label: mediaAlignmentRow.title
                                    labels: [qsTr("Left"), qsTr("Center")]
                                    currentIndex: MarkdownEditorSettings.mediaAlignment
                                    onActivated: index => MarkdownEditorSettings.mediaAlignment = index
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.MarkdownEditor
                            title: qsTr("Editing")

                            SettingRow {
                                id: editingRow
                                title: qsTr("Default editing mode")
                                description: qsTr("Choose how Markdown files open.")
                                searchKeywords: editingChoices.labels.join(" ")

                                ChoiceMenu {
                                    id: editingChoices
                                    label: editingRow.title
                                    labels: [qsTr("Live Preview"), qsTr("Source Mode")]
                                    currentIndex: MarkdownEditorSettings.defaultSourceMode ? 1 : 0
                                    onActivated: index => MarkdownEditorSettings.defaultSourceMode = index === 1
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Canvas
                            title: qsTr("Background")

                            SettingRow {
                                id: canvasGridDotsRow
                                title: qsTr("Show grid dots")
                                description: qsTr("Draw a grid of dots behind the objects on the canvas. The grid moves and zooms with the canvas.")
                                searchKeywords: qsTr("canvas grid dots dotted background pattern")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: AppearanceSettings.canvasGridDots
                                    onToggled: AppearanceSettings.canvasGridDots = checked
                                    Accessible.name: canvasGridDotsRow.title
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Canvas
                            title: qsTr("Objects")

                            SettingRow {
                                id: canvasObjectGuidelinesRow
                                title: qsTr("Object guidelines")
                                description: qsTr("Show alignment and equal-spacing guides and snap objects while moving or resizing. Hold %1 while dragging to bypass snapping, or hold %2 to measure distances.")
                                    .arg(Qt.platform.os === "osx" ? "⌘" : qsTr("Ctrl"))
                                    .arg(Qt.platform.os === "osx" ? "⌥" : qsTr("Alt"))
                                searchKeywords: qsTr("canvas object guidelines smart guides snap snapping align alignment spacing distance measure figma")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: AppearanceSettings.canvasObjectGuidelines
                                    onToggled: AppearanceSettings.canvasObjectGuidelines = checked
                                    Accessible.name: canvasObjectGuidelinesRow.title
                                }
                            }

                            SettingRow {
                                id: canvasCornerRadiusRow
                                title: qsTr("Corner radius")
                                description: qsTr("Round the corners of objects on the canvas. The radius is a percentage of the object's shorter side, so corners look the same at any size.")
                                searchKeywords: qsTr("canvas object card corner radius rounded round square border reset default")
                                controlWidth: window.resettableSliderWidth

                                ValueSlider {
                                    label: canvasCornerRadiusRow.title
                                    from: AppearanceSettings.minimumCanvasCornerRadius
                                    to: AppearanceSettings.maximumCanvasCornerRadius
                                    stepSize: 1
                                    snapMode: Slider.SnapAlways
                                    value: AppearanceSettings.canvasCornerRadius
                                    valueText: qsTr("%1%").arg(Math.round(value))
                                    valueTextWidth: window.resettableValueWidth
                                    resettable: true
                                    defaultValue: AppearanceSettings.defaultCanvasCornerRadius
                                    onMoved: AppearanceSettings.canvasCornerRadius = Math.round(value)
                                    onResetRequested: AppearanceSettings.canvasCornerRadius = defaultValue
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Canvas
                            title: qsTr("Text objects")

                            SettingRow {
                                id: canvasMarkdownSyntaxRow
                                title: qsTr("Show Markdown syntax")
                                description: qsTr("Reveal Markdown markers such as ** and # around the caret while editing text objects. When off, formatting stays rendered and the markers stay hidden.")
                                searchKeywords: qsTr("canvas text markdown syntax markers hide asterisks rich text")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: AppearanceSettings.canvasMarkdownSyntax
                                    onToggled: AppearanceSettings.canvasMarkdownSyntax = checked
                                    Accessible.name: canvasMarkdownSyntaxRow.title
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Canvas
                            title: qsTr("Hover")

                            SettingRow {
                                id: canvasHoverLabelsRow
                                title: qsTr("Show file details on hover")
                                description: qsTr("Show the file name and details when hovering an object.")
                                searchKeywords: qsTr("canvas hover label file name details")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: AppearanceSettings.canvasHoverLabels
                                    onToggled: AppearanceSettings.canvasHoverLabels = checked
                                    Accessible.name: canvasHoverLabelsRow.title
                                }
                            }

                            SettingRow {
                                id: canvasHoverScaleRow
                                title: qsTr("Enlarge objects on hover")
                                description: qsTr("Slightly scale up objects under the pointer.")
                                searchKeywords: qsTr("canvas hover scale enlarge zoom")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: AppearanceSettings.canvasHoverScale
                                    onToggled: AppearanceSettings.canvasHoverScale = checked
                                    Accessible.name: canvasHoverScaleRow.title
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Canvas
                            title: qsTr("Navigation")

                            SettingRow {
                                id: canvasMinimapRow
                                title: qsTr("Show minimap")
                                description: qsTr("Show an overview of the whole canvas in the corner, with a frame around the part you are looking at. Click or drag in it to move there.")
                                searchKeywords: qsTr("canvas minimap overview map navigator viewport navigation")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: GeneralSettings.canvasMinimap
                                    onToggled: GeneralSettings.canvasMinimap = checked
                                    Accessible.name: canvasMinimapRow.title
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Experimental
                            title: qsTr("Window layout")

                            SettingRow {
                                id: fullWidthToolbarRow
                                title: qsTr("Full-width toolbar")
                                description: qsTr("Span the top toolbar across the entire window width with left and right sidebars positioned below it.")
                                searchKeywords: qsTr("experimental toolbar tab bar header sidebar layout full width 100%")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: GeneralSettings.fullWidthToolbar
                                    onToggled: GeneralSettings.fullWidthToolbar = checked
                                    Accessible.name: fullWidthToolbarRow.title
                                }
                            }

                            SettingRow {
                                id: floatingSidebarsRow
                                title: qsTr("Floating sidebars")
                                description: qsTr("Display docked left and right sidebars as inset floating cards with rounded corners.")
                                searchKeywords: qsTr("experimental sidebar floating rounded corners card inset layout")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: GeneralSettings.floatingSidebars
                                    onToggled: GeneralSettings.floatingSidebars = checked
                                    Accessible.name: floatingSidebarsRow.title
                                }
                            }

                            SettingRow {
                                id: sidebarBlurRow
                                title: qsTr("Sidebar blur")
                                description: qsTr("Blur the content behind floating sidebars.")
                                searchKeywords: qsTr("experimental sidebar floating blur frosted glass translucent backdrop")
                                available: GeneralSettings.floatingSidebars
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: GeneralSettings.sidebarBlur
                                    onToggled: GeneralSettings.sidebarBlur = checked
                                    Accessible.name: sidebarBlurRow.title
                                }
                            }

                            SettingRow {
                                id: spaceSwitcherInSidebarRow
                                title: qsTr("Space switcher in sidebar")
                                description: qsTr("Move the Space switcher to the bottom of the left sidebar, below any docked panels. It returns to the toolbar while the left sidebar is closed.")
                                searchKeywords: qsTr("experimental space switcher workspace vault sidebar bottom left explorer layout")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: GeneralSettings.spaceSwitcherInSidebar
                                    onToggled: GeneralSettings.spaceSwitcherInSidebar = checked
                                    Accessible.name: spaceSwitcherInSidebarRow.title
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.Experimental
                            title: qsTr("Canvas")

                            SettingRow {
                                id: canvasNameLabelsRow
                                title: qsTr("Names below objects")
                                description: qsTr("Always show the name of every object below it on the canvas, like folders do, instead of on hover.")
                                searchKeywords: qsTr("experimental canvas name label title file image video media markdown note link website text folder hover tooltip")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    checked: GeneralSettings.canvasNameLabels
                                    onToggled: GeneralSettings.canvasNameLabels = checked
                                    Accessible.name: canvasNameLabelsRow.title
                                }
                            }
                        }

                        ColumnLayout {
                            id: aboutHeroGroup

                            readonly property string searchText: [
                                window.pages[SettingsWindow.About].title,
                                qsTr("HappyNotes"),
                                qsTr("Version"),
                                Qt.application.version,
                                qsTr("A beautiful, free & open-source notes app to write what's on your mind and brainstorm freely.")
                            ].join(" ").toLowerCase()
                            readonly property bool displayed: window.searching
                                ? window.searchTerms.every(term => searchText.includes(term))
                                : window.currentPage === SettingsWindow.About

                            visible: displayed
                            Layout.fillWidth: true
                            spacing: 9

                            Label {
                                visible: window.searching
                                Layout.fillWidth: true
                                Layout.leftMargin: 2
                                text: qsTr("%1 · %2").arg(window.pages[SettingsWindow.About].title).arg(qsTr("HappyNotes"))
                                color: window.ink
                                font.pixelSize: 13
                                font.weight: Font.DemiBold
                                wrapMode: Text.Wrap
                                Accessible.role: Accessible.Heading
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: aboutHeroRow.implicitHeight + 40
                                radius: 11
                                color: Qt.alpha(window.palette.base, AppearanceSettings.panelBackgroundOpacity)
                                border.color: window.rule

                                RowLayout {
                                    id: aboutHeroRow
                                    anchors.fill: parent
                                    anchors.margins: 20
                                    spacing: 18

                                    Image {
                                        Layout.preferredWidth: 72
                                        Layout.preferredHeight: 72
                                        Layout.alignment: Qt.AlignVCenter
                                        source: "qrc:/qt/qml/Notes/Editor/assets/happynotes-logo.svg"
                                        sourceSize.width: Math.ceil(72 * Screen.devicePixelRatio)
                                        sourceSize.height: Math.ceil(72 * Screen.devicePixelRatio)
                                        fillMode: Image.PreserveAspectFit
                                        smooth: true
                                        mipmap: true
                                        Accessible.role: Accessible.Graphic
                                        Accessible.name: qsTr("HappyNotes logo")
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignVCenter
                                        spacing: 4

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8

                                            Label {
                                                text: qsTr("HappyNotes")
                                                color: window.ink
                                                font.pixelSize: 20
                                                font.weight: Font.DemiBold
                                            }

                                            Rectangle {
                                                Layout.alignment: Qt.AlignVCenter
                                                implicitWidth: versionBadgeLabel.implicitWidth + 14
                                                implicitHeight: versionBadgeLabel.implicitHeight + 6
                                                radius: height / 2
                                                color: window.controlFill
                                                border.color: window.rule

                                                Label {
                                                    id: versionBadgeLabel
                                                    anchors.centerIn: parent
                                                    text: qsTr("Version %1").arg(Qt.application.version)
                                                    color: window.secondaryInk
                                                    font.pixelSize: 12
                                                    font.weight: Font.Medium
                                                }
                                            }
                                        }

                                        Metadata {
                                            Layout.fillWidth: true
                                            text: qsTr("A beautiful, free & open-source notes app to write what's on your mind and brainstorm freely.")
                                        }
                                    }
                                }
                            }
                        }

                        SettingsGroup {
                            page: SettingsWindow.About
                            title: qsTr("Software updates")

                            SettingRow {
                                title: qsTr("Check for updates")
                                description: qsTr("Update checks will be available in a future release.")
                                searchKeywords: qsTr("upgrade release")
                                controlWidth: 154

                                SettingsButton {
                                    Layout.fillWidth: true
                                    enabled: false
                                    text: qsTr("Check for Updates")
                                }
                            }

                            SettingRow {
                                id: automaticUpdatesRow
                                title: qsTr("Automatic updates")
                                description: qsTr("Keep HappyNotes up to date automatically. Coming in a future release.")
                                controlWidth: 72

                                Switch {
                                    Layout.alignment: Qt.AlignRight
                                    enabled: false
                                    Accessible.name: automaticUpdatesRow.title
                                }
                            }
                        }
                    }

                    Metadata {
                        Layout.fillWidth: true
                        visible: !window.hasResults
                        text: qsTr("No settings match your search. Try a different term.")
                    }
                }
            }
        }
    }
}

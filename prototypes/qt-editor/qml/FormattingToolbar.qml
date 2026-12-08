pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl as ControlsImpl
import Notes.Editor

// Floating formatting pill at the bottom of a note. It slides and fades with `shown`.
Item {
    id: toolbar

    required property real availableWidth
    required property bool shown
    required property bool inTable
    // Bitmask from SpanInspector.activeFormats.
    required property int activeFormats
    required property var insertCommands
    required property Item blurSource
    required property var tooltipHost
    required property string tooltipKey
    property real devicePixelRatio: 1
    property bool darkMode: false

    readonly property real bottomMargin: 16
    readonly property bool menuOpen: menu.opened
    // Keep the last state while the toolbar fades out, when the caller stops updating it.
    property int displayedFormats: 0
    readonly property int blockIndex: displayedFormats >> 8
    readonly property bool inCode: blockIndex === 11
    readonly property var blockIds: ["text", "h1", "h2", "h3", "h4", "h5", "h6", "quote", "bullet", "numbered", "task"]
    readonly property var blockNames: [
        qsTr("Text"), qsTr("Heading 1"), qsTr("Heading 2"), qsTr("Heading 3"), qsTr("Heading 4"),
        qsTr("Heading 5"), qsTr("Heading 6"), qsTr("Quote"), qsTr("Bullet List"), qsTr("Numbered List"),
        qsTr("Checklist"), qsTr("Code"), qsTr("Mixed")
    ]
    readonly property var blockEntries: [
        { id: "text", icon: "pilcrow", name: qsTr("Text") },
        { id: "h1", icon: "heading-1", name: qsTr("Heading 1") },
        { id: "h2", icon: "heading-2", name: qsTr("Heading 2") },
        { id: "h3", icon: "heading-3", name: qsTr("Heading 3") },
        { id: "bullet", icon: "list", name: qsTr("Bullet List") },
        { id: "numbered", icon: "list-ordered", name: qsTr("Numbered List") },
        { id: "task", icon: "list-todo", name: qsTr("Checklist") },
        { id: "quote", icon: "text-quote", name: qsTr("Quote") },
        { id: "strikethrough", icon: displayedFormats & 32 ? "check" : "strikethrough", name: qsTr("Strikethrough") },
        { id: "highlight", icon: displayedFormats & 64 ? "check" : "highlighter", name: qsTr("Highlight") }
    ]

    // Narrow notes drop the lists, then the link. Both stay available in the menus.
    readonly property real baseWidth: blockButton.width + styleButtons.width + insertButton.width + 2 * separatorWidth + 8
    readonly property real separatorWidth: 9
    readonly property bool showLink: baseWidth + linkButton.width <= availableWidth
    readonly property bool showLists: baseWidth + linkButton.width + listButtons.width + separatorWidth <= availableWidth

    signal formatRequested(string action)

    function openMenu(button, entries, selectedId) {
        menu.anchorButton = button
        menu.selectedId = selectedId
        menu.entries = entries
        menu.resetHighlight(Math.max(0, entries.findIndex(entry => entry.id === selectedId)))
        const position = button.mapToItem(menu.parent, 0, 0)
        menu.x = Math.max(8, Math.min(position.x, menu.parent.width - menu.width - 8))
        menu.bottomEdge = toolbar.parent.mapToItem(menu.parent, 0, toolbar.parent.height).y
            - toolbar.bottomMargin - toolbar.height - 6
        menu.open()
    }

    // The editor keeps the focus while a menu is open and passes its keys here.
    function handleMenuKey(event, modifiers) {
        if (!menu.opened || [Qt.Key_Shift, Qt.Key_Control, Qt.Key_Alt, Qt.Key_Meta].includes(event.key))
            return false
        if (modifiers === Qt.NoModifier && menu.handleNavigationKey(event.key))
            return true
        menu.close()
        return event.key === Qt.Key_Escape
    }

    onActiveFormatsChanged: if (shown) displayedFormats = activeFormats
    onShownChanged: {
        if (shown)
            displayedFormats = activeFormats
        else
            menu.close()
    }

    width: content.width + 8
    height: 38
    // Animate only the offset so that window resizes move the toolbar directly.
    property real slideOffset: shown ? 0 : height / 2 + bottomMargin
    y: parent.height - height - bottomMargin + slideOffset
    opacity: shown ? 1 : 0
    visible: opacity > 0

    Behavior on slideOffset {
        NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
    }
    Behavior on opacity {
        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
    }

    HoverHandler {
        cursorShape: Qt.ArrowCursor
    }

    // The captured text has no background, so hide the sharp text behind its blurred copy.
    Rectangle {
        anchors.fill: parent
        radius: background.radius
        color: background.surfaceColor
    }

    SidebarBlurBackdrop {
        anchors.fill: parent
        sourceItem: toolbar.blurSource
        sourceX: toolbar.x
        sourceY: toolbar.y
        blurRadius: 32
        cornerRadius: background.radius
        devicePixelRatio: toolbar.devicePixelRatio
    }

    Rectangle {
        id: background
        readonly property color surfaceColor: toolbar.darkMode
            ? Qt.tint(palette.window, Qt.alpha("#ffffff", 0.06)) : palette.base
        anchors.fill: parent
        radius: height / 2
        color: Qt.alpha(surfaceColor, 0.78)
        border.color: Qt.alpha(palette.windowText, toolbar.darkMode ? 0.16 : 0.14)
    }

    // Keep presses on the pill away from the text below.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
    }

    Row {
        id: content
        x: 4
        anchors.verticalCenter: parent.verticalCenter

        FormatButton {
            id: blockButton
            width: 124
            enabled: !toolbar.inTable && !toolbar.inCode
            Accessible.name: qsTr("Block type")
            tooltipId: "block"
            opensMenu: true
            // The icon buttons' scale would move this wide button's edges too far.
            pressedScale: 0.97

            contentItem: Item {
                scale: blockButton.visualScale
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 11
                    anchors.right: chevron.left
                    anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    text: toolbar.inTable ? qsTr("Table") : toolbar.blockNames[toolbar.blockIndex]
                    elide: Text.ElideRight
                    font.pixelSize: 13
                    color: blockButton.inkColor
                }
                ControlsImpl.ColorImage {
                    id: chevron
                    anchors.right: parent.right
                    anchors.rightMargin: 9
                    anchors.verticalCenter: parent.verticalCenter
                    width: 12
                    height: 12
                    rotation: 90
                    sourceSize: Qt.size(24, 24)
                    source: "qrc:/qt/qml/Notes/Editor/assets/lucide/chevron-right.svg"
                    color: Qt.alpha(blockButton.inkColor, blockButton.inkColor.a * 0.65)
                }
            }
            onMenuRequested: toolbar.openMenu(blockButton, toolbar.blockEntries,
                toolbar.blockIds[toolbar.blockIndex] ?? null)
        }

        Separator {}

        Row {
            id: styleButtons
            FormatButton {
                icon.name: "bold"
                Accessible.name: qsTr("Bold")
                tooltipId: "bold"
                tooltipShortcut: "Ctrl+B"
                enabled: !toolbar.inCode
                highlighted: (toolbar.displayedFormats & 1) !== 0
                onClicked: toolbar.formatRequested("toggleBold")
            }
            FormatButton {
                icon.name: "italic"
                Accessible.name: qsTr("Italic")
                tooltipId: "italic"
                tooltipShortcut: "Ctrl+I"
                enabled: !toolbar.inCode
                highlighted: (toolbar.displayedFormats & 2) !== 0
                onClicked: toolbar.formatRequested("toggleItalic")
            }
        }

        FormatButton {
            id: linkButton
            visible: toolbar.showLink
            icon.name: "link"
            Accessible.name: highlighted ? qsTr("Remove link") : qsTr("Link")
            tooltipId: "link"
            enabled: !toolbar.inTable && !toolbar.inCode
            highlighted: (toolbar.displayedFormats & 128) !== 0
            onClicked: toolbar.formatRequested("link")
        }

        Separator { visible: toolbar.showLists }

        Row {
            id: listButtons
            visible: toolbar.showLists
            FormatButton {
                icon.name: "list"
                Accessible.name: qsTr("Bullet list")
                tooltipId: "bullet"
                tooltipShortcut: "Ctrl+Shift+8"
                enabled: !toolbar.inTable && !toolbar.inCode
                highlighted: (toolbar.displayedFormats & 4) !== 0
                onClicked: toolbar.formatRequested("toggleBulletList")
            }
            FormatButton {
                icon.name: "list-todo"
                Accessible.name: qsTr("Checklist")
                tooltipId: "checklist"
                tooltipShortcut: "Ctrl+Shift+9"
                enabled: !toolbar.inTable && !toolbar.inCode
                highlighted: (toolbar.displayedFormats & 16) !== 0
                onClicked: toolbar.formatRequested("toggleChecklist")
            }
        }

        Separator {}

        FormatButton {
            id: insertButton
            icon.name: "plus"
            Accessible.name: qsTr("Insert")
            tooltipId: "insert"
            enabled: !toolbar.inTable && !toolbar.inCode
            opensMenu: true
            onMenuRequested: toolbar.openMenu(insertButton, toolbar.insertCommands, null)
        }
    }

    DropdownMenu {
        id: menu
        property Item anchorButton: null
        property real bottomEdge: 0
        showIcons: true
        iconWidth: 24
        listMaxHeight: 296
        darkMode: toolbar.darkMode
        height: Math.max(0, Math.min(computedHeight, bottomEdge - 8))
        y: bottomEdge - height
        onEntrySelected: entry => {
            close()
            toolbar.formatRequested(entry.id)
        }
    }

    component Separator: Item {
        width: toolbar.separatorWidth
        height: 30
        Rectangle {
            anchors.centerIn: parent
            width: 1
            height: 16
            color: Qt.alpha(palette.windowText, 0.16)
        }
    }

    component FormatButton: AbstractButton {
        id: button
        required property string tooltipId
        property string tooltipShortcut
        property bool highlighted: false
        property bool opensMenu: false
        property bool closesMenu: false
        property real pressedScale: 0.9
        readonly property bool menuShown: menu.opened && menu.anchorButton === button
        // A trackpad tap can end before the press is visible, so hold it briefly.
        readonly property bool visuallyPressed: down || pressTimer.running
        property real visualScale: visuallyPressed ? pressedScale : 1
        readonly property color inkColor: Qt.alpha(palette.windowText,
            !enabled ? 0.28 : hovered || highlighted || visuallyPressed || menuShown ? 1 : 0.78)
        signal menuRequested()

        Timer {
            id: pressTimer
            interval: 90
        }

        // Press in quickly and ease back out. Only the visuals scale, so the click area stays put.
        Behavior on visualScale {
            id: scaleBehavior
            NumberAnimation {
                duration: scaleBehavior.targetValue < 1 ? 70 : 180
                easing.type: Easing.OutCubic
            }
        }

        HoverHandler {
            enabled: button.enabled
            cursorShape: Qt.PointingHandCursor
        }

        width: 32
        height: 30
        // Formatting acts on the editor's selection, so the editor keeps the focus.
        focusPolicy: Qt.NoFocus
        hoverEnabled: true
        Accessible.role: Accessible.Button
        Accessible.checkable: !opensMenu
        Accessible.checked: highlighted

        // A press outside the menu closes it before the click arrives.
        onPressed: {
            pressTimer.restart()
            closesMenu = menu.visible && menu.anchorButton === button
        }
        onClicked: {
            if (opensMenu && !closesMenu)
                menuRequested()
            closesMenu = false
        }

        contentItem: Item {
            scale: button.visualScale
            ControlsImpl.ColorImage {
                anchors.centerIn: parent
                width: 16
                height: 16
                sourceSize: Qt.size(32, 32)
                source: "qrc:/qt/qml/Notes/Editor/assets/lucide/" + button.icon.name + ".svg"
                color: button.inkColor
            }
        }

        background: Rectangle {
            radius: height / 2
            scale: button.visualScale
            // The accent marks active formatting; hover and press stay neutral.
            color: button.highlighted
                ? Qt.alpha(palette.highlight, AppearanceSettings.selectedBackgroundOpacity
                    + (button.visuallyPressed ? 0.12 : button.hovered ? 0.06 : 0))
                : Qt.alpha(palette.windowText, button.visuallyPressed || button.menuShown
                    ? AppearanceSettings.pressedBackgroundOpacity
                    : button.enabled && button.hovered ? AppearanceSettings.hoverBackgroundOpacity : 0)

            Behavior on color {
                ColorAnimation { duration: 100; easing.type: Easing.OutCubic }
            }
        }

        ButtonTooltip {
            anchorItem: button
            hoverHost: toolbar.tooltipHost
            hoverSource: "tab"
            hoverKey: toolbar.tooltipKey + ":" + button.tooltipId
            hovered: !!hoverHost?.active && toolbar.shown && button.enabled && button.hovered && !button.down
                && !menu.visible
            text: button.Accessible.name
            shortcut: button.tooltipShortcut
            aboveAnchor: true
        }
    }
}

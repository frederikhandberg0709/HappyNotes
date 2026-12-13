pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls

// Lists recent Spaces (current one checked) for switching. Used as the File ▸ Switch Space
// submenu and as the Files panel's Space switcher popup.
//
// Every item is created in rebuild(): native menus don't honor `visible` on static items, so
// optional items are added or left out instead of being hidden.
Menu {
    id: spaceMenu

    // SpaceRegistry, used to match the current Space even through symlinks.
    property var spaceRegistry: null
    // Entries from SpaceRegistry.spaces().
    property var spaces: []
    property string currentSpaceUrl: ""
    property int maxSpaces: 10
    // Adds "Open Folder as Space…" and "Show All Spaces…" below the list.
    property bool showActions: true
    property var dynamicItems: []

    signal spaceChosen(string url)
    signal openFolderRequested()
    signal showAllSpacesRequested()

    function escapeMenuText(text) {
        return (text || "").replace(/&/g, "&&")
    }

    function isCurrent(url) {
        if (currentSpaceUrl.length === 0 || !url)
            return false
        if (spaceRegistry)
            return spaceRegistry.sameFolder(url, currentSpaceUrl)
        return url === currentSpaceUrl
    }

    function appendItem(created, component, properties) {
        // Created without a parent: addItem() adopts it (a Menu is not an Item parent).
        const item = component.createObject(null, properties)
        if (item) {
            spaceMenu.addItem(item)
            created.push(item)
        }
        return item
    }

    function rebuild() {
        for (let i = 0; i < dynamicItems.length; ++i) {
            const oldItem = dynamicItems[i]
            if (oldItem) {
                spaceMenu.removeItem(oldItem)
                oldItem.destroy()
            }
        }
        const created = []
        const list = spaces || []
        const count = Math.min(list.length, maxSpaces)
        for (let i = 0; i < count; ++i) {
            const entry = list[i]
            const prefix = (entry.iconKind === "emoji" && entry.iconValue) ? (entry.iconValue + " ") : ""
            appendItem(created, spaceItemComponent, {
                spaceUrl: entry.url,
                current: isCurrent(entry.url),
                enabled: !entry.missing,
                text: escapeMenuText(prefix + entry.name)
            })
        }
        if (count === 0)
            appendItem(created, placeholderComponent, {})

        if (showActions) {
            appendItem(created, separatorComponent, {})
            const openFolder = appendItem(created, actionComponent, { text: qsTr("Open Folder as Space…") })
            if (openFolder)
                openFolder.triggered.connect(spaceMenu.openFolderRequested)
            const showAll = appendItem(created, actionComponent, { text: qsTr("Show All Spaces…") })
            if (showAll)
                showAll.triggered.connect(spaceMenu.showAllSpacesRequested)
        }
        dynamicItems = created
    }

    onSpacesChanged: rebuild()
    onCurrentSpaceUrlChanged: rebuild()
    onShowActionsChanged: rebuild()
    Component.onCompleted: rebuild()

    Component {
        id: spaceItemComponent
        MenuItem {
            property string spaceUrl: ""
            property bool current: false
            checkable: true
            checked: current
            onTriggered: {
                // Keep the checkmark on the current Space; a successful switch rebuilds the menu.
                checked = current
                if (!current)
                    spaceMenu.spaceChosen(spaceUrl)
            }
        }
    }

    Component {
        id: placeholderComponent
        MenuItem {
            text: qsTr("No Recent Spaces")
            enabled: false
        }
    }

    Component {
        id: separatorComponent
        MenuSeparator {}
    }

    Component {
        id: actionComponent
        MenuItem {}
    }
}

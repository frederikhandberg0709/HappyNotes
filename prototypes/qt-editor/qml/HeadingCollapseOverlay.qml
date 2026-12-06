pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.impl as ControlsImpl

Item {
    id: root

    required property var editor
    required property var renderedHeadings
    required property int layoutVersion
    required property var tooltipHost
    required property string tooltipKeyPrefix
    property bool tooltipsEnabled: true
    property bool interactionEnabled: true
    property bool pointerHovered: false
    property real pointerX: -1
    property real pointerY: -1

    signal toggleRequested(int headingIndex)

    readonly property var headingScales: [2.0, 1.5, 1.17, 1.0, 0.83, 0.67]

    Repeater {
        model: ListModel {
            // A toggle only adds or removes descendants after the toggled heading.
            // Reuse the existing delegates so that heading can animate across the layout update.
            readonly property int headingCount: root.renderedHeadings.length
            onHeadingCountChanged: syncCount()
            Component.onCompleted: syncCount()

            function syncCount() {
                if (count > headingCount)
                    remove(headingCount, count - headingCount)
                while (count < headingCount)
                    append({})
            }
        }

        Item {
            id: headingRowItem
            required property int index
            anchors.fill: parent

            readonly property var currentHeading: root.renderedHeadings[index] || null
            readonly property string headingKey: currentHeading ? (currentHeading.key || "") : ""
            readonly property int headingIndex: currentHeading ? currentHeading.headingIndex : -1
            readonly property int headingLevel: currentHeading ? Math.max(1, Math.min(6, currentHeading.level)) : 1
            readonly property bool isCollapsed: currentHeading ? !!currentHeading.collapsed : false
            readonly property string headingTitle: currentHeading ? (currentHeading.title || "") : ""

            readonly property rect firstRect:
                (root.layoutVersion >= 0 && root.editor && root.editor.contentHeight >= 0
                 && currentHeading && currentHeading.start <= root.editor.length)
                ? root.editor.positionToRectangle(currentHeading.start)
                : Qt.rect(0, 0, 0, 0)

            readonly property rect lastRect:
                (root.layoutVersion >= 0 && root.editor && root.editor.contentHeight >= 0
                 && currentHeading && currentHeading.end <= root.editor.length)
                ? root.editor.positionToRectangle(currentHeading.end)
                : firstRect

            readonly property rect trailingRect:
                (root.layoutVersion >= 0 && root.editor && root.editor.contentHeight >= 0
                 && currentHeading && currentHeading.trailingEnd <= root.editor.length)
                ? root.editor.positionToRectangle(currentHeading.trailingEnd)
                : lastRect

            readonly property bool hasGeometry: currentHeading !== null && firstRect.height > 0
            readonly property real rowTop: firstRect.y
            readonly property real rowHeight: Math.max(firstRect.height, (lastRect.y + lastRect.height) - firstRect.y)
            readonly property real fontScale: root.editor
                ? Math.max(0.75, (root.editor.font.pixelSize > 0 ? root.editor.font.pixelSize : root.editor.font.pointSize) / 13.0)
                : 1.0
            readonly property real chevronGap: Math.round(Math.max(4, Math.min(8, 5 * (1 + (fontScale - 1) * 0.45))))
            readonly property real desiredChevronSize: Math.round(Math.max(16, Math.min(30, 20 * (1 + (fontScale - 1) * 0.45))))
            readonly property real chevronSize: Math.max(14, Math.min(desiredChevronSize, firstRect.x - chevronGap - 2))
            readonly property real chevronIconSize: Math.round(chevronSize * 0.6)
            readonly property real chevronX: Math.max(2, firstRect.x - chevronSize - chevronGap)
            readonly property real chevronY: firstRect.y + (firstRect.height - chevronSize) / 2

            readonly property bool isHeadingHovered: hasGeometry && (
                (root.pointerHovered
                 && root.pointerX >= Math.min(chevronX, 0)
                 && root.pointerX <= root.width
                 && root.pointerY >= rowTop
                 && root.pointerY <= rowTop + rowHeight)
                || chevronMouse.containsMouse
                || ellipsisMouse.containsMouse
            )

            property string boundKey: ""

            function syncChevronRotation() {
                const target = isCollapsed ? 0 : 90
                if (boundKey !== headingKey) {
                    rotationBehavior.enabled = false
                    chevronCanvas.rotation = target
                    boundKey = headingKey
                    rotationBehavior.enabled = true
                } else {
                    chevronCanvas.rotation = target
                }
            }

            Component.onCompleted: syncChevronRotation()
            onHeadingKeyChanged: syncChevronRotation()
            onIsCollapsedChanged: syncChevronRotation()

            // Left-margin chevron toggle control (matches AppKit NativeHeadingChevronButton).
            Item {
                id: chevronButton
                visible: headingRowItem.hasGeometry
                x: headingRowItem.chevronX
                y: headingRowItem.chevronY
                width: headingRowItem.chevronSize
                height: headingRowItem.chevronSize

                property real targetOpacity: chevronMouse.containsMouse
                    ? 1.0
                    : (headingRowItem.isHeadingHovered ? 0.5 : 0.0)
                property real animatedOpacity: targetOpacity

                Behavior on animatedOpacity {
                    NumberAnimation {
                        duration: 150
                        easing.type: Easing.InOutQuad
                    }
                }

                scale: chevronMouse.pressed ? 0.9 : 1.0
                transformOrigin: Item.Center

                Behavior on scale {
                    NumberAnimation {
                        duration: chevronMouse.pressed ? 200 : 150
                        easing.type: Easing.InOutQuad
                    }
                }

                Accessible.role: Accessible.Button
                Accessible.name: (headingRowItem.isCollapsed ? qsTr("Expand ") : qsTr("Collapse "))
                    + headingRowItem.headingTitle

                Rectangle {
                    anchors.fill: parent
                    radius: width / 2
                    color: Qt.alpha(root.editor.color, 0.1 * chevronButton.animatedOpacity)
                    antialiasing: true
                }

                ControlsImpl.ColorImage {
                    id: chevronCanvas
                    anchors.centerIn: parent
                    width: headingRowItem.chevronIconSize
                    height: headingRowItem.chevronIconSize
                    sourceSize: Qt.size(width, height)
                    opacity: chevronButton.animatedOpacity
                    transformOrigin: Item.Center
                    color: root.editor.color
                    source: "qrc:/qt/qml/Notes/Editor/assets/lucide/chevron-right.svg"

                    Behavior on rotation {
                        id: rotationBehavior
                        enabled: false
                        NumberAnimation {
                            duration: 300
                            easing.type: Easing.InOutQuad
                        }
                    }
                }

                MouseArea {
                    id: chevronMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: root.interactionEnabled && headingRowItem.hasGeometry
                    cursorShape: Qt.PointingHandCursor
                    preventStealing: true
                    onPressed: function(mouse) {
                        mouse.accepted = true
                    }
                    onClicked: function(mouse) {
                        mouse.accepted = true
                        if (headingRowItem.headingIndex >= 0)
                            root.toggleRequested(headingRowItem.headingIndex)
                    }
                }

                ButtonTooltip {
                    anchorItem: chevronButton
                    hoverHost: root.tooltipHost
                    hoverSource: "tab"
                    hoverKey: root.tooltipKeyPrefix + "chevron:" + headingRowItem.index
                    hovered: root.tooltipsEnabled && root.interactionEnabled && headingRowItem.hasGeometry
                             && chevronMouse.containsMouse && !chevronMouse.pressed
                    text: headingRowItem.isCollapsed ? qsTr("Expand section") : qsTr("Collapse section")
                }
            }

            // Trailing ellipsis button shown after collapsed headings (matches AppKit EllipsisButton).
            Item {
                id: ellipsisButton
                visible: headingRowItem.hasGeometry
                    && headingRowItem.isCollapsed
                    && headingRowItem.trailingRect.height > 0

                readonly property real headingScale: root.headingScales[headingRowItem.headingLevel - 1]
                readonly property bool usesPixelSize: root.editor.font.pixelSize > 0
                readonly property real computedSize: usesPixelSize
                    ? Math.max(1, Math.round(root.editor.font.pixelSize * headingScale))
                    : Math.max(1, root.editor.font.pointSize * headingScale)

                width: Math.max(Math.ceil(ellipsisLabel.implicitWidth) + 4, Math.round(computedSize * 0.9))
                height: headingRowItem.trailingRect.height
                x: Math.min(
                    headingRowItem.trailingRect.x + 4,
                    Math.max(root.editor.leftPadding, root.width - width - 4)
                )
                y: headingRowItem.trailingRect.y

                Accessible.role: Accessible.Button
                Accessible.name: qsTr("Expand ") + headingRowItem.headingTitle

                Text {
                    id: ellipsisLabel
                    anchors.centerIn: parent
                    text: "..."
                    textFormat: Text.PlainText
                    font: {
                        const f = Qt.font({
                            family: root.editor.font.family,
                            bold: true
                        })
                        if (ellipsisButton.usesPixelSize)
                            f.pixelSize = ellipsisButton.computedSize
                        else
                            f.pointSize = ellipsisButton.computedSize
                        return f
                    }
                    color: ellipsisMouse.containsMouse
                        ? root.editor.markdownLinkColor
                        : root.editor.markdownMarkerColor
                }

                MouseArea {
                    id: ellipsisMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: root.interactionEnabled && ellipsisButton.visible
                    cursorShape: Qt.PointingHandCursor
                    preventStealing: true
                    onPressed: function(mouse) {
                        mouse.accepted = true
                    }
                    onClicked: function(mouse) {
                        mouse.accepted = true
                        if (headingRowItem.headingIndex >= 0)
                            root.toggleRequested(headingRowItem.headingIndex)
                    }
                }

                ButtonTooltip {
                    anchorItem: ellipsisButton
                    hoverHost: root.tooltipHost
                    hoverSource: "tab"
                    hoverKey: root.tooltipKeyPrefix + "ellipsis:" + headingRowItem.index
                    hovered: root.tooltipsEnabled && root.interactionEnabled && ellipsisButton.visible
                             && ellipsisMouse.containsMouse && !ellipsisMouse.pressed
                    text: qsTr("Expand section")
                }
            }
        }
    }
}

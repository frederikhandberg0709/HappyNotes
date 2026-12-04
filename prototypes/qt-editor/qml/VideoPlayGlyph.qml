import QtQuick

Item {
    readonly property bool ready: playGlyphCanvas.paintedSize.width === width
        && playGlyphCanvas.paintedSize.height === height

    // Subtle dark halo so the white circle stays legible on bright video frames.
    Rectangle {
        anchors.centerIn: parent
        width: parent.width + 2
        height: parent.height + 2
        radius: width / 2
        color: Qt.rgba(0, 0, 0, 0.22)
        antialiasing: true
    }

    Canvas {
        id: playGlyphCanvas
        property size paintedSize: Qt.size(0, 0)
        anchors.fill: parent
        antialiasing: true
        onWidthChanged: if (width > 0 && height > 0) requestPaint()
        onHeightChanged: if (width > 0 && height > 0) requestPaint()
        onAvailableChanged: if (available && width > 0 && height > 0) requestPaint()
        onVisibleChanged: if (visible && width > 0 && height > 0) requestPaint()
        Component.onCompleted: if (width > 0 && height > 0) requestPaint()
        onPaint: {
            const ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)
            const cx = width * 0.5
            const cy = height * 0.5
            const r = Math.min(width, height) * 0.48

            // Filled white circle.
            ctx.fillStyle = "rgba(255, 255, 255, 0.96)"
            ctx.beginPath()
            ctx.arc(cx, cy, r, 0, Math.PI * 2)
            ctx.closePath()
            ctx.fill()

            // Knock out centered right-pointing play triangle (SF Symbol play.circle.fill look).
            ctx.save()
            ctx.globalCompositeOperation = "destination-out"
            ctx.fillStyle = "#000000"
            const triCenterX = cx + r * 0.08
            const triR = r * 0.44
            ctx.beginPath()
            ctx.moveTo(triCenterX - triR * 0.72, cy - triR * 0.88)
            ctx.lineTo(triCenterX + triR * 0.98, cy)
            ctx.lineTo(triCenterX - triR * 0.72, cy + triR * 0.88)
            ctx.closePath()
            ctx.fill()
            ctx.restore()
            paintedSize = Qt.size(width, height)
        }
    }
}

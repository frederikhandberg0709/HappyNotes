import QtQuick

Item {
    id: root

    property Item sourceItem: null
    property real devicePixelRatio: 1.0
    property color tintColor: palette.base
    property real tintStrength: 0.42
    property real samplePadding: 28
    // Set when the live content under this overlay is masked out (see
    // EditorWindow's tabContentMask), so the overlay must fully replace it
    // instead of feathering over it.
    property bool replacesContent: false

    readonly property bool activeCapture:
        visible && sourceItem !== null && width > 0 && height > 0
        && sourceItem.width > 0 && sourceItem.height > 0
    readonly property real captureWidth: Math.max(1, width)
    readonly property real captureHeight: sourceItem
        ? Math.min(Math.max(1, sourceItem.height), Math.max(1, height + samplePadding))
        : Math.max(1, height)
    readonly property real visibleRatio:
        captureHeight > 0 ? Math.min(1.0, height / captureHeight) : 1.0

    readonly property int w1: Math.max(1, Math.round(captureWidth))
    readonly property int h1: Math.max(1, Math.round(captureHeight))
    readonly property int w2: Math.max(1, Math.round(captureWidth * 0.5))
    readonly property int h2: Math.max(1, Math.round(captureHeight * 0.5))
    readonly property int w4: Math.max(1, Math.round(captureWidth * 0.25))
    readonly property int h4: Math.max(1, Math.round(captureHeight * 0.25))

    // Level 0: crisp full-DPR capture of the top strip (+ samplePadding below) of sourceItem.
    ShaderEffectSource {
        id: level0Source
        width: root.captureWidth
        height: root.captureHeight
        visible: false
        sourceItem: root.sourceItem
        sourceRect: Qt.rect(0, 0, root.captureWidth, root.captureHeight)
        textureSize: Qt.size(
            Math.max(1, Math.round(root.captureWidth * Math.max(1.0, root.devicePixelRatio))),
            Math.max(1, Math.round(root.captureHeight * Math.max(1.0, root.devicePixelRatio)))
        )
        live: root.activeCapture
        hideSource: false
        smooth: true
        wrapMode: ShaderEffectSource.ClampToEdge
    }

    // Level 1: light blur (~1.4 logical px sigma) at 1x logical resolution.
    ShaderEffect {
        id: pass1
        width: root.w1
        height: root.h1
        property variant source: level0Source
        property real spread: 1.25
        property vector2d texelSize: Qt.vector2d(1.0 / root.w1, 1.0 / root.h1)
        fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/kawase_blur.frag.qsb"
    }
    ShaderEffectSource {
        id: level1Source
        visible: false
        sourceItem: pass1
        hideSource: true
        live: root.activeCapture
        smooth: true
        wrapMode: ShaderEffectSource.ClampToEdge
        textureSize: Qt.size(root.w1, root.h1)
    }

    // Level 2: medium-light blur (~3.2 logical px sigma) at 1/2 logical resolution.
    ShaderEffect {
        id: pass2
        width: root.w2
        height: root.h2
        property variant source: level1Source
        property real spread: 2.2
        property vector2d texelSize: Qt.vector2d(1.0 / root.w1, 1.0 / root.h1)
        fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/kawase_blur.frag.qsb"
    }
    ShaderEffectSource {
        id: level2Source
        visible: false
        sourceItem: pass2
        hideSource: true
        live: root.activeCapture
        smooth: true
        wrapMode: ShaderEffectSource.ClampToEdge
        textureSize: Qt.size(root.w2, root.h2)
    }

    // Level 3: medium blur (~6.8 logical px sigma) at 1/4 logical resolution.
    ShaderEffect {
        id: pass3
        width: root.w4
        height: root.h4
        property variant source: level2Source
        property real spread: 2.25
        property vector2d texelSize: Qt.vector2d(1.0 / root.w2, 1.0 / root.h2)
        fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/kawase_blur.frag.qsb"
    }
    ShaderEffectSource {
        id: level3Source
        visible: false
        sourceItem: pass3
        hideSource: true
        live: root.activeCapture
        smooth: true
        wrapMode: ShaderEffectSource.ClampToEdge
        textureSize: Qt.size(root.w4, root.h4)
    }

    // Level 4: strong blur (~13.5 logical px sigma) kept at 1/4 logical resolution to avoid blockiness.
    ShaderEffect {
        id: pass4
        width: root.w4
        height: root.h4
        property variant source: level3Source
        property real spread: 2.25
        property vector2d texelSize: Qt.vector2d(1.0 / root.w4, 1.0 / root.h4)
        fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/kawase_blur.frag.qsb"
    }
    ShaderEffectSource {
        id: level4Source
        visible: false
        sourceItem: pass4
        hideSource: true
        live: root.activeCapture
        smooth: true
        wrapMode: ShaderEffectSource.ClampToEdge
        textureSize: Qt.size(root.w4, root.h4)
    }

    // Level 5: deepest blur (~22 logical px sigma) at 1/4 logical resolution.
    ShaderEffect {
        id: pass5
        width: root.w4
        height: root.h4
        property variant source: level4Source
        property real spread: 3.5
        property vector2d texelSize: Qt.vector2d(1.0 / root.w4, 1.0 / root.h4)
        fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/kawase_blur.frag.qsb"
    }
    ShaderEffectSource {
        id: level5Source
        visible: false
        sourceItem: pass5
        hideSource: true
        live: root.activeCapture
        smooth: true
        wrapMode: ShaderEffectSource.ClampToEdge
        textureSize: Qt.size(root.w4, root.h4)
    }

    // Final progressive composite: smoothly interpolates L0..L5 by vertical position
    // from strong blur at top to completely transparent/sharp at bottom.
    ShaderEffect {
        anchors.fill: parent
        visible: root.activeCapture
        property variant src0: level0Source
        property variant blur1: level1Source
        property variant blur2: level2Source
        property variant blur3: level3Source
        property variant blur4: level4Source
        property variant blur5: level5Source
        property real visibleRatio: root.visibleRatio
        property real tintStrength: root.tintStrength
        property real replacesContent: root.replacesContent ? 1.0 : 0.0
        property color tintColor: root.tintColor
        fragmentShader: "qrc:/qt/qml/Notes/Editor/shaders/progressive_blur.frag.qsb"
    }
}

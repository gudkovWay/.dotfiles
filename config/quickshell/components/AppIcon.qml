import QtQuick
import Quickshell
import Quickshell.Widgets
import qs.config

// App icon recoloured into the accent (see appicon.frag), so every icon theme reads as one set.
// Uses on-demand ShaderEffectSource updates (live: false) instead of re-rendering two FBOs per icon every frame.
IconImage {
    id: root

    property string icon
    property color color: Theme.accent
    property color base: Qt.tint(Theme.surface, Qt.alpha(Theme.accent, 0.22))

    source: Quickshell.iconPath(icon, "application-x-executable")

    function refreshTextures() {
        if (width <= 0 || height <= 0)
            return;
        iconTex.scheduleUpdate();
        Qt.callLater(() => {
            if (statsTex)
                statsTex.scheduleUpdate();
        });
    }

    onSourceChanged: Qt.callLater(refreshTextures)
    onWidthChanged: Qt.callLater(refreshTextures)
    onHeightChanged: Qt.callLater(refreshTextures)
    onVisibleChanged: if (visible) Qt.callLater(refreshTextures)
    Component.onCompleted: Qt.callLater(refreshTextures)

    Connections {
        target: root.Window.window
        function onVisibleChanged() {
            if (root.Window.window?.visible)
                Qt.callLater(root.refreshTextures);
        }
    }

    Connections {
        target: root.backer
        function onStatusChanged() {
            if (root.backer.status === Image.Ready)
                root.refreshTextures();
        }
    }

    ShaderEffectSource {
        id: iconTex
        sourceItem: root.backer
        hideSource: true
        visible: false
        live: false
    }

    // The dominant colour is worked out once per icon in a single pixel, not for every pixel
    ShaderEffect {
        id: stats
        width: 1
        height: 1
        blending: false
        property var source: iconTex
        fragmentShader: Qt.resolvedUrl("../shaders/appicon-stats.frag.qsb")
    }

    ShaderEffectSource {
        id: statsTex
        sourceItem: stats
        hideSource: true
        visible: false
        smooth: false
        live: false
    }

    ShaderEffect {
        anchors.fill: parent
        property var source: iconTex
        property var stats: statsTex
        property color color: root.color
        property color base: root.base
        Behavior on color { ColorAnimation { duration: Theme.anim } }
        Behavior on base { ColorAnimation { duration: Theme.anim } }
        fragmentShader: Qt.resolvedUrl("../shaders/appicon.frag.qsb")
    }
}

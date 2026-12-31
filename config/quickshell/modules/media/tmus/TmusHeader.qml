import QtQuick
import QtQuick.Controls as QQC
import qs.config
import qs.components
import qs.services

Item {
    id: root

    property bool compact: false
    property bool reducedMotion: false
    property bool hasKeyboardFocus: false
    property bool filterMode: false
    property int stackDepth: 0
    property var breadcrumbs: [] // [{ label, depth }]
    property string activeRootTab: "queue" // "foryou" | "queue" | "library"
    property bool searching: false
    property bool searchExpanded: false
    property bool busy: false
    property string source: "" // "" | "ytmusic" | "soundcloud"
    property bool showSourceSwitcher: false
    property bool showQueueToolbar: false
    property bool queueEmpty: false
    property bool showLibraryNew: false
    property bool libraryRefreshing: false
    property bool shuffleOn: false
    property string loopMode: "none" // "none" | "queue" | "track"
    property bool canJumpPlaying: false
    property bool playingInView: false
    property string countText: ""
    property string placeholderText: "Search tracks, artists…"
    property string ghostSuggestion: ""

    property alias searchText: searchInput.text
    readonly property bool searchActiveFocus: searchInput.activeFocus
    readonly property bool capsuleVisible: root.compact
        ? (stackDepth === 0 || searchExpanded || searchInput.activeFocus)
        : (searching || searchExpanded || searchInput.activeFocus)

    // Ghost completion suffix shown quietly after typed text
    readonly property string ghostSuffix: {
        if (!searchInput.activeFocus)
            return "";
        const cur = searchInput.text;
        const sug = String(ghostSuggestion || "");
        if (cur.length < 2 || sug.length <= cur.length)
            return "";
        if (sug.toLowerCase().startsWith(cur.toLowerCase()))
            return sug.slice(cur.length);
        return "";
    }

    signal rootTabSelected(string tabName)
    signal popToDepth(int depth)
    signal popOne()
    signal sourceSelected(string src)
    signal sourceCycled()
    signal sourceCycledReverse()
    signal jumpPlayingClicked()
    signal closeClicked()
    signal expandSearchClicked()
    signal shuffleClicked()
    signal loopClicked()
    signal saveQueueClicked()
    signal clearQueueClicked()
    signal newPlaylistClicked()
    signal refreshLibraryClicked()
    signal searchEdited(string text)
    signal searchFocusEntered()
    signal commitSearch()
    signal quickPlayFirst()
    signal exitSearch()
    signal moveIntoResults()
    signal clearSearch()
    signal ctrlDrillIn()
    signal ctrlDrillOut()
    signal ctrlMoveVertical(int delta)

    function focusSearch(selectAllText) {
        searchExpanded = true;
        searchInput.forceActiveFocus();
        if (selectAllText && searchInput.text.length > 0)
            searchInput.selectAll();
    }

    function blurSearch() {
        searchInput.focus = false;
    }

    function clearAndBlur() {
        searchInput.text = "";
        searchInput.focus = false;
    }

    function resetArmedStates() {
        clearArmed = false;
        clearArmTimer.stop();
    }

    // 2-step armed confirm for Clear Queue
    property bool clearArmed: false
    onQueueEmptyChanged: if (queueEmpty) resetArmedStates()
    onShowQueueToolbarChanged: if (!showQueueToolbar) resetArmedStates()
    Timer {
        id: clearArmTimer
        interval: 3000
        onTriggered: root.clearArmed = false
    }

    implicitHeight: headerCol.implicitHeight

    Column {
        id: headerCol

        width: parent.width
        spacing: root.compact ? 6 : 8

        // Row 1: Root 3-segment tabs OR Breadcrumb trail | Source Switcher / Queue Toolbar + Jump + Search toggle + Close
        Item {
            width: parent.width
            height: 30

            // Left zone: Frameless underline tabs (!compact) | Segmented pill toggle (compact)
            Rectangle {
                id: rootTabs

                visible: root.stackDepth === 0
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                height: 30
                width: rootTabsRow.implicitWidth + (root.compact ? 6 : 0)
                radius: root.compact ? 9 : 0
                color: root.compact ? Qt.alpha(Theme.text, 0.06) : "transparent"
                border.width: root.compact ? 1 : 0
                border.color: root.compact ? Qt.alpha(Theme.text, 0.07) : "transparent"
                opacity: root.searching ? 0.60 : 1
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic }
                }

                // Sliding active pill (compact) OR glowing accent underline (frameless !compact)
                Rectangle {
                    id: tabIndicator

                    readonly property Item activeBtn: root.activeRootTab === "foryou"
                        ? forYouTabBtn
                        : (root.activeRootTab === "library" ? libTabBtn : queueTabBtn)

                    x: activeBtn.x + (root.compact ? 3 : 0)
                    y: root.compact ? 3 : (parent.height - 2)
                    width: activeBtn.width
                    height: root.compact ? (parent.height - 6) : 2
                    radius: root.compact ? 6 : 1
                    color: root.compact
                        ? (root.searching ? Qt.alpha(Theme.text, 0.08) : Qt.alpha(Theme.surface, 0.96))
                        : (root.searching ? "transparent" : Theme.accent)
                    border.width: root.compact ? 1 : 0
                    border.color: root.compact ? (root.searching ? "transparent" : Qt.alpha(Theme.accent, 0.34)) : "transparent"

                    Behavior on x {
                        enabled: !root.reducedMotion
                        NumberAnimation {
                            duration: 180
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: Theme.standard
                        }
                    }
                    Behavior on width {
                        enabled: !root.reducedMotion
                        NumberAnimation {
                            duration: 180
                            easing.type: Easing.BezierSpline
                            easing.bezierCurve: Theme.standard
                        }
                    }
                }

                Row {
                    id: rootTabsRow

                    x: root.compact ? 3 : 0
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: root.compact ? 2 : 22

                    Item {
                        id: forYouTabBtn
                        readonly property bool active: !root.searching && root.activeRootTab === "foryou"
                        width: forYouRow.implicitWidth + (root.compact ? 12 : 2)
                        height: 28

                        Row {
                            id: forYouRow
                            anchors.centerIn: parent
                            spacing: 5

                            Icon {
                                visible: root.compact
                                anchors.verticalCenter: parent.verticalCenter
                                text: "auto_awesome"
                                font.pixelSize: 14
                                fill: forYouTabBtn.active ? 1 : 0
                                color: forYouTabBtn.active ? Theme.accent : (forYouMouse.containsMouse ? Theme.text : Theme.subtext)
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.compact ? "Mix" : "For You"
                                font.pixelSize: root.compact ? 12 : 14
                                font.weight: forYouTabBtn.active ? Font.DemiBold : Font.Medium
                                color: forYouTabBtn.active ? Theme.text : (forYouMouse.containsMouse ? Theme.text : Qt.alpha(Theme.text, 0.64))
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }
                        }

                        MouseArea {
                            id: forYouMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.rootTabSelected("foryou");
                            }
                        }
                    }

                    Item {
                        id: queueTabBtn
                        readonly property bool active: !root.searching && root.activeRootTab === "queue"
                        width: queueRow.implicitWidth + (root.compact ? 12 : 2)
                        height: 28

                        Row {
                            id: queueRow
                            anchors.centerIn: parent
                            spacing: 5

                            Icon {
                                visible: root.compact
                                anchors.verticalCenter: parent.verticalCenter
                                text: "queue_music"
                                font.pixelSize: 14
                                fill: queueTabBtn.active ? 1 : 0
                                color: queueTabBtn.active ? Theme.accent : (queueMouse.containsMouse ? Theme.text : Theme.subtext)
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Queue"
                                font.pixelSize: root.compact ? 12 : 14
                                font.weight: queueTabBtn.active ? Font.DemiBold : Font.Medium
                                color: queueTabBtn.active ? Theme.text : (queueMouse.containsMouse ? Theme.text : Qt.alpha(Theme.text, 0.64))
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }
                        }

                        MouseArea {
                            id: queueMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.rootTabSelected("queue");
                            }
                        }
                    }

                    Item {
                        id: libTabBtn
                        readonly property bool active: !root.searching && root.activeRootTab === "library"
                        width: libRow.implicitWidth + (root.compact ? 12 : 2)
                        height: 28

                        Row {
                            id: libRow
                            anchors.centerIn: parent
                            spacing: 5

                            Icon {
                                visible: root.compact
                                anchors.verticalCenter: parent.verticalCenter
                                text: "favorite"
                                font.pixelSize: 14
                                fill: libTabBtn.active ? 1 : 0
                                color: libTabBtn.active ? Theme.accent : (libMouse.containsMouse ? Theme.text : Theme.subtext)
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.compact ? "Lib" : "Library"
                                font.pixelSize: root.compact ? 12 : 14
                                font.weight: libTabBtn.active ? Font.DemiBold : Font.Medium
                                color: libTabBtn.active ? Theme.text : (libMouse.containsMouse ? Theme.text : Qt.alpha(Theme.text, 0.64))
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }
                        }

                        MouseArea {
                            id: libMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                root.rootTabSelected("library");
                            }
                        }
                    }
                }
            }

            // Left zone (pushed views): Back button + clickable Breadcrumb trail
            Row {
                id: crumbRow

                visible: root.stackDepth > 0
                anchors.left: parent.left
                anchors.right: rightControls.left
                anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                spacing: 4
                clip: true

                Rectangle {
                    id: backBtn

                    width: 28
                    height: 28
                    radius: 8
                    anchors.verticalCenter: parent.verticalCenter
                    color: Qt.alpha(Theme.text, backMouse.pressed ? 0.18 : backMouse.containsMouse ? 0.13 : 0.07)
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, 0.08)
                    Behavior on color { ColorAnimation { duration: 140 } }

                    Icon {
                        anchors.centerIn: parent
                        text: "arrow_back"
                        font.pixelSize: 16
                        color: Theme.text
                    }

                    MouseArea {
                        id: backMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.popOne();
                        }
                    }
                }

                Repeater {
                    model: root.breadcrumbs

                    Row {
                        required property var modelData
                        required property int index
                        readonly property bool isLast: index === root.breadcrumbs.length - 1

                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 3

                        Icon {
                            visible: index > 0
                            anchors.verticalCenter: parent.verticalCenter
                            text: "chevron_right"
                            font.pixelSize: 14
                            color: Qt.alpha(Theme.subtext, 0.65)
                        }

                        Rectangle {
                            height: 24
                            width: Math.min(root.compact ? 105 : 175, crumbLabel.implicitWidth + 10)
                            radius: 6
                            anchors.verticalCenter: parent.verticalCenter
                            color: !isLast && crumbMouse.containsMouse ? Qt.alpha(Theme.text, 0.09) : "transparent"
                            Behavior on color { ColorAnimation { duration: 120 } }

                            Label {
                                id: crumbLabel
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: 5
                                anchors.rightMargin: 5
                                text: modelData.label ?? ""
                                font.pixelSize: 12
                                font.weight: isLast ? Font.DemiBold : Font.Medium
                                color: isLast ? Theme.text : (crumbMouse.containsMouse ? Theme.text : Theme.subtext)
                                elide: Text.ElideRight
                            }

                            MouseArea {
                                id: crumbMouse
                                anchors.fill: parent
                                enabled: !isLast
                                hoverEnabled: true
                                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                onClicked: {
                                    Sfx.tap("click");
                                    root.popToDepth(modelData.depth ?? 0);
                                }
                            }
                        }
                    }
                }
            }

            // Right zone: Source Switcher OR Queue Mini-Toolbar + New Playlist + Jump + Collapsed Search Icon + Close
            Row {
                id: rightControls

                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: root.compact ? 4 : 5

                // Queue Row-1 Mini-Toolbar (available in both full & compact modes!)
                Row {
                    visible: root.showQueueToolbar
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: root.compact ? 3 : 4

                    TmusIconButton {
                        anchors.verticalCenter: parent.verticalCenter
                        size: root.compact ? 24 : 28
                        cornerRadius: root.compact ? 6 : 8
                        iconSize: root.compact ? 14 : 15
                        icon: "shuffle"
                        active: root.shuffleOn
                        reducedMotion: root.reducedMotion
                        tooltip: root.shuffleOn ? "Shuffle on (S)" : "Shuffle off (S)"
                        onClicked: root.shuffleClicked()
                    }

                    TmusIconButton {
                        anchors.verticalCenter: parent.verticalCenter
                        size: root.compact ? 24 : 28
                        cornerRadius: root.compact ? 6 : 8
                        iconSize: root.compact ? 14 : 15
                        icon: root.loopMode === "track" || root.loopMode === "one" ? "repeat_one" : "repeat"
                        active: root.loopMode !== "none" && root.loopMode !== ""
                        reducedMotion: root.reducedMotion
                        tooltip: (root.loopMode === "track" || root.loopMode === "one")
                            ? "Repeat: Track (M)"
                            : (root.loopMode !== "none" && root.loopMode !== "" ? "Repeat: Playlist (M)" : "Repeat: Off (M)")
                        onClicked: root.loopClicked()
                    }

                    TmusIconButton {
                        anchors.verticalCenter: parent.verticalCenter
                        size: root.compact ? 24 : 28
                        cornerRadius: root.compact ? 6 : 8
                        iconSize: root.compact ? 14 : 15
                        icon: "playlist_add"
                        active: false
                        enabled: !root.queueEmpty
                        reducedMotion: root.reducedMotion
                        tooltip: root.queueEmpty ? "Queue is empty" : "Save queue as playlist"
                        onClicked: root.saveQueueClicked()
                    }

                    // 2-step armed Clear Queue button
                    Rectangle {
                        height: root.compact ? 24 : 28
                        width: root.clearArmed ? clearArmRow.implicitWidth + (root.compact ? 10 : 14) : (root.compact ? 24 : 28)
                        radius: root.compact ? 6 : 8
                        anchors.verticalCenter: parent.verticalCenter
                        opacity: root.queueEmpty ? 0.38 : 1
                        color: root.clearArmed
                            ? Qt.alpha(Theme.urgent, clearQMouse.containsMouse ? 0.30 : 0.20)
                            : Qt.alpha(Theme.text, (!root.queueEmpty && clearQMouse.containsMouse) ? 0.12 : 0.05)
                        border.width: 1
                        border.color: root.clearArmed ? Qt.alpha(Theme.urgent, 0.55) : Qt.alpha(Theme.text, 0.06)
                        Behavior on width {
                            enabled: !root.reducedMotion
                            NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                        }

                        Row {
                            id: clearArmRow
                            anchors.centerIn: parent
                            spacing: 4

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "delete_sweep"
                                font.pixelSize: root.compact ? 14 : 15
                                color: root.clearArmed ? Theme.urgent : ((!root.queueEmpty && clearQMouse.containsMouse) ? Theme.urgent : Theme.subtext)
                            }

                            Label {
                                visible: root.clearArmed
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Clear?"
                                font.pixelSize: 10
                                font.weight: Font.DemiBold
                                color: Theme.urgent
                            }
                        }

                        MouseArea {
                            id: clearQMouse
                            anchors.fill: parent
                            enabled: !root.queueEmpty
                            hoverEnabled: true
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            QQC.ToolTip.visible: enabled && containsMouse
                            QQC.ToolTip.delay: 450
                            QQC.ToolTip.text: root.clearArmed ? "Click again to clear queue" : "Clear queue"
                            onClicked: {
                                Sfx.tap("click");
                                if (!root.clearArmed) {
                                    root.clearArmed = true;
                                    clearArmTimer.restart();
                                } else {
                                    root.resetArmedStates();
                                    root.clearQueueClicked();
                                }
                            }
                        }
                    }
                }

                // Library Refresh + "+ New Playlist" buttons
                TmusIconButton {
                    visible: root.showLibraryNew
                    anchors.verticalCenter: parent.verticalCenter
                    size: root.compact ? 24 : 28
                    cornerRadius: root.compact ? 6 : 8
                    iconSize: root.compact ? 14 : 15
                    icon: "refresh"
                    active: root.libraryRefreshing
                    spinning: root.libraryRefreshing
                    enabled: !root.libraryRefreshing
                    reducedMotion: root.reducedMotion
                    tooltip: root.libraryRefreshing ? "Refreshing library…" : "Refresh library (Ctrl+R / F5)"
                    onClicked: root.refreshLibraryClicked()
                }

                TmusIconButton {
                    visible: root.showLibraryNew
                    anchors.verticalCenter: parent.verticalCenter
                    size: root.compact ? 24 : 28
                    cornerRadius: root.compact ? 6 : 8
                    iconSize: root.compact ? 14 : 15
                    icon: "playlist_add"
                    active: false
                    reducedMotion: root.reducedMotion
                    tooltip: "New playlist"
                    onClicked: root.newPlaylistClicked()
                }

                // Quiet frameless Source Switcher (ALL | YTM | SC) — full mode
                Rectangle {
                    id: sourceGroup

                    readonly property var options: [
                        { id: "", label: "ALL", accent: Theme.text },
                        { id: "ytmusic", label: "YTM", accent: "#ff7d7d" },
                        { id: "soundcloud", label: "SC", accent: "#ff9b54" }
                    ]
                    readonly property int activeIdx: root.source === "ytmusic" ? 1 : root.source === "soundcloud" ? 2 : 0

                    visible: root.showSourceSwitcher && !root.compact
                    anchors.verticalCenter: parent.verticalCenter
                    height: 28
                    width: sourceRow.implicitWidth + 4
                    radius: 8
                    color: "transparent"

                    Row {
                        id: sourceRow
                        x: 2
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 4

                        Repeater {
                            model: sourceGroup.options

                            Rectangle {
                                required property var modelData
                                required property int index
                                readonly property bool selected: index === sourceGroup.activeIdx

                                height: 24
                                width: srcText.implicitWidth + 12
                                radius: 7
                                color: selected
                                    ? Qt.alpha(modelData.accent, modelData.id === "" ? 0.14 : 0.16)
                                    : (srcMouse.containsMouse ? Qt.alpha(Theme.text, 0.08) : "transparent")
                                border.width: selected ? 1 : 0
                                border.color: selected
                                    ? Qt.alpha(modelData.accent, modelData.id === "" ? 0.24 : 0.40)
                                    : "transparent"
                                Behavior on color { ColorAnimation { duration: 140 } }

                                Label {
                                    id: srcText
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    font.pixelSize: 11
                                    font.weight: selected ? Font.DemiBold : Font.Medium
                                    color: selected
                                        ? modelData.accent
                                        : (srcMouse.containsMouse ? Theme.text : Qt.alpha(Theme.text, 0.56))
                                }

                                MouseArea {
                                    id: srcMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        Sfx.tap("click");
                                        root.sourceSelected(modelData.id);
                                    }
                                }
                            }
                        }
                    }
                }

                // Compact single-pill source cycler (for 440px MediaPopout)
                Rectangle {
                    id: compactSourcePill

                    readonly property color accentColor: root.source === "ytmusic"
                        ? "#ff5c5c"
                        : root.source === "soundcloud"
                            ? "#ff8533"
                            : Theme.text

                    visible: root.showSourceSwitcher && root.compact
                    anchors.verticalCenter: parent.verticalCenter
                    height: 28
                    width: compactSrcLabel.implicitWidth + 14
                    radius: 8
                    color: Qt.alpha(Theme.bg, 0.78)
                    border.width: 1
                    border.color: Qt.alpha(accentColor, root.source !== "" ? 0.45 : 0.16)

                    Label {
                        id: compactSrcLabel
                        anchors.centerIn: parent
                        text: root.source === "ytmusic" ? "YTM" : root.source === "soundcloud" ? "SC" : "ALL"
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                        color: root.source !== "" ? compactSourcePill.accentColor : Theme.subtext
                    }

                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.sourceCycled();
                        }
                    }
                }

                // Counter badge (suppressed on frameless root tabs where rootHeading already shows the count)
                Rectangle {
                    visible: root.countText.length > 0
                        && !(!root.compact && root.stackDepth === 0 && !root.searching)
                        && !(root.canJumpPlaying && !root.searching && root.stackDepth === 0 && root.activeRootTab === "queue")
                        && !(root.compact && root.showQueueToolbar)
                    anchors.verticalCenter: parent.verticalCenter
                    height: root.compact ? 24 : 28
                    width: plainCountLabel.implicitWidth + 12
                    radius: root.compact ? 6 : 8
                    color: Qt.alpha(Theme.text, 0.05)

                    Label {
                        id: plainCountLabel
                        anchors.centerIn: parent
                        text: root.countText
                        font.pixelSize: 11
                        color: Theme.subtext
                    }
                }

                // Jump-to-playing pill
                Rectangle {
                    id: jumpPill

                    readonly property bool showCounter: !root.compact && !root.searching && root.stackDepth === 0 && root.activeRootTab === "queue" && root.countText.length > 0
                    readonly property bool accented: !root.playingInView

                    visible: root.canJumpPlaying && (root.stackDepth === 0 || !root.compact)
                    anchors.verticalCenter: parent.verticalCenter
                    height: root.compact ? 24 : 28
                    width: showCounter ? jumpRow.implicitWidth + 14 : (root.compact ? 24 : 28)
                    radius: root.compact ? 6 : 8
                    color: accented
                        ? Qt.alpha(Theme.accent, jumpMouse.containsMouse ? 0.24 : 0.15)
                        : Qt.alpha(Theme.text, jumpMouse.containsMouse ? 0.13 : 0.06)
                    border.width: 1
                    border.color: accented ? Qt.alpha(Theme.accent, 0.35) : Qt.alpha(Theme.text, 0.07)
                    Behavior on color { ColorAnimation { duration: 140 } }

                    Row {
                        id: jumpRow
                        anchors.centerIn: parent
                        spacing: 5

                        Icon {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "my_location"
                            font.pixelSize: 14
                            color: jumpPill.accented ? Theme.accent : (jumpMouse.containsMouse ? Theme.text : Theme.subtext)
                        }

                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: jumpPill.showCounter
                            text: root.countText
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: jumpPill.accented ? Theme.accent : (jumpMouse.containsMouse ? Theme.text : Theme.subtext)
                        }
                    }

                    MouseArea {
                        id: jumpMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        QQC.ToolTip.visible: containsMouse
                        QQC.ToolTip.delay: 450
                        QQC.ToolTip.text: "Jump to playing track (Ctrl+G)"
                        onClicked: {
                            Sfx.tap("click");
                            root.jumpPlayingClicked();
                        }
                    }
                }

                // Quiet collapsed Search trigger whenever search capsule is hidden (root OR pushed views!)
                Rectangle {
                    visible: !root.capsuleVisible && !root.compact
                    anchors.verticalCenter: parent.verticalCenter
                    height: 28
                    width: searchHintRow.implicitWidth + 14
                    radius: 8
                    color: Qt.alpha(Theme.text, searchTrigMouse.containsMouse ? 0.12 : 0.05)
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, searchTrigMouse.containsMouse ? 0.16 : 0.07)
                    Behavior on color { ColorAnimation { duration: 140 } }

                    Row {
                        id: searchHintRow
                        anchors.centerIn: parent
                        spacing: 5

                        Icon {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "search"
                            font.pixelSize: 15
                            color: searchTrigMouse.containsMouse ? Theme.text : Qt.alpha(Theme.text, 0.68)
                        }

                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "/"
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: searchTrigMouse.containsMouse ? Theme.text : Qt.alpha(Theme.text, 0.54)
                        }
                    }

                    MouseArea {
                        id: searchTrigMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        QQC.ToolTip.visible: containsMouse
                        QQC.ToolTip.delay: 450
                        QQC.ToolTip.text: "Search (/)"
                        onClicked: {
                            Sfx.tap("click");
                            root.expandSearchClicked();
                        }
                    }
                }

                TmusIconButton {
                    visible: root.compact && root.stackDepth > 0 && !root.capsuleVisible
                    anchors.verticalCenter: parent.verticalCenter
                    size: 24
                    cornerRadius: 6
                    iconSize: 14
                    icon: "search"
                    active: false
                    reducedMotion: root.reducedMotion
                    tooltip: "Search (/)"
                    onClicked: root.expandSearchClicked()
                }

                // Close back to Now Playing cover
                TmusIconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    size: root.compact ? 24 : 28
                    cornerRadius: root.compact ? 6 : 8
                    iconSize: root.compact ? 14 : 15
                    icon: "close"
                    active: false
                    reducedMotion: root.reducedMotion
                    tooltip: "Close (Esc)"
                    onClicked: root.closeClicked()
                }
            }
        }

        // Row 2: Mode-Aware Collapsible Search Capsule (collapses cleanly on pushed views!)
        Item {
            width: parent.width
            height: root.capsuleVisible ? (root.compact ? 36 : 40) : 0
            opacity: root.capsuleVisible ? 1 : 0
            visible: height > 0
            clip: true

            Behavior on height {
                enabled: !root.reducedMotion
                NumberAnimation {
                    duration: 180
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Theme.standard
                }
            }
            Behavior on opacity {
                enabled: !root.reducedMotion
                NumberAnimation { duration: 140 }
            }

            Rectangle {
                id: searchCapsule

                width: parent.width
                height: root.compact ? 36 : 40
                radius: 12
                color: root.compact
                    ? Qt.alpha(Theme.surface, searchInput.activeFocus ? 0.98 : 0.86)
                    : Qt.alpha(Theme.bg, searchInput.activeFocus ? 0.58 : 0.42)
                border.width: 1
                border.color: searchInput.activeFocus
                    ? Qt.alpha(Theme.accent, 0.68)
                    : Qt.alpha(Theme.text, capsuleHover.hovered ? 0.18 : 0.11)

                Behavior on border.color { ColorAnimation { duration: 160 } }
                Behavior on color { ColorAnimation { duration: 160 } }

                HoverHandler { id: capsuleHover }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.IBeamCursor
                    onClicked: root.focusSearch(false)
                }

                Icon {
                    id: searchIcon

                    x: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: "search"
                    font.pixelSize: 17
                    color: searchInput.activeFocus ? Theme.accent : Theme.subtext
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                TextInput {
                    id: searchInput

                    anchors.left: searchIcon.right
                    anchors.leftMargin: 8
                    anchors.right: capsuleRight.left
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    height: parent.height
                    verticalAlignment: TextInput.AlignVCenter
                    color: Theme.text
                    selectionColor: Qt.alpha(Theme.accent, 0.36)
                    selectedTextColor: Theme.text
                    font.family: Theme.font
                    font.pixelSize: root.compact ? 13 : 14
                    selectByMouse: true
                    focus: false
                    clip: true

                    onTextEdited: root.searchEdited(text)
                    onActiveFocusChanged: {
                        if (activeFocus)
                            root.searchFocusEntered();
                        else if (text.trim().length === 0)
                            root.searchExpanded = false;
                    }

                    Keys.onPressed: event => {
                        const ctrl = !!(event.modifiers & Qt.ControlModifier);
                        const shift = !!(event.modifiers & Qt.ShiftModifier);
                        const alt = !!(event.modifiers & Qt.AltModifier);
                        const meta = !!(event.modifiers & Qt.MetaModifier);
                        const scan = event.nativeScanCode;
                        const ch = (event.text || "").toLowerCase();

                        // Allowlist: Ctrl+Up / Ctrl+Down bubbles to MediaShade volume control
                        if (ctrl && !alt && !meta && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                            event.accepted = false;
                            return;
                        }

                        // Accept inline ghost completion with Right arrow at end of text
                        if (event.key === Qt.Key_Right && !ctrl && !alt && !meta && !shift && root.ghostSuffix.length > 0 && searchInput.cursorPosition === searchInput.text.length) {
                            searchInput.text = searchInput.text + root.ghostSuffix;
                            searchInput.cursorPosition = searchInput.text.length;
                            root.searchEdited(searchInput.text);
                            event.accepted = true;
                            return;
                        }

                        if (event.key === Qt.Key_Escape) {
                            if (!event.isAutoRepeat)
                                root.exitSearch();
                            event.accepted = true;
                            return;
                        }

                        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            if (!event.isAutoRepeat) {
                                if (ctrl && !alt && !meta && !shift)
                                    root.quickPlayFirst();
                                else if (!alt && !meta)
                                    root.commitSearch();
                            }
                            event.accepted = true;
                            return;
                        }

                        if (event.key === Qt.Key_Down && !ctrl && !alt && !meta && !shift) {
                            if (!event.isAutoRepeat)
                                root.moveIntoResults();
                            event.accepted = true;
                            return;
                        }

                        // Swallow Up / PageUp / PageDown / Menu / Shift+F10 so they never bubble to NORMAL mode
                        if ((event.key === Qt.Key_Up && !ctrl && !alt && !meta && !shift) ||
                            event.key === Qt.Key_PageUp || event.key === Qt.Key_PageDown ||
                            event.key === Qt.Key_Menu || (shift && event.key === Qt.Key_F10)) {
                            event.accepted = true;
                            return;
                        }

                        // Ctrl+U (scan 30, RU Г): sole clear-input shortcut (Ctrl+L freed for Ranger drill-in!)
                        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_U || scan === 30 || ch === "г")) {
                            if (!event.isAutoRepeat) {
                                searchInput.text = "";
                                root.clearSearch();
                            }
                            event.accepted = true;
                            return;
                        }

                        // Ranger Ctrl+L (scan 46, RU д): drill straight into highlighted artist / track's artist!
                        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_L || scan === 46 || ch === "д")) {
                            if (!event.isAutoRepeat)
                                root.ctrlDrillIn();
                            event.accepted = true;
                            return;
                        }

                        // Ranger Ctrl+H (scan 43, RU р): exit search -> normal
                        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_H || scan === 43 || ch === "р")) {
                            if (!event.isAutoRepeat)
                                root.ctrlDrillOut();
                            event.accepted = true;
                            return;
                        }

                        // Home-row vertical nav while typing: Ctrl+J/K (scans 44/45) & Ctrl+N/P (scans 57/33)
                        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_J || scan === 44 || ch === "о" || event.key === Qt.Key_N || scan === 57 || ch === "т")) {
                            root.ctrlMoveVertical(1);
                            event.accepted = true;
                            return;
                        }
                        if (ctrl && !alt && !meta && !shift && (event.key === Qt.Key_K || scan === 45 || ch === "л" || event.key === Qt.Key_P || scan === 33 || ch === "з")) {
                            root.ctrlMoveVertical(-1);
                            event.accepted = true;
                            return;
                        }

                        // Tab / Shift+Tab cycles source filter forward / reverse without wiping search query
                        if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                            if (!event.isAutoRepeat) {
                                if (event.key === Qt.Key_Backtab || shift)
                                    root.sourceCycledReverse();
                                else
                                    root.sourceCycled();
                            }
                            event.accepted = true;
                            return;
                        }
                    }

                    // Inline ghost autocomplete suffix
                    Label {
                        visible: root.ghostSuffix.length > 0
                        x: searchInput.positionToRectangle(searchInput.text.length).x
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(0, searchInput.width - x)
                        text: root.ghostSuffix
                        font.pixelSize: root.compact ? 13 : 14
                        font.weight: Font.Normal
                        color: Qt.alpha(Theme.subtext, 0.45)
                        elide: Text.ElideRight
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.right: parent.right
                        visible: !searchInput.text.length
                        text: root.placeholderText
                        font.pixelSize: root.compact ? 13 : 14
                        font.weight: Font.Normal
                        color: Qt.alpha(Theme.subtext, 0.78)
                        elide: Text.ElideRight
                    }
                }

                Row {
                    id: capsuleRight

                    anchors.right: parent.right
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6

                    Icon {
                        id: busyIcon

                        visible: root.busy
                        anchors.verticalCenter: parent.verticalCenter
                        text: "progress_activity"
                        font.pixelSize: 16
                        color: Theme.accent

                        RotationAnimation on rotation {
                            from: 0
                            to: 360
                            duration: 900
                            loops: Animation.Infinite
                            running: root.busy && !root.reducedMotion
                        }
                    }

                    Rectangle {
                        visible: searchInput.text.length > 0
                        width: 22
                        height: 22
                        radius: 6
                        anchors.verticalCenter: parent.verticalCenter
                        color: Qt.alpha(Theme.text, clearMouse.containsMouse ? 0.14 : 0.06)
                        Behavior on color { ColorAnimation { duration: 120 } }

                        Icon {
                            anchors.centerIn: parent
                            text: "close"
                            font.pixelSize: 13
                            color: clearMouse.containsMouse ? Theme.text : Theme.subtext
                        }

                        MouseArea {
                            id: clearMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                Sfx.tap("click");
                                searchInput.text = "";
                                root.clearSearch();
                            }
                        }
                    }

                    Rectangle {
                        id: modePill

                        readonly property bool isSearch: searchInput.activeFocus
                        readonly property bool isFilter: !isSearch && root.filterMode

                        visible: root.hasKeyboardFocus
                        height: 22
                        width: modeLabel.implicitWidth + 12
                        radius: 6
                        anchors.verticalCenter: parent.verticalCenter
                        color: isSearch
                            ? Theme.accent
                            : isFilter
                                ? Qt.alpha(Theme.accent, 0.22)
                                : Qt.alpha(Theme.text, 0.09)
                        border.width: isSearch ? 0 : 1
                        border.color: isFilter ? Qt.alpha(Theme.accent, 0.55) : Qt.alpha(Theme.text, 0.08)
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Label {
                            id: modeLabel
                            anchors.centerIn: parent
                            text: modePill.isSearch ? "SEARCH" : modePill.isFilter ? "FILTER" : "NORMAL"
                            font.pixelSize: 9
                            font.weight: Font.Bold
                            font.letterSpacing: 0.7
                            color: modePill.isSearch ? Theme.bg : modePill.isFilter ? Theme.accent : Theme.subtext
                        }
                    }
                }
            }
        }
    }
}

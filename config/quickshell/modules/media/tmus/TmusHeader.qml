import QtQuick
import qs.config
import qs.components
import qs.services

Item {
    id: root

    property bool compact: false
    property bool reducedMotion: false
    property bool hasKeyboardFocus: false
    property int stackDepth: 0
    property var breadcrumbs: [] // [{ label, depth }]
    property string activeRootTab: "queue" // "queue" | "library"
    property bool searching: false
    property bool busy: false
    property string source: "" // "" | "ytmusic" | "soundcloud"
    property bool showSourceSwitcher: false
    property bool canJumpPlaying: false
    property bool playingInView: false
    property string countText: ""
    property string placeholderText: "Search tracks, artists…"

    property alias searchText: searchInput.text
    readonly property bool searchActiveFocus: searchInput.activeFocus

    signal rootTabSelected(string tabName)
    signal popToDepth(int depth)
    signal popOne()
    signal sourceSelected(string src)
    signal sourceCycled()
    signal jumpPlayingClicked()
    signal closeClicked()
    signal searchEdited(string text)
    signal searchFocusEntered()
    signal commitSearch()
    signal quickPlayFirst()
    signal exitSearch()
    signal moveIntoResults()
    signal clearSearch()

    function focusSearch(selectAllText) {
        searchInput.forceActiveFocus();
        if (selectAllText && searchInput.text.length > 0)
            searchInput.selectAll();
    }

    function clearAndBlur() {
        searchInput.text = "";
    }

    implicitHeight: headerCol.implicitHeight

    Column {
        id: headerCol

        width: parent.width
        spacing: root.compact ? 6 : 8

        // Row 1: Root tabs OR Breadcrumb trail | Source switcher + Counter/Jump + Close
        Item {
            width: parent.width
            height: 30

            // Left zone: Root segmented toggle [Queue | Library]
            Rectangle {
                id: rootTabs

                visible: root.stackDepth === 0
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                height: 30
                width: rootTabsRow.implicitWidth + 6
                radius: 9
                color: Qt.alpha(Theme.text, 0.06)
                border.width: 1
                border.color: Qt.alpha(Theme.text, 0.07)
                opacity: root.searching ? 0.62 : 1
                Behavior on opacity {
                    enabled: !root.reducedMotion
                    NumberAnimation { duration: Theme.anim; easing.type: Easing.OutCubic }
                }

                // Sliding active pill (InlineFoldDock primitive)
                Rectangle {
                    id: tabIndicator

                    readonly property Item activeBtn: root.activeRootTab === "library" ? libTabBtn : queueTabBtn

                    x: activeBtn.x + 3
                    y: 3
                    width: activeBtn.width
                    height: parent.height - 6
                    radius: 6
                    color: root.searching ? Qt.alpha(Theme.text, 0.08) : Qt.alpha(Theme.surface, 0.96)
                    border.width: 1
                    border.color: root.searching ? "transparent" : Qt.alpha(Theme.accent, 0.34)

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

                    x: 3
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2

                    Item {
                        id: queueTabBtn

                        readonly property bool active: !root.searching && root.activeRootTab === "queue"

                        width: queueTabRow.implicitWidth + (root.compact ? 14 : 18)
                        height: 24

                        Row {
                            id: queueTabRow
                            anchors.centerIn: parent
                            spacing: 5

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "queue_music"
                                font.pixelSize: 15
                                color: queueTabBtn.active ? Theme.accent : (queueTabMouse.containsMouse ? Theme.text : Theme.subtext)
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Queue"
                                font.pixelSize: 12
                                font.weight: queueTabBtn.active ? Font.DemiBold : Font.Medium
                                color: queueTabBtn.active ? Theme.text : (queueTabMouse.containsMouse ? Theme.text : Theme.subtext)
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }
                        }

                        MouseArea {
                            id: queueTabMouse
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

                        width: libTabRow.implicitWidth + (root.compact ? 14 : 18)
                        height: 24

                        Row {
                            id: libTabRow
                            anchors.centerIn: parent
                            spacing: 5

                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "favorite"
                                font.pixelSize: 14
                                fill: libTabBtn.active ? 1 : 0
                                color: libTabBtn.active ? Theme.accent : (libTabMouse.containsMouse ? Theme.text : Theme.subtext)
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }

                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "Library"
                                font.pixelSize: 12
                                font.weight: libTabBtn.active ? Font.DemiBold : Font.Medium
                                color: libTabBtn.active ? Theme.text : (libTabMouse.containsMouse ? Theme.text : Theme.subtext)
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }
                        }

                        MouseArea {
                            id: libTabMouse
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
                            width: Math.min(root.compact ? 115 : 175, crumbLabel.implicitWidth + 10)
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

            // Right zone: Source segmented pill + Counter/Jump + Close
            Row {
                id: rightControls

                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 6

                // Segmented Source Switcher (ALL | YTM | SC) — full mode
                Rectangle {
                    id: sourceGroup

                    readonly property var options: [
                        { id: "", label: "ALL", accent: Theme.text },
                        { id: "ytmusic", label: "YTM", accent: "#ff5c5c" },
                        { id: "soundcloud", label: "SC", accent: "#ff8533" }
                    ]
                    readonly property int activeIdx: root.source === "ytmusic" ? 1 : root.source === "soundcloud" ? 2 : 0

                    visible: root.showSourceSwitcher && !root.compact
                    anchors.verticalCenter: parent.verticalCenter
                    height: 28
                    width: sourceRow.implicitWidth + 4
                    radius: 8
                    color: Qt.alpha(Theme.text, 0.06)
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, 0.07)

                    Row {
                        id: sourceRow
                        x: 2
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2

                        Repeater {
                            model: sourceGroup.options

                            Rectangle {
                                required property var modelData
                                required property int index
                                readonly property bool selected: index === sourceGroup.activeIdx

                                height: 24
                                width: srcText.implicitWidth + 12
                                radius: 6
                                color: selected
                                    ? Qt.alpha(Theme.bg, 0.88)
                                    : (srcMouse.containsMouse ? Qt.alpha(Theme.text, 0.08) : "transparent")
                                border.width: selected ? 1 : 0
                                border.color: selected
                                    ? Qt.alpha(modelData.accent, modelData.id === "" ? 0.25 : 0.45)
                                    : "transparent"
                                Behavior on color { ColorAnimation { duration: 140 } }

                                Label {
                                    id: srcText
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    font.pixelSize: 10
                                    font.weight: selected ? Font.DemiBold : Font.Medium
                                    color: selected
                                        ? modelData.accent
                                        : (srcMouse.containsMouse ? Theme.text : Theme.subtext)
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
                    width: compactSrcLabel.implicitWidth + 16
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

                // Counter badge (outside queue or when jump is hidden)
                Rectangle {
                    visible: root.countText.length > 0 && !(root.canJumpPlaying && !root.searching && root.stackDepth === 0 && root.activeRootTab === "queue")
                    anchors.verticalCenter: parent.verticalCenter
                    height: 28
                    width: plainCountLabel.implicitWidth + 14
                    radius: 8
                    color: Qt.alpha(Theme.text, 0.05)

                    Label {
                        id: plainCountLabel
                        anchors.centerIn: parent
                        text: root.countText
                        font.pixelSize: 11
                        color: Theme.subtext
                    }
                }

                // Jump-to-playing pill (carries tabular-nums queue counter when in Queue)
                Rectangle {
                    id: jumpPill

                    readonly property bool showCounter: !root.searching && root.stackDepth === 0 && root.activeRootTab === "queue" && root.countText.length > 0
                    readonly property bool accented: !root.playingInView

                    visible: root.canJumpPlaying
                    anchors.verticalCenter: parent.verticalCenter
                    height: 28
                    width: showCounter ? jumpRow.implicitWidth + 16 : 28
                    radius: 8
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
                        onClicked: {
                            Sfx.tap("click");
                            root.jumpPlayingClicked();
                        }
                    }
                }

                // Close back to Now Playing cover (never duplicate arrow_back)
                Rectangle {
                    id: closeBtn

                    width: 28
                    height: 28
                    radius: 8
                    anchors.verticalCenter: parent.verticalCenter
                    color: Qt.alpha(Theme.text, closeMouse.pressed ? 0.18 : closeMouse.containsMouse ? 0.12 : 0.05)
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, closeMouse.containsMouse ? 0.12 : 0.06)
                    Behavior on color { ColorAnimation { duration: 140 } }

                    Icon {
                        anchors.centerIn: parent
                        text: "close"
                        font.pixelSize: 16
                        color: closeMouse.containsMouse ? Theme.text : Theme.subtext
                    }

                    MouseArea {
                        id: closeMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            Sfx.tap("click");
                            root.closeClicked();
                        }
                    }
                }
            }
        }

        // Row 2: Mode-Aware Search Capsule (SEARCH vs NORMAL explicit focus ring + mode pill)
        Rectangle {
            id: searchCapsule

            width: parent.width
            height: root.compact ? 36 : 40
            radius: 12
            color: Qt.alpha(Theme.surface, searchInput.activeFocus ? 0.98 : 0.86)
            border.width: 1
            border.color: searchInput.activeFocus
                ? Qt.alpha(Theme.accent, 0.68)
                : Qt.alpha(Theme.text, capsuleHover.hovered ? 0.14 : 0.08)

            Behavior on border.color { ColorAnimation { duration: 160 } }
            Behavior on color { ColorAnimation { duration: 160 } }

            HoverHandler { id: capsuleHover }

            // Clicking anywhere on the empty capsule focuses search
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
                }

                Keys.onPressed: event => {
                    const ctrl = !!(event.modifiers & Qt.ControlModifier);
                    const alt = !!(event.modifiers & Qt.AltModifier);
                    const meta = !!(event.modifiers & Qt.MetaModifier);
                    const scan = event.nativeScanCode;
                    const ch = (event.text || "").toLowerCase();

                    // Allowlist: Ctrl+Up / Ctrl+Down bubbles to MediaShade volume control
                    if (ctrl && !alt && !meta && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                        event.accepted = false;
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
                            if (ctrl)
                                root.quickPlayFirst();
                            else
                                root.commitSearch();
                        }
                        event.accepted = true;
                        return;
                    }

                    if (event.key === Qt.Key_Down && !ctrl && !alt && !meta) {
                        if (!event.isAutoRepeat)
                            root.moveIntoResults();
                        event.accepted = true;
                        return;
                    }

                    // Ctrl+U (scan 30, RU Г) or Ctrl+L (scan 46, RU Д): clear input while staying in SEARCH
                    if (ctrl && !alt && !meta && (
                        event.key === Qt.Key_U || scan === 30 || ch === "г" ||
                        event.key === Qt.Key_L || scan === 46 || ch === "д"
                    )) {
                        if (!event.isAutoRepeat) {
                            searchInput.text = "";
                            root.clearSearch();
                        }
                        event.accepted = true;
                        return;
                    }

                    // Tab cycles source filter without wiping search query
                    if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                        if (!event.isAutoRepeat)
                            root.sourceCycled();
                        event.accepted = true;
                        return;
                    }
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

                // Busy indicator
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

                // Clear query button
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

                // Explicit Mode Pill: SEARCH (accent) vs NORMAL (quiet neutral); hidden when unfocused
                Rectangle {
                    id: modePill

                    readonly property bool isSearch: searchInput.activeFocus

                    visible: root.hasKeyboardFocus
                    height: 22
                    width: modeLabel.implicitWidth + 12
                    radius: 6
                    anchors.verticalCenter: parent.verticalCenter
                    color: isSearch ? Theme.accent : Qt.alpha(Theme.text, 0.09)
                    border.width: isSearch ? 0 : 1
                    border.color: Qt.alpha(Theme.text, 0.08)
                    Behavior on color { ColorAnimation { duration: 150 } }

                    Label {
                        id: modeLabel
                        anchors.centerIn: parent
                        text: modePill.isSearch ? "SEARCH" : "NORMAL"
                        font.pixelSize: 9
                        font.weight: Font.Bold
                        font.letterSpacing: 0.7
                        color: modePill.isSearch ? Theme.bg : Theme.subtext
                    }
                }
            }
        }
    }
}

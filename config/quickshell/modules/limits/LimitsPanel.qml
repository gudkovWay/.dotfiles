import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import qs.config
import qs.components
import qs.services

// Лимиты моделей: панель слева, в том же стиле, что центр уведомлений.
// Данные — services/Limits.qml (`omp usage --json`). Триггер: левая полоса
// экрана вместо редактора виджетов и SUPER+ALT+A.
Scope {
    id: root

    readonly property int gap: Theme.pad
    readonly property int cardWidth: 340
    readonly property var screen: Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? Quickshell.screens[0]
    readonly property bool open: Limits.open

    function show() { Limits.open = true; }
    function hide() { Limits.open = false; }
    function toggle() { Limits.toggle(); }

    onOpenChanged: Sfx.play(open ? "open" : "close")
    Component.onCompleted: Limits.refresh()

    IpcHandler {
        target: "limits"

        function toggle(): void { root.toggle(); }
        function open(): void { root.show(); }
        function close(): void { root.hide(); }
        function refresh(): void { Limits.refresh(); }
        // Диагностика без визуального осмотра
        function state(): string {
            return JSON.stringify({
                open: root.open, loading: Limits.loading, ready: Limits.ready,
                error: Limits.error, worst: Limits.worst,
                providers: Limits.providers.map(p => ({
                    title: p.title, plan: p.plan,
                    rows: p.rows.map(r => r.label + (r.fraction >= 0
                        ? "=" + Math.round(r.fraction * 100) + "%"
                        : "=" + r.text)),
                    error: p.error
                }))
            });
        }
    }

    PanelWindow {
        id: win

        property bool mappedReady: false

        screen: root.screen
        visible: root.open || panel.shift < 1
        onVisibleChanged: {
            if (visible)
                Qt.callLater(() => { if (win.visible) win.mappedReady = true; });
            else
                mappedReady = false;
        }
        WlrLayershell.namespace: "limits"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: root.open ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
        exclusionMode: ExclusionMode.Normal
        anchors {
            top: true
            bottom: true
            left: true
        }
        // Запас, в который панель выезжает и из которого прячется
        readonly property int room: 120
        implicitWidth: room + root.cardWidth + Theme.pad * 2
        color: "transparent"
        mask: Region { item: panel }

        HyprlandFocusGrab {
            windows: [win]
            active: root.open
            onCleared: root.hide()
        }

        // Клик мимо панели закрывает её
        MouseArea {
            anchors.fill: parent
            anchors.rightMargin: panel.width + panel.x
            enabled: root.open
            onClicked: root.hide()
        }

        Rectangle {
            id: panel

            property real shift: root.open && win.mappedReady && contentLoader.status === Loader.Ready ? 0 : 1
            readonly property real maxHeight: win.height - root.gap * 2

            x: root.gap - (panel.width + root.gap) * shift
            y: root.gap
            width: root.cardWidth + Theme.pad * 2
            height: Math.min(maxHeight, (contentLoader.item?.implicitHeight ?? 0) + Theme.pad * 2)
            radius: Theme.radius + 6
            color: Qt.alpha(Theme.bg, 0.88)
            border.width: 1
            border.color: Qt.alpha(Theme.accent, 0.25)
            clip: true
            opacity: Theme.revealOpacity(1 - shift)
            scale: Theme.revealScale(1 - shift)
            transformOrigin: Item.TopLeft
            visible: root.open || shift < 1

            Behavior on shift {
                NumberAnimation {
                    duration: root.open ? Theme.animPanel : 300 * Theme.speed
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: root.open ? Theme.emphasizedDecel : Theme.emphasizedAccel
                }
            }
            Behavior on height {
                NumberAnimation { duration: Theme.animPanel; easing.type: Easing.BezierSpline; easing.bezierCurve: Theme.emphasized }
            }

            Item {
                anchors.fill: parent
                focus: true
                Keys.onEscapePressed: root.hide()
            }

            Loader {
                id: contentLoader

                x: Theme.pad
                y: Theme.pad
                width: parent.width - Theme.pad * 2
                active: win.visible

                sourceComponent: Column {
                    id: content

                    width: contentLoader.width
                    spacing: 12

                // Шапка: название, время обновления, кнопка
                Item {
                    width: parent.width
                    height: 30

                    Label {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Лимиты"
                        font.pixelSize: 18
                        font.weight: Font.DemiBold
                    }

                    Label {
                        anchors.right: refreshBtn.left
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        visible: Limits.minutesSince() >= 0
                        text: Limits.loading ? "обновляю…" : "обновлено " + Limits.minutesSince() + " мин"
                        font.pixelSize: 11
                        color: Theme.subtext
                    }

                    Rectangle {
                        id: refreshBtn
                        width: 28
                        height: 28
                        radius: 14
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        color: Qt.alpha(Theme.text, refreshMouse.containsMouse ? 0.14 : 0.07)
                        Behavior on color { ColorAnimation { duration: Theme.anim } }

                        Icon {
                            anchors.centerIn: parent
                            text: "refresh"
                            font.pixelSize: 17
                            color: Theme.subtext
                        }
                        MouseArea {
                            id: refreshMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: Limits.refresh()
                        }
                    }
                }

                Label {
                    width: parent.width
                    visible: Limits.providers.length === 0
                    text: Limits.loading ? "Читаю omp usage…" : (Limits.error || "Нет данных")
                    font.pixelSize: 12
                    color: Theme.subtext
                }

                Repeater {
                    model: Limits.providers

                    Column {
                        id: provider

                        required property var modelData
                        required property int index

                        width: content.width
                        spacing: 8

                        Row {
                            width: parent.width
                            spacing: 8

                            Label {
                                text: provider.modelData.title
                                font.pixelSize: 15
                            }
                            Label {
                                anchors.baseline: parent.baseline
                                text: (provider.modelData.plan || "").toUpperCase()
                                font.pixelSize: 10
                                font.letterSpacing: 1.2
                                color: Theme.subtext
                                visible: text.length > 0
                            }
                        }

                        Repeater {
                            model: provider.modelData.rows

                            Column {
                                required property var modelData

                                width: provider.width
                                spacing: 4

                                Item {
                                    width: parent.width
                                    height: 16

                                    Label {
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: modelData.label
                                        font.pixelSize: 12
                                        color: Theme.subtext
                                    }
                                    Label {
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: modelData.text + (modelData.resetsAt ? "  ·  " + Limits.countdown(modelData.resetsAt) : "")
                                        font.pixelSize: 12
                                        color: Theme.text
                                    }
                                }

                                Rectangle {
                                    width: parent.width
                                    height: 6
                                    radius: 3
                                    color: Qt.alpha(Theme.text, 0.12)
                                    // Баланс по API-ключу — сумма, а не доля квоты
                                    visible: modelData.fraction >= 0

                                    Rectangle {
                                        width: parent.width * Math.min(1, modelData.fraction)
                                        height: parent.height
                                        radius: 3
                                        color: modelData.fraction >= 0.9 ? Theme.urgent
                                            : modelData.fraction >= 0.7 ? Theme.secondary
                                            : Theme.accent
                                        Behavior on width { NumberAnimation { duration: Theme.anim } }
                                    }
                                }
                            }
                        }

                        Label {
                            width: parent.width
                            visible: !!provider.modelData.error
                            text: provider.modelData.error
                            font.pixelSize: 12
                            color: Theme.urgent
                            wrapMode: Text.WordWrap
                        }

                        Rectangle {
                            width: parent.width
                            height: 1
                            color: Qt.alpha(Theme.text, 0.08)
                            visible: index < Limits.providers.length - 1
                        }
                    }
                }
            }
            }
        }
    }
}

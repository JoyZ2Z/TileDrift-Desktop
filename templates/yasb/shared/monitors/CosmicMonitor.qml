pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Shapes
import Yasb.Common
import ".."

// Shared by the three hardware widgets. All live values come from the widget's
// existing monitor. The plot and its geometry are only built while open.
BackdropPopup {
    id: panel
    objectName: "menu"
    required property color accent
    required property real percent
    required property string detail
    required property int statRows
    required property var stats
    property var history: []
    property bool batteryMode: false
    property bool gridVisible: true
    property real reveal: 0
    readonly property string family: theme.popup.font.family
    readonly property color ink: "#e2e5f5"
    readonly property color muted: "#a6adc8"
    readonly property string edge: anchor?.bar.edge ?? "top"
    width: 366
    height: (batteryMode ? 129 : 201) + 66 * statRows
    font: theme.popup.font
    backdropItem: surface
    enter: NumberAnimation { target: panel; property: "reveal"; to: 1; duration: panel.theme.popup.openDuration; easing.type: Easing.OutCubic }
    exit: NumberAnimation { target: panel; property: "reveal"; to: 0; duration: panel.theme.popup.closeDuration; easing.type: Easing.InCubic }
    onVisibleChanged: if (!visible) { reveal = 0; pinned = false }

    function place() {
        if (!anchor) return
        const start = anchor.mapToGlobal(0, 0)
        const gap = theme.popup.gap
        const screen = anchor.Screen
        const px = edge === "left" ? start.x + anchor.width + gap
            : edge === "right" ? start.x - width - gap : start.x + (anchor.width - width) / 2
        const py = edge === "top" ? start.y + anchor.height + gap
            : edge === "bottom" ? start.y - height - gap : start.y + (anchor.height - height) / 2
        x = Math.round(Math.max(screen.virtualX + 8, Math.min(px, screen.virtualX + screen.width - width - 8)))
        y = Math.round(Math.max(screen.virtualY + 8, Math.min(py, screen.virtualY + screen.desktopAvailableHeight - height - 8)))
    }
    function toggle() {
        if (visible) close()
        else { place(); open() }
    }

    Connections {
        target: panel.anchor?.Window.window ?? null
        function onVisibleChanged() { if (!panel.anchor?.Window.window?.visible) panel.hide() }
        function onXChanged() { if (panel.visible && !panel.pinned) panel.place() }
        function onYChanged() { if (panel.visible && !panel.pinned) panel.place() }
    }

    Rectangle {
        id: surface
        anchors.fill: parent
        radius: 14
        color: "#20202b"
        border.color: "#45475a"
        opacity: panel.reveal
        transformOrigin: panel.edge === "bottom" ? Item.Bottom : Item.Top

        Text {
            x: 20; y: 15
            text: panel.title
            font.family: panel.family
            font.pixelSize: 16
            font.weight: Font.DemiBold
            color: panel.ink
        }
        AbstractButton {
            id: pin
            objectName: "monitorPin"
            x: parent.width - width - 12; y: 10
            width: 32; height: 32
            hoverEnabled: true
            Accessible.name: panel.pinned ? "Unpin" : "Pin"
            onClicked: panel.pinned = !panel.pinned
            background: CosmicFeedback {
                id: pinFeedback
                radius: 8
                resting: panel.pinned ? Qt.alpha(panel.accent, 0.16) : "transparent"
                tint: panel.ink
                hot: pin.hovered || pin.visualFocus
                held: pin.down
            }
            contentItem: Text {
                scale: pinFeedback.zoomFor(contentWidth)
                text: panel.pinned ? "\ue77a" : "\ue718"
                font.family: panel.theme.popup.iconFont.family
                font.pixelSize: 15
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                color: panel.pinned ? panel.accent : panel.muted
            }
        }
        Text {
            id: amount
            x: 19; y: 38
            text: Math.round(panel.percent) + "%"
            color: panel.accent
            font.family: panel.family
            font.weight: Font.DemiBold
            font.pixelSize: 35
        }
        Text {
            anchors.right: parent.right; anchors.rightMargin: 21
            anchors.baseline: amount.baseline
            text: panel.detail
            color: panel.muted
            font.family: panel.family
            font.pixelSize: 14
        }

        Rectangle {
            visible: panel.batteryMode
            x: 21; y: 95; width: parent.width - 42; height: 10
            radius: 5
            color: "#3b3c50"
            Rectangle {
                height: parent.height; radius: height / 2
                width: parent.width * Math.max(0, Math.min(100, panel.percent)) / 100
                color: panel.accent
            }
        }

        Loader {
            x: 21; y: 96; width: parent.width - 42; height: 82
            active: !panel.batteryMode && panel.visible
            sourceComponent: Component {
                Item {
                    id: graph
                    readonly property var points: panel.history.map((v, i) => Qt.point(
                        width - 4 - (panel.history.length - 1 - i) * (width - 8) / 59,
                        4 + (height - 8) * (1 - Math.max(0, Math.min(100, v)) / 100)))
                    readonly property string line: spline(points)
                    function spline(points: var): string {
                        if (points.length < 2)
                            return ""
                        let path = `M ${points[0].x} ${points[0].y}`
                        const last = points.length - 1
                        for (let index = 0; index < last; ++index) {
                            const p0 = points[Math.max(0, index - 1)]
                            const p1 = points[index]
                            const p2 = points[index + 1]
                            const p3 = points[Math.min(last, index + 2)]
                            const low = Math.min(p1.y, p2.y)
                            const high = Math.max(p1.y, p2.y)
                            const y1 = Math.max(low, Math.min(p1.y + (p2.y - p0.y) * 0.2, high))
                            const y2 = Math.max(low, Math.min(p2.y - (p3.y - p1.y) * 0.2, high))
                            path += ` C ${p1.x + (p2.x - p0.x) * 0.2} ${y1} ${p2.x - (p3.x - p1.x) * 0.2} ${y2} ${p2.x} ${p2.y}`
                        }
                        return path
                    }
                    Repeater {
                        model: panel.gridVisible ? 3 : 0
                        delegate: Rectangle {
                            required property int index
                            width: graph.width; height: 1
                            y: 4 + index * (graph.height - 8) / 2
                            color: "#343545"
                        }
                    }
                    Shape {
                        anchors.fill: parent
                        preferredRendererType: Shape.CurveRenderer
                        ShapePath {
                            strokeWidth: -1
                            fillGradient: LinearGradient {
                                y2: graph.height
                                GradientStop { position: 0; color: Qt.alpha(panel.accent, 0.32) }
                                GradientStop { position: 1; color: Qt.alpha(panel.accent, 0.025) }
                            }
                            PathSvg {
                                path: graph.line ? "M " + graph.points[0].x + " " + graph.height
                                    + " L " + graph.line.slice(2) + " L " + (graph.width-4) + " " + graph.height + " Z" : ""
                            }
                        }
                        ShapePath {
                            fillColor: "transparent"; strokeColor: panel.accent; strokeWidth: 2
                            capStyle: ShapePath.RoundCap
                            PathSvg { path: graph.line }
                        }
                    }
                    Rectangle {
                        visible: graph.points.length > 0
                        x: graph.width - 7; y: (graph.points[graph.points.length-1]?.y ?? 4) - 3
                        width: 6; height: 6; radius: 3; color: panel.accent
                    }
                }
            }
        }
        // Baselines and separators stay fixed when a value changes digit count.
        Grid {
            x: 20; y: panel.batteryMode ? 124 : 196
            columns: 2; columnSpacing: 22
            Repeater {
                model: panel.stats.length
                delegate: Item {
                    required property int index
                    width: (surface.width - 62) / 2
                    height: 66
                    Rectangle { width: parent.width; height: 1; color: "#393a4a" }
                    Text {
                        y: 9
                        text: panel.stats[parent.index][0]
                        color: panel.muted
                        font.family: panel.family; font.pixelSize: 13
                    }
                    Text {
                        y: 28; width: parent.width
                        text: panel.stats[parent.index][1]
                        font.family: panel.family; font.pixelSize: 18; font.weight: Font.DemiBold
                        fontSizeMode: Text.HorizontalFit; minimumPixelSize: 13
                        color: panel.ink
                    }
                }
            }
        }
    }
}

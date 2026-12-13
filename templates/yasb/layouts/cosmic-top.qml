import QtQuick
import Yasb.Bar

BarBase {
    id: top
    padding: 12
    spacing: 5
    readonly property int sideWidth: 640
    // Keep fixed-width cells stable while secondary widgets load. Battery is
    // first on the right-aligned row; Stack normally occupies no space.
    readonly property var startupWidths: ({PowerMenu: 26, PinnedApps: 162, Media: 180, Taskbar: 0, KomoStack: 0, Battery: 0})

    WidgetSlot {
        id: leftSlot
        name: "left"
        alignment: "left"
        anchors.left: parent.left
        width: Math.min(top.sideWidth, Math.floor(parent.width / 2))
        height: parent.height
    }
    WidgetSlot {
        id: rightSlot
        name: "right"
        alignment: "right"
        anchors.right: parent.right
        width: leftSlot.width
        spacing: 6
        height: parent.height
    }
    WidgetSlot {
        name: "center"
        alignment: "center"
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.max(0, parent.width - 2 * (Math.max(leftSlot.contentLength, rightSlot.contentLength) + 10))
        height: parent.height
        clip: true
    }
}

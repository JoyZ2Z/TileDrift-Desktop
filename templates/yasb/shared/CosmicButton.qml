import QtQuick
import QtQuick.Controls
import Yasb.Bar

AbstractButton {
    id: button
    required property BarBase bar
    property color textColor: bar.theme.colors.text
    property color buttonColor: "transparent"
    implicitWidth: Math.max(25, caption.implicitWidth + 12)
    implicitHeight: 28
    hoverEnabled: true
    readonly property bool motion: Qt.styleHints.accessibility.motionPreference !== Qt.ReducedMotion

    background: Rectangle {
        anchors.topMargin: 3
        anchors.bottomMargin: 3
        radius: 7
        Behavior on color { enabled: button.motion; ColorAnimation { duration: 85 } }
        color: button.hovered || button.visualFocus ? button.bar.theme.colors.hover : button.buttonColor
    }

    contentItem: Text {
        id: caption
        scale: !button.motion ? 1 : button.down ? 0.93 : button.hovered ? 1.045 : 1
        Behavior on scale { NumberAnimation { duration: 85; easing.type: Easing.OutCubic } }
        text: button.text
        textFormat: Text.PlainText
        color: button.enabled ? button.textColor : button.bar.theme.colors.textSecondary
        font: button.font
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }
}

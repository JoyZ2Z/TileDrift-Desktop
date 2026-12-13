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
    property bool secondaryDown: false
    background: CosmicFeedback {
        id: feedback
        hot: button.hovered || button.visualFocus
        held: button.down || button.secondaryDown
        tint: button.textColor
        resting: button.buttonColor
    }

    Connections {
        target: button
        function onClicked() { iconMotion.play() }
    }
    contentItem: Text {
        id: caption
        transform: CosmicIconMotion { id: iconMotion }
        scale: feedback.zoom
        text: button.text
        textFormat: Text.PlainText
        color: button.enabled ? button.textColor : button.bar.theme.colors.textSecondary
        font: button.font
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }
}

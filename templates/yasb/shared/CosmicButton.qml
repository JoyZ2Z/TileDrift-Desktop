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
    leftInset: Math.max(0, (width - caption.contentWidth - 10) / 2)
    rightInset: leftInset
    topInset: Math.max(0, (height - 28) / 2)
    bottomInset: topInset
    background: CosmicFeedback {
        id: feedback
        hot: button.hovered || button.visualFocus
        held: button.down || button.secondaryDown
        tint: Qt.alpha(button.bar.theme.colors.hover, 1)
        resting: button.buttonColor
    }

    contentItem: Text {
        id: caption
        transform: Scale {
            origin.x: caption.width / 2
            origin.y: caption.height / 2
            xScale: feedback.zoomFor(caption.contentWidth)
            yScale: feedback.zoomY
        }
        text: button.text
        textFormat: Text.PlainText
        color: button.enabled ? button.textColor : button.bar.theme.colors.textSecondary
        font: button.font
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }
}

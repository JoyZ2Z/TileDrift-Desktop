import QtQuick
import QtQuick.Controls
import Yasb.Bar

Item {
    id: apps
    required property BarBase bar

    readonly property bool motion: Qt.styleHints.accessibility.motionPreference !== Qt.ReducedMotion
    implicitWidth: buttons.implicitWidth + 4
    implicitHeight: buttons.implicitHeight

    Rectangle {
        anchors.fill: buttons
        anchors.margins: -2
        radius: 9
        color: "#111213"
        border.color: apps.bar.theme.colors.border
        border.width: 1
    }

    Row {
        id: buttons
        anchors.centerIn: parent
        spacing: 2

        Repeater {
            model: @@PINNED_APPS@@
            delegate: AbstractButton {
                id: button
                required property var modelData
                width: 30
                height: 24
                hoverEnabled: true
                Accessible.name: modelData.name
                onClicked: {
                    if (Qt.openUrlExternally(Qt.resolvedUrl(modelData.shortcut)) && apps.motion)
                        launch.restart()
                }
                // Move the artwork only. Repeated clicks restart from the current height.
                SequentialAnimation {
                    id: launch
                    NumberAnimation { target: lift; property: "y"; to: -3; duration: 88; easing.type: Easing.OutCubic }
                    NumberAnimation { target: lift; property: "y"; to: 0; duration: 105; easing.type: Easing.InQuad }
                    NumberAnimation { target: lift; property: "y"; to: -0.65; duration: 45; easing.type: Easing.OutQuad }
                    NumberAnimation { target: lift; property: "y"; to: 0; duration: 60; easing.type: Easing.InOutQuad }
                }
                background: Rectangle {
                    radius: 4
                    Behavior on color { enabled: apps.motion; ColorAnimation { duration: 85 } }
                    color: button.hovered || button.visualFocus
                        ? Qt.alpha(apps.bar.theme.colors.text, 0.12) : "transparent"
                }
                contentItem: Item {
                    transform: Translate { id: lift }
                    scale: !apps.motion ? 1 : button.down ? 0.92 : button.hovered ? 1.06 : 1
                    Behavior on scale { NumberAnimation { duration: 85; easing.type: Easing.OutCubic } }
                    Image {
                        anchors.centerIn: parent
                        width: 16
                        height: 16
                        source: button.modelData.icon
                        fillMode: Image.PreserveAspectFit
                        mipmap: true
                        visible: button.modelData.icon.length > 0
                    }
                    Text {
                        anchors.centerIn: parent
                        visible: button.modelData.icon.length === 0
                        text: button.modelData.label
                        color: apps.bar.theme.colors.text
                    }
                }
            }
        }
    }
}

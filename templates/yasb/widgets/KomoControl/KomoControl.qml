import QtQuick
import QtQuick.Controls
import Yasb
import Yasb.Bar
import "../../shared"

CosmicButton {
    id: button
    text: "󰘳"
    Accessible.name: "Komorebi control"
    readonly property string cli: "@@BIN@@/komorebic-no-console.exe"
    readonly property string desktopAction: "@@RUNTIME@@/bin/komorebi-window-action.exe"
    textColor: bar.theme.colors.selected
    font.family: "CaskaydiaCove NFP"
    font.pixelSize: 16
    onClicked: {
        if (menu.visible) {
            menu.close()
            return
        }
        if (!version.output && !version.running)
            version.run()
        menu.open()
    }

    KomorebiWorkspacesModel { id: workspaces; screenName: button.bar.screenName }
    Process { id: version; command: [button.cli, "--version"]; timeout: 3000 }
    Process { id: action; timeout: 12000 }

    function run(program, args) {
        if (!action.running) {
            action.command = [program].concat(args)
            action.run()
        }
    }

    component CommandButton: AbstractButton {
        id: command
        required property string glyph
        required property color accent
        width: 88; height: 78
        hoverEnabled: true
        Accessible.name: text
        background: Rectangle {
            radius: 10
            color: command.down ? Qt.alpha(command.accent, 0.24)
                : command.hovered && command.enabled || command.visualFocus ? Qt.alpha(command.accent, 0.14)
                : "#2c2d3c"
            border.width: 1
            border.color: command.visualFocus ? command.accent : "#414356"
        }
        contentItem: Item {
            scale: !feedbackMotion ? 1 : command.down ? 0.95 : command.hovered && command.enabled ? 1.025 : 1
            readonly property bool feedbackMotion: Qt.styleHints.accessibility.motionPreference !== Qt.ReducedMotion
            Behavior on scale { NumberAnimation { duration: 80; easing.type: Easing.OutCubic } }
            opacity: command.enabled ? 1 : 0.48
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.verticalCenter: parent.verticalCenter
                anchors.verticalCenterOffset: -10
                text: command.glyph
                font.family: "Segoe Fluent Icons"; font.pixelSize: 21
                color: command.accent
                scale: command.down ? 0.93 : command.hovered && command.enabled ? 1.06 : 1
                Behavior on scale {
                    enabled: Qt.styleHints.accessibility.motionPreference !== Qt.ReducedMotion
                    NumberAnimation { duration: 85; easing.type: Easing.OutCubic }
                }
            }
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.verticalCenter: parent.verticalCenter
                anchors.verticalCenterOffset: 16
                text: command.text
                font.family: "Segoe UI Variable"; font.pixelSize: 13; font.weight: Font.DemiBold
                color: "#e2e5f5"
            }
        }
    }

    Popup {
        id: menu
        parent: button
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
        objectName: "commandPopup"
        popupType: Popup.Window
        x: Math.round((button.width - width) / 2)
        y: button.height + 6
        width: 310; height: 140
        padding: 15
        focus: true
        background: Rectangle { color: "#20202b"; radius: 14; border.color: "#45475a" }
        enter: Transition {
            NumberAnimation {
                property: "opacity"; from: 0; to: 1
                duration: Qt.styleHints.accessibility.motionPreference === Qt.ReducedMotion ? 0 : 115
                easing.type: Easing.OutCubic
            }
        }
        contentItem: Item {
            Text {
                // --version also prints branch, commit and build details.
                readonly property var release: /^komorebi(?:c)?\s+v?(\d+\.\d+\.\d+)/i.exec(String(version.output || "").trim())
                text: release ? "Komorebi " + release[1] : "Komorebi"
                maximumLineCount: 1
                wrapMode: Text.NoWrap
                height: 24
                clip: true
                color: "#e2e5f5"
                font.family: "Segoe UI Variable"; font.pixelSize: 14; font.weight: Font.DemiBold
                width: 180; elide: Text.ElideRight
                textFormat: Text.PlainText
            }
            Row {
                anchors.right: parent.right
                spacing: 6
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 7; height: 7; radius: 4
                    color: workspaces.connected ? "#94e2d5" : "#f9e2af"
                }
                Text {
                    text: workspaces.connected ? "Connected" : "Offline"
                    color: "#b1b6ce"
                    font.family: "Segoe UI Variable"; font.pixelSize: 12
                }
            }
            Row {
                anchors.bottom: parent.bottom
                spacing: 8
                CommandButton {
                    text: "Start"; glyph: "\ue768"; accent: "#94e2d5"
                    enabled: !workspaces.connected && !action.running
                    onClicked: { menu.close(); button.run(button.desktopAction, ["start"]) }
                }
                CommandButton {
                    text: "Stop"; glyph: "\ue71a"; accent: "#f38ba8"
                    enabled: workspaces.connected && !action.running
                    onClicked: { menu.close(); button.run(button.desktopAction, ["stop"]) }
                }
                CommandButton {
                    text: "Reload"; glyph: "\ue72c"; accent: "#b4befe"
                    enabled: workspaces.connected && !action.running
                    onClicked: { menu.close(); button.run(button.cli, ["replace-configuration", "@@KOMO_PROFILE@@/komorebi.json"]) }
                }
            }
        }
    }
}

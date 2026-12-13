import QtQuick

// Decoration only. No pointer grab or change to the control's layout.
Rectangle {
    id: feedback
    required property bool hot
    required property bool held
    required property color tint
    property color resting: "transparent"
    readonly property bool motion: Qt.styleHints.accessibility.motionPreference !== Qt.ReducedMotion
    property real warmth: hot ? 1 : 0
    property real impulse: 0
    readonly property real pressure: held ? 1 : impulse
    readonly property real zoom: motion ? 1 + 0.055 * warmth - 0.125 * pressure : 1
    radius: 7
    color: resting
    Behavior on warmth {
        enabled: feedback.motion
        NumberAnimation { duration: 85; easing.type: Easing.OutCubic }
    }
    onHeldChanged: {
        release.stop()
        if (!held && motion && visible)
            release.start()
        else
            impulse = 0
    }
    NumberAnimation {
        id: release
        target: feedback; property: "impulse"
        from: 1; to: 0; duration: 135; easing.type: Easing.OutCubic
    }
    Rectangle {
        anchors.fill: parent
        radius: parent.radius
        color: feedback.tint
        opacity: 0.12 * feedback.warmth + 0.17 * feedback.pressure
    }
}

import QtQuick

// Transform only the artwork. Hit areas, dividers and focus frames stay still.
Translate {
    id: lift
    property bool enabled: Qt.styleHints.accessibility.motionPreference !== Qt.ReducedMotion
    property int expected: -1
    property double deadline: 0
    function cancel() {
        sequence.stop()
        y = 0
        expected = -1
    }
    onEnabledChanged: if (!enabled) cancel()
    function play(expect = -1) {
        if (!enabled) return
        expected = expect
        if (expect >= 0) deadline = Date.now() + 600
        sequence.restart()
    }
    // The native acknowledgement of a click is not a second user action.
    function confirm(collapsed) {
        const echo = expected === Number(collapsed) && Date.now() <= deadline
        expected = -1
        if (!echo) play()
    }
    readonly property SequentialAnimation sequence: SequentialAnimation {
        NumberAnimation { target: lift; property: "y"; to: -3; duration: 88; easing.type: Easing.OutCubic }
        NumberAnimation { target: lift; property: "y"; to: 0; duration: 105; easing.type: Easing.InQuad }
        NumberAnimation { target: lift; property: "y"; to: -0.65; duration: 45; easing.type: Easing.OutQuad }
        NumberAnimation { target: lift; property: "y"; to: 0; duration: 60; easing.type: Easing.InOutQuad }
    }
}
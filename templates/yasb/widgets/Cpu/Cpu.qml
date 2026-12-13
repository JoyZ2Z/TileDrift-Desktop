// Sidebar settings for YASB 3.0.0 Dev (6c57d5f0).
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import Yasb
import Yasb.Bar
import "../../shared"
import "../../shared/monitors"
import Yasb.Themes

Item {
    id: cpu

    component Settings: QtObject {
        required property Theme theme

        // Label placeholders: {info[percent][total]} and {info[percent][core]} (every core, space-separated) in %,
        // {info[freq][current]} and {info[freq][max]} (base) in MHz, {info[cores][physical]} {info[cores][total]}.
        // :.2f after a name gives two decimals, as {info[freq][current]:.2f}. Right-click shows the alternate label.
        property string label: "CPU {info[percent][total]:.0f}%"
        property string alternateLabel: "CPU {info[percent][total]:.0f}%"
        property int updateInterval: 1000
        // Horizontal guides on the history graph
        property bool graphGrid: true
        // The glyph in front of the text, drawn in iconFont and the text colour; "" for none
        property string icon: ""
        property int iconSize: theme.bar.iconFont.pixelSize
        // Hotkey that opens the popup, such as "alt+shift+c"
        property string hotkey: ""
        // Text on the bar takes the theme's colour, and labels the bar's font; parts set in font replace the bar's
        property color textColor: "#fab387"
        property font font
        font.pixelSize: theme.bar.font.pixelSize
        font.weight: Font.DemiBold
        // Glyphs take the theme's icon font, each part unless the widget file sets it
        property font iconFont
        iconFont.family: theme.bar.iconFont.family
        iconFont.weight: theme.bar.iconFont.weight
        iconFont.variableAxes: theme.bar.iconFont.variableAxes
    }

    required property BarBase bar
    readonly property Theme theme: bar.theme
    readonly property Settings settings: Settings {
        theme: cpu.theme
    }

    property bool showAlternate: false
    readonly property string text: format(showAlternate ? settings.alternateLabel : settings.label)
    property list<real> history: []

    readonly property bool dark: theme.dark
    readonly property string edge: bar.edge

    function format(template: string): string {
        return template.replace(/\{info\[(percent|freq|cores)\]\[(\w+)\](?::\.(\d+)f)?\}/g, (match, group, key, decimals) => {
            const values = monitor.data[group]
            if (!Object.prototype.hasOwnProperty.call(values, key))
                return match
            const value = values[key]
            const show = number => decimals === undefined ? String(number) : number.toFixed(Number(decimals))
            return typeof value === "number" ? show(value) : Array.from(value, show).join(" ")
        })
    }

    implicitWidth: row.implicitWidth
    implicitHeight: row.implicitHeight

    Component.onDestruction: popup.hide()

    CpuMonitor {
        id: monitor

        updateInterval: cpu.settings.updateInterval
        onDataChanged: cpu.history = [...cpu.history, monitor.data.percent.total].slice(-60)
    }

    CosmicFeedback {
        id: feedback
        // Center on the actual readout, without taking space from its neighbours.
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(parent.width + 4, barLabel.contentWidth + 10)
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.topMargin: 3
        anchors.bottomMargin: 3
        hot: monitorHit.containsMouse && monitorHit.enabled
        held: monitorHit.pressed
        tint: Qt.alpha(cpu.theme.colors.hover, 1)
    }

    Row {
        id: row
        // Keep the click target, popup anchor, and reserved text width fixed.
        transform: Scale {
            origin.x: row.width / 2
            origin.y: row.height / 2
            xScale: feedback.zoomFor(barLabel.contentWidth)
            yScale: feedback.zoomY
        }

        height: parent.height
        spacing: 4

        Text {
            anchors.verticalCenter: parent.verticalCenter
            visible: cpu.settings.icon !== ""
            text: cpu.settings.icon
            color: cpu.settings.textColor
            font.family: cpu.settings.iconFont.family
            font.weight: cpu.settings.iconFont.weight
            font.variableAxes: cpu.settings.iconFont.variableAxes
            font.pixelSize: cpu.settings.iconSize
        }

        Label {
            objectName: "label"
            id: barLabel
            width: 72
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: 13
            horizontalAlignment: Text.AlignHCenter
            anchors.verticalCenter: parent.verticalCenter
            visible: text !== ""
            text: cpu.text.replace(/^CPU (\d)%$/, "CPU 0$1%")
            textFormat: Text.PlainText
            color: cpu.settings.textColor
            font: cpu.settings.font
        }
    }

    Process {
        id: taskManager
        command: ["@@WINDOWS@@/System32/Taskmgr.exe"]
    }

    MouseArea {
        id: monitorHit
        hoverEnabled: true
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: Qt.PointingHandCursor
        onClicked: mouse => {
            if (mouse.button === Qt.LeftButton)
                popup.toggle()
            else
                taskManager.run()
        }
    }

    Hotkey {
        keys: cpu.settings.hotkey
        onActivated: popup.toggle()
    }

    CosmicMonitor {
        id: popup
        anchor: cpu
        theme: cpu.theme
        statRows: 2
        title: "CPU usage"
        accent: cpu.settings.textColor
        percent: visible ? monitor.data.percent.total : 0
        detail: "Last 60 seconds"
        history: visible ? cpu.history : []
        gridVisible: cpu.settings.graphGrid
        stats: visible ? [
            ["Current frequency", monitor.data.freq.current.toFixed(0) + " MHz"],
            ["Base frequency", monitor.data.freq.max.toFixed(0) + " MHz"],
            ["Cores / Logical", monitor.data.cores.physical + " / " + monitor.data.cores.total],
            ["CPU Package", Number.isFinite(monitor.data.packageWatts) && monitor.data.packageWatts > 0
                ? monitor.data.packageWatts.toFixed(1) + " W" : "N/A"]
        ] : []
    }
}

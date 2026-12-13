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
    id: memory

    component Settings: QtObject {
        required property Theme theme

        // Label placeholders: {virtual_mem_percent} and {swap_mem_percent} in %; sizes such as 8.0G: {virtual_mem_used}
        // {virtual_mem_free} (the same as {virtual_mem_avail}) {virtual_mem_total} {virtual_mem_cached} {swap_mem_used}
        // {swap_mem_free} {swap_mem_total}, and {virtual_mem_outof} for used / total. :.0f after a name sets the decimals,
        // as {virtual_mem_percent:.0f}. Right-click shows the alternate label.
        property string label: "RAM {virtual_mem_percent:.0f}%"
        property string alternateLabel: "RAM {virtual_mem_percent:.0f}%"
        property int updateInterval: 1000
        // Horizontal guides on the history graph
        property bool graphGrid: true
        // The glyph in front of the text, drawn in iconFont and the text colour; "" for none
        property string icon: ""
        property int iconSize: theme.bar.iconFont.pixelSize
        // Text on the bar takes the theme's colour, and labels the bar's font; parts set in font replace the bar's
        property color textColor: "#cba6f7"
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
        theme: memory.theme
    }

    property bool showAlternate: false
    readonly property string text: format(showAlternate ? settings.alternateLabel : settings.label)
    property list<real> history: []

    readonly property bool dark: theme.dark
    readonly property string edge: bar.edge

    function popupSize(bytes: real): string {
        if (Math.abs(bytes) === 1)
            return "1 Byte"
        if (Math.abs(bytes) < 1024)
            return `${Math.trunc(bytes)} Bytes`
        const units = ["KB", "MB", "GB", "TB", "PB", "EB", "ZB", "YB"]
        let unit = 1024
        let index = 0
        while (index < units.length - 1 && Math.abs(bytes) >= unit * 1024) {
            unit *= 1024
            ++index
        }
        return `${(bytes / unit).toFixed(1)} ${units[index]}`
    }

    function size(bytes: real, decimals: int): string {
        if (Math.abs(bytes) < 1024)
            return `${Math.trunc(bytes)}B`
        const units = "KMGTPEZY"
        let unit = 1024
        let index = 0
        while (index < units.length - 1 && Math.abs(bytes) >= unit * 1024) {
            unit *= 1024
            ++index
        }
        return `${(bytes / unit).toFixed(decimals)}${units[index]}`
    }

    function format(template: string): string {
        const data = monitor.data
        const sizes = {
            virtual_mem_used: data.virtual.used,
            virtual_mem_free: data.virtual.free,
            virtual_mem_avail: data.virtual.available,
            virtual_mem_total: data.virtual.total,
            virtual_mem_cached: data.cached_bytes,
            swap_mem_used: data.swap.used,
            swap_mem_free: data.swap.free,
            swap_mem_total: data.swap.total
        }
        const percents = { virtual_mem_percent: data.virtual.percent, swap_mem_percent: data.swap.percent }
        return template.replace(/\{((?:virtual|swap)_mem_\w+)(?::\.(\d+)f)?\}/g, (match, name, decimals) => {
            const places = decimals === undefined ? 1 : Number(decimals)
            if (sizes[name] !== undefined)
                return size(sizes[name], places)
            if (percents[name] !== undefined)
                return decimals === undefined ? String(percents[name]) : percents[name].toFixed(places)
            if (name === "virtual_mem_outof")
                return `${size(data.virtual.used, places)} / ${size(data.virtual.total, places)}`
            return match
        })
    }

    implicitWidth: row.implicitWidth
    implicitHeight: row.implicitHeight

    Component.onDestruction: popup.hide()

    MemoryMonitor {
        id: monitor

        updateInterval: memory.settings.updateInterval
        onDataChanged: memory.history = [...memory.history, monitor.data.virtual.percent].slice(-60)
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
        tint: Qt.alpha(memory.theme.colors.hover, 1)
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
            visible: memory.settings.icon !== ""
            text: memory.settings.icon
            color: memory.settings.textColor
            font.family: memory.settings.iconFont.family
            font.weight: memory.settings.iconFont.weight
            font.variableAxes: memory.settings.iconFont.variableAxes
            font.pixelSize: memory.settings.iconSize
        }

        Label {
            id: barLabel
            objectName: "label"
            width: Math.max(72, Math.ceil(barLabelReserve.advanceWidth) + 1)
            horizontalAlignment: Text.AlignHCenter
            anchors.verticalCenter: parent.verticalCenter
            visible: text !== ""
            text: memory.text
            textFormat: Text.PlainText
            color: memory.settings.textColor
            font: memory.settings.font

            TextMetrics {
                id: barLabelReserve
                font: barLabel.font
                text: "RAM 100%"
            }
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

    CosmicMonitor {
        id: popup
        anchor: memory
        theme: memory.theme
        statRows: 2
        title: "Memory usage"
        accent: memory.settings.textColor
        percent: visible ? monitor.data.virtual.percent : 0
        detail: visible ? memory.popupSize(monitor.data.virtual.total) + " total" : ""
        history: visible ? memory.history : []
        gridVisible: memory.settings.graphGrid
        stats: visible ? [
            ["In use", memory.popupSize(monitor.data.virtual.used)],
            ["Available", memory.popupSize(monitor.data.virtual.available)],
            ["Cached", memory.popupSize(monitor.data.cached_bytes)],
            ["Swap used", memory.popupSize(monitor.data.swap.used)]
        ] : []
    }
}

// Sidebar settings for YASB 3.0.0 Dev (6c57d5f0).
import QtQuick
import QtQuick.Controls
import Yasb
import Yasb.Bar
import Yasb.Themes
import "../../shared"
import "../../shared/monitors"

Item {
    id: battery

    component Settings: QtObject {
        required property Theme theme

        // Placeholders: {percent} {time_remaining} {is_charging} {power} {voltage} {capacity} {full_capacity}
        // {designed_capacity} {temperature} {cycle_count} {health} {chemistry}; "" shows only the icons
        property string label: "{percent}%  {power}  {time_remaining}"
        property string alternateLabel: "{percent}%  {power}  {time_remaining}"
        property int updateInterval: 1000
        // {time_remaining} in words ("2 hours") instead of H:MM:SS
        property bool timeRemainingNatural: false
        property string timeRemainingUnlimited: "N/A"
        // Hide the widget on systems without a battery, otherwise it says so
        property bool hideUnsupported: true
        // Highest percentage of each status, above high is full
        property int criticalThreshold: 10
        property int lowThreshold: 25
        property int mediumThreshold: 75
        property int highThreshold: 95
        // Glyphs from empty to full; the percentage picks one, spread over however many there are
        property list<string> batteryIcons: ["\ue850", "\ue851", "\ue852", "\ue853", "\ue854", "\ue855", "\ue856", "\ue857", "\ue858", "\ue859", "\ue83f"]
        property list<string> chargingIcons: ["\ue85a", "\ue85b", "\ue85c", "\ue85d", "\ue85e", "\ue85f", "\ue860", "\ue861", "\ue862", "\ue83e", "\uea93"]
        // The charging icon blinks while the battery charges
        property bool blinkCharging: true
        property int blinkInterval: 500

        // Text on the bar takes the theme's colour, and labels the bar's font; parts set in font replace the bar's
        property color textColor: "#89b4fa"
        property font font
        font.pixelSize: theme.bar.font.pixelSize
        font.weight: Font.DemiBold
        // The icon takes the theme's icon font, each part unless the widget file sets it
        property int iconSize: theme.bar.iconFont.pixelSize
        property font iconFont
        iconFont.family: theme.bar.iconFont.family
        iconFont.weight: theme.bar.iconFont.weight
        iconFont.variableAxes: theme.bar.iconFont.variableAxes
        // The icon by status, and while it blinks
        property color criticalColor: theme.colors.critical
        property color lowColor: theme.colors.warning
        property color mediumColor: textColor
        property color highColor: textColor
        property color fullColor: textColor
        property color chargingColor: textColor
        property color blinkingColor: theme.colors.success
    }

    required property BarBase bar
    readonly property Theme theme: bar.theme
    readonly property Settings settings: Settings {
        theme: battery.theme
    }

    property bool showAlternate: false

    readonly property bool dark: theme.dark

    readonly property var info: monitor.data
    readonly property bool shown: monitor.available || !settings.hideUnsupported
    readonly property bool pluggedIn: info.charging || info.pluggedIn
    // critical, low, medium, high or full by percentage
    readonly property string level: {
        const percent = info.percent
        if (percent <= settings.criticalThreshold)
            return "critical"
        if (percent <= settings.lowThreshold)
            return "low"
        if (percent <= settings.mediumThreshold)
            return "medium"
        if (percent <= settings.highThreshold)
            return "high"
        return "full"
    }
    // The level, or charging while the battery charges
    readonly property string status: info.charging ? "charging" : level
    readonly property color statusColor: ({
            critical: settings.criticalColor,
            low: settings.lowColor,
            medium: settings.mediumColor,
            high: settings.highColor,
            full: settings.fullColor,
            charging: settings.chargingColor
        })[status]
    readonly property string text: {
        if (!monitor.available)
            return "Battery info not available"
        return format(showAlternate ? settings.alternateLabel : settings.label)
    }

    function fixed(value: var, digits: int): string {
        return value === null || value === undefined ? "N/A" : Number(value).toFixed(digits)
    }

    function timeRemaining(): string {
        if (info.timeUnlimited)
            return settings.timeRemainingUnlimited
        if (info.timeUnknown || info.timeRemaining < 0)
            return "N/A"
        const hours = Math.floor(info.timeRemaining / 3600)
        const minutes = Math.floor(info.timeRemaining / 60) % 60
        return String(hours).padStart(2, "0") + ":" + String(minutes).padStart(2, "0")
    }

    function format(template: string): string {
        if (template === "")
            return ""
        const values = {
            percent: String(info.percent),
            time_remaining: timeRemaining(),
            is_charging: info.charging ? "yes" : "no",
            power: info.rate === null || info.rate === undefined ? "N/A" : (info.rate === 0 ? "" : battery.pluggedIn ? "+" : "-") + Math.abs(info.rate).toFixed(1) + "W",
            voltage: fixed(info.voltage, 2),
            capacity: fixed(info.capacity, 0),
            full_capacity: fixed(info.fullCapacity, 0),
            designed_capacity: fixed(info.designedCapacity, 0),
            temperature: fixed(info.temperature, 1),
            cycle_count: fixed(info.cycleCount, 0),
            health: fixed(info.health, 1),
            chemistry: info.chemistry || "N/A"
        }
        return template.replace(/\{(\w+)\}/g, (match, key) => values[key] ?? match)
    }

    implicitWidth: shown ? row.implicitWidth : 0
    implicitHeight: shown ? row.implicitHeight : 0
    visible: shown
    activeFocusOnTab: monitor.available
    Accessible.role: Accessible.Button
    Accessible.onPressAction: popup.toggle()
    Keys.onReturnPressed: popup.toggle()
    Keys.onSpacePressed: popup.toggle()
    Component.onDestruction: popup.hide()

    Accessible.name: monitor.available ? `Battery ${info.percent}%${info.charging ? ", charging" : pluggedIn ? ", plugged in" : ""}`
        : "Battery info not available"

    BatteryMonitor {
        id: monitor

        updateInterval: battery.settings.updateInterval
    }

    CosmicFeedback {
        id: feedback
        // The slot reserves the longest reading. Fit the hover surface to
        // the actual right-aligned text, with equal padding on both sides.
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        x: row.x + barLabel.x + barLabel.width - barLabel.contentWidth - 5
        width: barLabel.contentWidth + 10
        anchors.topMargin: 3
        anchors.bottomMargin: 3
        hot: monitorHit.containsMouse && monitorHit.enabled
        held: monitorHit.pressed
        tint: Qt.alpha(battery.theme.colors.hover, 1)
    }

    Row {
        id: row
        // Keep the click target, popup anchor, and reserved text width fixed.
        transform: Scale {
            origin.x: feedback.x + feedback.width / 2
            origin.y: row.height / 2
            xScale: feedback.zoomFor(barLabel.contentWidth)
            yScale: feedback.zoomY
        }

        height: parent.height
        spacing: 4

        Text {
            id: icon

            property bool blinkOn: true
            readonly property list<string> icons: battery.pluggedIn ? battery.settings.chargingIcons : battery.settings.batteryIcons

            objectName: "icon"
            y: Math.round((parent.height - height) / 2)
            width: battery.settings.iconSize
            height: battery.settings.iconSize
            visible: false
            // Spread the percentage over however many glyphs there are
            text: icons.length > 0 ? icons[Math.max(0, Math.min(icons.length - 1,
                Math.round(battery.info.percent / 100 * (icons.length - 1))))] : ""
            textFormat: Text.PlainText
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            font.family: battery.settings.iconFont.family
            font.weight: battery.settings.iconFont.weight
            font.variableAxes: battery.settings.iconFont.variableAxes
            font.pixelSize: battery.settings.iconSize
            color: blinkOn ? battery.statusColor : battery.settings.blinkingColor

            Behavior on color {
                enabled: feedback.motion
                ColorAnimation { duration: Math.min(150, battery.settings.blinkInterval / 2) }
            }

            // Only while charging, not while plugged in and full
            Timer {
                interval: battery.settings.blinkInterval
                repeat: true
                running: feedback.motion && icon.visible && battery.settings.blinkCharging && battery.info.charging
                onRunningChanged: {
                    if (!running)
                        icon.blinkOn = true
                }
                onTriggered: icon.blinkOn = !icon.blinkOn
            }
        }

        Label {
            id: barLabel
            objectName: "label"
            // Keep the 2.0.9 two-space separators in the text. Reserve width for the full readout.
            width: monitor.available ? Math.ceil(barLabelReserve.advanceWidth) + 1 : implicitWidth
            horizontalAlignment: Text.AlignRight
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: 12
            anchors.verticalCenter: parent.verticalCenter
            visible: text !== ""
            text: battery.text
            textFormat: Text.PlainText
            color: battery.settings.textColor
            font: battery.settings.font

            TextMetrics {
                id: barLabelReserve
                font: barLabel.font
                text: "100%  +99.9W  99:99"
            }
        }
    }

    MouseArea {
        id: monitorHit
        hoverEnabled: true
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        enabled: monitor.available
        acceptedButtons: Qt.LeftButton
        onClicked: popup.toggle()
    }

    function metric(value: var, digits: int, unit: string): string {
        return value == null || !Number.isFinite(value) ? "N/A" : value.toFixed(digits) + unit
    }

    CosmicMonitor {
        id: popup
        anchor: battery
        theme: battery.theme
        statRows: 3
        // Match the graph panels: one additional row replaces the plot.
        height: 333
        title: "Battery"
        accent: battery.statusColor
        batteryMode: true
        percent: visible ? battery.info.percent : 0
        detail: battery.info.charging && battery.info.rate !== 0 ? "Charging"
            : battery.pluggedIn ? "Plugged in" : "On battery"
        stats: visible ? [
            ["Battery power", battery.format("{power}")],
            battery.timeRemaining() === "N/A" && battery.info.fullCapacity >= 1000
                ? ["Full capacity", battery.metric(battery.info.fullCapacity / 1000, 1, " Wh")]
                : ["Time remaining", battery.timeRemaining()],
            ["Battery health", battery.metric(battery.info.health, 1, "%")],
            ["Cycle count", battery.metric(battery.info.cycleCount, 0, "")],
            ["Voltage", battery.metric(battery.info.voltage, 2, " V")],
            battery.info.temperature == null && battery.info.designedCapacity >= 1000
                ? ["Design capacity", battery.metric(battery.info.designedCapacity / 1000, 1, " Wh")]
                : ["Temperature", battery.metric(battery.info.temperature, 1, " °C")]
        ] : []
    }
}

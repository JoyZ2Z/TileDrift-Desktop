// Sidebar settings for YASB 3.0.0 Dev (6c57d5f0).
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Yasb
import Yasb.Bar
import Yasb.Common
import Yasb.Themes
import "../../shared"

Item {
    id: media

    component PopupIcons: QtObject {
        property string volume
        property string muted
        property string app
        property string cover
        property string shuffle
        property string previous
        property string play
        property string pause
        property string next
        property string repeat
        property string repeatOne
    }

    component Settings: QtObject {
        required property Theme theme

        property bool hideEmpty: false
        property string emptyLabel: "未播放"
        // The album art on the bar, in a circle; the icon glyph, in iconFont, shows while there is none
        property bool showThumbnail: true
        property int thumbnailSize: 28
        property string icon: "\ue8d6"
        property int iconSize: theme.bar.iconFont.pixelSize
        property bool showArtist: false
        property bool showProgress: false
        property int barWidth: 180
        property int barHeight: 32
        property int popupWidth: 280
        // The album art in the popup and its rounded corners
        property int imageSize: 160
        property int imageRadius: 12
        // The album art blurred behind the popup; artworkDim 0 shows it fully, 1 hides it
        property bool artworkBackground: true
        property real artworkDim: 0.85
        // Shuffle and repeat while they are on
        property color activeColor: theme.dark ? "#05ec4a" : "#0a8a3a"
        // Text on the bar takes the theme's colour, and labels the bar's font; parts set in font replace the bar's
        property color textColor: theme.colors.text
        property font font
        // Glyphs take the theme's icon font, each part unless the widget file sets it
        property font iconFont
        iconFont.family: theme.bar.iconFont.family
        iconFont.weight: theme.bar.iconFont.weight
        iconFont.variableAxes: theme.bar.iconFont.variableAxes
        // The glyph on the play button
        property color primaryGlyphColor: theme.colors.textOnAccent
        // The popup: the theme's, unless set here
        property color popupColor: theme.popup.background
        property color popupBorderColor: theme.popup.border
        property color popupTextColor: theme.colors.text
        property real popupRadius: theme.popup.radius
        property real popupGap: theme.popup.gap
        property int popupOpenDuration: theme.popup.openDuration
        property int popupCloseDuration: theme.popup.closeDuration
        // Text in the popup: the theme's font family, in this widget's sizes
        property font popupFont
        popupFont.family: theme.popup.font.family
        popupFont.pixelSize: 13
        property color popupDividerColor: theme.colors.divider
        readonly property PopupIcons popupIcons: PopupIcons {
            volume: "\ue767"
            muted: "\ue74f"
            // The player app's while it has no icon, and the album art's while there is none
            app: "\ue8d6"
            cover: "\ue8d6"
            shuffle: "\ue8b1"
            previous: "\uf8ac"
            play: "\uf5b0"
            pause: "\uf8ae"
            next: "\uf8ad"
            repeat: "\ue8ee"
            repeatOne: "\ue8ed"
        }
        property font popupIconFont
        popupIconFont.family: theme.popup.iconFont.family
        popupIconFont.weight: theme.popup.iconFont.weight
        popupIconFont.variableAxes: theme.popup.iconFont.variableAxes
        // Glyphs: the play button's, the other buttons', the player app's when it has no icon, and the one shown
        // without a cover
        property int playIconSize: 20
        property int controlIconSize: 16
        property int appIconSize: 16
        property int coverIconSize: 40
        // The track's title and artist, and the times beside the timeline
        property font trackTitleFont
        trackTitleFont.family: theme.popup.font.family
        trackTitleFont.pixelSize: 15
        trackTitleFont.weight: 600
        property font artistFont
        artistFont.family: theme.popup.font.family
        artistFont.pixelSize: 12
        artistFont.weight: 600
        property font timeFont
        timeFont.family: theme.popup.font.family
        timeFont.pixelSize: 11
        property color popupSecondaryTextColor: theme.colors.textSecondary
        property color popupTertiaryTextColor: theme.colors.textTertiary
        property color popupHoverColor: theme.colors.hover
        // The right-click menu: the theme's, unless set here
        property color menuColor: theme.menu.background
        property color menuBorderColor: theme.menu.border
        property color accentColor: theme.colors.accent
    }

    required property BarBase bar
    readonly property Theme theme: bar.theme
    readonly property Settings settings: Settings {
        theme: media.theme
    }

    readonly property bool dark: theme.dark
    readonly property string edge: bar.edge
    readonly property string label: player.title && media.settings.showArtist && player.artist
        ? `${player.title} - ${player.artist}` : player.title || player.appName
    readonly property var app: panel?.audio?.apps?.find(entry => (player.appId !== "" && entry.appId === player.appId)
        || (player.process !== "" && entry.process.toLowerCase() === player.process.toLowerCase())) ?? null

    function time(seconds: real): string {
        const total = Math.max(0, Math.floor(seconds))
        const pad = value => String(value).padStart(2, "0")
        const hours = Math.floor(total / 3600)
        const minutes = Math.floor(total % 3600 / 60)
        return hours > 0 ? `${hours}:${pad(minutes)}:${pad(total % 60)}` : `${minutes}:${pad(total % 60)}`
    }

    function placePopup() {
        const start = mapToGlobal(0, 0)
        let px = edge === "left" ? start.x + width + settings.popupGap
            : edge === "right" ? start.x - panel.width - settings.popupGap : start.x + (width - panel.width) / 2
        let py = edge === "top" ? start.y + height + settings.popupGap
            : edge === "bottom" ? start.y - panel.height - settings.popupGap : start.y + (height - panel.height) / 2
        const screen = media.Screen
        px = Math.max(screen.virtualX + 8, Math.min(px, screen.virtualX + screen.width - panel.width - 8))
        py = Math.max(screen.virtualY + 8, Math.min(py, screen.virtualY + screen.desktopAvailableHeight - panel.height - 8))
        panel.x = Math.round(px)
        panel.y = Math.round(py)
    }

    // Windows can deliver a single touchpad swipe as many small wheel
    // updates, including inertia. Latch until the stream goes quiet.
    property double lastSessionWheel: 0
    property real sessionDistance: 0
    property bool sessionLatched: false
    property bool lastWasNotch: false

    function scrollSession(event) {
        const angle = event.angleDelta.y || event.angleDelta.x
        const pixels = event.pixelDelta.y || event.pixelDelta.x
        if (!angle && !pixels)
            return

        const now = Date.now()
        const gap = now - lastSessionWheel
        const notch = !pixels && Math.abs(angle) === 120
        // Keep separate mechanical clicks responsive, even on the same source.
        if (gap < 0 || gap >= 190 || (notch && lastWasNotch && gap >= 85)) {
            sessionLatched = false
            sessionDistance = 0
        }
        lastSessionWheel = now
        lastWasNotch = notch
        if (sessionLatched)
            return

        // One deliberate movement, ignoring small reversals and trackpad noise.
        sessionDistance += pixels ? pixels * 3 : angle
        if (Math.abs(sessionDistance) >= 72) {
            sessionLatched = true
            player.switchSession(sessionDistance > 0 ? -1 : 1)
        }
    }

    // The popup owns the audio session callbacks. Construct once on first use.
    property var panel: null
    function togglePopup() {
        if (!panel)
            panel = panelFactory.createObject(media)
        if (!panel)
            return
        if (panel.visible)
            panel.close()
        else {
            panel.audio.refreshApps()
            placePopup()
            panel.open()
        }
    }

    readonly property bool shown: !settings.hideEmpty || player.available

    implicitWidth: shown ? settings.barWidth : 0
    implicitHeight: shown ? settings.barHeight : 0
    activeFocusOnTab: shown
    Accessible.ignored: !shown
    Accessible.role: Accessible.Button
    Accessible.name: player.available ? `${player.appName}: ${player.title}` : settings.emptyLabel
    Accessible.onPressAction: togglePopup()
    Keys.onReturnPressed: togglePopup()
    Keys.onSpacePressed: togglePopup()

    Component.onDestruction: panel?.hide()

    NowPlaying {
        id: player
        positionInterval: panel?.visible ? 250 : 1000
    }

    Connections {
        target: media.Window.window
        function onVisibleChanged() {
            if (!media.Window.window?.visible)
                panel?.hide()
        }
        function onXChanged() { if (panel?.visible) media.placePopup() }
        function onYChanged() { if (panel?.visible) media.placePopup() }
    }

    MouseArea {
        anchors.fill: parent
        id: mediaHit
        hoverEnabled: true
        enabled: media.shown
        cursorShape: Qt.PointingHandCursor
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
        onClicked: mouse => {
            if (mouse.button === Qt.LeftButton)
                media.togglePopup()
            else if (mouse.button === Qt.MiddleButton)
                player.playPause()
            else if (player.appId.toLowerCase() === "cn.toside.music.desktop" && "@@LX_MUSIC_URI@@".length > 0)
                Qt.openUrlExternally("@@LX_MUSIC_URI@@")
            else
                player.openApp()
        }
        onWheel: wheel => media.scrollSession(wheel)
    }

    CosmicFeedback {
        id: mediaFeedback
        anchors.centerIn: parent
        width: parent.width
        height: 28
        hot: media.shown && mediaHit.containsMouse
        held: mediaHit.pressed
        tint: Qt.alpha(media.theme.colors.hover, 1)
    }
    Row {
        id: row
        transform: Scale {
            origin.x: row.width / 2
            origin.y: row.height / 2
            xScale: mediaFeedback.zoomFor(row.width)
            yScale: mediaFeedback.zoomY
        }
        width: parent.width
        height: parent.height
        visible: media.shown
        spacing: 6

        Item {
            id: cover
            readonly property bool motion: Qt.styleHints.accessibility.motionPreference !== Qt.ReducedMotion
            property real reveal: 1
            opacity: 0.65 + 0.35 * reveal
            NumberAnimation {
                id: showCover
                target: cover; property: "reveal"; from: 0; to: 1
                duration: 130; easing.type: Easing.OutCubic
            }
            y: Math.round((parent.height - height) / 2)
            width: media.settings.thumbnailSize
            height: media.settings.thumbnailSize
            visible: player.available && media.settings.showThumbnail && thumbnail.status === Image.Ready
            layer.enabled: visible
            layer.effect: MultiEffect {
                maskEnabled: true
                maskSource: coverCircle
                maskThresholdMin: 0.5
                maskSpreadAtMin: 1
            }

            Image {
                id: thumbnail
                onStatusChanged: if (status === Image.Ready && cover.motion) showCover.restart()
                anchors.fill: parent
                source: player.thumbnail
                sourceSize: Qt.size(media.settings.thumbnailSize * 2, media.settings.thumbnailSize * 2)
                fillMode: Image.PreserveAspectCrop
            }

            Rectangle {
                id: coverCircle
                anchors.fill: parent
                radius: 5
                visible: false
                layer.enabled: true
            }
        }

        Text {
            anchors.verticalCenter: parent.verticalCenter
            visible: !cover.visible
            width: media.settings.thumbnailSize
            horizontalAlignment: Text.AlignHCenter
            text: media.settings.icon
            color: media.settings.textColor
            font.family: media.settings.iconFont.family
            font.weight: media.settings.iconFont.weight
            font.variableAxes: media.settings.iconFont.variableAxes
            font.pixelSize: media.settings.iconSize
        }

        Column {
            anchors.verticalCenter: parent.verticalCenter
            width: Math.max(0, row.width - media.settings.thumbnailSize - row.spacing)

            Label {
                width: parent.width
                text: player.available ? player.title || player.appName : media.settings.emptyLabel
                // Avoid a system-wide font fallback scan for the Chinese idle label at login.
                font.family: player.available ? media.theme.bar.font.family : "Microsoft YaHei UI"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: player.available ? media.settings.textColor : media.theme.colors.textSecondary
                font.pixelSize: 13
                font.weight: Font.DemiBold
            }

            Label {
                width: parent.width
                visible: text !== ""
                text: player.artist
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: media.theme.colors.textSecondary
                font.pixelSize: 12
            }
        }
    }

    Rectangle {
        anchors.bottom: parent.bottom
        width: player.duration > 0 ? parent.width * Math.min(1, player.position / player.duration) : 0
        height: 2
        radius: 1
        visible: media.shown && media.settings.showProgress && player.duration > 0
        color: media.settings.accentColor
    }

    component PlayerButton: Item {
        id: button

        property string glyph
        property bool active: false
        property bool primary: false

        signal clicked

        width: 40
        height: 40
        Accessible.role: Accessible.Button
        Accessible.onPressAction: button.clicked()

        CosmicFeedback {
            id: playerFeedback
            anchors.fill: parent
            radius: width / 2
            hot: button.enabled && area.containsMouse
            held: button.enabled && area.pressed
            resting: button.primary && button.enabled ? media.settings.popupTextColor : "transparent"
            tint: button.primary ? media.settings.primaryGlyphColor : media.settings.popupTextColor
        }

        Text {
            anchors.centerIn: parent
            scale: playerFeedback.zoomFor(contentWidth)
            text: button.glyph
            font.family: media.settings.popupIconFont.family
            font.weight: media.settings.popupIconFont.weight
            font.variableAxes: media.settings.popupIconFont.variableAxes
            font.pixelSize: button.primary ? media.settings.playIconSize : media.settings.controlIconSize
            color: button.primary && button.enabled ? media.settings.primaryGlyphColor
                : button.active ? media.settings.activeColor : media.settings.popupTextColor
            opacity: button.enabled ? 1 : 0.35
        }

        MouseArea {
            id: area
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: button.clicked()
        }
    }

    Component {
        id: panelFactory
        BackdropPopup {
            id: popup
            property AudioOutput audio: AudioOutput {}
            property real reveal: 0
            property bool volumeShown: false
            readonly property bool volumeHovered: volumeArea.containsMouse || volumeBoxHover.hovered
            title: "Now playing"
            width: media.settings.popupWidth
            height: popupContent.implicitHeight
            anchor: media
            font: media.settings.popupFont
            theme: media.theme
            backdropItem: surface
            enter: NumberAnimation { target: popup; property: "reveal"; to: 1; duration: media.settings.popupOpenDuration; easing.type: Easing.OutCubic }
            exit: NumberAnimation { target: popup; property: "reveal"; to: 0; duration: media.settings.popupCloseDuration; easing.type: Easing.InCubic }
            onVisibleChanged: {
                if (!visible) {
                    reveal = 0
                    volumeShown = false
                }
            }
            onVolumeHoveredChanged: volumeTimer.restart()

            Rectangle {
                id: surface
                anchors.fill: parent
                radius: media.settings.popupRadius
                color: media.settings.popupColor
                // Active and inactive only, so disabled controls keep the style's dimmed colours
                palette.active.accent: media.settings.accentColor
                palette.inactive.accent: media.settings.accentColor
                border.width: 1
                border.color: media.settings.popupBorderColor
                opacity: popup.reveal
                transformOrigin: media.edge === "bottom" ? Item.Bottom : Item.Top

                WheelHandler {
                    onWheel: event => media.scrollSession(event)
                }

                Timer {
                    id: volumeTimer
                    interval: popup.volumeHovered ? 150 : 350
                    onTriggered: popup.volumeShown = popup.volumeHovered && media.app !== null
                }

                Item {
                    id: artwork
                    anchors.fill: parent
                    anchors.margins: 1
                    visible: media.settings.artworkBackground && media.settings.artworkDim < 1 && player.thumbnail !== ""
                    opacity: 1 - media.settings.artworkDim
                    layer.enabled: visible
                    layer.effect: MultiEffect {
                        maskEnabled: true
                        maskSource: artworkMask
                        maskThresholdMin: 0.5
                        maskSpreadAtMin: 1
                    }

                    Image {
                        anchors.fill: parent
                        anchors.margins: -48
                        source: player.thumbnail
                        sourceSize: Qt.size(96, 96)
                        fillMode: Image.PreserveAspectCrop
                        layer.enabled: true
                        layer.effect: MultiEffect {
                            blurEnabled: true
                            blur: 1
                            blurMax: 48
                        }
                    }

                    Rectangle {
                        id: artworkMask
                        anchors.fill: parent
                        radius: surface.radius - 1
                        visible: false
                        layer.enabled: true
                    }
                }

                ColumnLayout {
                    id: popupContent
                    width: parent.width
                    spacing: 0

                    Item {
                        Layout.fillWidth: true
                        Layout.leftMargin: 16
                        Layout.rightMargin: 16
                        Layout.topMargin: 12
                        implicitHeight: 24
                        z: 1

                        Item {
                            id: volumeIcon
                            width: 24
                            height: 24
                            Accessible.role: Accessible.Button
                            Accessible.name: media.app?.muted ? `Unmute ${player.appName}` : `Mute ${player.appName}`
                            Accessible.onPressAction: {
                                if (media.app)
                                    audio.setAppMuted(media.app.key, !media.app.muted)
                            }

                            CosmicFeedback {
                                id: volumeFeedback
                                anchors.fill: parent
                                anchors.margins: -2
                                hot: volumeArea.enabled && volumeArea.containsMouse
                                held: volumeArea.pressed
                                tint: media.settings.popupTextColor
                            }
                            Text {
                                anchors.centerIn: parent
                                scale: volumeFeedback.zoomFor(contentWidth)
                                text: media.app?.muted ? media.settings.popupIcons.muted : media.settings.popupIcons.volume
                                color: media.settings.popupTextColor
                                font.family: media.settings.popupIconFont.family
                                font.weight: media.settings.popupIconFont.weight
                                font.variableAxes: media.settings.popupIconFont.variableAxes
                                font.pixelSize: media.settings.controlIconSize
                                opacity: !media.app ? 0.3 : media.app.muted ? 0.6 : 1
                            }

                            MouseArea {
                                id: volumeArea
                                anchors.fill: parent
                                enabled: media.app !== null
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: audio.setAppMuted(media.app.key, !media.app.muted)
                                onWheel: wheel => {
                                    const delta = wheel.angleDelta.y || wheel.angleDelta.x
                                    if (delta !== 0)
                                        audio.setAppVolume(media.app.key, Math.max(0, Math.min(100, media.app.volume + (delta > 0 ? 5 : -5))))
                                }
                            }
                        }

                        Rectangle {
                            x: (volumeIcon.width - width) / 2
                            y: volumeIcon.height
                            width: 32
                            height: 144
                            radius: 10
                            visible: popup.volumeShown
                            color: media.settings.menuColor
                            border.width: 1
                            border.color: media.settings.menuBorderColor

                            HoverHandler {
                                id: volumeBoxHover
                            }

                            Slider {
                                id: volumeSlider
                                anchors.fill: parent
                                topPadding: 12
                                bottomPadding: 12
                                leftPadding: 8
                                rightPadding: 8
                                orientation: Qt.Vertical
                                from: 0
                                to: 100
                                wheelEnabled: true
                                value: media.app?.volume ?? 0
                                onMoved: audio.setAppVolume(media.app.key, Math.round(value))
                                Accessible.name: `${player.appName} volume`
                                background: Rectangle {
                                    x: volumeSlider.leftPadding + (volumeSlider.availableWidth - width) / 2
                                    y: volumeSlider.topPadding
                                    width: 3
                                    height: volumeSlider.availableHeight
                                    radius: 2
                                    color: Qt.alpha(media.settings.popupTextColor, 0.1)

                                    Rectangle {
                                        anchors.bottom: parent.bottom
                                        width: parent.width
                                        height: volumeSlider.position * parent.height
                                        radius: 2
                                        color: media.settings.popupTextColor
                                    }
                                }
                                handle: Item {}
                            }
                        }

                        Item {
                            anchors.right: parent.right
                            width: 16
                            height: 16
                            ToolTip.visible: sourceArea.containsMouse && player.appName !== ""
                            ToolTip.delay: 500
                            ToolTip.text: player.appName

                            CosmicFeedback {
                                id: sourceFeedback
                                anchors.fill: parent
                                anchors.margins: -2
                                hot: sourceArea.enabled && sourceArea.containsMouse
                                held: sourceArea.pressed
                                tint: media.settings.popupTextColor
                            }
                            Image {
                                scale: sourceFeedback.zoomFor(width)
                                id: appIcon
                                anchors.fill: parent
                                source: media.app?.icon ?? ""
                                sourceSize: Qt.size(32, 32)
                            }

                            Text {
                                anchors.centerIn: parent
                                visible: appIcon.status !== Image.Ready
                                scale: sourceFeedback.zoomFor(contentWidth)
                                text: media.settings.popupIcons.app
                                color: media.settings.popupTextColor
                                font.family: media.settings.popupIconFont.family
                                font.weight: media.settings.popupIconFont.weight
                                font.variableAxes: media.settings.popupIconFont.variableAxes
                                font.pixelSize: media.settings.appIconSize
                                opacity: 0.65
                            }

                            MouseArea {
                                id: sourceArea
                                anchors.fill: parent
                                enabled: player.available
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    player.openApp()
                                    popup.close()
                                }
                            }
                        }
                    }
                    // The header's bottom line
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.topMargin: 10
                        Layout.bottomMargin: 8
                        implicitHeight: 1
                        color: media.settings.popupDividerColor
                    }

                    Item {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.preferredWidth: media.settings.imageSize
                        Layout.preferredHeight: media.settings.imageSize
                        layer.enabled: true
                        layer.effect: MultiEffect {
                            maskEnabled: true
                            maskSource: coverMask
                            maskThresholdMin: 0.5
                            maskSpreadAtMin: 1
                        }

                        Rectangle {
                            anchors.fill: parent
                            visible: art.status !== Image.Ready
                            color: Qt.alpha(media.settings.popupTextColor, 0.06)

                            Text {
                                anchors.centerIn: parent
                                text: media.settings.popupIcons.cover
                                color: media.settings.popupTextColor
                                font.family: media.settings.popupIconFont.family
                                font.weight: media.settings.popupIconFont.weight
                                font.variableAxes: media.settings.popupIconFont.variableAxes
                                font.pixelSize: media.settings.coverIconSize
                                opacity: 0.5
                            }
                        }

                        Image {
                            id: art
                            anchors.fill: parent
                            source: player.thumbnail
                            sourceSize: Qt.size(media.settings.imageSize * 2, media.settings.imageSize * 2)
                            fillMode: Image.PreserveAspectCrop
                        }

                        Rectangle {
                            id: coverMask
                            anchors.fill: parent
                            radius: media.settings.imageRadius
                            visible: false
                            layer.enabled: true
                        }

                        CosmicFeedback {
                            anchors.fill: parent
                            radius: media.settings.imageRadius
                            hot: artHit.enabled && artHit.containsMouse
                            held: artHit.pressed
                            tint: media.settings.popupTextColor
                        }
                        MouseArea {
                            id: artHit
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: player.available
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                player.openApp()
                                popup.close()
                            }
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        Layout.topMargin: 32
                        Layout.leftMargin: 16
                        Layout.rightMargin: 16
                        horizontalAlignment: Text.AlignHCenter
                        text: player.available ? player.title || "Unknown Title" : "Nothing playing"
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: media.settings.popupTextColor
                        font: media.settings.trackTitleFont
                    }

                    Text {
                        Layout.fillWidth: true
                        Layout.topMargin: 4
                        Layout.leftMargin: 16
                        Layout.rightMargin: 16
                        horizontalAlignment: Text.AlignHCenter
                        text: player.available ? player.artist || "Unknown Artist" : ""
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        color: media.settings.popupSecondaryTextColor
                        font: media.settings.artistFont
                    }

                    Slider {
                        id: timeline
                        Layout.fillWidth: true
                        Layout.topMargin: 18
                        Layout.leftMargin: 16
                        Layout.rightMargin: 16
                        implicitHeight: 10
                        padding: 0
                        from: 0
                        to: Math.max(player.duration, 1)
                        enabled: player.canSeek && player.duration > 0
                        onPressedChanged: {
                            if (!pressed)
                                player.seek(value)
                        }
                        Accessible.name: "Position"
                        background: Rectangle {
                            readonly property bool thick: timeline.hovered || timeline.pressed

                            y: (timeline.height - height) / 2
                            width: timeline.width
                            height: thick ? 6 : 2
                            radius: 3
                            color: Qt.alpha(media.settings.popupTextColor, thick ? 0.2 : 0.1)

                            Rectangle {
                                width: timeline.position * parent.width
                                height: parent.height
                                radius: 3
                                color: media.settings.popupTextColor
                            }
                        }
                        handle: Item {}
                    }
                    Binding {
                        target: timeline
                        property: "value"
                        value: player.position
                        when: !timeline.pressed
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: 2
                        Layout.leftMargin: 16
                        Layout.rightMargin: 16

                        Text {
                            text: media.time(player.duration > 0 ? Math.min(timeline.pressed ? timeline.value : player.position, player.duration) : 0)
                            color: media.settings.popupTertiaryTextColor
                            font: media.settings.timeFont
                        }
                        Item {
                            Layout.fillWidth: true
                        }
                        Text {
                            text: media.time(player.duration)
                            color: media.settings.popupTertiaryTextColor
                            font: media.settings.timeFont
                        }
                    }

                    Row {
                        Layout.alignment: Qt.AlignHCenter
                        Layout.topMargin: 4
                        Layout.bottomMargin: 36
                        spacing: 4

                        PlayerButton {
                            glyph: media.settings.popupIcons.shuffle
                            enabled: player.canShuffle
                            active: player.shuffle
                            onClicked: player.toggleShuffle()
                            Accessible.name: player.shuffle ? "Shuffle on" : "Shuffle"
                        }
                        PlayerButton {
                            glyph: media.settings.popupIcons.previous
                            enabled: player.canPrevious
                            onClicked: player.previous()
                            Accessible.name: "Previous"
                        }
                        PlayerButton {
                            primary: true
                            glyph: player.playing ? media.settings.popupIcons.pause : media.settings.popupIcons.play
                            enabled: player.canPlayPause
                            onClicked: player.playPause()
                            Accessible.name: player.playing ? "Pause" : "Play"
                        }
                        PlayerButton {
                            glyph: media.settings.popupIcons.next
                            enabled: player.canNext
                            onClicked: player.next()
                            Accessible.name: "Next"
                        }
                        PlayerButton {
                            glyph: player.repeat === "track" ? media.settings.popupIcons.repeatOne : media.settings.popupIcons.repeat
                            enabled: player.canRepeat
                            active: player.repeat !== "none"
                            onClicked: player.cycleRepeat()
                            Accessible.name: `Repeat: ${player.repeat}`
                        }
                    }
                }
            }
        }
    }
}

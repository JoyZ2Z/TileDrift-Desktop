// Sidebar settings for YASB 3.0.0 Dev (6c57d5f0).
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Yasb
import Yasb.Bar
import Yasb.Themes
import "../../shared"

Item {
    id: taskbar

    component PreviewIcons: QtObject {
        property string close
    }

    component Settings: QtObject {
        required property Theme theme

        // One button per app holding all its windows, or one per window
        property bool grouping: false
        // The number of windows on a grouped button, from two
        property bool showCount: true
        // The running-window indicator along each button's edge
        property bool showIndicator: false
        // Window titles beside the icons: never, focused (the window in front) or always
        property string titles: "never"
        property int titleMaxWidth: 64
        property bool tooltip: true
        // What a middle click on a button does: launch (a new window of the app), close (its window) or none
        property string middleClick: "none"
        property bool animation: false
        property int animationDuration: 300
        // Icon size
        property int iconSize: 16
        // Only windows on the bar's own screen
        property bool onlyThisScreen: true
        // Leaves out cloaked windows, such as those on other virtual desktops
        property bool onlyVisible: true
        // Leaves out windows that cannot be minimized, such as some dialogs
        property bool strictFiltering: true
        // Windows to leave out, by their exact class, process or title, such as ["Notepad.exe"]
        property list<string> ignoreClasses: ["AutoHotkey"]
        property list<string> ignoreProcesses: []
        property list<string> ignoreTitles: []
        // Live previews of a button's windows while the pointer rests on it, after previewDelay milliseconds
        property bool preview: true
        property int previewDelay: 400
        property int previewWidth: 240
        // Fades every other window while the pointer rests on a preview, showing that one on the desktop
        property bool peek: true
        // Hides the widget while there is nothing pinned or open
        property bool hideWhenEmpty: true
        property int spacing: 4
        property int sectionSpacing: 5
        // Space before and after a button's icon and title, or above and below its icon on a vertical bar
        property int buttonPadding: 5
        // Space between a button and the bar's top and bottom edges, or its sides on a vertical bar; the button's
        // height is the bar's less this at both edges
        property int buttonMargin: 2
        property int buttonRadius: 5

        // The look: the theme's, unless set here
        // Titles take the bar's font; parts set in font replace the bar's
        property color textColor: theme.colors.text
        // A button under the pointer, pressed, and of the window in front
        property color hoverColor: theme.colors.hover
        property color pressedColor: theme.colors.pressed
        property color selectedColor: "#45475a"
        property font font
        // The indicator of the window in front, and of a window asking for attention, which also tints its button
        property color indicatorColor: theme.colors.accent
        property color attentionColor: theme.colors.critical
        // The badge with the number of windows on a grouped button
        property color countColor: theme.dark ? "#3A3A3A" : "#E0E0E0"
        property color countTextColor: Qt.alpha(theme.colors.text, 0.85)
        property font countFont
        countFont.pixelSize: 9
        // The right-click menu
        property int menuWidth: 260
        property font menuFont: theme.menu.font
        // Glyphs in the right-click menu take the theme's icon font, each part unless the widget file sets it
        property font menuIconFont
        menuIconFont.family: theme.bar.iconFont.family
        menuIconFont.weight: theme.bar.iconFont.weight
        menuIconFont.variableAxes: theme.bar.iconFont.variableAxes
        // Emoji shown in place of a menu entry's glyph
        property font emojiFont
        emojiFont.family: "Segoe UI Emoji"
        property color menuColor: theme.menu.background
        property color menuBorderColor: theme.menu.border
        property color menuTextColor: theme.colors.text
        property real menuRadius: theme.menu.radius
        // Milliseconds the right-click menu takes to fade in
        property int menuOpenDuration: theme.menu.openDuration
        // The window previews; previewIconFont draws a preview's close glyph, which turns previewCloseTextColor on
        // previewCloseColor while pointed at
        property color previewColor: theme.bar.background
        property color previewTextColor: theme.colors.text
        property color previewSecondaryTextColor: theme.colors.textSecondary
        property color previewHoverColor: theme.colors.hover
        property color previewPressedColor: theme.colors.pressed
        property real previewRadius: theme.popup.radius
        property font previewFont
        previewFont.family: theme.bar.font.family
        previewFont.pixelSize: 12
        readonly property PreviewIcons previewIcons: PreviewIcons {
            close: "\ue8bb"
        }
        property font previewIconFont
        previewIconFont.family: theme.popup.iconFont.family
        previewIconFont.weight: theme.popup.iconFont.weight
        previewIconFont.variableAxes: theme.popup.iconFont.variableAxes
        previewIconFont.pixelSize: 10
        property color previewCloseColor: "#C42B1C"
        property color previewCloseTextColor: "#ffffff"
        property int previewOpenDuration: theme.popup.openDuration
        property int previewCloseDuration: theme.popup.closeDuration
    }

    required property BarBase bar
    readonly property Theme theme: bar.theme
    readonly property Settings settings: Settings {
        theme: taskbar.theme
    }

    readonly property bool dark: theme.dark
    readonly property string edge: bar.edge
    readonly property bool vertical: bar.vertical

    readonly property var activeWorkspace: workspaceModel.workspaces.find(workspace => workspace.active)
    readonly property bool scrolling: workspaceModel.connected && !workspaceModel.paused
        && activeWorkspace?.tile === true && activeWorkspace.layout === "Scrolling"
        && !activeWorkspace.monocle && !activeWorkspace.maximized
    readonly property var activeWorkspaceWindows: activeWorkspace?.icons.map(icon => icon.hwnd) ?? []
    readonly property var inactiveWorkspaceWindows: {
        if (!workspaceModel.connected || workspaceModel.paused)
            return new Set()
        const hwnds = new Set()
        for (const workspace of workspaceModel.workspaces) {
            if (!workspace.active) {
                for (const icon of workspace.icons)
                    hwnds.add(icon.hwnd)
            }
        }
        return hwnds
    }
    // One feed revision owns order AND layer, including on inactive workspaces.
    function splitLayers(icons) {
        const tiles = [], floats = []
        for (const icon of icons) {
            if (icon.floating === true) floats.push(icon)
            else if (icon.floating === false) tiles.push(icon)
        }
        return { tiles, floats }
    }
    // Merge only for presentation. Minimized windows are not live viewport
    // targets and must never block the early workspace readiness check.
    function withMinimizedTiles(live, slots, lookup) {
        if (!slots?.length) return live
        const result = live.slice()
        for (const [hwnd, index] of slots) {
            const value = lookup(hwnd)
            if (value !== undefined) result.splice(Math.min(index, result.length), 0, value)
        }
        return result
    }
    readonly property var layers: splitLayers(activeWorkspace?.icons ?? [])
    readonly property var tiledWorkspaceWindows: layers.tiles.map(icon => icon.hwnd)
    readonly property var floatingWorkspaceWindows: new Set(layers.floats.map(icon => icon.hwnd))
    property var presentedFloats: new Set()
    readonly property var padIcons: workspaceModel.paused ? [] : (activeWorkspace?.scratchpad ?? [])
    readonly property var padByHwnd: new Map(padIcons.map(icon => [icon.hwnd, icon]))
    // Native task rows can change before or after the WM detaches a window.
    // Both the gesture preview and the live strip use this same owner snapshot.
    readonly property var windowOwners: new Map(workspaceModel.connected && !workspaceModel.paused
        ? activeWorkspace?.windowOwners ?? [] : [])
    function onDesk(hwnd, index) {
        const home = windowOwners.get(hwnd)
        return home === undefined || home === index || padByHwnd.has(hwnd)
    }
    readonly property color padColor: "#89DCEB"
    property var padKeys: []
    // Visibility belongs to Komorebi. Only the current foreground HWND owns focus.
    function padHighlight(hwnd, parked, activeHwnd) {
        return !parked && hwnd && hwnd === activeHwnd ? 1 : 0
    }
    readonly property var focusedHwnd: foreground.window?.hwnd ?? 0
    component PadFrame: Rectangle {
        required property real leftEdge
        required property real rightEdge
        // Keep two pixels of black between the cyan stroke and the shell.
        x: leftEdge + 2
        width: Math.max(0, Math.min(rightEdge, parent.width) - x - 2)
        height: Math.max(0, Math.min(parent.height - 10, taskbar.settings.iconSize + 6))
        anchors.verticalCenter: parent.verticalCenter
        radius: taskbar.settings.buttonRadius
        color: "transparent"
        border.color: Qt.alpha(taskbar.padColor, 0.40)
    }
    Process { id: padAction; timeout: 1500 }
    function summon(hwnd) {
        if (!padAction.running) {
            padAction.command = ["@@RUNTIME@@/bin/komorebi-window-action.exe", "scratchpad", String(hwnd)]
            padAction.run()
        }
    }
    readonly property var tileOrder: workspaceModel.connected && !workspaceModel.paused
        && activeWorkspace?.tile === true
        ? withMinimizedTiles(tiledWorkspaceWindows, activeWorkspace.minimizedTiles, h => h) : []
    readonly property var viewportHwnds: new Set(workspaceModel.viewportHwnds)

    // The transfer panel advertises its own taskbar button even when the WM
    // ignores it. Apply the same narrow match to both native window feeds.
    function transferPanel(window) {
        return window.title === "Taskmaster"
            && window.process?.toLowerCase() === "onecommander.exe"
            && window.className?.startsWith("HwndWrapper[OneCommander;;")
    }

    // Native window data can change several times while Komorebi switches workspaces.
    readonly property var availableButtons: {
        const pinned = []
        const others = []
        const foregroundHwnd = foreground.window.hwnd ?? 0
        const retained = new Set(workspaceModel.paused ? [] : activeWorkspaceWindows)
        for (const icon of padIcons)
            retained.add(icon.hwnd)
        const included = new Set()
        if (foregroundHwnd && !inactiveWorkspaceWindows.has(foregroundHwnd))
            retained.add(foregroundHwnd)
        // QVariantList entries can rebind by row when a monitor filter
        // changes. Own the scalar fields for the lifetime of this snapshot.
        const snapshot = window => Object.assign({}, window)
        const visibleApps = Array.from(apps.apps, app => ({
            id: app.id,
            name: app.name,
            icon: app.icon,
            pinned: app.pinned,
            windows: app.windows.filter(window => !transferPanel(window) && onDesk(window.hwnd, activeWorkspace?.index)
                && (window.minimized || !inactiveWorkspaceWindows.has(window.hwnd))).map(snapshot)
        })).filter(app => app.pinned || app.windows.length > 0)
        for (const app of visibleApps) {
            for (const window of app.windows)
                included.add(window.hwnd)
        }

        // The screen-filtered model can lose a minimized window whose last
        // monitor is unknown. Include minimized windows and active-workspace
        // members from the unfiltered model, once per HWND.
        for (const app of allScreens.apps) {
            const additions = []
            for (const window of app.windows) {
                if (!included.has(window.hwnd) && !transferPanel(window) && onDesk(window.hwnd, activeWorkspace?.index)
                    && (window.minimized || retained.has(window.hwnd))) {
                    included.add(window.hwnd)
                    additions.push(snapshot(window))
                }
            }
            if (!additions.length)
                continue
            const index = visibleApps.findIndex(existing => existing.id === app.id)
            if (index >= 0)
                visibleApps[index].windows = Array.from(visibleApps[index].windows).concat(additions)
            else
                visibleApps.push({ id: app.id, name: app.name, icon: app.icon, pinned: app.pinned, windows: additions })
        }
        // Cloaking can remove the row from both Windows models. Keep an
        // actionable icon directly from the WM until the HWND is retired.
        for (const icon of padIcons) {
            if (!included.has(icon.hwnd)) {
                const win = { hwnd: icon.hwnd, title: "Scratchpad", icon: icon.source,
                    active: false, minimized: false, flashing: false, synthetic: true }
                visibleApps.push({ id: "pad:" + icon.hwnd, name: "Scratchpad", icon: icon.source,
                    pinned: false, windows: [win] })
            }
        }
        for (const app of visibleApps) {
            const into = app.pinned ? pinned : others
            if (settings.grouping || app.windows.length === 0)
                into.push({ key: app.id, app: app, windows: app.windows })
            else
                for (const window of app.windows)
                    into.push({ key: `window:${window.hwnd}`, app: app, windows: [window] })
        }
        const rank = button => {
            const index = order.indexOf(button.key)
            return index === -1 ? order.length + others.indexOf(button) : index
        }
        return pinned.concat(others.slice().sort((a, b) => rank(a) - rank(b)))
    }

    // The live task list exposes minimize/restore before the debounced layout.
    // Read only the state here; do not move or recreate the button.
    readonly property var minimizedByKey: {
        const states = new Map()
        for (const entry of availableButtons)
            if (entry.windows.length)
                states.set(entry.key, entry.windows.every(w => w.minimized))
        return states
    }

    readonly property string workspaceKey: {
        return activeWorkspace && workspaceModel.monitorIndex >= 0
            ? workspaceModel.monitorIndex + ":" + activeWorkspace.index : ""
    }
    property string presentedWorkspace: ""
    property var presentedViewportHwnds: new Set()
    property string renderedWorkspace: ""
    property var buttons: []
    property var middleKeys: []
    property var tileSlots: []
    function groupScratchpad(entries, icons) {
        const ranks = new Map(icons.map((icon, i) => [icon.hwnd, i]))
        const pad = []
        const regular = []
        for (const entry of entries) {
            if (ranks.has(entry.windows[0]?.hwnd))
                pad.push(entry)
            else
                regular.push(entry)
        }
        pad.sort((a, b) => ranks.get(a.windows[0].hwnd) - ranks.get(b.windows[0].hwnd))
        return { regular, pad }
    }

    // The right-hand pad is grouped separately, even when Windows drops
    // its native task row. Minimized tiles stay in their home strip.
    function workspaceSections(entries, prior, priorMiddle, tiled, floating, fresh, managed = true) {
        const tiles = [], middle = [], minimized = [], unused = []
        const incoming = new Map(entries.map(entry => [entry.key, entry]))
        function place(entry, existing) {
            const windows = entry.windows
            const live = windows.some(w => !w.minimized)
            const isTile = windows.some(w => tiled.has(w.hwnd))
            const isFloat = windows.some(w => !w.minimized && floating.has(w.hwnd))
            if (!windows.length) {
                unused.push(entry)
            } else if (isFloat || (!isTile && existing && priorMiddle.has(entry.key))) {
                middle.push(entry)
            } else if (!live && !existing && !isTile) {
                minimized.push(entry)
            } else if (managed && live && !isTile) {
                // An unclassified native row cannot claim a tile. A minimized
                // tile already on this desk still keeps its reserved slot.
                if (existing && !priorMiddle.has(entry.key)) tiles.push(entry)
                else middle.push(entry)
            } else if (!fresh && !existing) {
                tiles.unshift(entry)
            } else {
                tiles.push(entry)
            }
        }
        if (!fresh) {
            for (const old of prior) {
                const entry = incoming.get(old.key)
                if (entry) {
                    place(entry, true)
                    incoming.delete(old.key)
                }
            }
        }
        for (const entry of incoming.values()) place(entry, false)
        if (fresh && managed) {
            // Match the passive destination strip, independent of Explorer's
            // activation order. After landing, keep the established slots.
            const ranks = new Map(Array.from(floating, (hwnd, i) => [hwnd, i]))
            const previous = new Map(prior.map((entry, i) => [entry.key, i]))
            const rank = entry => ranks.get(entry.windows[0]?.hwnd) ?? ranks.size
            middle.sort((a, b) => rank(a) - rank(b))
            minimized.sort((a, b) => (previous.get(a.key) ?? prior.length) - (previous.get(b.key) ?? prior.length))
        }
        return { tiles, middle: middle.concat(minimized, unused) }
    }

    function orderTiledButtons(opened, freshWorkspace) {
        if (!tileOrder.length) {
            tileSlots = []
            return opened
        }
        const ranks = new Map(tileOrder.map((hwnd, index) => [hwnd, index]))
        const rank = button => button.windows.reduce((best, window) =>
            Math.min(best, ranks.get(window.hwnd) ?? tileOrder.length),
            tileOrder.length)
        const nativeKeys = opened.filter(button => rank(button) < tileOrder.length)
            .sort((a, b) => rank(a) - rank(b)).map(button => button.key)
        const present = new Set(opened.map(button => button.key))
        let slots = freshWorkspace ? [] : tileSlots.filter(key => present.has(key))
        const nativeSet = new Set(nativeKeys)
        const slotKeys = new Set(slots)
        // Keep the slots of minimized tiles. Fill the active slots in the
        // order reported by Komorebi, including after a window is restored.
        const existing = nativeKeys.filter(key => slotKeys.has(key))
        let next = 0
        slots = slots.map(key => nativeSet.has(key) ? existing[next++] : key)
        for (let index = 0; index < nativeKeys.length; ++index) {
            const key = nativeKeys[index]
            if (slots.includes(key))
                continue
            const before = nativeKeys.slice(index + 1).find(candidate => slots.includes(candidate))
            slots.splice(before === undefined ? slots.length : slots.indexOf(before), 0, key)
        }
        tileSlots = slots
        const positions = new Map(slots.map((key, index) => [key, index]))
        return opened.slice().sort((a, b) => (positions.get(a.key) ?? slots.length)
            - (positions.get(b.key) ?? slots.length))
    }

    function presentButtons() {
        const managed = workspaceModel.connected && !workspaceModel.paused && workspaceModel.monitorIndex >= 0
        if (managed && !workspaceKey) return
        if (draggedKey !== "")
            return

        const changedWorkspace = workspaceKey !== "" && presentedWorkspace !== workspaceKey
        const freshWorkspace = !ready || changedWorkspace
        const { regular, pad } = groupScratchpad(availableButtons, padIcons)
        const { tiles, middle } = workspaceSections(regular, buttons, new Set(middleKeys),
            new Set(tileOrder), floatingWorkspaceWindows, freshWorkspace, managed)
        // Freeze the outgoing shell before changing group membership. Measuring
        // old keys against new group IDs can drop a divider for one transition.
        if (changedWorkspace) aperture.originWidth = aperture.width
        presentedWorkspace = workspaceKey
        presentedFloats = floatingWorkspaceWindows
        middleKeys = middle.map(button => button.key)
        padKeys = pad.map(button => button.key)
        buttons = orderTiledButtons(tiles, freshWorkspace).concat(middle, pad)
        refreshPresentedViewport()
    }

    function refreshPresentedViewport() {
        if (workspaceKey !== presentedWorkspace)
            return
        presentedViewportHwnds = scrolling ? viewportHwnds : new Set()
    }

    function presentWorkspaceIfReady() {
        if (!ready || draggedKey !== "" || workspaceKey === "" || workspaceKey === presentedWorkspace
            || !workspaceModel.connected || workspaceModel.paused)
            return

        const pending = new Set(activeWorkspaceWindows.filter(hwnd => !padByHwnd.has(hwnd)))
        let focused = pending.size === 0
        for (const button of availableButtons) {
            for (const window of button.windows) {
                if (window.minimized || padByHwnd.has(window.hwnd)) continue
                // Let the normal coalescer handle unmanaged rows. Never publish
                // an early partial snapshot while native windows are arriving.
                if (!pending.delete(window.hwnd)) return
                focused = focused || window.active
            }
        }
        if (pending.size > 0 || !focused)
            return

        windowUpdate.stop()
        presentButtons()
    }

    readonly property var buttonsByKey: {
        const byKey = {}
        for (const button of buttons)
            byKey[button.key] = button
        return byKey
    }
    // The buttons of apps that are not pinned, by key, in the order they were dragged to on this taskbar
    property var order: []
    // Animations wait for the first buttons, so the bar does not animate every window at start
    property bool ready: false
    // Cosmetic motion is separate from native size/leave animations. Never keep
    // closed HWNDs around or delay a workspace snapshot for an animation.
    readonly property bool motion: !vertical && !settings.animation
        && Qt.styleHints.accessibility.motionPreference !== Qt.ReducedMotion
    readonly property string mimeType: "application/x-yasb-taskbar-button"
    // The button being dragged to a new place, by key; the buttons follow the pointer until it is dropped
    property string draggedKey: ""

    // The buttons' keys in their place on the bar, and each button's length along it once its own animations end.
    // Every button is placed from these rather than from the others' current sizes, so a button that grows or
    // shrinks while others move can never leave them overlapping
    property var placement: ({ keys: [], pad: new Set(), middle: new Set() })
    readonly property var placed: placement.keys
    property var lengths: ({})
    // Where each button starts along the bar, by key, and the length of them all
    readonly property int cellSize: settings.iconSize + 2 * settings.buttonPadding
    readonly property bool fixedCells: settings.titles === "never" && !settings.animation
    function sectionLayout(keys, sizes, scratch, middle, spacing, gap, cell = 0) {
        const at = {}
        let offset = 0, last = -1, start = -1, end = -1
        const rules = [-1, -1]
        const left = [0, -1, -1], right = [0, 0, 0]
        for (const key of keys) {
            const length = cell || (sizes[key] ?? 0)
            const group = scratch.has(key) ? 2 : middle.has(key) ? 1 : 0
            if (length > 0 && last !== -1 && group !== last) {
                rules[group - 1] = offset + (gap - spacing) / 2
                offset += gap
            }
            at[key] = offset
            if (length <= 0) continue
            if (left[group] < 0) left[group] = offset
            right[group] = offset + length
            if (group === 2) {
                if (start < 0) start = offset
                end = offset + length
            }
            last = group
            offset += length + spacing
        }
        // An absent section collapses to its preceding edge. Its icons and
        // divider can then enter together, even when the opposite row is empty.
        for (let i = 1; i < 3; ++i)
            if (left[i] < 0) left[i] = right[i] = right[i - 1]
        return { offsets: at, extent: Math.max(0, offset - spacing),
            rules, start, end, left, right }
    }
    readonly property var layout: sectionLayout(placement.keys, lengths, placement.pad,
        placement.middle, settings.spacing, settings.sectionSpacing, fixedCells ? cellSize : 0)
    // Use the same three moving intervals for both rows. Independently
    // centering two strips lets a float appear among the outgoing tiles.
    function blendSections(a, b, t) {
        if (t <= 0) return a
        if (t >= 1) return b
        const lerp = (x, y) => x + (y - x) * t
        const left = a.left.map((x,i) => lerp(x, b.left[i]))
        const right = a.right.map((x,i) => lerp(x, b.right[i]))
        const rules = a.rules.map((x,i) => lerp(x < 0 ? a.left[i+1] : x,
            b.rules[i] < 0 ? b.left[i+1] : b.rules[i]))
        return {left, right, rules}
    }
    readonly property var paintedSections: landing.mix === 0
        ? layout : blendSections(layout, landing.layout, landing.mix)
    function sectionOpacity(group, along, length) {
        if (landing.mix === 0 || landing.mix === 1 || vertical) return 1
        // Fade the last partial slot at its own edge instead of letting
        // it overlap the following group. No delegate is moved or removed.
        const spare = paintedSections.right[group] - along - length
        return Math.max(0, Math.min(1, 1 + spare / Math.max(1, settings.buttonPadding)))
    }
    readonly property var offsets: layout.offsets
    readonly property real extent: layout.extent
    // The widget's own length on the bar follows its buttons as they animate, so the bar moves what is beside it, or
    // centres it, smoothly rather than at once
    property real shownExtent: extent
    Behavior on shownExtent {
        enabled: taskbar.settings.animation && taskbar.ready
        NumberAnimation { duration: taskbar.settings.animationDuration; easing.type: Easing.OutCubic }
    }
    // The buttons of closed apps, by key, kept while they shrink and fade away, until when in milliseconds
    property var leaving: ({})

    function setLength(key: string, length: real) {
        if (fixedCells || lengths[key] === length)
            return
        const changed = Object.assign({}, lengths)
        changed[key] = length
        lengths = changed
    }

    // Keeps a list model's entries, each {key}, in step with these keys, moving and inserting rather than resetting,
    // so what shows each entry stays
    function syncModel(model: ListModel, keys: var) {
        const wanted = new Set(keys)
        for (let i = model.count - 1; i >= 0; i--) {
            if (!wanted.has(model.get(i).key))
                model.remove(i)
        }
        for (let i = 0; i < keys.length; i++) {
            const found = modelIndex(model, keys[i], i)
            if (found === -1)
                model.insert(i, { key: keys[i] })
            else if (found !== i)
                model.move(found, i, 1)
        }
    }

    function modelIndex(model: ListModel, key: string, from: int): int {
        for (let i = from; i < model.count; i++) {
            if (model.get(i).key === key)
                return i
        }
        return -1
    }

    function modelKeys(model: ListModel): var {
        const keys = []
        for (let i = 0; i < model.count; i++)
            keys.push(model.get(i).key)
        return keys
    }

    // Capture the visible origins only for a permutation of the same slots.
    // A new drag target can arrive before the last move has finished.
    function placeKeys(keys, reset) {
        const middle = new Set(middleKeys), pad = new Set(padKeys)
        const same = !reset && keys.length === placed.length
            && keys.every(key => placement.pad.has(key) === pad.has(key)
                && placement.middle.has(key) === middle.has(key))
        if (same && keys.every((key, i) => placed[i] === key))
            return
        const previous = offsets
        const slide = motion && same && keys.every(key => key in previous)
        // Publish keys and both boundaries together. A layer change is not a
        // permutation and must never animate through a different section.
        placement = { keys, pad, middle }
        for (let i = 0; i < delegates.count; ++i) {
            const item = delegates.itemAt(i)
            if (item)
                item.relocate(slide ? previous[item.key] - offsets[item.key] : 0, !slide)
        }
    }

    function sync() {
        if (draggedKey !== "")
            return
        // From the buttons themselves: buttonsByKey can still hold the old ones when this runs
        const live = buttons.map(button => button.key)
        const liveSet = new Set(live)
        const now = Date.now()
        const switchedWorkspace = presentedWorkspace !== renderedWorkspace
        const known = ready && renderedWorkspace !== "" && presentedWorkspace !== ""
        renderedWorkspace = presentedWorkspace
        const stillLeaving = {}
        for (const key of Object.keys(leaving)) {
            if (!switchedWorkspace && !liveSet.has(key) && leaving[key] > now)
                stillLeaving[key] = leaving[key]
        }
        // A closed app's button stays in its place, after the button before it, while it shrinks away
        const current = modelKeys(buttonModel)
        const after = {}
        current.forEach((key, i) => {
            if (liveSet.has(key))
                return
            if (switchedWorkspace)
                return
            if (!(key in stillLeaving)) {
                if (!(key in leaving) && settings.animation && ready)
                    stillLeaving[key] = now + settings.animationDuration
                else
                    return
            }
            let before = ""
            for (let j = i - 1; j >= 0; j--) {
                if (liveSet.has(current[j])) {
                    before = current[j]
                    break
                }
            }
            after[key] = before
        })
        leaving = stillLeaving
        const keys = []
        const placeLeaving = before => {
            for (const key of Object.keys(after)) {
                if (after[key] === before)
                    keys.push(key)
            }
        }
        placeLeaving("")
        for (const key of live) {
            keys.push(key)
            placeLeaving(key)
        }
        syncModel(buttonModel, keys)
        placeKeys(keys, switchedWorkspace)
        if (switchedWorkspace) {
            // Present just the new snapshot. Never cross-fade a stale workspace.
            arrive.stop()
            previewGuard.stop()
            // The gesture has already landed. Only discrete switches animate here.
            const fromPan = aperture.panning
            landing.reset(fromPan)
            aperture.panning = false
            aperture.progress = 1
            if (known && motion && keys.length && !fromPan)
                arrive.start()
        } else if (known && motion && !arrive.running && live.length === current.length + 1) {
            const old = new Set(current)
            for (let i = 0; i < delegates.count; ++i) {
                const item = delegates.itemAt(i)
                if (item && !old.has(item.key) && buttons[i]?.key === item.key && buttons[i].windows.some(w => !w.minimized))
                    item.launch()
            }
        }
        const soonest = Math.min(...Object.values(stillLeaving))
        if (Number.isFinite(soonest)) {
            leaveTimer.interval = Math.max(1, soonest - now)
            leaveTimer.restart()
        }
        if (fixedCells) return
        const kept = {}
        for (const key of keys) {
            if (key in lengths)
                kept[key] = lengths[key]
        }
        lengths = kept
    }

    // The button at a point along the bar, by key; a button shrinking away is never one
    function keyAt(x: real, y: real): string {
        const along = vertical ? y : x
        for (const key of placed) {
            const start = offsets[key]
            const length = fixedCells ? cellSize : (lengths[key] ?? 0)
            if (length > 0 && along >= start && along < start + length + settings.spacing)
                return key
        }
        return ""
    }

    // Moves the dragged button to the place of the one under the pointer
    function dragTo(x: real, y: real) {
        const over = keyAt(x, y)
        if (padKeys.includes(over) !== padKeys.includes(draggedKey)
            || middleKeys.includes(over) !== middleKeys.includes(draggedKey))
            return
        const from = modelIndex(buttonModel, draggedKey, 0)
        const to = modelIndex(buttonModel, over, 0)
        if (over !== "" && from !== -1 && to !== -1 && to !== from) {
            buttonModel.move(from, to, 1)
            placeKeys(modelKeys(buttonModel), false)
        }
    }

    // Keeps the place the dragged button was dropped at: a pinned app moves among the pinned ones, another app dropped
    // before the last pinned one is pinned there, and one dropped after them keeps its place on this taskbar
    function drop() {
        const entry = buttonsByKey[draggedKey]
        if (!entry)
            return
        const keys = modelKeys(buttonModel)
        const index = keys.indexOf(draggedKey)
        let lastPinned = -1
        const pinnedBefore = new Set()
        keys.forEach((key, i) => {
            const other = buttonsByKey[key]
            if (key === draggedKey || !other?.app.pinned || other.app.id === entry.app.id)
                return
            lastPinned = i
            if (i < index)
                pinnedBefore.add(other.app.id)
        })
        if (entry.app.pinned)
            apps.move(entry.app.id, pinnedBefore.size)
        else if (index < lastPinned)
            apps.pin(entry.app.id, pinnedBefore.size)
        else
            order = keys.filter(key => !(buttonsByKey[key]?.app.pinned ?? true))
        const displayed = buttonsByKey
        buttons = keys.map(key => displayed[key]).filter(button => button !== undefined)
    }

    function endDrag() {
        draggedKey = ""
        presentButtons()
    }

    onAvailableButtonsChanged: {
        if (!ready)
            return
        if (!windowUpdate.running)
            windowUpdate.start()
        Qt.callLater(taskbar.presentWorkspaceIfReady)
    }
    onFloatingWorkspaceWindowsChanged: {
        if (ready && !windowUpdate.running) windowUpdate.start()
    }
    onTileOrderChanged: {
        if (ready && !windowUpdate.running) windowUpdate.start()
        if (ready && tileOrder.length) Qt.callLater(taskbar.reorderExistingTiles)
    }
    // Pure permutations need no delayed native taskbar metadata.
    function reorderExistingTiles() {
        if (workspaceKey !== presentedWorkspace || draggedKey !== "" || !tileOrder.length
            || aperture.panning || settings.grouping) return
        const start = buttons.length - middleKeys.length - padKeys.length
        const current = buttons.slice(0, start)
        const live = current.filter(b => !b.windows[0]?.minimized)
        const handles = new Set(live.map(b => b.windows[0]?.hwnd))
        if (live.length !== tiledWorkspaceWindows.length || !tiledWorkspaceWindows.every(hwnd => handles.has(hwnd))) return
        const sorted = orderTiledButtons(current, false)
        if (sorted.some((b, i) => b.key !== current[i].key))
            buttons = sorted.concat(buttons.slice(start))
    }
    onWorkspaceKeyChanged: {
        if (ready && workspaceKey !== "") {
            windowUpdate.restart()
            Qt.callLater(taskbar.presentWorkspaceIfReady)
        }
    }
    onViewportHwndsChanged: Qt.callLater(taskbar.refreshPresentedViewport)
    onButtonsChanged: sync()
    Component.onCompleted: {
        presentButtons()
        ready = true
    }
    Component.onDestruction: previewPopup.dismiss()

    // A hidden widget takes no room on the bar, as its slot keeps the size it asks for
    readonly property bool shown: !settings.hideWhenEmpty || (landing.mix > 0 ? paintWidth > 0 : buttons.length > 0)
    readonly property real paintWidth: shownExtent + (landing.width - shownExtent) * landing.mix
    clip: landing.mix > 0 && landing.mix < 1

    Rectangle {
        anchors.top: aperture.top
        anchors.bottom: aperture.bottom
        x: landing.mix > 0 ? 0 : aperture.x
        width: landing.mix > 0 ? taskbar.paintWidth : aperture.width
        anchors.topMargin: 3
        anchors.bottomMargin: 3
        radius: 9
        color: "#111213"
        border.color: taskbar.theme.colors.border
        border.width: 1
        z: -1
    }

    implicitWidth: !shown ? 0 : vertical ? bar.width : paintWidth
    implicitHeight: !shown ? 0 : vertical ? shownExtent : settings.iconSize + 12

    KomorebiWorkspacesModel {
        id: workspaceModel
        screenName: taskbar.bar.screenName
        appIcons: ({ enabledActive: true, enabledPopulated: true, hideDuplicates: false, scratchpad: true, windowOwners: true })
        trackViewport: true
    }

    // Fallback for workspace transitions without complete native window metadata; otherwise publish as soon as ready.
    Timer {
        id: windowUpdate
        interval: 180
        onTriggered: taskbar.presentButtons()
    }

    // Takes away the buttons of closed apps once they have shrunk
    Timer {
        id: leaveTimer

        onTriggered: taskbar.sync()
    }
    visible: shown

    ActiveWindowTracker {
        id: foreground
        screenName: taskbar.bar.screenName
        monitorExclusive: taskbar.settings.onlyThisScreen
    }

    TaskbarApps {
        id: apps

        screenName: taskbar.settings.onlyThisScreen ? taskbar.bar.screenName : ""
        onlyVisible: taskbar.settings.onlyVisible
        strictFiltering: taskbar.settings.strictFiltering
        ignoreClasses: taskbar.settings.ignoreClasses
        ignoreProcesses: taskbar.settings.ignoreProcesses
        ignoreTitles: taskbar.settings.ignoreTitles
    }

    TaskbarApps {
        id: allScreens

        onlyVisible: false
        strictFiltering: taskbar.settings.strictFiltering
        ignoreClasses: taskbar.settings.ignoreClasses
        ignoreProcesses: taskbar.settings.ignoreProcesses
        ignoreTitles: taskbar.settings.ignoreTitles
    }

    ListModel {
        id: buttonModel
    }

    // The right-click menu: what the app offers, then the app itself, pinning and closing; each entry {type, text,
    // icon, iconText, glyph, iconSize, action, target, arguments}, type item, label (shown, not chosen) or separator
    function menuEntries(button: Item): var {
        const app = button.app
        const offered = apps.jumpList(app.id)
        const entries = []
        const glyphs = {
            window: "\ue78b", private: "\ue727", profile: "\ue756", folder: "\ue8b7", explorer: "\ue8b7"
        }
        const bin = offered.items.find(item => item.kind === "recycleBin")
        if (bin) {
            if (bin.items > 0) {
                entries.push({ type: "label", text: qsTr("%n item(s), %1", "", bin.items)
                    .arg(Qt.locale().formattedDataSize(bin.bytes)) })
                entries.push({ type: "item", glyph: "\ue74d", text: qsTr("Empty Recycle Bin"), action: "emptyBin" })
            }
        } else {
            const folders = offered.items.filter(item => item.kind === "folder")
            if (folders.length > 0)
                entries.push({ type: "label", text: qsTr("Pinned") })
            for (const item of folders.concat(offered.items.filter(item => item.kind !== "folder")))
                entries.push({ type: "item", text: item.text, action: "launch", target: item.target,
                    arguments: item.arguments, glyph: glyphs[item.kind], icon: item.icon, iconText: item.iconText })
        }
        if (entries.length > 0)
            entries.push({ type: "separator" })
        // Apps found only by their window cannot be started again or pinned
        const known = !app.id.startsWith("window:")
        if (known)
            entries.push({ type: "item", icon: button.icon, text: offered.name || button.window?.title || app.name,
                action: "launch", target: app.id, arguments: "" })
        if (app.pinned)
            entries.push({ type: "item", glyph: "\ue77a", text: qsTr("Unpin from taskbar"), action: "unpin" })
        else if (known)
            entries.push({ type: "item", glyph: "\ue718", text: qsTr("Pin to taskbar"), action: "pin" })
        if (button.running) {
            entries.push({ type: "separator" })
            entries.push({ type: "item", glyph: "\ue8bb", iconSize: 11, action: "close",
                text: button.windows.length > 1 ? qsTr("Close all %1 windows").arg(button.windows.length)
                    : qsTr("Close window") })
        }
        return entries
    }

    function runEntry(entry: var, button: var) {
        switch (entry.action) {
        case "launch":
            apps.launch(entry.target, entry.arguments)
            break
        case "emptyBin":
            apps.emptyRecycleBin()
            break
        case "pin":
            apps.pin(button.app.id)
            break
        case "unpin":
            apps.unpin(button.app.id)
            break
        case "close":
            for (const window of button.windows)
                apps.close(window.hwnd)
            break
        }
    }

    function openMenu(button: Item) {
        menu?.close()
        const start = button.mapToGlobal(0, 0)
        const screen = taskbar.Screen
        menu = menuComponent.createObject(null, {
            entries: menuEntries(button),
            button: { app: button.app, windows: button.windows },
            anchor: Qt.rect(start.x, start.y, button.width, button.height),
            // This screen; desktopAvailableHeight would be the height of all screens together
            area: Qt.rect(screen.virtualX, screen.virtualY, screen.width, screen.height)
        })
    }

    // The menu that is open, if one is
    property Window menu: null

    Component {
        id: menuComponent

        // The menu sits in a window of its own, as the bar's other menus do: Qt keeps popup windows inside the work
        // area and under the bar's always-on-top window
        Window {
            id: menuHost

            required property var entries
            // The app and windows the menu is about, kept as they were when it opened
            required property var button
            required property rect anchor
            required property rect area
            readonly property int gap: 6
            readonly property int iconSize: 16

            flags: Qt.Tool | Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.NoDropShadowWindowHint
            color: "transparent"
            width: menu.width
            height: menu.implicitHeight
            // Beside the button, away from the bar's edge, and inside the screen
            x: {
                const wanted = taskbar.edge === "left" ? anchor.x + anchor.width + gap
                    : taskbar.edge === "right" ? anchor.x - width - gap : anchor.x + (anchor.width - width) / 2
                return Math.round(Math.max(area.x, Math.min(wanted, area.x + area.width - width)))
            }
            y: {
                const wanted = taskbar.edge === "bottom" ? anchor.y - height - gap
                    : taskbar.edge === "top" ? anchor.y + anchor.height + gap : anchor.y
                return Math.round(Math.max(area.y, Math.min(wanted, area.y + area.height - height)))
            }

            Component.onCompleted: {
                for (const entry of entries) {
                    // Made with the menu as their parent: without one, JavaScript's garbage collector can delete
                    // them while the menu is open, leaving an empty menu a pixel or two tall
                    const item = entry.type === "separator" ? separatorComponent.createObject(menu.contentItem)
                        : itemComponent.createObject(menu.contentItem, { entry: entry })
                    menu.addItem(item)
                }
                // Measured before the window shows, so it doesn't open at the old size and then shrink
                menu.contentItem.forceLayout?.()
                show()
                requestActivate()
                menu.open()
            }
            onActiveChanged: {
                if (!active)
                    close()
            }
            onVisibleChanged: {
                if (!visible) {
                    if (taskbar.menu === menuHost)
                        taskbar.menu = null
                    destroy()
                }
            }

            Component {
                id: itemComponent

                MenuItem {
                    id: menuItem

                    required property var entry
                    readonly property int iconSize: entry.iconSize ?? menuHost.iconSize

                    text: entry.text
                    enabled: entry.type === "item"

                    contentItem: RowLayout {
                        spacing: 8
                        layoutDirection: menuItem.mirrored ? Qt.RightToLeft : Qt.LeftToRight

                        Item {
                            visible: menuItem.enabled
                            Layout.preferredWidth: menuHost.iconSize
                            Layout.preferredHeight: menuHost.iconSize

                            Image {
                                id: image

                                anchors.centerIn: parent
                                width: menuItem.iconSize
                                height: menuItem.iconSize
                                // An icon from the icon service asks again with the latest revision, so one still
                                // loading when the menu opened shows as soon as it is ready
                                source: (menuItem.entry.icon ?? "").startsWith("image://icon/")
                                    ? menuItem.entry.icon.replace(/\/\d+$/, "/" + apps.iconRevision)
                                    : (menuItem.entry.icon ?? "")
                                sourceSize: Qt.size(menuItem.iconSize, menuItem.iconSize)
                                asynchronous: menuItem.entry.icon?.startsWith("file:") ?? false
                                fillMode: Image.PreserveAspectFit
                            }

                            Text {
                                anchors.centerIn: parent
                                visible: image.status !== Image.Ready
                                text: menuItem.entry.iconText ?? menuItem.entry.glyph ?? ""
                                textFormat: Text.PlainText
                                font.family: menuItem.entry.iconText ? taskbar.settings.emojiFont.family : taskbar.settings.menuIconFont.family
                                font.weight: menuItem.entry.iconText ? taskbar.settings.emojiFont.weight : taskbar.settings.menuIconFont.weight
                                font.variableAxes: menuItem.entry.iconText ? taskbar.settings.emojiFont.variableAxes : taskbar.settings.menuIconFont.variableAxes
                                font.pixelSize: menuItem.iconSize
                                color: menuItem.palette.text
                                Accessible.ignored: true
                            }
                        }

                        Label {
                            Layout.fillWidth: true
                            text: menuItem.text
                            textFormat: Text.PlainText
                            font: menuItem.font
                            color: menuItem.palette.text
                            elide: Text.ElideRight
                            Accessible.ignored: true
                        }
                    }

                    // A native action can process window events while the menu is closing.
                    onTriggered: Qt.callLater(taskbar.runEntry, entry, menuHost.button)
                }
            }

            Component {
                id: separatorComponent

                MenuSeparator {}
            }

            // Looks like the bar's own right-click menu
            Menu {
                id: menu

                font: taskbar.settings.menuFont
                topInset: 0
                leftInset: 0
                rightInset: 0
                bottomInset: 0
                popupType: Popup.Item
                // Fades in when it opens, in place of the style's growing from a third of its height
                enter: Transition {
                    NumberAnimation { property: "opacity"; from: 0; to: 1; duration: taskbar.settings.menuOpenDuration; easing.type: Easing.OutCubic }
                }
                // The items take their text colour from this
                // Active and inactive only, so disabled controls keep the style's dimmed colours
                palette.active.text: taskbar.settings.menuTextColor
                palette.active.windowText: taskbar.settings.menuTextColor
                palette.active.buttonText: taskbar.settings.menuTextColor
                palette.inactive.text: taskbar.settings.menuTextColor
                palette.inactive.windowText: taskbar.settings.menuTextColor
                palette.inactive.buttonText: taskbar.settings.menuTextColor
                onClosed: menuHost.close()

                background: Rectangle {
                    implicitWidth: taskbar.settings.menuWidth
                    radius: taskbar.settings.menuRadius
                    color: taskbar.settings.menuColor
                    border.color: taskbar.settings.menuBorderColor
                }
            }
        }
    }

    TaskbarPreview {
        id: previewPopup

        host: taskbar
        backend: apps
        buttonsByKey: taskbar.buttonsByKey
        syncModel: taskbar.syncModel
        allowed: taskbar.settings.preview && taskbar.draggedKey === "" && taskbar.menu === null
        peek: taskbar.settings.peek
        previewDelay: taskbar.settings.previewDelay
        previewWidth: taskbar.settings.previewWidth
        animation: taskbar.settings.animation
        animationDuration: taskbar.settings.animationDuration
        edge: taskbar.edge
        vertical: taskbar.vertical
        hoveredRunning: (previewPopup.hovered as AppButton)?.running ?? false
        pendingRunning: (previewPopup.previewPending as AppButton)?.running ?? false
        pendingKey: (previewPopup.previewPending as AppButton)?.key ?? ""
        tint: taskbar.settings.previewColor
        textColor: taskbar.settings.previewTextColor
        secondaryTextColor: taskbar.settings.previewSecondaryTextColor
        hoverColor: taskbar.settings.previewHoverColor
        pressedColor: taskbar.settings.previewPressedColor
        radius: taskbar.settings.previewRadius
        titleFont: taskbar.settings.previewFont
        iconFont: taskbar.settings.previewIconFont
        closeIcon: taskbar.settings.previewIcons.close
        closeColor: taskbar.settings.previewCloseColor
        closeTextColor: taskbar.settings.previewCloseTextColor
        attentionColor: taskbar.settings.attentionColor
        openDuration: taskbar.settings.previewOpenDuration
        closeDuration: taskbar.settings.previewCloseDuration
    }

    // Takes this taskbar's own buttons to new places, and brings a window to the front while a file is held over its
    // button, so the file can be dropped in it
    DropArea {
        id: dropArea
        enabled: landing.mix === 0

        // The button a file is held over, by key
        property string fileOver: ""

        anchors.fill: parent
        onEntered: drag => {
            const key = drag.formats.includes(taskbar.mimeType) ? drag.getDataAsString(taskbar.mimeType) : ""
            if (key !== "" && !(key in taskbar.buttonsByKey))
                drag.accepted = false
        }
        onPositionChanged: drag => {
            if (taskbar.draggedKey !== "") {
                taskbar.dragTo(drag.x, drag.y)
                return
            }
            const key = taskbar.keyAt(drag.x, drag.y)
            if (key !== fileOver) {
                fileOver = key
                fileTimer.restart()
            }
        }
        onExited: {
            fileOver = ""
            fileTimer.stop()
        }
        onDropped: drop => {
            fileOver = ""
            fileTimer.stop()
            if (taskbar.draggedKey === "") {
                drop.accepted = false
                return
            }
            taskbar.drop()
            drop.accept(Qt.MoveAction)
            taskbar.endDrag()
        }

        Timer {
            id: fileTimer

            interval: 600
            onTriggered: {
                const windows = taskbar.buttonsByKey[dropArea.fileOver]?.windows ?? []
                const window = windows.find(window => window.active) ?? windows[0]
                if (window)
                    apps.focus(window.hwnd)
            }
        }
    }

    // Animate only the painted surface. The centered slot and drop coordinates
    // always use the final layout, without retaining an old delegate or image.
    Item {
        id: aperture
        visible: landing.mix < 1
        enabled: landing.mix === 0
        opacity: 1 - landing.mix
        objectName: "workspaceAperture"
        property real progress: 1
        property real originWidth: 0
        property bool panning: false
        readonly property real targetWidth: taskbar.vertical ? taskbar.width : taskbar.shownExtent
        width: targetWidth + (originWidth - targetWidth) * (1 - progress) * (1 - progress)
        height: taskbar.vertical ? taskbar.shownExtent : taskbar.height
        x: landing.mix > 0 ? 0 : ((taskbar.vertical ? targetWidth : taskbar.paintWidth) - width) / 2
        clip: width < targetWidth
        NumberAnimation {
            id: arrive
            target: aperture; property: "progress"; from: 0; to: 1
            duration: 85; easing.type: Easing.OutQuad
        }
    }

    // The workspace pill and the outgoing icons share the same submitted frame.
    // A reversed gesture retraces the same curve, including at the wraparound.
    Connections {
        target: taskbar.Window.window
        ignoreUnknownSignals: true
        function onWorkspacePan(route: int, value: int) {
            if (!taskbar.motion || taskbar.draggedKey !== ""
                || taskbar.renderedWorkspace !== workspaceModel.monitorIndex + ":" + (route >> 1))
                return
            previewGuard.stop()
            if (!aperture.panning && arrive.running) {
                arrive.stop()
                aperture.progress = 1
            }
            aperture.panning = value !== 10002
            landing.follow(route, value)
            if (value === 10001)
                previewGuard.start()
        }
    }
    Timer {
        id: previewGuard
        interval: 500
        onTriggered: { landing.reset(); aperture.panning = false }
    }

    // Passive destination strip. Never bind an action to a predicted HWND.
    // Build once per direction, using existing Komorebi icon URLs. The actual
    // list, slots and click handlers only change on the confirmed snapshot.
    Item {
        id: landing
        objectName: "workspaceLanding"
        property var remembered: ({})
        property int routeId: -1
        property var entries: []
        property int tileEnd: 0
        property int padStart: 0
        // One reversible smoothstep drives both lists and their common frame.
        readonly property real cross: routeId < 0 ? 0 : Math.max(0, Math.min(1, (phase - 0.32) / 0.36))
        readonly property real mix: cross * cross * (3 - 2 * cross)
        property int first: -1
        property int last: -1
        readonly property int cell: taskbar.cellSize
        readonly property int step: cell + taskbar.settings.spacing
        readonly property var layout: {
            const ids = entries.map((_, i) => i)
            return taskbar.sectionLayout(ids, {}, new Set(ids.slice(padStart)),
                new Set(ids.slice(tileEnd, padStart)), taskbar.settings.spacing,
                taskbar.settings.sectionSpacing, cell)
        }
        width: layout.extent
        height: taskbar.height
        x: 0
        visible: mix > 0
        enabled: false
        // Progress comes from the same DWM frame during drag and settling.
        // A mirrored sine curve gives identical values on the way back.
        property real phase: 0
        readonly property real dim: (1 - Math.cos(2 * Math.PI * phase)) / 2
        opacity: mix * (1 - 0.36 * dim)
        readonly property real iconScale: 1 - 0.035 * dim

        // Limit fast progress to one strip per 160 ms, with at most
        // 60 ms of outstanding travel. Held input never schedules frames.
        readonly property int sweepMs: 160
        readonly property int lagMs: 60
        property double stamp: -1
        property real raw: 0
        NumberAnimation {
            id: finish
            target: landing; property: "phase"; to: 1
            onFinished: if (landing.routeId < 0) landing.phase = 0
        }
        function reset(committed = false) {
            // A confirmed snapshot owns all interaction immediately. Allow
            // only the remaining brightness/scale to follow the new icons.
            if (!committed || !finish.running) {
                finish.stop()
                phase = 0
            }
            stamp = -1
            raw = 0
            routeId = -1
            entries = []
        }
        function sample(progress, now) {
            const dt = stamp < 0 ? 16 : Math.max(0, now - stamp)
            stamp = now
            if (progress === raw) return
            if (progress < raw) {
                // Retrace immediately, including reversals with outstanding lag.
                phase = progress * (phase / raw)
            } else {
                const budget = Math.min(dt, 40) / sweepMs
                const next = Math.min(progress, phase + budget)
                phase = Math.max(progress - lagMs / sweepMs, next)
            }
            raw = progress
        }
        function follow(route, value) {
            if (value === 10002 || (routeId >= 0 && route !== routeId))
                reset()
            if (value === 10002 || taskbar.settings.grouping || taskbar.settings.titles !== "never")
                return
            if (finish.running) {
                if (routeId === route && value >= 10000) return
                reset()
            }
            if (routeId !== route && value > 0)
                prepare(route)
            sample(Math.max(0, Math.min(1, value / 10000)), Date.now())
            // Only an explicit commit may finish independently of the finger.
            if (value === 10001 && phase < 1) {
                finish.duration = Math.min(lagMs, Math.ceil((1 - phase) * sweepMs))
                finish.start()
            }
        }
        function prepare(route) {
            if (taskbar.workspaceKey !== taskbar.renderedWorkspace) return
            const src = route >> 1
            const list = workspaceModel.workspaces
            if (list.length < 2 || src >= list.length) return
            const dest = (src + ((route & 1) ? 1 : -1) + list.length) % list.length
            const desk = list.find(w => w.index === dest)
            if (!desk || !desk.icons || desk.icons.some(i => !i.source)) return
            const active = taskbar.buttons.find(b => b.windows.some(w => w.active && !w.minimized))?.windows[0]
            remembered[src] = { focus: active?.hwnd, viewport: Array.from(taskbar.presentedViewportHwnds) }
            const saved = remembered[dest]
            const scrolling = desk.tile && desk.layout === "Scrolling" && !desk.monocle && !desk.maximized
            const layers = taskbar.splitLayers(desk.icons)
            const regular = icon => !taskbar.padByHwnd.has(icon.hwnd)
            const tiles = layers.tiles.filter(regular)
            const floats = layers.floats.filter(regular)
            const known = new Set([...tiles, ...floats].map(i => i.hwnd))
            const minimized = new Map()
            function collect(rows) {
                for (const b of rows) {
                    for (const w of b.windows) {
                        if (!w.minimized || known.has(w.hwnd) || taskbar.padByHwnd.has(w.hwnd)
                            || !taskbar.onDesk(w.hwnd, dest)) continue
                        minimized.set(w.hwnd, { hwnd: w.hwnd, source: w.icon || b.icon, minimized: true })
                        known.add(w.hwnd)
                    }
                }
            }
            collect(taskbar.buttons)
            collect(apps.apps)
            collect(allScreens.apps)
            const icons = taskbar.withMinimizedTiles(tiles, desk.minimizedTiles, hwnd => {
                const icon = minimized.get(hwnd)
                minimized.delete(hwnd)
                return icon
            })
            const focus = tiles.find(i => i.hwnd === saved?.focus)
            const floatFocused = floats.some(i => i.hwnd === saved?.focus)
            const inView = new Set(scrolling ? saved?.viewport ?? []
                : floatFocused ? [] : [focus?.hwnd ?? tiles[0]?.hwnd])
            first = last = -1
            for (let i = 0; i < icons.length; ++i) {
                if (icons[i].minimized || !inView.has(icons[i].hwnd)) continue
                if (first < 0) first = i
                last = i
            }
            tileEnd = icons.length
            icons.push(...floats.map(icon => ({hwnd: icon.hwnd, source: icon.source, floating: true})))
            for (const icon of minimized.values()) icons.push(icon)
            padStart = icons.length
            for (const icon of taskbar.padIcons)
                icons.push({ hwnd: icon.hwnd, source: icon.source, pad: true })
            entries = icons
            routeId = route
        }
        Rectangle {
            visible: landing.first >= 0
            x: landing.first * landing.step + (landing.cell - height) / 2
            height: Math.min(taskbar.settings.iconSize + 8, landing.cell, parent.height)
            width: Math.max(0, Math.min((landing.last - landing.first) * landing.step + height,
                taskbar.paintedSections.right[0] - x))
            anchors.verticalCenter: parent.verticalCenter
            radius: taskbar.settings.buttonRadius
            color: taskbar.settings.selectedColor
            border.color: Qt.alpha(taskbar.settings.textColor, landing.last === landing.first ? 0 : 0.4)
        }
        PadFrame {
            visible: landing.entries.length > landing.padStart
            leftEdge: taskbar.paintedSections.left[2]
            rightEdge: taskbar.paintedSections.right[2]
        }
        Repeater {
            model: landing.entries
            Image {
                required property var modelData
                required property int index
                source: modelData.source
                sourceSize: Qt.size(width, height)
                width: taskbar.settings.iconSize
                height: width
                readonly property int section: index < landing.tileEnd ? 0 : index < landing.padStart ? 1 : 2
                readonly property real slotX: (landing.layout.offsets[index] ?? 0)
                    - landing.layout.left[section] + taskbar.paintedSections.left[section]
                x: slotX + taskbar.settings.buttonPadding
                scale: landing.iconScale
                anchors.verticalCenter: parent.verticalCenter
                opacity: (modelData.minimized ? 0.55 : modelData.pad ? 0.68 : 1)
                    * taskbar.sectionOpacity(section, slotX, landing.cell)
            }
        }
    }

    // Two permanent separators. Blend their centres along with the shell,
    // independent of delegate creation, icon scale and cross-fade opacity.
    Repeater {
        model: 2
        Rectangle {
            required property int index
            readonly property real before: taskbar.layout.rules[index] ?? -1
            readonly property real after: landing.layout.rules[index] ?? -1
            readonly property real along: taskbar.paintedSections.rules[index]
            opacity: before < 0 ? (after < 0 ? 0 : landing.mix) : after < 0 ? 1 - landing.mix : 1
            visible: taskbar.draggedKey === "" && along >= 0 && opacity > 0
                && (taskbar.vertical || (along < taskbar.paintWidth
                    && (landing.mix > 0 || (along >= aperture.x && along <= aperture.x + aperture.width))))
            x: taskbar.vertical ? (parent.width - width) / 2 : Math.floor(along)
            y: taskbar.vertical ? Math.floor(along) : (parent.height - height) / 2
            width: taskbar.vertical ? 16 : 1
            height: taskbar.vertical ? 1 : 16
            color: taskbar.theme.colors.border
        }
    }

    // The buttons, each placed along the bar from the lengths of those before it
    Item {
        id: strip

        objectName: "buttons"
        parent: aperture
        x: (aperture.width - width) / 2
        readonly property real reveal: aperture.progress * (1 - landing.dim)
        opacity: 0.64 + 0.36 * reveal
        scale: 1 - (1 - aperture.progress) * Math.min(0.035, 8 / Math.max(1, width))
        // The buttons shown, without those shrinking away
        readonly property int count: taskbar.buttons.length

        width: taskbar.vertical ? taskbar.width : taskbar.shownExtent
        height: taskbar.vertical ? taskbar.shownExtent : taskbar.height

        PadFrame {
            objectName: "scratchpadRegion"
            visible: !taskbar.vertical && taskbar.layout.start >= 0
            leftEdge: taskbar.paintedSections.left[2]
            rightEdge: taskbar.paintedSections.right[2]
        }

        Rectangle {
            id: viewportFrame
            objectName: "scrollingViewportHighlight"

            readonly property var keys: {
                const visibleKeys = new Set()
                if (taskbar.vertical || taskbar.draggedKey !== "")
                    return visibleKeys

                for (const entry of taskbar.buttons) {
                    if (entry.windows.some(window => !window.minimized && taskbar.presentedViewportHwnds.has(window.hwnd)))
                        visibleKeys.add(entry.key)
                }
                return visibleKeys
            }
            readonly property rect span: {
                const iconCenter = taskbar.settings.buttonPadding + taskbar.settings.iconSize / 2
                let first = Infinity
                let last = -Infinity
                for (const key of keys) {
                    const offset = taskbar.offsets[key]
                    const length = taskbar.fixedCells ? taskbar.cellSize : (taskbar.lengths[key] ?? 0)
                    if (offset === undefined || length <= 0)
                        continue
                    const size = Math.min(taskbar.settings.iconSize + 8, length, strip.height)
                    first = Math.min(first, offset + iconCenter - size / 2)
                    last = Math.max(last, offset + iconCenter + size / 2)
                }
                return last > first ? Qt.rect(first, 0, last - first, 0) : Qt.rect(0, 0, 0, 0)
            }

            // The two models can change during the same event. Commit one
            // rectangle per turn and retarget from its current painted position.
            property rect painted: Qt.rect(0, 0, 0, 0)
            property string owner: ""
            function place() {
                const next = span
                const workspace = taskbar.presentedWorkspace
                const slide = taskbar.motion && owner === workspace && owner !== ""
                    && painted.width > 0 && next.width > 0 && !aperture.panning
                    && taskbar.workspaceKey === workspace && taskbar.draggedKey === ""
                owner = workspace
                if (slide && glide.running && glide.to.x === next.x && glide.to.width === next.width)
                    return
                glide.stop()
                if (!slide || (next.x === painted.x && next.width === painted.width)) {
                    painted = next
                    return
                }
                glide.from = painted
                glide.to = next
                glide.start()
            }
            onSpanChanged: Qt.callLater(viewportFrame.place)
            Component.onCompleted: Qt.callLater(viewportFrame.place)
            Connections {
                target: taskbar
                function onPresentedWorkspaceChanged() { Qt.callLater(viewportFrame.place) }
            }
            PropertyAnimation {
                id: glide
                target: viewportFrame
                property: "painted"
                duration: 118
                easing.type: Easing.OutCubic
            }
            visible: span.width > 0 && painted.width > 0
            x: painted.x
            anchors.verticalCenter: parent.verticalCenter
            width: Math.max(0, Math.min(painted.width, taskbar.paintedSections.right[0] - x))
            height: Math.min(taskbar.settings.iconSize + 8,
                             taskbar.settings.iconSize + 2 * taskbar.settings.buttonPadding, parent.height)
            radius: taskbar.settings.buttonRadius
            z: -1
            color: taskbar.settings.selectedColor
            border.width: 1
            border.color: Qt.alpha(taskbar.settings.textColor, 0.4)
        }

        Repeater {
            id: delegates
            model: buttonModel

            component AppButton: Item {
                id: button

                required property string key
                readonly property var current: taskbar.buttonsByKey[key] ?? null
                // What it last showed, kept while it shrinks away once its app has closed
                property var kept: null
                readonly property var entry: current ?? kept
                readonly property bool leaving: key in taskbar.leaving
                readonly property var app: entry?.app ?? null
                readonly property var windows: entry?.windows ?? []
                readonly property bool running: windows.length > 0
                readonly property var activeWindow: windows.find(window => window.active) ?? null
                readonly property bool active: activeWindow !== null && !activeWindow.minimized
                readonly property bool flashing: windows.some(window => window.flashing)
                readonly property bool minimized: running && windows.every(window => window.minimized)
                readonly property bool inPad: taskbar.padByHwnd.has(windows[0]?.hwnd)
                readonly property bool parked: taskbar.padByHwnd.get(windows[0]?.hwnd)?.hidden === true
                readonly property bool collapsed: inPad ? parked : (taskbar.minimizedByKey.get(key) ?? minimized)
                onCollapsedChanged: {
                    // Only the incoming Scratchpad icon moves. Stop any lift
                    // still in flight when a fast cycle parks this member.
                    if (inPad && collapsed) {
                        iconMotion.cancel()
                        return
                    }
                    if (placedOnce && !leaving && !arrive.running && !aperture.panning
                        && taskbar.workspaceKey === taskbar.renderedWorkspace)
                        iconMotion.confirm(collapsed)
                }
                property real minimizePhase: !inPad && collapsed ? 1 : 0
                Behavior on minimizePhase {
                    enabled: taskbar.motion && button.placedOnce && !button.inPad && !button.leaving
                        && !aperture.panning && !arrive.running && taskbar.draggedKey === ""
                        && taskbar.workspaceKey === taskbar.renderedWorkspace
                    NumberAnimation { duration: 160; easing.type: Easing.InOutQuad }
                }
                readonly property bool padFocused: inPad && taskbar.padHighlight(
                    windows[0]?.hwnd, parked, taskbar.focusedHwnd) === 1
                // Clear the previous background immediately, even on a rapid cycle.
                property real padLevel: padFocused ? 1 : 0
                Behavior on padLevel {
                    enabled: button.padFocused && taskbar.motion && taskbar.ready && !aperture.panning
                    NumberAnimation { duration: 100; easing.type: Easing.OutCubic }
                }
                readonly property bool floating: parked || windows.some(window => !window.minimized
                    && taskbar.presentedFloats.has(window.hwnd))
                // The window a title or click is about: the one in front, else the first
                readonly property var window: activeWindow ?? windows[0] ?? null
                readonly property bool titled: !taskbar.vertical && running
                    && (taskbar.settings.titles === "always" || (taskbar.settings.titles === "focused" && active))
                readonly property string icon: app?.pinned || !window ? (app?.icon ?? "") : window.icon
                // The button's length along the bar once its title has opened or shut
                readonly property real length: leaving ? 0 : taskbar.settings.iconSize + 2 * taskbar.settings.buttonPadding
                    + (titled ? title.width + 6 : 0)
                // Fades and grows in when it comes after the bar first filled
                property real shown: 1
                // The first place it is given is taken at once; moves after that animate
                property bool placedOnce: false

                // Activates the window, cycles through a group's windows in turn, or starts a pinned app
                function click() {
                    if (inPad) {
                        // Let actual visibility confirm the summon, just as for Win+`.
                        taskbar.summon(windows[0].hwnd)
                        return
                    }
                    iconMotion.play(active || collapsed ? Number(!collapsed) : -1)
                    if (!running) {
                        apps.launch(app.id)
                        return
                    }
                    if (windows.length === 1) {
                        apps.activate(windows[0].hwnd)
                        return
                    }
                    const index = windows.findIndex(window => window.active)
                    apps.activate(windows[(index + 1) % windows.length].hwnd)
                }

                // Moves animate once the button has its first place
                function place() {
                    placedOnce = true
                }

                onCurrentChanged: {
                    if (current)
                        kept = current
                }
                onLeavingChanged: {
                    if (leaving) {
                        appear.stop()
                        fade.start()
                    } else {
                        fade.stop()
                        shown = 1
                    }
                }
                onLengthChanged: taskbar.setLength(key, length)
                Component.onCompleted: {
                    kept = current
                    taskbar.setLength(key, length)
                    if (taskbar.settings.animation && taskbar.ready) {
                        shown = 0
                        appear.start()
                    }
                    // Qt drops the call if the button is destroyed first, as when the bar closes
                    Qt.callLater(button.place)
                }

                // Where it starts along the bar and how long it is there, animated; x, y, width and height follow
                // them on either kind of bar. It grows and shrinks as a whole when its title opens or shuts, in step
                // with the buttons after it
                property real displacement: 0
                function relocate(delta, reset) {
                    if (!reset && !delta)
                        return
                    const offset = reset ? 0 : displacement + delta
                    settle.stop()
                    displacement = offset
                    if (Math.abs(offset) > 0.01)
                        settle.start()
                    else
                        displacement = 0
                    if (reset) iconMotion.cancel()
                }
                function launch() { iconMotion.play() }
                NumberAnimation {
                    id: settle
                    target: button; property: "displacement"; to: 0
                    duration: taskbar.draggedKey === "" ? 120 : 95
                    easing.type: Easing.OutCubic
                }
                readonly property int section: taskbar.placement.pad.has(key) ? 2
                    : taskbar.placement.middle.has(key) ? 1 : 0
                property real along: (taskbar.offsets[key] ?? 0)
                    + (landing.mix > 0 ? taskbar.paintedSections.left[section] - taskbar.layout.left[section] : 0)
                property real size: length
                x: taskbar.vertical ? 0 : along + (aperture.panning ? 0 : displacement)
                y: taskbar.vertical ? along : 0
                width: taskbar.vertical ? strip.width : size
                height: taskbar.vertical ? size : strip.height
                enabled: !leaving
                clip: true
                Accessible.role: Accessible.Button
                Accessible.name: window?.title ?? app?.name ?? ""
                Accessible.onPressAction: click()
                // The dragged button stays faint in the place it would be dropped
                opacity: (taskbar.draggedKey === key ? 0.3 : 1) * shown
                    * taskbar.sectionOpacity(section, along, length)
                scale: (0.5 + shown / 2) * landing.iconScale

                Behavior on along {
                    enabled: taskbar.settings.animation && button.placedOnce
                    NumberAnimation { duration: taskbar.settings.animationDuration; easing.type: Easing.OutCubic }
                }
                Behavior on size {
                    enabled: taskbar.settings.animation && button.placedOnce
                    NumberAnimation { duration: taskbar.settings.animationDuration; easing.type: Easing.OutCubic }
                }

                NumberAnimation {
                    id: fade

                    target: button
                    property: "shown"
                    to: 0
                    duration: taskbar.settings.animationDuration
                    easing.type: Easing.OutCubic
                }

                NumberAnimation {
                    id: appear

                    target: button
                    property: "shown"
                    to: 1
                    duration: taskbar.settings.animationDuration
                    easing.type: Easing.OutCubic
                }

                Drag.active: dragHandler.active
                Drag.dragType: Drag.Automatic
                Drag.supportedActions: Qt.MoveAction
                Drag.mimeData: ({ [taskbar.mimeType]: button.key })
                Drag.imageSource: button.icon
                Drag.imageSourceSize: Qt.size(taskbar.settings.iconSize, taskbar.settings.iconSize)
                Drag.hotSpot: Qt.point(taskbar.settings.iconSize / 2, taskbar.settings.iconSize / 2)
                Drag.onDragStarted: {
                    previewPopup.dismiss()
                    taskbar.draggedKey = button.key
                }
                Drag.onDragFinished: taskbar.endDrag()

                Rectangle {
                    anchors.centerIn: appIcon
                    width: button.inPad ? Math.max(0, Math.min(appIcon.width + 4, button.width - 6, button.height - 12))
                        : Math.min(appIcon.width + 8, button.width, button.height)
                    height: width
                    radius: taskbar.settings.buttonRadius
                    // The viewport owns Scrolling tile highlights while Windows focus catches up.
                    color: button.flashing ? "transparent"
                        : button.inPad ? Qt.alpha(taskbar.padColor, button.padFocused ? 0.26 * button.padLevel : 0)
                        : tap.pressed ? taskbar.settings.pressedColor
                        : button.active && (taskbar.vertical || !taskbar.scrolling || !taskbar.tileOrder.includes(button.activeWindow.hwnd))
                            && !(viewportFrame.visible && viewportFrame.keys.has(button.key))
                            ? taskbar.settings.selectedColor
                        : hover.hovered && taskbar.draggedKey === "" ? taskbar.settings.hoverColor : "transparent"

                    Behavior on color {
                        enabled: !button.inPad && taskbar.settings.animation
                        ColorAnimation { duration: 120 }
                    }

                    Rectangle {
                        id: attentionHighlight

                        anchors.fill: parent
                        radius: taskbar.settings.buttonRadius
                        visible: button.flashing
                        color: Qt.alpha(taskbar.settings.attentionColor, 0.28)

                        SequentialAnimation on opacity {
                            running: button.flashing && !button.leaving
                                && taskbar.settings.animation && taskbar.settings.animationDuration > 0
                            NumberAnimation { from: 0; to: 1; duration: 500; easing.type: Easing.InOutSine }
                            SequentialAnimation {
                                loops: 5
                                PauseAnimation { duration: 500 }
                                NumberAnimation { from: 1; to: 0; duration: 800; easing.type: Easing.InOutSine }
                                PauseAnimation { duration: 200 }
                                NumberAnimation { from: 0; to: 1; duration: 200; easing.type: Easing.InOutSine }
                            }
                            onStopped: attentionHighlight.opacity = 1
                        }
                    }
                }

                // The icon keeps its place at the button's start, and the title beside it shows as the button grows
                Image {
                    id: appIcon
                    transform: CosmicIconMotion {
                        id: iconMotion
                        enabled: taskbar.motion && taskbar.draggedKey === "" && !aperture.panning && !button.leaving
                    }
                    scale: !taskbar.motion || taskbar.draggedKey !== "" ? 1
                        : tap.pressed ? 0.92 : hover.hovered ? 1.06 : 1
                    Behavior on scale { enabled: button.placedOnce; NumberAnimation { duration: 85; easing.type: Easing.OutCubic } }
                    x: taskbar.vertical ? (parent.width - width) / 2 : taskbar.settings.buttonPadding
                    y: (parent.height - height) / 2
                    source: button.icon
                    opacity: button.inPad ? (button.parked ? 0.68 : 0.88 + 0.12 * button.padLevel) : 1 - 0.45 * button.minimizePhase
                    width: taskbar.settings.iconSize
                    height: taskbar.settings.iconSize
                    sourceSize: Qt.size(taskbar.settings.iconSize, taskbar.settings.iconSize)
                }

                Label {
                    id: title

                    objectName: "title"
                    x: taskbar.settings.buttonPadding + taskbar.settings.iconSize + 6
                    y: (parent.height - height) / 2
                    visible: !taskbar.vertical && taskbar.settings.titles !== "never"
                    width: Math.min(implicitWidth, taskbar.settings.titleMaxWidth)
                    // Invisible text still measures glyphs and resolves fallback fonts.
                    text: taskbar.settings.titles === "never" || taskbar.vertical ? "" : (button.window?.title ?? "")
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: taskbar.settings.textColor
                    font: taskbar.settings.font
                    opacity: button.titled ? (button.minimized ? 0.6 : 1) : 0

                    Behavior on opacity {
                        enabled: taskbar.settings.animation && button.placedOnce
                        NumberAnimation { duration: taskbar.settings.animationDuration; easing.type: Easing.OutCubic }
                    }
                }

                // The line along the button's edge: short while open, long for the window in front or one asking for
                // attention
                Rectangle {
                    objectName: "indicator"
                    readonly property real length: button.active || button.flashing ? 16 : 6

                    visible: taskbar.settings.showIndicator && button.running && !button.inPad
                    x: taskbar.edge === "left" ? taskbar.settings.buttonMargin
                        : taskbar.edge === "right" ? parent.width - width - taskbar.settings.buttonMargin
                        : (parent.width - width) / 2
                    y: taskbar.vertical ? (parent.height - height) / 2 : parent.height - height - taskbar.settings.buttonMargin
                    width: taskbar.vertical ? 3 : length
                    height: taskbar.vertical ? length : 3
                    radius: 1.5
                    color: button.flashing ? taskbar.settings.attentionColor : button.active ? taskbar.settings.indicatorColor
                        : Qt.alpha(taskbar.settings.textColor, 0.55 - 0.20 * button.minimizePhase)

                    Behavior on width {
                        enabled: taskbar.settings.animation
                        NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                    }
                    Behavior on height {
                        enabled: taskbar.settings.animation
                        NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                    }
                }

                // The number of windows a grouped button holds
                Rectangle {
                    objectName: "count"
                    visible: taskbar.settings.grouping && taskbar.settings.showCount && button.windows.length > 1
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 3
                    width: Math.max(height, countText.implicitWidth + 4)
                    height: 11
                    radius: 5.5
                    color: taskbar.settings.countColor

                    Text {
                        id: countText

                        anchors.centerIn: parent
                        text: String(button.windows.length)
                        textFormat: Text.PlainText
                        color: taskbar.settings.countTextColor
                        font: taskbar.settings.countFont
                    }
                }

                HoverHandler {
                    id: hover

                    onHoveredChanged: previewPopup.hoverButton(button, hovered && !button.parked)
                }

                TapHandler {
                    id: tap

                    acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                    onTapped: (point, mouseButton) => {
                        previewPopup.pressButton(button)
                        if (mouseButton === Qt.LeftButton)
                            button.click()
                        else if (button.window?.synthetic) return
                        else if (mouseButton === Qt.RightButton)
                            taskbar.openMenu(button)
                        else if (taskbar.settings.middleClick === "launch")
                            apps.launch(button.app.id)
                        else if (taskbar.settings.middleClick === "close" && button.window)
                            apps.close(button.window.hwnd)
                    }
                }

                DragHandler {
                    id: dragHandler
                    enabled: !button.floating

                    target: null
                    acceptedButtons: Qt.LeftButton
                }

                ToolTip {
                    popupType: Popup.Window
                    readonly property bool requested: taskbar.settings.tooltip && hover.hovered
                        && taskbar.draggedKey === "" && taskbar.menu === null
                        && !(taskbar.settings.preview && button.running)
                    visible: requested
                    delay: 500
                    text: !requested && !visible ? "" : button.running
                        ? button.windows.map(window => window.title).join("\n") : (button.app?.name ?? "")
                    // Away from the bar's edge
                    y: taskbar.edge === "bottom" ? -implicitHeight - 6 : button.height + 6
                }
            }

            delegate: AppButton {}
        }
    }
}

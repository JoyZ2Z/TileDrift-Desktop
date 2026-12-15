"""Install the tracked desktop modules into the pinned frozen YASB build."""

import hashlib
import importlib.util
import marshal
import os
from pathlib import Path
import py_compile
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

MODULES = {
    "event_listener": "komorebi/event_listener",
    "workspaces": "komorebi/workspaces",
    "systray_model": "systray/model",
}


# Keep all QML types registered. Defer just the imports used inside optional
# widget methods. Apply after freezing so cx_Freeze still packages every dependency.
SOURCE_SHA256 = "bc8cdaebfe00c8c8d66593124bf3e3b61bb21b7c6a7d1b78b8e367cd9ca6b8df"
DEFER = {
    "volume/output": ("core.services.volume.service", "pycaw.api.audioclient"),
    "brightness/control": ("core.services.brightness.service",),
    "network/connections": ("winrt.windows.security.authorization.appcapabilityaccess",),
    "quick_launch/search": ("core.services.quick_launch.service",),
    "launchpad/apps": ("core.services.apps.service",),
    "audio_visualizer/levels": ("core.services.audio_visualizer.loopback",),
    "microphone/input": ("core.services.microphone.service",),
    "bluetooth/monitor": ("core.services.bluetooth.bluetooth_managers",),
    "glazewm/client": ("PyQt6.QtWebSockets",),
    "obs/studio": ("PyQt6.QtWebSockets",),
    "windows_desktops/desktops": ("core.services.windows_desktops.service",),
}


def once(source: str, needle: str, replacement: str) -> str:
    if source.count(needle) != 1:
        raise ValueError(f"Unexpected YASB startup contract: {needle}")
    return source.replace(needle, replacement)


def startup_window(window: str) -> str:
    window = window.replace("\r\n", "\n")
    window = once(window, "class BarContext(QObject):", """class BarContext(QObject):
    extrasReadyChanged = pyqtSignal()
""")
    window = once(window, "        self._window = window", """        self._window = window
        # Replacements load synchronously so a hot reload never shows empty cells.
        self._extras_ready = window.item is not None
        self.pending_widgets = 0""")
    window = once(window, "    def update_theme(self)", """    @pyqtProperty(bool, notify=extrasReadyChanged)
    def extrasReady(self):
        return self._extras_ready

    @pyqtSlot()
    def reserveWidget(self):
        self.pending_widgets += 1

    @pyqtSlot()
    def finishWidget(self):
        if self.pending_widgets:
            self.pending_widgets -= 1
            if not self.pending_widgets and self._window.context is self:
                self._window.widgetsSettled.emit()

    def update_theme(self)""")
    window = once(window, "class BarWindow(QQuickWindow):", """class BarWindow(QQuickWindow):
    widgetsSettled = pyqtSignal()

    @pyqtSlot()
    def _start_extras(self):
        context = self.context
        if not context or context._extras_ready or self.item is None:
            return
        fallback = self._startup_deadline
        fallback.stop()
        fallback.deleteLater()
        context._extras_ready = True
        context.extrasReadyChanged.emit()
""")
    window = once(window, "        self._animation.show_bar(initial=True)", """        if self.context and self.context.pending_widgets:
            # If the bar starts hidden by a fullscreen app, a swap may never arrive.
            self._startup_deadline = QTimer(self)
            self._startup_deadline.setSingleShot(True)
            self._startup_deadline.timeout.connect(self._start_extras)
            self.frameSwapped.connect(self._start_extras, Qt.ConnectionType.SingleShotConnection)
            self._startup_deadline.start(750)
        self._animation.show_bar(initial=True)""")
    return window


def startup_manager(manager: str) -> str:
    # Take a temporary reference before loading any layout. The QML models
    # acquire the same feed during construction. No extra thread or subscriber.
    manager = once(manager, "    def initialize_bars(self) -> None:", """    def initialize_bars(self) -> None:
        if not any(bar.enabled and any("CosmicWorkspaces" in names for names in bar.widgets.values())
                   for bar in self.config.bars.values()):
            return self._build_bars()
        from core.services.komorebi.workspaces import workspace_feed
        feed = workspace_feed()
        feed.acquire()
        try:
            self._build_bars()
        finally:
            feed.release()

    def _build_bars(self) -> None:""")
    # Compiling all the widget URLs before showing a frame defeats deferred loading.
    manager = once(manager, "        self.hotkeys = WidgetHotkeys(self)",
                   "        self._startup_pending = False\n        self.hotkeys = WidgetHotkeys(self)")
    manager = once(manager, "        self._report_widget_errors()\n        self.hotkeys.restart(self.bars)", """        self._startup_pending = True
        for bar in self.bars:
            if bar.context and bar.context.pending_widgets:
                bar.widgetsSettled.connect(self._finish_widgets, Qt.ConnectionType.QueuedConnection)
        self._finish_widgets()

    @pyqtSlot()
    def _finish_widgets(self):
        if not self._startup_pending or any(b.context and b.context.pending_widgets for b in self.bars):
            return
        self._startup_pending = False
        self._report_widget_errors()
        self.hotkeys.restart(self.bars)""")
    manager = once(manager, "        if rebuilt:\n            self.hotkeys.restart(self.bars)",
                   "        if rebuilt:\n            if self._startup_pending:\n                self._finish_widgets()\n            else:\n                self.hotkeys.restart(self.bars)")
    manager = once(manager, "        self.hotkeys.stop()", "        self._startup_pending = False\n        self.hotkeys.stop()")
    return once(manager, "from PyQt6.QtCore import QCoreApplication,", "from PyQt6.QtCore import Qt, QCoreApplication,")


def startup_timers(manager: str) -> str:
    # Limit pressure on Windows multimedia timers. Background rechecks don't
    # need sub-frame timing. Keep QML animations and user input untouched.
    manager = once(manager, "QTimer.singleShot(500, lambda:", "QTimer.singleShot(500, Qt.TimerType.CoarseTimer, lambda:")
    manager = once(manager, "lambda: self._delayed_uwp_check(hwnd)", "lambda: self._initialized and self._delayed_uwp_check(hwnd)")
    manager = once(manager, "        def delayed_check():", "        def delayed_check():\n            if not self._initialized:\n                return")
    manager = once(manager, "QTimer.singleShot(delay, delayed_check)", "QTimer.singleShot(delay, Qt.TimerType.CoarseTimer, delayed_check)")
    manager = once(manager, """            if existing is not None:
                try:
                    existing.stop()
                    existing.deleteLater()
                except Exception:
                    pass
            timer = QTimer(self)""", """            if existing is not None:
                existing.start(max(0, int(delay)))
                return
            timer = QTimer(self)
            timer.setTimerType(Qt.TimerType.CoarseTimer)""")
    return once(manager, """                try:
                    self._pending_updates.pop(hwnd, None)
                except Exception:
                    self._pending_updates.clear()
                self._update_window(hwnd)""", """                if self._pending_updates.get(hwnd) is timer:
                    del self._pending_updates[hwnd]
                    timer.deleteLater()
                    if self._initialized:
                        self._update_window(hwnd)""")


def startup_windows(manager: str) -> str:
    # A popup or an empty part of the bar may briefly own foreground. Preserve
    # the active flag in the existing model, never a second remembered HWND.
    manager = once(manager, "class TaskbarWindowManager(QObject):", """def bar_has_transient_focus(hwnd: int) -> bool:
    import os
    from core.utils.win32.bindings.user32 import get_window_thread_process_id
    return not hwnd or get_window_thread_process_id(hwnd)[1] == os.getpid()


class TaskbarWindowManager(QObject):""")
    manager = once(manager, """            if not hwnd and foreground_hwnd:
                hwnd = foreground_hwnd""", """            if bar_has_transient_focus(foreground_hwnd or hwnd):
                return
            # A delayed popup notification must not overwrite a real activation.
            hwnd = foreground_hwnd or hwnd""")
    # Only prune the initial EnumWindows pass. Hooks already follow subsequent
    # visibility changes. Minimized and cloaked windows can still be WS_VISIBLE.
    manager = once(manager, "    GetForegroundWindow,", "    GetForegroundWindow,\n    GetClassName,\n    IsWindowVisible,")
    return once(manager, """            def enum_proc(hwnd: int, lParam: object) -> bool:
                try:
                    self._add_window(hwnd)""", """            def enum_proc(hwnd: int, lParam: object) -> bool:
                try:
                    # Retain YASB's delayed recheck for not-yet-ready UWP windows.
                    if not IsWindowVisible(hwnd) and GetClassName(hwnd) not in (
                        "ApplicationFrameWindow", "Windows.UI.Core.CoreWindow",
                    ):
                        return True
                except Exception:
                    pass  # Uncertain: run the original policy.
                try:
                    self._add_window(hwnd)""")


def startup_taskbar(apps: str) -> str:
    apps = once(apps, "class TaskbarApps(QObject):", """def _active_before_bar_click(base: int, window) -> bool:
    from core.services.taskbar.window_manager import bar_has_transient_focus
    from core.utils.win32.bindings.user32 import GetForegroundWindow, IsWindowVisible
    from core.utils.win32.utils import is_window_cloaked

    if is_owner_root_active(base):
        return True
    # Only rely on cached activation while the bar owns focus or Windows is
    # handing it off. Never minimize a parked window or a stale active entry.
    return (window is not None and window["active"] and bar_has_transient_focus(GetForegroundWindow())
            and IsWindowVisible(base) and not is_window_cloaked(base))


class TaskbarApps(QObject):""")
    apps = once(apps, 'elif (window is not None and window["active"]) or is_owner_root_active(base):',
                'elif _active_before_bar_click(base, window):')
    return apps


def instrument_slot(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if "finishWidget()" in text:
        return
    start = text.index("            Component.onCompleted:", text.index("        Loader {"))
    end = text.index("            onStatusChanged:", start)
    text = text[:start] + """            property bool delayed: false
            property int placeholder: 0
            property bool pending: false
            asynchronous: delayed
            active: !delayed || slot.bar.context.extrasReady

            function report() {
                if (!pending || !slot.bar?.context) return
                pending = false
                slot.bar.context.finishWidget()
            }
            Component.onCompleted: {
                const widths = slot.bar["startupWidths"]
                if (!slot.vertical && widths && widths[modelData.name] !== undefined && !slot.bar.context.extrasReady) {
                    placeholder = widths[modelData.name]
                    pending = true
                    slot.bar.context.reserveWidget()
                    delayed = true
                }
                setSource(modelData.url, { bar: slot.bar })
            }
            onLoaded: report()

""" + text[end:]
    text = once(text, "            width: slot.vertical ? slot.width : Math.ceil(implicitWidth)",
                "            width: slot.vertical ? slot.width : delayed && status !== Loader.Ready ? placeholder : Math.ceil(implicitWidth)")
    text = once(text, "            visible: status === Loader.Ready",
                "            visible: status === Loader.Ready || (delayed && placeholder > 0 && status !== Loader.Error)")
    text = once(text, "            onStatusChanged: {", "            onStatusChanged: {\n                if (status === Loader.Error) report()")
    path.write_text(text, encoding="utf-8", newline="\n")


def stable_weixin_tray(source: str) -> str:
    """Keep Weixin's valid notification icon during its short off phase."""
    source = source.replace("\r\n", "\n")
    source = once(source, "from dataclasses import dataclass", "from dataclasses import dataclass, replace")
    source = once(source, "    NIS_HIDDEN,", "    NIS_HIDDEN,\n    NIM_ADD,")
    source = once(source, "@dataclass\nclass TrayIcon:", """def _weixin_frame(image: QImage | None) -> bool:
    if image is None or image.isNull():
        return False
    if not image.hasAlphaChannel():
        return True
    rgba = image.convertToFormat(QImage.Format.Format_RGBA8888)
    return any(rgba.constBits().asstring(rgba.sizeInBytes())[3::4])


@dataclass
class TrayIcon:""")
    source = once(source, "    revision: int = 0", """    revision: int = 0
    pending: QTimer | None = None
    withdrawing: bool = False

    @property
    def weixin(self) -> bool:
        return self.data.exe.casefold() in {"weixin", "wechat"}""")
    source = once(source, "return bool(self.data.dwState & NIS_HIDDEN) or self.data.icon_image is None",
                  "return self.data.icon_image is None or (self.pending is None and bool(self.data.dwState & NIS_HIDDEN))")
    source = once(source, "        merge_icon_data(icon.data, data)", """        # NIF_ICON can carry a null handle or an entirely transparent bitmap.
        # Drop just that field, never the callback, tooltip, version or state.
        weixin = (data.exe or icon.data.exe).casefold() in {"weixin", "wechat"}
        if weixin and data.uFlags & NIF_ICON:
            if not _weixin_frame(data.icon_image):
                data = replace(data, uFlags=data.uFlags & ~NIF_ICON)
        visible = not icon.hidden
        if icon.pending is not None and (not weixin or data.message_type == NIM_ADD or (icon.withdrawing and data.uFlags & NIF_ICON)):
            self._cancel_pending(icon)
        merge_icon_data(icon.data, data)
        if weixin and not icon.withdrawing:
            if not icon.data.dwState & NIS_HIDDEN:
                self._cancel_pending(icon)
            elif visible and icon.pending is None:
                self._defer(icon, False)""")
    source = once(source, """        if icon is not None:
            self._remove(icon)

    def _check_icons""", """        if icon is not None:
            if icon.weixin and not icon.hidden and IsWindow(icon.data.hWnd):
                self._defer(icon, True)
            else:
                self._remove(icon)

    @staticmethod
    def _cancel_pending(icon: TrayIcon) -> None:
        if icon.pending is not None:
            icon.pending.stop()
            icon.pending.deleteLater()
            icon.pending = None
            icon.withdrawing = False

    def _defer(self, icon: TrayIcon, withdraw: bool) -> None:
        # Coalesce a matching re-add by GUID or (hWnd, uID), never by process.
        if icon.pending is not None:
            icon.withdrawing |= withdraw
            return
        timer = QTimer(self)
        icon.pending = timer
        icon.withdrawing = withdraw
        timer.setSingleShot(True)

        def expire():
            if icon.pending is not timer:
                return
            remove = icon.withdrawing or not IsWindow(icon.data.hWnd)
            self._cancel_pending(icon)
            if remove:
                self._remove(icon)
            else:
                self.iconChanged.emit(icon)

        timer.timeout.connect(expire)
        timer.start(850)

    def _check_icons""")
    source = once(source, "        self._icons.remove(icon)", """        self._cancel_pending(icon)
        self._icons.remove(icon)""")
    return once(source, "            self._client.destroy()", """            for icon in self._icons:
                self._cancel_pending(icon)
            self._client.destroy()""")



def deferred_sources(source_zip: Path):
    with source_zip.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != SOURCE_SHA256:
            raise ValueError("Unrecognized YASB source archive")
    with ZipFile(source_zip) as source:
        prefix = "yasb-6c57d5f04035bdf2ca7da714ce5ff43fac276882/src/core/services/"
        root = prefix.removesuffix("services/")
        yield "services/systray/systray", stable_weixin_tray(source.read(prefix + "systray/systray.py").decode("utf-8"))
        optional = {"services/" + k: v for k, v in DEFER.items()}
        optional["app/windows/toast"] = ("winrt.windows.data.xml.dom", "winrt.windows.ui.notifications", "xml.sax.saxutils")
        optional["app/tray"] = ("core.app.update.installer", "core.app.windows.about")
        for target, modules in optional.items():
            text = source.read(root + target + ".py").decode("utf-8")
            for module in modules:
                line = f"\nfrom {module} import "
                if text.count(line) != 1:
                    raise ValueError(f"Import changed in {target}: {module}")
                text = text.replace(line, f"\nlazy from {module} import ")
            yield target, text

        # Windows reports package power in mW. Share the CPU worker, query
        # and cleanup path. Missing RAPL support must not disable CPU usage.
        cpu = source.read(prefix + "cpu/cpu_api.py").decode("utf-8").replace("\r\n", "\n")
        monitor = source.read(prefix + "cpu/monitor.py").decode("utf-8").replace("\r\n", "\n")
        edits = {
            "\n    cores_logical: int\n": "\n    cores_logical: int\n    package_watts: float = 0.0\n",
            "    _counter_perf: wintypes.HANDLE | None = None":
                "    _counter_perf: wintypes.HANDLE | None = None\n    _package: wintypes.HANDLE | None = None",
            "            # Initial data collection": r"""            package = wintypes.HANDLE()
            if pdh.PdhAddEnglishCounterW(
                cls._query, r"\Energy Meter(RAPL_Package0_PKG)\Power", None, byref(package)
            ) == 0:
                cls._package = package

            # Initial data collection""",
            "        cls._counter_perf = None": "        cls._counter_perf = None\n        cls._package = None",
            "                percent_per_core=per_core,":
                "                percent_per_core=per_core,\n                package_watts=cls._get_counter_double(cls._package) / 1000.0,",
        }
        for marker, replacement in edits.items():
            if cpu.count(marker) != 1:
                raise ValueError(f"Unexpected CPU provider: {marker}")
            cpu = cpu.replace(marker, replacement)
        marker = '        "cores":'
        if monitor.count(marker) != 1:
            raise ValueError("Unexpected CPU monitor")
        yield "services/cpu/cpu_api", cpu
        yield "services/cpu/monitor", monitor.replace(marker, '        "packageWatts": data.package_watts,\n' + marker)

        # Reuse the existing Qt native event filter and only notify the bar
        # targeted by the WM. No global input hook or per-frame state queries.
        bar = prefix.removesuffix("services/") + "bar/"
        appbar = source.read(bar + "appbar.py").decode("utf-8").replace("\r\n", "\n")
        window = source.read(bar + "window.py").decode("utf-8")
        marker = 'WM_TASKBARCREATED = RegisterWindowMessage("TaskbarCreated")'
        branch = "                if msg.message == WM_TASKBARCREATED:"
        signal = "    cli_requested = pyqtSignal(str, str)"
        if appbar.count(marker) != 1 or appbar.count(branch) != 1 or window.count(signal) != 1:
            raise ValueError("Unexpected YASB appbar event contract")
        appbar = appbar.replace(marker, marker + '\nWM_PAN = RegisterWindowMessage("CosmicBar.WorkspacePan.v1")')
        appbar = appbar.replace(branch, """                if WM_PAN and msg.message == WM_PAN:
                    bar = self._bars.get(msg.hwnd)
                    if bar is not None and 0 <= msg.wParam <= 262143 and 0 <= msg.lParam <= 10002:
                        route = msg.wParam & 65535
                        bar.workspacePan.emit(route, msg.lParam)
                        if msg.lParam == 10001:
                            from core.services.komorebi.workspaces import workspace_feed
                            workspace_feed().note_workspace_commit(route)
                        if (fade := self._fades.get(msg.hwnd)) is not None:
                            fade.pan(msg.wParam >> 16, msg.lParam)
                elif WM_SHELL_FOCUS and msg.message == WM_SHELL_FOCUS and msg.wParam in (4, 0x8004):
                    for fade in self._fades.values():
                        fade.activated()
                elif msg.message == WM_TASKBARCREATED:""")
        appbar = once(appbar, "instance._intended_visible = {}", "instance._fades = {}")
        appbar = once(appbar, "_intended_visible: dict[int, bool]", "_fades: dict[int, Any]")
        registration = "        self._bars[hwnd] = bar\n        self._intended_visible[hwnd] = True"
        appbar = once(appbar, registration, """        self._bars[hwnd] = bar
        if (old := self._fades.pop(hwnd, None)) is not None:
            old.dispose()
        if getattr(bar, "hide_on_fullscreen", False):
            self._fades[hwnd] = _FullscreenFade(hwnd, bar)""")
        appbar = once(appbar, "        self._intended_visible.pop(hwnd, None)", """        if (guard := self._fades.pop(hwnd, None)) is not None:
            guard.dispose()""")
        start = "    def _handle_fullscreen(self, hwnd: int, opening: bool) -> None:"
        if appbar.count(start) != 1 or not appbar.rstrip().endswith("self._intended_visible[hwnd] = True"):
            raise ValueError("Unexpected YASB fullscreen contract")
        yield "bar/appbar", appbar[:appbar.index(start)] + r'''    def _handle_fullscreen(self, hwnd: int, opening: bool) -> None:
        guard = self._fades.get(hwnd)
        if guard is not None and not (opening and self._foreground_is_excluded()):
            guard.shell(opening)


from ctypes import wintypes
from PyQt6.QtCore import QPropertyAnimation, QEasingCurve
from core.utils.win32.bindings.user32 import MonitorFromWindow, GetMonitorInfo, IsWindowVisible
from core.utils.win32.utils import is_window_cloaked

# No new global hook. The existing taskbar service already receives SHELLHOOK.
WM_SHELL_FOCUS = RegisterWindowMessage("SHELLHOOK")
_client = ctypes.WinDLL("user32").GetClientRect
_client.argtypes = (wintypes.HWND, ctypes.POINTER(wintypes.RECT))
_to_screen = ctypes.WinDLL("user32").ClientToScreen
_to_screen.argtypes = (wintypes.HWND, ctypes.POINTER(wintypes.POINT))


def _screen_covered(bar_hwnd):
    """Check the actual foreground client, never a maximized outer frame."""
    hwnd = GetForegroundWindow()
    if not hwnd or hwnd == bar_hwnd or not IsWindowVisible(hwnd) or is_window_cloaked(hwnd):
        return None
    if GetClassName(hwnd) in EXCLUDED_WINDOW_CLASSES:
        return None
    monitor = MonitorFromWindow(hwnd)
    if not monitor or monitor != MonitorFromWindow(bar_hwnd):
        return None
    info = GetMonitorInfo(monitor)
    r, p = wintypes.RECT(), wintypes.POINT()
    if not info or not _client(hwnd, ctypes.byref(r)) or not _to_screen(hwnd, ctypes.byref(p)):
        return None
    screen = info.rcMonitor
    return max(abs(p.x-screen.left), abs(p.y-screen.top),
               abs(p.x+r.right-screen.right), abs(p.y+r.bottom-screen.bottom)) <= 2


class _FullscreenFade:
    """One owner of opacity and Z order. No repeating timer or frame queries."""
    def __init__(self, hwnd, bar):
        self.hwnd, self.bar = hwnd, bar
        self.hidden = self.sliding = self.landing = False
        self.front = True
        self.pending_exit = False
        self.animation = QPropertyAnimation(bar, b"opacity", bar)
        self.animation.setEasingCurve(QEasingCurve.Type.InOutSine)
        self.animation.finished.connect(self._end)
        self.check = QTimer(bar)
        self.check.setSingleShot(True)
        self.check.timeout.connect(self._verify)
        self.check.start(150)

    def dispose(self):
        self.check.stop()
        self.animation.stop()
        self.animation.deleteLater()
        self.check.deleteLater()

    def _stack(self, front, force=False):
        if front != self.front or force:
            self.front = front
            SetWindowPos(self.hwnd, HWND_TOPMOST if front else HWND_BOTTOM,
                         0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE)

    def _end(self):
        if self.hidden and not self.sliding:
            self._stack(False, True)

    def _fade(self, hide):
        if hide == self.hidden and self.animation.state() == self.animation.State.Running:
            return
        self.animation.stop()
        self.hidden = hide
        target = 0.0 if hide else 1.0
        alpha = self.bar.opacity()
        if not hide:
            self._stack(True)
        if abs(target-alpha) < .005:
            self.bar.setOpacity(target)
            if hide:
                self._stack(False, True)
            return
        self.animation.setStartValue(alpha)
        self.animation.setEndValue(target)
        self.animation.setDuration(max(32, round(96*abs(target-alpha))))
        self.animation.start()

    def pan(self, flags, value):
        if not flags:
            if self.sliding or value >= 10001:
                self.sliding = self.landing = False
                self.check.start(60)
            return
        self.pending_exit = False
        src, dst = bool(flags & 1), bool(flags & 2)
        end = value >= 10001
        if not self.sliding:
            self.animation.stop()
            self.sliding = True
            self.landing = False
        t = (1.0 if value == 10001 else 0.0) if end else value / 10000
        # Fully transparent before a fullscreen destination reaches the top.
        p = min(1., max(0., (t - .08) / .84))
        p = p*p*(3-2*p)
        alpha = (not src)*(1-p) + (not dst)*p
        if end:
            self.sliding = False
            self.landing = True
            self._fade(dst if value == 10001 else src)
            self.check.start(145)
        else:
            self.bar.setOpacity(alpha)
            self._stack(alpha > 0.)
            # Only for a lost end packet or a daemon that exited mid-gesture.
            self.check.start(8000)

    def shell(self, opening):
        if self.sliding or self.landing:
            return
        covered = None if opening else _screen_covered(self.hwnd)
        self.pending_exit = not opening and self.hidden and covered is None
        if self.pending_exit:
            # During activation the desktop may briefly own the foreground.
            self.check.start(80)
            return
        if opening or covered is not True:
            self._fade(opening)
        self.check.start(125)

    def activated(self):
        if not self.sliding and not self.landing:
            self.check.start(48)

    def _verify(self):
        stale = self.sliding
        self.sliding = self.landing = False
        covered = _screen_covered(self.hwnd)
        if covered is not None:
            self._fade(covered)
        elif self.pending_exit:
            self._fade(False)
        elif stale:
            self._fade(self.hidden)
        self.pending_exit = False


'''
        # The shell URI opens only. Send the native toggle once, in the GUI
        # process, without invoking PowerShell or keeping a second state flag.
        manager = source.read(prefix + "taskbar/window_manager.py").decode("utf-8").replace("\r\n", "\n")
        yield "services/taskbar/window_manager", startup_timers(startup_windows(manager))
        # This is the only watchdog observer in the frozen YASB process.
        # Do not reload the bar just because a delayed Loader read a .qml file.
        watcher = source.read(root + "app/watcher.py").decode("utf-8").replace("\r\n", "\n")
        yield "app/watcher", once(watcher, "    observer = Observer()", """    from watchdog.observers import winapi
    winapi.WATCHDOG_FILE_NOTIFY_FLAGS &= ~winapi.FILE_NOTIFY_CHANGE_LAST_ACCESS
    observer = Observer()""")
        # The ordinary 500ms client deadline can kill a cold subscribe before it
        # submits the request. Keep it bounded below the 2s feed shutdown wait.
        client = source.read(prefix + "komorebi/client.py").decode("utf-8").replace("\r\n", "\n")
        yield "services/komorebi/client", once(client,
            "args, capture_output=True, timeout=self._timeout_secs, creationflags=subprocess.CREATE_NO_WINDOW",
            "args, capture_output=True, timeout=1.25, creationflags=subprocess.CREATE_NO_WINDOW")
        yield "bar/manager", startup_manager(source.read(bar + "manager.py").decode("utf-8").replace("\r\n", "\n"))
        yield "services/taskbar/apps", startup_taskbar(source.read(prefix + "taskbar/apps.py").decode("utf-8"))
        yield "bar/window", startup_window(window).replace(signal, signal + """
    workspacePan = pyqtSignal(int, int)

    @pyqtSlot()
    def dismissQuickSettings(self):
        # The shell owns this flyout. A cached open flag goes stale on Escape,
        # keyboard toggles or clicks off the bar. Inspect only on bar press.
        from core.utils.win32.bindings.user32 import (
            GetClassName, GetForegroundWindow, InternalGetWindowText, IsWindowVisible,
        )
        from core.utils.win32.utils import get_process_info, is_window_cloaked

        hwnd = GetForegroundWindow()
        if not hwnd or GetClassName(hwnd) != "ControlCenterWindow":
            return
        if not IsWindowVisible(hwnd) or is_window_cloaked(hwnd):
            return
        # Do not toggle a notification panel or another ShellHost surface.
        if InternalGetWindowText(hwnd).strip().casefold() not in (
            "quick settings", "快速设置", "快速設定",
        ):
            return
        if (get_process_info(hwnd)["name"] or "").casefold() != "shellhost.exe":
            return
        if GetForegroundWindow() == hwnd:
            self.toggleQuickSettings()

    @pyqtSlot()
    def toggleQuickSettings(self):
        from core.utils.win32.bindings.user32 import GetAsyncKeyState, SendInput
        from core.utils.win32.constants import INPUT_KEYBOARD, KEYEVENTF_EXTENDEDKEY, KEYEVENTF_KEYUP, VK_LWIN
        from core.utils.win32.structs import INPUT

        # Do not release a physical modifier or turn a modified click into another shortcut.
        if any(GetAsyncKeyState(vk) & 0x8000 for vk in (0x10, 0x11, 0x12, VK_LWIN, 0x5C, 0x41)):
            return
        ext, up = KEYEVENTF_EXTENDEDKEY, KEYEVENTF_KEYUP
        events = (INPUT * 4)()
        for event, (key, flags) in zip(events, ((VK_LWIN, ext), (0x41, 0), (0x41, up), (VK_LWIN, ext | up))):
            event.type = INPUT_KEYBOARD
            event.ki.wVk = key
            event.ki.dwFlags = flags
        sent = SendInput(events)
        if 0 < sent < 4:
            # Release only keys whose down event was inserted.
            releases = events[2:] if sent == 2 else events[3:]
            SendInput((INPUT * len(releases))(*releases))
        if sent != 4:
            logging.warning("Quick Settings received %s/4 input events", sent)
""")


def patch_library(library: Path, patch_source: Path, source_zip: Path | None = None) -> None:
    with TemporaryDirectory(dir=library.parent) as root:
        tmp = Path(root)
        updated = tmp / "library.zip"
        replacements = {}
        with ZipFile(library) as original:
            entries = original.namelist()
            checksums = {entry.filename: entry.CRC for entry in original.infolist()}
            sources = {"services/" + target: patch_source / f"{module}.py" for module, target in MODULES.items()}
            if source_zip is not None:
                for target, text in deferred_sources(source_zip):
                    filename = tmp / (target.replace("/", "_") + ".py")
                    filename.write_text(text, encoding="utf-8", newline="\n")
                    sources[target] = filename
            for target, source_path in sources.items():
                filename = f"core/{target}.pyc"
                previous = original.read(filename)
                if previous[:4] != importlib.util.MAGIC_NUMBER:
                    raise RuntimeError("The frozen YASB build has a different Python bytecode version.")
                output = tmp / (target.replace("/", "_") + ".pyc")
                py_compile.compile(
                    str(source_path),
                    cfile=str(output),
                    dfile=marshal.loads(previous[16:]).co_filename,
                    doraise=True,
                    optimize=1,
                    invalidation_mode=py_compile.PycInvalidationMode.UNCHECKED_HASH,
                )
                replacements[filename] = output.read_bytes()

            with ZipFile(updated, "w") as archive:
                archive.comment = original.comment
                for entry in original.infolist():
                    data = replacements.get(entry.filename)
                    archive.writestr(entry, original.read(entry) if data is None else data)

        with ZipFile(updated) as archive:
            if archive.testzip() is not None or archive.namelist() != entries:
                raise RuntimeError("The patched YASB archive failed its integrity check.")
            changed = {entry.filename for entry in archive.infolist() if entry.CRC != checksums[entry.filename]}
            if not changed.issubset(replacements) or any(
                archive.read(name) != payload for name, payload in replacements.items()
            ):
                raise RuntimeError("Unexpected files changed in the YASB archive.")

        if source_zip is not None:
            slot = library.parent.parent / "core/qml/Yasb/Bar/WidgetSlot.qml"
            instrument_slot(slot)
        os.replace(updated, library)


if __name__ == "__main__":
    patch_library(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), Path(sys.argv[3]) if len(sys.argv) > 3 else None)

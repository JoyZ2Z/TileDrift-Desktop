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


def deferred_sources(source_zip: Path):
    with source_zip.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != SOURCE_SHA256:
            raise ValueError("Unrecognized YASB source archive")
    with ZipFile(source_zip) as source:
        prefix = "yasb-6c57d5f04035bdf2ca7da714ce5ff43fac276882/src/core/services/"
        for target, modules in DEFER.items():
            text = source.read(prefix + target + ".py").decode("utf-8")
            for module in modules:
                line = f"\nfrom {module} import "
                if text.count(line) != 1:
                    raise ValueError(f"Import changed in {target}: {module}")
                text = text.replace(line, f"\nlazy from {module} import ")
            yield "services/" + target, text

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
                        bar.workspacePan.emit(msg.wParam & 65535, msg.lParam)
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
        yield "bar/window", window.replace(signal, signal + """
    workspacePan = pyqtSignal(int, int)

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

        os.replace(updated, library)


if __name__ == "__main__":
    patch_library(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), Path(sys.argv[3]) if len(sys.argv) > 3 else None)

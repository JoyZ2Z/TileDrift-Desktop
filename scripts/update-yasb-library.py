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
        appbar = source.read(bar + "appbar.py").decode("utf-8")
        window = source.read(bar + "window.py").decode("utf-8")
        marker = 'WM_TASKBARCREATED = RegisterWindowMessage("TaskbarCreated")'
        branch = "                if msg.message == WM_TASKBARCREATED:"
        signal = "    cli_requested = pyqtSignal(str, str)"
        if appbar.count(marker) != 1 or appbar.count(branch) != 1 or window.count(signal) != 1:
            raise ValueError("Unexpected YASB appbar event contract")
        appbar = appbar.replace(marker, marker + '\nWM_PAN = RegisterWindowMessage("CosmicBar.WorkspacePan.v1")')
        appbar = appbar.replace(branch, """                if WM_PAN and msg.message == WM_PAN:
                    bar = self._bars.get(msg.hwnd)
                    if bar is not None and 0 <= msg.wParam <= 65535 and 0 <= msg.lParam <= 10002:
                        bar.workspacePan.emit(msg.wParam, msg.lParam)
                elif msg.message == WM_TASKBARCREATED:""")
        yield "bar/appbar", appbar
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

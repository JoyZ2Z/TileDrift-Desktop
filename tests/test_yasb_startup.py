"""Run with the build venv, -I -B and the patched library. No windows, hooks, or input."""
from pathlib import Path
import sys
from types import SimpleNamespace
from unittest.mock import patch


def check(archive: Path) -> None:
    sys.path.append(str(archive))
    from core.services.taskbar import window_manager as wm

    assert str(archive) in wm.__file__
    # 1-3 visible (ordinary, minimized, cloaked), 4 hidden, 5-6 UWP,
    # 7 an error inspecting a hidden class, 8 an error checking visibility.
    def visible(hwnd):
        if hwnd == 8:
            raise OSError("transient")
        return hwnd in (1, 2, 3)

    def window_class(hwnd):
        if hwnd == 7:
            raise OSError("transient")
        return {5: "ApplicationFrameWindow", 6: "Windows.UI.Core.CoreWindow"}.get(hwnd, "Example")

    def enumerate_windows(callback, data):
        for handle in range(1, 9):
            assert callback(handle, data)

    called = []
    instance = SimpleNamespace(_add_window=called.append, _windows={})
    with patch.multiple(wm, EnumWindows=enumerate_windows, WNDENUMPROC=lambda fn: fn,
                        GetForegroundWindow=lambda: 0, IsWindowVisible=visible, GetClassName=window_class):
        wm.TaskbarWindowManager._enumerate_existing_windows(instance)
    assert called == [1, 2, 3, 5, 6, 7, 8], called
    print("PASS: initial candidates, UWP rechecks and transient failures")


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve())

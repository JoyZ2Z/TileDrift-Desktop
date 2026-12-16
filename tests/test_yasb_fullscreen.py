"""Run against the frozen library. No visible window or real Z-order writes."""
import ctypes
import os
import sys
from pathlib import Path
from unittest.mock import patch

os.environ["QT_QPA_PLATFORM"] = "offscreen"
from PyQt6.QtCore import pyqtSignal
from PyQt6.QtGui import QGuiApplication
from PyQt6.QtQuick import QQuickWindow
from PyQt6.QtTest import QTest


def run(archive):
    app = QGuiApplication([])
    sys.path.append(str(archive))
    from core.bar import appbar
    assert str(archive) in appbar.__file__
    class Host(QQuickWindow):
        workspacePan = pyqtSignal(int, int)

    bar = Host()
    routes = []
    bar.workspacePan.connect(lambda route, value: routes.append((route, value)))
    bar.hide_on_fullscreen = True
    levels = []
    with patch.object(appbar, "SetWindowPos", lambda h, level, *rest: levels.append(level)), \
         patch.object(appbar, "_screen_covered", return_value=False) as state:
        router = appbar.AppBarManager()
        router.register_bar(88, bar)
        guard = router._fades[88]

        def deliver(route, flags, value):
            # Use the installed native filter without posting to a real HWND.
            msg = appbar.MSG()
            msg.hwnd, msg.message = 88, appbar.WM_PAN
            msg.wParam, msg.lParam = (flags << 16) | route, value
            router.nativeEventFilter(b"windows_generic_MSG", ctypes.addressof(msg))
            assert routes.pop() == (route, value)

        guard.pan(2, 0)
        guard.pan(2, 5000)
        assert abs(bar.opacity() - .5) < .01
        guard.shell(True)
        guard.pan(2, 3500)
        assert .5 < bar.opacity() < 1.
        guard.pan(2, 10002)
        QTest.qWait(190)
        assert bar.opacity() == 1 and guard.front
        state.return_value = True
        guard.pan(2, 0)
        guard.pan(2, 5400)
        guard.pan(2, 10001)
        QTest.qWait(170)
        assert bar.opacity() == 0 and not guard.front
        levels.clear()
        for t in (0, 1200, 5000, 7000, 9900, 10000, 10001):
            guard.pan(3, t)
            guard.shell(False)
            guard.activated()
            assert bar.opacity() == 0
        QTest.qWait(190)
        assert appbar.HWND_TOPMOST not in levels and not guard.front and bar.opacity() == 0
        guard.shell(False)
        QTest.qWait(150)
        assert bar.opacity() == 0
        # Leaving fullscreen must not let an early shell exit reveal the bar.
        # Pause on the first sliver of the swipe past the shell/activation timers.
        state.return_value = False
        deliver(1, 1, 0)
        guard.shell(False)
        guard.activated()
        deliver(1, 1, 100)
        QTest.qWait(170)
        assert bar.opacity() == 0 and not guard.front
        samples = []
        for t in (1000, 2500, 5000, 7500, 9000):
            deliver(1, 1, t)
            samples.append(bar.opacity())
        assert 0 < samples[0] < .05
        assert all(a < b for a, b in zip(samples, samples[1:]))
        assert .95 < samples[-1] < 1
        deliver(1, 1, 5000)
        assert abs(bar.opacity() - .5) < .01 and guard.front
        state.return_value = True
        deliver(1, 1, 10002)
        QTest.qWait(175)
        assert bar.opacity() == 0 and not guard.front
        state.return_value = False
        guard.shell(False)
        QTest.qWait(50)
        assert 0 < bar.opacity() < 1
        QTest.qWait(125)
        assert bar.opacity() == 1 and guard.front
        state.return_value = True
        guard.shell(True)
        QTest.qWait(150)
        assert bar.opacity() == 0 and not guard.front
        state.return_value = False
        guard.activated()
        QTest.qWait(210)
        assert bar.opacity() == 1 and guard.front
        # No ABN notification after a task switch.
        state.return_value = True
        guard.activated()
        QTest.qWait(210)
        assert bar.opacity() == 0 and not guard.front
        # Non-adjacent numeric jumps carry opacity without predicting a neighbour.
        for flags, halfway in ((3, 0.), (1, .5)):
            deliver(0xffff, flags, 0)
            deliver(0xffff, flags, 5000)
            assert abs(bar.opacity() - halfway) < .01
            deliver(0xffff, flags, 10002)
            QTest.qWait(175)
            assert bar.opacity() == 0 and not guard.front
        router.unregister_bar(88)
        assert not router._fades and not guard.check.isActive() and not bar.isVisible()
    print("PASS pan direction, native routes, cancellation, fullscreen pair, stale shell, fallback, fade, teardown")


if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve())

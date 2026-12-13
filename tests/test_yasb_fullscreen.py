"""Run against the frozen library. No visible window or real Z-order writes."""
import os
import sys
from pathlib import Path
from unittest.mock import patch

os.environ["QT_QPA_PLATFORM"] = "offscreen"
from PyQt6.QtGui import QGuiApplication
from PyQt6.QtQuick import QQuickWindow
from PyQt6.QtTest import QTest


def run(archive):
    app = QGuiApplication([])
    sys.path.append(str(archive))
    from core.bar import appbar
    assert str(archive) in appbar.__file__
    bar = QQuickWindow()
    bar.hide_on_fullscreen = True
    levels = []
    with patch.object(appbar, "SetWindowPos", lambda h, level, *rest: levels.append(level)), \
         patch.object(appbar, "_screen_covered", return_value=False) as state:
        router = appbar.AppBarManager()
        router.register_bar(88, bar)
        guard = router._fades[88]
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
        guard.pan(1, 0)
        guard.pan(1, 5000)
        assert abs(bar.opacity() - .5) < .01 and guard.front
        guard.pan(1, 10002)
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
        router.unregister_bar(88)
        assert not router._fades and not guard.check.isActive() and not bar.isVisible()
    print("PASS pan direction, cancellation, fullscreen pair, stale shell, fallback, fade, teardown")


if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve())

"""Offscreen bar events and mocked shell surfaces. No input is sent."""
import os
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

os.environ["QT_QPA_PLATFORM"] = "offscreen"
from PyQt6.QtCore import QPointF, QUrl, pyqtSignal, pyqtSlot
from PyQt6.QtGui import QGuiApplication
from PyQt6.QtQml import QQmlComponent, QQmlEngine
from PyQt6.QtQuick import QQuickWindow


def run(archive, qml):
    app = QGuiApplication([])
    sys.path.append(str(archive))
    from core.bar.window import BarWindow
    from core.utils.win32.bindings import user32
    from core.utils.win32 import utils

    called = []
    host = SimpleNamespace(toggleQuickSettings=lambda: called.append(1))

    def check(expected=False, name="ShellHost.exe", title="快速设置",
              kind="ControlCenterWindow", visible=True, cloaked=False, focus=(42, 42)):
        called.clear()
        with patch.object(user32, "GetForegroundWindow", side_effect=focus), \
             patch.object(user32, "GetClassName", return_value=kind), \
             patch.object(user32, "InternalGetWindowText", return_value=title), \
             patch.object(user32, "IsWindowVisible", return_value=visible), \
             patch.object(utils, "is_window_cloaked", return_value=cloaked), \
             patch.object(utils, "get_process_info", return_value={"name": name}):
            BarWindow.dismissQuickSettings(host)
        assert len(called) == int(expected), (name, title, kind, focus)

    check(True)
    check(True, title="Quick settings")
    check(True, title="快速設定")
    check(focus=(0,))
    check(focus=(42, 91))
    check(kind="Chrome_WidgetWin_1")
    check(title="Notification Center")
    check(title="")
    check(visible=False)
    check(cloaked=True)
    check(name=None)
    check(name="other.exe")

    class Bar(QQuickWindow):
        pressed = pyqtSignal(QPointF)

        @pyqtSlot()
        def dismissQuickSettings(self):
            called.append("outside")

    engine = QQmlEngine()
    text = qml.read_text("utf-8-sig")
    piece = text[text.index("    Connections {"):text.index("    secondaryDown:")]
    src = "import QtQuick\nItem {id: button; width: 26; height: 34\n" + piece + "\n}"
    component = QQmlComponent(engine)
    component.setData(src.encode(), QUrl())
    assert component.isReady(), component.errorString()
    window = Bar()
    root = component.create()
    root.setX(920)
    root.setParentItem(window.contentItem())
    for x, expected in ((932, 0), (920, 0), (945, 0), (919, 1), (946, 1), (0, 1)):
        called.clear()
        window.pressed.emit(QPointF(x, 16))
        assert len(called) == expected, (x, called)
    root.setParentItem(None)
    called.clear()
    window.pressed.emit(QPointF(0, 16))
    assert not called and not window.isVisible()
    print("PASS shell guard, focus race, gear exclusion, outside, detach")


if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve(), Path(sys.argv[2]) if len(sys.argv) > 2 else
        Path(__file__).resolve().parents[1] / "templates/yasb/widgets/QuickSettings/QuickSettings.qml")

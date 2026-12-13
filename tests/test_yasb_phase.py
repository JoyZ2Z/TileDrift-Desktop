"""Check YASB cold bar loading offscreen with the pinned build venv, -I -B."""
import os
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
import json

os.environ["QT_QPA_PLATFORM"] = "offscreen"
from PyQt6.QtCore import QObject, QTimer, QUrl, qInstallMessageHandler
from PyQt6.QtGui import QGuiApplication
from PyQt6.QtQml import QQmlComponent, QQmlEngine
from PyQt6.QtTest import QTest


def timers():
    from core.services.taskbar import window_manager as wm
    warnings = []
    handler = qInstallMessageHandler(lambda _, ctx, text: warnings.append(text))
    seen, uwp, checks = [], [], []
    class Fake(QObject):
        _windows = {}
        _initialized = True
        _pending_updates = {}
        _update_window = staticmethod(seen.append)
        _delayed_uwp_check = staticmethod(uwp.append)
    class Window:
        class_name = "ApplicationFrameWindow"
        def __init__(self, hwnd):
            checks.append(hwnd)
        def is_taskbar_window(self):
            return False
    obj = Fake()
    manager = wm.TaskbarWindowManager
    try:
        with patch.multiple(wm, ApplicationWindow=Window, IsWindow=lambda h: True):
            for h in range(90):
                manager._add_window(obj, h)
                manager._try_add_window_delayed(obj, h)
                for _ in range(3):
                    manager._debounce_update(obj, h)
            QTest.qWait(850)
    finally:
        qInstallMessageHandler(handler)
    leftover = len(obj.findChildren(QTimer))
    print("callbacks", len(seen), len(uwp), len(checks), "timers remaining", leftover, "warnings",len(warnings),warnings[:1])
    assert sorted(seen) == sorted(uwp) == list(range(90)) and len(checks) == 180
    assert not obj._pending_updates and not leftover and not warnings


def layout(slot):
    with TemporaryDirectory() as directory:
        root = Path(directory)
        module = root / "Yasb/Bar"
        module.mkdir(parents=True)
        (module / "WidgetSlot.qml").write_bytes(slot.read_bytes())
        (module / "qmldir").write_text("module Yasb.Bar\nBarBase 1.0 BarBase.qml\nWidgetSlot 1.0 WidgetSlot.qml\n")
        (module / "BarBase.qml").write_text("import QtQuick\nItem {property var context;property bool vertical:false;property int spacing:2;function addSlot(s){} }")
        widget = root / "Small.qml"
        widget.write_text("import QtQuick\nItem {required property var bar; implicitWidth:30; implicitHeight:24}")
        url = QUrl.fromLocalFile(str(widget)).toString()
        engine = QQmlEngine()
        engine.addImportPath(str(root))
        for reload, error in [(False, False), (True, False), (False, True)]:
            widgets = {"test":[{"name":"First","url":url},{"name":"Later","url":url + (".missing" if error else "")}]}
            data = """import QtQuick
import Yasb.Bar
BarBase {
    id: base
    property var startupWidths: ({Later:30})
    width:600; height:34
    property int pending: 0
    property int completed: 0
    property bool ready: %s
    function measure(){cell.content.forceLayout();return cell.contentLength}
    context:QtObject {
        property bool extrasReady:base.ready
        property var widgets:(%s)
        function reserveWidget(){base.pending++}
        function finishWidget(){base.pending--; base.completed++}
    }
    WidgetSlot {id:cell; name:"test"; anchors.fill:parent}
}""" % (json.dumps(reload),json.dumps(widgets))
            comp = QQmlComponent(engine)
            comp.setData(data.encode(),QUrl.fromLocalFile(str(root / "main.qml")))
            obj = comp.create()
            assert obj, comp.errorString()
            def state():
                return obj.property("pending"), obj.property("completed"), obj.measure()
            QTest.qWait(25)
            assert state() == ((0,0,62) if reload else (1,0,62)),state()
            obj.setProperty("ready",True)
            QTest.qWait(180)
            assert state() == (0,0 if reload else 1,30 if error else 62),state()
            obj.deleteLater()
            QTest.qWait(10)
        print("PASS first frame, reload, error path")
        del comp, engine


def watch():
    from core.app import watcher
    from watchdog.observers import winapi
    from types import SimpleNamespace
    from threading import Event
    import time
    with TemporaryDirectory() as d:
        root = Path(d)
        q = root/"widget.qml"
        q.write_text("initial")
        config = root/"config.yaml"
        config.write_text("initial")
        qml, cfg = Event(), Event()
        manager = SimpleNamespace(qml_folders=lambda: set(),
                    config_modified=SimpleNamespace(emit=cfg.set),
                    qml_changed=SimpleNamespace(emit=lambda path:qml.set()))
        flags = winapi.WATCHDOG_FILE_NOTIFY_FLAGS
        try:
            with patch.multiple(watcher, get_config_dir=lambda:d, get_config_path=lambda:str(config)):
                observer = watcher.create_observer(manager)
                assert not winapi.WATCHDOG_FILE_NOTIFY_FLAGS & winapi.FILE_NOTIFY_CHANGE_LAST_ACCESS
                assert winapi.WATCHDOG_FILE_NOTIFY_FLAGS & winapi.FILE_NOTIFY_CHANGE_LAST_WRITE
                observer.start()
                try:
                    time.sleep(.12)
                    q.read_text()
                    assert not qml.wait(.12)
                    q.write_text("changed file")
                    config.write_text("changed config")
                    assert qml.wait(2) and cfg.wait(2)
                finally:
                    observer.stop()
                    observer.join(2)
                    assert not observer.is_alive()
        finally:
            winapi.WATCHDOG_FILE_NOTIFY_FLAGS = flags
    print("PASS file access ignored, QML and config changes delivered, watcher exited")




if __name__ == "__main__":
    archive = Path(sys.argv[1]).resolve()
    sys.path.append(str(archive))
    app = QGuiApplication([])
    if "--timers-only" not in sys.argv:
        watch()
        layout(archive.parents[1] / "core/qml/Yasb/Bar/WidgetSlot.qml")
    timers()

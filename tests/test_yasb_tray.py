"""Replay tray updates against a frozen YASB library. No Explorer hook or real clicks."""
from pathlib import Path
import sys


def check(archive: Path):
    sys.path.append(str(archive))
    from PyQt6.QtCore import QCoreApplication, QObject, QEventLoop, QTimer, Qt
    from PyQt6.QtGui import QImage
    from core.services.systray import systray as s, model
    from core.utils.win32.constants import NIM_ADD, NIM_MODIFY

    assert str(archive) in s.__file__ and str(archive) in model.__file__
    app = QCoreApplication([])
    # Skip the native tray listener. Drive its normal receiver and publish real model rows.
    tray = s.SystrayIcons.__new__(s.SystrayIcons)
    QObject.__init__(tray)
    tray._icons = []
    rows = model.SystrayModel()
    rows._start_timer.stop()
    app.aboutToQuit.disconnect(rows._save_state)
    rows._tray = tray
    rows.change_setting("moreProcesses", ["Ditto"])
    tray.iconChanged.connect(rows._on_icon_changed)
    tray.iconRemoved.connect(rows._on_icon_removed)
    live = {11, 12, 13, 14}
    s.IsWindow = live.__contains__
    clicks = []
    rows._watch_menu_of = lambda icon: None
    s.TrayIcon.send_click = lambda self, button: clicks.append((self.data.hWnd, button.value))
    s.TrayIcon.send_double_click = lambda self: clicks.append((self.data.hWnd, 2))

    def image(pixel):
        result = QImage(32, 32, QImage.Format.Format_ARGB32)
        result.fill(pixel)
        return result

    def publish():
        rows._publish()
        return [r["iconId"] for r in rows._popup_icons.icons]

    def data(n, name, image=None, msg=NIM_MODIFY, flags=s.NIF_ICON, **kw):
        return s.IconData(message_type=msg, hWnd=n, uID=1, exe=name, exe_path=name+".exe",
                          uFlags=flags, icon_image=image, **kw)

    def wait():
        loop = QEventLoop()
        QTimer.singleShot(1150, loop.quit)
        loop.exec()

    emit = tray._on_icon_modified
    green, blank = image(0xff25ce50), image(0)
    for n, name in enumerate(("Editor", "Weixin", "Other", "Ditto"), 11):
        emit(data(n, name, green, NIM_ADD))
    order = publish()
    assert len(order) == 3 and rows._more_icons.count == 1
    wx = order[1]
    # Count any transient row removal, even if a later frame fixes it.
    removed = []
    rows._popup_icons.rowsRemoved.connect(lambda *args: removed.append(True))
    bad = set()
    for kind in ("missing", "transparent", "hide", "delete"):
        for _ in range(25):
            if kind == "delete":
                tray._on_icon_deleted(data(12, "Weixin"))
            elif kind == "hide":
                emit(data(12, "Weixin", flags=s.NIF_STATE, dwStateMask=s.NIS_HIDDEN, dwState=s.NIS_HIDDEN))
            else:
                emit(data(12, "", None if kind == "missing" else blank, flags=s.NIF_ICON | s.NIF_TIP, szTip="new"))
            if publish() != order or wx not in s._images or s._images[wx].pixel(1, 1) != green.pixel(1, 1):
                bad.add(kind)
            if kind in ("missing", "transparent"):
                assert tray.find(None, 12, 1).tip == "new"
            rows.click(wx, 1)
            rows.click(wx, 2)
            rows.doubleClick(wx)
            emit(data(12, "Weixin", green, NIM_ADD if kind == "delete" else NIM_MODIFY,
                      flags=s.NIF_ICON | s.NIF_STATE, dwStateMask=s.NIS_HIDDEN))
            publish()
    print("unstable cases:", sorted(bad), "row removals:", len(removed), "clicks routed:", len(clicks))
    assert not bad and not removed and clicks == [(12, 1), (12, 2), (12, 2)] * 100
    wait()
    assert publish() == order
    blue = image(0xff0055ff)
    emit(data(12, "Weixin", blue))
    assert publish() == order and s._images[wx].pixel(1, 1) == blue.pixel(1, 1)
    emit(data(13, "Other", None))
    assert publish() == order[:2]
    emit(data(12, "Weixin", flags=s.NIF_STATE, dwStateMask=s.NIS_HIDDEN, dwState=s.NIS_HIDDEN))
    wait()
    assert publish() == order[:1]
    emit(data(12, "Weixin", flags=s.NIF_STATE, dwStateMask=s.NIS_HIDDEN))
    assert publish() == order[:2]
    tray._on_icon_deleted(data(12, "Weixin"))
    wait()
    assert publish() == order[:1] and wx not in s._images
    emit(data(12, "WeChat", green, NIM_ADD))
    live.remove(12)
    tray._check_icons()
    assert publish() == order[:1] and tray.find(None, 12, 1) is None
    print("PASS live bitmap, tooltip, actual hide/delete, stale handle, other apps and More")


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve())

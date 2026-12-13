"""Offscreen tests for the active Cosmic bar, with the YASB build venv."""
import os
import sys
from pathlib import Path

os.environ["QT_QPA_PLATFORM"] = "offscreen"
os.environ["QT_QUICK_BACKEND"] = "software"
from PyQt6.QtCore import QUrl
from PyQt6.QtGui import QGuiApplication
from PyQt6.QtQml import QQmlComponent, QQmlEngine
from PyQt6.QtTest import QTest


def check(profile: Path) -> None:
    """Use real feedback bindings without loading any OS integration."""
    app = QGuiApplication([])
    engine = QQmlEngine()
    component = QQmlComponent(engine)
    component.setData(b"""
import QtQuick
import "shared"
Item {
    id: sample
    property bool over: false
    property bool down: false
    property real span: 16
    readonly property bool moves: bg.motion
    readonly property real xRatio: bg.zoomFor(span)
    readonly property real yRatio: bg.zoomY
    readonly property real level: bg.pressure
    CosmicFeedback {
        id: bg
        hot: sample.over
        held: sample.down
        tint: "white"
    }
}
""", QUrl.fromLocalFile(str(profile / "feedback-test.qml")))
    assert component.isReady(), component.errorString()
    root = component.create()
    assert root
    root.setProperty("over", True)
    QTest.qWait(150)
    for span in (16, 27, 45, 72, 110, 180):
        root.setProperty("span", span)
        x, y = root.property("xRatio"), root.property("yRatio")
        root.setProperty("down", True)
        dx = span * (x - root.property("xRatio"))
        dy = y - root.property("yRatio")
        if root.property("moves"):
            assert abs(dx - min(1.5, 0.05 * span)) < 1e-5, (span, dx)
            assert abs(dy - 0.05) < 1e-5, (span, dy)
        else:
            assert dx == dy == 0
        root.setProperty("down", False)
        QTest.qWait(175)
    for _ in range(4):
        root.setProperty("down", True)
        assert root.property("level") == 1
        root.setProperty("down", False)
        QTest.qWait(16)
    QTest.qWait(180)
    assert root.property("level") == 0
    root.setProperty("down", True)
    root.setProperty("down", False)
    root.setProperty("visible", False)
    root.setProperty("visible", True)
    assert root.property("level") == 0
    root.setProperty("over", False)
    QTest.qWait(155)
    assert root.property("xRatio") == root.property("yRatio") == 1

    def widget(name: str) -> str:
        return (profile / "widgets" / name / (name + ".qml")).read_text("utf-8-sig")

    for name in ("KomoLayout", "KomoControl", "KomoStack", "QuickSettings"):
        text = widget(name)
        assert "CosmicButton {" in text and "CosmicIconMotion" not in text, name
    for name in ("Clock", "Media", "Systray", "PowerMenu", "Battery", "Cpu", "Memory"):
        text = widget(name)
        assert "CosmicFeedback {" in text and "CosmicIconMotion" not in text, name
        assert "zoomFor(" in text, name
    for name in ("Taskbar", "PinnedApps"):
        assert "CosmicIconMotion {" in widget(name), name
    print("PASS Cosmic controls, travel bounds, re-press, interruption and app icon roles")


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve() if len(sys.argv) > 1
          else Path(__file__).resolve().parents[1] / "templates/yasb")

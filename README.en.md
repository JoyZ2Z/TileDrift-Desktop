# Komorebi + YASB · A scrolling desktop for Windows 11

[简体中文](README.md) · **English**

[![Watch the 60-second desktop demo. Swipe across six columns while the top bar tracks the two in view.](docs/media/scrolling.webp)](https://cdn.jsdelivr.net/gh/JoyZ2Z/komorebi-yasb-desktop@main/docs/media/showcase-v3.mp4)

**[▶ Watch the 60-second demo](https://cdn.jsdelivr.net/gh/JoyZ2Z/komorebi-yasb-desktop@main/docs/media/showcase-v3.mp4)** · [Download MP4 · 9.2 MB](https://github.com/JoyZ2Z/komorebi-yasb-desktop/raw/refs/heads/main/docs/media/showcase-v3.mp4) · [Chinese subtitles](docs/media/showcase-v3.zh-CN.srt)

Keep your terminal, editor and browser side by side on a horizontal strip. Swipe with three fingers to bring the next pair into view. To read documentation while you work, split a column between the docs and the terminal, leaving the editor at full height.

[Install](#install) · [Controls](#controls) · [Customize](#customize) · [Verify and restore](#verify-and-restore) · [Detailed guide in Chinese](docs/guide.md)

## Install

You need **Windows 11 x64**, Git and an internet connection for the first build. Run these commands from a regular user terminal. The build tools may prompt for administrator approval.

```powershell
git clone https://github.com/JoyZ2Z/komorebi-yasb-desktop.git
cd komorebi-yasb-desktop
.\setup.cmd
```

Setup builds this fork of Komorebi, configures YASB and whkd, registers two sign-in tasks and updates the current user's touchpad gestures. It needs a new directory and defaults to `%LOCALAPPDATA%\KomoDesk`.

- **Preview first.** Replace the last command with `.\setup.cmd -PrepareOnly -Root C:\Temp\KomoDesk-preview` to prepare the profiles and shortcuts without starting the desktop or registering tasks.
- **Touchpad.** Continuous three-finger gestures require a Windows Precision Touchpad. If Windows still handles the old gestures, sign out and back in.
- **Keyboard and mouse.** Install AutoHotkey v2 separately for Left Win, Alt+Z and Alt+drag. The script takes over a tap of Left Win and the Win+1 and Win+2 shortcuts. Use Ctrl+Esc or Right Win for Start.

Workspace I uses Scrolling. A single column fills the available width. With two or more columns, the default view shows two side by side. The other workspaces start in Vertical Stack. To use BSP or put the main window on the right as in the demo, edit the [layout template](templates/komorebi/komorebi.json) before installation.

## Controls

| Action | Gesture or shortcut |
| --- | --- |
| Pan across columns | Three-finger horizontal swipe or Alt+Ctrl+←/→ |
| Switch workspaces | Three-finger vertical swipe, Alt+Ctrl+W/S or Alt+number |
| Focus a neighbor | Alt+W/A/S/D |
| Move a window or column | Alt+Shift+W/A/S/D or four-finger horizontal swipe to swap columns |
| Join the column on the left / split out | Alt+Shift+← / Alt+Shift+G |
| Resize a column / toggle full width | Left Alt + left-button drag / Alt+F |
| Minimize and restore the same window | Alt+Z |
| Minimize only | Alt+M |
| Toggle floating and remember the preference | Alt+T |
| Toggle floating for this window only | Alt+Shift+T |
| Toggle floating for new windows in this workspace | Alt+Ctrl+T |
| Toggle Monocle | Alt+Shift+F |
| Focus the nearest empty workspace | Alt+N |
| Send a window to the nearest empty workspace | Alt+Shift+N |
| Show whkd bindings | Alt+I or [whkdrc](templates/komorebi/whkdrc) |

**The top bar** groups tiles, workspace floats and Scratchpad windows from left to right. Click a dimmed icon to restore a minimized window. Alt+Tab brings an offscreen column into view or switches to the selected window's workspace.

**Workspace floats** stay on their own workspace. **Scratchpad** windows can travel with you. Win+1 adds the focused window. Tap Left Win to hide or recall it. Hold Win and press the key below Esc to cycle through members. Win+2 returns the focused member to the current workspace. WeChat and LX Music join automatically when launched.

## Customize

Open PowerShell 7 in the installed directory to change your desktop. The copy in the repository edits the installation templates by default.

```powershell
Set-Location "$env:LOCALAPPDATA\KomoDesk"
.\komodesk.ps1 doctor
.\komodesk.ps1 keys Alt+Q Alt+B
.\komodesk.ps1 motion
.\komodesk.ps1 pad
```

The key change above is a preview. Add `-Apply` to write it, then use Alt+O to reload whkd. Use Alt+Shift+O after editing the Komorebi configuration. See the [command examples](docs/guide.md#自定义设置) for motion, spacing, rules and undo.

## Verify and restore

Run these scripts from the repository root in PowerShell 7. Add `-Root <install-directory>` for a custom installation.

| Task | Command |
| --- | --- |
| Verify installed files without changing them | `.\Restore-Startup.ps1 -VerifyOnly` |
| Restore sign-in tasks and touchpad mappings | `.\Restore-Startup.ps1` |
| Stop this desktop, remove its sign-in tasks and restore previous gestures while keeping installed files | `.\Remove-Startup.ps1` |

Back up `profiles` before upgrading. On a new PC, clone the repository and run `setup.cmd`. The restore script needs an existing installation.

[Build and recovery details](docs/guide.md#检查与恢复) · [Offline tests](docs/guide.md#稳定性和验证) · [Upstream versions and licenses](docs/guide.md#上游版本与许可)

# TileDrift Desktop · Gesture-driven tiling for Windows 11

[简体中文](README.zh-CN.md) · **English**

An independent project built on a customized [Komorebi](https://github.com/LGUG2Z/komorebi) and [YASB](https://github.com/amnweb/yasb). Swipe across windows, switch workspaces vertically and tap Left Win to summon your scratchpad.

[![Watch the 60-second desktop demo. Swipe across six columns while the top bar tracks the two in view.](docs/media/scrolling.webp)](https://cdn.jsdelivr.net/gh/JoyZ2Z/TileDrift-Desktop@main/docs/media/showcase-v3.mp4)

**[▶ Watch the 60-second demo](https://cdn.jsdelivr.net/gh/JoyZ2Z/TileDrift-Desktop@main/docs/media/showcase-v3.mp4)** · [Download MP4 · 9.2 MB](https://github.com/JoyZ2Z/TileDrift-Desktop/raw/refs/heads/main/docs/media/showcase-v3.mp4) · [Chinese subtitles](docs/media/showcase-v3.zh-CN.srt)

Keep your terminal, editor and browser side by side on a horizontal strip. Swipe with three fingers to bring the next pair into view. To read documentation while you work, split a column between the docs and the terminal, leaving the editor at full height.

[Install](#install) · [Controls](#controls) · [Customize](#customize) · [Verify and restore](#verify-and-restore) · [User guide](docs/guide.md)

## Install

[Setup guide and ZIP download](docs/install.md#windows-installation) · [Agent runbook](docs/install.md#agent-runbook)

You need **Windows 11 x64**, Git and an internet connection for the first build. Run these commands from a regular user terminal. The build tools may prompt for administrator approval.

```powershell
git clone https://github.com/JoyZ2Z/TileDrift-Desktop.git tiledrift-desktop
cd tiledrift-desktop
.\setup.cmd -Check
```

If preflight passes, run `.\setup.cmd` to install. Resolve any BLOCKED messages first.

Setup builds this fork of Komorebi, configures YASB and whkd, registers two sign-in tasks and updates the current user's touchpad gestures. It needs a new directory and defaults to `%LOCALAPPDATA%\KomoDesk`.

- **Preview first.** Run `.\setup.cmd -PrepareOnly -Root C:\Temp\KomoDesk-preview` to prepare the profiles and shortcuts without starting the desktop or registering tasks.
- **Touchpad.** Continuous three-finger gestures require a Windows Precision Touchpad. If Windows still handles the old gestures, sign out and back in.
- **Keyboard and mouse.** Install AutoHotkey v2 separately for Scratchpad shortcuts, Alt+Z, Alt+Shift+Z and Alt+drag. The script handles a tap of Left Win, Win+1, Win+2 and Win with the key to the left of 1. Use Ctrl+Esc or Right Win for Start.

Workspace I uses Scrolling. When only one tiled window remains, it fills the workspace while keeping the bar and gaps. Its previous column width returns when you open or restore another tile. Floating windows and Scratchpad members do not count. The default view shows two columns side by side. The other workspaces start in Vertical Stack. To use BSP or put the main window on the right as in the demo, edit the [layout template](templates/komorebi/komorebi.json) before installation.

## Controls

| Action | Gesture or shortcut |
| --- | --- |
| Pan across columns | Three-finger horizontal swipe, Alt+A/D or Alt+Ctrl+←/→ |
| Switch workspaces | Three-finger vertical swipe, Alt+W/S or Alt+number |
| Focus a neighbor | Alt+Ctrl+W/A/S/D |
| Move a window or column | Alt+Shift+W/A/S/D or four-finger horizontal swipe to swap columns |
| Join the column on the left / split out | Alt+Shift+← / Alt+Shift+G |
| Resize a column / toggle full width | Left Alt + left-button drag / Alt+F |
| Minimize the current window. Repeat without another action to restore it | Alt+Z |
| Restore all minimized windows here, or minimize all if none are minimized | Alt+Shift+Z |
| Hide or recall Scratchpad | Tap Left Win |
| Add and remember / remove and forget | Win+1 / Win+2 |
| Switch between the last two members / browse all | Tap Win+<kbd>&#96;</kbd> and release Win / hold Win and tap <kbd>&#96;</kbd> repeatedly (key left of 1) |
| Minimize only | Alt+M |
| Toggle floating and remember the preference | Alt+T |
| Toggle floating for this window only | Alt+Shift+T |
| Toggle floating for new windows in this workspace | Alt+Ctrl+T |
| Toggle Monocle | Alt+Shift+F |
| Focus the nearest empty workspace | Alt+N |
| Send a window to the nearest empty workspace | Alt+Shift+N |
| Toggle the large-print whkd shortcut guide | Alt+I or [whkdrc](templates/komorebi/whkdrc) |

**Resizing in Scrolling.** Drag a side border, or hold Left Alt and drag horizontally with the left mouse button from the left or right third of a window. Both methods keep the pointer in place and use the same snap points. The border turns green while the window snaps to one third, half, two thirds or full workspace width. Keep dragging to ease out of the snap. Releasing or cancelling restores the original border color. Starting on a stop allows immediate fine control. Full width keeps the top bar and gaps.

At the start of each drag, Komorebi checks the minimum widths of the windows sharing the column and skips stops that are too narrow. An app that needs more than a third of the screen can still snap to half width or wider.

Drag outward to widen and inward to narrow, whether you grab a border or use Left Alt. If you grab the side flush with the screen, that edge stays fixed and the opposite edge moves. For example, dragging left from the right edge narrows the window. When narrowing a middle column would expose empty space, the viewport shifts to keep the strip aligned without resizing its neighbors. If the whole strip is narrower than the workspace, the remaining space stays on the opposite side.

**The top bar** groups tiles, workspace floats and Scratchpad windows from left to right. Click a dimmed icon to restore a minimized window. Alt+Tab brings an offscreen column into view or switches to the selected window's workspace.

**Workspace floats** stay on their own workspace. **Scratchpad** windows can travel with you. Press **Win+1** to add the focused main window and remember it for future launches. Press **Win+2** to remove it and forget the saved rule. Both actions keep the window visible and focused. A float keeps its size and position. A tile becomes a float and returns to its previous layout slot when possible.

**Switch by recency.** Suppose you used a music player, then a file manager, then WeChat. Press Win+<kbd>&#96;</kbd> and release Win to return to the file manager. Repeat to return to WeChat. To go straight from WeChat to the player, hold Win, tap <kbd>&#96;</kbd> twice and release Win. The next Win+<kbd>&#96;</kbd> takes you back to WeChat.

Icons stay in the order you added them. Only the newly shown icon bounces. Scratchpad checks that the incoming window is visible before hiding the previous one. It skips unavailable members. Scratchpad temporarily disables Windows transitions for the window being shown or hidden. Apps may still draw their own animations.

WeChat and LX Music join Scratchpad on launch. Multiple floats can stay visible together. Returning to a tile minimizes the workspace’s regular floats together and hides Scratchpad. [Always-on-top mode](docs/guide.md#floating-windows-and-scratchpad) is experimental and off by default.

## Customize

Open PowerShell 7 in the installed directory to change your desktop. The copy in the repository edits the installation templates by default.

```powershell
Set-Location "$env:LOCALAPPDATA\KomoDesk"
.\komodesk.ps1 doctor
.\komodesk.ps1 keys Alt+Q Alt+B
.\komodesk.ps1 motion
.\komodesk.ps1 pad
```

The key change above is a preview. Add `-Apply` to write it, then use Alt+O to reload whkd. Use Alt+Shift+O after editing the Komorebi configuration. See the [command examples](docs/guide.md#customization) for motion, spacing, rules and undo.

## Verify and restore

When you restart Komorebi normally during the same Windows session, Scrolling tries to restore custom widths, full-width columns and vertical splits. If windows or their owning processes no longer match, the workspace falls back to its configured layout. Saved window records omit window titles.

Open PowerShell 7 in the **installation directory**. The bundled scripts use that directory automatically. From a matching repository checkout, pass `-Root <install-directory>` for a custom location.

Restore checks the desktop components against the installation record. The daemon and hotkey script must match for Scratchpad cycling. If they are mismatched, restore stops before changing sign-in tasks. Edits to the taskbar and icon animation files trigger a warning and are kept. For upgrades, install in a new directory and migrate your personal settings.

To transfer the rules saved with Win+1, back up `%LOCALAPPDATA%\komorebi\scratchpad-apps.json` separately. TCP is off by default. When enabled, it listens only on `127.0.0.1` and closes idle connections after 30 seconds.

| Task | Command |
| --- | --- |
| Verify installed files without changing them | `.\Restore-Startup.ps1 -VerifyOnly` |
| Restore sign-in tasks and touchpad mappings | `.\Restore-Startup.ps1` |
| Stop this desktop, remove its sign-in tasks and restore previous gestures while keeping installed files | `.\Remove-Startup.ps1` |

New installations use a console-free launcher for YASB. If startup verification fails during installation or recovery, the script attempts to roll back the sign-in task and touchpad changes from that run. It keeps the installation directory and logs.

Back up `profiles` before upgrading. On a new PC, clone the repository and run `setup.cmd`. Use the restore script bundled with your installed version.

[Build and recovery details](docs/guide.md#verification-and-recovery) · [Offline tests](docs/guide.md#stability-and-tests) · [Upstream versions and licenses](docs/guide.md#upstream-versions-and-licenses)

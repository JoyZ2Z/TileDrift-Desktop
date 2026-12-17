# TileDrift Desktop user guide

[Home](../README.md) · [Installation](install.md) · [Controls](../README.md#controls) · [Troubleshooting](#verification-and-recovery) · [简体中文](guide.zh-CN.md)

## Installation

Start with the [installation guide](install.md) in a regular Windows 11 x64 session. Keep the default installation directory, `%LOCALAPPDATA%\KomoDesk`, unless you need a different location. The name preserves compatibility with earlier installations.

Setup builds Komorebi, its client and helpers (including the Alt+I reference) with Rust 1.96.0, fetches whkd 0.2.10 and builds YASB 3.0.0 Dev with Python 3.15. Keep the adjacent `KomoDesk-build-cache` for retries. Visual Studio Build Tools may prompt for elevation.

If you saved the matching official YASB installer, use this instead of the default install command. Setup verifies the MSI and still needs the pinned source from cache or the network to patch fullscreen behavior. A failed check stops setup before task registration.

```powershell
.\setup.cmd -YasbMsi 'E:\Backup\yasb-dev-x64.msi'
```

Install One Commander, VS Code and Codex separately if wanted. Setup recreates shortcuts for detected apps. For portable apps, pass `-OneCommanderExe`, `-CodexExe` or `-LxMusicExe` with the executable path. The last option lets you reopen the player from the media widget.

## Customization

Run the commands below in PowerShell 7 in the installed directory. The repository copy edits templates by default. An explicit `-Root` overrides `KOMODESK_ROOT`. These commands run locally without a background service.

```powershell
.\komodesk.ps1 doctor -Json
.\komodesk.ps1 paths
.\komodesk.ps1 keys Alt+Q
.\komodesk.ps1 keys Alt+Q Alt+B           # Preview
.\komodesk.ps1 keys Alt+Q Alt+B -Apply
.\komodesk.ps1 motion                     # Pill, hover and press durations in ms
.\komodesk.ps1 motion pill 165 -Apply
.\komodesk.ps1 layout                     # Inactive opacity, padding and margins
.\komodesk.ps1 pad
.\komodesk.ps1 pad add Example.exe -Apply
.\komodesk.ps1 pad remove Example.exe -Apply
.\komodesk.ps1 topmost on -Apply         # Experimental pinning
.\komodesk.ps1 topmost off -Apply        # Minimize floats when returning to tiles
.\komodesk.ps1 switch off -Apply         # Keep pinned floats visible after Alt+Tab
.\komodesk.ps1 switch on -Apply
.\komodesk.ps1 undo layout -Apply
```

Changes require `-Apply`. Reload whkd with the original Alt+O and Komorebi with Alt+Shift+O. YASB watches its files when configured to do so. New application rules apply on the next matching main window. The key editor checks common whkd keys, local duplicates and some reserved combinations. Check conflicts with other software separately. AutoHotkey bindings such as Left Win, Win+number, Alt+Z and Alt+Shift+Z are managed separately.

One prior copy per file lives in `%LOCALAPPDATA%\KomoDesk-History`. Layout, pad and switch share `komorebi.json`, so `undo layout` rolls back the last change to any of them. Hover and press also share a file. Undo stops if another program has changed the file.

## Fullscreen and workspaces

Drag any edge or corner of a managed window to resize it. You can also hold left Alt and drag with the left mouse button inside the window near that edge or corner. The pointer stays where you pressed while mouse or touchpad movement changes the size. Release the button to keep the size or press Esc to undo the drag. Title bars and in-app splitters keep their usual behavior.

Tiled windows resize along the axes available in their layout. In Scrolling, both methods bring the column into view first and use the same snap points. Dragging a border at the screen limit keeps that outer edge in place and adjusts the opposite edge. Drag the top or bottom of a tile in a vertically split column to adjust its height.

Live tracking requires a Windows Precision Touchpad. Setup clears the four native three-finger swipe actions so the bridge can forward movement to Komorebi. Sign out and back in if Windows still handles the old gestures.

Swipe horizontally to browse columns or vertically to switch workspaces. Once the windows start moving, keep all three fingers down to pause for as long as you like. Continue from that position, slide back to cancel, or lift to settle. A session lock, device removal or broken connection cancels the gesture.

On a single display with workspace animations enabled and the hiding behavior set to Cloak, Alt+number, Alt+W/S and vertical swipes share the same slide. Regular floats travel with their tiles. A number key goes straight to the chosen workspace in one slide.

Fullscreen videos and presentations stay on their workspace. The bar fades out as you move into fullscreen and fades back in as you leave. It stays hidden when switching between two fullscreen workspaces.

Alt+Tab scrolls an offscreen column into view. Activating an existing tiled or floating window from a notification returns to its home workspace and restores it if minimized. Different windows of one app can belong to different workspaces. Background updates alone should leave focus unchanged.

## Floating windows and Scratchpad

Automatic pinning is off by default (`float_always_on_top: false`). Windows manages the order of overlapping floats. Switching between them or opening a popup leaves the main window visible. When a tile takes the foreground, regular floats on the workspace minimize together and Scratchpad hides. Click a dimmed icon to restore a float on its home workspace or press left Win to recall Scratchpad.

WeChat and LX Music main windows join Scratchpad on launch and stay visible. Rules do not start apps.

| Shortcut | Behavior |
| --- | --- |
| Tap Left Win | Hide visible members or summon the most recent one here. |
| Win + grave accent, then release Win | Return to the previous member. Repeat to switch back. |
| Hold Win and tap grave accent repeatedly | Browse a snapshot of recent members. Release Win to commit only the final choice. |
| Win+1 | Remember the focused main window and keep it visible. Tiles become floats. |
| Win+2 | Remove membership and the manual rule. Keep focus and restore the old tile position where possible. |

Use the physical key below Esc, left of 1. From A, preview B then C and release Win. The next switch returns to A. Disconnecting or waiting 30 seconds ends the cycle. Unavailable members are skipped and a failed reveal keeps the previous member visible. DWM transitions are temporarily disabled where supported. Apps may still draw their own animations.

Manual rules in `%LOCALAPPDATA%\komorebi\scratchpad-apps.json` match executable and main window class across restarts. Removing a member leaves other open windows alone and suppresses automatic re-entry for that window until recreation or manager restart. Win+1 can add it back immediately. Alt+T and Alt+Shift+T also remove a member when tiling it. Only Alt+T saves the mode preference.

Win+2 leaves `scratchpad_rules` in the [configuration template](../templates/komorebi/komorebi.json) intact. A recreated window may match again. All conditions within a group must match, and any group suffices. Owned pop-ups, tool windows and ordinary dialogs are excluded. An empty list disables only configured rules.

### Top bar and minimizing

- **Left** shows tiles in layout order. VST lists the main window first and the rest top to bottom. Focusing alone does not reorder icons.
- **Middle** shows regular floats on this workspace, including minimized ones.
- **Right** shows Scratchpad members in insertion order. Only the newly revealed icon bounces. Click to toggle a member. Hidden members retain icons and normally disappear from Alt+Tab.

Experimental pinning keeps workspace floats and visible Scratchpad members above tiles. Fullscreen, maximized and Monocle windows take precedence. Disabling pinning releases only flags added by Komorebi. When a recognized custom installer appears, Komorebi tries to place overlapping managed windows behind it.

In pinned mode only, `hide_floats_on_alt_tab` (default on) minimizes floats on the source workspace and hides Scratchpad when Alt+Tab returns from a float to a tile. Turn this setting off to leave pinned windows visible.

Click a dimmed tile icon to restore its slot. In VST, minimizing the main window promotes the next tile temporarily. Restoration uses surviving neighbors if the layout changed. A clean restart tries to recover minimized windows and Scratchpad visibility in the same sign-in session.

Alt+Z minimizes the current window. If Windows automatically focuses a neighbour, pressing Alt+Z again restores the original window even after a pause. A mouse click, typing, another shortcut or an intentional focus change ends the sequence. Holding Z does not repeat.

Alt+Shift+Z restores every minimized tile and regular float on this workspace. If none are minimized, it minimizes them all. It leaves Scratchpad, other workspaces and dialogs without a minimize button alone.

Tap Left Win for less than 550 ms. Use Right Win or Ctrl+Esc for Start. Win+1 and Win+2 replace taskbar shortcuts on the number row. Win+Esc and Win+Space retain their system behavior.

## Verification and recovery

| Symptom | First check |
| --- | --- |
| Preflight blocked | Keep existing tasks and profiles. Verify the existing install with its own scripts. Use a fresh destination for a new build. |
| Left Win, Alt+Z or Alt+drag unavailable | Check [AltResize.ahk](../runtime/AltResize.ahk) and AutoHotkey v2 under `%ProgramFiles%\AutoHotkey\v2` or `%LOCALAPPDATA%\Programs\AutoHotkey\v2`. The launcher skips missing helpers and logs why. |
| Desktop or bar missing | See `logs/task-launcher.log` and `profiles/yasb` in the installation. After `-NoStart`, sign in before checking runtime health. |
| File verification fails | Keep the matching scripts and adjacent `scripts` directory. Rebuild in a new location if files are missing or versions are mixed. |

Run from the installed folder in PowerShell 7. The first command also works for a build-only directory. The second requires a running desktop.

```powershell
.\Restore-Startup.ps1 -VerifyOnly
.\runtime\WorkspacePanTrial.ps1 -Mode Health
```

Verification checks the `desktop-core-v5` manifest in `runtime/desktop-core.json`, required modules, configuration and file hashes without changing tasks or gestures. Missing or empty Taskbar.qml or CosmicIconMotion.qml blocks recovery. User edits to these two files cause warnings. Personal rules are outside the hash check. Hashes detect mixed files but cannot establish provenance.

To restore sign-in tasks and gestures for an existing installation, run `.\Restore-Startup.ps1` there. Add `-NoStart` to defer launch. To remove sign-in integration and restore unchanged gesture mappings, run `.\Remove-Startup.ps1` instead. Files, fonts and build tools remain. For upgrades, back up `profiles` and personal rules, remove old startup integration with its matching script and install into a fresh directory. Moving a folder breaks task paths. Restore does not upgrade binaries.

## Upstream versions and licenses

The repository includes modified Komorebi and launcher sources. Both YASB installation paths apply the viewport and tray patches. Upstream licenses apply to software and fonts.

- [Komorebi baseline 72aa4c97](https://github.com/LGUG2Z/komorebi/tree/72aa4c97ade72b802a008bdba4bf59cca04df665) · [Bundled license](../vendor/komorebi/LICENSE.md)
- [YASB revision 6c57d5f0](https://github.com/amnweb/yasb/tree/6c57d5f04035bdf2ca7da714ce5ff43fac276882) · [YASB license](../THIRD_PARTY/YASB-LICENSE.txt)
- [whkd v0.2.10](https://github.com/LGUG2Z/whkd/releases/tag/v0.2.10) · [Nerd Fonts v3.5.1](https://github.com/ryanoasis/nerd-fonts/releases/tag/v3.5.1) · [Python 3.15.0 NuGet package](https://www.nuget.org/packages/python/3.15.0)

## Stability and tests

The Komorebi DWM task runs KomorebiStartup.exe after desktop readiness. YASB Reborn runs YasbStartup.exe and waits for its child without PowerShell polling. Startup validates current-user interactive tasks and attempts to roll back newly launched components, tasks and gestures on failure. Inspect rollback warnings. After a clean Komorebi restart during the same Windows session, surviving windows return to their workspaces in the saved order and layout. Komorebi checks both window handles and process IDs and skips closed or replaced windows. Scrolling also restores the viewport, column widths, full-width mode, groups and tile heights. Restart state contains identifiers and app details. Keep it private.

The bar requests a refresh after 650 ms without a workspace notification and discards stale results. Local commands are limited to 1 MiB and 64 concurrent connections. Optional TCP listens on loopback and closes idle clients after 30 seconds. It has no authentication. Do not forward it. Gestures and drags use the local socket.

From the repository root, run only the tests relevant to your change.

```powershell
.\tests\Test-KomoDesk.ps1
.\tests\Test-Lifecycle.ps1
python -I -B tests/test_feed.py
node tests/stack-actions.cjs
python -I -B tests/test_taskbar_transition.py
```

Use PowerShell 7, Python 3.15 and Node.js. The offscreen transition test requires PyQt6. Run `tests/Test-AltResize.ahk` with AutoHotkey v2. Check prepared files with `.\tests\Test-Portable.ps1 -Root <isolated-directory>` and add `-Built` for a completed build. Run Rust window integration tests only in a dedicated Windows session with the pinned MSVC toolchain. Exercise rapid gesture reversals, cancellation, cross-workspace Alt+Tab, column splits, stacking, fullscreen restoration and YASB reconnection.

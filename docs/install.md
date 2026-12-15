# TileDrift Desktop installation

[Home](../README.md) · [简体中文](install.zh-CN.md) · [Agent runbook](#agent-runbook) · [Troubleshooting](guide.md#verification-and-recovery)

## Windows installation

Open PowerShell as your regular Windows 11 x64 user. With Git installed, run the three lines below. Otherwise [download the source ZIP](https://github.com/JoyZ2Z/TileDrift-Desktop/archive/refs/heads/main.zip), extract everything to a short path, open the folder containing `setup.cmd` and run only the last line.

```powershell
git clone https://github.com/JoyZ2Z/TileDrift-Desktop.git tiledrift-desktop
cd tiledrift-desktop
.\setup.cmd -Check
```

**Stop if you see BLOCKED.** Verify an existing installation from its own directory with `.\Restore-Startup.ps1 -VerifyOnly` in PowerShell 7. Follow the [migration steps](guide.md#verification-and-recovery) before replacing anything.

Choose one mode. Use a fresh path for each. The default remains `%LOCALAPPDATA%\KomoDesk` for compatibility. Even a preview may install PowerShell 7.

| Goal | Command |
| --- | --- |
| Preview configuration and shortcuts | `.\setup.cmd -PrepareOnly -Root "$env:TEMP\TileDrift-preview"` |
| Build without registering tasks or starting the desktop | `.\setup.cmd -BuildOnly -Root "$env:LOCALAPPDATA\TileDrift-build"` |
| Install and verify immediately | `.\setup.cmd` |
| Register tasks and gestures but start at next sign-in | `.\setup.cmd -NoStart` |

The first build needs internet and may install Rust, MSVC and a Windows SDK. Full setup installs user fonts, registers two sign-in tasks and changes three- and four-finger gestures. AutoHotkey v2 is optional for the core desktop and required for Left Win, Scratchpad bindings, Alt+Z and Alt+drag. With it enabled, use Right Win or Ctrl+Esc for Start. Keep the original installer and back up profiles and personal rules before migrating.

## Agent runbook

1. Use the intended user's Windows session. From the repository root run `.\setup.cmd -Check -Json`. Parse stdout as JSON. Exit 0 means preflight passed, 2 means blocked. Treat other errors or invalid JSON as a failed check. The check makes no changes. It cannot guarantee network, compiler or runtime readiness.
2. Stop on blockers. Do not kill processes, overwrite profiles, disable security controls or unregister tasks to force an install. For an existing installation use its own verification script. For a custom destination pass the same absolute `-Root` to preflight and setup.
3. For a requested full install run `.\setup.cmd` once. If provisioning system dependencies or changing sign-in tasks and gestures is outside the requested scope, report the plan first. Preserve elevation prompts. For unattended automation use a windowless process with captured output. Propagate nonzero exits.
4. Require setup's readiness message for immediate activation. In PowerShell 7 verify the installed files and running components with the commands below. For a custom destination replace the first line. For build-only use only the file check. For deferred start wait until login for health verification.

```powershell
$root = Join-Path $env:LOCALAPPDATA KomoDesk
& "$root\Restore-Startup.ps1" -VerifyOnly
& "$root\runtime\WorkspacePanTrial.ps1" -Mode Health
```

5. Report the install path, missing optional features, verification results and any rollback warnings. On failure inspect the install logs and the YASB profile log locally. Never upload raw logs or personal profiles. For a requested rollback use the installed `Remove-Startup.ps1` in PowerShell 7. This removes startup integration and restores unchanged gesture mappings. Files, fonts and build tools remain.

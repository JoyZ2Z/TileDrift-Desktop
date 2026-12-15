# TileDrift Desktop · 安装向导 / Installation

[简体中文](../README.md) · [English](../README.en.md) · [Agent](#agent-runbook)

## 选一条安装路径

在 Windows 11 x64 的普通用户终端中操作。已有 Git 就按下方克隆。没有 Git 可[下载源码 ZIP](https://github.com/JoyZ2Z/komorebi-yasb-desktop/archive/refs/heads/main.zip)，完整解压到较短路径，在包含 `setup.cmd` 的目录打开终端，从第三行开始。

```powershell
git clone https://github.com/JoyZ2Z/komorebi-yasb-desktop.git tiledrift-desktop
cd tiledrift-desktop
.\setup.cmd -Check
```

**看到 BLOCKED 就先停下。** 已有安装时，从原安装目录运行随附的 `.\Restore-Startup.ps1 -VerifyOnly`。迁移前备份 profiles 和个人 Scratchpad 规则，参考[升级说明](guide.md#检查与恢复)。不要直接删除旧目录。

| 目的 | 命令 |
| --- | --- |
| 仅预览配置和快捷方式，使用新目录 | `.\setup.cmd -PrepareOnly -Root "$env:TEMP\TileDrift-preview"` |
| 构建到新目录，不注册或启动桌面 | `.\setup.cmd -BuildOnly -Root "$env:LOCALAPPDATA\TileDrift-build"` |
| 完整安装并立即验证 | `.\setup.cmd` |
| 注册登录任务、应用手势，延后启动 | `.\setup.cmd -NoStart` |

这些模式独立使用。预览或构建后，完整安装请另选空闲路径。默认目录仍为 `%LOCALAPPDATA%\KomoDesk`，已有配置和工具名保持兼容。

完整安装会安装用户字体、注册两个登录任务、修改三指和四指映射。首次构建需要联网，可能安装 PowerShell 7、Rust、Visual Studio C++ 工具和 Windows SDK，期间可能请求管理员授权。预览也需要 PowerShell 7。缺少 AutoHotkey v2 时，按预检提示安装后再启动桌面，才能用左 Win、Scratchpad 组合键、Alt+Z 和 Alt 拖动。启用后用右 Win 或 Ctrl+Esc 打开开始菜单。

## Windows installation

Use a regular Windows 11 x64 terminal. Run the clone and check commands above, or [download the source ZIP](https://github.com/JoyZ2Z/komorebi-yasb-desktop/archive/refs/heads/main.zip), extract the entire folder and run `.\setup.cmd -Check` beside the script. Resolve any blockers first. Run `.\setup.cmd` for a full install. The two preview modes above require separate new destinations. Even preview may install PowerShell 7.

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

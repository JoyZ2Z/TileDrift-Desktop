# TileDrift Desktop · 安装向导

[简体中文](../README.zh-CN.md) · [English](install.md) · [Agent](#agent-runbook)

## 选一条安装路径

在 Windows 11 x64 的普通用户终端中操作。已有 Git 就按下方克隆。没有 Git 可[下载源码 ZIP](https://github.com/JoyZ2Z/TileDrift-Desktop/archive/refs/heads/main.zip)，完整解压到较短路径，在包含 `setup.cmd` 的目录打开终端，从第三行开始。

```powershell
git clone https://github.com/JoyZ2Z/TileDrift-Desktop.git tiledrift-desktop
cd tiledrift-desktop
.\setup.cmd -Check
```

**看到 BLOCKED 就先停下。** 已有安装时，从原安装目录运行随附的 `.\Restore-Startup.ps1 -VerifyOnly`。迁移前备份 profiles 和个人 Scratchpad 规则，参考[升级说明](guide.zh-CN.md#检查与恢复)。不要直接删除旧目录。

| 目的 | 命令 |
| --- | --- |
| 仅预览配置和快捷方式，使用新目录 | `.\setup.cmd -PrepareOnly -Root "$env:TEMP\TileDrift-preview"` |
| 构建到新目录，不注册或启动桌面 | `.\setup.cmd -BuildOnly -Root "$env:LOCALAPPDATA\TileDrift-build"` |
| 完整安装并立即验证 | `.\setup.cmd` |
| 注册登录任务、应用手势，延后启动 | `.\setup.cmd -NoStart` |

这些模式独立使用。预览或构建后，完整安装请另选空闲路径。默认目录仍为 `%LOCALAPPDATA%\KomoDesk`，已有配置和工具名保持兼容。

完整安装会安装用户字体、注册两个登录任务、修改三指和四指映射。首次构建需要联网，可能安装 PowerShell 7、Rust、Visual Studio C++ 工具和 Windows SDK，期间可能请求管理员授权。预览也需要 PowerShell 7。缺少 AutoHotkey v2 时，按预检提示安装后再启动桌面，才能用左 Win、Scratchpad 组合键、Alt+Z 和 Alt 拖动。启用后用右 Win 或 Ctrl+Esc 打开开始菜单。

## Agent runbook

1. 在目标用户的 Windows 会话中，从仓库根目录运行 `.\setup.cmd -Check -Json`，将标准输出解析为 JSON。退出码 0 表示预检通过，2 表示存在阻塞项。其他错误或无效输出均视为检查失败。只读预检无法保证网络、编译和启动成功。
2. 遇到阻塞项时停止。保留现有进程、任务、配置和安全设置。已有安装使用随附的验证脚本。自定义路径时，预检和安装使用相同的绝对路径 `-Root`。
3. 获得完整安装授权后运行一次 `.\setup.cmd`。若安装依赖、修改登录任务或手势超出授权范围，先说明影响并等待确认。保留系统提权提示。自动化时使用无窗口进程，捕获输出并传递失败状态。
4. 立即启动时应看到就绪提示。用 PowerShell 7 执行以下验证。自定义路径请替换第一行。仅构建时只验证文件，延后启动时等登录后再检查运行状态。

```powershell
$root = Join-Path $env:LOCALAPPDATA KomoDesk
& "$root\Restore-Startup.ps1" -VerifyOnly
& "$root\runtime\WorkspacePanTrial.ps1" -Mode Health
```

5. 报告安装位置、缺少的可选功能、验证结果与回退警告。失败时在本地检查安装和顶栏日志，避免上传原始日志或个人配置。需要回退时，在安装目录用 PowerShell 7 运行 `.\Remove-Startup.ps1`，移除登录任务并恢复仍与安装时一致的手势映射。文件、字体和构建工具会保留。

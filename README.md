# Komorebi + YASB · Windows 11 滚动桌面

[![点击观看 60 秒实机演示。三指横滑浏览六列窗口，顶栏高亮标出当前两列。](docs/media/scrolling.webp)](https://cdn.jsdelivr.net/gh/JoyZ2Z/komorebi-yasb-desktop@main/docs/media/showcase-v3.mp4)

**[▶ 观看 60 秒实机演示](https://cdn.jsdelivr.net/gh/JoyZ2Z/komorebi-yasb-desktop@main/docs/media/showcase-v3.mp4)** · [下载 MP4 · 9.2 MB](https://github.com/JoyZ2Z/komorebi-yasb-desktop/raw/refs/heads/main/docs/media/showcase-v3.mp4) · [中文字幕](docs/media/showcase-v3.zh-CN.srt)

把终端、编辑器和浏览器排成一行。屏幕一次看两列，三指横滑就能找到旁边的窗口。想把文档和终端放在一起，可以让它们在同一列上下平分，旁边的编辑器仍然占满整列高度。

[快速安装](#快速安装) · [常用操作](#常用操作) · [自定义设置](#自定义设置) · [检查与恢复](#检查与恢复) · [完整指南](docs/guide.md)

## 视频导览

| 时间 | 画面 | 操作 |
| --- | --- | --- |
| 00:01 | Scrolling | 在六列之间来回滑动。顶栏的长框跟随当前可见的两列。 |
| 00:12 | 窗口管理 | 从顶栏启动终端，拖宽、最小化、还原，再关闭。 |
| 00:20 | 同列分屏 | 上下换位、拆回独立列，再用四指交换左右两列。 |
| 00:31 | BSP、VST、RVS | 放大单窗、恢复分区，比较主窗口在左和在右的布局。 |
| 00:39 | Scratchpad | 在一个工作区收起清单，换到另一个工作区再召回。 |
| 00:46 | 全屏与顶栏 | 全屏时下滑预览、反向退回或切走，最后查看处理器、内存和电池。 |

演示使用了四种布局。全新安装时，工作区 I 默认使用 Scrolling，只有一列时占满可用宽度，有两列后默认并排。其余工作区默认使用 Vertical Stack。可在 [布局模板](templates/komorebi/komorebi.json) 中分别设置。

## 快速安装

准备一台 **Windows 11 x64** 电脑和 Git。在普通用户的终端中执行以下命令。首次安装需要联网，构建工具可能请求管理员授权。

```powershell
git clone https://github.com/JoyZ2Z/komorebi-yasb-desktop.git
cd komorebi-yasb-desktop
.\setup.cmd
```

默认安装到 `%LOCALAPPDATA%\KomoDesk` 下的新目录。安装程序会构建本仓库的 Komorebi、配置 YASB 和 whkd，注册两个登录任务，并更新当前用户的触控板手势映射。

- **只预览配置**时在克隆后用 `.\setup.cmd -PrepareOnly -Root C:\Temp\KomoDesk-preview` 代替最后一行。此模式只准备配置和快捷方式，不启动桌面或注册任务。
- **使用触控板**时，三指跟手滑动需要 Windows Precision Touchpad。如果仍触发系统手势，注销后重新登录。
- **使用左 Win、Alt+Z 和 Alt 拖动**需要另装 AutoHotkey v2。启用后，短按左 Win 用于 Scratchpad，Win+1 和 Win+2 也会被接管。用 Ctrl+Esc 或右 Win 打开开始菜单。

已有安装时，请先阅读[升级与恢复说明](docs/guide.md#检查与恢复)，保留自己的 `profiles`。

## 常用操作

| 想做什么 | 手势或按键 |
| --- | --- |
| 左右查看 Scrolling 列 | 三指横滑或 Alt+Ctrl+←/→ |
| 上下切换工作区 | 三指纵滑、Alt+Ctrl+W/S，或 Alt+数字键直达 |
| 聚焦相邻窗口 | Alt+W/A/S/D |
| 移动窗口或 Scrolling 列 | Alt+Shift+W/A/S/D。四指横滑交换左右列 |
| 与左邻窗合为一列 / 拆回独立列 | Alt+Shift+← / Alt+Shift+G |
| 调整列宽 / 切换整列满宽 | 左 Alt + 鼠标左键横拖 / Alt+F |
| 最小化当前窗口，再按还原刚才收起的窗口 | Alt+Z |
| 只最小化当前窗口 | Alt+M |
| 切换并记住应用的平铺或浮动 | Alt+T |
| 临时切换平铺或浮动 | Alt+Shift+T |
| 切换工作区新开窗口的浮动模式 | Alt+Ctrl+T |
| 切换单窗放大（Monocle） | Alt+Shift+F |
| 最近空工作区 | Alt+N |
| 移动窗口到最近的空工作区 | Alt+Shift+N |
| 查看 whkd 快捷键 | Alt+I 或 [whkdrc](templates/komorebi/whkdrc) |

**顶栏从左到右**依次显示平铺窗口、普通浮窗和 Scratchpad。最小化的图标会变暗，点击即可恢复。Alt+Tab 选中屏外窗口时，视口会滑到对应位置。选中其他工作区的窗口时，会切到它所在的工作区。

**普通浮窗**留在原工作区。**Scratchpad** 可以跨工作区召回。按 Win+1 加入并收起，短按左 Win 召回或隐藏，用 Win+· 轮换，按 Win+2 移出。微信和 LX Music 默认在启动时自动加入。详见[浮窗、白名单与焦点规则](docs/guide.md#浮窗与-scratchpad)。

## 自定义设置

在 PowerShell 7 中进入安装目录，先检查环境，再预览修改。仓库根目录里的同名工具默认编辑模板。

```powershell
Set-Location "$env:LOCALAPPDATA\KomoDesk"
.\komodesk.ps1 doctor
.\komodesk.ps1 keys Alt+Q Alt+B
.\komodesk.ps1 motion
.\komodesk.ps1 pad
```

修改命令需要加 `-Apply` 才会写入。修改快捷键后用 Alt+O 重载，修改 Komorebi 配置后用 Alt+Shift+O 重载。[查看动效、间距、白名单与回退命令](docs/guide.md#自定义设置)

## 检查与恢复

从仓库根目录用 PowerShell 7 运行下列脚本。自定义安装目录时加 `-Root <安装目录>`。

| 目的 | 命令 |
| --- | --- |
| 只检查安装文件 | `.\Restore-Startup.ps1 -VerifyOnly` |
| 恢复登录任务和触控板映射 | `.\Restore-Startup.ps1` |
| 停止本套桌面、移除登录任务并恢复手势，保留安装目录 | `.\Remove-Startup.ps1` |

换电脑或重装系统时重新克隆并运行 `setup.cmd`。恢复脚本只适用于已有安装。更多内容见[构建与排错](docs/guide.md#检查与恢复)、[离线验证](docs/guide.md#稳定性和验证)和[上游版本与许可](docs/guide.md#上游版本与许可)。

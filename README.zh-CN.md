# TileDrift Desktop · Windows 11 手势平铺桌面

**简体中文** · [English](README.md)

基于定制版 [Komorebi](https://github.com/LGUG2Z/komorebi) 和 [YASB](https://github.com/amnweb/yasb) 的独立社区项目。三指左右浏览窗口，上下切换工作区，轻按左 Win 召回 Scratchpad。

[![点击观看 60 秒实机演示。三指横滑浏览六列窗口，顶栏高亮标出当前两列。](docs/media/scrolling.webp)](https://cdn.jsdelivr.net/gh/JoyZ2Z/TileDrift-Desktop@main/docs/media/showcase-v3.mp4)

**[▶ 观看 60 秒实机演示](https://cdn.jsdelivr.net/gh/JoyZ2Z/TileDrift-Desktop@main/docs/media/showcase-v3.mp4)** · [下载 MP4 · 9.2 MB](https://github.com/JoyZ2Z/TileDrift-Desktop/raw/refs/heads/main/docs/media/showcase-v3.mp4) · [中文字幕](docs/media/showcase-v3.zh-CN.srt)

把终端、编辑器和浏览器排成一行。屏幕一次看两列，三指横滑就能找到旁边的窗口。想把文档和终端放在一起，可以让它们在同一列上下平分，旁边的编辑器仍然占满整列高度。

[快速安装](#快速安装) · [常用操作](#常用操作) · [自定义设置](#自定义设置) · [检查与恢复](#检查与恢复) · [完整指南](docs/guide.zh-CN.md)

全新安装时，工作区 I 默认使用 Scrolling，默认并排显示两列。只剩一扇平铺窗口时，它会临时铺满工作区，保留顶栏和间距。打开或还原另一扇平铺窗口后，原来的列宽会自动恢复。浮窗和 Scratchpad 成员不计入平铺窗口数量。其余工作区默认使用 Vertical Stack。可在 [布局模板](templates/komorebi/komorebi.json) 中分别设置。

## 快速安装

[安装向导与免 Git 下载](docs/install.zh-CN.md) · [交给 Agent 安装](docs/install.zh-CN.md#agent-runbook)

准备一台 **Windows 11 x64** 电脑和 Git。在普通用户的终端中执行以下命令。首次安装需要联网，构建工具可能请求管理员授权。

```powershell
git clone https://github.com/JoyZ2Z/TileDrift-Desktop.git tiledrift-desktop
cd tiledrift-desktop
.\setup.cmd -Check
```

预检通过后运行 `.\setup.cmd` 完成安装。如果看到 BLOCKED，请先处理提示的冲突。

默认安装到 `%LOCALAPPDATA%\KomoDesk` 下的新目录。安装程序会构建本仓库的 Komorebi、配置 YASB 和 whkd，注册两个登录任务，并更新当前用户的触控板手势映射。

- **只预览配置**时在克隆后用 `.\setup.cmd -PrepareOnly -Root C:\Temp\KomoDesk-preview` 。此模式只准备配置和快捷方式，不启动桌面或注册任务。
- **使用触控板**时，三指跟手滑动需要 Windows Precision Touchpad。如果仍触发系统手势，注销后重新登录。
- **Scratchpad 快捷键、Alt+Z、Alt+Shift+Z 和 Alt 拖动**需要另装 AutoHotkey v2。启用后，短按左 Win、Win+1、Win+2 和 Win+· 由 Scratchpad 接管。用 Ctrl+Esc 或右 Win 打开开始菜单。

已有安装时，请先阅读[升级与恢复说明](docs/guide.zh-CN.md#检查与恢复)，保留自己的 `profiles`。

## 常用操作

| 想做什么 | 手势或按键 |
| --- | --- |
| 左右查看 Scrolling 列 | 三指横滑、Alt+A/D 或 Alt+Ctrl+←/→ |
| 上下切换工作区 | 三指纵滑、Alt+W/S，或 Alt+数字键直达 |
| 聚焦相邻窗口 | Alt+Ctrl+W/A/S/D |
| 移动窗口或 Scrolling 列 | Alt+Shift+W/A/S/D。四指横滑交换左右列 |
| 与左邻窗合为一列 / 拆回独立列 | Alt+Shift+← / Alt+Shift+G |
| 调整列宽 / 切换整列满宽 | 左 Alt + 鼠标左键横拖 / Alt+F |
| 最小化当前窗口，中间没有其他操作时再按还原 | Alt+Z |
| 还原当前工作区所有已最小化窗口，没有已最小化窗口时全部收起 | Alt+Shift+Z |
| 收起或召回 Scratchpad | 短按左 Win |
| 加入并记住 / 移出并忘记 | Win+1 / Win+2 |
| 在最近两个成员之间往返 / 浏览全部成员 | Win+· 后松开 Win / 按住 Win 连点 ·（数字 1 左边的键） |
| 只最小化当前窗口 | Alt+M |
| 切换并记住应用的平铺或浮动 | Alt+T |
| 临时切换平铺或浮动 | Alt+Shift+T |
| 切换工作区新开窗口的浮动模式 | Alt+Ctrl+T |
| 切换单窗放大（Monocle） | Alt+Shift+F |
| 最近空工作区 | Alt+N |
| 移动窗口到最近的空工作区 | Alt+Shift+N |
| 打开或收起大字版 whkd 快捷键指南 | Alt+I 或 [whkdrc](templates/komorebi/whkdrc) |

**Scrolling 调宽**时，可以直接拖左右边框，也可以按住左 Alt，在窗口左侧或右侧三分之一区域用左键横拖。两种操作都让指针停在原位，吸附档位相同。接近 1/3、1/2、2/3 或满宽时会吸住，当前窗口的边框会变绿。继续拖即可平滑脱离，松手或取消时恢复原色。从档位起拖也可直接微调。满宽保留顶栏和间距。

起拖时会检查同一列各窗口的最小宽度，跳过放不下这一列的档位。例如某个应用要求的宽度超过三分之一屏，仍可吸附到半屏或更宽的档位。

抓左侧时，向左拖放宽，向右拖收窄。抓右侧时，向右拖放宽，向左拖收窄。直接拖边框和左 Alt 拖动都遵循这个方向。抓住贴屏的一侧时，外沿固定，由另一侧伸缩。缩窄中间列时，若整排窗口将露出空白，视口会跟随调整，邻列保持原宽。若整排已比工作区窄，余量留在另一侧。

**顶栏从左到右**依次显示平铺窗口、普通浮窗和 Scratchpad。最小化的图标会变暗，点击即可恢复。Alt+Tab 选中屏外窗口时，视口会滑到对应位置。选中其他工作区的窗口时，会切到它所在的工作区。

**普通浮窗**留在原工作区。**Scratchpad** 可以跨工作区召回。按 **Win+1** 加入当前主窗口，并记住这类窗口，下次打开时自动加入。按 **Win+2** 移出，同时删除手动记住的规则。窗口保持可见并保留焦点。普通浮窗保留位置和大小，平铺窗口加入时转为浮窗，移出时尽量回到原来的排列位置。

**按最近使用顺序切换**。假设你依次用过音乐播放器、文件管理器和微信。按一次 **Win+·** 并松开 Win，就回到文件管理器。再按一次会回到微信。想从微信直接去音乐播放器，就按住 Win，连点两下 · 再松开。下一次按 Win+· 仍会回到微信。

顶栏保持加入顺序，只有新展开的图标轻跳。切换时会先确认目标窗口可见，再收起旧窗口。暂时无法显示的成员会被跳过。Scratchpad 展开和收起时都会临时关闭该窗口的系统过渡动画，应用自己绘制的动画仍可能出现。

微信和 LX Music 另有默认规则，启动时自动加入。从浮窗用 Alt+Tab 切回平铺窗口时，默认收起 Scratchpad 并最小化原工作区的普通浮窗。鼠标点回平铺窗口时，浮窗保持置顶。详见[浮窗、白名单与焦点规则](docs/guide.zh-CN.md#浮窗与-scratchpad)。

## 自定义设置

在 PowerShell 7 中进入安装目录，先检查环境，再预览修改。仓库根目录里的同名工具默认编辑模板。

```powershell
Set-Location "$env:LOCALAPPDATA\KomoDesk"
.\komodesk.ps1 doctor
.\komodesk.ps1 keys Alt+Q Alt+B
.\komodesk.ps1 motion
.\komodesk.ps1 pad
```

修改命令需要加 `-Apply` 才会写入。修改快捷键后用 Alt+O 重载，修改 Komorebi 配置后用 Alt+Shift+O 重载。[查看动效、间距、白名单与回退命令](docs/guide.zh-CN.md#自定义设置)

## 检查与恢复

在本次 Windows 登录期间正常重启 Komorebi 时，Scrolling 会尝试恢复自定义列宽、满宽列和上下分栏。窗口或所属进程与保存记录不符时，该工作区按当前配置重新排布。退出时保存的窗口记录不含窗口标题。

在**安装目录**打开 PowerShell 7，运行随该版本附带的脚本。自定义路径也会自动识别。从同版本仓库运行时，可用 `-Root <安装目录>` 指定目标。

恢复前会核对 Komorebi、快捷键脚本、客户端及 YASB 等组件。轮换需要配套的管理器和快捷键脚本，混用版本会中止恢复。顶栏任务栏和图标动效文件有改动时只提示，保留你的修改。升级时请在新目录安装，再迁移个人配置。

换机时如需保留 Win+1 记住的规则，请另行备份 `%LOCALAPPDATA%\komorebi\scratchpad-apps.json`。默认安装不启用 TCP。手动启用时仅监听 `127.0.0.1`，连接空闲 30 秒后断开。

| 目的 | 命令 |
| --- | --- |
| 只检查安装文件 | `.\Restore-Startup.ps1 -VerifyOnly` |
| 恢复登录任务和触控板映射 | `.\Restore-Startup.ps1` |
| 停止本套桌面、移除登录任务并恢复手势，保留安装目录 | `.\Remove-Startup.ps1` |

新安装的 YASB 由无控制台启动器管理。安装或恢复时如果启动检查失败，脚本会尝试撤销本次登录任务和触控板映射的改动，保留安装目录和日志。旧版请使用原目录附带的恢复脚本。

换电脑或重装系统时重新克隆并运行 `setup.cmd`。恢复脚本只适用于已有安装。更多内容见[构建与排错](docs/guide.zh-CN.md#检查与恢复)、[离线验证](docs/guide.zh-CN.md#稳定性和验证)和[上游版本与许可](docs/guide.zh-CN.md#上游版本与许可)。

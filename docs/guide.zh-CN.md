# TileDrift Desktop 使用指南

[English](guide.md) · [安装向导与 Agent 操作说明](install.zh-CN.md)

[返回演示和快速安装](../README.zh-CN.md) · [常用操作](../README.zh-CN.md#常用操作) · [自定义设置](#自定义设置) · [检查与恢复](#检查与恢复)

## 安装

在 Windows 11 x64 上安装 Git，克隆仓库后从普通桌面账户运行安装程序。

```powershell
git clone https://github.com/JoyZ2Z/TileDrift-Desktop.git tiledrift-desktop
cd tiledrift-desktop
.\setup.cmd -Check
```

预检通过后运行 `.\setup.cmd` 完成安装。如果看到 BLOCKED，请先处理提示的冲突。

安装位置默认为 `%LOCALAPPDATA%\KomoDesk`。首次运行需要联网，并可能出现 Visual Studio Build Tools 的 UAC 提示。安装脚本用 Rust 1.96.0 构建 Komorebi、客户端和辅助程序（含 Alt+I 快捷键指南），从官方发行包取得 whkd 0.2.10，再用 Python 3.15 构建固定的 YASB 3.0.0 Dev。下载和构建缓存放在同级的 `KomoDesk-build-cache`，便于重试。`Komorebi DWM` 登录任务直接调用 `KomorebiStartup.exe`。它在桌面就绪后静默启动 Komorebi、whkd 和触控板桥，正常冷启动由 C# 直接拉起，PowerShell 7 用于恢复、重载快捷键及合并写入模式偏好。`YASB Reborn` 独立启动并连接 Komorebi。

如果有旧快照中的官方 YASB 安装包，可以跳过 YASB 的源码构建。脚本会校验原包，并从缓存或网络读取固定版本的源码来应用全屏联动补丁。源码缺失或校验失败时会在注册启动项前停止。

```powershell
.\setup.cmd -YasbMsi 'E:\Backup\yasb-dev-x64.msi'
```

已安装的固定应用会在本机重新创建快捷方式。One Commander、VS Code 和 Codex 需要单独安装。便携版 LX Music 可用 `-LxMusicExe 'D:\Apps\lx-music-desktop.exe'` 让媒体栏右键重新打开播放源。三指跟手需要 Windows Precision Touchpad。如果登录当前会话时 Windows 仍响应之前的原生滑动设置，注销再登录一次。

三指横滑浏览列，纵滑切换工作区。窗口开始跟手移动后，三指保持接触就能在任意位置停留，不限时。继续滑动会从停住的位置接着走，滑回原位可取消，抬手时决定最终落点。锁屏、移除设备或连接中断时会取消本次手势。

横纵三指手势由触控板桥交给 Komorebi，使用原生窗口移动和 DWM 合成。Alt+Tab 选中同一 Scrolling 工作区的屏外窗口时，视口会滑过去。选中其他工作区的窗口时，会进入它原来的工作区并聚焦对应窗口。安装程序恢复已验证的 Windows 高级手势映射，三指的四个原生滑动方向设为无，交由 Komorebi 处理。

## 自定义设置

在安装目录使用 PowerShell 7 运行 `.\komodesk.ps1`。仓库根目录的同名脚本默认编辑安装模板。也可显式指定 `-Root <安装目录或仓库目录>`，优先级高于环境变量 `KOMODESK_ROOT`。无需联网或常驻进程。

```powershell
.\komodesk.ps1 doctor -Json
.\komodesk.ps1 paths
.\komodesk.ps1 keys Alt+Q
.\komodesk.ps1 keys Alt+Q Alt+B            # 只预览
.\komodesk.ps1 keys Alt+Q Alt+B -Apply
.\komodesk.ps1 motion                      # pill、hover、press 时长，单位为毫秒
.\komodesk.ps1 motion pill 165 -Apply
.\komodesk.ps1 layout                      # alpha 非焦点不透明度、gap 窗口内边距、margin 工作区边距
.\komodesk.ps1 pad                         # 当前规则
.\komodesk.ps1 pad add Example.exe -Apply
.\komodesk.ps1 pad remove Example.exe -Apply
.\komodesk.ps1 switch off -Apply           # 关闭 Alt+Tab 浮窗自动收起
.\komodesk.ps1 switch on -Apply
.\komodesk.ps1 undo layout -Apply
```

写入需要 `-Apply`。工具只改配置文件。快捷键用原 Alt+O 重载，Komorebi 配置用 Alt+Shift+O 重载，YASB 按原来的文件监听设置更新。新增规则在下次创建匹配的主窗口时生效。快捷键仅支持 whkd 的常用键位，会检查文件内冲突和部分保留键，不改 AutoHotkey 的左 Win、Win+数字、Alt+Z 或 Alt+Shift+Z。其他软件占用的组合键仍需自行确认。

每个文件保留上一次修改前的副本，放在 `%LOCALAPPDATA%\KomoDesk-History`。操作 `pad`、`layout`、`switch` 共用 komorebi.json，用 `undo layout` 回退。hover 和 press 共用一个文件。修改后如果其他程序又写了同一文件，工具会停止回退。用 `.\tests\Test-KomoDesk.ps1` 在临时目录测试。

## 应用全屏与工作区

调整受管窗口大小时，直接拖动任一边框或角，或按住左 Alt 在窗口内靠近对应边或角的位置用左键拖动。光标留在按下的位置，鼠标或触控板的移动用于调整尺寸。松开左键确认，按 Esc 撤销本次调整。拖标题栏移动窗口和拖应用内部的分隔条仍由应用处理。

平铺窗口只能沿布局允许的方向调整。在 Scrolling 中，两种操作都会先聚焦并将窗口滑入视野，再按相同的档位吸附。拖贴屏外框时，外沿保持贴边，另一侧调整宽度。同一列内上下分栏时，拖上下边调整高度。

在单屏、启用工作区动画并使用 Cloak 隐藏窗口时，Alt+数字、Alt+W/S 和三指纵滑共用同一套切换动画。普通浮窗随平铺窗口一起滑动。按数字键可以直接滑到指定工作区，无需依次经过中间的工作区。三指纵滑可以中途停住，也可以反向滑回原位。

全屏视频和幻灯片留在所属工作区。切入全屏时，顶栏随画面移动逐渐淡出，切出时逐渐显现。两个全屏工作区之间切换时，顶栏始终隐藏。退出全屏后继续使用原来的布局。

## 浮窗与 Scratchpad

从通知激活已有的平铺窗口或普通浮窗时，会切回它所属的工作区。最小化过的窗口也会按原来的位置恢复。后台刷新不会主动切区。归属按窗口判断，同一个程序的不同窗口可以分属不同工作区。

普通浮窗属于所在工作区。点击平铺窗口可以把输入焦点交给它，浮窗仍叠在平铺窗口上面。切区时普通浮窗随原工作区隐藏，切回后恢复。全屏、最大化和 Monocle 优先。Komorebi 为当前工作区的可见浮窗临时开启 Windows 置顶。收起、跨区隐藏、转为平铺或正常退出时，会解除自己添加的置顶，保留应用原有的置顶设置。异常退出后，下次启动会尝试清理残留标记。

标准对话框和固定尺寸的安装向导弹窗可在显示时进入浮动层，无需先点击它们。Ditto 等其他弹窗取得焦点后可临时进入 Windows 的置顶层。带所属窗口的外部预览在显示时也可进入这一层。平铺窗口获得焦点时，已进入置顶层的浮窗和弹窗仍在它上方。浮窗之间的顺序由 Windows 管理，关闭或离开原工作区时解除 Komorebi 为弹窗添加的置顶。QuickLook 自己开启的「始终置顶」继续由它管理。

微信和 LX Music 的主窗口启动时会直接加入 Scratchpad 并保持展开。单按左 Win 收起，再按一次可在当前工作区召回。这些规则不会自动启动应用。

- **手动白名单**保存在 `%LOCALAPPDATA%\komorebi\scratchpad-apps.json`。Win+1 会记住程序名和主窗口类，窗口关闭、从托盘重开或管理器重启后仍然生效。Win+2 会移出当前成员并删除该条手动规则。其他已经打开的同类窗口保持原状。
- **配置规则**由 `scratchpad_rules` 单独管理。Win+2 不会改写它。如果应用同时匹配配置规则，重新创建主窗口时仍会自动加入。

配置规则的安装模板见 [komorebi.json](../templates/komorebi/komorebi.json)。每组内的进程名、窗口类和标题条件需要同时符合，组与组之间任意一组匹配即可。只处理可托管的主窗口，跳过有所有者的弹窗、工具窗和常规对话框。删除对应组可取消该条配置规则，空数组只停用配置规则。

| 按键 | 作用 |
| --- | --- |
| 单按左 Win | 全部隐藏时叫出最近使用的一个，有显示的成员时收起 |
| Win+·，然后松开 Win | 切到上一次使用的成员。再按一次并松开，回到刚才的成员 |
| 按住 Win，连续点按 · | 按本轮开始时的最近使用顺序逐个切换，松开 Win 确认 |
| Win+1 | 加入并记住当前主窗口，保持显示和焦点。普通浮窗保留原位置和大小，平铺窗口转为浮窗。 |
| Win+2 | 移出并删除相应手动规则，保持显示和焦点。普通浮窗留在原位，原先平铺的窗口尽量回到之前的布局位置。 |

轮换键是 Esc 下方、数字 1 左边的实体键，无需按 Alt。例如当前在 A，之前先后用过 C、B。按住 Win，点一下显示 B，再点一下显示 C。此时松开 Win，下次按 Win+· 会直接回到 A。预览过的 B 不会挤到 A 前面。顶栏图标仍按加入顺序排列，只有新展开的图标会轻跳。也可以直接点击目标图标。

每轮按下时固定最近使用顺序，松开 Win 后只记住最后选中的窗口。连接断开或空闲 30 秒也会结束这轮切换。目标窗口未能显示时会保留旧窗口，轮换会跳过不可用的成员。展开和收起时，管理器会临时停用该窗口的 DWM 过渡，操作结束后解除限制。若系统拒绝设置，仍继续收放。应用自行绘制的动画不受控制。

Win+1 和 Win+2 使用主键盘数字行，会替代系统启动任务栏前两个应用的快捷键。Win+Esc 和 Win+空格保留系统功能。

### 顶栏分区

顶栏中间按窗口类型分区，只显示非空分区。最小化时图标变淡，点击图标可以还原。

| 位置 | 窗口 | 排列和恢复 |
| --- | --- | --- |
| 左侧 | 平铺 | 跟随 Komorebi 的布局顺序。VST 的主窗排第一，右侧从上到下排列。交换窗口时图标跟着换位，单纯切焦点不会重排。 |
| 中间 | 普通浮窗 | 由分隔线区分，图标不叠加角标。最小化后仍在这一组，切到其他工作区时不显示。 |
| 右侧青框 | Scratchpad | 可以跨工作区召唤，只有当前焦点成员高亮。点击图标可以单独叫出或收起。从浮窗通过 Alt+Tab 返回平铺时默认收起。三指纵滑、Alt+数字等普通切区操作仍会收起，取消手势则留在原区。 |

收起的 Scratchpad 窗口在顶栏保留图标，从 Windows 原生 Alt+Tab 列表隐藏。展开后它可以参与 Alt+Tab。鼠标点击平铺窗口仍保留置顶。默认开启 `hide_floats_on_alt_tab`，使用 Alt+Tab 从浮窗切到平铺窗口时，原工作区的普通浮窗最小化，展开的 Scratchpad 成员收起。切到其他浮窗、切换两个平铺窗口或取消选择不触发。关闭该选项可保留原来的置顶行为。应用自身的全屏、最大化和 Monocle 仍优先。若应用拒绝隐藏，管理器保留 Cloak 并记录警告，此时系统切换器可能仍显示它。

### 最小化与还原

平铺窗口最小化后，图标留在原工作区的平铺组，切走再回来仍保留位置。例如 VST 中依次有 A、B、C，最小化主窗 A 后，B 暂时占据主位。还原 A 后，A 回到主位，B、C 回到右侧。若期间关闭或移动了其他窗口，程序会根据仍存在的相邻窗口确定插入位置。

同一次 Windows 登录期间正常重启 Komorebi 时，程序会核对窗口句柄、进程 ID 和最小化状态，尝试恢复仍存在的最小化窗口的归属和顺序。安装到新电脑时不会恢复旧电脑上运行的窗口。

### 成员与快捷键

Scratchpad 按窗口登记。Win+2 手动移出后，本次 Komorebi 运行期间同一窗口再次显示不会被自动加入，仍可用 Win+1 主动加入。关闭并重建窗口时重新匹配。正常重启 Komorebi 时会尝试恢复同一登录会话内仍有效的成员和收放状态，并检查当前工作区可见的主窗口。对已召出的成员按 Alt + T 或 Alt + Shift + T 转为平铺，也会将它移出 Scratchpad。前者会记住应用偏好，后者只改本次。

按 Alt+Z 最小化当前窗口。Windows 自动把焦点交给另一扇窗口后，即使等一会儿再按 Alt+Z，仍会还原刚才收起的窗口。点击鼠标、使用其他快捷键、输入文字或主动切换焦点后，下一次 Alt+Z 会最小化当前窗口。按住 Z 不会连续最小化。

Alt+Shift+Z 只处理当前工作区的普通平铺窗口和浮窗。有窗口已最小化时，一次全部还原，其余窗口保持原状。没有窗口已最小化时，一次全部最小化。Scratchpad、其他工作区和不能最小化的对话框不参与。

启用桌面快捷键时，短按左 Win 在松开时切换 Scratchpad。要打开开始菜单，请用 Ctrl+Esc 或右 Win。其他未绑定的 Win 组合键沿用系统行为。长按超过 550 毫秒会取消本次单按。

这些快捷键和 Alt + 左键调宽共用 [AltResize.ahk](../runtime/AltResize.ahk)，启动器依次查找 `%ProgramFiles%\AutoHotkey\v2\AutoHotkey64.exe` 和 `%LOCALAPPDATA%\Programs\AutoHotkey\v2\AutoHotkey64.exe`。移植时需另行安装该依赖。缺少脚本或解释器时，启动器会跳过这些快捷键并记录原因，其他桌面功能继续启动。

## 检查与恢复

若预检提示冲突，请保留已有任务和配置，先用原安装目录内的脚本验证。若快捷键失效，检查上文的 AutoHotkey 路径和启动日志。若使用了延后启动，请重新登录再检查运行状态。恢复前请核对脚本与安装版本。

- `.\setup.cmd -PrepareOnly -Root C:\Temp\KomoDesk-preview` 生成配置和本机快捷方式。这个模式不运行程序，也不注册登录任务。
- `.\setup.cmd -BuildOnly -Root C:\Temp\KomoDesk-build` 另构建并封装程序，供隔离验证。
- 默认安装会创建 `Komorebi DWM` 和 `YASB Reborn` 两项登录任务。使用 `-NoStart` 可以延迟到下次登录再启动。已有同名任务时，先迁移或卸下旧桌面。
- 检查 Komorebi、whkd 和触控板连接，运行 `pwsh -NoProfile -File "$env:LOCALAPPDATA\KomoDesk\runtime\WorkspacePanTrial.ps1" -Mode Health`。启动器日志为 `logs/task-launcher.log`，桌面集成日志在 `profiles/yasb`。
- 重装系统或换电脑时，从 GitHub 克隆 `main` 后运行 `setup.cmd`，即可重建新版启动器及完整配置。升级前备份 `profiles`，其中可能包含后来写入的浮动偏好。Git 标签保留历史版本。
- 用 `.\Restore-Startup.ps1 -Root <安装目录> -VerifyOnly` 核对启动器、Komorebi、快捷键脚本、客户端、窗口操作工具、快捷键指南、手势桥、YASB 库和 WidgetSlot.qml 的 SHA-256，并检查配置和必要模块。验证不会写入任务或触控板设置，也适用于 `-BuildOnly` 生成的目录。恢复自启动不会升级旧程序。旧版目录请用对应版本的脚本恢复，重装新版请用新版 setup.cmd 和新目录。
- 安装记录 `runtime/desktop-core.json` 使用 `desktop-core-v5`，涵盖两个启动器、管理器、whkd、YASB 主程序和关键运行与恢复脚本。文件不匹配时，恢复会在修改启动项前停止。校验用于发现缺件和版本混用，无法证明来源可信，请从可信仓库获取安装文件。Taskbar.qml 和 CosmicIconMotion.qml 缺失或为空也会阻止恢复。两份 QML 有自定义修改时只提示差异，保留修改。个人白名单不参与哈希校验。
- 安装目录内附同版本的 Restore-Startup.ps1 和 Remove-Startup.ps1。直接在该目录运行时会自动定位这份安装，包括自定义目录。两个脚本依赖相邻的 scripts 文件夹，请一并保留。
- 已完成安装时，可用 `pwsh -ExecutionPolicy Bypass -File .\Restore-Startup.ps1` 恢复两项登录任务和安装时的触控板映射。从仓库运行时可用 `-Root` 指定自定义安装目录。用 `-NoStart` 将首次启动留到下一次登录。
- `.\setup.cmd -Root C:\Temp\KomoDesk-other` 可指定安装位置。安装程序要求新目录，以避免覆盖现有设置。登录任务指向安装目录，所以搬移目录后需要重新安装。
- 移除本仓库安装的登录任务并恢复安装前的触控板设置，运行 `pwsh -ExecutionPolicy Bypass -File .\Remove-Startup.ps1`。该脚本保留安装目录。

## 上游版本与许可

公开仓库包含可移植配置、修改过的 Komorebi 源码和启动器源码。安装程序从固定提交构建 YASB，或使用自行保存的同版本官方 MSI。两种方式都加载同一套视口和托盘补丁。原生软件及字体各自适用上游许可。

- [Komorebi 上游基线 72aa4c97](https://github.com/LGUG2Z/komorebi/tree/72aa4c97ade72b802a008bdba4bf59cca04df665) · [随源码保留的许可](../vendor/komorebi/LICENSE.md)
- [YASB 固定提交 6c57d5f0](https://github.com/amnweb/yasb/tree/6c57d5f04035bdf2ca7da714ce5ff43fac276882) · [YASB 许可](../THIRD_PARTY/YASB-LICENSE.txt)
- [whkd v0.2.10](https://github.com/LGUG2Z/whkd/releases/tag/v0.2.10) · [Nerd Fonts v3.5.1](https://github.com/ryanoasis/nerd-fonts/releases/tag/v3.5.1) · [Python 3.15.0 NuGet 包](https://www.nuget.org/packages/python/3.15.0)

## 稳定性和验证

- 正常重启 Komorebi 后，仍在运行的窗口会按退出时的工作区、布局和顺序恢复。启动时会核对窗口句柄和进程号，跳过已经关闭或更换进程的窗口。Scrolling 还会恢复可视位置、列宽、满宽状态、列内分组及高度。重新启动 Windows 后会忽略上次开机时的窗口状态。重启文件省去窗口标题，仍含窗口标识和 Scratchpad 的应用信息，请勿公开上传。相邻列共用同一条像素边界，避免平移时分别取整造成一像素的缝隙或重叠。
- 新版 `YASB Reborn` 任务由 `YasbStartup.exe` 等待子进程退出，无需常驻 PowerShell 或轮询。恢复时只接受当前用户、普通权限、交互登录且执行路径和参数符合预期的任务。若启动检查失败，脚本会尝试停止本轮启动的组件，恢复原有任务和触控板设置。文件、字体及构建依赖会保留。请检查回退警告及安装目录下的 `logs`。
- 在仓库根目录用 PowerShell 7 运行 `./tests/Test-Lifecycle.ps1`，可离线验证任务归属、启动失败回退、旧日志、触控板备份和下载校验。测试使用模拟任务和临时文件，不写系统任务或注册表。
- 顶栏在工作区手势结束后等待状态通知。如果 650 毫秒内没有收到通知，会补查一次。快速滑回、收到新状态或关闭订阅后，旧查询结果会被丢弃。
- 默认使用本地命令通道，每条请求最多 1 MiB，同时最多处理 64 个本地连接。可选 TCP 服务只监听本机回环地址，空闲连接会在 30 秒后关闭。触控板手势和拖拽只走本地套接字，连接断开时会收尾。TCP 接口没有身份认证，不要把端口转发到网络。

- 正常登录使用事件等待。启动器、触控板桥、快捷键和窗口管理器分别保持一个实例。两项启动任务优先级为 4。启动器只管理这套桌面的组件，不会额外启动个人应用。
- 安装程序将可执行文件放在 runtime/bin，配置放在 profiles。早期使用分散目录的安装请保留原有启动与恢复脚本。
- 便携版程序可传入 -OneCommanderExe、-CodexExe 和 -LxMusicExe。未识别的可选应用会给出警告。Alt+T 使用配置旁的 save-komorebi-window-modes.ps1 批量保存，Alt+Shift+T 仍然是临时切换。
- 安装及恢复会先检查必要文件。正常启动后检查进程、管理器状态、手势桥及 YASB 首个有效监视器快照。-NoStart 只配置，延后运行验证。-PrepareOnly 可在新目录预览配置，不会注册登录任务。
- 在仓库根目录运行 Python 3.15 的 `python -I -B tests/test_feed.py` 和 Node.js 的 `node tests/stack-actions.cjs` 可离线回放状态及模拟焦点切换。安装 PyQt6 后可用 `python -I -B tests/test_taskbar_transition.py` 离屏检查工作区过渡及分区顺序。用 AutoHotkey v2 运行 `tests/Test-AltResize.ahk` 可验证调宽区域、Alt+Z 和左 Win 单按状态。用 PowerShell 7 运行 `./tests/Test-Portable.ps1 -Root <隔离目录>` 可检查已准备的配置及缺件拦截，成品目录加 `-Built`。
- Rust 源码在 vendor/komorebi，使用 Rust 1.96 MSVC 和 Cargo.lock。窗口管理集成测试可能操作桌面，应在专用 Windows 测试会话中执行。发布前验证普通切焦点、快速三指往返、取消、跨区 Alt+Tab、单列拆分、Stack、全屏恢复及 YASB 断开重连。

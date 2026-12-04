<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="StayLid 图标">
</p>

<h1 align="center">StayLid</h1>

<p align="center">
  <strong>MacBook 合盖后保持运行，自动关闭内建屏幕省电。</strong>
</p>

<p align="center">
  <a href="README.md">English</a> · 简体中文 · <a href="docs/VERIFICATION.md">验证说明（英文）</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2011%2B%20(Universal)-blue" alt="平台">
  <img src="https://img.shields.io/badge/version-v1.0.2-green" alt="版本">
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-orange" alt="Swift">
  <img src="https://img.shields.io/badge/点击处理-主线程~3--5ms-brightgreen" alt="点击菜单栏的主线程处理耗时">
  <img src="https://img.shields.io/badge/model--checked-295%2C986%20abstract%20states-blueviolet" alt="模型检验">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="许可证">
</p>

<p align="center">
  <img src="docs/preview-dark-zh.png" width="260" alt="StayLid 暗色控制中心面板">
  &nbsp;&nbsp;
  <img src="docs/preview-light.png" width="260" alt="StayLid 浅色自定义定时抽屉">
  &nbsp;&nbsp;
  <img src="docs/preview-settings.png" width="260" alt="StayLid 设置页">
</p>

---

## 简介

**StayLid** 是一款轻量、纯 Swift 原生开发的 macOS 控制中心风格菜单栏工具，让你合上 MacBook 屏幕盖子后电脑仍能继续运行——适合后台下载、本地服务、AI Agent、SSH 会话、编译渲染与自动化任务。

合盖时，StayLid 直接在进程内通过 `DisplayServices` 关闭内建屏幕背光，开盖瞬间恢复原亮度。休眠、定时、电量与背光的判断逻辑已抽离为零 IO 的纯函数核心（`Sources/StayLidCore.swift`），覆盖 **57 项回归检查**、**10,000 组随机序列（369,984 次状态转移）** 以及 **295,986 个抽象状态（8,470,034 次转移）** 的完整 BFS 模型检验。这些是自动化测试，不是数学证明，覆盖的是核心逻辑而非与系统交互的外壳；已覆盖与未覆盖的范围见 [docs/VERIFICATION.md](docs/VERIFICATION.md)。

> **致谢上游**：StayLid 受开源项目 [1073020318-cell/nosleep-mac](https://github.com/1073020318-cell/nosleep-mac)（MIT 协议，© 2026 龙皇）启发，并在其代码基础上发展而来，已完成纯 Swift 全面重构并作为独立中英双语项目持续维护。

---

## 什么情况下适合使用 StayLid？

<p align="center">
  <img src="docs/use-cases-zh.svg" width="840" alt="StayLid 工作原理与适用场景">
</p>

- **AI Agent 与长时间编译构建** — 后台运行 AI 编程 Agent、Xcode/Swift 编译、Docker 构建或本地模型训练，合盖放在桌面即可持续执行。
- **过夜大文件下载与网盘同步** — 镜像下载、云盘备份或时间机器同步时合上屏幕，既防灰又不亮屏扰眠。
- **本地开发服务与 SSH 隧道** — 离开工位或抱去会议室期间，保持本地服务、Webhook 和 SSH 会话不断线。
- **合盖听歌与极简桌面** — 合盖外接音响/AirPlay 播放音乐，或无需外接显示器就能合盖收纳在桌面支架上运行。
- **不适合的场景** — 请勿在开启状态下将 MacBook 装入背包或内胆包（合盖保持运行时机器仍在发热，需保持通风）。

---

## 性能与响应优化

<p align="center">
  <img src="docs/perf-zh.svg" width="840" alt="StayLid v1.0.1 与 v1.0.2 性能对比">
</p>

StayLid v1.0.2 在 Apple Silicon 真机上针对菜单打开路径、状态读取与每秒重绘逐项做了测量与优化：

| 指标 | 优化前（v1.0.1 / 子进程方式） | 优化后（v1.0.2） | 优化手段 |
|---|---|---|---|
| **点击菜单栏主线程耗时** | `~300–520 ms` | **`~3–5 ms`**（**快 ~60–170×**） | 将阻塞主线程的 `SMAppService.mainApp.status`（单次 `~241 ms`，最多调用 2 次）迁出至串行后台队列并缓存；以预热非激活 `StatusPanel` 取代冷建 `NSPopover`，改为鼠标按下即开 |
| **合盖与休眠状态读取** | `~82 ms`（拉起 `pmset -g` 子进程；StayLid 仅作兜底） | **`~0.005 ms`**（自 v1.0.0 起即为进程内读取） | 进程内直读 IOKit（`IOPMrootDomain` 的 `SleepDisabled` 与 `AppleClamshellState`），在测试机上比子进程快约 16,000 倍；v1.0.2 把周期同步中极少触发的 `pmset -g` 兜底移出主线程。每次运行 `./scripts/test.sh` 都会本地复测（校验要求 >100×） |
| **图标渲染磁盘读取** | `~4.0 ms` / 次 | 首次加载后 **`~0 ms`** | 将每次 SwiftUI 渲染重复 `NSImage(contentsOfFile:)` 读盘改为静态内存缓存 |
| **主界面默认高度** | `540–704 pt` | **`~227 pt`**（**瘦身 ~60%**） | 聚焦高频操作的主面板 + 固定高度定时条（启停定时零高度跳动），设置（`⌘,`）与关于拆分为完整展开的子页 |
| **打开时是否激活应用** | 强制激活 StayLid（`NSApp.activate`） | **不激活应用** | 无边框 `.nonactivatingPanel` 悬浮在全屏应用上方，打开时不激活 StayLid，你的编辑器或终端仍是前台应用；面板仅在打开期间接收键盘输入，确认对话框仍会切到前台 |
| **每秒倒计时重绘范围** | 每秒触发整棵视图树刷新 | **仅 1 Hz 叶子视图刷新** | 独立 `TickClock` 只驱动五个小叶子视图（圆环进度、剩余时间、「至…」时刻、已运行时长、自定义定时预览），且仅在面板打开时运行；其余界面不随每秒时钟重绘 |

> 上述主线程弹窗耗时、图标读盘与 `SMAppService` XPC 耗时均在 Apple Silicon MacBook 真机上实测获得，不同机型与系统负载下会有波动；IOKit 与 `pmset -g` 的对比基准会随 `./scripts/test.sh` 在你本机实时复测。

---

## 功能特性

- **按下即开的非激活控制中心面板 & 三态猫头鹰** — 预热磨砂浮窗在鼠标按下瞬间响应且不激活 StayLid（当前应用仍在前台），再次点击菜单栏图标或按 `Esc` 即可关闭；顶部圆形猫头鹰开关搭配平滑无浮夸感的原生弹簧与触觉反馈，状态栏实时展示**按真实电量比例填充的动态电池图标**（`0%–100%` + 接通电源闪电）、合盖状态与本次运行时长。右键（或 Option+左键）点击菜单栏猫头鹰可一键快速开关。
- **紧凑定时条 & 内联自定义抽屉** — 支持快捷预设（`30m / 1h / 2h / 4h / 8h`），或展开抽屉设置任意时长（`1 分钟 – 24 小时`，自适应 `5m / 15m / 30m` 步进，按住 `⌥` 精确调 `1 分钟`）与指定关闭时刻（支持直接键盘输入、夏令时及跨零点自动顺延）。运行中在猫头鹰外圈显示圆环进度，并支持一键 `+15m` / `+30m` 续时。
- **菜单栏实时倒计时角标** — 可选在菜单栏猫头鹰旁直接显示紧凑剩余时间（如 `1h30m` / `42m`）。
- **全局快捷键（`⌃⌥⌘L`）** — 基于 Carbon `RegisterEventHotKey`（无需辅助功能权限），任意应用内一键切换 StayLid，支持在设置页随时开关。
- **低电量保护（自动暂停 & 自动恢复）** — 除 `关 / 10% / 20% / 30%` 预设外支持 **自定义电量阈值（`5% – 80%`）**；用电池时电量降到阈值及以下自动暂停并保留原开启状态与定时的原定结束时间（暂停期间定时照常走，若先到期则不再恢复），接通电源或电量回升（`+5%` 滞回防抖）后自动重新开启。
- **事件驱动合盖熄屏 & 开盖秒亮** — 通过 IOKit 订阅 `IOPMrootDomain` 合盖事件，进程内直接控制内建屏背光；定时到期或低电量合盖睡眠前自动先恢复亮度，避免开盖黑屏。
- **系统重启 / 注销 / 升级自动恢复** — 遇到系统重启、注销或升级替换时，退出前先安全恢复正常休眠，下次 StayLid 启动时自动恢复开启（自动跳过已过期定时并遵守低电量保护）。请开启「开机自动启动」（macOS 13+），登录后才会自动完成；macOS 11–12 需自行把 StayLid 加入登录项或手动打开。手动关闭或手动退出会清除恢复标记，下次不会自动开启。
- **完整中英双语界面** — 默认自动跟随 macOS 系统语言，支持在设置页（`⌘,`）一键切换 `自动 / EN / 中文`。
- **一键干净卸载** — 独立隔离在设置页底部防误触；确认恢复正常休眠、经系统授权删除免密配置、清理偏好设置与日志，并将 App 移到废纸篓。

---

## 安装方法

### 方式一：下载预编译 DMG 安装包（推荐）

1. 前往 **[Releases](https://github.com/H4Ha/StayLid/releases)** 下载最新版 `StayLid_v1.0.2.dmg`（Apple Silicon + Intel 通用版）。
2. 双击打开 DMG，按窗口箭头指引将 **StayLid.app** 拖入右侧 **Applications（应用程序）** 文件夹。
3. 从「应用程序」文件夹（或聚焦搜索）打开 **StayLid**。

### 首次打开说明（Gatekeeper）

StayLid 为开源软件，使用 ad-hoc 本地签名（无付费苹果开发者证书），首次打开会被 macOS 拦截：

- **macOS 15 及以后**：双击后点「完成」，再到「系统设置 → 隐私与安全性」页面底部点「仍要打开」。
- **macOS 14 及以前**：右键点击 `StayLid.app` → 选择「打开」→ 确认「打开」。
- 或在终端执行：
  ```bash
  xattr -cr /Applications/StayLid.app
  ```

首次开启 StayLid 时会请求输入一次管理员密码以写入最小权限免密配置，之后开关不再需要密码。

### 方式二：从源码构建与验证

构建仅需 Xcode 命令行工具（`xcode-select --install`），无任何第三方依赖；测试脚本另外会用到命令行工具自带的 `python3`：

```bash
git clone https://github.com/H4Ha/StayLid.git
cd StayLid

# 构建通用版 .app（arm64 + x86_64，最低支持 macOS 11.0）
./scripts/build.sh

# 构建带拖拽指引界面的 DMG 安装包
./scripts/build.sh dmg

# 运行离线验证套件（57 项回归检查 + 10,000 组随机序列 + 295,986 个抽象状态的 BFS 模型检验 + 13 项 Shell 集成校验）
./scripts/test.sh
```

---

## 安全与架构说明

- **最小权限免密规则**：写入 `/etc/sudoers.d/staylid-<uid>`，仅允许**当前账户**免密执行两条固定命令：
  ```text
  #<uid> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
  ```
- **写入前强制校验**：先写临时文件并通过 `visudo -cf` 校验通过后才替换，避免破坏系统 sudo 配置。
- **旧版 `nosleep-mac` 安全升级兼容**：若本机存在旧版 `nosleep-mac`（≤ v1.6）遗留的宽泛免密规则（`/etc/sudoers.d/nosleep`，内容为 `ALL ALL=NOPASSWD: /usr/bin/pmset`，允许任何账户免密执行 pmset 的所有功能），StayLid 会在启动时提示把它换成上面的最小权限规则（需要管理员密码）。只有内容完全一致时才会删除旧文件；本机其他仍在用旧版的账户需要重新授权。「卸载」也会删除这个内容完全一致的旧文件。
- **零联网 / 零上报**：全程纯本地运行，无任何网络请求。
- **不在 `/tmp` 写脚本**：合盖、电量、背光处理均在原生 Swift 进程内完成。只会按绝对路径调用固定的系统工具：`/usr/bin/sudo /usr/bin/pmset -a disablesleep 0|1`、`/usr/bin/pmset -g` 与 `sleepnow`、（如存在）一次性用 `/usr/bin/pkill` 停掉旧版 nosleep-mac 脚本，以及通过 macOS 管理员密码框运行的脚本：安装/删除免密规则的脚本，以及仅在退出时免密命令失败才会运行的 `/usr/bin/pmset -a disablesleep 0`。

17 条不变量及各自的检验方式、测试未覆盖的范围、已发现并修复的缺陷，以及 16 个历史 Bug 与检验项的对应关系，详见（英文）**[docs/VERIFICATION.md](docs/VERIFICATION.md)**。

---

## 限制与安全提示

- **强制退出或崩溃后系统仍处于「不休眠」。** 如果 StayLid 在开启状态下被强制退出（`kill -9`）或崩溃，macOS 会继续保持不休眠，且不再有人关背光、看电量。请重新打开 StayLid（它会接管当前状态，可再关闭），或在终端执行 `sudo pmset -a disablesleep 0`。
- **发热。** 合盖保持运行的 Mac 仍在发热，开启期间不要把它放进包或内胆里。
- **低电量保护只在 StayLid 运行时生效**；在电量已不高于阈值时选择「仍然开启」，这次不会自动暂停，直到接上电源或电量回到阈值以上。
- **背光控制使用苹果私有框架 `DisplayServices`。** 如果未来 macOS 改动它，StayLid 仍能保持不休眠，但会提示「无法控制屏幕亮度，合盖后屏幕可能不灭」。
- **外接显示器合盖模式。** macOS 自己关闭内建屏幕时（合盖并外接显示器），StayLid 不会去关背光。
- **不要与 nosleep-mac 同时运行。** 两者切换的是同一个系统设置。请先退出 nosleep-mac：StayLid 启动时会停止 nosleep-mac ≤ v1.6 的 `/tmp/nosleep_lidwatch.sh` 脚本并删除你名下的 `/tmp/nosleep_*` 文件。nosleep-mac v1.7 分支版本写入的 `/etc/sudoers.d/nosleep-<uid>` StayLid 不会碰，请用那个 App 自己的卸载功能删除。

---

## 系统要求

- **macOS 11.0 (Big Sur)** 及以上
- **Apple Silicon**（M1 及之后）与 **Intel** Mac 通用（Universal Binary）
- 首次开启时需输入一次管理员密码

---

## 项目结构

```text
StayLid/
├── Sources/
│   ├── StayLidCore.swift              # 零 IO 纯函数状态机核心与 UI 辅助逻辑
│   └── StayLid.swift                  # 非激活控制中心面板、IOKit/DisplayServices/快捷键壳层
├── Resources/
│   ├── AppIcon.png                    # 1024x1024 macOS 应用图标源文件
│   ├── dmg-background.tiff            # HiDPI (1x + 2x) 拖拽安装指引背景
│   ├── Info.plist                     # App Bundle 配置
│   ├── QuickStart.txt                 # DMG 内置双语快速说明
│   ├── en.lproj/InfoPlist.strings
│   └── zh-Hans.lproj/InfoPlist.strings
├── scripts/
│   ├── build.sh                       # Universal Binary 构建与拖拽指引 DMG 打包脚本
│   └── test.sh                        # 高速离线验证套件入口
├── tests/
│   └── verify/
│       ├── main.swift                 # 57 项回归检查、10,000 组随机序列测试与 BFS 模型检验
│       └── shell_checks.swift         # sudoers 脚本、猫头鹰图标、SF 符号、双语与 IOKit 基准
├── docs/
│   ├── VERIFICATION.md                # 不变量、测试覆盖范围与缺陷修复记录
│   ├── perf-en.svg                    # 性能对比可视化图（英文）
│   ├── perf-zh.svg                    # 性能对比可视化图（中文）
│   ├── use-cases-en.svg               # 适用场景与原理图（英文）
│   ├── use-cases-zh.svg               # 适用场景与原理图（中文）
│   ├── preview-dark.png
│   ├── preview-dark-zh.png
│   ├── preview-light.png
│   └── preview-settings.png
├── README.md
├── README_zh.md
└── LICENSE
```

---

## 致谢

衷心感谢 **[1073020318-cell](https://github.com/1073020318-cell/nosleep-mac)** 开源了最初的 `nosleep-mac`（MIT 协议），为 StayLid 提供了灵感与起点。

## 开源协议

[MIT License](LICENSE) — 可自由使用、修改与分发，但须保留版权与许可声明。

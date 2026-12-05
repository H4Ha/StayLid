<p align="center">
  <img src="Resources/AppIcon.png" width="120" height="120" alt="StayLid 图标">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/wordmark-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/wordmark-light.svg">
    <img src="docs/wordmark-light.svg" width="156" alt="StayLid">
  </picture>
</p>

<p align="center">
  <strong>MacBook 合盖后保持运行，自动关闭内建屏幕省电。</strong>
</p>

<p align="center">
  <a href="README.md">English</a> · 简体中文 · <a href="docs/VERIFICATION.md">验证说明（英文）</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2011%2B%20(Universal)-blue" alt="平台">
  <img src="https://img.shields.io/badge/version-v1.1.1-green" alt="版本">
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-orange" alt="Swift">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="许可证">
</p>

<p align="center">
  <img src="docs/showcase-zh.png" width="840" alt="StayLid 界面总览：主面板与状态栏图标、内联自定义定时、保护与自定义设置">
</p>

<details>
<summary><strong>▶ 观看 90 秒宣传片（1080p，含配乐）</strong></summary>

https://github.com/user-attachments/assets/34e17ece-5f88-4a55-a0a7-3afadd959898

</details>

---

## 简介

**StayLid** 是一款轻量、纯 Swift 原生开发的 macOS 控制中心风格菜单栏工具，让你合上 MacBook 屏幕盖子后电脑仍能继续运行——适合后台下载、本地服务、AI Agent、SSH 会话、编译渲染与自动化任务。

合盖时，StayLid 直接在进程内通过 `DisplayServices` 关闭内建屏幕背光，开盖瞬间恢复原亮度。休眠、定时、电量/仅插电、过热保护、URL 命令解析、快捷键校验与背光决策全部收口在零 IO 的纯函数核心（`Sources/StayLidCore.swift`），覆盖 **84 项确定性回归检查**、**25,000 组随机序列（950,622 次状态转移）+ 50,000 次辅助属性测试**，以及基于规范化有限抽象的 **3,038,498 个抽象状态（276,757,206 次转移）** 多核位压缩 BFS 模型检验。这些是自动化测试而非数学证明，主要覆盖纯函数核心而非系统交互壳层（壳层另由 **22 项离线集成校验** 覆盖）；详细覆盖与未覆盖边界见 [docs/VERIFICATION.md](docs/VERIFICATION.md)。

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

## 性能与响应表现

<p align="center">
  <img src="docs/highlights-zh.svg" width="840" alt="StayLid 性能与响应表现">
</p>

StayLid 采用纯原生 Swift 与 AppKit 构建，保持即点即开、轻盈省电且不打断当前工作：

| 维度 | 表现 / 实测数据 | 实现方式 |
|---|---|---|
| **点击菜单栏主线程耗时** | **`~3–5 ms`** | 启动后预热常驻单例 `StatusPanel`，鼠标按下即开；`SMAppService.mainApp.status` 在后台串行队列异步查询并缓存 |
| **合盖与休眠状态读取** | **`~0.005 ms`** | 进程内直读 IOKit（`IOPMrootDomain` 的 `SleepDisabled` 与 `AppleClamshellState`），不依赖拉起 `pmset -g` 子进程（约 `82 ms`，仅作后台兜底）；每次运行 `./scripts/test.sh` 都会本地复测（校验要求 >100×） |
| **免密规则存在检查** | **`~30 ns`**（缓存命中） | 通过内核 `EVFILT_VNODE` 监听 `/etc/sudoers.d` 与规则文件变化并失效内存缓存，比每次磁盘 `stat`/`open` **快 1,000× 以上** |
| **图标与矢量渲染** | 首次加载后 **`~0 ms`** | `AppIcon.icns`、18 pt 菜单栏猫头鹰与 24 pt 主控猫头鹰矢量静态常驻内存缓存，渲染期零重复读盘与光栅化 |
| **紧凑主面板布局** | **`316 pt` 宽** | 静谧精密仪表风格控制中心面板 + 固定 56 pt 主控行与定高定时卡片（启停定时零高度跳动）、按住 `⌘` 浮现键帽提示，以及独立设置（`⌘,`）与关于页 |
| **打开时是否激活应用** | **不激活应用** | 无边框 `.nonactivatingPanel` 悬浮在全屏应用上方，打开时不激活 StayLid，你的编辑器或终端始终保持前台；面板仅在打开期间接收键盘输入，确认对话框仍会切到前台 |
| **后台自适应定时唤醒** | **8 小时 1–540 次定时唤醒** | 面板关闭时，定时器不再每秒唤醒：开启菜单栏角标时，仅在角标分钟数变化时唤醒，最后 60 秒每秒一次（8 小时定时约 540 次，而非 28,800 次；此为设计值，由回归检查 S84 校验）；关闭角标时只在到期时安排一次唤醒。其余情况下 1 Hz 刷新仅在面板打开时运行（隔离在 5 个小叶子视图）。另有每 15 秒一次的状态同步（8 小时约 1,920 次）保持不变 |
| **真机内存、CPU 与功耗** | **`~34 MB` · `0.0%` CPU** | Apple M1 真机 `top` 实测（面板关闭）：主进程物理内存约 `34 MB`（RSS 随内存压力浮动，约 `9–18 MB`；实测于 v1.1.0）、`0.0%` CPU、`0.0` 能耗影响、每 15 秒约 `1` 次唤醒；仅开启时拉起的 `--watchdog` 辅助进程物理内存约 `1.7 MB`、`0.0%` CPU、`0` 次唤醒 |

> 上述硬件耗时与资源占用均在 Apple M1 MacBook 真机上实测获得，不同机型与系统负载下会有波动；可在本机运行 `./scripts/test.sh` 复测 IOKit / vnode 速度，或运行 `./scripts/bench.sh` 实时采集 CPU、内存、唤醒次数与能耗影响。

---

## 功能特性

- **按下即开的非激活控制中心面板 & 四态主控** — 预热磨砂浮窗（`316 pt`）在鼠标按下瞬间响应且不激活 StayLid（当前应用仍在前台），支持完整键盘操作（`Space` 开关、`1–5` 定时预设、`T` 自定义定时、`⌘,` 设置、`Esc` 关闭，按住 `⌘` 显示键帽提示）；顶部圆形猫头鹰开关搭配动态真实电量电池图标（`0%–100%` 填充 + 充电闪电 + 剩余续航时间）、合盖状态与本次运行时长。右键（或 Option+左键）点击菜单栏猫头鹰可一键快速开关。
- **紧凑定时条 & 内联自定义抽屉** — 支持快捷预设（`30m / 1h / 2h / 4h / 8h`），或展开抽屉设置任意时长（`1 分钟 – 24 小时`，自适应 `5m / 15m / 30m` 步进，按住 `⌥` 精确调 `1 分钟`）与指定关闭时刻（支持直接键盘输入、夏令时及跨零点自动顺延）。运行中在猫头鹰外圈显示圆环进度，并支持一键 `+15m` / `+30m` 续时。
- **菜单栏实时倒计时角标** — 可选在菜单栏猫头鹰旁直接显示紧凑剩余时间（如 `1h30m` / `42m`）。
- **自定义全局快捷键录制器** — 在设置页直接录制任意全局热键（默认 `⌃⌥⌘L`，可一键清空关闭），基于 Carbon `RegisterEventHotKey`，无需辅助功能权限。
- **低电量保护 & 仅插电模式（AC Only）** — 统一刻度支持 `关` → `5%–80%` → `仅插电`；用电池时达到阈值（或仅插电模式下拔掉电源）自动暂停并保留原开启状态与定时结束时间，接通电源或电量回升（`+5%` 滞回防抖）后自动重新开启。
- **过热自动暂停（Thermal Guard）** — 监听 macOS `ProcessInfo.thermalState`，系统热压力达到「过热（Critical）」时自动暂停，降温至「偏热（Fair）」或「正常（Nominal）」后自动恢复（默认开启，可在设置页关闭）。
- **可选 URL 自动化（`staylid://`）** — 出于安全默认关闭，在设置页开启后即可通过 Raycast、Alfred、快捷指令或命令行脚本控制 StayLid（`staylid://on`、`staylid://on?minutes=60`、`staylid://off`、`staylid://toggle`、`staylid://timer?minutes=90`）。
- **事件驱动合盖熄屏 & 开盖秒亮** — 通过 IOKit 订阅 `IOPMrootDomain` 合盖事件，进程内直接控制内建屏背光；定时到期或低电量合盖睡眠前自动先恢复亮度，避免开盖黑屏。
- **系统重启 / 注销 / 升级自动恢复** — 遇到系统重启、注销或升级替换时，退出前先安全恢复正常休眠，下次 StayLid 启动时自动恢复开启（自动跳过已过期定时并遵守低电量保护）。请开启「开机自动启动」（macOS 13+），登录后才会自动完成；macOS 11–12 需自行把 StayLid 加入登录项或手动打开。手动关闭或手动退出会清除恢复标记，下次不会自动开启。
- **完整中英双语界面** — 默认自动跟随 macOS 系统语言，支持在设置页（`⌘,`）一键切换 `自动 / EN / 中文`。
- **一键干净卸载** — 独立隔离在设置页底部防误触；确认恢复正常休眠、经系统授权删除免密配置、清理偏好设置与日志，并将 App 移到废纸篓。

---

## 安装方法

### 方式一：下载预编译 DMG 安装包（推荐）

1. 前往 **[Releases](https://github.com/H4Ha/StayLid/releases)** 下载最新版 `StayLid_v1.1.1.dmg`（Apple Silicon + Intel 通用版），可选一并下载 `StayLid_v1.1.1.dmg.sha256` 校验完整性：
   ```bash
   shasum -a 256 -c StayLid_v1.1.1.dmg.sha256
   ```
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

# 构建带拖拽指引界面的 DMG 安装包 + .sha256 校验文件
./scripts/build.sh dmg

# 运行离线验证套件（84 项回归检查 + 25,000 组随机序列 + 50,000 辅助属性 + 304 万抽象状态多核 BFS + 22 项 Shell 校验）
./scripts/test.sh

# 实时采集本机内存、CPU、唤醒次数与能耗影响（只读无副作用）
./scripts/bench.sh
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

28 条不变量及各自的检验方式、测试未覆盖的范围、已发现并修复的缺陷，以及 22 个历史 Bug 与检验项的对应关系，详见（英文）**[docs/VERIFICATION.md](docs/VERIFICATION.md)**。

---

## 限制与安全提示

- **崩溃恢复看门狗：能做什么、不能做什么。** 仅当 StayLid 处于开启状态时（关闭或暂停时没有辅助进程），主进程会通过私有管道拉起一个很小的 `--watchdog` 辅助进程（物理内存约 `1.7 MB`、`0.0%` CPU、`0` 次空闲唤醒）。正常关闭或退出时，主进程会先通知它退出。若 StayLid 崩溃或被强制结束（`kill -9`），管道随之关闭，辅助进程会执行 `/usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0` 恢复正常休眠，前提是免密配置仍然存在。以下情况它帮不上忙：辅助进程也一并被结束（`killall -9 StayLid` 会同时结束两者，因为进程名相同）、内核崩溃或强制断电；这时系统会保持「不休眠」，需要重新打开 StayLid 或在终端执行 `sudo pmset -a disablesleep 0`。辅助进程只恢复休眠设置：如果 StayLid 是在合盖状态下意外退出的，开盖后内建屏幕可能仍是黑的，按一下亮度键或重新打开 StayLid 即可。已保存的「开启」选择会保留，所以下次启动 StayLid 时它会自动重新开启（定时已到期或电量/过热保护生效时除外）。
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
│   ├── QuickStart.txt                 # 双语快速使用说明
│   ├── en.lproj/InfoPlist.strings
│   └── zh-Hans.lproj/InfoPlist.strings
├── scripts/
│   ├── build.sh                       # Universal Binary 构建、拖拽指引 DMG 与 SHA-256 打包脚本
│   ├── test.sh                        # 高速离线验证套件入口
│   └── bench.sh                       # 只读真机内存、CPU 与空闲唤醒采集脚本
├── tests/
│   └── verify/
│       ├── main.swift                 # 84 项回归检查、25k 随机序列与多核位压缩 BFS 模型检验
│       └── shell_checks.swift         # 22 项校验：sudoers、看门狗、vnode 缓存、猫头鹰缓存、SF 符号、双语与 IOKit 基准
├── docs/
│   ├── VERIFICATION.md                # 不变量、测试覆盖范围与缺陷修复记录
│   ├── wordmark-light.svg             # StayLid 官方矢量字标（浅色模式）
│   ├── wordmark-dark.svg              # StayLid 官方矢量字标（深色模式）
│   ├── highlights-en.svg              # 性能与响应表现图（英文）
│   ├── highlights-zh.svg              # 性能与响应表现图（中文）
│   ├── use-cases-en.svg               # 适用场景与原理图（英文）
│   ├── use-cases-zh.svg               # 适用场景与原理图（中文）
│   ├── showcase-en.png                # 三栏界面总览图（英文）
│   ├── showcase-zh.png                # 三栏界面总览图（中文）
│   ├── preview-dark.png
│   ├── preview-dark-zh.png
│   ├── preview-light.png
│   ├── preview-light-zh.png
│   ├── preview-settings.png
│   └── preview-settings-zh.png
├── README.md
├── README_zh.md
└── LICENSE
```

---

## 致谢

灵感源自开源项目 **[1073020318-cell/nosleep-mac](https://github.com/1073020318-cell/nosleep-mac)**，感谢原作者分享最初的想法。

## 开源协议

[MIT License](LICENSE) — 可自由使用、修改与分发，但须保留版权与许可声明。

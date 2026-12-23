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
  <strong>合上盖子，依然让你的 MacBook 安全持续运行。</strong>
</p>

<p align="center">
  <a href="README.md">English</a> | 简体中文 | <a href="docs/AGENTS.md">AI Agent 指南（英文）</a> | <a href="docs/VERIFICATION.md">验证说明（英文）</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2011%2B%20(Universal)-blue" alt="平台">
  <img src="https://img.shields.io/badge/version-v1.5.0-green" alt="版本">
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-orange" alt="Swift">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="许可证">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/showcase-zh-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/showcase-zh-light.png">
    <img src="docs/showcase-zh-light.png" width="840" alt="StayLid v1.4.0 界面预览：运行中倒计时圆环与立即熄灭屏幕、staylid 命令行、以及自定义定时与单次合盖">
  </picture>
</p>

<details>
<summary><strong>观看 2 分钟宣传片（1080p，含配乐）</strong></summary>

https://github.com/user-attachments/assets/9c3b8b22-f21f-4602-8f21-f092300e9e4d

</details>

---

## 简介

**StayLid** 是一款纯 Swift 编写的 macOS 菜单栏工具与命令行程序，无需外接显示器或电源欺骗器，即可让 MacBook 在合盖后继续运行。合上屏幕时，StayLid 会通过 macOS 的 `DisplayServices` 框架将内建屏幕背光降为零；打开屏幕时，原本亮度即刻恢复。

整体交互贴近 macOS 原生控制中心：点击即开且不抢占当前应用焦点，支持开盖主动息屏、可选「开盖时保持屏幕常亮」、「单次合盖」、每日定时日程、拔电防忘交互通知、合盖立即锁屏与任务级 `staylid` 命令行保活，内置低电量、过热保护与崩溃恢复看门狗，零第三方依赖、全程零联网。

> [!NOTE]
> **为什么开着盖子放一会儿，屏幕还是会自动黑掉？**
> 默认情况下，StayLid 只阻止**整机休眠**，刻意保留 macOS 自己的**闲置关闭显示器与自动锁屏**策略以省电护屏——你的后台构建、下载、AI 任务与服务全程都在正常运行，电脑并没有休眠。如果你希望开盖时屏幕也保持常亮（如当监控屏或看看板），可在 **设置 → 电源与屏幕** 中开启 **开盖时保持屏幕常亮**；也可以直接点击该开关下方的 **锁定屏幕** 快捷入口调整 macOS 闲置息屏等待时间。

---

## 工作原理与适用场景

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/use-cases-zh-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/use-cases-zh-light.svg">
    <img src="docs/use-cases-zh-light.svg" width="840" alt="StayLid 工作原理与日常使用场景">
  </picture>
</p>

---

## 让 AI Agent 自动使用 StayLid

常用 Claude Code、Codex、Cursor 或 Gemini 跑长构建、测试或训练任务？仓库内置了面向 AI Agent 的专用自动化手册 **[docs/AGENTS.md](docs/AGENTS.md)**（涵盖 `staylid run` / `staylid watch` 任务级租约、`staylid status` 解析、错误码与安全红线）。直接将下面这条提示词发给你的 AI 助手即可：

```text
在这台 Mac 上执行长时间构建、测试、下载或训练任务前，请先阅读 https://raw.githubusercontent.com/H4Ha/StayLid/main/docs/AGENTS.md（如果本地仓库有 docs/AGENTS.md 则直接读取），并使用 StayLid 的任务级命令行租约（staylid run --label "<任务名>" -- <命令> 或 staylid watch <pid>）在任务期间保持合盖不休眠，同时严格遵守电量与温控保护规则。
```

---

## 安装方法

### 通过 Homebrew 安装（推荐）

```bash
brew tap h4ha/staylid
brew install --cask staylid
```

一次自动安装 `StayLid.app` 到「应用程序」并将 `staylid` 命令行链接进 Homebrew `bin` 目录。后续升级只需执行 `brew upgrade --cask staylid`。

### 下载预编译 DMG

1. 前往 **[GitHub Releases](https://github.com/H4Ha/StayLid/releases)** 下载 **`StayLid_v1.5.0.dmg`**（Apple Silicon 与 Intel 通用版），可选一并下载 `StayLid_v1.5.0.dmg.sha256` 校验文件完整性：
   ```bash
   shasum -a 256 -c StayLid_v1.5.0.dmg.sha256
   ```
2. 双击打开 DMG，将 **StayLid.app** 拖入 **Applications（应用程序）** 文件夹。
3. 从「应用程序」或聚焦搜索启动 **StayLid**。

#### 首次打开说明（Gatekeeper）

StayLid 为开源软件，使用本地 ad-hoc 签名（不含付费 Apple 开发者证书），首次启动会触发 macOS 安全拦截：

- **macOS 15 及以上**：双击打开后点「完成」，随后在「系统设置 → 隐私与安全性」底部点击「仍要打开」。
- **macOS 14 及以下**：右键点击 `StayLid.app` → 选择「打开」→ 再次确认「打开」。
- **终端快捷放行**：
  ```bash
  xattr -cr /Applications/StayLid.app
  ```

首次启动（尚未配置规则时）会打开简洁的三步使用向导，把免密规则、唤醒 Helper、通知、开机自启与 `staylid` 命令行整合为一张预勾选清单，点击「授权」前不会自动弹出管理员密码框；后续可随时在 **设置 → 通用 → 使用向导** 重看。

### 从源码构建、验证与 Homebrew Cask 模板

仅需安装 Xcode 命令行工具（`xcode-select --install`），无任何第三方依赖；测试脚本会用到命令行工具自带的 `python3`。

```bash
git clone https://github.com/H4Ha/StayLid.git
cd StayLid

# 构建通用版 .app（arm64 + x86_64，支持 macOS 11.0+）
./scripts/build.sh

# 构建带拖拽指引的 DMG 安装包及 .sha256 校验文件
./scripts/build.sh dmg

# 从校验后的 DMG 生成带 SHA-256 的 Homebrew Cask（build/staylid.rb）
./scripts/render-cask.sh

# 运行完整离线验证套件
./scripts/test.sh

# 采集本机实时 CPU、内存、空闲唤醒与能耗（只读无副作用）
./scripts/bench.sh
```

仓库内置失败关闭的 Homebrew Cask 模板 [`packaging/homebrew/staylid.rb.in`](packaging/homebrew/staylid.rb.in)，同时安装 `StayLid.app` 与 `staylid` 命令行；`./scripts/render-cask.sh`（发布工作流也会自动运行）会核验 DMG 的 SHA-256 并输出用于 **[H4Ha/homebrew-staylid](https://github.com/H4Ha/homebrew-staylid)** 的 `build/staylid.rb`。

---

## 核心功能

### 操控、息屏与定时
- **原生非激活控制面板**：预热常驻的 `336 pt` 半透明浮窗，鼠标按下瞬间展开且悬浮于全屏应用上方，不会抢走编辑器或终端的前台焦点。右键（或 `⌥`+左键）点击菜单栏猫头鹰即可直接切换开关。设置页采用 **电源与屏幕 / 自动化 / 通用** 三标签分组布局，所有选项零滚动直达。
- **开盖立即熄灭屏幕**：在 StayLid 运行、开盖且支持内建屏幕亮度控制时，点击主页的 **立即熄灭屏幕**（或按快捷键 `D`）即可将内建屏幕背光归零，适合夜间跑任务或关灯听歌。确认弹窗会说明电脑保持运行、任意按键或触控板移动即刻亮屏；勾选 **以后直接熄屏，不再提示** 并确认后，后续点击不再重复提示。底层调用 `CGEventSource.secondsSinceLastEventType`（**无需输入监控权限**）。
- **开盖时保持屏幕常亮（可选）**：默认关闭，让 macOS 的闲置息屏计时器正常省电护屏且后台任务不中断（设置页内置一键跳转「系统设置 → 锁定屏幕」入口便于调整闲置息屏时间）。在 **设置 → 电源与屏幕** 中开启后，StayLid 运行且开盖期间会持有 `PreventUserIdleDisplaySleep` 保持屏幕常亮；合盖、主动点击「立即熄灭屏幕」或关闭 StayLid 时会自动释放。
- **单次合盖**：一键点选 **单次合盖**（或快捷键 `O`），本次合上盖子期间保持运行，等你下次再打开盖子时自动关闭（若有生效中的日程或命令行任务，则会继续保持运行），且绝不会在重启后复活。
- **不限时常亮、灵活定时与上次摘要**：支持一直保持运行、一键选择预设时长（`30m`、`1h`、`2h`、`4h`、`8h`），或展开内联抽屉自定义任意时长（`1 分钟 – 24 小时`，自适应 `5m / 15m / 30m` 步进，按住 `⌥` 点按可精确调 `1 分钟`）与指定结束时刻（支持键盘直接输入，自动处理跨零点与夏令时）。定时期间主控猫头鹰外圈显示进度环，支持一键 `+15m` / `+30m` 续时与菜单栏倒计时角标；关闭状态下主页安静显示上次运行时长与结束原因。
- **每日定时日程**：支持按每天 / 工作日 / 周末或自定义星期几自动开关（兼容跨夜窗口与夏令时切换），可选 **仅插电时生效**，使用零轮询边界 `DispatchSourceTimer`。窗口内手动关闭只抑制本次窗口，不影响次日自动生效。

### 电量、温控、隐私与崩溃守护
- **低电量暂停与仅插电模式**：统一档位覆盖 `关`、`5% – 80%` 到 `仅插电（AC Only）`。电量降至阈值（或仅插电模式下拔掉电源）时自动暂停并保留原开启状态与定时结束时刻，重新接电或电量回升 `+5%` 后自动恢复。
- **拔电防忘交互提醒**：默认开启（非仅插电模式下生效）。StayLid 运行期间拔掉电源线（包含休眠期间拔电）时，推送带柔和提示音、锁屏占位文案以及 **关闭 StayLid** 与 **继续保持** 一键按钮的通知，防止忘关直接装包；若系统通知被关闭，设置页会自动提示并提供一键跳转「系统设置 → 通知」。
- **合盖立即锁屏**：可选开关（默认关闭），通过 macOS `SACLockScreenImmediate` 在合盖瞬间立即锁屏保护隐私，同时后台任务不中断；若当前系统接口不可用会自动隐藏该项。
- **过热自动暂停（Thermal Guard）**：监听 macOS `ProcessInfo.thermalState`，系统进入「过热（Critical）」时自动暂停，降温回到「偏热（Fair）」或「正常（Nominal）」后自动恢复（默认开启，可在设置中关闭）。
- **按需崩溃恢复看门狗**：仅在 StayLid 开启时通过私有管道拉起极轻量的 `--watchdog` 辅助进程（约 `1.7 MB` 物理内存、`0.0%` CPU、`0` 次空闲唤醒），若主进程意外崩溃或被 `kill -9` 强杀，则自动恢复系统正常休眠并还原被调暗的屏幕亮度。适用边界详见[已知限制与安全提示](#已知限制与安全提示)。

### `staylid` 命令行与任务租约
在 **设置 → 自动化 → staylid 命令行** 一键安装软链接（优先写入 `/usr/local/bin/staylid`，不可写时写入 `~/.local/bin/staylid`，安装后会弹出可一键复制的 AI Agent 提示词；若已通过 Homebrew、手动或 AI Agent 安装在常见安装路径或应用继承的 `PATH` 中，设置页会自动识别并显示已安装状态与快捷复制入口）。命令行与主程序通过 `0700`/`0600` 权限、经 `getpeereid` 校验同 UID 的本地 Unix 域套接字通信。

```bash
# 在构建或备份命令运行期间自动保活（完整保留前台终端交互、Ctrl-C 与退出码；正常退出后默认缓冲 60 秒）
staylid run -- xcodebuild -scheme App build
staylid run --label "备份" --linger 2m -- rsync -av ~/Data /Volumes/Backup

# 监视单个 PID，或尽力跟踪进程树或进程组。已观测的进程退出或离开范围后，立即释放租约。
staylid watch 12345 --label "模型训练"
staylid watch --tree 12345 --label "构建树"
staylid watch --pgid 12345 --label "工作进程组"

# 面向多轮 AI Agent 的崩溃安全具名租约（滑动 + 固定硬上限双过期）
staylid lease acquire --key "agent-turn" --ttl 10m --max-ttl 4h --pid "$$" --json
staylid lease renew --key "agent-turn" --incarnation "<token>" --ttl 10m
staylid lease release --key "agent-turn" --incarnation "<token>"
staylid lease list --json

# 预约硬件 RTC 唤醒，默认仅插电时启动保活（模式 1 每次操作需要管理员授权；可选模式 2 免密）
staylid wake --at "2026-12-10T03:00:00-08:00" --hold 5m --label "nightly-build"
staylid wake --in 4h30m --hold 5m --label "nightly-build"
staylid wake list --json
staylid wake cancel wake-1a2b3c4d5e6f

# 直接控制与结构化状态查询
staylid status --json
staylid on
staylid on 90m
staylid on --until-open
staylid dim
staylid off --if-idle
staylid off
staylid toggle
staylid version
```

任务租约支持最多 32 个并行套接字与具名租约共享引用计数：最后一个租约正常退出时自动进入可配置的退出缓冲期（默认 `60s`，可在 **设置 → 自动化 → CLI 冷却缓冲** 调整或传 `--linger 0` 跳过），防止多轮 AI Agent 在相邻命令间隙意外合盖休眠；而崩溃、超时或绑定进程退出会立刻绕过缓冲。`staylid watch --tree <pid>` 和 `staylid watch --pgid <pgid>` 尽力跟踪最多 256 个同 UID 进程。发现第 257 个符合条件的进程或枚举失败时，会输出警告并标记覆盖不完整。进程在被发现前脱离，或进程组成员交接时未观测到重叠，都可能漏跟踪。对于分离运行的工作进程，请使用由任务主动管理的 `staylid lease`，或用 `staylid run` 运行会等待这些进程结束的监督程序。用户随时可以手动点击关闭接管，且纯命令行会话绝不会在重启后变成永久手动开启。若在无电池的台式 Mac 上使用命令行 `on` / `run` / `watch` / `lease`，请先将「低电量暂停」设为「关」以免因读不到电池状态而按安全策略拒绝。

### 省心的生命周期管理
- **重启、注销与升级自动恢复**：遇到系统重启、注销或应用升级替换时，退出前先安全恢复正常休眠，下次启动 StayLid 时自动还原可恢复的手动会话（自动跳过已过期定时并遵守电量/温控保护；一次性开盖关、纯日程与纯命令行会话不会在重启后变成永久手动常亮）。在 macOS 13+ 上开启「开机自动启动」即可自动衔接；macOS 11–12 需自行加入登录项或手动打开。
- **外观与中英双语自适应**：默认跟随 macOS 系统外观与语言，可在设置页（`⌘,`）即时切换 `自动 / 浅色 / 深色` 与 `自动 / EN / 中文`。
- **一键干净卸载**：位于设置页底部防误触区域；自动确认恢复正常休眠、经授权移除免密规则与受管 CLI 软链接、清理偏好设置与日志，并将应用移入废纸篓。

---

## 快捷键与 URL 自动化

### 面板快捷键与全局热键

面板打开时长按 `⌘` 会直接显示键帽提示。全局快捷键默认 `⌃⌥⌘L`，可在设置页自由录制或清空关闭——基于 Carbon `RegisterEventHotKey` 实现，**无需辅助功能权限**。

| 快捷键 | 功能 |
|---|---|
| `⌃⌥⌘L` *（可自定义）* | 在任意应用中全局开关 StayLid |
| `右键` / `⌥ + 左键` | 点击菜单栏猫头鹰直接一键开关 |
| `Space` | 开启或关闭 StayLid *（面板打开时）* |
| `1` – `5` | 快捷启动 `30m`、`1h`、`2h`、`4h`、`8h` 定时 |
| `T` | 展开或收起内联自定义定时抽屉 |
| `D` | 开盖立即熄灭内建屏幕 |
| `O` | 开启「单次合盖」模式（下次开盖自动结束） |
| `⌘,` / `Esc` | 打开设置页 / 关闭面板 |

### 可选 URL 自动化（`staylid://`）

出于安全默认关闭。在 **设置 → 自动化** 中开启 **URL 自动化** 后，即可在 Raycast、Alfred、快捷指令或 Shell 脚本中直接调用：

| URL | 效果 |
|---|---|
| `staylid://on` | 不限时开启 |
| `staylid://on?minutes=60` | 开启并定时 60 分钟 |
| `staylid://timer?minutes=90` | 设置或更新 90 分钟定时 |
| `staylid://until-open` | 开启「单次合盖」模式 |
| `staylid://dim` | 立即熄灭内建屏幕 |
| `staylid://off` | 关闭并恢复正常休眠 |
| `staylid://toggle` | 切换当前开关状态 |

---

## 性能与资源占用

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/highlights-zh-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/highlights-zh-light.svg">
    <img src="docs/highlights-zh-light.svg" width="840" alt="StayLid 性能、资源占用与效率总览">
  </picture>
</p>

| 指标 | 实测表现 / 行为 | 实现方式 |
|---|---|---|
| **点击菜单栏主线程耗时** | **`~3–5 ms`** | 启动时预热常驻单例 `StatusPanel`，鼠标按下即展开；`SMAppService.mainApp.status` 在后台串行队列异步查询并缓存 |
| **合盖与休眠状态读取** | **`~0.005 ms`** | 进程内直读 IOKit（`IOPMrootDomain` 的 `SleepDisabled` 与 `AppleClamshellState`），替代拉起 `pmset -g` 子进程（约 `82 ms`，仅作后台线程兜底）；每次运行 `./scripts/test.sh` 均复测（校验要求 >100×） |
| **免密规则存在检查** | **`~30 ns`**（命中缓存） | 通过内核 `EVFILT_VNODE` 监听 `/etc/sudoers.d` 变动并失效内存缓存，比每次读盘 `stat`/`open` **快 1,000× 以上** |
| **纯函数状态机与热路径** | **`16–20 ns/步`**，**`200 B`** 状态体 | 紧凑位压缩状态体（`200 B`）、公历非夏令时 O(1) 日程边界缓存（`~111–125 ns`，最高提速 `1,580×`）、栈缓冲零分配 `formatRemaining`（`~15 ns`，超 `100×`）与快速 UTF-8 URL 解析（`~105 ns`，`6.5×`） |
| **图标与矢量渲染** | 首次加载后 **`~0 ms`** | `AppIcon.icns`、18 pt 菜单栏猫头鹰与 24 pt 主控猫头鹰静态常驻内存缓存，渲染阶段零重复解码 |
| **后台自适应定时唤醒** | **8 小时 `1–540` 次定时唤醒** | 面板关闭时停止每秒唤醒：开启菜单栏倒计时角标时，仅在显示分钟数变化时唤醒一次，最后 60 秒恢复 1 Hz（8 小时约 540 次而非 28,800 次；由回归检查 S84 校验）；关闭角标时仅在到期时唤醒一次。每日定时日程同样只在窗口边界唤醒。独立的 15 秒状态同步（8 小时约 1,920 次）保持不变 |
| **真机资源占用** | **`~34 MB`，`0.0%` CPU** | Apple M1 `top` 实测（面板关闭）：主进程物理内存约 `34 MB`（RSS 随系统内存压力约 `9–18 MB`；实测于 v1.1.0）、`0.0%` CPU、`0.0` 能耗影响、每 15 秒约 `1` 次空闲唤醒；仅开启时拉起的 `--watchdog` 子进程约 `1.7 MB` 物理内存、`0.0%` CPU、`0` 次空闲唤醒 |

> 上述实测数据采集自 Apple M1 MacBook，实际数值会随硬件与系统负载略有波动。可在本机运行 `./scripts/test.sh` 复测 IOKit / vnode 耗时，运行 `./scripts/bench.sh --micro` 复测热路径微基准，或运行 `./scripts/bench.sh --live` 采集实时资源占用。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/benchmarks-v1.4.0-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/benchmarks-v1.4.0-light.svg">
    <img src="docs/benchmarks-v1.4.0-light.svg" alt="StayLid v1.4.0 工程与验证性能基准" width="840">
  </picture>
</p>

---

## 安全、验证与已知限制

### 安全与隐私设计

- **最小权限免密规则（默认模式 1 与可选模式 2）**：默认（模式 1）写入 `/etc/sudoers.d/staylid-<uid>`，仅允许**当前 UID** 免密执行两条固定命令（零 sudoers 权限扩展）：
  ```text
  #<uid> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
  ```
  仅当你在使用向导或 **设置 → 自动化** 中显式开启 **允许 CLI 与 AI 免密预约唤醒**（模式 2）时，才会在同一规则文件末尾追加带 `NOSETENV:` 与 `sha256:<摘要>` 绑定的两条固定规则，严格限定 `/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper`、10 位时间戳通配和当前 UID。开启模式 2 后，**当前账户下运行的任何程序**（不仅限 StayLid）均可免密预约与取消 StayLid 唤醒或开机事件（`+2m`..`+30d`，单账户最多 `8` 条活跃预约）。
- **独立 root 唤醒 Helper**：以非 setuid、`root:wheel 0555`、零 Foundation 依赖的通用二进制安装于 `/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper`（构建期 `otool -L` / `nm -u` 硬校验禁止链接 Foundation/AppKit 及任何进程派生/动态加载符号；客户端每次唤醒操作前实时校验目录链、属主权限与 SHA-256 摘要）。
- **写入前强制语法校验**：先写临时文件并通过 `visudo -cf` 验证通过后再原子替换，避免破坏系统 sudo 配置。
- **私有本地命令行套接字**：在经过符号链接校验、权限为 `0700` 的 `~/Library/Application Support/StayLid/` 目录内创建 `0600` 权限套接字与实例互斥锁，并发非阻塞限时读取，并双向使用 `getpeereid` 校验同 UID。
- **全程零联网**：不发起任何网络请求，不收集任何遥测数据。
- **不在 `/tmp` 写脚本**：合盖、电量、背光与命令行服务端全部在原生 Swift 进程内完成。仅按绝对路径调用固定系统工具：`/usr/bin/sudo /usr/bin/pmset -a disablesleep 0|1`、`/usr/bin/pmset -g` 与 `sleepnow`、`/usr/bin/open`（CLI 按需启动主程序时）、`/usr/bin/pkill`（启动时检测到当前用户拥有的旧版辅助程序遗留文件后），以及通过 macOS 管理员弹窗执行的免密规则安装/清理脚本（以及仅在退出时免密命令失败才触发的 `/usr/bin/pmset -a disablesleep 0` 兜底）。

### 自动化验证

休眠、定时、电量/仅插电、过热保护、主动息屏、拔电提醒、合盖锁屏、一次性开盖关、每日日程、CLI 租约所有权、会话摘要、URL 解析、快捷键校验与背光决策全部收口在零 IO 的纯函数核心（`Sources/StayLidCore.swift`）中，并在每次构建前自动校验：

- **154** 项确定性回归检查（`S1`–`S153`，涵盖 v1.3 CLI 冷却缓冲、原子准入/关闭提交边界、无主关闭退避恢复、v1.4/v1.5 插电与可选电池定时唤醒保活/任务接管/自定义电量与温控底线/回滚失败恢复/到期与继承租约撤销、夏令时边界、租约交接、暂停定时过期、单次合盖与开盖屏幕常亮断言生命周期等场景）
- **25,000** 组固定种子随机轨迹覆盖 **85** 条步进不变量（I1–I85），另有纯函数与历史缺陷属性测试（B1–B63）。B63 含 5,000 组多时区日程及指定时刻差分测试，前 1,000 组另做时长与标签校验。
- 四层多核 BFS 模型检验（3A–3D，共 **3,528,400 个抽象状态 / 193,963,952 次状态转移**）覆盖纯状态机的多个状态域，详见[验证文档](docs/VERIFICATION.md#1-step-invariants-i1i85)。
- **62** 项离线壳层与安全集成校验（涵盖原有 53 项校验，以及 v1.5.0 新增的独立 root 唤醒 Helper 构建与链接校验、严格 UTF-8 参数与 `SUDO_UID` 校验、纯 CoreFoundation `CFArray?` 解码与取消后置条件、`RuleState` 与双模式后端路由/退出码映射、逐字节一致安装/卸载脚本 `/bin/sh -n` + `visudo -cf`、离线参数化 `WakeHelperVerifier`、使用向导/升级卡判定、可选电池唤醒的令牌/工作队列/无电池保活上限/`STATUS JSON` 字段/严格默认值加载/`StayLidState` 布局校验，以及独立 Apple Silicon 外接屏合盖休眠判定 Check 54–62）

以上均为基于有限抽象的自动化测试，**并非数学意义上的形式化证明**；模型检验覆盖的是纯函数核心而非 macOS 系统框架本身。85 条不变量、四层覆盖边界、真机毕业矩阵以及历史缺陷记录详见（英文）**[docs/VERIFICATION.md](docs/VERIFICATION.md)** 与 **[docs/QUALITY_CHALLENGE.md](docs/QUALITY_CHALLENGE.md)**。

### 已知限制与安全提示

- **闲置自动息屏与锁屏策略**：默认情况下，StayLid 阻止的是**整机休眠**，并在合盖瞬间把内建屏背光调到 0，但刻意不干预 macOS 自身的**闲置显示器关闭**与**自动锁屏**策略——开盖放一会儿屏幕黑掉或回来需要输密码属于正常现象，后台任务全程没有中断。如果你希望开盖时屏幕也保持常亮，可在 **设置 → 电源与屏幕** 中开启 **开盖时保持屏幕常亮**，或点击设置页内的快捷入口前往「系统设置 → 锁定屏幕」调长息屏等待时间；若希望合盖瞬间立刻锁屏，可开启「合盖立即锁屏」。
- **看门狗适用范围**：按需拉起的 `--watchdog` 子进程会在主进程崩溃或遭遇 `kill -9` 时执行 `/usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0` 恢复正常休眠，并尝试恢复被调暗的屏幕亮度（前提是免密规则仍然有效）。但若辅助进程同时被结束（例如 `killall -9 StayLid` 会因同名一并杀掉两者），或遇到内核崩溃、强制断电，看门狗无法生效；此时重新打开 StayLid 或执行 `sudo pmset -a disablesleep 0` 即可恢复。已保存的可恢复手动开启选择会保留，下次启动会自动继续运行（定时已过期或触发电量/温控保护时除外）。
- **低电量强制开启行为**：低电量保护仅在 StayLid 运行期间生效；若在电量不高于阈值时手动点击「仍然开启」，本次将暂时跳过自动暂停，直到接通电源或电量回到阈值以上。
- **私有系统框架说明**：合盖与开盖息屏依赖苹果私有框架 `DisplayServices`，可选的「合盖立即锁屏」依赖 `login.framework` 中的 `SACLockScreenImmediate`。若未来 macOS 版本变更接口，StayLid 仍会保持电脑不休眠，并在亮度接口不可用时给出提示、在锁屏接口不可用时自动隐藏该开关。
- **硬件 RTC 定时唤醒（`staylid wake`）**：通过独立、非 setuid、零 Foundation 依赖的 root 助手 `/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper` 写入绝对 UTC `kIOPMAutoWakeOrPowerOn`（唤醒或开机）事件（绝不使用 `pmset relative wake`，也绝不以 root 身份运行 `StayLid.app`）。**模式 1（默认）** 保持免密规则仅限 `pmset -a disablesleep 0/1`（零 sudoers 扩展），每次预约或取消均请求管理员确认；**模式 2（显式可选）** 在 `/etc/sudoers.d/staylid-<uid>` 中使用 `NOSETENV:` 与 `sha256:` 绑定该助手，开启后当前账户下运行的任何程序均可免密预约或取消 StayLid 唤醒或开机事件（若助手或规则摘要过旧则直接失败关闭，绝不退回弹窗）。强制校验预约范围（`+2m`..`+30d`）、等待接管窗口 `--hold`（`1m`..`60m`，默认 `5m`——若无任务接管则到期即恢复休眠；若有 `staylid run` / 租约接管则不设固定时长，运行至任务结束、租约到期或触发停止条件为止）、单用户配额（最多 `8` 个活跃唤醒）与整机事件余量（`< 900`）；仅在目标时刻 `[-5s, +90s]` 窄窗口内单次消费（超时标记为 `missed`），**默认仅在插电时生效**（要求明确接通交流电源 `kIOPSACPowerValue`，拒绝电池或未知 `nil` 电源），除非你在「设置 → 自动化」关闭**仅插电时生效**（关闭后仅在电量保护未设为仅插电、电量高于 `max(低电量阈值, 电池供电停止电量[10/20/30/50%，默认20%])` 且启动时温度为正常或偏热时允许电池唤醒，运行中电量降到该阈值或系统报告高温[默认]/严重过热[可选]时停止，未知电源仍失败关闭）；开启 `SleepDisabled` 前还必须满足看门狗已拉起，以及 10 秒操作系统限时 `kIOPMAssertNetworkClientActive` 桥接断言。普通系统唤醒或 Mac 已经醒着时，也可能在预约窗口内启动保活。StayLid 无法判定唤醒是否由 RTC 触发。硬件可能在电池供电时唤醒，此时 StayLid 默认会拒绝保活（除非你已在设置中关闭「仅插电时生效」）。整个 `--hold` 与继承的命令行租约期间（含仅存唤醒作用域租约时新启动的 `staylid run`）会持续校验供电与温控条件，并在条件不满足时收回继承的唤醒作用域租约。取消该唤醒（`staylid wake cancel`）仅在其 `--hold` 窗口尚未结束时才会收回这些租约；`--hold` 结束后，要停止已接管的任务，请结束任务本身或手动关闭 StayLid。当上一次唤醒交接的任务仍持有 StayLid 租约时，后续到点的定时唤醒会被拒绝（`app_busy_or_paused`）；不过在该租约存活期间启动的新任务仍会继承其唤醒作用域并保持运行。**系统边界说明**：开启文件保险箱（FileVault）完全关机后（`poweron`）会停在启动前解锁界面，用户会话与 `StayLid.app` 无法运行；已注销（LoginWindow）状态下硬件会唤醒但用户态 `StayLid.app` 不会运行；已登录锁屏状态下后台进程可运行，但触控 ID、需解锁的钥匙串项与图形弹窗不可用，且 Wi-Fi/VPN 重连通常需要 3–15 秒。真机 Apple Silicon RTC 与 root 助手校验矩阵详见 `docs/VERIFICATION.md` §4。
- **外接显示器合盖模式**：合盖并外接显示器时，若 macOS 已自行关闭内建屏幕，StayLid 不会干预背光亮度。

---

## 系统要求

- **macOS 11.0 (Big Sur)** 及以上
- **Apple Silicon**（M1 及以后）与 **Intel** Mac（Universal Binary 通用包）
- 首次开启时需输入一次管理员密码以写入最小权限免密规则

---

## 项目结构

```text
StayLid/
├── .github/workflows/
│   ├── ci.yml                         # Push / PR 自动验证与通用版构建
│   └── release.yml                    # 草稿发布附带 DMG 与 SHA-256，Cask 作为工作流构建产物上传
├── Sources/
│   ├── StayLidCore.swift              # 零 IO 纯函数状态机核心与辅助逻辑
│   ├── WakeHelperShared.swift         # 零 Foundation 共享唤醒 Helper 常量、严格解析器、CFArray 解码与退出码表
│   ├── StayLidWakeHelper.swift        # 独立非 setuid root 唤醒 Helper（仅链接 CoreFoundation + IOKit）
│   ├── WakeHelperDigestDefault.swift  # 仓库默认 nil 摘要占位（由 build.sh 替换为构建期锁定摘要）
│   └── Shell/                         # 非激活控制中心界面、使用向导、CLI、IOKit 与 DisplayServices 壳层（17 个部分，按 ORDER 合并编译）
├── Resources/
│   ├── AppIcon.png                    # 1024x1024 macOS 应用图标源文件
│   ├── dmg-background.tiff            # HiDPI (1x + 2x) 拖拽安装指引背景
│   ├── Info.plist                     # App Bundle 元信息
│   ├── QuickStart.txt                 # 双语快速使用说明
│   ├── en.lproj/InfoPlist.strings
│   └── zh-Hans.lproj/InfoPlist.strings
├── packaging/
│   └── homebrew/
│       └── staylid.rb.in              # 失败关闭 Homebrew Cask 模板
├── scripts/
│   ├── build.sh                       # Universal Binary 构建、DMG 与 SHA-256 打包脚本
│   ├── render-cask.sh                 # 校验 SHA-256 的 Homebrew Cask 渲染脚本
│   ├── test.sh                        # 离线验证套件入口
│   └── bench.sh                       # 只读真机 CPU、内存与空闲唤醒采集脚本
├── tests/
│   └── verify/
│       ├── main.swift                 # 154 项回归检查、25k 随机序列、B1–B63 属性、I1–I85 与 3A–3D 多核 BFS 检验
│       └── shell_checks.swift         # 62 项壳层、唤醒 Helper/校验器/脚本/电池唤醒/合盖判定、CLI 套接字/租约/kqueue/JSON、模糊测试与属性校验
├── docs/
│   ├── AGENTS.md                      # 面向 AI Agent 的命令行租约、冷却缓冲、定时唤醒、JSON 状态、Hook 与 URL 自动化指南
│   ├── QUALITY_CHALLENGE.md           # 热路径性能基准、结构化精简、历史缺陷属性化与隐式不变量验证报告
│   ├── VERIFICATION.md                # 85 条不变量、3A–3D 边界、真机毕业矩阵与历史缺陷记录
│   ├── benchmarks-v1.4.0-{light,dark}.svg
│   ├── wordmark-{light,dark}.svg      # StayLid 官方浅/深色矢量字标
│   ├── showcase-{en,zh}-{light,dark}.png
│   ├── use-cases-{en,zh}-{light,dark}.svg
│   ├── highlights-{en,zh}-{light,dark}.svg
│   └── preview-*.png
├── AGENTS.md                          # 面向修改 StayLid 仓库的开发契约（区别于 docs/AGENTS.md）
├── CHANGELOG.md                       # 版本更新日志（至 v1.5.0）
├── README.md
├── README_zh.md
└── LICENSE
```

---

## 致谢

灵感源自开源项目 **[1073020318-cell/nosleep-mac](https://github.com/1073020318-cell/nosleep-mac)**，感谢原作者分享最初的想法。

## 开源协议

[MIT License](LICENSE) — 可自由使用、修改与分发，但须保留版权与许可声明。

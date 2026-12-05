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
  <strong>合上 MacBook 屏幕后依然保持运行，同时自动熄灭内建屏幕省电。</strong>
</p>

<p align="center">
  <a href="README.md">English</a> | 简体中文 | <a href="docs/VERIFICATION.md">验证说明（英文）</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2011%2B%20(Universal)-blue" alt="平台">
  <img src="https://img.shields.io/badge/version-v1.1.1-green" alt="版本">
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-orange" alt="Swift">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="许可证">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/showcase-zh-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/showcase-zh-light.png">
    <img src="docs/showcase-zh-light.png" width="840" alt="StayLid 界面总览：纯开启与定时倒计时、自定义定时与三态菜单栏图标、安全保护与设置">
  </picture>
</p>

<details>
<summary><strong>▶ 观看 90 秒宣传片（1080p，含配乐）</strong></summary>

https://github.com/user-attachments/assets/34e17ece-5f88-4a55-a0a7-3afadd959898

</details>

---

## 简介

**StayLid** 是一款纯 Swift 编写的 macOS 菜单栏工具，无需外接显示器或电源欺骗器，即可让 MacBook 在合盖后继续运行。合上屏幕时，StayLid 会通过 macOS 的 `DisplayServices` 框架将内建屏幕背光降为零；打开屏幕时，原本亮度即刻恢复。

整体交互贴近 macOS 原生控制中心：点击即开且不抢占当前应用焦点，内置低电量、过热保护与崩溃恢复看门狗，零第三方依赖、全程零联网。

---

## 工作原理与适用场景

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/use-cases-zh-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/use-cases-zh-light.svg">
    <img src="docs/use-cases-zh-light.svg" width="840" alt="StayLid 工作原理与日常使用场景">
  </picture>
</p>

> [!WARNING]
> **注意通风散热**：合盖保持运行时 Mac 仍在持续发热。开启期间请将电脑放在通风桌面或立式支架上，切勿装入封闭的背包或内胆包。

---

## 安装方法

### 下载预编译 DMG（推荐）

1. 前往 **[GitHub Releases](https://github.com/H4Ha/StayLid/releases)** 下载 **`StayLid_v1.1.1.dmg`**（Apple Silicon 与 Intel 通用版），可选一并下载 `StayLid_v1.1.1.dmg.sha256` 校验文件完整性：
   ```bash
   shasum -a 256 -c StayLid_v1.1.1.dmg.sha256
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

首次开启 StayLid 时，系统会请求一次管理员密码用于写入最小权限的免密规则；完成后日常开关均无需再输密码。

### 从源码构建与本地验证

仅需安装 Xcode 命令行工具（`xcode-select --install`），无任何第三方依赖；测试脚本会用到命令行工具自带的 `python3`。

```bash
git clone https://github.com/H4Ha/StayLid.git
cd StayLid

# 构建通用版 .app（arm64 + x86_64，支持 macOS 11.0+）
./scripts/build.sh

# 构建带拖拽指引的 DMG 安装包及 .sha256 校验文件
./scripts/build.sh dmg

# 运行完整离线验证套件
./scripts/test.sh

# 采集本机实时 CPU、内存、空闲唤醒与能耗（只读无副作用）
./scripts/bench.sh
```

---

## 核心功能

### 操控与定时
- **原生非激活控制面板**：预热常驻的 `316 pt` 半透明浮窗，鼠标按下瞬间展开且悬浮于全屏应用上方，不会抢走编辑器或终端的前台焦点。右键（或 `⌥`+左键）点击菜单栏猫头鹰即可直接切换开关。
- **不限时纯开启与灵活定时**：支持一直保持运行、一键选择预设时长（`30m`、`1h`、`2h`、`4h`、`8h`），或展开内联抽屉自定义任意时长（`1 分钟 – 24 小时`，自适应 `5m / 15m / 30m` 步进，按住 `⌥` 点按可精确调 `1 分钟`）与指定结束时刻（支持键盘直接输入，自动处理跨零点与夏令时）。
- **圆环进度与菜单栏角标**：定时运行期间，主控猫头鹰外圈显示实时进度环，支持一键 `+15m` / `+30m` 续时，并可选在菜单栏图标旁显示紧凑剩余时间（如 `1h29m`）。
- **事件驱动合盖熄屏**：直接订阅 IOKit 合盖事件并在进程内控制内建屏背光；定时到期或低电量触发自动关闭前会先恢复亮度，避免下次开盖黑屏。

### 电量、温控与崩溃守护
- **低电量暂停与仅插电模式**：统一档位覆盖 `关`、`5% – 80%` 到 `仅插电（AC Only）`。电量降至阈值（或仅插电模式下拔掉电源）时自动暂停并保留原开启状态与定时结束时刻，重新接电或电量回升 `+5%` 后自动恢复。
- **过热自动暂停（Thermal Guard）**：监听 macOS `ProcessInfo.thermalState`，系统进入「过热（Critical）」时自动暂停，降温回到「偏热（Fair）」或「正常（Nominal）」后自动恢复（默认开启，可在设置中关闭）。
- **按需崩溃恢复看门狗**：仅在 StayLid 开启时通过私有管道拉起极轻量的 `--watchdog` 辅助进程（约 `1.7 MB` 物理内存、`0.0%` CPU、`0` 次空闲唤醒），若主进程意外崩溃或被 `kill -9` 强杀，则自动恢复系统正常休眠。适用边界详见[已知限制与安全提示](#已知限制与安全提示)。

### 省心的生命周期管理
- **重启、注销与升级自动恢复**：遇到系统重启、注销或应用升级替换时，退出前先安全恢复正常休眠，下次启动 StayLid 时自动还原开启状态（自动跳过已过期定时并遵守电量/温控保护）。在 macOS 13+ 上开启「开机自动启动」即可自动衔接；macOS 11–12 需自行加入登录项或手动打开。手动关闭或手动退出会清除恢复标记。
- **中英双语自适应**：默认跟随 macOS 系统语言，也可在设置页（`⌘,`）即时切换 `自动 / EN / 中文`。
- **一键干净卸载**：位于设置页底部防误触区域；自动确认恢复正常休眠、经授权移除免密规则、清理偏好设置与日志，并将应用移入废纸篓。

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
| `⌘,` / `Esc` | 打开设置页 / 关闭面板 |

### 可选 URL 自动化（`staylid://`）

出于安全默认关闭。在设置页开启 **URL 自动化** 后，即可在 Raycast、Alfred、快捷指令或 Shell 脚本中直接调用：

| URL | 效果 |
|---|---|
| `staylid://on` | 不限时开启 |
| `staylid://on?minutes=60` | 开启并定时 60 分钟 |
| `staylid://timer?minutes=90` | 设置或更新 90 分钟定时 |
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
| **图标与矢量渲染** | 首次加载后 **`~0 ms`** | `AppIcon.icns`、18 pt 菜单栏猫头鹰与 24 pt 主控猫头鹰静态常驻内存缓存，渲染阶段零重复解码 |
| **后台自适应定时唤醒** | **8 小时 `1–540` 次定时唤醒** | 面板关闭时停止每秒唤醒：开启菜单栏倒计时角标时，仅在显示分钟数变化时唤醒一次，最后 60 秒恢复 1 Hz（8 小时约 540 次而非 28,800 次；此为设计值，由回归检查 S84 校验）；关闭角标时仅在到期时唤醒一次。1 Hz 界面刷新只在面板打开时运行（隔离在 5 个叶子视图内）。独立的 15 秒状态同步（8 小时约 1,920 次）保持不变 |
| **真机资源占用** | **`~34 MB`，`0.0%` CPU** | Apple M1 `top` 实测（面板关闭）：主进程物理内存约 `34 MB`（RSS 随系统内存压力约 `9–18 MB`；实测于 v1.1.0）、`0.0%` CPU、`0.0` 能耗影响、每 15 秒约 `1` 次空闲唤醒；仅开启时拉起的 `--watchdog` 子进程约 `1.7 MB` 物理内存、`0.0%` CPU、`0` 次空闲唤醒 |

> 上述实测数据采集自 Apple M1 MacBook，实际数值会随硬件与系统负载略有波动。可在本机运行 `./scripts/test.sh` 复测 IOKit / vnode 耗时，或运行 `./scripts/bench.sh` 采集实时资源占用。

---

## 安全、验证与已知限制

### 安全与隐私设计

- **最小权限免密规则**：写入 `/etc/sudoers.d/staylid-<uid>`，仅允许**当前 UID** 免密执行两条固定命令：
  ```text
  #<uid> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
  ```
- **写入前强制语法校验**：先写临时文件并通过 `visudo -cf` 验证通过后再原子替换，避免破坏系统 sudo 配置。
- **全程零联网**：不发起任何网络请求，不收集任何遥测数据。
- **不在 `/tmp` 写脚本**：合盖、电量与背光逻辑全部在原生 Swift 进程内完成。仅按绝对路径调用固定系统工具：`/usr/bin/sudo /usr/bin/pmset -a disablesleep 0|1`、`/usr/bin/pmset -g` 与 `sleepnow`、（如检测到旧版 `nosleep-mac`）一次性 `/usr/bin/pkill`，以及通过 macOS 管理员弹窗执行的免密规则安装/清理脚本（以及仅在退出时免密命令失败才触发的 `/usr/bin/pmset -a disablesleep 0` 兜底）。
- **旧版 `nosleep-mac` 宽泛规则安全替换**：若检测到 `nosleep-mac <= v1.6` 遗留的 `/etc/sudoers.d/nosleep`（内容为允许任意账户免密执行任意 `pmset` 的 `ALL ALL=NOPASSWD: /usr/bin/pmset`），启动时会提示经管理员授权将其替换为上述最小权限规则；仅在文件内容完全匹配时才会删除旧文件，卸载时同样只清理内容完全匹配的该文件。

### 自动化验证

休眠、定时、电量/仅插电、过热保护、URL 解析、快捷键校验与背光决策全部收口在零 IO 的纯函数核心（`Sources/StayLidCore.swift`）中，并在每次构建前自动校验：

- **84** 项确定性回归检查（S1–S84，覆盖历史边界问题）
- **25,000** 组固定种子随机轨迹（**950,622** 次状态转移）+ **50,000** 次纯函数辅助属性测试
- **3,038,498** 个规范化抽象状态（**276,757,206** 次转移）的多核位压缩 BFS 模型检验
- **22** 项离线壳层与安全集成校验（覆盖 sudoers 校验、看门狗管道恢复、vnode 缓存、IOKit 对比 `pmset` 耗时及双语检查）

以上均为基于有限抽象的自动化测试，**并非数学意义上的形式化证明**；模型检验覆盖的是纯函数核心而非 macOS 系统框架本身。28 条不变量、覆盖与未覆盖边界以及历史缺陷记录详见（英文）**[docs/VERIFICATION.md](docs/VERIFICATION.md)**。

### 已知限制与安全提示

- **闲置一段时间后仍会按系统设置锁屏**：StayLid 阻止的是**整机休眠**，并在合盖瞬间把内建屏背光调到 0，但刻意不干预 macOS 自身的**显示器休眠**与**自动锁屏**策略。合盖离开一会儿回来需要输入密码属于正常现象——后台任务全程没有中断，只是桌面受到锁屏保护。如果在家里不想频繁解锁，可在「系统设置 → 锁定屏幕」调长等待时间，或使用 Touch ID / Apple Watch 解锁。
- **看门狗适用范围**：按需拉起的 `--watchdog` 子进程会在主进程崩溃或遭遇 `kill -9` 时执行 `/usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0` 恢复正常休眠（前提是免密规则仍然有效）。但若辅助进程同时被结束（例如 `killall -9 StayLid` 会因同名一并杀掉两者），或遇到内核崩溃、强制断电，看门狗无法生效；此时重新打开 StayLid 或执行 `sudo pmset -a disablesleep 0` 即可恢复。看门狗只恢复休眠设置：若主进程在合盖时意外退出，开盖后屏幕可能仍黑，按一下亮度键或重新打开 StayLid 即可恢复。已保存的「开启」选择会保留，下次启动会自动继续运行（定时已过期或触发电量/温控保护时除外）。
- **低电量强制开启行为**：低电量保护仅在 StayLid 运行期间生效；若在电量不高于阈值时手动点击「仍然开启」，本次将暂时跳过自动暂停，直到接通电源或电量回到阈值以上。
- **私有背光框架说明**：合盖熄屏依赖苹果私有框架 `DisplayServices`。若未来 macOS 版本变更接口，StayLid 仍会保持电脑不休眠，并在界面提示「无法控制屏幕亮度，合盖后屏幕可能不灭」。
- **外接显示器合盖模式**：合盖并外接显示器时，若 macOS 已自行关闭内建屏幕，StayLid 不会干预背光亮度。
- **请勿与 `nosleep-mac` 同时运行**：两者会竞争同一项系统休眠开关。请先退出 `nosleep-mac`：StayLid 启动时会停止 `nosleep-mac <= v1.6` 的 `/tmp/nosleep_lidwatch.sh` 脚本并清理你名下的 `/tmp/nosleep_*` 文件；`nosleep-mac v1.7` 分支写入的 `/etc/sudoers.d/nosleep-<uid>` StayLid 不会触碰，请使用其自带卸载功能移除。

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
│   └── release.yml                    # Tag 校验与 Draft Release 自动发布（DMG + SHA-256）
├── Sources/
│   ├── StayLidCore.swift              # 零 IO 纯函数状态机核心与辅助逻辑
│   └── StayLid.swift                  # 非激活控制中心界面、IOKit、DisplayServices 与快捷键壳层
├── Resources/
│   ├── AppIcon.png                    # 1024x1024 macOS 应用图标源文件
│   ├── dmg-background.tiff            # HiDPI (1x + 2x) 拖拽安装指引背景
│   ├── Info.plist                     # App Bundle 元信息
│   ├── QuickStart.txt                 # 双语快速使用说明
│   ├── en.lproj/InfoPlist.strings
│   └── zh-Hans.lproj/InfoPlist.strings
├── scripts/
│   ├── build.sh                       # Universal Binary 构建、DMG 与 SHA-256 打包脚本
│   ├── test.sh                        # 离线验证套件入口
│   └── bench.sh                       # 只读真机 CPU、内存与空闲唤醒采集脚本
├── tests/
│   └── verify/
│       ├── main.swift                 # 84 项回归、25k 随机序列、50k 辅助属性与多核 BFS 模型检验
│       └── shell_checks.swift         # 22 项壳层、安全、看门狗、vnode 与 IOKit 基准校验
├── docs/
│   ├── VERIFICATION.md                # 不变量、测试边界与历史缺陷记录
│   ├── wordmark-{light,dark}.svg      # StayLid 官方浅/深色矢量字标
│   ├── showcase-{en,zh}-{light,dark}.png
│   ├── use-cases-{en,zh}-{light,dark}.svg
│   ├── highlights-{en,zh}-{light,dark}.svg
│   └── preview-*.png
├── README.md
├── README_zh.md
└── LICENSE
```

---

## 致谢

灵感源自开源项目 **[1073020318-cell/nosleep-mac](https://github.com/1073020318-cell/nosleep-mac)**，感谢原作者分享最初的想法。

## 开源协议

[MIT License](LICENSE) — 可自由使用、修改与分发，但须保留版权与许可声明。

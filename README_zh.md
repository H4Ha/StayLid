<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="StayLid 图标">
</p>

<h1 align="center">StayLid</h1>

<p align="center">
  <strong>MacBook 合盖后保持运行，自动关闭内建屏幕省电。</strong>
</p>

<p align="center">
  <a href="README.md">English</a> · 简体中文
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2011%2B%20(Universal)-blue" alt="平台">
  <img src="https://img.shields.io/badge/version-v1.0.0-green" alt="版本">
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-orange" alt="Swift">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="许可证">
</p>

---

## 简介

**StayLid** 是一款轻量、纯 Swift 原生开发的 macOS 菜单栏工具，让你合上 MacBook 屏幕盖子后电脑仍能继续运行——适合后台下载、本地服务、AI Agent、SSH 会话、编译渲染与自动化任务。

合盖时，StayLid 直接在进程内通过 `DisplayServices` 关闭内建屏幕背光（无需 Python，也不轮询子进程），开盖瞬间恢复原亮度。

> **致谢上游**：StayLid 受开源项目 [1073020318-cell/nosleep-mac](https://github.com/1073020318-cell/nosleep-mac)（MIT 协议，© 2026 龙皇）启发，并在其代码基础上发展而来，已完成纯 Swift 全面重构并作为独立中英双语项目持续维护——包括按账户隔离的最小权限免密规则、事件驱动 IOKit 合盖监听、低电量自动暂停与恢复、系统重启自动接续、三态猫头鹰矢量菜单栏图标，以及 62 场景离线沙箱测试套件。

---

## 功能特性

- **合盖保持运行** — 仅切换 `pmset -a disablesleep` 并持有 `PreventUserIdleSystemSleep` 断言，不覆盖你自己设置的显示器/硬盘睡眠时间。
- **事件驱动合盖熄屏 & 开盖秒亮** — 通过 IOKit 订阅 `IOPMrootDomain` 合盖事件（空闲 CPU 占用接近 0），进程内直接控制内建屏背光；定时到期或低电量合盖睡眠前自动先恢复亮度，避免开盖黑屏。
- **定时关闭** — 支持 `30 分钟 / 1 小时 / 2 小时 / 4 小时 / 8 小时` 倒计时（精确到秒）；关闭状态下直接选定时会自动开启，未到期的定时在重启后继续计时。
- **低电量保护（自动暂停 & 自动恢复）** — 用电池时电量降到 `10% / 20% / 30%`（默认 `20%`）自动暂停并保留原开启状态与定时的原定结束时间（暂停期间定时照常走，若先到期则不再恢复）；接通电源或电量回升（高出阈值 `+5%` 滞回防抖）后自动重新开启。
- **系统重启 / 注销 / 升级自动恢复** — 遇到系统重启、注销或升级替换时，退出前先安全恢复正常休眠，下次 StayLid 启动时自动恢复开启（自动跳过已过期定时并遵守低电量保护）。请开启「开机自动启动」（macOS 13+），登录后才会自动完成；macOS 11–12 需自行把 StayLid 加入登录项或手动打开。手动关闭或手动退出则彻底关闭。
- **完整中英双语界面** — 默认自动跟随 macOS 系统语言，同时支持在菜单栏随时切换「跟随系统 / English / 简体中文」。
- **开机自动启动** — 菜单一键开关（macOS 13+，`SMAppService`）。
- **一键干净卸载** — 自动恢复系统正常休眠、经系统授权删除免密配置、清理偏好设置与日志，并将 App 移到废纸篓。

---

## 安装方法

### 方式一：下载预编译 DMG 安装包（推荐）

1. 前往 **[Releases](https://github.com/H4Ha/StayLid/releases)** 下载最新版 `StayLid_v1.0.0.dmg`（Apple Silicon + Intel 通用版）。
2. 双击打开 DMG，将 **StayLid.app** 拖入 **Applications（应用程序）** 文件夹。
3. 从「应用程序」文件夹（或聚焦搜索）打开 **StayLid**。

### 首次打开说明（Gatekeeper）

StayLid 为开源软件，使用 ad-hoc 本地签名（无付费苹果开发者证书），首次打开会被 macOS 拦截：

- **macOS 15 及以后**：双击后点「完成」，再到「系统设置 → 隐私与安全性」页面底部点「仍要打开」。
- **macOS 14 及以前**：右键点击 `StayLid.app` → 选择「打开」→ 确认「打开」。
- 或在终端执行：
  ```bash
  xattr -cr /Applications/StayLid.app
  ```

首次点击「开启 StayLid」时会请求输入一次管理员密码以写入最小权限免密配置，之后开关不再需要密码。

### 方式二：从源码构建

构建仅需 Xcode 命令行工具（`xcode-select --install`），无任何第三方依赖；测试脚本另外会用到命令行工具自带的 `python3`：

```bash
git clone https://github.com/H4Ha/StayLid.git
cd StayLid

# 构建通用版 .app（arm64 + x86_64，最低支持 macOS 11.0）
./scripts/build.sh

# 构建 DMG 安装包
./scripts/build.sh dmg

# 运行离线沙箱场景测试（不改动本机任何设置）
./scripts/test.sh
```

---

## 使用说明

打开 StayLid 后，菜单栏会出现三态猫头鹰图标（开启时睁大眼、关闭时闭眼、低电量暂停时半睁）：

| 菜单项 | 说明 |
|---|---|
| **开启 / 关闭 StayLid** | 一键开启或关闭合盖保持运行 |
| **定时关闭** | 选择 `30 分钟 / 1 小时 / 2 小时 / 4 小时 / 8 小时` 到点自动关闭（关闭状态下选择会自动开启） |
| **取消自动恢复（保持关闭）** | 仅在低电量暂停时显示；取消后保持关闭，不再自动恢复 |
| **低电量保护** | 选择用电池时电量降到 `10% / 20% / 30%` 自动暂停（插电或电量回升后自动恢复），或不启用 |
| **开机自动启动** | 登录后自动启动（macOS 13+，配合重启自动恢复效果最佳） |
| **语言 / Language** | 切换「跟随系统 / English / 简体中文」 |
| **关于 StayLid → 查看日志** | 在 Finder 中定位 `~/Library/Logs/StayLid.log` |
| **退出（恢复正常休眠）** | 退出并恢复正常休眠 |
| **卸载并退出** | 恢复正常休眠、删除免密配置/日志/偏好，并将 App 移到废纸篓 |

---

## 安全与架构说明

- **最小权限免密规则**：写入 `/etc/sudoers.d/staylid-<uid>`，仅允许**当前账户**免密执行两条固定命令：
  ```text
  #<uid> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
  ```
- **写入前强制校验**：先写临时文件并通过 `visudo -cf` 校验通过后才替换，避免破坏系统 sudo 配置。
- **旧版 `nosleep-mac` 安全升级兼容**：若本机存在旧版 `nosleep-mac`（≤ v1.6）遗留的宽泛免密规则（`/etc/sudoers.d/nosleep`，内容为 `ALL ALL=NOPASSWD: /usr/bin/pmset`，允许任何账户免密执行 pmset 的所有功能），StayLid 会在启动时提示把它换成上面的最小权限规则（需要管理员密码）。只有内容完全一致时才会删除旧文件；本机其他仍在用旧版的账户需要重新授权。「卸载并退出」也会删除这个内容完全一致的旧文件。
- **零联网 / 零上报**：全程纯本地运行，无任何网络请求。
- **不在 `/tmp` 写脚本**：合盖、电量、背光处理均在原生 Swift 进程内完成。只会按绝对路径调用固定的系统工具：`/usr/bin/sudo /usr/bin/pmset -a disablesleep 0|1`、`/usr/bin/pmset -g` 与 `sleepnow`、（如存在）一次性用 `/usr/bin/pkill` 停掉旧版 nosleep-mac 脚本，以及通过 macOS 管理员密码框运行的脚本：安装/删除免密规则的脚本，以及仅在退出时免密命令失败才会运行的 `/usr/bin/pmset -a disablesleep 0`。

| 模块 | 技术实现 | 说明 |
|---|---|---|
| 菜单栏界面 | Swift + AppKit | `NSStatusItem`，`LSUIElement` 后台常驻 |
| 合盖监听 | IOKit（`IOPMrootDomain`） | 系统事件回调 + 1 秒进程内兜底检查，不启动子进程 |
| 背光控制 | `DisplayServices` | 进程内直接读写内建屏幕亮度并做读回确认 |
| 休眠控制 | `pmset` + `IOPMAssertion` | 仅切换 `disablesleep` 与防空闲断言，不改系统显示器/硬盘睡眠时间 |
| 低电量监听 | `IOKit.ps` | `IOPSNotificationCreateRunLoopSource` 事件回调 |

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
│   └── StayLid.swift                  # 纯 Swift 单文件原生菜单栏应用
├── Resources/
│   ├── AppIcon.png                    # 1024x1024 macOS 应用图标源文件
│   ├── Info.plist                     # App Bundle 配置
│   ├── QuickStart.txt                 # DMG 内置双语快速说明
│   ├── en.lproj/InfoPlist.strings
│   └── zh-Hans.lproj/InfoPlist.strings
├── scripts/
│   ├── build.sh                       # Universal Binary 构建与 DMG 打包脚本
│   └── test.sh                        # 离线沙箱场景测试入口
├── tests/
│   └── sim/                           # 系统层内存假实现与 62 场景测试套件
├── README.md
├── README_zh.md
└── LICENSE
```

---

## 致谢

衷心感谢 **[1073020318-cell](https://github.com/1073020318-cell/nosleep-mac)** 开源了最初的 `nosleep-mac`（MIT 协议），为 StayLid 提供了灵感与起点。

## 开源协议

[MIT License](LICENSE) — 可自由使用、修改与分发，但须保留版权与许可声明。

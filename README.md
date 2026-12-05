<p align="center">
  <img src="Resources/AppIcon.png" width="120" height="120" alt="StayLid icon">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/wordmark-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/wordmark-light.svg">
    <img src="docs/wordmark-light.svg" width="156" alt="StayLid">
  </picture>
</p>

<p align="center">
  <strong>Keep your MacBook running with the lid closed, while turning off the built-in display to save power.</strong>
</p>

<p align="center">
  English | <a href="README_zh.md">简体中文</a> | <a href="docs/VERIFICATION.md">Verification</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2011%2B%20(Universal)-blue" alt="platform">
  <img src="https://img.shields.io/badge/version-v1.1.1-green" alt="version">
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-orange" alt="swift">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="license">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/showcase-en-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/showcase-en-light.png">
    <img src="docs/showcase-en-light.png" width="840" alt="StayLid UI Showcase: Pure Awake, Auto-Off Timer, Inline Custom Timer, 3-State Menu Bar Owl, and Settings">
  </picture>
</p>

<details>
<summary><strong>▶ Watch the 90-second Promo Video (1080p, with sound)</strong></summary>

https://github.com/user-attachments/assets/34e17ece-5f88-4a55-a0a7-3afadd959898

</details>

---

## Overview

**StayLid** is a pure-Swift macOS menu bar utility that keeps your MacBook awake when you close the lid, without needing an external monitor or power dongle. Close the screen, and StayLid turns the built-in backlight off via macOS's `DisplayServices` framework; open the lid, and your original brightness returns right away.

Designed to feel like a native macOS Control Center module, StayLid opens instantly without stealing focus from your current app, guards your Mac against low battery and overheating, and runs with zero third-party dependencies and zero network traffic.

---

## How It Works & When to Use It

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/use-cases-en-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/use-cases-en-light.svg">
    <img src="docs/use-cases-en-light.svg" width="840" alt="How StayLid Works and Everyday Scenarios">
  </picture>
</p>

> [!WARNING]
> **Keep airflow open:** A MacBook running with the lid closed still generates heat. Place it on an open desk or vertical stand while StayLid is active, and never seal it inside a backpack or sleeve.

---

## Installation

### Download Pre-Built DMG (Recommended)

1. Download **`StayLid_v1.1.1.dmg`** (Universal Binary for Apple Silicon & Intel) from **[GitHub Releases](https://github.com/H4Ha/StayLid/releases)**. You can optionally verify the download with `StayLid_v1.1.1.dmg.sha256`:
   ```bash
   shasum -a 256 -c StayLid_v1.1.1.dmg.sha256
   ```
2. Open the DMG and drag **StayLid.app** into **Applications**.
3. Launch **StayLid** from Applications or Spotlight.

#### First-Launch Gatekeeper Note

Because StayLid is open-source and ad-hoc signed (without a paid Apple Developer certificate), macOS Gatekeeper will pause the first launch:

- **macOS 15+**: Double-click StayLid, click **Done**, then open **System Settings → Privacy & Security** and click **Open Anyway**.
- **macOS 14 and earlier**: Right-click `StayLid.app` → **Open** → confirm **Open**.
- **Terminal alternative**:
  ```bash
  xattr -cr /Applications/StayLid.app
  ```

The first time you enable StayLid, macOS asks for your administrator password once to install a scoped sudoers rule. After that, toggling requires no password.

### Build & Verify from Source

Building requires only Xcode Command Line Tools (`xcode-select --install`), with zero third-party packages. The test runner uses the `python3` included with Command Line Tools.

```bash
git clone https://github.com/H4Ha/StayLid.git
cd StayLid

# Build Universal .app (arm64 + x86_64, macOS 11.0+)
./scripts/build.sh

# Build styled DMG installer + .sha256 checksum
./scripts/build.sh dmg

# Run offline verification suite
./scripts/test.sh

# Sample live CPU, memory, idle wakeups & energy impact (read-only)
./scripts/bench.sh
```

---

## Key Features

### Control & Timers
- **Native Non-Activating Panel**: Pre-warmed translucent `316 pt` Control-Center popover that opens on mouse-down above full-screen apps without stealing focus from your editor or terminal. Right-click (or `⌥`-click) the menu bar owl to toggle directly.
- **Indefinite Awake or Auto-Off Timers**: Stay awake indefinitely, pick a preset (`30m`, `1h`, `2h`, `4h`, `8h`), or expand the inline drawer for any custom duration (`1m – 24h`, with adaptive `5m / 15m / 30m` stepping and `⌥`-click `1m` fine stepping) or target time (`Until Time`, keyboard-editable and midnight/DST-aware).
- **Live Ring & Menu Bar Badge**: Active timers display a progress ring around the owl toggle, one-click `+15m` / `+30m` extension, and an optional compact countdown badge (`1h29m`) in the menu bar.
- **Event-Driven Backlight Control**: Subscribes directly to IOKit lid events to dim the built-in display to zero on close and restore brightness before sleeping on timer or battery auto-off.

### Battery, Thermal & Crash Protection
- **Low-Battery Pause & AC-Only Mode**: Single unified scale from `Off` through `5% – 80%` up to `AC Only`. Pauses automatically when battery drops to your threshold (or immediately on unplug in AC-Only mode) while preserving your timer's original end time, and resumes automatically on AC power or `+5%` above the threshold.
- **Overheat Pause (Thermal Guard)**: Monitors macOS `ProcessInfo.thermalState`, pausing at **Critical** thermal pressure and resuming once the Mac cools back to **Fair** or **Nominal** (on by default; toggleable in Settings).
- **On-Demand Crash-Recovery Watchdog**: While StayLid is active, a tiny `--watchdog` helper (`~1.7 MB`, `0.0%` CPU, `0` idle wakeups) listens on a private pipe and restores normal sleep if the main app crashes or is force-quit (`kill -9`). See [Known Limits](#known-limits--safety-notes) for exact boundaries.

### Convenience & Clean Lifecycle
- **Reboot & Upgrade Auto-Restore**: Restores normal sleep before macOS restarts, logs out, or replaces the app during an upgrade, then re-enables itself on next launch (respecting expired timers and battery/thermal guards). Turn on **Launch at Login** on macOS 13+ so this runs automatically; on macOS 11–12, add StayLid to Login Items manually. Manual Off or Quit clears the restore flag.
- **Bilingual Interface**: Automatically matches macOS system language, with an instant `Auto / EN / 中文` switcher in Settings (`⌘,`).
- **One-Click Clean Uninstall**: Located at the bottom of Settings; confirms normal sleep is restored, removes the sudoers rule (with admin authorization), clears preferences and logs, and moves the app to Trash.

---

## Keyboard Shortcuts & URL Automation

### Panel Shortcuts & Global Hotkey

Press and hold `⌘` while the panel is open to see live keycap hints. You can record or clear your global hotkey (default `⌃⌥⌘L`) in Settings — powered by Carbon `RegisterEventHotKey`, requiring **no Accessibility permissions**.

| Shortcut | Action |
|---|---|
| `⌃⌥⌘L` *(customizable)* | Global toggle from any app |
| `Right-click` / `⌥-click` | Toggle directly on the menu bar owl |
| `Space` | Toggle StayLid on or off *(panel open)* |
| `1` – `5` | Start `30m`, `1h`, `2h`, `4h`, or `8h` timer |
| `T` | Expand or collapse the inline custom timer drawer |
| `⌘,` / `Esc` | Open Settings / close panel |

### Opt-In URL Automation (`staylid://`)

Disabled by default for security. Enable **URL Automation** in Settings to trigger StayLid from Raycast, Alfred, Apple Shortcuts, or shell scripts:

| URL | Action |
|---|---|
| `staylid://on` | Turn on indefinitely |
| `staylid://on?minutes=60` | Turn on with a 60-minute timer |
| `staylid://timer?minutes=90` | Set or update a 90-minute timer |
| `staylid://off` | Turn off and restore normal sleep |
| `staylid://toggle` | Toggle current state |

---

## Performance & Footprint

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/highlights-en-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/highlights-en-light.svg">
    <img src="docs/highlights-en-light.svg" width="840" alt="StayLid Performance, Footprint and Efficiency Overview">
  </picture>
</p>

| Metric | Measured / Behavior | How It Works |
|---|---|---|
| **Menu bar click (main thread)** | **`~3–5 ms`** | A single pre-warmed `StatusPanel` opens on mouse-down; `SMAppService.mainApp.status` runs asynchronously on a background serial queue with cached state |
| **Lid & sleep state read** | **`~0.005 ms`** | Reads `IOPMrootDomain` (`SleepDisabled` and `AppleClamshellState`) directly in-process via IOKit instead of spawning `pmset -g` (`~82 ms`, kept only as an off-main-thread fallback); verified >100× faster on every `./scripts/test.sh` run |
| **Sudoers rule check** | **`~30 ns`** (cache hit) | Kernel `EVFILT_VNODE` watcher on `/etc/sudoers.d` invalidates an in-memory cache on change — **>1,000× faster** than disk `stat`/`open` |
| **Icon & glyph rendering** | **`~0 ms`** after load | Static in-memory caches for `AppIcon.icns`, 18 pt menu bar owl, and 24 pt hero owl avoid repeated disk decoding or rasterization |
| **Adaptive background timer** | **`1–540` timer wakes / 8 h** | With the panel closed, active timers stop ticking at 1 Hz. With the menu bar badge on, it wakes once per displayed minute change plus 1 Hz in the final 60 s (~540 wakes over 8 h instead of 28,800; verified by regression S84). With the badge off, it schedules a single wakeup at expiry. 1 Hz UI updates run only while the panel is open (isolated to 5 leaf views). The separate 15 s state sync (~1,920 wakes / 8 h) is unchanged |
| **Live resource footprint** | **`~34 MB`, `0.0%` CPU** | Measured via `top` on Apple M1 (panel closed): main app `~34 MB` physical footprint (RSS roughly `9–18 MB` under normal pressure; measured on v1.1.0), `0.0%` CPU, `0.0` Energy Impact, `~1` idle wakeup per 15 s; on-demand `--watchdog` child (only while active) uses `~1.7 MB` footprint, `0.0%` CPU, and `0` idle wakeups |

> Timings and resource figures were measured on an Apple M1 MacBook running macOS and vary by machine and OS load. Reproduce the IOKit / vnode benchmarks locally with `./scripts/test.sh` and live footprint sampling with `./scripts/bench.sh`.

---

## Security, Verification & Limits

### Security & Privacy

- **Least-Privilege Sudoers**: Installs `/etc/sudoers.d/staylid-<uid>` scoped **only to your UID** and **only to two fixed commands**:
  ```text
  #<uid> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
  ```
- **Validated Before Activation**: Writes to a temporary file and validates with `visudo -cf` before moving into place.
- **Zero Network Traffic**: StayLid makes no network requests and collects no telemetry.
- **No `/tmp` Scripts**: Lid, battery, and backlight logic runs in-process inside one native Swift binary. External invocations are limited to fixed absolute system paths: `/usr/bin/sudo /usr/bin/pmset -a disablesleep 0|1`, `/usr/bin/pmset -g` / `sleepnow`, a one-time `/usr/bin/pkill` for the legacy `nosleep-mac` helper if found, and macOS administrator-dialog scripts for installing/removing the sudoers rule (plus an admin fallback to run `/usr/bin/pmset -a disablesleep 0` only if the passwordless command fails on quit).
- **Safe Legacy `nosleep-mac` Cleanup**: If the overly broad rule from `nosleep-mac <= v1.6` (`/etc/sudoers.d/nosleep` with `ALL ALL=NOPASSWD: /usr/bin/pmset`) is detected, StayLid offers at launch to replace it with the scoped rule above (admin password required). The legacy file is removed only when its contents match exactly; Uninstall cleans the same exact-match file.

### Automated Verification

All sleep, timer, battery/AC-Only, thermal-guard, URL-command, shortcut, and backlight decisions are isolated in a zero-IO pure-Swift core (`Sources/StayLidCore.swift`) and tested on every build:

- **84** deterministic regression checks (covering historical edge cases and S1–S84)
- **25,000** seeded random traces (**950,622** state transitions) + **50,000** pure-helper property checks
- **3,038,498** abstract states (**276,757,206** transitions) explored via multi-core bit-packed BFS over a canonical finite abstraction
- **22** offline shell & security integration checks covering sudoers validation, watchdog pipe recovery, vnode caching, IOKit vs `pmset` timing, and localization

These are automated tests over a finite abstraction — **not a mathematical proof** — and the model check covers the pure core rather than macOS system frameworks. See **[docs/VERIFICATION.md](docs/VERIFICATION.md)** for the 28 invariants, exact boundaries of what is and is not covered, and the full defect log.

### Known Limits & Safety Notes

- **Lock Screen Still Applies After Idle**: StayLid prevents *system* sleep and immediately dims the built-in backlight when you close the lid, but deliberately does not block macOS's own **Display Sleep** or **Lock Screen** policy. Being asked for your password when you return after a while is normal — your background jobs kept running uninterrupted while your desktop stayed protected. If you prefer fewer prompts at home, lengthen the delay in **System Settings → Lock Screen** (or unlock with Touch ID / Apple Watch).
- **Watchdog Scope**: The on-demand `--watchdog` child restores normal sleep via `/usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0` if the main StayLid process crashes or receives `kill -9`, provided the passwordless sudoers rule is intact. It cannot help if both processes are terminated together (for example `killall -9 StayLid`, since both share the process name) or during a kernel panic / forced power loss — in those cases reopen StayLid or run `sudo pmset -a disablesleep 0`. The watchdog restores only the sleep setting: if StayLid exited unexpectedly while the lid was closed, press a brightness key or reopen StayLid to bring the display back. Your saved "on" preference is kept for the next launch unless the timer expired or a battery/thermal guard applies.
- **Low-Battery Override**: Low-battery protection runs only while StayLid is open; if you choose **Enable Anyway** at or below the threshold, protection stays bypassed until you plug in or charge above the threshold.
- **Private Display Framework**: Backlight dimming relies on Apple's private `DisplayServices` framework. If a future macOS release changes it, StayLid still prevents sleep and displays a notice that the built-in screen may remain lit when closed.
- **External-Display Clamshell Mode**: When macOS already turns off the built-in panel (lid closed with an external monitor connected), StayLid leaves display brightness alone.
- **Avoid Running Alongside `nosleep-mac`**: Both apps toggle the same system sleep flag. Quit `nosleep-mac` before using StayLid. At launch, StayLid stops `nosleep-mac <= v1.6`'s `/tmp/nosleep_lidwatch.sh` helper and removes your `/tmp/nosleep_*` files; per-user rules from `nosleep-mac v1.7` fork builds (`/etc/sudoers.d/nosleep-<uid>`) are left untouched for that app's own uninstaller.

---

## System Requirements

- **macOS 11.0 (Big Sur)** or later
- **Apple Silicon** (M1 and later) and **Intel** Macs (Universal Binary)
- Administrator password once on first enable to install the scoped sudoers rule

---

## Project Structure

```text
StayLid/
├── .github/workflows/
│   ├── ci.yml                         # Automated verification & Universal build on push/PR
│   └── release.yml                    # Tag-verified draft Release publisher (DMG + SHA-256)
├── Sources/
│   ├── StayLidCore.swift              # Zero-IO pure functional state machine & helpers
│   └── StayLid.swift                  # Non-activating Control-Center UI, IOKit, DisplayServices & HotKey shell
├── Resources/
│   ├── AppIcon.png                    # 1024x1024 macOS app icon source
│   ├── dmg-background.tiff            # HiDPI (1x + 2x) DMG installer background
│   ├── Info.plist                     # App bundle metadata
│   ├── QuickStart.txt                 # Bilingual quick-start guide
│   ├── en.lproj/InfoPlist.strings
│   └── zh-Hans.lproj/InfoPlist.strings
├── scripts/
│   ├── build.sh                       # Universal Binary build, styled DMG & SHA-256 packager
│   ├── test.sh                        # Fast offline verification runner
│   └── bench.sh                       # Read-only live CPU, memory & idle-wakeup benchmark
├── tests/
│   └── verify/
│       ├── main.swift                 # 84 regressions, 25k-trace fuzzer, 50k helper props & multi-core BFS
│       └── shell_checks.swift         # 22 shell, security, watchdog, vnode & IOKit benchmark checks
├── docs/
│   ├── VERIFICATION.md                # Invariants, coverage boundaries & defect log
│   ├── wordmark-{light,dark}.svg      # Official StayLid vector wordmarks
│   ├── showcase-{en,zh}-{light,dark}.png
│   ├── use-cases-{en,zh}-{light,dark}.svg
│   ├── highlights-{en,zh}-{light,dark}.svg
│   └── preview-*.png
├── README.md
├── README_zh.md
└── LICENSE
```

---

## Acknowledgements

Inspired by **[1073020318-cell/nosleep-mac](https://github.com/1073020318-cell/nosleep-mac)** — thanks to its author for sharing the original idea.

## License

[MIT License](LICENSE) — free to use, modify, and distribute, provided the copyright and permission notice are kept.

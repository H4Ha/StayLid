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
  <strong>Keep your MacBook awake with the lid closed — while turning off the built-in display to save power.</strong>
</p>

<p align="center">
  English · <a href="README_zh.md">简体中文</a> · <a href="docs/VERIFICATION.md">Verification</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2011%2B%20(Universal)-blue" alt="platform">
  <img src="https://img.shields.io/badge/version-v1.1.0-green" alt="version">
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-orange" alt="swift">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="license">
</p>

https://github.com/user-attachments/assets/c425b580-4acc-4645-b2c9-d5fc799ea8fb

---

## Overview

**StayLid** is a lightweight, pure-Swift macOS Control-Center menu bar utility that prevents your MacBook from sleeping when you close the lid — ideal for long downloads, local servers, AI agents, SSH sessions, builds, or background automation.

When the lid closes, StayLid dims the built-in backlight to zero using macOS's `DisplayServices` framework and restores brightness the instant you open the lid. Its sleep, timer, battery/AC-Only, thermal-guard, URL-command, shortcut, and backlight decisions live in a zero-IO pure-Swift core (`Sources/StayLidCore.swift`) tested by **81 deterministic regression checks**, **25,000 seeded random traces (950,622 transitions)** plus **40,000 pure-helper property checks**, and a multi-core bit-packed BFS model check over a canonical finite abstraction of **3,038,498 abstract states (276,757,206 transitions)**. These are automated tests — not a mathematical proof — and they cover the pure core rather than the system-facing shell (which has **16 offline integration checks**); [docs/VERIFICATION.md](docs/VERIFICATION.md) lists what is and is not covered.

---

## When to Use StayLid

<p align="center">
  <img src="docs/use-cases-en.svg" width="840" alt="How StayLid Works and Best Use Cases">
</p>

- **AI Agents & Long Builds** — Keep coding agents, Xcode/Swift compiles, Docker builds, or local ML jobs running while the lid is closed on your desk.
- **Overnight Downloads & Cloud Syncs** — Finish multi-gigabyte downloads, uploads, and Time Machine backups without leaving a bright screen glowing all night.
- **Local Servers & SSH Tunnels** — Keep dev servers, webhooks, and SSH sessions alive when you step away or move between rooms.
- **Audio, AirPlay & Clamshell Desk Setup** — Play music through speakers/AirPlay or tuck your MacBook neatly under a stand without requiring an external monitor.
- **When NOT to use it** — Do not keep StayLid active inside a closed backpack or sleeve (your MacBook keeps producing heat while awake).

---

## Performance & Responsiveness

<p align="center">
  <img src="docs/highlights-en.svg" width="840" alt="StayLid Performance and Responsiveness">
</p>

StayLid is engineered in pure Swift and AppKit to stay instant, lightweight, and unobtrusive:

| Area | Behavior / Measured | How StayLid Does It |
|---|---|---|
| **Menu-bar click (main thread)** | **`~3–5 ms`** | A single pre-warmed `StatusPanel` opens immediately on mouse-down; `SMAppService.mainApp.status` runs asynchronously on a dedicated serial queue with cached state |
| **Lid & sleep status read** | **`~0.005 ms`** | Reads `IOPMrootDomain` (`SleepDisabled` and `AppleClamshellState`) directly in-process via IOKit instead of spawning a `pmset -g` subprocess (`~82 ms`; kept only as an off-main-thread fallback). Benchmarked locally on every `./scripts/test.sh` run (check requires >100×) |
| **Sudoers rule presence check** | **`~30 ns`** (cache hit) | Kernel `EVFILT_VNODE` watcher on `/etc/sudoers.d` and the rule files invalidates an in-memory cache on change — **>1,000× faster** than disk `stat`/`open` on every toggle or wake |
| **Icon & glyph rendering** | **`~0 ms`** after first load | Static in-memory cache for `AppIcon.icns`, 18 pt menu-bar owl, and 24 pt hero owl glyphs — zero repeated disk decoding or rasterization during renders |
| **Compact Home footprint** | **`316 pt` wide** | Quiet-Instrument Control-Center panel with a fixed 56 pt hero row and fixed-height timer tile (zero height jump when starting/canceling timers), hold-`⌘` keyboard shortcut hints, and dedicated Settings (`⌘,`) & About views |
| **App activation on open** | **No app activation** | Borderless `.nonactivatingPanel` floats above full-screen apps and opens without activating StayLid, so your editor or terminal stays the frontmost app. The panel takes keyboard input only while open; confirmation dialogs still come to the front |
| **1 Hz timer redraw scope** | **Isolated leaf views** | Dedicated `TickClock` re-renders only five small leaf views (countdown ring, remaining time, "Until" label, elapsed badge, custom-timer preview), and only while the panel is open |

> Hardware timings (`~3–5 ms` click handler and cached icon load) were measured on an Apple Silicon MacBook running macOS; actual timings vary by machine and OS load. The IOKit vs `pmset -g` benchmark runs locally every time you execute `./scripts/test.sh`.

---

## Features

<p align="center">
  <img src="docs/showcase-en.png" width="840" alt="StayLid UI Showcase: Home Panel, Inline Custom Timer, Protection & Settings & 3-State Menu Bar Owl">
</p>

- **Instant Non-Activating Control-Center Panel & 4-State Hero** — Pre-warmed translucent macOS panel (`316 pt`) that opens on mouse-down without activating StayLid (your current app stays frontmost), supports full keyboard control (`Space` toggle, `1–5` timer presets, `T` custom timer, `⌘,` settings, `Esc` close, hold `⌘` for keycap hints), and pairs a circular owl toggle with live dynamic percentage battery (`0%–100%` fill, charging bolt, and time remaining), lid status, and session duration. Right-click (or Option-click) the menu bar owl for an instant toggle.
- **Compact Timer Strip & Inline Custom Drawer** — Pick quick presets (`30m / 1h / 2h / 4h / 8h`), or expand the inline drawer for any custom duration (`1m – 24h`, with adaptive `5m / 15m / 30m` stepping and `⌥`-click `1m` fine stepping) or target clock time (`Until Time`, keyboard-editable and DST/midnight-aware). Active timers show a concentric progress ring around the owl toggle and one-click `+15m` / `+30m` extend.
- **Menu Bar Live Countdown Badge** — Optional compact remaining-time badge (`1h30m` / `42m`) right next to the menu bar owl.
- **Custom Global Shortcut Recorder** — Record your own global hotkey (default `⌃⌥⌘L`, or clear to disable) directly in Settings via Carbon `RegisterEventHotKey` (zero Accessibility permissions required).
- **Low-Battery Protection & AC-Only Mode** — Unified scale from `Off` through `5% – 80%` to `AC Only`. Automatically pauses on battery at or below your threshold (or immediately on unplug in AC-Only mode), keeps your active state and timer's original end time, and auto-resumes on AC power or `+5%` above the threshold.
- **Overheat Pause (Thermal Guard)** — Watches macOS `ProcessInfo.thermalState` and automatically pauses at **Critical** thermal pressure, resuming once temperature drops to **Fair** or **Nominal** (on by default; toggleable in Settings).
- **Opt-In URL Automation (`staylid://`)** — Disabled by default for security; enable in Settings to control StayLid from Raycast, Alfred, Apple Shortcuts, or shell scripts (`staylid://on`, `staylid://on?minutes=60`, `staylid://off`, `staylid://toggle`, `staylid://timer?minutes=90`).
- **Event-Driven Backlight Control** — Subscribes to `IOPMrootDomain` lid events via IOKit and controls the built-in display backlight in-process. Restores brightness before sleeping on timer/battery auto-off so the screen does not wake up black.
- **Reboot & Upgrade Auto-Restore** — Safely re-enables normal sleep before macOS restarts, logs out, or the app is replaced by an upgrade, then turns itself back on the next time StayLid starts (expired timers and the low-battery threshold are respected). Enable **Launch at Login** (macOS 13+) so this happens automatically after you log in; on macOS 11–12, add StayLid to Login Items yourself or open it manually. Manual Off / Quit clears the restore state.
- **Bilingual UI (English & 简体中文)** — Automatically follows macOS language settings, with an inline `Auto / EN / 中文` switcher in Settings (`⌘,`).
- **Clean One-Click Uninstall** — Isolated at the bottom of Settings; confirms normal sleep is restored, removes the sudoers rule (with admin auth), deletes StayLid's preferences and logs, and moves the app to Trash.

---

## Installation

### Option 1: Download Pre-built DMG (Recommended)

1. Go to **[Releases](https://github.com/H4Ha/StayLid/releases)** and download `StayLid_v1.1.0.dmg` (Universal Binary: Apple Silicon & Intel).
2. Double-click the DMG and drag **StayLid.app** into the **Applications** folder following the installer guide.
3. Open **StayLid** from the Applications folder (or Spotlight).

### First Launch (Gatekeeper Note)

StayLid is open-source and ad-hoc signed (without a paid Apple Developer certificate), so macOS Gatekeeper may block the first launch:

- **macOS 15+**: Double-click StayLid, click **Done**, then open **System Settings → Privacy & Security** and click **Open Anyway** at the bottom.
- **macOS 14 and earlier**: Right-click `StayLid.app` → **Open** → confirm **Open**.
- Or clear quarantine in Terminal:
  ```bash
  xattr -cr /Applications/StayLid.app
  ```

The first time you enable StayLid, macOS prompts for your administrator password once to install the minimal sudoers rule. After that, toggling requires no password.

### Option 2: Build & Verify from Source

Building requires only Xcode Command Line Tools (`xcode-select --install`) — no third-party dependencies. The test runner also uses the `python3` that ships with the Command Line Tools.

```bash
git clone https://github.com/H4Ha/StayLid.git
cd StayLid

# Build Universal .app (arm64 + x86_64, min macOS 11.0)
./scripts/build.sh

# Build styled DMG installer
./scripts/build.sh dmg

# Run offline verification suite (81 regression checks + 25,000 traces + 40k helper props + 3.04M-state BFS model check + 16 shell checks)
./scripts/test.sh
```

---

## Security & Architecture

- **Least-Privilege Sudoers**: Installs `/etc/sudoers.d/staylid-<uid>` allowing **only your UID** to run two fixed commands:
  ```text
  #<uid> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
  ```
- **Validated Before Install**: Writes to a temporary file first and verifies with `visudo -cf` before moving into place.
- **Legacy `nosleep-mac` Cleanup**: If the overly broad rule from `nosleep-mac <= v1.6` (`/etc/sudoers.d/nosleep` containing `ALL ALL=NOPASSWD: /usr/bin/pmset`, which lets any account run any `pmset` command without a password) is found, StayLid offers at launch to replace it with the scoped rule above (administrator password required). The old file is deleted only if its content matches exactly; other accounts still using the old app must authorize again. **Uninstall** removes the same exact-match file.
- **Zero Network Traffic**: StayLid never connects to the internet or sends telemetry.
- **No `/tmp` Scripts**: Lid, battery, and backlight handling runs in-process inside a single native Swift executable. The only helpers it starts are fixed system tools by absolute path: `/usr/bin/sudo /usr/bin/pmset -a disablesleep 0|1`, `/usr/bin/pmset -g` and `sleepnow`, a one-time `/usr/bin/pkill` of the legacy nosleep-mac helper if present, and administrator scripts run through the macOS password dialog: one that installs or removes the sudoers rule, and, only if the passwordless command fails when you quit, one that runs `/usr/bin/pmset -a disablesleep 0`.

See **[docs/VERIFICATION.md](docs/VERIFICATION.md)** for the 28 invariants and how each one is checked, what the tests do not cover, the defects found and fixed, and how 22 historical bugs map to checks.

---

## Limits & Safety Notes

- **Force-quit or crash leaves sleep disabled.** If StayLid is killed (Force Quit, `kill -9`) or crashes while enabled, macOS keeps sleep disabled and nothing is left to dim the display or watch the battery. Reopen StayLid (it adopts the active state so you can turn it off) or run `sudo pmset -a disablesleep 0`.
- **Heat.** A Mac that stays awake with the lid closed keeps producing heat. Do not put it in a bag or sleeve while StayLid is active.
- **Low-battery protection works only while StayLid is running**, and it is skipped if you choose **Enable Anyway** at or below the threshold, until you plug in or charge above it.
- **Backlight control uses Apple's private `DisplayServices` framework.** If a future macOS changes it, StayLid still keeps the Mac awake but shows "Cannot control display brightness; screen may stay on with lid closed".
- **External-display clamshell mode.** When macOS itself turns off the built-in display (lid closed with an external monitor), StayLid does not dim the backlight.
- **Do not run StayLid together with nosleep-mac.** Both toggle the same system setting. Quit nosleep-mac first: at launch StayLid stops nosleep-mac ≤ v1.6's `/tmp/nosleep_lidwatch.sh` helper and removes your `/tmp/nosleep_*` files. The per-user rule `/etc/sudoers.d/nosleep-<uid>` written by nosleep-mac v1.7 fork builds is never touched by StayLid; remove it with that app's own Uninstall.

---

## System Requirements

- **macOS 11.0 (Big Sur)** or later
- **Apple Silicon** (M1 and later) and **Intel** Macs (Universal Binary)
- Administrator password on first enable (for one-time sudoers setup)

---

## Project Structure

```text
StayLid/
├── Sources/
│   ├── StayLidCore.swift              # Pure functional state machine & UI helpers (zero IO)
│   └── StayLid.swift                  # Non-activating Control-Center panel, IOKit/DisplayServices/HotKey shell
├── Resources/
│   ├── AppIcon.png                    # 1024x1024 macOS app icon source
│   ├── dmg-background.tiff            # HiDPI (1x + 2x) drag-to-Applications DMG background
│   ├── Info.plist                     # App bundle metadata
│   ├── QuickStart.txt                 # Bilingual quick-start guide
│   ├── en.lproj/InfoPlist.strings
│   └── zh-Hans.lproj/InfoPlist.strings
├── scripts/
│   ├── build.sh                       # Universal Binary build & styled DMG packager
│   └── test.sh                        # Fast offline verification runner
├── tests/
│   └── verify/
│       ├── main.swift                 # 81 regression checks, 25k-trace fuzzer & multi-core BFS model checker
│       └── shell_checks.swift         # 16 checks: sudoers, vnode cache, owl cache, SF Symbols, i18n & IOKit benchmark
├── docs/
│   ├── VERIFICATION.md                # Invariants, test coverage & defect log
│   ├── wordmark-light.svg             # Official StayLid vector wordmark (Light)
│   ├── wordmark-dark.svg              # Official StayLid vector wordmark (Dark)
│   ├── highlights-en.svg              # Performance & responsiveness visual (EN)
│   ├── highlights-zh.svg              # Performance & responsiveness visual (ZH)
│   ├── use-cases-en.svg               # Use cases & workflow visual (EN)
│   ├── use-cases-zh.svg               # Use cases & workflow visual (ZH)
│   ├── showcase-en.png                # 3-column UI showcase (EN)
│   ├── showcase-zh.png                # 3-column UI showcase (ZH)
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

## Acknowledgements

Inspired by **[1073020318-cell/nosleep-mac](https://github.com/1073020318-cell/nosleep-mac)** — thanks to its author for sharing the initial idea.

## License

[MIT License](LICENSE) — free to use, modify, and distribute, provided the copyright and permission notice are kept.

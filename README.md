<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="StayLid icon">
</p>

<h1 align="center">StayLid</h1>

<p align="center">
  <strong>Keep your MacBook awake with the lid closed — while turning off the built-in display to save power.</strong>
</p>

<p align="center">
  English · <a href="README_zh.md">简体中文</a> · <a href="docs/VERIFICATION.md">Verification</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2011%2B%20(Universal)-blue" alt="platform">
  <img src="https://img.shields.io/badge/version-v1.0.2-green" alt="version">
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-orange" alt="swift">
  <img src="https://img.shields.io/badge/click%20handler-~3--5ms%20main%20thread-brightgreen" alt="menu-bar click handler time on the main thread">
  <img src="https://img.shields.io/badge/model--checked-295%2C986%20abstract%20states-blueviolet" alt="model-checked">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="license">
</p>

<p align="center">
  <img src="docs/preview-dark.png" width="260" alt="StayLid Dark Mode Control-Center Panel">
  &nbsp;&nbsp;
  <img src="docs/preview-light.png" width="260" alt="StayLid Light Mode Custom Timer Drawer">
  &nbsp;&nbsp;
  <img src="docs/preview-settings.png" width="260" alt="StayLid Settings Panel">
</p>

---

## Overview

**StayLid** is a lightweight, pure-Swift macOS Control-Center menu bar utility that prevents your MacBook from sleeping when you close the lid — ideal for long downloads, local servers, AI agents, SSH sessions, builds, or background automation.

When the lid closes, StayLid dims the built-in backlight to zero using macOS's `DisplayServices` framework and restores brightness the instant you open the lid. Its sleep, timer, battery, and backlight decisions live in a zero-IO pure-Swift core (`Sources/StayLidCore.swift`) tested by **57 deterministic regression checks**, **10,000 randomized traces (369,984 transitions)**, and an exhaustive BFS model check over **295,986 abstract states (8,470,034 transitions)**. These are automated tests, not a mathematical proof, and they cover the core rather than the system-facing shell; [docs/VERIFICATION.md](docs/VERIFICATION.md) lists what is and is not covered.

> **Upstream Credit**: StayLid is based on [1073020318-cell/nosleep-mac](https://github.com/1073020318-cell/nosleep-mac) (MIT License, © 2026 龙皇), rewritten in pure Swift and maintained as a standalone bilingual project.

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
  <img src="docs/perf-en.svg" width="840" alt="StayLid v1.0.1 vs v1.0.2 Performance Comparison">
</p>

StayLid v1.0.2 profiled the menu-open path, status reads, and per-second redraws on Apple Silicon hardware:

| Metric | Before (v1.0.1 / Subprocess) | Now (v1.0.2) | What Changed |
|---|---|---|---|
| **Menu-bar click (main thread)** | `~300–520 ms` | **`~3–5 ms`** (**~60–170× faster**) | Moved `SMAppService.mainApp.status` (`~241 ms` × up to 2 XPC calls) off the main thread onto a serial queue with cached state; switched from cold `NSPopover` rebuild to a pre-warmed `StatusPanel` opened on mouse-down |
| **Lid & sleep status read** | `~82 ms` (a `pmset -g` subprocess; StayLid uses it only as a fallback) | **`~0.005 ms`** (in-process since v1.0.0) | Direct IOKit reads (`IOPMrootDomain` `SleepDisabled` & `AppleClamshellState`), about 16,000× faster than the subprocess on the test Mac; v1.0.2 moves the periodic sync's rare `pmset -g` fallback off the main thread. Benchmarked on every `./scripts/test.sh` run (the check requires >100×) |
| **App icon decode per render** | `~4.0 ms` / render | **`~0 ms`** after the first load | Replaced repeated `NSImage(contentsOfFile:)` disk reads of `AppIcon.icns` with a static in-memory cache |
| **Default Home height** | `540–704 pt` | **`~227 pt`** (**~60% more compact**) | Focused Home panel with fixed-height timer strip (zero height jump when starting/canceling timers) and dedicated full-height Settings (`⌘,`) & About views |
| **App activation on open** | Activates StayLid (`NSApp.activate`) | **No app activation** | Borderless `.nonactivatingPanel` floats above full-screen apps and opens without activating StayLid, so your editor or terminal stays the frontmost app. The panel takes keyboard input only while it is open; confirmation dialogs still come to the front |
| **1 Hz timer redraw scope** | Full view tree every second | **Isolated leaf views** | Dedicated `TickClock` re-renders only five small leaf views (countdown ring, remaining time, "Until" label, elapsed badge, custom-timer preview), and only while the panel is open; the tick does not re-render the rest of the panel |

> Hardware figures (`menu-bar click`, `AppIcon.icns` decode, and `SMAppService` XPC latency) were measured on an Apple Silicon MacBook running macOS; actual timings vary by machine and OS load. The IOKit vs `pmset -g` benchmark runs locally every time you execute `./scripts/test.sh`.

---

## Features

- **Instant Non-Activating Control-Center Panel & 3-State Owl** — Pre-warmed translucent macOS panel that opens on mouse-down without activating StayLid (your current app stays frontmost), closes cleanly on clicking the menu bar icon again or pressing `Esc`, and pairs a centered circular owl toggle with live dynamic percentage battery (`0%–100%` fill + power-adapter bolt), lid status, and session duration. Right-click (or Option-click) the menu bar owl for an instant toggle.
- **Compact Timer Strip & Inline Custom Drawer** — Pick quick presets (`30m / 1h / 2h / 4h / 8h`), or expand the inline drawer for any custom duration (`1m – 24h`, with adaptive `5m / 15m / 30m` stepping and `⌥`-click `1m` fine stepping) or target clock time (`Until Time`, keyboard-editable and DST/midnight-aware). Active timers show a concentric progress ring around the owl toggle and one-click `+15m` / `+30m` extend.
- **Menu Bar Live Countdown Badge** — Optional compact remaining-time badge (`1h30m` / `42m`) right next to the menu bar owl.
- **Global Shortcut (`⌃⌥⌘L`)** — Toggle StayLid from any app via Carbon `RegisterEventHotKey` (requires zero Accessibility permissions; toggleable in Settings).
- **Low-Battery Protection (Auto-Pause & Auto-Resume)** — Presets (`Off / 10% / 20% / 30%`) plus custom threshold (`5% – 80%`). Automatically pauses on battery at or below your threshold, keeps your active state and your timer's original end time (the timer keeps counting during the pause; if it runs out first, StayLid stays off), and auto-resumes on AC power or `+5%` above the threshold.
- **Event-Driven Backlight Control** — Subscribes to `IOPMrootDomain` lid events via IOKit and controls the built-in display backlight in-process. Restores brightness before sleeping on timer/battery auto-off so the screen does not wake up black.
- **Reboot & Upgrade Auto-Restore** — Safely re-enables normal sleep before macOS restarts, logs out, or the app is replaced by an upgrade, then turns itself back on the next time StayLid starts (expired timers and the low-battery threshold are respected). Enable **Launch at Login** (macOS 13+) so this happens automatically after you log in; on macOS 11–12, add StayLid to Login Items yourself or open it manually. Manual Off / Quit clears the restore state.
- **Bilingual UI (English & 简体中文)** — Automatically follows macOS language settings, with an inline `Auto / EN / 中文` switcher in Settings (`⌘,`).
- **Clean One-Click Uninstall** — Isolated at the bottom of Settings; confirms normal sleep is restored, removes the sudoers rule (with admin auth), deletes StayLid's preferences and logs, and moves the app to Trash.

---

## Installation

### Option 1: Download Pre-built DMG (Recommended)

1. Go to **[Releases](https://github.com/H4Ha/StayLid/releases)** and download `StayLid_v1.0.2.dmg` (Universal Binary: Apple Silicon & Intel).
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

# Run offline verification suite (57 regression checks + 10,000 random traces + 295,986-state BFS model check + 13 shell checks)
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

See **[docs/VERIFICATION.md](docs/VERIFICATION.md)** for the 17 invariants and how each one is checked, what the tests do not cover, the defects found and fixed, and how 16 historical bugs map to checks.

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
│   ├── QuickStart.txt                 # Bilingual DMG quick-start guide
│   ├── en.lproj/InfoPlist.strings
│   └── zh-Hans.lproj/InfoPlist.strings
├── scripts/
│   ├── build.sh                       # Universal Binary build & styled DMG packager
│   └── test.sh                        # Fast offline verification runner
├── tests/
│   └── verify/
│       ├── main.swift                 # 57 regression checks, 10k-trace fuzzer & BFS model checker
│       └── shell_checks.swift         # Sudoers scripts, owl icon, SF Symbols, localization & IOKit benchmark
├── docs/
│   ├── VERIFICATION.md                # Invariants, test coverage & defect log
│   ├── perf-en.svg                    # Performance comparison visual (EN)
│   ├── perf-zh.svg                    # Performance comparison visual (ZH)
│   ├── use-cases-en.svg               # Use cases & workflow visual (EN)
│   ├── use-cases-zh.svg               # Use cases & workflow visual (ZH)
│   ├── preview-dark.png
│   ├── preview-dark-zh.png
│   ├── preview-light.png
│   └── preview-settings.png
├── README.md
├── README_zh.md
└── LICENSE
```

---

## Acknowledgements

Special thanks to **[1073020318-cell](https://github.com/1073020318-cell/nosleep-mac)** for creating and open-sourcing the original `nosleep-mac` project under the MIT License, which sparked this project.

## License

[MIT License](LICENSE) — free to use, modify, and distribute, provided the copyright and permission notice are kept.

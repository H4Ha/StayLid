<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="StayLid icon">
</p>

<h1 align="center">StayLid</h1>

<p align="center">
  <strong>Keep your MacBook awake with the lid closed — while turning off the built-in display to save power.</strong>
</p>

<p align="center">
  English · <a href="README_zh.md">简体中文</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2011%2B%20(Universal)-blue" alt="platform">
  <img src="https://img.shields.io/badge/version-v1.0.0-green" alt="version">
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-orange" alt="swift">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="license">
</p>

---

## Overview

**StayLid** is a lightweight, pure-Swift macOS menu bar utility that prevents your MacBook from sleeping when you close the lid — ideal for long downloads, local servers, AI agents, SSH sessions, builds, or background automation.

When the lid closes, StayLid dims the built-in backlight to zero using macOS's `DisplayServices` framework (no Python or shell polling required) and restores brightness the instant you open the lid.

> **Upstream Credit**: StayLid is based on [1073020318-cell/nosleep-mac](https://github.com/1073020318-cell/nosleep-mac) (MIT License, © 2026 龙皇), rewritten in pure Swift and maintained as a standalone bilingual project. It adds tightly scoped per-user sudoers permissions, event-driven IOKit lid monitoring, low-battery pause/auto-resume, reboot restoration, a custom 3-state menu bar owl icon, and an automated 62-scenario offline sandbox test suite.

---

## Features

- **Keep Awake with Lid Closed** — Toggles `pmset -a disablesleep` with an `IOPMAssertion` (`PreventUserIdleSystemSleep`), without overwriting your personal display/disk sleep timers.
- **Event-Driven Backlight Control** — Subscribes to `IOPMrootDomain` lid events via IOKit (near-zero idle CPU) and controls the built-in display backlight in-process. Restores brightness before sleeping on timer/battery auto-off so the screen does not wake up black.
- **Auto-Off Timers** — Choose `30m / 1h / 2h / 4h / 8h` with a live second-by-second countdown. Selecting a timer while off automatically turns StayLid on, and unfinished timers persist across restarts.
- **Low-Battery Protection (Auto-Pause & Auto-Resume)** — Automatically pauses when running on battery at or below `10% / 20% / 30%` (default `20%`), keeps your active state and your timer's original end time (the timer keeps counting during the pause; if it runs out first, StayLid stays off), and automatically resumes once plugged in or charged `+5%` above the threshold.
- **Reboot & Upgrade Auto-Restore** — Safely re-enables normal sleep before macOS restarts, logs out, or the app is replaced by an upgrade, then turns itself back on the next time StayLid starts (expired timers and the low-battery threshold are respected). Enable **Launch at Login** (macOS 13+) so this happens automatically after you log in; on macOS 11–12, add StayLid to Login Items yourself or open it manually. Manual Off / Quit clears the restore state.
- **Bilingual UI (English & 简体中文)** — Automatically follows macOS language settings, with an in-menu language switcher (`System Default / English / 简体中文`).
- **Launch at Login** — One-click toggle in the menu bar (`SMAppService`, macOS 13+).
- **Clean One-Click Uninstall** — Re-enables normal sleep, removes the sudoers rule (with admin auth), deletes StayLid's preferences and logs, and moves the app to Trash.

---

## Installation

### Option 1: Download Pre-built DMG (Recommended)

1. Go to **[Releases](https://github.com/H4Ha/StayLid/releases)** and download `StayLid_v1.0.0.dmg` (Universal Binary: Apple Silicon & Intel).
2. Open the DMG and drag **StayLid.app** into **Applications**.
3. Open **StayLid** from the Applications folder (or Spotlight).

### First Launch (Gatekeeper Note)

StayLid is open-source and ad-hoc signed (without a paid Apple Developer certificate), so macOS Gatekeeper may block the first launch:

- **macOS 15+**: Double-click StayLid, click **Done**, then open **System Settings → Privacy & Security** and click **Open Anyway** at the bottom.
- **macOS 14 and earlier**: Right-click `StayLid.app` → **Open** → confirm **Open**.
- Or clear quarantine in Terminal:
  ```bash
  xattr -cr /Applications/StayLid.app
  ```

The first time you click **Enable StayLid**, macOS will prompt for your administrator password once to install the minimal sudoers rule. After that, toggling requires no password.

### Option 2: Build from Source

Building requires only Xcode Command Line Tools (`xcode-select --install`) — no third-party dependencies. The test runner also uses the `python3` that ships with the Command Line Tools.

```bash
git clone https://github.com/H4Ha/StayLid.git
cd StayLid

# Build Universal .app (arm64 + x86_64, min macOS 11.0)
./scripts/build.sh

# Build DMG installer
./scripts/build.sh dmg

# Run offline sandbox test suite (does not modify host settings)
./scripts/test.sh
```

---

## Usage

Once launched, StayLid appears in the macOS menu bar with a 3-state owl icon (wide-awake when active, sleeping when off, half-lidded when paused for low battery):

| Menu Item | Description |
|---|---|
| **Enable / Disable StayLid** | Turn lid-closed awake mode on or off |
| **Auto-Off Timer** | Set a `30m / 1h / 2h / 4h / 8h` countdown (auto-enables if currently off) |
| **Cancel Auto-Resume (Stay Off)** | Shown only while paused for low battery; stays off instead of auto-resuming |
| **Low-Battery Protection** | Auto-pause on battery at or below `10% / 20% / 30%` (or disable); auto-resumes on power/recovery |
| **Launch at Login** | Start automatically on login (macOS 13+, pairs well with reboot auto-restore) |
| **Language** | Switch between `System Default`, `English`, and `简体中文` |
| **About StayLid → View Log** | Reveal `~/Library/Logs/StayLid.log` in Finder |
| **Quit (Restore Normal Sleep)** | Quit and restore normal sleep |
| **Uninstall & Quit** | Restore normal sleep, remove sudoers/prefs/logs, and move app to Trash |

---

## Security & Architecture

- **Least-Privilege Sudoers**: Installs `/etc/sudoers.d/staylid-<uid>` allowing **only your UID** to run two fixed commands:
  ```text
  #<uid> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
  ```
- **Validated Before Install**: Writes to a temporary file first and verifies with `visudo -cf` before moving into place.
- **Legacy `nosleep-mac` Cleanup**: If the overly broad rule from `nosleep-mac <= v1.6` (`/etc/sudoers.d/nosleep` containing `ALL ALL=NOPASSWD: /usr/bin/pmset`, which lets any account run any `pmset` command without a password) is found, StayLid offers at launch to replace it with the scoped rule above (administrator password required). The old file is deleted only if its content matches exactly; other accounts still using the old app must authorize again. **Uninstall & Quit** removes the same exact-match file.
- **Zero Network Traffic**: StayLid never connects to the internet or sends telemetry.
- **No `/tmp` Scripts**: Lid, battery, and backlight handling runs in-process inside a single native Swift executable. The only helpers it starts are fixed system tools by absolute path: `/usr/bin/sudo /usr/bin/pmset -a disablesleep 0|1`, `/usr/bin/pmset -g` and `sleepnow`, a one-time `/usr/bin/pkill` of the legacy nosleep-mac helper if present, and administrator scripts run through the macOS password dialog: one that installs or removes the sudoers rule, and, only if the passwordless command fails when you quit, one that runs `/usr/bin/pmset -a disablesleep 0`.

| Component | Technology | Notes |
|---|---|---|
| Menu Bar UI | Swift + AppKit | `NSStatusItem`, `LSUIElement` accessory app |
| Lid Monitoring | IOKit (`IOPMrootDomain`) | Event-driven notification + 1s in-process fallback, zero subprocesses |
| Backlight Control | `DisplayServices` | In-process built-in display brightness save/dim/restore with read-back verification |
| Sleep Prevention | `pmset` + `IOPMAssertion` | Only toggles `disablesleep` + `PreventUserIdleSystemSleep`; preserves user power timers |
| Battery Monitoring | `IOKit.ps` | Event-driven `IOPSNotificationCreateRunLoopSource` callback |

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
│   └── StayLid.swift                  # Complete pure-Swift menu bar app
├── Resources/
│   ├── AppIcon.png                    # 1024x1024 macOS app icon source
│   ├── Info.plist                     # App bundle metadata
│   ├── QuickStart.txt                 # Bilingual DMG quick-start guide
│   ├── en.lproj/InfoPlist.strings
│   └── zh-Hans.lproj/InfoPlist.strings
├── scripts/
│   ├── build.sh                       # Universal Binary build & DMG packager
│   └── test.sh                        # Offline sandbox test runner
├── tests/
│   └── sim/                           # In-memory system fakes & 62-scenario test suite
├── README.md
├── README_zh.md
└── LICENSE
```

---

## Acknowledgements

Special thanks to **[1073020318-cell](https://github.com/1073020318-cell/nosleep-mac)** for creating and open-sourcing the original `nosleep-mac` project under the MIT License, which sparked this project.

## License

[MIT License](LICENSE) — free to use, modify, and distribute, provided the copyright and permission notice are kept.

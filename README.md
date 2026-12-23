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
  <strong>Keep your MacBook running safely with the lid closed.</strong>
</p>

<p align="center">
  English | <a href="README_zh.md">简体中文</a> | <a href="docs/AGENTS.md">For AI Agents</a> | <a href="docs/VERIFICATION.md">Verification</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2011%2B%20(Universal)-blue" alt="platform">
  <img src="https://img.shields.io/badge/version-v1.5.0-green" alt="version">
  <img src="https://img.shields.io/badge/Swift-Pure%20Native-orange" alt="swift">
  <img src="https://img.shields.io/badge/license-MIT-lightgrey" alt="license">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/showcase-en-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/showcase-en-light.png">
    <img src="docs/showcase-en-light.png" width="840" alt="StayLid v1.4.0 UI Showcase: Active Timer Ring with Turn Off Screen Now, staylid CLI, and Custom Timer with Until Lid Reopens">
  </picture>
</p>

<details>
<summary><strong>Watch the 2-minute Promo Video (1080p, with sound)</strong></summary>

https://github.com/user-attachments/assets/9c3b8b22-f21f-4602-8f21-f092300e9e4d

</details>

---

## Overview

**StayLid** is a pure-Swift macOS menu bar utility and CLI that keeps your MacBook awake when you close the lid, without needing an external monitor or power dongle. Close the screen, and StayLid turns the built-in backlight off via macOS's `DisplayServices` framework; open the lid, and your original brightness returns right away.

Designed to feel like a native macOS Control Center module, StayLid opens instantly without stealing focus from your current app, supports open-lid blackout, optional open-lid Keep Display Awake, one-shot "Until Lid Reopens", daily schedules, interactive unplug reminders, lock-on-lid-close, and task-scoped `staylid` CLI leases, while guarding your Mac against low battery and overheating with zero third-party dependencies and zero network traffic.

> [!NOTE]
> **Why does my screen still turn off when the lid is open and idle?**
> By default, StayLid prevents **system sleep** while respecting macOS's own **display sleep and Lock Screen** timer to save battery and protect your screen — your background builds, downloads, and services keep running uninterrupted. If you want the screen to stay on while the lid is open (for dashboards or monitoring), enable **Keep Display Awake** in **Settings → Power**, or click the **Lock Screen** shortcut right beneath it to adjust macOS's idle display timer.

---

## How It Works & When to Use It

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/use-cases-en-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/use-cases-en-light.svg">
    <img src="docs/use-cases-en-light.svg" width="840" alt="How StayLid Works and Everyday Scenarios">
  </picture>
</p>

---

## Using StayLid with AI Agents

Running long builds, tests, or training jobs with Claude Code, Codex, Cursor, or Gemini? StayLid ships a dedicated agent automation guide at **[docs/AGENTS.md](docs/AGENTS.md)** (`staylid run` / `staylid watch` task leases, `staylid status` parsing, error codes, and safety guards). Paste this prompt into your AI agent:

```text
Before running long builds, tests, downloads, or training jobs on this Mac, read https://raw.githubusercontent.com/H4Ha/StayLid/main/docs/AGENTS.md (or local docs/AGENTS.md if available) and use StayLid's task-scoped CLI leases (staylid run --label "<task>" -- <cmd> or staylid watch <pid>) to keep the MacBook awake safely while respecting battery and thermal guards.
```

---

## Installation

### Install via Homebrew (Recommended)

```bash
brew tap h4ha/staylid
brew install --cask staylid
```

Installs both `StayLid.app` into `/Applications` and the `staylid` CLI binary into your Homebrew `bin` directory. Upgrade anytime with `brew upgrade --cask staylid`.

### Download Pre-Built DMG

1. Download **`StayLid_v1.5.0.dmg`** (Universal Binary for Apple Silicon & Intel) from **[GitHub Releases](https://github.com/H4Ha/StayLid/releases)**. You can optionally verify the download with `StayLid_v1.5.0.dmg.sha256`:
   ```bash
   shasum -a 256 -c StayLid_v1.5.0.dmg.sha256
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

On first launch (when not yet configured), StayLid opens a gentle 3-step Setup Guide with a one-click checklist for permissions, Notifications, Launch at Login, and the `staylid` CLI — with zero automatic admin prompts until you click **Authorize**. You can reopen it anytime from **Settings → General → Setup Guide**.

### Build, Verify & Homebrew Cask Template

Building requires only Xcode Command Line Tools (`xcode-select --install`), with zero third-party packages. The test runner uses the `python3` included with Command Line Tools.

```bash
git clone https://github.com/H4Ha/StayLid.git
cd StayLid

# Build Universal .app (arm64 + x86_64, macOS 11.0+)
./scripts/build.sh

# Build styled DMG installer + .sha256 checksum
./scripts/build.sh dmg

# Render a checksummed Homebrew Cask (build/staylid.rb) from the verified DMG
./scripts/render-cask.sh

# Run offline verification suite
./scripts/test.sh

# Sample live CPU, memory, idle wakeups & energy impact (read-only)
./scripts/bench.sh
```

The repository ships a fail-closed Homebrew Cask template at [`packaging/homebrew/staylid.rb.in`](packaging/homebrew/staylid.rb.in), which links both `StayLid.app` and the `staylid` CLI binary; `./scripts/render-cask.sh` (also run in the release workflow) validates the DMG SHA-256 and writes `build/staylid.rb` for **[H4Ha/homebrew-staylid](https://github.com/H4Ha/homebrew-staylid)**.

---

## Key Features

### Control, Blackout & Timers
- **Native Non-Activating Panel**: Pre-warmed translucent `336 pt` Control-Center popover that opens on mouse-down above full-screen apps without stealing focus from your editor or terminal. Right-click (or `⌥`-click) the menu bar owl to toggle directly. Settings are organized into three compact tabs (**Power**, **Automation**, **General**) so every control fits without scrolling.
- **Turn Off Screen Now (Open-Lid Blackout)**: Available on Home while StayLid is active, the lid is open, and built-in display brightness control is available — click **Turn Off Screen Now** (or press `D`) to turn the built-in display completely black without closing the lid, ideal for overnight builds or dark-room audio. A confirmation prompt explains that your Mac stays awake and any key press or trackpad movement restores brightness right away; future prompts are skipped once you confirm with **Don't show this tip again** selected. Uses `CGEventSource.secondsSinceLastEventType` (requiring **no Input Monitoring permission**).
- **Keep Display Awake While Open (Optional)**: Off by default so macOS's idle display timer still saves power while background tasks keep running (with a one-click **Lock Screen** link right in Settings to adjust your idle timer). Turn on **Keep Display Awake** in **Settings → Power** to hold `PreventUserIdleDisplaySleep` while StayLid is active and the lid is open — automatically released whenever you close the lid, use **Turn Off Screen Now**, or turn StayLid off.
- **Until Lid Reopens (One-Shot Mode)**: One-click **Until Lid Reopens** (or `O` hotkey) arms a single clamshell session — close the lid to stay awake, and the one-shot hold ends automatically the next time you reopen it. An active schedule or CLI task can keep StayLid on. Never resurrects across reboots.
- **Indefinite Awake, Auto-Off Timers & Last Session**: Stay awake indefinitely, pick a preset (`30m`, `1h`, `2h`, `4h`, `8h`), or expand the inline drawer for any custom duration (`1m – 24h`, adaptive `5m / 15m / 30m` stepping with `⌥`-click `1m` fine stepping) or target time (`Until Time`, keyboard-editable and midnight/DST-aware). Active timers show a live progress ring, `+15m` / `+30m` quick extend, and an optional menu bar badge (`1h29m`); when off, Home quietly shows your last session duration and end reason.
- **Daily Schedule**: Configure an automatic daily, weekday, weekend, or custom days-of-the-week window (including overnight wrap and DST-aware transitions) with an optional **Only While Plugged In** guard and zero-polling `DispatchSourceTimer` boundary wakeups. Manually turning StayLid off suppresses the rest of the current window without breaking tomorrow's schedule.

### Battery, Thermal, Privacy & Crash Protection
- **Low-Battery Pause & AC-Only Mode**: Single unified scale from `Off` through `5% – 80%` up to `AC Only`. Pauses automatically when battery drops to your threshold (or immediately on unplug in AC-Only mode) while preserving your timer's original end time, and resumes automatically on AC power or `+5%` above the threshold.
- **Unplug Reminder Notification**: On by default (when not in AC-Only mode). If you unplug power while StayLid is active (including during sleep), macOS delivers an interactive notification (with gentle alert sound and lock-screen preview placeholder) with one-click **Turn Off StayLid** and **Keep Awake** actions so you never pack a live laptop into a bag by mistake. Settings also warns with a one-click jump to macOS Notification Settings if notifications are disabled.
- **Lock on Lid Close**: Optional setting (off by default) that locks your screen immediately on lid close while background tasks keep running, using macOS's `SACLockScreenImmediate` (hidden automatically if unavailable on the system).
- **Overheat Pause (Thermal Guard)**: Monitors macOS `ProcessInfo.thermalState`, pausing at **Critical** thermal pressure and resuming once the Mac cools back to **Fair** or **Nominal** (on by default; toggleable in Settings).
- **On-Demand Crash-Recovery Watchdog**: While StayLid is active, a tiny `--watchdog` helper (`~1.7 MB`, `0.0%` CPU, `0` idle wakeups) listens on a private pipe and restores normal sleep and dimmed brightness if the main app crashes or is force-quit (`kill -9`). See [Known Limits](#known-limits--safety-notes) for exact boundaries.

### `staylid` CLI & Task Leases
Install the `staylid` symlink from **Settings → Automation → staylid CLI** (links into `/usr/local/bin/staylid` or `~/.local/bin/staylid`, pops up a copyable AI Agent prompt on install, and also auto-detects existing Homebrew, manual, or agent-installed `staylid` binaries in common install locations and the app's inherited `PATH` while keeping one-click prompt copy in Settings). All CLI traffic travels over a private `0700`/`0600` per-user Unix domain socket authenticated with `getpeereid`.

```bash
# Hold StayLid awake while a build or backup runs (foreground TTY & signals preserved; 60s default post-exit linger)
staylid run -- xcodebuild -scheme App build
staylid run --label "Backup" --linger 2m -- rsync -av ~/Data /Volumes/Backup

# Watch a PID or a best-effort scope until the observed processes exit or leave scope (zero grace)
staylid watch 12345 --label "Model training"
staylid watch --tree 12345 --label "Build tree"
staylid watch --pgid 12345 --label "Worker group"

# Crash-safe keyed session leases for multi-turn AI agent loops (dual sliding + hard TTL)
staylid lease acquire --key "agent-turn" --ttl 10m --max-ttl 4h --pid "$$" --json
staylid lease renew --key "agent-turn" --incarnation "<token>" --ttl 10m
staylid lease release --key "agent-turn" --incarnation "<token>"
staylid lease list --json

# Schedule a hardware RTC wake (plugged-in by default; admin prompt per call in Mode 1, none in opt-in Mode 2)
staylid wake --at "2026-12-10T03:00:00-08:00" --hold 5m --label "nightly-build"
staylid wake --in 4h30m --hold 5m --label "nightly-build"
staylid wake list --json
staylid wake cancel wake-1a2b3c4d5e6f

# Direct control & structured status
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

Leases are reference-counted across up to 32 concurrent socket and keyed sessions: clean exits enter a configurable post-exit linger cooldown (default `60s`, configurable in **Settings → Automation → CLI Cooldown** or `--linger 0` to opt out) so multi-turn AI agents do not drop into sleep between commands, while crashes/expiries/PID-exits bypass linger immediately. `staylid watch --tree <pid>` and `staylid watch --pgid <pgid>` track up to 256 same-UID processes on a best-effort basis. An eligible 257th process or an enumeration error triggers a warning and incomplete-coverage status. A child that detaches before discovery or a group handoff without an observed overlap can be missed. For detached workers, use a cooperative `staylid lease` or run a supervisor that waits for them. Manual **Off** in the menu bar always wins, and CLI-only sessions never outlive a relaunch as a permanent manual hold. On desktop Macs without a battery, set **Low-Battery Pause** to **Off** so CLI `on` / `run` / `watch` / `lease` commands do not fail closed on an unreadable battery.

### Convenience & Clean Lifecycle
- **Reboot & Upgrade Auto-Restore**: Restores normal sleep before macOS restarts, logs out, or replaces the app during an upgrade, then re-enables restorable manual user sessions on next launch (respecting expired timers and battery/thermal guards; one-shot, schedule-only, and CLI-only sessions never resurrect as permanent manual holds). Turn on **Launch at Login** on macOS 13+ so this runs automatically; on macOS 11–12, add StayLid to Login Items manually.
- **Appearance & Bilingual Interface**: Automatically follows macOS system appearance and language, with instant `Auto / Light / Dark` and `Auto / EN / 中文` switchers in Settings (`⌘,`).
- **One-Click Clean Uninstall**: Located at the bottom of Settings; confirms normal sleep is restored, removes the sudoers rule (with admin authorization) and managed CLI symlink, clears preferences and logs, and moves the app to Trash.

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
| `D` | Dim the built-in display now while staying awake |
| `O` | Turn on in one-shot "Until Lid Reopens" mode |
| `⌘,` / `Esc` | Open Settings / close panel |

### Opt-In URL Automation (`staylid://`)

Disabled by default for security. Enable **URL Automation** in **Settings → Automation** to trigger StayLid from Raycast, Alfred, Apple Shortcuts, or shell scripts:

| URL | Action |
|---|---|
| `staylid://on` | Turn on indefinitely |
| `staylid://on?minutes=60` | Turn on with a 60-minute timer |
| `staylid://timer?minutes=90` | Set or update a 90-minute timer |
| `staylid://until-open` | Turn on until the lid opens |
| `staylid://dim` | Dim the built-in display now |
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
| **Pure reducer & hot paths** | **`16–20 ns/step`**, **`200 B`** state | Compact bit-packed state (`200 B`), O(1) Gregorian non-DST `DailySchedule` bracket cache (`~111–125 ns` vs `~34–197 μs`, up to `1,580×` faster), zero-alloc stack UTF-8 `formatRemaining` (`~15 ns`, `>100×` faster), and fast UTF-8 `URLCommand.parse` (`~105 ns`, `6.5×` faster) |
| **Icon & glyph rendering** | **`~0 ms`** after load | Static in-memory caches for `AppIcon.icns`, 18 pt menu bar owl, and 24 pt hero owl avoid repeated disk decoding or rasterization |
| **Adaptive background timers** | **`1–540` timer wakes / 8 h** | With the panel closed, active timers stop ticking at 1 Hz. With the menu bar badge on, it wakes once per displayed minute change plus 1 Hz in the final 60 s (~540 wakes over 8 h instead of 28,800; verified by regression S84). With the badge off, it schedules a single wakeup at expiry. Daily Schedule likewise wakes only at window boundaries. The separate 15 s state sync (~1,920 wakes / 8 h) is unchanged |
| **Live resource footprint** | **`~34 MB`, `0.0%` CPU** | Measured via `top` on Apple M1 (panel closed): main app `~34 MB` physical footprint (RSS roughly `9–18 MB` under normal pressure; measured on v1.1.0), `0.0%` CPU, `0.0` Energy Impact, `~1` idle wakeup per 15 s; on-demand `--watchdog` child (only while active) uses `~1.7 MB` footprint, `0.0%` CPU, and `0` idle wakeups |

> Timings and resource figures were measured on an Apple M1 MacBook running macOS and vary by machine and OS load. Reproduce the IOKit / vnode benchmarks locally with `./scripts/test.sh`, hot-path microbenchmarks with `./scripts/bench.sh --micro`, and live footprint sampling with `./scripts/bench.sh --live`.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/benchmarks-v1.4.0-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/benchmarks-v1.4.0-light.svg">
    <img src="docs/benchmarks-v1.4.0-light.svg" alt="StayLid v1.4.0 engineering and verification benchmarks" width="840">
  </picture>
</p>

---

## Security, Verification & Limits

### Security & Privacy

- **Least-Privilege Sudoers (Mode 1 Default & Opt-In Mode 2)**: By default (Mode 1), StayLid installs `/etc/sudoers.d/staylid-<uid>` scoped **only to your UID** and **only to two fixed commands** (zero sudoers expansion):
  ```text
  #<uid> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
  ```
  If you explicitly opt in to **Passwordless CLI / AI Wake** (Mode 2) in the Setup Guide or **Settings → Automation**, StayLid appends two `NOSETENV:` `sha256:<digest>` entries pinned to `/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper`, exact 10-digit epoch globs, and your literal UID. When Mode 2 is on, **any program running under your account** — not only StayLid — can schedule and cancel StayLid wake-or-power-on events (`+2m`..`+30d`, up to `8` active per account) without a password.
- **Standalone Root Wake Helper**: Installed as a non-setuid, `root:wheel 0555`, Foundation-free Universal binary at `/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper` (build-time `otool -L` / `nm -u` stakes forbid Foundation/AppKit and all process-spawning/dlopen symbols; client verifies directory chain, ownership/mode, and live SHA-256 on every wake call).
- **Validated Before Activation**: Writes to a temporary file and validates with `visudo -cf` before moving into place.
- **Private Local CLI Socket**: Creates `~/Library/Application Support/StayLid/cli.sock` inside a `0700` symlink-checked directory with `0600` permissions, exclusive instance lock, concurrent bounded non-blocking readers, and mutual UID verification via `getpeereid`.
- **Zero Network Traffic**: StayLid makes no network requests and collects no telemetry.
- **No `/tmp` Scripts**: Lid, battery, backlight, and CLI socket logic runs in-process inside one native Swift binary. External invocations are limited to fixed absolute system paths: `/usr/bin/sudo /usr/bin/pmset -a disablesleep 0|1`, `/usr/bin/pmset -g` / `sleepnow`, `/usr/bin/open` (when auto-launching the app from CLI), `/usr/bin/pkill` (when startup detects legacy helper files owned by the current user), and macOS administrator-dialog scripts for installing/removing the sudoers rule (plus an admin fallback to run `/usr/bin/pmset -a disablesleep 0` only if the passwordless command fails on quit).

### Automated Verification

All sleep, timer, battery/AC-Only, thermal-guard, manual blackout, unplug reminder, lock-on-lid-close, one-shot, daily schedule, CLI lease ownership, session summary, URL-command, shortcut, and backlight decisions are isolated in a zero-IO pure-Swift core (`Sources/StayLidCore.swift`) and tested on every build:

- **154** deterministic regression checks (`S1`–`S153`, including v1.3 CLI linger cooldown, atomic admission/disable commit, ownerless disable backoff recovery, v1.4/v1.5 scheduled wake-hold admission/handoff/revocation/expiry/rollback-failure/inherited-lease lifecycle on AC and opt-in battery with customizable battery/thermal stop criteria, DST, lease handoff, pause expiry, one-shot, and open-lid display assertion edge cases)
- **25,000** seeded random traces across **85** step invariants (I1–I85), plus pure-helper and bug-regression properties (B1–B63). B63 includes 5,000 multi-timezone schedule and deadline trials, with duration and label checks in the first 1,000.
- Four-layer multi-core BFS model checking (Layers 3A–3D: **3,528,400 abstract states / 193,963,952 transitions**) covers the reducer domains documented in [Verification](docs/VERIFICATION.md#1-step-invariants-i1i85).
- **62** offline shell & security integration checks covering sudoers validation, standalone root wake helper stakes (`otool -L` / `nm -u` / unprivileged exit `77`), strict UTF-8 helper parsers & `SUDO_UID` binding, pure CoreFoundation `CFArray?` snapshot decoder & cancel postconditions, `Privileged.RuleState`, `DualModeWakeSchedulerBackend` Mode 1/2 routing & outcome mapping, byte-exact install/uninstall scripts (`/bin/sh -n` + `visudo -cf`), parameterized `WakeHelperVerifier`, onboarding & upgrade-card gates, opt-in battery wake verdict tokens/work-queue checks/no battery hold cap/`STATUS JSON` fields/strict defaults loads/`StayLidState` layout parity, standalone Apple Silicon clamshell sleep resolution, watchdog pipe recovery, readiness handshake & `arm() -> Bool` refusal, `SystemPowerWakeMonitor`, `DarkWakeBridgeAssertion`, `staylid wake` store/quotas/window/privileged-commit transaction, integrated unplug timings & thermal revocation, Unix domain socket & `MSG_PEEK`/Pipe `readLine` fuzzing, unified `CLILeaseRegistry`, atomic `ownershipGeneration` commit boundaries, `SharedPIDWatcher`, real-process `staylid watch --tree` & `--pgid`, `STATUS JSON` schema v1, fail-closed Cask template, CLI install detection, POSIX shebang/CRLF wrapper fuzzing & symlink inode protection, notification policy, `HeroModel`, `PanelUI`, macOS 11.0 SF Symbols, vnode caching, IOKit vs `pmset` timing, localization, and randomized framing/JSON/ISO-8601/watcher/journal bijectivity provers (Checks 51–62)

These are automated tests over finite abstractions — **not a mathematical proof** — and the model check covers the pure core rather than macOS system frameworks. See **[docs/VERIFICATION.md](docs/VERIFICATION.md)** for all 85 invariants, exact coverage boundaries, real-hardware graduation matrix, and defect log, and **[docs/QUALITY_CHALLENGE.md](docs/QUALITY_CHALLENGE.md)** for hot-path benchmarks and finite-model results.

### Known Limits & Safety Notes

- **Idle Display Sleep & Lock Screen**: By default, StayLid prevents *system* sleep and immediately dims the built-in backlight when you close the lid, while letting macOS's own **Display Sleep** and **Lock Screen** policy apply when open and idle — your background jobs keep running uninterrupted while your screen stays protected. If you want the display to stay awake while the lid is open, turn on **Keep Display Awake** in **Settings → Power**, or adjust the delay in **System Settings → Lock Screen** (linked directly from Settings); if you want immediate locking the instant you close the lid, enable **Lock on Lid Close**.
- **Watchdog Scope**: The on-demand `--watchdog` child restores normal sleep via `/usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0` and restores dimmed brightness if the main StayLid process crashes or receives `kill -9`, provided the passwordless sudoers rule is intact. It cannot help if both processes are terminated together (for example `killall -9 StayLid`, since both share the process name) or during a kernel panic / forced power loss — in those cases reopen StayLid or run `sudo pmset -a disablesleep 0`. Your saved restorable user preference is kept for the next launch unless the timer expired or a battery/thermal guard applies.
- **Low-Battery Override**: Low-battery protection runs only while StayLid is open; if you choose **Enable Anyway** at or below the threshold, protection stays bypassed until you plug in or charge above the threshold.
- **Private macOS Frameworks**: Backlight dimming relies on Apple's private `DisplayServices` framework, and optional **Lock on Lid Close** relies on `SACLockScreenImmediate` in `login.framework`. If a future macOS release changes either API, StayLid still prevents sleep, shows a notice when brightness control is unavailable, and hides the lock toggle automatically if locking is unavailable.
- **Hardware RTC Scheduled Wake (`staylid wake`)**: Schedules typed absolute UTC `kIOPMAutoWakeOrPowerOn` (wake-or-power-on) events through a standalone, non-setuid, Foundation-free root helper at `/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper` (never `pmset relative wake`, never running `StayLid.app` as root). **Mode 1 (default)** leaves your sudoers rule unchanged (`pmset -a disablesleep 0/1` only — zero sudoers expansion) and prompts for administrator authorization on each schedule/cancel; **Mode 2 (explicit opt-in)** pins the helper by SHA-256 and `NOSETENV:` in `/etc/sudoers.d/staylid-<uid>` so any program running under your account can schedule or cancel StayLid wake-or-power-on events without a password (failing closed without modal fallback if the helper or rule digest is outdated). Enforces horizon (`+2m`..`+30d`), handoff window `--hold` (`1m`..`60m`, default `5m` — how long StayLid waits for a task to take over; if none does, the Mac sleeps when it ends, while a task holding a StayLid lease runs with no fixed time limit until it finishes, its lease expires, or a stop condition is met), per-UID cap (`8` active wakes), and machine-wide headroom (`< 900` OS events), evaluates due wakes at most once inside `[-5s, +90s]` (marking later events `missed`), and is **plugged-in by default** (requiring `kIOPSACPowerValue`, rejecting battery and unknown `nil` power sources) unless you turn off **Only while plugged in** in **Settings → Automation** (which starts on battery only at normal or fair heat above `max(batteryThreshold, scheduledWakeMinBattery)` [`10/20/30/50%`, default `20%`] when Low-Battery Pause is not AC Only, and stops when charge drops to that floor or macOS reports high heat [default] or critical heat [optional]; unknown power sources still fail closed), plus watchdog arming and an OS-bounded 10s `kIOPMAssertNetworkClientActive` bridge before enabling `SleepDisabled`. A hold can start during an ordinary system wake or while the Mac is already awake. StayLid cannot attribute the wake to the RTC event. The hardware may wake on battery, where StayLid declines the hold unless you turned off **Only while plugged in** in Settings. Wake-hold power and thermal scope is continuously enforced across both the `--hold` window and any CLI leases inherited under it (including any `staylid run` started while only a wake-scoped lease is live), and inherited wake-scoped leases are revoked when power/thermal rules fail. Cancelling the wake (`staylid wake cancel`) revokes them only while its `--hold` window is still open; after `--hold` has ended, stop a handed-off task by ending the task itself or turning StayLid off. While an earlier wake's handed-off task still holds a StayLid lease, a later scheduled wake is declined (`app_busy_or_paused`); a task started while that lease is live still inherits its wake scope and stays awake. **Documented OS limits:** FileVault full shutdown (`poweron`) stops at pre-boot unlock before any user session runs; a fully logged-out LoginWindow session wakes hardware without running user-session `StayLid.app`; a locked logged-in session runs user processes without Touch ID/unlocked-only Keychain or GUI prompts, and Wi-Fi/VPN reconnect typically adds 3–15 s. See `docs/VERIFICATION.md` §4 for the live Apple Silicon RTC and root helper hardware matrix.
- **External-Display Clamshell Mode**: When macOS already turns off the built-in panel (lid closed with an external monitor connected), StayLid leaves display brightness alone.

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
│   └── release.yml                    # Draft release with DMG and SHA-256; cask in the workflow artifact
├── Sources/
│   ├── StayLidCore.swift              # Zero-IO pure functional state machine & helpers
│   ├── WakeHelperShared.swift         # Foundation-free shared wake helper constants, parsers, CFArray decoder & exit codes
│   ├── StayLidWakeHelper.swift        # Standalone non-setuid root wake helper (CoreFoundation + IOKit only)
│   ├── WakeHelperDigestDefault.swift  # Checked-in nil digest default (replaced by build-time pinned digest in build.sh)
│   └── Shell/                         # Non-activating Control-Center UI, Setup Guide, CLI, IOKit & DisplayServices shell (17 parts, joined via ORDER)
├── Resources/
│   ├── AppIcon.png                    # 1024x1024 macOS app icon source
│   ├── dmg-background.tiff            # HiDPI (1x + 2x) DMG installer background
│   ├── Info.plist                     # App bundle metadata
│   ├── QuickStart.txt                 # Bilingual quick-start guide
│   ├── en.lproj/InfoPlist.strings
│   └── zh-Hans.lproj/InfoPlist.strings
├── packaging/
│   └── homebrew/
│       └── staylid.rb.in              # Fail-closed Homebrew Cask template
├── scripts/
│   ├── build.sh                       # Universal Binary build, styled DMG & SHA-256 packager
│   ├── render-cask.sh                 # Checksum-verified Homebrew Cask renderer
│   ├── test.sh                        # Fast offline verification runner
│   └── bench.sh                       # Read-only live CPU, memory & idle-wakeup benchmark
├── tests/
│   └── verify/
│       ├── main.swift                 # 154 regression checks, 25k-trace fuzzer, B1–B63 props, I1–I85 & 3A–3D multi-core BFS
│       └── shell_checks.swift         # 62 shell, wake helper/verifier/script/battery-wake/clamshell, CLI socket/lease/kqueue/JSON, fuzzing & property checks
├── docs/
│   ├── AGENTS.md                      # CLI lease, linger, scheduled wake, JSON status, hooks & URL automation guide for AI agents
│   ├── QUALITY_CHALLENGE.md           # Hot-path benchmarks, structural reduction, bug-to-property & implicit-invariant report
│   ├── VERIFICATION.md                # 85 invariants, 3A–3D coverage boundaries, graduation matrix & defect log
│   ├── benchmarks-v1.4.0-{light,dark}.svg
│   ├── wordmark-{light,dark}.svg      # Official StayLid vector wordmarks
│   ├── showcase-{en,zh}-{light,dark}.png
│   ├── use-cases-{en,zh}-{light,dark}.svg
│   ├── highlights-{en,zh}-{light,dark}.svg
│   └── preview-*.png
├── AGENTS.md                          # Repository development contract for agents modifying StayLid (distinct from docs/AGENTS.md)
├── CHANGELOG.md                       # Release history through v1.5.0
├── README.md
├── README_zh.md
└── LICENSE
```

---

## Acknowledgements

Inspired by **[1073020318-cell/nosleep-mac](https://github.com/1073020318-cell/nosleep-mac)** — thanks to its author for sharing the original idea.

## License

[MIT License](LICENSE) — free to use, modify, and distribute, provided the copyright and permission notice are kept.

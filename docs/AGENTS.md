# StayLid Automation Guide for AI Agents

**StayLid** — Keep your MacBook running safely with the lid closed.

This document tells AI coding agents and automation assistants (Claude Code, Codex, Gemini, Cursor, custom scripts) how to keep a user's macOS laptop awake safely during long-running commands, builds, downloads, or training runs without leaking system sleep overrides.

---

## 1. Locate the `staylid` CLI

Check whether `staylid` is on `PATH` (installed automatically into Homebrew's `bin` directory by `brew tap h4ha/staylid && brew install --cask staylid`, or linked via Settings → **Automation** → **staylid CLI** into `/usr/local/bin/staylid` or `~/.local/bin/staylid`), or fall back to the app bundle executable:

```bash
STAYLID="$(command -v staylid || echo /Applications/StayLid.app/Contents/MacOS/StayLid)"
test -x "$STAYLID" || { echo "StayLid is not installed (install with: brew tap h4ha/staylid && brew install --cask staylid)"; exit 1; }
"$STAYLID" version
```

- All CLI traffic uses a per-user `0700`/`0600` Unix domain socket (`~/Library/Application Support/StayLid/cli.sock`) with mutual UID verification (`getpeereid`).
- `on`, `toggle`, `dim`, `run`, and `watch` automatically launch `StayLid.app` in the background if it is not running yet.
- `status` and `off` do **not** auto-launch `StayLid.app`; if no reply is received (for example, the app is not running or a socket connect, write, or read fails), they print `StayLid is not running.` to stderr and exit with code `1`.

---

## 2. Default Choice for Agents: Task-Scoped Leases

Always prefer **`staylid run`** (or **`staylid watch`**) over manual `staylid on` / `staylid off`.

### Wrap a command you are about to start

```bash
staylid run --label "xcodebuild" -- xcodebuild -scheme MyApp build
staylid run --label "pytest" -- pytest -q
staylid run --label "model-train" -- python3 train.py --epochs 50
```

How `staylid run` works:
1. Acquires a reference-counted awake lease from StayLid before executing your command.
2. Replaces itself with your command via `execvp`, preserving stdin, stdout, stderr, TTY, signals (`Ctrl-C`), and the command's exact exit code.
3. Releases the lease automatically when your command exits, crashes, or is killed (via Unix socket EOF + `kqueue EVFILT_PROC`).

### Attach to an already-running background process

```bash
staylid watch "$PID" --label "docker-build"
```

- Uses `kqueue EVFILT_PROC` (`NOTE_EXIT`) with `proc_pidinfo` start-time identity verification so PID reuse cannot hold the wrong process.
- Blocks until `<pid>` exits, then releases the lease automatically.

### Why leases are preferred over `on` / `off`
- **Automatic cleanup**: Even if the agent session crashes, times out, or is cancelled, the lease ends when the process exits.
- **Safe concurrency**: Up to **32** active and pending concurrent leases (`StayLidState.maxCliLeases`) share awake mode cleanly. Releasing one lease does not turn off StayLid while another lease, active Daily Schedule, or manual user session still holds it.
- **User stays in control**: Manual **Off** in the menu bar always wins. StayLid does not persist CLI-only leases for restoration (note that on launch, an already-disabled system sleep state is adopted as a manual hold).
- **Label limit**: Labels are stripped of control characters and truncated to **32 UTF-8 bytes** (defaults to the command basename for `run` or `pid <N>` for `watch`).

---

## 3. Direct Control & Status Reference

Use direct control only when the user explicitly asks to toggle StayLid, set a timer, dim the display, or inspect state.

| Command | Behavior | Exit codes |
|---|---|---|
| `staylid status` | Print current machine-readable state (does not auto-launch app) | `0` reply received, `1` no reply |
| `staylid on` | Request awake mode without setting a new timer. If already active, claim a manual hold and preserve any existing timer or Until Lid Reopens setting | `0` `OK ...`, `1` error, `2` usage |
| `staylid on 90m` | Turn on with a timer (`30m`, `2h`, `1h30m`, or plain minutes `90`). Durations below one minute are invalid. Durations above 1,440 minutes are capped | `0` `OK ...`, `1` error, `2` usage |
| `staylid on --until-open` | Turn on in one-shot **Until Lid Reopens** mode (alias `--oneshot`) | `0` `OK ...`, `1` error, `2` usage |
| `staylid dim` | Dim the built-in display now while staying awake (open lid only) | `0` `OK ...`, `1` error |
| `staylid off` | Turn off and restore normal sleep, or clear a safety pause (does not auto-launch app) | `0` `OK ...`, `1` error |
| `staylid toggle` | Toggle StayLid on or off | `0` `OK ...`, `1` error |
| `staylid run [--label NAME] -- <cmd> [args...]` | Hold awake lease while `<cmd>` runs | `<cmd>` exit code; `1` lease rejected; `2` usage; `126`/`127` exec error |
| `staylid watch <pid> [--label NAME]` | Hold awake lease until `<pid>` exits (`pid > 1`) | `0` process exited, `1` watch/lease error, `2` usage |
| `staylid version` | Print `StayLid <version>` | `0` |

Note on `OK accepted`: `OK accepted` acknowledges an asynchronous request, including an enable request, a disable request while active, or a dim request while off; check `staylid status` if you need to confirm the resulting state.

### Parsing `staylid status`

`staylid status` prints one line with the fields `OK status=... battery=... [timer=...] [until_open=1] [leases=...]`. Read `leases=` as the final field. Labels may contain spaces and commas, so use the numeric count and treat the label text as display text.

```text
OK status=active battery=84% timer=1h29m leases=1(xcodebuild)
OK status=off battery=100%
OK status=paused:battery battery=18%
OK status=paused:thermal battery=92%
```

Fields:
- `status=`: `active`, `off`, `paused:battery`, or `paused:thermal`
- `battery=`: `<percent>%` or `none` (no usable internal battery reading)
- Optional suffixes when applicable: `timer=<compact>` (e.g. `30s`, `45m`, `1h29m`, `2h`), `until_open=1`, `leases=<count>(<label1>,<label2>,...)`

---

## 4. Error Replies & How Agents Should Handle Them

Direct control commands print `ERR <code>` replies to stdout before exiting `1`. `run` and `watch` report lease rejection to stderr with `StayLid did not grant an awake lease.` and `StayLid rejected lease.`, respectively, before exiting `1`. Handle each case cleanly instead of retrying blindly:

| Reply / Message | Scope | Meaning | Recommended Agent Action |
|---|---|---|---|
| `ERR missing_rule` | Direct CLI | No recognized sudoers rule is available | Stop and ask the user to enable StayLid once in the menu bar UI (do **not** edit `/etc/sudoers.d` yourself) |
| `ERR battery` | Direct CLI | The Mac is running on battery power at or below the user's Low-Battery Pause threshold, the Mac is unplugged in AC-Only mode, or an existing low-battery pause has not yet met the recovery threshold | Respect the safety guard; inform the user and ask them to plug in power |
| `ERR battery_unavailable` | Direct CLI | Low-Battery Pause is enabled and there is no usable internal battery reading | Inform the user to set **Low-Battery Pause** to **Off** in **Settings → Power** |
| `ERR thermal` | Direct CLI | The thermal guard is enabled and macOS reports Critical thermal pressure or an existing thermal pause has yet to recover from Serious pressure | Respect the thermal guard; wait for cooldown rather than bypassing |
| `ERR busy` | Direct CLI | StayLid is mid-transition, showing a modal alert, uninstalling, or shutting down | Wait ~1 second and retry once, or inform the user |
| `ERR backlight_unavailable` | Direct CLI (`dim`) | There is no available backlight or the lid cannot be confirmed open | Skip dimming; awake protection still works normally |
| `ERR dim_failed` | Direct CLI (`dim`) | The manual dim request did not leave manual dim active with the backlight dimmed | Skip dimming and report the failure if dimming was explicitly requested |
| `ERR max_leases` | Socket reply (`HOLD`) | 32 active and pending concurrent CLI leases are already held | Check `staylid status` for stale jobs and report to the user |
| `ERR safety_pause` | Socket reply (`HOLD`) | Lease rejected because a battery or thermal safety pause intervened | Check `staylid status` and inform the user of the active guard |
| `ERR cancelled` | Socket reply (`HOLD`) | Lease cancelled by manual Off, a missing authorization rule, or a failed enable | Check `staylid status` and inform the user |
| `StayLid is not running.` | `status` / `off` stderr | No reply received (`status` and `off` do not auto-launch the app; also occurs on socket connect/write/read failure) | Treat the state as unavailable when `status` cannot get a reply |

---

## 5. Opt-In URL Automation (`staylid://`)

URL automation is **disabled by default** for security. If the user enables **URL Automation** in **Settings → Automation**, scripts, Apple Shortcuts (**Open URLs**), Raycast Script Commands, or Alfred workflows can call:

```bash
open "staylid://on"
open "staylid://on?minutes=60"     # alias: staylid://enable?m=60 (1–1440 min)
open "staylid://timer?minutes=90"  # start StayLid with a timer or update the current timer
open "staylid://until-open"        # alias: staylid://oneshot
open "staylid://dim"               # alias: staylid://blackout
open "staylid://off"               # alias: staylid://disable
open "staylid://toggle"
```

Notes:
- `on` and `enable` accept one optional `minutes` or `m` parameter. `timer` requires one. The value must be a positive integer and is capped at 1,440. All other commands reject query parameters.
- Safety prompts (low battery, critical thermals) still apply.
- For AI agents running in a shell, **`staylid run` / `staylid watch` is strongly preferred over `staylid://`**, because the CLI gives structured exit codes, status readback, and automatic lease release.

---

## 6. Hard Safety Rules for AI Agents

1. **Never run `sudo pmset` directly** to bypass StayLid, and never modify `/etc/sudoers.d/`.
2. **Never bypass `ERR battery` or `ERR thermal`** — those guards protect the user's MacBook.
3. **Never call `staylid off` blindly** if you did not turn StayLid on yourself; check `staylid status` first or use `staylid run` so your cleanup only releases your own lease.
4. **Always prefer a bounded lease or timer** (`staylid run --label ... -- <cmd>` or `staylid on 2h`) rather than an unbounded `staylid on` when running automated tasks.
5. **Airflow reminder**: If advising a user to close the lid during a heavy run, remind them to keep the MacBook on an open desk or stand and never sealed inside a closed backpack or sleeve.

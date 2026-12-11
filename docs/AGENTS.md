# StayLid Automation Guide for AI Agents

**StayLid** — Keep your MacBook running safely with the lid closed.

This document tells AI coding agents and automation assistants (Claude Code, Codex, Cursor, Orca, Gemini, custom scripts) how to keep a user's macOS laptop awake safely during long-running commands, multi-turn agent loops, builds, downloads, or training runs without leaking system sleep overrides.

---

## 1. Locate the `staylid` CLI

Check whether `staylid` is on `PATH` (installed automatically into Homebrew's `bin` directory by `brew tap h4ha/staylid && brew install --cask staylid`, or linked via Settings → **Automation** → **staylid CLI** into `/usr/local/bin/staylid` or `~/.local/bin/staylid`), or fall back to the app bundle executable:

```bash
STAYLID="$(command -v staylid || echo /Applications/StayLid.app/Contents/MacOS/StayLid)"
test -x "$STAYLID" || { echo "StayLid is not installed (install with: brew tap h4ha/staylid && brew install --cask staylid)"; exit 1; }
"$STAYLID" version
```

- All CLI traffic uses a per-user `0700`/`0600` Unix domain socket (`~/Library/Application Support/StayLid/cli.sock`) with mutual UID verification (`getpeereid`).
- `on`, `toggle`, `dim`, `run`, `watch`, and `lease acquire` automatically launch `StayLid.app` in the background if it is not running yet.
- `status`, `off` (including `off --if-idle`), and `lease list|renew|release` do **not** auto-launch `StayLid.app`; if no reply is received, they print `StayLid is not running.` to stderr and exit with code `1`.

---

## 2. Task-Scoped Leases (`staylid run` & `staylid watch`)

Always prefer **`staylid run`**, **`staylid watch`**, or **`staylid lease`** over manual `staylid on` / `staylid off`.

### Wrap a command you are about to start

```bash
staylid run --label "xcodebuild" -- xcodebuild -scheme MyApp build
staylid run --label "pytest" --linger 2m -- pytest -q
staylid run --label "one-shot" --linger 0 -- python3 quick_check.py
```

How `staylid run` works:
1. Acquires a reference-counted awake lease from StayLid before starting your command.
2. Supervises your command directly, preserving `PATH` resolution, stdin, stdout, stderr, TTY, forwarded signals (`Ctrl-C` / `SIGTERM`), and the command's exact exit code (`128 + sig` on uncaught signal).
3. Sends an explicit clean `RELEASE` frame only when the direct child exits normally (`terminationReason == .exit`) so StayLid enters its **CLI Cooldown (linger)** window (default **60s**, configurable via `--linger <dur>`, `STAYLID_LINGER`, or **Settings → Automation → CLI Cooldown**, max `10m` / `600s`, `--linger 0` to opt out).
4. If the command is terminated by an uncaught signal, fails to execute, or the wrapper dies (`SIGKILL` / abrupt socket EOF without `RELEASE`), StayLid bypasses linger immediately and releases the lease with zero grace.

> **Legacy `HOLD` compatibility:** Older v1.2 clients that open a raw `HOLD` socket without `HOLD2`/`RELEASE` framing receive a bounded compatibility grace on socket EOF (`min(60s, defaultLinger)`, or `0s` when CLI Cooldown is Off) without extending the grace floor of other overlapping leases.

### Attach to an already-running background process, tree, or process group

```bash
staylid watch "$PID" --label "docker-build"
staylid watch --tree "$PID" --label "build-tree"
staylid watch --pgid "$PGID" --label "worker-group"
```

Start `watch` outside the target tree or process group if its caller will wait for the watcher to finish.

- **Single PID (`staylid watch <pid>`):** Uses `kqueue EVFILT_PROC` (`NOTE_EXIT`) with `proc_pidinfo` start-time identity verification so PID reuse cannot hold the wrong process.
- **Descendant tree (`staylid watch --tree <pid>` or `staylid watch <pid> --tree`):** Best-effort same-UID continuity using Darwin `kqueue` (`EVFILT_PROC` `NOTE_EXIT | NOTE_FORK`) + `libproc` (`proc_listchildpids`, `proc_pidinfo`) with a register → scan → rescan protocol. Verifies live `ProcessIdentity`, same-UID, and `pbi_ppid == parent.pid` before and after knote registration; retains already-tracked descendants after parent exit/reparenting; and never rediscovers through an exited or recycled root PID.
- **Process group (`staylid watch --pgid <pgid>`):** Best-effort same-UID continuity for members that remain in `<pgid>` (`proc_listpgrppids` + `pbi_pgid == pgid` + `ProcessIdentity` + `EVFILT_PROC` `NOTE_EXIT | NOTE_FORK`) using observed member overlap (macOS has no immutable process-group generation token). Attaching requires a live same-UID member. The watcher drops members that leave and stops when it can no longer confirm overlap with a previously tracked member. A full membership handoff between observations can end the watch early.
- **Honest Darwin limits & 256-PID cap:** macOS `kqueue` does not support `NOTE_TRACK` / `NOTE_CHILD`, and `NOTE_FORK` hints may be coalesced before a snapshot runs. Both `--tree` and `--pgid` enforce a same-UID filter and a hard cap of **256** tracked PIDs: finding an eligible process beyond 256, encountering a `libproc` enumeration error, or losing process-watch coverage to a `kqueue` error emits a stderr warning and marks `coverage_incomplete: true` in active-lease snapshots from `staylid status --json` and `staylid lease list --json`. Processes that call `setsid` / `setpgid` leave `--pgid` scope. For detached workers, use a cooperative `staylid lease` or run a supervisor that waits for them.
- **Zero-grace release:** `--tree` and `--pgid` cannot be combined (exit `2`). Because an observed process/tree/group exit has unknown termination cause, `staylid watch` always closes the lease socket directly for zero linger grace (while still validating `--linger` syntax).

### Why leases and linger prevent mid-session sleep

- **No inter-turn sleep gap:** Between consecutive tool calls in a multi-turn agent loop, the 60s default linger cooldown bridges LLM thinking time before StayLid restores normal sleep. Opening the lid after closing it, clicking **Off** / **Finish Now**, or tripping a battery/thermal safety guard cancels linger immediately.
- **Atomic admission boundary:** Automatic disable, closed-lid sleep commit, and `staylid off --if-idle` are serialized against new lease admissions by a monotonic `admission_generation` counter inside `CLIServer`, so a newly admitted lease is never lost to an in-flight disable or sleep transition.
- **Safe concurrency:** Up to **32** active and pending concurrent leases (`StayLidState.maxCliLeases`, shared across socket and keyed leases) share awake mode cleanly. Releasing one lease does not turn off StayLid while another lease, active Daily Schedule, or manual user session still holds it.
- **User stays in control:** Manual **Off** in the menu bar always wins. StayLid does not persist CLI-only leases across relaunches.
- **Label limit:** Labels are stripped of control characters and truncated to **32 UTF-8 bytes** (defaults to the command basename for `run`, `pid <N>` for `watch`, or the lease key for `lease`).

---

## 3. Crash-Safe Keyed Session Leases (`staylid lease`)

Use **`staylid lease`** when an agent harness or hook lifecycle cannot wrap a single foreground command and instead needs acquire/renew/release across multiple turns or tool calls.

```bash
# Acquire a keyed lease with sliding TTL, immutable hard cap, and optional PID anchor
staylid lease acquire \
  --key "agent-session-8f3a12" \
  --label "agent-session" \
  --ttl 10m \
  --max-ttl 4h \
  --pid "$$" \
  --linger 60s \
  --json

# Extend the sliding TTL (cannot exceed the immutable hard cap set at acquire time)
staylid lease renew --key "agent-session-8f3a12" --incarnation "<token>" --ttl 10m --json

# Release only the matching incarnation token (idempotent no-op if superseded/expired)
staylid lease release --key "agent-session-8f3a12" --incarnation "<token>"

# List all active socket and keyed leases
staylid lease list --json
```

### Keyed lease guarantees

- **Dual monotonic expiry (sleep-advancing clock):**
  - `--ttl <dur>`: sliding expiry (`30s`–`1h`, default `10m`) extended by `staylid lease renew`.
  - `--max-ttl <dur>`: immutable fixed hard cap (`30s`–`4h`, default `4h`, must be `>= --ttl`). `renew` can never push expiry past the hard cap.
  - Both deadlines run on a monotonic sleep-advancing clock (`CLOCK_MONOTONIC` / `mach_continuous_time`), so system clock jumps cannot extend leases and elapsed sleep counts toward expiry.
- **Immutable per-lease incarnation token:** Every `acquire` mints a fresh 128-bit cryptographic token (`incarnation` / `token`). `renew` and `release` require the exact `(key, incarnation)` pair:
  - Flag aliases: `--id` is accepted as an alias for `--key`, and `--token` is accepted as an alias for `--incarnation`.
  - Releasing an old or already-expired incarnation returns `OK RELEASED noop` (`exit 0`) and never cancels a newer active lease.
- **Generation-bound `kqueue` PID watcher (`--pid <pid>`):**
  - Verifies the target PID is alive, non-zombie, same-UID, and binds its `(uid, pid, start_tvsec, start_tvusec)` identity from `proc_pidinfo` to a single generation-tagged `EVFILT_PROC` / `NOTE_EXIT` knote on StayLid's shared `kqueue`.
  - If the owning process crashes (`SIGKILL`), exits, or its PID is reused, StayLid immediately evicts the bound lease with zero linger grace.
- **Safe replacement at capacity:** Acquiring an existing `--key` validates all parameters (including `--pid`) before mutating the existing slot; invalid replacements leave the live lease untouched.
- **Same-UID capability-bearing views:** `staylid status --json` and `staylid lease list --json` expose active lease incarnation tokens to same-UID clients (the socket directory and socket enforce `0700`/`0600` permissions and both endpoints verify peer UID). Keep acquire JSON and incarnation tokens out of tool output and logs.

---

## 4. Direct Control, Structured Status & Safe Idle-Only Off

Use direct control only when the user explicitly asks to toggle StayLid, set a timer, dim the display, or inspect state.

| Command | Behavior | Exit codes |
|---|---|---|
| `staylid status` | Print one-line status (does not auto-launch app) | `0` reply received, `1` no reply |
| `staylid status --json` | Print machine-readable JSON snapshot (`schema_version: 1`; does not auto-launch) | `0` JSON printed, `1` no reply |
| `staylid on` | Request awake mode without setting a new timer. If already active, claim a manual hold and preserve any existing timer or Until Lid Reopens setting | `0` `OK ...`, `1` error, `2` usage |
| `staylid on 90m` | Turn on with a timer (`30m`, `2h`, `1h30m`, or plain minutes `90`; `1`–`1440` min) | `0` `OK ...`, `1` error, `2` usage |
| `staylid on --until-open` | Turn on in one-shot **Until Lid Reopens** mode (alias `--oneshot`) | `0` `OK ...`, `1` error, `2` usage |
| `staylid dim` | Dim the built-in display now while staying awake (open lid only) | `0` `OK ...`, `1` error |
| `staylid off --if-idle` | Atomically check inside `CLIServer`'s admission boundary that no CLI lease and no non-CLI owner is active; cancels linger or confirms off, or refuses with `OK busy owners=...` (exit `3`) without disrupting running jobs | `0` off/accepted, `3` busy/held, `1` error |
| `staylid off` | Unconditionally turn off and restore normal sleep, or clear a safety pause (does not auto-launch) | `0` `OK ...`, `1` error |
| `staylid toggle` | Toggle StayLid on or off | `0` `OK ...`, `1` error |
| `staylid run [--label NAME] [--linger DUR] -- <cmd> [args...]` | Hold awake lease while `<cmd>` runs | `<cmd>` exit code (`128 + sig` on signal); `1` lease rejected; `2` usage; `126`/`127` exec error |
| `staylid watch <pid> [--tree] [--label NAME] [--linger DUR]` | Hold awake lease until `<pid>` (or best-effort same-UID descendant tree with `--tree`, 256-PID cap) exits (`pid > 1`; zero grace) | `0` exited, `1` watch/lease error, `2` usage, `128 + signal` on signal |
| `staylid watch --pgid <pgid> [--label NAME] [--linger DUR]` | Hold awake lease while the watcher can confirm same-UID membership continuity in process group `<pgid>` (best-effort, 256-PID cap, zero grace; `setsid`/`setpgid` members leave scope) | `0` observed group membership ended or continuity was lost, `1` attach/lease error, `2` usage, `128 + signal` on signal |
| `staylid lease acquire --key K [--label NAME] [--ttl DUR] [--max-ttl DUR] [--pid PID] [--linger DUR] [--json]` | Acquire/replace keyed session lease (`--id` alias for `--key`) | `0` acquired, `1` error, `2` usage |
| `staylid lease renew --key K --incarnation TOK [--ttl DUR] [--json]` | Extend sliding TTL within hard cap (`--id`/`--token` aliases) | `0` renewed, `1` error, `2` usage |
| `staylid lease release --key K --incarnation TOK` | Release matching incarnation (`--id`/`--token` aliases) | `0` released/noop, `1` error, `2` usage |
| `staylid lease list [--json]` | List active socket & keyed leases | `0` ok, `1` error, `2` usage |
| `staylid wake --at <ISO8601> [--hold 5m] [--label NAME] [--json]` | Schedule RTC wake at an explicit-timezone ISO-8601 instant (plugged-in by default; admin prompt per call in Mode 1, none in opt-in Mode 2; horizon `+2m`..`+30d`, handoff window `--hold` `1m`..`60m`, max `8` active/UID) | `0` scheduled, `1` error/cancelled, `2` usage |
| `staylid wake --in <dur> [--hold 5m] [--label NAME] [--json]` | Schedule RTC wake after `<dur>` (e.g. `4h30m`, `2d`; plugged-in by default; horizon `+2m`..`+30d`, handoff window `--hold` `1m`..`60m`) | `0` scheduled, `1` error/cancelled, `2` usage |
| `staylid wake list [--json]` | List scheduled wakes reconciled with read-only `IOPMCopyScheduledPowerEvents()` (does not auto-launch) | `0` ok, `1` error, `2` usage |
| `staylid wake cancel <id \| --all> [--json]` | Cancel one or all scheduled wakes for the current UID (admin prompt per wake in Mode 1, none in opt-in Mode 2; does not auto-launch) | `0` cancelled, `1` error, `2` usage |
| `staylid version` | Print `StayLid <version>` | `0` |

### Parsing `staylid status --json` (Schema v1)

```json
{
  "schema_version": 1,
  "version": "1.5.0",
  "status": "active",
  "display_phase": "on",
  "wants_awake": true,
  "admission_generation": 7,
  "owners": {
    "user_held": false,
    "schedule_active": false,
    "cli_leases": 1,
    "cli_lingering": false,
    "wake_hold": false
  },
  "linger_remaining_sec": 0,
  "timer_remaining_sec": null,
  "until_open": false,
  "disable_recovery": null,
  "coverage_incomplete": false,
  "safety_pause": null,
  "scheduled_wake_allow_battery": false,
  "scheduled_wake_min_battery": 20,
  "scheduled_wake_stop_on_serious_thermal": true,
  "lid_closed": true,
  "clamshell_causes_sleep": true,
  "rule_available": true,
  "battery": {
    "percent": 94,
    "on_battery": false,
    "is_charging": false,
    "confirmed_ac": true,
    "threshold": 20,
    "ac_only": false
  },
  "thermal": {
    "level": "nominal",
    "guard_enabled": true
  },
  "leases": [
    {
      "kind": "keyed",
      "key": "claude-8f3a12",
      "incarnation": "4f9c2a1b8e7d6c5a0123456789abcdef",
      "label": "claude-code",
      "pid": 48210,
      "sliding_remaining_sec": 542,
      "hard_remaining_sec": 13920,
      "linger_sec": 60,
      "acquired_at": 1796860800
    }
  ],
  "scheduled_wakes": []
}
```

Optional keys when active:
- `timer_remaining_sec`: integer seconds remaining on a manual timer (or `null`).
- `disable_recovery`: `{ "reason": "cli", "attempt": 1, "retry_in_sec": 2 }` when an automatic disable failed after all owners left and StayLid is executing bounded backoff retries (never silently promoted to `user_held: true`).
- `coverage_incomplete`: active-lease snapshot boolean (`true` if any active watch lease found an eligible process beyond 256, encountered a `libproc` enumeration error, or lost process-watch coverage to a `kqueue` error); the affected active lease entry in `leases` (and `staylid lease list --json`) also includes `"coverage_incomplete": true`.
- `owners.wake_hold`: `true` while a scheduled wake `--hold` handoff window is active. Any CLI lease acquired while only a wake hold or wake-scoped lease owns awake state inherits `"ac_scoped": true` (tied to the scheduled wake's power/thermal scope; key name kept for compatibility). When `--hold` ends normally, `owners.wake_hold` clears without dropping active handed-off leases — those leases continue running until the job exits, their lease TTL expires, or a power/thermal stop condition is met (or the user turns StayLid off).
- `scheduled_wake_allow_battery`: read-only boolean (`false` by default) reflecting whether the user turned off **Only while plugged in** for Scheduled Wakes in **Settings → Automation** (cannot be changed via CLI, socket, or `staylid://` URL).
- `scheduled_wake_min_battery`: read-only integer (`10`, `20` default, `30`, or `50`) reflecting the user's **Stop on Battery At** fallback floor (cannot be changed via CLI, socket, or `staylid://` URL).
- `scheduled_wake_stop_on_serious_thermal`: read-only boolean (`true` default = stop on high/critical heat; `false` = stop on critical heat only) reflecting the user's **Stop on Battery When** thermal fallback choice (cannot be changed via CLI, socket, or `staylid://` URL).
- `scheduled_wakes`: array of scheduled wake records for the current UID (`id`, `target_epoch_sec`, `target_iso8601`, `hold_sec`, `label`, `owner`, `status`: `pending_add|scheduled|pending_cancel|reserved|fired|missed|declined|cancelled`, `reason`, `created_at`, `resolved_at`, `os_present`).

### Hardware RTC Scheduled Wake (`staylid wake`)

> **Wake Helper & Authorization Modes:** `staylid wake` runs through a standalone, non-setuid, Foundation-free root helper installed at `/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper` (never `pmset relative wake`, never running `StayLid.app` as root; see `docs/VERIFICATION.md` §4 for the Apple Silicon RTC and root helper verification matrix):
> - **Mode 1 (default):** Leaves `/etc/sudoers.d/staylid-<uid>` completely unchanged (`pmset -a disablesleep 0/1` only — zero sudoers expansion) and asks for administrator confirmation on each schedule or cancel.
> - **Mode 2 (explicit opt-in in Setup Guide or Settings → Automation):** Pins `/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper` by exact path, SHA-256 digest, `NOSETENV:`, 10-digit epoch glob, and literal UID in `/etc/sudoers.d/staylid-<uid>`, allowing unattended `sudo -n` scheduling/cancellation (fail-closed without modal fallback if the digest or rule is outdated). When Mode 2 is on, **any program running under this account** — not only StayLid — can schedule and cancel StayLid wake-or-power-on events (`+2m`..`+30d`, up to `8` active per account) without a password.

```bash
# Schedule a hardware RTC wake (plugged-in by default) at an explicit-timezone ISO-8601 instant or relative duration
staylid wake --at "2026-12-10T03:00:00-08:00" --hold 5m --label "nightly-build"
staylid wake --in 4h30m --hold 5m --label "nightly-build"

# Inspect scheduled wakes (reconciled with read-only IOPMCopyScheduledPowerEvents)
staylid wake list --json

# Cancel one or all scheduled wakes owned by the current UID
staylid wake cancel wake-1a2b3c4d5e6f
staylid wake cancel --all
```

- **Bounds & quotas:** Horizon `+2m` (`120s`) to `+30d` (`2,592,000s`); handoff window `--hold` `1m` (`60s`) to `60m` (`3600s`, default `5m`, no separate battery cap); max `8` active `.scheduled` wakes per UID (`owner` is always derived from peer UID `io.github.h4ha.staylid.uid.<uid>`, never client-supplied); machine-wide headroom guard `< 900` total OS power events. `--hold` sets how long StayLid waits for a task to take over after wake; if none does, the Mac returns to sleep when it ends. A task that took over with `staylid run`/`watch`/`lease` keeps its inherited wake-scoped lease with no fixed time limit until the task exits, its lease expires, or a power/thermal stop condition triggers. Note: any user `staylid run` started while only a wake-scoped lease is live also inherits that wake scope and is revoked if its power/thermal guard trips (`ERR ac_lost`).
- **Single-consume narrow window (`[-5s, +90s]`):** Evaluated from either a `wallDeadline` timer or `IORegisterForSystemPower` (`kIOMessageSystemHasPoweredOn`). Each `.scheduled` record is consumed at most once via atomic disk persistence before acting; events past `+90s` are marked `missed` rather than firing hours late. A hold can start during an ordinary system wake or while the Mac is already awake. StayLid cannot attribute the wake to the RTC event. The hardware may wake on battery, where StayLid declines the hold unless the user turned off **Only while plugged in** in **Settings → Automation**.
- **Plugged-in by default & fail-closed guards:** By default (**Only while plugged in** on), declines (recording `status: "declined"` and leaving `SleepDisabled` untouched) unless positive AC power (`kIOPSACPowerValue`) is confirmed (rejecting battery AND unknown `providing == nil`). If the user explicitly turns off **Only while plugged in** in **Settings → Automation**, battery wakes start only when internal battery is active (`onBattery == true`), Low-Battery Pause is not AC Only (`on_battery_ac_only`), charge is strictly above `max(batteryThreshold, scheduledWakeMinBattery)` (`low_battery`; user-selectable `10/20/30/50%`, default `20%`), battery is readable (`battery_unavailable`), thermal pressure is `nominal` or `fair` (conservative admission under either thermal setting), sudoers rule is present, crash-recovery watchdog arms, and the OS-bounded 10s `kIOPMAssertNetworkClientActive` DarkWake bridge succeeds (unknown power sources still fail closed with `unknown_power_source`). Continuous power and thermal checks revoke both the wake hold and any inherited `ac_scoped` CLI leases when limits are crossed (on battery: charge at or below the floor, or `.serious`/`.critical` when **Hot (recommended)** is selected, or `.critical` when **Critical only** is selected; on AC: `.critical` only), or on manual Off or exit. `staylid wake cancel` revokes them only while that wake's `--hold` window is still open; once `--hold` has ended, cancelling the already-fired wake does not stop a handed-off task — end the task or turn StayLid off. While an earlier wake's handed-off task still holds a StayLid lease, a later scheduled wake is declined (`app_busy_or_paused`); a task started while that lease is live still inherits its wake scope and stays awake.
- **Documented macOS readiness boundaries:**
  - **FileVault full shutdown (`poweron`):** Hard OS limit — macOS stops at pre-boot unlock; no user session or `StayLid.app` runs (hardware power-on still occurs).
  - **Logged-out session (LoginWindow):** Hard OS limit — hardware wake occurs, but no user-session `StayLid.app` runs.
  - **Locked logged-in session:** User processes run, but Touch ID / unlocked-only Keychain items and GUI prompts are unavailable; Wi-Fi/VPN reconnect typically adds 3–15 seconds.

### Parsing one-line `staylid status`

`staylid status` remains backward-compatible and prints one line:
`OK status=... battery=... [timer=...] [until_open=1] [linger=...] [leases=...]`

```text
OK status=active battery=84% timer=1h29m leases=1(xcodebuild)
OK status=active battery=94% linger=42s
OK status=off battery=100%
OK status=paused:battery battery=18%
OK status=paused:thermal battery=92%
```

---

## 5. Native Hook Recipes (Claude Code, Codex CLI, Orca)

### Critical Token Isolation Rule

> For each authorized turn, use an immutable turn ID and keep the returned incarnation in that turn's private context. Acquire once at turn start, renew that same key and incarnation before the sliding TTL expires, and release that pair at turn completion. If your hooks expose only a reusable session ID, wrap individual commands with `staylid run --linger 60s -- <cmd>`. Keep acquire JSON and incarnation tokens out of tool output and logs.

> **Security boundary:** `staylid status --json` and `staylid lease list --json` are capability-bearing views within the same-UID boundary (the socket directory and socket enforce `0700`/`0600` permissions and both endpoints verify peer UID).

### Recipe A: Agent Harnesses & Hook Lifecycles (Claude Code, Custom Harnesses)

For each authorized turn, use an immutable turn ID and keep the returned incarnation in that turn's private context. Acquire once at turn start, renew that same key and incarnation before the sliding TTL expires, and release that pair at turn completion. If your hooks expose only a reusable session ID, wrap individual commands with `staylid run --linger 60s -- <cmd>`. Keep acquire JSON and incarnation tokens out of tool output and logs.

### Recipe B: Codex CLI Wrapper

For individual long commands inside Codex, wrap them directly so the 60s default linger bridges between steps automatically:

```bash
staylid run --label "codex-build" --linger 60s -- cargo test --release
```

For a standalone Codex CLI session wrapper (keeps the lease alive for the full supervised session without manual renewal heartbeats, and releases with zero grace on signal kill or wrapper death):

```bash
#!/bin/sh
set -eu
exec staylid run --label "codex" --linger 60s -- codex "$@"
```

### Recipe C: Orca Dispatched Workers & Multi-Agent Runs

For a standalone Orca worker wrapper:

```bash
#!/bin/sh
set -eu
exec staylid run --label "orca-worker" --linger 60s -- "$@"
```

If an Orca harness drives turns via hooks rather than wrapping the worker process directly: for each authorized turn, use an immutable turn ID and keep the returned incarnation in that turn's private context. Acquire once at turn start, renew that same key and incarnation before the sliding TTL expires, and release that pair at turn completion. If your hooks expose only a reusable session ID, wrap individual commands with `staylid run --linger 60s -- <cmd>`. Keep acquire JSON and incarnation tokens out of tool output and logs.

And in cleanup scripts that only want to turn StayLid off when no sibling worker or user session is still active, always use:

```bash
staylid off --if-idle || true   # exit 3 if another worker/user still owns awake state
```

---

## 6. Error Replies & How Agents Should Handle Them

Direct control commands print `ERR <code>` replies to stdout before exiting `1` (or `3` for `staylid off --if-idle` when held). `run` and `watch` report lease rejection to stderr before exiting `1`. Handle each case cleanly instead of retrying blindly:

| Reply / Message | Scope | Meaning | Recommended Agent Action |
|---|---|---|---|
| `ERR missing_rule` | Direct CLI | No recognized sudoers rule is available | Stop and ask the user to enable StayLid once in the menu bar UI (do **not** edit `/etc/sudoers.d` yourself) |
| `ERR battery` | Direct CLI | On battery at/below Low-Battery Pause threshold, unplugged in AC-Only mode, or not yet recovered from battery pause | Respect the safety guard; inform the user and ask them to plug in power |
| `ERR battery_unavailable` | Direct CLI | Low-Battery Pause is enabled and there is no usable internal battery reading | Inform the user to set **Low-Battery Pause** to **Off** in **Settings → Power** |
| `ERR thermal` | Direct CLI | Thermal guard is enabled and thermal pressure is Critical (or recovering from thermal pause at Serious) | Respect the thermal guard; wait for cooldown rather than bypassing |
| `ERR busy` | Direct CLI | StayLid is mid-transition, showing a modal alert, uninstalling, or shutting down | Wait ~1 second and retry once, or inform the user |
| `OK busy owners=...` | `off --if-idle` (exit `3`) | At least one active CLI lease or non-CLI owner (manual/schedule) currently holds awake state | Leave StayLid awake; another task or the user is actively using it |
| `ERR backlight_unavailable` | Direct CLI (`dim`) | No available backlight or lid cannot be confirmed open | Skip dimming; awake protection still works normally |
| `ERR dim_failed` | Direct CLI (`dim`) | Manual dim did not leave manual dim active with backlight dimmed | Skip dimming and report the failure if dimming was explicitly requested |
| `ERR max_leases` | Lease acquire / `HOLD` | 32 active and pending concurrent CLI leases are already held | Check `staylid lease list --json` for stale jobs and report to the user |
| `ERR safety_pause` | Lease acquire / `HOLD` | Lease rejected because a battery or thermal safety pause intervened | Check `staylid status --json` and inform the user of the active guard |
| `ERR cancelled` | Lease acquire / `HOLD` | Lease cancelled by manual Off, missing rule, or failed enable | Check `staylid status --json` and inform the user |
| `ERR invalid_key` | `lease` | Key is empty, >64 bytes, or contains characters outside `[A-Za-z0-9._:-]` | Sanitize the key before retrying |
| `ERR invalid_ttl` / `ERR invalid_max_ttl` / `ERR invalid_linger` | `lease` / `run` / `watch` | Duration outside allowed bounds (`ttl`: 30s–1h, `max-ttl`: ttl–4h, `linger`: 0–10m) | Clamp duration to supported range |
| `ERR bad_pid` | `lease acquire --pid` | Target PID is dead, zombie, different UID, or start time mismatched | Verify the process is alive and owned by the current user |
| `ERR not_found` / `ERR incarnation_mismatch` | `lease renew` | Key does not exist or incarnation token does not match the active lease | Re-acquire a fresh lease if work is still running |
| `ERR expired` | `lease acquire` / `renew` | Lease sliding or hard TTL expired before acknowledgement or renewal | Acquire a new lease if work continues |
| `ERR transition_retry` / `ERR timeout` | Lease acquire / `HOLD` | Enable handshake timed out while StayLid was mid-transition | Retry once after ~1 second |
| `ERR superseded` | `lease acquire` | A concurrent `acquire` with the same `--key` superseded this pending handshake | Use the newer incarnation token |
| `ERR invalid_timestamp` / `ERR horizon_too_short` / `ERR horizon_too_long` / `ERR invalid_hold` | `wake` | Ambiguous/invalid ISO-8601 timestamp (missing explicit TZ), horizon outside `+2m`..`+30d`, or `--hold` outside `1m`..`60m` | Pass an explicit-TZ ISO-8601 timestamp or valid `--in` duration within bounds |
| `ERR wake_quota_exceeded` / `ERR os_wake_quota` | `wake` | Per-UID active wake quota (`8`) or machine-wide headroom (`900`) reached | Inspect `staylid wake list --json` and cancel unneeded entries |
| `ERR backend_failed wake_rule_outdated` / `wake_auth_required` / `privileged_helper_outdated` / `privileged_helper_untrusted` / `privileged_helper_unavailable` | `wake` / `wake cancel` | The passwordless rule or the root Wake Helper is missing, outdated or failed verification. StayLid fails closed and never falls back to a password prompt in Mode 2 | Do not retry. Ask the user to open **StayLid → Settings → Automation** and click **Install** or **Update** on Wake Helper (one administrator prompt) |
| `ERR cancelled` | `wake` / `wake cancel` (Mode 1) | The user dismissed the administrator prompt | Do not retry automatically; ask the user |
| `StayLid is not running.` | `status` / `off` / `lease list\|renew\|release` / `wake list\|cancel` stderr | No reply received (app not running or socket connect/write/read failure) | Treat state as unavailable; `run`/`watch`/`lease acquire`/`wake --at\|--in` auto-launch when needed |

---

## 7. Opt-In URL Automation (`staylid://`)

URL automation is **disabled by default** for security. If the user enables **URL Automation** in **Settings → Automation**, scripts, Apple Shortcuts (**Open URLs**), Raycast Script Commands, or Alfred workflows can call:

A URL never opens an administrator prompt: until the user has authorized StayLid once in the app, URL commands that would turn awake mode on are ignored.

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
- For AI agents running in a shell, **`staylid run` / `staylid watch` / `staylid lease` is strongly preferred over `staylid://`**, because the CLI gives structured exit codes, JSON status readback, dual-expiry bounds, and automatic crash-safe lease release.

---

## 8. Hard Safety Rules for AI Agents

1. **Never run `sudo pmset` directly** to bypass StayLid, and never modify `/etc/sudoers.d/`.
2. **Never bypass `ERR battery` or `ERR thermal`** — those guards protect the user's MacBook.
3. **Never call `staylid off` blindly** if you did not turn StayLid on yourself; use **`staylid off --if-idle`** or release only your own lease (`staylid run` / `staylid lease release --key ... --incarnation ...`).
4. **Never share a mutable token file across overlapping turns** — always bind each concurrent turn or session to its own immutable incarnation token.
5. **Always prefer a bounded lease or timer** (`staylid run`, `staylid lease --ttl ... --max-ttl ...`, or `staylid on 2h`) rather than an unbounded `staylid on` when running automated tasks.
6. **Airflow reminder**: If advising a user to close the lid during a heavy run, remind them to keep the MacBook on an open desk or stand and never sealed inside a closed backpack or sleeve.

# StayLid Repository Contract

Read this file before changing StayLid source, tests, packaging or CI. Keep changes scoped and independently verified, and keep AI attribution out of commit messages and pull requests.

This file is for agents changing StayLid itself. `docs/AGENTS.md` is a different document: the user guide for agents that call an installed `staylid` binary.

## Architecture boundaries

- **`Sources/StayLidCore.swift` is the pure reducer.** Every state decision and transition belongs here. It does no IO and imports only `Foundation`. The app and the offline verifier compile this same file, so logic placed elsewhere ships without model checking.
- **`Sources/Shell/*.swift` is the macOS shell** (ordered by `Sources/Shell/ORDER` and joined by `scripts/shell-unit.sh` into one compilation unit before compiling). It owns the UI and all system integration. Route state transitions through `StayLidCore`. Three rules follow from one file kept in parts: (1) file-scope `private` is shared by every part; (2) each part holds only whole top-level declarations (enforced by `./scripts/test.sh` Layer 0c); (3) the joined file is always named `StayLid.swift` (enforced by `scripts/shell-unit.sh`), because private symbol names depend on it.
- **The root Wake Helper is a separate binary** (`Sources/StayLidWakeHelper.swift` and `Sources/WakeHelperShared.swift`) with its own limits below.
- **Packaging:** ship a Universal Binary (`arm64` + `x86_64`) for macOS 11.0 or later, with no external Swift packages, so that it builds with the Xcode Command Line Tools `swiftc` alone.
- **Warnings are errors** in `scripts/build.sh` and `scripts/test.sh`. People building from source on a newer toolchain may set `STAYLID_ALLOW_WARNINGS=1` for `scripts/build.sh`. CI and releases never set it.

## Root Wake Helper

This helper runs as root from `/Library/PrivilegedHelperTools/io.github.h4ha.staylid.wake-helper`, so a mistake here is a privilege problem, not only a bug.

**It may** schedule or cancel one wake-or-power-on event per call, given exactly `schedule|cancel <epoch> <uid>`. New events must be 2 minutes to 30 days ahead, at most 8 active per user, with total system power events below 900. The process ends within 20 seconds.

**It must never:**

- Import anything beyond `Darwin`, `CoreFoundation`, `IOKit` and `IOKit.pwr_mgt`, start a process, or call `dlopen`. This keeps the root code small.
- Become setuid, act without root, take the event owner from the caller, or act for a user other than `SUDO_UID` when that is set.
- Take on other root work. The sleep toggle stays with the `pmset` sudoers rule, and `StayLid.app` never runs as root.

**The app must:**

- Verify the directory chain, owner, mode `0555` and live SHA-256 before every call, without caching. `sudo` hashes and then executes by path, so the digest pin is sound only while those directories are root-owned and not writable by group or others.
- Keep Mode 1 the default: an administrator prompt per call, and a sudoers rule limited to `pmset -a disablesleep 0` and `1`. Mode 2 (passwordless) needs explicit opt-in, because any program in that account can then schedule or cancel wakes. It pins the digest, path, epoch pattern and UID, and fails closed without falling back to a prompt.
- Keep `expectedSHA256` as `nil` in `Sources/WakeHelperDigestDefault.swift`. `scripts/build.sh` pins the real digest, then signs the app without `--deep`, which would re-sign the helper and break the pin.

Changing the helper's bytes makes installed copies outdated, and users then need an administrator prompt to update.

**Guarded by:** the offline Wake Helper checks in `scripts/test.sh` and `scripts/build.sh` (most are described in `docs/VERIFICATION.md` §3; the scripts are the full list). None of these run the helper as root or test the 20-second timeout. The live root checks in `docs/VERIFICATION.md` §4.2 need the owner's explicit approval. §4.3 lists which ones are partial or not yet run; do not report them as passed.

## Safety limits

- Do not weaken the battery or thermal guards, sudoers validation, peer-UID socket verification, Wake Helper limits, or any reducer invariant listed in `docs/VERIFICATION.md` §1. They protect the user's hardware and account.
- Scheduled wakes stay plugged-in only by default, and unknown power always fails closed. The battery-wake settings are read-only to the CLI, socket and `staylid://` URLs, so only the user can loosen them in the app.
- Automated offline tests must not change host power settings (`pmset`), `/etc/sudoers.d/`, the installed helper or any other live system state.
- Do not publish a GitHub Release, push tags or change Homebrew tap repositories without the owner's explicit approval in that session. Pushing a `v*` tag starts the release workflow.

## Versions and translations

- A version bump updates `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`, plus the badge and DMG filenames in `README.md` and `README_zh.md`. `./scripts/test.sh` checks the READMEs against `CFBundleShortVersionString`.
- It also updates the current-version literals in `Sources/Shell/Prelude.swift`, `Sources/Shell/AppSupport.swift`, `Sources/Shell/Pages.swift` and `tests/verify/main.swift`, and the sample JSON in `docs/AGENTS.md`. Nothing checks these, so search for the old version. Leave labels that record when something was introduced.
- UI strings are `L("English", "中文")` pairs in `Sources/Shell/*.swift`. The two `Resources/*.lproj/InfoPlist.strings` files hold bundle metadata and must keep matching keys.

## Verification

1. **`./scripts/test.sh`** is the offline suite. It can take several minutes from cold and changes nothing on the host. Run it as a normal user, because root skips the helper's refusal check. Current counts and coverage are in `docs/VERIFICATION.md`; update that file when they change.
2. **`./scripts/build.sh`** builds the Universal app and verifies its architectures, strict deep signature and Wake Helper. Add `dmg` to package the installer.
3. **`./scripts/bench.sh`** is read-only. `--micro` times hot paths; `--live` measures memory, CPU, idle wakeups and energy of a running StayLid and its `--watchdog` child.
4. **CI** (`.github/workflows/ci.yml`) runs the first two on `macos-15`.

When a review catches a repeated mistake or needless test complexity, fix the misleading example or outdated doc that caused it, rather than only adding another rule here.

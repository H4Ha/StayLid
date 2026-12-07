# StayLid Repository Contract

Read this file before changing StayLid source, tests, packaging, or CI. Keep changes scoped, independently verified, and free of AI attribution in commit messages or pull requests.

> **Do not confuse this file with `docs/AGENTS.md`.**
> - `AGENTS.md` (this file) is the **repository development contract** for agents modifying StayLid itself.
> - `docs/AGENTS.md` is the **external CLI user guide** for agents *using* an installed `staylid` binary (`staylid run` / `staylid watch`).

---

## Architecture Boundaries

- **`Sources/StayLidCore.swift` (Pure Reducer Core):**
  - Zero IO, zero AppKit/SwiftUI/IOKit/Cocoa imports (`import Foundation` only — enforced by `./scripts/test.sh`).
  - All sleep, backlight, timer, low-battery/AC-Only, thermal-guard, power-off recovery, manual blackout, open-lid `Keep Display Awake`, unplug reminder, lock-on-lid-close, one-shot "Until Lid Reopens", daily schedule, CLI lease ownership, URL parsing, and uninstall state transitions live here.
  - Both the shipping Universal Binary (`./scripts/build.sh`) and the offline verifier (`./scripts/test.sh`) compile the exact same `Sources/StayLidCore.swift`.
- **`Sources/StayLid.swift` (macOS Shell & System Integrations):**
  - Owns AppKit/SwiftUI UI, `IOKit`, `DisplayServices`, `ServiceManagement`, `UserNotifications`, Unix domain socket `CLIServer`/`CLIClient`, `CLIInstaller`, and `--watchdog` recovery helper.
  - Keep pure state decisions out of `StayLid.swift`; route state transitions through `StayLidCore`.
- **Target & Packaging Invariants:**
  - Universal Binary (`arm64` + `x86_64`), minimum deployment target `macOS 11.0`, zero external Swift package dependencies (compiles with Xcode Command Line Tools `swiftc` only).
  - Both `scripts/build.sh` and `scripts/test.sh` enforce `-warnings-as-errors` (zero compiler warnings). Source builders on a newer toolchain may set `STAYLID_ALLOW_WARNINGS=1` for `scripts/build.sh`; CI and releases never set it.

## Safety & Verification Red Lines

- **Never weaken battery or thermal safety guards**, sudoers validation, peer-UID socket verification, or any of the `I1`–`I58` reducer invariants in `docs/VERIFICATION.md`.
- **Never mutate host power settings (`pmset`), `/etc/sudoers.d/`, or live system state** during automated offline tests.
- **Never publish a GitHub Release, push tags, or mutate Homebrew tap repos** without explicit owner approval in that session.
- **Keep versions and translations synchronized:** a version bump updates `Resources/Info.plist` (`CFBundleShortVersionString` and `CFBundleVersion`), the badge and DMG filenames in `README.md` and `README_zh.md` (checked by `./scripts/test.sh`), and the version literals in `Sources/StayLid.swift` and `tests/verify/main.swift` (not checked). UI strings are bilingual `L("English", "中文")` pairs in `Sources/StayLid.swift`; `Resources/en.lproj/InfoPlist.strings` and `Resources/zh-Hans.lproj/InfoPlist.strings` hold bundle metadata and must keep matching keys.

## Verification & Maintenance Workflow

1. **Fast offline verification loop (`./scripts/test.sh`, about 1 minute cold / zero host mutations):**
   - Runs metadata/localization/boundary static guards (`Info.plist`, `en.lproj` vs `zh-Hans.lproj` key parity, `README.md` & `README_zh.md` version alignment, `StayLidCore.swift` Foundation-only import check), deterministic regression scenarios (`S1`–`S102`), 25,000 seeded random traces + property checks (`B1`–`B46`, `I1`–`I58`), 3-layer multi-core BFS model checks, and offline shell/security integration checks (`37` checks).
2. **Universal Binary build & signature verification (`./scripts/build.sh`):**
   - Compiles `arm64` + `x86_64` with `-warnings-as-errors`, verifies architectures with `lipo`, and validates strict deep code signing.
3. **Read-only live resource benchmark (`./scripts/bench.sh`):**
   - Use for measuring live memory, CPU %, idle wakeups, and energy impact of a running StayLid instance and `--watchdog` child.
4. **CI impact summary (`.github/workflows/ci.yml`):**
   - Runs `./scripts/test.sh` and `./scripts/build.sh` on `macos-15`, verifies Universal architectures and strict signing, and publishes compiler warning status, offline-suite wall time, reducer-check runtime (layers 1–3), and Universal/per-arch binary and app bundle sizes to `$GITHUB_STEP_SUMMARY`.
5. **Root-cause weeding:**
   - When a review catches a repeated mistake or unnecessary test complexity, fix the misleading source example or outdated doc rather than only appending prose rules here.

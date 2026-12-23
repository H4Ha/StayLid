/// 100% lazy native macOS 11+ window controller for the 720x524 wide-split onboarding wizard.
/// Never allocated unless explicitly opened; deallocated immediately on close (zero idle RAM/timers).
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private weak var store: AppStore?
    private let window: NSWindow
    private let onClose: () -> Void
    private var didNotifyClose = false
    var checklistCompletion: ((Bool) -> Void)?

    init(store: AppStore, onClose: @escaping () -> Void) {
        self.store = store
        self.onClose = onClose
        let rect = NSRect(x: 0, y: 0, width: 720, height: 524)
        window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        window.title = "StayLid"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isMovableByWindowBackground = true
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.appearance = store.appearance.nsAppearance
        window.delegate = self

        let hosting = FirstMouseHostingView(rootView: OnboardingView(store: store, onComplete: { [weak self] openPanel in
            store.completeOnboarding(openPanel: openPanel)
            self?.finishClose()
        }))
        if #available(macOS 13.3, *) {
            hosting.safeAreaRegions = []
        }
        hosting.wantsLayer = true
        hosting.frame = rect
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
    }

    func applyAppearance(_ mode: AppAppearance) {
        window.appearance = mode.nsAppearance
        window.contentView?.needsDisplay = true
        window.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    func show() {
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
        finishClose()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        store?.privilegedOpInProgress != true
    }

    func finishChecklist(_ succeeded: Bool) {
        let completion = checklistCompletion
        checklistCompletion = nil
        completion?(succeeded)
    }

    func windowWillClose(_ notification: Notification) {
        finishClose()
    }

    private func finishClose() {
        guard !didNotifyClose else { return }
        didNotifyClose = true
        checklistCompletion = nil
        window.contentView = nil
        onClose()
    }
}

private enum OnboardingStagePal {
    static let rightBg = Pal.dyn(.white, Pal.hex(0x1C1D1F))
    static let bgTop = Pal.dyn(Pal.hex(0xF4F7F5), Pal.hex(0x151918))
    static let bgMid = Pal.dyn(Pal.hex(0xEEF3F0), Pal.hex(0x121614))
    static let bgBot = Pal.dyn(Pal.hex(0xE8EFEA), Pal.hex(0x0F1311))
    static let glow = Pal.dyn(Pal.hex(0x10A365, 0.15), Pal.hex(0x14B86A, 0.22))
    static let ink = Pal.dyn(Pal.hex(0x142A21), Pal.hex(0xEFF5F2))
    static let mute = Pal.dyn(Pal.hex(0x142A21, 0.56), Pal.hex(0xEFF5F2, 0.52))
    static let line = Pal.dyn(Pal.hex(0x142A21, 0.10), Pal.hex(0xFFFFFF, 0.08))
    static let obj = Pal.dyn(.white, Pal.hex(0x212624))
    static let objRim = Pal.dyn(Pal.hex(0x142A21, 0.10), Pal.hex(0xFFFFFF, 0.10))
}

/// Wide-split 3-step first-run onboarding wizard (720x524pt, Light/Dark adaptive, Reduce Motion respectful, live bilingual EN/ZH).
/// Zero resident timers, zero .blur, zero stacked NSVisualEffectView; unified native surface + static LinearGradient/RadialGradient brand stage.
struct OnboardingView: View {
    @ObservedObject var store: AppStore
    let onComplete: (_ openPanel: Bool) -> Void

    @State private var step = 0
    @State private var maxStep = 0
    @State private var pickHelper = true
    @State private var pickNotif = true
    @State private var pickLogin = true
    @State private var pickCLI = true
    // Security spec B11.1–B11.3: a NEW passwordless grant is never pre-selected and never persisted to UserDefaults.
    // nil = the switch has not been operated in this presentation; the display and the install then follow the root-owned RuleState.
    @State private var passwordlessWakeChoice: Bool? = nil
    @State private var authWorking = false
    @State private var authDone = false
    @State private var copiedPrompt = false
    @State private var selectedMode = 0
    @State private var previewPresetIdx = 1 // 1h default

    private var helperAvailableInBuild: Bool {
        store.wakeUIHasBundledHelper
    }

    private var ruleReady: Bool {
        store.wakeUIHasRule
    }

    private var helperReady: Bool {
        if case .verified = store.wakeHelperStatus { return true }
        return false
    }

    private var cliAlreadyInstalled: Bool {
        store.cliInstallState.isInstalled
    }

    private var ruleMode2On: Bool {
        if case .pmsetPlusWake = store.ruleState { return true }
        return false
    }

    private var supportsLoginRegistration: Bool {
        if #available(macOS 13.0, *) { return true }
        return false
    }

    private var shouldRegisterLogin: Bool {
        supportsLoginRegistration && pickLogin && store.loginItemStatus == 0
    }

    private var shouldRequestNotifications: Bool {
        Notifications.available && pickNotif
            && (store.notificationAuthState == .unknown || store.notificationAuthState == .notDetermined)
    }

    private var pendingPasswordlessWake: Bool {
        // B11.2: with the Wake Helper row unchecked no Mode 2 change is applied, so show the root-owned RuleState.
        guard helperAvailableInBuild && pickHelper else { return ruleMode2On }
        return passwordlessWakeChoice ?? ruleMode2On
    }

    private var needsAdmin: Bool {
        !ruleReady
            || (helperAvailableInBuild && pickHelper && !helperReady)
            || (helperAvailableInBuild && pickHelper && pendingPasswordlessWake != ruleMode2On)
    }

    private var selectedActionCount: Int {
        var count = ruleReady ? 0 : 1
        if helperAvailableInBuild && pickHelper && !helperReady { count += 1 }
        else if helperAvailableInBuild && pickHelper && ruleReady && helperReady && pendingPasswordlessWake != ruleMode2On { count += 1 }
        if shouldRequestNotifications { count += 1 }
        if shouldRegisterLogin { count += 1 }
        if pickCLI && !cliAlreadyInstalled { count += 1 }
        return count
    }

    private var step1Settled: Bool {
        authDone || selectedActionCount == 0
    }

    private var passwordlessWake: Bool {
        step1Settled ? ruleMode2On : pendingPasswordlessWake
    }

    private var owlAwakeInStage: Bool {
        authDone || (ruleReady && (!helperAvailableInBuild || helperReady))
    }

    var body: some View {
        let _ = store.language
        let _ = store.appearance
        HStack(spacing: 0) {
            leftBrandStage
                .frame(width: 248)
                .frame(maxHeight: .infinity)
            rightContentPane
                .frame(width: 472)
                .frame(maxHeight: .infinity)
                .background(OnboardingStagePal.rightBg)
        }
        .frame(width: 720, height: 524)
        .edgesIgnoringSafeArea(.all)
        .disabled(authWorking)
        .onAppear {
            passwordlessWakeChoice = nil // B11.3: no carried-over choice; the display follows RuleState
            if step1Settled {
                maxStep = max(maxStep, 1)
            }
        }
    }

    // MARK: Left 256pt Brand Stage (1 static LinearGradient + 1 RadialGradient; zero .blur, zero timers)

    private var leftBrandStage: some View {
        let glowOpacity: Double = step == 0 ? (owlAwakeInStage ? 1.0 : 0.45) : 0.75
        let cap = stageCaption
        return ZStack(alignment: .bottomLeading) {
            LinearGradient(
                gradient: Gradient(stops: [
                    .init(color: OnboardingStagePal.bgTop, location: 0.0),
                    .init(color: OnboardingStagePal.bgMid, location: 0.58),
                    .init(color: OnboardingStagePal.bgBot, location: 1.0)
                ]),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                gradient: Gradient(colors: [OnboardingStagePal.glow, Color.clear]),
                center: UnitPoint(x: 0.5, y: 0.44),
                startRadius: 0,
                endRadius: 150
            )
            .opacity(glowOpacity)
            .animation(Motion.layoutAnim, value: glowOpacity)

            VStack {
                Spacer(minLength: 42)
                stageIllustration
                    .frame(width: 214, height: 210)
                    .animation(Motion.layoutAnim, value: step)
                    .animation(Motion.layoutAnim, value: selectedMode)
                    .animation(Motion.layoutAnim, value: previewPresetIdx)
                    .animation(Motion.layoutAnim, value: owlAwakeInStage)
                Spacer(minLength: 74)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 2) {
                Text(cap.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(OnboardingStagePal.ink)
                    .lineLimit(1)
                Text(cap.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(OnboardingStagePal.mute)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 22)

            HStack {
                Spacer()
                Rectangle().fill(OnboardingStagePal.line).frame(width: 0.5)
            }
        }
        .clipped()
    }

    private var stageCaption: (title: String, subtitle: String) {
        if step == 0 {
            return owlAwakeInStage
                ? (L("Wide awake", "醒着呢"), L("Working with the lid closed", "合上盖子也照样工作"))
                : ("StayLid 1.5", L("The owl in your menu bar", "菜单栏里的那只猫头鹰"))
        }
        if step == 1 {
            switch selectedMode {
            case 0: return (L("Keep on, or set a timer", "一直开着或定时"), L("One click to start, 30 min to 8 h", "点一下开始，可定 30 分钟到 8 小时"))
            case 1: return (L("Just this lid close", "只管这一次合盖"), L("Stays awake this time, turns off on reopen", "这次合盖保持清醒，再打开就自动关"))
            case 2: return (L("Daily schedule", "每天按时间表"), L("Weekdays 9:00–18:00 by default, while plugged in", "默认工作日 9:00–18:00 自动开关，插电时运行"))
            default: return (L("For scripts and AI agents", "交给脚本和 AI 助手"), L("Awake while a job runs; can also book wakes", "任务跑着不休眠，跑完自动松开；还能预约叫醒"))
            }
        }
        let s = store.state
        let sub = s.isAcOnly
            ? L("Pauses when unplugged", "拔掉电源就暂停")
            : (s.batteryThreshold == 0
                ? L("No battery pause", "不按电量暂停")
                : L("Pause below \(s.batteryThreshold)%, resume at \(s.batteryResumePercent)%", "低于 \(s.batteryThreshold)% 暂停，\(s.batteryResumePercent)% 恢复"))
        return (L("Battery and display", "电量与屏幕"), sub)
    }

    @ViewBuilder private var stageIllustration: some View {
        if step == 0 {
            VStack(spacing: 22) {
                ZStack {
                    Circle()
                        .fill(owlAwakeInStage ? Pal.awake.fill : OnboardingStagePal.obj)
                        .overlay(Circle().strokeBorder(owlAwakeInStage ? Color.clear : OnboardingStagePal.objRim, lineWidth: 1))
                        .frame(width: 92, height: 92)
                    Image(nsImage: OwlIcon.glyph(owlAwakeInStage ? .on : .off))
                        .resizable()
                        .renderingMode(.template)
                        .frame(width: 54, height: 54)
                        .foregroundColor(owlAwakeInStage ? .white : OnboardingStagePal.ink)
                }
                VStack(spacing: 0) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(OnboardingStagePal.obj)
                            .overlay(RoundedRectangle(cornerRadius: 4.5, style: .continuous).strokeBorder(OnboardingStagePal.objRim, lineWidth: 1))
                            .frame(width: 128, height: 9)
                        Circle()
                            .fill(owlAwakeInStage ? Pal.awake.fill : OnboardingStagePal.mute)
                            .frame(width: 3.5, height: 3.5)
                    }
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(OnboardingStagePal.obj)
                        .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(OnboardingStagePal.objRim, lineWidth: 1))
                        .frame(width: 152, height: 5)
                }
            }
        } else if step == 1 {
            if selectedMode == 0 {
                let fracs: [CGFloat] = [0.12, 0.25, 0.42, 0.66, 0.92]
                let labels = [L("30 min", "30 分钟"), L("1 hr", "1 小时"), L("2 hr", "2 小时"), L("4 hr", "4 小时"), L("8 hr", "8 小时")]
                let idx = max(0, min(fracs.count - 1, previewPresetIdx))
                VStack(spacing: 14) {
                    ZStack {
                        Circle().stroke(OnboardingStagePal.line, lineWidth: 6).frame(width: 116, height: 116)
                        Circle()
                            .trim(from: 0, to: fracs[idx])
                            .stroke(Pal.awake.fill, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 116, height: 116)
                        Circle().fill(Pal.awake.fill).frame(width: 80, height: 80)
                        Image(nsImage: OwlIcon.glyph(.on))
                            .resizable().renderingMode(.template)
                            .frame(width: 42, height: 42).foregroundColor(.white)
                    }
                    Text(labels[idx])
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(OnboardingStagePal.ink)
                }
            } else if selectedMode == 1 {
                VStack(spacing: 14) {
                    ZStack {
                        Circle().fill(Pal.awake.fill).frame(width: 56, height: 56)
                        Image(nsImage: OwlIcon.glyph(.on))
                            .resizable().renderingMode(.template)
                            .frame(width: 30, height: 30).foregroundColor(.white)
                    }
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 56, weight: .ultraLight))
                        .foregroundColor(OnboardingStagePal.ink)
                    Text(L("Close → stay on  ·  Open → off", "合盖保持  ·  开盖自动关"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(OnboardingStagePal.mute)
                }
            } else if selectedMode == 2 {
                let days = L("M,T,W,T,F,S,S", "一,二,三,四,五,六,日").split(separator: ",").map(String.init)
                HStack(spacing: 8) {
                    ForEach(0..<days.count, id: \.self) { i in
                        VStack(spacing: 8) {
                            ZStack(alignment: .top) {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(OnboardingStagePal.obj)
                                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(OnboardingStagePal.objRim, lineWidth: 1))
                                    .frame(width: 18, height: 108)
                                if i < 5 {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Pal.awake.fill)
                                        .frame(width: 18, height: 42)
                                        .padding(.top, 38)
                                }
                            }
                            Text(days[i])
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(OnboardingStagePal.mute)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text("$").foregroundColor(OnboardingStagePal.mute)
                        Text("staylid run -- npm test").foregroundColor(OnboardingStagePal.ink)
                    }
                    HStack(spacing: 4) {
                        Text("●").foregroundColor(Pal.awake.ink)
                        Text(L("awake · npm test", "保持清醒中 · npm test")).foregroundColor(OnboardingStagePal.ink)
                    }
                    Spacer().frame(height: 2)
                    HStack(spacing: 4) {
                        Text("$").foregroundColor(OnboardingStagePal.mute)
                        Text("staylid wake --in 4h30m").foregroundColor(OnboardingStagePal.ink)
                    }
                    HStack(spacing: 4) {
                        Text("✓").foregroundColor(Pal.awake.ink)
                        Text(L("scheduled · 04:30", "已预约 · 04:30")).foregroundColor(OnboardingStagePal.ink)
                    }
                }
                .font(.system(size: 10.5, design: .monospaced))
                .padding(.horizontal, 12).padding(.vertical, 11)
                .frame(width: 210, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(OnboardingStagePal.obj)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(OnboardingStagePal.objRim, lineWidth: 1))
                )
            }
        } else {
            let s = store.state
            let fillFrac: CGFloat = s.isAcOnly ? 0 : (s.batteryThreshold == 0 ? 0.90 : max(0.18, CGFloat(s.batteryThreshold) / 100.0))
            VStack(spacing: 18) {
                HStack(spacing: 4) {
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(OnboardingStagePal.obj)
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(OnboardingStagePal.ink, lineWidth: 2))
                            .frame(width: 118, height: 60)
                        if !s.isAcOnly {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(s.batteryThreshold == 0 ? OnboardingStagePal.mute.opacity(0.45) : Pal.battery.fill)
                                .frame(width: max(12, 102 * fillFrac), height: 44)
                                .padding(.leading, 8)
                        }
                        HStack {
                            Spacer()
                            if s.isAcOnly {
                                Image(systemName: "bolt.fill").font(.system(size: 24, weight: .semibold)).foregroundColor(Pal.awake.fill)
                            } else {
                                Text(s.batteryThreshold == 0 ? L("Off", "关") : "\(s.batteryThreshold)%")
                                    .font(.system(size: 16, weight: .bold)).foregroundColor(OnboardingStagePal.ink)
                            }
                            Spacer()
                        }
                    }.frame(width: 118, height: 60)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(OnboardingStagePal.ink)
                        .frame(width: 6, height: 22)
                }
                HStack(spacing: 26) {
                    Image(systemName: "sun.max")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(s.keepDisplayAwakeWhileOpen ? Pal.awake.fill : OnboardingStagePal.mute)
                    Image(systemName: "lock")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(s.lockOnLidClose ? Pal.awake.fill : OnboardingStagePal.mute)
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor((!s.allowScheduledWakeOnBattery || s.isAcOnly) ? Pal.awake.fill : Pal.battery.fill)
                }
            }
        }
    }

    // MARK: Right 472pt Content & Action Column

    private var rightContentPane: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Pal.tertiary)
                        .accessibility(hidden: true)
                    Segmented(
                        items: [(AppLanguage.en, "EN"), (AppLanguage.zh, "中文")],
                        selection: AppLanguage.resolved,
                        height: 22
                    ) { store.setLanguage($0) }
                    .frame(width: 84)
                    .accessibilityElement(children: .contain)
                    .accessibility(label: Text(L("Language", "语言")))
                }
            }
            .padding(.top, 14)
            .padding(.trailing, 18)

            VStack(alignment: .leading, spacing: 0) {
                if step == 0 { step1Permissions }
                else if step == 1 { step2Modes }
                else { step3Preferences }
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
            .padding(.horizontal, 28)

            Rectangle().fill(Pal.hairline).frame(height: 0.5)
            footerBar
                .frame(height: 58)
                .padding(.horizontal, 24)
        }
    }

    private func coreGlyph(_ symbol: String, accent: Bool = true) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(accent ? Pal.awake.fill.opacity(0.14) : Color.clear)
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(accent ? Pal.awake.ink : Pal.secondary)
        }
        .frame(width: 28, height: 28)
        .accessibility(hidden: true)
    }

    private func infoTipIcon(_ help: String) -> some View {
        Image(systemName: "info.circle")
            .font(.system(size: 11.5, weight: .regular))
            .foregroundColor(Pal.tertiary)
            .help(help)
    }

    private var step1Permissions: some View {
        let cliDisplay = store.cliInstallState.path.map { $0.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~") }
        let loginNeedsApproval = store.loginItemStatus == 2
        let notifDenied = store.notificationAuthState == .denied
        let step1Ready = step1Settled
        let mode2Disabled = !helperAvailableInBuild || !pickHelper || authWorking || step1Ready

        return VStack(alignment: .leading, spacing: 0) {
            Text(L("Close the lid. Keep working.", "合上盖子，Mac 照样干活"))
                .font(.system(size: 22, weight: .bold))
                .foregroundColor(Pal.primary)
            Text(L("Authorize once. No more password prompts when toggling StayLid.", "只需授权一次。之后开关 StayLid，再也不用输密码。"))
                .font(.system(size: 12.5))
                .foregroundColor(Pal.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 5)

            Card(pad: 0) {
                // Core Row 1: Sleep-toggle rule
                HStack(spacing: 11) {
                    coreGlyph("laptopcomputer")
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(L("Stay awake with the lid closed", "合盖不休眠"))
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary).lineLimit(1)
                            infoTipIcon(L("Details: writes a system rule for your account that allows switching pmset disablesleep 0/1 without a password. If you turn on passwordless wake booking below, the same rule also allows the wake helper.", "技术细节：为当前账户写入一条系统规则，允许免密切换 pmset disablesleep 0/1。如果打开下方的免密预约唤醒，这条规则还会允许运行唤醒组件。"))
                        }
                        Text(L("Toggle StayLid without password prompts", "开关 StayLid 时不再反复要密码"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if ruleReady {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 15, weight: .semibold)).foregroundColor(Pal.awake.fill)
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 9)

                Rectangle().fill(Pal.hairline).frame(height: 0.5).padding(.leading, 52)

                // Core Row 2: Wake Helper
                HStack(spacing: 11) {
                    coreGlyph("alarm")
                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            Text(L("Wake your Mac on schedule", "到点叫醒 Mac"))
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary).lineLimit(1)
                            infoTipIcon(L("Details: installs a root-owned wake helper at \(WakeHelperShared.helperInstallPath). It only books wake-or-power-on events 2 minutes to 30 days ahead, up to 8 active per account. By default, StayLid keeps the Mac awake after a wake only while plugged in; you can allow battery holds in Preferences. With FileVault on, a power-on from full shutdown stops at the unlock screen.", "技术细节：在 \(WakeHelperShared.helperInstallPath) 安装归 root 所有的唤醒组件。它只接受 2 分钟到 30 天内的唤醒或开机预约，每个账户最多 8 条活跃预约。默认情况下，StayLid 仅在插电时于唤醒后保持运行；你可在偏好中允许电池供电时保活。开启文件保险箱时，完全关机后的自动开机会停在登录解锁界面。"))
                        }
                        Text(helperAvailableInBuild
                             ? L("Schedules wake or power-on. Keeps awake on AC by default.", "可预约唤醒或开机；默认仅在插电时于唤醒后保持运行")
                             : L("Not included in this dev build", "开发构建未内置此组件"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if helperReady {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 15, weight: .semibold)).foregroundColor(Pal.awake.fill)
                    } else if helperAvailableInBuild && !authWorking && !authDone {
                        Button(action: {
                            pickHelper.toggle()
                            if !pickHelper { passwordlessWakeChoice = nil }
                        }) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(pickHelper ? Pal.cta : Pal.controlHover)
                                    .frame(width: 16, height: 16)
                                if pickHelper {
                                    Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundColor(.white)
                                }
                            }
                        }
                        .buttonStyle(PlainButtonStyle())
                        .accessibility(label: Text(L("Wake your Mac on schedule", "到点叫醒 Mac")))
                        .accessibility(value: Text(pickHelper ? L("Selected", "已勾选") : L("Unselected", "未勾选")))
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 9)

                // Core Row 3: Passwordless wake switch nested under Wake Helper (B11.1–B11.3: follows RuleState until operated, default OFF on fresh install)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "key")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(pickHelper ? Pal.secondary : Pal.tertiary)
                            .frame(width: 16, height: 16)
                            .accessibility(hidden: true)
                        Text(L("Skip the password when booking wakes", "预约唤醒时免输密码"))
                            .font(.system(size: 12, weight: .medium)).foregroundColor(Pal.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button(action: { passwordlessWakeChoice = !passwordlessWake }) {
                            SwitchPill(isOn: passwordlessWake, pressed: false, activeColor: Pal.awake.fill, trackW: 32, trackH: 18, knobW: 14, knobPressedW: 16, busy: mode2Disabled)
                        }
                        .buttonStyle(PlainButtonStyle())
                        .disabled(mode2Disabled)
                        .accessibility(label: Text(L("Skip the password when booking wakes", "预约唤醒时免输密码")))
                        .accessibility(value: Text(passwordlessWake ? L("On", "开") : L("Off", "关")))
                    }
                    Text(passwordlessWake
                         ? L("On: any app under this account can schedule or cancel wake or power-on without a password (2m–30d, up to 8).", "开启后：当前账户下任何程序都能不输密码预约或取消唤醒、开机（2 分钟至 30 天，最多 8 条）。")
                         : L("Off: asks for your admin password each time a wake is scheduled.", "关闭时：每次预约唤醒都要你输入密码确认。"))
                        .font(.system(size: 10.5)).foregroundColor(Pal.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 24)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Pal.control.opacity(0.45)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Pal.hairline, lineWidth: 0.75))
                .opacity(pickHelper ? 1 : 0.55)
                .padding(.leading, 40).padding(.trailing, 13)
                .overlay(
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(Pal.awake.fill.opacity(pickHelper ? 0.45 : 0.16))
                        .frame(width: 2)
                        .padding(.vertical, 3)
                        .padding(.leading, 26),
                    alignment: .leading
                )
                .padding(.top, 1).padding(.bottom, 10)
            }
            .padding(.top, 14)

            // "Also set up" optional capsules
            Text(L("ALSO SET UP", "顺便打开"))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Pal.tertiary)
                .padding(.top, 14)
                .padding(.bottom, 7)

            HStack(spacing: 7) {
                extraCapsule(
                    title: L("Alerts", "通知提醒"),
                    selected: pickNotif && !notifDenied,
                    done: store.notificationAuthState == .authorized,
                    locked: authWorking || authDone || store.notificationAuthState == .authorized || notifDenied,
                    help: L("Alerts you on unplug, low battery, overheating & timer end", "拔掉电源、电量低、过热或定时结束时提醒你")
                ) { pickNotif.toggle() }

                extraCapsule(
                    title: L("Open at login", "开机自动打开"),
                    selected: supportsLoginRegistration && pickLogin && !loginNeedsApproval,
                    done: store.loginItemStatus == 1,
                    locked: authWorking || authDone || !supportsLoginRegistration || store.loginItemStatus == 1 || loginNeedsApproval,
                    help: L("Back in the menu bar after every restart", "重启后自动回到菜单栏待命")
                ) { pickLogin.toggle() }

                extraCapsule(
                    title: L("Command line", "命令行工具"),
                    selected: cliAlreadyInstalled || pickCLI,
                    done: cliAlreadyInstalled,
                    locked: authWorking || authDone || cliAlreadyInstalled,
                    help: cliAlreadyInstalled
                        ? L("Detected at \(cliDisplay ?? "/opt/homebrew/bin/staylid")", "已检测到安装：\(cliDisplay ?? "/opt/homebrew/bin/staylid")")
                        : L("Installs staylid for scripts and AI agents", "安装 staylid 命令，让脚本和 AI 助手也能用")
                ) { pickCLI.toggle() }
            }

            if notifDenied || loginNeedsApproval || !supportsLoginRegistration || cliAlreadyInstalled {
                HStack(spacing: 8) {
                    if notifDenied {
                        Button(action: { store.openNotificationSettings() }) {
                            Text(L("Open Notification Settings", "打开通知设置"))
                                .font(.system(size: 11, weight: .medium)).padding(.horizontal, 8).frame(height: 22)
                        }.buttonStyle(Press(kind: .control, radius: 6))
                    }
                    if loginNeedsApproval || !supportsLoginRegistration {
                        Button(action: { store.openLoginItemsSettings() }) {
                            Text(L("Open Login Items", "打开登录项"))
                                .font(.system(size: 11, weight: .medium)).padding(.horizontal, 8).frame(height: 22)
                        }.buttonStyle(Press(kind: .control, radius: 6))
                    }
                    if cliAlreadyInstalled {
                        Button(action: {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(CLIInstaller.agentPrompt, forType: .string)
                            withAnimation(Motion.hintFade) { copiedPrompt = true }
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: copiedPrompt ? "checkmark" : "doc.on.doc").font(.system(size: 10, weight: .medium))
                                Text(copiedPrompt ? L("Copied", "已复制") : L("Copy AI Prompt", "复制 AI 提示词"))
                                    .font(.system(size: 11, weight: .medium))
                            }.padding(.horizontal, 8).frame(height: 22)
                        }.buttonStyle(Press(kind: .control, radius: 6))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 8)
            }

            Spacer(minLength: 8)

            // Quiet single-line status / privacy bar
            if step1Ready {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 12.5, weight: .semibold)).foregroundColor(Pal.awake.ink)
                    Text(store.loginItemStatus == 2 ? L("All set · Approve Login Items once in System Settings", "全部就绪 · 还差登录项批准一步") : L("All set", "全部就绪"))
                        .font(.system(size: 12, weight: .medium)).foregroundColor(Pal.awake.ink).lineLimit(1)
                }.padding(.bottom, 12)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "shield").font(.system(size: 11.5, weight: .medium)).foregroundColor(Pal.awake.ink)
                    Text(L("Never reads keystrokes. No Accessibility or Screen Recording. Never goes online.", "不读取键盘输入，不需要辅助功能或录屏权限，完全不联网。"))
                        .font(.system(size: 11)).foregroundColor(Pal.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(.bottom, 12)
            }
        }
    }

    private func extraCapsule(title: String, selected: Bool, done: Bool, locked: Bool, help: String, action: @escaping () -> Void) -> some View {
        let active = selected || done
        return Button(action: { if !locked { action() } }) {
            HStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(active ? Pal.awake.fill : Color.clear)
                        .overlay(Circle().strokeBorder(active ? Color.clear : Pal.tertiary, lineWidth: 1.1))
                        .frame(width: 14, height: 14)
                    if active {
                        Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)).foregroundColor(.white)
                    }
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(active ? Pal.awake.ink : Pal.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 8).padding(.trailing, 11)
            .frame(height: 28)
            .background(Capsule().fill(active ? Pal.awake.fill.opacity(0.13) : Pal.control))
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(locked)
        .help(help)
        .accessibility(label: Text(title))
        .accessibility(value: Text(active ? L("Selected", "已勾选") : L("Unselected", "未勾选")))
    }

    private func runChecklistAuthorize() {
        guard !authWorking, store.canRunPrivilegedOp else { return }
        authWorking = true

        let includeHelper = pickHelper && helperAvailableInBuild && Privileged.bundledHelperPath != nil
        let liveRuleExists = Privileged.anyRuleAvailable
        let liveMode2 = Privileged.passwordlessWakeDigest != nil
        let choice: Bool? = includeHelper ? passwordlessWakeChoice : nil
        let effectiveMode2 = includeHelper && (choice ?? liveMode2)
        let prompt: String = {
            if includeHelper {
                if effectiveMode2 { return AppStore.helperInstallAdminPrompt(passwordlessWake: true) }
                if liveRuleExists { return AppStore.helperInstallAdminPrompt(passwordlessWake: false) }
                return AppStore.firstEnableAdminPrompt(includesHelper: true)
            }
            return AppStore.firstEnableAdminPrompt(includesHelper: false)
        }()

        if !liveRuleExists || (includeHelper && (!helperReady || effectiveMode2 != liveMode2)) {
            if let err = store.runPrivilegedInstall(
                restoreTimers: false,
                passwordlessWake: choice,
                installHelper: includeHelper,
                prompt: prompt
            ) {
                authWorking = false
                if err != "cancel" { Alerts.ask(L("Authorization Failed", "授权失败"), err) }
                return
            }
        }
        passwordlessWakeChoice = nil

        store.runOnboardingPreferences(
            requestNotifications: shouldRequestNotifications,
            registerLogin: shouldRegisterLogin,
            installCLI: pickCLI && !cliAlreadyInstalled
        ) { succeeded in
            withAnimation(Motion.layoutAnim) {
                self.authWorking = false
                self.authDone = succeeded
                if succeeded { self.maxStep = max(self.maxStep, 1) }
            }
            if !succeeded {
                Alerts.ask(
                    L("Setup Incomplete", "设置未完成"),
                    L("Launch at Login or the CLI could not be set up. Retry the remaining selections or choose Not now.",
                      "开机自动启动或命令行工具未能完成设置。请重试剩余选项或选择稍后。")
                )
            }
        }
    }

    private var step2Modes: some View {
        let items: [(symbol: String, key: String, title: String, desc: String)] = [
            ("timer", "1–5", L("Keep on, or set a timer", "一直开着或定时"), L("One click to start, 30 min to 8 h", "点一下开始，可定 30 分钟到 8 小时")),
            ("laptopcomputer", "O", L("Just this lid close", "只管这一次合盖"), L("Stays awake this time, turns off when you open it", "这次合盖保持清醒，再打开就自动关")),
            ("calendar", "", L("Daily schedule", "每天按时间表"), L("Weekdays 9:00–18:00 by default, while plugged in", "默认工作日 9:00–18:00 自动开关，插电时运行")),
            ("terminal", "", L("For scripts and AI agents", "交给脚本和 AI 助手"), L("Awake while a job runs; can also book wakes", "任务跑着不休眠，跑完自动松开；还能预约叫醒"))
        ]
        let presetLabels = [L("30 min", "30 分钟"), L("1 hr", "1 小时"), L("2 hr", "2 小时"), L("4 hr", "4 小时"), L("8 hr", "8 小时")]
        return VStack(alignment: .leading, spacing: 0) {
            Text(L("Use it your way", "按你的方式用"))
                .font(.system(size: 22, weight: .bold)).foregroundColor(Pal.primary)
            Text(L("Pick your usual. Switch any time from the menu bar.", "先选一种最常用的，菜单栏里随时能换。"))
                .font(.system(size: 12.5)).foregroundColor(Pal.secondary).padding(.top, 5)

            Card(pad: 0) {
                ForEach(0..<items.count, id: \.self) { idx in
                    let item = items[idx]
                    let isSel = selectedMode == idx
                    Button(action: {
                        withAnimation(Motion.layoutAnim) { selectedMode = idx; copiedPrompt = false }
                    }) {
                        HStack(spacing: 11) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSel ? Pal.awake.fill : Pal.control)
                                Image(systemName: item.symbol)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(isSel ? .white : Pal.secondary)
                            }.frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(item.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(isSel ? Pal.awake.ink : Pal.primary)
                                if isSel {
                                    Text(item.desc)
                                        .font(.system(size: 11.5)).foregroundColor(Pal.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            if !item.key.isEmpty {
                                Text(item.key)
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .foregroundColor(Pal.secondary)
                                    .padding(.horizontal, 6).frame(height: 20)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(Pal.keycapFill)
                                            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Pal.tileRim, lineWidth: 0.5))
                                    )
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .frame(minHeight: 46)
                        .background(isSel ? Pal.awake.fill.opacity(0.11) : Color.clear)
                        .contentShape(Rectangle())
                    }.buttonStyle(PlainButtonStyle())
                    if idx < items.count - 1 {
                        Rectangle().fill(Pal.hairline).frame(height: 0.5).padding(.leading, 51)
                    }
                }
            }
            .padding(.top, 14)

            Group {
                if selectedMode == 0 {
                    HStack(spacing: 6) {
                        ForEach(0..<presetLabels.count, id: \.self) { i in
                            let on = previewPresetIdx == i
                            Button(action: { withAnimation(Motion.layoutAnim) { previewPresetIdx = i } }) {
                                Text(presetLabels[i])
                                    .font(.system(size: 11.5, weight: on ? .semibold : .medium))
                                    .foregroundColor(on ? .white : Pal.primary)
                                    .padding(.horizontal, 10).frame(height: 25)
                                    .background(Capsule().fill(on ? Pal.awake.fill : Pal.control))
                            }.buttonStyle(PlainButtonStyle())
                        }
                    }
                } else if selectedMode == 1 {
                    Text(L("Press O, or pick “Until Lid Reopens” in the panel.", "按 O 或在面板里点「单次合盖」。"))
                        .font(.system(size: 11.5)).foregroundColor(Pal.tertiary)
                } else if selectedMode == 2 {
                    Text(L("Change days and hours in Settings › Automation.", "时段和星期都能在「设置 › 自动化」里改。"))
                        .font(.system(size: 11.5)).foregroundColor(Pal.tertiary)
                } else {
                    HStack(spacing: 8) {
                        Button(action: {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(CLIInstaller.agentPrompt, forType: .string)
                            withAnimation(Motion.hintFade) { copiedPrompt = true }
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: copiedPrompt ? "checkmark" : "doc.on.doc").font(.system(size: 11, weight: .medium))
                                Text(copiedPrompt ? L("Copied", "已复制") : L("Copy prompt for your AI agent", "复制给 AI 助手的一段话"))
                                    .font(.system(size: 11.5, weight: .medium))
                            }.padding(.horizontal, 10).frame(height: 26)
                        }.buttonStyle(Press(kind: .control, radius: 7))
                        Text(store.cliInstallState.isExternal ? L("via Homebrew", "Homebrew 已装好") : L("staylid CLI", "staylid 命令行"))
                            .font(.system(size: 11)).foregroundColor(Pal.tertiary)
                    }
                }
            }
            .frame(minHeight: 28, alignment: .leading)
            .padding(.top, 12)

            Spacer(minLength: 8)

            Text(L("By default only system sleep is blocked: macOS still sleeps the display on schedule. Press D to turn it off now, ⌃⌥⌘L to toggle.", "默认只阻止整机休眠，屏幕仍按 macOS 设置熄灭，后台任务照跑。按 D 立即熄屏，任意位置按 ⌃⌥⌘L 一键开关。"))
                .font(.system(size: 11))
                .foregroundColor(Pal.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 12)
        }
    }

    private var step3Preferences: some View {
        let s = store.state
        let th = s.batteryThreshold
        let battSelection: Int? = (th == 0 || th == 20 || th == StayLidState.acOnlyThreshold) ? th : nil
        let battSub: String = th == 0
            ? L("No battery pause", "不按电量暂停")
            : (s.isAcOnly
                ? L("Pauses when unplugged", "拔电就暂停，插上恢复")
                : L("Pauses below \(th)%, resumes at \(s.batteryResumePercent)%", "低于 \(th)% 暂停，回到 \(s.batteryResumePercent)% 恢复"))
        let ruleMode2OnNow: Bool = { if case .pmsetPlusWake = store.ruleState { return true }; return false }()

        return VStack(alignment: .leading, spacing: 0) {
            Text(L("Protect battery & privacy", "保护好电量与隐私"))
                .font(.system(size: 22, weight: .bold)).foregroundColor(Pal.primary)
            Text(L("Safe defaults are already set. Adjust anything you like.", "都已设成稳妥的默认值，看一眼就好。"))
                .font(.system(size: 12.5)).foregroundColor(Pal.secondary).padding(.top, 5)

            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 10) {
                        Card(title: L("General Protection", "日常电量与隐私"), pad: 0) {
                            VStack(spacing: 0) {
                                Row(symbol: s.isAcOnly ? "bolt.fill" : "battery.25", tone: Pal.battery, on: th > 0, title: L("Pause on low battery", "电量低时暂停"), subtitle: battSub, divider: false) {
                                    Segmented(
                                        items: [(0, L("Off", "关")), (20, "20%"), (StayLidState.acOnlyThreshold, L("AC Only", "仅插电"))],
                                        selection: battSelection,
                                        height: 24
                                    ) { store.dispatch(.setBatteryThreshold($0)) }
                                    .frame(width: 158)
                                }
                                Rectangle().fill(Pal.hairline).frame(height: 0.5).padding(.leading, 44)
                            }

                            VStack(spacing: 0) {
                                Toggle(L("Keep display on while open", "开盖时屏幕常亮"), isOn: Binding(get: { s.keepDisplayAwakeWhileOpen }, set: { store.dispatch(.setKeepDisplayAwakeWhileOpen($0)) }))
                                    .toggleStyle(RowSwitch(
                                        symbol: "sun.max",
                                        title: L("Keep display on while open", "开盖时屏幕常亮"),
                                        tone: Pal.awake,
                                        subtitle: s.keepDisplayAwakeWhileOpen
                                            ? L("Display stays on while open; dims when closed", "开盖不自动熄屏，合盖后正常熄屏")
                                            : L("Off: display sleeps as usual while work keeps running", "关闭：屏幕照常熄灭，后台照跑"),
                                        divider: false
                                    ))
                                if !s.keepDisplayAwakeWhileOpen {
                                    SettingsCalloutLink(
                                        icon: nil, text: L("Adjust idle display timer", "调整系统闲置息屏时间"), actionLabel: L("Lock Screen", "锁定屏幕"),
                                        tint: Pal.secondary, fill: Pal.control.opacity(0.65), hoverFill: Pal.control, border: nil, hoverBorder: nil,
                                        height: 22, radius: 6,
                                        helpText: L("Open macOS Lock Screen settings.", "打开 macOS「系统设置 → 锁定屏幕」。"),
                                        a11yLabel: L("Open Lock Screen settings", "打开锁定屏幕设置"),
                                        action: { store.openLockScreenSettings() }
                                    )
                                    .padding(.leading, 44).padding(.trailing, 12).padding(.top, -3).padding(.bottom, 6)
                                }
                                if ScreenLocker.available {
                                    Rectangle().fill(Pal.hairline).frame(height: 0.5).padding(.leading, 44)
                                }
                            }

                            if ScreenLocker.available {
                                Toggle(L("Lock when the lid closes", "合盖立即锁屏"), isOn: Binding(get: { s.lockOnLidClose }, set: { store.dispatch(.setLockOnLidClose($0)) }))
                                    .toggleStyle(RowSwitch(
                                        symbol: "lock",
                                        title: L("Lock when the lid closes", "合盖立即锁屏"),
                                        tone: Pal.awake,
                                        subtitle: L("Background work keeps running", "合上就锁，后台任务不受影响"),
                                        divider: false
                                    ))
                            }
                        }

                        Card(title: L("Scheduled Wake", "定时唤醒"), pad: 0) {
                            VStack(spacing: 0) {
                                Toggle(L("Only While Plugged In", "仅插电时生效"), isOn: Binding(
                                    get: { !s.allowScheduledWakeOnBattery || s.isAcOnly },
                                    set: { store.setScheduledWakeOnlyWhilePluggedIn($0) }
                                ))
                                    .toggleStyle(RowSwitch(
                                        symbol: "bolt.fill",
                                        title: L("Only While Plugged In", "仅插电时生效"),
                                        tone: Pal.awake,
                                        subtitle: WakePowerCopy.subtitle(for: s),
                                        subtitleLineLimit: nil,
                                        divider: false
                                    ))
                                    .disabled(s.isAcOnly)
                                    .help(WakePowerCopy.helpText(for: s, passwordlessWakeOn: ruleMode2OnNow))

                                if s.allowScheduledWakeOnBattery && !s.isAcOnly {
                                    WakeBatteryLimitsWell(
                                        state: s,
                                        onSelectBattery: { store.setScheduledWakeMinBattery($0) },
                                        onSelectThermal: { store.setScheduledWakeStopOnSeriousThermal($0) }
                                    )
                                    .id("wakeBatteryLimits")
                                    .transition(Motion.drawerSlide)
                                }
                            }
                            .animation(Motion.layoutAnim, value: s.allowScheduledWakeOnBattery && !s.isAcOnly)
                        }
                    }
                    .padding(.bottom, 4)
                }
                .onChange(of: s.allowScheduledWakeOnBattery) { allowed in
                    guard allowed && !s.isAcOnly else { return }
                    DispatchQueue.main.async {
                        withAnimation(Motion.layoutAnim) {
                            scrollProxy.scrollTo("wakeBatteryLimits", anchor: .bottom)
                        }
                    }
                }
            }
            .padding(.top, 10)

            Spacer(minLength: 8)

            Text(L("Reopen this guide in Settings › General. Uninstalling removes your settings, and the wake component once no other account uses it.", "以后可在「设置 › 通用」重看本向导。卸载会清除你的配置，并在没有其他账户使用时一并移除唤醒组件。"))
                .font(.system(size: 11))
                .foregroundColor(Pal.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 12)
        }
    }

    private var stepDots: some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { idx in
                let isCur = idx == step
                let isPast = idx < step
                let canJump = idx <= maxStep || idx < step
                Button(action: {
                    guard canJump else { return }
                    withAnimation(Motion.layoutAnim) { step = idx }
                }) {
                    Capsule()
                        .fill(isCur ? Pal.awake.fill : (isPast ? Pal.awake.fill.opacity(0.35) : Pal.controlHover))
                        .frame(width: isCur ? 16 : 6, height: 6)
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(!canJump)
                .accessibility(label: Text(L("Step \(idx + 1) of 3", "第 \(idx + 1)/3 步")))
            }
        }
    }

    private var footerBar: some View {
        let step1Ready = step1Settled
        return ZStack {
            stepDots
            HStack(spacing: 8) {
                if step == 0 {
                    if !step1Ready {
                        Button(action: {
                            withAnimation(Motion.layoutAnim) { maxStep = max(maxStep, 1); step = 1 }
                        }) {
                            Text(L("Not now", "稍后")).font(.system(size: 12.5, weight: .medium)).foregroundColor(Pal.secondary).padding(.horizontal, 8).frame(height: 28)
                        }.buttonStyle(Press(kind: .plain)).disabled(authWorking)
                    }
                    Spacer()
                    if step1Ready {
                        Button(action: {
                            withAnimation(Motion.layoutAnim) { maxStep = max(maxStep, 1); step = 1 }
                        }) {
                            Text(L("Continue", "继续")).font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 16).frame(height: 29)
                        }.buttonStyle(Press(kind: .primary))
                    } else {
                        Button(action: { runChecklistAuthorize() }) {
                            HStack(spacing: 5) {
                                if needsAdmin {
                                    Image(systemName: "lock.shield").font(.system(size: 12, weight: .medium))
                                }
                                Text(authWorking
                                     ? L("Setting up…", "正在设置…")
                                     : (needsAdmin
                                        ? L("Authorize…", "授权…")
                                        : L("Finish \(selectedActionCount)", "完成 \(selectedActionCount) 项")))
                                    .font(.system(size: 12.5, weight: .semibold))
                            }.padding(.horizontal, 16).frame(height: 29)
                        }.buttonStyle(Press(kind: .primary)).disabled(authWorking || !store.canRunPrivilegedOp)
                    }
                } else if step == 1 {
                    Button(action: { withAnimation(Motion.layoutAnim) { step = 0 } }) {
                        Text(L("Back", "上一步")).font(.system(size: 12.5, weight: .medium)).foregroundColor(Pal.secondary).padding(.horizontal, 8).frame(height: 28)
                    }.buttonStyle(Press(kind: .plain))
                    Spacer()
                    Button(action: {
                        withAnimation(Motion.layoutAnim) { maxStep = max(maxStep, 2); step = 2 }
                    }) {
                        Text(L("Continue", "继续")).font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 16).frame(height: 29)
                    }.buttonStyle(Press(kind: .primary))
                } else {
                    Button(action: { withAnimation(Motion.layoutAnim) { step = 1 } }) {
                        Text(L("Back", "上一步")).font(.system(size: 12.5, weight: .medium)).foregroundColor(Pal.secondary).padding(.horizontal, 8).frame(height: 28)
                    }.buttonStyle(Press(kind: .plain))
                    Spacer()
                    Button(action: { onComplete(true) }) {
                        Text(L("Start Using StayLid", "开始使用")).font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 16).frame(height: 29)
                    }.buttonStyle(Press(kind: .primary))
                }
            }
        }
    }
}


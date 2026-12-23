// MARK: - Hero Model, State Disc & Pages

struct HeroModel {
    let tone: Tone, owl: OwlIcon.State, symbol: String?, title, subtitle: String, resumeLabel: String?, resumePrimary: Bool
    init(state s: StayLidState, visual: DisplayPhase, backlightWarning: Bool) {
        switch visual {
        case .on, .turningOff:
            let hasOtherOwner = s.cliLeaseCount > 0 || s.scheduleHeldWindowID != nil
            let oneShotSub: String? = s.autoOffOnLidOpen ? (
                hasOtherOwner
                    ? (s.lidClosedSeenWhileArmed ? L("Closed, one-shot ends on reopen", "已合盖，再开盖后取消单次") : L("One-shot ends on reopen", "合盖后保持，再开盖取消单次"))
                    : (s.lidClosedSeenWhileArmed ? L("Lid closed, off on reopen", "已合盖，再开盖后关闭") : L("Turns off on lid reopen", "合盖后保持，再开盖关闭"))
            ) : nil
            let sub = oneShotSub ?? (backlightWarning ? L("Stays awake with lid closed", "合盖保持运行") : (s.lidClosed == true ? (!s.clamshellCausesSleep ? L("Lid closed (external display)", "已合盖（外接显示器）") : (s.backlightDimmed ? L("Lid closed, display off", "已合盖，屏幕已熄灭") : L("Lid closed", "已合盖"))) : (s.lidClosed == false ? (s.displayAssertionHeld ? L("Display idle sleep prevented", "已阻止屏幕闲置息屏") : L("Screen off when lid closes", "合盖后自动熄屏")) : L("Stays awake with lid closed", "合盖保持运行"))))
            self.init(tone: Pal.awake, owl: visual == .on ? .on : .off, symbol: nil, title: visual == .on ? L("Active", "运行中") : L("Turning Off…", "正在关闭…"), subtitle: sub, resumeLabel: nil, resumePrimary: false)
        case .turningOn: self.init(tone: Pal.awake, owl: .on, symbol: nil, title: L("Turning On…", "正在开启…"), subtitle: L("Applying…", "正在应用…"), resumeLabel: nil, resumePrimary: false)
        case .pausedThermal: self.init(tone: Pal.thermal, owl: .paused, symbol: "thermometer", title: L("Paused: Overheating", "过热已暂停"), subtitle: L("Resumes at Fair or lower", "降到「偏热」或更低后自动恢复"), resumeLabel: L("Resume Anyway", "仍然恢复"), resumePrimary: false)
        case .pausedBattery:
            if s.isAcOnly { self.init(tone: Pal.battery, owl: .paused, symbol: "bolt.slash.fill", title: L("Paused: Unplugged", "未接电源已暂停"), subtitle: L("Resumes when plugged in", "接通电源后自动恢复"), resumeLabel: L("Resume Anyway", "仍然恢复"), resumePrimary: false) }
            else { self.init(tone: Pal.battery, owl: .paused, symbol: "battery.25", title: L("Paused: Low Battery", "低电量已暂停"), subtitle: L("Resumes on power or at ≥\(s.batteryResumePercent)%", "接通电源或电量 ≥\(s.batteryResumePercent)% 时恢复"), resumeLabel: L("Resume Now", "立即恢复"), resumePrimary: true) }
        case .off: self.init(tone: Pal.neutral, owl: .off, symbol: nil, title: L("Off", "已关闭"), subtitle: L("Normal macOS sleep", "合盖正常休眠"), resumeLabel: nil, resumePrimary: false)
        }
    }
    private init(tone: Tone, owl: OwlIcon.State, symbol: String?, title: String, subtitle: String, resumeLabel: String?, resumePrimary: Bool) { self.tone = tone; self.owl = owl; self.symbol = symbol; self.title = title; self.subtitle = subtitle; self.resumeLabel = resumeLabel; self.resumePrimary = resumePrimary }
}

/// The owl on a tone-filled disc with an optional circular timer progress ring.
struct StateDisc: View {
    let model: HeroModel, clock: TickClock, state: StayLidState, showBusy: Bool
    var body: some View {
        ZStack {
            if state.deadline != nil {
                Ticking(clock: clock) { now in
                    let frac = state.timerFractionRemaining(now: now.timeIntervalSince1970) ?? 0
                    let ringFill = state.isPaused ? model.tone.fill : Pal.awake.fill
                    let ang = Angle.degrees(max(0, min(1, frac)) * 360 - 90)
                    ZStack {
                        Circle().stroke(ringFill.opacity(0.18), lineWidth: 2.5)
                        Circle().trim(from: 0, to: CGFloat(frac))
                            .stroke(AngularGradient(gradient: Gradient(colors: [ringFill.opacity(0.65), ringFill]), center: .center, startAngle: .degrees(0), endAngle: .degrees(max(1, frac * 360))), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        if state.isOn && frac > 0.02 {
                            Circle().fill(Color.white.opacity(0.95)).frame(width: 1.8, height: 1.8)
                                .offset(x: cos(CGFloat(ang.radians)) * 24, y: sin(CGFloat(ang.radians)) * 24)
                        }
                    }.frame(width: 48, height: 48).accessibility(label: Text(L("Timer progress", "定时进度"))).accessibility(value: Text("\(Int(frac * 100))%"))
                }.transition(Motion.reduce ? .opacity : AnyTransition.scale(scale: 0.88).combined(with: .opacity))
            }
            ZStack {
                Circle().fill(showBusy ? model.tone.fill.opacity(0.65) : model.tone.fill)
                    .overlay(Circle().fill(LinearGradient(gradient: Gradient(colors: [Color.white.opacity(model.owl == .off ? 0 : 0.18), .clear]), startPoint: .top, endPoint: .center)))
                    .overlay(Circle().strokeBorder(model.tone.lightDiscRim ? Color.black.opacity(0.10) : (model.owl == .off ? Pal.hairline : .clear), lineWidth: 0.5))
                    .frame(width: 40, height: 40).shadow(color: model.tone.glow, radius: model.tone.glowR * 0.5, y: model.tone.glowY * 0.6)
                ZStack {
                    ForEach(OwlIcon.State.allCases, id: \.self) { st in
                        let active = model.owl == st
                        Image(nsImage: OwlIcon.glyph(st)).resizable().interpolation(.high).renderingMode(.template).frame(width: 22, height: 22).foregroundColor(model.tone.onFill)
                            .scaleEffect(active || Motion.reduce ? 1 : 0.88).offset(y: active || Motion.reduce ? 0 : (st == .on ? 1.1 : -0.7)).opacity(active ? 1 : 0)
                    }
                }.opacity(showBusy ? 0.35 : 1)
                if let sym = model.symbol, !showBusy {
                    ZStack { Circle().fill(Color.black).frame(width: 19, height: 19).blendMode(.destinationOut); Circle().fill(model.tone.fill).frame(width: 15.5, height: 15.5); Image(systemName: sym).font(.system(size: 8, weight: .bold)).foregroundColor(model.tone.onFill) }
                        .offset(x: 14.5, y: 14.5).transition(Motion.reduce ? .opacity : AnyTransition.scale(scale: 0.6).combined(with: .opacity))
                }
            }.compositingGroup().animation(Motion.badgeIn, value: model.symbol)
            if showBusy { ProgressView().scaleEffect(0.5).frame(width: 16, height: 16) }
        }.frame(width: 50, height: 50).accessibility(hidden: true)
    }
}

/// The one on/off affordance on Home. Brand green (not the system accent) because it mirrors the owl disc's state colour.
struct HeroSwitch: View {
    let isOn: Bool, pressed: Bool
    var body: some View {
        SwitchPill(isOn: isOn, pressed: pressed, activeColor: Pal.awake.fill, trackW: 38, trackH: 22, knobW: 18, knobPressedW: 21, busy: false)
            .accessibility(hidden: true)
    }
}

struct PanelRoot: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI; let clock: TickClock
    private var activeHeightSource: PageHeightSource {
        switch ui.page {
        case .home: return .home
        case .settings: return .settings(ui.settingsTab)
        case .about: return .about
        }
    }
    var body: some View {
        let _ = store.language; let _ = store.appearance
        let source = activeHeightSource
        let stack = ZStack(alignment: .top) {
            switch ui.page {
            case .home: HomePage(store: store, ui: ui, clock: clock).measurePageHeight(.home).transition(Motion.pageTransition(forward: ui.navForward))
            case .settings: SettingsPage(store: store, ui: ui).transition(Motion.pageTransition(forward: ui.navForward))
            case .about: AboutPage(store: store, ui: ui).measurePageHeight(.about).transition(Motion.pageTransition(forward: ui.navForward))
            }
        }.frame(width: Pal.panelWidth, alignment: .top).fixedSize(horizontal: false, vertical: true)
            .transformPreference(PageHeightKey.self) { values in
                values = values[source].map { [source: $0] } ?? [:]
            }
            .onPreferenceChange(PageHeightKey.self) { values in
                if let h = values[activeHeightSource], h >= 180 { ui.reportHeight(h, for: ui.page) }
            }
            .id(ui.a11yEpoch)
        ScrollView(.vertical, showsIndicators: false) { stack }
            .frame(width: Pal.panelWidth, alignment: .top)
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Home follows the same grammar as Settings: section header (x = 16) above an inset-grouped tile (content x = 24),
/// one control per job, and colour used only where it carries state (owl disc, switch, timer progress).
struct HomePage: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI; let clock: TickClock
    @State private var heroHover = false; @State private var heroPressed = false; @State private var showBusy = false; @State private var busyWork: DispatchWorkItem?
    private var phase: DisplayPhase { store.state.displayPhase }
    private var visual: DisplayPhase { phase == .turningOn && !showBusy ? (store.state.pausedForThermal ? .pausedThermal : (store.state.pausedForLowBattery ? .pausedBattery : .off)) : (phase == .turningOff && !showBusy ? .on : phase) }
    private var backlightWarning: Bool { !store.backlight.available || store.state.dimFailures >= StayLidState.maxDimFailures }

    var body: some View {
        let s = store.state, model = HeroModel(state: s, visual: visual, backlightWarning: backlightWarning)
        let canDim = s.isOn && s.lidClosed != true && store.backlight.available
        let showLast = !s.isOn && !s.isPaused && !ui.drawerOpen && s.lastSession != nil
        let showUpgrade = store.shouldShowHelperUpgradeCard
        let layoutKey = "\(visual)-\(canDim)-\(s.deadline != nil)-\(s.autoOffOnLidOpen)-\(s.lidClosedSeenWhileArmed)-\(ui.drawerOpen)-\(!store.cliLeaseLabels.isEmpty)-\(s.isCliLingering)-\(s.isRecoveringOwnerlessDisable)-\(showLast)-\(s.isOn && backlightWarning)-\(showUpgrade)"
        VStack(alignment: .leading, spacing: 0) {
            statusTile(s, model).padding(.top, 12).padding(.horizontal, 12)
            powerLine(s)
            if showUpgrade {
                HelperUpgradeCard(store: store)
                    .padding(.top, 10).padding(.horizontal, 12)
                    .transition(Motion.drawerSlide)
            }
            timerSection(s, model).padding(.top, 14).padding(.horizontal, 12)
            if showLast, let last = s.lastSession {
                HStack(spacing: 5) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 10, weight: .medium)).accessibility(hidden: true)
                    Text(lastSessionLine(last)).font(.system(size: 10.5).monospacedDigit()).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }.foregroundColor(Pal.tertiary).padding(.top, 8).padding(.horizontal, 16).atomicMotion().accessibilityElement(children: .combine).transition(.opacity)
            }
            Rectangle().fill(Pal.hairline).frame(height: 1).padding(.top, 14).padding(.horizontal, 12)
            HStack {
                Button(action: { ui.nav(.settings, forward: true) }) { HStack(spacing: 5) { Image(systemName: "gearshape").font(.system(size: 12)).accessibility(hidden: true); Text(L("Settings", "设置")).font(.system(size: 12, weight: .medium)) }.foregroundColor(Pal.secondary).padding(.horizontal, 6).frame(height: 28) }.buttonStyle(Press(kind: .plain)).keyHint("⌘,", ui.showKeyHints)
                Spacer()
                Button(action: { store.quitApp() }) { HStack(spacing: 5) { Image(systemName: "power").font(.system(size: 12)).accessibility(hidden: true); Text(L("Quit", "退出")).font(.system(size: 12, weight: .medium)) }.foregroundColor(Pal.secondary).padding(.horizontal, 6).frame(height: 28) }.buttonStyle(Press(kind: .plain)).keyHint("⌘Q", ui.showKeyHints)
            }.frame(height: 36).padding(.horizontal, 10).padding(.vertical, 2).atomicMotion()
        }.animation(Motion.layoutAnim, value: layoutKey)
    }

    // MARK: Status tile — state, the single switch, and actions that only exist while on

    @ViewBuilder private func statusTile(_ s: StayLidState, _ model: HeroModel) -> some View {
        let switchShown = model.resumeLabel == nil, switchOn = phase == .on || phase == .turningOn
        let canDim = s.isOn && s.lidClosed != true && store.backlight.available
        Card(pad: 0) {
            Button(action: { if !store.state.isBusy { store.toggleFromUser() } }) {
                HStack(spacing: 10) {
                    StateDisc(model: model, clock: clock, state: s, showBusy: showBusy)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.title).id(model.title).font(.system(size: 14, weight: .semibold)).foregroundColor(Pal.primary).lineLimit(1).transition(.opacity).keyHint(L("Space", "空格"), ui.showKeyHints && switchShown)
                        Text(model.subtitle).id(model.subtitle).font(.system(size: 12)).foregroundColor(Pal.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true).transition(.opacity)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if switchShown { HeroSwitch(isOn: switchOn, pressed: heroPressed && !s.isBusy).opacity(showBusy ? 0.5 : 1) }
                }.padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 66).contentShape(Rectangle())
                    .background(Pal.controlHover.opacity(heroHover && !s.isBusy ? 0.5 : 0))
            }.buttonStyle(Press(kind: .bare, hoverBind: $heroHover, pressBind: $heroPressed)).disabled(s.isBusy)
                .help(s.isOn ? (s.displayAssertionHeld ? L("Click or press Space to turn off. Display idle sleep is prevented while open and resumes when closed.", "点击或按空格关闭。当前已阻止开盖时屏幕闲置息屏，合盖后仍会自动熄屏。") : L("Click or press Space to turn off.", "点击或按空格关闭。")) : L("Turn on or off (Space)", "开启或关闭（空格）")).accessibility(label: Text(L("Keep awake with lid closed", "合盖保持运行"))).accessibility(value: Text("\(model.title). \(model.subtitle)")).accessibility(hint: Text(L("Turns StayLid on or off", "开启或关闭 StayLid")))
                .onAppear { busyWork?.cancel(); busyWork = nil; showBusy = s.isBusy }.onDisappear { busyWork?.cancel(); busyWork = nil }
                .onChange(of: s.isBusy) { b in busyWork?.cancel(); busyWork = nil; if b { let w = DispatchWorkItem { if store.state.isBusy { showBusy = true } }; busyWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w) } else { showBusy = false } }
                .zIndex(1)

            if let resume = model.resumeLabel {
                HStack(spacing: 8) {
                    Button(action: { if s.isPaused { store.toggleFromUser() } }) { Text(resume).font(.system(size: 12, weight: model.resumePrimary ? .semibold : .medium)).lineLimit(1).frame(maxWidth: .infinity).frame(height: 28) }.buttonStyle(Press(kind: model.resumePrimary ? .primary : .control)).keyHint(L("Space", "空格"), ui.showKeyHints)
                    Button(action: { if s.isPaused { store.dispatch(.cancelSafetyPause) } }) { Text(L("Stay Off", "保持关闭")).font(.system(size: 12, weight: .medium)).lineLimit(1).frame(maxWidth: .infinity).frame(height: 28) }.buttonStyle(Press(kind: .control)).help(L("Cancels auto-resume and keeps StayLid off", "取消自动恢复，保持关闭"))
                }.padding(.horizontal, 14).padding(.bottom, 14)
            }
            if !store.cliLeaseLabels.isEmpty {
                let leaseText = store.cliLeaseLabels.count == 1
                    ? L("CLI holding for \(store.cliLeaseLabels[0])", "命令行保持运行：\(store.cliLeaseLabels[0])")
                    : L("CLI holding for \(store.cliLeaseLabels.count) tasks", "命令行保持运行：\(store.cliLeaseLabels.count) 个任务")
                tileDivider
                HStack(spacing: 10) {
                    rowGlyph("terminal", fill: Pal.awake.fill.opacity(0.14), ink: Pal.awake.ink)
                    Text(leaseText).font(.system(size: 12.5)).foregroundColor(Pal.primary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 12).frame(height: 44).accessibilityElement(children: .combine)
            } else if s.isOn, let lingerDl = s.cliLingerDeadline {
                tileDivider
                Ticking(clock: clock) { _ in
                    let rem = max(0, Int((lingerDl - MonotonicClock.continuousNowSeconds()).rounded(.up)))
                    HStack(spacing: 10) {
                        rowGlyph("timer", fill: Pal.awake.fill.opacity(0.14), ink: Pal.awake.ink)
                        Text(L("CLI cooldown: finishing in \(rem)s…", "命令行缓冲中：\(rem) 秒后关闭…"))
                            .font(.system(size: 12).monospacedDigit()).foregroundColor(Pal.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Button(action: { store.dispatch(.cancelCliLinger) }) {
                            Text(L("Finish Now", "立即结束")).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 9).frame(height: 24)
                        }.buttonStyle(Press(kind: .chip, radius: 12)).disabled(s.isBusy)
                            .help(L("End CLI cooldown immediately and restore normal sleep", "立即结束命令行缓冲并恢复正常休眠"))
                    }.padding(.horizontal, 12).frame(height: 44)
                }
            }
            if s.isOn && s.isRecoveringOwnerlessDisable {
                warningBanner(
                    s.disableRetryAt != nil
                        ? L("Could not restore normal sleep — retrying…", "无法恢复正常休眠，正在重试…")
                        : L("Could not restore normal sleep — turn off or run sudo pmset -a disablesleep 0", "无法恢复正常休眠，请手动关闭或运行 sudo pmset -a disablesleep 0"),
                    color: Pal.danger, lines: 3
                )
            }
            if s.isOn && backlightWarning {
                warningBanner(L("Cannot control display brightness; screen may stay on with lid closed", "无法控制屏幕亮度，合盖后屏幕可能不灭"), color: Pal.battery.ink, lines: 2)
            }
            if canDim {
                VStack(spacing: 0) {
                    tileDivider
                    Button(action: { if !store.state.isBusy { store.dimScreenNow() } }) {
                        HStack(spacing: 10) {
                            rowGlyph("display", fill: Pal.control, ink: Pal.primary.opacity(0.75))
                            Text(L("Turn Off Screen Now", "立即熄灭屏幕")).font(.system(size: 13)).foregroundColor(Pal.primary).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundColor(Pal.tertiary).accessibility(hidden: true).keyHint("D", ui.showKeyHints)
                        }.padding(.horizontal, 12).frame(height: 46).contentShape(Rectangle())
                    }.buttonStyle(Press(kind: .plain, radius: 0, dimsWhenDisabled: false)).disabled(s.isBusy)
                        .help(L("Black out the built-in display while keeping your Mac awake (D). Move trackpad or press any key to wake.", "保持 Mac 运行并立即熄灭内建屏幕（D）。移动触控板或按任意键即刻亮屏。"))
                        .accessibility(hint: Text(L("Your Mac keeps running. Move the trackpad or press any key to wake the screen.", "电脑继续运行；移动触控板或按任意键即可亮屏。")))
                }.transition(Motion.drawerSlide)
            }
        }
    }

    private var tileDivider: some View { Rectangle().fill(Pal.hairline).frame(height: 1).padding(.leading, 72) }
    private func rowGlyph(_ symbol: String, fill: Color, ink: Color) -> some View {
        ZStack { Circle().fill(fill); Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundColor(ink) }.frame(width: 28, height: 28).frame(width: 50).accessibility(hidden: true)
    }
    @ViewBuilder private func warningBanner(_ text: String, color: Color, lines: Int) -> some View {
        tileDivider
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundColor(color).frame(width: 50, height: 15)
            Text(text).font(.system(size: 11.5)).foregroundColor(color).lineLimit(lines).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(.horizontal, 12).padding(.vertical, 12).accessibilityElement(children: .combine)
    }

    // MARK: Power line — passive battery / guard / thermal context, one quiet caption under the status tile

    @ViewBuilder private func powerLine(_ s: StayLidState) -> some View {
        let hot = s.thermal.rawValue >= ThermalLevel.fair.rawValue
        if s.battery != nil || hot {
            HStack(spacing: 6) {
                if let b = s.battery {
                    let low = b.onBattery && s.batteryThreshold > 0 && (s.isAcOnly || b.percent <= s.batteryThreshold)
                    let glyphCol = (!b.onBattery && b.isCharging) ? Pal.awake.fill : (low ? Pal.battery.ink : Pal.secondary)
                    HStack(spacing: 4) {
                        BatteryGlyph(percent: b.percent, onBattery: b.onBattery, isCharging: b.isCharging, color: glyphCol)
                        let pctText = Text("\(b.percent)%").foregroundColor(low ? Pal.battery.ink : Pal.secondary)
                        let batLabel = (b.onBattery ? b.minutesRemaining.map { pctText + Text(" \(Pal.compactMinutes($0))").foregroundColor(Pal.tertiary) } : nil) ?? pctText
                        batLabel.font(.system(size: 11).monospacedDigit()).lineLimit(1).fixedSize()
                    }.accessibilityElement(children: .combine).accessibility(label: Text(b.onBattery ? L("Battery \(b.percent)%", "电量 \(b.percent)%") : L("Battery \(b.percent)%, on power adapter", "电量 \(b.percent)%，已接电源"))).help(batteryTooltip(b))
                    Rectangle().fill(Pal.hairline).frame(width: 1, height: 9).padding(.horizontal, 1).accessibility(hidden: true)
                    Button(action: { ui.nav(.settings, forward: true) }) {
                        let t = s.batteryThreshold, txt = t == 0 ? L("No Guard", "不限电量") : (s.isAcOnly ? L("AC Only", "仅插电") : L("Pause ≤\(t)%", "≤\(t)% 暂停")), near = b.onBattery && t > 0 && (s.isAcOnly || b.percent <= t + 5)
                        HStack(spacing: 3) {
                            Text(txt).font(.system(size: 11).monospacedDigit()).foregroundColor(near ? Pal.battery.ink : Pal.secondary).lineLimit(1)
                            Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundColor(Pal.tertiary)
                        }.padding(.horizontal, 5).frame(height: 20).accessibilityElement(children: .ignore).accessibility(label: Text(L("Low-battery pause: \(txt)", "低电量暂停：\(txt)")))
                    }.buttonStyle(Press(kind: .plain, radius: 10)).padding(.leading, -5).help(L("Low-battery pause — change in Settings", "低电量暂停 — 在设置中调整")).accessibility(hint: Text(L("Opens Settings", "打开设置")))
                }
                Spacer(minLength: 0)
                ZStack {
                    if hot {
                        Meter(symbol: "thermometer", text: s.thermal == .critical ? L("Too Hot", "过热") : (s.thermal == .serious ? L("Hot", "较热") : ""), tint: s.thermal == .fair ? Pal.secondary : Pal.thermal.ink, weight: s.thermal == .critical ? .semibold : .regular, a11y: thermalTooltip(s)).help(thermalTooltip(s)).transition(.opacity)
                    }
                }.animation(Motion.reduce ? nil : .easeInOut(duration: 0.2), value: s.thermal)
            }.frame(height: 20).padding(.top, 8).padding(.horizontal, 16).atomicMotion()
        }
    }

    // MARK: Timer section — header + one tile holding presets, the custom drawer, or the live countdown

    @ViewBuilder private func timerSection(_ s: StayLidState, _ model: HeroModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(s.deadline != nil ? (s.isPaused ? L("Counting while paused", "暂停期间照常计时") : L("Auto-Off Timer", "定时关闭")) : (s.isOn || s.isPaused ? L("Auto-Off Timer", "定时关闭") : L("Start with Timer", "定时开启")))
                    .font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.secondary).accessibility(addTraits: .isHeader)
                Spacer(minLength: 4)
                if let dl = s.deadline {
                    Ticking(clock: clock) { Text(untilText(dl, now: $0)).font(.system(size: 11).monospacedDigit()).foregroundColor(Pal.secondary) }
                } else if s.isOn, let st = s.sessionStartedAt {
                    Ticking(clock: clock) { let sec = max(0, $0.timeIntervalSince1970 - st); Text(L("On for \(StayLidCore.formatCompactBadge(sec))", "已运行 \(StayLidCore.formatCompactBadge(sec))")).font(.system(size: 11).monospacedDigit()).foregroundColor(Pal.secondary) }
                }
            }.frame(height: 16).padding(.horizontal, 4).atomicMotion()
            Card(pad: 0) {
                if let dl = s.deadline { countdown(dl, s, model).transition(.opacity) }
                else {
                    presets(s).zIndex(1).transition(.opacity)
                    if ui.drawerOpen {
                        VStack(spacing: 0) {
                            Rectangle().fill(Pal.hairline).frame(height: 1)
                            drawer(s)
                        }.transition(Motion.drawerSlide)
                    }
                }
            }
        }.onChange(of: s.deadline != nil) { if $0 { ui.closeDrawer() } }
    }

    @ViewBuilder private func countdown(_ dl: TimeInterval, _ s: StayLidState, _ model: HeroModel) -> some View {
        HStack(spacing: 6) {
            Ticking(clock: clock) { now in
                let rem = max(0, dl - now.timeIntervalSince1970)
                Text(StayLidCore.formatRemaining(rem)).font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit()).foregroundColor(s.isPaused ? model.tone.ink : Pal.primary).fixedSize(horizontal: true, vertical: false).accessibility(label: Text(L("Time remaining", "剩余时间"))).accessibility(value: Text(Pal.spokenDuration(rem)))
            }
            Spacer(minLength: 4)
            if s.isOn {
                ForEach([(900.0, "+15m", L("Add 15 minutes", "增加 15 分钟")), (1800.0, "+30m", L("Add 30 minutes", "增加 30 分钟"))], id: \.0) { sec, lbl, a11y in
                    Button(action: { store.dispatch(.extendTimer(seconds: sec)) }) { Text(lbl).font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit()).frame(width: 48, height: 28) }.buttonStyle(Press(kind: .control, radius: 7)).accessibility(label: Text(a11y))
                }
            }
            Button(action: { store.dispatch(.cancelTimer) }) { Text(s.isOn ? L("Clear", "取消") : L("Cancel Timer", "取消定时")).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize(horizontal: true, vertical: false).foregroundColor(Pal.secondary).padding(.horizontal, 7).frame(height: 28) }.buttonStyle(Press(kind: .plain, radius: 7)).padding(.trailing, -4).help(s.isOn ? L("Cancel timer and keep StayLid on", "仅取消定时，StayLid 继续保持运行") : L("Cancel the timer", "取消定时")).accessibility(label: Text(L("Cancel Timer", "取消定时")))
        }.padding(.horizontal, 14).padding(.vertical, 12)
    }

    @ViewBuilder private func presets(_ s: StayLidState) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Array([(30, "30m"), (60, "1h"), (120, "2h"), (240, "4h"), (480, "8h")].enumerated()), id: \.offset) { idx, item in
                    let (mins, lbl) = item, key = "\(idx + 1)", spoken = mins < 60 ? L("\(mins) minutes", "\(mins) 分钟") : (mins == 60 ? L("1 hour", "1 小时") : L("\(mins / 60) hours", "\(mins / 60) 小时"))
                    Button(action: { if !store.state.isBusy { store.startTimer(duration: TimeInterval(mins * 60)); ui.closeDrawer() } }) { Text(lbl).font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit()).lineLimit(1).frame(maxWidth: .infinity).frame(height: 28) }
                        .buttonStyle(Press(kind: .control, radius: 7, dimsWhenDisabled: false)).disabled(s.isBusy).keyHint(key, ui.showKeyHints).help(L("Keep awake for \(spoken) (\(key))", "保持运行 \(spoken)（\(key)）")).accessibility(label: Text(spoken))
                }
            }
            HStack(spacing: 0) {
                if s.isOn && s.autoOffOnLidOpen {
                    Button(action: { store.dispatch(.setAutoOffOnLidOpen(false)) }) {
                        HStack(spacing: 5) {
                            Image(systemName: "laptopcomputer").font(.system(size: 10.5, weight: .medium))
                            Text(L("Until Lid Reopens", "单次合盖")).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).opacity(0.8)
                        }.foregroundColor(Pal.awake.ink).padding(.horizontal, 9).frame(height: 24).background(Capsule().fill(Pal.awake.fill.opacity(0.14)))
                    }.buttonStyle(PlainButtonStyle()).keyHint("O", ui.showKeyHints).help(L("One-shot active: stays awake while closed, then turns off when you reopen the lid (an active schedule or CLI task can keep StayLid on). Click to cancel (O).", "已开启单次合盖：合盖期间保持运行，再开盖时自动关闭（若有生效中的日程或命令行任务，则会继续保持运行）。点击取消（O）。")).accessibility(label: Text(L("Cancel Until Lid Reopens", "取消单次合盖")))
                } else if !s.isPaused {
                    Button(action: { if !store.state.isBusy { store.enableUntilLidOpens(); ui.closeDrawer() } }) {
                        HStack(spacing: 5) {
                            Image(systemName: "laptopcomputer").font(.system(size: 10.5, weight: .medium))
                            Text(L("Until Lid Reopens", "单次合盖")).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        }.foregroundColor(Pal.secondary).padding(.horizontal, 8).frame(height: 24)
                    }.buttonStyle(Press(kind: .plain, radius: 12, dimsWhenDisabled: false)).padding(.leading, -8).disabled(s.isBusy).keyHint("O", ui.showKeyHints)
                        .help(s.isOn ? L("Stays awake the next time you close the lid, then turns off automatically when you reopen it (an active schedule or CLI task can keep StayLid on) (O).", "本次合盖期间保持运行，等你下次再打开盖子时自动关闭（若有生效中的日程或命令行任务，则会继续保持运行）（O）。") : L("Turns StayLid on for your next lid close, then turns off automatically when you reopen it (an active schedule or CLI task can keep StayLid on) (O).", "开启并在下次合盖期间保持运行，再打开盖子时自动关闭（若有生效中的日程或命令行任务，则会继续保持运行）（O）。"))
                }
                Spacer(minLength: 6)
                Button(action: { ui.toggleDrawer() }) {
                    HStack(spacing: 4) {
                        Text(L("Custom", "自定义")).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.down").font(.system(size: 8.5, weight: .semibold)).rotationEffect(.degrees(ui.drawerOpen ? 180 : 0)).animation(Motion.layoutAnim, value: ui.drawerOpen).accessibility(hidden: true)
                    }.foregroundColor(ui.drawerOpen ? Pal.primary : Pal.secondary).padding(.horizontal, 8).frame(height: 24)
                }.buttonStyle(Press(kind: .plain, radius: 12)).padding(.trailing, -8).keyHint("T", ui.showKeyHints).help(L("Custom timer (T)", "自定义定时（T）")).accessibility(label: Text(L("Custom timer", "自定义定时"))).accessibility(value: Text(ui.drawerOpen ? L("Expanded", "已展开") : L("Collapsed", "已收起")))
            }.frame(height: 24)
        }.padding(12)
    }

    @ViewBuilder private func drawer(_ s: StayLidState) -> some View {
        VStack(spacing: 14) {
            Segmented(items: [(0, L("Duration", "按时长")), (1, L("Until Time", "到指定时刻"))], selection: ui.customMode, height: 26) { m in withAnimation(Motion.morphAnim) { ui.customMode = m } }
            if ui.customMode == 0 {
                Stepper3(dec: { ui.customMinutes = StayLidCore.stepCustomMinutes(ui.customMinutes, up: false, fine: NSEvent.modifierFlags.contains(.option)) }, inc: { ui.customMinutes = StayLidCore.stepCustomMinutes(ui.customMinutes, up: true, fine: NSEvent.modifierFlags.contains(.option)) }, canDec: ui.customMinutes > 1, canInc: ui.customMinutes < 1440, big: true, decA11y: L("Shorter", "缩短"), incA11y: L("Longer", "延长"), help: L("⌥-click: 1 minute", "按住 ⌥ 点按：1 分钟")) { durationReadout(ui.customMinutes) }.frame(height: 38)
            } else {
                Stepper3(dec: { guard store.surface?.commitFieldEditing() != false else { return }; ui.untilMinuteOfDay = StayLidCore.stepClockMinute(ui.untilMinuteOfDay, up: false, fine: NSEvent.modifierFlags.contains(.option)) }, inc: { guard store.surface?.commitFieldEditing() != false else { return }; ui.untilMinuteOfDay = StayLidCore.stepClockMinute(ui.untilMinuteOfDay, up: true, fine: NSEvent.modifierFlags.contains(.option)) }, canDec: true, canInc: true, big: true, decA11y: L("Earlier", "提前"), incA11y: L("Later", "推后"), help: L("⌥-click: 1 minute", "按住 ⌥ 点按：1 分钟")) { UntilTimeField(minuteOfDay: $ui.untilMinuteOfDay).frame(width: 146, height: 34) }.frame(height: 38)
            }
            HStack {
                Ticking(clock: clock) { Text(drawerSummary($0)).font(.system(size: 11).monospacedDigit()).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true) }
                Spacer(minLength: 6)
                let btn = Button(action: {
                    if ui.customMode == 0 { store.startTimer(duration: StayLidCore.clampedCustomDuration(hours: 0, minutes: ui.customMinutes)) }
                    else { guard store.surface?.commitFieldEditing() != false else { return }; store.startTimer(duration: 0, deadline: StayLidCore.deadlineForClockTime(hour: ui.untilMinuteOfDay / 60, minute: ui.untilMinuteOfDay % 60, now: Date())) }
                    ui.closeDrawer()
                }) { Text(s.isOn || s.isPaused ? L("Set Timer", "设定定时") : L("Start Timer", "定时开启")).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize(horizontal: true, vertical: false).padding(.horizontal, 14).frame(height: 28) }.buttonStyle(Press(kind: .primary)).disabled(s.isBusy).keyHint("↩", ui.showKeyHints && ui.customMode == 0)
                if ui.customMode == 0 { btn.keyboardShortcut(.defaultAction) } else { btn }
            }
        }.padding(.horizontal, 12).padding(.vertical, 14)
    }

    @ViewBuilder private func durationReadout(_ total: Int) -> some View {
        let h = total / 60, m = total % 60
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            if h > 0 { Text("\(h)").font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit()).foregroundColor(Pal.primary); Text(L("h", "小时")).font(.system(size: 13, weight: .medium)).foregroundColor(Pal.secondary).padding(.trailing, m > 0 ? 4 : 0) }
            if m > 0 || h == 0 { Text("\(m)").font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit()).foregroundColor(Pal.primary); Text(L("m", "分钟")).font(.system(size: 13, weight: .medium)).foregroundColor(Pal.secondary) }
        }.accessibilityElement(children: .ignore).accessibility(label: Text(L("Duration", "时长"))).accessibility(value: Text(Pal.spokenDuration(TimeInterval(total * 60)))).accessibilityAdjustableAction { ui.customMinutes = StayLidCore.stepCustomMinutes(ui.customMinutes, up: $0 == .increment) }
    }
    private func untilText(_ dl: TimeInterval, now: Date) -> String {
        let d = Date(timeIntervalSince1970: dl), cal = Calendar.current, days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 0, t = Pal.clockFmt.string(from: d)
        return days <= 0 ? L("Until \(t)", "至 \(t)") : (days == 1 ? L("Until tomorrow \(t)", "至 明天 \(t)") : L("Until \(t) in \(days) days", "至 \(days) 天后 \(t)"))
    }
    private func drawerSummary(_ now: Date) -> String {
        if ui.customMode == 0 { let end = now.addingTimeInterval(TimeInterval(max(1, min(1440, ui.customMinutes)) * 60)), t = Pal.clockFmt.string(from: end); return Calendar.current.isDate(end, inSameDayAs: now) ? L("Ends at \(t)", "将于 \(t) 关闭") : L("Ends tomorrow at \(t)", "将于明天 \(t) 关闭") }
        let end = StayLidCore.deadlineForClockTime(hour: ui.untilMinuteOfDay / 60, minute: ui.untilMinuteOfDay % 60, now: now), t = Pal.clockFmt.string(from: end)
        return L("\(Calendar.current.isDate(end, inSameDayAs: now) ? "Today" : "Tomorrow") \(t) (\(StayLidCore.formatCompactBadge(max(1, end.timeIntervalSince(now)))))", "\(Calendar.current.isDate(end, inSameDayAs: now) ? "今天" : "明天") \(t)（\(StayLidCore.formatCompactBadge(max(1, end.timeIntervalSince(now))))）")
    }
    private func batteryTooltip(_ b: BatteryReading) -> String {
        if b.onBattery { return b.minutesRemaining.map { L("\(Pal.spokenDuration(TimeInterval($0 * 60))) remaining", "剩余约 \(Pal.spokenDuration(TimeInterval($0 * 60)))") } ?? L("Estimating…", "正在估算…") }
        if b.isCharging { return b.minutesRemaining.map { L("Charging — full in \(Pal.spokenDuration(TimeInterval($0 * 60)))", "正在充电 — 约 \(Pal.spokenDuration(TimeInterval($0 * 60)))充满") } ?? L("Charging", "正在充电") }
        return L("On power adapter", "已接电源")
    }
    private func thermalTooltip(_ s: StayLidState) -> String {
        let name = s.thermal == .critical ? L("Critical", "过热") : (s.thermal == .serious ? L("Serious", "较热") : L("Fair", "偏热"))
        return s.thermalGuardEnabled ? L("Thermal pressure: \(name). StayLid pauses at Critical.", "系统温度：\(name)。达到「过热」时 StayLid 会暂停。") : L("Thermal pressure: \(name). Overheat Pause is off.", "系统温度：\(name)。过热暂停已关闭。")
    }
    private func lastSessionLine(_ ls: LastSessionSummary) -> String {
        let dur = StayLidCore.formatCompactBadge(ls.durationSeconds)
        let at = Pal.clockFmt.string(from: Date(timeIntervalSince1970: ls.endedAt))
        let why: String = { switch ls.reason {
        case .user: return L("turned off", "手动关闭")
        case .timer: return L("timer ended", "定时结束")
        case .lidOpened: return L("lid opened", "开盖关闭")
        case .batteryPaused: return L("low-battery pause", "低电量暂停")
        case .batteryOff: return L("low-battery off", "低电量关闭")
        case .thermalPaused: return L("overheat pause", "过热暂停")
        case .thermalOff: return L("overheat off", "过热关闭")
        case .scheduleEnded: return L("schedule ended", "日程结束")
        case .cliFinished: return L("CLI task finished", "命令行任务结束")
        case .wakeHoldEnded: return L("scheduled wake ended", "定时唤醒结束")
        case .external: return L("changed externally", "外部恢复休眠")
        } }()
        return L("Last \(dur), \(why) at \(at)", "上次 \(dur)，\(at) \(why)")
    }
}

private struct SettingsCalloutLink: View {
    let icon: String?, text: String, actionLabel: String, tint: Color, fill: Color, hoverFill: Color, border: Color?, hoverBorder: Color?, height: CGFloat, radius: CGFloat, helpText: String, a11yLabel: String, action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: icon == nil ? 5 : 6) {
                if let icon = icon {
                    Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).foregroundColor(tint)
                }
                Text(text).font(.system(size: 11, weight: icon == nil ? .regular : .medium)).foregroundColor(tint).lineLimit(1)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    Text(actionLabel).font(.system(size: 11, weight: icon == nil ? .medium : .semibold))
                    Image(systemName: "arrow.up.right").font(.system(size: icon == nil ? 8.5 : 9, weight: icon == nil ? .semibold : .bold))
                }.foregroundColor(tint)
            }
            .padding(.horizontal, 9).frame(height: height)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hovered ? hoverFill : fill))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder((hovered ? hoverBorder : border) ?? .clear, lineWidth: (border == nil && hoverBorder == nil) ? 0 : 0.75))
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .animation(Motion.reduce ? nil : .easeOut(duration: 0.12), value: hovered)
        }
        .buttonStyle(Press(kind: .bare, hoverBind: $hovered))
        .help(helpText)
        .accessibility(label: Text(a11yLabel))
    }
}

struct SettingsPage: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI
    @State private var shortcutError: String? = nil
    private func fmtMinute(_ m: Int) -> String { let v = ((m % 1440) + 1440) % 1440; return String(format: "%02d:%02d", v / 60, v % 60) }
    private func scheduleStepper(_ label: String, minute: Int, decA11y: String, incA11y: String, setMinute: @escaping (inout DailySchedule, Int) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11.5)).foregroundColor(Pal.secondary)
            Stepper3(
                dec: { var n = store.state.schedule; setMinute(&n, StayLidCore.stepClockMinute(minute, up: false, fine: NSEvent.modifierFlags.contains(.option))); store.updateSchedule(n) },
                inc: { var n = store.state.schedule; setMinute(&n, StayLidCore.stepClockMinute(minute, up: true, fine: NSEvent.modifierFlags.contains(.option))); store.updateSchedule(n) },
                canDec: true, canInc: true, big: false, decA11y: decA11y, incA11y: incA11y, help: L("⌥-click: 1 min", "按住 ⌥ 点按：1 分钟")
            ) {
                Text(fmtMinute(minute)).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundColor(Pal.primary).frame(width: 40)
            }
        }
    }
    var body: some View {
        let s = store.state, ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0", th = s.batteryThreshold
        let batSub = th == 0 ? L("Never pauses for battery", "不会因电量暂停") : (s.isAcOnly ? L("Pauses when unplugged", "拔掉电源即暂停") : L("Resumes at \(s.batteryResumePercent)% or on AC", "≥\(s.batteryResumePercent)% 或接电后恢复"))
        let presets = [(0, L("Off", "关")), (10, "10%"), (20, "20%"), (30, "30%"), (StayLidState.acOnlyThreshold, L("AC Only", "仅插电"))]
        let dayPresets = [(DailySchedule.maskEveryDay, L("Daily", "每天")), (DailySchedule.maskWeekdays, L("Weekdays", "工作日")), (DailySchedule.maskWeekends, L("Weekends", "周末"))]
        let dayButtons: [(Int, String, String)] = [
            (1, L("Mo", "一"), L("Monday", "星期一")), (2, L("Tu", "二"), L("Tuesday", "星期二")),
            (3, L("We", "三"), L("Wednesday", "星期三")), (4, L("Th", "四"), L("Thursday", "星期四")),
            (5, L("Fr", "五"), L("Friday", "星期五")), (6, L("Sa", "六"), L("Saturday", "星期六")),
            (0, L("Su", "日"), L("Sunday", "星期日"))
        ]
        let tabs: [(SettingsTab, String)] = [
            (.power, L("Power", "电源与屏幕")),
            (.automation, L("Automation", "自动化")),
            (.general, L("General", "通用"))
        ]
        VStack(alignment: .leading, spacing: 10) {
            PageHeader(title: L("Settings", "设置"), showHints: ui.showKeyHints) { ui.nav(.home, forward: false) }
            Segmented(items: tabs, selection: ui.settingsTab, height: 26) { ui.selectSettingsTab($0) }
                .padding(.horizontal, 12)
            ZStack(alignment: .top) {
                switch ui.settingsTab {
                case .power:
                Card {
                    Row(symbol: s.isAcOnly ? "bolt.fill" : "battery.25", tone: Pal.battery, on: th > 0, title: L("Low-Battery Pause", "低电量暂停"), subtitle: batSub, divider: false) {
                        Stepper3(dec: { let d = NSEvent.modifierFlags.contains(.option) ? 1 : 5; store.dispatch(.setBatteryThreshold(th == StayLidState.acOnlyThreshold ? 80 : (th <= d ? 0 : th - d))) },
                                 inc: { let d = NSEvent.modifierFlags.contains(.option) ? 1 : 5; store.dispatch(.setBatteryThreshold(th >= 80 ? StayLidState.acOnlyThreshold : min(80, th == 0 ? d : th + d))) },
                                 canDec: th > 0, canInc: th < StayLidState.acOnlyThreshold, big: false, decA11y: L("Decrease threshold", "降低阈值"), incA11y: L("Increase threshold", "提高阈值"), help: L("⌥-click: 1%", "按住 ⌥ 点按：1%")) {
                            Text(th == 0 ? L("Off", "关") : (s.isAcOnly ? L("AC", "插电") : "\(th)%")).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundColor(Pal.primary).frame(width: 36)
                        }
                    }
                    Segmented(items: presets, selection: presets.contains(where: { $0.0 == th }) ? th : nil, height: 24) { store.dispatch(.setBatteryThreshold($0)) }.padding(.leading, 10).padding(.trailing, 12).padding(.bottom, 8)
                    Rectangle().fill(Pal.hairline).frame(height: 1).padding(.leading, 44)
                    Toggle(L("Overheat Pause", "过热暂停"), isOn: Binding(get: { s.thermalGuardEnabled }, set: { store.dispatch(.setThermalGuard($0)) }))
                        .toggleStyle(RowSwitch(symbol: "thermometer", title: L("Overheat Pause", "过热暂停"), tone: Pal.thermal))
                        .help(L("Pauses StayLid at Critical thermal pressure and resumes automatically once it drops to Fair or lower.", "系统温度达到「过热」时暂停 StayLid，降到「偏热」或更低后自动恢复。"))
                    VStack(spacing: 0) {
                        let notifDenied = store.notificationAuthState == .denied && s.unplugReminderEnabled
                        Toggle(L("Unplug Reminder", "拔电防忘提醒"), isOn: Binding(get: { s.unplugReminderEnabled }, set: { on in
                            withAnimation(Motion.layoutAnim) { store.dispatch(.setUnplugReminder(on)) }
                            if on { store.requestNotificationAuthIfNeeded() }
                        }))
                            .toggleStyle(RowSwitch(symbol: "bell.badge", title: L("Unplug Reminder", "拔电防忘提醒"), tone: Pal.battery, divider: !notifDenied))
                            .zIndex(1)
                            .help(L("Sends a notification with a one-click Turn Off action if you unplug power while StayLid is active (not needed in AC Only mode).", "StayLid 运行期间拔掉电源线时，发送带「关闭 StayLid」快捷按钮的通知，避免装包忘关。"))
                        if notifDenied {
                            VStack(spacing: 0) {
                                SettingsCalloutLink(
                                    icon: "exclamationmark.triangle.fill", text: L("Notifications off", "系统通知已关闭"), actionLabel: L("Enable", "前往开启"),
                                    tint: Pal.battery.ink, fill: Pal.battery.fill.opacity(0.13), hoverFill: Pal.battery.fill.opacity(0.21), border: Pal.battery.fill.opacity(0.22), hoverBorder: Pal.battery.fill.opacity(0.34),
                                    height: 28, radius: 7,
                                    helpText: L("Open macOS Notification Settings to allow StayLid alerts.", "打开 macOS「系统设置 → 通知」以允许 StayLid 发送提醒。"),
                                    a11yLabel: L("Notifications off. Open macOS Notification Settings", "系统通知已关闭，点击打开 macOS 通知设置"),
                                    action: { store.openNotificationSettings() }
                                )
                                .padding(.leading, 44).padding(.trailing, 12).padding(.top, -1).padding(.bottom, 8)
                                Rectangle().fill(Pal.hairline).frame(height: 1).padding(.leading, 44)
                            }.transition(Motion.drawerSlide)
                        }
                    }
                    if ScreenLocker.available {
                        Toggle(L("Lock on Lid Close", "合盖立即锁屏"), isOn: Binding(get: { s.lockOnLidClose }, set: { store.dispatch(.setLockOnLidClose($0)) }))
                            .toggleStyle(RowSwitch(symbol: "lock.fill", title: L("Lock on Lid Close", "合盖立即锁屏"), tone: Pal.awake, subtitle: s.lockOnLidClose ? L("Locks immediately when lid closes", "合盖瞬间立刻锁屏") : L("Follows macOS Lock Screen timer", "按系统设置自动锁屏"), divider: true))
                            .help(L("Immediately locks your Mac when you close the lid while StayLid is active. Background tasks keep running.", "开启 StayLid 期间合上盖子立刻锁屏，后台任务不受影响。"))
                    }
                    VStack(spacing: 0) {
                        Toggle(L("Keep Display Awake", "开盖时保持屏幕常亮"), isOn: Binding(get: { s.keepDisplayAwakeWhileOpen }, set: { on in
                            withAnimation(Motion.layoutAnim) { store.dispatch(.setKeepDisplayAwakeWhileOpen(on)) }
                        }))
                            .toggleStyle(RowSwitch(
                                symbol: "sun.max.fill",
                                title: L("Keep Display Awake", "开盖时保持屏幕常亮"),
                                tone: Pal.awake,
                                subtitle: s.keepDisplayAwakeWhileOpen
                                    ? L("Stays on while open; off on lid close", "开盖不自动熄屏，合盖后正常熄屏")
                                    : L("Idle display follows macOS; tasks stay on", "闲置按系统息屏，后台任务不中断"),
                                divider: false
                            ))
                            .zIndex(1)
                            .help(L("By default, StayLid prevents system sleep while letting macOS turn off the display after idle. Turn this on to keep the display awake while the lid is open (paused when closed or using Turn Off Screen Now).", "默认情况下 StayLid 仅阻止整机休眠，闲置后屏幕仍按 macOS 设置自动熄灭且后台任务继续运行。开启后，开盖期间屏幕也不会自动熄灭（合盖或主动熄屏时自动暂停）。"))
                        if !s.keepDisplayAwakeWhileOpen {
                            SettingsCalloutLink(
                                icon: nil, text: L("Adjust idle display timer", "调整系统闲置息屏时间"), actionLabel: L("Lock Screen", "锁定屏幕"),
                                tint: Pal.secondary, fill: Pal.control.opacity(0.65), hoverFill: Pal.control, border: nil, hoverBorder: nil,
                                height: 24, radius: 6,
                                helpText: L("Open macOS Lock Screen settings to change when the display turns off while idle.", "打开 macOS「系统设置 → 锁定屏幕」以调整闲置关闭显示器的等待时间。"),
                                a11yLabel: L("Adjust idle display timer in macOS Lock Screen settings", "打开 macOS 锁定屏幕设置以调整闲置息屏时间"),
                                action: { store.openLockScreenSettings() }
                            )
                            .padding(.leading, 44).padding(.trailing, 12).padding(.top, -2).padding(.bottom, 8)
                            .transition(Motion.drawerSlide)
                        }
                    }
                }.padding(.horizontal, 12).padding(.bottom, 10)
                    .measureSettingsTabHeight(.power)
                    .transition(.opacity)
                case .automation:
                VStack(spacing: 10) {
                    Card(title: L("Daily Schedule", "每日定时日程")) {
                        VStack(spacing: 0) {
                            Toggle(L("Daily Schedule", "每日定时日程"), isOn: Binding(get: { s.schedule.enabled }, set: { var next = s.schedule; next.enabled = $0; withAnimation(Motion.layoutAnim) { store.updateSchedule(next) } }))
                                .toggleStyle(RowSwitch(symbol: "calendar.badge.clock", title: L("Daily Schedule", "每日定时日程"), tone: Pal.awake, subtitle: s.schedule.enabled ? "\(fmtMinute(s.schedule.startMinute)) – \(fmtMinute(s.schedule.endMinute))" : L("Auto on/off on a daily window", "按固定时间段自动开启与关闭"), divider: false))
                                .zIndex(1)
                                .help(L("Automatically turn StayLid on and off on a daily, weekday, weekend, or custom weekly schedule.", "按每天、工作日、周末或自定义星期几的固定时间段自动开启与关闭 StayLid。"))
                            if s.schedule.enabled {
                                VStack(spacing: 8) {
                                    Rectangle().fill(Pal.hairline).frame(height: 0.5).padding(.leading, 44)
                                    HStack(spacing: 8) {
                                        scheduleStepper(L("Start", "开始"), minute: s.schedule.startMinute, decA11y: L("Earlier start", "提前开始"), incA11y: L("Later start", "推后开始")) { $0.startMinute = $1 }
                                        Spacer(minLength: 4)
                                        scheduleStepper(L("End", "结束"), minute: s.schedule.endMinute, decA11y: L("Earlier end", "提前结束"), incA11y: L("Later end", "推后结束")) { $0.endMinute = $1 }
                                    }.padding(.top, 2).padding(.horizontal, 12)
                                    Segmented(items: dayPresets, selection: dayPresets.contains(where: { $0.0 == s.schedule.clampedMask }) ? s.schedule.clampedMask : nil, height: 24) { mask in
                                        var n = s.schedule; n.weekdayMask = mask; store.updateSchedule(n)
                                    }.padding(.horizontal, 12)
                                    HStack(spacing: 4) {
                                        ForEach(dayButtons, id: \.0) { bit, lbl, a11y in
                                            let on = (s.schedule.clampedMask & (1 << bit)) != 0
                                            Button(action: {
                                                let toggled = s.schedule.clampedMask ^ (1 << bit)
                                                guard toggled != 0 else { return }
                                                var n = s.schedule; n.weekdayMask = toggled; store.updateSchedule(n)
                                            }) {
                                                Text(lbl).font(.system(size: 11, weight: on ? .semibold : .medium))
                                                    .foregroundColor(on ? .white : Pal.secondary)
                                                    .frame(maxWidth: .infinity).frame(height: 24)
                                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Pal.cta : Pal.control))
                                                    .contentShape(Rectangle())
                                            }.buttonStyle(PlainButtonStyle()).animation(Motion.knobSpring, value: on)
                                                .disabled(s.schedule.clampedMask == (1 << bit))
                                                .accessibility(label: Text(a11y)).accessibility(addTraits: on ? .isSelected : [])
                                        }
                                    }.padding(.horizontal, 12)
                                    Toggle(L("Only While Plugged In", "仅插电时生效"), isOn: Binding(get: { s.schedule.acOnly }, set: { var n = s.schedule; n.acOnly = $0; store.updateSchedule(n) }))
                                        .toggleStyle(RowSwitch(symbol: "bolt.fill", title: L("Only While Plugged In", "仅插电时生效"), divider: false))
                                }.transition(Motion.drawerSlide)
                            }
                        }
                    }.padding(.horizontal, 12).atomicMotion()

                    Card(title: L("Scheduled Wake", "定时唤醒")) {
                        VStack(spacing: 0) {
                            let helperStatus = store.wakeHelperStatus
                            let helperVerified: Bool = { if case .verified = helperStatus { return true }; return false }()
                            let helperInstalledDigest: String? = { if case .verified(let d) = helperStatus { return d }; return nil }()
                            let ruleMode2Digest: String? = { if case .pmsetPlusWake(let d) = store.ruleState { return d }; return nil }()
                            let ruleMode2On = ruleMode2Digest != nil
                            let ruleDigestOutdated = ruleMode2Digest != nil && helperInstalledDigest != nil && ruleMode2Digest != helperInstalledDigest
                            let helperSub: String = {
                                switch helperStatus {
                                case .verified:
                                    if ruleDigestOutdated {
                                        return L("Needs a quick update for this version", "需要更新以匹配当前版本")
                                    }
                                    if s.allowScheduledWakeOnBattery && !s.isAcOnly {
                                        let floor = max(s.batteryThreshold, s.scheduledWakeMinBattery)
                                        return L("Ready (AC, or battery above \(floor)%)", "已就绪（插电或电量高于 \(floor)% 时保活）")
                                    }
                                    return L("Ready (keeps awake on AC by default)", "已就绪（默认仅在插电时唤醒后保活）")
                                case .missing: return L("Not installed yet — needed for scheduled wakes", "尚未安装（定时唤醒需要）")
                                case .outdated: return L("Update available for this version", "有适用于当前版本的更新")
                                case .unsafePermissions: return L("Needs reinstall to restore permissions", "权限异常，需要重新安装")
                                case .unavailableInBuild: return L("Not included in this dev build", "开发构建未内置此组件")
                                }
                            }()
                            let showMode2Row = helperStatus != .unavailableInBuild || ruleMode2On
                            let showBatteryLimits = s.allowScheduledWakeOnBattery && !s.isAcOnly
                            Row(symbol: "alarm", tone: Pal.awake, on: helperVerified, title: L("Wake Component", "定时唤醒组件"), subtitle: helperSub, divider: true) {
                                if helperVerified && !ruleDigestOutdated {
                                    Text(L("Ready", "已就绪"))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(Pal.awake.ink)
                                        .padding(.horizontal, 9).frame(height: 22)
                                        .background(Capsule().fill(Pal.awake.ink.opacity(0.14)))
                                } else if helperStatus != .unavailableInBuild {
                                    let btnLabel: String = {
                                        switch helperStatus {
                                        case .missing: return L("Install", "安装")
                                        case .outdated, .verified: return L("Update", "更新")
                                        case .unsafePermissions: return L("Reinstall", "重装")
                                        case .unavailableInBuild: return L("Install", "安装")
                                        }
                                    }()
                                    Button(action: { _ = store.installOrUpdateWakeHelper(passwordlessWake: nil) }) {
                                        Text(btnLabel).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 10).frame(height: 22)
                                    }.buttonStyle(Press(kind: .chip, radius: 11)).disabled(!store.canRunPrivilegedOp)
                                }
                            }.zIndex(1).help(L("Root-owned helper at \(WakeHelperShared.helperInstallPath) for hardware wake-or-power-on events (+2m to +30d, up to 8 active per account).", "位于 \(WakeHelperShared.helperInstallPath) 的归 root 所有的助手，用于定时唤醒或开机事件（提前 2 分钟至 30 天，单账户最多 8 条活跃预约）。"))
                            if showMode2Row {
                                Toggle(L("Skip Password for Wakes", "预约定时唤醒免输密码"), isOn: Binding(
                                    get: { ruleMode2On },
                                    set: { nextVal in store.setPasswordlessWake(nextVal) }
                                ))
                                    .toggleStyle(RowSwitch(
                                        symbol: "cpu",
                                        title: L("Skip Password for Wakes", "预约定时唤醒免输密码"),
                                        tone: Pal.awake,
                                        subtitle: ruleMode2On
                                            ? L("Any app under this account can schedule or cancel wake or power-on (2m–30d, up to 8)", "当前账户下任何程序均可免密预约或取消唤醒或开机（2 分钟至 30 天，最多 8 条）")
                                            : L("Off: asks for your admin password each time a wake is scheduled", "关闭时：每次预约定时唤醒都会请你输入密码确认"),
                                        subtitleLineLimit: nil,
                                        busy: store.privilegedOpInProgress,
                                        divider: true
                                    ))
                                    .disabled(!store.canRunPrivilegedOp || helperStatus == .unavailableInBuild)
                                    .help(L("When enabled, your sudoers file pins the Wake Helper by SHA-256 so any program running under this account can schedule and cancel StayLid wake-or-power-on events (+2m to +30d, max 8 active) without a password prompt. Off keeps your sudoers rule limited to pmset disablesleep 0/1.", "开启后，免密规则按 SHA-256 绑定唤醒 Helper，当前账户下运行的任何程序（不仅限 StayLid）均可免密预约或取消 StayLid 唤醒或开机事件（+2 分钟至 30 天，最多 8 条）。关闭则保持免密规则仅限 pmset disablesleep 0/1。"))
                            }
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
                                .help(WakePowerCopy.helpText(for: s, passwordlessWakeOn: ruleMode2On))
                            if showBatteryLimits {
                                WakeBatteryLimitsWell(
                                    state: s,
                                    onSelectBattery: { store.setScheduledWakeMinBattery($0) },
                                    onSelectThermal: { store.setScheduledWakeStopOnSeriousThermal($0) }
                                )
                                .transition(Motion.drawerSlide)
                            }
                        }
                        .animation(Motion.layoutAnim, value: s.allowScheduledWakeOnBattery && !s.isAcOnly)
                    }.padding(.horizontal, 12).atomicMotion()

                    Card(title: L("CLI & URL Automation", "命令行与 URL 自动化")) {
                        VStack(spacing: 0) {
                            let cliState = store.cliInstallState
                            let isInstalledCLI = cliState.isInstalled
                            let isManagedCLI = cliState.isManaged
                            let isUserLocalCLI = cliState.path == CLIInstaller.userLocalPath
                            let cliDisplayPath = cliState.path.map { $0.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~") }
                            Row(symbol: "terminal", tone: Pal.awake, on: isInstalledCLI, title: L("staylid CLI", "staylid 命令行"), subtitle: cliDisplayPath ?? L("Terminal: staylid run -- <cmd>", "终端运行 staylid run -- <命令>"), divider: !isInstalledCLI) {
                                if cliState.isExternal {
                                    Text(L("Installed", "已安装"))
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(Pal.awake.ink)
                                        .padding(.horizontal, 9).frame(height: 22)
                                        .background(Capsule().fill(Pal.awake.ink.opacity(0.14)))
                                        .help(L("Detected an existing staylid CLI at \(cliDisplayPath ?? ""). Manage it where it was installed (for example, Homebrew).", "检测到已安装的 staylid 命令行（\(cliDisplayPath ?? "")），请通过原安装方式（如 Homebrew 或手动路径）管理。"))
                                } else {
                                    Button(action: { if isManagedCLI { withAnimation(Motion.layoutAnim) { store.uninstallCLI() } } else { store.installCLI() } }) {
                                        Text(isManagedCLI ? L("Remove", "移除") : L("Install", "安装")).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 10).frame(height: 22)
                                    }.buttonStyle(Press(kind: .chip, radius: 11)).disabled(!store.cliStateLoaded || store.cliBusy)
                                }
                            }.zIndex(1).help(L("Install the staylid CLI to run 'staylid run -- <cmd>', 'staylid watch <pid>', or 'staylid on/off/dim' from Terminal.", "安装 staylid 命令行后，可在终端运行 staylid run -- <命令>、watch 或 on/off/dim。"))
                            if isInstalledCLI {
                                let lingerPresets = [(0, L("Off", "关")), (30, "30s"), (60, "60s"), (120, "2m")]
                                VStack(alignment: .leading, spacing: 5) {
                                    CopyPill(display: "staylid run -- <cmd>", payload: "staylid run -- ", copyHelp: L("Copy 'staylid run -- '", "复制命令前缀"), a11y: L("Copy CLI command prefix", "复制命令行前缀"))
                                        .padding(.leading, 44).padding(.trailing, 12).padding(.top, -2)
                                    CopyPill(display: L("AI Agent Prompt", "AI Agent 提示词"), payload: CLIInstaller.agentPrompt, copyHelp: L("Copy AI Agent prompt", "复制 AI Agent 提示词"), a11y: L("Copy AI Agent prompt", "复制 AI Agent 提示词"), monospaced: false)
                                        .padding(.leading, 44).padding(.trailing, 12)
                                    HStack(spacing: 8) {
                                        Text(L("CLI Cooldown", "命令行缓冲")).font(.system(size: 11.5)).foregroundColor(Pal.secondary)
                                        Spacer(minLength: 4)
                                        Segmented(items: lingerPresets, selection: lingerPresets.contains(where: { $0.0 == store.cliDefaultLingerSeconds }) ? store.cliDefaultLingerSeconds : nil, height: 22) {
                                            store.cliDefaultLingerSeconds = $0
                                        }.frame(width: 164)
                                    }.padding(.leading, 44).padding(.trailing, 12).padding(.top, 2)
                                        .help(L("Brief grace period after a clean CLI lease exits so back-to-back commands stay awake without toggling sleep.", "命令行租约正常结束后短暂保持唤醒，避免连续命令间隙意外休眠。"))
                                    if isUserLocalCLI {
                                        Text(#"export PATH="$HOME/.local/bin:$PATH""#)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(Pal.secondary)
                                            .padding(.leading, 44).padding(.trailing, 12)
                                    }
                                    Rectangle().fill(Pal.hairline).frame(height: 1).padding(.leading, 44).padding(.top, 3)
                                }.transition(Motion.drawerSlide)
                            }
                        }
                        VStack(spacing: 0) {
                            Toggle(L("URL Automation", "URL 自动化"), isOn: Binding(get: { store.urlAutomationEnabled }, set: { v in withAnimation(Motion.layoutAnim) { store.urlAutomationEnabled = v } }))
                                .toggleStyle(RowSwitch(symbol: "link", title: L("URL Automation", "URL 自动化"), tone: Pal.awake, divider: false))
                                .zIndex(1)
                                .help(L("Lets Shortcuts, scripts, other apps and web links control StayLid with staylid:// links (on, off, toggle, timer, dim, until-open). Safety prompts still appear. Off by default.", "允许快捷指令、脚本、其他应用和网页链接通过 staylid:// 链接（on、off、toggle、timer、dim、until-open）控制 StayLid；安全提示仍会出现。默认关闭。"))
                            if store.urlAutomationEnabled {
                                CopyPill(display: "staylid://on?minutes=60", payload: "staylid://on?minutes=60", copyHelp: L("Copy Example URL", "复制示例链接"), a11y: L("Copy example URL", "复制示例链接"))
                                    .padding(.leading, 44).padding(.trailing, 12).padding(.top, -2).padding(.bottom, 8).transition(Motion.drawerSlide)
                            }
                        }
                    }.padding(.horizontal, 12).padding(.bottom, 10).atomicMotion()
                }
                .measureSettingsTabHeight(.automation)
                .transition(.opacity)
                case .general:
                VStack(spacing: 10) {
                    Card {
                        Row(symbol: "command", title: L("Global Shortcut", "全局快捷键"), subtitle: shortcutError, subtitleColor: Pal.danger) { ShortcutRecorder(store: store, ui: ui, errorText: $shortcutError) }
                        Toggle(L("Countdown in Menu Bar", "菜单栏显示倒计时"), isOn: $store.showBadgeInMenuBar).toggleStyle(RowSwitch(symbol: "menubar.rectangle", title: L("Countdown in Menu Bar", "菜单栏显示倒计时")))
                        if #available(macOS 13.0, *) {
                            Toggle(L("Launch at Login", "开机自动启动"), isOn: Binding(get: { store.loginItemStatus == 1 }, set: { _ in store.toggleLoginItem() }))
                                .toggleStyle(RowSwitch(symbol: "person.crop.circle", title: L("Launch at Login", "开机自动启动"), badge: store.loginItemStatus == 2 ? L("Needs Approval", "待允许") : nil, busy: store.loginItemBusy)).disabled(store.loginItemBusy)
                                .animation(Motion.hintFade, value: store.loginItemStatus)
                                .help(store.loginItemStatus == 2 ? L("Click to allow StayLid in System Settings → General → Login Items.", "点按后在「系统设置 → 通用 → 登录项」中允许 StayLid。") : "")
                        } else {
                            Row(symbol: "person.crop.circle", title: L("Launch at Login", "开机自动启动"), subtitle: L("Add StayLid in Users & Groups → Login Items", "请在「用户与群组 → 登录项」中添加 StayLid")) {
                                Button(action: { store.surface?.dismiss(animated: false); NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/PreferencePanes/Accounts.prefPane")) }) {
                                    Text(L("Open", "打开")).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 10).frame(height: 22)
                                }.buttonStyle(Press(kind: .chip, radius: 11)).help(L("Open Users & Groups in System Preferences", "打开系统偏好设置中的「用户与群组」"))
                            }
                        }
                        Row(symbol: "circle.lefthalf.fill", title: L("Appearance", "外观")) { Segmented(items: [(AppAppearance.system, L("Auto", "自动")), (.light, L("Light", "浅色")), (.dark, L("Dark", "深色"))], selection: store.appearance, height: 24) { v in withAnimation(Motion.toneCross) { store.setAppearance(v) } }.frame(width: 152) }
                        Row(symbol: "globe", title: L("Language", "语言"), divider: false) { Segmented(items: [(AppLanguage.system, L("Auto", "自动")), (.en, "EN"), (.zh, "中文")], selection: store.language, height: 24) { store.setLanguage($0) }.frame(width: 152) }
                    }.padding(.horizontal, 12).atomicMotion()

                    Card {
                        Button(action: { store.openOnboarding() }) { Row(symbol: "book", title: L("Setup Guide", "使用向导")) { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.tertiary).accessibility(hidden: true) } }.buttonStyle(Press(kind: .plain, radius: 0))
                        Button(action: { ui.nav(.about, forward: true) }) { Row(symbol: "info", title: L("About StayLid", "关于 StayLid")) { Text(ver).font(.system(size: 12).monospacedDigit()).foregroundColor(Pal.secondary); Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.tertiary).accessibility(hidden: true) } }.buttonStyle(Press(kind: .plain, radius: 0))
                        Button(action: { store.uninstallApp() }) { Row(symbol: "trash", tone: Pal.dangerTone, on: true, title: L("Uninstall StayLid…", "卸载 StayLid…"), titleColor: Pal.danger, divider: false) { EmptyView() } }.buttonStyle(Press(kind: .danger, radius: 0)).disabled(store.loginItemBusy || store.privilegedOpInProgress)
                    }.padding(.horizontal, 12).padding(.bottom, 10).atomicMotion()
                }
                .measureSettingsTabHeight(.general)
                .transition(.opacity)
                }
            }
        }
        .coordinateSpace(name: "settingsPage")
        .onAppear { store.refreshLoginStatusAsync(); store.refreshCLIInstallState(); store.refreshNotificationAuthStatus(); store.refreshWakeHelperAndRuleStatus() }
        .onChange(of: ui.settingsTab) { _ in shortcutError = nil }
        .onChange(of: shortcutError) { if let t = $0 { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: t]) } }
    }
}

struct AboutPage: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI
    private func link(_ symbol: String, tone: Tone? = nil, _ title: String, divider: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: { store.surface?.dismiss(animated: false); action() }) {
            Row(symbol: symbol, tone: tone, on: tone != nil, title: title, divider: divider) {
                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.tertiary).accessibility(hidden: true)
            }
        }.buttonStyle(Press(kind: .plain, radius: 0))
    }
    var body: some View {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0"
        VStack(spacing: 0) {
            PageHeader(title: L("About", "关于"), showHints: ui.showKeyHints) { ui.nav(.settings, forward: false) }.padding(.horizontal, -12)
            Image(nsImage: Assets.appIcon).resizable().interpolation(.high).frame(width: 76, height: 76)
                .shadow(color: Color.black.opacity(0.14), radius: 6, y: 2).padding(.top, 6).accessibility(hidden: true)
            Text("StayLid").font(.system(size: 20, weight: .semibold)).foregroundColor(Pal.primary).padding(.top, 8)
            Text(L("Version \(ver)", "版本 \(ver)")).font(.system(size: 11).monospacedDigit()).foregroundColor(Pal.secondary).padding(.top, 2)
            Text(L("Keeps your MacBook awake with the lid closed,\nand the built-in display off.", "MacBook 合盖后保持运行，\n同时关闭内建屏幕。"))
                .font(.system(size: 12)).foregroundColor(Pal.secondary).multilineTextAlignment(.center).lineSpacing(2)
                .frame(maxWidth: 300).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            Card {
                Button(action: { store.openOnboarding() }) { Row(symbol: "book", title: L("Setup Guide", "使用向导")) { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.tertiary).accessibility(hidden: true) } }.buttonStyle(Press(kind: .plain, radius: 0))
                link("arrow.down.circle", L("Releases & Updates", "版本与更新")) { if let u = URL(string: AppStore.releasesURL) { NSWorkspace.shared.open(u) } }
                link("checkmark.seal.fill", tone: Pal.awake, L("Model-Checked Core", "核心逻辑已模型检验")) { if let u = URL(string: AppStore.verificationURL) { NSWorkspace.shared.open(u) } }
                    .help(L("Automated tests and a state-space search of the decision core. Strong evidence, not a mathematical proof.", "核心决策逻辑经过自动化测试和状态空间搜索；是有力证据，不是数学证明。"))
                link("doc.text.magnifyingglass", L("Show Log in Finder", "在访达中显示日志"), divider: false) { Log.flush(); NSWorkspace.shared.activateFileViewerSelecting([Log.url]) }
            }.padding(.top, 16)
            Text("MIT License  © 2026 H4Ha").font(.system(size: 11)).foregroundColor(Pal.tertiary).padding(.top, 12)
        }.padding(.horizontal, 12).padding(.bottom, 14)
    }
}


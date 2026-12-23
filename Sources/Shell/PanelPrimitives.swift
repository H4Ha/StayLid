// MARK: - Design System

struct Tone { let fill, ink, onFill, glow: Color; let glowR, glowY: CGFloat; let lightDiscRim: Bool }

enum Pal {
    static let panelWidth: CGFloat = 336, windowRadius: CGFloat = 14, tileRadius: CGFloat = 12, ctrlRadius: CGFloat = 8, menuGap: CGFloat = 6, edgeMargin: CGFloat = 8
    static var highContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    static func dynNS(_ l: NSColor, _ d: NSColor) -> NSColor { NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l } }
    static func dyn(_ l: NSColor, _ d: NSColor) -> Color { Color(dynNS(l, d)) }
    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a) }
    static let tile = dyn(NSColor.white.withAlphaComponent(0.55), NSColor.white.withAlphaComponent(0.07))
    static var tileRim: Color { dyn(NSColor.black.withAlphaComponent(highContrast ? 0.25 : 0.065), NSColor.white.withAlphaComponent(highContrast ? 0.25 : 0.07)) }
    static let tileLift = dyn(NSColor.black.withAlphaComponent(0.04), .clear), tileSheenTop = dyn(.clear, NSColor.white.withAlphaComponent(0.06))
    static let chip = dyn(NSColor.white.withAlphaComponent(0.60), NSColor.white.withAlphaComponent(0.09)), chipHover = dyn(NSColor.white.withAlphaComponent(0.85), NSColor.white.withAlphaComponent(0.13)), chipRim = dyn(NSColor.black.withAlphaComponent(0.06), .clear)
    static let control = dyn(NSColor.black.withAlphaComponent(0.055), NSColor.white.withAlphaComponent(0.09)), controlHover = dyn(NSColor.black.withAlphaComponent(0.085), NSColor.white.withAlphaComponent(0.13))
    static let knob = dyn(.white, NSColor.white.withAlphaComponent(0.22)), knobShadow = dyn(NSColor.black.withAlphaComponent(0.12), .clear)
    static let hairline = dyn(NSColor.black.withAlphaComponent(0.07), NSColor.white.withAlphaComponent(0.08)), windowStrokeNS = dynNS(NSColor.black.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0.14)), keycapFill = dyn(.white, hex(0x48484A))
    static let primary = Color(NSColor.labelColor), secondary = dyn(NSColor.black.withAlphaComponent(0.60), NSColor.white.withAlphaComponent(0.60))
    static var tertiary: Color { highContrast ? secondary : dyn(NSColor.black.withAlphaComponent(0.42), NSColor.white.withAlphaComponent(0.40)) }
    static let accent = Color(NSColor.controlAccentColor), danger = dyn(hex(0xB42318), hex(0xFF8074)), cta = Color(hex(0x0B7F52)), ctaHover = Color(hex(0x096D46)), ctaPress = Color(hex(0x075C3B))
    private static func tone(_ fl: UInt32, _ fd: UInt32, _ iL: UInt32, _ iD: UInt32, _ onF: UInt32, _ gL: CGFloat, _ gD: CGFloat, _ gR: CGFloat, _ gY: CGFloat, lightRim: Bool = false) -> Tone {
        Tone(fill: dyn(hex(fl), hex(fd)), ink: dyn(hex(iL), hex(iD)), onFill: Color(hex(onF)), glow: dyn(hex(fl, gL), hex(fd, gD)), glowR: gR, glowY: gY, lightDiscRim: lightRim)
    }
    static let neutral = Tone(fill: dyn(NSColor.black.withAlphaComponent(0.07), NSColor.white.withAlphaComponent(0.14)), ink: primary, onFill: primary.opacity(0.85), glow: dyn(NSColor.black.withAlphaComponent(0.06), .clear), glowR: 1, glowY: 0.5, lightDiscRim: false)
    static let awake = tone(0x0E9A63, 0x12A068, 0x066B43, 0x45D79C, 0xFFFFFF, 0.35, 0.50, 7, 1)
    static let battery = tone(0xF2A93B, 0xF2A93B, 0x8A5000, 0xFFC060, 0x1D1D1F, 0.25, 0.35, 4.5, 0, lightRim: true)
    static let thermal = tone(0xE5532D, 0xEA5A32, 0xB5391A, 0xFF9D7E, 0xFFFFFF, 0.25, 0.40, 5, 0)
    static let dangerTone = Tone(fill: dyn(hex(0xB42318, 0.10), hex(0xFF8074, 0.16)), ink: danger, onFill: danger, glow: .clear, glowR: 0, glowY: 0, lightDiscRim: false)
    static let clockFmt: DateFormatter = { let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f }()
    static func spokenDuration(_ s: TimeInterval) -> String { let m = max(1, Int((max(0, s) / 60).rounded())), h = m / 60, r = m % 60; let hs = L("\(h) \(h == 1 ? "hour" : "hours")", "\(h) 小时"), rs = L("\(r) \(r == 1 ? "minute" : "minutes")", "\(r) 分钟"); return h == 0 ? rs : (r == 0 ? hs : "\(hs) \(rs)") }
    static func compactMinutes(_ m: Int) -> String { m >= 60 ? (m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h\(m % 60)m") : "\(m)m" }
}

enum Motion {
    static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let layoutDur: Double = 0.22
    static let layoutCurve = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    static let openCurve = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
    static let closeCurve = CAMediaTimingFunction(controlPoints: 0.36, 0.0, 0.66, 1.0)
    static let hintFade: Animation = .easeOut(duration: 0.12)
    static var layoutAnim: Animation { reduce ? .easeInOut(duration: 0.12) : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: layoutDur) }
    static var morphAnim: Animation { layoutAnim }
    static var toneCross: Animation { reduce ? .easeInOut(duration: 0.14) : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: layoutDur) }
    static var pressSpring: Animation { reduce ? .easeOut(duration: 0.08) : .spring(response: 0.20, dampingFraction: 0.74) }
    static var knobSpring: Animation { reduce ? .easeInOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.86) }
    static var badgeIn: Animation { reduce ? .easeInOut(duration: 0.12) : .easeOut(duration: 0.18) }
    static var drawerSlide: AnyTransition { .opacity }
    static func pageTransition(forward: Bool) -> AnyTransition { reduce ? .opacity : .asymmetric(insertion: AnyTransition.offset(x: forward ? 10 : -10).combined(with: .opacity), removal: AnyTransition.offset(x: forward ? -10 : 10).combined(with: .opacity)) }
}

// MARK: - Panel (AppKit)

enum PanelPage: Equatable { case home, settings, about }
enum SettingsTab: Int, Hashable, CaseIterable { case power, automation, general }

final class PanelUI: ObservableObject {
    @Published var page: PanelPage = .home; @Published var settingsTab: SettingsTab = .power; @Published var navForward = true; @Published var drawerOpen = false; @Published var customMode = 0
    @Published var customMinutes: Int { didSet { UserDefaults.standard.set(customMinutes, forKey: "customDurationMinutes") } }
    @Published var untilMinuteOfDay: Int { didSet { UserDefaults.standard.set(untilMinuteOfDay, forKey: "customUntilMinuteOfDay") } }
    @Published var showKeyHints = false; @Published var recorderArmed = false; @Published var a11yEpoch = 0
    var onHeight: ((CGFloat) -> Void)?
    init() {
        let d = UserDefaults.standard; customMinutes = max(1, min(1440, d.object(forKey: "customDurationMinutes") as? Int ?? 90))
        untilMinuteOfDay = (d.object(forKey: "customUntilMinuteOfDay") as? Int).map { (($0 % 1440) + 1440) % 1440 } ?? ((Calendar.current.component(.hour, from: Calendar.current.date(byAdding: .hour, value: 2, to: Date()) ?? Date()) * 60) % 1440)
    }
    func reportHeight(_ h: CGFloat, for src: PanelPage) { if src == page && h > 10 { onHeight?(h) } }
    func nav(_ to: PanelPage, forward: Bool) {
        navForward = forward; showKeyHints = false; recorderArmed = false
        withAnimation(Motion.morphAnim) {
            drawerOpen = false
            if to == .home { settingsTab = .power }
            page = to
        }
    }
    func selectSettingsTab(_ tab: SettingsTab) {
        guard settingsTab != tab else { return }
        recorderArmed = false
        withAnimation(Motion.layoutAnim) { settingsTab = tab }
    }
    func toggleDrawer() { drawerOpen.toggle() }
    func closeDrawer() { if drawerOpen { drawerOpen = false } }
    func resetForNextOpen() { drawerOpen = false; page = .home; settingsTab = .power; navForward = true; showKeyHints = false; recorderArmed = false }
}

final class StatusPanel: NSPanel {
    var onEscape: (() -> Void)?, onCommandKey: ((String) -> Bool)?, onBareKey: ((String) -> Bool)?
    init(width: CGFloat) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 228), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true; level = .statusBar; hidesOnDeactivate = false; becomesKeyOnlyIfNeeded = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false; backgroundColor = .clear; hasShadow = true; isMovable = false; isReleasedWhenClosed = false; animationBehavior = .none; setAccessibilityLabel("StayLid")
    }
    override var canBecomeKey: Bool { true }; override var canBecomeMain: Bool { false }; override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command, let c = e.charactersIgnoringModifiers?.lowercased(), onCommandKey?(c) == true { return true }
        if mods.isEmpty, !(firstResponder is NSTextView || firstResponder is NSDatePicker), let c = e.charactersIgnoringModifiers?.lowercased(), onBareKey?(c) == true { return true }
        return super.performKeyEquivalent(with: e)
    }
}

final class FirstMouseHostingView<V: View>: NSHostingView<V> { override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } }
final class WindowBorderView: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; needsDisplay = true }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func updateLayer() {
        layer?.cornerRadius = Pal.windowRadius; layer?.borderWidth = 1
        effectiveAppearance.performAsCurrentDrawingAppearance { self.layer?.borderColor = Pal.windowStrokeNS.cgColor }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
}

final class StatusPanelController {
    private let panel: StatusPanel, hosting: FirstMouseHostingView<PanelRoot>, statusItem: NSStatusItem
    private weak var store: AppStore?; let ui = PanelUI()
    private var globalMon: Any?, localMon: Any?, flagsMon: Any?, cmdHoldWork: DispatchWorkItem?, observers: [NSObjectProtocol] = []
    private var generation = 0, closing = false, contentHeight: CGFloat = 228, panelMaxHeight: CGFloat = 720, shownTop: CGFloat?, shownX: CGFloat?, requestedFrame: NSRect?, pendingResizeHeight: CGFloat?, suppressedEventNum: Int?, suppressedAt: CFTimeInterval = 0
    private weak var shownScreen: NSScreen?
    var isShown: Bool { panel.isVisible && !closing }

    init(store: AppStore) {
        self.store = store; self.statusItem = store.statusItem; panel = StatusPanel(width: Pal.panelWidth)
        panel.appearance = store.appearance.nsAppearance
        let vev = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: Pal.panelWidth, height: 228))
        vev.material = .popover; vev.blendingMode = .behindWindow; vev.state = .active; vev.maskImage = Self.roundedMask(Pal.windowRadius)
        hosting = FirstMouseHostingView(rootView: PanelRoot(store: store, ui: ui, clock: store.clock)); hosting.wantsLayer = true; hosting.frame = vev.bounds; hosting.autoresizingMask = [.width, .height]
        let border = WindowBorderView(frame: vev.bounds); border.autoresizingMask = [.width, .height]; vev.addSubview(hosting); vev.addSubview(border); panel.contentView = vev
        ui.onHeight = { [weak self] in self?.contentHeightDidChange($0) }
        panel.onEscape = { [weak self] in guard let s = self, s.isShown, !s.ui.recorderArmed else { return }; if s.ui.drawerOpen { s.ui.closeDrawer() } else if s.ui.page != .home { s.ui.nav(s.ui.page == .about ? .settings : .home, forward: false) } else { s.dismiss(animated: true) } }
        panel.onCommandKey = { [weak self] k in guard let s = self, s.isShown, !s.ui.recorderArmed else { return false }; switch k { case "w": s.dismiss(animated: true); return true; case "q": s.store?.quitApp(); return true; case ",": if s.ui.page != .settings { s.ui.nav(.settings, forward: true) }; return true; default: return false } }
        panel.onBareKey = { [weak self] k in
            guard let s = self, s.isShown, !s.ui.recorderArmed, s.ui.page == .home, let st = s.store, !st.state.isBusy else { return false }
            if k == " " { st.toggleFromUser(); return true }
            if k == "d", st.state.isOn, st.state.lidClosed != true, st.backlight.available { st.dimScreenNow(); return true }
            if k == "o", st.state.deadline == nil { if st.state.autoOffOnLidOpen { st.dispatch(.setAutoOffOnLidOpen(false)) } else { st.enableUntilLidOpens() }; return true }
            guard st.state.deadline == nil else { return false }
            if let m = ["1": 30, "2": 60, "3": 120, "4": 240, "5": 480][k] { st.startTimer(duration: TimeInterval(m * 60)); s.ui.closeDrawer(); return true }
            if k == "t" { s.ui.toggleDrawer(); return true }; return false
        }
        let nc = NotificationCenter.default, ws = NSWorkspace.shared.notificationCenter
        observers = [
            nc.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in guard let s = self, s.isShown else { return }; s.noteStatusHit(NSApp.currentEvent?.eventNumber); s.dismiss(animated: true) },
            ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.dismiss(animated: false) },
            ws.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.ui.a11yEpoch &+= 1 },
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.dismiss(animated: false) },
        ]
    }
    deinit { removeMonitors(); observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) } }

    func prewarm() {
        guard generation == 0, !panel.isVisible else { return }
        hosting.layoutSubtreeIfNeeded(); panel.alphaValue = 0; panel.setFrame(NSRect(x: -10000, y: -10000, width: Pal.panelWidth, height: contentHeight), display: false)
        panel.orderFrontRegardless(); panel.displayIfNeeded(); panel.orderOut(nil); panel.alphaValue = 1
    }
    func applyAppearance(_ mode: AppAppearance) {
        panel.appearance = mode.nsAppearance
        panel.contentView?.needsDisplay = true
        panel.contentView?.subviews.forEach { $0.needsDisplay = true }
        panel.invalidateShadow()
    }
    func commitFieldEditing() -> Bool { panel.makeFirstResponder(nil) }
    func acceptsShortcutRecordingEvent(_ e: NSEvent) -> Bool { isShown && ui.recorderArmed && (e.window === panel || (e.type == .flagsChanged && e.window == nil && panel.isKeyWindow)) }
    func clearSuppressedToggle() { suppressedEventNum = nil; suppressedAt = 0 }
    func toggle() { if isShown { dismiss(animated: true) } else if !shouldSuppressReopen() { show() } }
    private func noteStatusHit(_ eventNum: Int?) {
        guard let btn = statusItem.button, let win = btn.window, win.convertToScreen(btn.convert(btn.bounds, to: nil)).insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) else { return }
        suppressedEventNum = eventNum; suppressedAt = CACurrentMediaTime()
    }
    private func shouldSuppressReopen() -> Bool {
        guard suppressedAt > 0 else { return false }; let cur = NSApp.currentEvent?.eventNumber, saved = suppressedEventNum, age = CACurrentMediaTime() - suppressedAt; clearSuppressedToggle()
        return (saved != nil && saved != 0 && cur != nil && cur != 0) ? (saved == cur) : (age < 0.25)
    }
    private func setInstant(_ body: () -> Void) {
        NSAnimationContext.runAnimationGroup { c in c.duration = 0; body() }
    }
    func show() {
        guard !isShown, Alerts.modalDepth == 0 else { return }
        clearSuppressedToggle(); generation &+= 1; let gen = generation; closing = false; shownTop = nil; shownX = nil; shownScreen = nil; requestedFrame = nil; pendingResizeHeight = nil; panel.ignoresMouseEvents = false
        let (f, scr) = resolvePanelFrame(height: contentHeight)
        shownTop = f.maxY; shownX = f.minX; shownScreen = scr; requestedFrame = f
        let anim = !Motion.reduce
        setInstant { panel.animator().alphaValue = anim ? 0 : 1; panel.animator().setFrame(f, display: false) }
        panel.makeKeyAndOrderFront(nil); guard generation == gen, isShown else { return }
        if anim {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.14
                c.timingFunction = Motion.openCurve
                c.allowsImplicitAnimation = true
                panel.animator().alphaValue = 1
            }
        }
        installMonitors(); store?.panelVisibilityChanged(true)
        RunLoop.main.perform(inModes: [.default]) { [weak self] in guard let s = self, s.generation == gen, s.isShown else { return }; s.statusItem.button?.highlight(true) }
    }
    func dismiss(animated: Bool = true) {
        guard (panel.isVisible || closing), (!closing || !animated) else { return }
        generation &+= 1; let gen = generation; closing = true; shownTop = nil; shownX = nil; shownScreen = nil; requestedFrame = nil; pendingResizeHeight = nil; panel.ignoresMouseEvents = true
        removeMonitors(); statusItem.button?.highlight(false); store?.panelVisibilityChanged(false)
        RunLoop.main.perform(inModes: [.default]) { [weak self] in if let s = self, !s.isShown { s.statusItem.button?.highlight(false) } }
        let finish = { [weak self] in
            guard let s = self, s.generation == gen else { return }
            s.panel.orderOut(nil)
            s.setInstant { s.panel.animator().alphaValue = 1 }
            s.ui.resetForNextOpen(); s.closing = false
        }
        let closingFrame = panel.frame
        setInstant { panel.animator().setFrame(closingFrame, display: false) }
        if animated && !Motion.reduce {
            NSAnimationContext.runAnimationGroup({ c in
                c.duration = 0.10
                c.timingFunction = Motion.closeCurve
                c.allowsImplicitAnimation = true
                panel.animator().alphaValue = 0
            }, completionHandler: finish)
        } else { finish() }
    }
    private func contentHeightDidChange(_ raw: CGFloat) {
        let target = max(180, ceil(raw))
        contentHeight = target
        guard isShown else { return }
        let shouldSchedule = pendingResizeHeight == nil
        pendingResizeHeight = target
        guard shouldSchedule else { return }
        let gen = generation
        DispatchQueue.main.async { [weak self] in
            guard let s = self, s.generation == gen, s.isShown, let h = s.pendingResizeHeight else { return }
            s.pendingResizeHeight = nil
            let (f, _) = s.resolvePanelFrame(height: h)
            guard s.requestedFrame != f else { return }
            s.requestedFrame = f
            if !Motion.reduce {
                NSAnimationContext.runAnimationGroup({ c in
                    c.duration = Motion.layoutDur
                    c.timingFunction = Motion.layoutCurve
                    c.allowsImplicitAnimation = true
                    s.panel.animator().setFrame(f, display: true)
                }, completionHandler: { [weak self] in
                    guard let s = self, s.generation == gen, s.isShown else { return }
                    s.panel.invalidateShadow()
                })
            } else {
                s.setInstant { s.panel.animator().setFrame(f, display: true) }
                s.panel.invalidateShadow()
            }
        }
    }
    private func resolvePanelFrame(height pref: CGFloat) -> (NSRect, NSScreen?) {
        let btn = statusItem.button, rawAnchor = btn.flatMap { v in v.window.map { $0.convertToScreen(v.convert(v.bounds, to: nil)) } }
        let anchorScr = rawAnchor.flatMap { r in r.width > 0 && r.height > 0 ? NSScreen.screens.first { $0.frame.intersects(r) } : nil }
        guard let scr = shownScreen ?? anchorScr ?? btn?.window?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return (panel.frame, nil) }
        let vf = scr.visibleFrame, w = min(Pal.panelWidth, max(1, vf.width - 2 * Pal.edgeMargin)), bot = vf.minY + Pal.edgeMargin
        let anchor = rawAnchor.flatMap { $0.height > 0 && $0.minY > vf.minY + 180 ? $0 : nil }, rawTop = max(bot + 1, min(vf.maxY, (anchor?.minY ?? vf.maxY) - Pal.menuGap))
        let top = shownTop.map { max(bot + 1, min(vf.maxY, $0)) } ?? rawTop
        panelMaxHeight = max(180, top - bot); let h = min(pref, panelMaxHeight), cx = anchor?.midX ?? vf.maxX - Pal.edgeMargin - w / 2
        let rawX = min(max((cx - w / 2).rounded(), vf.minX + Pal.edgeMargin), vf.maxX - w - Pal.edgeMargin)
        let x = shownX.map { min(max($0, vf.minX + Pal.edgeMargin), vf.maxX - w - Pal.edgeMargin) } ?? rawX
        return (NSRect(x: x, y: top - h, width: w, height: h), scr)
    }
    private func installMonitors() {
        removeMonitors(); let gen = generation, clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMon = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] e in guard let s = self, s.generation == gen, s.isShown else { return }; s.noteStatusHit(e.eventNumber); s.dismiss(animated: true) }
        localMon = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] e in if let s = self, s.generation == gen, s.isShown, e.window !== s.panel, e.window !== s.statusItem.button?.window { s.dismiss(animated: true) }; return e }
        flagsMon = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            guard let s = self, s.isShown, !s.ui.recorderArmed else { return e }; s.cmdHoldWork?.cancel(); s.cmdHoldWork = nil
            if e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
                let w = DispatchWorkItem { [weak self] in if let s = self, s.isShown { withAnimation(Motion.hintFade) { s.ui.showKeyHints = true } } }
                s.cmdHoldWork = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
            } else if s.ui.showKeyHints { withAnimation(Motion.hintFade) { s.ui.showKeyHints = false } }; return e
        }
    }
    private func removeMonitors() {
        cmdHoldWork?.cancel(); cmdHoldWork = nil
        if let g = globalMon { NSEvent.removeMonitor(g); globalMon = nil }; if let l = localMon { NSEvent.removeMonitor(l); localMon = nil }; if let f = flagsMon { NSEvent.removeMonitor(f); flagsMon = nil }
    }
    static func roundedMask(_ r: CGFloat) -> NSImage {
        let d = r * 2 + 1; let img = NSImage(size: NSSize(width: d, height: d), flipped: false) { NSColor.black.setFill(); NSBezierPath(roundedRect: $0, xRadius: r, yRadius: r).fill(); return true }
        img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r); img.resizingMode = .stretch; return img
    }
}

// MARK: - Reusable Primitives

private enum PageHeightSource: Hashable {
    case home
    case settings(SettingsTab)
    case about
}

private struct PageHeightKey: PreferenceKey {
    static var defaultValue: [PageHeightSource: CGFloat] = [:]
    static func reduce(value: inout [PageHeightSource: CGFloat], nextValue: () -> [PageHeightSource: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: max)
    }
}

private extension View {
    func measurePageHeight(_ source: PageHeightSource) -> some View {
        background(GeometryReader { g in
            Color.clear.preference(key: PageHeightKey.self, value: g.size.height >= 180 ? [source: g.size.height] : [:])
        })
    }
    func measureSettingsTabHeight(_ tab: SettingsTab) -> some View {
        background(GeometryReader { g in
            let h = g.frame(in: .named("settingsPage")).maxY
            Color.clear.preference(key: PageHeightKey.self, value: h >= 180 ? [.settings(tab): h] : [:])
        })
    }
}

struct Ticking<C: View>: View { @ObservedObject var clock: TickClock; @ViewBuilder let content: (Date) -> C; var body: some View { content(clock.now) } }

struct Card<C: View>: View {
    var title: String? = nil, pad: CGFloat = 0; @ViewBuilder var content: () -> C
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Pal.tileRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            if let t = title { Text(t).font(.system(size: 11, weight: .semibold)).foregroundColor(Pal.secondary).padding(.horizontal, 4).accessibility(addTraits: .isHeader) }
            VStack(spacing: 0) { content() }.padding(pad)
                .background(shape.fill(Pal.tile))
                .overlay(ZStack { shape.strokeBorder(LinearGradient(gradient: Gradient(stops: [.init(color: Pal.tileSheenTop, location: 0), .init(color: .clear, location: 0.4)]), startPoint: .top, endPoint: .bottom), lineWidth: 1); shape.strokeBorder(Pal.tileRim, lineWidth: 1) })
                .clipShape(shape).shadow(color: Pal.tileLift, radius: 0.5, y: 0.5)
        }
    }
}

struct CopyPill: View {
    let display: String, payload: String, copyHelp: String, a11y: String
    var monospaced: Bool = true
    @State private var copied = false
    var body: some View {
        HStack(spacing: 6) {
            Text(display).font(monospaced ? .system(size: 10.5, design: .monospaced) : .system(size: 10.5, weight: .medium)).foregroundColor(Pal.secondary).padding(.horizontal, 6).frame(height: 20).background(Capsule().fill(Pal.control))
            Button(action: {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(payload, forType: .string)
                withAnimation(Motion.hintFade) { copied = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation(Motion.hintFade) { copied = false } }
            }) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10.5, weight: .medium)).foregroundColor(copied ? Pal.awake.ink : Pal.secondary).frame(width: 20, height: 20)
            }.buttonStyle(Press(kind: .plain, radius: 5)).help(copied ? L("Copied", "已复制") : copyHelp).accessibility(label: Text(a11y))
            Spacer()
        }
    }
}

struct Press: ButtonStyle {
    enum Kind { case chip, control, knob, primary, plain, bare, circle, danger }
    var kind: Kind = .control, radius: CGFloat = Pal.ctrlRadius, dimsWhenDisabled = true, hoverBind: Binding<Bool>? = nil, pressBind: Binding<Bool>? = nil
    func makeBody(configuration: Configuration) -> some View { Inner(cfg: configuration, kind: kind, radius: radius, dimsWhenDisabled: dimsWhenDisabled, hoverBind: hoverBind, pressBind: pressBind) }
    private struct Inner: View {
        let cfg: Configuration; let kind: Kind; let radius: CGFloat; let dimsWhenDisabled: Bool; let hoverBind: Binding<Bool>?; let pressBind: Binding<Bool>?
        @State private var hover = false; @Environment(\.isEnabled) private var enabled
        private var bg: Color { switch kind { case .chip: return hover ? Pal.chipHover : Pal.chip; case .control, .circle: return hover ? Pal.controlHover : Pal.control; case .knob: return Pal.knob; case .primary: return cfg.isPressed ? Pal.ctaPress : (hover ? Pal.ctaHover : Pal.cta); case .plain: return hover ? Pal.controlHover : .clear; case .bare: return .clear; case .danger: return hover ? Pal.danger.opacity(0.08) : .clear } }
        var body: some View {
            cfg.label.contentShape(Rectangle()).foregroundColor(kind == .primary ? .white : (kind == .danger ? Pal.danger : Pal.primary))
                .background(Group {
                    if kind == .circle { Circle().fill(bg) }
                    else if kind != .bare && radius >= 10 { let s = Capsule(style: .circular); s.fill(bg).overlay(s.strokeBorder(kind == .chip ? Pal.chipRim : .clear, lineWidth: 1)).shadow(color: kind == .knob ? Pal.knobShadow : .clear, radius: 1, y: 0.5) }
                    else if kind != .bare { let s = RoundedRectangle(cornerRadius: radius, style: .continuous); s.fill(bg).overlay(s.strokeBorder(kind == .chip ? Pal.chipRim : .clear, lineWidth: 1)).shadow(color: kind == .knob ? Pal.knobShadow : .clear, radius: 1, y: 0.5) }
                })
                .scaleEffect(cfg.isPressed && !Motion.reduce && kind != .plain && kind != .bare && kind != .danger ? 0.97 : 1).opacity(enabled || kind == .bare || !dimsWhenDisabled ? 1 : 0.42)
                .animation(Motion.pressSpring, value: cfg.isPressed).animation(Motion.reduce ? nil : .easeOut(duration: hover ? 0.09 : 0.14), value: hover)
                .onHover { hover = $0; hoverBind?.wrappedValue = $0 }.onChange(of: cfg.isPressed) { pressBind?.wrappedValue = $0 }
        }
    }
}

struct Row<T: View>: View {
    var symbol: String? = nil, tone: Tone? = nil, on = false, title: String, subtitle: String? = nil, badge: String? = nil, titleColor: Color = Pal.primary, subtitleColor: Color = Pal.secondary, subtitleLineLimit: Int? = 2, divider = true
    @ViewBuilder var trailing: () -> T
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Group {
                    if let sym = symbol {
                        ZStack { Circle().fill(on ? (tone?.fill ?? Pal.control) : Pal.control); Image(systemName: sym).font(.system(size: 11, weight: .medium)).foregroundColor(on ? (tone?.onFill ?? Pal.primary.opacity(0.75)) : Pal.primary.opacity(0.75)) }
                    } else { Color.clear }
                }.frame(width: 24, height: 24).accessibility(hidden: true).padding(.trailing, 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: titleColor == Pal.danger ? .medium : .regular)).foregroundColor(titleColor).lineLimit(1)
                    if let sub = subtitle { Text(sub).font(.system(size: 11).monospacedDigit()).foregroundColor(subtitleColor).lineLimit(subtitleLineLimit).fixedSize(horizontal: false, vertical: true) }
                    if let b = badge {
                        Text(b).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundColor(Pal.battery.ink).lineLimit(1)
                            .padding(.horizontal, 6).frame(height: 16).background(Capsule().fill(Pal.battery.fill.opacity(0.18)))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) { trailing() }.padding(.leading, 10)
            }.padding(.leading, 10).padding(.trailing, 12).padding(.vertical, (subtitle == nil && badge == nil) ? 6 : 8).frame(minHeight: (subtitle == nil && badge == nil) ? 38 : 48).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            if divider { Rectangle().fill(Pal.hairline).frame(height: 1).padding(.leading, 44) }
        }
    }
}

struct SwitchPill: View {
    let isOn: Bool, pressed: Bool, activeColor: Color, trackW: CGFloat, trackH: CGFloat, knobW: CGFloat, knobPressedW: CGFloat, busy: Bool
    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? activeColor : Color.primary.opacity(0.18))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(isOn ? 0 : (Pal.highContrast ? 0.45 : 0.08)), lineWidth: Pal.highContrast ? 1 : 0.5))
                .frame(width: trackW, height: trackH)
            Capsule().fill(Color.white).shadow(color: Color.black.opacity(0.18), radius: 1.5, y: 0.8)
                .frame(width: (pressed && !busy && !Motion.reduce) ? knobPressedW : knobW, height: knobW).padding(2)
        }.opacity(busy ? 0.45 : 1)
            .animation(Motion.reduce ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: isOn)
            .animation(Motion.pressSpring, value: pressed)
    }
}

struct RowSwitch: ToggleStyle {
    let symbol: String, title: String; var tone: Tone? = nil, subtitle: String? = nil, badge: String? = nil, subtitleLineLimit: Int? = 2, busy = false, divider = true
    func makeBody(configuration: Configuration) -> some View { Inner(cfg: configuration, symbol: symbol, title: title, tone: tone, subtitle: subtitle, badge: badge, subtitleLineLimit: subtitleLineLimit, busy: busy, divider: divider) }
    private struct Inner: View {
        let cfg: Configuration; let symbol, title: String; let tone: Tone?; let subtitle, badge: String?; let subtitleLineLimit: Int?; let busy, divider: Bool
        @State private var hover = false; @State private var pressed = false; @Environment(\.isEnabled) private var enabled
        var body: some View {
            Button(action: { cfg.isOn.toggle() }) {
                Row(symbol: symbol, tone: tone, on: cfg.isOn, title: title, subtitle: subtitle, badge: badge, subtitleLineLimit: subtitleLineLimit, divider: divider) {
                    SwitchPill(isOn: cfg.isOn, pressed: pressed, activeColor: Pal.accent, trackW: 34, trackH: 20, knobW: 16, knobPressedW: 19, busy: busy)
                }
            }.buttonStyle(Press(kind: .plain, radius: 0, hoverBind: $hover, pressBind: $pressed)).accessibility(value: Text(cfg.isOn ? L("On", "开") : L("Off", "关")))
        }
    }
}

struct Segmented<T: Hashable>: View {
    let items: [(T, String)]; let selection: T?; let height: CGFloat; let onSelect: (T) -> Void; @Namespace private var ns
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { val, lbl in
                let sel = selection == val
                Button(action: { onSelect(val) }) {
                    Text(lbl).font(.system(size: 11.5, weight: sel ? .semibold : .medium).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundColor(sel ? Pal.primary : Pal.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(ZStack { if sel { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Pal.knob).shadow(color: Pal.knobShadow, radius: 1, y: 0.5).matchedGeometryEffect(id: "k", in: ns) } })
                        .contentShape(Rectangle())
                }.buttonStyle(PlainButtonStyle()).accessibility(addTraits: sel ? .isSelected : [])
            }
        }.padding(2).frame(height: height).background(RoundedRectangle(cornerRadius: Pal.ctrlRadius, style: .continuous).fill(Pal.control)).animation(Motion.knobSpring, value: selection)
    }
}

struct Stepper3<V: View>: View {
    let dec, inc: () -> Void; let canDec, canInc, big: Bool; let decA11y, incA11y, help: String; @ViewBuilder var value: () -> V
    var body: some View {
        let s: CGFloat = big ? 28 : 20, sz: CGFloat = big ? 12 : 9.5
        HStack(spacing: 4) {
            Button(action: dec) { Image(systemName: "minus").font(.system(size: sz, weight: .semibold)).frame(width: s, height: s) }.buttonStyle(Press(kind: big ? .circle : .control, radius: 5)).disabled(!canDec).accessibility(label: Text(decA11y)).help(help)
            if big { Spacer(minLength: 4) }; value(); if big { Spacer(minLength: 4) }
            Button(action: inc) { Image(systemName: "plus").font(.system(size: sz, weight: .semibold)).frame(width: s, height: s) }.buttonStyle(Press(kind: big ? .circle : .control, radius: 5)).disabled(!canInc).accessibility(label: Text(incA11y)).help(help)
        }
    }
}

struct BatteryGlyph: View {
    let percent: Int, onBattery: Bool, isCharging: Bool, color: Color
    var body: some View {
        let pct = max(0, min(100, percent)), fillW: CGFloat = pct == 0 ? 0 : max(1.5, 11.4 * CGFloat(pct) / 100.0)
        ZStack {
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2.2, style: .continuous).strokeBorder(color.opacity(0.82), lineWidth: 1).frame(width: 15, height: 8.4)
                    if fillW > 0 { RoundedRectangle(cornerRadius: 1, style: .continuous).fill(color).frame(width: fillW, height: 4.8).padding(.leading, 1.8) }
                }
                RoundedRectangle(cornerRadius: 0.7, style: .continuous).fill(color.opacity(0.68)).frame(width: 1.3, height: 3.2)
            }
            if !onBattery || isCharging {
                Image(systemName: "bolt.fill").font(.system(size: 7.5, weight: .black)).offset(x: -1).foregroundColor(.black).blendMode(.destinationOut)
                Image(systemName: "bolt.fill").font(.system(size: 6.5, weight: .bold)).offset(x: -1).foregroundColor(color)
            }
        }.compositingGroup().frame(width: 17.5, height: 10).accessibility(hidden: true)
    }
}

struct Meter: View {
    let symbol: String?, text: String, tint: Color, weight: Font.Weight, a11y: String
    init(symbol: String? = nil, text: String, tint: Color = Pal.secondary, weight: Font.Weight = .regular, a11y: String) { self.symbol = symbol; self.text = text; self.tint = tint; self.weight = weight; self.a11y = a11y }
    var body: some View {
        HStack(spacing: 3.5) {
            if let s = symbol { Image(systemName: s).font(.system(size: 10.5, weight: .medium)) }
            if !text.isEmpty { Text(text).font(.system(size: 11, weight: weight).monospacedDigit()).lineLimit(1).fixedSize(horizontal: true, vertical: false) }
        }.foregroundColor(tint).accessibilityElement(children: .combine).accessibility(label: Text(a11y))
    }
}

struct PageHeader: View {
    let title: String; let showHints: Bool; let back: () -> Void
    var body: some View {
        HStack {
            Button(action: back) { Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28) }.buttonStyle(Press(kind: .plain)).accessibility(label: Text(L("Back", "返回"))).keyHint("esc", showHints)
            Spacer(); Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary).accessibility(addTraits: .isHeader); Spacer(); Color.clear.frame(width: 28, height: 28).accessibility(hidden: true)
        }.frame(height: 32).padding(.top, 8).padding(.horizontal, 12)
    }
}

private extension View {
    @ViewBuilder func atomicMotion() -> some View {
        if #available(macOS 14.0, *) { self.geometryGroup().compositingGroup() }
        else { self.compositingGroup() }
    }
    func keyHint(_ label: String, _ visible: Bool) -> some View {
        overlay(Group { if visible { Text(label).font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundColor(Pal.secondary).padding(.horizontal, 3.5).frame(minWidth: 14, minHeight: 14).background(Capsule().fill(Pal.keycapFill).overlay(Capsule().strokeBorder(Pal.hairline, lineWidth: 0.75))).shadow(color: Color.black.opacity(0.15), radius: 1, y: 0.5).offset(x: 4, y: -5).transition(.opacity).allowsHitTesting(false).accessibility(hidden: true) } }, alignment: .topTrailing)
    }
}

struct UntilTimeField: NSViewRepresentable {
    @Binding var minuteOfDay: Int
    func makeCoordinator() -> Coord { Coord(self) }
    func makeNSView(context: Context) -> NSDatePicker {
        let p = NSDatePicker(); p.datePickerStyle = .textField; p.datePickerElements = .hourMinute; p.calendar = Self.cal; p.timeZone = Self.cal.timeZone; p.locale = .autoupdatingCurrent; p.isContinuous = true
        p.isBezeled = false; p.isBordered = false; p.drawsBackground = false; p.focusRingType = .none; p.textColor = .labelColor; p.alignment = .center
        p.font = NSFont.systemFont(ofSize: 26, weight: .semibold).fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 26) } ?? NSFont.monospacedDigitSystemFont(ofSize: 26, weight: .semibold)
        p.target = context.coordinator; p.action = #selector(Coord.changed(_:)); p.setAccessibilityLabel(L("Stop awake mode at", "定时关闭时刻")); p.dateValue = dateFor(minuteOfDay); return p
    }
    func updateNSView(_ p: NSDatePicker, context: Context) { let c = context.coordinator; c.parent = self; guard c.last != minuteOfDay else { return }; c.last = minuteOfDay; if Self.minute(for: p.dateValue) != minuteOfDay { p.dateValue = dateFor(minuteOfDay) } }
    private static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }
    private func dateFor(_ m: Int) -> Date { Date(timeIntervalSince1970: TimeInterval((((m % 1440) + 1440) % 1440) * 60)) }
    private static func minute(for d: Date) -> Int { let p = cal.dateComponents([.hour, .minute], from: d); return (p.hour ?? 0) * 60 + (p.minute ?? 0) }
    final class Coord: NSObject { var parent: UntilTimeField; var last: Int; init(_ p: UntilTimeField) { parent = p; last = p.minuteOfDay }; @objc func changed(_ s: NSDatePicker) { let m = UntilTimeField.minute(for: s.dateValue); last = m; if parent.minuteOfDay != m { parent.minuteOfDay = m } } }
}

struct ShortcutRecorder: View {
    @ObservedObject var store: AppStore; @ObservedObject var ui: PanelUI; @Binding var errorText: String?
    @State private var armed = false; @State private var liveMods = ""; @State private var flash = false; @State private var keyMon: Any?
    private static let reserved: Set<ShortcutSpec> = [12, 13, 43, 4, 49].reduce(into: [ShortcutSpec(keyCode: 49, modifiers: ShortcutSpec.controlBit)]) { $0.insert(ShortcutSpec(keyCode: $1, modifiers: ShortcutSpec.cmdBit)) }

    var body: some View {
        HStack(spacing: 4) {
            if store.shortcut != .defaultShortcut && !armed {
                Button(action: { errorText = nil; if !store.updateShortcut(.defaultShortcut) { errorText = L("Unavailable — try another", "快捷键不可用，请换一个"); NSSound.beep() } }) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 10, weight: .semibold)).foregroundColor(Pal.secondary).frame(width: 20, height: 20)
                }.buttonStyle(Press(kind: .plain, radius: 10)).help(L("Reset to ⌃⌥⌘L", "恢复为 ⌃⌥⌘L")).accessibility(label: Text(L("Reset shortcut to default", "恢复默认快捷键")))
            }
            HStack(spacing: 4) {
                Button(action: { armed ? disarm() : arm() }) {
                    Text(armed ? (liveMods.isEmpty ? L("Press keys…", "请按快捷键…") : liveMods + "…") : (store.shortcut?.displayString ?? L("Click to Record", "点按录制")))
                        .font(.system(size: 12, weight: .medium)).foregroundColor(armed ? Pal.accent : (store.shortcut != nil ? Pal.primary : Pal.secondary))
                        .padding(.leading, 8).padding(.trailing, (!armed && store.shortcut != nil) ? 2 : 8).frame(height: 24).contentShape(Rectangle())
                }.buttonStyle(PlainButtonStyle())
                    .accessibility(label: Text(L("Record shortcut", "录制快捷键")))
                    .accessibility(value: Text(armed ? L("Recording", "正在录制") : (store.shortcut?.displayString ?? L("None", "无"))))
                    .accessibility(hint: Text(armed ? L("Press Escape to cancel, Delete to clear", "按 Esc 取消，按 Delete 清除") : L("Press to record a new shortcut", "按下以录制新的快捷键")))
                if !armed, store.shortcut != nil {
                    Button(action: { errorText = nil; _ = store.updateShortcut(nil) }) { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundColor(Pal.tertiary).frame(width: 18, height: 20).contentShape(Rectangle()) }
                        .buttonStyle(PlainButtonStyle()).padding(.trailing, 4).help(L("Clear Shortcut", "清除快捷键")).accessibility(label: Text(L("Clear Shortcut", "清除快捷键")))
                }
            }.background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(armed ? Pal.accent.opacity(0.12) : Pal.control))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(armed || flash ? Pal.accent : .clear, lineWidth: 1.5)).animation(Motion.reduce ? nil : .easeOut(duration: 0.2), value: flash)
        }.onDisappear { disarm() }.onChange(of: ui.recorderArmed) { if !$0 && armed { disarm() } }
    }
    private func arm() {
        disarm(); armed = true; ui.recorderArmed = true; errorText = nil; liveMods = ""
        keyMon = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseUp]) { e in
            if e.type == .leftMouseUp { DispatchQueue.main.async { disarm() }; return e }
            guard store.surface?.acceptsShortcutRecordingEvent(e) == true else { return e }
            var m: UInt32 = 0
            if e.modifierFlags.contains(.command) { m |= ShortcutSpec.cmdBit }; if e.modifierFlags.contains(.shift) { m |= ShortcutSpec.shiftBit }
            if e.modifierFlags.contains(.option) { m |= ShortcutSpec.optionBit }; if e.modifierFlags.contains(.control) { m |= ShortcutSpec.controlBit }
            if e.type == .flagsChanged { liveMods = ((m & ShortcutSpec.controlBit) != 0 ? "⌃" : "") + ((m & ShortcutSpec.optionBit) != 0 ? "⌥" : "") + ((m & ShortcutSpec.shiftBit) != 0 ? "⇧" : "") + ((m & ShortcutSpec.cmdBit) != 0 ? "⌘" : ""); return e }
            if e.keyCode == 53 { disarm(); return nil }
            if (e.keyCode == 51 || e.keyCode == 117) && m == 0 { errorText = nil; _ = store.updateShortcut(nil); disarm(); return nil }
            let spec = ShortcutSpec(keyCode: UInt32(e.keyCode), modifiers: m)
            guard (m & (ShortcutSpec.cmdBit | ShortcutSpec.controlBit | ShortcutSpec.optionBit)) != 0 else { errorText = L("Include ⌘, ⌥ or ⌃", "需包含 ⌘、⌥ 或 ⌃"); NSSound.beep(); return nil }
            guard spec.isValid, !Self.reserved.contains(spec) else { errorText = L("Reserved by macOS", "已被系统占用"); NSSound.beep(); return nil }
            if store.updateShortcut(spec) { errorText = nil; disarm(); flash = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { flash = false } }
            else { errorText = L("Unavailable — try another", "快捷键不可用，请换一个"); NSSound.beep() }; return nil
        }
    }
    private func disarm() { armed = false; ui.recorderArmed = false; liveMods = ""; if let m = keyMon { NSEvent.removeMonitor(m); keyMon = nil } }
}


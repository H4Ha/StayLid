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

// MARK: - Scheduled Wake Power Copy, Minimalist Upgrade Card & Wide Split Onboarding Wizard (v1.5.0)

private enum WakePowerCopy {
    static func effectiveFloor(for state: StayLidState) -> Int {
        max(state.batteryThreshold, state.scheduledWakeMinBattery)
    }

    static func subtitle(for state: StayLidState) -> String {
        if state.isAcOnly {
            return L("Your battery limit is AC Only, so wake holds stay plugged-in only", "电量保护已设为「仅插电」，唤醒后仍仅在插电时保活")
        }
        if !state.allowScheduledWakeOnBattery {
            return L("On: keeps the Mac awake after a scheduled wake only while plugged in", "开启时：定时唤醒后仅在插电时保活")
        }
        let floor = effectiveFloor(for: state)
        let heatEN = state.scheduledWakeStopOnSeriousThermal ? "high heat" : "critical heat"
        let heatZH = state.scheduledWakeStopOnSeriousThermal ? "系统报告高温" : "系统报告严重过热"
        return L(
            "Off: also keeps the Mac awake on battery above \(floor)%. No fixed time limit; stops at \(floor)%, on \(heatEN), or when the task ends",
            "关闭时：电量高于 \(floor)% 时也可在电池供电下保活。不设固定时长；电量降到 \(floor)%、\(heatZH)或任务结束时停止"
        )
    }

    static func batteryCutoffSubtitle(for state: StayLidState) -> String {
        let floor = effectiveFloor(for: state)
        if state.batteryThreshold > state.scheduledWakeMinBattery {
            let t = state.batteryThreshold
            return L("Your Low-Battery Pause limit (\(t)%) is higher, so \(t)% applies", "你的低电量保护阈值（\(t)%）更高，以 \(t)% 为准")
        }
        return L("After a scheduled wake on battery, StayLid stops keeping the Mac awake when the charge drops to \(floor)%", "定时唤醒后使用电池供电时，电量降到 \(floor)% 即停止保活")
    }

    static func thermalCutoffSubtitle(for state: StayLidState) -> String {
        if state.scheduledWakeStopOnSeriousThermal {
            return L("Stops keeping the Mac awake on battery when macOS reports high or critical heat. Scheduled wakes always start only at normal or fair heat.", "电池供电时系统报告高温或严重过热即停止保活。无论哪种设置，定时唤醒启动时均要求系统处于正常或偏热状态。")
        }
        return L("Keeps running on battery while macOS reports high heat, and stops only at critical heat. Not recommended with the lid closed in a bag.", "电池供电时系统报告高温仍继续运行，仅在报告严重过热时停止。合盖放在包里时不建议使用。")
    }

    static func helpText(for state: StayLidState, passwordlessWakeOn: Bool) -> String {
        let floor = effectiveFloor(for: state)
        let heatEN = state.scheduledWakeStopOnSeriousThermal ? "high or critical heat" : "critical heat"
        let heatZH = state.scheduledWakeStopOnSeriousThermal ? "高温或严重过热" : "严重过热"
        let base = L(
            "On by default, so a scheduled wake does not keep your Mac awake on battery, for example closed in a bag. --hold sets how long StayLid waits for a task to take over; if none does, the Mac goes back to sleep when it ends. A task that took over runs until it finishes, its lease expires, or a stop condition is met. When off, a scheduled wake starts on battery only at normal or fair heat above \(floor)%, and stops within about 20 seconds when charge drops to \(floor)% or macOS reports \(heatEN) (on AC power, only critical heat stops it). StayLid cannot tell whether your Mac is in a bag, and macOS reports heat late: a Mac in a closed bag can get hot before this stops it.",
            "默认开启，定时唤醒不会在电池供电时让 Mac 保持运行（例如合盖放在包里时）。--hold 用于设置唤醒后等待任务接管的时长；若无任务接管，到期即恢复休眠；已接管的任务会一直运行到任务结束、租约到期或触发停止条件为止。关闭后，电池供电下仅在电量高于 \(floor)% 且系统报告正常或偏热时才启动保活，电量降到 \(floor)% 或系统报告\(heatZH)后约 20 秒内停止（插电时仅严重过热会停止）。StayLid 无法判断 Mac 是否在包里，且系统对温度的报告有滞后：合盖放在包里的 Mac 可能在停止前就已经变热。"
        )
        guard passwordlessWakeOn else { return base }
        return base + " " + L(
            "If you also turn off Only While Plugged In, any program under this account can schedule wakes that may keep the Mac awake on battery within these limits.",
            "如果同时关闭「仅插电时生效」，当前账户下任何程序预约的唤醒都可能在上述条件满足时让 Mac 在电池供电下保持运行。"
        )
    }
}

/// Visually indented child container nested directly under Scheduled Wake's "Only While Plugged In" toggle.
/// Keeps the custom battery and thermal fallback controls unmistakably attached to their parent switch.
private struct WakeBatteryLimitsWell: View {
    let state: StayLidState
    let onSelectBattery: (Int) -> Void
    let onSelectThermal: (Bool) -> Void

    var body: some View {
        let floor = WakePowerCopy.effectiveFloor(for: state)
        let stopOnHot = state.scheduledWakeStopOnSeriousThermal
        VStack(alignment: .leading, spacing: 9) {
            Text(L("BATTERY STOP LIMITS", "电池供电停止条件"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Pal.tertiary)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "battery.25")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Pal.battery.ink)
                        .accessibility(hidden: true)
                    Text(L("Stop on Battery At", "电量停止阈值"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Pal.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(floor)%")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(Pal.battery.ink)
                        .padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill(Pal.battery.fill.opacity(0.15)))
                }
                Segmented(
                    items: StayLidState.scheduledWakeMinBatteryChoices.map { ($0, "\($0)%") },
                    selection: state.scheduledWakeMinBattery,
                    height: 23,
                    onSelect: onSelectBattery
                )
                .accessibilityElement(children: .contain)
                .accessibility(label: Text(L("Stop on Battery At", "电量停止阈值")))
                Text(WakePowerCopy.batteryCutoffSubtitle(for: state))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundColor(Pal.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Rectangle().fill(Pal.hairline).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "thermometer")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(stopOnHot ? Pal.awake.ink : Pal.battery.ink)
                        .accessibility(hidden: true)
                    Text(L("Stop on Battery When", "温度停止阈值"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Pal.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(stopOnHot ? L("Hot", "高温即停") : L("Critical", "严重过热"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(stopOnHot ? Pal.awake.ink : Pal.battery.ink)
                        .padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill((stopOnHot ? Pal.awake.fill : Pal.battery.fill).opacity(0.15)))
                }
                Segmented(
                    items: [
                        (true, L("Hot (recommended)", "高温即停（推荐）")),
                        (false, L("Critical only", "严重过热才停"))
                    ],
                    selection: stopOnHot,
                    height: 23,
                    onSelect: onSelectThermal
                )
                .accessibilityElement(children: .contain)
                .accessibility(label: Text(L("Stop on Battery When", "温度停止阈值")))
                Text(WakePowerCopy.thermalCutoffSubtitle(for: state))
                    .font(.system(size: 10.5))
                    .foregroundColor(Pal.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Pal.control.opacity(0.50)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Pal.hairline, lineWidth: 0.75))
        .padding(.leading, 33)
        .padding(.trailing, 10)
        .overlay(
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Pal.battery.fill.opacity(0.55))
                .frame(width: 2)
                .padding(.vertical, 3)
                .padding(.leading, 21),
            alignment: .leading
        )
        .padding(.top, 2)
        .padding(.bottom, 10)
    }
}

/// Minimalist, dismissible 1-step Wake Helper upgrade card shown in the 336pt menu bar panel for existing users
/// whose sleep rule is already installed but whose Wake Helper is missing or outdated. Never auto-prompts.
struct HelperUpgradeCard: View {
    @ObservedObject var store: AppStore
    @State private var passwordlessOverride: Bool?
    @State private var installedNow = false

    init(store: AppStore) {
        self.store = store
    }

    private var passwordlessWake: Bool {
        if let override = passwordlessOverride { return override }
        if case .pmsetPlusWake = store.ruleState { return true }
        return false
    }

    var body: some View {
        Card {
            if installedNow {
                HStack(alignment: .center, spacing: 10) {
                    ZStack {
                        Circle().fill(Pal.awake.fill).frame(width: 20, height: 20)
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(.white)
                    }.accessibility(hidden: true)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(L("Scheduled wake is on", "到点叫醒已开启"))
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary)
                        Text(L("Keeps awake on AC by default · Change in Settings › Automation", "默认仅插电时唤醒后保活 · 在「设置 › 自动化」可改"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button(action: { store.dismissHelperUpgradeCard() }) {
                        Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).foregroundColor(Pal.tertiary)
                            .frame(width: 20, height: 20)
                    }.buttonStyle(Press(kind: .plain, radius: 10))
                        .help(L("Close", "关闭")).accessibility(label: Text(L("Close", "关闭")))
                }.padding(.horizontal, 12).padding(.vertical, 10)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Pal.awake.fill.opacity(0.14))
                            Image(systemName: "alarm").font(.system(size: 13, weight: .medium)).foregroundColor(Pal.awake.ink)
                        }.frame(width: 28, height: 28).accessibility(hidden: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("New: wake your Mac on schedule", "新：到点叫醒 Mac"))
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary)
                            Text(L("Schedule wake or power-on. StayLid keeps your Mac awake afterward only while plugged in by default. Turning it on takes one authorization.", "可预约定时唤醒或开机；默认仅在插电时于唤醒后保持运行。开启时需授权一次。"))
                                .font(.system(size: 12)).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Button(action: { store.dismissHelperUpgradeCard() }) {
                            Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).foregroundColor(Pal.tertiary)
                                .frame(width: 20, height: 20)
                        }.buttonStyle(Press(kind: .plain, radius: 10)).disabled(store.privilegedOpInProgress)
                            .help(L("Not now", "以后再说")).accessibility(label: Text(L("Not now", "以后再说")))
                    }

                    Button(action: { passwordlessOverride = !passwordlessWake }) {
                        HStack(alignment: .top, spacing: 7) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(passwordlessWake ? Pal.awake.fill : Color.clear)
                                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(passwordlessWake ? Color.clear : Pal.tertiary, lineWidth: 1))
                                    .frame(width: 14, height: 14)
                                if passwordlessWake {
                                    Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)).foregroundColor(.white)
                                }
                            }.padding(.top, 1.5)
                            Text(L("Skip the password when booking wakes", "预约唤醒时免输密码"))
                                .font(.system(size: 12)).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(store.privilegedOpInProgress)
                    .padding(.leading, 38).padding(.top, 9)
                    .accessibility(label: Text(L("Skip the password when booking wakes", "预约唤醒时免输密码")))
                    .accessibility(value: Text(passwordlessWake ? L("On", "开") : L("Off", "关")))

                    if passwordlessWake {
                        Text(L("Any app under this account can schedule or cancel wake or power-on without a password (2m–30d, up to 8).", "当前账户下任何程序都能免密预约或取消唤醒、开机（2 分钟至 30 天，最多 8 条）。"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Pal.control))
                            .padding(.leading, 38).padding(.top, 6)
                    } else {
                        Text(L("Off: each scheduled wake asks for your admin password.", "未勾选：每次预约唤醒都要输入管理员密码。"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 38).padding(.top, 4)
                    }

                    HStack(spacing: 8) {
                        Text(L("Change anytime in Settings", "随时可在设置里调整"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.tertiary)
                        Spacer(minLength: 4)
                        Button(action: {
                            if store.installOrUpdateWakeHelper(passwordlessWake: passwordlessOverride) {
                                withAnimation(Motion.layoutAnim) { installedNow = true }
                            }
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "lock.shield").font(.system(size: 11, weight: .medium))
                                Text(L("Turn On", "开启")).font(.system(size: 12.5, weight: .semibold))
                            }.padding(.horizontal, 13).frame(height: 26)
                        }.buttonStyle(Press(kind: .primary, radius: 7)).disabled(!store.canRunPrivilegedOp)
                    }.padding(.leading, 38).padding(.top, 10)
                }.padding(12)
            }
        }
    }
}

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


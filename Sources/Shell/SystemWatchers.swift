final class LidWatcher {
    var onChange: ((Bool, Bool) -> Void)?, onTick: (() -> Void)?
    private var lastClosed: Bool?, port: IONotificationPortRef?, notifier: io_object_t = 0, timer: Timer?
    func start() {
        guard timer == nil else { return }; lastClosed = nil
        if Power.rootDomain != 0, let p = IONotificationPortCreate(0) {
            port = p; IONotificationPortSetDispatchQueue(p, .main)
            _ = IOServiceAddInterestNotification(p, Power.rootDomain, kIOGeneralInterest, { ref, _, msg, _ in if msg == 0xE003_4100, let ref = ref { Unmanaged<LidWatcher>.fromOpaque(ref).takeUnretainedValue().check() } }, Unmanaged.passUnretained(self).toOpaque(), &notifier)
        }
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.check(); self?.onTick?() }
        t.tolerance = 0.3; RunLoop.main.add(t, forMode: .common); timer = t; check()
    }
    func stop() {
        guard timer != nil else { return }; timer?.invalidate(); timer = nil; lastClosed = nil
        let n = notifier, p = port; notifier = 0; port = nil
        DispatchQueue.main.async { [self] in if n != 0 { IOObjectRelease(n) }; if let p = p { IONotificationPortDestroy(p) }; withExtendedLifetime(self) {} }
    }
    deinit { timer?.invalidate(); if notifier != 0 { IOObjectRelease(notifier) }; if let p = port { IONotificationPortDestroy(p) } }
    func check() { guard timer != nil, let c = Power.lidClosed, c != lastClosed else { return }; let wasOpen = lastClosed == false; lastClosed = c; onChange?(c, wasOpen && c) }
}

final class PowerSourceWatcher {
    var onChange: (() -> Void)?; private var source: CFRunLoopSource?
    func start() {
        guard source == nil, let src = IOPSNotificationCreateRunLoopSource({ ref in if let ref = ref { Unmanaged<PowerSourceWatcher>.fromOpaque(ref).takeUnretainedValue().onChange?() } }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes); source = src
    }
    func stop() { if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes); CFRunLoopSourceInvalidate(s) }; source = nil }
    deinit { stop() }
}

final class GlobalHotKey {
    var onTrigger: (() -> Void)?; private var hotKeyRef: EventHotKeyRef?, handlerRef: EventHandlerRef?
    @discardableResult func register(_ spec: ShortcutSpec?) -> Bool {
        if let r = hotKeyRef { UnregisterEventHotKey(r) }; if let h = handlerRef { RemoveEventHandler(h) }; hotKeyRef = nil; handlerRef = nil
        guard let spec = spec, spec.isValid else { return false }
        var specEv = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)); let target = GetApplicationEventTarget()
        guard InstallEventHandler(target, { _, ev, ud in
            guard let ev = ev, let ud = ud else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID(signature: 0, id: 0)
            guard GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == 0x534C_4944, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<GlobalHotKey>.fromOpaque(ud).takeUnretainedValue().onTrigger?(); return noErr
        }, 1, &specEv, Unmanaged.passUnretained(self).toOpaque(), &handlerRef) == noErr else { return false }
        guard RegisterEventHotKey(spec.keyCode, spec.modifiers, EventHotKeyID(signature: 0x534C_4944, id: 1), target, 0, &hotKeyRef) == noErr, hotKeyRef != nil else { register(nil); return false }
        return true
    }
    deinit { register(nil) }
}

final class ManualEnableGate {
    private(set) var isOpen = false
    func run<Consent>(canEnable: () -> Bool, prepare: () -> Consent?, submit: (Consent) -> Void) {
        guard !isOpen, canEnable() else { return }; isOpen = true; defer { isOpen = false }
        guard let consent = prepare(), canEnable() else { return }; submit(consent)
    }
}


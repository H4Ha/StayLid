// MARK: - AppDelegate

@main
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static func main() {
        if CommandLine.arguments.count >= 2 && CommandLine.arguments[1] == CrashWatchdog.flag { CrashWatchdog.runChild() }
        if CommandLine.arguments.count >= 2 && CommandLine.arguments[1] == CLIClient.execHelperFlag { CLIClient.runExecHelper() }
        if CLIProtocol.shouldRunAsCLI() { CLIClient.main() }
        signal(SIGPIPE, SIG_IGN)
        WatchdogController.enabled = true; AppStore.cliServerEnabled = true
        let app = NSApplication.shared; let d = AppDelegate(); app.delegate = d; app.setActivationPolicy(.accessory); app.run()
    }
    var store: AppStore?; var panel: StatusPanelController?; private var signals: [DispatchSourceSignal] = [], pendingURLs: [URL] = []
    func applicationWillFinishLaunching(_ n: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleGetURL(_:withReply:)), forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = AppAppearance.current.nsAppearance
        Log.write("=== Launch StayLid v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") / macOS \(ProcessInfo.processInfo.operatingSystemVersionString) ===")
        guard checkLocation(), replaceOtherInstances() else { NSApp.terminate(nil); return }
        if Notifications.available {
            UNUserNotificationCenter.current().delegate = self
            Notifications.registerCategories()
        }
        let s = AppStore(); let p = StatusPanelController(store: s); s.surface = p; store = s; panel = p
        let willShowOnboarding = AppStore.shouldAutoShowOnboarding(
            onboardingCompleted: UserDefaults.standard.bool(forKey: "onboardingCompleted"),
            anyRuleAvailable: Privileged.anyRuleAvailable
        )
        if !willShowOnboarding { s.requestNotificationAuthIfNeeded() }
        Alerts.dismissSurface = { [weak p] in p?.dismiss(animated: false) }
        DispatchQueue.main.async { [weak self] in
            p.prewarm()
            let queued = self?.pendingURLs ?? []; self?.pendingURLs = []
            queued.forEach { s.handleURL($0) }
            if willShowOnboarding { s.openOnboarding() }
        }
        for sig in [SIGTERM, SIGINT, SIGHUP] { signal(sig, SIG_IGN); let src = DispatchSource.makeSignalSource(signal: sig, queue: .main); src.setEventHandler { [weak self] in self?.store?.cleanupForExit(interactive: false); exit(0) }; src.resume(); signals.append(src) }
    }
    @objc private func handleGetURL(_ e: NSAppleEventDescriptor, withReply r: NSAppleEventDescriptor) {
        guard let str = e.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let u = URL(string: str) else { return }
        if let st = store { st.handleURL(u) } else if pendingURLs.count < 8 { pendingURLs.append(u) }
    }
    private func checkLocation() -> Bool {
        let p = Bundle.main.bundlePath; guard p.hasPrefix("/Volumes/") || p.contains("/AppTranslocation/") else { return true }
        if UserDefaults.standard.string(forKey: "locationWarned") == p { return true }
        let (r, _) = Alerts.ask(L("Move StayLid to Applications First", "请先把「StayLid」拖到「应用程序」文件夹"), L("StayLid is running from a disk image or temporary location, which prevents Launch at Login and Uninstall from working properly.\n\nDrag StayLid.app into Applications and open it from there.", "现在是直接从安装包（或临时位置）运行的，开机自动启动和卸载功能会不正常。\n\n请把 StayLid 拖到「应用程序」文件夹后，再从那里打开。"), buttons: [L("Quit", "退出"), L("Run Anyway", "仍然运行")])
        guard r == .alertSecondButtonReturn else { return false }; UserDefaults.standard.set(p, forKey: "locationWarned"); return true
    }
    private func replaceOtherInstances() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier; guard let id = Bundle.main.bundleIdentifier else { return true }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.processIdentifier != me }; guard !others.isEmpty else { return true }
        let ctime: (String?) -> Date? = { path in guard let path = path else { return nil }; var st = stat(); return stat(path, &st) == 0 ? Date(timeIntervalSince1970: TimeInterval(st.st_ctimespec.tv_sec) + TimeInterval(st.st_ctimespec.tv_nsec) / 1e9) : nil }
        let changed = [ctime(Bundle.main.executablePath), ctime(Bundle.main.bundlePath)].compactMap { $0 }.max()
        guard others.contains(where: { o in guard o.bundleURL == Bundle.main.bundleURL, let c = changed, let l = o.launchDate else { return true }; return l < c }) else { return false }
        guard Alerts.ask(L("Another StayLid Is Already Running", "另一个「StayLid」正在菜单栏运行"), L("Click 'Switch to This Version' to quit the running instance and start this one.", "点「改用这个版本」会先让正在运行的那个退出，再启动当前这个。"), buttons: [L("Switch to This Version", "改用这个版本"), L("Cancel", "取消")]).0 == .alertFirstButtonReturn else { return false }
        others.forEach { $0.terminate() }; let until = Date().addingTimeInterval(8)
        while others.contains(where: { !$0.isTerminated }) && Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        guard !others.contains(where: { !$0.isTerminated }) else { Alerts.ask(L("Previous Version Still Running", "旧版尚未退出"), L("Please wait for the previous version to quit, then open StayLid again.", "请等旧版退出后，再打开 StayLid。")); return false }
        return true
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler h: @escaping (UNNotificationPresentationOptions) -> Void) { h(n.request.content.sound != nil ? [.banner, .sound] : [.banner]) }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler h: @escaping () -> Void) {
        guard response.actionIdentifier == CLIProtocol.actionTurnOffID else { h(); return }
        DispatchQueue.main.async { [weak self] in
            self?.store?.disableFromNotification()
            h()
        }
    }
    func applicationWillTerminate(_ n: Notification) { store?.cleanupForExit(interactive: store?.state.userQuit ?? false) }
}

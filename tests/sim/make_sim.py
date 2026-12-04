import re, sys
src, out, simdir = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(src, encoding='utf-8').read()
s = s[:s.index('final class AppDelegate:')]
def rep(old, new, count=None):
    global s
    n = s.count(old)
    if n < 1 or (count is not None and n != count):
        raise SystemExit(f"Unexpected simulator substitution count for {old!r}: {n}")
    s = s.replace(old, new)
# --- swap system layers for fakes (fakes live in fakes.swift) ---
rep('enum Power {', 'enum RealPower {', 1)
rep('enum Privileged {', 'enum RealPrivileged {', 1)
rep('final class Backlight {', 'final class RealBacklight {', 1)
rep('final class PowerSourceWatcher {', 'final class RealPowerSourceWatcher {', 1)
rep('func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {', 'func realRun(_ path: String, _ args: [String]) -> (status: Int32, output: String) {', 1)
rep('IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep', 'fakeAssertionCreate(kIOPMAssertionTypePreventUserIdleSystemSleep', 1)
rep('IOPMAssertionRelease(idleAssertion)', 'fakeAssertionRelease(idleAssertion)')
rep('alert.runModal()', 'FakeUI.respond(alert)')
rep('NSApp.activate(', 'FakeUI.activate(')
rep('NSApp.terminate(nil)', 'FakeUI.terminate(nil)')
rep('UNUserNotificationCenter.current().add(request)', 'FakeUI.add(request)', 1)
rep('NSWorkspace.shared.recycle(', 'FakeUI.recycle(', 1)
rep('SMAppService.mainApp', 'FakeLogin.mainApp', 3)
rep('SMAppService.openSystemSettingsLoginItems()', 'FakeLogin.openSystemSettingsLoginItems()', 1)
rep('NSWorkspace.shared.open(url)', 'FakeUI.open(url)', 1)
rep('NSWorkspace.shared.activateFileViewerSelecting([Log.url])', 'FakeUI.reveal([Log.url])', 1)
rep('NSWorkspace.shared.notificationCenter', 'SimNotifications.workspace', 2)
rep('NotificationCenter.default.addObserver', 'SimNotifications.app.addObserver', 1)
rep('NotificationCenter.default.removeObserver', 'SimNotifications.app.removeObserver', 1)
rep('if let port = IONotificationPortCreate(0) {',
    'if Power.rootDomain != 0, let port = IONotificationPortCreate(0) {', 1)
rep('UserDefaults.standard', 'SimDefaults.d', 5)
rep('"/tmp/nosleep_', 'simDir + "/tmp_nosleep_', 13)
rep('FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)',
    'URL(fileURLWithPath: simDir, isDirectory: true)', 1)
rep('let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)',
    'let statusItem = SimStatusItem()', 1)
# open up private members so the test can drive them
s = re.sub(r'\bprivate (?!\()', '', s)
# safety: nothing in the sim build may reach the real system layer
controller = s.split('final class MenuBarController:', 1)[1]
for bad in (
    'IOPMAssertionCreateWithName(', 'IOPMAssertionRelease(',
    'IOPSNotificationCreateRunLoopSource', 'NSWorkspace.shared',
    'alert.runModal()', 'NSApp.', 'SMAppService.', 'UserDefaults.standard',
    'NSStatusBar.system', 'NSAppleScript(', 'Process(',
):
    if bad in controller:
        raise SystemExit(f"Live system call in simulator controller: {bad}")
open(out, 'w', encoding='utf-8').write(s)
print("ok", len(s.splitlines()), "lines")

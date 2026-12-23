// StayLid v1.5.0 — Pure-Swift macOS Control-Center Menu Bar App
// Author: H4Ha (MIT License)

@_silgen_name("_NSGetEnviron")
private func _staylidGetEnviron() -> UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?>

import Carbon.HIToolbox
import Cocoa
import CommonCrypto
import Darwin
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import MachO
import ServiceManagement
import SwiftUI
import UserNotifications

protocol StoredSetting: RawRepresentable where RawValue == String {
    static var key: String { get }
    static var defaultValue: Self { get }
}
extension StoredSetting {
    static var current: Self {
        get { UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? defaultValue }
        set { if newValue == defaultValue { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(newValue.rawValue, forKey: key) } }
    }
}
enum AppLanguage: String, CaseIterable, StoredSetting {
    case system, en, zh
    static let key = "appLanguage", defaultValue: AppLanguage = .system
    static var resolved: AppLanguage { current != .system ? current : ((Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true) ? .zh : .en) }
}
enum AppAppearance: String, CaseIterable, StoredSetting {
    case system, light, dark
    static let key = "appAppearance", defaultValue: AppAppearance = .system
    var nsAppearance: NSAppearance? {
        switch self { case .system: return nil; case .light: return NSAppearance(named: .aqua); case .dark: return NSAppearance(named: .darkAqua) }
    }
}
func L(_ en: String, _ zh: String) -> String { AppLanguage.resolved == .zh ? zh : en }

enum Alerts {
    static var dismissSurface: (() -> Void)?; private(set) static var modalDepth = 0
    static func withSurfaceDismissed<T>(_ body: () -> T) -> T { modalDepth += 1; defer { modalDepth -= 1 }; dismissSurface?(); return body() }
    @discardableResult
    static func ask(_ title: String, _ msg: String, buttons: [String] = [L("OK", "好的")], style: NSAlert.Style = .informational, checkbox: (String, Bool)? = nil) -> (NSApplication.ModalResponse, Bool) {
        let a = NSAlert(); a.messageText = title; a.informativeText = msg; a.alertStyle = style; buttons.forEach { a.addButton(withTitle: $0) }
        if let (t, c) = checkbox { a.showsSuppressionButton = true; a.suppressionButton?.title = t; a.suppressionButton?.state = c ? .on : .off }
        return withSurfaceDismissed { NSApp.activate(ignoringOtherApps: true); return (a.runModal(), a.suppressionButton?.state == .on) }
    }
    private final class CopyablePromptBox: NSView {
        private let label: NSTextField
        init(text: String, width: CGFloat = 320) {
            label = NSTextField(wrappingLabelWithString: text)
            super.init(frame: NSRect(x: 0, y: 0, width: width, height: 100))
            wantsLayer = true; layer?.cornerRadius = 8; layer?.borderWidth = 1; layer?.masksToBounds = true
            label.isEditable = false; label.isSelectable = true; label.drawsBackground = false; label.isBezeled = false
            label.font = .systemFont(ofSize: 11.5); label.textColor = .labelColor; label.lineBreakMode = .byWordWrapping
            label.preferredMaxLayoutWidth = width - 20; label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
                label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            ])
            layoutSubtreeIfNeeded()
            frame = NSRect(x: 0, y: 0, width: width, height: max(56, ceil(fittingSize.height)))
            updateAppearanceColors()
        }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateAppearanceColors() }
        private func updateAppearanceColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                self.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
                self.layer?.borderColor = NSColor.separatorColor.cgColor
            }
        }
    }
    @discardableResult
    static func askWithCopyableText(_ title: String, _ msg: String, copyableText: String, buttons: [String], style: NSAlert.Style = .informational) -> NSApplication.ModalResponse {
        let a = NSAlert(); a.messageText = title; a.informativeText = msg; a.alertStyle = style
        buttons.forEach { a.addButton(withTitle: $0) }
        a.accessoryView = CopyablePromptBox(text: copyableText)
        return withSurfaceDismissed { NSApp.activate(ignoringOtherApps: true); return a.runModal() }
    }
}

enum Log {
    static let url: URL = {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); return d.appendingPathComponent("StayLid.log")
    }()
    private static let q = DispatchQueue(label: "staylid.log"), fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f }()
    static var disabled = false
    static func write(_ msg: String) {
        let now = Date()
        q.async {
            guard !disabled else { return }; let fm = FileManager.default
            if let sz = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, sz > 512 * 1024 {
                let old = url.appendingPathExtension("old"); try? fm.removeItem(at: old); try? fm.moveItem(at: url, to: old)
            }
            let data = Data("[\(fmt.string(from: now))] \(msg)\n".utf8)
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); h.closeFile() } else { try? data.write(to: url, options: .atomic) }
        }
    }
    static func flush() { q.sync {} }
    static func removeAll() { q.sync { disabled = true; try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: url.appendingPathExtension("old")) } }
}

@discardableResult func runWithReason(_ path: String, _ args: [String]) -> (status: Int32, reason: Process.TerminationReason, output: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, .exit, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, p.terminationReason, String(decoding: data, as: UTF8.self))
}

@discardableResult func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
    let r = runWithReason(path, args)
    return (r.status, r.output)
}


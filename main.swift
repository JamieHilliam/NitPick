// NitPick — switches the XDR display preset while DaVinci Resolve or Final Cut Pro runs,
// and puts your normal preset back when they close.
// Uses Apple's private MonitorPanel.framework (the same thing System Settings › Displays › Presets uses).

import Cocoa
import ServiceManagement

// MARK: - Display preset wrapper (private API via KVC / selectors)

final class Presets {
    private let mgr: NSObject?

    init() {
        _ = dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_NOW)
        if let cls = NSClassFromString("MPDisplayMgr") as? NSObject.Type { mgr = cls.init() } else { mgr = nil }
    }

    /// First display that supports reference presets (the built-in XDR or a Pro Display XDR).
    private var display: NSObject? {
        guard let ds = mgr?.value(forKey: "displays") as? [NSObject] else { return nil }
        return ds.first { ($0.value(forKey: "hasPresets") as? Bool) == true }
    }

    var available: Bool { display != nil }

    private var all: [NSObject] { (display?.value(forKey: "presets") as? [NSObject]) ?? [] }

    /// Named presets only (skips the empty "Preset #N" slots).
    var names: [String] {
        all.compactMap { $0.value(forKey: "presetName") as? String }
           .filter { !$0.hasPrefix("Preset #") }
    }

    var active: String? {
        (display?.value(forKey: "activePreset") as? NSObject)?.value(forKey: "presetName") as? String
    }

    @discardableResult
    func activate(_ name: String) -> Bool {
        guard let d = display,
              let p = all.first(where: { ($0.value(forKey: "presetName") as? String) == name }) else { return false }
        if active == name { return true }
        d.perform(NSSelectorFromString("setActivePreset:"), with: p)
        return true
    }
}

// MARK: - Settings

enum Key {
    static let enabled = "enabled", gradePreset = "gradePreset", savedPreset = "savedPreset"
    static let frontmostOnly = "frontmostOnly"
    static let resolveCheck = "resolveCheck", resolveTarget = "resolveTarget"
}

// MARK: - Resolve project checker (runs the bundled Python script)

struct CheckResult: Decodable {
    struct Issue: Decodable { let msg: String; let key: String? }
    let project: String?; let target: String?; let want: String?
    let issues: [Issue]?; let error: String?
}

enum ResolveChecker {
    static var script: String? { Bundle.main.path(forResource: "Check Grade Settings", ofType: "py") }
    static var python: String? {
        ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func run(target: String, fix: Bool, done: @escaping (CheckResult?) -> Void) {
        guard let py = python, let sc = script else { done(nil); return }
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: py)
            p.arguments = ["-I", sc, "--json", "--target", target] + (fix ? ["--fix"] : [])
            let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
            try? p.run(); p.waitUntilExit()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let line = String(data: data, encoding: .utf8)?.split(separator: "\n").last.map(String.init) ?? ""
            let r = try? JSONDecoder().decode(CheckResult.self, from: Data(line.utf8))
            DispatchQueue.main.async { done(r) }
        }
    }
}

let defaultGradePreset = "HDTV Video (BT.709-BT.1886)"
let fallbackNormal = "Apple XDR Display (P3-1600 nits)"

let gradingApps: [String: String] = [
    "com.blackmagic-design.DaVinciResolve": "DaVinci Resolve",
    "com.blackmagic-design.DaVinciResolveLite": "DaVinci Resolve",
    "com.blackmagic-design.DaVinciResolveStudio": "DaVinci Resolve Studio",
    "com.apple.FinalCut": "Final Cut Pro",
    "com.apple.FinalCutTrial": "Final Cut Pro",
]

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let presets = Presets()
    let ud = UserDefaults.standard
    var item: NSStatusItem!
    var inGradingMode = false

    var enabled: Bool { ud.bool(forKey: Key.enabled) }
    var frontmostOnly: Bool { ud.bool(forKey: Key.frontmostOnly) }
    var gradePreset: String { ud.string(forKey: Key.gradePreset) ?? defaultGradePreset }
    var resolveCheck: Bool { ud.bool(forKey: Key.resolveCheck) }
    var resolveTarget: String { ud.string(forKey: Key.resolveTarget) ?? "web" }

    // Resolve project checking state
    var promptedProjects = Set<String>()   // projects we've already nagged about this Resolve session
    var lastAutoCheck = Date.distantPast
    var checking = false

    func applicationDidFinishLaunching(_ n: Notification) {
        ud.register(defaults: [Key.enabled: true, Key.frontmostOnly: false,
                               Key.resolveCheck: true, Key.resolveTarget: "web"])

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu(); menu.delegate = self
        item.menu = menu

        // If we were killed while grading, the display may still be in the grade preset.
        inGradingMode = presets.active == gradePreset && ud.string(forKey: Key.savedPreset) != nil

        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification] {
            nc.addObserver(self, selector: #selector(evaluate), name: name, object: nil)
        }
        nc.addObserver(self, selector: #selector(appActivated(_:)),
                       name: NSWorkspace.didActivateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appTerminated(_:)),
                       name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        evaluate()
    }

    func isResolve(_ n: Notification) -> Bool {
        let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        return a?.bundleIdentifier?.hasPrefix("com.blackmagic-design.DaVinciResolve") == true
    }

    @objc func appTerminated(_ n: Notification) { if isResolve(n) { promptedProjects.removeAll() } }

    /// Each time you switch to Resolve (max every 20s), check the open project quietly;
    /// only speak up if something's wrong and we haven't asked about that project yet.
    @objc func appActivated(_ n: Notification) {
        guard resolveCheck, isResolve(n), !checking, Date().timeIntervalSince(lastAutoCheck) > 20 else { return }
        lastAutoCheck = Date()
        checkResolve(manual: false)
    }

    func checkResolve(manual: Bool) {
        checking = true
        ResolveChecker.run(target: resolveTarget, fix: false) { [self] r in
            checking = false
            guard let r, r.error == nil, let project = r.project else {
                if manual { alert("Couldn't check Resolve", r?.error ?? "Is DaVinci Resolve open with a project loaded? (Python 3 is also needed.)") }
                return
            }
            let issues = r.issues ?? []
            if issues.isEmpty {
                if manual { alert("✅ \(project) looks good", "Set up for \(resolveTarget.uppercased()) (\(r.want ?? "")).") }
                return
            }
            if !manual && promptedProjects.contains(project) { return }
            promptedProjects.insert(project)

            let a = NSAlert()
            a.messageText = "Resolve: \(project) isn't set up for \(resolveTarget.uppercased()) (\(r.want ?? ""))"
            a.informativeText = issues.map { "• " + $0.msg }.joined(separator: "\n")
            let fixable = issues.contains { $0.key != nil }
            if fixable { a.addButton(withTitle: "Fix it") }
            a.addButton(withTitle: fixable ? "Not now" : "OK")
            NSApp.activate(ignoringOtherApps: true)
            if fixable && a.runModal() == .alertFirstButtonReturn {
                ResolveChecker.run(target: resolveTarget, fix: true) { [self] r2 in
                    let left = r2?.issues ?? []
                    alert(left.isEmpty ? "✅ Fixed \(project)" : "Fixed what I could",
                          left.isEmpty ? "Project settings updated." : left.map { "• " + $0.msg }.joined(separator: "\n"))
                }
            } else if !fixable { a.runModal() }
        }
    }

    func alert(_ title: String, _ text: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text
        NSApp.activate(ignoringOtherApps: true); a.runModal()
    }

    func applicationWillTerminate(_ n: Notification) { exitGradingMode() }

    // MARK: Core logic

    func runningGradingApp() -> String? {
        let apps = frontmostOnly
            ? [NSWorkspace.shared.frontmostApplication].compactMap { $0 }
            : NSWorkspace.shared.runningApplications
        for a in apps { if let id = a.bundleIdentifier, let name = gradingApps[id] { return name } }
        return nil
    }

    @objc func evaluate() {
        if enabled, runningGradingApp() != nil { enterGradingMode() } else { exitGradingMode() }
        updateIcon()
    }

    func enterGradingMode() {
        guard !inGradingMode, presets.available else { return }
        let current = presets.active
        if current != gradePreset { ud.set(current, forKey: Key.savedPreset) }
        presets.activate(gradePreset)
        inGradingMode = true
    }

    func exitGradingMode() {
        guard inGradingMode else { return }
        // Only restore if the user hasn't switched presets by hand meanwhile.
        if presets.active == gradePreset {
            presets.activate(ud.string(forKey: Key.savedPreset) ?? fallbackNormal)
        }
        ud.removeObject(forKey: Key.savedPreset)
        inGradingMode = false
    }

    func updateIcon() {
        let symbol = inGradingMode ? "camera.filters" : "sun.max"
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "NitPick")
        item.button?.image?.isTemplate = true
        item.button?.toolTip = inGradingMode ? "NitPick: \(gradePreset)" : "NitPick: idle"
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ t: String, _ s: Selector?, _ on: Bool = false) -> NSMenuItem {
            let m = NSMenuItem(title: t, action: s, keyEquivalent: ""); m.target = self
            m.state = on ? .on : .off; menu.addItem(m); return m
        }

        guard presets.available else {
            _ = add("No display with reference presets found", nil)
            menu.addItem(.separator()); _ = add("Quit NitPick", #selector(quit)); return
        }

        let app = runningGradingApp()
        _ = add(inGradingMode ? "Grading mode ON (\(app ?? "manual"))" : "Idle — waiting for Resolve / Final Cut", nil)
        _ = add("Display: \(presets.active ?? "?")", nil)
        menu.addItem(.separator())

        _ = add("Auto-switch when Resolve / Final Cut is open", #selector(toggleEnabled), enabled)
        _ = add("Only while the editor is the front app", #selector(toggleFrontmost), frontmostOnly)

        let sub = NSMenu()
        for name in presets.names {
            let m = NSMenuItem(title: name, action: #selector(pickGradePreset(_:)), keyEquivalent: "")
            m.target = self; m.state = name == gradePreset ? .on : .off; sub.addItem(m)
        }
        let pick = NSMenuItem(title: "Grading preset", action: nil, keyEquivalent: ""); pick.submenu = sub
        menu.addItem(pick)

        menu.addItem(.separator())
        _ = add("Check Resolve project now", #selector(checkNow))
        _ = add("Check Resolve projects automatically", #selector(toggleResolveCheck), resolveCheck)
        let tsub = NSMenu()
        for (id, title) in [("web", "Web / Apple devices (Rec.709-A)"), ("tv", "TV / broadcast (Rec.709 Gamma 2.4)")] {
            let m = NSMenuItem(title: title, action: #selector(pickTarget(_:)), keyEquivalent: "")
            m.target = self; m.representedObject = id; m.state = id == resolveTarget ? .on : .off; tsub.addItem(m)
        }
        let tItem = NSMenuItem(title: "Delivering for", action: nil, keyEquivalent: ""); tItem.submenu = tsub
        menu.addItem(tItem)

        menu.addItem(.separator())
        _ = add(inGradingMode ? "Restore normal display now" : "Switch to grading preset now", #selector(manualToggle))
        _ = add("Launch at login", #selector(toggleLogin), SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        _ = add("Quit NitPick (restores display)", #selector(quit))
    }

    @objc func checkNow() { checkResolve(manual: true) }
    @objc func toggleResolveCheck() { ud.set(!resolveCheck, forKey: Key.resolveCheck) }
    @objc func pickTarget(_ s: NSMenuItem) {
        ud.set(s.representedObject as? String ?? "web", forKey: Key.resolveTarget)
        promptedProjects.removeAll()
    }

    @objc func toggleEnabled() { ud.set(!enabled, forKey: Key.enabled); evaluate() }
    @objc func toggleFrontmost() { ud.set(!frontmostOnly, forKey: Key.frontmostOnly); evaluate() }

    @objc func pickGradePreset(_ s: NSMenuItem) {
        let wasOn = inGradingMode
        ud.set(s.title, forKey: Key.gradePreset)
        if wasOn { presets.activate(s.title) }
        updateIcon()
    }

    @objc func manualToggle() {
        if inGradingMode { exitGradingMode() } else { enterGradingMode() }
        updateIcon()
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let a = NSAlert(); a.messageText = "Couldn't change Launch at login"
            a.informativeText = "\(error.localizedDescription)\n\nYou can add NitPick in System Settings › General › Login Items instead."
            a.runModal()
        }
    }

    @objc func quit() { exitGradingMode(); NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

import AppKit
import AVFoundation
import Carbon.HIToolbox
import Security
import DiveCore

enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/VoiceDive.log")
    private static let q = DispatchQueue(label: "log")
    /// Timings and lane names only; never what was on screen.
    static func note(_ s: String) {
        let line = "\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(s)\n"
        FileHandle.standardError.write(Data(line.utf8))
        q.async {
            if let h = try? FileHandle(forWritingTo: url) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close() }
            else { try? Data(line.utf8).write(to: url) }
        }
    }
}

/// What macOS only lets the user switch on.
enum Permission: String, CaseIterable, Identifiable {
    case hear, screen, control
    var id: String { rawValue }
    var granted: Bool { switch self { case .hear: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized; case .screen: CGPreflightScreenCaptureAccess(); case .control: AXIsProcessTrusted() } }
    /// Its name in System Settings.
    var pane: String { switch self { case .hear: L("麦克风", "Microphone"); case .screen: L("录屏与系统录音", "Screen & System Audio Recording"); case .control: L("辅助功能", "Accessibility") } }
    var symbol: String { switch self { case .hear: "mic.fill"; case .screen: "macwindow"; case .control: "cursorarrow.click.2" } }
    var why: String { switch self { case .hear: L("听你说话。识别在本机完成，录音不上传", "Hears you. Speech becomes text on this Mac"); case .screen: L("看见窗口里的按钮和文字", "Sees the buttons and text in your windows"); case .control: L("替你点击、打字、滚动，也用来认出 Q + 空格", "Clicks, types and scrolls for you, and notices Q + Space") } }
    static var missing: [Permission] { allCases.filter { !$0.granted } }
    /// Asks through macOS the first time; after that only System Settings can change the answer.
    func ask() {
        switch self {
        case .hear: if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in } } else { openSettings() }
        case .screen: CGRequestScreenCaptureAccess(); openSettings()
        case .control: _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary); openSettings()
        }
    }
    func openSettings() {
        let p = switch self { case .hear: "Privacy_Microphone"; case .screen: "Privacy_ScreenCapture"; case .control: "Privacy_Accessibility" }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(p)")!)
    }
    /// Screen access only takes effect in a new process.
    static func relaunch() {
        let c = NSWorkspace.OpenConfiguration(); c.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { _, _ in DispatchQueue.main.async { NSApp.terminate(nil) } }
    }
}

enum Keychain {
    static let service = "com.local.voicedive", defaultAccount = "api-key"
    private static func base(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }
    /// Set for test runs, which get the key on standard input: an unsigned build reading the keychain makes macOS ask for the password every time.
    nonisolated(unsafe) static var given: String?
    static func read(account: String = defaultAccount) -> String? {
        if let given { return given }
        var q = base(account); q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(account: String = defaultAccount) {
        if given != nil { given = ""; return }
        SecItemDelete(base(account) as CFDictionary)
    }
    @discardableResult static func write(_ s: String, account: String = defaultAccount) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if given != nil { given = trimmed; return true }
        SecItemDelete(base(account) as CFDictionary)
        guard !trimmed.isEmpty else { return true }
        var q = base(account); q[kSecValueData] = Data(trimmed.utf8)
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

/// Global shortcut / push-to-talk handler. Supports Q+Space, ⌥+Space, ⌘⇧+Space, and Right ⌥ / Right ⌘ push-to-talk.
/// Runs on its own thread so a busy window never holds up typing; requires Accessibility permission.
final class Hotkey: @unchecked Sendable {
    /// On events that were kept back and are now handed on, so that they are not looked at twice.
    static let tag: Int64 = 0x564457
    static var currentMode: HotkeyMode {
        HotkeyMode(rawValue: UserDefaults.standard.string(forKey: "hotkeyMode") ?? "") ?? .qSpace
    }
    /// Optional diagnostic observer used by the Settings UI to show live modifier key presses.
    nonisolated(unsafe) static var onModifierDiagnostic: ((String) -> Void)?
    private var chord = Chord(), kept: [CGEvent] = [], qCode: Int64 = -1   // only touched on the thread
    private var pttDown = false, pttDirty = false
    private var pttDownAt = 0.0
    private var tap: CFMachPort?, timer: CFRunLoopTimer?
    private let fire: () -> Void
    private let onPTT: ((Bool, Bool) -> Void)?   // (pressed, cancelledByOtherKey)

    init(_ f: @escaping () -> Void, onPTT: ((Bool, Bool) -> Void)? = nil) {
        fire = f; self.onPTT = onPTT
        let t = Thread { [self] in while true { if open() { CFRunLoopRun() }; Thread.sleep(forTimeInterval: 1) } }
        t.name = "shortcut"; t.qualityOfService = .userInteractive; t.start()
    }

    private func open() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let what = CGEventMask(
            1 << CGEventType.keyDown.rawValue
            | 1 << CGEventType.keyUp.rawValue
            | 1 << CGEventType.flagsChanged.rawValue
        )
        guard let p = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: what, callback: { proxy, type, e, me in
            Unmanaged<Hotkey>.fromOpaque(me!).takeUnretainedValue().take(proxy, type, e) ? Unmanaged.passUnretained(e) : nil
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { Log.note("shortcut: macOS refused"); return false }
        tap = p; let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, p, 0), .commonModes)
        timer = CFRunLoopTimerCreateWithHandler(nil, .greatestFiniteMagnitude, 1e9, 0, 0) { [self] _ in follow(chord.tick(at: CACurrentMediaTime()), nil); wait() }
        CFRunLoopAddTimer(loop, timer, .commonModes)
        // Without the permission the keyboard would be stuck behind this, so it steps aside and waits for it to come back.
        CFRunLoopAddTimer(loop, CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 3, 3, 0, 0) { [self] t in if !AXIsProcessTrusted() { CFRunLoopTimerInvalidate(t); close() } }, .commonModes)
        Log.note("shortcut ready (\(Self.currentMode.rawValue))"); return true
    }
    private func close() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let timer { CFRunLoopTimerInvalidate(timer) }
        tap = nil; timer = nil; chord = Chord(); kept = []; pttDown = false; pttDirty = false; CFRunLoopStop(CFRunLoopGetCurrent()); Log.note("shortcut: permission withdrawn")
    }

    /// Whether the event goes on to the app it was meant for.
    private func take(_ proxy: CGEventTapProxy, _ type: CGEventType, _ e: CGEvent) -> Bool {
        guard type == .keyDown || type == .keyUp || type == .flagsChanged else {   // macOS switches a tap off when it seems slow
            follow(Chord.Verdict(release: true), nil); chord = Chord(); pttDown = false; pttDirty = false
            if let tap, AXIsProcessTrusted() { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        if [Hands.tag, Self.tag].contains(e.getIntegerValueField(.eventSourceUserData)) { return true }

        let mode = Self.currentMode
        let code = e.getIntegerValueField(.keyboardEventKeycode)

        if type == .flagsChanged, let diag = Self.onModifierDiagnostic {
            let raw = e.flags.rawValue
            let name: String = switch Int(code) {
            case kVK_RightOption: L("右 ⌥ Option", "Right ⌥ Option")
            case kVK_Option: L("左 ⌥ Option", "Left ⌥ Option")
            case kVK_RightCommand: L("右 ⌘ Command", "Right ⌘ Command")
            case kVK_Command: L("左 ⌘ Command", "Left ⌘ Command")
            case kVK_Function: "Fn / 🌐"
            case kVK_Shift: L("左 ⇧ Shift", "Left ⇧ Shift")
            case kVK_RightShift: L("右 ⇧ Shift", "Right ⇧ Shift")
            case kVK_Control, kVK_RightControl: "⌃ Control"
            default: "keyCode \(code)"
            }
            let down = (raw & (0x08 | 0x10 | 0x20 | 0x40)) != 0 || !e.flags.intersection([.maskAlternate, .maskCommand, .maskSecondaryFn, .maskShift, .maskControl]).isEmpty
            let msg = "\(name) (code \(code)) \(down ? L("按下", "DOWN") : L("松开", "UP"))"
            DispatchQueue.main.async { diag(msg) }
        }

        if mode != .qSpace, !kept.isEmpty { follow(Chord.Verdict(release: true), proxy); chord = Chord() }

        switch mode {
        case .qSpace:
            guard type == .keyDown || type == .keyUp else { return true }
            let now = CACurrentMediaTime(), v: Chord.Verdict
            if type == .keyUp { v = chord.lift(code == Int64(kVK_Space) ? .space : code == qCode ? .q : .other, at: now) }
            else {
                let plain = e.flags.isDisjoint(with: [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn])
                let k: Chord.Key = code == Int64(kVK_Space) ? .space : isQ(e, code) ? .q : .other
                if k == .q { qCode = code }
                v = chord.press(k, plain: plain, again: e.getIntegerValueField(.keyboardEventAutorepeat) != 0, at: now)
            }
            follow(v, proxy); if v.fate == .keep, let c = e.copy() { kept.append(c) }
            wait(); return v.fate == .pass

        case .optionSpace:
            guard type == .keyDown, code == Int64(kVK_Space), e.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return true }
            let mods = e.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
            if mods == [.maskAlternate] { DispatchQueue.main.async(execute: fire); return false }
            return true

        case .cmdShiftSpace:
            guard type == .keyDown, code == Int64(kVK_Space), e.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return true }
            let mods = e.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
            if mods == [.maskCommand, .maskShift] { DispatchQueue.main.async(execute: fire); return false }
            return true

        case .pttRightOption, .pttAnyOption, .pttRightCommand, .pttFn:
            if type == .keyDown, pttDown {
                // User pressed a combo shortcut (e.g. Option+Space / Right Cmd+C); abort push-to-talk cleanly.
                if !pttDirty {
                    pttDirty = true
                    Log.note("ptt cancelled by key \(code)")
                    if let cb = onPTT { DispatchQueue.main.async { cb(false, true) } }
                }
                return true
            }
            guard type == .flagsChanged else { return true }
            // Check exact device-dependent modifier masks as well as keycodes so both built-in and external keyboards work reliably.
            let raw = e.flags.rawValue
            let pressed: Bool
            switch mode {
            case .pttRightOption:
                guard code == Int64(kVK_RightOption) || pttDown else { return true }
                let rightAltMask = (raw & 0x00000040) != 0   // NX_DEVICERALTKEYMASK
                let leftAltMask = (raw & 0x00000020) != 0    // NX_DEVICELALTKEYMASK
                pressed = rightAltMask || (code == Int64(kVK_RightOption) && e.flags.contains(.maskAlternate) && !leftAltMask)
            case .pttAnyOption:
                guard code == Int64(kVK_RightOption) || code == Int64(kVK_Option) || pttDown else { return true }
                pressed = e.flags.contains(.maskAlternate)
            case .pttRightCommand:
                guard code == Int64(kVK_RightCommand) || pttDown else { return true }
                let rightCmdMask = (raw & 0x00000010) != 0   // NX_DEVICERCMDKEYMASK
                let leftCmdMask = (raw & 0x00000008) != 0    // NX_DEVICELCMDKEYMASK
                pressed = rightCmdMask || (code == Int64(kVK_RightCommand) && e.flags.contains(.maskCommand) && !leftCmdMask)
            case .pttFn:
                guard code == Int64(kVK_Function) || pttDown else { return true }
                pressed = e.flags.contains(.maskSecondaryFn)
            default:
                return true
            }
            // Abort if user adds another modifier while holding PTT.
            let extraMods: CGEventFlags = switch mode {
            case .pttRightOption, .pttAnyOption: [.maskCommand, .maskControl, .maskShift]
            case .pttRightCommand: [.maskAlternate, .maskControl, .maskShift]
            case .pttFn: [.maskCommand, .maskAlternate, .maskControl, .maskShift]
            default: []
            }
            if pressed, !e.flags.isDisjoint(with: extraMods) {
                if pttDown, !pttDirty {
                    pttDirty = true
                    if let cb = onPTT { DispatchQueue.main.async { cb(false, true) } }
                }
                return true
            }
            if pressed, !pttDown {
                pttDown = true; pttDirty = false; pttDownAt = CACurrentMediaTime()
                Log.note("ptt down (\(mode.rawValue), code \(code))")
                if let cb = onPTT { DispatchQueue.main.async { cb(true, false) } }
            } else if !pressed, pttDown {
                let dirty = pttDirty
                let heldMs = Int((CACurrentMediaTime() - pttDownAt) * 1000)
                pttDown = false; pttDirty = false
                Log.note("ptt up (\(mode.rawValue), held \(heldMs) ms, dirty=\(dirty))")
                if !dirty, let cb = onPTT { DispatchQueue.main.async { cb(false, false) } }
            }
            return true
        }
    }
    /// The key that writes a Q, wherever this keyboard has it; on one without Latin letters, the key where it usually is.
    private func isQ(_ e: CGEvent, _ code: Int64) -> Bool {
        var n = 0, c: [UniChar] = [0, 0]; e.keyboardGetUnicodeString(maxStringLength: 2, actualStringLength: &n, unicodeString: &c)
        guard n == 1, let u = UnicodeScalar(c[0]), u.isASCII, u.properties.isAlphabetic else { return code == Int64(kVK_ANSI_Q) }
        return u == "q" || u == "Q"
    }
    private func follow(_ v: Chord.Verdict, _ proxy: CGEventTapProxy?) {
        if v.release { for e in kept { if let proxy { e.tapPostEvent(proxy) } else { e.setIntegerValueField(.eventSourceUserData, value: Self.tag); e.post(tap: .cgSessionEventTap) } } }
        if v.release || v.fire { kept = [] }
        if v.fire { DispatchQueue.main.async(execute: fire) }
    }
    private func wait() { if let timer { CFRunLoopTimerSetNextFireDate(timer, chord.due.map { CFAbsoluteTimeGetCurrent() + max(0, $0 - CACurrentMediaTime()) } ?? .greatestFiniteMagnitude) } }
}

/// Installed apps by every name a person might say.
final class AppIndex {
    private var shown: [(zh: String, en: String)] = []
    /// Every app as it is called in the current language.
    var names: [String] { shown.map { L($0.zh, $0.en) } }
    private var byName: [String: URL] = [:]
    init() {
        let fm = FileManager.default
        var seenURLs = Set<String>()
        func addApp(at u: URL, name: String) {
            let std = u.standardizedFileURL
            guard seenURLs.insert(std.path).inserted else { return }
            let shown = fm.displayName(atPath: std.path).replacingOccurrences(of: ".app", with: "")
            let bare = String(name.dropLast(4))
            self.shown.append((shown, bare))
            for n in Set([shown, bare] + Self.chinese(std)) { byName[Self.norm(n)] = std }
        }
        func scan(_ dir: String, depth: Int, only: String? = nil) {
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                if let only, f != only { continue }
                guard !f.hasPrefix(".") else { continue }
                let u = URL(fileURLWithPath: dir).appending(path: f)
                if f.hasSuffix(".app") {
                    addApp(at: u, name: f)
                } else if depth > 0 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                        scan(u.path, depth: depth - 1)
                    }
                }
            }
        }
        scan("/Applications", depth: 2)
        scan("/System/Applications", depth: 1)
        scan(NSHomeDirectory() + "/Applications", depth: 2)
        scan("/System/Library/CoreServices/Finder.app/..", depth: 0, only: "Finder.app")
        let alias = ["设置": "系统设置", "系统偏好设置": "系统设置", "chrome": "googlechrome", "谷歌浏览器": "googlechrome", "vscode": "visualstudiocode", "文件管理器": "访达", "finder": "访达", "safari": "safari浏览器", "wechat": "微信", "音乐": "音乐", "便签": "便笺", "settings": "systemsettings", "preferences": "systemsettings", "systempreferences": "systemsettings", "feishu": "lark", "飞书": "lark", "word": "microsoftword", "excel": "microsoftexcel", "powerpoint": "microsoftpowerpoint", "outlook": "microsoftoutlook", "teams": "microsoftteams", "edge": "microsoftedge", "appletv": "tv", "applemusic": "music", "itunes": "music", "反重力": "antigravity", "t3code": "t3code(nightly)", "t3": "t3code(nightly)"]
        for (a, b) in alias where byName[Self.norm(a)] == nil { if let u = byName[Self.norm(b)] { byName[Self.norm(a)] = u } }
        for (name, ids) in Relay.bundles where byName[Self.norm(name)] == nil {
            if let u = ids.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first {
                byName[Self.norm(name)] = u.standardizedFileURL
            }
        }
        if let u = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) { for n in ["浏览器", "默认浏览器", "browser", "webbrowser"] { byName[n] = u } }
    }
    /// Chinese names from the app bundle itself, so they work whatever language this process runs in.
    static func chinese(_ u: URL) -> [String] {
        let r = u.appending(path: "Contents/Resources"); var out: [String] = []
        func take(_ d: [String: Any]?) { for k in ["CFBundleDisplayName", "CFBundleName"] { if let n = d?[k] as? String, !n.isEmpty { out.append(n) } } }
        if let t = NSDictionary(contentsOf: r.appending(path: "InfoPlist.loctable")) as? [String: Any] { for l in ["zh_CN", "zh-Hans"] { take(t[l] as? [String: Any]) } }
        for l in ["zh-Hans", "zh_CN"] { take(NSDictionary(contentsOf: r.appending(path: "\(l).lproj/InfoPlist.strings")) as? [String: Any]) }
        return out
    }
    static func norm(_ s: String) -> String { s.lowercased().filter { !$0.isWhitespace && $0 != "\u{200e}" } }
    /// Installed apps with bundle IDs for the privacy blacklist picker.
    var installedApps: [(name: String, bundleID: String)] {
        var seen = Set<String>(), out: [(String, String)] = []
        for u in Set(byName.values) {
            guard let id = Bundle(url: u)?.bundleIdentifier, seen.insert(id).inserted else { continue }
            let name = FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
            out.append((name, id))
        }
        return out.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }
    func url(_ n: String) -> URL? { byName[Self.norm(n)] }
    func resolve(_ n: String) -> String? { url(n).map { L(FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: ""), $0.deletingPathExtension().lastPathComponent) } }
}

import AppKit
import Combine
import SwiftUI
import DiveCore

@MainActor final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let agent = Agent()
    lazy var setup = Setup(agent.brain)
    var panel: Panel!, item: NSStatusItem!, welcome: WelcomeWindow?, settings: SettingsWindow?, hotkey: Hotkey!, watch: Any?
    private func entry(_ a: Selector?, _ key: String = "") -> NSMenuItem { let i = NSMenuItem(title: "", action: a, keyEquivalent: key); i.target = self; return i }
    private lazy var talk = entry(#selector(toggle))
    private lazy var window = entry(#selector(showOrHide))
    private lazy var voice = entry(#selector(speak))
    private lazy var ack = entry(nil)
    private lazy var ask = entry(#selector(askFirst))
    private lazy var memory = entry(#selector(openMemory))
    private lazy var profileMenu = entry(nil)
    private lazy var gatewayMenu = entry(nil)
    private lazy var prefs = entry(#selector(openSettings), ",")
    private lazy var set = entry(#selector(openSetup))
    private lazy var language = entry(nil)
    private lazy var stats = entry(nil)
    private let quit = NSMenuItem(title: "", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = Self.mainMenu()
        PrivacyStore.shared.reload()
        ProfileStore.shared.reload()
        MacroStore.shared.reload()
        if Keychain.given == nil { agent.books = URL.applicationSupportDirectory.appending(path: "VoiceDive/usage.json") }
        agent.silent = !(UserDefaults.standard.object(forKey: "voice") as? Bool ?? true)
        #if DEBUG || FILM
        Film.watch(agent)
        #endif
        panel = Panel { HUD(agent: agent, place: $0, start: { [weak self] in self?.toggle() }, setUp: { [weak self] in self?.openSetup() }, openSettings: { [weak self] in self?.openSettings() }) }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength); item.button?.image = Look.menuBar(on: false)
        let m = NSMenu(); m.delegate = self; m.autoenablesItems = false
        for i in [talk, .separator(), window, voice, ack, ask, .separator(), profileMenu, gatewayMenu, prefs, memory, set, language, .separator(), stats, quit] { m.addItem(i) }
        item.menu = m
        hotkey = Hotkey({ [weak self] in
            MainActor.assumeIsolated { self?.toggle() }
        }, onPTT: { [weak self] pressed, cancelled in
            MainActor.assumeIsolated {
                guard let self, Setup.finished else { return }
                if pressed { self.panel.show() }
                self.agent.handlePushToTalk(pressed: pressed, cancelled: cancelled)
            }
        })
        watch = agent.$mode.map { $0 != .off }.removeDuplicates().sink { [weak self] on in self?.item.button?.image = Look.menuBar(on: on) }
        if !Setup.finished, Permission.missing.isEmpty, agent.brain.isReady { Setup.finished = true }   // set up by an earlier version
        guard Setup.finished else { openSetup(); return }
        panel.show()   // stays when a session ends; only the menu puts it away
        if CommandLine.arguments.contains("--settings") { openSettings(); return }
        if !CommandLine.arguments.contains("--quiet") { toggle() }   // an update in the background must not switch the microphone on
    }
    func applicationWillTerminate(_ n: Notification) { if agent.mode != .off { agent.end() } }   // the last minutes count as well
    /// Opening the app again brings back whatever window belongs on the screen.
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { if let sw = settings { sw.makeKeyAndOrderFront(nil) } else if let w = welcome { w.makeKeyAndOrderFront(nil) } else if Setup.finished { panel.show() } else { openSetup() }; return false }

    func menuNeedsUpdate(_ m: NSMenu) {
        talk.title = agent.mode == .off ? L("开始说话", "Start Talking") : L("结束会话", "End Session"); talk.badge = NSMenuItemBadge(string: Hotkey.currentMode.badge); window.title = L("显示小窗", "Show Window"); voice.title = L("语音回复", "Spoken Replies"); ask.title = L("发送、删除、付款前先问我", "Ask Before Sending, Deleting or Paying")
        prefs.title = L("模型与网关设置…", "Model & Gateway Settings…")
        memory.title = L("记忆文档…", "Memory Document…"); set.title = L("首次引导与权限…", "Welcome Guide & Permissions…"); quit.title = L("退出 VoiceDive", "Quit VoiceDive")

        // Profiles submenu
        let activeName = ProfileStore.shared.active?.name ?? L("默认", "Default")
        profileMenu.title = L("配置档位：\(activeName)", "Profile: \(activeName)")
        let pm = NSMenu()
        for p in ProfileStore.shared.profiles {
            let i = entry(#selector(pickProfile))
            i.title = p.name; i.representedObject = p.id
            i.state = p.id == ProfileStore.shared.activeID ? .on : .off
            pm.addItem(i)
        }
        profileMenu.submenu = pm

        // Local Agent Gateway submenu
        gatewayMenu.title = L("本机智能体网关", "Local Agent Gateway")
        let gm = NSMenu()
        let startItem = entry(#selector(startGateway)); startItem.title = L("启动 / 重启网关", "Start / Restart Gateway")
        let stopItem = entry(#selector(stopGateway)); stopItem.title = L("停止网关", "Stop Gateway")
        let autoItem = entry(#selector(toggleGatewayAutostart)); autoItem.title = L("登录时自动启动（LaunchAgent）", "Start at Login (LaunchAgent)")
        autoItem.state = GatewayControl.isAutostartEnabled ? .on : .off
        for i in [startItem, stopItem, .separator(), autoItem] { gm.addItem(i) }
        gatewayMenu.submenu = gm
        agent.memory.reload(); let now = agent.memory.book.ack ?? Notebook.usualAck
        ack.title = L("应声：\(now)", "Answers With “\(now)”"); ack.submenu = list((Notebook.acks.contains(now) ? [] : [now]) + Notebook.acks, chosen: now, #selector(pickAck)); ack.submenu?.addItem(.separator())
        let other = entry(#selector(writeAck)); other.title = L("自己写一句…", "Something Else…"); ack.submenu?.addItem(other)
        language.title = L("语言 Language", "Language 语言"); language.submenu = list(Lang.allCases.map(\.name), chosen: Lang.current.name, #selector(pickLanguage))
        window.state = panel.isVisible ? .on : .off; voice.state = agent.silent ? .off : .on; ask.state = agent.askFirst ? .on : .off
        let sums = [(L("今天", "Today"), agent.ledger.total(days: 1)), (L("最近 7 天", "Last 7 Days"), agent.ledger.total(days: 7)), (L("全部", "All Time"), agent.ledger.total())].map { ($0, $1.summary) }, on = agent.mode != .off
        let m = NSMenu(); m.autoenablesItems = false; stats.title = L("用量统计", "Statistics"); stats.submenu = m
        for (t, s) in (agent.used.sessions > 0 ? [(on ? L("这次", "This Session") : L("上次", "Last Session"), agent.usedNow.text)] : []) + sums { let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.subtitle = s; m.addItem(i) }
    }
    private func list(_ titles: [String], chosen: String, _ a: Selector) -> NSMenu {
        let m = NSMenu(); for t in titles { let i = entry(a); i.title = t; i.state = t == chosen ? .on : .off; m.addItem(i) }; return m
    }
    @objc func pickAck(_ i: NSMenuItem) { if agent.memory.edit({ $0.answer(with: i.title) }) { agent.mouth.say(i.title, interrupt: true) } }
    @objc func writeAck() {
        let a = NSAlert(), f = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24)); f.stringValue = agent.memory.book.ack ?? Notebook.usualAck
        a.messageText = L("听到吩咐时说什么？", "What should it say when it hears you?"); a.informativeText = L("十二个字以内，例如“好的老板”。", "Up to 30 characters, for example “Yes, boss”."); a.accessoryView = f; a.window.initialFirstResponder = f
        a.addButton(withTitle: L("保存", "Save")); a.addButton(withTitle: L("取消", "Cancel")); NSApp.activate()
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let s = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if agent.memory.edit({ $0.answer(with: s) }) { agent.mouth.say(s, interrupt: true) } else { NSSound.beep() }
    }
    @objc func pickLanguage(_ i: NSMenuItem) { if let l = Lang.allCases.first(where: { $0.name == i.title }) { use(l) } }
    @objc func pickProfile(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        ProfileStore.shared.activate(id, brain: agent.brain)
        agent.keyless = !agent.brain.isReady
        agent.objectWillChange.send()
    }
    @objc func startGateway() { Task.detached { _ = GatewayControl.runScript("restart") } }
    @objc func stopGateway() { Task.detached { _ = GatewayControl.runScript("stop") } }
    @objc func toggleGatewayAutostart() {
        let next = !GatewayControl.isAutostartEnabled
        Task.detached { _ = GatewayControl.setAutostart(next) }
    }
    /// Changes everything at once: what is shown, said and listened for.
    private func use(_ l: Lang) {
        guard l != Lang.current else { return }
        if agent.mode != .off { agent.end() }
        Lang.current = l; UserDefaults.standard.set(l.rawValue, forKey: "lang"); NSApp.mainMenu = Self.mainMenu()
        agent.objectWillChange.send(); setup.objectWillChange.send(); Task { await Ear.fetch() }
    }

    @objc func toggle() {
        guard Setup.finished else { openSetup(); return }
        if agent.mode == .off { panel.show() }
        agent.toggle()
    }
    @objc func openSetup() {
        if agent.mode != .off { agent.end() }
        if let w = welcome { NSApp.activate(); w.makeKeyAndOrderFront(nil); return }
        if Setup.finished { setup.page = Permission.missing.isEmpty ? .model : .permissions }
        let icons = WelcomeWindow.icons(agent)
        let w = WelcomeWindow(Welcome(setup: setup, link: setup.link, agents: icons, example: { [agent] in agent.example }, language: { [weak self] in self?.use($0) }, done: { [weak self] in Setup.finished = true; self?.welcome?.close(); self?.toggle() }))
        w.closed = { [weak self] in
            guard let self else { return }
            self.welcome = nil; self.setup.rest()
            if self.settings == nil { NSApp.setActivationPolicy(.accessory) }
            if Setup.finished { self.setup.page = .hello; self.panel.show() }
        }
        welcome = w; setup.watch(); NSApp.setActivationPolicy(.regular); NSApp.activate(); w.makeKeyAndOrderFront(nil)
    }
    @objc func openSettings() {
        if let sw = settings { NSApp.activate(); sw.makeKeyAndOrderFront(nil); return }
        let sw = SettingsWindow(SettingsView(
            agent: agent,
            link: setup.link,
            openSetup: { [weak self] in self?.settings?.close(); self?.openSetup() },
            language: { [weak self] in self?.use($0) },
            onSaved: { [weak self] in
                self?.setup.objectWillChange.send()
                self?.agent.objectWillChange.send()
            }
        ))
        sw.closed = { [weak self] in
            guard let self else { return }
            self.settings = nil
            if self.welcome == nil { NSApp.setActivationPolicy(.accessory) }
        }
        settings = sw; NSApp.setActivationPolicy(.regular); NSApp.activate(); sw.makeKeyAndOrderFront(nil)
    }
    @objc func showOrHide() { if panel.isVisible { panel.orderOut(nil) } else { panel.show() } }
    @objc func askFirst() { agent.askFirst.toggle() }
    @objc func openMemory() { agent.memory.open() }
    @objc func speak() { agent.speak(agent.silent) }

    /// Without an Edit menu ⌘V does nothing, and a key has to be pasted.
    static func mainMenu() -> NSMenu {
        let m = NSMenu(), app = NSMenu(), edit = NSMenu(title: L("编辑", "Edit"))
        app.addItem(withTitle: L("模型与网关设置…", "Model & Gateway Settings…"), action: #selector(App.openSettings), keyEquivalent: ",")
        app.addItem(.separator())
        app.addItem(withTitle: L("退出 VoiceDive", "Quit VoiceDive"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for (t, a, k) in [(L("剪切", "Cut"), #selector(NSText.cut(_:)), "x"), (L("拷贝", "Copy"), #selector(NSText.copy(_:)), "c"), (L("粘贴", "Paste"), #selector(NSText.paste(_:)), "v"), (L("全选", "Select All"), #selector(NSText.selectAll(_:)), "a")] { edit.addItem(withTitle: t, action: a, keyEquivalent: k) }
        for s in [app, edit] { let i = NSMenuItem(); i.submenu = s; m.addItem(i) }
        return m
    }
}

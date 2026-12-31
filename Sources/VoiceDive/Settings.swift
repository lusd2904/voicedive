import AppKit
import SwiftUI
import DiveCore

/// Full-featured native macOS Settings window for VoiceDive (5 tabs covering models/profiles, interaction/TTS/gateway, memory/macros, privacy/permissions, and latency monitor).
struct SettingsView: View {
    @ObservedObject var agent: Agent
    @ObservedObject var link: Link
    @ObservedObject var profiles = ProfileStore.shared
    @ObservedObject var macros = MacroStore.shared
    @ObservedObject var privacy = PrivacyStore.shared
    @ObservedObject var metrics = MetricsStore.shared
    let openSetup: () -> Void
    let language: (Lang) -> Void
    let onSaved: () -> Void

    @State private var tab = 0

    // Tab 0: Profiles & Models
    @State private var selectedProfileID = ""
    @State private var profileName = ""
    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var decisionMode = DecisionMode.chatJSON
    @State private var fastModelsText = ""
    @State private var slowModel = ""
    @State private var visionModel = ""
    @State private var thinkingMode = ThinkingMode.auto
    @State private var keepWarm = false
    @State private var offlineOnly = false
    @State private var skipValidation = false
    @State private var screenshotMaxSide = 1024.0
    @State private var screenshotQuality = 0.7
    @State private var availableModels: [String] = []
    @State private var testing = false
    @State private var saving = false
    @State private var statusText = ""
    @State private var statusOK = true
    @State private var showOAuth = false

    // Tab 1: Hotkey, Pause, TTS, Gateway
    @State private var hotkeyMode = Hotkey.currentMode
    @State private var lastModifierSeen = ""
    @State private var pauseSeconds = 1.0
    @State private var ttsProvider = Mouth.provider
    @State private var ttsBaseURL = ""
    @State private var ttsModel = "tts-1"
    @State private var ttsVoice = "nova"
    @State private var ttsAPIKey = ""
    @State private var ttsSystemVoiceZh = ""
    @State private var ttsSystemVoiceEn = ""
    @State private var ttsRate: Float = Mouth.speechRate
    @State private var gatewayRunning = false
    @State private var gatewayAutostart = GatewayControl.isAutostartEnabled
    @State private var gatewayBusy = false
    @State private var gatewayNote = ""

    // Tab 2: Memory & Macros
    @State private var newWordHeard = ""
    @State private var newWordMeans = ""
    @State private var newFact = ""
    @State private var customAck = ""
    @State private var memoryTick = 0
    @State private var macroName = ""
    @State private var macroTriggers = ""
    @State private var macroKind = VoiceMacro.Kind.shell
    @State private var macroPayload = ""
    @State private var macroReply = ""
    @State private var macroSpeakOut = false

    // Tab 3: Privacy & Permissions
    @State private var missing = Permission.missing
    @State private var askFirst = false
    @State private var customBundleInput = ""

    private var brain: Brain { agent.brain }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text(L("模型与档位", "Models & Profiles")).tag(0)
                Text(L("交互与语音", "Voice & Gateway")).tag(1)
                Text(L("记忆与宏", "Memory & Macros")).tag(2)
                Text(L("隐私与权限", "Privacy & Perms")).tag(3)
                Text(L("耗时监控", "Monitor")).tag(4)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()

            Group {
                switch tab {
                case 0: modelsTab
                case 1: voiceAndGatewayTab
                case 2: memoryAndMacrosTab
                case 3: privacyTab
                default: monitorTab
                }
            }
        }
        .frame(width: 660, height: 600)
        .onAppear {
            loadAll()
            Hotkey.onModifierDiagnostic = { msg in lastModifierSeen = msg }
            Task {
                gatewayRunning = await GatewayControl.isRunning()
                if availableModels.isEmpty, brain.isReady, !offlineOnly {
                    await testAndFetchModels()
                }
            }
        }
        .onDisappear { Hotkey.onModifierDiagnostic = nil }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in
            let m = Permission.missing
            if m != missing { missing = m }
        }
    }

    private func loadAll() {
        profiles.reload(); macros.reload(); privacy.reload(); agent.memory.reload()
        if let active = profiles.active {
            loadProfileIntoForm(active)
        } else {
            baseURL = brain.apiBaseURLString
            apiKey = brain.key ?? ""
            decisionMode = brain.decisionMode
            fastModelsText = brain.fastModels.joined(separator: ", ")
            slowModel = brain.slowModel
            visionModel = brain.configuredVisionModel
            thinkingMode = brain.thinkingMode
            keepWarm = brain.keepWarmEnabled
            offlineOnly = brain.offlineOnly
        }
        let d = UserDefaults.standard
        let side = d.double(forKey: "screenshotMaxSide")
        screenshotMaxSide = [720.0, 1024.0, 1280.0].contains(side) ? side : 1024.0
        let qual = d.double(forKey: "screenshotQuality")
        screenshotQuality = [0.5, 0.7, 0.85].contains(qual) ? qual : 0.7

        hotkeyMode = Hotkey.currentMode
        pauseSeconds = agent.memory.book.pause ?? Endpointer().pause
        ttsProvider = Mouth.provider
        ttsBaseURL = d.string(forKey: "ttsBaseURL") ?? ""
        ttsModel = d.string(forKey: "ttsModel").flatMap { $0.isEmpty ? nil : $0 } ?? "tts-1"
        ttsVoice = d.string(forKey: "ttsVoice").flatMap { $0.isEmpty ? nil : $0 } ?? "nova"
        ttsAPIKey = Keychain.read(account: "tts-api-key") ?? ""
        ttsSystemVoiceZh = d.string(forKey: "ttsSystemVoiceZh") ?? ""
        ttsSystemVoiceEn = d.string(forKey: "ttsSystemVoiceEn") ?? ""
        ttsRate = Mouth.speechRate
        gatewayAutostart = GatewayControl.isAutostartEnabled

        customAck = agent.memory.book.ack ?? Notebook.usualAck
        askFirst = agent.askFirst
        missing = Permission.missing
    }

    private func loadProfileIntoForm(_ p: GatewayProfile) {
        selectedProfileID = p.id
        profileName = p.name
        baseURL = p.apiBaseURL
        apiKey = Keychain.read(account: p.keychainAccount) ?? ""
        decisionMode = p.decisionMode
        fastModelsText = p.fastModels.joined(separator: ", ")
        slowModel = p.slowModel
        visionModel = p.visionModel
        thinkingMode = p.thinkingMode
        keepWarm = p.keepWarm
        offlineOnly = p.offlineOnly
    }

    // MARK: Tab 0 - Models & Profiles

    private var modelsTab: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Profile bar
                    GroupBox(L("配置档位（一键切换多网关 / 纯离线模式）", "Profiles (One-Click Switching)")) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Picker(L("当前档位", "Profile"), selection: Binding(
                                    get: { selectedProfileID },
                                    set: { newID in
                                        if let p = profiles.profiles.first(where: { $0.id == newID }) {
                                            profiles.activate(p.id, brain: brain)
                                            loadProfileIntoForm(p)
                                            agent.keyless = !brain.isReady
                                            availableModels = []
                                            statusOK = true
                                            statusText = L("已切换至档位：\(p.name)", "Switched to profile: \(p.name)")
                                            onSaved()
                                            if !p.offlineOnly { Task { await testAndFetchModels() } }
                                        }
                                    }
                                )) {
                                    ForEach(profiles.profiles) { p in
                                        Text(p.name).tag(p.id)
                                    }
                                }.labelsHidden()

                                Button(L("新建档位", "New")) {
                                    let id = "profile-\(Int(Date.now.timeIntervalSince1970))"
                                    let p = GatewayProfile(
                                        id: id,
                                        name: L("自定义网关", "Custom Gateway"),
                                        apiBaseURL: Endpoint.defaultLocalBaseURL,
                                        decisionMode: .chatJSON,
                                        fastModels: [],
                                        slowModel: "",
                                        visionModel: "",
                                        thinkingMode: .auto,
                                        keepWarm: false,
                                        offlineOnly: false,
                                        keychainAccount: "api-key-\(id)"
                                    )
                                    profiles.upsert(p, activateNow: true, brain: brain)
                                    loadProfileIntoForm(p)
                                    availableModels = []
                                    statusOK = true
                                    statusText = L("已新建档位，填写地址和模型后点击保存", "Created profile; fill settings and click Save")
                                }.buttonStyle(.bordered).controlSize(.small)

                                if profiles.profiles.count > 1 {
                                    Button(L("删除", "Delete"), role: .destructive) {
                                        profiles.remove(id: selectedProfileID, brain: brain)
                                        if let a = profiles.active { loadProfileIntoForm(a) }
                                        agent.keyless = !brain.isReady
                                        onSaved()
                                    }.buttonStyle(.bordered).controlSize(.small)
                                }
                            }

                            HStack(spacing: 10) {
                                Text(L("档位名称", "Name")).font(.system(size: 12)).foregroundStyle(.secondary)
                                TextField(L("例如：9router 极速", "e.g. Primary Relay"), text: $profileName).textFieldStyle(.roundedBorder).font(.system(size: 12))
                                Toggle(L("纯离线口令模式（零网络外发）", "Offline Reflex Only (zero network)"), isOn: $offlineOnly).font(.system(size: 12))
                            }
                        }.padding(6)
                    }

                    if !offlineOnly {
                        // Endpoint & Key
                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("接口地址（Base URL）", "API Base URL")).font(.system(size: 12, weight: .semibold))
                            HStack(spacing: 8) {
                                TextField(Endpoint.defaultLocalBaseURL, text: $baseURL)
                                    .textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced))
                                Button {
                                    Task { await testAndFetchModels() }
                                } label: {
                                    if testing { ProgressView().controlSize(.small).frame(width: 90) }
                                    else { Text(L("拉取模型列表", "Fetch Models")) }
                                }.buttonStyle(.bordered).disabled(testing || baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text(L("API 密钥（可选，当前档位独立存入钥匙串）", "API Key (optional, isolated per profile in Keychain)")).font(.system(size: 12, weight: .semibold))
                            HStack(spacing: 8) {
                                SecureField(L("本地无鉴权网关可留空", "Leave empty for keyless local gateways"), text: $apiKey)
                                    .textFieldStyle(.roundedBorder).font(.system(size: 13))
                                if !apiKey.isEmpty { Button(L("清空", "Clear")) { apiKey = "" }.buttonStyle(.bordered) }
                            }
                        }

                        // Protocol & Thinking Mode
                        HStack(alignment: .top, spacing: 14) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(L("决策协议", "Decision Mode")).font(.system(size: 12, weight: .semibold))
                                Picker("", selection: $decisionMode) {
                                    Text("chat_json").tag(DecisionMode.chatJSON)
                                    Text("openrouter").tag(DecisionMode.openrouter)
                                }.pickerStyle(.segmented).labelsHidden().frame(width: 210)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(L("快脑/慢脑思考控制（加速响应）", "Thinking Suppression (Speedup)")).font(.system(size: 12, weight: .semibold))
                                Picker("", selection: $thinkingMode) {
                                    ForEach(ThinkingMode.allCases, id: \.self) { m in Text(m.label).tag(m) }
                                }.labelsHidden()
                            }
                        }

                        // Three-tier models
                        GroupBox(L("三档模型分流（快脑决策 / 文本慢脑 / 视觉慢脑）", "Three-Tier Model Routing")) {
                            VStack(alignment: .leading, spacing: 10) {
                                modelRow(
                                    title: L("1. 快脑决策模型（逗号分隔，按序回退）", "1. Fast Decision Models (comma-separated)"),
                                    placeholder: "agy-fast, claude-haiku, grok-4.7",
                                    text: $fastModelsText,
                                    isList: true
                                )
                                modelRow(
                                    title: L("2. 纯文本慢脑（对话、文字规划、选区改写）", "2. Text Slow Model (chat & planning)"),
                                    placeholder: "deepseek-v4.1-flash",
                                    text: $slowModel,
                                    isList: false
                                )
                                modelRow(
                                    title: L("3. 视觉慢脑（仅看截图时启用；留空则沿用文本慢脑）", "3. Vision Model (screenshots only; blank = slowModel)"),
                                    placeholder: L("留空沿用文本慢脑，或选多模态视觉模型", "Optional dedicated VLM model"),
                                    text: $visionModel,
                                    isList: false,
                                    allowEmpty: true
                                )
                            }.padding(6)
                        }

                        // Screenshot resolution & switches
                        HStack(spacing: 16) {
                            HStack(spacing: 6) {
                                Text(L("截图尺寸", "Screenshot")).font(.system(size: 12)).foregroundStyle(.secondary)
                                Picker("", selection: $screenshotMaxSide) {
                                    Text("720px").tag(720.0)
                                    Text("1024px").tag(1024.0)
                                    Text("1280px").tag(1280.0)
                                }.labelsHidden().frame(width: 92)
                            }
                            HStack(spacing: 6) {
                                Text(L("压缩质量", "Quality")).font(.system(size: 12)).foregroundStyle(.secondary)
                                Picker("", selection: $screenshotQuality) {
                                    Text("50%").tag(0.5)
                                    Text("70%").tag(0.7)
                                    Text("85%").tag(0.85)
                                }.labelsHidden().frame(width: 78)
                            }
                            Spacer()
                            Toggle(L("定期探活", "Keep-warm"), isOn: $keepWarm).font(.system(size: 12))
                            Toggle(L("跳过校验", "Skip check"), isOn: $skipValidation).font(.system(size: 12))
                        }

                        DisclosureGroup(L("高级：OpenRouter 浏览器 OAuth 授权（可选）", "Advanced: OpenRouter Browser OAuth"), isExpanded: $showOAuth) {
                            HStack {
                                Text(L("仅在使用 OpenRouter 官方账号时需要。", "Only needed for OpenRouter OAuth.")).font(.system(size: 12)).foregroundStyle(.secondary)
                                Spacer()
                                if link.step == .waiting {
                                    Button(L("取消授权", "Cancel")) { link.cancel() }.buttonStyle(.bordered).controlSize(.small)
                                } else {
                                    Button(L("在浏览器里连接", "Connect in Browser")) { link.start() }.buttonStyle(.bordered).controlSize(.small)
                                }
                            }.padding(.top, 4)
                        }.font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        Label(L("当前档位为纯离线模式：完全禁止一切外部模型网络请求，仅响应本机固定口令、本机智能体转告与自定义语音宏。", "Offline mode blocks all model network traffic. Only local reflexes, app relays, and custom macros run."), systemImage: "airplane.circle.fill")
                            .font(.system(size: 13)).foregroundStyle(.secondary).padding(12)
                            .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 10))
                    }
                }.padding(18)
            }

            Divider()

            HStack(spacing: 10) {
                if !statusText.isEmpty {
                    Image(systemName: statusOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(statusOK ? .green : .orange)
                    Text(statusText).font(.system(size: 12)).foregroundStyle(statusOK ? .secondary : .primary).lineLimit(2)
                } else {
                    Text(L("保存后立即生效，无需重启应用。", "Changes apply immediately without restarting.")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    Task { await saveModelSettings() }
                } label: {
                    if saving { ProgressView().controlSize(.small).frame(width: 72) }
                    else { Text(L("保存配置", "Save")) }
                }.buttonStyle(.borderedProminent).disabled(saving || (!offlineOnly && baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }.padding(.horizontal, 18).padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private func modelRow(title: String, placeholder: String, text: Binding<String>, isList: Bool, allowEmpty: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                if !availableModels.isEmpty {
                    Menu(L("从列表选用", "Pick Model")) {
                        if allowEmpty { Button(L("清空（沿用文本慢脑）", "Clear (inherit slowModel)")) { text.wrappedValue = "" }; Divider() }
                        ForEach(availableModels, id: \.self) { m in
                            Button(isList ? L("设为：\(m)", "Set: \(m)") : m) { text.wrappedValue = m }
                        }
                        if isList {
                            Divider()
                            ForEach(availableModels, id: \.self) { m in
                                Button(L("追加：\(m)", "Append: \(m)")) {
                                    let cur = Endpoint.parseModelList(text.wrappedValue)
                                    if !cur.contains(m) { text.wrappedValue = (cur + [m]).joined(separator: ", ") }
                                }
                            }
                        }
                    }.controlSize(.small)
                }
            }
            TextField(placeholder, text: text).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
            if !availableModels.isEmpty {
                let items = isList ? Endpoint.parseModelList(text.wrappedValue) : [text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }
                let missingItems = items.filter { !availableModels.contains($0) }
                if !missingItems.isEmpty {
                    Text(L("提示：\(missingItems.joined(separator: ", ")) 不在该接口 /models 列表中，请确认或点右侧选用。", "Note: \(missingItems.joined(separator: ", ")) not in /models list."))
                        .font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
        }
    }

    // MARK: Tab 1 - Voice, Hotkey, TTS & Local Gateway

    private var voiceAndGatewayTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox(L("唤醒快捷键 & 对讲机模式（立即生效）", "Global Hotkey & Push-to-Talk")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker(L("触发方式", "Mode"), selection: $hotkeyMode) {
                            ForEach(HotkeyMode.allCases, id: \.self) { m in Text(m.title).tag(m) }
                        }
                        .onChange(of: hotkeyMode) { _, v in
                            UserDefaults.standard.set(v.rawValue, forKey: "hotkeyMode")
                            UserDefaults.standard.synchronize()
                            Log.note("hotkey mode switched to \(v.rawValue)")
                            onSaved()
                        }
                        Text(hotkeyMode.isPushToTalk
                             ? L("对讲机模式：首次按住会预热麦克风（约 1 秒），就绪后保持静音待命；之后每次按住 0 毫秒开始收音、松手立刻发送。若外接键盘无独立右 ⌥，请选“任意 ⌥”或“Fn”。", "Push-to-Talk: first press warms up the mic and stays in muted standby; subsequent holds record in 0ms and send on release.")
                             : L("开关模式：按一次开始持续收听，再按一次结束会话。", "Toggle mode: press once to start listening, press again to stop."))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Image(systemName: lastModifierSeen.isEmpty ? "keyboard" : "checkmark.circle.fill")
                                .foregroundStyle(lastModifierSeen.isEmpty ? Color.secondary : Color.green)
                                .font(.system(size: 11))
                            Text(lastModifierSeen.isEmpty
                                 ? L("按键自检：现在按下右 ⌥ / 左 ⌥ / 右 ⌘ / Fn 可实时验证系统是否收到修饰键", "Key test: press Right ⌥ / Left ⌥ / Right ⌘ / Fn now to verify detection")
                                 : L("已检测到修饰键：\(lastModifierSeen)", "Detected: \(lastModifierSeen)"))
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        }

                        HStack {
                            Text(L("说完后停顿等待（非对讲机模式）", "End-of-speech pause")).font(.system(size: 12))
                            Spacer()
                            Picker("", selection: Binding(get: { pauseSeconds }, set: { v in
                                pauseSeconds = v
                                _ = agent.memory.edit { $0.wait(v) }
                            })) {
                                Text(L("极速 0.6 秒", "Fast 0.6 s")).tag(0.6)
                                Text(L("较快 0.8 秒", "Quicker 0.8 s")).tag(0.8)
                                Text(L("标准 1.0 秒", "Normal 1.0 s")).tag(1.0)
                                Text(L("从容 1.4 秒", "Relaxed 1.4 s")).tag(1.4)
                            }.labelsHidden().frame(width: 140)
                        }

                        HStack {
                            Text(L("界面与语音语言", "Language")).font(.system(size: 12))
                            Spacer()
                            Picker("", selection: Binding(get: { Lang.current }, set: { language($0) })) {
                                ForEach(Lang.allCases, id: \.self) { l in Text(l.name).tag(l) }
                            }.labelsHidden().frame(width: 140)
                        }
                    }.padding(6)
                }

                GroupBox(L("语音合成（TTS）", "Text-to-Speech (TTS)")) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Toggle(L("开启语音播报", "Enable spoken replies"), isOn: Binding(get: { !agent.silent }, set: { agent.speak($0) }))
                            Spacer()
                            Picker("", selection: Binding(get: { ttsProvider }, set: { v in
                                ttsProvider = v; UserDefaults.standard.set(v, forKey: "ttsProvider")
                            })) {
                                Text(L("macOS 系统语音（离线零延迟）", "macOS System Voice")).tag("system")
                                Text(L("OpenAI 兼容 /audio/speech（自然语音）", "OpenAI /audio/speech TTS")).tag("openai")
                            }.labelsHidden().frame(width: 260)
                        }

                        if ttsProvider == "system" {
                            HStack {
                                Text(L("中文声线", "Chinese Voice")).font(.system(size: 12)).frame(width: 72, alignment: .leading)
                                Picker("", selection: Binding(get: { ttsSystemVoiceZh }, set: { v in
                                    ttsSystemVoiceZh = v; UserDefaults.standard.set(v, forKey: "ttsSystemVoiceZh")
                                })) {
                                    Text(L("自动最佳", "Auto Best")).tag("")
                                    ForEach(Mouth.systemVoices(for: "zh"), id: \.id) { v in Text(v.name).tag(v.id) }
                                }.labelsHidden()
                            }
                            HStack {
                                Text(L("语速", "Rate")).font(.system(size: 12)).frame(width: 72, alignment: .leading)
                                Slider(value: Binding(get: { Double(ttsRate) }, set: { v in
                                    ttsRate = Float(v); UserDefaults.standard.set(Float(v), forKey: "ttsRate")
                                }), in: 0.4...0.7)
                                Text(String(format: "%.2f", ttsRate)).font(.system(size: 11, design: .monospaced)).frame(width: 36)
                            }
                        } else {
                            HStack(spacing: 8) {
                                Text(L("TTS 地址", "TTS URL")).font(.system(size: 12)).frame(width: 68, alignment: .leading)
                                TextField(L("留空则复用当前模型 Base URL", "Leave blank to reuse API Base URL"), text: $ttsBaseURL)
                                    .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                                    .onChange(of: ttsBaseURL) { _, v in UserDefaults.standard.set(v, forKey: "ttsBaseURL") }
                            }
                            HStack(spacing: 8) {
                                Text(L("模型 / 音色", "Model / Voice")).font(.system(size: 12)).frame(width: 68, alignment: .leading)
                                TextField("tts-1", text: $ttsModel).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                                    .onChange(of: ttsModel) { _, v in UserDefaults.standard.set(v, forKey: "ttsModel") }
                                TextField("nova", text: $ttsVoice).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced)).frame(width: 120)
                                    .onChange(of: ttsVoice) { _, v in UserDefaults.standard.set(v, forKey: "ttsVoice") }
                            }
                            HStack(spacing: 8) {
                                Text(L("TTS 密钥", "TTS Key")).font(.system(size: 12)).frame(width: 68, alignment: .leading)
                                SecureField(L("留空则复用当前档位 API 密钥", "Optional; blank reuses profile API key"), text: $ttsAPIKey)
                                    .textFieldStyle(.roundedBorder).font(.system(size: 12))
                                    .onChange(of: ttsAPIKey) { _, v in
                                        if v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Keychain.delete(account: "tts-api-key") }
                                        else { _ = Keychain.write(v, account: "tts-api-key") }
                                    }
                            }
                        }

                        HStack {
                            Button(L("试听语音效果", "Test Voice")) {
                                agent.mouth.say(L("你好，这是 VoiceDive 语音播报测试，一切准备就绪。", "Hello, this is a VoiceDive speech test."), interrupt: true)
                            }.buttonStyle(.bordered).controlSize(.small)
                            Text(L("短应声默认走系统零延迟语音，长回复走所选 TTS（失败自动降级）。", "Short acks stay instant on system voice; longer replies use chosen TTS with fallback.")).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }.padding(6)
                }

                GroupBox(L("本机智能体网关（127.0.0.1:\(GatewayControl.gatewayPort)/v1 · agy / claude / codex / grok）", "Local Agent Gateway")) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Circle().fill(gatewayRunning ? .green : .secondary).frame(width: 9, height: 9)
                            Text(gatewayRunning ? L("运行中", "Running") : L("未启动", "Stopped")).font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Button(gatewayRunning ? L("重启", "Restart") : L("启动网关", "Start")) {
                                runGatewayAction(gatewayRunning ? "restart" : "start")
                            }.buttonStyle(.borderedProminent).controlSize(.small).disabled(gatewayBusy)
                            if gatewayRunning {
                                Button(L("停止", "Stop")) { runGatewayAction("stop") }.buttonStyle(.bordered).controlSize(.small).disabled(gatewayBusy)
                            }
                        }
                        HStack {
                            Toggle(L("登录 macOS 时自动启动本地智能体网关（LaunchAgent）", "Start gateway automatically at macOS login (LaunchAgent)"), isOn: Binding(
                                get: { gatewayAutostart },
                                set: { enabled in
                                    gatewayBusy = true
                                    Task.detached {
                                        let res = GatewayControl.setAutostart(enabled)
                                        let auto = GatewayControl.isAutostartEnabled
                                        let alive = await GatewayControl.isRunning()
                                        await MainActor.run {
                                            gatewayBusy = false
                                            gatewayAutostart = auto
                                            gatewayRunning = alive
                                            gatewayNote = res.message
                                        }
                                    }
                                }
                            )).font(.system(size: 12)).disabled(gatewayBusy)
                        }
                        if !gatewayNote.isEmpty {
                            Text(gatewayNote).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }.padding(6)
                }
            }.padding(18)
        }
    }

    private func runGatewayAction(_ action: String) {
        gatewayBusy = true
        Task.detached {
            let res = GatewayControl.runScript(action)
            let alive = await GatewayControl.isRunning()
            await MainActor.run {
                gatewayBusy = false
                gatewayRunning = alive
                gatewayNote = res.output.components(separatedBy: .newlines).first ?? ""
            }
        }
    }

    // MARK: Tab 2 - Memory & Custom Voice Macros

    private var memoryAndMacrosTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                let _ = memoryTick
                GroupBox(L("记忆与口音纠错词（同步至记忆文档）", "Memory & Pronunciation Words")) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text(L("应声词", "Ack")).font(.system(size: 12, weight: .medium))
                            TextField(Notebook.usualAck, text: $customAck).textFieldStyle(.roundedBorder).frame(width: 160)
                            Button(L("保存应声", "Save")) {
                                if agent.memory.edit({ $0.answer(with: customAck) }) { memoryTick += 1 }
                            }.buttonStyle(.bordered).controlSize(.small)
                            Spacer()
                            Button(L("打开原始 Markdown…", "Open Markdown…")) { agent.memory.open() }.buttonStyle(.bordered).controlSize(.small)
                        }

                        Divider()

                        Text(L("口音纠错词（听到的 → 正确写法）", "Pronunciation Corrections (heard → means)")).font(.system(size: 12, weight: .semibold))
                        HStack(spacing: 8) {
                            TextField(L("容易听错的词，如 欧卡", "Heard, e.g. rock bot"), text: $newWordHeard).textFieldStyle(.roundedBorder)
                            Text("→").foregroundStyle(.secondary)
                            TextField(L("正确写法，如 Orca", "Means, e.g. Grok Bot"), text: $newWordMeans).textFieldStyle(.roundedBorder)
                            Button(L("添加", "Add")) {
                                let a = newWordHeard.trimmingCharacters(in: .whitespacesAndNewlines), b = newWordMeans.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !a.isEmpty, !b.isEmpty, agent.memory.edit({ $0.learn(.init(a, b)) }) {
                                    newWordHeard = ""; newWordMeans = ""; memoryTick += 1
                                }
                            }.buttonStyle(.borderedProminent).controlSize(.small)
                        }
                        if !agent.memory.book.words.isEmpty {
                            FlowRow(items: agent.memory.book.words.map { "\($0.heard) = \($0.means)" }) { entry in
                                if agent.memory.edit({ $0.forget(entry) != nil }) { memoryTick += 1 }
                            }
                        }

                        Divider()

                        Text(L("记住的事（发给模型时自动带上）", "Remembered Facts")).font(.system(size: 12, weight: .semibold))
                        HStack(spacing: 8) {
                            TextField(L("输入一条偏好或规则，回车添加", "Enter a preference or fact"), text: $newFact).textFieldStyle(.roundedBorder)
                            Button(L("记住", "Add")) {
                                let f = newFact.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !f.isEmpty, agent.memory.edit({ $0.remember(f) }) { newFact = ""; memoryTick += 1 }
                            }.buttonStyle(.borderedProminent).controlSize(.small)
                        }
                        ForEach(agent.memory.book.facts, id: \.self) { fact in
                            HStack {
                                Text("• \(fact)").font(.system(size: 12)).lineLimit(2)
                                Spacer()
                                Button {
                                    if agent.memory.edit({ $0.forget(fact) != nil }) { memoryTick += 1 }
                                } label: { Image(systemName: "trash").font(.system(size: 11)) }.buttonStyle(.borderless)
                            }
                        }
                    }.padding(6)
                }

                GroupBox(L("自定义语音工作流宏（零延迟直达 Shell / 快捷指令 / 应用组）", "Custom Voice Workflow Macros")) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField(L("名称，如 开始开发", "Name"), text: $macroName).textFieldStyle(.roundedBorder).frame(width: 120)
                            TextField(L("触发口令（逗号分隔），如 开始工作,进入开发", "Triggers (comma-separated)"), text: $macroTriggers).textFieldStyle(.roundedBorder)
                            Picker("", selection: $macroKind) {
                                ForEach(VoiceMacro.Kind.allCases, id: \.self) { k in Text(k.label).tag(k) }
                            }.labelsHidden().frame(width: 155)
                        }
                        HStack(spacing: 8) {
                            TextField(macroKind == .shell ? L("Shell 命令，如 uptime", "Shell command") : macroKind == .shortcut ? L("快捷指令名称", "Shortcut name") : L("应用名（逗号分隔），如 Cursor, 终端", "App names (comma-separated)"), text: $macroPayload)
                                .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                            TextField(L("完成播报（可选）", "Spoken reply"), text: $macroReply).textFieldStyle(.roundedBorder).frame(width: 130)
                        }
                        HStack {
                            Toggle(L("直接念出命令输出", "Speak stdout"), isOn: $macroSpeakOut).font(.system(size: 12))
                            Spacer()
                            Button(L("填入示例", "Fill Example")) {
                                macroName = L("查看本机状态", "System Status")
                                macroTriggers = L("看看电脑状态, 查看系统负载", "system status")
                                macroKind = .shell
                                macroPayload = "uptime | awk -F'load averages:' '{print \"系统负载\" $2}'"
                                macroReply = L("查好了", "Done")
                                macroSpeakOut = true
                            }.buttonStyle(.bordered).controlSize(.small)
                            Button(L("添加宏", "Add Macro")) {
                                let n = macroName.trimmingCharacters(in: .whitespacesAndNewlines)
                                let t = macroTriggers.trimmingCharacters(in: .whitespacesAndNewlines)
                                let p = macroPayload.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !n.isEmpty, !t.isEmpty, !p.isEmpty else { return }
                                macros.upsert(VoiceMacro(name: n, triggers: t, kind: macroKind, payload: p, reply: macroReply, speakOutput: macroSpeakOut))
                                macroName = ""; macroTriggers = ""; macroPayload = ""; macroReply = ""; macroSpeakOut = false
                            }.buttonStyle(.borderedProminent).controlSize(.small)
                        }

                        if macros.macros.isEmpty {
                            Text(L("还没有配置自定义语音宏。也内置了快捷指令：“清空剪贴板”、“润色选中的文字”、“总结剪贴板”、“用 Grok 查一下……”。", "No custom macros yet. Built-ins include clipboard/selection quick edits and background Grok lookup."))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        } else {
                            Divider()
                            ForEach(macros.macros) { m in
                                HStack(alignment: .top, spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(m.name)  [\(m.kind.label)]").font(.system(size: 12, weight: .semibold))
                                        Text(L("口令：\(m.triggers)  →  \(m.payload)", "Say: \(m.triggers) → \(m.payload)"))
                                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Button { macros.delete(id: m.id) } label: { Image(systemName: "trash").font(.system(size: 11)) }.buttonStyle(.borderless)
                                }
                            }
                        }
                    }.padding(6)
                }
            }.padding(18)
        }
    }

    // MARK: Tab 3 - Privacy & Permissions

    private var privacyTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox(L("自定义隐私应用黑名单（不录屏、不 OCR、不读标题、不操作）", "Custom Privacy App Blacklist")) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Menu(L("从已装应用添加…", "Add Installed App…")) {
                                ForEach(agent.apps.installedApps, id: \.bundleID) { app in
                                    Button("\(app.name) (\(app.bundleID))") {
                                        privacy.add(app.bundleID)
                                        agent.eyes.reloadPrivacyFilter()
                                    }
                                }
                            }.frame(width: 170)
                            TextField(L("或手动输入 Bundle ID，如 com.tencent.xinWeChat", "Or enter bundle ID"), text: $customBundleInput)
                                .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                            Button(L("加入黑名单", "Block")) {
                                privacy.add(customBundleInput)
                                customBundleInput = ""
                                agent.eyes.reloadPrivacyFilter()
                            }.buttonStyle(.borderedProminent).controlSize(.small).disabled(customBundleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if privacy.blocked.isEmpty {
                            Text(L("当前未添加自定义黑名单（1Password、钥匙串、系统密码等内置敏感应用已自动保护）。", "No custom apps blocked yet (password managers and macOS security prompts are always protected)."))
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        } else {
                            FlowRow(items: privacy.blocked) { b in
                                privacy.remove(b)
                                agent.eyes.reloadPrivacyFilter()
                            }
                        }
                    }.padding(6)
                }

                GroupBox(L("安全确认与系统权限", "Safety & System Permissions")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(L("发送、删除、付款、终端回车前先弹窗/语音向我确认", "Ask before sending, deleting, paying or running commands"), isOn: Binding(get: { askFirst }, set: { askFirst = $0; agent.askFirst = $0 }))
                            .font(.system(size: 13))
                        Divider()
                        ForEach(Permission.allCases) { p in
                            let ok = !missing.contains(p)
                            HStack(spacing: 12) {
                                Image(systemName: p.symbol).frame(width: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(p.pane).font(.system(size: 13, weight: .semibold))
                                    Text(p.why).font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if ok {
                                    Label(L("已允许", "Allowed"), systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green)
                                } else {
                                    Button(L("去授权", "Allow")) { p.ask() }.buttonStyle(.bordered).controlSize(.small)
                                }
                            }
                        }
                    }.padding(6)
                }

                HStack(spacing: 10) {
                    Button(L("重新打开首次引导页…", "Open Welcome Guide…")) { openSetup() }.buttonStyle(.bordered)
                    Spacer()
                    if missing.contains(.screen) {
                        Button(L("重新打开应用（使录屏生效）", "Reopen App")) { Permission.relaunch() }.buttonStyle(.borderedProminent)
                    }
                }
            }.padding(18)
        }
    }

    // MARK: Tab 4 - Latency & Token Monitor

    private var monitorTab: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("本次会话累计：\(agent.usedNow.text)", "Session Total: \(agent.usedNow.text)")).font(.system(size: 13, weight: .semibold))
                    Text(L("最近 \(metrics.entries.count) 条指令的执行路由、快慢脑延迟与 Token 统计", "Recent \(metrics.entries.count) utterances with route, fast/first-token latency and tokens"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("清空记录", "Clear")) { metrics.clear() }.buttonStyle(.bordered).controlSize(.small).disabled(metrics.entries.isEmpty)
            }.padding(.horizontal, 18).padding(.vertical, 12)

            Divider()

            if metrics.entries.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "waveform.path.ecg").font(.system(size: 32)).foregroundStyle(.secondary)
                    Text(L("还没有指令记录。按快捷键说几句话后，这里会实时显示每一步耗时。", "No samples yet. Speak a command and latency metrics will appear here.")).font(.system(size: 13)).foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                List(metrics.entries) { e in
                    HStack(spacing: 10) {
                        Image(systemName: e.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(e.ok ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(e.utterance).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text(e.route).font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(.blue.opacity(0.14), in: .capsule)
                            }
                            Text("\(e.date.formatted(date: .omitted, time: .standard)) · \(e.model)")
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(e.totalMs) ms").font(.system(size: 12, weight: .semibold, design: .monospaced))
                            let detail = [
                                e.fastMs.map { "快:\($0)ms" },
                                e.firstTokenMs.map { "首:\($0)ms" },
                                e.tokens > 0 ? "\(e.tokens) tok" : nil,
                            ].compactMap { $0 }.joined(separator: " ")
                            if !detail.isEmpty {
                                Text(detail).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                            }
                        }
                    }.padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: Actions

    private func testAndFetchModels() async {
        guard let url = Endpoint.normalize(baseURL) else {
            statusOK = false; statusText = L("接口地址无效，请填写 http:// 或 https:// 开头地址", "Invalid URL"); return
        }
        testing = true; defer { testing = false }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let res = await brain.fetchModels(baseURL: url, apiKey: trimmedKey.isEmpty ? nil : trimmedKey)
        if let code = res.code, (200..<300).contains(code) {
            availableModels = res.models
            statusOK = true
            statusText = res.models.isEmpty
                ? L("连接成功（HTTP \(code)），未返回模型列表，可手动填写", "Connected (HTTP \(code)); enter models manually")
                : L("连接成功（HTTP \(code)），拉取到 \(res.models.count) 个模型", "Connected (HTTP \(code)); fetched \(res.models.count) models")
        } else if let code = res.code {
            statusOK = false; statusText = L("接口返回 HTTP \(code)，请检查地址或密钥", "HTTP \(code) from endpoint")
        } else {
            statusOK = false; statusText = L("无法连接到 \(url.absoluteString)", "Cannot reach \(url.absoluteString)")
        }
    }

    private func saveModelSettings() async {
        UserDefaults.standard.set(screenshotMaxSide, forKey: "screenshotMaxSide")
        UserDefaults.standard.set(screenshotQuality, forKey: "screenshotQuality")

        let existingAccount = profiles.profiles.first(where: { $0.id == selectedProfileID })?.keychainAccount ?? Keychain.defaultAccount
        let cleanName = profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L("默认配置", "Default") : profileName.trimmingCharacters(in: .whitespacesAndNewlines)

        if offlineOnly {
            let p = GatewayProfile(
                id: selectedProfileID.isEmpty ? UUID().uuidString : selectedProfileID,
                name: cleanName,
                apiBaseURL: Endpoint.normalize(baseURL)?.absoluteString ?? Endpoint.defaultLocalBaseURL,
                decisionMode: decisionMode,
                fastModels: Endpoint.parseModelList(fastModelsText),
                slowModel: slowModel,
                visionModel: visionModel,
                thinkingMode: thinkingMode,
                keepWarm: false,
                offlineOnly: true,
                keychainAccount: existingAccount
            )
            profiles.upsert(p, activateNow: true, brain: brain)
            agent.keyless = !brain.isReady
            onSaved()
            statusOK = true; statusText = L("已保存纯离线口令模式（零外部网络请求）", "Saved offline-only profile")
            return
        }

        guard let url = Endpoint.normalize(baseURL) else {
            statusOK = false; statusText = L("接口地址无效，请填写 http:// 或 https:// 开头地址", "Invalid URL"); return
        }
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true; defer { saving = false }

        if !skipValidation {
            let res = await brain.fetchModels(baseURL: url, apiKey: trimmedKey.isEmpty ? nil : trimmedKey)
            guard let code = res.code, (200..<300).contains(code) else {
                statusOK = false
                statusText = res.code.map { L("校验未通过（HTTP \($0)），可勾选“跳过校验”强制保存", "Validation failed (HTTP \($0))") }
                    ?? L("连不上该接口，请确认网关已启动或勾选“跳过校验”", "Cannot reach endpoint")
                return
            }
            if !res.models.isEmpty { availableModels = res.models }
        }

        if trimmedKey.isEmpty {
            Keychain.delete(account: existingAccount)
        } else if !Keychain.write(trimmedKey, account: existingAccount) {
            statusOK = false; statusText = L("保存密钥到钥匙串失败", "Failed to save key to Keychain"); return
        }

        let fast = Endpoint.parseModelList(fastModelsText)
        let p = GatewayProfile(
            id: selectedProfileID.isEmpty ? UUID().uuidString : selectedProfileID,
            name: cleanName,
            apiBaseURL: url.absoluteString,
            decisionMode: decisionMode,
            fastModels: fast,
            slowModel: slowModel.trimmingCharacters(in: .whitespacesAndNewlines),
            visionModel: visionModel.trimmingCharacters(in: .whitespacesAndNewlines),
            thinkingMode: thinkingMode,
            keepWarm: keepWarm,
            offlineOnly: false,
            keychainAccount: existingAccount
        )
        profiles.upsert(p, activateNow: true, brain: brain)
        baseURL = brain.apiBaseURLString
        fastModelsText = brain.fastModels.joined(separator: ", ")
        slowModel = brain.slowModel
        visionModel = brain.configuredVisionModel
        agent.keyless = !brain.isReady
        onSaved()
        statusOK = true
        statusText = L("档位“\(p.name)”已保存并生效（\(decisionMode.rawValue) · \(brain.slowModel)）", "Profile “\(p.name)” saved and active")
    }
}

/// Simple removable-chip wrapping view for word corrections and privacy bundle lists.
private struct FlowRow: View {
    let items: [String]
    let remove: (String) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { item in
                HStack(spacing: 4) {
                    Text(item).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 2)
                    Button { remove(item) } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.secondary) }.buttonStyle(.plain)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.secondary.opacity(0.12), in: .capsule)
            }
        }
    }
}

final class SettingsWindow: NSWindow, NSWindowDelegate {
    var closed: () -> Void = {}
    init(_ v: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 660, height: 600), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        title = L("VoiceDive 设置", "VoiceDive Settings")
        isReleasedWhenClosed = false
        let h = NSHostingView(rootView: v)
        h.sizingOptions = []
        contentView = h
        delegate = self
        center()
    }
    func windowWillClose(_ n: Notification) { closed() }
}

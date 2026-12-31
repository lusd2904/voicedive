import Foundation

/// Controls optional reasoning/thinking suppression fields sent on `/chat/completions`.
public enum ThinkingMode: String, CaseIterable, Codable, Sendable, Equatable {
    /// Do not inject extra reasoning/thinking fields (maximally compatible).
    case auto
    /// Inject OpenAI-style `reasoning_effort: "none"` (plus OpenRouter `reasoning.enabled = false` if on OpenRouter).
    case reasoningNone = "reasoning_none"
    /// Inject `enable_thinking: false` (widely supported by DeepSeek / Qwen / GLM / relay gateways).
    case disableThinking = "disable_thinking"

    public var label: String {
        switch self {
        case .auto: return L("默认（不附加参数）", "Default (no extra fields)")
        case .reasoningNone: return L("关闭推理（reasoning_effort=none）", "Off (reasoning_effort=none)")
        case .disableThinking: return L("关闭思考（enable_thinking=false）", "Off (enable_thinking=false)")
        }
    }

    /// Extra request body fields for this thinking mode.
    public func extraFields(isOpenRouter: Bool) -> [String: Any] {
        switch self {
        case .auto:
            return isOpenRouter ? ["reasoning": ["enabled": false]] : [:]
        case .reasoningNone:
            var out: [String: Any] = ["reasoning_effort": "none"]
            if isOpenRouter { out["reasoning"] = ["enabled": false] }
            return out
        case .disableThinking:
            var out: [String: Any] = ["enable_thinking": false]
            if isOpenRouter { out["reasoning"] = ["enabled": false] }
            return out
        }
    }
}

/// Global hotkey / push-to-talk mode.
public enum HotkeyMode: String, CaseIterable, Codable, Sendable, Equatable {
    case qSpace = "q_space"
    case optionSpace = "option_space"
    case cmdShiftSpace = "cmd_shift_space"
    case pttRightOption = "ptt_right_option"
    case pttAnyOption = "ptt_any_option"
    case pttRightCommand = "ptt_right_command"
    case pttFn = "ptt_fn"

    public var isPushToTalk: Bool {
        switch self {
        case .pttRightOption, .pttAnyOption, .pttRightCommand, .pttFn: return true
        default: return false
        }
    }

    public var title: String {
        switch self {
        case .qSpace: return L("Q + 空格（切换开关）", "Q + Space (Toggle)")
        case .optionSpace: return L("⌥ Option + 空格（切换开关）", "⌥ Option + Space (Toggle)")
        case .cmdShiftSpace: return L("⌘ + ⇧ + 空格（切换开关）", "⌘ + ⇧ + Space (Toggle)")
        case .pttRightOption: return L("按住右 ⌥ Option 说话，松开发送（对讲机）", "Hold Right ⌥ Option, release to send (PTT)")
        case .pttAnyOption: return L("按住任意 ⌥ Option 说话，松开发送（对讲机，兼容外接键盘）", "Hold Any ⌥ Option, release to send (PTT)")
        case .pttRightCommand: return L("按住右 ⌘ Command 说话，松开发送（对讲机）", "Hold Right ⌘ Command, release to send (PTT)")
        case .pttFn: return L("按住 Fn / 🌐 说话，松开发送（对讲机）", "Hold Fn / 🌐, release to send (PTT)")
        }
    }

    public var badge: String {
        switch self {
        case .qSpace: return L("Q + 空格", "Q + Space")
        case .optionSpace: return L("⌥ + 空格", "⌥ + Space")
        case .cmdShiftSpace: return L("⌘⇧ + 空格", "⌘⇧ + Space")
        case .pttRightOption: return L("按住右 ⌥", "Hold Right ⌥")
        case .pttAnyOption: return L("按住 ⌥", "Hold ⌥")
        case .pttRightCommand: return L("按住右 ⌘", "Hold Right ⌘")
        case .pttFn: return L("按住 Fn", "Hold Fn")
        }
    }

    public var keyCaps: [String] {
        switch self {
        case .qSpace: return ["Q", L("空格", "Space")]
        case .optionSpace: return ["⌥", L("空格", "Space")]
        case .cmdShiftSpace: return ["⌘", "⇧", L("空格", "Space")]
        case .pttRightOption: return [L("按住右⌥", "Hold R⌥")]
        case .pttAnyOption: return [L("按住⌥", "Hold ⌥")]
        case .pttRightCommand: return [L("按住右⌘", "Hold R⌘")]
        case .pttFn: return [L("按住Fn", "Hold Fn")]
        }
    }
}

/// Named configuration profile for one-click switching between gateways or pure offline mode.
public struct GatewayProfile: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var apiBaseURL: String
    public var decisionMode: DecisionMode
    public var fastModels: [String]
    public var slowModel: String
    public var visionModel: String
    public var thinkingMode: ThinkingMode
    public var keepWarm: Bool
    public var offlineOnly: Bool
    public var keychainAccount: String

    public init(
        id: String = UUID().uuidString,
        name: String,
        apiBaseURL: String,
        decisionMode: DecisionMode = .chatJSON,
        fastModels: [String] = [],
        slowModel: String = "",
        visionModel: String = "",
        thinkingMode: ThinkingMode = .auto,
        keepWarm: Bool = false,
        offlineOnly: Bool = false,
        keychainAccount: String = "api-key"
    ) {
        self.id = id
        self.name = name
        self.apiBaseURL = apiBaseURL
        self.decisionMode = decisionMode
        self.fastModels = fastModels
        self.slowModel = slowModel
        self.visionModel = visionModel
        self.thinkingMode = thinkingMode
        self.keepWarm = keepWarm
        self.offlineOnly = offlineOnly
        self.keychainAccount = keychainAccount
    }
}

/// User-defined voice macro mapping a spoken phrase to a Shell script, Apple Shortcut, or app group launch.
public struct VoiceMacro: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case shell
        case shortcut
        case openApps = "open_apps"

        public var label: String {
            switch self {
            case .shell: return L("Shell 命令", "Shell Command")
            case .shortcut: return L("macOS 快捷指令", "macOS Shortcut")
            case .openApps: return L("打开应用组（逗号分隔）", "Open Apps (comma-separated)")
            }
        }
    }

    public var id: String
    public var name: String
    /// Comma-separated trigger phrases (e.g. "开始开发, 进入工作模式").
    public var triggers: String
    public var kind: Kind
    public var payload: String
    public var reply: String
    public var speakOutput: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        triggers: String,
        kind: Kind,
        payload: String,
        reply: String = "",
        speakOutput: Bool = false
    ) {
        self.id = id
        self.name = name
        self.triggers = triggers
        self.kind = kind
        self.payload = payload
        self.reply = reply
        self.speakOutput = speakOutput
    }

    public var phraseList: [String] {
        triggers.components(separatedBy: CharacterSet(charactersIn: ",，;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Exact normalized phrase match against any configured macro.
    public static func match(_ heard: String, in macros: [VoiceMacro]) -> VoiceMacro? {
        let norm = Reflex.normalize(heard)
        guard !norm.isEmpty else { return nil }
        for m in macros {
            for p in m.phraseList where Reflex.normalize(p) == norm {
                return m
            }
        }
        return nil
    }
}

/// High-frequency clipboard & selected-text direct operations that skip screen decision loops.
public struct QuickEdit: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case selection, clipboard }
    public enum Output: Equatable, Sendable { case replace, speak, copyAndSpeak }
    public var source: Source
    public var output: Output
    public var instruction: String

    public init(source: Source, output: Output, instruction: String) {
        self.source = source
        self.output = output
        self.instruction = instruction
    }

    public static func match(_ heard: String) -> QuickEdit? {
        let s = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 80 else { return nil }
        let low = s.lowercased()

        // Selected text operations (copy via Cmd+C -> transform -> paste back via Cmd+V or speak)
        let mentionsSelection = ["选中的", "选中文字", "这段话", "这段文字", "选中内容", "selected text", "this selection", "highlighted text"].contains { low.contains($0) }
        if mentionsSelection {
            if ["润色", "改写", "优化", "翻译", "翻成", "译成", "精简", "缩短", "扩写", "纠错", "改错", "polish", "rewrite", "translate", "shorten", "fix", "improve"].contains(where: { low.contains($0) }) {
                let speakOnly = ["念给我听", "读一下", "告诉我", "不要替换", "read it", "tell me"].contains { low.contains($0) }
                return QuickEdit(source: .selection, output: speakOnly ? .speak : .replace, instruction: s)
            }
            if ["总结", "概括", "解释", "提炼", "summarize", "explain"].contains(where: { low.contains($0) }) {
                return QuickEdit(source: .selection, output: .speak, instruction: s)
            }
        }

        // Clipboard operations (read NSPasteboard -> summarize/translate -> speak or copy back)
        let mentionsClipboard = ["剪贴板", "剪切板", "粘贴板", "clipboard"].contains { low.contains($0) }
        if mentionsClipboard {
            if ["总结", "概括", "解释", "提炼", "看看", "念", "读", "summarize", "explain", "read"].contains(where: { low.contains($0) }) {
                return QuickEdit(source: .clipboard, output: .speak, instruction: s)
            }
            if ["翻译", "翻成", "译成", "润色", "改写", "精简", "translate", "polish", "rewrite"].contains(where: { low.contains($0) }) {
                return QuickEdit(source: .clipboard, output: .copyAndSpeak, instruction: s)
            }
        }
        return nil
    }
}

/// Background local-CLI agent query that speaks the answer without switching foreground windows.
public struct BackgroundQuery: Equatable, Sendable {
    public var backend: String   // "grok", "claude", "agy", "codex"
    public var displayName: String
    public var prompt: String

    public init(backend: String, displayName: String, prompt: String) {
        self.backend = backend
        self.displayName = displayName
        self.prompt = prompt
    }

    private static let map: [(keys: [String], backend: String, name: String)] = [
        (["grok", "格罗克", "古罗克"], "grok", "Grok"),
        (["antigravity", "反重力", "agy"], "agy", "Antigravity"),
        (["claude", "克劳德"], "claude", "Claude"),
        (["codex", "科德克斯"], "codex", "Codex"),
    ]

    /// Matches explicit background / lookup queries:
    /// - "后台问 Grok 今天英伟达新闻" / "让 Grok 后台查一下……"
    /// - "用 Grok 查一下……" / "让 Grok 查一下……" / "问一下 Grok 查……" (when lookup verb is present)
    public static func match(_ heard: String) -> BackgroundQuery? {
        let s = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let namePattern = map.flatMap(\.keys).sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")

        // Form 1: Explicit "后台" trigger for any supported local CLI agent
        let patterns = [
            #"(?i)^(?:请|帮我|麻烦)?后台(?:问一下|问问|问|让|叫|用)\s*(\#(namePattern))[\s，,：:]*(?:查一下|查一查|查|搜一下|搜|看看|问|说)?[\s，,：:]*(.+)$"#,
            #"(?i)^(?:请|帮我|麻烦)?(?:让|叫|用|问一下|问问|问)\s*(\#(namePattern))\s*后台[\s，,：:]*(.+)$"#,
            // Form 2: Direct web/info lookup with Grok without window switching ("用 Grok 查一下…", "让 Grok 搜一下…")
            #"(?i)^(?:请|帮我|麻烦)?(?:用|让|叫)\s*(grok|格罗克|古罗克)[\s，,：:]*(?:上网|联网)?(?:查一下|查一查|查|搜一下|搜一搜|搜索|搜|检索)[\s，,：:]*(.+)$"#,
            #"(?i)^(?:please\s+)?(?:ask|have)\s+(\#(namePattern))\s+in\s+(?:the\s+)?background\s+(?:to\s+)?(.+)$"#,
            #"(?i)^(?:please\s+)?(?:search|look\s+up)\s+(?:with|using)\s+(grok)\s+(.+)$"#,
        ]

        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p),
                  let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let r1 = Range(m.range(at: 1), in: s),
                  let r2 = Range(m.range(at: 2), in: s) else { continue }
            let who = s[r1].lowercased().trimmingCharacters(in: .whitespaces)
            let body = s[r2].trimmingCharacters(in: CharacterSet(charactersIn: "，,：: "))
            guard !Reflex.normalize(body).isEmpty,
                  let entry = map.first(where: { $0.keys.contains(who) }) else { continue }
            return BackgroundQuery(backend: entry.backend, displayName: entry.name, prompt: body)
        }
        return nil
    }
}

/// One recorded timing & usage sample for the built-in performance monitor.
public struct MetricEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var date: Date
    public var utterance: String
    public var route: String
    public var model: String
    public var fastMs: Int?
    public var firstTokenMs: Int?
    public var totalMs: Int
    public var tokens: Int
    public var ok: Bool

    public init(
        id: String = UUID().uuidString,
        date: Date = .now,
        utterance: String,
        route: String,
        model: String,
        fastMs: Int? = nil,
        firstTokenMs: Int? = nil,
        totalMs: Int,
        tokens: Int = 0,
        ok: Bool = true
    ) {
        self.id = id
        self.date = date
        self.utterance = String(utterance.prefix(48))
        self.route = route
        self.model = model
        self.fastMs = fastMs
        self.firstTokenMs = firstTokenMs
        self.totalMs = totalMs
        self.tokens = tokens
        self.ok = ok
    }
}

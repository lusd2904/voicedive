import Foundation

/// Turns the live screen into a short list of possible next steps.
public enum Candidates {
    public static func bigrams(_ s: String) -> Set<String> {
        let c = Array(Reflex.normalize(s))
        guard c.count > 1 else { return Set(c.map { String($0) }) }
        return Set((0..<(c.count - 1)).map { String(c[$0...($0 + 1)]) })
    }

    static func overlap(_ goal: String, _ name: String) -> Double {
        let g = bigrams(goal), n = bigrams(name)
        guard !n.isEmpty, !g.isEmpty else { return 0 }
        let hit = Double(g.intersection(n).count)
        return hit / Double(min(g.count, n.count)) + (hit > 0 ? 0.2 : 0)
    }

    public static func build(goal: String, state: ScreenState, apps: [String] = [], limit: Int = 60) -> [Action] {
        var seen = Set<String>()
        let scored = withoutLabels(state.items).enumerated().compactMap { i, item -> (Double, Int, ScreenItem)? in
            guard !item.name.isEmpty, seen.insert("\(item.label)|\(Int(item.frame.midX / 8))|\(Int(item.frame.midY / 8))").inserted else { return nil }
            let boost = item.source == .control && item.kind != "文字" ? 0.15 : 0
            return (overlap(goal, item.name) + boost, i, item)
        }
        let top = scored.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.prefix(limit).sorted { $0.1 < $1.1 }
        var out: [Action] = number(top.map { $0.2 }).map { .click($0) }
        for w in state.windows.dropFirst().prefix(8) { out.append(.focusWindow(w)) }
        for a in apps.filter({ overlap(goal, $0) > 0.3 }).prefix(5) { out.append(.openApp(a)) }
        out += [.scroll(6), .scroll(-6), .key(KeyCombo("[", ["cmd"])), .key(KeyCombo("escape"))]
        return out
    }

    /// Drops plain text that only labels a control on the same row, so "蓝牙" means the switch and not the word next to it.
    static func withoutLabels(_ items: [ScreenItem]) -> [ScreenItem] {
        let controls = Dictionary(grouping: items.filter { $0.kind != "文字" }, by: { ScreenItem.apart($0.name).bare })
        return items.filter { t in
            guard t.kind == "文字", let same = controls[t.name] else { return true }
            return !same.contains { abs($0.frame.midY - t.frame.midY) < max($0.frame.height, t.frame.height) }
        }
    }

    /// The model is weak at counting, so repeated names carry their position.
    static func number(_ items: [ScreenItem]) -> [ScreenItem] {
        let counts = Dictionary(grouping: items, by: \.label).mapValues(\.count)
        var at: [String: Int] = [:]
        return items.map { i in
            guard counts[i.label, default: 1] > 1 else { return i }
            at[i.label, default: 0] += 1
            var j = i; j.name = i.name + L("（第\(at[i.label]!)个）", " (no. \(at[i.label]!))"); return j
        }
    }
}

public struct DecisionRequest: Sendable {
    public static var exits: [(id: String, text: String)] { [
        ("done", L("用户的要求已经全部完成，不用再做什么", "Everything the user asked for is already done; nothing is left to do")),
        ("answer", L("用户在提问、打招呼、闲聊、抱怨，或者想听你讲屏幕上的内容，用话回应就够了，不用动手", "The user is asking a question, greeting, chatting, complaining, or wants to hear what is on the screen; a spoken reply is enough and nothing has to be operated")),
        ("write", L("需要起草或输入一段文字", "Some text has to be drafted or typed")),
        ("plan", L("需要拆成好几步才能完成，其中没有哪个候选能直接当第一步", "It takes several steps, and none of the candidates can serve as the first one")),
        ("look", L("目标大概在屏幕上，但候选里没有（例如没有文字的图标）", "The target is probably on the screen but not among the candidates (an icon without a label, for example)")),
    ] }
    private var payload: Data
    public let stateText: String
    public var actions: [String: Action]

    public init(heard: String, state: ScreenState, actions: [Action], history: [String] = [], before: [String] = [], known: [String] = [], seed: UInt64 = 1) {
        var map: [String: Action] = [:], criteria: [String: String] = [:], lines: [String] = []
        var rng = SplitMix(state: seed)
        for (n, a) in actions.shuffled(using: &rng).enumerated() {
            let id = "c\(n + 1)"; map[id] = a; criteria[id] = a.summary; lines.append("\(id) \(a.summary)")
        }
        for e in Self.exits { criteria[e.id] = e.text }
        func list(_ title: String, _ l: [String]) -> String { l.isEmpty ? "" : title + "\n" + l.map { "- \($0)" }.joined(separator: "\n") + "\n" }
        let window = state.windowTitle.isEmpty ? "" : L("，窗口：\(state.windowTitle)", ", window: \(state.windowTitle)")
        var s = L("用户说：\(heard)\n前台应用：\(state.app)\(window)\n", "The user said: \(heard)\nApp in front: \(state.app)\(window)\n")
        s += list(L("用户让你记住的事：", "Things the user asked you to remember:"), known) + list(L("这句话之前：", "Before this sentence:"), before) + list(L("已经做完的步骤：", "Steps already done:"), history)
        s += L("现在可以做的动作：\n", "Actions possible now:\n") + lines.joined(separator: "\n")
        let q: [String: Any] = [
            "next": ["type": "choice", "instructions": L("用户在用语音操作电脑，每句话都是对电脑说的。照现在的屏幕，选出最符合用户这句话的下一步；能动手满足的就选动作。", "The user operates the computer by voice; every sentence is meant for the computer. Given the present screen, choose the next step that best fits the sentence. If an action can satisfy it, choose the action."), "criteria": criteria],
            "risky": ["type": "noul", "instructions": L("用户要的这一步是否涉及发送、拨打、提交、删除、丢弃或付款？", "Does the step the user wants involve sending, calling, submitting, deleting, discarding or paying?")],
            "finished": ["type": "noul", "instructions": L("只看“用户说”这句话：它是一句已经说完的话，而不是说到一半？", "Looking only at what the user said: is it a finished sentence, rather than one cut off half way?")],
            "single": ["type": "noul", "instructions": L("只做一个动作就能满足用户这句话的全部要求？", "Does a single action satisfy everything the user asked for in this sentence?")],
        ]
        stateText = s
        payload = (try? JSONSerialization.data(withJSONObject: ["state": s, "questions": q])) ?? Data("{}".utf8)
        self.actions = map
    }

    /// The same question addressed to a given model (OpenRouter `/decisions` format).
    public func body(model: String) -> Data { Data("{\"model\":\"\(model)\",".utf8) + payload.dropFirst() }

    /// Standard OpenAI `/chat/completions` JSON-mode request body for `chat_json` decision mode.
    public func chatJSONBody(model: String, useResponseFormat: Bool = true, includeOpenRouterFields: Bool = false, thinkingMode: ThinkingMode = .auto) -> Data {
        let exitsText = Self.exits.map { "\($0.id)=\($0.text)" }.joined(separator: "; ")
        let sys = L("""
        macOS语音控制单步分类器。按屏幕状态从候选ID(c1,c2…)或退出ID(\(exitsText))中选唯一最匹配项，能动手满足优先选动作ID。
        禁止输出思考过程或Markdown，只输出一行紧凑JSON：
        {"next":{"choice":"<id>","confidence":0.95},"risky":0.0,"finished":1.0,"single":1.0}
        字段(0~1)：risky=是否涉及发送/拨打/提交/删除/丢弃/付款；finished=用户这句话是否已说完；single=只做这一步是否就满足全部要求。
        """, """
        macOS voice-control single-step classifier. Pick exactly one ID from action IDs (c1, c2...) or exit IDs (\(exitsText)); prefer an action ID if it satisfies the request.
        Output ONLY one compact JSON line with no reasoning or Markdown:
        {"next":{"choice":"<id>","confidence":0.95},"risky":0.0,"finished":1.0,"single":1.0}
        Scores (0-1): risky=send/call/submit/delete/discard/pay; finished=utterance is complete; single=one step satisfies the whole request.
        """)
        var obj: [String: Any] = [
            "model": model,
            "stream": false,
            "temperature": 0,
            "max_tokens": 100,
            "messages": [
                ["role": "system", "content": sys],
                ["role": "user", "content": stateText],
            ],
        ]
        if useResponseFormat { obj["response_format"] = ["type": "json_object"] }
        for (k, v) in thinkingMode.extraFields(isOpenRouter: includeOpenRouterFields) { obj[k] = v }
        if includeOpenRouterFields { obj["usage"] = ["include": true] }
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
    }
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

public struct Decision: Sendable, Equatable {
    public enum Choice: Sendable, Equatable { case act(Action), done, answer, write, plan, look }
    public var choice: Choice
    public var confidence: Double
    public var risky, finished, single: Double
    public var usage: Usage

    public init?(data: Data, actions: [String: Action]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let a = root["answers"] as? [String: Any],
              let next = a["next"] as? [String: Any], let id = next["choice"] as? String else { return nil }
        let probs = next["probabilities"] as? [String: Double] ?? [:]
        confidence = probs[id] ?? (next["confidence"] as? Double ?? 0)
        func noul(_ k: String, _ d: Double) -> Double { ((a[k] as? [String: Any])?["noul"] as? NSNumber)?.doubleValue ?? d }
        risky = noul("risky", 0); finished = noul("finished", 1); single = noul("single", 0)
        usage = Usage(answer: root)
        guard let resolved = Self.resolveChoice(id, actions: actions) else { return nil }
        choice = resolved
    }

    /// Parses either a standard OpenAI `/chat/completions` JSON response or a bare `chat_json` object:
    /// `{"next":{"choice":"<id>","confidence":0.95},"risky":0.0,"finished":0.0,"single":0.0}`.
    public init?(chatJSONData data: Data, actions: [String: Action]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let payload: [String: Any]
        if let choices = root["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = Self.extractContent(from: message),
           let parsed = Self.parseJSONObject(from: content) {
            payload = parsed
        } else if root["next"] != nil || root["choice"] != nil {
            payload = root
        } else {
            return nil
        }

        let id: String
        let rawConfidence: Double
        if let next = payload["next"] as? [String: Any], let c = next["choice"] as? String {
            id = c.trimmingCharacters(in: .whitespacesAndNewlines)
            if let probs = next["probabilities"] as? [String: Any], let p = Self.score(probs[id]) {
                rawConfidence = p
            } else {
                rawConfidence = Self.score(next["confidence"]) ?? Self.score(payload["confidence"]) ?? 0
            }
        } else if let c = (payload["next"] as? String) ?? (payload["choice"] as? String) {
            id = c.trimmingCharacters(in: .whitespacesAndNewlines)
            rawConfidence = Self.score(payload["confidence"]) ?? 0
        } else {
            return nil
        }

        guard let resolved = Self.resolveChoice(id, actions: actions) else { return nil }
        choice = resolved
        confidence = Self.clamp(rawConfidence)
        risky = Self.clamp(Self.score(payload["risky"]) ?? 0)
        finished = Self.clamp(Self.score(payload["finished"]) ?? 1)
        single = Self.clamp(Self.score(payload["single"]) ?? 0)
        usage = Usage(answer: root)
    }

    private static func resolveChoice(_ id: String, actions: [String: Action]) -> Choice? {
        switch id {
        case "done": return .done
        case "answer": return .answer
        case "write": return .write
        case "plan": return .plan
        case "look": return .look
        default: return actions[id].map(Choice.act)
        }
    }

    private static func clamp(_ v: Double) -> Double { min(1, max(0, v.isFinite ? v : 0)) }

    private static func score(_ raw: Any?) -> Double? {
        switch raw {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        case let d as [String: Any]: return score(d["noul"]) ?? score(d["score"]) ?? score(d["value"])
        default: return nil
        }
    }

    private static func extractContent(from message: [String: Any]) -> String? {
        if let s = message["content"] as? String { return s }
        if let parts = message["content"] as? [[String: Any]] {
            let text = parts.compactMap { $0["text"] as? String }.joined()
            return text.isEmpty ? nil : text
        }
        return nil
    }

    private static func parseJSONObject(from text: String) -> [String: Any]? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip optional reasoning blocks such as <think>...</think> emitted by local reasoning models.
        if let re = try? NSRegularExpression(pattern: #"<think>[\s\S]*?</think>"#, options: [.caseInsensitive]) {
            cleaned = re.stringByReplacingMatches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned), withTemplate: "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Strip outer Markdown code fence if present.
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            if lines.count >= 3, lines.last?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true {
                cleaned = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let obj = try? JSONSerialization.jsonObject(with: Data(cleaned.utf8)) as? [String: Any] { return obj }
        // Fallback: scan balanced JSON object spans in case prose before/after contains braces.
        var depth = 0, inString = false, escaped = false, start: String.Index?
        var candidates: [[String: Any]] = []
        for idx in cleaned.indices {
            let ch = cleaned[idx]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                continue
            }
            if ch == "\"" { inString = true; continue }
            if ch == "{" {
                if depth == 0 { start = idx }
                depth += 1
            } else if ch == "}", depth > 0 {
                depth -= 1
                if depth == 0, let s = start {
                    if let obj = try? JSONSerialization.jsonObject(with: Data(cleaned[s...idx].utf8)) as? [String: Any] {
                        candidates.append(obj)
                    }
                    start = nil
                }
            }
        }
        if let matched = candidates.last(where: { $0["next"] != nil || $0["choice"] != nil }) { return matched }
        return candidates.last
    }
}

/// Web addresses and the place in a browser where they go.
public enum Page {
    public static func isAddress(_ s: String) -> Bool { let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(); return (t.hasPrefix("https://") || t.hasPrefix("http://")) && t.count > 10 && !t.contains(where: \.isWhitespace) }
    /// The address with everything encoded that needs it; what is encoded already stays as it is.
    public static func url(_ s: String) -> URL? {
        let ok = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=".utf8), b = Array(s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\n", with: "%0A").utf8)
        func hex(_ i: Int) -> Bool { i < b.count && (48...57 ~= b[i] || 65...70 ~= b[i] || 97...102 ~= b[i]) }
        var o = ""
        for (i, c) in b.enumerated() { if ok.contains(c) || c == 37 && hex(i + 1) && hex(i + 2) { o.unicodeScalars.append(Unicode.Scalar(c)) } else { o += String(format: "%%%02X", c) } }
        return URL(string: o)
    }
    /// The address that opens a finished mail, in Gmail or in the usual mail app. Nothing is sent by it.
    public static func mail(to: String, subject: String, body: String, gmail: Bool) -> String {
        var free = CharacterSet.alphanumerics; free.insert(charactersIn: "-._~@,")
        func e(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: free) ?? "" }
        return gmail ? "https://mail.google.com/mail/?view=cm&fs=1&to=\(e(to))&su=\(e(subject))&body=\(e(body))" : "mailto:\(e(to))?subject=\(e(subject))&body=\(e(body.replacingOccurrences(of: "\n", with: "\r\n")))"
    }
    /// "2027-01-01 16:00" in the time of this Mac.
    public static func moment(_ s: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.date(from: s.replacingOccurrences(of: "T", with: " "))
    }
    /// The address that opens Feishu's form for a new event with a video meeting, filled in but not saved.
    public static func feishuEvent(_ title: String, from: Date, to: Date) -> String {
        "lark://applink.feishu.cn/client/calendar/event/create?startTime=\(Int(from.timeIntervalSince1970))&endTime=\(Int(to.timeIntervalSince1970))&summary=\(title.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")"
    }
    public static let calendarFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("VoiceDive.ics")
    /// Forms made by the functions here: a new mail, a new event. They show something to look at and do nothing on their own.
    public static func isForm(_ s: String) -> Bool { s.hasPrefix("mailto:") || s.hasPrefix("lark://applink.feishu.cn/client/calendar/event/create?") || s == calendarFile.absoluteString }
    /// The same as a file, which every calendar app opens.
    public static func calendarFile(_ title: String, from: Date, to: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let t = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;")
        return ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//VoiceDive//EN", "BEGIN:VEVENT", "UID:\(UUID().uuidString)", "DTSTAMP:\(f.string(from: from))", "DTSTART:\(f.string(from: from))", "DTEND:\(f.string(from: to))", "SUMMARY:\(t)", "END:VEVENT", "END:VCALENDAR", ""].joined(separator: "\r\n")
    }
    /// What opening an address does, in words: a mail or an event by its title, a page without what follows the question mark.
    public static func shown(_ s: String) -> String {
        guard let c = URLComponents(string: s) else { return L("打开网页 \(s.prefix(60))", "Open the page \(s.prefix(60))") }
        func q(_ n: String) -> String? { c.queryItems?.first { $0.name == n }?.value }
        if let t = q("su") ?? q("subject"), s.hasPrefix("mailto:") || c.host == "mail.google.com" { return L("写邮件“\(t)”", "Write the mail “\(t)”") }
        if let t = q("summary"), c.path.hasSuffix("/calendar/event/create") { return L("新建日程“\(t)”", "Create the event “\(t)”") }
        let p = (c.host ?? s) + (c.path == "/" ? "" : c.path); return L("打开网页 ", "Open the page ") + (p.count > 48 ? p.prefix(47) + "…" : p)
    }
    /// Booking a meeting at a given time is one step as well.
    public static func makesEvent(_ request: String) -> Bool {
        ["约", "安排", "新建", "创建", "建一个", "建个", "定一个", "定个", "订", "加一个", "加个"].contains { request.contains($0) } && ["会", "日程"].contains { request.contains($0) } && request.contains { $0.isNumber || "一二两三四五六七八九十".contains($0) } && ["点", ":", "："].contains { request.contains($0) }
            || request.says(["schedule", "book", "set up", "create", "add"]) && request.says(["meeting", "event", "call", "appointment"]) && request.contains(where: \.isNumber)
    }
    /// The first link in a list of results is seldom the newest one, so the newest video or post takes a look at the author's own list first.
    public static func wantsNewest(_ request: String) -> Bool {
        ["最新", "最近", "刚发", "刚更"].contains { request.contains($0) } && ["视频", "期", "集", "文章", "帖", "动态", "节目", "投稿", "作品"].contains { request.contains($0) }
            || request.says(["latest", "newest", "most recent"]) && request.says(["video", "episode", "post", "article", "upload", "show"])
    }
    /// Writing a mail is one step with an address that holds the whole mail; clicking about in the mail page first only gets in its way.
    public static func writesMail(_ request: String) -> Bool {
        (request.contains("邮件") || request.contains("封信")) && ["写", "起草", "拟"].contains { request.contains($0) } && !["点", "按", "回复"].contains { request.contains($0) }
            || request.says(["write", "draft", "compose"]) && request.says(["email", "e-mail", "mail", "e mail"]) && !request.says(["click", "press", "reply"])
    }
    public static func isAddressBar(_ name: String) -> Bool { ["地址和搜索栏", "地址栏", "智能搜索", "搜索或输入网", "网址"].contains { name.contains($0) } || name.says(["address bar", "address and search bar", "search or enter address", "smart search field", "search or enter website name"]) }
    public static func meansAddressBar(_ request: String) -> Bool { ["地址栏", "网址", "搜索栏", "搜索框"].contains { request.contains($0) } || request.says(["address", "address bar", "url", "search bar", "search field"]) }
}

/// One line from the slow brain = one instruction, run as soon as the line is complete.
public enum ScriptLine: Equatable, Sendable {
    case say(String), step(String), type(String), key(KeyCombo), open(String), url(String), done
    case mail(to: String, subject: String, body: String), event(String, from: String, to: String)
    case remember(String), word(String, String), forget(String), ack(String)
    public init?(_ raw: String) {
        let l = raw.trimmingCharacters(in: .whitespaces)
        if l.uppercased() == "DONE" { self = .done; return }
        guard let sp = l.firstIndex(where: { $0 == " " || $0 == ":" || $0 == "：" }) else { return nil }
        let v = l[l.index(after: sp)...].trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty else { return nil }
        switch l[..<sp].uppercased() {
        case "SAY": self = .say(v)
        case "STEP": self = .step(v)
        case "TYPE": self = .type(v.replacingOccurrences(of: "\\n", with: "\n"))
        case "KEY": guard let k = KeyCombo(parsing: v) else { return nil }; self = .key(k)
        case "OPEN": self = .open(v)
        case "URL": self = .url(v)
        case "EVENT":
            let p = v.replacingOccurrences(of: "｜", with: "|").components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard p.count == 3, !p[0].isEmpty, let a = Page.moment(p[1]), let b = Page.moment(p[2]), b > a else { return nil }
            self = .event(p[0], from: p[1], to: p[2])
        case "MAIL":
            let p = v.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "｜", with: "|").split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard p.count == 3, !p[1].isEmpty || !p[2].isEmpty else { return nil }
            self = .mail(to: p[0], subject: p[1], body: p[2])
        case "REMEMBER": self = .remember(v)
        case "FORGET": self = .forget(v)
        case "ACK": self = .ack(v)
        case "WORD":
            let p = v.replacingOccurrences(of: "＝", with: "=").components(separatedBy: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            guard p.count == 2, !p[0].isEmpty, !p[1].isEmpty else { return nil }
            self = .word(p[0], p[1])
        default: return nil
        }
    }
}

/// Reads streamed instructions. The text after TYPE may run over several lines, as a poem or a letter does; it ends at the next instruction.
public struct Script {
    private var line = "", typing: [String]?, mail = false   // a text of several lines that is still coming in, and whether it is a mail
    public init() {}
    /// Whether a request is about changing what is already written. Otherwise new text goes behind it, never over it.
    public static func replaces(_ request: String) -> Bool {
        ["替换", "换成", "换掉", "改", "重写", "重新", "清空", "清掉", "删", "覆盖", "全选", "全部选", "润色", "翻译", "翻成", "译成", "缩短", "精简", "扩写", "纠正", "修", "撤", "整理", "去掉"].contains { request.contains($0) }
            || request.says(["replace", "rewrite", "change", "clear", "delete", "erase", "remove", "overwrite", "select all", "select everything", "instead", "fix", "correct", "translate", "shorten", "shorter", "longer", "edit", "improve", "polish", "redo", "start over", "turn this", "turn it", "make this", "make it"])
    }
    /// Whether a text is one that was typed a moment ago, perhaps with other words here and there. Models shown their finished work like to write it once more.
    public static func repeats(_ new: String, _ old: String) -> Bool {
        if new == old { return true }
        let a = Relay.plain(new), b = Relay.plain(old)
        guard min(a.count, b.count) >= 12 else { return false }
        if a.contains(b) || b.contains(a) || a.prefix(14) == b.prefix(14) { return true }
        func pairs(_ s: String) -> Set<String> { let c = Array(s); return Set(zip(c, c.dropFirst()).map { String([$0, $1]) }) }
        let x = pairs(a), y = pairs(b); return Double(x.intersection(y).count) >= 0.72 * Double(min(x.count, y.count)) && max(a.count, b.count) < 2 * min(a.count, b.count)
    }
    public mutating func feed(_ s: String) -> [ScriptLine] {
        var out: [ScriptLine] = []
        for c in s { if c.isNewline { take(&out) } else { line.append(c) } }
        return out
    }
    public mutating func finish() -> [ScriptLine] { var out: [ScriptLine] = []; take(&out); close(&out); return out }
    private static let words: Set<String> = ["SAY", "STEP", "TYPE", "MAIL", "EVENT", "KEY", "OPEN", "URL", "REMEMBER", "WORD", "FORGET", "ACK", "DONE"]
    private mutating func take(_ out: inout [ScriptLine]) {
        let l = line.trimmingCharacters(in: .whitespaces); line = ""
        // Inside a text only a word in capitals starts something new: "Open your eyes" is a line of the poem.
        if typing != nil, !Self.words.contains(String(l.prefix { !" :：".contains($0) })) { if !l.hasPrefix("```") { typing!.append(l.replacingOccurrences(of: "\\n", with: "\n")) }; return }
        close(&out)
        if l.hasPrefix("MAIL") { typing = [l]; mail = true; return }
        guard let i = ScriptLine(l) else { return }
        if case .type(let t) = i { typing = [t]; mail = false } else { out.append(i) }
    }
    private mutating func close(_ out: inout [ScriptLine]) {
        guard let t = typing else { return }
        typing = nil; let all = t.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if mail { if let i = ScriptLine(all) { out.append(i) } } else { out.append(.type(all)) }
    }
}

/// Splits streamed text into complete pieces: lines for scripts, sentences for speech.
public struct Splitter {
    public enum Mode { case lines, sentences }
    let mode: Mode
    var buf = ""
    public init(_ m: Mode) { mode = m }
    public mutating func feed(_ s: String) -> [String] {
        var out: [String] = []
        for ch in s {
            if ch == "\n" { flush(&out); continue }
            buf.append(ch)
            if mode == .sentences, "。！？!?；".contains(ch) || (ch == "，" && buf.count >= 18) { flush(&out) }
        }
        return out
    }
    public mutating func finish() -> [String] { var o: [String] = []; flush(&o); return o }
    private mutating func flush(_ out: inout [String]) {
        let t = buf.trimmingCharacters(in: .whitespacesAndNewlines); buf = ""
        if !t.isEmpty { out.append(t) }
    }
}

/// Decides when an utterance is over. Times are seconds.
public struct Endpointer: Sendable {
    public enum Verdict: Equatable, Sendable { case wait, speculate, commit }
    public var speculateAfter = 0.12
    /// How long a person may be quiet inside a sentence. Everything else is a multiple of this.
    public var pause = 1.0
    public init() {}
    static let dangling = ["把", "给", "和", "跟", "在", "到", "去", "从", "对", "的", "然后", "再", "那个", "这个", "因为", "所以", "如果", "就是", "想", "要", "我想", "帮我", "打开", "切到", "点", "一个", "嗯", "呃"]
    /// Words an English sentence does not end with. "in", "on" and "at" are left out: "zoom in", "turn it on".
    static let danglingEnglish: Set<String> = ["and", "or", "but", "so", "because", "if", "then", "the", "a", "an", "to", "of", "with", "from", "into", "about", "my", "your", "his", "her", "their", "our", "i", "open", "tell", "ask", "uh", "um"]
    /// A local guess for finalised text, used before the model's answer is back.
    public static func looksFinished(_ s: String) -> Bool {
        let t = Reflex.normalize(s)
        let last = s.lowercased().components(separatedBy: Reflex.punctuation).last { !$0.isEmpty } ?? ""
        return t.count >= 2 && !danglingEnglish.contains(last) && !dangling.contains { t.hasSuffix($0) }
    }
    /// `phrase` means the whole text is a fixed phrase; `finished` is the model's answer for this exact text.
    /// Words that sound complete need less quiet than words that sound cut off.
    public func judge(_ text: String, stable: Double, silence: Double, phrase: Bool = false, finished: Double? = nil) -> Verdict {
        let quiet = min(stable, silence), done = Self.looksFinished(text)
        let need = phrase ? 0.45 : (finished ?? 0) >= 0.8 ? (done ? 0.8 : 1.1) : !done || (finished ?? 1) < 0.4 ? 1.8 : 1.1
        if quiet >= need * pause { return .commit }
        if stable >= max(2.6, 2.6 * pause) { return .commit }   // background noise still sounds like a voice
        return stable >= speculateAfter && finished == nil && !phrase ? .speculate : .wait
    }
}

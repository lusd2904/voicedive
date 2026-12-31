import Foundation

/// A message for another AI agent: "让 Claude 把测试跑一下", "跟它说继续". It is passed on word for word, without asking a model.
public enum Relay {
    public struct Message: Equatable, Sendable {
        /// The agent's usual name; nil means the one in front.
        public var agent: String?
        public var text: String
        public init(_ agent: String?, _ text: String) { self.agent = agent; self.text = text }
    }

    /// Agents by their usual name, with other spellings and what the Chinese recogniser makes of them. Longer names come first.
    public static let agents: [(name: String, heard: [String])] = [
        ("Claude Code", ["claudecode", "cloudcode", "clockcode", "cloco", "克劳德code", "克劳德扣的"]), ("Antigravity IDE", ["antigravityide", "反重力ide"]), ("Grok Bot", ["grokbot"]), ("Grok Build", ["grokbuild"]), ("GitHub Copilot", ["githubcopilot", "copilot"]), ("Gemini CLI", ["geminicli"]), ("T3 Code", ["t3code", "t3", "梯三code"]),
        ("Claude", ["claude", "claud", "cloud", "clock", "clod", "clo", "克劳德", "克洛德", "克劳的", "克劳", "可劳德"]), ("Codex", ["codex", "codecs", "codes", "todex", "科德克斯", "扣德克斯", "寇德克斯", "考德克斯"]), ("ChatGPT", ["chatgpt", "chadgpt", "gpt"]), ("Cursor", ["cursor", "克瑟", "科瑟"]),
        ("Gemini", ["gemini", "杰米尼", "杰米奈"]), ("Grok", ["grok", "grow", "格罗克", "古罗克"]), ("Kimi", ["kimi"]), ("豆包", ["豆包", "豆糕"]), ("DeepSeek", ["deepseek", "deep", "深度求索"]), ("通义千问", ["通义千问", "千问", "通义", "qwen"]), ("腾讯元宝", ["腾讯元宝", "元宝"]),
        ("Perplexity", ["perplexity"]), ("Windsurf", ["windsurf"]), ("Trae", ["trae"]), ("Antigravity", ["antigravity", "antigrav", "反重力", "安提格拉维蒂", "安蒂格拉维蒂", "阿吉"]), ("Kiro", ["kiro"]), ("OpenCode", ["opencode"]), ("Manus", ["manus"]), ("Orca", ["orca"]), ("Warp", ["warp"]), ("Zed", ["zed"]),
    ]
    /// Apps that go by another name on the Mac than in conversation: Codex lives inside the ChatGPT app, for one.
    public static let bundles: [String: [String]] = [
        "Claude": ["com.anthropic.claudefordesktop"],
        "ChatGPT": ["com.openai.chat", "com.openai.codex"],
        "Codex": ["com.openai.codex"],
        "Antigravity": ["com.google.antigravity", "com.google.antigravity-ide"],
        "Antigravity IDE": ["com.google.antigravity-ide"],
        "T3 Code": ["com.t3tools.t3code"],
        "Cursor": ["com.todesktop.230313mzl4w4u92"],
        "Gemini": ["com.google.GeminiMacOS"],
        "Grok": ["com.grokapp.desktop"],
        "Grok Bot": ["com.anysphere.sand"],
        "Orca": ["com.stablyai.orca"],
        "豆包": ["com.bot.pc.doubao", "com.work.pc.doubao"],
    ]
    /// Other spellings that the English recogniser uses. The Chinese list is no good here: "clock" and "deep" are everyday words.
    private static let english: [String: [String]] = ["Claude Code": ["cloudcode", "clodcode", "clawedcode"], "Claude": ["claud", "clod", "cloud", "clawed", "clode"], "Codex": ["codecs", "kodex", "goldex", "godex", "godecs", "goldexs"], "ChatGPT": ["chadgpt", "gpt"], "Grok": ["grock", "groc"], "Grok Bot": ["grockbot", "grokbob", "grockbob", "grockbach", "grokbach", "grockback", "grokbought", "grockbought", "growbot", "grogbot", "grockbut", "grokbut", "grokbat", "grockbat", "grockbop", "grokbop"], "Grok Build": ["grockbuild", "grokbuilt", "grockbuilt", "grokbill", "growbuild", "gropbild"], "Gemini": ["jemini", "geminy", "jemmyandi", "gemmini"], "Antigravity": ["antigrav", "antegravity", "auntgravity"], "Antigravity IDE": ["antigravityide", "antigravide"], "T3 Code": ["t3code", "tthreecode"], "GitHub Copilot": ["copilot"],
                                                       "豆包": ["doubao"], "通义千问": ["qwen", "tongyi"], "腾讯元宝": ["yuanbao"], "Kimi": ["kimmy"]]
    /// The agent's name for the reader.
    public static func shown(_ name: String) -> String { L(name, ["豆包": "Doubao", "通义千问": "Qwen", "腾讯元宝": "Yuanbao"][name] ?? name) }
    public static let browsers: Set<String> = ["com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "company.thebrowser.dia", "com.microsoft.edgemac", "org.mozilla.firefox", "com.brave.Browser", "com.openai.atlas"]

    /// Letters and digits only, for comparing what was typed with what a text box shows.
    public static func plain(_ s: String) -> String { s.filter { $0.isLetter || $0.isNumber }.lowercased() }
    static func squeeze(_ s: String) -> String { s.lowercased().filter { !$0.isWhitespace && $0 != "-" } }
    /// The agent an app or window name belongs to.
    public static func agent(named s: String) -> String? {
        let t = squeeze(s)
        return agents.first { a in squeeze(a.name) == t || t.hasPrefix(squeeze(a.name)) || a.heard.contains(t) }?.name
    }
    /// Whether the app in front is one that "它" can mean: an agent, a terminal, or a browser showing one. Chats with people are not.
    public static func isAgent(app: String, title: String, bundleID: String) -> Bool {
        if Gate.terminals.contains(bundleID) || agent(named: app) != nil || bundles.values.contains(where: { $0.contains(bundleID) }) { return true }
        guard browsers.contains(bundleID) else { return false }
        let t = title.lowercased(); return agents.contains { a in a.name.count > 3 && t.contains(a.name.lowercased()) }
    }
    public static func isTerminal(_ bundleID: String) -> Bool { Gate.terminals.contains(bundleID) }

    private static let saying = "(?:说一声|说一下|说一句|说|讲|发一句|发消息说|发消息)", mark = #"[，,：:、\s]*"#
    // MARK: names that are easily mixed up

    /// "Grok Bot" and "Grok Build" start alike, and the recogniser writes both in many ways: grockbop, gropbild, 格罗克波特. The l before the end tells them apart.
    private static func grok(_ s: String) -> String? {
        let t = squeeze(s)
        func fits(_ p: String) -> Bool { t.range(of: "^(?:\(p))$", options: .regularExpression) != nil }
        let zh = "(?:格|古|哥|葛)(?:罗|洛|落|萝)(?:克|可|科)?", latin = t == s.lowercased() ? "gr[ou]+[ckgptwx]{0,3}" : "gr[ou]+w?[ckgx]{1,3}"   // in one word any stop will do; "group bought" is two
        if fits("(?:\(latin)|\(zh))(?:b(?:ui|ue|i|u)l+[dt]?s?|(?:比|必|碧|毕)(?:尔|而|欧)?(?:德|的|得))") { return "Grok Build" }
        if fits("(?:\(latin)|\(zh))(?:b[aeou]+(?:gh)?[tpbkdc]{0,2}h?|(?:波|伯|博|勃|巴|鲍)(?:特|的|得))") { return "Grok Bot" }
        return nil
    }
    /// Writes these names properly inside a Chinese sentence. English ones are left alone: "ask Grok but not now".
    public static func tidy(_ s: String) -> String {
        guard s.isEastAsian, let re = try? NSRegularExpression(pattern: #"[A-Za-z]+(?:[ -][A-Za-z]+){0,2}|[格古哥葛][罗洛落萝][克可科]?\s*(?:[A-Za-z]+|[波伯博勃巴鲍比必碧毕][尔而欧]?[特的得德])"#) else { return s }
        var out = s
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range, in: s) else { continue }
            // Up to three words may stand together: try the longest stretch from each word on.
            let words = s[r].split(whereSeparator: { $0 == " " || $0 == "-" })
            search: for i in words.indices { for j in words.indices.reversed() where j >= i {
                let part = words[i].startIndex..<words[j].endIndex
                if let n = grok(String(s[part])) { if s[part] != n { out.replaceSubrange(out.index(out.startIndex, offsetBy: s.distance(from: s.startIndex, to: part.lowerBound))..<out.index(out.startIndex, offsetBy: s.distance(from: s.startIndex, to: part.upperBound)), with: n) }; break search }
            } }
        }
        return out
    }
    /// The agent meant by a misheard name that stands alone, as in "open grock bob".
    public static func known(_ name: String) -> String? {
        let t = squeeze(name)
        return grok(name) ?? agents.first { squeeze($0.name) == t || english[$0.name]?.contains(t) == true || Lang.current == .zh && $0.heard.contains(t) }?.name
    }
    /// When a model picked an app whose name begins like the one the user said, the user's word counts.
    public static func meant(_ chosen: String, goal: String, apps: [String]) -> String {
        func first(_ s: String) -> String { s.lowercased().split(separator: " ").first.map(String.init) ?? "" }
        let f = first(chosen); guard f.count > 2 else { return chosen }
        // "不是 Grok Build，是 Grok Bot": a name behind a "not" was not asked for.
        let g = goal.lowercased()
        func said(_ n: String) -> Bool {
            let name = n.split(separator: " ").map { NSRegularExpression.escapedPattern(for: $0.lowercased()) }.joined(separator: #"[\s-]*"#)
            let all = g.components(separatedBy: "\u{0}")[0], left = all.replacingOccurrences(of: #"(?:不是|不要|不用|不等于|别|没让你|not|don['’]t)\s*(?:打开|开|切到|用|open|use)?\s*(?:the\s+)?"# + name + "(?![a-z])", with: "", options: .regularExpression)
            return left.range(of: "(?<![a-z])" + name + "(?![a-z])", options: .regularExpression) != nil
        }
        guard !said(chosen) else { return chosen }
        let others = Set(apps).filter { $0 != chosen && first($0) == f && said($0) }
        return others.max { $0.count < $1.count } ?? chosen
    }

    // "跟 X 说 …" needs the verb; "让 X …" and "问 X …" do not.
    private static let forms: [NSRegularExpression] = {
        let polite = "^(?:请|麻烦|帮我|替我|给我|你|去|再|那|然后)*"
        return [polite + "(?:跟|和|对|给|向)NAME\(mark)\(saying)\(mark)(.+)$",
                polite + "(?:让|叫|请|告诉|通知|转告|问一下|问问|问下|问)NAME\(mark)(?:\(saying)[，,：:、]+)?\(mark)(.+)$"].map {
            try! NSRegularExpression(pattern: $0.replacingOccurrences(of: "NAME", with: "\\s*(\(names)|他|她|它)"), options: [.caseInsensitive])
        }
    }()
    /// "Tell X to …", "ask X …", "let X know …", and "say … to X" with the message first.
    /// "Codex to …" is there because the first word of a sentence is easily lost.
    private static let englishForms: [(re: NSRegularExpression, name: Int, text: Int)] = {
        let known = pattern(agents.flatMap { a in (a.name.isEastAsian ? [] : [squeeze(a.name)]) + (english[a.name] ?? []) }), polite = #"^(?:(?:please|now|then|and|can you|could you|would you|go)[\s,]+)*"#
        return [(polite + #"(?:tell|ask|message)\s+(NAME)(?:[\s,:]+(?:to|that)\s+|[\s,:]+)(.+)$"#, 1, 2), (#"^(NAME)\s+to\s+(.+)$"#, 1, 2), (polite + #"let\s+(NAME)\s+know[\s,:]+(?:that\s+)?(.+)$"#, 1, 2), (polite + #"say[\s,:]+(.+?)\s+to\s+(NAME)[.!?]?$"#, 2, 1)].map {
            (try! NSRegularExpression(pattern: $0.0.replacingOccurrences(of: "NAME", with: $0.0.hasPrefix("^(NAME)") ? known : known + "|it"), options: [.caseInsensitive]), $0.1, $0.2)
        }
    }()
    private static func englishMatch(_ s: String, front: Bool) -> Message? {
        for f in englishForms {
            guard let m = f.re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let n = Range(m.range(at: f.name), in: s), let t = Range(m.range(at: f.text), in: s) else { continue }
            let name = squeeze(String(s[n])), text = s[t].trimmingCharacters(in: CharacterSet(charactersIn: ",: "))
            guard !Reflex.normalize(text).isEmpty else { return nil }
            if name == "it" { return front ? Message(nil, text) : nil }
            return agents.first { squeeze($0.name) == name || english[$0.name]?.contains(name) == true }.map { Message($0.name, text) }
        }
        return nil
    }
    /// Every name as a pattern that allows spaces between its parts.
    private static let names = pattern(agents.flatMap { [squeeze($0.name)] + $0.heard })
    private static func pattern(_ names: [String]) -> String {
        names.sorted { $0.count > $1.count }.map { n in
            n.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[\\s-]*") + (n.last!.isASCII ? "(?![A-Za-z])" : "")   // "claud" is not a name inside "claude"
        }.joined(separator: "|")
    }

    /// Agents whose names may be guessed from the sound. Terminals are left out: a wrong guess there would run a command.
    static let guessable: Set<String> = ["Claude", "Codex", "ChatGPT", "Cursor", "Gemini", "Grok", "Kimi", "DeepSeek", "Perplexity", "Windsurf", "Antigravity"]
    /// People whose names sound just like an agent's.
    static let people: Set<String> = ["claudia", "claudio", "clyde", "claudie", "cloe", "chloe"]
    /// The consonants of a word as they sound, so that "Jaminie" and "Gemini" are the same: jmn.
    static func sound(_ s: String) -> [Character] {
        var t = s.lowercased().filter { $0.isASCII && $0.isLetter }
        for (a, b) in [("ph", "f"), ("ck", "k"), ("ch", "C"), ("ge", "je"), ("gi", "ji"), ("ce", "se"), ("ci", "si"), ("c", "k"), ("C", "c"), ("q", "k"), ("x", "ks"), ("z", "s"), ("sh", "s")] { t = t.replacingOccurrences(of: a, with: b) }
        var out: [Character] = []
        for (i, c) in t.enumerated() where (i == 0 || !"aeiouywh".contains(c)) && out.last != c { out.append(c) }
        if out.last == "d" { out[out.count - 1] = "t" }   // "Cloth" and "Claude" end alike
        return out
    }
    /// The one agent a misheard name sounds like. It has to match exactly: "Grace" and "Jimmy" are people, not Grok and Gemini.
    static func guess(_ heard: String, among: (String) -> Bool) -> String? {
        let h = sound(heard)
        if people.contains(heard.lowercased()) { return nil }
        guard h.count > 2 || h.count == 2 && "aeiy".contains(heard.lowercased().last!) else { return nil }   // "Kimmy" is Kimi, "Kim" is not
        let same = guessable.filter { sound($0) == h && among($0) }
        return same.count == 1 ? same.first : nil
    }
    private static let foreign: [NSRegularExpression] = ["(?:跟|和|对|给|向)\\s*([A-Za-z][A-Za-z .'-]{1,15}?)\(mark)\(saying)\(mark)(.+)$", "(?:让|叫|告诉|通知|转告|问一下|问问|问下|问)\\s*([A-Za-z][A-Za-z.'-]{1,15})(?![A-Za-z])\(mark)(?:\(saying)[，,：:、]+)?\(mark)(.+)$"].map { try! NSRegularExpression(pattern: "^(?:请|麻烦|帮我|替我|你|再)*" + $0) }

    /// `front` says whether "它" has somebody to refer to. `reachable` says which agents are on this Mac: only those are guessed when a foreign name was misheard, and never when `taken` knows the name.
    public static func match(_ heard: String, front: Bool, reachable: (String) -> Bool = { _ in false }, taken: (String) -> Bool = { _ in false }) -> Message? {
        let s = heard.trimmingCharacters(in: .whitespacesAndNewlines), all = NSRange(s.startIndex..., in: s)
        for f in forms {
            guard let m = f.firstMatch(in: s, range: all), let n = Range(m.range(at: 1), in: s), let t = Range(m.range(at: 2), in: s) else { continue }
            let name = squeeze(String(s[n])), text = s[t].trimmingCharacters(in: CharacterSet(charactersIn: "，,：:、 "))
            guard !Reflex.normalize(text).isEmpty else { return nil }
            if ["他", "她", "它"].contains(name) { return front ? Message(nil, text) : nil }
            guard let a = agents.first(where: { squeeze($0.name) == name || $0.heard.contains(name) }) else { return nil }
            return Message(a.name, text)
        }
        if !s.isEastAsian || s.range(of: #"^\s*(?:please|tell|ask|let|say|message|can|could)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return englishMatch(s, front: front) }
        for f in foreign {
            guard let m = f.firstMatch(in: s, range: all), let n = Range(m.range(at: 1), in: s), let t = Range(m.range(at: 2), in: s) else { continue }
            let text = s[t].trimmingCharacters(in: CharacterSet(charactersIn: "，,：:、 "))
            if !Reflex.normalize(text).isEmpty, !taken(String(s[n])), let a = guess(String(s[n]), among: reachable) { return Message(a, text) }
        }
        return nil
    }
}

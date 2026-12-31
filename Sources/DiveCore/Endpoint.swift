import Foundation

/// How the fast brain talks to the decision model.
public enum DecisionMode: String, CaseIterable, Codable, Sendable, Equatable {
    case openrouter
    case chatJSON = "chat_json"

    public init?(parsing raw: String?) {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !s.isEmpty else { return nil }
        switch s {
        case "openrouter": self = .openrouter
        case "chat_json", "chatjson", "openai": self = .chatJSON
        default: return nil
        }
    }
}

/// Pure helpers for normalizing and classifying the configured OpenAI-compatible API endpoint.
public enum Endpoint {
    public static let defaultLocalBaseURL = "http://127.0.0.1:8000/v1"
    public static let openRouterBaseURL = "https://openrouter.ai/api/v1"
    public static let defaultOpenRouterFastModels = [
        "perplexity/guardian-1-decider",
        "nvidia/nemotron-3.5-decision-8b",
        "cloudflare/clef-flash",
        "subquadratic/subq-snap-1.3",
    ]
    public static let defaultOpenRouterSlowModel = "qwen/qwen3.8-flash"
    public static let defaultLocalSlowModel = "gpt-4o-mini"

    /// Normalizes a user-supplied base URL string (trims whitespace and trailing slashes) and verifies http/https + host.
    public static func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty,
              let components = URLComponents(string: s),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              let url = components.url else { return nil }
        return url
    }

    /// Joins a relative API path (e.g. "chat/completions" or "models") onto a normalized base URL.
    public static func url(base: URL, path: String) -> URL {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return base }
        var out = base
        for segment in trimmed.split(separator: "/") {
            out.appendPathComponent(String(segment), isDirectory: false)
        }
        return out
    }

    /// True only when pointing at openrouter.ai.
    public static func isOpenRouter(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "openrouter.ai" || host.hasSuffix(".openrouter.ai")
    }

    /// True for loopback addresses where system proxies should be bypassed.
    public static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return bare == "localhost" || bare == "127.0.0.1" || bare == "::1" || bare.hasPrefix("127.") || bare.hasSuffix(".localhost")
    }

    /// True for loopback, mDNS (.local), or RFC1918/link-local private LAN addresses.
    public static func isPrivateNetwork(_ url: URL) -> Bool {
        if isLoopback(url) { return true }
        guard let host = url.host?.lowercased() else { return false }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if bare.hasSuffix(".local") || bare.hasSuffix(".internal") || bare.hasSuffix(".lan") { return true }
        let parts = bare.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) {
            if parts[0] == 10 { return true }
            if parts[0] == 192 && parts[1] == 168 { return true }
            if parts[0] == 172 && (16...31).contains(parts[1]) { return true }
            if parts[0] == 169 && parts[1] == 254 { return true }
            if parts[0] == 100 && (64...127).contains(parts[1]) { return true }   // CGNAT / Tailscale
        }
        if bare.hasPrefix("fc") || bare.hasPrefix("fd") || bare.hasPrefix("fe80:") { return true }
        return false
    }

    /// Parses a comma/newline separated model list string into non-empty model names.
    public static func parseModelList(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

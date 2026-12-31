import Foundation
import DiveCore

/// Talks to the configured OpenAI-compatible (or OpenRouter) model gateway.
final class Brain: @unchecked Sendable {
    private let system: URLSession, direct: URLSession
    private let lock = NSLock()
    private var _session: URLSession
    private var _used = Usage()
    private var _key: String?
    private var refused: Set<String> = []
    private var noResponseFormat: Set<String> = []
    private var noThinkingOverride: Set<String> = []
    private var _problem = ""
    private var _lastFastMs: Int?
    private var _lastSlowFirstTokenMs: Int?
    private var _lastModel = ""

    /// Why the last request failed, in words for the user.
    var problem: String { lock.withLock { _problem } }
    var lastFastMs: Int? { lock.withLock { _lastFastMs } }
    var lastSlowFirstTokenMs: Int? { lock.withLock { _lastSlowFirstTokenMs } }
    var lastModel: String { lock.withLock { _lastModel } }
    var key: String? { get { lock.withLock { _key } } set { lock.withLock { _key = newValue?.isEmpty == true ? nil : newValue } } }
    /// Everything used since the app was opened.
    var used: Usage { lock.withLock { _used } }
    /// Called after every answer with what it took.
    var onUse: (@Sendable (Usage) -> Void)?
    private func count(_ u: Usage) { guard u != Usage() else { return }; lock.withLock { _used += u }; onUse?(u) }
    private var session: URLSession { lock.withLock { _session } }

    // MARK: externalized configuration

    /// Pure offline mode: blocks all outbound model requests; only local reflexes/relays/macros run.
    var offlineOnly: Bool { UserDefaults.standard.bool(forKey: "offlineOnly") }

    /// Active Keychain account name (allows per-profile isolated API keys).
    var keychainAccount: String {
        let s = UserDefaults.standard.string(forKey: "keychainAccount")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return s.isEmpty ? Keychain.defaultAccount : s
    }

    /// Active API base URL: UserDefaults("apiBaseURL") -> env VOICEDIVE_API_BASE_URL / OPENAI_BASE_URL -> local default.
    var apiBaseURL: URL {
        let env = ProcessInfo.processInfo.environment
        for raw in [UserDefaults.standard.string(forKey: "apiBaseURL"), env["VOICEDIVE_API_BASE_URL"], env["OPENAI_BASE_URL"]] {
            if let raw, let url = Endpoint.normalize(raw) { return url }
        }
        return URL(string: Endpoint.defaultLocalBaseURL)!
    }

    var apiBaseURLString: String { apiBaseURL.absoluteString }
    var isOpenRouter: Bool { Endpoint.isOpenRouter(apiBaseURL) }
    var isLoopback: Bool { Endpoint.isLoopback(apiBaseURL) }

    /// Decision protocol mode: `openrouter` or `chat_json`.
    var decisionMode: DecisionMode {
        let env = ProcessInfo.processInfo.environment
        if let m = DecisionMode(parsing: UserDefaults.standard.string(forKey: "decisionMode")) { return m }
        if let m = DecisionMode(parsing: env["VOICEDIVE_DECISION_MODE"]) { return m }
        return isOpenRouter ? .openrouter : .chatJSON
    }

    /// Slow text/planning model name.
    var slowModel: String {
        let env = ProcessInfo.processInfo.environment
        for raw in [UserDefaults.standard.string(forKey: "slowModel"), env["VOICEDIVE_SLOW_MODEL"]] {
            if let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
        }
        return isOpenRouter ? Endpoint.defaultOpenRouterSlowModel : Endpoint.defaultLocalSlowModel
    }

    /// Optional dedicated vision/multimodal model; falls back to `slowModel` when unset.
    var visionModel: String {
        let env = ProcessInfo.processInfo.environment
        for raw in [UserDefaults.standard.string(forKey: "visionModel"), env["VOICEDIVE_VISION_MODEL"]] {
            if let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return s }
        }
        return slowModel
    }

    /// Raw configured visionModel (may be empty if inheriting `slowModel`).
    var configuredVisionModel: String {
        UserDefaults.standard.string(forKey: "visionModel")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Fast decision model names tried in order.
    var fastModels: [String] {
        if let arr = UserDefaults.standard.stringArray(forKey: "fastModels") {
            let cleaned = arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !cleaned.isEmpty { return cleaned }
        }
        let fromString = Endpoint.parseModelList(UserDefaults.standard.string(forKey: "fastModels"))
        if !fromString.isEmpty { return fromString }
        let fromEnv = Endpoint.parseModelList(ProcessInfo.processInfo.environment["VOICEDIVE_FAST_MODELS"])
        if !fromEnv.isEmpty { return fromEnv }
        return decisionMode == .openrouter ? Endpoint.defaultOpenRouterFastModels : [slowModel]
    }

    /// Thinking/reasoning suppression mode for `/chat/completions`.
    var thinkingMode: ThinkingMode {
        let raw = UserDefaults.standard.string(forKey: "thinkingMode") ?? ProcessInfo.processInfo.environment["VOICEDIVE_THINKING_MODE"] ?? ""
        return ThinkingMode(rawValue: raw) ?? .auto
    }

    /// Whether periodic warmup probes are enabled. Disabled by default for local/private gateways; overridable via UserDefaults("keepWarm").
    var keepWarmEnabled: Bool {
        if offlineOnly { return false }
        if UserDefaults.standard.object(forKey: "keepWarm") != nil {
            return UserDefaults.standard.bool(forKey: "keepWarm")
        }
        if let env = ProcessInfo.processInfo.environment["VOICEDIVE_KEEP_WARM"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if ["1", "true", "yes", "on"].contains(env) { return true }
            if ["0", "false", "no", "off"].contains(env) { return false }
        }
        return !Endpoint.isPrivateNetwork(apiBaseURL)
    }

    /// Timeout (seconds) for fast brain requests. Overridable via UserDefaults("fastTimeout").
    private var fastTimeout: Double {
        let v = UserDefaults.standard.double(forKey: "fastTimeout")
        if v > 0 { return v }
        return decisionMode == .openrouter ? 3 : 25
    }

    /// Timeout (seconds) for slow brain streaming requests. Overridable via UserDefaults("slowTimeout").
    private var slowTimeout: Double {
        let v = UserDefaults.standard.double(forKey: "slowTimeout")
        if v > 0 { return v }
        return isOpenRouter ? 10 : 60
    }

    /// Whether `response_format: {type: "json_object"}` should be tried first in `chat_json` mode.
    private var chatJSONResponseFormatEnabled: Bool {
        if UserDefaults.standard.object(forKey: "chatJSONResponseFormat") != nil {
            return UserDefaults.standard.bool(forKey: "chatJSONResponseFormat")
        }
        return true
    }

    /// True if an endpoint was explicitly configured (via UI, UserDefaults, or env vars).
    var hasConfiguredEndpoint: Bool {
        if UserDefaults.standard.bool(forKey: "connectionReady") { return true }
        if let raw = UserDefaults.standard.string(forKey: "apiBaseURL"), Endpoint.normalize(raw) != nil { return true }
        let env = ProcessInfo.processInfo.environment
        if let raw = env["VOICEDIVE_API_BASE_URL"], Endpoint.normalize(raw) != nil { return true }
        if let raw = env["OPENAI_BASE_URL"], Endpoint.normalize(raw) != nil { return true }
        return false
    }

    /// True when requests can be sent: not offline-only AND either an API key is present or an endpoint is configured.
    var isReady: Bool {
        guard !offlineOnly else { return false }
        if let k = key, !k.isEmpty { return true }
        return hasConfiguredEndpoint
    }

    /// Persists a newly configured endpoint and optional API key, resetting cached per-model fallbacks.
    func applyEndpoint(baseURL: URL, apiKey: String?) {
        UserDefaults.standard.set(baseURL.absoluteString, forKey: "apiBaseURL")
        UserDefaults.standard.set(false, forKey: "offlineOnly")
        UserDefaults.standard.set(true, forKey: "connectionReady")
        lock.withLock {
            _key = apiKey?.isEmpty == true ? nil : apiKey
            refused.removeAll()
            noResponseFormat.removeAll()
            noThinkingOverride.removeAll()
            _problem = ""
            if Endpoint.isLoopback(baseURL) { _session = direct }
        }
    }

    /// Persists full gateway & model settings from the Settings UI / ProfileStore and clears cached per-model fallbacks.
    func applySettings(
        baseURL: URL,
        apiKey: String?,
        decisionMode: DecisionMode,
        fastModels: [String],
        slowModel: String,
        visionModel: String = "",
        thinkingMode: ThinkingMode = .auto,
        keepWarm: Bool,
        offlineOnly: Bool = false,
        keychainAccount: String = Keychain.defaultAccount
    ) {
        let d = UserDefaults.standard
        d.set(baseURL.absoluteString, forKey: "apiBaseURL")
        d.set(decisionMode.rawValue, forKey: "decisionMode")
        let cleanedFast = fastModels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if cleanedFast.isEmpty { d.removeObject(forKey: "fastModels") } else { d.set(cleanedFast, forKey: "fastModels") }
        let cleanedSlow = slowModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanedSlow.isEmpty { d.removeObject(forKey: "slowModel") } else { d.set(cleanedSlow, forKey: "slowModel") }
        let cleanedVision = visionModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanedVision.isEmpty { d.removeObject(forKey: "visionModel") } else { d.set(cleanedVision, forKey: "visionModel") }
        d.set(thinkingMode.rawValue, forKey: "thinkingMode")
        d.set(keepWarm, forKey: "keepWarm")
        d.set(offlineOnly, forKey: "offlineOnly")
        d.set(keychainAccount, forKey: "keychainAccount")
        d.set(true, forKey: "connectionReady")
        lock.withLock {
            _key = apiKey?.isEmpty == true ? nil : apiKey
            refused.removeAll()
            noResponseFormat.removeAll()
            noThinkingOverride.removeAll()
            _problem = ""
            if Endpoint.isLoopback(baseURL) { _session = direct }
        }
    }

    init() {
        let a = URLSessionConfiguration.ephemeral; a.timeoutIntervalForRequest = 60; a.httpMaximumConnectionsPerHost = 6; a.waitsForConnectivity = false
        let b = URLSessionConfiguration.ephemeral; b.timeoutIntervalForRequest = 60; b.httpMaximumConnectionsPerHost = 6; b.waitsForConnectivity = false; b.connectionProxyDictionary = [:]
        system = URLSession(configuration: a); direct = URLSession(configuration: b)
        _session = Endpoint.isLoopback(URL(string: Endpoint.defaultLocalBaseURL)!) ? direct : system
        let acc = UserDefaults.standard.string(forKey: "keychainAccount") ?? Keychain.defaultAccount
        _key = Keychain.read(account: acc).flatMap { $0.isEmpty ? nil : $0 }
        if Endpoint.isLoopback(apiBaseURL) { _session = direct } else { _session = system }
    }

    // MARK: network & warmup

    private func preferredRoutes(for base: URL) -> [URLSession] {
        if Endpoint.isLoopback(base) { return [direct] }
        let now = session
        return [now, now === direct ? system : direct]
    }

    private func request(base: URL, path: String, body: Data?, apiKey: String?, timeout: Double) -> URLRequest {
        var r = URLRequest(url: Endpoint.url(base: base, path: path), timeoutInterval: timeout)
        r.httpMethod = body == nil ? "GET" : "POST"
        r.httpBody = body
        if let apiKey, !apiKey.isEmpty { r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }

    /// Opens connections and picks the faster of the system proxy and a direct route.
    /// Skipped for local/private gateways or offline mode unless `keepWarm` is explicitly enabled.
    func warm() async {
        guard isReady else { return }
        let base = apiBaseURL
        if Endpoint.isLoopback(base) { lock.withLock { _session = direct } }
        guard keepWarmEnabled else {
            Log.note("warmup skipped (\(base.host ?? base.absoluteString))")
            return
        }
        let routes = Endpoint.isLoopback(base) ? [direct] : [system, direct]
        let probeKey = key
        let best = await withTaskGroup(of: (URLSession, Double)?.self) { g -> (URLSession, Double)? in
            for s in routes {
                g.addTask {
                    var t = 0.0
                    for i in 0..<2 {
                        let c = ContinuousClock.now
                        let req = self.request(base: base, path: "models", body: nil, apiKey: probeKey, timeout: 4)
                        guard let (_, r) = try? await s.data(for: req), let code = (r as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { return nil }
                        if i > 0 { t += (ContinuousClock.now - c) / .milliseconds(1) }
                    }
                    return (s, t)
                }
            }
            var b: (URLSession, Double)?
            for await r in g { if let r, r.1 < (b?.1 ?? .infinity) { b = r; lock.withLock { _session = r.0 } } }
            return b
        }
        if let best { Log.note("network \(best.0 === direct ? "direct" : "system proxy"), round trip \(Int(best.1)) ms") } else { Log.note("network unreachable") }
    }

    /// Keeps the active connection warm between commands when enabled.
    func keepWarm() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, isReady, keepWarmEnabled else { continue }
            let base = apiBaseURL, k = key
            let route = Endpoint.isLoopback(base) ? direct : session
            _ = try? await route.data(for: request(base: base, path: "models", body: nil, apiKey: k, timeout: 4))
        }
    }

    /// Probes `GET {baseURL}/models` (with optional Bearer key) and returns the HTTP status code, payload data, and winning route.
    func probeModels(baseURL: URL, apiKey: String?) async -> (code: Int, data: Data, by: URLSession)? {
        let routes = Endpoint.isLoopback(baseURL) ? [direct] : [system, direct]
        return await withTaskGroup(of: (Int, Data, URLSession)?.self) { g in
            for s in routes {
                g.addTask {
                    let r = self.request(base: baseURL, path: "models", body: nil, apiKey: apiKey, timeout: 10)
                    guard let (d, resp) = try? await s.data(for: r), let code = (resp as? HTTPURLResponse)?.statusCode else { return nil }
                    return (code, d, s)
                }
            }
            var fallback: (Int, Data, URLSession)?
            for await a in g {
                guard let a else { continue }
                if (200..<300).contains(a.0) { g.cancelAll(); return a }
                if fallback == nil || (a.0 < 500 && fallback!.0 >= 500) { fallback = a }
            }
            return fallback
        }
    }

    /// Queries `GET {baseURL}/models` and parses OpenAI-compatible model IDs (`data[].id`).
    func fetchModels(baseURL: URL, apiKey: String?) async -> (code: Int?, models: [String]) {
        guard let res = await probeModels(baseURL: baseURL, apiKey: apiKey) else { return (nil, []) }
        if (200..<300).contains(res.code) {
            lock.withLock { _session = res.by }
            if let root = try? JSONSerialization.jsonObject(with: res.data) as? [String: Any],
               let list = root["data"] as? [[String: Any]] {
                let ids = list.compactMap { ($0["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                return (res.code, ids)
            }
            return (res.code, [])
        }
        return (res.code, [])
    }

    /// Validates an endpoint + optional API key via `GET {baseURL}/models`; 2xx succeeds, non-2xx returns the HTTP code, nil means unreachable.
    func verify(baseURL: URL, apiKey: String?) async -> Int? {
        guard let res = await probeModels(baseURL: baseURL, apiKey: apiKey) else { return nil }
        if (200..<300).contains(res.code) { lock.withLock { _session = res.by } }
        return res.code
    }

    /// Legacy helper kept for probes/compatibility: checks whether the current endpoint accepts a key.
    func accepts(_ k: String) async -> Bool? {
        await verify(baseURL: apiBaseURL, apiKey: k).map { (200..<300).contains($0) }
    }

    /// Exchanges an OpenRouter OAuth code for a key (only used when the user explicitly expands and starts OpenRouter OAuth).
    func redeem(code: String, verifier: String) async -> String? {
        guard let orBase = Endpoint.normalize(Endpoint.openRouterBaseURL),
              let route = await probeModels(baseURL: orBase, apiKey: nil)?.by,
              let body = try? JSONSerialization.data(withJSONObject: ["code": code, "code_verifier": verifier, "code_challenge_method": "S256"]) else {
            Log.note("sign-in: network unreachable"); return nil
        }
        let r = request(base: orBase, path: "auth/keys", body: body, apiKey: nil, timeout: 15)
        guard let (d, a) = try? await route.data(for: r), let c = (a as? HTTPURLResponse)?.statusCode else { Log.note("sign-in: no answer"); return nil }
        Log.note("sign-in answered: http \(c)")
        return c == 200 ? (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["key"] as? String : nil
    }

    // MARK: fast brain

    /// Asks the decision model. If it is slow or refuses, the next model is asked too, and the earliest answer wins.
    func decide(_ q: DecisionRequest) async -> Decision? {
        guard !offlineOnly else { return nil }
        let c = ContinuousClock.now
        let mode = decisionMode, base = apiBaseURL, configured = fastModels
        var models = configured.filter { m in lock.withLock { !refused.contains(m) } }
        if models.isEmpty { models = configured }
        let dualRoute = Endpoint.isOpenRouter(base) && mode == .openrouter && !Endpoint.isLoopback(base)
        let staggerMs = mode == .openrouter ? 900 : 2500

        let d = await withTaskGroup(of: (Decision, String)?.self) { g -> (Decision, String)? in
            var next = models.makeIterator(), open = 0
            func send(_ m: String?, other: Bool) {
                if let m {
                    open += 1
                    g.addTask {
                        guard let dec = await self.ask(m, q, mode: mode, base: base, otherRoute: other) else { return nil }
                        return (dec, m)
                    }
                }
            }
            let first = next.next()
            send(first, other: false)
            if dualRoute { send(first, other: true) }
            g.addTask { try? await Task.sleep(for: .milliseconds(staggerMs)); return nil }; open += 1
            while open > 0, let r = await g.next() {
                open -= 1
                if let r { g.cancelAll(); return r }
                if Task.isCancelled { return nil }
                send(next.next(), other: false)
            }
            return nil
        }
        let elapsedMs = Int((ContinuousClock.now - c) / .milliseconds(1))
        if let (dec, modelName) = d {
            count(dec.usage)
            lock.withLock { _lastFastMs = elapsedMs; _lastModel = modelName }
        }
        Log.note("fast brain [\(mode.rawValue)] \(elapsedMs) ms, confidence \(d.map { String(format: "%.2f", $0.0.confidence) } ?? "-")")
        return d?.0
    }

    private func ask(_ model: String, _ q: DecisionRequest, mode: DecisionMode, base: URL, otherRoute: Bool) async -> Decision? {
        let routes: [URLSession]
        if Endpoint.isLoopback(base) {
            routes = [direct]
        } else if otherRoute {
            let now = session
            routes = [now === direct ? system : direct]
        } else if Endpoint.isOpenRouter(base) && mode == .openrouter {
            routes = [session]
        } else {
            routes = preferredRoutes(for: base)
        }

        let currentKey = key
        let isOR = Endpoint.isOpenRouter(base)
        let cacheKey = "\(base.absoluteString)|\(model)"

        for (idx, s) in routes.enumerated() {
            switch mode {
            case .openrouter:
                let req = request(base: base, path: "decisions", body: q.body(model: model), apiKey: currentKey, timeout: fastTimeout)
                do {
                    let (data, r) = try await s.data(for: req)
                    let code = (r as? HTTPURLResponse)?.statusCode ?? 0
                    if code == 200 {
                        if (otherRoute || idx > 0), !Task.isCancelled { lock.withLock { _session = s } }
                        return Decision(data: data, actions: q.actions)
                    }
                    Log.note("\(model) refused: http \(code)")
                    lock.withLock {
                        if [400, 403, 404, 422].contains(code) { refused.insert(model) }
                        _problem = code == 403 ? L("判断模型在当前地区不可用", "The decision model is not offered in this region") : Failure.http(code).localizedDescription
                    }
                    return nil
                } catch {
                    if !Task.isCancelled {
                        Log.note("\(model) \(s === direct ? "direct" : "system proxy") failed: \((error as? URLError)?.code.rawValue ?? 0)")
                        lock.withLock { _problem = (error as? URLError)?.code == .timedOut ? L("模型超时没回话", "The model took too long") : L("网络不通", "No network") }
                    }
                }

            case .chatJSON:
                var tryResponseFormat = chatJSONResponseFormatEnabled && lock.withLock { !noResponseFormat.contains(cacheKey) }
                var tryThinking: ThinkingMode = lock.withLock { noThinkingOverride.contains(cacheKey) ? .auto : thinkingMode }
                for attempt in 0..<3 {
                    let body = q.chatJSONBody(model: model, useResponseFormat: tryResponseFormat, includeOpenRouterFields: isOR, thinkingMode: tryThinking)
                    let req = request(base: base, path: "chat/completions", body: body, apiKey: currentKey, timeout: fastTimeout)
                    do {
                        let (data, r) = try await s.data(for: req)
                        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
                        if (200..<300).contains(code) {
                            if (otherRoute || idx > 0), !Task.isCancelled { lock.withLock { _session = s } }
                            if let decision = Decision(chatJSONData: data, actions: q.actions) {
                                return decision
                            }
                            Log.note("\(model) chat_json unparseable")
                            lock.withLock { _problem = L("决策模型返回格式无法解析", "Decision model returned invalid JSON") }
                            return nil
                        }
                        // Graceful degradation: strip extra thinking override first, then response_format if gateway rejects 400/422.
                        if [400, 422].contains(code), attempt < 2 {
                            if tryThinking != .auto {
                                _ = lock.withLock { noThinkingOverride.insert(cacheKey) }
                                tryThinking = .auto
                                Log.note("\(model) retrying chat_json without thinking override (http \(code))")
                                continue
                            }
                            if tryResponseFormat {
                                _ = lock.withLock { noResponseFormat.insert(cacheKey) }
                                tryResponseFormat = false
                                Log.note("\(model) retrying chat_json without response_format (http \(code))")
                                continue
                            }
                        }
                        Log.note("\(model) chat_json refused: http \(code)")
                        lock.withLock {
                            if [400, 403, 404, 422].contains(code) { refused.insert(model) }
                            _problem = Failure.http(code).localizedDescription
                        }
                        return nil
                    } catch {
                        if !Task.isCancelled {
                            Log.note("\(model) \(s === direct ? "direct" : "system proxy") failed: \((error as? URLError)?.code.rawValue ?? 0)")
                            lock.withLock { _problem = (error as? URLError)?.code == .timedOut ? L("模型超时没回话", "The model took too long") : L("网络不通", "No network") }
                        }
                        break   // try fallback route if available
                    }
                }
            }
        }
        return nil
    }

    enum Failure: LocalizedError {
        case http(Int)
        case offline
        var errorDescription: String? {
            switch self {
            case .offline: return L("当前处于纯离线口令模式", "Offline reflex-only mode is active")
            case .http(let c):
                return c == 401 ? L("认证失败（需要有效的 API 密钥）", "authentication failed (valid API key required)")
                : c == 402 ? L("接口余额不足", "the API balance is used up")
                : L("模型服务出错 \(c)", "model service error \(c)")
            }
        }
    }

    // MARK: slow & vision brain

    /// A reply that starts arriving at once and is kept until somebody reads it or cancels it.
    struct Talk: Sendable { let pieces: AsyncThrowingStream<String, Error>; let cancel: @Sendable () -> Void }

    /// Streams text from the slow model (or dedicated visionModel when `picture != nil`).
    func stream(system s: String, user: String, picture: Data? = nil, maxTokens: Int = 700) -> Talk {
        if offlineOnly {
            let (pieces, k) = AsyncThrowingStream<String, Error>.makeStream()
            k.finish(throwing: Failure.offline)
            return Talk(pieces: pieces) {}
        }
        let base = apiBaseURL, isOR = Endpoint.isOpenRouter(base), currentKey = key
        let model = picture != nil ? visionModel : slowModel
        let cacheKey = "\(base.absoluteString)|\(model)"
        var content: Any = user
        if let p = picture { content = [["type": "text", "text": user], ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(p.base64EncodedString())"]]] }

        func makeBody(thinking: ThinkingMode) -> Data? {
            var payload: [String: Any] = [
                "model": model,
                "stream": true,
                "max_tokens": maxTokens,
                "temperature": 0.2,
                "messages": [["role": "system", "content": s], ["role": "user", "content": content]],
            ]
            for (k, v) in thinking.extraFields(isOpenRouter: isOR) { payload[k] = v }
            if isOR { payload["usage"] = ["include": true] }
            return try? JSONSerialization.data(withJSONObject: payload)
        }

        let routes = preferredRoutes(for: base)
        let timeout: Double = slowTimeout
        let (pieces, k) = AsyncThrowingStream<String, Error>.makeStream()
        let t = Task {
            let c = ContinuousClock.now; var first = true
            var tryThinking: ThinkingMode = self.lock.withLock { self.noThinkingOverride.contains(cacheKey) ? .auto : self.thinkingMode }
            for (idx, route) in routes.enumerated() {
                for attempt in 0..<2 {
                    do {
                        let req = self.request(base: base, path: "chat/completions", body: makeBody(thinking: tryThinking), apiKey: currentKey, timeout: timeout)
                        let (bytes, r) = try await route.bytes(for: req)
                        let code = (r as? HTTPURLResponse)?.statusCode ?? 0
                        if [400, 422].contains(code), tryThinking != .auto, attempt == 0 {
                            _ = self.lock.withLock { self.noThinkingOverride.insert(cacheKey) }
                            tryThinking = .auto
                            Log.note("\(model) retrying stream without thinking override (http \(code))")
                            continue
                        }
                        guard (200..<300).contains(code) else { throw Failure.http(code) }
                        if idx > 0, !Task.isCancelled { self.lock.withLock { self._session = route } }
                        for try await line in bytes.lines where line.hasPrefix("data:") {
                            let raw = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            guard raw.hasPrefix("{"), let j = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { continue }
                            self.count(Usage(answer: j))
                            if let d = ((j["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any])?["content"] as? String, !d.isEmpty {
                                if first {
                                    first = false
                                    let ms = Int((ContinuousClock.now - c) / .milliseconds(1))
                                    self.lock.withLock { self._lastSlowFirstTokenMs = ms; self._lastModel = model }
                                    Log.note("\(picture != nil ? "vision" : "slow") brain [\(model)] first token \(ms) ms")
                                }
                                k.yield(d)
                            }
                        }
                        k.finish(); return
                    } catch {
                        let isLast = idx == routes.count - 1
                        if Task.isCancelled || !first || error is Failure || isLast { k.finish(throwing: error); return }
                        break
                    }
                }
            }
        }
        k.onTermination = { _ in t.cancel() }
        return Talk(pieces: pieces) { t.cancel() }
    }

    /// Convenience one-shot completion built on `stream(...)` for clipboard / selection quick edits.
    func complete(system s: String, user: String, maxTokens: Int = 900) async throws -> String {
        var out = ""
        let talk = stream(system: s, user: user, picture: nil, maxTokens: maxTokens)
        defer { talk.cancel() }
        for try await piece in talk.pieces { out += piece }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

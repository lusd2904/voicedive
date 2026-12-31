import AppKit
import CryptoKit
import Network
import DiveCore

/// Manages connecting VoiceDive to an OpenAI-compatible gateway (with optional API key),
/// plus an optional collapsed legacy OpenRouter OAuth flow.
@MainActor final class Link: ObservableObject {
    enum Step: Equatable { case idle, waiting, checking, done, failed(String) }
    @Published private(set) var step = Step.idle
    private let brain: Brain
    private var listener: NWListener?, verifier = "", state = "", giveUp: Task<Void, Never>?

    init(_ b: Brain) {
        brain = b
        if b.isReady { step = .done }
    }

    var currentBaseURL: String { brain.apiBaseURLString }
    var currentKey: String { brain.key ?? "" }
    var currentMode: DecisionMode { brain.decisionMode }
    var currentSlowModel: String { brain.slowModel }
    var hasKey: Bool { brain.key != nil }

    static func random() -> String { Data((0..<32).map { _ in UInt8.random(in: 0...255) }).urlSafe }
    static func challenge(_ v: String) -> String { Data(SHA256.hash(data: Data(v.utf8))).urlSafe }
    static func page(port: UInt16, challenge: String, state: String) -> URL {
        var u = URLComponents(string: "https://openrouter.ai/auth")!
        u.queryItems = [.init(name: "callback_url", value: "http://localhost:\(port)/callback"), .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"), .init(name: "state", value: state)]
        return u.url!
    }
    /// The code in the browser's request, if it answers our own question.
    static func code(in request: String, state: String) -> String? {
        let w = request.split(separator: "\r\n").first?.split(separator: " ") ?? []
        guard w.count >= 2, w[0] == "GET", let u = URLComponents(string: "http://localhost\(w[1])"), u.path == "/callback" else { return nil }
        func v(_ n: String) -> String? { u.queryItems?.first { $0.name == n }?.value }
        guard v("state") == state, let c = v("code"), !c.isEmpty else { return nil }
        return c
    }

    /// Switches the UI back to editing the manual endpoint form without opening a browser.
    func edit() {
        close()
        step = .idle
    }

    /// Configures a custom OpenAI-compatible Base URL + optional API Key.
    /// Validates via `GET {apiBaseURL}/models` (2xx passes) unless `skipValidation` is checked.
    func connect(baseURL rawBase: String, apiKey rawKey: String, skipValidation: Bool) {
        guard let normalized = Endpoint.normalize(rawBase) else {
            step = .failed(L("接口地址无效，请填写以 http:// 或 https:// 开头的地址", "Invalid URL. Enter a full http:// or https:// address"))
            return
        }
        let trimmedKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        close()
        if skipValidation {
            persist(baseURL: normalized, apiKey: trimmedKey)
            return
        }
        step = .checking
        Task {
            switch await brain.verify(baseURL: normalized, apiKey: trimmedKey.isEmpty ? nil : trimmedKey) {
            case let code? where (200..<300).contains(code):
                persist(baseURL: normalized, apiKey: trimmedKey)
            case let code? where code == 401 || code == 403:
                step = .failed(L("接口认证失败（HTTP \(code)），请填有效密钥或勾选“跳过校验”", "Auth failed (HTTP \(code)). Enter a valid key or check “Skip validation”"))
            case let code?:
                step = .failed(L("校验失败（GET /models 返回 HTTP \(code)），可检查地址或勾选“跳过校验”", "Validation failed (GET /models returned HTTP \(code)). Check URL or skip validation"))
            case nil:
                step = .failed(L("连不上该接口地址，请确认服务已启动或勾选“跳过校验”", "Cannot reach this endpoint. Ensure the server is running or skip validation"))
            }
        }
    }

    private func persist(baseURL: URL, apiKey: String) {
        if apiKey.isEmpty {
            Keychain.delete()
        } else if !Keychain.write(apiKey) {
            step = .failed(L("没能把密钥存进钥匙串", "The key could not be saved in the keychain"))
            return
        }
        brain.applyEndpoint(baseURL: baseURL, apiKey: apiKey.isEmpty ? nil : apiKey)
        step = .done
        Task { await brain.warm() }
    }

    /// Optional collapsed legacy OpenRouter OAuth sign-in flow; never triggered automatically.
    func start(open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        cancel(); verifier = Self.random(); state = Self.random(); step = .waiting
        let p = NWParameters.tcp; p.requiredInterfaceType = .loopback
        guard let l = try? NWListener(using: p) else { step = .failed(L("没能打开本机的回传地址，请直接填写接口地址和密钥", "Could not open the local callback address. Enter the URL and key manually")); return }
        listener = l
        l.stateUpdateHandler = { [weak self, weak l] s in MainActor.assumeIsolated {
            guard let self, let l, l === self.listener else { return }
            switch s {
            case .ready: if let port = l.port?.rawValue { open(Self.page(port: port, challenge: Self.challenge(self.verifier), state: self.state)) }
            case .failed: self.close(); self.step = .failed(L("没能打开本机的回传地址，请直接填写接口地址和密钥", "Could not open the local callback address. Enter the URL and key manually"))
            default: break
            }
        } }
        l.newConnectionHandler = { [weak self] c in MainActor.assumeIsolated { c.start(queue: .main); self?.serve(c) } }
        l.start(queue: .main)
        giveUp = Task { try? await Task.sleep(for: .seconds(600)); if !Task.isCancelled { cancel(); step = .failed(L("等太久了，再试一次", "That took too long. Try again")) } }
    }

    func cancel() { close(); if step == .waiting { step = brain.isReady ? .done : .idle } }
    private func close() { giveUp?.cancel(); giveUp = nil; listener?.cancel(); listener = nil }

    private func serve(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] d, _, _, _ in MainActor.assumeIsolated {
            guard let self, let d else { c.cancel(); return }
            let code = self.listener == nil ? nil : Self.code(in: String(decoding: d, as: UTF8.self), state: self.state)
            let body = Data(Self.html(ok: code != nil).utf8)
            let head = "HTTP/1.1 \(code == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
            c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
            if let code { self.close(); self.step = .checking; NSApp.activate(); let v = self.verifier; Task { await self.trade(code, v) } }
        } }
    }

    private func trade(_ code: String, _ v: String) async {
        if let k = await brain.redeem(code: code, verifier: v), let orBase = Endpoint.normalize(Endpoint.openRouterBaseURL) {
            persist(baseURL: orBase, apiKey: k)
        } else {
            step = .failed(L("OpenRouter 没有给出密钥，可改用上方手动填写配置", "OpenRouter gave no key. Enter the endpoint and key above instead"))
        }
    }

    /// Validates a pasted key against the currently configured base URL.
    func paste(_ s: String) {
        connect(baseURL: brain.apiBaseURLString, apiKey: s, skipValidation: false)
    }

    private static func html(ok: Bool) -> String {
        """
        <!doctype html><html lang="\(Lang.current.rawValue)"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>VoiceDive</title>
        <style>body{margin:0;height:100vh;display:grid;place-items:center;color:#fff;font:17px -apple-system,sans-serif;text-align:center;background:radial-gradient(120% 90% at 50% 0,#2aa7de,#0b4f8c 45%,#041c38)}h1{font-size:34px;font-weight:600;margin:0 0 10px}p{opacity:.75;margin:0}</style>
        <main><h1>\(ok ? L("连接好了", "Connected") : L("这个链接已经失效", "This link no longer works"))</h1><p>\(ok ? L("可以关掉这一页，回到 VoiceDive。", "You can close this page and go back to VoiceDive.") : L("请回到 VoiceDive 再试一次。", "Please go back to VoiceDive and try again."))</p></main></html>
        """
    }
}

private extension Data {
    var urlSafe: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}

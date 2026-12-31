import Foundation
import DiveCore

/// Manages the local OpenAI-compatible agent gateway process and its macOS LaunchAgent autostart.
enum GatewayControl {
    static let launchAgentLabel = "com.local.voicedive.gateway"
    static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/LaunchAgents/\(launchAgentLabel).plist")
    }
    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Logs/VoiceDive-Gateway.log")
    }
    static var gatewayPort: Int {
        let p = UserDefaults.standard.integer(forKey: "localGatewayPort")
        return (1024...65535).contains(p) ? p : 8000
    }

    /// Locates bundled or workspace `agent_gateway.py` and `gateway.sh`.
    static var pythonScriptURL: URL? {
        let fm = FileManager.default
        let candidates = [
            UserDefaults.standard.string(forKey: "gatewayScriptDir").map { URL(fileURLWithPath: $0).appending(path: "agent_gateway.py") },
            Bundle.main.resourceURL?.appending(path: "gateway/agent_gateway.py"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appending(path: "scripts/agent_gateway.py"),
        ].compactMap { $0 }
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    static var shellScriptURL: URL? {
        let fm = FileManager.default
        let candidates = [
            UserDefaults.standard.string(forKey: "gatewayScriptDir").map { URL(fileURLWithPath: $0).appending(path: "gateway.sh") },
            Bundle.main.resourceURL?.appending(path: "gateway/gateway.sh"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appending(path: "scripts/gateway.sh"),
        ].compactMap { $0 }
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    /// Checks whether the local agent gateway is currently responding on `http://127.0.0.1:<port>/health`.
    static func isRunning() async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(gatewayPort)/health") else { return false }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 1.2
        cfg.connectionProxyDictionary = [:]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        guard let (_, resp) = try? await session.data(from: url),
              let code = (resp as? HTTPURLResponse)?.statusCode else { return false }
        return (200..<300).contains(code)
    }

    @discardableResult
    static func runScript(_ action: String) -> (ok: Bool, output: String) {
        guard let sh = shellScriptURL else { return (false, L("找不到 gateway.sh 脚本", "gateway.sh not found")) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [sh.path, action]
        var env = ProcessInfo.processInfo.environment
        env["VOICEDIVE_GATEWAY_PORT"] = "\(gatewayPort)"
        env["PATH"] = "\(NSHomeDirectory())/.local/bin:\(NSHomeDirectory())/.grok/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        do {
            try p.run()
            p.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    static var isAutostartEnabled: Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    @discardableResult
    static func setAutostart(_ enabled: Bool) -> (ok: Bool, message: String) {
        let uid = getuid()
        if !enabled {
            _ = runLaunchctl(["bootout", "gui/\(uid)/\(launchAgentLabel)"])
            try? FileManager.default.removeItem(at: launchAgentURL)
            return (true, L("已关闭本地智能体网关开机自启", "Gateway autostart disabled"))
        }
        guard let py = pythonScriptURL else {
            return (false, L("找不到 agent_gateway.py", "agent_gateway.py not found"))
        }
        let pythonBin = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"
        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": [pythonBin, py.path, "--host", "127.0.0.1", "--port", "\(gatewayPort)"],
            "EnvironmentVariables": [
                "PATH": "\(NSHomeDirectory())/.local/bin:\(NSHomeDirectory())/.grok/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            ],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path,
        ]
        do {
            try FileManager.default.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: launchAgentURL, options: .atomic)
            _ = runLaunchctl(["bootout", "gui/\(uid)/\(launchAgentLabel)"])
            _ = runScript("stop")
            let ok = runLaunchctl(["bootstrap", "gui/\(uid)", launchAgentURL.path])
            return (ok, ok ? L("已开启网关开机自启（LaunchAgent）", "Gateway LaunchAgent enabled") : L("已写入 LaunchAgent，下次登录生效", "LaunchAgent saved"))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    @discardableResult
    private static func runLaunchctl(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = Pipe(); p.standardError = Pipe()
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus == 0 } catch { return false }
    }
}

/// Runs local agent CLIs in the background and returns concise spoken-ready text without switching windows.
enum LocalAgentRunner {
    private static let searchDirs = [
        "\(NSHomeDirectory())/.local/bin",
        "\(NSHomeDirectory())/.grok/bin",
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin",
    ]

    static func findBin(_ name: String) -> String? {
        for dir in searchDirs {
            let path = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    static func run(_ query: BackgroundQuery) async -> (ok: Bool, text: String) {
        let concisePrompt = L(
            "请用自然简洁的中文口语回答（2~4句话，不要使用 Markdown 标题、表格或多余符号，方便直接语音播报）：\n\(query.prompt)",
            "Answer concisely in 2-4 plain spoken sentences without Markdown formatting:\n\(query.prompt)"
        )
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: runSync(backend: query.backend, displayName: query.displayName, prompt: concisePrompt))
            }
        }
    }

    private static func runSync(backend: String, displayName: String, prompt: String) -> (Bool, String) {
        guard let exe = findBin(backend) else {
            return (false, L("本机没找到 \(displayName) 命令行工具（\(backend)）", "\(displayName) CLI (\(backend)) not found on this Mac"))
        }
        let fm = FileManager.default
        var cleanup: [URL] = []
        defer { cleanup.forEach { try? fm.removeItem(at: $0) } }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchDirs.joined(separator: ":")
        env["NO_COLOR"] = "1"
        p.environment = env

        var outputFile: URL?
        var stdinData: Data?

        switch backend {
        case "grok":
            let f = fm.temporaryDirectory.appending(path: "vd-grok-\(UUID().uuidString).txt")
            try? Data(prompt.utf8).write(to: f)
            cleanup.append(f)
            p.arguments = ["--no-memory", "--no-subagents", "--permission-mode", "plan", "-m", "grok-4.7", "--prompt-file", f.path]
        case "claude":
            p.arguments = ["-p", "--safe-mode", "--disable-slash-commands", "--strict-mcp-config", "--no-session-persistence", "--permission-mode", "dontAsk", "--permission-prompts", "none", "--tools", "", "--model", "haiku", "--effort", "low", "--output-format", "text"]
            stdinData = Data(prompt.utf8)
        case "agy":
            p.arguments = ["--effort", "low", "--disable-slash-commands", "--output-format", "text", "-p", prompt]
        case "codex":
            let f = fm.temporaryDirectory.appending(path: "vd-codex-\(UUID().uuidString).txt")
            cleanup.append(f); outputFile = f
            p.arguments = ["exec", "--skip-git-repo-check", "--ephemeral", "--sandbox", "read-only", "--effort", "low", "--ignore-rules", "--no-read-memories", "-c", "approval_policy=\"never\"", "-c", "mcp_servers={}", "-o", f.path, "-"]
            stdinData = Data(prompt.utf8)
        default:
            return (false, L("不支持的后台智能体：\(backend)", "Unsupported background agent: \(backend)"))
        }

        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe; p.standardError = errPipe
        if let stdinData {
            let inPipe = Pipe(); p.standardInput = inPipe
            do {
                try p.run()
                inPipe.fileHandleForWriting.write(stdinData)
                try? inPipe.fileHandleForWriting.close()
            } catch {
                return (false, error.localizedDescription)
            }
        } else {
            p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch { return (false, error.localizedDescription) }
        }

        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 40)
        timer.setEventHandler { if p.isRunning { p.terminate() } }
        timer.resume()
        defer { timer.cancel() }

        let group = DispatchGroup()
        final class Box: @unchecked Sendable { var data = Data() }
        let outBox = Box(), errBox = Box()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        p.waitUntilExit()
        group.wait()

        let outData = outBox.data
        let errData = errBox.data
        let errStr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let errLower = errStr.lowercased()
        if errLower.contains("authentication required") || errLower.contains("please sign in") {
            return (false, L("\(displayName) 尚未登录，请先在终端运行 \(backend) login", "\(displayName) is not signed in. Run `\(backend) login` in Terminal"))
        }

        var text = ""
        if let outputFile, let d = try? Data(contentsOf: outputFile) {
            text = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.isEmpty {
            text = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard p.terminationStatus == 0, !text.isEmpty else {
            return (false, L("\(displayName) 查询失败，请检查 CLI 状态或网络", "\(displayName) query failed"))
        }
        return (true, String(text.prefix(400)))
    }
}

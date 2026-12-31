import Foundation
import DiveCore

/// Persists named gateway profiles (including pure offline mode) with per-profile Keychain accounts.
@MainActor final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()
    private static let profilesKey = "gatewayProfiles", activeKey = "activeProfileID"

    @Published private(set) var profiles: [GatewayProfile] = []
    @Published private(set) var activeID: String = ""

    private init() { reload() }

    var active: GatewayProfile? { profiles.first { $0.id == activeID } ?? profiles.first }

    func reload() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Self.profilesKey),
           let decoded = try? JSONDecoder().decode([GatewayProfile].self, from: data),
           !decoded.isEmpty {
            profiles = decoded
            activeID = d.string(forKey: Self.activeKey).flatMap { id in decoded.contains { $0.id == id } ? id : nil } ?? decoded[0].id
            return
        }
        // Seed initial profiles while preserving whatever gateway/models the user already configured.
        let currentURL = d.string(forKey: "apiBaseURL").flatMap { Endpoint.normalize($0)?.absoluteString } ?? Endpoint.defaultLocalBaseURL
        let currentMode = DecisionMode(parsing: d.string(forKey: "decisionMode")) ?? (Endpoint.normalize(currentURL).map(Endpoint.isOpenRouter) == true ? .openrouter : .chatJSON)
        let currentFast = d.stringArray(forKey: "fastModels") ?? Endpoint.parseModelList(d.string(forKey: "fastModels"))
        let currentSlow = d.string(forKey: "slowModel") ?? ""
        let currentVision = d.string(forKey: "visionModel") ?? ""
        let currentThinking = ThinkingMode(rawValue: d.string(forKey: "thinkingMode") ?? "") ?? .auto
        let currentWarm = d.object(forKey: "keepWarm") != nil ? d.bool(forKey: "keepWarm") : !(Endpoint.normalize(currentURL).map(Endpoint.isPrivateNetwork) ?? true)

        var list: [GatewayProfile] = []
        let localURL = Endpoint.defaultLocalBaseURL
        if currentURL != localURL {
            let host = Endpoint.normalize(currentURL)?.host ?? "Custom"
            list.append(GatewayProfile(
                id: "primary",
                name: L("当前网关 (\(host))", "Primary (\(host))"),
                apiBaseURL: currentURL,
                decisionMode: currentMode,
                fastModels: currentFast.isEmpty ? [currentSlow].filter { !$0.isEmpty } : currentFast,
                slowModel: currentSlow.isEmpty ? Endpoint.defaultLocalSlowModel : currentSlow,
                visionModel: currentVision,
                thinkingMode: currentThinking,
                keepWarm: currentWarm,
                offlineOnly: false,
                keychainAccount: Keychain.defaultAccount
            ))
        }
        list.append(GatewayProfile(
            id: "local-agent-gateway",
            name: L("本机智能体网关", "Local Agent Gateway"),
            apiBaseURL: localURL,
            decisionMode: .chatJSON,
            fastModels: currentURL == localURL && !currentFast.isEmpty ? currentFast : ["agy-fast", "claude-haiku", "grok-4.7"],
            slowModel: currentURL == localURL && !currentSlow.isEmpty ? currentSlow : "claude-haiku",
            visionModel: currentURL == localURL ? currentVision : "",
            thinkingMode: .auto,
            keepWarm: false,
            offlineOnly: false,
            keychainAccount: currentURL == localURL ? Keychain.defaultAccount : "api-key-local"
        ))
        list.append(GatewayProfile(
            id: "offline-only",
            name: L("纯离线口令模式（零外发）", "Offline Reflex Only"),
            apiBaseURL: localURL,
            decisionMode: .chatJSON,
            fastModels: [],
            slowModel: "",
            visionModel: "",
            thinkingMode: .auto,
            keepWarm: false,
            offlineOnly: true,
            keychainAccount: "api-key-offline"
        ))
        profiles = list
        activeID = list[0].id
        persist()
    }

    private func persist() {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(profiles) { d.set(data, forKey: Self.profilesKey) }
        d.set(activeID, forKey: Self.activeKey)
    }

    func activate(_ id: String, brain: Brain) {
        guard let p = profiles.first(where: { $0.id == id }) else { return }
        activeID = p.id
        persist()
        applyProfileToDefaults(p, brain: brain)
    }

    func upsert(_ profile: GatewayProfile, activateNow: Bool, brain: Brain) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        if activateNow { activeID = profile.id }
        persist()
        if activateNow { applyProfileToDefaults(profile, brain: brain) }
    }

    func remove(id: String, brain: Brain) {
        guard profiles.count > 1 else { return }
        if let removed = profiles.first(where: { $0.id == id }), removed.keychainAccount != Keychain.defaultAccount {
            Keychain.delete(account: removed.keychainAccount)
        }
        profiles.removeAll { $0.id == id }
        if activeID == id, let first = profiles.first {
            activeID = first.id
            applyProfileToDefaults(first, brain: brain)
        }
        persist()
    }

    private func applyProfileToDefaults(_ p: GatewayProfile, brain: Brain) {
        let d = UserDefaults.standard
        d.set(p.keychainAccount, forKey: "keychainAccount")
        d.set(p.offlineOnly, forKey: "offlineOnly")
        d.set(p.thinkingMode.rawValue, forKey: "thinkingMode")
        if let url = Endpoint.normalize(p.apiBaseURL) {
            let key = Keychain.read(account: p.keychainAccount)
            brain.applySettings(
                baseURL: url,
                apiKey: key,
                decisionMode: p.decisionMode,
                fastModels: p.fastModels,
                slowModel: p.slowModel,
                visionModel: p.visionModel,
                thinkingMode: p.thinkingMode,
                keepWarm: p.keepWarm,
                offlineOnly: p.offlineOnly,
                keychainAccount: p.keychainAccount
            )
            if !p.offlineOnly { Task { await brain.warm() } }
        }
    }
}

/// Persists user-defined voice workflow macros.
@MainActor final class MacroStore: ObservableObject {
    static let shared = MacroStore()
    private static let key = "voiceMacros"

    @Published private(set) var macros: [VoiceMacro] = []

    private init() { reload() }

    func reload() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([VoiceMacro].self, from: data) else {
            macros = []
            return
        }
        macros = decoded
    }

    func save(_ list: [VoiceMacro]) {
        macros = list
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    func upsert(_ m: VoiceMacro) {
        var list = macros
        if let i = list.firstIndex(where: { $0.id == m.id }) { list[i] = m } else { list.append(m) }
        save(list)
    }

    func delete(id: String) {
        save(macros.filter { $0.id != id })
    }
}

/// Persists user-defined privacy-blocked application bundle IDs and syncs them into DiveCore.Gate.
@MainActor final class PrivacyStore: ObservableObject {
    static let shared = PrivacyStore()
    private static let key = "privacyBlockedBundles"

    @Published private(set) var blocked: [String] = []

    private init() { reload() }

    func reload() {
        let list = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        blocked = Array(Set(list)).sorted()
        Gate.customHiddenBundles = Set(blocked)
    }

    func add(_ bundleID: String) {
        let b = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty, !blocked.contains(b) else { return }
        blocked = (blocked + [b]).sorted()
        persist()
    }

    func remove(_ bundleID: String) {
        blocked.removeAll { $0 == bundleID }
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(blocked, forKey: Self.key)
        Gate.customHiddenBundles = Set(blocked)
    }
}

/// In-memory ring buffer of recent latency & token metrics for the Settings monitor tab.
@MainActor final class MetricsStore: ObservableObject {
    static let shared = MetricsStore()
    @Published private(set) var entries: [MetricEntry] = []

    func record(_ entry: MetricEntry) {
        entries.insert(entry, at: 0)
        if entries.count > 50 { entries.removeLast(entries.count - 50) }
    }

    func clear() { entries.removeAll() }
}

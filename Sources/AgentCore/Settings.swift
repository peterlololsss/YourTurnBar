import Foundation

public struct AppSettings: Codable, Hashable, Sendable {
    /// Our own notification per agent. Dot and Duet show their own, Muse and Gemini give no outside signal.
    public var notifies: [String: Bool] = [
        AgentID.dot.rawValue: false, AgentID.muse.rawValue: true,
        AgentID.duet.rawValue: false, AgentID.gemini.rawValue: true,
    ]
    public var hiddenAgents: Set<String> = []
    /// The user's own order in the panel. Empty: the order of `AgentIdentity.all`.
    public var agentOrder: [String] = []
    /// Warm up the Dot by itself after its helper started, once keyboard and mouse are idle.
    public var warmsUpAutomatically = true
    /// Wake Muse by itself while a message of the user waits for it, once keyboard and mouse are idle.
    public var wakesMuseAutomatically = true
    /// Open Gemini's Agent page by itself when it cannot be read, once keyboard and mouse are idle.
    public var preparesGeminiAutomatically = true
    /// Our own speech-to-text. Asks for microphone and speech recognition only when switched on.
    public var usesOwnDictation = false
    public var dictationLocale = AppSettings.dictationLocale(for: Locale.preferredLanguages)
    public var retention = Retention()
    public var opensAtLogin = false
    /// Carbon virtual key code and modifiers of the global shortcut. Default ⌃⌥A.
    public var hotKeyCode: UInt32 = 0
    public var hotKeyModifiers: UInt32 = 0x1000 | 0x0800

    public init() {}

    /// Languages that the settings offer for our own dictation.
    public static let dictationLocales = ["en-US", "en-GB", "zh-CN", "zh-TW", "zh-HK", "ja-JP"]

    /// The first of the user's languages, as the closest one on that list. American English if there is none.
    static func dictationLocale(for preferred: [String]) -> String {
        /// With script and region, also where the identifier leaves them out: "zh-CN" is "zh-Hans-CN".
        func parts(_ id: String) -> Locale.Language.Components {
            Locale.Language.Components(identifier: Locale.Language(identifier: id).maximalIdentifier)
        }
        guard let wanted = preferred.first.map(parts) else { return dictationLocales[0] }
        let sameLanguage = dictationLocales.filter { parts($0).languageCode == wanted.languageCode && parts($0).script == wanted.script }
        return sameLanguage.first { parts($0).region == wanted.region } ?? sameLanguage.first ?? dictationLocales[0]
    }

    public func notifies(_ agent: AgentID) -> Bool { notifies[agent.rawValue] ?? false }

    /// In the user's order. An agent that is newer than the stored order comes last.
    public func ordered<Agent>(_ agents: [Agent], id: (Agent) -> AgentID) -> [Agent] {
        func place(_ agent: Agent) -> Int { agentOrder.firstIndex(of: id(agent).rawValue) ?? agentOrder.count }
        return agents.enumerated().sorted { (place($0.element), $0.offset) < (place($1.element), $1.offset) }.map(\.element)
    }

    /// May this agent's `prepare` run without a click?
    public func preparesAutomatically(_ agent: AgentID) -> Bool {
        switch agent {
        case .muse: return wakesMuseAutomatically
        case .gemini: return preparesGeminiAutomatically
        default: return warmsUpAutomatically
        }
    }

    private enum CodingKeys: String, CodingKey {
        case notifies, hiddenAgents, agentOrder, warmsUpAutomatically, wakesMuseAutomatically, usesOwnDictation, dictationLocale, retention
        case opensAtLogin, hotKeyCode, hotKeyModifiers, preparesGeminiAutomatically
    }

    /// A missing key keeps its default, so a new setting never resets the others.
    public init(from decoder: Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // An agent that is newer than the stored settings keeps its default as well.
        notifies.merge(try values.decodeIfPresent([String: Bool].self, forKey: .notifies) ?? [:]) { $1 }
        hiddenAgents = try values.decodeIfPresent(Set<String>.self, forKey: .hiddenAgents) ?? hiddenAgents
        agentOrder = try values.decodeIfPresent([String].self, forKey: .agentOrder) ?? agentOrder
        warmsUpAutomatically = try values.decodeIfPresent(Bool.self, forKey: .warmsUpAutomatically) ?? warmsUpAutomatically
        wakesMuseAutomatically = try values.decodeIfPresent(Bool.self, forKey: .wakesMuseAutomatically) ?? wakesMuseAutomatically
        preparesGeminiAutomatically =
            try values.decodeIfPresent(Bool.self, forKey: .preparesGeminiAutomatically) ?? preparesGeminiAutomatically
        usesOwnDictation = try values.decodeIfPresent(Bool.self, forKey: .usesOwnDictation) ?? usesOwnDictation
        dictationLocale = try values.decodeIfPresent(String.self, forKey: .dictationLocale) ?? dictationLocale
        retention = try values.decodeIfPresent(Retention.self, forKey: .retention) ?? retention
        opensAtLogin = try values.decodeIfPresent(Bool.self, forKey: .opensAtLogin) ?? opensAtLogin
        hotKeyCode = try values.decodeIfPresent(UInt32.self, forKey: .hotKeyCode) ?? hotKeyCode
        hotKeyModifiers = try values.decodeIfPresent(UInt32.self, forKey: .hotKeyModifiers) ?? hotKeyModifiers
    }

    private static let key = "settings"

    public static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings()
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

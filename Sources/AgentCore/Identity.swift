import Foundation

public struct AgentID: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let dot = AgentID(rawValue: "dot")
    public static let muse = AgentID(rawValue: "muse")
    public static let duet = AgentID(rawValue: "duet")
    public static let gemini = AgentID(rawValue: "gemini")
}

/// Neutral identity. Letters only: never a vendor logo, artwork or colour.
public struct AgentIdentity: Hashable, Sendable {
    public let id: AgentID
    public let name: String
    /// Two letters, because "Dot" and "Duet" share the first one.
    public let monogram: String
    /// The app a user has to open or start when we cannot go on, for example "ChatGPT".
    public let vendorAppName: String
    public let vendorBundleID: String

    public init(id: AgentID, name: String, monogram: String, vendorAppName: String, vendorBundleID: String) {
        self.id = id
        self.name = name
        self.monogram = monogram
        self.vendorAppName = vendorAppName
        self.vendorBundleID = vendorBundleID
    }

    public static let dot = AgentIdentity(
        id: .dot, name: "Dot", monogram: "Do",
        vendorAppName: "ChatGPT", vendorBundleID: "com.openai.codex")
    public static let muse = AgentIdentity(
        id: .muse, name: "Muse", monogram: "Mu",
        vendorAppName: "Muse", vendorBundleID: "com.meta.endo")
    public static let duet = AgentIdentity(
        id: .duet, name: "Duet", monogram: "Du",
        vendorAppName: "Claude Duet", vendorBundleID: "com.anthropic.aibo.macOS")
    public static let gemini = AgentIdentity(
        id: .gemini, name: "Gemini", monogram: "Ge",
        vendorAppName: "Gemini", vendorBundleID: "com.google.GeminiMacOS")
    /// In the order of the panel.
    public static let all: [AgentIdentity] = [.dot, .muse, .duet, .gemini]
}

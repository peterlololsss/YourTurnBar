import Foundation

public enum Capability: String, CaseIterable, Hashable, Codable, Sendable {
    /// Can tell that something new arrived or that somebody waits.
    case noticeActivity
    case readMessages
    case sendMessage
    /// Can find cards with buttons and press one of them.
    case answerCards
    case expandDetails
    /// Can run the remaining functions of the vendor's menu bar item.
    case vendorFunctions
}

public enum CapabilityState: Hashable, Sendable {
    case available
    /// Works, with a limit the UI must mention.
    case limited(CapabilityLimit)
    case unavailable(CapabilityGap)
}

public enum CapabilityLimit: String, Hashable, Sendable {
    /// Only page polling exists, so news is as late as the polling interval.
    case pollingOnly
    /// The vendor gives no "needs you" signal. We only see text, buttons and an unread mark.
    case noExplicitWaitingSignal
    /// Text is readable only for a while after it arrived.
    case shortLivedText
    /// The backend follows one conversation and cannot see the others.
    case singleConversation
}

public enum CapabilityGap: String, Hashable, Sendable {
    /// Nobody has supplied this backend part yet.
    case notConnected
    /// The vendor offers no way we know of.
    case noKnownWay
    /// It exists, but the current state prevents it (see the reading's link).
    case notNow
}

public struct CapabilitySet: Hashable, Sendable {
    private var states: [Capability: CapabilityState]

    /// A capability that is not listed counts as not connected, so nothing is claimed by omission.
    public init(_ states: [Capability: CapabilityState] = [:]) { self.states = states }

    public static let all = CapabilitySet(
        Dictionary(
            uniqueKeysWithValues:
                Capability.allCases.map { ($0, CapabilityState.available) }))

    public subscript(_ capability: Capability) -> CapabilityState {
        get { states[capability] ?? .unavailable(.notConnected) }
        set { states[capability] = newValue }
    }

    public func has(_ capability: Capability) -> Bool {
        if case .unavailable = self[capability] { return false }
        return true
    }

    public var missing: [Capability] { Capability.allCases.filter { !has($0) } }
}

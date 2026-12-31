import CryptoKit
import Foundation

public enum CardKind: String, Codable, Hashable, Sendable {
    /// The agent offers options, for example A / B.
    case choice
    /// Pressing lets the agent do something on this Mac.
    case approval
    /// The vendor has to be opened to finish it (Muse folder access). It has no options to press.
    case handOff
    /// Context exposed by the vendor for a completed action.
    case reference
    /// The last turn failed and can be run again. Running it again repeats the task.
    case retry
}

public enum OptionRole: String, Codable, Hashable, Sendable {
    case choice, approve, deny
    /// Lasting permission. Always secondary, always a second click.
    case approveAlways
    case retry
}

public struct CardOption: Hashable, Sendable, Identifiable {
    /// Unique inside the card.
    public var id: String
    /// Exactly the vendor's label.
    public var label: String
    public var role: OptionRole
    public var isEnabled: Bool
    public init(id: String, label: String, role: OptionRole, isEnabled: Bool = true) {
        self.id = id
        self.label = label
        self.role = role
        self.isEnabled = isEnabled
    }
    public var needsSecondClick: Bool { role == .approveAlways }
}

public struct CardDetail: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case path, command, text }
    public var kind: Kind
    public var value: String
    public init(_ kind: Kind, _ value: String) {
        self.kind = kind
        self.value = value
    }
}

public enum CardDetails: Hashable, Sendable {
    /// The vendor shows no separate details (Dot: everything is in the message text).
    case none
    /// The vendor hides them. Approving is refused until they are expanded.
    case collapsed
    case shown([CardDetail])
}

/// How long an answer stays useful, from live observations.
public struct ResponseWindow: Hashable, Sendable {
    /// An answer after this many seconds still worked.
    public var workedAfter: TimeInterval
    /// An answer after this many seconds was too late.
    public var tooLateAfter: TimeInterval
    public init(workedAfter: TimeInterval, tooLateAfter: TimeInterval) {
        self.workedAfter = workedAfter
        self.tooLateAfter = tooLateAfter
    }
    /// Measured 2026-12-24: 57 s was in time, about 108 s was too late. The limit in between is unknown.
    public static let muse = ResponseWindow(workedAfter: 57, tooLateAfter: 108)
}

/// Durable evidence for a Duet question. Clocks and displayed message counts can change on redraw.
public struct DuetTurn: Codable, Hashable, Sendable {
    public struct Row: Codable, Hashable, Sendable {
        let position: Int
        let digest: String
        let isUser: Bool

        public init(position: Int, text: String, isUser: Bool) {
            self.position = position
            self.digest = ActionCard.digest([isUser ? "user" : "agent", text])
            self.isUser = isUser
        }
    }

    let position: Int
    let transcript: [Row]

    public init(position: Int, transcript: [Row]) {
        self.position = position
        self.transcript = Array(transcript.filter { $0.position <= position }.suffix(12))
    }

    func follows(_ previous: Self) -> Bool {
        guard position > previous.position, let anchor = previous.transcript.last,
            anchor.position == previous.position,
            let end = transcript.firstIndex(of: anchor),
            transcript[end...].dropFirst().contains(where: \.isUser)
        else { return false }
        // The whole visible overlap must agree, so a shifted or replaced transcript is not a new turn.
        return zip(previous.transcript.reversed(), transcript[...end].reversed()).allSatisfy { $0 == $1 }
    }

    func matches(_ previous: Self) -> Bool {
        guard let last = transcript.last, let oldLast = previous.transcript.last,
            last.position == position, oldLast.position == previous.position, last.digest == oldLast.digest
        else { return false }
        let overlap = min(transcript.count, previous.transcript.count)
        guard position == previous.position || overlap >= 2 else { return false }
        return transcript.suffix(overlap).map(\.digest) == previous.transcript.suffix(overlap).map(\.digest)
    }
}

public struct ActionCard: Hashable, Sendable, Identifiable {
    /// Identifies this one appearance, for example process id plus element id. Two cards with the
    /// same text must have different ids. The id may change when the vendor redraws.
    public var id: String
    public var kind: CardKind
    public var title: String
    /// The message or question the card belongs to.
    public var body: String
    /// Display metadata. The vendor's plain text and options still identify the action.
    public var bodyLayout: MessageLayout?
    public var isQuickReply: Bool
    public var details: CardDetails
    public var options: [CardOption]
    public var responseWindow: ResponseWindow?
    /// For `.handOff`: the function that takes the user to the vendor.
    public var handOffFunction: VendorFunctionID?
    /// True if the vendor keeps showing the card, still pressable, after it was answered (Dot).
    /// Muse removes an answered request within a second, so there the same words later mean a new request.
    public var staysAfterAnswer: Bool
    /// The vendor exposes a distinct, durable appearance key. The same words can be a different request.
    public var hasStableIdentity: Bool
    /// Content that may identify the same turn when its vendor appearance key changes.
    public var continuityKey: String?
    public var duetTurn: DuetTurn?

    public init(
        id: String, kind: CardKind, title: String, body: String = "", details: CardDetails = .none,
        options: [CardOption], responseWindow: ResponseWindow? = nil, handOffFunction: VendorFunctionID? = nil,
        staysAfterAnswer: Bool = true, hasStableIdentity: Bool = false, continuityKey: String? = nil,
        duetTurn: DuetTurn? = nil, bodyLayout: MessageLayout? = nil, isQuickReply: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.bodyLayout = bodyLayout
        self.isQuickReply = isQuickReply
        self.details = details
        self.options = options
        self.responseWindow = responseWindow
        self.handOffFunction = handOffFunction
        self.staysAfterAnswer = staysAfterAnswer
        self.hasStableIdentity = hasStableIdentity
        self.continuityKey = continuityKey
        self.duetTurn = duetTurn
    }

    /// Everything the user saw. An answer is accepted only while this is unchanged.
    /// Enabled states are left out: they are checked separately.
    public var fingerprint: String {
        var parts = baseParts
        switch details {
        case .none: parts.append("none")
        case .collapsed: parts.append("collapsed")
        case .shown(let lines):
            parts.append("shown")
            for line in lines { parts += [line.kind.rawValue, line.value] }
        }
        return Self.digest(parts)
    }

    /// The same without the details. Matches a card whose details have been collapsed again.
    public var baseFingerprint: String { Self.digest(baseParts) }

    private var baseParts: [String] {
        [kind.rawValue, title, body] + options.flatMap { [$0.id, $0.label, $0.role.rawValue] }
    }

    /// Whether the user can see what an approval would allow. A title alone, such as "Manage files", is not
    /// enough. Without it `CardGuard` refuses to approve, so offer only "Deny" and the way to the vendor.
    public var saysWhatItAllows: Bool {
        func hasText(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        switch details {
        case .collapsed: return false
        case .none: return hasText(body)
        case .shown(let lines): return hasText(body) || lines.contains { hasText($0.value) }
        }
    }

    /// Stable across launches, and length-prefixed so that parts cannot run into each other.
    static func digest(_ parts: [String]) -> String {
        var hash = SHA256()
        for part in parts { hash.update(data: Data("\(part.utf8.count):\(part)".utf8)) }
        // Every visible message goes through this with every reading. `String(format:)` was 90 % of that work.
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: hash.finalize().flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }
}

/// Proof that the user asked for something just now. Create it only inside a control's action
/// handler, never in a timer, a retry or a state observer.
public struct UserGesture: Hashable, Sendable {
    public let at: Date
    public init(at: Date = Date()) { self.at = at }
    public static let maximumAge: TimeInterval = 10
    public func isFresh(at now: Date) -> Bool {
        let age = now.timeIntervalSince(at)
        return age >= -1 && age <= Self.maximumAge
    }
}

public struct CardAnswer: Hashable, Sendable {
    public var cardID: String
    public var shownFingerprint: String
    public var optionID: String
    public var gesture: UserGesture
    /// True only after the separate second click for a lasting permission.
    public var confirmedTwice: Bool
    /// The user said that a card that looks like an answered one is a new one.
    public var treatAsNew: Bool

    public init(
        card: ActionCard, optionID: String, gesture: UserGesture,
        confirmedTwice: Bool = false, treatAsNew: Bool = false
    ) {
        cardID = card.id
        shownFingerprint = card.fingerprint
        self.optionID = optionID
        self.gesture = gesture
        self.confirmedTwice = confirmedTwice
        self.treatAsNew = treatAsNew
    }
}

/// The checks before any press. AgentSession runs them on its latest reading. A backend must run
/// them again on a card it has re-read immediately before the press.
public enum CardGuard {
    public static func refusal(_ answer: CardAnswer, current: ActionCard?, now: Date) -> AgentFailure? {
        guard answer.gesture.isFresh(at: now) else { return AgentFailure(.gestureExpired) }
        guard let current else { return AgentFailure(.cardGone) }
        guard current.fingerprint == answer.shownFingerprint else { return AgentFailure(.cardChanged) }
        guard current.kind != .handOff else { return AgentFailure(.userMustFinish) }
        let matches = current.options.filter { $0.id == answer.optionID }
        guard matches.count == 1, let option = matches.first else { return AgentFailure(.ambiguousControl) }
        guard option.isEnabled else { return AgentFailure(.controlDisabled) }
        if option.role == .approve || option.role == .approveAlways, !current.saysWhatItAllows {
            return AgentFailure(.detailsHidden)
        }
        if option.needsSecondClick && !answer.confirmedTwice { return AgentFailure(.needsSecondClick) }
        return nil
    }
}

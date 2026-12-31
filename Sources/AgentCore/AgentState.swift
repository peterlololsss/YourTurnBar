import Foundation

public enum CardUrgency: Hashable, Sendable {
    /// No known limit.
    case none
    case inTime(secondsLeft: TimeInterval)
    /// Longer than the longest answer that worked, shorter than the shortest that was too late.
    case mayBeTooLate
    /// The agent has probably given up. After approving, tell it to go on.
    case probablyTooLate
}

public enum CardProgress: Hashable, Sendable {
    case open
    case submitting(optionID: String)
    case answered(AnsweredCard)
    /// Pressed, result unknown. Never offered again by itself.
    case uncertain(AnsweredCard)
    /// Same text as an answered card, but another appearance. Answering needs `treatAsNew`. If the vendor
    /// removes answered cards (`staysAfterAnswer` false), this happens only after an uncertain press or
    /// "Mark as Done". Otherwise the card is a new request and `.open`.
    case looksAnswered(AnsweredCard)
}

public struct CardState: Hashable, Sendable, Identifiable {
    public var card: ActionCard
    public var firstSeenAt: Date
    /// Last complete reading without this card. The card can be this old.
    public var notSeenAt: Date?
    public var progress: CardProgress
    public var id: String { card.id }
    /// False if the card was already there on our first look. Then `firstSeenAt` is no answer to "how long ago".
    public var isTimeKnown: Bool { notSeenAt != nil }

    public init(card: ActionCard, firstSeenAt: Date, notSeenAt: Date? = nil, progress: CardProgress = .open) {
        self.card = card
        self.firstSeenAt = firstSeenAt
        self.notSeenAt = notSeenAt
        self.progress = progress
    }

    /// Worst case, because polling may have found the card late.
    public func age(at now: Date) -> TimeInterval { max(0, now.timeIntervalSince(notSeenAt ?? firstSeenAt)) }

    public func urgency(at now: Date) -> CardUrgency {
        guard let window = card.responseWindow else { return .none }
        // Already there on our first look: nobody knows how old it is.
        guard notSeenAt != nil else { return age(at: now) < window.tooLateAfter ? .mayBeTooLate : .probablyTooLate }
        let age = age(at: now)
        if age <= window.workedAfter { return .inTime(secondsLeft: window.workedAfter - age) }
        return age < window.tooLateAfter ? .mayBeTooLate : .probablyTooLate
    }
}

public enum QueueHold: Hashable, Sendable {
    case waitingForReply
    case waitingForWarmUp
    /// The vendor is ready for input and the queued draft needs a fresh user click.
    case awaitingConfirmation
    /// The agent asked something after the message was written. Sending could count as the answer.
    case agentAskedMeanwhile
    /// Sending from the queue failed. The user decides.
    case failed(AgentFailure)

    /// A reply arrived, or may have arrived, but its text could not be read. It may be a question, so
    /// nothing goes out by itself. Not a case of its own, because that would break existing switches:
    /// compare with `==` before you look at `.failed`.
    public static let replyNotReadable = QueueHold.failed(AgentFailure(.cannotRead, detail: "reply"))
}

public enum SendPhase: Hashable, Sendable {
    case ready
    case sending(OutgoingMessage)
    case queued(OutgoingMessage, QueueHold)
    /// The last message may or may not have gone out. Locked until the user decides or a reading proves it.
    case uncertain(OutgoingMessage)
    case locked(SendLock)
    case unavailable
}

public enum AttentionKind: Int, Comparable, Hashable, Sendable {
    // In order of importance
    case approval, choice, question, handOff, uncertain, blocked, failed, stuck, newReply, draftReady
    public static func < (a: AttentionKind, b: AttentionKind) -> Bool { a.rawValue < b.rawValue }
    /// New replies are news. Everything else waits for the user.
    public var needsUser: Bool { self != .newReply && self != .stuck }
}

public struct Attention: Hashable, Sendable, Identifiable {
    public var agent: AgentID
    public var kind: AttentionKind
    public var since: Date
    /// False: it was already there when we looked for the first time. Show "Time unknown" instead of an age.
    /// `since` is then the time of that look and only good for sorting.
    public var isTimeKnown: Bool
    public var cardID: String?
    public var itemID: UUID?
    public var id: String { "\(agent.rawValue).\(kind.rawValue).\(cardID ?? itemID?.uuidString ?? "")" }

    public init(
        agent: AgentID, kind: AttentionKind, since: Date, cardID: String? = nil, itemID: UUID? = nil,
        isTimeKnown: Bool = true
    ) {
        self.agent = agent
        self.kind = kind
        self.since = since
        self.isTimeKnown = isTimeKnown
        self.cardID = cardID
        self.itemID = itemID
    }

    /// Order of the "Needs attention" list: what runs out first, then kind, then the longest wait.
    public static func precedes(_ a: Attention, _ b: Attention) -> Bool {
        a.kind != b.kind ? a.kind < b.kind : a.since < b.since
    }
}

public enum Preparation: Hashable, Sendable {
    case none
    /// Needed, but the user is busy or a vendor window is open. Offer "Prepare Now".
    case waitingForQuietMoment
    /// Needed, and the user can end what stands in the way.
    case waiting(PrepareWait)
    /// Keyboard focus is away for a moment. Disable input and keep the panel open.
    case running
    case failed(AgentFailure)
}

/// Everything the UI shows for one agent. The UI reads nothing else.
public struct AgentState: Hashable, Sendable, Identifiable {
    public var identity: AgentIdentity
    /// A channel explicitly selected for the life of this session.
    public var conversationName: String?
    public var link: AgentLink = .connecting
    /// Last time something of the conversation, or everything there is, was read. Show it whenever `link` has a problem.
    public var lastReadAt: Date?
    public var capabilities = CapabilitySet()
    public var activity: AgentActivity = .unknown
    public var vendorUnread: VendorUnread = .unknown
    /// See `AgentReading.fetchWait`.
    public var fetchWait: PrepareWait?
    public var items: [ConversationItem] = []
    public var cards: [CardState] = []
    public var send: SendPhase = .unavailable
    public var blockers: [Blocker] = []
    /// When a dialog started to cover the vendor's input.
    public var blockedSince: Date?
    public var functions: [VendorFunction] = []
    public var attention: [Attention] = []
    public var preparation: Preparation = .none
    /// `SendLock.asleep`, also while a message is queued.
    public var isAsleep = false
    /// `SendLock.wakingUp`, also while a message is queued.
    public var isWakingUp: Bool { wakingUpSince != nil }
    public var wakingUpSince: Date?
    /// What to show: `saveProblem`, or else `loadProblem`.
    public var storageProblem: AgentFailure? { saveProblem ?? loadProblem }
    /// The last save failed. New messages are only in memory.
    public var saveProblem: AgentFailure?
    /// The stored history was damaged and moved aside. Stays until `AgentSession.acknowledgeLoadProblem()`.
    public var loadProblem: AgentFailure?

    public var id: AgentID { identity.id }
    public var unreadCount: Int { items.filter { !$0.isRead && $0.author != .user }.count }
    public init(identity: AgentIdentity) { self.identity = identity }
}

public enum AttentionRules {
    public static func derive(_ state: AgentState) -> [Attention] {
        var result: [Attention] = []
        func add(_ kind: AttentionKind, since: Date, card: String? = nil, item: UUID? = nil, isTimeKnown: Bool = true) {
            result.append(Attention(agent: state.id, kind: kind, since: since, cardID: card, itemID: item, isTimeKnown: isTimeKnown))
        }
        let lastFromAgent = state.items.last { $0.author != .user }

        for card in state.cards where card.card.kind != .reference {
            switch card.progress {
            case .open, .submitting: break
            case .looksAnswered where card.card.continuityKey != nil:
                // With insufficient transcript evidence, offer a way to open the native question.
                break
            case .looksAnswered(let record) where record.role == nil && card.card.kind == .handOff:
                // The user put it aside. Drawing it anew, for example after a restart, is no news.
                continue
            case .looksAnswered(let record) where !record.staysAfterAnswer:
                // The old one should be gone. This may be the next request.
                break
            case .looksAnswered:
                // An old answered card is followed by the agent's next message. A new one is not.
                guard let last = lastFromAgent, !card.card.body.isEmpty, last.text.contains(card.card.body) else { continue }
            case .answered: continue
            case .uncertain(let record):
                add(.uncertain, since: record.answeredAt, card: card.id)
                continue
            }
            switch card.card.kind {
            case .approval: add(.approval, since: card.firstSeenAt, card: card.id, isTimeKnown: card.isTimeKnown)
            case .choice: add(.choice, since: card.firstSeenAt, card: card.id, isTimeKnown: card.isTimeKnown)
            case .handOff: add(.handOff, since: card.firstSeenAt, card: card.id, isTimeKnown: card.isTimeKnown)
            case .reference: break
            case .retry: add(.failed, since: card.firstSeenAt, card: card.id, isTimeKnown: card.isTimeKnown)
            }
        }

        let decidesOnCard = result.contains { $0.kind == .approval || $0.kind == .choice }
        var questionID: UUID?
        if !decidesOnCard, let last = state.items.last, last.looksLikeQuestion, !last.isSettled,
            !state.cards.contains(where: { card in
                guard card.card.body == last.text else { return false }
                if case .looksAnswered = card.progress, card.card.continuityKey != nil { return true }
                return isAnswered(card.progress)
            })
        {
            add(.question, since: last.seenAt, item: last.id, isTimeKnown: last.isTimeKnown)
            questionID = last.id
        }
        if case .uncertain(let message) = state.send {
            add(.uncertain, since: state.items.first { $0.id == message.id }?.seenAt ?? .distantPast, item: message.id)
        }
        if case .queued(let draft, .awaitingConfirmation) = state.send {
            add(.draftReady, since: .distantPast, item: draft.id, isTimeKnown: false)
        }
        // One notice per message. A "Try again" card says the same and has the button.
        if let item = state.items.last(where: { $0.author == .user }), item.isUnconfirmed, !item.isSettled,
            let since = item.unconfirmedSince, !state.cards.contains(where: { $0.card.kind == .retry })
        {
            add(.uncertain, since: since, item: item.id, isTimeKnown: item.isUnconfirmedTimeKnown)
        }
        if let since = state.blockedSince { add(.blocked, since: since) }
        if case .stuck(let since) = state.activity { add(.stuck, since: since) }
        if !decidesOnCard, let unread = state.items.last(where: { !$0.isRead && $0.author != .user && $0.id != questionID }),
            questionID == nil
        {
            add(.newReply, since: unread.seenAt, item: unread.id, isTimeKnown: unread.isTimeKnown)
        }
        return result.sorted(by: Attention.precedes)
    }

    private static func isAnswered(_ progress: CardProgress) -> Bool {
        switch progress {
        case .answered, .uncertain: return true
        default: return false
        }
    }
}

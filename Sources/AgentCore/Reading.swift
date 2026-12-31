import Foundation

/// Why an agent cannot be read. Each case needs its own words in the UI. None of them may look like "nothing new".
public enum UnreadableReason: Hashable, Sendable {
    case notRunning
    /// The vendor app runs but the part that talks to the agent does not
    /// (Dot: item removed, or an account without a dot).
    case helperNotRunning
    case noPermission
    /// The helper has just started and must be opened once before it answers (Dot).
    case needsWarmUp
    /// The vendor has stopped the agent (Dot: ChatGPT's automatic review). Only the user may end that, in
    /// the vendor's app: nothing is opened, pressed or sent meanwhile.
    case paused
    /// The menu cannot be read, for example after a restart with the icon hidden (Duet).
    case menuUnavailable
    /// Duet runs, but the configured channel does not have a unique native window.
    case duetChannelUnavailable
    /// The process answers but the expected structure is missing. Usually a vendor update.
    /// `code` names the check that failed. It never holds vendor text.
    case interfaceChanged(code: String)
    case timedOut
    /// Set by AgentSession when a backend missed its own `nextReadingBy`.
    case stale
    case notConnected
}

public enum AgentLink: Hashable, Sendable {
    /// Nothing has been read yet in this run.
    case connecting
    case readable
    /// Some parts were read. The missing part must be shown.
    case partial(UnreadableReason)
    case unreadable(UnreadableReason)

    public var problem: UnreadableReason? {
        switch self {
        case .connecting, .readable: return nil
        case .partial(let reason), .unreadable(let reason): return reason
        }
    }
}

public enum AgentActivity: Hashable, Sendable {
    case unknown
    case idle
    case working(since: Date)
    /// Busy far longer than usual. Muse: more than 60 s (its failures were measured at about 300 s).
    case stuck(since: Date)
    case inCall(since: Date, muted: Bool?)
    case dictating(since: Date)
}

/// The vendor's own unread mark. Only a hint: our unread state comes from our store.
public enum VendorUnread: Hashable, Sendable {
    case unknown, none, some
}

public enum MessageAuthor: String, Codable, Hashable, Sendable {
    case user, agent
    /// The vendor's interface does not say who wrote it. Show it neutrally.
    case unknown
}

public struct ObservedMessage: Hashable, Sendable {
    public var text: String
    public var author: MessageAuthor
    /// Other words under which an earlier version may have stored this message. Used on the first look only.
    public var formerly: [String]
    public var layout: MessageLayout?
    /// A request: its plain words are shown, also if an earlier reading had a layout.
    public var isPlain: Bool
    /// The vendor may expose text while a separate row with its formatting is outside the viewport.
    public var retainsLayoutWhenMissing: Bool
    public init(
        text: String, author: MessageAuthor, formerly: [String] = [], layout: MessageLayout? = nil,
        isPlain: Bool = false, retainsLayoutWhenMissing: Bool = false
    ) {
        self.text = text
        self.author = author
        self.formerly = formerly
        self.layout = layout
        self.isPlain = isPlain
        self.retainsLayoutWhenMissing = retainsLayoutWhenMissing
    }
}

/// The part of the conversation that is visible to us right now, oldest first.
/// Only settled messages: leave out text that is still being written.
public struct MessageWindow: Hashable, Sendable {
    public var messages: [ObservedMessage]
    /// True when an independent signal says that a reply has just arrived. Needed to accept a
    /// second reply with exactly the same text as the last stored one. Set it in one reading per
    /// arrival only, the first one that holds the reply. Otherwise the reply is stored twice.
    public var newArrival: Bool
    /// Treat the first import in an empty archive as history. Later imports can contain new arrivals.
    public var importsHistory: Bool
    /// The source verified the display order and that this window includes the newest message.
    public var reconcilesLatestOrder: Bool
    public init(
        _ messages: [ObservedMessage], newArrival: Bool = false, importsHistory: Bool = false,
        reconcilesLatestOrder: Bool = false
    ) {
        self.messages = messages
        self.newArrival = newArrival
        self.importsHistory = importsHistory
        self.reconcilesLatestOrder = reconcilesLatestOrder
    }
}

/// What the vendor says about the last message of the user. `SendOutcome.sent` only means that it left
/// our side: Muse was seen to empty its input, show "Still sending", and after about 300 s
/// "Delivery not confirmed" (measured for 2 of 5 messages).
public enum VendorDelivery: Codable, Hashable, Sendable {
    /// The vendor says nothing, or nothing was read. Never show this as delivered.
    case unknown
    case pending(since: Date)
    /// The vendor gave up. The message may have arrived all the same. Never sent again by itself.
    case notConfirmed
    case delivered
}

/// Something that keeps us from working until it is gone.
public enum Blocker: Hashable, Sendable {
    /// A dialog inside the vendor's page covers the text input. Title is the vendor's label.
    case dialog(title: String)
    /// A vendor window is on screen. No warm-up and no card press while it is.
    case vendorWindowOnScreen
    /// The vendor's text input holds text that is not ours. Never overwrite it.
    case foreignDraft
}

/// Whether a send would go out right now.
public enum SendGate: Hashable, Sendable {
    case open
    case locked(SendLock)
    case unavailable
}

public enum SendLock: Hashable, Sendable {
    /// Dot: locked after a send until the reply arrives or a warm-up is made.
    case awaitingReply(since: Date)
    case needsWarmUp
    /// The vendor went offline by itself (Muse, minutes after the last real input). What is sent now is not
    /// delivered. Waking it may take the front for a moment, so that is only done for a waiting message.
    case asleep
    /// It is connecting again, by itself or after a waking. Takes some seconds and needs nobody.
    case wakingUp
    case blocked(Blocker)
}

/// One complete observation. A backend yields a new one whenever anything changed and at the latest by `nextReadingBy`.
public struct AgentReading: Hashable, Sendable {
    public var agent: AgentID
    /// Present when a two-source backend needs to detect that one source still describes an old process.
    public var sourceProcessID: Int32?
    /// Duet has a settled transcript tail. A queued draft is ready for the user's review.
    /// The driver checks this snapshot again if the user chooses Send.
    public var queuedSendToken: UUID?
    public var capturedAt: Date
    /// If no newer reading arrives by then, AgentSession marks the agent as stale.
    public var nextReadingBy: Date
    public var link: AgentLink
    public var capabilities: CapabilitySet
    public var activity: AgentActivity
    public var vendorUnread: VendorUnread
    /// Why the backend does not fetch the unread message by itself now. It does so later. nil = nothing waits.
    public var fetchWait: PrepareWait?
    /// nil = not read this time. An empty window means "read, and there is nothing".
    public var messages: MessageWindow?
    /// nil = not read this time. Oldest first.
    public var cards: [ActionCard]?
    public var sendGate: SendGate
    public var blockers: [Blocker]
    public var functions: [VendorFunction]
    /// About the last message of the user. Report it in every reading for as long as the vendor shows it.
    public var delivery: VendorDelivery

    public init(
        agent: AgentID, capturedAt: Date, nextReadingBy: Date, link: AgentLink,
        capabilities: CapabilitySet, activity: AgentActivity = .unknown,
        vendorUnread: VendorUnread = .unknown, messages: MessageWindow? = nil,
        cards: [ActionCard]? = nil, sendGate: SendGate = .unavailable,
        blockers: [Blocker] = [], functions: [VendorFunction] = [],
        delivery: VendorDelivery = .unknown
    ) {
        self.agent = agent
        self.capturedAt = capturedAt
        self.nextReadingBy = nextReadingBy
        self.link = link
        self.capabilities = capabilities
        self.activity = activity
        self.vendorUnread = vendorUnread
        self.messages = messages
        self.cards = cards
        self.sendGate = sendGate
        self.blockers = blockers
        self.functions = functions
        self.delivery = delivery
    }

    public static func unreadable(
        _ agent: AgentID, _ reason: UnreadableReason, at now: Date, nextReadingBy: Date,
        capabilities: CapabilitySet = CapabilitySet(),
        functions: [VendorFunction] = []
    ) -> AgentReading {
        AgentReading(
            agent: agent, capturedAt: now, nextReadingBy: nextReadingBy, link: .unreadable(reason),
            capabilities: capabilities, functions: functions)
    }
}

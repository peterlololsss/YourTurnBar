import AgentCore
import Foundation

/// What a control does. `PanelModel.press` is the only place that carries it out.
enum PanelAction: Hashable {
    case openAgent(AgentID)
    case back
    case toggleFunctions
    case openSettings
    case quit
    case requestAccessibility
    case dismissIconNotice
    case answerNotificationOffer(Bool, [AgentIdentity])

    /// Carries the card as it was shown, so a card that changed in the meantime is refused.
    case answer(AgentID, ActionCard, optionID: String, confirmed: Bool)
    case askAlways(AgentID, ActionCard)
    case cancelAlways
    case treatAsNew(AgentID, ActionCard)
    /// `message`: the message of the user that the card is about, put aside together with it.
    case settleCard(AgentID, CardState, message: UUID? = nil)
    case settleItem(AgentID, UUID)
    case handOff(AgentID, VendorFunctionID?)
    case acknowledgeDamage([AgentID])

    case send(AgentID)
    case sendDuet(UUID)
    case sendQueued(AgentID, OutgoingMessage, flash: Bool)
    /// Although the vendor is asleep.
    case sendQueuedAsleep(AgentID, OutgoingMessage)
    case takeBackQueued(AgentID, OutgoingMessage)
    case resolve(AgentID, OutgoingMessage, UncertainVerdict)
    case prepare(AgentID)
    case refresh(AgentID)
    case openVendor(AgentID)
    case perform(AgentID, VendorFunction, value: String?)
    case toggleDictation(AgentID)

    /// The agent whose running action switches the button off.
    var agent: AgentID? {
        switch self {
        case .answer(let id, _, _, _), .askAlways(let id, _), .treatAsNew(let id, _), .settleCard(let id, _, _), .settleItem(let id, _),
            .handOff(let id, _), .send(let id), .sendQueued(let id, _, _), .sendQueuedAsleep(let id, _), .takeBackQueued(let id, _),
            .resolve(let id, _, _),
            .prepare(let id), .refresh(let id), .perform(let id, _, _):
            return id
        case .sendDuet: return .duet
        default: return nil
        }
    }

    /// Decides something or acts on the vendor. Ignored just after the layout moved.
    var needsSettledLayout: Bool {
        switch self {
        // A call must be possible to end at any moment.
        case .perform(_, let function, _) where function.id == .endCall: return false
        case .answer, .askAlways, .cancelAlways, .treatAsNew, .settleCard, .settleItem, .handOff, .acknowledgeDamage: return true
        case .perform, .sendDuet, .sendQueued, .sendQueuedAsleep, .takeBackQueued, .resolve, .answerNotificationOffer, .dismissIconNotice:
            return true
        default: return false
        }
    }
}

struct PanelButton: Hashable, Identifiable {
    /// `prominent` goes on with the one next step, `action` allows something, `quiet` puts something aside,
    /// `link` looks the same and is a link for VoiceOver.
    enum Style: Hashable { case normal, prominent, action, quiet, link }
    var id: String
    var title: String
    var action: PanelAction
    var isEnabled = true
    var style = Style.normal
    /// At the far end of the line, away from the others.
    var isTrailing = false
    /// Begins a new line, so that a long title does not push another button there.
    var startsLine = false
    var help: String?
    /// Changes with what the button stands for, not only with its place. A view with a new identity
    /// drops a click that began on the old one, and the keyboard focus does not move over to it.
    var identity: Identity { Identity(id: id, action: action) }
    struct Identity: Hashable {
        var id: String
        var action: PanelAction
    }
}

struct CardModel: Hashable, Identifiable {
    /// `waiting`: a person must decide or check. `neutral`: open, but nothing can go wrong.
    enum Tone: Hashable { case waiting, neutral, failed, done }
    var id: String
    var agent: AgentIdentity
    var symbol: String
    /// One or two words for the kind of item, next to the symbol.
    var kind = ""
    /// Empty: `body` is the title.
    var title: String
    var tone = Tone.waiting
    var age = ""
    var body = ""
    var bodyLayout: MessageLayout?
    var isQuickReply = false
    var isReference = false
    var usesSharedCardStyle: Bool { [.muse, .gemini, .duet].contains(agent.id) }
    /// Long questions are cut on the home page. Text that belongs to an approval never is.
    var bodyLineLimit: Int?
    var details: [CardDetail] = []
    /// Who wants what, once more above the buttons, when the details are long.
    var recap = ""
    var isExpanding = false
    var note = ""
    var buttons: [PanelButton] = []
    var buttonNote = ""
    var hint = ""
    var hintIsWarning = false
    /// The buttons are the vendor's options, as many and as long as they come. Not drawn.
    var isChoice = false
}

struct RowModel: Hashable, Identifiable {
    var id: String
    var agent: AgentIdentity
    var isOff: Bool
    var hasNews: Bool
    var status: String
    var line: String
    var number: Int
    /// Items of this agent in the list above, and the symbol of the first one.
    var itemCount = 0
    var itemSymbol = ""
    var statusSymbol = ""
    var isMenuOnly = false
    /// Something is unread that could not be read here.
    var isNewsUnreadable = false
    /// The item above says it already.
    var hidesStatus = false
    /// The line would say nothing new.
    var isShort = false
}

struct BannerModel: Hashable, Identifiable {
    var id: String
    var symbol: String?
    var title = ""
    /// Text of the user this is about, always complete.
    var quote = ""
    var text = ""
    var isWarning = false
    /// Text and buttons in one line, for a call.
    var isFlat = false
    /// Asks for nothing urgent. Stands below everything that waits for the user.
    var isOffer = false
    var isBusy = false
    var buttons: [PanelButton] = []
    var hint = ""
}

struct MessageModel: Hashable, Identifiable {
    var id: UUID
    var author: MessageAuthor
    var text: String
    var layout: MessageLayout? = nil
    var seenAt: Date
    /// False: `seenAt` only says when we saw it first.
    var isTimeKnown = true
    var delivery = ""
    var isOpenQuestion = false
    /// Set where time has passed since the message before.
    var pause = ""
}

struct InputModel: Hashable {
    var placeholder: String
    var isEditable: Bool
    var send: PanelButton
    var dictation: PanelButton?
    var isDictating = false
}

struct FunctionModel: Hashable, Identifiable {
    var id: String
    var title: String
    var effect: String
    var isVerified: Bool
    /// "On" or "Off" for a switch, empty if the vendor does not say.
    var state = ""
    var isSwitch = false
    /// Waits for its second click.
    var isArmed = false
    /// nil for a line without an action.
    var button: PanelButton?
    var choices: [PanelButton] = []
    var chosen: String?
}

struct FunctionGroupModel: Hashable, Identifiable {
    var id: String
    var title: String
    var rows: [FunctionModel]
}

struct HomeModel: Hashable {
    /// Heading of the page. While nothing waits it says so, or why that is not known.
    var title = ""
    var count = 0
    var banners: [BannerModel] = []
    var emptyTitle = ""
    var emptyText = ""
    var cards: [CardModel] = []
    var rows: [RowModel] = []
    /// Beside the heading of the rows.
    var manage: PanelButton?
    var footer: [PanelButton] = []
}

struct ConversationModel: Hashable {
    var agent: AgentIdentity
    var isOff: Bool
    var isMenuOnly = false
    var subtitle: String
    var statusSymbol = ""
    /// Something goes on that ends by itself.
    var isWorking = false
    var showsFunctions: Bool
    var back: PanelButton
    var more: PanelButton
    var functions: [FunctionGroupModel] = []
    var top: [BannerModel] = []
    var messages: [MessageModel] = []
    var emptyText = ""
    var cards: [CardModel] = []
    var bottom: [BannerModel] = []
    var input: InputModel?
}

/// Choices the user has made in the panel that no backend knows about.
struct PanelMemory: Hashable {
    /// One appearance of a card with everything it showed.
    struct SeenCard: Hashable {
        var agent: AgentID
        var id: String
        var fingerprint: String
        init(_ agent: AgentID, _ card: ActionCard) {
            self.agent = agent
            id = card.id
            fingerprint = card.fingerprint
        }
    }
    /// A function exactly as it was shown, token included, and the value that was asked for.
    struct ArmedFunction: Hashable {
        var agent: AgentID
        var function: VendorFunction
        var value: String?
    }
    /// The card whose lasting permission waits for the second click.
    var confirmingAlways: SeenCard?
    /// Cards that look like answered ones, but the user said they are new.
    var treatedAsNew: Set<SeenCard> = []
    /// Function that waits for its second click.
    var armed: ArmedFunction?
    /// Agents for which one of our own actions is running.
    /// Counted: hanging up may run next to another one.
    private var running: [AgentID: Int] = [:]
    func isBusy(_ id: AgentID) -> Bool { running[id, default: 0] > 0 }
    mutating func begin(_ id: AgentID) { running[id, default: 0] += 1 }
    mutating func end(_ id: AgentID) { running[id] = max(0, running[id, default: 0] - 1) }
    /// Of these, the ones that are only being read again.
    var refreshing: Set<AgentID> = []
    /// The agent whose input field has the keyboard.
    var typing: AgentID?
    /// One of our actions has taken the keyboard away, or it has not come back yet. Concerns every agent.
    var isKeyboardAway = false
    /// Since when the vendor's unread mark is on, the conversation can be read, and nothing stored explains the mark.
    var missedSince: [AgentID: Date] = [:]
    var dictating: AgentID?
    var offersDictation = false
    var drafts: [AgentID: String] = [:]
}

extension ActionCard {
    /// Duet's menu says that it waits, but not for what. The title is the vendor's row.
    public var isDuetWaiting: Bool { kind == .handOff && title == "Needs you" }
}

/// Turns states into what is shown. No side effects, no clock of its own.
struct Presenter {
    var now: Date
    var memory = PanelMemory()

    // MARK: Agent facts

    static func isOff(_ state: AgentState) -> Bool {
        if case .unreadable = state.link { return true }
        return false
    }

    /// Only the vendor's menu is connected.
    static func isMenuOnly(_ state: AgentState) -> Bool {
        !isOff(state) && state.link != .connecting
            && state.capabilities[.readMessages] == .unavailable(.notConnected) && state.capabilities.has(.vendorFunctions)
    }

    private static func isDuetWaiting(_ state: AgentState) -> Bool {
        state.id == .duet && state.cards.contains(where: \.card.isDuetWaiting)
    }

    private func isBusy(_ state: AgentState) -> Bool {
        memory.isBusy(state.id) || state.preparation == .running
    }

    func status(_ state: AgentState) -> String {
        if case .unreadable(let reason) = state.link {
            if reason == .needsWarmUp, state.preparation == .running { return "Preparing…" }
            return Wording.problem(reason, state.identity).title
        }
        if state.link == .connecting { return "Connecting…" }
        if Self.isMenuOnly(state) { return Self.isDuetWaiting(state) ? "Needs attention, menu only" : "Menu only" }
        if let reason = duetConnectionStatus(state) { return reason }
        switch state.activity {
        case .inCall: return "In call"
        case .stuck(let since): return "Working for \(Wording.duration(now.timeIntervalSince(since))), longer than usual"
        default: break
        }
        if state.preparation == .running { return Self.sleeps(state) ? Wording.isWaking : "Preparing…" }
        switch state.send {
        case .sending: return "Sending…"
        case .queued(_, let hold):
            if hold == .awaitingConfirmation { return "Draft ready for review" }
            // Text of the user in the vendor's field is in the way then, and not the connection.
            if hold == .waitingForWarmUp, !state.isWakingUp, !state.blockers.contains(.foreignDraft), case .failed = state.preparation {
                return state.isAsleep ? "Reconnect failed, 1 message queued" : "Preparation failed, 1 message queued"
            }
            return "1 message queued"
        case .uncertain: return "Send status unknown"
        default: break
        }
        if let mine = Self.lastOwn(state) {
            if isHanging(state) { return "1 message not delivered yet" }
            if case .pending? = mine.vendorDelivery { return "Delivering…" }
            if mine.isUnconfirmed, !mine.isSettled { return "Delivery not confirmed" }
        }
        switch state.activity {
        case .working: return "Working"
        case .dictating: return "Dictating"
        default: break
        }
        switch state.send {
        case .locked(.awaitingReply): return Self.showsPopUp(state) ? "Pop-up open" : "Awaiting reply"
        case .locked(.needsWarmUp):
            if case .failed = state.preparation { return "Preparation failed, sending unavailable" }
            return "Preparation required"
        case .locked(.asleep): return "Idle"
        case .locked(.wakingUp): return Wording.isWaking
        case .locked(.blocked(.dialog)): return "Blocked by a dialog"
        case .locked(.blocked(.vendorWindowOnScreen)): return "Blocked by an open window"
        case .locked(.blocked(.foreignDraft)): return "Blocked by unsent text in \(state.identity.vendorAppName)"
        case .unavailable where !state.capabilities.has(.sendMessage): return "Read only"
        default: break
        }
        if case .partial = state.link { return "Partially read" }
        if hasUnreadableNews(state) { return "Unread, not readable here" }
        return ""
    }

    /// A shape for the status, where it has one. Things that go on by themselves have a spinner instead.
    private func statusSymbol(_ state: AgentState) -> String {
        if Self.isOff(state) { return "eye.slash" }
        if case .inCall(_, let muted) = state.activity { return muted == true ? "mic.slash" : "phone" }
        if case .queued = state.send { return "clock" }
        return ""
    }

    private func isWorking(_ state: AgentState) -> Bool {
        if state.preparation == .running || state.link == .connecting { return true }
        if Self.isOff(state) || Self.isMenuOnly(state) { return false }
        switch (state.activity, state.send) {
        case (.inCall, _), (.stuck, _), (.dictating, _): return false
        case (_, .queued), (_, .uncertain): return false
        case (_, .locked(.awaitingReply)) where Self.showsPopUp(state): return false
        case (.working, _), (_, .sending), (_, .locked(.wakingUp)), (_, .locked(.awaitingReply)):
            return !isHanging(state) && Self.unconfirmed(state) == nil
        default: return false
        }
    }

    private struct HeaderStatus { var text = "", symbol = "", isWorking = false }

    /// The header of an agent's page. It leaves out what a strip or an item below it says, so most of `status(_:)`
    /// is not here: calls, preparing, what blocks sending, and what became of the last message.
    private func pageStatus(_ state: AgentState, hasBusyStrip: Bool) -> HeaderStatus {
        if Self.isOff(state) || state.link == .connecting || Self.isMenuOnly(state) {
            return HeaderStatus(text: status(state), symbol: statusSymbol(state), isWorking: isWorking(state) && !hasBusyStrip)
        }
        if state.preparation == .running, !hasBusyStrip {
            return HeaderStatus(text: Self.sleeps(state) ? Wording.isWaking : "Preparing…", isWorking: true)
        }
        let works: Bool
        switch state.activity {
        case .working, .stuck: works = true
        default: works = false
        }
        switch state.send {
        case .sending: return HeaderStatus(text: "Sending…", isWorking: true)
        case .queued:
            return works
                ? HeaderStatus(text: "Working, 1 message queued", isWorking: true) : HeaderStatus(text: "1 message queued", symbol: "clock")
        default: break
        }
        if works { return HeaderStatus(text: "Working", isWorking: true) }
        if case .pending? = Self.lastOwn(state)?.vendorDelivery, !isHanging(state) { return HeaderStatus(text: "Delivering…") }
        if let reason = duetConnectionStatus(state) { return HeaderStatus(text: reason) }
        if state.send == .unavailable, !state.capabilities.has(.sendMessage) { return HeaderStatus(text: "Read only") }
        return HeaderStatus()
    }

    private func duetConnectionStatus(_ state: AgentState) -> String? {
        guard state.id == .duet, state.send == .unavailable, !state.capabilities.has(.sendMessage),
            let problem = state.link.problem
        else { return nil }
        if problem == .duetChannelUnavailable { return "Channel window unavailable" }
        return Wording.problem(problem, state.identity, conversationName: state.conversationName).title
    }

    /// The vendor's word about delivery only ever concerns this one.
    private static func lastOwn(_ state: AgentState) -> ConversationItem? { state.items.last { $0.author == .user } }

    /// Muse gave up waiting for a confirmation. nil once the user has put it aside.
    private static func unconfirmed(_ state: AgentState) -> ConversationItem? {
        lastOwn(state).flatMap { $0.isUnconfirmed && !$0.isSettled ? $0 : nil }
    }

    /// Since when Gemini is busy. What is sent to it then can be lost, so the words for waiting are its own. nil for all others.
    private static func busySince(_ state: AgentState) -> Date? {
        guard state.id == .gemini else { return nil }
        if case .working(let since) = state.activity { return since }
        if case .locked(.awaitingReply(let since)) = state.send { return since }
        return nil
    }

    /// The Dot has replied and still shows it in its own pop-up, for up to 16 s. Until that closes nothing can be sent.
    private static func showsPopUp(_ state: AgentState) -> Bool {
        state.id == .dot && state.activity == .idle && state.blockers.contains(.vendorWindowOnScreen)
    }

    /// Muse is the only one that falls asleep. Its words differ from those for a cold Dot.
    private static func sleeps(_ state: AgentState) -> Bool { state.id == .muse }

    /// Normal deliveries take a few seconds. After that Muse's connection is probably gone, even if it
    /// does not say so yet.
    static let deliveryTime: TimeInterval = 15

    /// Waking takes about 4 s. After 30 s "in a few seconds" is no longer true.
    private func isSlowToWake(_ state: AgentState) -> Bool { state.wakingUpSince.map { now.timeIntervalSince($0) >= 30 } ?? false }

    /// The user's last message left our side, but the vendor cannot deliver it.
    private func isHanging(_ state: AgentState) -> Bool {
        guard Self.sleeps(state), !Self.isOff(state), !state.isWakingUp, case .pending(let since)? = Self.lastOwn(state)?.vendorDelivery
        else { return false }
        return state.isAsleep || now.timeIntervalSince(since) >= Self.deliveryTime
    }

    private func delivery(_ item: ConversationItem, _ state: AgentState) -> String {
        switch item.delivery {
        case .sending: return "Sending…"
        case .uncertain: return "Send status unknown"
        default: break
        }
        switch item.vendorDelivery {
        case .notConfirmed: return "Delivery not confirmed"
        case .pending:
            if item.id == Self.lastOwn(state)?.id, !Self.isOff(state) { return isHanging(state) ? "Not delivered yet" : "Delivering…" }
            // Nobody looks at it any more. An answer after it settles the matter.
            let next = state.items.drop { $0.id != item.id }.dropFirst().first
            return next.map { $0.author != .user } ?? false ? "" : "No delivery confirmation seen"
        // The vendor said nothing, so neither do we.
        case .delivered, .unknown, nil: return ""
        }
    }

    /// The vendor's unread mark alone proves nothing: it stays on after the text was read here.
    /// So this is a guess, and the words for it say so.
    func hasUnreadableNews(_ state: AgentState) -> Bool {
        guard state.vendorUnread == .some, state.unreadCount == 0, !Self.isMenuOnly(state) else { return false }
        return memory.missedSince[state.id].map { now.timeIntervalSince($0) >= Self.textDelay } ?? false
    }
    /// The text may be read a little after the mark.
    static let textDelay: TimeInterval = 10

    /// Why the vendor's panel is not opened by itself now, for the unread message or for sending. "" = no such reason.
    private func openingWait(_ state: AgentState) -> String {
        var reason = hasUnreadableNews(state) ? state.fetchWait : nil
        if case .waiting(let other) = state.preparation, !Self.sleeps(state) { reason = other }
        return reason.map { Wording.wait($0, state.identity) } ?? ""
    }

    // MARK: Home

    func home(
        agents: [AgentState], waiting: [Attention], unknown: [AgentState], notificationOffer: [AgentIdentity] = [],
        iconNotice: IconNotice? = nil
    ) -> HomeModel {
        var home = HomeModel()
        home.count = waiting.count
        let locked = agents.filter { $0.link.problem == .noPermission }
        if !locked.isEmpty {
            let isAll = locked.count == agents.count && agents.count > 1
            home.banners.append(
                BannerModel(
                    id: "permission", symbol: "lock", title: Wording.permissionRequired,
                    text: (isAll
                        ? "No agent can be read, so open items are unknown. "
                        : "\(names(locked)) can’t be read, so open items there are unknown. ") + Wording.allow(),
                    isWarning: true,
                    buttons: [
                        PanelButton(id: "permission/open", title: "Open System Settings", action: .requestAccessibility, style: .prominent)
                    ]))
        }
        home.banners += storage(agents, isHome: true)
        // One request at a time: without the permission to read there is nothing to notify about.
        if let iconNotice {
            home.banners.append(
                BannerModel(
                    id: "icon", symbol: "menubar.rectangle", title: iconNotice.title, text: iconNotice.text, isOffer: true,
                    buttons: [PanelButton(id: "icon/seen", title: "Hide Notice", action: .dismissIconNotice)]))
        }
        if !notificationOffer.isEmpty, locked.isEmpty {
            home.banners.append(
                BannerModel(
                    id: "notifications", symbol: "bell", title: "Turn on notifications?",
                    text:
                        "Get notified when \(Wording.list(notificationOffer)) \(notificationOffer.count == 1 ? "needs" : "need") attention. "
                        + "Notifications never include message text. macOS asks for permission next.",
                    isOffer: true,
                    buttons: [
                        PanelButton(
                            id: "notifications/allow", title: "Turn On Notifications…",
                            action: .answerNotificationOffer(true, notificationOffer)),
                        PanelButton(
                            id: "notifications/off", title: "Not Now", action: .answerNotificationOffer(false, notificationOffer),
                            style: .quiet, help: "Notifications can be turned on later in Settings."),
                    ]))
        }

        if waiting.isEmpty, locked.isEmpty {
            let connecting = unknown.filter { $0.link == .connecting }
            let unread = unknown.filter(hasUnreadableNews)
            let absent = unknown.filter { $0.link.problem == .helperNotRunning }
            let blind = unknown.filter { state in
                state.link != .connecting && !(unread + absent).contains { $0.id == state.id }
            }
            if unknown.isEmpty {
                if agents.isEmpty {
                    home.emptyTitle = "No agents shown"
                    home.emptyText = "Choose Manage to turn agents on. Agents appear when their apps are installed."
                } else if let scoped = agents.first(where: { $0.capabilities[.readMessages] == .limited(.singleConversation) }) {
                    home.emptyTitle = "No open items found"
                    home.emptyText = "For Duet, the selected channel \(scoped.conversationName ?? "Everything") is checked."
                } else {
                    home.emptyTitle = "Nothing needs attention"
                }
            } else if unknown.count == agents.count {
                home.emptyTitle = blind.isEmpty && unread.isEmpty && absent.isEmpty ? "Checking…" : "Can’t tell if anything needs attention"
            } else {
                home.emptyTitle = "No open items in the agents checked"
            }
            if !blind.isEmpty {
                home.emptyText = "\(names(blind)) can’t be read" + (unknown.count == agents.count ? "." : " and may need attention.")
            } else if !connecting.isEmpty, connecting.count < agents.count {
                home.emptyText = "Connecting to \(names(connecting))…"
            }
            if !unread.isEmpty {
                home.emptyText =
                    (blind.isEmpty ? "" : home.emptyText + "\n")
                    + "\(names(unread)) \(unread.count == 1 ? "shows an unread message" : "show unread messages") that can’t be read here. \(unread.count == 1 ? "It" : "They") may need attention."
            }
            // Not "may need attention": with an account without it that would stand here all the time.
            if !absent.isEmpty {
                home.emptyText = Self.joined("\(names(absent)) \(absent.count == 1 ? "is" : "are") not detected.", home.emptyText)
            }
            if !home.emptyText.isEmpty, let wait = unknown.map(openingWait).first(where: { !$0.isEmpty }) { home.emptyText += "\n" + wait }
        }
        home.cards = waiting.compactMap { attention in
            agents.first { $0.id == attention.agent }.flatMap { card(for: attention, $0) }
        }
        home.title =
            !home.emptyTitle.isEmpty
            ? home.emptyTitle
            : !waiting.isEmpty || locked.isEmpty
                ? "Needs attention"
                : locked.count == agents.count ? "Can’t check agents" : "Can’t check all agents"
        home.rows = agents.enumerated().map { index, state in
            row(state, number: index + 1, items: home.cards.filter { $0.agent.id == state.id })
        }
        home.manage = PanelButton(
            id: "manage", title: "Manage Agents…", action: .openSettings, help: "Choose which agents to show, and their order.")
        home.footer = [
            PanelButton(id: "settings", title: "Settings…", action: .openSettings),
            PanelButton(id: "quit", title: "Quit YourTurnBar", action: .quit, isTrailing: true),
        ]
        return home
    }

    private func names(_ agents: [AgentState]) -> String { Wording.list(agents.map(\.identity)) }

    /// Two different things: not being able to save goes away by itself, a damaged file has to be seen.
    private func storage(_ agents: [AgentState], isHome: Bool) -> [BannerModel] {
        let symbol = "externaldrive.badge.exclamationmark"
        let unsaved = agents.filter { $0.saveProblem != nil }, damaged = agents.filter { $0.loadProblem != nil }
        var result: [BannerModel] = []
        if !unsaved.isEmpty {
            result.append(
                BannerModel(
                    id: "storage", symbol: symbol, title: "History can’t be saved",
                    text: isHome
                        ? "New messages from \(names(unsaved)) can’t be saved and are lost when YourTurnBar quits."
                        : "New messages can’t be saved and are lost when YourTurnBar quits.",
                    isWarning: true))
        }
        if !damaged.isEmpty {
            result.append(
                BannerModel(
                    id: "damaged", symbol: symbol, title: "History file damaged",
                    text: (isHome
                        ? "The history \(damaged.count == 1 ? "file" : "files") of \(names(damaged)) \(damaged.count == 1 ? "was" : "were")"
                        : "The history file was")
                        + " set aside and \(isHome && damaged.count > 1 ? "new ones were" : "a new one was") started. Earlier messages are not shown.",
                    isWarning: true,
                    buttons: [PanelButton(id: "damaged/seen", title: "Hide Notice", action: .acknowledgeDamage(damaged.map(\.id)))]))
        }
        return result
    }

    private func messagePresentation(_ item: ConversationItem, agent: AgentID) -> (text: String, layout: MessageLayout?) {
        guard agent == .muse, item.author == .agent else { return (item.text, item.layout) }
        return MuseWidgetReference.presentation(text: item.text, layout: item.layout)
    }

    private func row(_ state: AgentState, number: Int, items: [CardModel]) -> RowModel {
        let isOff = Self.isOff(state)
        let line: String
        if isOff {
            // The time is not stored, so without it nothing is said about the time before this start.
            line =
                state.link.problem == .helperNotRunning
                ? "This account may not include \(state.identity.name)"
                : state.lastReadAt.map { "Last read " + Wording.ago($0, now: now, inSentence: true) }
                    ?? "Not read since YourTurnBar started"
        } else if let last = state.items.last {
            line =
                (last.author == .user ? "You: " : "")
                + messagePresentation(last, agent: state.id).text.replacingOccurrences(of: "\n", with: " ")
        } else {
            line = Self.isMenuOnly(state) ? "Menu functions only" : state.link == .connecting ? " " : Self.noRecord
        }
        let isHinted = !isOff && hasUnreadableNews(state)
        let hasNews = !isOff && (state.unreadCount > 0 || isHinted)
        // What is new counts more. The draft stays in the conversation.
        let draft = memory.drafts[state.id] ?? "", showsDraft = !hasNews && !Self.isBlank(draft)
        var row = RowModel(
            id: Self.rowID(state.id), agent: state.identity, isOff: isOff, hasNews: hasNews, status: status(state),
            line: showsDraft ? "Draft: " + draft.replacingOccurrences(of: "\n", with: " ") : line, number: number)
        row.statusSymbol = statusSymbol(state)
        row.isMenuOnly = Self.isMenuOnly(state)
        row.isNewsUnreadable = isHinted
        row.itemCount = items.count
        row.itemSymbol = items.first?.symbol ?? ""
        row.hidesStatus = row.status.isEmpty || !items.isEmpty && isStatusInItem(state)
        // The item above shows these words already.
        let isRepeated = state.items.last.map { last in items.contains { $0.title == last.text || $0.body == last.text } } ?? false
        row.isShort = showsDraft ? false : items.isEmpty ? row.isMenuOnly : row.hidesStatus && (!row.hasNews || isRepeated)
        return row
    }

    /// The row would only repeat what the item above says about it.
    private func isStatusInItem(_ state: AgentState) -> Bool {
        if Self.isOff(state) { return false }
        if Self.isMenuOnly(state) { return Self.isDuetWaiting(state) }
        switch state.activity {
        case .inCall, .stuck, .working, .dictating: return false
        default: break
        }
        switch state.send {
        case .uncertain, .locked(.blocked(.dialog)): return true
        case .sending, .queued: return false
        default: return Self.unconfirmed(state) != nil
        }
    }

    /// Not "no conversation": the Dot takes its rows away some time after a reply, and the user can clear the records.
    static let noRecord = "No messages stored"

    static func rowID(_ agent: AgentID) -> String { "agent:" + agent.rawValue }

    // MARK: Cards

    /// What was there at the first look may be of any age.
    private func age(_ date: Date, isKnown: Bool) -> String { isKnown ? Wording.ago(date, now: now) : "Time unknown" }

    private static let mayHaveArrived = "The message may have arrived. YourTurnBar won’t resend it."
    /// On the agent's page. The note under the message has the short words already.
    private static func notConfirmed(_ agent: AgentIdentity) -> String { "\(agent.name) didn’t confirm delivery" }
    private static func removes(_ agent: AgentIdentity) -> String { "Removes this item from YourTurnBar. \(agent.name) is not notified." }

    /// Quiet, because it decides nothing: the vendor does not hear of it.
    private func dismiss(_ id: String, _ action: PanelAction, _ agent: AgentIdentity, title: String = "Dismiss") -> PanelButton {
        PanelButton(id: id, title: title, action: action, style: .quiet, help: Self.removes(agent))
    }

    private func card(for attention: Attention, _ state: AgentState) -> CardModel? {
        let id = attention.id, agent = state.identity
        if let cardID = attention.cardID {
            return state.cards.first { $0.id == cardID }.map { card($0, state, id: id, isHome: true) }
        }
        var model = CardModel(id: id, agent: agent, symbol: "questionmark.bubble", title: "")
        model.age = attention.since == .distantPast ? "" : age(attention.since, isKnown: attention.isTimeKnown)
        switch attention.kind {
        case .question:
            guard let item = state.items.first(where: { $0.id == attention.itemID }) else { return nil }
            model.kind = "Question"
            model.tone = .neutral
            model.body = messagePresentation(item, agent: state.id).text
            model.bodyLineLimit = 6
            model.buttons = [
                PanelButton(id: id + "/reply", title: "Reply", action: .openAgent(state.id)),
                dismiss(id + "/settle", .settleItem(state.id, item.id), agent),
            ]
        case .draftReady:
            model.symbol = "doc.text"
            model.title = "Draft ready for review"
            model.buttons = [PanelButton(id: id + "/review", title: "Review Draft", action: .openAgent(state.id))]
        case .uncertain:
            (model.symbol, model.kind) = Self.unconfirmedKind
            model.bodyLineLimit = 3
            if let item = Self.unconfirmed(state), item.id == attention.itemID {
                model.title = "Delivery not confirmed"
                model.body = item.text
                model.note = Self.mayHaveArrived
                // Seen on the first look: then nobody knows either when Muse gave up.
                model.age = age(attention.since, isKnown: attention.isTimeKnown && item.isTimeKnown)
                model.buttons = [
                    PanelButton(id: id + "/open", title: "Open \(agent.vendorAppName)", action: .openVendor(state.id)),
                    dismiss(id + "/settle", .settleItem(state.id, item.id), agent),
                ]
                break
            }
            model.title = "Send status unknown"
            if case .uncertain(let message) = state.send { model.body = message.text }
            model.note = "The message may have been sent. YourTurnBar won’t resend it."
            model.buttons = [PanelButton(id: id + "/show", title: "Show Conversation", action: .openAgent(state.id))]
        case .blocked:
            model.symbol = "exclamationmark.triangle"
            model.kind = "Input blocked"
            model.title = Self.dialogTitle(state)
            model.buttons = [PanelButton(id: id + "/show", title: "Show Conversation", action: .openAgent(state.id))]
        default: return nil
        }
        return model
    }

    private static let unconfirmedKind = ("questionmark.diamond", "Unconfirmed")

    private static func dialogTitle(_ state: AgentState) -> String {
        let app = state.identity.vendorAppName
        for case .dialog(let title) in state.blockers where !title.isEmpty { return "Dialog “\(title)” is open in \(app)" }
        return "A dialog is open in \(app)"
    }

    /// Details that did not open after this long will not open by themselves.
    static let expandingLimit: TimeInterval = 6

    func card(_ shown: CardState, _ state: AgentState, id: String, isHome: Bool) -> CardModel {
        let card = shown.card, agent = state.identity, app = agent.vendorAppName
        var model = CardModel(id: id, agent: agent, symbol: "hand.raised", title: "", body: card.body)
        model.isChoice = card.kind == .choice
        model.isQuickReply = model.isChoice && card.isQuickReply
        if model.usesSharedCardStyle && card.kind != .approval { model.bodyLayout = card.bodyLayout }
        if state.id == .muse {
            (model.body, model.bodyLayout) = MuseWidgetReference.presentation(text: model.body, layout: model.bodyLayout)
        }
        // Where the vendor waits only so long, seconds count.
        model.age =
            !shown.isTimeKnown
            ? "Time unknown"
            : card.responseWindow == nil
                ? Wording.ago(shown.firstSeenAt, now: now)
                : shown.age(at: now) < 5 ? "Just now" : Wording.duration(shown.age(at: now)) + " ago"
        var pressed: String?
        var isLocked = isBusy(state) || Self.isOff(state)
        for other in state.cards { if case .submitting = other.progress { isLocked = true } }
        var isNew = false

        func button(
            _ key: String, _ title: String, _ action: PanelAction, style: PanelButton.Style = .normal,
            trailing: Bool = false, startsLine: Bool = false, enabled: Bool = true, help: String? = nil
        ) -> PanelButton {
            PanelButton(
                id: id + "/" + key, title: title, action: action, isEnabled: enabled, style: style,
                isTrailing: trailing, startsLine: startsLine, help: help)
        }
        func settle(_ title: String, message: UUID? = nil) -> PanelButton {
            dismiss(id + "/settle", .settleCard(state.id, shown, message: message), agent, title: title)
        }
        /// The way to check it in the vendor's app, on its own line below the answers.
        func openBelow() -> PanelButton { button("open", "Open \(app)", .openVendor(state.id), style: .link, startsLine: true) }

        switch shown.progress {
        case .open: break
        case .submitting(let optionID):
            pressed = card.options.first { $0.id == optionID }.map(Self.label)
        case .answered(let record):
            model.symbol = "checkmark.circle"
            // One line. There is no title below it that says it again.
            model.kind = answerLabel(record, card).map { "Answered: \($0)" } ?? "Answered"
            model.tone = .done
            model.body = ""
            model.note = record.staysAfterAnswer ? "The buttons in \(app) stay active. YourTurnBar won’t send the answer again." : ""
            return model
        case .uncertain(let record):
            (model.symbol, model.kind) = Self.unconfirmedKind
            model.bodyLayout = nil
            model.title = "Result of \(answerLabel(record, card).map { "“\($0)”" } ?? "the click") unknown"
            model.body = "No confirmation received. The answer may have taken effect. YourTurnBar won’t press the button again."
            model.age = Wording.ago(record.answeredAt, now: now)
            model.buttons = [button("open", "Open \(app)", .openVendor(state.id)), settle("Mark as Done")]
            return model
        case .looksAnswered(let record):
            if state.id == .duet, card.continuityKey != nil {
                model.symbol = "arrow.up.right.square"
                model.kind = "Duet question"
                model.title = card.body.isEmpty ? "Duet quick replies" : ""
                model.note = "YourTurnBar couldn’t verify this turn. Open Duet to see its current question."
                model.buttons = [button("open", "Open \(app)", .openVendor(state.id))]
                return model
            }
            if memory.treatedAsNew.contains(.init(state.id, card)) { isNew = true; break }
            model.symbol = "doc.on.doc"
            model.kind = "Possible duplicate"
            model.title = card.kind == .approval || card.body.isEmpty ? card.title : ""
            if card.kind == .choice { model.title = card.body.isEmpty ? "Same question again" : "" }
            model.details = Self.lines(card.details)
            model.note =
                "Identical to the request \(verb(record)) \(Wording.ago(record.answeredAt, now: now, inSentence: true)). "
                + "Treat it as new only if \(agent.name) asked again."
            model.buttons = [button("new", "Treat as New", .treatAsNew(state.id, card)), settle("Dismiss")]
            return model
        }

        func option(
            _ option: CardOption, style: PanelButton.Style = .normal, trailing: Bool = false,
            enabled: Bool = true
        ) -> PanelButton {
            let title = Self.label(option)
            return button(
                "option." + option.id, title,
                option.needsSecondClick
                    ? .askAlways(state.id, card)
                    : .answer(state.id, card, optionID: option.id, confirmed: false),
                style: style, trailing: trailing, enabled: enabled && option.isEnabled && !isLocked,
                // Not a comparison of beginnings: "Allow Once" begins with the vendor's "Allow".
                help: title == option.label ? nil : "Original button: “\(option.label)”")
        }

        switch card.kind {
        case .choice:
            model.symbol = model.isQuickReply ? "arrowshape.turn.up.left" : "list.bullet"
            model.kind = model.isQuickReply ? "Quick replies" : "Choice"
            model.tone = .neutral
            if isHome { model.bodyLineLimit = 6 } else if state.items.last?.text == card.body { model.body = "" }
            if model.body.isEmpty && !model.isQuickReply { model.title = "Choose an option" }
            // Quick replies without a question. Upstream's title for them is not in our words.
            if state.id == .duet, card.hasStableIdentity, card.body.isEmpty, !model.isQuickReply { model.title = "Choose a quick reply" }
            if state.id == .duet, state.blockers.contains(.foreignDraft) {
                isLocked = true
                model.note = "Duet has unsent text. Send or remove it in Duet before choosing a reply."
            }
            model.buttons = card.options.map { option($0) }
            // Some choices are only taken for one. This puts them aside without an answer.
            if pressed == nil { model.buttons.append(settle("Dismiss")) }
            if pressed == nil, Self.hasButtonsOff(card), model.note.isEmpty {
                model.note = Self.buttonsOffNote(agent)
                model.buttons.append(openBelow())
            }
            if isHome {
                model.buttons.append(
                    button("text", "Reply in Text", .openAgent(state.id), style: .link, trailing: true, help: "Opens the conversation."))
            }
        case .handOff where state.id == .duet && card.isDuetWaiting:
            let isOff = Self.isOff(state)
            (model.symbol, model.kind, model.tone) = ("arrow.up.forward.app", "Finish in \(app)", .neutral)
            model.title = isOff ? "\(agent.name) needed attention when last read" : "\(agent.name) needs attention"
            model.note =
                isOff
                ? "The menu can’t be read now, so the current state is unknown."
                : "The menu doesn’t say why. Details are in the Duet window."
            // The function carries the token of the menu that is shown now, so the press belongs to that menu.
            if !isOff, let id = card.handOffFunction, let row = function(id, state) {
                model.buttons = [
                    button(
                        "handoff", "Open \(app)", .perform(state.id, row, value: nil),
                        style: .prominent, enabled: !isLocked)
                ]
                model.buttonNote = Wording.sideEffect(of: row, agent)
            } else {
                model.buttons = [button("open", "Open \(app)", .openVendor(state.id))]
            }
        case .handOff:
            (model.symbol, model.kind, model.tone) = ("arrow.up.forward.app", "Finish in \(app)", .neutral)
            model.title = card.title
            model.note = "This step can only be completed in \(app)."
            model.buttons = [
                button("handoff", "Open \(app)", .handOff(state.id, card.handOffFunction), style: .prominent), settle("Mark as Done"),
            ]
        case .reference:
            (model.symbol, model.kind, model.tone) = ("doc.text", agent.id == .duet ? "Reference" : "Confirmation details", .neutral)
            model.title = card.title
            model.age = ""
        case .retry:
            // The same button of the vendor stands below a message that was not confirmed.
            let message = Self.unconfirmed(state)
            if let message {
                (model.symbol, model.kind) = Self.unconfirmedKind
                model.title = isHome ? "Delivery not confirmed" : Self.notConfirmed(agent)
                model.body = message.text
                // In the conversation it stands right above.
                if isHome { model.bodyLineLimit = 3 } else { model.body = "" }
                model.note = Self.mayHaveArrived
                model.buttonNote = "If the message already arrived, \(agent.name) receives it twice."
            } else {
                (model.symbol, model.kind, model.tone) = ("xmark.octagon", "Failed", .failed)
                // Without an alert the backend repeats the label of the button.
                let isLabel = card.title.isEmpty || card.options.contains { $0.label == card.title }
                model.title = isLabel ? "Task failed" : card.title
                model.buttonNote = "Retry restarts the task from the beginning."
            }
            model.buttons = card.options.map { option($0) } + [settle("Dismiss", message: message?.id)]
        case .approval where state.id == .duet && card.options.isEmpty:
            model.kind = "Approval"
            model.title = card.title
            model.note = "Review and decide in Claude Duet."
            model.buttons = [button("open", "Review in Claude Duet", .openVendor(state.id), style: .prominent)]
        case .approval:
            let saysWhat = card.saysWhatItAllows
            model.kind = "Approval"
            model.details = Self.lines(card.details)
            if saysWhat, let always = card.options.first(where: \.needsSecondClick), always.isEnabled,
                memory.confirmingAlways == .init(state.id, card)
            {
                model.title = card.title.isEmpty ? "Always allow this kind of action?" : "Always allow “\(card.title)”?"
                model.body = "\(agent.name) won’t ask again for this kind of action."
                // Not where "Always Allow…" was: a second click there must find nothing.
                model.buttons = [
                    button("cancel", "Cancel", .cancelAlways),
                    button(
                        "confirm", "Always Allow", .answer(state.id, card, optionID: always.id, confirmed: true),
                        style: .action, enabled: always.isEnabled && !isLocked, help: "Original button: “\(always.label)”"),
                ]
                break
            }
            model.title = card.title
            model.recap = Self.recap(model, agent)
            let isHidden = card.details == .collapsed
            // Deny first, lasting permission last and apart.
            model.buttons =
                card.options.filter { $0.role == .deny }.map { option($0) }
                + card.options.filter { $0.role != .deny && !$0.needsSecondClick }.map {
                    option($0, style: $0.role == .approve ? .action : .normal, enabled: saysWhat)
                }
                + card.options.filter(\.needsSecondClick).map { option($0, style: .link, trailing: true, enabled: saysWhat) }
            if isHidden {
                model.isExpanding =
                    state.capabilities.has(.expandDetails)
                    && now.timeIntervalSince(shown.firstSeenAt) < Self.expandingLimit
                if !model.isExpanding {
                    model.note = "The details can’t be shown, so the exact action is unknown. Deny here, or review in \(app)."
                    model.buttons.append(openBelow())
                }
            } else if !saysWhat || pressed == nil && Self.hasButtonsOff(card) {
                model.note =
                    saysWhat
                    ? Self.buttonsOffNote(agent)
                    : "The request doesn’t show what it allows, so it can’t be allowed here."
                model.buttons.append(openBelow())
            }
            (model.hint, model.hintIsWarning) = urgency(shown)
        }
        if isNew, model.note.isEmpty { model.note = "Treated as a new request." }
        if let pressed {
            model.hint = "Sending “\(pressed)”…"
            model.hintIsWarning = false
        }
        return model
    }

    /// With much to read the head of the item is out of sight when the buttons are in sight.
    private static func recap(_ model: CardModel, _ agent: AgentIdentity) -> String {
        guard model.details.count > 3 || model.details.reduce(0, { $0 + $1.value.count }) > 200 else { return "" }
        let paths = model.details.filter { $0.kind == .path }.count, count = paths > 0 ? paths : model.details.count
        return
            "\(agent.name): \(model.title.isEmpty ? model.kind : model.title), \(count) \(paths > 0 ? "path" : "line")\(count == 1 ? "" : "s")"
    }

    /// The backend switches buttons off when it cannot tie the text to the card, could not read all of it,
    /// or cannot tell whether the request was answered before. The card does not say which, so the note fits all.
    private static func hasButtonsOff(_ card: ActionCard) -> Bool { card.options.contains { !$0.isEnabled } }

    private static func buttonsOffNote(_ agent: AgentIdentity) -> String {
        "Some buttons are unavailable. YourTurnBar can’t confirm that this request is still open or shown in full. Review in \(agent.vendorAppName)."
    }

    private static func lines(_ details: CardDetails) -> [CardDetail] {
        if case .shown(let lines) = details { return lines }
        return []
    }

    /// Options keep the vendor's words. Permissions get ours, so that they read the same for every agent.
    static func label(_ option: CardOption) -> String {
        switch option.role {
        case .choice: return option.label
        case .approve: return "Allow Once"
        case .deny: return "Deny"
        case .approveAlways: return "Always Allow…"
        case .retry: return "Retry"
        }
    }

    private func answerLabel(_ record: AnsweredCard, _ card: ActionCard) -> String? {
        switch record.role {
        case nil: return nil
        case .approve?: return "Allow Once"
        case .deny?: return "Deny"
        case .approveAlways?: return "Always Allow"
        case .retry?: return "Retry"
        case .choice?: return card.options.first { $0.id == record.optionID }?.label
        }
    }

    private func verb(_ record: AnsweredCard) -> String {
        switch record.role {
        case .approve?, .approveAlways?: return "allowed"
        case .deny?: return "denied"
        case .choice?, .retry?: return "answered"
        case nil: return "handled"
        }
    }

    /// The age stands at the top of the item, so nothing here runs with the clock while the start is known.
    private func urgency(_ shown: CardState) -> (String, Bool) {
        let age = shown.age(at: now)
        // Present on the very first look: it is at least this old.
        let start = shown.notSeenAt != nil ? "" : age < 10 ? "Age unknown. " : "Age unknown, at least \(Wording.duration(age)). "
        switch shown.urgency(at: now) {
        case .none: return ("", false)
        case .inTime(let left):
            return left < 17
                ? ("Expires soon, about 1 minute after the request", true) : ("Expires about 1 minute after the request", false)
        case .mayBeTooLate: return (start.isEmpty ? "May have expired" : start + "May have expired.", true)
        case .probablyTooLate: return (start + "Probably expired. If allowed, a follow-up message is needed.", true)
        }
    }

    // MARK: Conversation

    /// Older messages stay in the store. The panel is for what is going on now.
    static let messageLimit = 100
    /// From here on the transcript says when it went on.
    static let longPause: TimeInterval = 3600

    func conversation(_ state: AgentState, showsFunctions: Bool) -> ConversationModel {
        let agent = state.identity, isOff = Self.isOff(state)
        let top = showsFunctions ? [] : top(state)
        let bottom = showsFunctions ? [] : unconfirmedDelivery(state) + hanging(state) + bottom(state)
        let short = HeaderStatus(text: status(state), symbol: statusSymbol(state), isWorking: isWorking(state))
        var header = showsFunctions ? short : pageStatus(state, hasBusyStrip: (top + bottom).contains(where: \.isBusy))
        // An open item can be so long that the strips below it are out of sight. Then only this says why nothing can be sent.
        // The strip of a call stands above the item.
        if !state.cards.isEmpty, !bottom.isEmpty, short.text.hasSuffix(header.text) {
            if case .inCall = state.activity {} else { header = short }
        }
        let current = header.text
        let read = state.lastReadAt.map { Wording.ago($0, now: now, inSentence: true) }
        let subtitle: String
        if isOff {
            subtitle = "Can’t read" + (read.map { " · Last read " + $0 } ?? "")
        } else {
            subtitle = !current.isEmpty ? current : read.map { "Updated " + $0 } ?? ""
        }
        var model = ConversationModel(
            agent: agent, isOff: isOff, isMenuOnly: Self.isMenuOnly(state), subtitle: subtitle, statusSymbol: header.symbol,
            isWorking: header.isWorking, showsFunctions: showsFunctions,
            back: PanelButton(id: "back", title: "Back", action: .back),
            more: PanelButton(id: "more", title: showsFunctions ? "Back to Conversation" : "Actions", action: .toggleFunctions))
        if showsFunctions {
            model.functions = functions(state)
            return model
        }
        model.top = top
        let question = state.attention.first { $0.kind == .question }?.itemID
        model.messages = state.items.suffix(Self.messageLimit).map { item in
            let shown = messagePresentation(item, agent: state.id)
            return MessageModel(
                id: item.id, author: item.author, text: shown.text, layout: shown.layout, seenAt: item.seenAt,
                isTimeKnown: item.isTimeKnown,
                delivery: delivery(item, state), isOpenQuestion: item.id == question)
        }
        for index in model.messages.indices.dropFirst() {
            let last = model.messages[index - 1], next = model.messages[index]
            guard last.isTimeKnown, next.isTimeKnown else { continue }
            let isLong = next.seenAt.timeIntervalSince(last.seenAt) >= Self.longPause
            if isLong || !Calendar.current.isDate(last.seenAt, inSameDayAs: next.seenAt) {
                model.messages[index].pause = Wording.pause(next.seenAt, now: now)
            }
        }
        if state.items.isEmpty, !isOff, !Self.isMenuOnly(state) {
            let willShow = state.capabilities.has(.readMessages) && !hasUnreadableNews(state)
            model.emptyText = state.link == .connecting ? "Reading…" : Self.noRecord + (willShow ? ". New messages appear here." : "")
        }
        let recentDuetCode = state.id == .duet ? Self.removeRepeatedDuetCode(from: &model.messages) : []
        let shownDuetBlocks: Set<MessageBlock> =
            state.id == .duet
            ? Set(model.messages.lazy.filter { $0.author == .agent }.flatMap { $0.layout?.blocks ?? [] }) : []
        model.cards = state.cards.compactMap { entry in
            guard isWorthShowing(entry, state) else { return nil }
            var shown = entry
            if state.id == .duet, entry.card.kind == .reference, let layout = entry.card.bodyLayout {
                if entry.id.hasPrefix("duet-transcript-links.") {
                    let remaining = layout.blocks.filter { !shownDuetBlocks.contains($0) }
                    guard !remaining.isEmpty else { return nil }
                    let links = MessageLayout(remaining)
                    shown.card.bodyLayout = links
                    shown.card.body = links.copyText
                } else if layout.blocks.count == 1, let block = layout.blocks.first,
                    let code = Self.duetCodeKey(block), recentDuetCode.contains(code)
                {
                    return nil
                }
            }
            var rendered = card(shown, state, id: "card." + entry.id, isHome: false)
            rendered.isReference = entry.card.kind == .reference
            return rendered
        }
        model.bottom = bottom
        model.input = input(state)
        return model
    }

    private static func duetCodeKey(_ block: MessageBlock) -> String? {
        guard case .code(let code, _) = block else { return nil }
        return code.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
    }

    /// When Duet scrolls, a continuation can be redrawn with the same code under a different row.
    /// Keep the rest of each row and preserve identical code in separate turns.
    private static func removeRepeatedDuetCode(from messages: inout [MessageModel]) -> Set<String> {
        var seen: Set<String> = []
        for index in messages.indices {
            let message = messages[index]
            if message.author != .agent || !message.pause.isEmpty { seen.removeAll() }
            guard message.author == .agent, let layout = message.layout else { continue }
            let blocks = layout.blocks.filter { block in
                guard let key = duetCodeKey(block) else { return true }
                return !seen.contains(key)
            }
            if blocks.count != layout.blocks.count {
                messages[index].layout = blocks.isEmpty ? nil : MessageLayout(blocks, source: layout.source)
            }
            seen.formUnion(layout.blocks.compactMap(duetCodeKey))
        }
        return seen
    }

    /// An answered card is only interesting until the agent has gone on.
    private func isWorthShowing(_ shown: CardState, _ state: AgentState) -> Bool {
        guard case .answered(let record) = shown.progress else { return true }
        return record.role != nil && !state.items.contains { $0.author != .user && $0.seenAt > record.answeredAt }
    }

    private func openVendor(_ state: AgentState, _ key: String) -> PanelButton {
        PanelButton(id: key + "/open", title: "Open \(state.identity.vendorAppName)", action: .openVendor(state.id))
    }

    private func function(_ id: VendorFunctionID, _ state: AgentState) -> VendorFunction? {
        state.functions.first { function in
            if case .unavailable = function.availability { return false }
            return function.id == id
        }
    }

    private func top(_ state: AgentState) -> [BannerModel] {
        var result: [BannerModel] = []
        let isBusy = isBusy(state)
        func run(_ id: VendorFunctionID, _ title: String, value: String? = nil) -> [PanelButton] {
            guard let function = function(id, state) else { return [] }
            let effect = Wording.sideEffect(of: function, state.identity)
            return [
                PanelButton(
                    id: "call/" + id.rawValue, title: title, action: .perform(state.id, function, value: value),
                    isEnabled: id == .endCall || !isBusy && !(memory.isKeyboardAway && function.sideEffect.kind == .flash),
                    help: effect.isEmpty ? nil : effect)
            ]
        }
        switch state.activity {
        case .inCall(let since, let muted):
            let mute = run(.toggleMute, muted == true ? "Unmute" : "Mute", value: muted.map { String(!$0) })
            result.append(
                BannerModel(
                    id: "call", symbol: muted == true ? "mic.slash" : "phone",
                    text: "In call \(Wording.clock(now.timeIntervalSince(since)))" + (muted == true ? " · Muted" : ""),
                    isFlat: true, buttons: mute + run(.endCall, "End Call")))
        case .dictating(let since):
            result.append(
                BannerModel(
                    id: "call", symbol: "mic", text: "\(state.identity.name) is dictating \(Wording.clock(now.timeIntervalSince(since)))",
                    isFlat: true, buttons: run(.stopVendorDictation, "Stop Dictation")))
        case .stuck(let since):
            result.append(
                BannerModel(
                    id: "stuck", symbol: "hourglass",
                    text: "Working for \(Wording.duration(now.timeIntervalSince(since))), longer than usual.",
                    isWarning: true, buttons: [openVendor(state, "stuck")]))
        default: break
        }
        if let problem = link(state) { result.append(problem) }
        result += storage([state], isHome: false)
        if hasUnreadableNews(state), !Self.isOff(state) {
            let app = state.identity.vendorAppName
            // Through the backend's own function if it has one: it then knows that the user has looked.
            result.append(
                BannerModel(
                    id: "news", symbol: "circle.dotted", title: "Unread message not readable",
                    text: "\(state.identity.name) shows an unread message, possibly a new reply.", isWarning: true,
                    buttons: [
                        PanelButton(id: "news/open", title: "Open \(app)", action: .handOff(state.id, .openVendor), isEnabled: !isBusy)
                    ],
                    hint: openingWait(state)))
        }
        return result
    }

    private func link(_ state: AgentState) -> BannerModel? {
        if Self.isMenuOnly(state) {
            return BannerModel(
                id: "link", title: "Menu functions only",
                text: Self.isDuetWaiting(state)
                    ? "Menu actions are available. Messages can’t be read."
                    : "Menu actions are available. Messages can’t be read, so open items are unknown.",
                buttons: [PanelButton(id: "link/more", title: "Show Actions", action: .toggleFunctions), openVendor(state, "link")])
        }
        guard let reason = state.link.problem else { return nil }
        let isOff = Self.isOff(state)
        // The message about preparing says it already.
        if !isOff, reason == .needsWarmUp { return nil }
        let words = Wording.problem(reason, state.identity, conversationName: state.conversationName)
        var buttons: [PanelButton] = []
        if reason == .needsWarmUp, state.id == .gemini { return geminiPage(state, words) }
        if reason == .noPermission {
            buttons.append(PanelButton(id: "link/permission", title: "Open System Settings", action: .requestAccessibility))
        }
        if reason == .needsWarmUp {
            buttons.append(
                PanelButton(
                    id: "link/prepare", title: "Prepare Now", action: .prepare(state.id),
                    isEnabled: !memory.isKeyboardAway && !isBusy(state)))
        }
        let needsDuetWindow = state.id == .duet && (reason == .duetChannelUnavailable || reason == .notRunning)
        if words.offersRetry || needsDuetWindow {
            buttons.append(
                PanelButton(
                    id: "link/refresh", title: needsDuetWindow ? "Reconnect" : "Refresh",
                    action: .refresh(state.id), isEnabled: !isBusy(state)))
        }
        if words.offersVendor { buttons.append(openVendor(state, "link")) }
        let stored = (isOff || needsDuetWindow) && !state.items.isEmpty ? " " + Self.showsStored : ""
        // These words say already that it is only a part.
        let saysPart = reason == .interfaceChanged(code: "duet-message-rows")
        return BannerModel(
            id: "link", symbol: reason == .paused ? "pause.circle" : isOff ? "eye.slash" : nil,
            title: isOff || saysPart ? words.title : "Only part could be read. " + words.title, text: words.text + stored,
            isWarning: true, buttons: buttons)
    }

    private static let showsStored = "Showing stored messages."

    /// Preparing is routine as long as it runs by itself. It is a warning once the user has to do it.
    private static func needsHand(_ state: AgentState) -> Bool {
        switch state.preparation {
        case .running, .waitingForQuietMoment: return false
        case .waiting(let reason): return reason == .unknownDraft
        case .none, .failed: return true
        }
    }
    private static func preparationSymbol(_ state: AgentState) -> String {
        needsHand(state) ? "exclamationmark.triangle" : "circle.dotted"
    }

    /// Gemini shows another page or none, so nothing can be read or sent. Here is also the only place that says how preparing went.
    private func geminiPage(_ state: AgentState, _ words: Wording.Problem) -> BannerModel {
        var banner = BannerModel(
            id: "link", symbol: Self.preparationSymbol(state), title: words.title, text: words.text,
            isWarning: Self.needsHand(state), hint: Wording.preparing(state.identity))
        let prepare = PanelButton(
            id: "link/prepare", title: "Prepare Now", action: .prepare(state.id), isEnabled: !memory.isKeyboardAway && !isBusy(state))
        banner.buttons = [prepare, openVendor(state, "link")]
        if state.blockers.contains(.vendorWindowOnScreen) {
            (banner.symbol, banner.isWarning) = (nil, true)
            // Never by itself while the window is open. Only this press does it, and the window stays open.
            banner.text = "The Gemini window shows another chat."
            banner.buttons = [
                PanelButton(
                    id: "link/prepare", title: "Switch to Agent Page", action: .prepare(state.id),
                    isEnabled: !memory.isKeyboardAway && !isBusy(state)), openVendor(state, "link"),
            ]
            banner.hint = "Gemini comes to the front and its window stays open."
            switch state.preparation {
            case .running: (banner.isBusy, banner.isWarning, banner.hint) = (true, false, "Switching…")
            case .failed(let failure): banner.text = "Switching failed. \(Wording.failure(failure, state.identity))"
            case .waitingForQuietMoment, .waiting, .none: break
            }
        } else if state.blockers.contains(.foreignDraft) {
            (banner.symbol, banner.isWarning) = (nil, true)
            banner.text =
                "Another Gemini chat has unsent text or attachments, so YourTurnBar left it unchanged. Switch to the Agent page to continue."
            banner.buttons = [openVendor(state, "link")]
            banner.hint = ""
        } else {
            switch state.preparation {
            case .running: (banner.isBusy, banner.hint) = (true, Wording.isPreparing(state.identity))
            case .failed(let failure): banner.text = "Preparation failed. \(Wording.failure(failure, state.identity))"
            case .waitingForQuietMoment: banner.text += " " + Wording.startsByItself
            case .waiting, .none: banner.text = Self.joined(banner.text, openingWait(state))
            }
        }
        if !state.items.isEmpty { banner.text += " " + Self.showsStored }
        return banner
    }

    /// Whole sentences with one space between them.
    private static func joined(_ sentences: String...) -> String { sentences.filter { !$0.isEmpty }.joined(separator: " ") }

    private func bottom(_ state: AgentState) -> [BannerModel] {
        guard !Self.isOff(state) else {
            // Text that waits must stay reachable even while nothing can be read.
            guard case .queued(let message, _) = state.send else { return uncertainSend(state) }
            return [
                BannerModel(
                    id: "queue", symbol: "clock", title: "Queued, not sent", quote: message.text, isWarning: true,
                    buttons: [takeBack(message, state)])
            ]
        }
        let isBusy = isBusy(state)
        switch state.send {
        case .queued(let message, let hold):
            var banner = queue(message, hold, state)
            // Why the button in the field is off. Always there: if it came with the first letter, it would move the buttons.
            banner.hint = Self.joined(banner.hint, "Only one message can be queued.")
            return [banner]
        case .uncertain: return uncertainSend(state)
        case .locked(.awaitingReply(let since)) where state.id == .gemini:
            return [
                BannerModel(
                    id: "locked", symbol: "clock", title: isAnswering(state, since),
                    text: "A message sent now may be lost, so new messages are queued until Gemini finishes.")
            ]
        case .locked(.awaitingReply) where Self.showsPopUp(state):
            return [
                BannerModel(
                    id: "locked", symbol: "clock", title: "\(state.identity.name)’s pop-up is open",
                    text: "New messages are queued until it closes.")
            ]
        case .locked(.awaitingReply):
            return [
                BannerModel(
                    id: "locked", symbol: "clock", title: "Awaiting reply",
                    text: "New messages are queued until \(state.identity.name) replies.")
            ]
        case .locked(.needsWarmUp):
            if state.preparation == .running {
                return [BannerModel(id: "prepare", title: "Preparing…", text: Wording.isPreparing(state.identity), isBusy: true)]
            }
            var banner = BannerModel(
                id: "prepare", symbol: Self.preparationSymbol(state), title: "Preparation required before sending",
                text: Wording.opening(state.identity) + " Messages written now are queued.",
                isWarning: Self.needsHand(state), hint: Wording.preparing(state.identity))
            banner.buttons = [
                PanelButton(
                    id: "prepare/now", title: "Prepare Now", action: .prepare(state.id), isEnabled: !memory.isKeyboardAway && !isBusy)
            ]
            if case .failed(let failure) = state.preparation {
                banner.title = "Preparation failed"
                banner.text = Wording.failure(failure, state.identity)
                banner.buttons.append(openVendor(state, "prepare"))
            }
            if state.preparation == .waitingForQuietMoment { banner.text = Self.joined(banner.text, Wording.startsByItself) }
            banner.text = Self.joined(banner.text, openingWait(state))
            return [banner]
        case .locked(.asleep):
            // The message about the hanging one says it already.
            return isHanging(state)
                ? []
                : [
                    wake(
                        "\(state.identity.name) is idle",
                        "New messages are queued and sent after reconnecting.", state)
                ]
        case .locked(.wakingUp):
            if isSlowToWake(state) {
                return [
                    BannerModel(
                        id: "prepare", title: "\(state.identity.name) is not connecting",
                        text: "This may be a network problem. New messages are queued and sent once connected.", isWarning: true,
                        buttons: [openVendor(state, "prepare")])
                ]
            }
            return [BannerModel(id: "prepare", title: "Reconnecting", text: "New messages are sent in a few seconds.", isBusy: true)]
        case .locked(.blocked(let blocker)): return [blocked(blocker, state)]
        case .ready, .sending, .unavailable: return []
        }
    }

    /// The one message that waits: what for, the whole text, and the ways on.
    private func queue(_ message: OutgoingMessage, _ hold: QueueHold, _ state: AgentState) -> BannerModel {
        let name = state.identity.name, isBusy = isBusy(state)
        let duet = state.id == .duet
        var banner = BannerModel(id: "queue", symbol: "clock", quote: message.text)
        var send = PanelButton(
            id: "queue/send", title: "Send Now", action: .sendQueued(state.id, message, flash: !duet),
            isEnabled: !isBusy && !memory.isKeyboardAway)
        /// Sends although it may get lost or be taken for the answer.
        func anyway() {
            send.title = "Send Anyway"
            send.action = .sendQueued(state.id, message, flash: false)
        }
        banner.hint = duet || state.id == .gemini ? "" : "Sending now shows \(Wording.surface(state.identity)) for about 0.1 s."
        switch hold {
        case .waitingForReply, .waitingForWarmUp, .replyNotReadable, .awaitingConfirmation:
            if state.isAsleep, hold == .waitingForWarmUp { return asleepQueue(message, state) }
            if isSlowToWake(state), hold == .waitingForWarmUp {
                return BannerModel(
                    id: "queue", title: "Sends once \(name) connects", quote: message.text,
                    text: "\(name) is not connecting. This may be a network problem.", isWarning: true,
                    buttons: [openVendor(state, "queue"), takeBack(message, state)])
            }
            if state.isWakingUp, hold == .waitingForWarmUp {
                return BannerModel(
                    id: "queue", title: "Reconnecting. Sends in a few seconds", quote: message.text, isBusy: true,
                    buttons: [takeBack(message, state)])
            }
            if state.blockers.contains(.foreignDraft) {
                banner.symbol = nil
                banner.isWarning = true
                banner.title = "Not sent: \(state.identity.vendorAppName) has unsent text"
                banner.text = "That text was not written here and stays unchanged."
                // Nothing here sends it now.
                banner.hint = ""
                banner.buttons = [openVendor(state, "queue"), takeBack(message, state)]
                return banner
            }
            if case .pending? = Self.lastOwn(state)?.vendorDelivery {
                banner.title = "Sends after the previous message is delivered"
                // This way of sending shows nothing.
                banner.hint = ""
                anyway()
                banner.buttons = [send, takeBack(message, state)]
                return banner
            }
        case .agentAskedMeanwhile, .failed: break
        }
        switch hold {
        // With a message waiting nobody says whether it is the pop-up or the panel. Both are windows.
        case .waitingForReply where duet:
            banner.title = "Draft queued while Duet replies"
            banner.text = "Review the reply before sending."
            banner.buttons = [takeBack(message, state)]
            return banner
        case .waitingForReply: banner.title = Self.showsPopUp(state) ? "Sends when \(name)’s window closes" : "Sends when \(name) replies"
        case .awaitingConfirmation:
            banner.title = "Draft ready for review"
            banner.text = "Read Duet’s reply, then choose Send."
            send.title = "Send"
        case .waitingForWarmUp:
            banner.title = "Sends once \(name) is prepared"
            banner.hint = Wording.preparing(state.identity)
        case .agentAskedMeanwhile:
            (banner.symbol, banner.isWarning) = (nil, true)
            banner.title = "Not sent: \(name) asked another question"
            banner.hint = ""
            if duet {
                banner.text = "The draft is preserved. Answer Duet’s question before sending it."
                banner.buttons = [openVendor(state, "queue"), takeBack(message, state)]
                return banner
            }
            anyway()
        // Before `.failed`, of which it is one.
        case .replyNotReadable:
            (banner.symbol, banner.isWarning) = (nil, true)
            banner.title = "Not sent: the reply can’t be read"
            banner.text = "\(name) may have asked a question."
            banner.hint = ""
            if duet {
                banner.buttons = [openVendor(state, "queue"), takeBack(message, state)]
                return banner
            }
            anyway()
        case .failed(let failure):
            (banner.symbol, banner.isWarning) = (nil, true)
            banner.title = "Not sent"
            banner.text = Wording.failure(failure, state.identity)
            send.title = "Send Again"
            if state.isAsleep { banner.hint = Wording.waking }
        }
        if let since = Self.busySince(state) {
            switch hold {
            // It may be busy for hours. The queue must not look forgotten.
            case .waitingForReply, .waitingForWarmUp:
                banner.title = "Sends when \(name) finishes"
                banner.text = isAnswering(state, since) + "."
                banner.hint = Wording.sendingWhileBusy
            // Without this permission the backend refuses while it is busy.
            default:
                if duet {
                    send.isEnabled = false
                    banner.hint = "Duet is still replying."
                } else {
                    send.action = .sendQueued(state.id, message, flash: true)
                    banner.hint = "\(name) is busy. " + Wording.sendingWhileBusy
                }
            }
        }
        // Sending now still opens it.
        if send.action == .sendQueued(state.id, message, flash: true) { banner.hint = Self.joined(openingWait(state), banner.hint) }
        if state.preparation == .running {
            banner.isBusy = true
            banner.hint = Self.sleeps(state) ? Wording.isWaking : "Preparing… " + Wording.isPreparing(state.identity)
        }
        banner.buttons = [send, takeBack(message, state)]
        if case .failed(let failure) = state.preparation, send.action == .sendQueued(state.id, message, flash: true) {
            if hold == .waitingForWarmUp {
                (banner.symbol, banner.isWarning) = (nil, true)
                banner.title = "Preparation failed"
                banner.text =
                    Wording.failure(failure, state.identity)
                    + " The message is not sent yet. It is sent automatically once \(name) is prepared."
            }
            // Sending now prepares first.
            banner.hint = Wording.preparing(state.identity)
            banner.buttons.insert(openVendor(state, "queue"), at: 1)
        }
        return banner
    }

    /// Normal answers begin after 3 to 10 s. After a minute the user should see that it has not been forgotten.
    private func isAnswering(_ state: AgentState, _ since: Date) -> String {
        let time = now.timeIntervalSince(since)
        return time < 60 ? "\(state.identity.name) is replying" : "\(state.identity.name) has been working for \(Wording.duration(time))"
    }

    /// Muse sleeps, or its connection hangs. `text`: what that means for the user.
    private func wake(_ title: String, _ text: String, _ state: AgentState, id: String = "prepare", unsent: String = "") -> BannerModel {
        var banner = BannerModel(
            id: id, symbol: "bolt.horizontal", title: title, text: text, buttons: [wakeButton(id, state)], hint: Wording.waking)
        switch state.preparation {
        case .running:
            banner.isBusy = true
            banner.hint = Wording.isWaking
        // Another notice says that text in Muse is in the way. That is not a failed connection.
        case .failed where state.blockers.contains(.foreignDraft): break
        case .failed(let failure):
            banner.symbol = nil
            banner.title = "Reconnect failed"
            banner.text = Self.joined(Wording.failure(failure, state.identity), unsent)
            banner.isWarning = true
            banner.buttons.append(openVendor(state, id))
        case .waitingForQuietMoment: banner.hint = Self.joined(Wording.wakesByItself, Wording.waking)
        case .waiting(let reason): banner.hint = Wording.wait(reason, state.identity)
        case .none: break
        }
        return banner
    }

    private func wakeButton(_ id: String, _ state: AgentState) -> PanelButton {
        PanelButton(id: id + "/now", title: "Reconnect", action: .prepare(state.id), isEnabled: !memory.isKeyboardAway && !isBusy(state))
    }

    private func asleepQueue(_ message: OutgoingMessage, _ state: AgentState) -> BannerModel {
        var banner = wake("Sends once \(state.identity.name) reconnects", "", state, id: "queue", unsent: "The message was not sent.")
        banner.quote = message.text
        if banner.isWarning {
            // A way on without waking, for example if the status was misread.
            banner.buttons.insert(
                PanelButton(
                    id: "queue/asleep", title: "Send Anyway", action: .sendQueuedAsleep(state.id, message),
                    isEnabled: !isBusy(state) && !memory.isKeyboardAway), at: 1)
            banner.hint = "If sent now, the message may not be delivered until Muse reconnects."
        } else {
            banner.symbol = "clock"
        }
        banner.buttons.append(takeBack(message, state))
        return banner
    }

    /// Sent, but not delivered. It goes on by itself once Muse is awake, so it is never sent again.
    private func hanging(_ state: AgentState) -> [BannerModel] {
        guard isHanging(state) else { return [] }
        let isQueued: Bool
        if case .queued(_, .waitingForWarmUp) = state.send { isQueued = true } else { isQueued = false }
        var banner = wake(
            "Previous message not delivered yet",
            state.isAsleep
                ? "Delivery continues after reconnecting. YourTurnBar won’t resend it."
                : "\(state.identity.name) may be disconnected. Reconnecting may help. YourTurnBar won’t resend it.",
            state, id: "hanging", unsent: "The previous message is not delivered yet.")
        banner.symbol = nil
        banner.isWarning = true
        // One button for both.
        if isQueued, state.isAsleep {
            (banner.title, banner.text, banner.buttons, banner.hint, banner.isBusy) = (
                "Previous message not delivered yet", "YourTurnBar won’t resend it.", [], "", false
            )
        }
        return [banner]
    }

    private func takeBack(_ message: OutgoingMessage, _ state: AgentState) -> PanelButton {
        PanelButton(
            id: "queue/back", title: "Edit", action: .takeBackQueued(state.id, message), isEnabled: !isBusy(state), style: .quiet,
            help: "Removes the message from the queue and returns it to the field.")
    }

    private func uncertainSend(_ state: AgentState) -> [BannerModel] {
        guard case .uncertain(let message) = state.send else { return [] }
        let app = state.identity.vendorAppName
        return [
            BannerModel(
                id: "uncertain", symbol: Self.unconfirmedKind.0, title: "The last message may have been sent",
                quote: Self.lastOwn(state)?.text == message.text ? "" : message.text,
                text: "YourTurnBar won’t resend it. Check in \(app).", isWarning: true,
                buttons: [
                    PanelButton(id: "uncertain/sent", title: "Mark as Sent", action: .resolve(state.id, message, .wasSent)),
                    PanelButton(
                        id: "uncertain/unsent", title: "Mark as Not Sent", action: .resolve(state.id, message, .wasNotSent),
                        help: "Returns the text to the field."),
                    PanelButton(id: "uncertain/open", title: "Open \(app)", action: .openVendor(state.id), style: .link, startsLine: true),
                ])
        ]
    }

    /// A "Try again" card says the same and has the vendor's button.
    private func unconfirmedDelivery(_ state: AgentState) -> [BannerModel] {
        guard let item = Self.unconfirmed(state), !state.cards.contains(where: { $0.card.kind == .retry }) else { return [] }
        return [
            BannerModel(
                id: "delivery", symbol: Self.unconfirmedKind.0, title: Self.notConfirmed(state.identity), text: Self.mayHaveArrived,
                isWarning: true,
                buttons: [
                    PanelButton(id: "delivery/open", title: "Open \(state.identity.vendorAppName)", action: .openVendor(state.id)),
                    dismiss("delivery/settle", .settleItem(state.id, item.id), state.identity),
                ])
        ]
    }

    private func blocked(_ blocker: Blocker, _ state: AgentState) -> BannerModel {
        let app = state.identity.vendorAppName
        var banner = BannerModel(id: "blocked", isWarning: true, buttons: [openVendor(state, "blocked")])
        switch blocker {
        case .dialog(let title):
            banner.title = title.isEmpty ? "A dialog is open in \(app)" : "Dialog “\(title)” is open in \(app)"
            banner.text = "Close the dialog to send messages."
            if let close = function(.closeVendorDialog, state) {
                banner.buttons.insert(
                    PanelButton(
                        id: "blocked/close", title: "Close Dialog", action: .perform(state.id, close, value: nil),
                        isEnabled: !isBusy(state) && !memory.isKeyboardAway), at: 0)
                banner.hint = "Closing it from here shows \(app) for about 0.5 s."
            }
        case .vendorWindowOnScreen:
            banner.title = "The \(app) window is open"
            banner.text = "Close the window to send messages from here."
        case .foreignDraft:
            banner.title = state.id == .gemini ? "Gemini has unsent text or attachments" : "\(app) has unsent text"
            banner.text = "Not written here, so it stays unchanged. Send or remove it in \(app) to continue."
        }
        return banner
    }

    private static func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Without a way to send there is no field, unless that would take something away from the user:
    /// text, the keyboard, or the field for the moment of one bad reading.
    private func keepsInput(_ state: AgentState) -> Bool {
        if memory.typing == state.id || memory.drafts[state.id]?.isEmpty == false { return true }
        switch state.link {
        case .partial: return !Self.isMenuOnly(state)
        case .unreadable(.timedOut), .unreadable(.stale):
            return state.lastReadAt.map { now.timeIntervalSince($0) < Self.outageLimit } ?? false
        default: return false
        }
    }
    /// A longer outage is not just a hiccup.
    static let outageLimit: TimeInterval = 30

    private func input(_ state: AgentState) -> InputModel? {
        let isOff = Self.isOff(state)
        if isOff || state.send == .unavailable, !keepsInput(state) { return nil }
        // The keyboard goes away for all of them, no matter which agent needed it.
        let isBusy = isBusy(state) || memory.isKeyboardAway
        var title = "Send", canSend = false
        var isEditable = !isBusy || memory.refreshing.contains(state.id) && !memory.isKeyboardAway && state.preparation != .running
        switch state.send {
        case .unavailable: break
        case .ready: canSend = true
        case .sending:
            title = "Sending…"
            isEditable = false
        case .queued: title = "Queue"
        case .uncertain, .locked(.blocked): break
        case .locked(.awaitingReply), .locked(.needsWarmUp), .locked(.asleep), .locked(.wakingUp):
            title = "Queue"
            canSend = true
        }
        let isEmpty = Self.isBlank(memory.drafts[state.id] ?? "")
        var input = InputModel(
            placeholder: Self.placeholder(state), isEditable: isEditable,
            send: PanelButton(
                id: "send", title: title, action: .send(state.id), isEnabled: canSend && !isOff && !isBusy && !isEmpty, style: .prominent))
        if isOff || state.send == .unavailable { input.send.help = "Sending is not available now. The text is kept." }
        input.isDictating = memory.dictating == state.id
        if memory.offersDictation {
            input.dictation = PanelButton(
                id: "dictate", title: input.isDictating ? "Stop Dictation" : "Start Dictation", action: .toggleDictation(state.id),
                isEnabled: isEditable)
        }
        return input
    }

    /// The channel goes along as long as it fits on one line.
    static func placeholder(_ state: AgentState) -> String {
        let name = state.identity.name
        guard let conversation = state.conversationName else { return "Message \(name)" }
        let whole = "Message \(name) in \(conversation)", limit = 40
        if whole.count <= limit { return whole }
        let short = "Message \(conversation)"
        return short.count <= limit ? short : short.prefix(limit - 1) + "…"
    }

    // MARK: Functions

    func functions(_ state: AgentState) -> [FunctionGroupModel] {
        let isMirror: (VendorFunction) -> Bool = { $0.id.rawValue.hasPrefix("menu.") }
        var groups = FunctionGroup.allCases.map { group in
            FunctionGroupModel(
                id: group.rawValue, title: Wording.group(group),
                rows: state.functions.filter { $0.group == group && !isMirror($0) }.map { function($0, state) })
        }
        // Mirrored rows keep the vendor's order.
        groups.append(
            FunctionGroupModel(
                id: "menu", title: "Duet menu",
                rows: state.functions.filter(isMirror).map { function($0, state) }))
        if state.id == .duet {
            groups[groups.count - 1].rows.append(
                FunctionModel(
                    id: "fn:icon", title: "These actions need Duet’s menu bar icon",
                    effect:
                        "If the icon is hidden and Duet restarts, the menu may not be readable. The conversation uses a background window of the selected channel.",
                    isVerified: true))
        }
        return groups.filter { !$0.rows.isEmpty }
    }

    private func function(_ function: VendorFunction, _ state: AgentState) -> FunctionModel {
        let id = "fn:" + function.id.rawValue
        var model = FunctionModel(
            id: id, title: function.title, effect: Wording.sideEffect(of: function, state.identity),
            isVerified: function.isVerified)
        let isEnabled = isUsable(function, state)
        // While our own action runs everything is off for a moment. That is no reason to change the words.
        if !isEnabled, !Self.isOff(state), !isBusy(state), !memory.isKeyboardAway, case .available = function.availability {
            model.effect = Wording.notNow
        }
        switch function.control {
        case .label:
            model.effect = ""
            model.isVerified = true
            return model
        case .choice(let current, let values):
            model.chosen = current
            model.choices = values.map { value in
                PanelButton(
                    id: id + "/" + value, title: Wording.choice(value), action: .perform(state.id, function, value: value),
                    isEnabled: isEnabled)
            }
            return model
        case .toggle(var isOn):
            if function.id == .toggleMute, case .inCall(_, let muted) = state.activity { isOn = muted }
            model.isSwitch = true
            model.state = isOn.map { $0 ? "On" : "Off" } ?? ""
            model.button = PanelButton(
                id: id, title: function.title,
                action: .perform(state.id, function, value: isOn.map { String(!$0) }), isEnabled: isEnabled)
        case .button:
            model.button = PanelButton(
                id: id, title: function.title, action: .perform(state.id, function, value: nil), isEnabled: isEnabled)
        }
        if memory.armed?.agent == state.id, memory.armed?.function == function {
            model.isArmed = true
            model.title = "Click Again to " + function.title.replacingOccurrences(of: "…", with: "")
            model.button?.title = model.title
        }
        return model
    }

    private func isUsable(_ function: VendorFunction, _ state: AgentState) -> Bool {
        if case .unavailable = function.availability { return false }
        // The backend lets it wait for its turn.
        if function.id != .endCall, isBusy(state) || memory.isKeyboardAway && function.sideEffect.kind == .flash { return false }
        switch function.id {
        case .openVendor, .restoreVendorIcon: return true
        default: break
        }
        // The menu commands of Gemini work without its Agent page.
        if Self.isOff(state), !(state.id == .gemini && state.link.problem == .needsWarmUp) { return false }
        let inCall: Bool?
        switch state.activity {
        case .inCall: inCall = true
        case .unknown: inCall = nil
        default: inCall = false
        }
        switch function.id {
        case .startCall: return inCall != true
        case .endCall, .toggleMute, .toggleCallTranscript: return inCall != false
        // Whatever else can be switched during a call, for example speaker and captions.
        case _ where function.group == .call && function.control != .button: return inCall != false
        case .closeVendorDialog: return state.blockedSince != nil
        default: return true
        }
    }
}

import AgentCore
import Foundation
import Observation

/// What the panel needs from the app around it. The YourTurnBar target supplies it.
@MainActor
public struct PanelHost {
    public var closePanel: () -> Void
    public var openSettings: () -> Void
    public var requestAccessibility: () -> Void
    /// Starts or shows the vendor app because the user asked for it.
    public var openVendorApp: (AgentID) -> Void
    public var quit: () -> Void
    /// The answer to `PanelModel.notificationOffer`: true = let the system ask, false = switch them off.
    public var answerNotificationOffer: (Bool) -> Void
    /// The user has read `PanelModel.iconNotice`.
    public var dismissIconNotice: () -> Void
    /// nil while our own speech-to-text is switched off. Then there is no microphone button.
    public var dictation: (any DictationSource)?
    public var loadDuetChannels: (() async -> [DuetChannel])?
    public var selectDuetChannel: ((DuetChannel) async -> AgentFailure?)?

    public init(
        closePanel: @escaping () -> Void = {}, openSettings: @escaping () -> Void = {},
        requestAccessibility: @escaping () -> Void = {}, openVendorApp: @escaping (AgentID) -> Void = { _ in },
        quit: @escaping () -> Void = {}, answerNotificationOffer: @escaping (Bool) -> Void = { _ in },
        dismissIconNotice: @escaping () -> Void = {},
        dictation: (any DictationSource)? = nil,
        loadDuetChannels: (() async -> [DuetChannel])? = nil,
        selectDuetChannel: ((DuetChannel) async -> AgentFailure?)? = nil
    ) {
        self.closePanel = closePanel
        self.openSettings = openSettings
        self.requestAccessibility = requestAccessibility
        self.openVendorApp = openVendorApp
        self.quit = quit
        self.answerNotificationOffer = answerNotificationOffer
        self.dismissIconNotice = dismissIconNotice
        self.dictation = dictation
        self.loadDuetChannels = loadDuetChannels
        self.selectDuetChannel = selectDuetChannel
    }
}

/// Our own speech-to-text (optional). Yields the whole text so far. Never sends anything.
@MainActor
public protocol DictationSource: AnyObject {
    var isRunning: Bool { get }
    func start(locale: String) -> AsyncThrowingStream<String, Error>
    func stop()
}

/// State of our own menu bar icon. Differs by shape, not only by colour.
public enum IconState: Hashable, Sendable {
    case quiet
    case news
    case needsUser(count: Int)
    /// At least one agent cannot be read and nobody else waits.
    case cannotRead
}

public enum PanelRoute: Hashable, Sendable {
    case home
    case agent(AgentID)
}

/// All panel state. The shell reads `iconState` and `keepsPanelOpen` and calls the two panel events.
@MainActor
@Observable
public final class PanelModel {
    /// The visible agents, in the order of `agentOrder`.
    public var agents: [AgentState] {
        let shown = hiddenAgents.isEmpty ? states : states.filter { !hiddenAgents.contains($0.id) }
        return agentOrder.isEmpty
            ? shown : agentOrder.compactMap { id in shown.first { $0.id == id } } + shown.filter { !agentOrder.contains($0.id) }
    }
    public var route: PanelRoute = .home {
        didSet { if route != oldValue { routeChanged() } }
    }
    /// Unsent text per agent. Kept in memory only.
    public var drafts: [AgentID: String] = [:]
    public private(set) var duetChannel: DuetChannel?
    private(set) var duetChannelVisit = UUID()
    private(set) var showsDuetChannels = false
    private(set) var loadingDuetChannels = false
    private(set) var switchingDuetChannel = false
    private(set) var duetChannels: [DuetChannel] = []
    private(set) var duetChannelProblem: String?
    private var duetDrafts: [String: String] = [:]
    public var host: PanelHost
    /// Agents that are not named here come after the others.
    public var agentOrder: [AgentID] = [] {
        didSet { if agentOrder != oldValue { contentChanged() } }
    }
    /// Agents that are switched off in the settings, or whose app is not installed. Their sessions, if any, keep running.
    public var hiddenAgents: Set<AgentID> = [] {
        didSet {
            if case .agent(let id) = route, hiddenAgents.contains(id) { route = .home }
            contentChanged()
        }
    }
    /// Agents whose notifications are on while the system has not been asked yet. The home page offers it.
    public var notificationOffer: [AgentIdentity] = [] {
        didSet { if notificationOffer != oldValue { contentChanged() } }
    }
    /// Set while macOS leaves our icon out of the menu bar.
    public var iconNotice: IconNotice? {
        didSet { if iconNotice != oldValue { contentChanged() } }
    }
    /// Language for `PanelHost.dictation`.
    public var dictationLocale = AppSettings().dictationLocale

    /// True while one of our own actions takes keyboard focus away for a moment. The shell must not
    /// close the panel then, and must make it key again afterwards.
    public var keepsPanelOpen: Bool { flashes > 0 || states.contains { $0.preparation == .running } }

    /// Wider than `keepsPanelOpen`: also after the flash, until our window has the keyboard again.
    var isKeyboardAway: Bool { keepsPanelOpen || waitsForKeyboard && !windowIsKey }

    /// Reported by the view for the window it is in.
    func windowKeyChanged(_ isKey: Bool) {
        windowIsKey = isKey
        if isKey, !keepsPanelOpen { waitsForKeyboard = false }
    }

    /// Text that would be gone after quitting: drafts and queued messages.
    public var hasUnsentText: Bool { !agentsWithUnsentText.isEmpty }

    /// Hidden agents too: their text would be gone as well.
    public var agentsWithUnsentText: [AgentIdentity] {
        states.filter {
            if case .queued = $0.send { return true }
            return !Self.isBlank(drafts[$0.id] ?? "")
                || $0.id == .duet && duetDrafts.values.contains { !Self.isBlank($0) }
        }.map(\.identity)
    }

    /// The first sentence of every question before quitting.
    public var unsentTextWarning: String { "Unsent text for \(Wording.list(agentsWithUnsentText)) will be lost." }

    // MARK: Panel state, internal

    private var states: [AgentState]
    private var flashes = 0
    private var briefNotice: Task<Void, Never>?
    /// Agents whose call is being ended by us.
    private var hangingUp: Set<AgentID> = []
    private(set) var isOpen = false
    /// Moves once a second while the panel is open. Everything that shows a time reads this.
    private(set) var clock: Date
    /// One line at the bottom: what the last click did, or why it did nothing.
    private(set) var notice: String?
    /// Something did not happen, or nobody knows. Not only news.
    private(set) var noticeIsWarning = false
    /// The one that says that somebody else's text is in the way. It goes with that text.
    private var draftNotice: String?
    /// "Reconnect failed". Gone as soon as a reading shows that it is connected after all.
    private var wakeNotice: String?
    private(set) var showsFunctions = false
    private(set) var focus: PanelFocus?
    /// What the focused control did when it got the focus. If that changes, the focus is void.
    @ObservationIgnored private var focusedAction: PanelAction?
    private var windowIsKey = true
    /// A flash is over or running, and the window has not been key since.
    private var waitsForKeyboard = false
    /// Grows whenever the keyboard focus has to move, so that views do not steal it at other times.
    private(set) var focusRequest = 0
    private(set) var memory = PanelMemory()
    private var order: [Attention] = []
    var pointerInside = false {
        didSet { if !pointerInside { updateOrder() } }
    }

    @ObservationIgnored private var sessions: [AgentSession]
    @ObservationIgnored private var watchers: [AgentID: Task<Void, Never>] = [:]
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var channelWork: Task<Void, Never>?
    /// Running work that holds text of the user, or may give some back.
    @ObservationIgnored private var textWork: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var layout: [String] = []
    @ObservationIgnored private var layoutChangedAt = Date.distantPast
    @ObservationIgnored private var marks: [AgentID: UnreadMark] = [:]
    /// When the user last read new replies here.
    @ObservationIgnored private var readAt: [AgentID: Date] = [:]
    @ObservationIgnored private var quitArmed = false
    @ObservationIgnored private var dictation: (agent: AgentID, task: Task<Void, Never>, base: String, applied: String)?
    @ObservationIgnored var scrollTranscript: (Int) -> Void = { _ in }
    /// Tests replace it.
    @ObservationIgnored var now: () -> Date = { Date() }

    /// A click this soon after something moved was meant for what was there before.
    static let clickDelay: TimeInterval = 0.6
    private var quitQuestion: String?

    public init(sessions: [AgentSession], host: PanelHost? = nil, duetChannel: DuetChannel? = nil) {
        self.sessions = sessions
        self.host = host ?? PanelHost()
        self.duetChannel = duetChannel
        states = sessions.map(\.current)
        clock = Date()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        for (index, session) in sessions.enumerated() {
            watch(session, at: index)
            Task { await session.start() }
        }
    }

    private func watch(_ session: AgentSession, at index: Int) {
        watchers[session.identity.id]?.cancel()
        watchers[session.identity.id] = Task { [weak self] in
            for await state in session.states() {
                guard let self, !Task.isCancelled, self.sessions[index] === session else { return }
                self.take(state, at: index)
            }
        }
    }

    func toggleDuetChannelPicker() {
        guard !switchingDuetChannel else { return }
        showsDuetChannels.toggle()
        if showsDuetChannels { reloadDuetChannels() }
    }

    func reloadDuetChannels() {
        guard !loadingDuetChannels, !switchingDuetChannel, let load = host.loadDuetChannels else { return }
        loadingDuetChannels = true
        duetChannelProblem = nil
        Task {
            self.duetChannels = await load()
            self.loadingDuetChannels = false
            self.noteLayout()
        }
    }

    func chooseDuetChannel(_ target: DuetChannel) {
        guard !switchingDuetChannel, !loadingDuetChannels, duetChannels.contains(target),
            let choose = host.selectDuetChannel, let state = state(.duet)
        else { return }
        if target.slug == duetChannel?.slug, state.capabilities.has(.readMessages), state.link.problem == nil {
            showsDuetChannels = false
            return
        }
        if case .uncertain = state.send {
            duetChannelProblem = "Resolve the previous send before switching channels."
            return
        }
        guard !memory.isBusy(.duet) else { return sayStillBusy() }
        endDictation()
        clearFocus()
        switchingDuetChannel = true
        duetChannelProblem = nil
        channelWork = Task {
            let failure = await choose(target)
            self.switchingDuetChannel = false
            if let failure {
                self.duetChannelProblem =
                    failure.code == .cannotRead || failure.code == .controlNotFound
                    ? "Open the channel in Claude Duet, then refresh the channel list."
                    : Wording.failure(failure, state.identity)
            } else {
                self.showsDuetChannels = false
            }
            self.channelWork = nil
            self.noteLayout()
        }
    }

    /// The shell has verified the new channel and stopped ordinary UI actions on the old session.
    public func replaceDuetSession(with next: AgentSession, channel: DuetChannel) async {
        guard let index = sessions.firstIndex(where: { $0.identity.id == .duet }), let previous = duetChannel else { return }
        let old = sessions[index]
        let queued = await old.cancelQueued()
        duetDrafts[previous.slug] = [queued, drafts[.duet]].compactMap { $0 }.filter { !Self.isBlank($0) }.joined(separator: "\n")
        watchers.removeValue(forKey: .duet)?.cancel()
        await old.stop()
        duetChannelVisit = UUID()
        duetChannel = channel
        sessions[index] = next
        states[index] = next.current
        drafts[.duet] = duetDrafts.removeValue(forKey: channel.slug)
        marks[.duet] = nil
        readAt[.duet] = nil
        memory.missedSince[.duet] = nil
        showsDuetChannels = false
        resetTransient()
        updateOrder()
        noteLayout()
        if isStarted {
            watch(next, at: index)
            await next.setPace(isOpen ? .watching : .background)
            await next.start()
        }
    }

    func editDuetDraft(_ text: String, visit: UUID) {
        guard !switchingDuetChannel, visit == duetChannelVisit else { return }
        drafts[.duet] = text
    }

    func sendDuet(visit: UUID) {
        guard !switchingDuetChannel, visit == duetChannelVisit else { return }
        send(.duet)
    }

    /// Refused text is back in `drafts` when this returns, unless a backend hangs for longer than `limit` seconds.
    public func stop(limit: TimeInterval = 15) async {
        await channelWork?.value
        await finishTextWork(limit: limit)
        isStarted = false
        watchers.values.forEach { $0.cancel() }
        watchers = [:]
        ticker?.cancel()
        ticker = nil
        endDictation()
        for session in sessions { await session.stop() }
        // What a stopping backend has broken off comes back now.
        await finishTextWork(limit: min(limit, 1))
    }

    /// Waits until no send is on its way and refused text is back in `drafts`. Returns whether that was reached.
    @discardableResult
    public func finishTextWork(limit: TimeInterval) async -> Bool {
        guard !textWork.isEmpty else { return true }
        let work = Array(textWork.values)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var isWaiting = true
            let end = {
                if isWaiting { continuation.resume() }
                isWaiting = false
            }
            let timeout = Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, min(limit, 3600)) * 1_000_000_000))
                end()
            }
            Task {
                for task in work { await task.value }
                timeout.cancel()
                end()
            }
        }
        return textWork.isEmpty
    }

    private func keepingText(_ body: @escaping @MainActor () async -> Void) {
        let id = UUID()
        textWork[id] = Task {
            await body()
            self.textWork[id] = nil
        }
    }

    public func panelDidOpen() {
        isOpen = true
        waitsForKeyboard = keepsPanelOpen
        clock = now()
        layoutChangedAt = clock
        updateOrder()
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.clock = self.now()
                // The hint about unread text comes with the time, not with a reading.
                self.noteLayout()
            }
        }
        for session in sessions { Task { await session.setPace(.watching) } }
        routeChanged()
    }

    /// Drafts stay. Half-made decisions do not.
    public func panelDidClose() {
        isOpen = false
        pointerInside = false
        ticker?.cancel()
        ticker = nil
        endDictation()
        route = .home
        resetTransient()
        focus = nil
        for session in sessions { Task { await session.setPace(.background) } }
    }

    /// "Needs attention", across all agents.
    public var waiting: [Attention] {
        agents.flatMap(\.attention).filter(\.kind.needsUser).sorted(by: Attention.precedes)
    }
    public var unreadable: [AgentState] { agents.filter { $0.link.problem != nil } }

    /// Agents of which nobody can say whether they wait: not readable, or without a conversation
    /// backend, or with something unread that was not read here. While this is not empty, "Nothing needs attention" would be a lie. One that is seen to wait is not among them.
    public var unknown: [AgentState] {
        agents.filter { state in
            state.link != .readable
                || !state.capabilities.has(.readMessages) && !state.attention.contains(where: \.kind.needsUser)
                // Asked first, so that the icon does not follow the clock and the drafts all the time.
                || memory.missedSince[state.id] != nil && Presenter(now: clock, memory: memory).hasUnreadableNews(state)
        }
    }

    /// A missing conversation backend does not change the icon: it would stay that way for weeks.
    public var iconState: IconState {
        if !waiting.isEmpty { return .needsUser(count: waiting.count) }
        if agents.contains(where: { !$0.attention.isEmpty }) { return .news }
        // An account without the Dot is no fault, as long as there is another agent to look at.
        let hasOthers = agents.contains { $0.link.problem != .helperNotRunning }
        if unreadable.contains(where: {
            if hasOthers, $0.link.problem == .helperNotRunning { return false }
            guard $0.id == .duet, $0.capabilities.has(.vendorFunctions) else { return true }
            return $0.link != .partial(.duetChannelUnavailable)
                && $0.link != .partial(.interfaceChanged(code: "duet-message-rows"))
        }) {
            return .cannotRead
        }
        return .quiet
    }

    public func session(_ id: AgentID) -> AgentSession? { sessions.first { $0.identity.id == id } }

    // MARK: What is shown

    private var presenter: Presenter {
        var memory = memory
        memory.offersDictation = host.dictation != nil
        memory.drafts = drafts
        memory.isKeyboardAway = isKeyboardAway
        if focus == .input, case .agent(let id) = route { memory.typing = id }
        return Presenter(now: clock, memory: memory)
    }

    var home: HomeModel {
        presenter.home(agents: agents, waiting: order, unknown: unknown, notificationOffer: notificationOffer, iconNotice: iconNotice)
    }

    /// nil on the home page.
    var conversation: ConversationModel? {
        guard case .agent(let id) = route, let state = agents.first(where: { $0.id == id }) else { return nil }
        return presenter.conversation(state, showsFunctions: showsFunctions)
    }

    private func state(_ id: AgentID) -> AgentState? { states.first { $0.id == id } }

    /// Read just now, and neither idle nor on its way back.
    private static func isConnected(_ state: AgentState) -> Bool { state.link.problem == nil && !state.isAsleep && !state.isWakingUp }

    private func take(_ state: AgentState, at index: Int) {
        noteMissedText(states[index], state)
        if states[index].blockers.contains(.foreignDraft), !state.blockers.contains(.foreignDraft), notice != nil, notice == draftNotice {
            notice = nil
        }
        if Self.isConnected(state), state.id == .muse, notice != nil, notice == wakeNotice { notice = nil }
        states[index] = state
        clock = now()
        if keepsPanelOpen { waitsForKeyboard = true } else if windowIsKey { waitsForKeyboard = false }
        dropOutdatedDecisions(state)
        contentChanged()
        markReadIfVisible()
    }

    /// The vendor's unread mark, from the moment it was first seen.
    private struct UnreadMark {
        /// The newest stored reply so far.
        var reply: UUID?
        /// The mark can well mean a reply that we have.
        var isExplained: Bool
    }

    /// We saw the mark come on: only a reply stored just before can be the reason.
    private static let justStored: TimeInterval = 30
    /// The mark was there when we first looked. It stays on for a while after the text was read here.
    private static let recentlyRead: TimeInterval = 600

    private func noteMissedText(_ old: AgentState, _ new: AgentState) {
        let id = new.id, last = new.items.last { $0.author != .user }
        if old.unreadCount > 0, new.unreadCount == 0 { readAt[id] = now() }
        switch new.vendorUnread {
        case .none:
            marks[id] = nil
            memory.missedSince[id] = nil
        case .unknown:
            // One failed look changes nothing. After a restart of the vendor it may be another mark.
            guard [.unreadable(.notRunning), .unreadable(.helperNotRunning)].contains(new.link) else { return }
            marks[id] = nil
            memory.missedSince[id] = nil
        case .some:
            var mark = marks[id] ?? UnreadMark(reply: last?.id, isExplained: explainsMark(last, id, cameOn: old.vendorUnread == .none))
            if let last, last.id != mark.reply { mark = UnreadMark(reply: last.id, isExplained: true) }
            marks[id] = mark
            if mark.isExplained {
                memory.missedSince[id] = nil
            } else if memory.missedSince[id] == nil, new.link == .readable, new.capabilities.has(.readMessages) {
                // Only now could the text have been read.
                memory.missedSince[id] = now()
            }
        }
    }

    private func explainsMark(_ last: ConversationItem?, _ id: AgentID, cameOn: Bool) -> Bool {
        guard let last else { return false }
        if cameOn { return now().timeIntervalSince(last.seenAt) <= Self.justStored }
        return !last.isRead || now().timeIntervalSince(max(last.seenAt, readAt[id] ?? .distantPast)) <= Self.recentlyRead
    }

    /// A decision that was begun belongs to what was shown then. It does not come back if that comes back.
    private func dropOutdatedDecisions(_ state: AgentState) {
        let seen = Set(state.cards.map { PanelMemory.SeenCard(state.id, $0.card) })
        let lasting = state.cards.filter { $0.card.options.contains { $0.needsSecondClick && $0.isEnabled } }
        if let confirming = memory.confirmingAlways, confirming.agent == state.id,
            !lasting.contains(where: { PanelMemory.SeenCard(state.id, $0.card) == confirming })
        {
            memory.confirmingAlways = nil
        }
        memory.treatedAsNew = memory.treatedAsNew.filter { $0.agent != state.id || seen.contains($0) }
        if let armed = memory.armed, armed.agent == state.id, !state.functions.contains(armed.function) { memory.armed = nil }
    }

    private func contentChanged() {
        // The text that the question was about has gone out.
        if quitArmed, !hasUnsentText {
            quitArmed = false
            if notice == quitQuestion { notice = nil }
        }
        updateOrder()
        noteLayout()
        if let focus, focus != .input, !focusOrder.contains(where: { $0.focus == focus }),
            !items.contains(where: { PanelFocus.item($0.id) == focus })
        {
            clearFocus()
        }
        if focusedAction != focusedButton?.action { clearFocus() }
        if focus == .input, conversation?.input == nil { setFocus(nil) }
    }

    /// While the pointer is inside, nothing changes places: gone entries leave, new ones go to the end.
    private func updateOrder() {
        let sorted = waiting
        guard pointerInside, isOpen else {
            if order != sorted { order = sorted }
            return
        }
        var fresh = sorted
        var kept: [Attention] = []
        var open: [(place: Int, old: Attention)] = []
        for old in order {
            if let index = fresh.firstIndex(where: { $0.id == old.id }) {
                kept.append(fresh.remove(at: index))
            } else {
                open.append((kept.count, old))
            }
        }
        // The vendor redrew the same card under a new id: it keeps its place.
        for (place, old) in open.reversed() {
            if let index = fresh.firstIndex(where: { $0.agent == old.agent && $0.kind == old.kind }) {
                kept.insert(fresh.remove(at: index), at: place)
            }
        }
        let next = kept + fresh
        if order != next { order = next }
    }

    /// Remembers when something moved that could push a button under the pointer.
    private func noteLayout() {
        var signature = [
            "\(route)", "\(showsFunctions)", "\(memory.confirmingAlways as Any)", "\(memory.armed as Any)",
            "\(notificationOffer.map(\.id))", "\(iconNotice?.title ?? "")",
        ]
        signature += order.map(\.id)
        for state in agents {
            signature.append(
                "\(state.saveProblem != nil) \(state.loadProblem != nil) \(state.items.last { $0.author == .user }.map { $0.isUnconfirmed && !$0.isSettled } ?? false)"
            )
            signature.append("\(presenter.hasUnreadableNews(state))")
            signature += state.cards.map { "\($0.id) \($0.card.fingerprint) \(Self.kind($0.progress)) \($0.card.options.map(\.isEnabled))" }
            if case .agent(state.id) = route {
                signature.append("\(state.items.count) \(Self.kind(state.send)) \(Self.kind(state.link))")
                if case .queued(let message, let hold) = state.send { signature.append("\(message.id) \(hold)") }
                // The page shows them all, the conversation a few of them in its banners.
                signature += state.functions.map { "\($0)" }
            }
        }
        // Taken from what is shown, so that no reason for another button can be forgotten.
        if let conversation {
            signature += (conversation.top + conversation.bottom).map(Self.shape) + conversation.cards.map(Self.shape)
            signature.append("\(conversation.input == nil)")
        } else {
            let home = home
            signature += home.banners.map(Self.shape) + home.cards.map(Self.shape)
        }
        if signature != layout {
            layout = signature
            layoutChangedAt = now()
        }
    }

    /// What gives a banner or a card its height and its buttons their places. Running times are left out.
    static func shape(_ banner: BannerModel) -> String {
        shape([banner.id, banner.title, banner.quote, banner.text, banner.hint, "\(banner.isBusy)"], banner.buttons)
    }
    static func shape(_ card: CardModel) -> String {
        shape(
            [
                card.id, card.kind, card.title, card.body, card.recap, card.note, card.buttonNote, card.hint,
                "\(card.isExpanding) \(card.details.count)",
            ], card.buttons)
            + (card.bodyLayout.map { "/\($0.hashValue)" } ?? "")
    }
    private static func shape(_ texts: [String], _ buttons: [PanelButton]) -> String {
        (texts + buttons.flatMap { [$0.id, $0.title] }).joined(separator: "|").filter { !$0.isNumber }
    }

    /// Name of the case only: texts and times do not move anything.
    private static func kind<T>(_ value: T) -> String { String("\(value)".prefix { $0 != "(" }) }

    var acceptsCardClicks: Bool { now().timeIntervalSince(layoutChangedAt) >= Self.clickDelay }

    // MARK: Moving around

    private func routeChanged() {
        showsDuetChannels = false
        endDictation()
        // The keyboard was in the field of the page before.
        clearFocus()
        showsFunctions = false
        resetTransient()
        contentChanged()
        markReadIfVisible()
        setFocus(conversation?.input != nil ? .input : nil)
    }

    private func shouldReconnectDuet(_ state: AgentState?) -> Bool {
        guard let state, state.id == .duet else { return false }
        return state.link.problem == .duetChannelUnavailable || state.link.problem == .notRunning
    }

    private func resetTransient() {
        notice = nil
        memory.confirmingAlways = nil
        memory.armed = nil
        quitArmed = false
    }

    private func markReadIfVisible() {
        guard isOpen, !showsFunctions, case .agent(let id) = route, let state = state(id), state.unreadCount > 0 else { return }
        Task { [session = session(id)] in await session?.markRead() }
    }

    func goBack() {
        if showsFunctions {
            toggleFunctions()
        } else if route != .home {
            let left = route
            route = .home
            if case .agent(let id) = left { setFocus(.item(Presenter.rowID(id))) }
        } else {
            host.closePanel()
        }
    }

    private func toggleFunctions() {
        showsFunctions.toggle()
        resetTransient()
        contentChanged()
        markReadIfVisible()
        setFocus(!showsFunctions && conversation?.input != nil ? .input : nil)
    }

    func setFocus(_ focus: PanelFocus?) {
        self.focus = focus
        focusedAction = focusedButton?.action
        focusRequest += 1
    }

    /// The focused control, if it acts on something. Cards and rows only open a conversation.
    private var focusedButton: PanelButton? {
        guard let focus, focus != .input else { return nil }
        return focusOrder.first { $0.focus == focus }?.button
    }

    private func clearFocus() {
        focus = nil
        focusedAction = nil
    }

    /// A click into the field, or our own request arriving there.
    func inputTookFocus() {
        guard focus != .input else { return }
        focus = .input
        focusedAction = nil
    }

    private func say(_ text: String?, isWarning: Bool = false) {
        notice = text
        noticeIsWarning = isWarning
        if let text { Announcer.announce(text) }
    }

    /// A press that came to nothing must not vanish without a word.
    private func sayBriefly(_ text: String) {
        say(text)
        briefNotice?.cancel()
        briefNotice = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled, self?.notice == text { self?.notice = nil }
        }
    }

    private func sayStillBusy() { sayBriefly(Wording.stillBusy) }

    // MARK: Pressing

    /// The one entry for every control. `gesture` is created in the control's own handler.
    func press(_ button: PanelButton, gesture: UserGesture) {
        guard button.isEnabled else {
            // Off for any other reason: the page says why.
            if let id = button.action.agent, memory.isBusy(id) || isKeyboardAway { sayStillBusy() }
            return
        }
        if button.action.needsSettledLayout, !acceptsCardClicks {
            // Not "press again": a second click right after one that worked ends here too.
            return sayBriefly("The panel just changed. The click was ignored.")
        }
        run(button.action, gesture)
    }

    private func run(_ action: PanelAction, _ gesture: UserGesture) {
        if switchingDuetChannel, action.agent == .duet { return }
        if case .quit = action {} else { quitArmed = false }
        if case .perform(let id, let function, let value) = action,
            memory.armed == .init(agent: id, function: function, value: value)
        {
        } else {
            memory.armed = nil
        }
        if case .answer = action {} else { memory.confirmingAlways = nil }
        notice = nil

        switch action {
        case .openAgent(let id):
            if route == .agent(id) { setFocus(conversation?.input != nil ? .input : nil) } else { route = .agent(id) }
        case .back: goBack()
        case .toggleFunctions: toggleFunctions()
        case .openSettings: host.openSettings()
        case .requestAccessibility: host.requestAccessibility()
        case .dismissIconNotice: host.dismissIconNotice()
        case .answerNotificationOffer(let isWanted, let named):
            guard named == notificationOffer else { return }
            host.answerNotificationOffer(isWanted)
        case .openVendor(let id):
            if state(id).map(Self.opensOwnPage) ?? false { run(.handOff(id, .openVendor), gesture) } else { host.openVendorApp(id) }
        case .quit:
            if hasUnsentText, !quitArmed {
                quitArmed = true
                let question = unsentTextWarning + " Click Quit again to quit."
                quitQuestion = question
                say(question, isWarning: true)
            } else {
                host.quit()
            }

        case .answer(let id, let card, let optionID, let confirmed):
            memory.confirmingAlways = nil
            let answer = CardAnswer(
                card: card, optionID: optionID, gesture: gesture, confirmedTwice: confirmed,
                treatAsNew: memory.treatedAsNew.contains(.init(id, card)))
            Task { [session = session(id)] in
                guard let session else { return }
                if case .notDone(let failure) = await session.answer(answer) {
                    self.say("Not pressed. \(Wording.actionFailure(failure, session.identity))", isWarning: true)
                }
            }
        case .askAlways(let id, let card):
            memory.confirmingAlways = .init(id, card)
            noteLayout()
        case .cancelAlways: noteLayout()
        case .treatAsNew(let id, let card):
            guard isCurrent(card, id) else { return say(Wording.changed, isWarning: true) }
            memory.treatedAsNew.insert(.init(id, card))
            // The approval buttons now appear where "Treat as New" was.
            layoutChangedAt = now()
        case .settleCard(let id, let shown, let message):
            Task { [session = session(id)] in
                guard let session else { return }
                if await session.settle(card: shown.id, fingerprint: shown.card.fingerprint) {
                    if let message { await session.settle(message) }
                } else if let current = session.current.cards.first(where: { $0.id == shown.id }) {
                    // The page already shows it as it is now.
                    self.say(current.card.fingerprint == shown.card.fingerprint ? Wording.stillBusy : Wording.changed, isWarning: true)
                } else {
                    self.say(Wording.gone)
                }
            }
        case .settleItem(let id, let item): Task { [session = session(id)] in await session?.settle(item) }
        case .acknowledgeDamage(let ids):
            for id in ids { Task { [session = session(id)] in await session?.acknowledgeLoadProblem() } }
        case .handOff(let id, let functionID):
            let function = state(id)?.functions.first { function in
                if case .unavailable = function.availability { return false }
                // A position in a menu says nothing about what is there now.
                return function.id == functionID && !function.needsSecondClick && !function.id.rawValue.hasPrefix("menu.")
            }
            guard let function else { return host.openVendorApp(id) }
            perform(id, function, value: nil, gesture)

        case .send(let id): send(id)
        case .sendDuet(let visit): sendDuet(visit: visit)
        case .sendQueued(let id, let message, let flash):
            guard isWaiting(message, id) else { return }
            sendQueued(id, expecting: message, flash: flash, gesture)
        case .sendQueuedAsleep(let id, let message):
            guard isWaiting(message, id), let session = session(id) else { return }
            keepingText {
                _ = await session.sendQueuedNow(permission: .evenIfAsleep)
                self.setFocus(.input)
            }
        case .takeBackQueued(let id, let message):
            guard isWaiting(message, id) else { return }
            keepingText { [session = session(id)] in
                if let text = await session?.cancelQueued() { self.restore(text, to: id) }
                self.setFocus(.input)
            }
        case .resolve(let id, let message, let verdict):
            guard isWaiting(message, id) else { return }
            keepingText { [session = session(id)] in
                if let text = await session?.resolveUncertain(verdict) { self.restore(text, to: id) }
                self.setFocus(.input)
            }
        case .prepare(let id):
            Task { [session = session(id)] in
                guard let session else { return }
                let isMuse = id == .muse
                let wasConnected = Self.isConnected(session.current)
                switch await self.flashing(id, { await session.prepare(gesture) }) {
                case .ready, .notNeeded: break
                case .deferred, .waiting:
                    self.say(
                        "Not started. The \(session.identity.vendorAppName) window is open or the microphone is in use.", isWarning: true)
                // Muse may have woken all the same. If not, the banner says so.
                case .failed(let failure) where isMuse && [.cannotGiveBack, .foreignDraft].contains(failure.code):
                    self.say(Wording.failure(failure, session.identity), isWarning: true)
                    if failure.code == .foreignDraft { self.draftNotice = self.notice }
                // It came back while the attempt was still running.
                case .failed where isMuse && !wasConnected && Self.isConnected(session.current): break
                case .failed(let failure):
                    self.say(
                        "\(isMuse ? "Reconnect" : "Preparation") failed. \(Wording.failure(failure, session.identity))", isWarning: true)
                    if isMuse, !wasConnected { self.wakeNotice = self.notice }
                }
                self.setFocus(.input)
            }
        case .refresh(let id): refresh(id)
        case .perform(let id, let function, let value): performConfirmed(id, function, value: value, gesture)
        case .toggleDictation(let id): toggleDictation(id)
        }
    }

    /// Gemini alone would come up on another chat. Its own command goes to the Agent page, but not away from text of the
    /// user, and while Gemini is not running it would only start it and hide it again.
    private static func opensOwnPage(_ state: AgentState) -> Bool {
        guard state.id == .gemini, !state.blockers.contains(.foreignDraft) else { return false }
        if case .unreadable(let reason) = state.link { return reason == .needsWarmUp || reason == .timedOut }
        return true
    }

    /// The session's newest state, not the one that was drawn.
    private func isCurrent(_ card: ActionCard, _ id: AgentID) -> Bool {
        session(id)?.current.cards.contains { $0.id == card.id && $0.card.fingerprint == card.fingerprint } == true
    }

    private func isWaiting(_ message: OutgoingMessage, _ id: AgentID) -> Bool {
        switch session(id)?.current.send {
        case .queued(let current, _)?, .uncertain(let current)?: return current.id == message.id
        default: return false
        }
    }

    private func flashing<T>(_ id: AgentID, _ body: () async -> T) async -> T {
        flashes += 1
        waitsForKeyboard = true
        memory.begin(id)
        defer {
            flashes -= 1
            if windowIsKey, !keepsPanelOpen { waitsForKeyboard = false }
            memory.end(id)
        }
        return await body()
    }

    private func refresh(_ id: AgentID) {
        guard let session = session(id) else { return }
        guard !memory.isBusy(id) else { return sayStillBusy() }
        memory.begin(id)
        memory.refreshing.insert(id)
        let channel = id == .duet && shouldReconnectDuet(state(id)) ? duetChannel : nil
        say(channel == nil ? "Refreshing…" : "Reconnecting…")
        Task {
            let failure: AgentFailure?
            if let channel, let reconnect = self.host.selectDuetChannel {
                failure = await reconnect(channel)
            } else {
                await session.refresh()
                failure = nil
            }
            // The session takes the reading over on its own task.
            for _ in 0..<10 where session.current.link.problem != nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            self.memory.end(id)
            self.memory.refreshing.remove(id)
            if let failure, let channel {
                self.say("Couldn’t reconnect to \(channel.name). " + Wording.failure(failure, session.identity), isWarning: true)
            } else {
                let link = session.current.link
                let showsPartialDuetBanner =
                    self.route == .agent(.duet) && id == .duet
                    && link == .partial(.interfaceChanged(code: "duet-message-rows"))
                let message =
                    link.problem != nil && !showsPartialDuetBanner
                    ? "Refreshed. \(session.identity.name) still can’t be read." : nil
                self.say(message, isWarning: message != nil)
            }
        }
    }

    private func performConfirmed(_ id: AgentID, _ function: VendorFunction, value: String?, _ gesture: UserGesture) {
        if function.needsSecondClick {
            let decision = PanelMemory.ArmedFunction(agent: id, function: function, value: value)
            guard state(id)?.functions.contains(function) == true else { return }
            guard memory.armed == decision else {
                memory.armed = decision
                noteLayout()
                return
            }
            memory.armed = nil
        }
        perform(id, function, value: value, gesture, confirmed: function.needsSecondClick)
    }

    private func done(_ title: String, _ function: VendorFunction, _ value: String?, _ session: AgentSession) async -> String {
        guard case .toggle = function.control else { return "“\(title)” completed" }
        var isOn = value.map { $0 == "true" }
        if isOn == nil {
            // Not known before the press. The vendor's part notes what it saw, and the session has that a moment later.
            try? await Task.sleep(nanoseconds: 300_000_000)
            if case .toggle(let now)? = session.current.functions.first(where: { $0.id == function.id })?.control { isOn = now }
        }
        return isOn.map { "“\(title)” turned \($0 ? "on" : "off")" } ?? "“\(title)” switched, state unknown"
    }

    private func perform(_ id: AgentID, _ function: VendorFunction, value: String?, _ gesture: UserGesture, confirmed: Bool = false) {
        guard let session = session(id) else { return }
        let endsCall = function.id == .endCall
        if endsCall {
            guard hangingUp.insert(id).inserted else { return sayBriefly("Ending call…") }
        } else if memory.isBusy(id) {
            return sayStillBusy()
        }
        // At once, not when the task gets its turn: the second click of a double click comes before.
        memory.begin(id)
        let request = FunctionRequest(function, value: value, gesture: gesture, confirmedTwice: confirmed)
        Task {
            let outcome: ActionOutcome
            if function.sideEffect.kind == .flash {
                outcome = await self.flashing(id) { await session.perform(request) }
            } else {
                outcome = await session.perform(request)
            }
            self.memory.end(id)
            if endsCall { self.hangingUp.remove(id) }
            let title = function.id == .toggleMute && value == "false" ? "Unmute" : function.title.replacingOccurrences(of: "…", with: "")
            switch outcome {
            case .done:
                let isCall = [.startCall, .endCall, .startVendorDictation, .stopVendorDictation].contains(function.id)
                if isCall, self.showsFunctions, self.route == .agent(id) { self.toggleFunctions() }
                if !isCall, function.id != .closeVendorDialog, function.id != .toggleMute {
                    self.say(await self.done(title, function, value, session))
                }
            case .notDone(let failure):
                self.say("Couldn’t complete “\(title)”. \(Wording.actionFailure(failure, session.identity))", isWarning: true)
            // It worked. Only the window did not close.
            case .uncertain(let failure) where failure.code == .vendorWindowOnScreen:
                self.say(
                    "\(await self.done(title, function, value, session)). \(Wording.leftOpen(function.id, session.identity))",
                    isWarning: true)
            case .uncertain: self.say("Result of “\(title)” unknown. YourTurnBar won’t try again.", isWarning: true)
            }
            if self.focus == .input { self.setFocus(.input) }
        }
    }

    // MARK: Text

    private static func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func draft(_ id: AgentID) -> String { drafts[id] ?? "" }

    /// Return in the input field and the send button both end here.
    func send(_ id: AgentID) {
        guard id != .duet || !switchingDuetChannel else { return }
        guard let state = state(id), let session = session(id),
            Presenter(now: clock, memory: presenter.memory).conversation(state, showsFunctions: false).input?.send.isEnabled == true
        else { return }
        endDictation()
        let text = draft(id)
        drafts[id] = ""
        notice = nil
        memory.begin(id)
        keepingText {
            let result = await session.send(text)
            self.memory.end(id)
            if case .returned(let failure) = result {
                self.restore(text, to: id)
                self.say("Not sent. \(Wording.failure(failure, session.identity)) The text is back in the field.", isWarning: true)
                if failure.code == .foreignDraft { self.draftNotice = self.notice }
            }
        }
        if focus == .input || focus == .button("send") { setFocus(.input) }
    }

    private func sendQueued(_ id: AgentID, expecting message: OutgoingMessage, flash: Bool, _ gesture: UserGesture) {
        guard let session = session(id) else { return }
        keepingText {
            // On failure the session keeps the text in the queue and says why.
            let result: SendResult
            if flash {
                result = await self.flashing(id) { await session.sendQueuedNow(permission: .briefFlash(gesture)) }
            } else {
                result = await session.sendQueuedNow(permission: .invisibleOnly, expecting: message)
            }
            if id == .duet, case .returned(let failure) = result {
                self.say("Not sent. \(Wording.failure(failure, session.identity)) The draft is still queued.", isWarning: true)
            }
            self.setFocus(.input)
        }
    }

    /// Puts text back in front of whatever was written in the meantime.
    func restore(_ text: String, to id: AgentID) {
        let current = draft(id)
        if current == text { return }
        drafts[id] = Self.isBlank(current) ? text : text + "\n" + current
    }

    // MARK: Own dictation

    private func toggleDictation(_ id: AgentID) {
        if dictation != nil { return endDictation() }
        guard let source = host.dictation else { return }
        let base = draft(id)
        let stream = source.start(locale: dictationLocale)
        let task = Task { [weak self] in
            do {
                for try await text in stream {
                    guard !Task.isCancelled, self?.takeDictation(text) == true else { return }
                }
            } catch {
                if !Task.isCancelled { self?.say("Dictation stopped. The text so far is kept.") }
            }
            if !Task.isCancelled { self?.endDictation() }
        }
        dictation = (id, task, base, base)
        memory.dictating = id
        setFocus(.input)
    }

    private func takeDictation(_ text: String) -> Bool {
        guard let running = dictation else { return false }
        // The user typed in between: their text wins, and dictation ends.
        guard draft(running.agent) == running.applied else {
            endDictation()
            return false
        }
        let separator = running.base.isEmpty || running.base.last?.isWhitespace == true ? "" : " "
        let next = running.base + separator + text
        dictation?.applied = next
        drafts[running.agent] = next
        return true
    }

    private func endDictation() {
        guard let running = dictation else { return }
        dictation = nil
        memory.dictating = nil
        running.task.cancel()
        host.dictation?.stop()
    }

    // MARK: Keyboard

    private struct Stop {
        var focus: PanelFocus
        /// The card or row a button belongs to.
        var item: String?
        var button: PanelButton?
    }

    /// What ↑ and ↓ move between.
    private var items: [(id: String, action: PanelAction?)] {
        if let conversation {
            return conversation.functions.flatMap(\.rows).map { ($0.id, $0.button?.action) }
        }
        let home = home
        return home.cards.map { ($0.id, .openAgent($0.agent.id)) } + home.rows.map { ($0.id, .openAgent($0.agent.id)) }
    }

    /// Everything Tab stops at, in reading order.
    private var focusOrder: [Stop] {
        var stops: [Stop] = []
        func add(_ buttons: [PanelButton], item: String? = nil) {
            stops += buttons.filter(\.isEnabled).map { Stop(focus: .button($0.id), item: item, button: $0) }
        }
        guard let conversation else {
            let home = home
            home.banners.filter { !$0.isOffer }.forEach { add($0.buttons) }
            home.cards.forEach { add($0.buttons, item: $0.id) }
            home.banners.filter(\.isOffer).forEach { add($0.buttons) }
            stops += home.rows.map { Stop(focus: .item($0.id), item: $0.id) }
            // After the rows: Tab goes to the agents first.
            add([home.manage].compactMap { $0 } + home.footer)
            return stops
        }
        add([conversation.back, conversation.more])
        for row in conversation.functions.flatMap(\.rows) {
            if let button = row.button, button.isEnabled { stops.append(Stop(focus: .item(row.id), item: row.id, button: button)) }
            add(row.choices, item: row.id)
        }
        conversation.top.forEach { add($0.buttons) }
        conversation.cards.forEach { add($0.buttons, item: $0.id) }
        conversation.bottom.forEach { add($0.buttons) }
        if let input = conversation.input {
            stops.append(Stop(focus: .input))
            add([input.dictation, input.send].compactMap { $0 })
        }
        return stops
    }

    /// Returns false if the key means nothing here.
    @discardableResult
    func handle(_ key: PanelKey, isRepeat: Bool = false) -> Bool {
        switch key {
        case .escape: if !isRepeat { goBack() }
        case .agent(let number):
            guard agents.indices.contains(number - 1) else { return false }
            let id = agents[number - 1].id
            if route == .agent(id), showsFunctions { toggleFunctions() } else { run(.openAgent(id), UserGesture()) }
        case .tab(let backwards): moveFocus(backwards: backwards)
        case .up, .down:
            let items = items
            guard !items.isEmpty else {
                scrollTranscript(key == .up ? -1 : 1)
                return true
            }
            let current = currentItem.flatMap { id in items.firstIndex { $0.id == id } }
            let next = key == .down ? (current ?? -1) + 1 : (current ?? 1) - 1
            setFocus(.item(items[max(0, min(items.count - 1, next))].id))
        case .pageUp: scrollTranscript(-10)
        case .pageDown: scrollTranscript(10)
        case .enter:
            // Return opens things. It never presses a button, so it can never approve anything.
            guard !isRepeat, case .item(let id)? = focus, let action = items.first(where: { $0.id == id })?.action else { return true }
            if let button = focusedButton {
                guard button.action == focusedAction else { return clearFocusAndStop() }
                if case .perform(_, let function, _) = button.action, function.needsSecondClick {
                    say("Press Space twice or click twice to confirm.")
                    return true
                }
                press(button, gesture: UserGesture())
            } else if case .openAgent = action {
                run(action, UserGesture())
            }
        case .space:
            guard !isRepeat else { return true }
            if let button = focusedButton {
                guard button.action == focusedAction else { return clearFocusAndStop() }
                press(button, gesture: UserGesture())
            } else if case .item(let id)? = focus, home.rows.contains(where: { $0.id == id }) {
                handle(.enter)
            }
        }
        return true
    }

    private func clearFocusAndStop() -> Bool {
        clearFocus()
        return true
    }

    private var currentItem: String? {
        switch focus {
        case .item(let id)?: return id
        case .button?: return focusOrder.first { $0.focus == focus }?.item
        case .input?, nil: return nil
        }
    }

    private func moveFocus(backwards: Bool) {
        let stops = focusOrder
        guard !stops.isEmpty else { return }
        let index: Int
        if let current = stops.firstIndex(where: { $0.focus == focus }) {
            index = current + (backwards ? -1 : 1)
        } else if case .item(let id)? = focus, let first = stops.firstIndex(where: { $0.item == id }) {
            // A selected card is no stop itself. Tab goes to its first button.
            index = backwards ? first - 1 : first
        } else {
            index = backwards ? stops.count - 1 : 0
        }
        setFocus(stops[(index + stops.count) % stops.count].focus)
    }
}

enum PanelFocus: Hashable {
    case item(String)
    case button(String)
    case input
}

enum PanelKey: Hashable {
    case up, down, pageUp, pageDown, enter, space, escape
    case tab(backwards: Bool)
    /// ⌘1 to ⌘9
    case agent(Int)
}

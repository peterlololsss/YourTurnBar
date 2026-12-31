import AgentCore
import AgentMenus
import Foundation

/// Backend for Claude Duet. Two parts, joined here:
/// - `menu`: the existing mirror of Duet's native menu (DuetAdapter). It supplies the menu functions.
/// - `conversation`: a backend for the pinned native conversation window. Its reading reports
///   which capabilities are available independently of the status item.
///
/// This façade joins the two sources without addressing windows itself.
/// It runs on the main actor because AgentMenuAdapter does; the adapter does its blocking work elsewhere.
@MainActor
public final class DuetAgent: AgentBackend {
    public nonisolated let identity = AgentIdentity.duet
    private nonisolated let hub = Broadcast<AgentReading>(keepAll: true)
    private let menu: AgentMenuAdapter
    private let conversation: (any AgentBackend)?
    private let deadline: TimeInterval

    private var shown: Result<MenuSnapshot, MenuFailure>?
    private var menuTimedOut = false
    private var menuReadBy = Date.distantPast
    private var talk: AgentReading?
    private var conversationCards: [ActionCard] = []
    private var menuCards: [ActionCard] = []
    private var cardsWereVisible = false
    private var pace = PollingPace.background
    private var openReads = 0
    private var readAgain = false
    private var performing = false
    /// Every gesture that led to a press and is not yet too old to be refused for its age.
    private var usedGestures = Set<UserGesture>()
    private var polling: Task<Void, Never>?
    private var relay: Task<Void, Never>?

    public convenience init(menu: AgentMenuAdapter, conversation: (any AgentBackend)? = nil) {
        self.init(menu: menu, conversation: conversation, deadline: 15)
    }

    init(menu: AgentMenuAdapter, conversation: (any AgentBackend)? = nil, deadline: TimeInterval) {
        self.menu = menu
        self.conversation = conversation
        self.deadline = deadline
    }

    deinit {
        polling?.cancel()
        relay?.cancel()
    }

    public nonisolated func readings() -> AsyncStream<AgentReading> { hub.stream() }

    // MARK: Life cycle

    public func start() async {
        guard polling == nil else { return }
        menu.onChange = { [weak self] in
            MainActor.assumeIsolated { self?.menuChanged() }
        }
        if let conversation {
            let readings = conversation.readings()
            relay = Task { [weak self] in
                for await reading in readings { self?.take(reading) }
            }
        }
        schedulePolling()
        await conversation?.start()
        await readMenu()
        await catchUp()
    }

    public func stop() async {
        polling?.cancel()
        relay?.cancel()
        polling = nil
        relay = nil
        menu.onChange = nil
        talk = nil
        shown = nil
        conversationCards = []
        menuCards = []
        cardsWereVisible = false
        await conversation?.stop()
    }

    public func setPace(_ pace: PollingPace) async {
        let changed = pace != self.pace
        self.pace = pace
        await conversation?.setPace(pace)
        guard changed, polling != nil else { return }
        schedulePolling()
        if pace != .resting { await readMenu() }
    }

    public func refresh() async {
        async let talkRead: Void? = conversation?.refresh()
        await readMenu()
        _ = await talkRead
        await catchUp()
    }

    // MARK: Menu

    private var interval: TimeInterval { pace == .resting ? 30 : 8 }

    private func schedulePolling() {
        polling?.cancel()
        let interval = interval
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                // The adapter works through its reads one by one. Do not pile them up behind a slow one.
                if self.openReads == 0 { await self.readMenu() }
            }
        }
    }

    private func menuChanged() {
        guard polling != nil else { return }
        guard openReads == 0 else { readAgain = true; return }
        Task { await readMenu() }
    }

    /// Returns when the reading has been published, at the latest after `deadline`.
    private func readMenu() async {
        openReads += 1
        let answered = await once { finish in
            menu.refresh { result in
                MainActor.assumeIsolated {
                    // A late answer is still the newest one: the adapter answers in order.
                    self.openReads -= 1
                    self.shown = result
                    self.menuTimedOut = false
                    self.publish()
                    finish(true)
                    if self.readAgain, self.openReads == 0 {
                        self.readAgain = false
                        self.menuChanged()
                    }
                }
            }
        }
        if answered == nil {
            menuTimedOut = true
            publish()
        }
    }

    /// Runs `body` and waits for its one answer. nil = nothing came before the deadline.
    private func once<T: Sendable>(_ body: (@escaping @MainActor (T) -> Void) -> Void) async -> T? {
        let gate = Gate<T>()
        let limit = Task { [deadline] in
            try? await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
            if !Task.isCancelled { gate.open(nil) }
        }
        defer { limit.cancel() }
        return await withCheckedContinuation { continuation in
            gate.continuation = continuation
            body { gate.open($0) }
        }
    }

    @MainActor
    private final class Gate<T: Sendable> {
        var continuation: CheckedContinuation<T?, Never>?
        func open(_ value: T?) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }

    // MARK: Conversation

    private func take(_ reading: AgentReading) {
        guard reading.agent == identity.id else { return }
        talk = reading
        if let cards = reading.cards { conversationCards = cards }
        if reading.link.problem == .notRunning { menuCards = [] }
        publish(newTalk: true)
    }

    /// The relay above runs a moment after the conversation backend has published. Wait for it, so that
    /// our reading is out before a send or an answer returns.
    private func catchUp() async {
        guard let conversation, relay != nil else { return }
        for _ in 0..<100 {
            if let talk {
                var latest: AgentReading?
                for await reading in conversation.readings() { latest = reading; break }
                if latest == nil || latest == talk { return }
            }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    // MARK: Joining

    private func publish(newTalk: Bool = false) {
        let now = Date()
        if !newTalk { menuReadBy = now.addingTimeInterval(interval + deadline + 5) }
        guard let reading = joined(now: now, newTalk: newTalk) else { return }
        hub.publish(reading)
    }

    /// nil while neither half has said anything.
    private func joined(now: Date, newTalk: Bool) -> AgentReading? {
        var menuProblem: UnreadableReason?
        var functions: [VendorFunction] = []
        var unread = VendorUnread.unknown
        var waiting: [ActionCard]?
        if menuTimedOut {
            menuProblem = .timedOut
        } else {
            switch shown {
            case .success(let snapshot):
                functions = DuetMenu.functions(snapshot)
                unread = DuetMenu.unread(snapshot)
                waiting = DuetMenu.waiting(snapshot)
            case .failure(let failure): menuProblem = DuetMenu.reason(failure)
            case nil: break
            }
        }
        let menuState: CapabilityState = shown != nil && menuProblem == nil ? .available : .unavailable(.notNow)
        if case .failure(.notRunning) = shown { waiting = [] }
        let menuCardsChanged = waiting.map { $0 != menuCards } ?? false
        if let waiting { menuCards = waiting }

        // A backend that says "not connected" is the same as none.
        guard let talk, talk.link != .unreadable(.notConnected) else {
            guard shown != nil || menuTimedOut else { return nil }
            var capabilities = CapabilitySet()
            capabilities[.vendorFunctions] = menuState
            capabilities[.noticeActivity] = menuProblem == nil ? .limited(.noExplicitWaitingSignal) : .unavailable(.notNow)
            // Only here: a conversation backend reports by itself what waits, with the text.
            // An unreadable menu gives nil, so that what was seen before is not taken as done.
            return AgentReading(
                agent: identity.id, capturedAt: now, nextReadingBy: menuReadBy,
                link: menuProblem.map { .unreadable($0) } ?? .readable,
                capabilities: capabilities, vendorUnread: waiting?.isEmpty == false ? .unknown : unread,
                cards: waiting, functions: functions)
        }

        // A menu from a replacement process cannot renew the previous process's conversation.
        let processChanged: Bool
        if let talkPID = talk.sourceProcessID, case .success(let snapshot) = shown {
            processChanged = snapshot.pid != talkPID
        } else {
            processChanged = talk.sourceProcessID != nil && menuProblem == .notRunning
        }
        let isStale = processChanged || !newTalk && talk.nextReadingBy < now
        let talkProblem: UnreadableReason? = processChanged ? .duetChannelUnavailable : isStale ? .stale : talk.link.problem
        var talkIsGone = isStale
        if case .unreadable = talk.link { talkIsGone = true }

        var reading = talk
        reading.capabilities[.vendorFunctions] = menuState
        if talkIsGone, menuState == .available {
            reading.capabilities[.noticeActivity] = .limited(.noExplicitWaitingSignal)
        }
        // Steps that only the conversation backend can do, such as ending a call, keep their own ids.
        reading.functions = functions + (talkIsGone ? [] : talk.functions.filter { DuetMenu.path(of: $0.id) == nil })
        if talk.vendorUnread == .unknown || talkIsGone { reading.vendorUnread = unread }
        if !newTalk || processChanged {
            // Only the menu was read just now. Repeating the old messages and cards under a new time
            // would claim that they are still there. An old delivery would count for a newer message.
            reading.capturedAt = now
            reading.messages = nil
            reading.delivery = .unknown
        }
        // The native menu covers task-level waits, while the conversation covers inline questions.
        // An unavailable conversation cannot resurrect its old inline controls on a menu refresh.
        let showConversationCards = !talkIsGone
        let visibilityChanged = cardsWereVisible != showConversationCards
        cardsWereVisible = showConversationCards
        reading.cards =
            menuCardsChanged || visibilityChanged || newTalk && talk.cards != nil
            ? (showConversationCards ? conversationCards : []) + menuCards : nil
        if isStale {
            reading.sendGate = .unavailable
            reading.activity = .unknown
            reading.blockers = []
            reading.queuedSendToken = nil
            for capability in Capability.allCases where capability != .vendorFunctions && talk.capabilities.has(capability) {
                reading.capabilities[capability] = .unavailable(.notNow)
            }
        }
        if talkIsGone, menuProblem == nil, shown != nil {
            reading.nextReadingBy = menuReadBy
        } else if !talkIsGone, shown != nil, menuProblem == nil {
            reading.nextReadingBy = min(talk.nextReadingBy, menuReadBy)
        } else if isStale {
            reading.nextReadingBy = menuReadBy
        }

        if talkIsGone, let talkProblem {
            reading.link = shown != nil && menuProblem == nil ? .partial(talkProblem) : .unreadable(talkProblem)
        } else if case .readable = talk.link, let menuProblem {
            reading.link = .partial(menuProblem)
        }
        return reading
    }

    // MARK: Actions

    public func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        guard let conversation else { return .notSent(AgentFailure(.notSupported)) }
        let outcome = await conversation.send(message, permission: permission)
        await catchUp()
        return outcome
    }

    public func expandDetails(cardID: String) async -> ActionOutcome {
        guard let conversation else { return .notDone(AgentFailure(.notSupported)) }
        let outcome = await conversation.expandDetails(cardID: cardID)
        await catchUp()
        return outcome
    }

    public func answer(_ answer: CardAnswer) async -> ActionOutcome {
        guard let conversation else { return .notDone(AgentFailure(.notSupported)) }
        let outcome = await conversation.answer(answer)
        await catchUp()
        return outcome
    }

    public func prepare(_ cause: PrepareCause) async -> PrepareOutcome {
        guard let conversation else { return .notNeeded }
        let outcome = await conversation.prepare(cause)
        await catchUp()
        return outcome
    }

    public func perform(_ request: FunctionRequest) async -> ActionOutcome {
        guard let path = DuetMenu.path(of: request.id) else {
            guard let conversation, talk?.functions.contains(where: { $0.id == request.id }) == true else {
                return .notDone(AgentFailure(.notSupported))
            }
            let outcome = await conversation.perform(request)
            await catchUp()
            return outcome
        }
        let now = Date()
        guard request.gesture.isFresh(at: now) else { return .notDone(AgentFailure(.gestureExpired)) }
        // One click is one press, also if the caller repeats the request after an unclear result or
        // after another request.
        usedGestures = usedGestures.filter { now.timeIntervalSince($0.at) <= UserGesture.maximumAge }
        guard !usedGestures.contains(request.gesture) else { return .notDone(AgentFailure(.gestureExpired)) }
        guard !performing else { return .notDone(AgentFailure(.busy)) }
        guard !menuTimedOut, let shown else { return .notDone(AgentFailure(.cannotRead)) }
        let snapshot: MenuSnapshot
        switch shown {
        case .success(let current): snapshot = current
        case .failure(let failure): return DuetMenu.outcome(failure == .uncertain ? .unavailable : failure)
        }
        guard request.token == DuetMenu.token(snapshot) else { return .notDone(AgentFailure(.cardChanged)) }
        guard let row = snapshot.actionableRow(at: path) else { return .notDone(AgentFailure(.controlDisabled)) }
        guard !DuetMenu.needsSecondClick(row.title) || request.confirmedTwice else {
            return .notDone(AgentFailure(.needsSecondClick))
        }

        performing = true
        defer { performing = false }
        usedGestures.insert(request.gesture)
        // The adapter reads the menu again and compares it with this snapshot right before the press.
        let answer: MenuAnswer? = await once { finish in
            menu.perform(path, in: snapshot) { failure in
                MainActor.assumeIsolated { finish(MenuAnswer(failure: failure)) }
            }
        }
        await readMenu()
        guard let answer else { return .uncertain(AgentFailure(.timedOut)) }
        return DuetMenu.outcome(answer.failure)
    }

    private struct MenuAnswer: Sendable { let failure: MenuFailure? }
}

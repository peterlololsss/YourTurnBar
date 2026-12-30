import AgentCore
import AgentMenus
import Foundation

/// Backend for Claude Duet, on top of the mirror of its native menu (DuetAdapter). It offers the menu's
/// functions and says when the menu shows that something waits. It has no conversation: nothing is read
/// from Duet's windows and nothing is sent.
///
/// It runs on the main actor because AgentMenuAdapter does; the adapter does its blocking work elsewhere.
@MainActor
public final class DuetAgent: AgentBackend {
    public nonisolated let identity = AgentIdentity.duet
    private nonisolated let hub = Broadcast<AgentReading>(keepAll: true)
    private let menu: AgentMenuAdapter
    private let deadline: TimeInterval

    private var shown: Result<MenuSnapshot, MenuFailure>?
    private var menuTimedOut = false
    private var pace = PollingPace.background
    private var openReads = 0
    private var readAgain = false
    private var performing = false
    /// Every gesture that led to a press and is not yet too old to be refused for its age.
    private var usedGestures = Set<UserGesture>()
    private var polling: Task<Void, Never>?

    public convenience init(menu: AgentMenuAdapter) {
        self.init(menu: menu, deadline: 15)
    }

    init(menu: AgentMenuAdapter, deadline: TimeInterval) {
        self.menu = menu
        self.deadline = deadline
    }

    deinit { polling?.cancel() }

    public nonisolated func readings() -> AsyncStream<AgentReading> { hub.stream() }

    // MARK: Life cycle

    public func start() async {
        guard polling == nil else { return }
        menu.onChange = { [weak self] in
            MainActor.assumeIsolated { self?.menuChanged() }
        }
        schedulePolling()
        await readMenu()
    }

    public func stop() async {
        polling?.cancel()
        polling = nil
        menu.onChange = nil
        shown = nil
    }

    public func setPace(_ pace: PollingPace) async {
        let changed = pace != self.pace
        self.pace = pace
        guard changed, polling != nil else { return }
        schedulePolling()
        if pace != .resting { await readMenu() }
    }

    public func refresh() async { await readMenu() }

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

    private func publish() {
        guard shown != nil || menuTimedOut else { return }
        let now = Date()
        var problem: UnreadableReason?
        var functions: [VendorFunction] = []
        var unread = VendorUnread.unknown
        // An unreadable menu gives nil, so that what was seen before is not taken as done.
        var waiting: [ActionCard]?
        if menuTimedOut {
            problem = .timedOut
        } else {
            switch shown {
            case .success(let snapshot):
                functions = DuetMenu.functions(snapshot)
                unread = DuetMenu.unread(snapshot)
                waiting = DuetMenu.waiting(snapshot)
            case .failure(let failure): problem = DuetMenu.reason(failure)
            case nil: break
            }
        }
        if case .failure(.notRunning) = shown { waiting = [] }
        var capabilities = CapabilitySet()
        capabilities[.vendorFunctions] = problem == nil ? .available : .unavailable(.notNow)
        capabilities[.noticeActivity] = problem == nil ? .limited(.noExplicitWaitingSignal) : .unavailable(.notNow)
        hub.publish(
            AgentReading(
                agent: identity.id, capturedAt: now, nextReadingBy: now.addingTimeInterval(interval + deadline + 5),
                link: problem.map { .unreadable($0) } ?? .readable,
                capabilities: capabilities, vendorUnread: waiting?.isEmpty == false ? .unknown : unread,
                cards: waiting, functions: functions))
    }

    // MARK: Actions

    public func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        .notSent(AgentFailure(.notSupported))
    }

    public func expandDetails(cardID: String) async -> ActionOutcome { .notDone(AgentFailure(.notSupported)) }

    public func answer(_ answer: CardAnswer) async -> ActionOutcome { .notDone(AgentFailure(.notSupported)) }

    public func prepare(_ cause: PrepareCause) async -> PrepareOutcome { .notNeeded }

    public func perform(_ request: FunctionRequest) async -> ActionOutcome {
        guard let path = DuetMenu.path(of: request.id) else { return .notDone(AgentFailure(.notSupported)) }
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

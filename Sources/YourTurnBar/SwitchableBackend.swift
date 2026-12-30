import AgentCore
import Foundation

/// Stands between a session and the real backend, which exists only while the agent is shown. So hiding
/// one agent restarts nothing else, and drafts, queues and running sends stay where they are.
actor SwitchableBackend: AgentBackend {
    nonisolated let identity: AgentIdentity
    private nonisolated let hub: Broadcast<AgentReading>
    private let make: @MainActor @Sendable () -> any AgentBackend
    private var isShown: Bool
    private var isStarted = false
    private var pace = PollingPace.background

    private var real: (any AgentBackend)?
    private var relay: Task<Void, Never>?
    private var relayed: AgentReading?
    /// Actions that the real backend has not finished.
    private var running = 0
    private var change: Task<Void, Never>?

    var isBusy: Bool { running > 0 }

    init(_ identity: AgentIdentity, isShown: Bool, make: @escaping @MainActor @Sendable () -> any AgentBackend) {
        self.identity = identity
        self.isShown = isShown
        self.make = make
        hub = Broadcast(keepAll: true)
    }

    nonisolated func readings() -> AsyncStream<AgentReading> { hub.stream() }

    func start() async {
        isStarted = true
        await settle()
    }

    func stop() async {
        isStarted = false
        await settle()
    }

    /// Returns when the real backend has started or has ended.
    func setShown(_ isShown: Bool) async {
        self.isShown = isShown
        await settle()
    }

    /// One change at a time: an agent never has two backends.
    private func settle() async {
        let earlier = change
        let mine = Task {
            await earlier?.value
            await self.apply()
        }
        change = mine
        await mine.value
    }

    private func apply() async {
        let isWanted = isShown && isStarted
        if isWanted, real == nil {
            let new = await make()
            real = new
            let readings = new.readings()
            relay = Task { [weak self] in
                for await reading in readings { await self?.take(reading) }
            }
            await new.setPace(pace)
            await new.start()
        } else if !isWanted, let old = real {
            // No new action gets in. One that runs is finished first, because its result matters.
            real = nil
            while running > 0 { try? await Task.sleep(nanoseconds: 20_000_000) }
            await old.stop()
            relay?.cancel()
            relay = nil
            relayed = nil
            hub.publish(.unreadable(identity.id, .notConnected, at: Date(), nextReadingBy: .distantFuture))
        }
    }

    private func take(_ reading: AgentReading) {
        relayed = reading
        hub.publish(reading)
    }

    func setPace(_ pace: PollingPace) async {
        self.pace = pace
        await real?.setPace(pace)
    }

    func refresh() async {
        guard let real else { return }
        await real.refresh()
        await catchUp(real)
    }

    // MARK: Actions

    private func run<T: Sendable>(_ missing: T, _ action: (any AgentBackend) async -> T) async -> T {
        guard let real else { return missing }
        running += 1
        defer { running -= 1 }
        let result = await action(real)
        await catchUp(real)
        return result
    }

    /// The reading that follows from an action has to be out before the result, here as well.
    private func catchUp(_ backend: any AgentBackend) async {
        guard relayed != nil else { return }
        for _ in 0..<100 {
            var latest: AgentReading?
            for await reading in backend.readings() { latest = reading; break }
            if latest == nil || latest == relayed { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        await run(.notSent(AgentFailure(.notSupported))) { await $0.send(message, permission: permission) }
    }
    func expandDetails(cardID: String) async -> ActionOutcome {
        await run(.notDone(AgentFailure(.notSupported))) { await $0.expandDetails(cardID: cardID) }
    }
    func answer(_ answer: CardAnswer) async -> ActionOutcome {
        await run(.notDone(AgentFailure(.notSupported))) { await $0.answer(answer) }
    }
    func perform(_ request: FunctionRequest) async -> ActionOutcome {
        await run(.notDone(AgentFailure(.notSupported))) { await $0.perform(request) }
    }
    func prepare(_ cause: PrepareCause) async -> PrepareOutcome {
        await run(.notNeeded) { await $0.prepare(cause) }
    }
}

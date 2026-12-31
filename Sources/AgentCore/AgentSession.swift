import Foundation

public enum SendResult: Hashable, Sendable {
    /// It left our side. `ConversationItem.vendorDelivery` says what the vendor made of it.
    case sent
    /// Kept here and sent when the agent can take it. See `SendPhase.queued`.
    case queued
    /// Not sent. Put the text back into the input field.
    case returned(AgentFailure)
    case uncertain
}

public enum UncertainVerdict: Hashable, Sendable { case wasSent, wasNotSent }

/// Joins one backend with the store. All rules that must hold for every vendor live here:
/// store replies at once, never offer an answered card again, never repeat an unclear action,
/// never let a silent backend look like "nothing new".
public actor AgentSession {
    public nonisolated let identity: AgentIdentity
    private nonisolated let hub: Broadcast<AgentState>
    private let backend: any AgentBackend
    private let store: any AgentStore
    private let archiveID: AgentID
    private let now: @Sendable () -> Date

    private var state: AgentState
    private var gate: SendGate = .unavailable
    private var archive = AgentArchive()
    private var cards: [CardState] = []
    private var lastCardReading: Date?
    /// The vendor's "Try again" stands below a message that was not confirmed, not below a failed turn.
    private var isRetryForDelivery = false
    private var submitting: [String: String] = [:]
    /// Attempts to open the details, by card id.
    private struct Expansion {
        var card: String
        var attempts = 0
        var isRunning = false
        var endedAt = Date.distantPast
        /// Pressed, effect unknown. The button also closes the details, so only look from now on.
        var isUncertain = false
    }
    private var expansions: [String: Expansion] = [:]
    private static let expandAttempts = 4
    private var inFlight: OutgoingMessage?
    private struct Queued {
        var message: OutgoingMessage
        var hold: QueueHold
        var knownItems: Set<UUID>
        var knownCards: [String: CardState]
        /// Why it could not go out yet when it was its turn, and how often that was tried again.
        var failure: AgentFailure?
        var tries = 0
        /// Only a later look at the vendor can say that it is possible now.
        var notBefore = Date.distantPast
    }
    private var queued: Queued?
    private static let queueRetries = 3
    /// The time of the reading that `gate` is from.
    private var gateReadAt = Date.distantPast
    private var queuedReplyToken: UUID?
    /// The last message was seen in the vendor's page while it was being sent, whatever the backend says.
    private var wasSeenWhileSending = false
    private var uncertain: OutgoingMessage?
    private var warmsUpAutomatically: Bool

    private var reader: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var warmUp: Task<Void, Never>?
    /// The pause between two automatic warm-ups. Cancelling it means: look again now.
    private var warmUpPause: Task<Void, Never>?
    private var warmUpResets = 0
    /// The pauses between automatic wakings for one message. After the last one only the user's button is left.
    private let wakePauses: [TimeInterval]
    /// Marked as not confirmed by us, only because the page did not show it or Muse was quit.
    private var assumedLost: UUID?
    /// How often a sleeping vendor was woken by itself for this message, and when it may happen again.
    private var wakes: (message: UUID, count: Int, next: Date)?
    /// Grows with every start and stop, so that an overtaken start does nothing.
    private var run = 0
    private var isStarted = false
    /// Until somebody says that the panel is closed.
    private var isShown = true
    private var readMessages = false
    private var lastArrival = Date.distantPast
    /// Until when the last look at the vendor counts. nil = not looked since the start.
    private var lookCountsUntil: Date?
    private var lastSendEnded = Date.distantPast
    private var quiescing: [UUID: CheckedContinuation<Void, Never>] = [:]

    public init(
        backend: any AgentBackend, store: any AgentStore, archiveID: AgentID? = nil,
        conversationName: String? = nil, warmsUpAutomatically: Bool = true, wakePauses: [TimeInterval] = [60, 300],
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.backend = backend
        self.store = store
        self.now = now
        self.wakePauses = wakePauses
        self.warmsUpAutomatically = warmsUpAutomatically
        identity = backend.identity
        self.archiveID = archiveID ?? backend.identity.id
        var initial = AgentState(identity: backend.identity)
        initial.conversationName = conversationName
        state = initial
        hub = Broadcast(initial, keepAll: false)
    }

    public nonisolated func states() -> AsyncStream<AgentState> { hub.stream() }
    public nonisolated var current: AgentState { hub.value ?? AgentState(identity: identity) }

    // MARK: Life cycle

    public func start() async {
        guard !isStarted else { return }
        isStarted = true
        run += 1
        let mine = run
        lookCountsUntil = nil
        let stored = await store.archive(of: archiveID)
        // A send may have ended while we waited. Then ours is newer.
        if stored.revision >= archive.revision { archive = stored }
        // A date that went through the file is off by a rounding error.
        if let last = archive.items.map(\.seenAt).max() { lastArrival = max(lastArrival, last.addingTimeInterval(0.001)) }
        // A send that was running when the app ended has an unknown result. One that is still running,
        // because only the session was restarted, will report its real result.
        if inFlight == nil, uncertain == nil,
            let open = archive.items.last(where: { $0.delivery == .sending || $0.delivery == .uncertain })
        {
            uncertain = OutgoingMessage(id: open.id, text: open.text)
            await change { $0.finishSend(open.id, .uncertain(AgentFailure(.timedOut))) }
        }
        await readStoreProblems()
        guard mine == run else { return }
        publish()
        let readings = backend.readings()
        reader = Task { [weak self] in
            for await reading in readings { await self?.take(reading) }
        }
        await backend.start()
    }

    /// Call `quiesce()` first: a backend may break off what is running. The session itself still takes
    /// the result and stores it.
    public func stop() async {
        isStarted = false
        run += 1
        reader?.cancel()
        watchdog?.cancel()
        warmUp?.cancel()
        warmUpPause?.cancel()
        reader = nil
        await backend.stop()
    }

    /// True while a send or a press is on its way to the vendor.
    public var isActing: Bool { inFlight != nil || !submitting.isEmpty }

    /// Waits until no send and no press is running, at most `limit` seconds. Returns whether that was
    /// reached. Does not touch the queue and does not stop anything. When it returns, the archive holds
    /// the result. The task that called `send` may still have to run its next line.
    @discardableResult
    public func quiesce(limit: TimeInterval = 15) async -> Bool {
        guard isActing else { return true }
        let id = UUID()
        let timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, min(limit, 3600)) * 1_000_000_000))
            await self?.endQuiesce(id)
        }
        await withCheckedContinuation { quiescing[id] = $0 }
        timeout.cancel()
        return !isActing
    }

    private func endQuiesce(_ id: UUID) { quiescing.removeValue(forKey: id)?.resume() }

    private func actionEnded() {
        guard !isActing else { return }
        for id in Array(quiescing.keys) { endQuiesce(id) }
    }

    public func setPace(_ pace: PollingPace) async {
        isShown = pace == .watching
        // What was held back: when it was last read.
        if isShown, isStarted { publish() }
        await backend.setPace(pace)
    }
    public func refresh() async { await backend.refresh() }
    public func setWarmsUpAutomatically(_ on: Bool) {
        if on != warmsUpAutomatically { resetWarmUp() }
        warmsUpAutomatically = on
        publish()
        scheduleWarmUp()
    }

    // MARK: Reading

    private func take(_ reading: AgentReading) async {
        guard reading.agent == identity.id, isStarted else { return }
        state.link = reading.link
        state.capabilities = reading.capabilities
        state.activity = reading.activity
        state.vendorUnread = reading.vendorUnread
        state.fetchWait = reading.fetchWait
        state.blockers = reading.blockers
        let isBlocked = reading.blockers.contains { if case .dialog = $0 { return true } else { return false } }
        state.blockedSince = isBlocked ? (state.blockedSince ?? reading.capturedAt) : nil
        state.functions = reading.functions
        gate = reading.sendGate
        gateReadAt = reading.capturedAt
        queuedReplyToken = reading.queuedSendToken
        switch reading.link {
        case .readable: state.lastReadAt = reading.capturedAt
        case .partial where reading.messages != nil || reading.cards != nil: state.lastReadAt = reading.capturedAt
        case .partial, .connecting, .unreadable: break
        }
        readMessages = reading.messages != nil
        // Something that was not there on the look before this one has just happened.
        let isWatched = lookCountsUntil.map { reading.capturedAt <= $0 } ?? false
        if var messages = reading.messages {
            let time = reading.capturedAt
            // After a restart the backend shows its last reading again. That is no second arrival.
            // Items carry the time of their reading, so this holds for a new session as well.
            if messages.newArrival {
                messages.newArrival = time > lastArrival
                lastArrival = max(lastArrival, time)
            }
            let window = messages
            // Something that has just arrived is new even after a break.
            let isTimeKnown = lookCountsUntil.map { time <= $0 || window.newArrival } ?? false
            await change {
                $0.merge(window, now: time, isTimeKnown: isTimeKnown, vendorUnread: reading.vendorUnread, delivery: reading.delivery)
            }
            if let open = uncertain, !archive.isSendOpen(open.id) { uncertain = nil }
        }
        // Without messages only a complete look says that there were none.
        if reading.link == .readable || reading.messages != nil {
            lookCountsUntil = max(reading.nextReadingBy, reading.capturedAt.addingTimeInterval(60))
        }
        // A reading from before the end of a send may still speak about the message before.
        if inFlight == nil, reading.capturedAt >= lastSendEnded {
            var delivery = reading.delivery
            // Muse was restarted between two looks and has dropped it.
            // Only our guess about the last message, and only until Muse says something itself.
            if delivery != .unknown || archive.items.last(where: { $0.author == .user })?.id != assumedLost { assumedLost = nil }
            if delivery == .unknown, let messages = reading.messages {
                if let undelivered {
                    let place = place(of: undelivered, in: messages)
                    if place == .gone || place == .unknown && isTooOld(undelivered, at: reading.capturedAt) {
                        (delivery, assumedLost) = (.notConfirmed, undelivered)
                    } else if place == .unknown, let mark = archive.items.first(where: { $0.id == undelivered })?.vendorDelivery {
                        // Loading, or another part: that says nothing. It stays on its way.
                        delivery = mark
                    }
                } else if let id = assumedLost, place(of: id, in: messages) == .shown {
                    // It is there after all, and Muse has nothing to say about it.
                    (delivery, assumedLost) = (.delivered, nil)
                }
            }
            let word = delivery
            var preview = archive
            preview.setDelivery(word, read: readMessages, at: reading.capturedAt, isTimeKnown: isWatched)
            if preview != archive {
                await change {
                    $0.setDelivery(word, read: reading.messages != nil, at: reading.capturedAt, isTimeKnown: isWatched)
                }
            }
        }
        switch reading.link {
        case .unreadable(.notRunning), .unreadable(.helperNotRunning):
            // Nothing can be pressed any more. A card that survives is read again after the start.
            cards = []
            lastCardReading = nil
            lookCountsUntil = nil
            // Muse drops what it had not delivered when it quits. Without this it would look sent.
            if let undelivered, inFlight == nil {
                assumedLost = undelivered
                let time = reading.capturedAt
                await change { $0.setDelivery(.notConfirmed, read: false, at: time, isTimeKnown: isWatched) }
            }
            // The next helper is another one. What failed with this one says nothing about it.
            resetWarmUp()
        case .unreadable(.notConnected):
            lookCountsUntil = nil
            resetWarmUp()
        default: break
        }
        if let read = reading.cards {
            isRetryForDelivery = reading.delivery == .notConfirmed
            takeCards(read, at: reading.capturedAt)
            if reading.link == .readable, !archive.answered.isEmpty {
                let time = reading.capturedAt
                await change { $0.forgetVanishedAnswers(visible: read, at: time) }
            }
        }
        if gate == .open { resetWarmUp() }
        guard isStarted else { return }
        startWatchdog(reading)
        publish()
        scheduleWarmUp()
        // Not awaited: the next reading must be stored even while a send or an expansion is running.
        Task {
            await expandHiddenDetails()
            await flushQueue()
        }
    }

    private func takeCards(_ read: [ActionCard], at time: Date) {
        let previous = cards
        let done = Set(previous.filter { Self.isAnswered(progress(of: $0.card)) }.map(\.id))
        let notSeenAt = lastCardReading
        lastCardReading = time
        cards = read.map { card in
            // The next request must not inherit the age of an answered one.
            let isOpen = progress(of: card) == .open
            func isSame(_ old: CardState) -> Bool { !(isOpen && done.contains(old.id)) }
            if let known = previous.first(where: { $0.id == card.id && isSame($0) }) {
                return CardState(card: card, firstSeenAt: known.firstSeenAt, notSeenAt: known.notSeenAt)
            }
            // The vendor redrew the same card under a new id.
            if !card.hasStableIdentity,
                let moved = previous.first(where: { old in
                    isSame(old) && old.card.baseFingerprint == card.baseFingerprint && !read.contains { $0.id == old.id }
                })
            {
                return CardState(card: card, firstSeenAt: moved.firstSeenAt, notSeenAt: moved.notSeenAt)
            }
            return CardState(card: card, firstSeenAt: time, notSeenAt: notSeenAt)
        }
        expansions = expansions.filter { id, _ in read.contains { $0.id == id } }
    }

    private func progress(of card: ActionCard) -> CardProgress {
        if let option = submitting[card.id] { return .submitting(optionID: option) }
        // Same appearance and same words. An id that now shows other words is a new card.
        if let record = archive.answered.last(where: { $0.cardID == card.id && $0.baseFingerprint == card.baseFingerprint }) {
            if record.showsOtherDetails(card) || isAskedAgain(card, record) { return .open }
            return record.isCertain ? .answered(record) : .uncertain(record)
        }
        if let key = card.continuityKey,
            let record = archive.answered.last(where: {
                $0.describes(card) && ($0.continuityKey == key || $0.continuityKey == nil && $0.cardID.hasPrefix("duet-question."))
            })
        {
            if let turn = card.duetTurn, let previous = record.duetTurn {
                if turn.follows(previous) { return .open }
                if turn.matches(previous) { return record.isCertain ? .answered(record) : .uncertain(record) }
            }
            return .looksAnswered(record)
        }
        if !card.hasStableIdentity, let record = archive.answered.last(where: { $0.describes(card) }) {
            // The answered one is gone, so this is the next request.
            if !record.staysAfterAnswer, record.isPressed { return .open }
            return .looksAnswered(record)
        }
        return .open
    }

    /// The press took effect, so its button was off or gone. A later reading that shows it on again, in the
    /// same place, shows the next request.
    private func isAskedAgain(_ card: ActionCard, _ record: AnsweredCard) -> Bool {
        guard card.kind == .approval, !record.staysAfterAnswer, record.isPressed,
            let lastCardReading, lastCardReading > record.answeredAt
        else { return false }
        return card.options.first { $0.id == record.optionID }?.isEnabled ?? false
    }

    private static func isAnswered(_ progress: CardProgress) -> Bool {
        switch progress {
        case .answered, .uncertain: return true
        case .open, .submitting, .looksAnswered: return false
        }
    }

    private func startWatchdog(_ reading: AgentReading) {
        watchdog?.cancel()
        watchdog = nil
        guard reading.nextReadingBy < .distantFuture else { return }
        let wait = max(0, reading.nextReadingBy.timeIntervalSince(now()))
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(min(wait, 86_400) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.markStale()
        }
    }

    private func markStale() {
        // A known problem says more than "stale".
        if case .unreadable = state.link { return }
        state.link = .unreadable(.stale)
        state.activity = .unknown
        gate = .unavailable
        publish()
    }

    private func expandHiddenDetails() async {
        guard state.capabilities.has(.expandDetails) else { return }
        for id in cards.map(\.id) {
            guard let card = cards.first(where: { $0.id == id })?.card, needsExpansion(card) else { continue }
            var expansion = expansions[id].flatMap { $0.card == card.baseFingerprint ? $0 : nil } ?? Expansion(card: card.baseFingerprint)
            // Only a reading from after the last attempt shows that it did not help.
            guard !expansion.isRunning, !expansion.isUncertain, expansion.attempts < Self.expandAttempts,
                let lastCardReading, lastCardReading > expansion.endedAt
            else { continue }
            expansion.attempts += 1
            expansion.isRunning = true
            expansions[id] = expansion
            let outcome = await backend.expandDetails(cardID: id)
            expansion.isRunning = false
            expansion.endedAt = now()
            if case .uncertain = outcome { expansion.isUncertain = true }
            // Gone or replaced meanwhile: the new entry counts.
            if expansions[id]?.card == expansion.card { expansions[id] = expansion }
            if expansion.isUncertain { await backend.refresh() }
        }
    }

    private func needsExpansion(_ card: ActionCard) -> Bool {
        guard card.details == .collapsed else { return false }
        switch progress(of: card) {
        case .open: return true
        case .submitting: return false
        case .looksAnswered(let record): return !record.staysAfterAnswer
        case .answered(let record), .uncertain(let record):
            // The details were open when it was answered. Closed now, it may be the next request.
            guard !record.staysAfterAnswer, record.role != nil, let lastCardReading else { return false }
            return record.fingerprint != card.fingerprint && lastCardReading > record.answeredAt
        }
    }

    private func change(_ body: @escaping @Sendable (inout AgentArchive) -> Void) async {
        let changed = await store.update(archiveID) { archive -> AgentArchive in
            let before = archive
            body(&archive)
            if archive != before { archive.revision += 1 }
            return archive
        }
        if changed.revision >= archive.revision { archive = changed }
        await readStoreProblems()
    }

    private func readStoreProblems() async {
        state.saveProblem = await store.saveProblem(of: archiveID)
        state.loadProblem = await store.loadProblem(of: archiveID)
    }

    /// The user has seen that the stored history was damaged.
    public func acknowledgeLoadProblem() async {
        await store.acknowledgeLoadProblem(of: archiveID)
        await readStoreProblems()
        publish()
    }

    private func publish() {
        state.items = archive.items
        state.cards = cards.map { card in
            var shown = card
            shown.progress = progress(of: card.card)
            return shown
        }
        matchRetryCard()
        state.send = phase
        state.isAsleep = gate == .locked(.asleep)
        state.wakingUpSince = gate == .locked(.wakingUp) ? state.wakingUpSince ?? now() : nil
        state.attention = AttentionRules.derive(state)
        // With nobody looking, the time of the reading alone is no news: everybody who gets a state draws again.
        // An unread mark is shown only after some time, so then the states go on.
        if !isShown, state.vendorUnread != .some, var last = hub.value {
            last.lastReadAt = state.lastReadAt
            if last == state { return }
        }
        hub.publish(state)
    }

    /// A "Try again" card and the note about the user's last message are shown as one thing.
    private func matchRetryCard() {
        guard let index = state.items.lastIndex(where: { $0.author == .user }), state.items[index].isUnconfirmed else { return }
        for place in state.cards.indices where state.cards[place].card.kind == .retry {
            guard isRetryForDelivery else {
                // It repeats something else. The stored note is shown again when this card is gone.
                state.items[index].vendorDelivery = nil
                return
            }
            // Seen before this card, for example before a restart of this app.
            if let since = state.items[index].unconfirmedSince, state.items[index].isUnconfirmedTimeKnown,
                !state.items[index].isSettled, since < state.cards[place].firstSeenAt
            {
                state.cards[place].firstSeenAt = since
                state.cards[place].notSeenAt = min(state.cards[place].notSeenAt ?? since, since)
            }
        }
    }

    private var phase: SendPhase {
        if let inFlight { return .sending(inFlight) }
        if let uncertain { return .uncertain(uncertain) }
        if let queued {
            var shown = queued.message
            if identity.id == .duet { shown.queuedSendToken = queuedReplyToken }
            return .queued(shown, queued.hold)
        }
        switch gate {
        case .open: return .ready
        case .locked(let lock): return .locked(lock)
        case .unavailable: return .unavailable
        }
    }

    // MARK: Sending

    /// Call only when the user pressed send.
    public func send(_ text: String, permission: SideEffectPermission = .invisibleOnly) async -> SendResult {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .returned(AgentFailure(.textRejected)) }
        guard inFlight == nil, uncertain == nil, queued == nil else { return .returned(AgentFailure(.busy)) }
        let message = OutgoingMessage(text: text)
        // What arrives while it is on its way came after it was written.
        let entry = entry(message, .waitingForWarmUp)
        switch gate {
        case .unavailable:
            return .returned(AgentFailure(.cannotRead))
        case .locked(.blocked(let blocker)):
            return .returned(AgentFailure(Self.code(for: blocker)))
        case .locked(let lock):
            if case .briefFlash = permission { return await transmitOrWait(entry, permission) }
            // A failed attempt for an earlier message says little about this one.
            if lock == .asleep { resetWarmUp() }
            enqueue(message, lock == .needsWarmUp || lock == .asleep || lock == .wakingUp ? .waitingForWarmUp : .waitingForReply)
            publish()
            scheduleWarmUp()
            return .queued
        case .open:
            return await transmitOrWait(entry, permission)
        }
    }

    /// A vendor that has to be opened once first, unnoticed until now: the message waits for that.
    private func transmitOrWait(_ entry: Queued, _ permission: SideEffectPermission) async -> SendResult {
        let result = await transmit(entry.message, permission)
        guard case .returned(let failure) = result, failure.code == .needsWarmUp, !wasSeenWhileSending, queued == nil else { return result }
        queued = entry
        queued?.failure = failure
        queued?.notBefore = lastSendEnded
        publish()
        return .queued
    }

    /// Takes the queued text back into the input field.
    public func cancelQueued() -> String? {
        defer {
            queued = nil
            // Nobody waits any more, so nothing is woken.
            if gate == .locked(.asleep), !wantsWarmUp { resetWarmUp() }
            publish()
        }
        return queued?.message.text
    }

    /// The user wants the queued message out now, knowing about the flash or the question that came in between.
    public func sendQueuedNow(permission: SideEffectPermission, expecting shown: OutgoingMessage? = nil) async -> SendResult {
        guard inFlight == nil, uncertain == nil, let waiting = queued else { return .returned(AgentFailure(.busy)) }
        var message = waiting.message
        if identity.id == .duet, waiting.hold == .agentAskedMeanwhile || hasNewQuestion(since: waiting) {
            hold(.agentAskedMeanwhile)
            return .queued
        }
        if identity.id == .duet, gate != .open {
            if case .locked(.blocked(let blocker)) = gate { return .returned(AgentFailure(Self.code(for: blocker))) }
            return .returned(AgentFailure(gate == .unavailable ? .cannotRead : .busy))
        }
        if identity.id == .duet {
            guard let token = queuedReplyToken, waiting.hold != .replyNotReadable else {
                hold(.replyNotReadable)
                return .queued
            }
            if let shown, shown.id != message.id || shown.queuedSendToken != token { return .queued }
            message.queuedSendToken = token
        }
        queued = nil
        let result = await transmit(message, permission)
        if case .returned(let failure) = result {
            // Nothing visible was allowed, and the vendor has to be prepared first: that comes next.
            let waits =
                failure.code == .needsWarmUp && (permission == .invisibleOnly || permission == .evenIfAsleep) && !wasSeenWhileSending
            if identity.id == .duet {
                queued = waiting
                queued?.message = message
                queued?.hold = hasNewQuestion(since: waiting) ? .agentAskedMeanwhile : .failed(failure)
            } else {
                enqueue(message, waits ? .waitingForWarmUp : .failed(failure))
            }
            if waits {
                queued?.failure = failure
                queued?.notBefore = lastSendEnded
            }
            publish()
            scheduleWarmUp()
            return .queued
        }
        return result
    }

    /// Returns the text if it has to go back into the input field.
    public func resolveUncertain(_ verdict: UncertainVerdict) async -> String? {
        guard let message = uncertain else { return nil }
        uncertain = nil
        await change {
            $0.finishSend(message.id, verdict == .wasSent ? .sent : .notSent(AgentFailure(.timedOut)))
        }
        publish()
        return verdict == .wasNotSent ? message.text : nil
    }

    private func enqueue(_ message: OutgoingMessage, _ hold: QueueHold) { queued = entry(message, hold) }

    private func entry(_ message: OutgoingMessage, _ hold: QueueHold) -> Queued {
        Queued(
            message: message, hold: hold, knownItems: Set(archive.items.map(\.id)),
            knownCards: Dictionary(state.cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    private func transmit(_ message: OutgoingMessage, _ permission: SideEffectPermission) async -> SendResult {
        inFlight = message
        let time = now()
        await change { $0.beginSend(message, now: time) }
        publish()
        let outcome = await backend.send(message, permission: permission)
        wasSeenWhileSending = !archive.isSendOpen(message.id)
        await change { $0.finishSend(message.id, outcome) }
        inFlight = nil
        lastSendEnded = now()
        defer {
            publish()
            actionEnded()
        }
        switch outcome {
        case .sent: return .sent
        case .notSent(let failure): return .returned(failure)
        case .uncertain:
            // A reading may have shown the message in the meantime.
            if !archive.isSendOpen(message.id) { return .sent }
            uncertain = message
            return .uncertain
        }
    }

    private func flushQueue() async {
        guard isStarted, let waiting = queued, inFlight == nil, uncertain == nil else { return }
        if identity.id == .duet, hasNewQuestion(since: waiting) {
            return hold(.agentAskedMeanwhile)
        }
        if identity.id == .duet, gate != .open, waiting.hold == .awaitingConfirmation {
            return hold(.waitingForReply)
        }
        guard gate == .open,
            // The message before is still on its way. This one must not overtake it.
            undelivered == nil, gateReadAt > waiting.notBefore
        else { return }
        switch waiting.hold {
        case .waitingForReply, .waitingForWarmUp, .replyNotReadable, .awaitingConfirmation: break
        case .failed where identity.id == .duet:
            if let token = queuedReplyToken, token != waiting.message.queuedSendToken { return hold(.awaitingConfirmation) }
            return
        case .agentAskedMeanwhile, .failed: return
        }
        // The backend was sure that it did not go out, but by now the page has these words. The user decides.
        if let failure = waiting.failure, isShown(waiting) { return hold(.failed(failure)) }
        let news = archive.items.filter { !waiting.knownItems.contains($0.id) && $0.author != .user }
        if identity.id != .duet,
            news.contains(where: \.looksLikeQuestion)
                || cards.contains(where: {
                    $0.card.kind != .retry && $0.card.kind != .reference && isNew($0.card, comparedTo: waiting.knownCards[$0.id])
                })
        {
            return hold(.agentAskedMeanwhile)
        }
        if identity.id == .duet {
            // Duet exposes no signal that rules out a follow-up question. A settled reply only
            // enables review. The user must choose Send after seeing what arrived.
            if queuedReplyToken != nil { return hold(.awaitingConfirmation) }
            if state.link.problem == .interfaceChanged(code: "duet-message-rows") { return hold(.replyNotReadable) }
            return hold(.waitingForReply)
        }
        var hasReply = !news.isEmpty
        switch waiting.hold {
        case .waitingForReply:
            // The reply may have been stored before the message was written, while sending was still locked.
            // What stands above our last message is not its reply.
            if let lastSent = archive.items.lastIndex(where: { $0.delivery == .sent }) {
                hasReply = archive.items[lastSent...].contains { $0.author != .user }
            }
            if !hasReply, state.vendorUnread == .some || !readMessages { return hold(.replyNotReadable) }
        case .waitingForWarmUp:
            // No reply is due, so only a sign of one counts.
            if !hasReply, state.vendorUnread == .some { return hold(.replyNotReadable) }
        default:
            if !hasReply { return }
        }
        queued = nil
        if case .returned(let failure) = await transmit(waiting.message, .invisibleOnly) {
            if Self.isNotYetPossible(failure), !wasSeenWhileSending, waiting.tries < Self.queueRetries {
                // It keeps its place, and with it what was known when it was written.
                queued = waiting
                queued?.failure = failure
                queued?.tries += 1
                queued?.notBefore = lastSendEnded
            } else {
                enqueue(waiting.message, .failed(failure))
            }
            publish()
        }
    }

    /// It did not even begin, because the vendor was not ready. Only for `.notSent`, never for `.uncertain`.
    private static func isNotYetPossible(_ failure: AgentFailure) -> Bool {
        switch failure.code {
        case .vendorWindowOnScreen, .needsWarmUp, .controlDisabled, .cannotRead, .busy: return true
        default: return false
        }
    }

    private func hasNewQuestion(since waiting: Queued) -> Bool {
        archive.items.contains { !waiting.knownItems.contains($0.id) && $0.looksLikeQuestion }
            || cards.contains { shown in
                shown.card.kind != .retry && shown.card.kind != .reference && !Self.isAnswered(progress(of: shown.card))
                    && isNew(shown.card, comparedTo: waiting.knownCards[shown.id])
            }
    }

    private func isShown(_ waiting: Queued) -> Bool {
        let words = AgentArchive.plainDigest(waiting.message.text)
        return archive.items.contains {
            !waiting.knownItems.contains($0.id) && $0.author != .agent && AgentArchive.plainDigest($0.text) == words
        }
    }

    private func hold(_ reason: QueueHold) {
        guard queued?.hold != reason else { return }
        queued?.hold = reason
        publish()
    }

    /// The same id may show another request later. Details that were only opened are not a new one.
    private func isNew(_ card: ActionCard, comparedTo old: CardState?) -> Bool {
        guard let old, old.card.baseFingerprint == card.baseFingerprint else { return true }
        if Self.isAnswered(old.progress), progress(of: card) == .open { return true }
        let known = old.card
        if case .shown = known.details, case .shown = card.details { return known.details != card.details }
        return false
    }

    private static func code(for blocker: Blocker) -> AgentFailure.Code {
        switch blocker {
        case .dialog: return .dialogOpen
        case .vendorWindowOnScreen: return .vendorWindowOnScreen
        case .foreignDraft: return .foreignDraft
        }
    }

    // MARK: Cards

    /// Call only from the click on this exact card.
    public func answer(_ answer: CardAnswer) async -> ActionOutcome {
        guard submitting.isEmpty else { return .notDone(AgentFailure(.busy)) }
        let card = cards.first { $0.id == answer.cardID }?.card
        if let refusal = CardGuard.refusal(answer, current: card, now: now()) { return .notDone(refusal) }
        guard let card, let option = card.options.first(where: { $0.id == answer.optionID }) else {
            return .notDone(AgentFailure(.cardGone))
        }
        switch progress(of: card) {
        case .open: break
        case .looksAnswered where identity.id != .duet && answer.treatAsNew: break
        case .looksAnswered, .answered, .uncertain, .submitting: return .notDone(AgentFailure(.cardAnswered))
        }
        submitting[card.id] = option.id
        publish()
        let outcome = await backend.answer(answer)
        let time = now()
        switch outcome {
        case .done:
            await change { $0.recordAnswer(AnsweredCard(card: card, option: option, answeredAt: time, isCertain: true)) }
        case .uncertain:
            await change { $0.recordAnswer(AnsweredCard(card: card, option: option, answeredAt: time, isCertain: false)) }
        case .notDone: break
        }
        submitting[card.id] = nil
        // Whatever this id shows next has its own attempts.
        expansions[card.id] = nil
        publish()
        actionEnded()
        return outcome
    }

    // MARK: Other actions

    public func perform(_ request: FunctionRequest) async -> ActionOutcome {
        guard request.gesture.isFresh(at: now()) else { return .notDone(AgentFailure(.gestureExpired)) }
        guard let function = state.functions.first(where: { $0.id == request.id }) else {
            return .notDone(AgentFailure(.notSupported))
        }
        if case .unavailable = function.availability { return .notDone(AgentFailure(.notSupported)) }
        guard function.token == request.token else { return .notDone(AgentFailure(.cardChanged)) }
        guard !function.needsSecondClick || request.confirmedTwice else { return .notDone(AgentFailure(.needsSecondClick)) }
        return await backend.perform(request)
    }

    /// The user asked to make sending possible now.
    public func prepare(_ gesture: UserGesture) async -> PrepareOutcome { await runPrepare(.user(gesture)) }

    private func runPrepare(_ cause: PrepareCause) async -> PrepareOutcome {
        guard state.preparation != .running else { return .deferred(retryAfter: 5) }
        // An automatic attempt mostly just waits. Only the backend knows when it really starts.
        // A reason that was given stays until there is another answer.
        if cause != .automatic {
            state.preparation = .running
        } else if case .waiting = state.preparation {
        } else {
            state.preparation = .waitingForQuietMoment
        }
        publish()
        let outcome = await backend.prepare(cause)
        switch outcome {
        case .ready, .notNeeded: state.preparation = .none
        case .deferred: state.preparation = .waitingForQuietMoment
        case .waiting(let reason, _): state.preparation = .waiting(reason)
        case .failed(let failure): state.preparation = .failed(failure)
        }
        publish()
        return outcome
    }

    /// A cold vendor is prepared at any time. A sleeping one is only woken for a message of the user.
    private var wantsWarmUp: Bool {
        switch gate {
        case .locked(.needsWarmUp): return true
        case .locked(.asleep):
            switch queued?.hold {
            case .waitingForReply, .waitingForWarmUp, .replyNotReadable: return true
            // Waking would not send it. The user decides first.
            case .awaitingConfirmation, .agentAskedMeanwhile, .failed: return false
            case nil: return undelivered != nil
            }
        default: return false
        }
    }

    /// The user's last message, if the vendor is still trying to deliver it.
    private var undelivered: UUID? {
        guard let item = archive.items.last(where: { $0.author == .user }), case .pending? = item.vendorDelivery else { return nil }
        return item.id
    }

    private enum Place { case shown, gone, unknown }

    /// Muse itself tries for about 300 s.
    private func isTooOld(_ id: UUID, at time: Date) -> Bool {
        guard case .pending(let since)? = archive.items.first(where: { $0.id == id })?.vendorDelivery else { return false }
        return time.timeIntervalSince(since) > 600
    }

    /// Whether the page shows the user's last message. The words alone prove nothing, an older one may have the same.
    /// It has to stand below the messages that are stored above it. If those are not there, the page says nothing.
    private func place(of id: UUID, in window: MessageWindow) -> Place {
        guard let index = archive.items.firstIndex(where: { $0.id == id }) else { return .unknown }
        if archive.showsReply(to: index, window.messages) { return .shown }
        // What hung as well may be there or not.
        func isSure(_ item: ConversationItem) -> Bool { item.vendorDelivery == nil || item.vendorDelivery == .delivered }
        func words(_ text: String) -> String { AgentArchive.plainDigest(text) }
        let ours = words(archive.items[index].text), shown = window.messages.map { words($0.text) }
        func isOurs(_ at: Int) -> Bool { shown[at] == ours && window.messages[at].author != .agent }

        let above = archive.items[..<index].filter(isSure).map { words($0.text) }
        guard !above.isEmpty else {
            let isOnly = !archive.items.contains { $0.id != id && $0.author != .agent && words($0.text) == ours }
            return isOnly && shown.indices.contains(where: isOurs) ? .shown : .unknown
        }
        // As many of them as it takes to mean only this place.
        let others = above + archive.items[(index + 1)...].filter(isSure).map { words($0.text) }
        func isUnique(_ run: [String]) -> Bool {
            (0...(others.count - run.count)).filter { others[$0..<($0 + run.count)].elementsEqual(run) }.count == 1
        }
        guard let run = (min(2, above.count)...above.count).lazy.map({ Array(above.suffix($0)) }).first(where: isUnique) else {
            return .unknown
        }

        let unsure = archive.items[..<index].filter { !isSure($0) }.map { words($0.text) }
        /// Where the run ends that begins here.
        func end(from start: Int) -> Int? {
            var next = 0
            for at in start..<shown.count {
                if shown[at] == run[next] {
                    next += 1
                    if next == run.count { return at + 1 }
                } else if next == 0 || !unsure.contains(shown[at]) {
                    return nil
                }
            }
            return nil
        }
        guard let below = shown.indices.reversed().lazy.compactMap(end).first else { return .unknown }
        let found = (below..<shown.count).filter(isOurs).count
        if found == 0 { return .gone }
        // Only those that stand between that place and ours can be mistaken for it.
        let between = archive.items[..<index].reversed().prefix { !isSure($0) }.filter { words($0.text) == ours }.count
        return found > between ? .shown : .unknown
    }

    /// The automatic wakings for the waiting message. nil if this vendor is not asleep, but cold.
    private var wakesSoFar: (message: UUID, count: Int, next: Date)? {
        guard gate == .locked(.asleep), let message = queued?.message.id ?? undelivered else { return nil }
        return wakes.flatMap { $0.message == message ? $0 : nil } ?? (message, 0, .distantPast)
    }
    /// Only the user's button is left.
    private var hasGivenUpWaking: Bool { wakesSoFar.map { $0.count > wakePauses.count } ?? false }

    private func scheduleWarmUp() {
        guard isStarted, warmsUpAutomatically, warmUp == nil, wantsWarmUp, !hasGivenUpWaking else { return }
        warmUp = Task { [weak self] in await self?.runWarmUp() }
    }

    /// Forgets a failed or postponed attempt, so that the next one is not blocked by it.
    private func resetWarmUp() {
        warmUpResets += 1
        warmUpPause?.cancel()
        if state.preparation != .running { state.preparation = .none }
    }

    private func pauseWarmUp(_ seconds: TimeInterval) async {
        guard !Task.isCancelled else { return }
        let pause = Task<Void, Never> { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        warmUpPause = pause
        await pause.value
        warmUpPause = nil
    }

    private func runWarmUp() async {
        while !Task.isCancelled, warmsUpAutomatically, wantsWarmUp, !hasGivenUpWaking {
            let resets = warmUpResets, soFar = wakesSoFar
            if let left = soFar?.next.timeIntervalSince(now()), left > 0 {
                await pauseWarmUp(left)
                continue
            }
            let outcome = await runPrepare(.automatic)
            if let soFar {
                if case .deferred = outcome {
                } else if case .waiting = outcome {
                } else {
                    let pause = wakePauses.indices.contains(soFar.count) ? wakePauses[soFar.count] : 0
                    wakes = (soFar.message, soFar.count + 1, now().addingTimeInterval(pause))
                    if case .failed = outcome { continue }
                }
            }
            switch outcome {
            case .deferred(let seconds), .waiting(_, let seconds):
                if resets == warmUpResets { await pauseWarmUp(max(1, min(seconds, 3600))) }
                continue
            case .failed:
                // One failed attempt was visible. Do not repeat it every few seconds.
                if resets == warmUpResets { await pauseWarmUp(600) }
                continue
            case .ready, .notNeeded: break
            }
            break
        }
        warmUp = nil
        if !wantsWarmUp, state.preparation != .running { state.preparation = .none }
        publish()
    }

    public func markRead() async {
        guard archive.items.contains(where: { !$0.isRead }) else { return }
        await change { $0.markAllRead() }
        publish()
    }

    /// "Dismiss": the question needs no answer.
    public func settle(_ item: UUID) async {
        await change { $0.settle(item) }
        publish()
    }

    /// "Mark as Done" on a card that is finished elsewhere, or "Dismiss" on a failed turn. Presses nothing.
    /// `fingerprint` is that of the card that was shown. If the card is gone, shows something else by now
    /// or is being answered, nothing happens and the result is false.
    @discardableResult
    public func settle(card id: String, fingerprint: String) async -> Bool {
        guard submitting[id] == nil, let card = cards.first(where: { $0.id == id })?.card,
            card.fingerprint == fingerprint
        else { return false }
        let time = now()
        await change { $0.recordAnswer(AnsweredCard(card: card, option: nil, answeredAt: time, isCertain: true)) }
        publish()
        return true
    }

    public func clearHistory() async {
        await store.clearHistory(archiveID)
        archive = await store.archive(of: archiveID)
        uncertain = nil
        await readStoreProblems()
        publish()
    }
}

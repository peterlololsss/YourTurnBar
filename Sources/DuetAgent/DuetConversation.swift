import AgentCore
import AXKit
import Dispatch
import Foundation

/// Reads a pinned Duet channel through its existing native window. Polling never opens or raises it.
public actor DuetConversation: AgentBackend {
    public nonisolated let identity = AgentIdentity.duet
    private nonisolated let queue = DispatchSerialQueue(label: "YourTurnBar.DuetConversation", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private nonisolated let hub = Broadcast<AgentReading>(keepAll: true)
    private let channel: String

    private var pace = PollingPace.background
    private var polling: Task<Void, Never>?
    private var historyPID: pid_t?
    private struct QueueSnapshot {
        let token = UUID()
        let window: AXElement
        let messages: [ObservedMessage]

        func matches(_ page: DuetWindow) -> Bool {
            page.window == window && !page.working && page.hasVisualOrder && page.history.releaseReply != nil && page.messages == messages
        }
    }
    private var queueSnapshot: QueueSnapshot?
    private var sendAttempts = Set<UUID>()
    private var eagerUntil = Date.distantPast
    private var workingSince: Date?
    private var transitionUntil = Date.distantPast
    private var pressedQuestionIDs = Set<String>()
    private var answerInProgress = false

    public init(channel: String) {
        self.channel = channel
    }

    deinit { polling?.cancel() }

    public nonisolated func readings() -> AsyncStream<AgentReading> { hub.stream() }

    public func start() async {
        guard polling == nil else { return }
        refreshReading()
        schedule()
    }

    public func stop() async {
        polling?.cancel()
        polling = nil
        queueSnapshot = nil
    }

    public func setPace(_ pace: PollingPace) async {
        guard pace != self.pace else { return }
        self.pace = pace
        if polling != nil {
            extendReadingDeadline()
            schedule(immediate: true)
        }
    }

    private func schedule(immediate: Bool = false) {
        polling?.cancel()
        polling = Task { [weak self] in
            if immediate, !Task.isCancelled { await self?.refresh() }
            while let seconds = await self?.interval, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
        }
    }

    private var interval: TimeInterval {
        if pace == .resting { return 30 }
        if Date() < eagerUntil { return 1 }
        return pace == .watching ? 2 : 8
    }

    public func refresh() async { refreshReading() }

    private func refreshReading() {
        let result = DuetWindow.read(channel: channel)
        if !Task.isCancelled { publish(result) }
    }

    private func extendReadingDeadline() {
        guard var reading = hub.value else { return }
        reading.nextReadingBy = Date().addingTimeInterval(interval + 7)
        reading.messages = nil
        reading.cards = nil
        reading.delivery = .unknown
        hub.publish(reading)
    }

    private func publish(_ result: Result<DuetWindow, DuetWindow.Failure>) {
        let now = Date()
        let next = now.addingTimeInterval(interval + 7)
        switch result {
        case .failure(let failure):
            queueSnapshot = nil
            if now < transitionUntil, failure == .timedOut || failure == .interfaceChanged,
                var previous = hub.value, previous.link == .readable
            {
                previous.capturedAt = now
                previous.nextReadingBy = next
                previous.messages = nil
                previous.cards = nil
                previous.delivery = .unknown
                previous.queuedSendToken = nil
                previous.sendGate = .locked(.awaitingReply(since: workingSince ?? now))
                hub.publish(previous)
                return
            }
            workingSince = nil
            let reason: UnreadableReason
            switch failure {
            case .notRunning: reason = .notRunning
            case .noPermission: reason = .noPermission
            case .channelUnavailable: reason = .duetChannelUnavailable
            case .interfaceChanged: reason = .interfaceChanged(code: "duet-conversation")
            case .timedOut: reason = .timedOut
            }
            var reading = AgentReading.unreadable(identity.id, reason, at: now, nextReadingBy: next, capabilities: capabilities(false))
            if failure == .notRunning || failure == .channelUnavailable { reading.cards = [] }
            hub.publish(reading)
        case .success(let page):
            historyPID = page.window.processID
            let activity: AgentActivity
            if page.working {
                if workingSince == nil { workingSince = now }
                activity = workingSince.map { .working(since: $0) } ?? .unknown
            } else {
                workingSince = nil
                activity = .unknown
            }
            let permissions = page.permissionRequests
            let current = page.question.map(card)
            let unreadRows = page.history.hasUnreadRows
            var cards = permissions + (current.map { [$0] } ?? [])
            if current == nil, !page.history.replyLabels.isEmpty {
                cards.append(
                    DuetHistory.reference(
                        title: "Suggested replies",
                        blocks: page.history.replyLabels.map {
                            .listItem([MessageSpan($0)], ordinal: nil, depth: 0)
                        }))
            }
            cards += page.history.references
            let window = MessageWindow(
                page.messages, importsHistory: !page.messages.isEmpty || !page.working && !unreadRows,
                reconcilesLatestOrder: page.hasVisualOrder && page.history.lastMessageIsAtEnd && !page.working)
            let draft = page.composerDraft
            let blockers: [Blocker] = draft.map { $0.isEmpty ? [] : [.foreignDraft] } ?? []
            let link: AgentLink = unreadRows ? .partial(.interfaceChanged(code: "duet-message-rows")) : .readable
            var reading = AgentReading(
                agent: identity.id, capturedAt: now, nextReadingBy: next, link: link,
                capabilities: capabilities(true), activity: activity, messages: window,
                cards: cards,
                sendGate: !permissions.isEmpty || page.history.hasUnverifiedControls && !page.working && draft == ""
                    ? .unavailable
                    : Self.sendGate(workingSince: workingSince, draft: draft), blockers: blockers)
            reading.sourceProcessID = historyPID
            if !page.working, page.hasVisualOrder, !unreadRows, permissions.isEmpty, page.history.releaseReply != nil {
                if queueSnapshot?.matches(page) != true {
                    queueSnapshot = QueueSnapshot(window: page.window, messages: page.messages)
                }
                reading.queuedSendToken = queueSnapshot?.token
            } else {
                queueSnapshot = nil
            }
            hub.publish(reading)
        }
    }

    static func sendGate(workingSince: Date?, draft: String?) -> SendGate {
        if let workingSince { return .locked(.awaitingReply(since: workingSince)) }
        guard let draft else { return .unavailable }
        return draft.isEmpty ? .open : .locked(.blocked(.foreignDraft))
    }

    private func card(_ question: DuetQuestion) -> ActionCard {
        Self.choice(channel: channel, turnKey: question.turnKey, text: question.text, options: question.options, nativeTurn: question.turn)
    }

    static func choice(
        channel: String, turnKey: [String], text: String, options: [CardOption],
        nativeTurn: DuetTurn? = nil
    ) -> ActionCard {
        let key = ActionCard(
            id: "", kind: .choice, title: channel,
            body: turnKey.map { "\($0.utf8.count):\($0)" }.joined(), options: [])
        let turn = ActionCard(id: "", kind: .choice, title: channel, body: turnKey.last ?? "", options: [])
        var shown = ActionCard(
            id: "", kind: .choice, title: text.isEmpty ? "Duet quick replies" : "Duet question",
            body: text, options: options, hasStableIdentity: true,
            continuityKey: turn.fingerprint, duetTurn: nativeTurn, isQuickReply: true)
        shown.id = "duet-question." + key.fingerprint + "." + shown.fingerprint
        return shown
    }

    private func capabilities(_ readable: Bool) -> CapabilitySet {
        let unavailable: CapabilityState = .unavailable(.notNow)
        return CapabilitySet([
            .noticeActivity: readable ? .limited(.pollingOnly) : unavailable,
            .readMessages: readable ? .limited(.singleConversation) : unavailable,
            .sendMessage: readable ? .available : unavailable,
            .answerCards: readable ? .limited(.pollingOnly) : unavailable,
            .expandDetails: .unavailable(.noKnownWay),
        ])
    }

    public func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        guard !answerInProgress else { return .notSent(AgentFailure(.busy)) }
        guard !sendAttempts.contains(message.id) else { return .uncertain(AgentFailure(.busy)) }
        guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .notSent(AgentFailure(.textRejected))
        }
        let page: DuetWindow
        switch DuetWindow.read(channel: channel) {
        case .success(let current): page = current
        case .failure(let failure):
            publish(.failure(failure))
            return .notSent(failure.action)
        }
        defer { refreshReading() }
        guard !page.working else { return .notSent(AgentFailure(.busy)) }
        guard Self.canSend(in: page) else { return .notSent(AgentFailure(.cannotRead)) }
        let reviewed = message.queuedSendToken.flatMap { token in queueSnapshot?.token == token ? queueSnapshot : nil }
        if message.queuedSendToken != nil, reviewed?.matches(page) != true {
            return .notSent(AgentFailure(.cannotRead))
        }
        guard let composer = page.composer, let draft = page.composerDraft else { return .notSent(AgentFailure(.cannotRead)) }
        guard draft.isEmpty else { return .notSent(AgentFailure(.foreignDraft)) }
        guard composer.isSettable("AXValue"), let current = page.currentDraft(in: channel) else {
            return .notSent(AgentFailure(.controlDisabled))
        }
        guard current.isEmpty else { return .notSent(AgentFailure(.foreignDraft)) }

        let write = composer.setText(message.text)
        guard let button = stagedSend(page: page, composer: composer, text: message.text, reviewed: reviewed) else {
            if clearOwnDraft(page: page, composer: composer, text: message.text) {
                return .notSent(AgentFailure(.controlDisabled))
            }
            return .notSent(AgentFailure(.stagedDraftUnverified, detail: write.text))
        }

        sendAttempts.insert(message.id)
        let press = button.press()
        if press.wasNeverPressed {
            sendAttempts.remove(message.id)
            let cleared = clearOwnDraft(page: page, composer: composer, text: message.text)
            return .notSent(AgentFailure(cleared ? .controlDisabled : .stagedDraftUnverified, detail: press.text))
        }
        queueSnapshot = nil
        expectTransition()
        if page.stillInChannel(channel), composer.text == "" { return .sent }
        return .uncertain(AgentFailure(press.isSuccess ? .vendorError : .timedOut, detail: press.text))
    }

    private func stagedSend(page: DuetWindow, composer: AXElement, text: String, reviewed: QueueSnapshot?) -> AXElement? {
        // The editor can publish its value before the Send button appears.
        for attempt in 0..<3 {
            guard !Task.isCancelled, page.stillInChannel(channel) else { return nil }
            if case .success(let current) = DuetWindow.read(channel: channel),
                current.window == page.window, current.composer == composer, !current.working,
                Self.canSend(in: current), current.messages == page.messages,
                reviewed?.matches(current) != false,
                let button = current.sendButton, button.isEnabled == true, button.label == "Send",
                button.actions.contains("AXPress"), current.stillInChannel(channel),
                Self.matchesDraft(composer.text, text)
            {
                return button
            }
            if attempt < 2 { Thread.sleep(forTimeInterval: 0.07) }
        }
        return nil
    }

    private static func canSend(in page: DuetWindow) -> Bool {
        page.permissionRequests.isEmpty && !page.history.hasUnreadRows && !page.history.hasReplyControls
            && !page.history.hasUnverifiedControls
    }

    private func clearOwnDraft(page: DuetWindow, composer: AXElement, text: String) -> Bool {
        guard page.stillInChannel(channel), let current = composer.text else { return false }
        if current.isEmpty { return true }
        guard Self.matchesDraft(current, text), page.stillInChannel(channel), composer.text == current else { return false }
        _ = composer.setText("")
        return composer.text == ""
    }

    static func matchesDraft(_ observed: String?, _ staged: String) -> Bool {
        func lineEndings(_ value: String) -> String {
            value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        return observed.map(lineEndings) == lineEndings(staged)
    }

    private func expectTransition() {
        let now = Date()
        transitionUntil = now.addingTimeInterval(2)
        eagerUntil = now.addingTimeInterval(45)
        if polling != nil { schedule() }
    }

    public func expandDetails(cardID: String) async -> ActionOutcome { .notDone(AgentFailure(.notSupported)) }

    public func answer(_ answer: CardAnswer) async -> ActionOutcome {
        guard !answerInProgress else { return .notDone(AgentFailure(.busy)) }
        guard !pressedQuestionIDs.contains(answer.cardID) else { return .notDone(AgentFailure(.cardAnswered)) }
        let result = DuetWindow.read(channel: channel)
        guard case .success(let page) = result else {
            publish(result)
            return .notDone(AgentFailure(.cannotRead))
        }
        let question = page.question
        let current = question.map(card)
        guard current?.id == answer.cardID else {
            publish(result)
            return .notDone(AgentFailure(.cardGone))
        }
        if let refusal = CardGuard.refusal(answer, current: current, now: Date()) { return .notDone(refusal) }
        guard let question, let index = question.options.firstIndex(where: { $0.id == answer.optionID }) else {
            return .notDone(AgentFailure(.controlNotFound))
        }
        let option = question.options[index]
        let button = question.buttons[index]
        let before = page.messages.filter { $0.author == .user && $0.text == option.label }.count
        guard let draft = page.composerDraft else { return .notDone(AgentFailure(.cannotRead)) }
        guard draft.isEmpty else { return .notDone(AgentFailure(.foreignDraft)) }
        guard button.isEnabled == true,
            button.label == option.label, question.stillFollowsSameMessage(),
            button.parent == question.group
        else {
            return .notDone(AgentFailure(.controlDisabled))
        }
        guard let currentDraft = page.currentDraft(in: channel) else { return .notDone(AgentFailure(.cannotRead)) }
        guard currentDraft.isEmpty else { return .notDone(AgentFailure(.foreignDraft)) }
        guard answer.gesture.isFresh(at: Date()) else { return .notDone(AgentFailure(.gestureExpired)) }

        answerInProgress = true
        defer { answerInProgress = false }
        pressedQuestionIDs.insert(answer.cardID)
        let press = button.press()
        if press.wasNeverPressed {
            pressedQuestionIDs.remove(answer.cardID)
            refreshReading()
            return .notDone(AgentFailure(.controlDisabled, detail: press.text))
        }
        queueSnapshot = nil
        expectTransition()
        // Check for the outgoing response. The AX return code alone does not establish delivery.
        for _ in 0..<5 {
            let next = DuetWindow.read(channel: channel)
            publish(next)
            if case .success(let after) = next, after.window == page.window,
                after.messages.filter({ $0.author == .user && $0.text == option.label }).count > before
            {
                return .done
            }
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return .uncertain(AgentFailure(.timedOut, detail: press.text))
    }
    public func perform(_ request: FunctionRequest) async -> ActionOutcome { .notDone(AgentFailure(.notSupported)) }
    public func prepare(_ cause: PrepareCause) async -> PrepareOutcome { .notNeeded }
}

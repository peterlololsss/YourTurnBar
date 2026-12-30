import AgentCore
import AXKit
import CoreGraphics
import Dispatch
import Foundation

/// Backend for Meta Muse. Reads and presses inside Muse's chat page, which goes on running while its
/// window is closed. Muse gives no signal outside the page, so the page is polled.
/// Every step blocks this actor's own queue, so a send, a press and a look never overlap.
public actor MuseAgent: AgentBackend {
    public nonisolated let identity = AgentIdentity.muse

    // Accessibility calls block, so this actor runs on its own queue instead of the shared thread pool.
    private nonisolated let queue = DispatchSerialQueue(label: "YourTurnBar.Muse", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private nonisolated let hub = Broadcast<AgentReading>(keepAll: true)

    /// Counts the calls of `stop`.
    nonisolated let stops = Counter()
    private let finder = MuseFinder()
    private var processes = Processes.Held()
    private var transcript = MuseTranscript()
    private var delivery = MuseDelivery()
    private var copier = MuseCopier()
    private var lastArea: AXElement?
    private var hasBeenRead = false
    private var pace = PollingPace.background
    private var loop: Task<Void, Never>?
    private var generatingSince: Date?
    private var audioSince: Date?
    /// Look every second until then, because an answer is expected.
    private var eagerUntil = Date.distantPast
    private var interval: TimeInterval = 1
    private var calm = HeaderCalm()
    /// The header has been empty long enough. See `HeaderCalm`.
    private var isCalm = true
    public init() {}

    // MARK: Life cycle

    public nonisolated func readings() -> AsyncStream<AgentReading> { hub.stream() }

    public func start() async {
        guard loop == nil else { return }
        runLoop()
    }
    /// Not on the actor at first: the end must also reach a step that is still blocking it.
    public nonisolated func stop() async {
        stops.next()
        await endLoop()
    }
    private func endLoop() {
        loop?.cancel()
        loop = nil
    }
    public func setPace(_ pace: PollingPace) async {
        guard pace != self.pace else { return }
        self.pace = pace
        if loop != nil { runLoop() }
    }
    public func refresh() async { look() }

    private func runLoop(after delay: TimeInterval = 0) {
        loop?.cancel()
        loop = Task { [weak self] in
            var wait = delay
            while !Task.isCancelled {
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                guard !Task.isCancelled, let next = await self?.tick() else { return }
                wait = next
            }
        }
    }
    private func tick() -> TimeInterval {
        look()
        return interval
    }

    static let needsAnswerSoon: TimeInterval = 1
    static func interval(_ pace: PollingPace, isEager: Bool) -> TimeInterval {
        switch pace {
        case .resting: return 30
        case .watching: return isEager ? needsAnswerSoon : 2
        case .background: return isEager ? needsAnswerSoon : 10
        }
    }

    // MARK: Looking

    private struct Look {
        var host: MuseHost
        var area: AXElement
        var page: MusePage
    }

    /// Reads the page once and publishes what was found. nil if there is nothing to act on.
    @discardableResult
    private func look(searchLimit: TimeInterval = 3) -> Look? {
        guard AXElement.isTrusted else { return fail(.noPermission) }
        let hosts = processes.running(identity.vendorBundleID)
        guard let pid = hosts.first else {
            finder.forget()
            transcript.pageChanged()
            delivery = MuseDelivery()
            hasBeenRead = false
            generatingSince = nil
            return fail(.notRunning)
        }
        guard hosts.count == 1 else { return fail(.interfaceChanged(code: "two instances")) }
        let host = MuseHost(pid: pid)

        let area: AXElement, process: pid_t
        switch finder.find(host: pid, limit: searchLimit) {
        case .found(let element, let page): (area, process) = (element, page)
        case .notYet(let reason): return fail(reason, host: host)
        }
        if area != lastArea {
            transcript.pageChanged()
            copier.forget()
        }
        lastArea = area

        // The page is rebuilt while an answer is written. One incomplete copy says nothing.
        var copy: (page: MusePage, isComplete: Bool)?
        let end = Date().addingTimeInterval(5)
        for attempt in 0..<4 where Date() < end {
            if attempt > 0 { usleep(150_000) }
            guard let capture = copier.copy(area, limit: 4) else { continue }
            copy = (MuseRecognizer.read(capture.root, page: String(process)), capture.isComplete)
            if capture.isComplete, copy?.page.missingPart == nil { break }
        }
        // Dead or only slow? The next search finds out.
        guard let copy else { return fail(.timedOut, host: host) }
        publish(copy.page, isComplete: copy.isComplete, host: host)
        guard copy.isComplete else { return nil }
        var page = copy.page
        page.cards = transcript.join(page)
        return Look(host: host, area: area, page: page)
    }

    private func fail(_ reason: UnreadableReason?, host: MuseHost? = nil) -> Look? {
        let now = Date()
        // Look again soon while something is going on, otherwise at the normal pace.
        interval = Self.interval(pace, isEager: host != nil && (finder.isStarting || generatingSince != nil || now < eagerUntil))
        var reading = AgentReading.unreadable(
            identity.id, reason ?? .timedOut, at: now, nextReadingBy: deadline(now),
            capabilities: Self.capabilities(canRead: false),
            functions: Self.functions(
                isRunning: host != nil, activity: .unknown, dialog: false,
                isRecording: host?.isRecording ?? false))
        if reason == nil { reading.link = hasBeenRead ? .unreadable(.timedOut) : .connecting }
        hub.publish(reading)
        return nil
    }

    /// A search may take 6 s and the copies about 10 s before the next reading is out.
    private func deadline(_ now: Date) -> Date { now.addingTimeInterval(interval + 25) }

    private func publish(_ page: MusePage, isComplete: Bool, host: MuseHost) {
        let now = Date()
        // A page that is still loading looks like a changed one.
        var status = Self.status(page, isComplete: isComplete, isLoading: finder.isStarting && !hasBeenRead)
        if isComplete { isCalm = calm.read(page.header, now: ProcessInfo.processInfo.systemUptime) }
        if status.gate == .open, !isCalm { status.gate = .locked(.wakingUp) }
        if status.link == .readable { hasBeenRead = true }

        let (messages, cards) = Self.content(page, isComplete: isComplete, transcript: &transcript)
        if isComplete { generatingSince = Self.isWorking(page) ? (generatingSince ?? now) : nil }

        let activity = self.activity(page, isComplete: isComplete, host: host, now: now)
        // Only an approval runs out. A failed turn or a folder card can stay for days.
        let isEager =
            Self.isWorking(page) || (cards ?? []).contains { $0.kind == .approval } || now < eagerUntil || !isComplete
            || status.gate == .locked(.wakingUp)
        interval = Self.interval(pace, isEager: isEager)
        hub.publish(
            AgentReading(
                agent: identity.id, capturedAt: now, nextReadingBy: deadline(now), link: status.link,
                capabilities: Self.capabilities(canRead: isComplete && page.turns != nil), activity: activity.state,
                messages: messages, cards: cards, sendGate: status.gate, blockers: status.blockers,
                functions: Self.functions(
                    isRunning: true, activity: activity.state, dialog: page.dialogTitle != nil,
                    isRecording: activity.isRecording, call: activity.call),
                delivery: delivery.read(page, isComplete: isComplete, now: now)))
    }

    /// nil = not read. Never an empty list for something that was not read completely.
    static func content(_ page: MusePage, isComplete: Bool, transcript: inout MuseTranscript) -> (
        messages: MessageWindow?, cards: [ActionCard]?
    ) {
        guard isComplete, let turns = page.turns else { return (nil, nil) }
        return (
            transcript.window(turns, answerStart: page.answerStart, isGenerating: page.isGenerating), transcript.cards(page)?.map(\.card)
        )
    }

    /// What a copy of the page allows us to claim. A missing part never becomes "nothing there".
    static func status(_ page: MusePage, isComplete: Bool, isLoading: Bool) -> (link: AgentLink, gate: SendGate, blockers: [Blocker]) {
        var blockers: [Blocker] = []
        if let title = page.dialogTitle {
            blockers = [.dialog(title: title)]
        } else if case .holds(let text) = page.composer, !text.isEmpty {
            blockers = [.foreignDraft]
        }
        // Written now, a message would hang on "Still sending".
        let locked =
            blockers.first.map { SendGate.locked(.blocked($0)) }
            ?? (page.isAsleep ? .locked(.asleep) : page.header == .warmingUp ? .locked(.wakingUp) : nil)
        guard isComplete else { return (.partial(.timedOut), locked ?? .unavailable, blockers) }
        if let part = page.missingPart {
            if isLoading { return (.connecting, .unavailable, []) }
            let hasNothing = page.turns == nil && page.composer == .missing
            return (
                hasNothing ? .unreadable(.interfaceChanged(code: part)) : .partial(.interfaceChanged(code: part)),
                page.composer == .missing ? .unavailable : locked ?? .open, blockers
            )
        }
        // The dialog may hide the conversation too.
        return (page.turns == nil ? .partial(.interfaceChanged(code: "dialog")) : .readable, locked ?? .open, blockers)
    }

    private func activity(_ page: MusePage, isComplete: Bool, host: MuseHost, now: Date) -> (
        state: AgentActivity, isRecording: Bool, call: MuseHost.CallControls?
    ) {
        let isRecording = host.isRecording
        let call = host.callState()
        let controls = call.controls
        let inCall = controls != nil || page.endCall != nil
        if case .unknown = call, !inCall { return (.unknown, isRecording, nil) }
        audioSince = inCall || isRecording ? (audioSince ?? now) : nil
        if let since = audioSince {
            return (inCall ? .inCall(since: since, muted: controls?.isMuted) : .dictating(since: since), isRecording, controls)
        }
        guard isComplete, page.turns != nil else { return (.unknown, isRecording, nil) }
        return (Self.activity(generatingSince: generatingSince, now: now), isRecording, nil)
    }

    /// Normal answers took 2 to 15 s. Muse gives up after about 300 s.
    static func activity(generatingSince: Date?, now: Date) -> AgentActivity {
        guard let since = generatingSince else { return .idle }
        return now.timeIntervalSince(since) > 60 ? .stuck(since: since) : .working(since: since)
    }

    /// A message that Muse has not delivered yet is not the agent working. See `MuseDelivery`.
    static func isWorking(_ page: MusePage) -> Bool { page.state == .working }

    static func capabilities(canRead: Bool) -> CapabilitySet {
        let state: CapabilityState = canRead ? .available : .unavailable(.notNow)
        return CapabilitySet([
            .noticeActivity: canRead ? .limited(.pollingOnly) : state, .readMessages: state,
            .sendMessage: state, .answerCards: state, .expandDetails: state, .vendorFunctions: .available,
        ])
    }

    // MARK: Sending

    public func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        // The user knows about the flash. Without that a sleeping Muse keeps the message waiting.
        if case .briefFlash(let gesture) = permission, look() != nil, !isCalm,
            case .failed(let failure) = wake(.user(gesture))
        {
            return .notSent(failure)
        }
        let outcome = transmit(message.text, evenIfAsleep: permission == .evenIfAsleep)
        if case .notSent = outcome {
        } else {
            eagerUntil = Date().addingTimeInterval(20)
        }
        look()
        if loop != nil { runLoop(after: interval) }
        return outcome
    }

    /// While it warms up nothing is sent at all: that takes only seconds.
    private static func isOffline(_ page: MusePage, _ evenIfAsleep: Bool) -> Bool {
        page.header == .warmingUp || page.header == .idle && !evenIfAsleep
    }
    /// Why nothing may be written into this page. The session refuses first, but it knows only the last reading.
    static func refusal(toSendIn page: MusePage, evenIfAsleep: Bool = false) -> AgentFailure? {
        if page.dialogTitle != nil { return AgentFailure(.dialogOpen) }
        guard case .holds(let text) = page.composer else { return AgentFailure(.cannotRead) }
        guard text.isEmpty else { return AgentFailure(.foreignDraft) }
        return isOffline(page, evenIfAsleep) ? AgentFailure(.needsWarmUp) : nil
    }
    /// The button to press after the text was written.
    static func sendButton(in page: MusePage, evenIfAsleep: Bool = false) -> Result<AXNode, AgentFailure> {
        if page.dialogTitle != nil { return .failure(AgentFailure(.dialogOpen)) }
        // Asleep since the text was written. This is the last look before the press.
        if isOffline(page, evenIfAsleep) { return .failure(AgentFailure(.needsWarmUp)) }
        guard let button = page.sendButtons.first else { return .failure(AgentFailure(.controlNotFound)) }
        guard page.sendButtons.count == 1 else { return .failure(AgentFailure(.ambiguousControl)) }
        return button.isEnabled ? .success(button) : .failure(AgentFailure(.controlDisabled))
    }

    private func transmit(_ text: String, evenIfAsleep: Bool) -> SendOutcome {
        guard !MuseRecognizer.tidy(text).isEmpty else { return .notSent(AgentFailure(.textRejected)) }
        guard let start = look(searchLimit: 6) else { return .notSent(AgentFailure(.cannotRead)) }
        if let refusal = Self.refusal(toSendIn: start.page, evenIfAsleep: evenIfAsleep) { return .notSent(refusal) }
        guard isCalm || start.page.isAsleep else { return .notSent(AgentFailure(.needsWarmUp)) }
        guard let box = start.page.composerNode?.element, let before = box.text else { return .notSent(AgentFailure(.cannotRead)) }
        guard before.isEmpty else { return .notSent(AgentFailure(.foreignDraft)) }
        let host = start.host

        // Write. Landed after 48 to 436 ms.
        box.setFocused()
        let written = box.setText(text)
        func holdsOurs() -> Bool { box.text.map { Self.isSame($0, text) } ?? false }
        guard host.wait(2, step: 10_000, holdsOurs) else {
            return .notSent(AgentFailure(.textRejected, detail: takeBack(box, text) ? written.text : "text left"))
        }
        // `Send` replaces `Stop` or the call button once there is text.
        var button: AXElement?
        var failure = AgentFailure(.controlNotFound)
        host.wait(2, step: 50_000) {
            guard let page = freshPage(start.area) else { return false }
            switch Self.sendButton(in: page, evenIfAsleep: evenIfAsleep) {
            case .success(let node): button = node.element
            case .failure(let reason): failure = reason
            }
            return button != nil || Self.isOffline(page, evenIfAsleep)
        }
        guard let button, holdsOurs() else {
            if button != nil { failure = AgentFailure(.foreignDraft) }
            if !takeBack(box, text) { failure.detail = "text left" }
            return .notSent(failure)
        }

        let code = button.press()
        // The input empties itself. That is the only proof, the code is not.
        let isEmptied = host.wait(3, step: 20_000) { box.text == "" }
        return Self.outcome(
            code, isEmptied: isEmptied,
            isInPage: {
                freshPage(start.area).flatMap { page in page.turns.map { Self.isNew(text, before: start.page.turns ?? [], now: $0) } }
            },
            holdsOurs: holdsOurs, takeBack: { takeBack(box, text) })
    }

    /// What may be claimed after the press on Send. `isInPage`: nil if the page cannot be read.
    /// Only a press that never reached the button, with our text still there, is "not sent". In all
    /// other cases Muse may still send it, so the text stays in Muse's input and is not repeated.
    static func outcome(_ code: AXCode, isEmptied: Bool, isInPage: () -> Bool?, holdsOurs: () -> Bool, takeBack: () -> Bool) -> SendOutcome
    {
        if isEmptied { return .sent }
        let isThere = isInPage()
        if isThere == true { return .sent }
        guard isThere == false, code.wasNeverPressed, holdsOurs() else {
            return .uncertain(AgentFailure(.timedOut, detail: code.text))
        }
        return .notSent(AgentFailure(.controlNotFound, detail: takeBack() ? code.text : "text left"))
    }

    /// Is there a message of the user with this text behind the last message from before?
    static func isNew(_ text: String, before: [MuseTurn], now: [MuseTurn]) -> Bool {
        let partners = MuseTranscript.align(before, now), form = MuseRecognizer.form(text)
        return now.indices.contains { index in
            now[index].author == .user && MuseRecognizer.form(now[index].text) == form
                && MuseTranscript.isNew(index, partners, oldCount: before.count)
        }
    }

    private func freshPage(_ area: AXElement) -> MusePage? {
        for _ in 0..<3 {
            if let capture = copier.copy(area, limit: 3), capture.isComplete { return MuseRecognizer.read(capture.root, page: "") }
            usleep(100_000)
        }
        return nil
    }

    /// Empties the input, but only while it holds our own text.
    private func takeBack(_ box: AXElement, _ text: String) -> Bool {
        for _ in 0..<5 {
            guard let now = box.text else { return false }
            if now.isEmpty { return true }
            guard Self.isSame(now, text) else { return false }
            box.setFocused()
            box.setText("")
            usleep(200_000)
        }
        return box.text == ""
    }

    /// The input may change line breaks.
    static func isSame(_ a: String, _ b: String) -> Bool { a == b || MuseRecognizer.tidy(a) == MuseRecognizer.tidy(b) }

    // MARK: Cards

    public func expandDetails(cardID: String) async -> ActionOutcome {
        guard let start = look() else { return .notDone(AgentFailure(.cannotRead)) }
        guard let seen = start.page.cards.first(where: { $0.card.id == cardID }) else { return .notDone(AgentFailure(.cardGone)) }
        let card: MuseCard
        do { card = try MuseRecognizer.again(seen, in: start.page, capture: Self.capture) } catch { return .notDone(Self.failure(error)) }
        guard card.card.details == .collapsed else { return .done }
        guard let button = card.disclosure?.element else { return .notDone(AgentFailure(.controlNotFound)) }
        let code = button.press()
        // The paths were readable 0.3 s after the press.
        let isShown = start.host.wait(2, step: 100_000) {
            freshPage(start.area)?.cards.contains {
                $0.card.kind == .approval && $0.card.details != .collapsed
                    && $0.card.baseFingerprint == card.card.baseFingerprint
            } ?? false
        }
        look()
        return isShown ? .done : Self.outcome(code)
    }

    public func answer(_ answer: CardAnswer) async -> ActionOutcome {
        // The only place that presses an answer. The card is read again right before the press.
        guard let start = look() else { return .notDone(AgentFailure(.cannotRead)) }
        let control: AXNode
        switch Self.control(for: answer, in: start.page, now: Date(), capture: Self.capture, blocks: Self.blocks) {
        case .success(let node): control = node
        case .failure(let refusal): return .notDone(refusal)
        }
        guard let button = control.element else { return .notDone(AgentFailure(.controlNotFound)) }
        let isQuickReply = start.page.cards.contains { $0.card.id == answer.cardID && $0.isQuickReply }
        // Like a message. See `transmit`.
        guard !isQuickReply || isCalm else { return .notDone(AgentFailure(.needsWarmUp)) }
        let code = button.press()
        // A quick reply is a message of the user, so only that message proves it.
        // Measured for Allow: button off after 20 ms, card gone after 0.9 s.
        let isProven =
            isQuickReply
            ? start.host.wait(5, step: 100_000) {
                freshPage(start.area).map { Self.isAnswered(control.label, before: start.page, now: $0) } ?? false
            }
            : start.host.wait(3, step: 20_000) { button.isEnabled == false }
                || (freshPage(start.area).map { page in page.turns != nil && !page.cards.contains { $0.card.id == answer.cardID } } ?? false)
        eagerUntil = Date().addingTimeInterval(20)
        look()
        if loop != nil { runLoop(after: interval) }
        if isProven { return .done }
        return Self.outcome(code)
    }

    /// The words of the pressed button stand in the conversation as a new message of the user, and Muse does not
    /// say that it is still on its way or lost.
    static func isAnswered(_ label: String, before: MusePage, now: MusePage) -> Bool {
        if [.sending, .notConfirmed, .failed].contains(now.state) { return false }
        return now.turns.map { isNew(label, before: before.turns ?? [], now: $0) } ?? false
    }

    /// The blocks of the conversation as they are now. nil = no answer.
    private static func blocks(_ log: AXNode) -> [UInt64?]? {
        guard let read = log.element?.readElements("AXChildren"), read.code.isSuccess else { return nil }
        return read.elements.map { $0.token?.element }
    }
    private static func capture(_ node: AXNode) -> AXCapture? { node.element.flatMap { AXNode.capture($0, limit: 2) } }

    private static func failure(_ error: Error) -> AgentFailure { error as? AgentFailure ?? AgentFailure(.cannotRead) }

    /// The control to press, or why it must not be pressed. The card itself is read again here.
    static func control(
        for answer: CardAnswer, in page: MusePage, now: @autoclosure () -> Date,
        id: (AXNode) -> UInt64? = { $0.element?.token?.element }, capture: (AXNode) -> AXCapture?,
        blocks: ((AXNode) -> [UInt64?]?)? = nil
    ) -> Result<AXNode, AgentFailure> {
        var current: MuseCard?
        if let seen = page.cards.first(where: { $0.card.id == answer.cardID }) {
            do { current = try MuseRecognizer.again(seen, in: page, id: id, capture: capture) } catch { return .failure(failure(error)) }
        }
        if let refusal = CardGuard.refusal(answer, current: current?.card, now: now()) { return .failure(refusal) }
        guard let current, let button = current.buttons[answer.optionID] else { return .failure(AgentFailure(.controlNotFound)) }
        if current.isQuickReply {
            // It is a message of the user, so it waits for the same things as `send`.
            if page.dialogTitle != nil { return .failure(AgentFailure(.dialogOpen)) }
            if isOffline(page, false) { return .failure(AgentFailure(.needsWarmUp)) }
            // Somebody may have written in Muse since. That is another block, which was not read again above.
            if let blocks, let log = page.log {
                guard let now = blocks(log) else { return .failure(AgentFailure(.cannotRead)) }
                guard now.last == log.children.last.map(id) else { return .failure(AgentFailure(.cardGone)) }
            }
        }
        return .success(button)
    }

    // MARK: Functions

    public func perform(_ request: FunctionRequest) async -> ActionOutcome {
        guard AXElement.isTrusted else { return .notDone(AgentFailure(.noPermission)) }
        guard request.gesture.isFresh(at: Date()) else { return .notDone(AgentFailure(.gestureExpired)) }
        let hosts = processes.running(identity.vendorBundleID)
        guard hosts.count < 2 else { return .notDone(AgentFailure(.ambiguousControl)) }
        let outcome = run(request, host: hosts.first.map(MuseHost.init)) { look()?.page }
        look()
        if loop != nil { runLoop(after: interval) }
        return outcome
    }

    // MARK: Waking

    /// The session asks for the automatic one only while a message of the user waits, and three times at most.
    public func prepare(_ cause: PrepareCause) async -> PrepareOutcome {
        let outcome = wake(cause)
        if case .ready = outcome { eagerUntil = Date().addingTimeInterval(20) }
        // It may be waking all the same.
        if case .failed(let failure) = outcome, failure.code == .cannotGiveBack { eagerUntil = Date().addingTimeInterval(20) }
        look()
        if loop != nil { runLoop(after: interval) }
        return outcome
    }

    /// A message can hang before the page says that it is idle. Only the user can decide to wake Muse then.
    static func needsWaking(_ page: MusePage, _ cause: PrepareCause) -> Bool {
        page.header == .idle || page.header == .warmingUp || cause != .automatic && page.state == .sending
    }

    /// `waitsForDelivery`: the header said nothing, only a message hung.
    static func next(_ page: MusePage, waitsForDelivery: Bool, hasFlashed: Bool) -> MuseWake.Next {
        switch page.header {
        case .idle: return .flash
        case .warmingUp: return .wait
        case .empty, .unknown:
            if waitsForDelivery, page.state == .sending { return .flash }
            return page.header == .unknown && hasFlashed ? .done : .wait
        }
    }

    /// A draft or a dialog is no reason to say that Muse did not wake when it has just done so, or is about to.
    static func outcome(_ refusal: AgentFailure, _ header: MuseHeader, isCalm: Bool) -> PrepareOutcome {
        header != .idle && !isCalm ? .notNeeded : .failed(refusal)
    }

    private func wake(_ cause: PrepareCause) -> PrepareOutcome {
        let isAutomatic = cause == .automatic
        if case .user(let gesture) = cause, !gesture.isFresh(at: Date()) { return .failed(AgentFailure(.gestureExpired)) }
        guard let start = look() else {
            return isAutomatic
                ? .deferred(retryAfter: 15)
                : .failed(AgentFailure(processes.running(identity.vendorBundleID).isEmpty ? .notRunning : .cannotRead))
        }
        // Not calm: nothing to do, but its second has to pass.
        guard Self.needsWaking(start.page, cause) || !isCalm else { return .notNeeded }
        // A draft or a dialog of the user. Muse stays as it is.
        var page = start.page
        page.header = .empty
        if let refusal = Self.refusal(toSendIn: page) {
            return isAutomatic ? .deferred(retryAfter: 30) : Self.outcome(refusal, start.page.header, isCalm: isCalm)
        }
        guard let box = start.page.composerNode?.element else { return .failed(AgentFailure(.cannotRead)) }

        let host = start.host, count = stops.value, stops = stops
        // Once awake, Muse delivers a hanging message by itself. That took up to 9 s and is not waited for.
        let waitsForDelivery = isCalm
        var lastFlash: TimeInterval?
        func mayTakeFront() -> PrepareOutcome? {
            if stops.value != count { return .failed(AgentFailure(.busy, detail: "stopped")) }
            let desk = MacDesk(host: host, box: box)
            return surroundings(host, desk, isAutomatic: isAutomatic).refusal(
                isAutomatic: isAutomatic, sinceFlash: lastFlash.map { desk.uptime - $0 }, keyIdle: desk.keyIdle)
        }
        let outcome = MuseWake.run(
            isAutomatic: isAutomatic, mayTakeFront: mayTakeFront,
            next: { hasFlashed in
                freshPage(start.area).map { Self.next($0, waitsForDelivery: waitsForDelivery, hasFlashed: hasFlashed) }
            },
            isAwake: {
                MuseWake.isStable(
                    now: { ProcessInfo.processInfo.systemUptime }, pause: { usleep(useconds_t($0 * 1_000_000)) },
                    isCancelled: { stops.value != count }
                ) {
                    freshPage(start.area).map { $0.header == .empty && !(waitsForDelivery && $0.state == .sending) }
                }
            },
            flash: { hold in
                let desk = MacDesk(host: host, box: box)
                let attempt = WakeFlash(desk: desk, muse: host.pid, isAutomatic: isAutomatic, hold: hold).run()
                lastFlash = desk.uptime
                return attempt
            })
        // The second has passed already.
        if case .ready = outcome { (calm, isCalm) = (HeaderCalm(), true) }
        return outcome
    }

    private func surroundings(_ host: MuseHost, _ desk: MacDesk, isAutomatic: Bool) -> WakeRule {
        let records = AudioUse.users().contains { user in
            // macOS's own listener always runs.
            user.recordsInput && Processes.path(of: user.process)?.hasSuffix("/corespeechd") != true
        }
        return WakeRule(
            pace: pace, isMuseInFront: host.isInFront, isInCall: !host.callState().isNone, anyoneRecords: records,
            isAnythingHeld: desk.isAnythingHeld, idle: desk.idle, isFullScreen: desk.isFullScreen,
            isOnOtherDesktop: !desk.showsMuse && !desk.isMinimised && desk.isOnOtherDesktop,
            canGiveBack: desk.canGiveBack && !(isAutomatic && desk.slidesBack))
    }
}

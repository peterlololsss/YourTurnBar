import AgentCore
import AXKit
import Dispatch
import Foundation

/// Backend for the Agent page of Google's Gemini app. Reads and presses inside that page, which goes on working
/// while its window is closed or hidden. There is no signal outside the page, so it is polled.
/// Every step blocks this actor's own queue, so a send, a press and a look never overlap.
public actor GeminiAgent: AgentBackend {
    public nonisolated let identity = AgentIdentity.gemini

    // Accessibility calls block, so this actor runs on its own queue instead of the shared thread pool.
    private nonisolated let queue = DispatchSerialQueue(label: "YourTurnBar.Gemini", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private nonisolated let hub = Broadcast<AgentReading>(keepAll: true)

    /// Counts the calls of `stop`.
    nonisolated let stops = Counter()
    let finder = GeminiFinder()
    private(set) var pace = PollingPace.background
    var processes = Processes.Held()
    private var transcript = GeminiTranscript()
    private var layouts = GeminiLayoutCache()
    private var handOffs = GeminiHandOffs()
    private var busy = GeminiBusy()
    private var hasBeenRead = false
    private var loop: Task<Void, Never>?
    /// When the sidebar was last pressed.
    private var lastSwitch = Date.distantPast
    /// Look every second until then, because an answer is expected.
    private var eagerUntil = Date.distantPast
    private var pulse = GeminiPulse()
    /// The page that is shown is not the agent's, and nobody can tell whether the user has written something there.
    private(set) var isDraftUnknown = false
    /// The last look that was sure of anything found no Agent page.
    private var hadNoPage = false
    private var interval: TimeInterval = 1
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

    static func interval(_ pace: PollingPace, isEager: Bool) -> TimeInterval {
        switch pace {
        case .resting: return 30
        case .watching: return isEager ? 1 : 2
        case .background: return isEager ? 1 : 10
        }
    }

    // MARK: Looking

    struct Look {
        var host: GeminiHost
        var area: AXElement
        var page: GeminiPage
        var isComplete: Bool
    }
    /// Why there is no Agent page to read.
    struct Miss: Error, Equatable {
        /// nil = Gemini has just started, or the search goes on.
        var reason: UnreadableReason?
        /// What is written on the page that is shown instead. nil = there is none.
        var draft: GeminiSight.Draft?
        var isOnScreen = false
        var isRunning = true
    }

    /// Reads the page once and publishes what was found. nil if there is nothing to act on.
    @discardableResult
    private func look() -> Look? {
        switch read() {
        case .success(let look):
            publish(look)
            return look.isComplete ? look : nil
        case .failure(let miss):
            publish(miss)
            return nil
        }
    }

    /// Never shows anything: at most it changes the page of a hidden Gemini.
    func read() -> Result<Look, Miss> {
        guard AXElement.isTrusted else { return .failure(Miss(reason: .noPermission, isRunning: false)) }
        let hosts = processes.running(identity.vendorBundleID)
        guard let pid = hosts.first else {
            finder.forget()
            transcript.forget()
            layouts = GeminiLayoutCache()
            (busy, pulse, hasBeenRead, hadNoPage, lastSwitch) = (GeminiBusy(), GeminiPulse(), false, false, .distantPast)
            return .failure(Miss(reason: .notRunning, isRunning: false))
        }
        guard hosts.count == 1 else { return .failure(Miss(reason: .interfaceChanged(code: "two instances"))) }
        let host = GeminiHost(pid: pid)

        let end = Date().addingTimeInterval(6)
        var last: Look?, hasLostPage = false
        while true {
            let area: AXElement
            switch find(host) {
            case .success(let element): area = element
            case .failure(let miss): return .failure(miss)
            }
            // The page changes while an answer is written. One incomplete copy says nothing.
            var isGone = false
            for attempt in 0..<4 where Date() < end && !isGone {
                if attempt > 0 { usleep(150_000) }
                guard let copy = AXNode.capture(area, limit: 4) else { continue }
                var formatLimit = copy.isComplete ? 8 : 0
                let formatDeadline = ProcessInfo.processInfo.systemUptime + 0.2
                let page = GeminiRecognizer.read(
                    copy.root, process: String(pid), hasSheet: GeminiHost.hasSheet(over: area),
                    format: { row, id in
                        layouts.layout(row, id: id, limit: &formatLimit, deadline: formatDeadline)
                    })
                last = Look(host: host, area: area, page: page, isComplete: copy.isComplete)
                if copy.isComplete, page.missingPart == nil { return .success(last!) }
                isGone = copy.isComplete && !page.isAgentPage
            }
            guard isGone else { break }
            // The window went to another chat. What was remembered is not the page any more.
            finder.forget()
            last = nil
            if hasLostPage { break }
            hasLostPage = true
        }
        // Dead or only slow? The next look finds out.
        return last.map(Result.success) ?? .failure(Miss(reason: .timedOut))
    }

    private func find(_ host: GeminiHost) -> Result<AXElement, Miss> {
        var found = finder.find(host)
        if case .otherView(let view) = found {
            // Asked last: it may be on its way to the screen.
            if GeminiSight.maySwitch(
                view, isHidden: host.isHidden && host.windowsOnScreen.isEmpty, sinceLast: Date().timeIntervalSince(lastSwitch)),
                let button = view.sidebar?.element
            {
                lastSwitch = Date()
                _ = button.press()
                host.wait(1, step: 50_000) {
                    found = finder.find(host)
                    if case .found = found { return true }
                    return false
                }
            }
        }
        switch found {
        case .found(let area): return .success(area)
        case .otherView(let view): return .failure(Miss(reason: .needsWarmUp, draft: view.draft, isOnScreen: host.shows(view)))
        case .closed: return .failure(Miss(reason: .needsWarmUp))
        case .notYet: return .failure(Miss(reason: nil))
        }
    }

    // MARK: Publishing

    /// The search may take 8 s and the copies as long again before the next reading is out.
    private func deadline(_ now: Date) -> Date { now.addingTimeInterval(interval + 25) }

    private func publish(_ miss: Miss) {
        let now = Date()
        isDraftUnknown = miss.draft == .unknown && !miss.isOnScreen
        let isEager = pulse.isEager(miss.isRunning && (finder.isStarting || miss.reason == nil), now: now)
        interval = Self.interval(pace, isEager: miss.isRunning && (isEager || now < eagerUntil))
        if let reason = miss.reason { hadNoPage = reason == .needsWarmUp }
        let status = Self.status(miss, hasBeenRead: hasBeenRead, hadNoPage: hadNoPage)
        hub.publish(
            AgentReading(
                agent: identity.id, capturedAt: now, nextReadingBy: deadline(now), link: status.link,
                capabilities: Self.capabilities(canRead: false), sendGate: status.gate, blockers: status.blockers,
                functions: Self.functions(isRunning: miss.isRunning)))
    }

    private func publish(_ look: Look) {
        let now = Date(), page = look.page
        (isDraftUnknown, hadNoPage) = (false, false)
        if look.isComplete { busy.read(page, now: now) }
        let status = Self.status(page, isComplete: look.isComplete, busySince: busy.since)
        if status.link == .readable { hasBeenRead = true }
        var content = Self.content(page, isComplete: look.isComplete, transcript: &transcript, now: now)
        if let cards = content.cards { content.cards = handOffs.added(page.handOffs, to: cards, now: now) }

        let isEager = pulse.isEager(
            busy.since != nil || page.cards.contains { $0.card.kind != .reference } || !page.handOffs.isEmpty || transcript.isWaiting
                || !look.isComplete, now: now)
        interval = Self.interval(pace, isEager: isEager || now < eagerUntil)
        let canRead = content.messages != nil
        hub.publish(
            AgentReading(
                agent: identity.id, capturedAt: now, nextReadingBy: deadline(now), link: status.link,
                capabilities: Self.capabilities(canRead: canRead),
                activity: !canRead ? .unknown : busy.since.map { .working(since: $0) } ?? .idle,
                messages: content.messages, cards: content.cards, sendGate: status.gate, blockers: status.blockers,
                functions: Self.functions(isRunning: true), delivery: canRead && page.hasFailedMessage ? .notConfirmed : .unknown))
    }

    /// nil = not read. Never an empty list for something that was not read completely.
    static func content(_ page: GeminiPage, isComplete: Bool, transcript: inout GeminiTranscript, now: Date) -> (
        messages: MessageWindow?, cards: [ActionCard]?
    ) {
        guard isComplete, page.missingPart == nil, let turns = page.turns else { return (nil, nil) }
        return (transcript.window(turns, isWorking: page.isWorking, turnsAboveCard: page.turnsAboveCard, now: now), page.cards.map(\.card))
    }

    /// What a copy of the page allows us to claim. A missing part never becomes "nothing there".
    static func status(_ page: GeminiPage, isComplete: Bool, busySince: Date?) -> (link: AgentLink, gate: SendGate, blockers: [Blocker]) {
        var blockers: [Blocker] = []
        if page.hasSheet { blockers = [.dialog(title: "")] } else if page.hasDraft { blockers = [.foreignDraft] }
        guard isComplete else { return (.partial(.timedOut), .unavailable, blockers) }
        // Without the conversation nobody knows whether Gemini is busy, or whether a message has arrived.
        if let part = page.missingPart { return (.partial(.interfaceChanged(code: part)), .unavailable, blockers) }
        let locked = blockers.first.map { SendGate.locked(.blocked($0)) } ?? busySince.map { .locked(.awaitingReply(since: $0)) }
        return (.readable, locked ?? (page.hasPendingConfirmation ? .unavailable : .open), blockers)
    }

    static func status(_ miss: Miss, hasBeenRead: Bool, hadNoPage: Bool = false) -> (link: AgentLink, gate: SendGate, blockers: [Blocker]) {
        // The search for a page whose window was closed can take some looks. It is still not open, as far as anybody knows.
        if miss.reason == nil, hadNoPage { return (.unreadable(.needsWarmUp), .locked(.needsWarmUp), []) }
        guard let reason = miss.reason else { return (hasBeenRead ? .unreadable(.timedOut) : .connecting, .unavailable, []) }
        guard reason == .needsWarmUp else { return (.unreadable(reason), .unavailable, []) }
        // The user is there. Nothing is changed under their eyes.
        if miss.isOnScreen { return (.unreadable(reason), .locked(.needsWarmUp), [.vendorWindowOnScreen]) }
        if miss.draft == .some { return (.unreadable(reason), .locked(.blocked(.foreignDraft)), [.foreignDraft]) }
        return (.unreadable(reason), .locked(.needsWarmUp), [])
    }

    static func capabilities(canRead: Bool) -> CapabilitySet {
        let state: CapabilityState = canRead ? .available : .unavailable(.notNow)
        return CapabilitySet([
            .noticeActivity: canRead ? .limited(.pollingOnly) : state, .readMessages: state,
            .sendMessage: state, .answerCards: state, .expandDetails: state, .vendorFunctions: .available,
        ])
    }

    /// After an action the next look comes soon.
    private func lookAgain(expectsAnswer: Bool) {
        if expectsAnswer { eagerUntil = Date().addingTimeInterval(20) }
        look()
        if loop != nil { runLoop(after: interval) }
    }

    private static func failure(_ miss: Miss) -> AgentFailure {
        if miss.draft == .some, !miss.isOnScreen { return AgentFailure(.foreignDraft) }
        switch miss.reason {
        case .needsWarmUp: return AgentFailure(.needsWarmUp)
        case .notRunning: return AgentFailure(.notRunning)
        case .noPermission: return AgentFailure(.noPermission)
        default: return AgentFailure(.cannotRead)
        }
    }

    // MARK: Sending

    public func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        var isUrgent = false
        // The user knows about the flash, and that what is sent now may be lost.
        if case .briefFlash(let gesture) = permission {
            isUrgent = true
            if case .failure(let miss) = read(), miss.reason == .needsWarmUp, case .failed(let failure) = makeReady(.user(gesture)) {
                lookAgain(expectsAnswer: false)
                return .notSent(failure)
            }
        }
        let outcome = transmit(message.text, evenIfBusy: isUrgent)
        if case .notSent = outcome {
            lookAgain(expectsAnswer: false)
        } else {
            busy.expectAnswer(Date())
            lookAgain(expectsAnswer: true)
        }
        return outcome
    }

    /// Why nothing may be written into this page. The session refuses first, but it knows only the last reading.
    static func refusal(toSendIn page: GeminiPage, isComplete: Bool, isBusy: Bool, evenIfBusy: Bool) -> AgentFailure? {
        guard isComplete, page.isAgentPage else { return AgentFailure(.cannotRead) }
        if page.hasSheet { return AgentFailure(.dialogOpen) }
        if page.hasPendingConfirmation { return AgentFailure(.userMustFinish) }
        guard page.missingPart == nil else { return AgentFailure(.cannotRead) }
        guard !page.hasDraft else { return AgentFailure(.foreignDraft) }
        return isBusy && !evenIfBusy ? AgentFailure(.busy) : nil
    }

    /// The button to press after the text was written.
    static func sendButton(in page: GeminiPage, evenIfBusy: Bool) -> Result<AXNode, AgentFailure> {
        if page.hasSheet { return .failure(AgentFailure(.dialogOpen)) }
        if page.hasPendingConfirmation { return .failure(AgentFailure(.userMustFinish)) }
        if page.isWorking, !evenIfBusy { return .failure(AgentFailure(.busy)) }
        guard let button = page.sendButtons.first else { return .failure(AgentFailure(.controlNotFound)) }
        guard page.sendButtons.count == 1 else { return .failure(AgentFailure(.ambiguousControl)) }
        return button.isEnabled ? .success(button) : .failure(AgentFailure(.controlDisabled))
    }

    private func transmit(_ text: String, evenIfBusy: Bool) -> SendOutcome {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .notSent(AgentFailure(.textRejected)) }
        let start: Look
        switch read() {
        case .success(let look): start = look
        case .failure(let miss): return .notSent(Self.failure(miss))
        }
        if start.isComplete { busy.read(start.page, now: Date()) }
        if let refusal = Self.refusal(toSendIn: start.page, isComplete: start.isComplete, isBusy: busy.since != nil, evenIfBusy: evenIfBusy)
        {
            return .notSent(refusal)
        }
        guard let box = start.page.composerNode?.element, let before = box.text else { return .notSent(AgentFailure(.cannotRead)) }
        guard before.isEmpty else { return .notSent(AgentFailure(.foreignDraft)) }
        let host = start.host

        // Written without the focus. Landed after 7 to 51 ms.
        let written = box.setText(text)
        func holdsOurs() -> Bool { box.text.map { Self.isSame($0, text) } ?? false }
        guard host.wait(2, step: 10_000, holdsOurs) else {
            return .notSent(AgentFailure(.textRejected, detail: takeBack(box, text) ? written.text : "text left"))
        }
        // `Send` exists only while there is text. It came after 28 to 137 ms.
        var button: AXElement?
        var failure = AgentFailure(.controlNotFound)
        host.wait(2, step: 50_000) {
            guard let page = freshPage(start.area) else { return false }
            switch Self.sendButton(in: page, evenIfBusy: evenIfBusy) {
            case .success(let node): button = node.element
            case .failure(let reason): failure = reason
            }
            return button != nil || failure.code == .busy || failure.code == .dialogOpen
        }
        guard let button else {
            if !takeBack(box, text) { failure.detail = "text left" }
            return .notSent(failure)
        }
        // The last look before the press. If somebody has changed it meanwhile, it is theirs: nothing is pressed or taken away.
        guard holdsOurs() else { return .notSent(AgentFailure(.foreignDraft)) }

        let code = button.press()
        // The input empties itself, after 83 to 209 ms. That is the only proof, the code is not.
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
    /// other cases Gemini may still send it, so the text stays in its input and is not repeated.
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

    /// Does the page show one more message of the user with this text than before?
    static func isNew(_ text: String, before: [GeminiTurn], now: [GeminiTurn]) -> Bool {
        func count(_ turns: [GeminiTurn]) -> Int { turns.filter { $0.author != .agent && tidy($0.text) == tidy(text) }.count }
        return count(now) > count(before)
    }
    private static func tidy(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(
            separator: "\n")
    }

    private func freshPage(_ area: AXElement) -> GeminiPage? {
        for _ in 0..<3 {
            if let copy = AXNode.capture(area, limit: 3), copy.isComplete {
                let page = GeminiRecognizer.read(copy.root, process: String(area.processID), hasSheet: GeminiHost.hasSheet(over: area))
                return page.isAgentPage ? page : nil
            }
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
            box.setText("")
            usleep(200_000)
        }
        return box.text == ""
    }

    /// Only the kind of line break may differ. One more letter or space is somebody else's.
    static func isSame(_ a: String, _ b: String) -> Bool {
        func plain(_ text: String) -> String {
            text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(
                of: "\u{2028}", with: "\n")
        }
        return plain(a) == plain(b)
    }

    // MARK: Cards

    public func expandDetails(cardID: String) async -> ActionOutcome {
        defer { look() }
        guard case .success(let start) = read(), start.isComplete else { return .notDone(AgentFailure(.cannotRead)) }
        guard let card = start.page.cards.first(where: { $0.card.id == cardID }) else { return .notDone(AgentFailure(.cardGone)) }
        guard card.card.details == .collapsed else { return .done }
        guard let button = card.disclosure?.element else { return .notDone(AgentFailure(.controlNotFound)) }
        let code = button.press()
        let isShown = start.host.wait(2, step: 100_000) {
            freshPage(start.area)?.cards.contains { $0.card.id == cardID && $0.card.kind == .approval && $0.card.details != .collapsed }
                ?? false
        }
        if isShown { return .done }
        return code.wasNeverPressed
            ? .notDone(AgentFailure(.controlNotFound, detail: code.text)) : .uncertain(AgentFailure(.timedOut, detail: code.text))
    }

    public func answer(_ answer: CardAnswer) async -> ActionOutcome {
        // The only place that presses an answer. The card is read again right before the press.
        guard case .success(let start) = read(), start.isComplete else { return .notDone(AgentFailure(.cannotRead)) }
        let outcome = submit(answer, start)
        if case .notDone = outcome {
            lookAgain(expectsAnswer: false)
        } else {
            busy.expectAnswer(Date())
            lookAgain(expectsAnswer: true)
        }
        return outcome
    }

    private func submit(_ answer: CardAnswer, _ start: Look) -> ActionOutcome {
        let shown: GeminiCard, option: AXNode
        switch Self.option(for: answer, in: start.page, now: Date()) {
        case .success(let found): (shown, option) = found
        case .failure(let refusal): return .notDone(refusal)
        }
        guard let button = option.element else { return .notDone(AgentFailure(.controlNotFound)) }
        // A choice is only selected at first, and `Submit` hands it over. All others take one press.
        guard shown.card.kind == .choice, answer.optionID != GeminiRecognizer.skip else {
            _ = button.press()
            return isGone(answer.cardID, start)
        }

        switch Self.isSelected(button) {
        case true?: break
        case false?: _ = button.press()
        case nil: return .notDone(AgentFailure(.cannotRead))
        }
        var submit: AXElement?, failure = AgentFailure(.controlNotFound)
        start.host.wait(1.5, step: 50_000) {
            guard let page = freshPage(start.area) else { return false }
            switch Self.submit(answer.optionID, of: shown.card, in: page, isSelected: { $0.element.flatMap(Self.isSelected) }) {
            case .success(let node): submit = node.element
            case .failure(let reason): failure = reason
            }
            return submit != nil
        }
        // Nothing has been handed over yet.
        guard let submit else { return .notDone(failure) }
        _ = submit.press()
        return isGone(answer.cardID, start)
    }

    /// The code of the press says nothing: it is an error after a press that worked as well.
    private func isGone(_ card: String, _ start: Look) -> ActionOutcome {
        start.host.wait(3, step: 100_000) {
            freshPage(start.area).map { page in page.turns != nil && !page.cards.contains { $0.card.id == card } } ?? false
        } ? .done : .uncertain(AgentFailure(.timedOut))
    }

    /// nil if it did not answer.
    private static func isSelected(_ button: AXElement) -> Bool? {
        let (code, value) = button.read("AXSelected")
        return code.isUnanswered ? nil : value as? Bool ?? false
    }

    /// The card and the control to press first, or why nothing must be pressed.
    static func option(for answer: CardAnswer, in page: GeminiPage, now: Date) -> Result<(GeminiCard, AXNode), AgentFailure> {
        let hits = page.cards.filter { $0.card.id == answer.cardID }
        guard hits.count < 2 else { return .failure(AgentFailure(.ambiguousControl)) }
        if let refusal = CardGuard.refusal(answer, current: hits.first?.card, now: now) { return .failure(refusal) }
        if page.hasSheet { return .failure(AgentFailure(.dialogOpen)) }
        guard let card = hits.first, let button = card.options[answer.optionID] else { return .failure(AgentFailure(.controlNotFound)) }
        // `Submit` would hand over the user's own words as well.
        if card.hasDraft { return .failure(AgentFailure(.foreignDraft)) }
        return .success((card, button))
    }

    /// `Submit`, once the card is still the one that was shown and only the wanted option is selected.
    static func submit(_ optionID: String, of shown: ActionCard, in page: GeminiPage, isSelected: (AXNode) -> Bool?) -> Result<
        AXNode, AgentFailure
    > {
        if page.hasSheet { return .failure(AgentFailure(.dialogOpen)) }
        let hits = page.cards.filter { $0.card.id == shown.id }
        guard hits.count == 1, let card = hits.first else { return .failure(AgentFailure(hits.isEmpty ? .cardGone : .ambiguousControl)) }
        /// `Skip` has become `Submit`.
        func labels(_ card: ActionCard) -> [String] { card.options.filter { $0.id != GeminiRecognizer.skip }.map(\.label) }
        guard card.card.kind == .choice, card.card.body == shown.body, labels(card.card) == labels(shown) else {
            return .failure(AgentFailure(.cardChanged))
        }
        if card.hasDraft { return .failure(AgentFailure(.foreignDraft)) }
        var selected: Set<String> = []
        for (id, button) in card.options where id != GeminiRecognizer.skip {
            guard let isOn = isSelected(button) else { return .failure(AgentFailure(.cannotRead)) }
            if isOn { selected.insert(id) }
        }
        // Another one is selected, by whomever: `Submit` would hand that over.
        guard selected.isSubset(of: [optionID]) else { return .failure(AgentFailure(.cardChanged)) }
        guard selected.contains(optionID) else { return .failure(AgentFailure(.controlNotFound)) }
        guard let submit = card.submit else { return .failure(AgentFailure(.controlNotFound)) }
        return submit.isEnabled ? .success(submit) : .failure(AgentFailure(.controlDisabled))
    }

    // MARK: Functions

    public func perform(_ request: FunctionRequest) async -> ActionOutcome {
        guard AXElement.isTrusted else { return .notDone(AgentFailure(.noPermission)) }
        guard request.gesture.isFresh(at: Date()) else { return .notDone(AgentFailure(.gestureExpired)) }
        let hosts = processes.running(identity.vendorBundleID)
        guard hosts.count < 2 else { return .notDone(AgentFailure(.ambiguousControl)) }
        let outcome = run(request, host: hosts.first.map { GeminiHost(pid: $0) })
        // A start leaves the page on a new chat. The next looks change over to the agent.
        lookAgain(expectsAnswer: hosts.isEmpty)
        return outcome
    }

    public func prepare(_ cause: PrepareCause) async -> PrepareOutcome {
        let outcome = makeReady(cause)
        switch outcome {
        // Nothing has happened, and the loop goes on by itself.
        case .deferred, .waiting: break
        case .ready, .notNeeded, .failed: lookAgain(expectsAnswer: false)
        }
        return outcome
    }
}

import Foundation

/// Every state the UI must be able to show, without a vendor.
public enum FakeScenario: String, CaseIterable, Sendable {
    case quiet
    case newReply
    case waitingQuestion
    case choiceCard
    /// Details arrive hidden and are expanded by AgentSession after a moment.
    case approval
    /// About 57 s old: the time runs out.
    case approvalUrgent
    /// Older than 108 s.
    case approvalLate
    /// A Dot card. Answer it and play the scenario again: the same words then "look answered".
    case repeatedApproval
    case folderAccess
    case working
    case stuck
    case failedTurn
    case slowSend
    /// The next send is locked until the agent replies (12 s).
    case sendLocked
    case uncertainSend
    case rejectedSend
    case needsWarmUp
    /// Muse went offline after a while without use. Read as usual, but nothing can be delivered.
    case asleep
    case dialogOpen
    case foreignDraft
    case inCall
    case cannotRead
    case timedOut
    /// The backend stops reporting. AgentSession must notice.
    case silent
    case notRunning
    case helperNotRunning
    case noPermission
    /// Only the vendor's menu is available (Duet).
    case menuOnly
    /// The same, and the menu has Duet's "Needs you" row.
    case menuNeedsYou
    case notConnected
}

/// What the vendor says about the last message. An enum of its own, because a new `FakeScenario` would
/// break every switch over that one.
public enum FakeDeliveryScenario: String, CaseIterable, Sendable {
    /// "Still sending" for 40 s now.
    case deliveryPending
    /// Given up after about 300 s, with a "Try again" card, as Muse does it. Pressing it works.
    case deliveryNotConfirmed
}

/// Scripted backend for the UI, previews and tests. Reacts to sends, answers and functions.
public actor FakeAgent: AgentBackend {
    public nonisolated let identity: AgentIdentity
    private nonisolated let hub = Broadcast<AgentReading>(keepAll: true)
    private var scenario: FakeScenario
    /// 1 = real time, 0 = at once (tests).
    private let speed: Double
    private var messages: [ObservedMessage] = []
    private var cards: [ActionCard] = []
    private var gate: SendGate = .open
    private var activity: AgentActivity = .idle
    private var link: AgentLink = .readable
    private var capabilities = CapabilitySet.all
    private var blockers: [Blocker] = []
    private var functions: [VendorFunction]
    private var delivery: VendorDelivery = .unknown
    private var deliveryScenario: FakeDeliveryScenario?
    private var nextCard = 0
    private var generation = 0
    public private(set) var sentTexts: [String] = []
    public private(set) var answers: [CardAnswer] = []
    public private(set) var performed: [VendorFunctionID] = []

    public init(_ identity: AgentIdentity, scenario: FakeScenario = .quiet, speed: Double = 1) {
        self.identity = identity
        self.scenario = scenario
        self.speed = speed
        functions = Self.functions(for: identity.id)
    }

    public init(_ identity: AgentIdentity, delivery: FakeDeliveryScenario, speed: Double = 1) {
        self.identity = identity
        scenario = .quiet
        self.speed = speed
        functions = Self.functions(for: identity.id)
        deliveryScenario = delivery
    }

    public nonisolated func readings() -> AsyncStream<AgentReading> { hub.stream() }
    public func start() async { if let deliveryScenario { run(deliveryScenario) } else { run(scenario) } }
    public func stop() async { generation += 1 }
    public func setPace(_ pace: PollingPace) async {}
    public func refresh() async { if scenario != .silent { publish() } }

    public func play(_ scenario: FakeScenario) { run(scenario) }
    public func play(delivery scenario: FakeDeliveryScenario) { run(scenario) }

    // MARK: Script

    private func run(_ scenario: FakeDeliveryScenario) {
        run(.quiet)
        deliveryScenario = scenario
        messages.append(.init(text: "Keep Thursday afternoon free as well", author: .user))
        switch scenario {
        case .deliveryPending: delivery = .pending(since: Date().addingTimeInterval(-40))
        case .deliveryNotConfirmed:
            delivery = .notConfirmed
            cards = [
                ActionCard(
                    id: cardID(), kind: .retry, title: "Delivery not confirmed",
                    options: [CardOption(id: "0", label: "Try again", role: .retry)], staysAfterAnswer: false)
            ]
        }
        publish()
    }

    private func run(_ scenario: FakeScenario) {
        delivery = .unknown
        deliveryScenario = nil
        generation += 1
        self.scenario = scenario
        messages = [
            ObservedMessage(text: "Summarize last week’s meeting notes on one page", author: .user),
            ObservedMessage(text: "Done. Saved in Documents, four to-dos in total.", author: .agent),
        ]
        cards = []
        gate = .open
        activity = .idle
        link = .readable
        capabilities = .all
        blockers = []
        functions = Self.functions(for: identity.id)
        if isMenuOnly {
            // Never had a conversation, so there is nothing to show from before either.
            messages = []
            capabilities = CapabilitySet([.noticeActivity: .limited(.noExplicitWaitingSignal), .vendorFunctions: .available])
            gate = .unavailable
        }
        publish(age: 130)

        switch scenario {
        case .quiet, .slowSend, .sendLocked, .uncertainSend, .rejectedSend: publish()
        case .newReply:
            say("The weekly report draft is ready, two sections longer than last week.", arrival: true)
        case .waitingQuestion:
            say("Move Friday’s review to 3 PM?", arrival: true)
        case .choiceCard:
            let text = "Both drafts are ready. Which one should be sent?"
            messages.append(.init(text: text, author: .agent))
            cards = [
                ActionCard(
                    id: cardID(), kind: .choice, title: "", body: text,
                    options: [
                        CardOption(id: "0", label: "Formal", role: .choice), CardOption(id: "1", label: "Short", role: .choice),
                    ])
            ]
            publish(arrival: true)
        case .approval:
            publish(age: 2)
            cards = [approval(.collapsed)]
            publish()
        case .approvalUrgent:
            publish(age: 48)
            cards = [approval(.shown(Self.paths))]
            publish()
        case .approvalLate:
            cards = [approval(.shown(Self.paths))]
            publish()
        case .repeatedApproval:
            let text = "Run “swift test” in the terminal?"
            messages.append(.init(text: text, author: .agent))
            cards = [ActionCard(id: cardID(), kind: .approval, title: "", body: text, options: Self.dotApproval)]
            publish(arrival: true)
        case .folderAccess:
            cards = [
                ActionCard(
                    id: cardID(), kind: .handOff, title: "Access to the Documents folder is required", options: [],
                    handOffFunction: .openVendor)
            ]
            publish()
        case .working:
            activity = .working(since: Date().addingTimeInterval(-8))
            publish()
        case .stuck:
            activity = .stuck(since: Date().addingTimeInterval(-95))
            publish()
        case .failedTurn:
            cards = [
                ActionCard(
                    id: cardID(), kind: .retry, title: "Something went wrong while running the task",
                    options: [CardOption(id: "0", label: "Try again", role: .retry)], staysAfterAnswer: false)
            ]
            publish()
        case .needsWarmUp:
            link = .partial(.needsWarmUp)
            gate = .locked(.needsWarmUp)
            publish()
        case .asleep:
            gate = .locked(.asleep)
            publish()
        case .dialogOpen:
            blockers = [.dialog(title: "Settings")]
            gate = .locked(.blocked(blockers[0]))
            publish()
        case .foreignDraft:
            blockers = [.foreignDraft]
            gate = .locked(.blocked(.foreignDraft))
            publish()
        case .inCall:
            activity = .inCall(since: Date().addingTimeInterval(-73), muted: false)
            publish()
        case .cannotRead: fail(.interfaceChanged(code: "composer"))
        case .timedOut: fail(.timedOut)
        case .notRunning: fail(.notRunning)
        case .helperNotRunning: fail(.helperNotRunning)
        case .noPermission: fail(.noPermission)
        case .notConnected: fail(.notConnected)
        case .silent: publish(nextIn: 2)
        case .menuOnly: publish()
        case .menuNeedsYou:
            functions.insert(
                VendorFunction(
                    id: Self.needsYouRow, title: "Needs you", group: .app, sideEffect: .opensWindow, isVerified: true, token: "fake"), at: 0
            )
            cards = [
                ActionCard(
                    id: cardID(), kind: .handOff, title: "Needs you", options: [], handOffFunction: Self.needsYouRow,
                    staysAfterAnswer: false)
            ]
            publish()
        }
    }

    private func fail(_ reason: UnreadableReason) {
        link = .unreadable(reason)
        gate = .unavailable
        activity = .unknown
        publish()
    }

    private func say(_ text: String, arrival: Bool) {
        messages.append(.init(text: text, author: .agent))
        publish(arrival: arrival)
    }

    private func cardID() -> String {
        nextCard += 1
        return "fake-\(nextCard)"
    }

    private var isMenuOnly: Bool { scenario == .menuOnly || scenario == .menuNeedsYou }
    private static let needsYouRow = VendorFunctionID.menuRow([0])

    private static let paths = [
        CardDetail(.text, "Move or rename 1 file"),
        CardDetail(.path, "~/Documents/Weekly/draft-3.md"),
        CardDetail(.path, "~/Documents/Weekly/2026-W52.md"),
    ]
    private static let dotApproval = [
        CardOption(id: "0", label: "Approve and Run", role: .approve),
        CardOption(id: "1", label: "Reject", role: .deny),
    ]

    private func approval(_ details: CardDetails) -> ActionCard {
        ActionCard(
            id: cardID(), kind: .approval, title: "Manage files", body: "Allow the assistant to move or rename a file?",
            details: details,
            options: [
                CardOption(id: "0", label: "Allow", role: .approve),
                CardOption(id: "1", label: "Always allow", role: .approveAlways),
                CardOption(id: "2", label: "Deny", role: .deny),
            ],
            responseWindow: .muse, staysAfterAnswer: false)
    }

    private func publish(arrival: Bool = false, age: TimeInterval = 0, nextIn: TimeInterval = 3600) {
        let readable: Bool
        if case .unreadable = link { readable = false } else { readable = true }
        hub.publish(
            AgentReading(
                agent: identity.id, capturedAt: Date().addingTimeInterval(-age), nextReadingBy: Date().addingTimeInterval(nextIn),
                link: link, capabilities: capabilities, activity: activity,
                messages: readable && capabilities.has(.readMessages) ? MessageWindow(messages, newArrival: arrival) : nil,
                cards: readable && (capabilities.has(.answerCards) || scenario == .menuNeedsYou) ? cards : nil,
                sendGate: gate, blockers: blockers, functions: functions, delivery: delivery))
    }

    private func pause(_ seconds: Double) async {
        if speed > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * speed * 1_000_000_000)) }
    }

    private func confirmDelivery() { if delivery != .unknown { delivery = .delivered } }

    /// Runs later unless another scenario was started.
    private func later(_ seconds: Double, _ body: @escaping @Sendable (isolated FakeAgent) -> Void) {
        let mine = generation
        Task {
            await pause(seconds)
            if mine == generation { body(self) }
        }
    }

    // MARK: Commands

    public func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        if case .locked(.blocked) = gate { return .notSent(AgentFailure(.dialogOpen)) }
        if gate != .open, permission == .invisibleOnly { return .notSent(AgentFailure(.needsWarmUp)) }
        guard gate != .unavailable else { return .notSent(AgentFailure(.cannotRead)) }
        await pause(scenario == .slowSend ? 4 : 0.4)
        if scenario == .rejectedSend { return .notSent(AgentFailure(.textRejected)) }
        if scenario == .uncertainSend { return .uncertain(AgentFailure(.timedOut, detail: "ax -25204")) }
        sentTexts.append(message.text)
        messages.append(.init(text: message.text, author: .user))
        gate = identity.id == .dot || scenario == .sendLocked ? .locked(.awaitingReply(since: Date())) : .open
        activity = .working(since: Date())
        if deliveryScenario != nil { delivery = .pending(since: Date()) }
        publish()
        later(scenario == .sendLocked ? 12 : 3) { fake in
            fake.gate = .open
            fake.activity = .idle
            fake.confirmDelivery()
            fake.say("Received.", arrival: true)
        }
        return .sent
    }

    public func expandDetails(cardID: String) async -> ActionOutcome {
        guard let index = cards.firstIndex(where: { $0.id == cardID }) else { return .notDone(AgentFailure(.cardGone)) }
        await pause(0.6)
        guard cards.indices.contains(index) else { return .notDone(AgentFailure(.cardGone)) }
        cards[index].details = .shown(Self.paths)
        publish()
        return .done
    }

    public func answer(_ answer: CardAnswer) async -> ActionOutcome {
        let current = cards.first { $0.id == answer.cardID }
        if let refusal = CardGuard.refusal(answer, current: current, now: Date()) { return .notDone(refusal) }
        await pause(0.8)
        answers.append(answer)
        let role = current?.options.first { $0.id == answer.optionID }?.role
        if current?.staysAfterAnswer == false { cards.removeAll { $0.id == answer.cardID } }
        if role == .retry, delivery == .notConfirmed { delivery = .pending(since: Date()) }
        activity = .working(since: Date())
        publish()
        later(2) { fake in
            fake.activity = .idle
            fake.confirmDelivery()
            fake.say(role == .deny ? "Understood. I won’t do this step." : "Done.", arrival: true)
        }
        return .done
    }

    public func perform(_ request: FunctionRequest) async -> ActionOutcome {
        await pause(0.5)
        performed.append(request.id)
        switch request.id {
        case .closeVendorDialog:
            blockers = []
            gate = .open
        case .startCall: activity = .inCall(since: Date(), muted: false)
        case .endCall: activity = .idle
        case .toggleMute:
            if case .inCall(let since, let muted) = activity { activity = .inCall(since: since, muted: !(muted ?? false)) }
        case .appearance:
            if let index = functions.firstIndex(where: { $0.id == .appearance }) {
                functions[index].control = .choice(current: request.value, values: ["compact", "expanded"])
            }
        case Self.needsYouRow:
            cards = []
            functions.removeAll { $0.id == Self.needsYouRow }
        case .quitVendor: link = .unreadable(.notRunning); gate = .unavailable
        default: break
        }
        publish()
        return .done
    }

    public func prepare(_ cause: PrepareCause) async -> PrepareOutcome {
        guard gate == .locked(.needsWarmUp) || gate == .locked(.asleep) else { return .notNeeded }
        // Leave the state visible for a while when it was not the user who asked.
        if cause == .automatic { return .deferred(retryAfter: 60) }
        await pause(1.8)
        link = .readable
        gate = .open
        publish()
        return .ready(PrepareReport(visibleSeconds: 1.8, keyboardFocusSeconds: 1.8))
    }

    // MARK: Function lists, same shape as the real backends

    static func functions(for agent: AgentID) -> [VendorFunction] {
        switch agent {
        case .dot:
            return [
                VendorFunction(id: .startCall, title: "Start Call", group: .call, isVerified: true),
                VendorFunction(
                    id: .endCall, title: "End Call", group: .call,
                    sideEffect: SideEffect(.flash, visibleSeconds: 0.1, keyboardFocusSeconds: 1.1), isVerified: true),
                VendorFunction(
                    id: .toggleMute, title: "Mute", group: .call, control: .toggle(isOn: false),
                    sideEffect: SideEffect(.flash, visibleSeconds: 0.1, keyboardFocusSeconds: 1.1), isVerified: false),
                VendorFunction(
                    id: .attachFile, title: "Attach Files…", group: .conversation, availability: .userFinishes,
                    sideEffect: .opensWindow, isVerified: true),
                VendorFunction(
                    id: .appearance, title: "Panel Size", group: .settings,
                    control: .choice(current: "expanded", values: ["compact", "expanded"]), isVerified: true),
                VendorFunction(id: .openVendor, title: "Open Dot in ChatGPT", group: .app, sideEffect: .opensWindow, isVerified: true),
                VendorFunction(
                    id: .removeVendorIcon, title: "Remove Menu Bar Icon…", group: .app, sideEffect: .opensWindow,
                    needsSecondClick: true, isVerified: true),
            ]
        case .muse:
            return [
                VendorFunction(id: .startCall, title: "Start Call", group: .call, isVerified: true),
                VendorFunction(id: .endCall, title: "End Call", group: .call, isVerified: true),
                VendorFunction(
                    id: .closeVendorDialog, title: "Close Dialog", group: .conversation,
                    sideEffect: SideEffect(.flash, visibleSeconds: 0.5, keyboardFocusSeconds: 0.5), isVerified: true),
                VendorFunction(id: .openVendor, title: "Open Muse", group: .app, sideEffect: .opensWindow, isVerified: true),
                VendorFunction(id: .checkForUpdates, title: "Check for Updates…", group: .app, sideEffect: .opensWindow, isVerified: true),
                VendorFunction(
                    id: .quitVendor, title: "Quit Muse", group: .app, sideEffect: SideEffect(.quitsVendor),
                    needsSecondClick: true, isVerified: true),
            ]
        case .gemini:
            return [
                VendorFunction(id: .quickChat, title: "Open Mini Chat", group: .conversation, sideEffect: .opensWindow, isVerified: true),
                VendorFunction(
                    id: .vendorSettings, title: "Open Settings…", group: .settings, availability: .userFinishes,
                    sideEffect: .opensWindow, isVerified: true),
                VendorFunction(id: .openVendor, title: "Open Gemini", group: .app, sideEffect: .opensWindow, isVerified: true),
                VendorFunction(id: .checkForUpdates, title: "Check for Updates…", group: .app, sideEffect: .opensWindow, isVerified: true),
                VendorFunction(
                    id: .quitVendor, title: "Quit Gemini", group: .app, sideEffect: SideEffect(.quitsVendor),
                    needsSecondClick: true, isVerified: true),
            ]
        default:
            return [
                VendorFunction(
                    id: .menuRow([4]), title: "Open Claude Duet", group: .app, sideEffect: .opensWindow,
                    isVerified: true, token: "fake"),
                VendorFunction(
                    id: .menuRow([5]), title: "Settings…", group: .app, sideEffect: .opensWindow,
                    isVerified: true, token: "fake"),
                VendorFunction(
                    id: .menuRow([2]), title: "Stop Sharing", group: .settings, needsSecondClick: true,
                    isVerified: false, token: "fake"),
            ]
        }
    }
}

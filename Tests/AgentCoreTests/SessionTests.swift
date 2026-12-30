import XCTest
@testable import AgentCore

/// Drives AgentSession with FakeAgent. No vendor, no real folder.
final class SessionTests: XCTestCase {
    private var folder: URL!
    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("SessionTests-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func make(_ scenario: FakeScenario, _ identity: AgentIdentity = .muse, speed: Double = 0) async -> (AgentSession, FakeAgent) {
        let fake = FakeAgent(identity, scenario: scenario, speed: speed)
        let session = AgentSession(backend: fake, store: LocalStore(folder: folder))
        await session.start()
        return (session, fake)
    }

    @discardableResult
    private func wait(
        _ session: AgentSession, _ what: String, seconds: Double = 5,
        _ matches: @escaping @Sendable (AgentState) -> Bool
    ) async throws -> AgentState {
        let found = await withTaskGroup(of: AgentState?.self) { group in
            group.addTask {
                for await state in session.states() where matches(state) { return state }
                return nil
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return try XCTUnwrap(found, "never reached: \(what)")
    }

    func testEveryScenarioReachesItsState() async throws {
        let expected: [FakeScenario: @Sendable (AgentState) -> Bool] = [
            .quiet: { $0.link == .readable && $0.attention.isEmpty && !$0.items.isEmpty },
            .newReply: { $0.attention.map(\.kind) == [.newReply] },
            .waitingQuestion: { $0.attention.map(\.kind) == [.question] },
            .choiceCard: { $0.attention.map(\.kind) == [.choice] },
            .approval: { state in
                guard let card = state.cards.first?.card, case .shown = card.details else { return false }
                return state.attention.map(\.kind) == [.approval]
            },
            .approvalUrgent: {
                if case .inTime(let left)? = $0.cards.first?.urgency(at: Date()) { return left < 15 } else { return false }
            },
            .approvalLate: { $0.cards.first?.urgency(at: Date()) == .probablyTooLate },
            .folderAccess: { $0.attention.map(\.kind) == [.handOff] },
            .working: { if case .working = $0.activity { return true } else { return false } },
            .stuck: { $0.attention.map(\.kind) == [.stuck] },
            .failedTurn: { $0.attention.map(\.kind) == [.failed] },
            .needsWarmUp: {
                $0.send == .locked(.needsWarmUp) && $0.link == .partial(.needsWarmUp)
                    && $0.preparation == .waitingForQuietMoment
            },
            .asleep: { $0.send == .locked(.asleep) && $0.isAsleep && $0.link == .readable && $0.preparation == .none },
            .dialogOpen: { $0.attention.map(\.kind) == [.blocked] },
            .foreignDraft: { $0.send == .locked(.blocked(.foreignDraft)) },
            .inCall: { if case .inCall = $0.activity { return true } else { return false } },
            .cannotRead: { $0.link == .unreadable(.interfaceChanged(code: "composer")) && $0.lastReadAt != nil && !$0.items.isEmpty },
            .timedOut: { $0.link == .unreadable(.timedOut) },
            .silent: { $0.link == .unreadable(.stale) && $0.send == .unavailable },
            .notRunning: { $0.link == .unreadable(.notRunning) },
            .helperNotRunning: { $0.link == .unreadable(.helperNotRunning) },
            .noPermission: { $0.link == .unreadable(.noPermission) },
            .menuOnly: { !$0.capabilities.has(.sendMessage) && $0.capabilities.has(.vendorFunctions) && $0.send == .unavailable },
            .menuNeedsYou: { !$0.capabilities.has(.sendMessage) && $0.attention.map(\.kind) == [.handOff] },
            .notConnected: { $0.link == .unreadable(.notConnected) },
        ]
        // The rest is reached by an action, in the tests below.
        let byAction: Set<FakeScenario> = [.slowSend, .sendLocked, .uncertainSend, .rejectedSend, .repeatedApproval]
        XCTAssertEqual(Set(expected.keys).union(byAction), Set(FakeScenario.allCases))
        for (scenario, matches) in expected {
            let (session, _) = await make(scenario)
            try await wait(session, scenario.rawValue, matches)
            await session.stop()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func testSendAndReply() async throws {
        let (session, fake) = await make(.quiet)
        try await wait(session, "ready") { $0.send == .ready }
        let result = await session.send("hello")
        XCTAssertEqual(result, .sent)
        let state = try await wait(session, "reply") { $0.items.last?.text == "Received." }
        XCTAssertEqual(state.items.filter { $0.text == "hello" }.count, 1)
        let sent = await fake.sentTexts
        XCTAssertEqual(sent, ["hello"])
    }

    func testMessageDuringLockIsQueuedAndGoesOutAfterTheReply() async throws {
        let (session, fake) = await make(.quiet, .dot, speed: 0.1)
        try await wait(session, "ready") { $0.send == .ready }
        _ = await session.send("one")
        try await wait(session, "locked") { if case .locked(.awaitingReply) = $0.send { return true } else { return false } }
        let second = await session.send("two")
        XCTAssertEqual(second, .queued)
        try await wait(session, "sent from queue") { $0.items.contains { $0.text == "two" && $0.delivery == .sent } }
        let sent = await fake.sentTexts
        XCTAssertEqual(sent, ["one", "two"])
    }

    func testUncertainSendIsNeverRepeated() async throws {
        let (session, fake) = await make(.uncertainSend)
        try await wait(session, "ready") { $0.send == .ready }
        let first = await session.send("send only once")
        XCTAssertEqual(first, .uncertain)
        XCTAssertEqual(session.current.attention.map(\.kind), [.uncertain])
        let blocked = await session.send("something else")
        XCTAssertEqual(blocked, .returned(AgentFailure(.busy)))
        await session.refresh()
        let sent = await fake.sentTexts
        XCTAssertTrue(sent.isEmpty)
        // Survives a restart of the app.
        await session.stop()
        let (again, _) = await make(.quiet)
        try await wait(again, "still uncertain") { if case .uncertain = $0.send { return true } else { return false } }
        let text = await again.resolveUncertain(.wasNotSent)
        XCTAssertEqual(text, "send only once")
        XCTAssertFalse(again.current.items.contains { $0.text == "send only once" })
    }

    func testRejectedSendComesBack() async throws {
        let (session, _) = await make(.rejectedSend)
        try await wait(session, "ready") { $0.send == .ready }
        let result = await session.send("x")
        XCTAssertEqual(result, .returned(AgentFailure(.textRejected)))
        XCTAssertFalse(session.current.items.contains { $0.text == "x" })
    }

    func testAnswerNeedsTheShownCardAndIsRemembered() async throws {
        let (session, fake) = await make(.repeatedApproval, .dot)
        let shown = try await wait(session, "card") { !$0.cards.isEmpty }
        let card = try XCTUnwrap(shown.cards.first?.card)
        let old = CardAnswer(card: card, optionID: "0", gesture: UserGesture(at: Date().addingTimeInterval(-60)))
        let expired = await session.answer(old)
        XCTAssertEqual(expired, .notDone(AgentFailure(.gestureExpired)))
        let done = await session.answer(CardAnswer(card: card, optionID: "0", gesture: UserGesture()))
        XCTAssertEqual(done, .done)
        try await wait(session, "answered") { if case .answered = $0.cards.first?.progress { return true } else { return false } }
        let again = await session.answer(CardAnswer(card: card, optionID: "0", gesture: UserGesture()))
        XCTAssertEqual(again, .notDone(AgentFailure(.cardAnswered)))

        // The same words appear again under a new id: not offered as open, not hidden either.
        await fake.play(.repeatedApproval)
        let next = try await wait(session, "looks answered") {
            if case .looksAnswered = $0.cards.first?.progress { return $0.cards.first?.id != card.id } else { return false }
        }
        let repeated = try XCTUnwrap(next.cards.first?.card)
        let refused = await session.answer(CardAnswer(card: repeated, optionID: "0", gesture: UserGesture()))
        XCTAssertEqual(refused, .notDone(AgentFailure(.cardAnswered)))
        let accepted = await session.answer(CardAnswer(card: repeated, optionID: "0", gesture: UserGesture(), treatAsNew: true))
        XCTAssertEqual(accepted, .done)
        let answers = await fake.answers
        XCTAssertEqual(answers.count, 2)
    }

    func testUserCanPrepareAndQueuedTextGoesOut() async throws {
        let (session, fake) = await make(.needsWarmUp, .dot)
        try await wait(session, "locked") { $0.send == .locked(.needsWarmUp) }
        let queued = await session.send("send after waking")
        XCTAssertEqual(queued, .queued)
        _ = await session.prepare(UserGesture())
        try await wait(session, "sent") {
            $0.items.contains { $0.text == "send after waking" && $0.delivery == .sent } && $0.preparation == .none
        }
        let sent = await fake.sentTexts
        XCTAssertEqual(sent, ["send after waking"])
        await session.stop()
    }

    func testCardsAreGoneWhenTheVendorIsNotRunning() async throws {
        let (session, fake) = await make(.approval)
        try await wait(session, "card") { !$0.cards.isEmpty }
        await fake.play(.notRunning)
        try await wait(session, "no card") { $0.link == .unreadable(.notRunning) && $0.cards.isEmpty && $0.attention.isEmpty }
    }

    func testFunctionsNeedAFreshGestureAndASecondClick() async throws {
        let (session, fake) = await make(.quiet)
        let state = try await wait(session, "functions") { !$0.functions.isEmpty }
        let quit = try XCTUnwrap(state.functions.first { $0.id == .quitVendor })
        let once = await session.perform(FunctionRequest(quit, gesture: UserGesture()))
        XCTAssertEqual(once, .notDone(AgentFailure(.needsSecondClick)))
        let twice = await session.perform(FunctionRequest(quit, gesture: UserGesture(), confirmedTwice: true))
        XCTAssertEqual(twice, .done)
        let performed = await fake.performed
        XCTAssertEqual(performed, [.quitVendor])
    }
}

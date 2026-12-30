import XCTest
@testable import AgentCore

/// Seen in the real app: a queued message was held as failed, because the vendor's pop-up was
/// still closing when it was its turn. What certainly did not go out keeps its place.
final class QueueRetryTests: XCTestCase {
    private var folder: URL!
    private var backend: ScriptedBackend!
    private var session: AgentSession!
    private var page = [ObservedMessage(text: "old", author: .agent)]

    override func setUp() async throws { await reset() }
    override func tearDown() async throws {
        await session.stop()
        try? FileManager.default.removeItem(at: folder)
    }
    private func reset(automatic: Bool = false) async {
        if let session { await session.stop() }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("QueueRetryTests-\(UUID().uuidString)")
        backend = ScriptedBackend()
        page = [ObservedMessage(text: "old", author: .agent)]
        session = AgentSession(backend: backend, store: LocalStore(folder: folder), warmsUpAutomatically: automatic)
        await session.start()
    }
    private func settle(_ seconds: Double = 0.1) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    private func read(_ gate: SendGate, link: AgentLink = .readable, arrival: Bool = false) async {
        backend.read(gate, link: link, page, arrival: arrival, cards: [])
        await settle()
    }
    private func ours(_ text: String) { page.append(ObservedMessage(text: text, author: .user)) }
    private func theirs(_ text: String) { page.append(ObservedMessage(text: text, author: .agent)) }
    private var waiting: SendGate { .locked(.awaitingReply(since: Date())) }
    private var hold: QueueHold? {
        if case .queued(_, let hold) = session.current.send { return hold }
        return nil
    }
    /// "one" went out, "two" waits for the reply to it.
    private func queueSecond() async {
        await read(.open)
        let first = await session.send("one")
        XCTAssertEqual(first, .sent)
        ours("one")
        await read(waiting)
        let second = await session.send("two")
        XCTAssertEqual(second, .queued)
    }

    func testNotYetPossibleKeepsItsPlace() async {
        for code in [AgentFailure.Code.vendorWindowOnScreen, .needsWarmUp, .controlDisabled, .cannotRead] {
            await reset()
            await queueSecond()
            backend.outcome = .notSent(AgentFailure(code))
            theirs("done")
            await read(.open, arrival: true)
            XCTAssertEqual(backend.sent, ["one", "two"], "\(code)")
            XCTAssertEqual(hold, .waitingForReply, "\(code)")
            XCTAssertEqual(session.current.items.map(\.text), ["old", "one", "done"])
            // Not before the vendor was looked at again, and not while the gate is closed.
            await settle()
            await read(.locked(.blocked(.vendorWindowOnScreen)))
            XCTAssertEqual(backend.sent.count, 2, "\(code)")
            backend.outcome = .sent
            await read(.open)
            XCTAssertEqual(backend.sent, ["one", "two", "two"], "\(code)")
            XCTAssertNil(hold)
            await read(.open)
            XCTAssertEqual(backend.sent.count, 3)
            XCTAssertEqual(session.current.items.map(\.text), ["old", "one", "done", "two"])
        }
    }

    /// Everybody who gets a state draws again. With the panel closed the time of a reading is no reason for that.
    func testTimeOfReadingAloneIsHeldBack() async {
        await session.setPace(.background)
        await read(.open)
        let first = session.current
        await read(.open)
        await read(.open)
        XCTAssertEqual(session.current, first)
        // Opened: the latest one, and from now on every one.
        await session.setPace(.watching)
        let opened = session.current
        XCTAssertGreaterThan(opened.lastReadAt!, first.lastReadAt!)
        await read(.open)
        XCTAssertGreaterThan(session.current.lastReadAt!, opened.lastReadAt!)
        await session.setPace(.background)
        theirs("new")
        await read(.open, arrival: true)
        XCTAssertEqual(session.current.items.last?.text, "new")
        // The hint for an unread mark comes with the time, so its states go on.
        backend.read(.open, page, unread: .some)
        await settle()
        let marked = session.current
        backend.read(.open, page, unread: .some)
        await settle()
        XCTAssertGreaterThan(session.current.lastReadAt!, marked.lastReadAt!)
    }

    func testGivesUpAfterThreeMoreTries() async {
        await queueSecond()
        backend.outcome = .notSent(AgentFailure(.controlDisabled))
        theirs("done")
        for _ in 0..<7 { await read(.open) }
        XCTAssertEqual(backend.sent, ["one"] + Array(repeating: "two", count: 4))
        XCTAssertEqual(hold, .failed(AgentFailure(.controlDisabled)))
        let text = await session.cancelQueued()
        XCTAssertEqual(text, "two")
    }

    func testOtherFailuresAreNotRepeated() async {
        for code in [AgentFailure.Code.textRejected, .foreignDraft, .vendorError, .timedOut] {
            await reset()
            await queueSecond()
            backend.outcome = .notSent(AgentFailure(code))
            theirs("done")
            for _ in 0..<3 { await read(.open) }
            XCTAssertEqual(backend.sent.count, 2, "\(code)")
            XCTAssertEqual(hold, .failed(AgentFailure(code)))
        }
    }

    func testUncertainIsNeverRepeated() async {
        await queueSecond()
        backend.outcome = .uncertain(AgentFailure(.vendorWindowOnScreen))
        theirs("done")
        for _ in 0..<4 { await read(.open) }
        XCTAssertEqual(backend.sent, ["one", "two"])
        guard case .uncertain = session.current.send else { return XCTFail("\(session.current.send)") }
    }

    /// The backend says that it did not go out, but the page shows it. One of them is wrong: the user decides.
    func testShownOnThePageIsNotRepeated() async {
        await queueSecond()
        backend.outcome = .notSent(AgentFailure(.controlDisabled))
        backend.sendDelay = 0.3
        theirs("done")
        await read(.open)
        ours("two")
        await read(waiting)
        await settle(0.3)
        for _ in 0..<3 { await read(.open) }
        XCTAssertEqual(backend.sent, ["one", "two"])
        XCTAssertEqual(hold, .failed(AgentFailure(.controlDisabled)))
    }

    /// The same, but the page that shows it is read only after the backend has answered. The Dot does not
    /// always say who wrote a message.
    func testShownOnThePageAfterwardsIsNotRepeated() async {
        for author in [MessageAuthor.user, .unknown] {
            await reset()
            await queueSecond()
            backend.outcome = .notSent(AgentFailure(.controlDisabled))
            theirs("done")
            await read(.open)
            page.append(ObservedMessage(text: "two", author: author))
            for _ in 0..<3 { await read(.open) }
            XCTAssertEqual(backend.sent, ["one", "two"], "\(author)")
            XCTAssertEqual(hold, .failed(AgentFailure(.controlDisabled)))

            await reset()
            await read(.open)
            backend.outcome = .notSent(AgentFailure(.needsWarmUp))
            let result = await session.send("one")
            XCTAssertEqual(result, .queued)
            page.append(ObservedMessage(text: "one", author: author))
            for _ in 0..<3 { await read(.open) }
            XCTAssertEqual(backend.sent, ["one"], "\(author)")
            XCTAssertEqual(hold, .failed(AgentFailure(.needsWarmUp)))
        }
    }

    func testQuestionBetweenTwoTriesHoldsIt() async {
        await queueSecond()
        backend.outcome = .notSent(AgentFailure(.vendorWindowOnScreen))
        theirs("done")
        await read(.open, arrival: true)
        backend.outcome = .sent
        theirs("Which file?")
        await read(.open, arrival: true)
        XCTAssertEqual(backend.sent, ["one", "two"])
        XCTAssertEqual(hold, .agentAskedMeanwhile)
    }

    func testDirectSendWaitsForTheWarmUp() async {
        await read(.open)
        backend.outcome = .notSent(AgentFailure(.needsWarmUp))
        var result = await session.send("one")
        XCTAssertEqual(result, .queued)
        XCTAssertEqual(hold, .waitingForWarmUp)
        await read(.locked(.needsWarmUp))
        XCTAssertEqual(backend.sent, ["one"])
        backend.outcome = .sent
        await read(.open)
        XCTAssertEqual(backend.sent, ["one", "one"])
        XCTAssertNil(hold)

        // Everything else goes back into the input field at once.
        for code in [AgentFailure.Code.vendorWindowOnScreen, .controlDisabled, .cannotRead] {
            await reset()
            await read(.open)
            backend.outcome = .notSent(AgentFailure(code))
            result = await session.send("one")
            XCTAssertEqual(result, .returned(AgentFailure(code)))
            XCTAssertNil(hold)
        }
    }

    /// The question came while the message was on its way, so the message is no answer to it.
    func testQuestionDuringADirectSendHoldsIt() async {
        await read(.open)
        backend.outcome = .notSent(AgentFailure(.needsWarmUp))
        backend.sendDelay = 0.3
        async let result = session.send("one")
        await settle()
        theirs("Which file?")
        await read(.locked(.needsWarmUp), arrival: true)
        let outcome = await result
        XCTAssertEqual(outcome, .queued)
        backend.outcome = .sent
        await read(.open)
        XCTAssertEqual(backend.sent, ["one"])
        XCTAssertEqual(hold, .agentAskedMeanwhile)
    }

    // MARK: Paused

    func testPausedAgentIsLeftAlone() async {
        await reset(automatic: true)
        await queueSecond()
        for _ in 0..<3 { await read(.unavailable, link: .unreadable(.paused)) }
        XCTAssertEqual(session.current.link, .unreadable(.paused))
        XCTAssertEqual(backend.sent, ["one"])
        XCTAssertEqual(backend.prepares, 0)
        XCTAssertEqual(hold, .waitingForReply)
        // Resumed by the user in the vendor's app.
        theirs("here we go")
        await read(.open, arrival: true)
        XCTAssertEqual(backend.sent, ["one", "two"])
    }

    /// The pause is found out only when the message is on its way.
    func testPauseFoundWhileSendingLosesNothing() async {
        await queueSecond()
        backend.outcome = .notSent(AgentFailure(.controlDisabled))
        theirs("done")
        await read(.open)
        await read(.unavailable, link: .unreadable(.paused))
        XCTAssertEqual(hold, .waitingForReply)
        XCTAssertEqual(backend.sent.count, 2)
        let direct = await session.send("three")
        guard case .returned = direct else { return XCTFail("\(direct)") }
    }
}

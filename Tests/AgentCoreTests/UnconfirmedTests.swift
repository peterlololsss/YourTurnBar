import XCTest
@testable import AgentCore

/// What stays of "Delivery not confirmed" after a restart of Muse or YourTurnBar.
final class UnconfirmedTests: XCTestCase {
    private var folder: URL!
    private var backend: ScriptedBackend!
    private let retry = ActionCard(id: "r", kind: .retry, title: "t", options: [CardOption(id: "0", label: "Try again", role: .retry)])
    private let old = [ObservedMessage(text: "question", author: .user), ObservedMessage(text: "answer", author: .agent)]

    override func setUp() { reset() }
    private func reset() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("UnconfirmedTests-\(UUID().uuidString)")
        backend = ScriptedBackend()
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func read(_ delivery: VendorDelivery, _ messages: [ObservedMessage], cards: [ActionCard] = [], at time: Date = Date()) async {
        backend.publish(
            AgentReading(
                agent: .dot, capturedAt: time, nextReadingBy: time.addingTimeInterval(1000), link: .readable,
                capabilities: .all, activity: .idle, messages: MessageWindow(messages),
                cards: cards, sendGate: .open, delivery: delivery))
        await settle()
    }
    private func makeSession() async -> AgentSession {
        let session = AgentSession(backend: backend, store: LocalStore(folder: folder), warmsUpAutomatically: false)
        await session.start()
        return session
    }
    /// "new" was sent, and the vendor gave up on it.
    private func giveUp(_ text: String = "new") async -> AgentSession {
        let session = await makeSession()
        await read(.unknown, old)
        _ = await session.send(text)
        await read(.notConfirmed, old + [ours(text)], cards: [retry])
        return session
    }
    private func settle() async { try? await Task.sleep(nanoseconds: 100_000_000) }
    private func ours(_ text: String) -> ObservedMessage { .init(text: text, author: .user) }
    private func theirs(_ text: String) -> ObservedMessage { .init(text: text, author: .agent) }
    private func own(_ session: AgentSession) -> ConversationItem? { session.current.items.last { $0.author == .user } }

    func testNoteStaysWhenTheMessageVanishes() async {
        let session = await giveUp()
        let since = own(session)?.unconfirmedSince
        await read(.unknown, old)
        XCTAssertEqual(own(session)?.isUnconfirmed, true)
        XCTAssertEqual(session.current.attention.map(\.kind), [.uncertain])
        XCTAssertEqual(session.current.attention.first?.since, since)
        // The agent writes something by itself. That is no answer to a message that is not there.
        await read(.unknown, old + [theirs("something else")])
        XCTAssertEqual(own(session)?.isUnconfirmed, true)
        await session.settle(own(session)!.id)
        await read(.unknown, old + [theirs("something else")])
        XCTAssertEqual(own(session)?.isUnconfirmed, false)
        XCTAssertFalse(session.current.attention.contains { $0.kind == .uncertain })
        await session.stop()
    }

    /// The vanished message repeats the one before it, which has its answer.
    func testAnswerToAnEarlierEqualMessageIsNoAnswer() async {
        let session = await giveUp("question")
        await read(.unknown, old)
        await read(.unknown, old + [theirs("something else")])
        XCTAssertEqual(own(session)?.isUnconfirmed, true)
        await session.stop()
    }

    func testReplyOrDeliveryRemovesTheNote() async {
        var session = await giveUp()
        await read(.unknown, old + [ours("new"), theirs("yes")])
        XCTAssertEqual(own(session)?.isUnconfirmed, false)
        await session.stop()
        reset()
        session = await giveUp()
        await read(.delivered, old + [ours("new")])
        XCTAssertEqual(own(session)?.vendorDelivery, .delivered)
        await session.stop()
        reset()
        // "Try again", then no word any more.
        session = await giveUp()
        await read(.pending(since: Date()), old + [ours("new")])
        await read(.unknown, old + [ours("new")])
        XCTAssertNil(own(session)?.vendorDelivery)
        await session.stop()
    }

    /// Muse still says "Delivery not confirmed", and a message of the agent stands below. The mark went off and on again
    /// with every reading, and each time the file was written twice.
    func testStandingNoteWithAMessageBelowIsWrittenOnce() async throws {
        let session = await giveUp()
        func revision() throws -> Int {
            let data = try Data(contentsOf: folder.appendingPathComponent("dot.json"))
            return try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?["revision"] as? Int)
        }
        let page = old + [ours("new"), theirs("something else")]
        await read(.notConfirmed, page, cards: [retry])
        let before = try revision(), since = own(session)?.unconfirmedSince
        for _ in 0..<3 {
            await read(.notConfirmed, page, cards: [retry])
            XCTAssertEqual(own(session)?.isUnconfirmed, true)
        }
        XCTAssertEqual(try revision(), before)
        XCTAssertEqual(own(session)?.unconfirmedSince, since)
        // Without its word the message below counts again.
        await read(.unknown, page)
        XCTAssertEqual(own(session)?.isUnconfirmed, false)
        await session.stop()
    }

    /// The panel calls a "Try again" card "not confirmed" if the last message is. This one belongs to a failed turn.
    func testAnotherRetryCardIsNotTakenForTheNote() async {
        let session = await giveUp()
        await read(.unknown, old, cards: [retry])
        XCTAssertEqual(own(session)?.isUnconfirmed, false)
        XCTAssertEqual(session.current.attention.map(\.kind), [.failed])
        await read(.unknown, old)
        XCTAssertEqual(own(session)?.isUnconfirmed, true)
        await session.stop()
    }

    func testCardKeepsTheStoredTimeAfterARestart() async throws {
        var session = await giveUp()
        let since = try XCTUnwrap(own(session)?.unconfirmedSince)
        await session.stop()
        backend = ScriptedBackend()
        session = await makeSession()
        await read(.notConfirmed, old + [ours("new")], cards: [retry], at: Date().addingTimeInterval(100))
        let card = try XCTUnwrap(session.current.cards.first)
        XCTAssertTrue(card.isTimeKnown)
        XCTAssertEqual(card.firstSeenAt.timeIntervalSince(since), 0, accuracy: 0.002)
        let attention = try XCTUnwrap(session.current.attention.first)
        XCTAssertTrue(attention.isTimeKnown)
        XCTAssertEqual(attention.since.timeIntervalSince(since), 0, accuracy: 0.002)
        await session.stop()
    }

    /// Muse gave up while nobody looked. Nothing stored says when.
    func testTimeStaysUnknownIfNobodySawIt() async throws {
        var session = await makeSession()
        await read(.unknown, old)
        _ = await session.send("new")
        await read(.pending(since: Date()), old + [ours("new")])
        for offset in [100.0, 200] {
            await session.stop()
            backend = ScriptedBackend()
            session = await makeSession()
            await read(.notConfirmed, old + [ours("new")], cards: [retry], at: Date().addingTimeInterval(offset))
            XCTAssertEqual(session.current.cards.first?.isTimeKnown, false)
            await read(.unknown, old, at: Date().addingTimeInterval(offset + 1))
            XCTAssertEqual(session.current.attention.first?.kind, .uncertain)
            XCTAssertEqual(session.current.attention.first?.isTimeKnown, false)
        }
        await session.stop()
    }
}

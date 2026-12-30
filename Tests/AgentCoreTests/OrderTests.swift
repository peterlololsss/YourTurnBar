import XCTest
@testable import AgentCore

/// Seen with a real agent: a message of ours was delivered late, and an older question was stored after it.
final class OrderTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private var archive = AgentArchive()
    override func setUp() { archive = AgentArchive() }

    /// "u:" = the user, "?:" = author unknown, as the Dot shows it, else the agent.
    private func message(_ text: String) -> ObservedMessage {
        text.hasPrefix("u:")
            ? .init(text: String(text.dropFirst(2)), author: .user)
            : text.hasPrefix("?:") ? .init(text: String(text.dropFirst(2)), author: .unknown) : .init(text: text, author: .agent)
    }
    private func page(_ texts: String..., arrival: Bool = false, at seconds: Double = 0) {
        archive.merge(MessageWindow(texts.map(message), newArrival: arrival), now: t0.addingTimeInterval(seconds))
    }
    @discardableResult
    private func send(_ text: String, _ outcome: SendOutcome? = .sent, at seconds: Double = 0) -> UUID {
        let message = OutgoingMessage(text: text)
        archive.beginSend(message, now: t0.addingTimeInterval(seconds))
        if let outcome { archive.finishSend(message.id, outcome) }
        return message.id
    }
    private func check(_ texts: String..., line: UInt = #line) { XCTAssertEqual(archive.items.map(\.text), texts, line: line) }

    func testOlderQuestionIsStoredAboveOurLateMessage() {
        // Sent, uncertain, or still being sent when the page shows it.
        for outcome in [SendOutcome.sent, .uncertain(AgentFailure(.timedOut)), nil] {
            archive = AgentArchive()
            page("a", "b")
            let id = send("new", outcome)
            page("a", "b", "Really?", "u:new")
            check("a", "b", "Really?", "new")
            page("a", "b", "Really?", "u:new", "ok")
            check("a", "b", "Really?", "new", "ok")
            XCTAssertEqual(archive.items[3].id, id)
            XCTAssertFalse(archive.isSendOpen(id))
        }
    }

    func testOurMessageMovesOnceWhenThePageShowsItLater() {
        page("a", "b")
        send("new")
        // The page does not show ours yet. Nobody knows which came first.
        page("a", "b", "Really?")
        check("a", "b", "new", "Really?")
        page("b", "Really?", "u:new")
        check("a", "b", "Really?", "new")
        page("Really?", "u:new", "ok")
        check("a", "b", "Really?", "new", "ok")
        // Its place is known now.
        page("a", "b", "u:new", "Really?", "ok")
        check("a", "b", "Really?", "new", "ok")
    }

    func testRightOrderIsNeverChanged() {
        page("a", "b")
        send("one")
        page("a", "b", "u:one", "two")
        send("three")
        page("u:one", "two", "u:three", "four")
        check("a", "b", "one", "two", "three", "four")
        // Half a page, the same page, and a page that ends earlier.
        page("two"); page("u:one", "two", "u:three", "four"); page("a", "b", "u:one")
        check("a", "b", "one", "two", "three", "four")
        // Two waiting for the vendor: only the first one is delivered.
        send("five"); send("six")
        page("four", "u:five", "seven?")
        check("a", "b", "one", "two", "three", "four", "five", "six", "seven?")
        page("four", "u:five", "seven?", "u:six")
        check("a", "b", "one", "two", "three", "four", "five", "seven?", "six")
    }

    func testMessageBetweenKnownOnesIsStoredThere() {
        page("a", "b", "c")
        page("a", "new", "b", "c")
        check("a", "new", "b", "c")
    }

    func testSameWordsAgain() {
        // A real chat holds the same short message and answer many times.
        page("u:test", "OK", "u:test", "OK", "Question?")
        send("test")
        page("u:test", "OK", "u:test", "OK", "Question?", "Still there?", "u:test")
        check("test", "OK", "test", "OK", "Question?", "Still there?", "test")
        page("u:test", "OK", "u:test", "OK", "Question?", "Still there?", "u:test", "OK")
        check("test", "OK", "test", "OK", "Question?", "Still there?", "test", "OK")
    }

    func testReplyThatRepeatsOurWordsIsNotTakenForOurs() {
        // The Dot: the author is not known.
        page("?:a")
        send("ok")
        page("?:ok", arrival: true)
        check("a", "ok", "ok")
        setUp()
        page("?:a")
        send("ok")
        page("?:a", "?:ok", "?:ok", arrival: true)
        check("a", "ok", "ok")
        setUp()
        page("?:a")
        send("ok")
        page("?:a", "?:good")
        page("?:good", "?:ok")
        check("a", "ok", "good", "ok")
        // Long after sending, the same words are another message.
        setUp()
        page("a")
        send("ok")
        page("a", "good")
        page("good", "u:ok", at: 3600)
        check("a", "ok", "good", "ok")
    }

    func testClearedHistoryStaysCleared() {
        page("a")
        send("new")
        archive.clearHistory()
        page("a", "Really?", "u:new", "ok")
        check("Really?", "ok")
    }

    func testFirstPageAfterSendingKeepsTheOrder() {
        send("one"); send("two")
        page("a", "u:one", "b", "u:two", "c")
        check("a", "one", "b", "two", "c")
        XCTAssertEqual(archive.items.filter { !$0.isRead }.map(\.text), ["c"])
    }

    func testPlaceIsKnownAfterARestart() throws {
        page("a", "b")
        send("new")
        archive = try JSONDecoder().decode(AgentArchive.self, from: JSONEncoder().encode(archive))
        page("a", "b", "Really?", "u:new")
        check("a", "b", "Really?", "new")
    }

    /// Random conversations in which our messages reach the vendor late. All texts differ.
    func testRandomLateDeliveries() {
        for seed in 1...400 {
            var state = UInt64(seed)
            func random(_ range: ClosedRange<Int>) -> Int {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return range.lowerBound + Int((state >> 33) % UInt64(range.count))
            }
            archive = AgentArchive()
            var vendor = ["m0", "m1"], undelivered: [String] = [], count = 1
            page("m0", "m1")
            func look(_ size: Int) {
                archive.merge(MessageWindow(vendor.suffix(size).map(message)), now: t0)
                let stored = archive.items.map(\.text), shown = vendor.map { $0.replacingOccurrences(of: "u:", with: "") }
                XCTAssertEqual(stored.filter(shown.contains), shown, "seed \(seed)")
                XCTAssertEqual(stored.count, vendor.count + undelivered.count, "seed \(seed)")
            }
            for _ in 0..<25 {
                var new = 0
                for _ in 0..<random(1...3) {
                    count += 1
                    switch random(0...3) {
                    case 0:
                        send("m\(count)")
                        undelivered.append("u:m\(count)")
                    case 1 where !undelivered.isEmpty: vendor.append(undelivered.removeFirst()); new += 1
                    default: vendor.append("m\(count)"); new += 1
                    }
                }
                look(new + random(1...4))
            }
        }
    }

    /// Repeated short texts, as in a real chat. Replies come with the arrival signal.
    func testRandomRepeatedTexts() {
        for seed in 1...60 {
            for knowsAuthor in [true, false] {
                var state = UInt64(seed)
                func random(_ range: ClosedRange<Int>) -> Int {
                    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return range.lowerBound + Int((state >> 33) % UInt64(range.count))
                }
                archive = AgentArchive()
                var vendor = ["m0", "m1"], time = 0.0, count = 1
                func look(_ arrival: Bool) {
                    let texts = vendor.suffix(random(4...12)).map(message)
                    archive.merge(
                        MessageWindow(texts.map { .init(text: $0.text, author: knowsAuthor ? $0.author : .unknown) }, newArrival: arrival),
                        now: t0.addingTimeInterval(time))
                }
                look(false)
                for _ in 0..<20 {
                    time += 20
                    count += 1
                    if random(0...1) == 0 {
                        let text = random(0...2) == 0 ? "m\(count)" : ["test", "next"][random(0...1)]
                        send(text, at: time)
                        // Late: something else reaches the page first.
                        if random(0...2) == 0 { vendor.append("m\(count)?"); look(true) }
                        vendor.append("u:" + text)
                        look(false)
                    }
                    vendor.append(random(0...1) == 0 ? "OK" : "m\(count)r")
                    look(true)
                }
                XCTAssertEqual(archive.items.map(\.text), vendor.map { $0.replacingOccurrences(of: "u:", with: "") }, "seed \(seed)")
            }
        }
    }

    // MARK: Waiting questions and the queue

    private func session(_ backend: ScriptedBackend) async -> AgentSession {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("OrderTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let session = AgentSession(backend: backend, store: LocalStore(folder: folder), warmsUpAutomatically: false)
        await session.start()
        return session
    }
    private func settle() async { try? await Task.sleep(nanoseconds: 100_000_000) }

    func testQuestionAboveOurMessageDoesNotWait() async {
        let backend = ScriptedBackend(), session = await session(backend)
        backend.read(.open, ["a"].map(message))
        await settle()
        _ = await session.send("new")
        backend.read(.open, ["a", "Really?", "u:new"].map(message))
        await settle()
        XCTAssertFalse(session.current.attention.contains { $0.kind == .question })
        XCTAssertEqual(session.current.unreadCount, 1)
        // Below it, it waits.
        backend.read(.open, ["a", "Really?", "u:new", "And now?"].map(message))
        await settle()
        XCTAssertEqual(session.current.attention.first?.kind, .question)
        XCTAssertEqual(session.current.attention.first?.itemID, session.current.items.last?.id)
        await session.stop()
    }

    func testQueueHoldsForAQuestionAboveOurNewRow() async {
        let backend = ScriptedBackend(), session = await session(backend)
        backend.read(.open, ["?:a"].map(message))
        await settle()
        _ = await session.send("one")
        backend.read(.locked(.awaitingReply(since: Date())), ["?:a"].map(message))
        await settle()
        _ = await session.send("two")
        backend.read(.open, ["?:a", "?:Really delete it?", "u:one"].map(message))
        await settle()
        XCTAssertEqual(backend.sent, ["one"])
        guard case .queued(_, .agentAskedMeanwhile) = session.current.send else { return XCTFail("\(session.current.send)") }
        await session.stop()
    }

    func testMessageAboveOursIsNotTheReplyThatTheQueueWaitsFor() async {
        let backend = ScriptedBackend(), session = await session(backend)
        backend.read(.open, ["a"].map(message))
        await settle()
        _ = await session.send("one")
        backend.read(.locked(.awaitingReply(since: Date())), ["a"].map(message))
        await settle()
        _ = await session.send("two")
        backend.read(.open, ["a", "older", "u:one"].map(message), unread: .some)
        await settle()
        XCTAssertEqual(backend.sent, ["one"])
        backend.read(.open, ["a", "older", "u:one", "done"].map(message))
        await settle()
        XCTAssertEqual(backend.sent, ["one", "two"])
        await session.stop()
    }

    // MARK: Unknown age

    func testMessageFromBeforeTheStartHasNoAge() async {
        let backend = ScriptedBackend()
        let first = await session(backend)
        // Even if the backend calls it an arrival: on its first look it cannot know.
        backend.read(.open, ["a", "Really?"].map(message), arrival: true)
        await settle()
        XCTAssertEqual(first.current.attention.map(\.kind), [.question])
        XCTAssertEqual(first.current.attention.first?.isTimeKnown, false)
        XCTAssertEqual(first.current.items.map(\.isTimeKnown), [false, false])
        // The next one is seen when it comes.
        backend.read(.open, ["a", "Really?", "Hello?"].map(message))
        await settle()
        XCTAssertEqual(first.current.attention.first?.isTimeKnown, true)
        await first.stop()
    }

    func testMessageFromWhileWeWereAwayHasNoAge() async {
        // After a restart, after a long break, and while the vendor was not running.
        for way in 0..<3 {
            let backend = ScriptedBackend(), session = await session(backend)
            backend.read(.open, ["a"].map(message), at: Date().addingTimeInterval(way == 1 ? -5000 : 0))
            await settle()
            switch way {
            case 0: await session.stop(); await session.start(); await settle()
            case 1: break
            default: backend.read(.unavailable, link: .unreadable(.notRunning)); await settle()
            }
            // The replayed reading after a restart counts as a look, so replace it.
            if way == 0 {
                await session.stop(); backend.read(.open, ["a", "Really?"].map(message)); await session.start()
            } else {
                backend.read(.open, ["a", "Really?"].map(message))
            }
            await settle()
            XCTAssertEqual(session.current.items.last?.text, "Really?")
            XCTAssertEqual(session.current.attention.first?.isTimeKnown, false, "way \(way)")
            await session.stop()
        }
    }

    func testReplyBelowOurNewMessageHasAnAge() async {
        let backend = ScriptedBackend(), session = await session(backend)
        backend.read(.open)
        await settle()
        _ = await session.send("new")
        backend.read(.open, ["a", "u:new", "Really?"].map(message))
        await settle()
        XCTAssertEqual(session.current.items.map(\.isTimeKnown), [false, true, true])
        await session.stop()
    }

    func testCardFromBeforeTheFirstLookHasNoAge() async {
        let card = ActionCard(
            id: "c", kind: .choice, title: "", body: "Which one?", options: [CardOption(id: "0", label: "A", role: .choice)])
        for wasThere in [true, false] {
            let backend = ScriptedBackend(), session = await session(backend)
            if !wasThere { backend.read(.open, cards: []) }
            backend.read(.open, cards: [card])
            await settle()
            XCTAssertEqual(session.current.attention.first?.isTimeKnown, !wasThere)
            await session.stop()
        }
    }

    func testAgeSurvivesTheFileAndOldFilesLoad() throws {
        archive.merge(MessageWindow([message("a")]), now: t0)
        XCTAssertEqual(archive.items.map(\.isTimeKnown), [false])
        send("new")
        let data = try JSONEncoder().encode(archive)
        XCTAssertEqual(try JSONDecoder().decode(AgentArchive.self, from: data), archive)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["awaited"] = nil
        json["items"] = (json["items"] as? [[String: Any]])?.map { $0.filter { $0.key != "hasUnknownAge" } }
        archive = try JSONDecoder().decode(AgentArchive.self, from: JSONSerialization.data(withJSONObject: json))
        page("a", "u:new", "ok")
        check("a", "new", "ok")
    }

    /// Read for the first time by the look at the start of our own send.
    func testWhatWasSeenDuringOurSendStandsAboveOurs() {
        page("a")
        let message = OutgoingMessage(text: "new")
        archive.beginSend(message, now: t0)
        page("a", "Addendum.")
        archive.finishSend(message.id, .sent)
        check("a", "Addendum.", "new")
        page("a", "Addendum.", "u:new", "ok")
        check("a", "Addendum.", "new", "ok")
        XCTAssertEqual(archive.items[2].id, message.id)
        XCTAssertEqual(archive.items[2].delivery, .sent)
    }

    /// The user typed the same words in the vendor's app, so ours looked sent, but was refused and is sent again.
    func testSameMessageSentAgainHasOneID() {
        page("a")
        let message = OutgoingMessage(text: "ok")
        archive.beginSend(message, now: t0)
        page("a", "u:ok")
        archive.finishSend(message.id, .notSent(AgentFailure(.timedOut)))
        archive.beginSend(message, now: t0)
        archive.finishSend(message.id, .sent)
        XCTAssertEqual(Set(archive.items.map(\.id)).count, archive.items.count)
        XCTAssertEqual(archive.items.last?.id, message.id)
        send("new")
        page("a", "u:ok", "u:ok", "b", "u:new")
        check("a", "ok", "ok", "b", "new")
    }

    /// An archive that already holds an id twice must not end the program.
    func testArchiveWithAnIDTwiceIsUsable() throws {
        page("a", "u:ok", "u:ok")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(archive)) as? [String: Any])
        var items = try XCTUnwrap(json["items"] as? [[String: Any]])
        items[2]["id"] = items[1]["id"]
        json["items"] = items
        archive = try JSONDecoder().decode(AgentArchive.self, from: JSONSerialization.data(withJSONObject: json))
        send("new")
        page("a", "u:ok", "u:ok", "b", "u:new")
        check("a", "ok", "ok", "b", "new")
    }
}

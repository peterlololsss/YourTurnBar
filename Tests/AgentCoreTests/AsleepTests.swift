import XCTest
@testable import AgentCore

/// Muse goes offline after some minutes without use. What waits for it is sent
/// once after it woke up, and it is woken by itself only while a message of the user waits.
final class AsleepTests: XCTestCase {
    private var folder: URL!
    private var backend: ScriptedBackend!
    private var session: AgentSession!
    private var page = [ObservedMessage(text: "old", author: .agent)]

    override func tearDown() async throws {
        await session?.stop()
        try? FileManager.default.removeItem(at: folder ?? URL(fileURLWithPath: "/dev/null/none"))
    }
    private func start(automatic: Bool = true, _ outcome: PrepareOutcome = .deferred(retryAfter: 60), pauses: [TimeInterval] = [60, 300])
        async
    {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AsleepTests-\(UUID().uuidString)")
        backend = ScriptedBackend()
        backend.prepareOutcome = outcome
        session = AgentSession(backend: backend, store: LocalStore(folder: folder), warmsUpAutomatically: automatic, wakePauses: pauses)
        await session.start()
    }
    private func settle() async { try? await Task.sleep(nanoseconds: 100_000_000) }
    private func read(_ gate: SendGate, _ delivery: VendorDelivery = .unknown) async {
        backend.publish(
            AgentReading(
                agent: .dot, capturedAt: Date(), nextReadingBy: Date().addingTimeInterval(1000), link: .readable,
                capabilities: .all, activity: .idle, messages: MessageWindow(page), cards: [],
                sendGate: gate, delivery: delivery))
        await settle()
    }
    private func ours(_ text: String) { page.append(ObservedMessage(text: text, author: .user)) }
    private var hold: QueueHold? {
        if case .queued(_, let hold) = session.current.send { return hold }
        return nil
    }
    private var marks: [VendorDelivery?] { session.current.items.filter { $0.author == .user }.map(\.vendorDelivery) }
    private let ready = PrepareOutcome.ready(PrepareReport(visibleSeconds: 2, keyboardFocusSeconds: 2))

    func testIsNotWokenWithoutAMessage() async {
        await start()
        for _ in 0..<3 { await read(.locked(.asleep)) }
        XCTAssertEqual(backend.prepares, 0)
        XCTAssertTrue(session.current.isAsleep)
        XCTAssertEqual(session.current.preparation, .none)
    }

    func testMessageWaitsAndGoesOutOnce() async {
        await start()
        await read(.locked(.asleep))
        let result = await session.send("one")
        XCTAssertEqual(result, .queued)
        XCTAssertEqual(hold, .waitingForWarmUp)
        await settle()
        XCTAssertEqual(backend.prepares, 1)
        XCTAssertEqual(session.current.preparation, .waitingForQuietMoment)
        XCTAssertTrue(session.current.isAsleep)
        await read(.locked(.asleep))
        XCTAssertEqual(backend.sent, [])
        await read(.open)
        ours("one")
        for _ in 0..<3 { await read(.open) }
        XCTAssertEqual(backend.sent, ["one"])
        XCTAssertNil(hold)
        XCTAssertFalse(session.current.isAsleep)
        XCTAssertEqual(session.current.preparation, .none)
    }

    /// Muse wakes by itself for its own messages.
    func testWarmingUpNeedsNobody() async {
        await start()
        await read(.locked(.wakingUp))
        XCTAssertTrue(session.current.isWakingUp)
        let result = await session.send("one")
        XCTAssertEqual(result, .queued)
        XCTAssertEqual(hold, .waitingForWarmUp)
        await read(.locked(.wakingUp))
        XCTAssertEqual(backend.sent, [])
        await read(.open)
        XCTAssertEqual(backend.sent, ["one"])
        XCTAssertEqual(backend.prepares, 0)
        XCTAssertFalse(session.current.isWakingUp)
    }

    /// "Send Anyway" while it warms up already: it waits these seconds instead of failing.
    func testSendAnywayDuringTheWarmUpWaits() async {
        await start()
        await read(.locked(.asleep))
        _ = await session.send("one")
        await read(.locked(.wakingUp))
        backend.outcome = .notSent(AgentFailure(.needsWarmUp))
        _ = await session.sendQueuedNow(permission: .evenIfAsleep)
        XCTAssertEqual(hold, .waitingForWarmUp)
        backend.outcome = .sent
        await read(.open)
        XCTAssertNil(hold)
        XCTAssertEqual(backend.sent, ["one", "one"])
    }

    func testSettingOffLeavesItToTheUser() async {
        await start(automatic: false)
        await read(.locked(.asleep))
        _ = await session.send("one")
        await read(.locked(.asleep))
        XCTAssertEqual(backend.prepares, 0)
        backend.prepareOutcome = ready
        _ = await session.prepare(UserGesture())
        XCTAssertEqual(backend.prepares, 1)
    }

    func testReasonThatLastsIsKept() async {
        await start(.waiting(.fullScreen, retryAfter: 0.3), pauses: [0.1, 0.1])
        await read(.locked(.asleep))
        _ = await session.send("one")
        for _ in 0..<12 {
            await settle()
            XCTAssertEqual(session.current.preparation, .waiting(.fullScreen), "also while it asks again")
        }
        XCTAssertGreaterThan(backend.prepares, 1, "it does not count as a try")
        backend.prepareOutcome = .deferred(retryAfter: 60)
        try? await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertEqual(session.current.preparation, .waitingForQuietMoment)
        XCTAssertEqual(backend.sent, [])
    }

    func testTakingTheMessageBackEndsTheWaiting() async {
        await start(.deferred(retryAfter: 1))
        await read(.locked(.asleep))
        _ = await session.send("one")
        await settle()
        let text = await session.cancelQueued()
        XCTAssertEqual(text, "one")
        try? await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertEqual(backend.prepares, 1)
        XCTAssertEqual(session.current.preparation, .none)
        XCTAssertEqual(backend.sent, [])
    }

    func testFailedWakeKeepsTheText() async {
        await start(.failed(AgentFailure(.timedOut)))
        await read(.locked(.asleep))
        _ = await session.send("one")
        for _ in 0..<3 { await read(.locked(.asleep)) }
        XCTAssertEqual(backend.prepares, 1, "one visible attempt, not one per look")
        XCTAssertEqual(session.current.preparation, .failed(AgentFailure(.timedOut)))
        XCTAssertEqual(hold, .waitingForWarmUp)
        XCTAssertEqual(backend.sent, [])
        let text = await session.cancelQueued()
        XCTAssertEqual(text, "one")
    }

    /// It fell asleep between the last look and the press on Send.
    func testAsleepOnlyNoticedWhileSending() async {
        await start()
        await read(.open)
        backend.outcome = .notSent(AgentFailure(.needsWarmUp))
        let result = await session.send("one")
        XCTAssertEqual(result, .queued)
        await read(.locked(.asleep))
        XCTAssertEqual(backend.prepares, 1)
        backend.outcome = .sent
        await read(.open)
        ours("one")
        for _ in 0..<2 { await read(.open) }
        XCTAssertEqual(backend.sent, ["one", "one"], "the first one was refused, the second one went out")
        XCTAssertNil(hold)
    }

    /// "Send Anyway" while it sleeps: the question is known, so the message only waits for the waking.
    func testSendAnywayWaitsForTheWaking() async {
        await start()
        await read(.locked(.asleep))
        _ = await session.send("one")
        page.append(ObservedMessage(text: "Which file?", author: .agent))
        await read(.open)
        XCTAssertEqual(hold, .agentAskedMeanwhile)
        let before = backend.prepares
        await read(.locked(.asleep))
        XCTAssertEqual(backend.prepares, before, "waking would not send it")
        backend.outcome = .notSent(AgentFailure(.needsWarmUp))
        let result = await session.sendQueuedNow(permission: .invisibleOnly)
        XCTAssertEqual(result, .queued)
        XCTAssertEqual(hold, .waitingForWarmUp)
        await settle()
        XCTAssertGreaterThan(backend.prepares, before)
        backend.outcome = .sent
        await read(.open)
        XCTAssertEqual(backend.sent, ["one", "one"])
        XCTAssertNil(hold)
    }

    /// Released by one waking, or left to the user. Never sent again, never woken again and again.
    func testHangingMessageIsWokenForOnceAndNotRepeated() async {
        await start(ready)
        await read(.open)
        _ = await session.send("one")
        ours("one")
        await read(.open, .pending(since: Date()))
        XCTAssertEqual(backend.prepares, 0)
        for _ in 0..<4 { await read(.locked(.asleep), .pending(since: Date())) }
        XCTAssertEqual(backend.prepares, 1)
        XCTAssertEqual(backend.sent, ["one"])
        await read(.open)
        XCTAssertEqual(marks, [nil])
    }

    /// The older message must not keep its mark after Muse's label is gone.
    func testMarkOfAnOlderMessageGoesWithTheLabel() async {
        await start()
        await read(.open)
        for text in ["one", "two"] {
            _ = await session.send(text)
            ours(text)
            await read(.open, .pending(since: Date()))
        }
        XCTAssertEqual(marks.compactMap { $0 }.count, 2)
        await read(.open)
        XCTAssertEqual(marks, [nil, nil])
    }

    func testMarkOfAnOlderMessageStaysWhileNothingIsRead() {
        var archive = AgentArchive()
        let start = Date(timeIntervalSince1970: 0)
        for (index, text) in ["one", "two"].enumerated() {
            let message = OutgoingMessage(text: text), time = start.addingTimeInterval(Double(index) * 10)
            archive.beginSend(message, now: time)
            archive.finishSend(message.id, .sent)
            archive.setDelivery(.pending(since: time), read: true, at: time)
        }
        archive.setDelivery(.unknown, read: false, at: start.addingTimeInterval(20))
        XCTAssertEqual(archive.items.compactMap(\.vendorDelivery).count, 2)
        archive.setDelivery(.notConfirmed, read: true, at: start.addingTimeInterval(30))
        XCTAssertEqual(archive.items.map(\.vendorDelivery), [.notConfirmed, .notConfirmed], "both hung on the same connection")
    }

    /// Muse drops what it had not delivered when it quits. It must not look sent afterwards.
    func testLostMessageDoesNotLookSent() async {
        for isSeen in [true, false] {
            await session?.stop()
            await start()
            page = [ObservedMessage(text: "old", author: .agent)]
            await read(.open)
            _ = await session.send("one")
            ours("one")
            await read(.locked(.asleep), .pending(since: Date()))
            if isSeen {
                backend.publish(.unreadable(.dot, .notRunning, at: Date(), nextReadingBy: Date().addingTimeInterval(1000)))
                await settle()
                XCTAssertEqual(marks, [.notConfirmed])
            }
            page.removeLast()
            await read(.open)
            XCTAssertEqual(marks, [.notConfirmed], "a restart that was \(isSeen ? "" : "not ")seen")
        }
    }

    /// "one" hangs below "old" and "new", and "two" is queued behind it.
    private func startHanging(since: Date = Date(), _ texts: [String] = ["one"]) async {
        await session?.stop()
        await start()
        page = [ObservedMessage(text: "old", author: .agent), ObservedMessage(text: "new", author: .agent)]
        await read(.open)
        for text in texts {
            _ = await session.send(text)
            ours(text)
            await read(.open, .pending(since: since))
        }
        await read(.locked(.asleep), .pending(since: since))
        _ = await session.send("two")
        XCTAssertEqual(hold, .waitingForWarmUp)
        XCTAssertEqual(backend.sent, texts)
    }
    private func show(_ texts: [String]) async {
        page = texts.map { ObservedMessage(text: $0, author: .agent) }
        await read(.open)
    }
    private var isOnItsWay: Bool { if case .pending? = marks.first ?? nil { return true } else { return false } }

    /// Its place is not on the page, so that it is missing says nothing. The queue would overtake it.
    func testMissingFromAnotherPartOfThePageIsNotLost() async {
        for (what, texts) in [
            ("loading", []), ("the first rows", ["old"]), ("older history", ["ancient", "quite old", "older"]),
            ("newer messages", ["later", "even later"]),
        ] {
            await startHanging()
            for _ in 0..<2 { await show(texts) }
            XCTAssertTrue(isOnItsWay, what)
            XCTAssertEqual(hold, .waitingForWarmUp, what)
            XCTAssertEqual(backend.sent, ["one"], what)
        }
    }

    func testDroppedAfterARestartThatNobodySaw() async {
        for texts in [["one"], ["one", "another one"]] {
            await startHanging(since: Date(), texts)
            await show([])
            XCTAssertTrue(isOnItsWay, "\(texts): still loading")
            await show(["old", "new"])
            XCTAssertEqual(marks, texts.map { _ in .notConfirmed } + [nil])
            XCTAssertEqual(backend.sent, texts + ["two"], "the queue goes on, nothing is sent again")
        }
    }

    /// Muse itself tries for about 300 s.
    func testGoneForTenMinutesIsLostWithoutItsPlace() async {
        await startHanging(since: Date().addingTimeInterval(-500))
        await show(["later"])
        XCTAssertTrue(isOnItsWay)
        await startHanging(since: Date().addingTimeInterval(-601))
        await show(["later"])
        XCTAssertEqual(marks, [.notConfirmed, nil])
        XCTAssertEqual(backend.sent, ["one", "two"])
    }

    /// Only we had said that it was lost. Muse shows it again and has nothing to say about it.
    func testShownAgainWithoutALabelIsDelivered() async {
        for isSeen in [true, false] {
            await session?.stop()
            await start()
            page = [ObservedMessage(text: "old", author: .agent), ObservedMessage(text: "new", author: .agent)]
            await read(.open)
            _ = await session.send("one")
            ours("one")
            let whole = page
            await read(.locked(.asleep), .pending(since: Date()))
            if isSeen {
                backend.publish(.unreadable(.dot, .notRunning, at: Date(), nextReadingBy: Date().addingTimeInterval(1000)))
                await settle()
            } else {
                await show(["old", "new"])
            }
            XCTAssertEqual(marks, [.notConfirmed])
            page = whole
            await read(.open)
            XCTAssertEqual(marks, [.delivered], "a restart that was \(isSeen ? "" : "not ")seen")
        }
    }

    /// The same words further up are another message.
    func testAnOlderMessageWithTheSameWordsIsNoDelivery() async {
        await start()
        page = [ObservedMessage(text: "ok", author: .user), ObservedMessage(text: "old", author: .agent)]
        await read(.open)
        let before = page
        _ = await session.send("ok")
        ours("ok")
        await read(.locked(.asleep), .pending(since: Date()))
        backend.publish(.unreadable(.dot, .notRunning, at: Date(), nextReadingBy: Date().addingTimeInterval(1000)))
        await settle()
        XCTAssertEqual(marks.last, .notConfirmed)
        page = before
        await read(.open)
        XCTAssertEqual(marks.last, .notConfirmed)
    }

    /// The place decides, not the words. `page` is what stands above ours; `[]` in `shown` means ours.
    func testPlaceOfAMessage() async {
        func user(_ text: String) -> ObservedMessage { ObservedMessage(text: text, author: .user) }
        func agent(_ text: String) -> ObservedMessage { ObservedMessage(text: text, author: .agent) }
        let ours = user("ok")
        enum End { case left, waiting, lost }
        let cases: [(String, above: [ObservedMessage], shown: [ObservedMessage], End)] = [
            ("shown", [agent("a"), agent("b")], [agent("a"), agent("b"), ours], .left),
            ("the first one of all", [], [ours], .left),
            ("only an older one, unseen restart", [user("ok"), agent("a")], [user("ok"), agent("a")], .lost),
            ("both", [user("ok"), agent("a")], [user("ok"), agent("a"), ours], .left),
            ("an older one, its answer still loading", [user("ok"), agent("a")], [user("ok")], .waiting),
            ("without its place", [agent("a"), agent("b")], [ours], .waiting),
            (
                "the same two messages twice, older part", [user("ok"), agent("a"), agent("b"), user("ok"), agent("a")],
                [user("ok"), agent("a")], .waiting
            ),
            (
                "the same two messages twice, all of it", [user("ok"), agent("a"), agent("b"), user("ok"), agent("a")],
                [user("ok"), agent("a"), agent("b"), user("ok"), agent("a")], .lost
            ),
        ]
        for (what, above, shown, end) in cases {
            await session?.stop()
            await start()
            page = above
            await read(.open)
            _ = await session.send("ok")
            page.append(ours)
            await read(.open, .pending(since: Date()))
            page = shown
            await read(.open)
            switch (end, marks.last ?? nil) {
            case (.left, nil), (.waiting, .pending?), (.lost, .notConfirmed?): break
            case (_, let mark): XCTFail("\(what): \(String(describing: mark))")
            }
        }
    }

    /// One that Muse gave up before may still stand there, with the same words.
    func testAnUnconfirmedOneWithTheSameWordsIsNotOurs() async {
        await start()
        await read(.open)
        _ = await session.send("ok")
        ours("ok")
        await read(.open, .notConfirmed)
        let before = page
        _ = await session.send("ok")
        ours("ok")
        let both = page
        await read(.open, .pending(since: Date()))
        page = before
        await read(.open)
        XCTAssertTrue({ if case .pending? = marks.last ?? nil { return true } else { return false } }(), "\(marks)")
        page = both
        await read(.open)
        XCTAssertEqual(marks.last, .some(nil))
    }

    /// A delivered message must not block the queue as "not delivered yet".
    func testDeliveredMessageDoesNotBlockTheQueue() async {
        func user(_ text: String) -> ObservedMessage { ObservedMessage(text: text, author: .user) }
        func agent(_ text: String) -> ObservedMessage { ObservedMessage(text: text, author: .agent) }
        // `failed`: our words were sent before and Muse gave up. `later`: what was said after that.
        let cases: [(String, above: [ObservedMessage], words: String, failed: Bool, later: [ObservedMessage], shown: [ObservedMessage])] = [
            (
                "again after a failed one, talk between them", [agent("a"), agent("b")], "ok", true, [user("c"), agent("d")],
                [agent("a"), agent("b"), user("ok"), user("c"), agent("d"), user("ok")]
            ),
            (
                "the failed one is gone, ours has its reply", [agent("a"), agent("b")], "ok", true, [],
                [agent("a"), agent("b"), user("ok"), agent("good")]
            ),
            ("only a greeting above", [], "Hello", true, [agent("hi")], [user("Hello"), agent("hi"), user("Hello")]),
            (
                "only a greeting above, with the reply", [], "Hello", true, [agent("hi")],
                [user("Hello"), agent("hi"), user("Hello"), agent("good")]
            ),
            (
                "only a greeting above, the first one cut off", [], "Hello", true, [agent("hi")],
                [agent("hi"), user("Hello"), agent("good")]
            ),
            ("cut at the top", [agent("a"), agent("b")], "ok", false, [], [user("ok"), agent("good"), agent("done")]),
        ]
        for (what, above, words, failed, later, shown) in cases {
            await session?.stop()
            await start()
            page = above
            await read(.open)
            if failed {
                _ = await session.send(words)
                ours(words)
                await read(.open, .notConfirmed)
            }
            page += later
            await read(.open)
            _ = await session.send(words)
            ours(words)
            await read(.locked(.asleep), .pending(since: Date()))
            _ = await session.send("two")
            let before = backend.sent
            XCTAssertEqual(hold, .waitingForWarmUp, what)
            page = shown
            for _ in 0..<2 { await read(.open) }
            XCTAssertEqual(backend.sent, before + ["two"], what)
        }
    }

    /// The other way round: dropped, and an older pair looks like ours with its reply.
    func testSameReplyAgainIsNoDelivery() async {
        for wasRead in [true, false] {
            await session?.stop()
            await start()
            page = [
                ObservedMessage(text: "a", author: .agent), ObservedMessage(text: "ok", author: .user),
                ObservedMessage(text: "good", author: .agent),
            ]
            await read(.open)
            _ = await session.send("ok")
            let dropped = page
            ours("ok")
            await read(.locked(.asleep), .pending(since: Date()))
            page = dropped
            if wasRead {
                await read(.open)
                XCTAssertEqual(marks.last, .notConfirmed)
            }
            page.append(ObservedMessage(text: "good", author: .agent))
            backend.publish(
                AgentReading(
                    agent: .dot, capturedAt: Date(), nextReadingBy: Date().addingTimeInterval(1000), link: .readable,
                    capabilities: .all, activity: .idle, messages: MessageWindow(page, newArrival: true), cards: [], sendGate: .open))
            await settle()
            await read(.open)
            XCTAssertEqual(marks.last, .notConfirmed, "looked at in between: \(wasRead)")
            // The page loads again, and the second "gut" is not there yet.
            page.removeLast()
            await read(.open)
            XCTAssertEqual(marks.last, .notConfirmed)
        }
    }

    /// What the page has to show before a message that was not confirmed counts as delivered. Lower case is the agent's.
    func testWhatProvesADelivery() {
        func window(_ texts: String) -> MessageWindow {
            MessageWindow(
                texts.split(separator: " ").map { ObservedMessage(text: String($0), author: $0 == $0.uppercased() ? .user : .agent) })
        }
        // `stored`: the last "OK" is ours.
        let cases: [(String, stored: String, page: String, isDelivered: Bool)] = [
            ("an old pair", "a OK good b OK good", "OK good", false),
            ("an old pair with its place", "a OK good b OK good", "a OK good", false),
            ("an old pair with another tail", "a OK good old OK good new", "OK good old", false),
            ("an old pair with a tail that nobody knows", "a OK good old OK good new", "a OK good x", false),
            ("ours with its tail", "a OK good old OK good new", "OK good new", true),
            ("ours with its place", "a OK good b OK good", "b OK good", true),
            ("all of it", "a OK good b OK good", "a OK good b OK good", true),
            ("other words, only a part", "a YES good b OK good new", "OK good", true),
            ("other words, but something else above", "a YES good b OK good", "x OK good", false),
            ("no reply", "a YES good b OK good", "b OK", false),
            // Undecidable: both places look the same as far as the page goes.
            ("the same all around", "a b OK good c b OK good", "b OK good", false),
            ("the same, one message more", "a b OK good c b OK good", "c b OK good", true),
            // The store begins with the older one. Ours has more that speaks for it.
            ("older one at the edge", "OK good b OK good", "b OK good", true),
            // Undecidable: the reply may belong to the older one, and ours is gone.
            ("two in a row, one shown", "a OK OK good", "OK good", false),
            ("two in a row, both shown", "a OK OK good", "a OK OK good", true),
        ]
        for (what, stored, page, isDelivered) in cases {
            var archive = AgentArchive()
            let now = Date()
            archive.merge(window(stored), now: now)
            archive.setDelivery(.notConfirmed, read: true, at: now)
            let ours = archive.items.last { $0.author == .user }!.id
            // The rule itself: `merge` would store what is new on the page first.
            let index = archive.items.firstIndex { $0.id == ours }!
            XCTAssertEqual(archive.showsReply(to: index, window(page).messages), isDelivered, what)
            archive.merge(window(page), now: now.addingTimeInterval(1))
            XCTAssertEqual(archive.items.first { $0.id == ours }?.vendorDelivery, isDelivered ? nil : .notConfirmed, what)
        }
    }

    /// YourTurnBar was not running when ours arrived. Now the page shows more than what is stored, and older answers in
    /// Muse's other form: other line breaks, no list marks.
    func testDeliveredWhileNobodyLooked() {
        func turn(_ text: String, _ author: MessageAuthor = .agent) -> ObservedMessage { ObservedMessage(text: text, author: author) }
        let old = [turn("question", .user), turn("Hello\nworld\n, good"), turn("next", .user), turn("1.\nOne\n2.\nTwo")]
        let flat = [turn("question", .user), turn("Hello world, good"), turn("next", .user), turn("One\nTwo")]
        let unseen = [turn("never seen", .user), turn("neither")]
        let pair = [turn("ok", .user), turn("good")]
        for (what, page, isDelivered) in [
            ("other form", flat + pair, true), ("a gap further up", unseen + old[2...] + pair, true),
            ("both", unseen + flat[2...] + pair, true),
            ("only one above fits", unseen + old[3...] + pair, false), ("another place", unseen + pair, false),
        ] {
            var archive = AgentArchive()
            let now = Date()
            archive.merge(MessageWindow([turn("start")] + old), now: now)
            archive.merge(MessageWindow([turn("start")] + old + pair), now: now)
            archive.setDelivery(.notConfirmed, read: true, at: now)
            XCTAssertEqual(archive.items.last { $0.author == .user }?.vendorDelivery, .notConfirmed)
            let index = archive.items.lastIndex { $0.author == .user }!
            XCTAssertEqual(archive.showsReply(to: index, page), isDelivered, what)
        }
    }

    /// Cleared, so the older pair is known, but not stored any more.
    func testOldPairThatWasClearedIsNoDelivery() {
        func agent(_ text: String) -> ObservedMessage { ObservedMessage(text: text, author: .agent) }
        for words in ["ok", "new"] {
            var archive = AgentArchive()
            let now = Date(), old = [agent("a"), ObservedMessage(text: "ok", author: .user), agent("good")]
            archive.merge(MessageWindow(old), now: now)
            archive.clearHistory()
            let message = OutgoingMessage(text: words)
            archive.beginSend(message, now: now)
            archive.finishSend(message.id, .sent)
            archive.setDelivery(.notConfirmed, read: true, at: now)
            archive.merge(MessageWindow(old + [agent("good")], newArrival: true), now: now.addingTimeInterval(1))
            XCTAssertEqual(archive.items.last?.text, "good")
            let page = words == "ok" ? old : old + [ObservedMessage(text: words, author: .user), agent("good")]
            archive.merge(MessageWindow(page), now: now.addingTimeInterval(2))
            XCTAssertEqual(archive.items.first { $0.id == message.id }?.vendorDelivery, words == "ok" ? .notConfirmed : nil, words)
        }
    }

    /// Our own guess that it was lost ends only when the page shows ours, not an older pair.
    func testLostMessageWithARepeatedAnswer() async {
        func agent(_ text: String) -> ObservedMessage { ObservedMessage(text: text, author: .agent) }
        let ok = ObservedMessage(text: "ok", author: .user)
        await start()
        page = [agent("a"), ok, agent("good"), agent("b")]
        await read(.open)
        _ = await session.send("ok")
        let old = page
        ours("ok")
        await read(.locked(.asleep), .pending(since: Date()))
        page = old
        await read(.open)
        XCTAssertEqual(marks.last, .notConfirmed)
        for part in [[ok, agent("good")], [agent("a"), ok, agent("good")], [ok, agent("good"), agent("b")]] {
            page = part
            await read(.open)
            XCTAssertEqual(marks.last, .notConfirmed)
        }
        page = [agent("b"), ok, agent("good")]
        await read(.open)
        XCTAssertEqual(marks.last, .delivered)
    }

    /// The keyboard could not be given back, but Muse woke: what waits goes out, without another waking.
    func testMessageGoesOutAfterAWakeThatCouldNotGiveBack() async {
        await start(.failed(AgentFailure(.cannotGiveBack)))
        await read(.locked(.asleep))
        _ = await session.send("one")
        await settle()
        XCTAssertEqual(session.current.preparation, .failed(AgentFailure(.cannotGiveBack)))
        await read(.locked(.wakingUp))
        XCTAssertEqual(backend.sent, [])
        await read(.open)
        XCTAssertEqual(backend.sent, ["one"])
        XCTAssertEqual(session.current.preparation, .none)
        XCTAssertEqual(backend.prepares, 1)
    }

    /// Our words without their place and without a reply: they may be an older one's.
    func testCutPageWithoutAReplyWaitsTenMinutesAtMost() async {
        for (age, isLost) in [(590.0, false), (601.0, true)] {
            await startHanging(since: Date().addingTimeInterval(-age))
            page = [ObservedMessage(text: "one", author: .user)]
            await read(.open)
            XCTAssertEqual(isOnItsWay, !isLost)
            XCTAssertEqual(marks.first, isLost ? .notConfirmed : marks.first)
            XCTAssertEqual(backend.sent, isLost ? ["one", "two"] : ["one"])
        }
    }

    /// Shown again without its place: not enough for "delivered".
    func testReappearingNeedsItsPlace() async {
        await start()
        page = [ObservedMessage(text: "old", author: .agent), ObservedMessage(text: "new", author: .agent)]
        await read(.open)
        _ = await session.send("one")
        ours("one")
        let whole = page
        await read(.locked(.asleep), .pending(since: Date()))
        backend.publish(.unreadable(.dot, .notRunning, at: Date(), nextReadingBy: Date().addingTimeInterval(1000)))
        await settle()
        page = [whole[2]]
        await read(.open)
        XCTAssertEqual(marks, [.notConfirmed])
        page = whole
        await read(.open)
        XCTAssertEqual(marks, [.delivered])
    }

    /// Muse has given up in the meantime. That its label goes is no delivery.
    func testMuseSaidItselfThatItIsNotConfirmed() async {
        await start()
        await read(.open)
        _ = await session.send("one")
        ours("one")
        await read(.locked(.asleep), .pending(since: Date()))
        backend.publish(.unreadable(.dot, .notRunning, at: Date(), nextReadingBy: Date().addingTimeInterval(1000)))
        await settle()
        await read(.open, .notConfirmed)
        XCTAssertEqual(marks, [.notConfirmed])
        await read(.open)
        XCTAssertEqual(marks, [.notConfirmed])
    }

    func testQueuedMessageDoesNotOvertakeAHangingOne() async {
        for end in [VendorDelivery.unknown, .notConfirmed] {
            await session?.stop()
            await start()
            page = [ObservedMessage(text: "old", author: .agent)]
            await read(.open)
            _ = await session.send("one")
            ours("one")
            await read(.locked(.asleep), .pending(since: Date()))
            _ = await session.send("two")
            await read(.open, .pending(since: Date()))
            XCTAssertEqual(backend.sent, ["one"])
            XCTAssertEqual(hold, .waitingForWarmUp)
            await read(.open, end)
            XCTAssertEqual(backend.sent, ["one", "two"], "\(end): the queue goes on")
        }
    }

    func testThreeAutomaticWakingsPerMessage() async {
        for outcome in [PrepareOutcome.failed(AgentFailure(.timedOut)), ready] {
            await session?.stop()
            await start(outcome, pauses: [0.3, 0.6])
            await read(.locked(.asleep))
            _ = await session.send("one")
            await settle()
            XCTAssertEqual(backend.prepares, 1)
            for _ in 0..<4 { await read(.locked(.asleep)) }
            XCTAssertEqual(backend.prepares, 2)
            for _ in 0..<12 { await read(.locked(.asleep)) }
            XCTAssertEqual(backend.prepares, 3)
            if case .failed = outcome {
                XCTAssertEqual(session.current.preparation, outcome == ready ? .none : .failed(AgentFailure(.timedOut)))
            }
            XCTAssertEqual(hold, .waitingForWarmUp)
            // The button still works, and another message has its own tries.
            _ = await session.prepare(UserGesture())
            XCTAssertEqual(backend.prepares, 4)
            _ = await session.cancelQueued()
            _ = await session.send("two")
            await settle()
            XCTAssertEqual(backend.prepares, 5)
        }
    }

    func testSettings() throws {
        var settings = try JSONDecoder().decode(AppSettings.self, from: Data("{\"warmsUpAutomatically\":false}".utf8))
        XCTAssertTrue(settings.preparesAutomatically(.muse))
        XCTAssertFalse(settings.preparesAutomatically(.dot))
        settings.wakesMuseAutomatically = false
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)), settings)
        XCTAssertFalse(settings.preparesAutomatically(.muse))
    }
}

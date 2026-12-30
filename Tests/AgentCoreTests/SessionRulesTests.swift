import XCTest
@testable import AgentCore

/// The queue, restarts, damaged files and other cases in which a session must not lose, repeat or invent something.
final class SessionRulesTests: XCTestCase {
    private var folder: URL!
    private var backend: ScriptedBackend!
    override func setUp() { reset() }
    /// A new folder and a new backend.
    private func reset() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SessionRulesTests-\(UUID().uuidString)")
        backend = ScriptedBackend()
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func makeSession(automatic: Bool = false) async -> AgentSession {
        let session = AgentSession(backend: backend, store: LocalStore(folder: folder), warmsUpAutomatically: automatic)
        await session.start()
        return session
    }
    private func settle(_ seconds: Double = 0.1) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    private func ours(_ text: String) -> ObservedMessage { .init(text: text, author: .user) }
    private func theirs(_ text: String) -> ObservedMessage { .init(text: text, author: .agent) }
    private func unknown(_ text: String) -> ObservedMessage { .init(text: text, author: .unknown) }
    private func isQueued(_ session: AgentSession) -> Bool {
        if case .queued = session.current.send { return true } else { return false }
    }

    // MARK: Queue and a reply that could not be read

    /// "one" is sent, "two" waits for the reply.
    private func queueBehindALock(cards: [ActionCard]? = nil) async -> AgentSession {
        let session = await makeSession()
        backend.read(.open, [theirs("old")], cards: cards)
        await settle()
        _ = await session.send("one")
        backend.read(.locked(.awaitingReply(since: Date())), [theirs("old"), ours("one")], cards: cards)
        await settle()
        let result = await session.send("two")
        XCTAssertEqual(result, .queued)
        return session
    }

    func testQueueWaitsWhenTheReplyCouldNotBeRead() async {
        let session = await queueBehindALock()
        backend.read(.open, unread: .some)
        await settle()
        XCTAssertEqual(backend.sent, ["one"])
        XCTAssertTrue(isQueued(session))
        // The next look can read it after all, and it is not a question.
        backend.read(.open, [theirs("old"), ours("one"), theirs("done")], unread: .some)
        await settle()
        XCTAssertEqual(backend.sent, ["one", "two"])
        await session.stop()
    }

    func testQueueWaitsWhenNothingWasReadAtAll() async {
        let session = await queueBehindALock()
        backend.read(.open, unread: .unknown)
        await settle()
        XCTAssertEqual(backend.sent, ["one"])
        await session.stop()
    }

    func testQueueStillGoesOutAfterAReadReplyAndAfterAWarmUpWithoutOne() async {
        var session = await queueBehindALock()
        // The unread mark stays on although we have the text.
        backend.read(.locked(.awaitingReply(since: Date())), [theirs("old"), ours("one"), theirs("done")], arrival: true, unread: .some)
        backend.read(.open, unread: .some)
        await settle()
        XCTAssertEqual(backend.sent, ["one", "two"])
        await session.stop()
        reset()
        session = await queueBehindALock()
        backend.read(.open, [theirs("old"), ours("one")])
        await settle()
        XCTAssertEqual(backend.sent, ["one", "two"])
        await session.stop()
    }

    func testQueueAfterAWarmUpWaitsOnlyForAnUnreadReply() async {
        for (unread, expected) in [(VendorUnread.some, []), (.none, ["good morning"])] {
            let session = await makeSession()
            backend.read(.locked(.needsWarmUp), link: .partial(.needsWarmUp))
            await settle()
            _ = await session.send("good morning")
            backend.read(.open, unread: unread)
            await settle()
            XCTAssertEqual(backend.sent, expected)
            await session.stop()
            reset()
        }
    }

    // MARK: A card that changed under the same id

    private func card(_ body: String, id: String = "c", details: CardDetails = .none) -> ActionCard {
        ActionCard(
            id: id, kind: .approval, title: "", body: body, details: details,
            options: [
                CardOption(id: "0", label: "Yes", role: .approve), CardOption(id: "1", label: "No", role: .deny),
            ])
    }

    func testChangedCardHoldsTheQueue() async {
        for (before, after, isNew) in [
            (card("ls?"), card("rm?"), true), (card("ls?"), card("ls?"), false),
            (card("x", details: .shown([CardDetail(.path, "/a")])), card("x", details: .shown([CardDetail(.path, "/b")])), true),
            // Our own expanding is not a new question.
            (card("x", details: .collapsed), card("x", details: .shown([CardDetail(.path, "/a")])), false),
        ] {
            let session = await queueBehindALock(cards: [before])
            backend.read(.open, [theirs("old"), ours("one"), theirs("done")], cards: [after])
            await settle()
            XCTAssertEqual(backend.sent, isNew ? ["one"] : ["one", "two"])
            if isNew, case .queued(_, let hold) = session.current.send { XCTAssertEqual(hold, .agentAskedMeanwhile) }
            await session.stop()
            reset()
        }
    }

    // MARK: Restart during a send

    func testRestartDuringASendIsNotUncertain() async {
        backend.sendDelay = 0.4
        let session = await makeSession()
        backend.read(.open)
        await settle()
        async let result = session.send("once")
        await settle()
        await session.stop()
        await session.start()
        guard case .sending = session.current.send else { return XCTFail("\(session.current.send)") }
        let sent = await result
        XCTAssertEqual(sent, .sent)
        backend.read(.open)
        await settle()
        XCTAssertEqual(session.current.send, .ready)
        XCTAssertEqual(session.current.items.map(\.delivery), [.sent])
        XCTAssertTrue(session.current.attention.isEmpty)
        await session.stop()
    }

    func testRefusedTextComesBackAfterARestart() async {
        backend.sendDelay = 0.4
        backend.outcome = .notSent(AgentFailure(.controlDisabled))
        let session = await makeSession()
        backend.read(.open)
        await settle()
        async let result = session.send("important")
        await settle()
        await session.stop()
        await session.start()
        let returned = await result
        XCTAssertEqual(returned, .returned(AgentFailure(.controlDisabled)))
        XCTAssertTrue(session.current.items.isEmpty)
        if case .uncertain = session.current.send { XCTFail("phantom") }
        await session.stop()
    }

    func testStoppedSessionSendsNothingFromTheQueue() async {
        let session = await queueBehindALock()
        await session.stop()
        backend.read(.open, [theirs("old"), ours("one"), theirs("done")])
        await settle()
        XCTAssertEqual(backend.sent, ["one"])
        XCTAssertTrue(isQueued(session))
    }

    func testTwoStartsMakeOneReader() async {
        let session = AgentSession(backend: backend, store: LocalStore(folder: folder), warmsUpAutomatically: false)
        async let first: Void = session.start()
        async let second: Void = session.start()
        _ = await (first, second)
        backend.read(.open, [theirs("a")])
        backend.read(.open, [theirs("a"), theirs("b")], arrival: true)
        await settle()
        XCTAssertEqual(session.current.items.map(\.text), ["a", "b"])
        await session.stop()
    }

    // MARK: Approving something that is not described

    func testNothingToReadMeansNothingToApprove() {
        let now = Date()
        func check(_ card: ActionCard, _ option: String = "0") -> AgentFailure.Code? {
            CardGuard.refusal(CardAnswer(card: card, optionID: option, gesture: UserGesture(at: now)), current: card, now: now)?.code
        }
        XCTAssertEqual(check(card("")), .detailsHidden)
        XCTAssertEqual(check(card(" \n", details: .shown([]))), .detailsHidden)
        XCTAssertEqual(check(card("", details: .shown([CardDetail(.text, " ")]))), .detailsHidden)
        XCTAssertNil(check(card(""), "1"))
        XCTAssertNil(check(card("ls?")))
        XCTAssertNil(check(card("", details: .shown([CardDetail(.command, "ls")]))))
        var always = card("")
        always.options[0].role = .approveAlways
        XCTAssertEqual(check(always), .detailsHidden)
        var choice = card("")
        choice.kind = .choice
        choice.options[0].role = .choice
        XCTAssertNil(check(choice))
    }

    // MARK: Automatic warm-up after a failure

    func testNewHelperAndSettingChangeAllowAnotherWarmUp() async {
        for reason in [UnreadableReason.helperNotRunning, .notRunning] {
            let session = await makeSession(automatic: true)
            backend.read(.locked(.needsWarmUp), link: .partial(.needsWarmUp))
            await settle()
            backend.read(.locked(.needsWarmUp), link: .partial(.needsWarmUp))
            await settle()
            XCTAssertEqual(backend.prepares, 1, "a failed one was visible, do not repeat it")
            backend.read(.unavailable, link: .unreadable(reason))
            await settle()
            backend.read(.locked(.needsWarmUp), link: .partial(.needsWarmUp))
            await settle()
            XCTAssertEqual(backend.prepares, 2)
            await session.setWarmsUpAutomatically(false)
            await settle()
            XCTAssertEqual(session.current.preparation, .none)
            XCTAssertEqual(backend.prepares, 2)
            await session.setWarmsUpAutomatically(true)
            await settle()
            XCTAssertEqual(backend.prepares, 3)
            await session.stop()
            reset()
        }
    }

    // MARK: Damaged file

    private func damage() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: folder.appendingPathComponent("dot.json"))
    }

    func testDamagedFileIsReported() async throws {
        try damage()
        let session = await makeSession()
        XCTAssertEqual(session.current.storageProblem?.detail, "load")
        backend.read(.open, [theirs("a")])
        await settle()
        XCTAssertEqual(session.current.storageProblem?.detail, "load", "a later good save must not hide it")
        await session.stop()
    }

    // MARK: Partial readings, clearing, repeated texts

    func testPartialReadingWithoutContentIsNotARead() async {
        let session = await makeSession()
        backend.read(.unavailable, link: .partial(.timedOut))
        await settle()
        XCTAssertNil(session.current.lastReadAt)
        backend.read(.unavailable, link: .partial(.timedOut), [theirs("a")])
        await settle()
        XCTAssertNotNil(session.current.lastReadAt)
        await session.stop()
    }

    func testClearingDuringASendDoesNotBringItBack() async {
        backend.sendDelay = 0.3
        for (outcome, seenDuringSend) in [(SendOutcome.sent, false), (.sent, true), (.uncertain(AgentFailure(.timedOut)), false)] {
            backend.outcome = outcome
            let session = await makeSession()
            backend.read(.open, [unknown("a")])
            await settle()
            async let result = session.send("new?")
            await settle()
            await session.clearHistory()
            if seenDuringSend { backend.read(.open, [unknown("a"), unknown("new?")]) }
            _ = await result
            backend.read(.open, [unknown("a"), unknown("new?")])
            await settle()
            XCTAssertEqual(session.current.items.map(\.text), [])
            XCTAssertEqual(session.current.attention, [])
            XCTAssertEqual(session.current.send, .ready)
            await session.stop()
            reset()
            backend.sendDelay = 0.3
        }
    }

    func testSendBeforeTheFirstReadingKeepsTheOldHistoryRead() {
        let now = Date(), old = (0..<30).map { unknown("old \($0)") }
        func start(_ outcome: SendOutcome) -> AgentArchive {
            var archive = AgentArchive()
            let message = OutgoingMessage(text: "new")
            archive.beginSend(message, now: now)
            archive.finishSend(message.id, outcome)
            return archive
        }
        for outcome in [SendOutcome.sent, .uncertain(AgentFailure(.timedOut))] {
            // Our message is visible: everything before it is old.
            var archive = start(outcome)
            archive.merge(MessageWindow(old + [unknown("new"), theirs("answer")]), now: now)
            XCTAssertEqual(archive.items.filter { !$0.isRead }.map(\.text), ["answer"])
            XCTAssertEqual(archive.items.suffix(3).map(\.text), ["old 29", "new", "answer"])
            XCTAssertEqual(archive.items.count, 22)
            XCTAssertEqual(archive.items[20].delivery, .sent)
            XCTAssertTrue(archive.merge(MessageWindow(old + [unknown("new"), theirs("answer")]), now: now).isEmpty)
            // It is not visible: the last message may be the reply. Better one too many than a missed one.
            archive = start(outcome)
            archive.merge(MessageWindow(old + [theirs("answer")]), now: now)
            XCTAssertEqual(archive.items.filter { !$0.isRead }.map(\.text), ["answer"])
            XCTAssertTrue(archive.merge(MessageWindow(old + [unknown("new"), theirs("answer")]), now: now).isEmpty)
        }
    }

    func testRepeatedShortTextDoesNotDuplicateTheNextMessage() {
        var archive = AgentArchive()
        for texts in [["A", "ok", "B"], ["ok", "New"], ["B", "ok", "New"], ["ok", "New", "C"]] {
            archive.merge(MessageWindow(texts.map(theirs)), now: Date())
        }
        XCTAssertEqual(archive.items.map(\.text).sorted(), ["A", "B", "C", "New", "ok", "ok"])
    }

    func testMenuOnlyNeverShowsAConversation() async {
        let fake = FakeAgent(.duet, scenario: .menuOnly, speed: 0)
        let stream = fake.readings()
        await fake.start()
        await fake.play(.quiet)
        for await reading in stream {
            if reading.capabilities.has(.readMessages) { break }
            XCTAssertNil(reading.messages)
            XCTAssertFalse(reading.capabilities.has(.sendMessage))
        }
        let session = AgentSession(backend: FakeAgent(.duet, scenario: .menuOnly, speed: 0), store: LocalStore(folder: folder))
        await session.start()
        await settle()
        XCTAssertTrue(session.current.items.isEmpty)
        await session.stop()
    }

    // MARK: Stored once

    func testRestartDoesNotStoreTheReplayedReplyTwice() async {
        let session = await makeSession()
        backend.read(.open, [theirs("old")])
        backend.read(.open, [theirs("done")], arrival: true)
        await settle()
        await session.stop()
        await session.start()
        await settle()
        XCTAssertEqual(session.current.items.map(\.text), ["old", "done"])
        // The same words again are a new reply, if the backend says that one arrived.
        backend.read(.open, [theirs("done")], arrival: true)
        await settle()
        XCTAssertEqual(session.current.items.map(\.text), ["old", "done", "done"])
        await session.stop()
    }

    func testArchiveOfAnOlderVersionStillLoads() throws {
        var archive = AgentArchive()
        archive.merge(MessageWindow([theirs("a")]), now: Date())
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(archive)) as? [String: Any])
        json["pending"] = nil
        json["hasBaseline"] = nil
        var loaded = try JSONDecoder().decode(AgentArchive.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(loaded.merge(MessageWindow([theirs("a"), theirs("b")]), now: Date()).map(\.isRead), [false])
    }

    /// Random conversations, seen through a window that moves. Every message has its own text.
    func testMergerNeverDuplicatesOrLosesDistinctMessages() {
        for seed in 1...300 {
            var state = UInt64(seed)
            func random(_ range: ClosedRange<Int>) -> Int {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return range.lowerBound + Int((state >> 33) % UInt64(range.count))
            }
            var archive = AgentArchive(), all: [String] = []
            let size = random(1...6)
            for _ in 0..<25 {
                for _ in 0..<random(0...min(2, size - 1)) { all.append("m\(all.count)") }
                if all.isEmpty { continue }
                archive.merge(MessageWindow(all.suffix(random(max(1, size - 1)...size)).map(theirs)), now: Date())
            }
            XCTAssertEqual(archive.items.map(\.text), all, "seed \(seed)")
        }
    }

    /// Hands out an archive only when told to, so that it is old by then.
    private actor SlowStore: AgentStore {
        let inner: LocalStore
        private var gate: CheckedContinuation<Void, Never>?
        private(set) var isSlow = false
        init(_ inner: LocalStore) { self.inner = inner }
        func slowDown() { isSlow = true }
        func release() { isSlow = false; gate?.resume(); gate = nil }
        func archive(of agent: AgentID) async -> AgentArchive {
            let result = await inner.archive(of: agent)
            if isSlow { await withCheckedContinuation { gate = $0 } }
            return result
        }
        func update<T: Sendable>(_ agent: AgentID, _ change: @Sendable (inout AgentArchive) -> T) async -> T {
            await inner.update(agent, change)
        }
        func clearHistory(_ agent: AgentID?) async { await inner.clearHistory(agent) }
        func problem() async -> AgentFailure? { await inner.problem() }
    }

    func testAnOldArchiveDoesNotReplaceTheResultOfASend() async {
        backend.sendDelay = 0.3
        let store = SlowStore(LocalStore(folder: folder))
        let session = AgentSession(backend: backend, store: store, warmsUpAutomatically: false)
        await session.start()
        backend.read(.open)
        await settle()
        async let result = session.send("once")
        await settle()
        await session.stop()
        await store.slowDown()
        async let started: Void = session.start()
        _ = await result
        await store.release()
        await started
        XCTAssertEqual(session.current.send, .ready)
        XCTAssertEqual(session.current.items.map(\.delivery), [.sent])
        await session.stop()
    }

    func testDeliverySeenDuringASendIsNotAboutTheNewMessage() async {
        let session = await makeSession()
        backend.read(.open)
        await settle()
        _ = await session.send("one")
        backend.sendDelay = 0.3
        async let result = session.send("two")
        await settle()
        let during = Date()
        _ = await result
        // Taken before the send had ended, but handled after it.
        backend.publish(
            AgentReading(
                agent: .dot, capturedAt: during, nextReadingBy: during.addingTimeInterval(1000), link: .readable,
                capabilities: .all, activity: .idle, messages: MessageWindow([ours("one")]), cards: [],
                sendGate: .open, delivery: .notConfirmed))
        await settle()
        XCTAssertEqual(session.current.items.map(\.vendorDelivery), [nil, nil])
        await session.stop()
    }

    func testANewSessionDoesNotStoreTheReplayedReplyTwice() async {
        for _ in 0..<2 {
            let session = await makeSession()
            if session.current.items.isEmpty {
                backend.read(.open, [theirs("old")])
                backend.read(.open, [theirs("done")], arrival: true)
            }
            await settle()
            XCTAssertEqual(session.current.items.map(\.text), ["old", "done"])
            await session.stop()
        }
    }

    // MARK: Quitting, the held queue and problems of the store

    func testHeldQueueSaysWhyAndCanBeSentByTheUser() async {
        let session = await queueBehindALock()
        backend.read(.open, unread: .some)
        await settle()
        guard case .queued(let message, let hold) = session.current.send else { return XCTFail("\(session.current.send)") }
        XCTAssertEqual(message.text, "two")
        XCTAssertEqual(hold, .replyNotReadable)
        let result = await session.sendQueuedNow(permission: .invisibleOnly)
        XCTAssertEqual(result, .sent)
        XCTAssertEqual(backend.sent, ["one", "two"])
        await session.stop()
    }

    func testQuiesceWaitsForTheRealResult() async {
        backend.sendDelay = 0.4
        let session = await makeSession()
        backend.read(.open)
        await settle()
        var ended = await session.quiesce()
        XCTAssertTrue(ended)
        async let result = session.send("once")
        await settle()
        ended = await session.quiesce(limit: 0.05)
        XCTAssertFalse(ended)
        ended = await session.quiesce()
        XCTAssertTrue(ended)
        let acting = await session.isActing
        XCTAssertFalse(acting)
        XCTAssertEqual(session.current.items.last?.delivery, .sent)
        _ = await result
        await session.stop()
    }

    func testLoadAndSaveProblemsAreSeparateAndPerAgent() async throws {
        try damage()
        var store = LocalStore(folder: folder)
        _ = await store.archive(of: .dot)
        await store.update(.dot) { $0.markAllRead() }
        var dot = await store.loadProblem(of: .dot), muse = await store.loadProblem(of: .muse), save = await store.saveProblem(of: .dot)
        XCTAssertNotNil(dot); XCTAssertNil(muse); XCTAssertNil(save)
        // Not acknowledged: the next start reports it again.
        store = LocalStore(folder: folder)
        _ = await store.archive(of: .dot)
        dot = await store.loadProblem(of: .dot)
        XCTAssertNotNil(dot)

        let session = AgentSession(backend: backend, store: store)
        await session.start()
        XCTAssertNotNil(session.current.loadProblem)
        XCTAssertNil(session.current.saveProblem)
        await session.acknowledgeLoadProblem()
        XCTAssertNil(session.current.storageProblem)
        await session.stop()
        store = LocalStore(folder: folder)
        _ = await store.archive(of: .dot)
        dot = await store.loadProblem(of: .dot)
        XCTAssertNil(dot)
        await store.clearHistory(.dot)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["dot.json"])

        // A folder that cannot be made: saving fails, loading does not.
        let file = folder.appendingPathComponent("file")
        try Data().write(to: file)
        store = LocalStore(folder: file)
        await store.update(.muse) { $0.markAllRead() }
        save = await store.saveProblem(of: .muse)
        muse = await store.loadProblem(of: .muse)
        dot = await store.saveProblem(of: .dot)
        XCTAssertNotNil(save); XCTAssertNil(muse); XCTAssertNil(dot)
    }

    func testSettlingACardNeedsTheOneThatWasShown() async {
        let session = await makeSession()
        let shown = card("ls?"), now = card("rm?")
        backend.read(.open, cards: [now])
        await settle()
        var settled = await session.settle(card: "c", fingerprint: shown.fingerprint)
        XCTAssertFalse(settled)
        XCTAssertEqual(session.current.cards.first?.progress, .open)
        settled = await session.settle(card: "gone", fingerprint: now.fingerprint)
        XCTAssertFalse(settled)
        settled = await session.settle(card: "c", fingerprint: now.fingerprint)
        XCTAssertTrue(settled)
        XCTAssertTrue(session.current.attention.isEmpty)
        XCTAssertEqual(backend.answers, 0)
        await session.stop()
    }

    // MARK: Delivery

    private func read(_ delivery: VendorDelivery, _ messages: [ObservedMessage]?, cards: [ActionCard]? = []) {
        let now = Date()
        backend.publish(
            AgentReading(
                agent: .dot, capturedAt: now, nextReadingBy: now.addingTimeInterval(1000), link: .readable,
                capabilities: .all, activity: .idle, messages: messages.map { MessageWindow($0) },
                cards: cards, sendGate: .open, delivery: delivery))
    }

    func testDeliveryIsAttachedAndRaisesOneNotice() async throws {
        let session = await makeSession()
        read(.unknown, [theirs("old")])
        await settle()
        _ = await session.send("new")
        XCTAssertNil(session.current.items.last?.vendorDelivery)
        let page = [theirs("old"), ours("new")], since = Date()
        read(.pending(since: since), page)
        await settle()
        XCTAssertEqual(session.current.items.last?.vendorDelivery, .pending(since: since))
        XCTAssertTrue(session.current.attention.isEmpty)
        // Nothing read: what is known stays.
        read(.unknown, nil)
        await settle()
        XCTAssertEqual(session.current.items.last?.vendorDelivery, .pending(since: since))

        read(.notConfirmed, page)
        await settle()
        let first = try XCTUnwrap(session.current.attention.first)
        XCTAssertEqual(first.kind, .uncertain)
        XCTAssertEqual(first.itemID, session.current.items.last?.id)
        XCTAssertEqual(session.current.send, .ready, "a new message is allowed")
        // The vendor says nothing any more, then the same again: one notice, with the same time.
        read(.unknown, page)
        await settle()
        XCTAssertEqual(session.current.attention, [first])
        read(.notConfirmed, page)
        await settle()
        XCTAssertEqual(session.current.attention, [first])
        // "Try again" from the vendor is the better card. Not two for one thing.
        let retry = ActionCard(id: "r", kind: .retry, title: "t", options: [CardOption(id: "0", label: "Try again", role: .retry)])
        read(.notConfirmed, page, cards: [retry])
        await settle()
        XCTAssertEqual(session.current.attention.map(\.kind), [.failed])
        _ = await session.settle(card: "r", fingerprint: retry.fingerprint)
        XCTAssertTrue(session.current.attention.isEmpty)
        read(.notConfirmed, page)
        await settle()
        await session.settle(first.itemID!)
        read(.notConfirmed, page)
        await settle()
        XCTAssertTrue(session.current.attention.isEmpty)
        XCTAssertEqual(backend.sent, ["new"])
        read(.delivered, page)
        await settle()
        XCTAssertEqual(session.current.items.last?.vendorDelivery, .delivered)
        await session.stop()
    }

    func testDeliveryDoesNotGoToTheWrongMessage() {
        let now = Date()
        var archive = AgentArchive()
        archive.setDelivery(.notConfirmed, read: true, at: now)
        let old = OutgoingMessage(text: "old"), new = OutgoingMessage(text: "new")
        archive.beginSend(old, now: now)
        archive.finishSend(old.id, .sent)
        archive.beginSend(new, now: now.addingTimeInterval(10))
        archive.setDelivery(.notConfirmed, read: true, at: now.addingTimeInterval(11))
        XCTAssertEqual(archive.items.map(\.vendorDelivery), [nil, nil], "still sending")
        archive.finishSend(new.id, .sent)
        archive.setDelivery(.notConfirmed, read: true, at: now.addingTimeInterval(9))
        XCTAssertEqual(archive.items.map(\.vendorDelivery), [nil, nil], "a look from before the message")
    }

    func testFakeDeliveryScenarios() async {
        for scenario in FakeDeliveryScenario.allCases {
            let fake = FakeAgent(.muse, delivery: scenario, speed: 0)
            let session = AgentSession(backend: fake, store: LocalStore(folder: folder))
            await session.start()
            await settle()
            let state = session.current
            switch scenario {
            case .deliveryPending:
                guard case .pending? = state.items.last?.vendorDelivery else { return XCTFail() }
                XCTAssertTrue(state.attention.isEmpty)
            case .deliveryNotConfirmed:
                XCTAssertEqual(state.items.last?.vendorDelivery, .notConfirmed)
                XCTAssertEqual(state.attention.map(\.kind), [.failed])
                _ = await session.answer(CardAnswer(card: state.cards[0].card, optionID: "0", gesture: UserGesture()))
                await settle()
                XCTAssertEqual(session.current.items.last?.author, .agent)
                XCTAssertEqual(session.current.items.last { $0.author == .user }?.vendorDelivery, .delivered)
                XCTAssertTrue(session.current.cards.isEmpty)
            }
            await session.stop()
            reset()
        }
    }
}

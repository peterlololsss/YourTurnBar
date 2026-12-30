import XCTest
@testable import AgentCore

/// Which request and which message is the same one as before, and which is new.
final class SameOrNewTests: XCTestCase {
    private var folder: URL!
    private var backend: ScriptedBackend!
    override func setUp() { reset() }
    private func reset() {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SameOrNewTests-\(UUID().uuidString)")
        backend = ScriptedBackend()
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func makeSession() async -> AgentSession {
        let session = AgentSession(backend: backend, store: LocalStore(folder: folder), warmsUpAutomatically: false)
        await session.start()
        return session
    }
    private func settle(_ seconds: Double = 0.1) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    // MARK: The next request

    /// As Muse shows it: the title says little, the path is in the details, an answered one goes away.
    private func request(_ id: String, _ path: String?, enabled: Bool = true, stays: Bool = false) -> ActionCard {
        ActionCard(
            id: id, kind: .approval, title: "Manage files",
            details: path.map { .shown([CardDetail(.path, $0)]) } ?? .collapsed,
            options: [
                CardOption(id: "allow", label: "Allow", role: .approve, isEnabled: enabled),
                CardOption(id: "deny", label: "Deny", role: .deny, isEnabled: enabled),
            ],
            responseWindow: .muse, staysAfterAnswer: stays)
    }

    private func approve(_ card: ActionCard, _ session: AgentSession) async -> ActionOutcome {
        await session.answer(CardAnswer(card: card, optionID: "allow", gesture: UserGesture()))
    }

    /// "/a" was asked for and approved.
    private func approvedSession(stays: Bool = false) async -> AgentSession {
        let session = await makeSession()
        backend.read(.open, cards: [])
        backend.read(.open, cards: [request("1", "/a", stays: stays)], at: Date().addingTimeInterval(-40))
        await settle()
        let outcome = await approve(request("1", "/a", stays: stays), session)
        XCTAssertEqual(outcome, .done)
        return session
    }

    func testNextRequestForAnotherFileIsNoticedAndExpanded() async throws {
        let session = await approvedSession()
        backend.read(.open, cards: [request("2", nil)])
        await settle()
        XCTAssertEqual(session.current.attention.map(\.cardID), ["2"])
        XCTAssertEqual(session.current.attention.map(\.kind), [.approval])
        XCTAssertEqual(session.current.cards.first?.progress, .open)
        XCTAssertEqual(backend.expands, ["2"])
        // Its time does not start with the one before.
        guard case .inTime = session.current.cards.first?.urgency(at: Date()) else { return XCTFail("urgency") }
        backend.read(.open, cards: [request("2", "/b")])
        await settle()
        XCTAssertEqual(session.current.cards.first?.progress, .open)
        let outcome = await approve(request("2", "/b"), session)
        XCTAssertEqual(outcome, .done)
        await session.stop()
    }

    func testIdenticalNextRequestIsNew() async {
        // Under another id, and in the same element, which was seen off after the press.
        for id in ["2", "1"] {
            let session = await approvedSession()
            backend.read(.open, cards: [request("1", "/a", enabled: false)])
            await settle()
            guard case .answered? = session.current.cards.first?.progress else { return XCTFail("going away") }
            XCTAssertTrue(session.current.attention.isEmpty)
            backend.read(.open, cards: [request(id, "/a")])
            await settle()
            XCTAssertEqual(session.current.cards.first?.progress, .open, id)
            XCTAssertEqual(session.current.attention.map(\.cardID), [id])
            guard case .inTime = session.current.cards.first?.urgency(at: Date()) else { return XCTFail("urgency") }
            let outcome = await approve(request(id, "/a"), session)
            XCTAssertEqual(outcome, .done)
            XCTAssertEqual(backend.answers, 2)
            await session.stop()
            reset()
        }
    }

    func testSameIDWithOtherDetailsIsNew() async {
        // Even if the vendor keeps answered cards, and even if the button state says nothing.
        for (stays, enabled) in [(false, true), (true, true), (false, false)] {
            let session = await approvedSession(stays: stays)
            backend.read(.open, cards: [request("1", "/b", enabled: enabled, stays: stays)])
            await settle()
            XCTAssertEqual(session.current.cards.first?.progress, .open)
            XCTAssertEqual(session.current.attention.map(\.cardID), ["1"])
            await session.stop()
            reset()
        }
    }

    func testSameIDCollapsedIsExpandedToFindOut() async {
        backend.expandOutcome = .done
        let session = await makeSession()
        backend.read(.open, cards: [request("1", nil)])
        await settle()
        backend.read(.open, cards: [request("1", "/a")])
        await settle()
        _ = await approve(request("1", "/a"), session)
        backend.read(.open, cards: [request("1", nil, enabled: false)])
        await settle()
        XCTAssertEqual(backend.expands, ["1", "1"])
        guard case .answered? = session.current.cards.first?.progress else { return XCTFail("nothing says that it is new") }
        await session.stop()
    }

    func testWhatWasNotAnsweredForCertainIsNotOfferedAsNew() async {
        // Uncertain press, then the same words under another id: ask, and say so.
        let session = await makeSession()
        backend.answerOutcome = .uncertain(AgentFailure(.timedOut))
        backend.read(.open, cards: [request("1", "/a")])
        await settle()
        _ = await approve(request("1", "/a"), session)
        backend.read(.open, cards: [request("1", "/a")])
        await settle()
        guard case .uncertain? = session.current.cards.first?.progress else { return XCTFail("same card") }
        backend.read(.open, cards: [request("2", nil)])
        await settle()
        guard case .looksAnswered? = session.current.cards.first?.progress else { return XCTFail("redrawn") }
        XCTAssertEqual(session.current.attention.map(\.cardID), ["2"])
        XCTAssertEqual(backend.expands, ["2"])
        await session.stop()
        reset()

        // Put aside by the user: the same card stays aside while Muse still shows it.
        let other = await makeSession()
        let card = request("1", "/a")
        backend.read(.open, cards: [card])
        await settle()
        _ = await other.settle(card: "1", fingerprint: card.fingerprint)
        backend.read(.open, cards: [card])
        await settle()
        XCTAssertTrue(other.current.attention.isEmpty)
        await other.stop()
    }

    func testHandOffPutAsideStaysAsideWhenItIsDrawnAnew() async {
        func folder(_ id: String) -> ActionCard {
            ActionCard(id: id, kind: .handOff, title: "Add a folder", options: [], staysAfterAnswer: false)
        }
        let session = await makeSession()
        backend.read(.open, cards: [folder("1")])
        await settle()
        XCTAssertEqual(session.current.attention.map(\.cardID), ["1"])
        _ = await session.settle(card: "1", fingerprint: folder("1").fingerprint)
        // The id carries the vendor's process id, so a restart changes it.
        backend.read(.open, cards: [folder("2")])
        await settle()
        XCTAssertTrue(session.current.attention.isEmpty)
        await session.stop()
    }

    func testNextRequestInTheSameElementHoldsTheQueue() async {
        let session = await approvedSession()
        backend.read(.locked(.awaitingReply(since: Date())), cards: [request("1", "/a", enabled: false)])
        await settle()
        let result = await session.send("next")
        XCTAssertEqual(result, .queued)
        backend.read(.open, [ObservedMessage(text: "done", author: .agent)], arrival: true, cards: [request("1", "/a")])
        await settle()
        XCTAssertEqual(backend.sent, [])
        guard case .queued(_, .agentAskedMeanwhile) = session.current.send else { return XCTFail("\(session.current.send)") }
        await session.stop()
    }

    func testCardThatTheVendorKeepsStillLooksAnswered() async {
        let session = await approvedSession(stays: true)
        backend.read(.open, cards: [request("1", "/a", stays: true)])
        await settle()
        guard case .answered? = session.current.cards.first?.progress else { return XCTFail("same card") }
        backend.read(.open, cards: [request("2", "/a", stays: true)])
        await settle()
        guard case .looksAnswered? = session.current.cards.first?.progress else { return XCTFail("redrawn") }
        XCTAssertTrue(session.current.attention.isEmpty)
        await session.stop()
    }

    // MARK: The same message in other clothes

    private let now = Date()
    private func merge(_ archive: inout AgentArchive, _ texts: [String], _ author: MessageAuthor = .unknown) {
        archive.merge(MessageWindow(texts.map { ObservedMessage(text: $0, author: author) }), now: now)
    }
    private func send(_ archive: inout AgentArchive, _ text: String, _ outcome: SendOutcome = .sent) -> UUID {
        let message = OutgoingMessage(text: text)
        archive.beginSend(message, now: now)
        archive.finishSend(message.id, outcome)
        return message.id
    }

    private let clothes: [(sent: String, shown: String, author: MessageAuthor)] = [
        ("one\n\n  two  \r\n\r\nthree", "one\ntwo\nthree", .user),
        ("please run `ls` now", "please run ls now", .unknown),
        ("**Important**: __today__ ~~tomorrow~~", "Important: today tomorrow", .unknown),
        ("# List\n- a\n* b", "List\na\nb", .unknown),
        ("see [here](https://example.com/x)", "see here", .unknown),
    ]

    func testSentMessageIsKnownInTheFormThatTheVendorShows() throws {
        for (sent, shown, author) in clothes {
            var archive = AgentArchive()
            merge(&archive, ["old"])
            _ = send(&archive, sent)
            // Also after a restart, and also after the text is gone.
            for isCleared in [false, true] {
                var copy = try JSONDecoder().decode(AgentArchive.self, from: JSONEncoder().encode(archive))
                if isCleared { copy.clearHistory() }
                for _ in 0..<2 { merge(&copy, ["old", shown], author) }
                XCTAssertEqual(copy.items.map(\.text), isCleared ? [] : ["old", sent])
                merge(&copy, ["old", shown, "done"], author)
                XCTAssertEqual(copy.items.last?.text, "done")
            }
        }
    }

    func testUncertainSendIsSettledByTheFormThatTheVendorShows() {
        for (sent, shown, author) in clothes {
            var archive = AgentArchive()
            merge(&archive, ["old"])
            let id = send(&archive, sent, .uncertain(AgentFailure(.timedOut)))
            merge(&archive, ["old", shown], author)
            XCTAssertFalse(archive.isSendOpen(id), sent)
            XCTAssertEqual(archive.items.map(\.text), ["old", sent])
            XCTAssertEqual(archive.items.last?.delivery, .sent)
        }
    }

    func testAnswerThatOnlyResemblesOurMessageIsStored() {
        for (sent, answer) in [("15", "1.5"), ("/ab", "/a/b"), ("1. yes", "yes"), ("ok", "ok?"), ("ls", "`ls` done")] {
            var archive = AgentArchive()
            merge(&archive, ["old"])
            _ = send(&archive, sent)
            merge(&archive, ["old", sent, answer])
            XCTAssertEqual(archive.items.map(\.text), ["old", sent, answer])
        }
        // The agent's own messages are never taken for ours.
        var archive = AgentArchive()
        merge(&archive, ["old"], .agent)
        _ = send(&archive, "`ls`")
        merge(&archive, ["old", "ls"], .agent)
        XCTAssertEqual(archive.items.map(\.text), ["old", "`ls`", "ls"])
    }

    /// An archive as the version before wrote it: digests with only the ends trimmed.
    func testOlderArchiveKeepsWorking() throws {
        func old(_ text: String) -> String { ActionCard.digest([text.trimmingCharacters(in: .whitespacesAndNewlines)]) }
        let reply = "Line\n\n  one more", sent = "one\n\ntwo `ls`", open = "three\n\nfour"
        for isCleared in [false, true] {
            var archive = AgentArchive()
            merge(&archive, ["old", reply])
            _ = send(&archive, sent)
            let id = send(&archive, open, .uncertain(AgentFailure(.timedOut)))
            if isCleared { archive.clearHistory() }
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(archive)) as? [String: Any])
            json["own"] = nil
            json["trail"] = ["old", reply, sent].map(old)
            json["pending"] = [id.uuidString, old(open)]
            var loaded = try JSONDecoder().decode(AgentArchive.self, from: JSONSerialization.data(withJSONObject: json))
            let before = loaded.items.map(\.text)
            // The reply stands there unchanged. For our own cleared text only the unchanged form can be known.
            merge(&loaded, ["old", reply] + (isCleared ? [sent, open] : ["one\ntwo ls", "three\nfour"]))
            XCTAssertEqual(loaded.items.map(\.text), before)
            XCTAssertFalse(loaded.isSendOpen(id))
        }
    }

    // MARK: Opening the details

    private func look(_ card: ActionCard, times: Int) async {
        for _ in 0..<times {
            backend.read(.open, cards: [card])
            await settle(0.05)
        }
    }

    func testFailedExpansionIsTriedThreeMoreTimes() async {
        let session = await makeSession()
        await look(request("1", nil), times: 2)
        XCTAssertEqual(backend.expands.count, 2)
        await look(request("1", nil), times: 6)
        XCTAssertEqual(backend.expands.count, 4)
        // Another card has its own attempts.
        await look(request("2", nil), times: 1)
        XCTAssertEqual(backend.expands.last, "2")
        await session.stop()
    }

    func testUncertainExpansionIsNotPressedAgain() async {
        backend.expandOutcome = .uncertain(AgentFailure(.timedOut))
        let session = await makeSession()
        await look(request("1", nil), times: 5)
        XCTAssertEqual(backend.expands.count, 1)
        XCTAssertEqual(backend.refreshes, 1)
        await look(request("1", "/a"), times: 1)
        let outcome = await approve(request("1", "/a"), session)
        XCTAssertEqual(outcome, .done)
        await session.stop()
    }

    func testReadingFromBeforeTheEndOfAnAttemptIsNoReasonForAnother() async {
        let session = await makeSession()
        let early = Date()
        await look(request("1", nil), times: 1)
        backend.read(.open, cards: [request("1", nil)], at: early)
        await settle()
        XCTAssertEqual(backend.expands.count, 1)
        await session.stop()
    }
}

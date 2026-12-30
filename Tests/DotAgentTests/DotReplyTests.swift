import AgentCore
import AXKit
import XCTest
@testable import DotAgent

/// A reply is stored once, by its right author, and only a real reply counts as one.
final class DotReplyTests: TimedTestCase {
    private let dot = FakeDot()
    private lazy var agent = DotAgent(driver: dot)

    /// What AgentSession stores from the readings of one agent.
    final class Stored {
        var archive = AgentArchive()
        private var stream: AsyncStream<AgentReading>.Iterator
        private(set) var readings: [AgentReading] = []
        init(_ agent: DotAgent, _ archive: AgentArchive = AgentArchive()) {
            stream = agent.readings().makeAsyncIterator()
            self.archive = archive
        }
        func take(from agent: DotAgent) async {
            // A mark of our own at the end, so that nothing published so far is missed.
            var last: AgentReading?
            for await reading in agent.readings() { last = reading; break }
            // An unchanged look publishes nothing, so there may be nothing to wait for.
            guard last != readings.last else { return }
            while let last, let next = await stream.next() {
                readings.append(next)
                if let window = next.messages { archive.merge(window, now: next.capturedAt) }
                if next == last { break }
            }
        }
        var texts: [String] { archive.items.map(\.text) }
        var arrivals: Int { readings.filter { $0.messages?.newArrival == true }.count }
    }

    private func latest() async -> AgentReading {
        for await reading in agent.readings() { return reading }
        fatalError("no reading")
    }
    private func read() async -> AgentReading {
        await agent.refresh()
        return await latest()
    }
    private func send(_ text: String, into store: Stored? = nil) async -> SendOutcome {
        let message = OutgoingMessage(text: text)
        let outcome = await agent.send(message, permission: .invisibleOnly)
        store?.archive.beginSend(message, now: dot.date())
        store?.archive.finishSend(message.id, outcome)
        return outcome
    }

    // MARK: One reply, one arrival

    func testRowReadBeforeThePopUpIsStoredOnce() async {
        let store = Stored(agent)
        _ = await read()
        dot.content = [Shape.row(500, "done")]
        await agent.refresh()
        dot.content = []
        dot.showReply("done")
        await agent.refresh()
        await store.take(from: agent)
        XCTAssertEqual(store.texts, ["done"])
    }

    func testPopUpDuringTheSettlePauseIsStoredOnce() async {
        let store = Stored(agent)
        _ = await read()
        dot.content = [Shape.row(500, "done")]
        dot.after(0.1) {
            $0.content = []; $0.showReply("done")
        }
        await agent.refresh()
        await agent.refresh()
        await store.take(from: agent)
        XCTAssertEqual(store.texts, ["done"])
    }

    func testRestartDuringAPopUpIsStoredOnce() async {
        dot.showReply("done")
        var archive = AgentArchive()
        for _ in 0..<2 {
            let agent = DotAgent(driver: dot)
            let store = Stored(agent, archive)
            await agent.refresh()
            await agent.refresh()
            await store.take(from: agent)
            archive = store.archive
        }
        XCTAssertEqual(archive.items.map(\.text), ["done"])
    }

    func testBlinkingPopUpIsStoredOnce() async {
        let store = Stored(agent)
        _ = await read()
        dot.showReply("done")
        await agent.refresh()
        for _ in 0..<3 {
            let shown = dot.windows
            dot.windows = []
            dot.clock += 30
            await agent.refresh()
            dot.windows = shown
            await agent.refresh()
        }
        await store.take(from: agent)
        XCTAssertEqual(store.texts, ["done"])
        XCTAssertEqual(store.arrivals, 1)
    }

    /// The other side: a second reply with the same words must not get lost.
    func testEqualReplyAfterASendIsStoredAgain() async {
        let store = Stored(agent)
        _ = await read()
        for round in 0..<2 {
            let outcome = await send("Question", into: store)
            XCTAssertEqual(outcome, .sent)
            await agent.refresh()
            await store.take(from: agent)
            dot.clock += 4
            dot.showReply("good", id: 500 + UInt64(round))
            await agent.refresh()
            dot.hidePopUp()
            await agent.refresh()
            dot.content = []
            dot.itemLabel = "Dot"
            await agent.refresh()
            await store.take(from: agent)
        }
        XCTAssertEqual(store.texts, ["Question", "good", "Question", "good"])
    }

    /// Same words as last time, and the row is readable before the pop-up. The old row is gone.
    func testEqualReplyWhoseRowComesFirstIsStoredOnce() async {
        let store = Stored(agent)
        _ = await read()
        for round in 0..<2 {
            _ = await send("Question \(round)", into: store)
            let base = 500 + UInt64(round) * 100
            dot.content = [Shape.row(base, "Question \(round)")]
            await agent.refresh()
            await store.take(from: agent)
            dot.content.append(Shape.row(base + 10, "good"))
            await agent.refresh()
            dot.content.removeLast()
            dot.showReply("good", id: base + 10)
            await agent.refresh()
            dot.hidePopUp()
            await agent.refresh()
            dot.content = []
            dot.itemLabel = "Dot"
            await agent.refresh()
            await store.take(from: agent)
        }
        XCTAssertEqual(store.texts, ["Question 0", "good", "Question 1", "good"])
    }

    /// Seen in the real app: the same request again gets the same words back. The old pair has moved to an older
    /// part, and the row of the new reply may be readable before its pop-up.
    func testSameQuestionAndSameReplyAreAnArrival() async {
        for isEarly in [true, false] {
            let dot = FakeDot(), agent = DotAgent(driver: dot), store = Stored(agent)
            let row = Real.dot(209, "File a?", 60), question = Real.user(205, "do that", 20)
            dot.content = [Real.user(105, "do that", 20), Real.dot(109, "File a?", 60), Real.dot(112, "good", 100)]
            await agent.refresh()
            await store.take(from: agent)
            dot.onPress = { dot, _ in dot.after(0.2) { $0.content = [question] } }
            let message = OutgoingMessage(text: "do that")
            let outcome = await agent.send(message, permission: .invisibleOnly)
            store.archive.beginSend(message, now: dot.date())
            store.archive.finishSend(message.id, outcome)
            XCTAssertEqual(outcome, .sent)
            dot.clock += 3
            dot.content = isEarly ? [question, row] : [question]
            await agent.refresh()
            dot.windows = FakeDot.popUp
            dot.itemLabel = "Dot, unread messages"
            dot.content = [question, row] + Real.popUp(133, "File a?", shown: "File a?")
            for _ in 0..<3 {
                await agent.refresh()
                dot.clock += 1
            }
            await store.take(from: agent)
            XCTAssertEqual(store.texts, ["do that", "File a?", "good", "do that", "File a?"], "early \(isEarly)")
            XCTAssertEqual(store.arrivals, 1, "early \(isEarly)")
        }
    }

    func testEqualReplyToACardWhoseRowComesFirstIsStoredOnce() async {
        let store = Stored(agent)
        dot.content = [Shape.row(100, "good")]
        _ = await read()
        dot.onPress = { dot, _ in
            dot.after(0.3) { $0.content.append(DotElement(id: 600, node: AXNode("AXBusyIndicator", label: "A, Sending"))) }
        }
        let outcome = await press(["A", "B"])
        XCTAssertEqual(outcome, .done)
        dot.content.removeAll { $0.id == 600 }
        var row = Shape.row(700, "good", row: 190)
        row.top = 208
        dot.content.append(row)
        await agent.refresh()
        dot.content.removeLast()
        dot.showReply("good", id: 700)
        await agent.refresh()
        await store.take(from: agent)
        XCTAssertEqual(store.texts, ["good", "Which one?", "good"])
    }

    func testEqualProactiveReplyLaterIsStoredAgain() async {
        let store = Stored(agent)
        _ = await read()
        for round in 0..<2 {
            dot.showReply("done", id: 500 + UInt64(round))
            await agent.refresh()
            dot.hidePopUp()
            await agent.refresh()
            dot.content = []
            dot.itemLabel = "Dot"
            dot.clock += 60
            await agent.refresh()
        }
        await store.take(from: agent)
        XCTAssertEqual(store.texts, ["done", "done"])
    }

    // MARK: Lock

    func testUnreadMarkAloneShowsThatTheReplyWasNotRead() async {
        dot.content = [Shape.row(300, "old")]
        _ = await read()
        _ = await send("one")
        dot.clock += 5
        dot.itemLabel = "Dot, 1 unread message"
        var reading = await read()
        XCTAssertEqual(reading.sendGate, .open)
        XCTAssertEqual(reading.vendorUnread, .some)
        XCTAssertNil(reading.messages, "old rows are not the reply")
        reading = await read()
        XCTAssertNil(reading.messages)
        dot.content.append(Shape.row(500, "Answer"))
        reading = await read()
        XCTAssertEqual(reading.messages?.messages.map(\.text), ["old", "Answer"])
    }

    func testReplyReadInThePopUpCountsAfterItsRowIsGone() async {
        _ = await read()
        _ = await send("one")
        dot.clock += 4
        dot.showReply("done")
        await agent.refresh()
        dot.windows = []
        dot.content = []
        dot.itemLabel = "Dot"
        let reading = await read()
        XCTAssertEqual(reading.sendGate, .open)
    }

    func testOldRowsThatComeBackAreNoReply() async {
        dot.content = [Shape.row(300, "old")]
        _ = await read()
        dot.content = []
        _ = await read()
        _ = await send("one")
        dot.content = [Shape.row(300, "old"), Shape.row(310, "one")]
        var reading = await read()
        guard case .locked(.awaitingReply) = reading.sendGate else { return XCTFail("\(reading.sendGate)") }
        dot.content.append(Shape.row(320, "Answer"))
        reading = await read()
        XCTAssertEqual(reading.sendGate, .open)
    }

    func testUnknownRowAboveOurMessageIsNoReply() async {
        _ = await read()
        _ = await send("one")
        dot.content = [Shape.row(300, "never seen"), Shape.row(310, "one")]
        let reading = await read()
        guard case .locked(.awaitingReply) = reading.sendGate else { return XCTFail("\(reading.sendGate)") }
    }

    // MARK: Authors

    private func messages(_ reading: AgentReading) -> [String] {
        reading.messages?.messages.map { "\($0.author.rawValue) \($0.text)" } ?? []
    }

    /// Two rows with our words: a reply that repeats them, or an old one of ours drawn anew. The pop-up decides.
    func testReplyWithTheWordsWeSentIsStoredOnce() async {
        for rowsComeOneByOne in [true, false] {
            let agent = DotAgent(driver: dot), store = Stored(agent)
            dot.content = []
            dot.itemLabel = "Dot"
            await agent.refresh()
            let message = OutgoingMessage(text: "good")
            let outcome = await agent.send(message, permission: .invisibleOnly)
            store.archive.beginSend(message, now: dot.date())
            store.archive.finishSend(message.id, outcome)
            if rowsComeOneByOne {
                dot.content = [Shape.row(400, "good")]
                await agent.refresh()
            }
            dot.content = [Shape.row(400, "good"), Shape.row(410, "good")]
            await agent.refresh()
            await store.take(from: agent)
            XCTAssertEqual(store.texts, ["good"])
            guard case .locked(.awaitingReply)? = store.readings.last?.sendGate else { return XCTFail("open") }
            dot.content.removeLast()
            dot.showReply("good", id: 410)
            await agent.refresh()
            dot.hidePopUp()
            await agent.refresh()
            await store.take(from: agent)
            XCTAssertEqual(store.archive.items.map { "\($0.author.rawValue) \($0.text)" }, ["user good", "agent good"])
            XCTAssertEqual(store.readings.last?.sendGate, .open)
        }
    }

    /// The first exchange was off the page. It comes back with new ids together with our new message.
    func testSameWordsAgainWithRowsDrawnAnew() async {
        for text in ["continue", "continue?", "continue\u{FF1F}"] {
            for hasTops in [true, false] {
                for isOldOneOurs in [true, false] {
                    for comesInSteps in [true, false] where isOldOneOurs || !comesInSteps {
                        await sameWordsAgain(text, hasTops: hasTops, isOldOneOurs: isOldOneOurs, comesInSteps: comesInSteps)
                    }
                }
            }
        }
    }

    private func sameWordsAgain(_ text: String, hasTops: Bool, isOldOneOurs: Bool, comesInSteps: Bool) async {
        let name = "\(text) tops \(hasTops) ours \(isOldOneOurs) steps \(comesInSteps)"
        let dot = FakeDot(), agent = DotAgent(driver: dot), store = Stored(agent)
        func at(_ top: CGFloat, _ id: UInt64, _ text: String) -> DotElement {
            var row = Shape.row(id, text)
            row.top = hasTops ? top : nil
            return row
        }
        func send() async {
            let message = OutgoingMessage(text: text)
            let outcome = await agent.send(message, permission: .invisibleOnly)
            XCTAssertEqual(outcome, .sent, name)
            store.archive.beginSend(message, now: dot.date())
            store.archive.finishSend(message.id, outcome)
            await store.take(from: agent)
        }
        func look() async {
            await agent.refresh()
            await store.take(from: agent)
        }
        await look()
        var expected: [String] = []
        if isOldOneOurs {
            await send()
            dot.clock += 5
            dot.itemLabel = "Dot, 1 unread message"
            dot.content = [at(10, 300, text), at(20, 310, "finished")]
            await look()
            expected = [text, "finished"]
            dot.content = []
            dot.itemLabel = "Dot"
            dot.clock += 60
            await look()
        }
        await send()
        expected.append(text)
        XCTAssertEqual(store.texts, expected, name)
        let rows = [at(10, 500, text), at(20, 510, "finished"), at(30, 520, text)]
        for shown in comesInSteps ? [Array(rows.prefix(1)), Array(rows.prefix(2)), rows] : [rows] {
            dot.content = shown
            await look()
            XCTAssertEqual(store.texts, expected, name)
            guard case .locked(.awaitingReply)? = store.readings.last?.sendGate else { return XCTFail("open: \(name)") }
        }
        dot.clock += 5
        dot.content.append(at(40, 530, "Shall I send it?"))
        await look()
        await look()
        expected.append("Shall I send it?")
        XCTAssertEqual(store.texts, expected, name)
        XCTAssertEqual(store.archive.items.filter { $0.text == text && $0.author != .user }.count, 0, name)
        XCTAssertEqual(store.readings.last?.sendGate, .open, name)
        // Everything is drawn anew once more.
        dot.content = [at(10, 600, text), at(20, 610, "finished"), at(30, 620, text), at(40, 630, "Shall I send it?")]
        await look()
        XCTAssertEqual(store.texts, expected, name)
    }

    func testEarlierReplyWithOurWordsIsNotOurs() async {
        dot.content = [Shape.row(400, "good")]
        _ = await read()
        _ = await send("good")
        var reading = await read()
        XCTAssertEqual(messages(reading), ["unknown good"])
        dot.content.append(Shape.row(410, "good"))
        reading = await read()
        // What stands above our last message is old and was reported before.
        XCTAssertEqual(messages(reading), ["user good"])
    }

    func testPopUpWithOurWordsIsTheReply() async {
        _ = await read()
        _ = await send("good")
        dot.content = [Shape.row(400, "good")]
        _ = await read()
        dot.windows = FakeDot.popUp
        dot.content.append(Shape.button(9000, "good", size: CGSize(width: 340, height: 60)))
        let reading = await read()
        XCTAssertEqual(messages(reading), ["user good", "agent good"])
    }

    /// The Dot shows a message without its formatting marks. It is still the one we stored.
    func testOurMessageWithoutItsMarks() async {
        let store = Stored(agent)
        _ = await read()
        _ = await send("please run `ls` now", into: store)
        dot.content = [Shape.row(400, "please run ls now")]
        let reading = await read()
        await store.take(from: agent)
        XCTAssertEqual(messages(reading), ["user please run `ls` now"])
        XCTAssertEqual(store.texts, ["please run `ls` now"])
        guard case .locked(.awaitingReply) = reading.sendGate else { return XCTFail("\(reading.sendGate)") }
    }

    // MARK: Messages above our last one

    /// One agent, what is stored from it, and its Dot.
    private final class Talk {
        let dot = FakeDot()
        let agent: DotAgent
        let store: Stored
        init() {
            agent = DotAgent(driver: dot)
            store = Stored(agent)
        }
        func look(_ seconds: TimeInterval = 1) async {
            dot.clock += seconds
            await agent.refresh()
            await store.take(from: agent)
        }
        func send(_ text: String) async -> SendOutcome {
            let message = OutgoingMessage(text: text)
            store.archive.beginSend(message, now: dot.date())
            let outcome = await agent.send(message, permission: .invisibleOnly)
            // A session may see the first readings before the outcome.
            await store.take(from: agent)
            store.archive.finishSend(message.id, outcome)
            return outcome
        }
        /// The rows say who wrote them, as on the real Dot. Theirs are the ones in here.
        var theirs: ((String) -> Bool)?
        func draw(_ texts: [String], from id: UInt64, unread: Bool = false) {
            dot.content = texts.enumerated().map { index, text in
                var row = Shape.row(id + UInt64(index), text)
                row.top = CGFloat(index * 10)
                if let theirs {
                    if theirs(text) { row.bubble = row.id + 50_000 } else { row.node.label = "You: " + text }
                }
                return row
            }
            dot.itemLabel = unread ? "Dot, 1 unread message" : "Dot"
        }
        var gate: SendGate? { store.readings.last?.sendGate }
        var isWaiting: Bool { if case .locked(.awaitingReply)? = gate { return true } else { return false } }
        var unread: [String] { store.archive.items.filter { !$0.isRead }.map(\.text) }
        /// "one" is sent and answered.
        func firstRound() async {
            await look()
            _ = await send("one")
            await look(2)
            draw(["one", "I am looking."], from: 400, unread: true)
            await look(3)
            dot.itemLabel = "Dot"
            await look(5)
        }
    }

    /// The Dot writes something while we send. It stands above our message and must not get lost.
    func testQuestionThatCrossesOurSend() async {
        let question = "Shall I really delete everything?"
        for hasPopUp in [true, false] {
            for isDrawnAtOnce in [true, false] {
                let talk = Talk(), name = "pop-up \(hasPopUp), at once \(isDrawnAtOnce)"
                await talk.firstRound()
                let rows = ["one", "I am looking.", question, "two"]
                if isDrawnAtOnce {
                    talk.dot.onSend = { dot in
                        dot.draft = ""
                        talk.draw(rows, from: 400)
                    }
                }
                let outcome = await talk.send("two")
                XCTAssertEqual(outcome, .sent, name)
                await talk.look()
                talk.draw(rows, from: 400, unread: true)
                if hasPopUp {
                    talk.dot.windows = FakeDot.popUp
                    talk.dot.content.append(Shape.button(9000, question, size: CGSize(width: 340, height: 60)))
                }
                await talk.look()
                await talk.look(5)
                talk.dot.windows = []
                talk.dot.content.removeAll { $0.id == 9000 }
                await talk.look(16)
                XCTAssertEqual(talk.store.texts.filter { $0 == question }.count, 1, name)
                XCTAssertEqual(talk.store.texts.count, 4, name)
                XCTAssertTrue(talk.unread.contains(question), name)
                XCTAssertNotNil(talk.store.readings.last?.messages, name)
                // It is no reply to "two", so nothing may follow yet.
                XCTAssertTrue(talk.isWaiting, name)
                talk.dot.itemLabel = "Dot"
                await talk.look(2)
                talk.draw(rows + ["Good, finished."], from: 400, unread: true)
                await talk.look(3)
                XCTAssertEqual(talk.store.texts.count, 5, name)
                XCTAssertEqual(talk.store.texts.last, "Good, finished.", name)
                XCTAssertEqual(talk.gate, .open, name)
            }
        }
    }

    /// While two rows have our words nothing is reported. What stood between them is not old because of that.
    func testCrossingMessageSurvivesAnOpenMatch() async {
        let talk = Talk()
        await talk.look()
        talk.draw(["old"], from: 100)
        await talk.look()
        _ = await talk.send("next")
        talk.draw(["old", "next", "Careful!", "next"], from: 100)
        await talk.look()
        XCTAssertFalse(talk.store.texts.contains("Careful!"))
        talk.draw(["old", "next", "Careful!", "next", "Done."], from: 100, unread: true)
        await talk.look()
        await talk.look()
        XCTAssertEqual(talk.store.texts.filter { $0 == "Careful!" }.count, 1)
        XCTAssertEqual(talk.store.texts.last, "Done.")
    }

    func testUnreadableFirstReplyIsTakenFromTheHistory() async {
        for rounds in [2, 3] {
            let talk = Talk()
            await talk.look()
            var history: [String] = []
            for round in 1...rounds {
                _ = await talk.send("Question \(round)")
                await talk.look(2)
                history += ["Question \(round)", "Answer \(round)."]
                if round == rounds { talk.draw(history, from: 400) }
                talk.dot.itemLabel = "Dot, 1 unread message"
                await talk.look(5)
                talk.dot.itemLabel = "Dot"
                await talk.look(5)
            }
            for round in 1...rounds {
                XCTAssertEqual(talk.store.texts.filter { $0 == "Answer \(round)." }.count, 1, "\(round) of \(rounds)")
                XCTAssertEqual(talk.store.texts.filter { $0 == "Question \(round)" }.count, 1, "\(round) of \(rounds)")
            }
        }
    }

    /// The earlier part of a reply turns up late, between rows that are stored already.
    func testLateFirstPartOfAReplyIsStoredOnce() async {
        let talk = Talk()
        await talk.look()
        _ = await talk.send("ok")
        await talk.look(2)
        talk.draw(["Part two."], from: 402, unread: true)
        await talk.look(3)
        talk.dot.content = []
        talk.dot.itemLabel = "Dot"
        await talk.look(20)
        _ = await talk.send("ok")
        await talk.look()
        talk.draw(["ok", "Part one.", "Part two.", "ok"], from: 500)
        await talk.look()
        await talk.look()
        XCTAssertEqual(talk.store.texts, ["ok", "Part one.", "Part two.", "ok"])
        XCTAssertTrue(talk.isWaiting)
        talk.draw(["ok", "Part one.", "Part two.", "ok", "Done."], from: 500, unread: true)
        await talk.look()
        XCTAssertEqual(talk.store.texts, ["ok", "Part one.", "Part two.", "ok", "Done."])
        XCTAssertEqual(talk.gate, .open)
    }

    func testRestartedHelperBringsNothingTwice() async {
        let talk = Talk()
        await talk.firstRound()
        _ = await talk.send("two")
        talk.dot.pids = []
        talk.dot.content = []
        await talk.look()
        talk.dot.pids = [8]
        await talk.look(30)
        talk.draw(["very old", "one", "I am looking.", "two", "Answer two.", "Anything else?"], from: 100)
        await talk.look()
        XCTAssertEqual(talk.store.texts, ["one", "I am looking.", "two", "Answer two.", "Anything else?"])
    }

    func testReplyAboveWhatTheUserTypedInTheDot() async {
        for typed in ["something else", "one"] {
            let talk = Talk()
            await talk.firstRound()
            talk.dot.content = []
            await talk.look(30)
            talk.draw(["one", "I am looking.", "Addendum.", typed, "Answer three."], from: 600)
            await talk.look(5)
            XCTAssertEqual(talk.store.texts, ["one", "I am looking.", "Addendum.", typed, "Answer three."])
        }
    }

    /// Rows from before YourTurnBar was started are no news, also if they have words that we know.
    func testOldHistoryAboveOurMessageIsNotStored() async {
        for old in [["very old", "even older?"], ["one", "Long ago."], ["next", "I am looking.", "Old?"]] {
            let talk = Talk()
            await talk.firstRound()
            talk.dot.content = []
            await talk.look(60)
            _ = await talk.send("next")
            await talk.look()
            let now = ["one", "I am looking.", "next"]
            talk.draw(old + now, from: 700)
            await talk.look()
            XCTAssertEqual(talk.store.texts, now, "\(old)")
            talk.draw(old + now + ["Done."], from: 700, unread: true)
            await talk.look()
            talk.draw(old + now + ["Done."], from: 800)
            await talk.look(20)
            XCTAssertEqual(talk.store.texts, now + ["Done."], "\(old)")
        }
    }

    /// The Dot answers in the same few words again and again, always with a pop-up. Its row is drawn before
    /// it, with it, soon after, or only when the pop-up is gone. All rows can be drawn anew.
    func testRandomRepeatedReplies() async {
        for seed in 0..<150 as Range<UInt64> {
            var state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 12345
            func pick(_ count: Int) -> Int {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                return Int((state >> 20) % UInt64(count))
            }
            let talk = Talk()
            var said: [(text: String, isTheirs: Bool)] = [("ok", true)], base: UInt64 = 1000, log: [String] = []
            func draw(_ count: Int, popUp: String? = nil) {
                let from = max(0, count - 5)
                talk.dot.content = said[from..<count].enumerated().map { index, message in
                    let id = base + UInt64(from + index) * 10, top = CGFloat((from + index) * 60)
                    return message.isTheirs ? Real.dot(id, message.text, top) : Real.user(id, message.text, top)
                }
                if let popUp { talk.dot.content += Real.popUp(9000, popUp, shown: popUp) }
                talk.dot.windows = popUp == nil ? [] : FakeDot.popUp
            }
            draw(1)
            await talk.look()
            for round in 0..<6 {
                talk.dot.itemLabel = "Dot"
                let words = pick(3) == 0 ? "next" : "question \(round)"
                let outcome = await talk.send(words)
                XCTAssertEqual(outcome, .sent, "seed \(seed) \(log)")
                said.append((words, false))
                if pick(4) == 0 { base += 1000 }
                draw(said.count)
                await talk.look()
                let reply = ["ok", "yes", "good"][pick(3)], when = pick(4)
                said.append((reply, true))
                log.append("\(words) > \(reply) \(when)")
                if when == 0 {
                    draw(said.count)
                    await talk.look()
                }
                talk.dot.itemLabel = "Dot, unread messages"
                draw(said.count - (when < 2 ? 0 : 1), popUp: reply)
                await talk.look(0.5)
                if when < 3 { draw(said.count, popUp: reply) }
                await talk.look(3)
                await talk.look(3)
                talk.dot.itemLabel = "Dot, 1 unread message"
                if pick(4) == 0 { base += 1000 }
                draw(said.count)
                await talk.look(10)
                await talk.look(3)
            }
            XCTAssertEqual(talk.store.texts, said.map(\.text), "seed \(seed) \(log)")
            XCTAssertEqual(talk.store.arrivals, 6, "seed \(seed) \(log)")
            if testRun?.hasSucceeded == false { return }
        }
    }

    /// Older "ok" on the page, and the pop-up says "ok" before the row of the new one is there.
    func testRepeatedReplyBeforeItsRowDoesNotRepeatTheQuestion() async {
        let talk = Talk()
        let old = [Real.user(100, "one", 0), Real.dot(102, "ok", 60)], question = Real.user(110, "question 7", 120)
        talk.dot.content = old
        await talk.look()
        _ = await talk.send("question 7")
        talk.dot.content = old + [question]
        await talk.look()
        talk.dot.windows = FakeDot.popUp
        talk.dot.itemLabel = "Dot, unread messages"
        talk.dot.content = old + [question] + Real.popUp(9000, "ok", shown: "ok")
        for _ in 0..<4 { await talk.look() }
        talk.dot.windows = []
        talk.dot.content = old + [question, Real.dot(112, "ok", 180)]
        await talk.look()
        XCTAssertEqual(talk.store.texts, ["one", "ok", "question 7", "ok"])
        XCTAssertEqual(talk.store.arrivals, 1)
    }

    /// Invented conversations: rows are drawn late, drawn anew, vanish, and messages cross.
    func testRandomConversations() async {
        struct Numbers: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        for seed in 0..<150 as Range<UInt64> {
            var numbers = Numbers(state: seed)
            let talk = Talk()
            if seed % 3 == 0 { talk.theirs = { $0 == "Old." || $0.hasPrefix("Answer") || $0.hasPrefix("Addendum") } }
            var said = seed % 2 == 0 ? [] : ["next", "Old."]
            var replies: [String] = [], log: [String] = []
            // `late`: said since the last look at the page. All of that is drawn, below one older row.
            // Not in every fifth talk: there parts are never on the page, or turn up late.
            let isShort = seed % 5 == 4
            var base: UInt64 = 1000, shown = 2, late = 2
            func draw(anew: Bool, unread: Bool) {
                if anew {
                    base += 100
                    shown = Int.random(in: isShort ? 1...6 : 2...8, using: &numbers)
                }
                if !isShort { shown = max(shown, late + 1) }
                late = 0
                let part = Array(said.suffix(shown))
                talk.draw(part, from: base + UInt64(said.count - part.count), unread: unread)
                log.append("\(part)")
            }
            if Bool.random(using: &numbers) { draw(anew: true, unread: false) }
            await talk.look()
            for round in 0..<6 {
                let words = ["next", "ok", "new \(round)"].randomElement(using: &numbers)!
                talk.dot.itemLabel = "Dot"
                let outcome = await talk.send(words)
                XCTAssertEqual(outcome, .sent, "seed \(seed) \(log)")
                log.append("sent \(words)")
                // Only if the conversation is on the page can anybody tell that something crossed.
                if !talk.dot.content.isEmpty, Int.random(in: 0..<4, using: &numbers) == 0 {
                    replies.append("Addendum \(round).")
                    said.append(replies.last!)
                    shown += 1
                    late += 1
                }
                said.append(words)
                shown += 1
                late += 1
                await talk.look()
                if Bool.random(using: &numbers) {
                    draw(anew: false, unread: false)
                    await talk.look()
                }
                if !talk.isWaiting { return XCTFail("open too early, seed \(seed) \(log)") }
                for part in 0..<Int.random(in: 1...2, using: &numbers) {
                    replies.append("Answer \(round).\(part)")
                    said.append(replies.last!)
                    shown += 1
                    late += 1
                }
                draw(anew: Int.random(in: 0..<3, using: &numbers) == 0, unread: true)
                await talk.look(2)
                await talk.look(2)
                if Int.random(in: 0..<3, using: &numbers) == 0 {
                    talk.dot.content = []
                    talk.dot.itemLabel = "Dot"
                    log.append("empty")
                    await talk.look(20)
                }
            }
            let stored = talk.store.archive.items.filter { $0.author != .user }.map(\.text).filter { $0 != "Old." && $0 != "next" }
            if Set(stored).count != stored.count { return XCTFail("twice, seed \(seed) \(stored) \(log)") }
            if isShort { continue }
            if stored != replies.filter(stored.contains) { return XCTFail("order, seed \(seed) \(stored) \(log)") }
            if stored.count != replies.count { return XCTFail("lost, seed \(seed) \(Set(replies).subtracting(stored)) \(log)") }
        }
    }

    // MARK: Cards

    private func press(_ labels: [String] = ["Approve and Run", "Reject"]) async -> ActionOutcome {
        dot.showCard(labels)
        guard let card = await read().cards?.first else { return .notDone(AgentFailure(.cardGone)) }
        return await agent.answer(CardAnswer(card: card, optionID: "0", gesture: dot.gesture))
    }

    func testOldRowAboveTheCardProvesNoPress() async {
        dot.onPress = { dot, _ in dot.after(2) { $0.content.insert(Shape.row(150, "old line", row: 140), at: 0) } }
        let outcome = await press()
        guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
    }

    func testRowSeenEarlierProvesNoPress() async {
        dot.content = [Shape.row(300, "already there")]
        _ = await read()
        dot.onPress = { dot, _ in dot.after(2) { $0.content.append(Shape.row(300, "already there", row: 190)) } }
        let outcome = await press()
        guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
    }

    func testGateOpensAfterACardWhoseReplyWasTheProof() async {
        dot.onPress = { dot, button in
            dot.after(5) {
                $0.mark(button); $0.content.append(Shape.row(500, "good", row: 190))
            }
        }
        let outcome = await press()
        XCTAssertEqual(outcome, .done)
        let reading = await read()
        XCTAssertEqual(reading.sendGate, .open)
    }

    func testPressOnAnElementThatDiedMeanwhileIsUncertain() async {
        dot.pressCode = AXCode(rawValue: -25202)
        var outcome = await press()
        guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
        dot.pressCode = AXCode(rawValue: -25206)
        outcome = await press()
        guard case .notDone = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(dot.pressed.count, 2)
    }

    // MARK: Warm-up and pace

    func testNoFlashWhileAnotherAppRecords() async {
        dot.isWarm = false
        dot.sound.anyoneRecords = true
        let message = OutgoingMessage(text: "x")
        let outcome = await agent.send(message, permission: .briefFlash(dot.gesture))
        XCTAssertEqual(outcome, .notSent(AgentFailure(.audioInUse)))
        let prepared = await agent.prepare(.user(dot.gesture))
        XCTAssertEqual(prepared, .failed(AgentFailure(.audioInUse)))
        XCTAssertEqual(dot.flashes.count, 0)
    }

    func testSlowerPaceMovesTheDeadline() async {
        _ = await read()
        dot.clock += 5
        await agent.setPace(.resting)
        // The next look is 30 s away.
        let reading = await latest()
        XCTAssertGreaterThan(reading.nextReadingBy, dot.date().addingTimeInterval(35))
        dot.pids = []
        _ = await read()
        await agent.setPace(.background)
        await agent.setPace(.resting)
        let unreadable = await latest()
        XCTAssertGreaterThan(unreadable.nextReadingBy, dot.date().addingTimeInterval(35))
    }
}

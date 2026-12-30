import AgentCore
import AXKit
import XCTest
@testable import DotAgent

/// Structure of the real Dot, as measured in the app: all messages and
/// buttons share one row, only the place tells what belongs together. The texts are invented.
enum Real {
    static let list: UInt64 = 75
    static func place(
        _ role: String, _ id: UInt64, label: String = "", text: String = "", _ width: CGFloat, _ height: CGFloat,
        _ top: CGFloat, row: UInt64? = list, in bubble: UInt64? = nil
    ) -> DotElement {
        DotElement(
            id: id, node: AXNode(role, label: label, text: text, size: CGSize(width: width, height: height)),
            row: row, bubble: bubble, top: top)
    }
    static func user(_ id: UInt64, _ text: String, _ top: CGFloat) -> DotElement {
        place("AXTextArea", id, label: "You: " + text, text: text, 316, 40, top)
    }
    static func dot(_ id: UInt64, _ text: String, _ top: CGFloat, in bubble: UInt64? = nil) -> DotElement {
        place("AXTextArea", id, text: text, 220, 40, top, in: bubble ?? id - 1)
    }
    static func option(_ id: UInt64, _ label: String, _ top: CGFloat, in bubble: UInt64? = nil) -> DotElement {
        place("AXButton", id, label: label, 240, 32, top, in: bubble)
    }
    static func chosen(_ id: UInt64, _ label: String, _ top: CGFloat, in bubble: UInt64? = nil) -> DotElement {
        place("AXStaticText", id, text: label, 240, 32, top, in: bubble)
    }
    static func group(_ id: UInt64, _ top: CGFloat, _ height: CGFloat) -> DotElement {
        place("AXGroup", id, label: "Robin", 272, height, top, row: nil)
    }
    /// A code block, 28 points below its text: language, a small button for copying, and the code.
    static func code(_ id: UInt64, _ text: String, _ top: CGFloat, height: CGFloat = 15, in bubble: UInt64) -> [DotElement] {
        [
            place("AXStaticText", id, text: "swift", 56, 15, top, in: bubble),
            place("AXButton", id + 1, label: "Copy", 20, 20, top - 2, in: bubble),
            place("AXStaticText", id + 2, text: text, 67, height, top + 28, in: bubble),
        ]
    }
    static func popUp(_ id: UInt64, _ label: String, shown: String) -> [DotElement] {
        [place("AXButton", id, label: label, 340, 60, 43, row: 45), place("AXStaticText", id + 1, text: shown, 87, 17, 55, row: 45)]
    }
    /// V_dot_14: an answered request at the top, a new one with the same buttons and the same words below.
    static func twoRequests(_ first: String, _ second: String, isFirstMarked: Bool = true) -> [DotElement] {
        [user(105, "do that", -1039), group(108, -907, 142), dot(109, first, -899, in: 108)]
            + (isFirstMarked ? [chosen(110, "Approve and Run", -849, in: 108)] : [])
            + [
                option(111, "Reject", -813, in: 108), option(112, "Approve and Run", -849, in: 108), dot(116, "finished", -753),
                user(143, "once more", -213), group(146, -81, 142), dot(147, second, -73, in: 146),
                option(148, "Approve and Run", -23, in: 146), option(149, "Reject", 13, in: 146),
            ]
    }
}

final class DotRealShapeTests: TimedTestCase {
    private var dot = FakeDot()
    private lazy var agent = DotAgent(driver: dot)
    private let link = "[test link](https://example.com/a)"

    private func latest() async -> AgentReading {
        for await reading in agent.readings() { return reading }
        fatalError("no reading")
    }
    private func read() async -> AgentReading {
        await agent.refresh()
        return await latest()
    }
    /// What a new YourTurnBar stores from a stream of readings.
    private func stored(_ stream: AsyncStream<AgentReading>, _ archive: AgentArchive = AgentArchive()) async -> (
        archive: AgentArchive, unread: [VendorUnread]
    ) {
        let last = await latest()
        var archive = archive, unread: [VendorUnread] = []
        for await reading in stream {
            if let window = reading.messages { archive.merge(window, now: reading.capturedAt) }
            unread.append(reading.vendorUnread)
            if reading == last { break }
        }
        return (archive, unread)
    }

    // MARK: Cards

    func testNewRequestBelowAnAnsweredOne() throws {
        let cards = Shape.page(Shape.controls() + Real.twoRequests("File a?", "File b?")).cards
        XCTAssertEqual(cards.map(\.card.body), ["File b?"])
        let card = try XCTUnwrap(cards.first)
        XCTAssertEqual(card.card.options.map(\.label), ["Approve and Run", "Reject"])
        XCTAssertEqual(card.card.options.map(\.isEnabled), [true, true])
        XCTAssertEqual(card.buttons["0"]?.id, 148)
        XCTAssertEqual(card.buttons["1"]?.id, 149)
    }

    func testTwoOpenRequestsKeepTheirButtons() {
        let cards = Shape.page(Shape.controls() + Real.twoRequests("File a?", "File a?", isFirstMarked: false)).cards
        XCTAssertEqual(cards.count, 2)
        XCTAssertTrue(cards.allSatisfy { $0.card.options.allSatisfy(\.isEnabled) })
        XCTAssertEqual(cards.map { $0.buttons["1"]?.id }, [111, 149])
        XCTAssertNotEqual(cards[0].card.id, cards[1].card.id)
    }

    /// Panel closed, and a row of another part of the transcript is there: no common corner.
    func testOpenRequestStaysBesideAnAnsweredOne() {
        var other = Real.user(50, "ancient", 20)
        other.row = 69
        let cards = Shape.page(Shape.controls() + [other] + Real.twoRequests("File a?", "File a?")).cards
        XCTAssertEqual(cards.map { $0.buttons["0"]?.id }, [148])
        // Without groups nobody can tell. Then the open one must not vanish either.
        var loose = Real.twoRequests("File a?", "File b?")
        for index in loose.indices { loose[index].bubble = nil }
        XCTAssertTrue(Shape.page(Shape.controls() + [other] + loose).cards.contains { $0.buttons.values.contains { $0.id == 148 } })
    }

    func testAnsweredRequestAtTheSameHeightInAnotherPart() {
        let answered = Real.twoRequests("File a?", "File b?").filter { [108, 109, 110, 111, 112].contains($0.id) }.map {
            old -> DotElement in
            var element = old
            element.row = 69
            element.top! += 826
            return element
        }
        let open = Real.twoRequests("File a?", "File b?").filter { [146, 147, 148, 149].contains($0.id) }
        XCTAssertEqual(answered.first { $0.id == 112 }?.top, open.first { $0.id == 148 }?.top)
        XCTAssertEqual(Shape.page(Shape.controls() + answered + open).cards.map(\.card.body), ["File b?"])
    }

    /// Seen in the real app: the buttons of the second request were there and its text was not. Its text came
    /// when the panel was opened, and stayed.
    func testRequestWhoseTextIsNotDrawnYet() async throws {
        let all = Real.twoRequests("File a?", "File b?")
        dot.content = all.filter { $0.id != 147 }
        var reading = await read()
        var card = try XCTUnwrap(reading.cards?.first)
        XCTAssertEqual(reading.cards?.count, 1)
        // Not the text of the message above.
        XCTAssertEqual(card.body, "")
        XCTAssertEqual(card.options.map(\.isEnabled), [false, true])
        XCTAssertEqual(reading.sendGate, .locked(.needsWarmUp))
        dot.onFlash = { dot, plan in
            XCTAssertFalse(plan.isEnough(nil, dot.itemLabel))
            dot.content = all
            return DotFlashResult(opened: true, messages: Shape.scan(Shape.controls() + all))
        }
        guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("not ready") }
        reading = await latest()
        card = try XCTUnwrap(reading.cards?.first)
        XCTAssertEqual(card.body, "File b?")
        XCTAssertEqual(card.options.map(\.isEnabled), [true, true])
        XCTAssertEqual(reading.sendGate, .open)
    }

    /// The Dot can draw the request anew under another id every time.
    func testTextThatNeverComesIsNotTriedForever() async {
        func content(_ id: UInt64) -> [DotElement] { Shape.request(id, nil, ["Approve and Run", "Reject"]) }
        dot.content = content(200)
        _ = await read()
        var id: UInt64 = 200
        dot.onFlash = { dot, _ in
            id += 10
            dot.content = content(id)
            return DotFlashResult(opened: true)
        }
        for _ in 0..<5 { _ = await agent.prepare(.user(dot.gesture)) }
        XCTAssertEqual(dot.flashes.count, 2)
        let reading = await latest()
        XCTAssertEqual(reading.sendGate, .open)
        XCTAssertEqual(reading.cards?.first?.options.map(\.isEnabled), [false, true])
    }

    func testMissingPartOfTheTextCannotBeApproved() {
        func enabled(_ texts: [DotElement]) -> [Bool]? {
            Shape.page(
                Shape.controls() + [Real.group(108, 0, 242)] + texts + [
                    Real.option(112, "Approve and Run", 150, in: 108), Real.option(111, "Reject", 186, in: 108),
                ]
            )
            .cards.first?.card.options.map(\.isEnabled)
        }
        XCTAssertEqual(
            enabled([Real.dot(109, "May I", 8, in: 108), Real.dot(110, "rm a", 54, in: 108), Real.dot(113, "run it?", 100, in: 108)]),
            [true, true])
        XCTAssertEqual(enabled([Real.dot(109, "May I", 8, in: 108), Real.dot(113, "run it?", 100, in: 108)]), [false, true])
        XCTAssertEqual(enabled([Real.dot(113, "run it?", 100, in: 108)]), [false, true])
        XCTAssertEqual(enabled([Real.dot(109, "May I", 8, in: 108)]), [false, true])
    }

    func testAnsweredElsewhereIsNotOffered() {
        // V_dot_22: B was chosen. Its button stays enabled.
        let choice = [
            Real.group(92, 209, 162), Real.dot(93, "Which one?", 217), Real.option(94, "A", 267, in: 92), Real.option(96, "B", 303, in: 92),
        ]
        XCTAssertEqual(Shape.page(Shape.controls() + choice).cards.count, 1)
        XCTAssertEqual(Shape.page(Shape.controls() + choice + [Real.chosen(95, "B", 303, in: 92)]).cards, [])
        // The same word somewhere else is no answer.
        XCTAssertEqual(Shape.page(Shape.controls() + choice + [Real.chosen(95, "B", 700, in: 92)]).cards.count, 1)
    }

    func testMarkThatIsGoneForAMoment() async {
        dot.content = Real.twoRequests("File a?", "File b?")
        var reading = await read()
        XCTAssertEqual(reading.cards?.count, 1)
        dot.content = Real.twoRequests("File a?", "File b?", isFirstMarked: false)
        reading = await read()
        XCTAssertEqual(reading.cards?.map(\.body), ["File b?"])
        // An incomplete look says nothing about a mark.
        dot.isComplete = false
        dot.clock += 6
        _ = await read()
        dot.isComplete = true
        dot.content = Real.twoRequests("File a?", "File b?")
        _ = await read()
        dot.isComplete = false
        dot.content = Real.twoRequests("File a?", "File b?", isFirstMarked: false)
        _ = await read()
        dot.isComplete = true
        dot.clock += 6
        reading = await read()
        XCTAssertEqual(reading.cards?.map(\.body), ["File b?"])
        // Gone for longer: a request must not disappear for ever. But it was answered, so nobody may
        // agree to it again, also with another text.
        dot.clock += 6
        for text in ["File a?", "File a, really?"] {
            dot.content = Real.twoRequests(text, "File b?", isFirstMarked: false)
            reading = await read()
            XCTAssertEqual(reading.cards?.map(\.body), [text, "File b?"])
            XCTAssertEqual(reading.cards?.first?.options.map(\.isEnabled), [false, true])
            XCTAssertEqual(reading.cards?.last?.options.map(\.isEnabled), [true, true])
        }
    }

    /// The Dot can end its group anywhere, not only after code.
    private func plainSplit() -> [DotElement] {
        [
            Real.user(371, "do that", 40), Real.group(375, 90, 56), Real.dot(376, "I will delete everything.", 98, in: 375),
            Real.group(381, 151, 142), Real.dot(382, "Run it?", 159, in: 381),
            Real.option(383, "Approve and Run", 209, in: 381), Real.option(384, "Reject", 245, in: 381),
        ]
    }
    func testAllGroupsAboveBelongToTheRequest() {
        func card(_ change: (inout [DotElement]) -> Void = { _ in }) -> ActionCard? {
            var parts = plainSplit()
            change(&parts)
            return Shape.page(Shape.controls() + parts).cards.first?.card
        }
        XCTAssertEqual(card()?.body, "I will delete everything.\nRun it?")
        XCTAssertEqual(card()?.options.map(\.isEnabled), [true, true])
        // Three groups, and the one in the middle is not drawn.
        let first = [Real.group(372, 29, 56), Real.dot(373, "One moment.", 37, in: 372)]
        XCTAssertEqual(card { $0 = Array(first + $0.dropFirst()) }?.body, "One moment.\nI will delete everything.\nRun it?")
        XCTAssertEqual(card { $0 = Array(first + $0.dropFirst()) }?.options.map(\.isEnabled), [true, true])
        XCTAssertEqual(card { $0 = Array(first + $0.dropFirst(3)) }?.options.map(\.isEnabled), [false, true])
        // Known to be there, but without any text.
        XCTAssertEqual(
            card { parts in
                parts.remove(at: 2)
                parts[1].row = Real.list
            }?.options.map(\.isEnabled), [false, true])
        // A message whose author nobody knows.
        XCTAssertEqual(card { $0[2].bubble = nil }?.options.map(\.isEnabled), [false, true])
        // Some text that is neither code nor an answer.
        XCTAssertEqual(
            card { $0.append(Real.place("AXStaticText", 390, text: "sudo", 40, 15, 200, in: 381)) }?.options.map(\.isEnabled),
            [false, true])
        XCTAssertEqual(
            card { $0.append(Real.place("AXStaticText", 390, text: "sudo", 40, 15, 120, in: 375)) }?.options.map(\.isEnabled),
            [false, true])
    }

    /// The upper group is not drawn and nothing in the tree shows it, but the pop-up had the whole text.
    func testPopUpShowsThatTheRequestHasMoreText() async {
        let all = plainSplit(), cut = all.filter { ![375, 376].contains($0.id) }
        _ = await read()
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        dot.content = cut + Real.popUp(133, "I will **delete** everything.\n\nRun it?", shown: "x")
        var reading = await read()
        XCTAssertEqual(reading.cards?.first?.options.map(\.isEnabled), [false, true])
        dot.clock += 3
        reading = await read()
        XCTAssertEqual(reading.cards?.first?.options.map(\.isEnabled), [false, true])
        dot.hidePopUp()
        dot.content = cut
        dot.clock += 100
        reading = await read()
        XCTAssertEqual(reading.cards?.first?.options.map(\.isEnabled), [false, true])
        dot.content = all
        reading = await read()
        XCTAssertEqual(reading.cards?.first?.body, "I will delete everything.\nRun it?")
        XCTAssertEqual(reading.cards?.first?.options.map(\.isEnabled), [true, true])
    }

    func testPressHitsTheButtonOfTheShownCard() async throws {
        dot.content = Real.twoRequests("File a?", "File b?")
        var hit: UInt64?
        dot.onPress = { dot, element in
            hit = element.id
            dot.content.append(Shape.row(400, ""))
            dot.content.append(DotElement(id: 401, node: AXNode("AXBusyIndicator", label: "Reject, Sending")))
        }
        let reading = await read()
        let card = try XCTUnwrap(reading.cards?.first)
        let deny = try XCTUnwrap(card.options.first { $0.role == .deny })
        let outcome = await agent.answer(CardAnswer(card: card, optionID: deny.id, gesture: dot.gesture))
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(hit, 149)
    }

    // MARK: Pop-up

    func testReplyWithALinkIsStoredOnce() async {
        let stream = agent.readings()
        _ = await read()
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        dot.content = [Real.user(137, "gib mir \(link)", -350)] + Real.popUp(133, link, shown: "test link")
        _ = await read()
        dot.clock += 0.5
        dot.content.append(Real.dot(138, "test link", -67))
        _ = await read()
        dot.clock += 3
        _ = await read()
        dot.hidePopUp()
        dot.content.removeAll { [133, 134].contains($0.id) }
        _ = await read()
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.map(\.text), ["gib mir \(link)", "test link"])
        XCTAssertEqual(result.archive.items.map(\.author), [.user, .agent])
    }

    func testOtherReplyIsNotTakenForAnOldRow() {
        let page = Shape.page(Shape.controls() + [Real.dot(100, "test link", -67)] + Real.popUp(133, "No \(link)", shown: "No test link"))
        XCTAssertEqual(page.popUpOnly, ["No test link"])
    }

    /// Two replies stand in one pop-up, one line each, with a message of the user between their rows.
    func testSecondReplyInTheSamePopUp() async {
        let stream = agent.readings()
        _ = await read()
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        dot.content = [Real.user(137, "one", -350), Real.dot(138, "test link", -67)] + Real.popUp(133, link, shown: "test link")
        _ = await read()
        dot.clock += 5
        dot.content =
            [Real.user(137, "one", -350), Real.dot(138, "test link", -67), Real.user(139, "two", -27), Real.dot(142, "good", 33)]
            + Real.popUp(133, "\(link)\ngood", shown: "test link")
        let reading = await read()
        XCTAssertEqual(reading.messages?.messages.map(\.author), [.user, .agent, .user, .agent])
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.map(\.text), ["one", "test link", "two", "good"])
    }

    func testSecondReplyInTheSamePopUpWhoseRowComesLate() async {
        let stream = agent.readings()
        _ = await read()
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        let first = [Real.user(137, "one", -350), Real.dot(138, "test link", -67)]
        dot.content = first + Real.popUp(133, link, shown: "test link")
        _ = await read()
        dot.clock += 5
        dot.content = first + Real.popUp(133, "\(link)\n**good** so", shown: "test link")
        _ = await read()
        dot.clock += 2
        _ = await read()
        dot.clock += 2
        dot.content.append(Real.dot(142, "good so", 33))
        _ = await read()
        _ = await read()
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.map(\.text), ["one", "test link", "good so"])
    }

    /// The row shows other letters than the Markdown, and comes early or late.
    func testReplyWithACodeBlockOrAPictureIsStoredOnce() async {
        let replies = [
            ("So geht es:\n```swift\nlet a = 1\n```", "So geht es:\nlet a = 1"),
            ("Here is the picture ![Cat](https://example.com/k.png)", "Here is the picture"), ("one<br>two", "one\ntwo"),
            ("Look `x`\n\n~~~\na\n~~~", "Look x\na"),
        ]
        for (raw, shown) in replies {
            for isLate in [false, true] {
                let dot = FakeDot(), agent = DotAgent(driver: dot), stream = agent.readings()
                let row = Real.dot(138, shown, -67)
                await agent.refresh()
                dot.windows = FakeDot.popUp
                dot.itemLabel = "Dot, unread messages"
                dot.content = [Real.user(137, "question", -350)] + (isLate ? [] : [row]) + Real.popUp(133, raw, shown: "x")
                await agent.refresh()
                for _ in 0..<3 {
                    dot.clock += 1
                    await agent.refresh()
                }
                if isLate { dot.content.append(row) }
                await agent.refresh()
                dot.hidePopUp()
                dot.content = [Real.user(137, "question", -350), Real.dot(238, shown, -67)]
                await agent.refresh()
                var last: AgentReading?
                for await reading in agent.readings() { last = reading; break }
                var archive = AgentArchive()
                for await reading in stream {
                    if let window = reading.messages { archive.merge(window, now: reading.capturedAt) }
                    if reading == last { break }
                }
                XCTAssertEqual(archive.items.count, 2, "\(raw) late \(isLate) \(archive.items.map(\.text))")
            }
        }
    }

    /// Seen in the real app: the code stands beside the text area, not in it.
    func testCodeBlockBelongsToItsMessage() async throws {
        let raw = "Code:\n\n```swift\nlet a = 1\n```", shown = "Code:\nlet a = 1"
        let reply = [Real.dot(138, "Code:", 100, in: 137)] + Real.code(139, "let a = 1", 168, in: 137)
        XCTAssertEqual(Shape.page(reply).rows, [shown])
        // Text after the code, and code without any text.
        XCTAssertEqual(Shape.page(reply + [Real.dot(145, "Gut?", 224, in: 137)]).rows, [shown + "\nGut?"])
        XCTAssertEqual(Shape.page(Array(reply.dropFirst())).rows, ["let a = 1"])
        XCTAssertEqual(Shape.page(Array(reply.dropFirst())).messageRows.map(DotPage.author), [.agent])

        // Half of it is no message.
        XCTAssertEqual(Shape.page(Array(reply.dropLast())).rows, [])

        let stream = agent.readings()
        _ = await read()
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        dot.content = [Real.user(136, "question", 20)] + reply.dropLast() + Real.popUp(133, raw, shown: "x")
        _ = await read()
        dot.content = [Real.user(136, "question", 20)] + reply + Real.popUp(133, raw, shown: "x")
        for _ in 0..<3 {
            _ = await read()
            dot.clock += 1
        }
        dot.hidePopUp()
        dot.content = [Real.user(136, "question", 20)] + reply
        _ = await read()
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.map(\.text), ["question", shown])
    }

    /// The command of a request can stand in such a block. Without it nobody may approve.
    func testCommandInACodeBlockIsPartOfTheRequest() throws {
        let code = Real.code(202, "rm a.txt", 158, in: 200)
        func card(_ parts: [DotElement]) throws -> ActionCard {
            try XCTUnwrap(
                Shape.page(
                    [Real.group(200, 82, 250), Real.dot(201, "Run it?", 90, in: 200)] + parts
                        + [Real.option(210, "Approve and Run", 224, in: 200), Real.option(211, "Reject", 260, in: 200)]
                ).cards.first
            ).card
        }
        XCTAssertEqual(try card(code).body, "Run it?\nrm a.txt")
        XCTAssertEqual(try card(code).options.map(\.isEnabled), [true, true])
        // The code is not drawn yet, with and without its frame.
        XCTAssertEqual(try card(Array(code.dropLast())).options.map(\.isEnabled), [false, true])
        XCTAssertEqual(try card([]).options.map(\.isEnabled), [false, true])
        // Some other text that we do not know.
        XCTAssertEqual(try card([code[2]]).options.map(\.isEnabled), [false, true])
    }

    /// Seen in the real app: the Dot ends its group after a code block and goes on in the next one. The numbers
    /// are measured, also the frames that reach down to the end of the reply.
    private func splitRequest(_ command: String = "cd ~\ntouch a.txt") -> [DotElement] {
        var code = Real.code(376, command, 232, height: 30, in: 375)
        code[2].node.size.width = 208
        return [Real.place("AXTextArea", 371, label: "You: do that", text: "do that", 315, 403, 47), Real.group(375, 216, 234)] + code
            + [
                Real.group(381, 308, 142), Real.dot(382, "Run it?", 316, in: 381),
                Real.option(383, "Approve and Run", 366, in: 381), Real.option(384, "Reject", 402, in: 381),
            ]
    }

    func testRequestBelowItsCommand() async throws {
        let all = Shape.controls() + splitRequest()
        let page = Shape.page(all)
        XCTAssertEqual(page.rows, ["do that", "cd ~\ntouch a.txt", "Run it?"])
        XCTAssertEqual(page.cards.map(\.card.body), ["cd ~\ntouch a.txt\nRun it?"])
        XCTAssertEqual(page.cards.first?.card.options.map(\.isEnabled), [true, true])
        func options(_ change: (inout [DotElement]) -> Void) -> [Bool]? {
            var parts = all
            change(&parts)
            return Shape.page(parts).cards.first?.card.options.map(\.isEnabled)
        }
        // The code is missing, or its place, or the group's.
        XCTAssertEqual(options { $0.removeAll { $0.id == 378 } }, [false, true])
        XCTAssertEqual(options { parts in parts.firstIndex { $0.id == 378 }.map { parts[$0].top = nil } }, [false, true])
        XCTAssertEqual(options { $0.removeAll { $0.id == 375 } }, [false, true])

        // The pop-up has it all in one label.
        let stream = agent.readings()
        _ = await read()
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        dot.content = splitRequest() + Real.popUp(133, "```bash\ncd ~\ntouch a.txt\n```\n\nRun it?", shown: "x")
        for _ in 0..<3 {
            _ = await read()
            dot.clock += 1
        }
        dot.hidePopUp()
        _ = await read()
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.map(\.text), ["do that", "cd ~\ntouch a.txt", "Run it?"])
    }

    /// Everything up to the request before.
    func testTextAboveTheLastCardIsNotPartOfTheRequest() {
        var parts = splitRequest()
        parts.append(contentsOf: [
            Real.group(391, 454, 40), Real.dot(392, "One more thing.", 462, in: 391), Real.group(395, 508, 142),
            Real.dot(396, "And this?", 516, in: 395), Real.option(397, "Approve and Run", 566, in: 395),
        ])
        XCTAssertEqual(Shape.page(parts).cards.map(\.card.body), ["cd ~\ntouch a.txt\nRun it?", "One more thing.\nAnd this?"])
    }

    /// Seen in the real app: its button has the size of an answer for a moment.
    func testPopUpThatShrinksAwayIsNoCard() {
        let popUp = Real.place("AXButton", 133, label: "finished", 240, 32, 43, row: 45)
        XCTAssertEqual(Shape.page(Shape.controls() + [popUp]).cards, [])
        XCTAssertEqual(Shape.page(Shape.controls() + Real.twoRequests("File a?", "File b?") + [popUp]).cards.map(\.card.body), ["File b?"])
    }

    // MARK: Buttons without a known meaning. No real sample exists, so their sizes are invented.

    private func odd(_ label: String = "Continue", _ width: CGFloat = 120, _ height: CGFloat = 28, enabled: Bool = true) -> DotElement {
        var button = Real.place("AXButton", 150, label: label, width, height, 0, in: 146)
        button.node.isEnabled = enabled
        return button
    }
    private func talk(_ extra: [DotElement]) -> [DotElement] {
        Shape.controls() + [Real.user(143, "ask me", -213), Real.group(146, -81, 142), Real.dot(147, "Shall I?", -73, in: 146)] + extra
    }

    func testOddButtonsOfAMessageAreLeftToTheDot() throws {
        for button in [odd(), odd("Continue", 330, 44), odd("", 120, 28)] {
            let page = Shape.page(talk([button]))
            XCTAssertEqual(page.cards, [])
            XCTAssertEqual(
                page.handOffs,
                [
                    ActionCard(
                        id: "dot-7-h146", kind: .handOff, title: "", body: button.node.label, options: [],
                        handOffFunction: .openVendor, staysAfterAnswer: false)
                ])
            XCTAssertEqual(page.messageRows.map(\.node.text), ["ask me", "Shall I?"])
            // The user went on.
            XCTAssertEqual(Shape.page(talk([button, Real.user(160, "never mind", 90)])).handOffs, [])
        }
        // One of the usual size next to it stays as it is.
        let both = Shape.page(talk([Real.option(148, "A", -23, in: 146), odd()]))
        XCTAssertEqual(both.cards.map { $0.card.options.map(\.label) }, [["A"]])
        XCTAssertEqual(both.handOffs.map(\.body), ["Continue"])
    }

    func testASingleButtonOutsideEveryMessageIsLeftToTheDot() {
        XCTAssertEqual(Shape.page(talk([Real.place("AXButton", 150, label: "Continue", 240, 32, 0)])).handOffs.map(\.body), ["Continue"])
        // The pop-up while it closes is a part of its own.
        XCTAssertEqual(Shape.page(talk([Real.place("AXButton", 133, label: "finished", 240, 32, 43, row: 45)])).handOffs, [])
    }

    func testToolsAttachmentsAndAnsweredRequestsAreNotLeftToTheDot() {
        let picture = Real.place("AXImage", 151, 24, 24, 2)
        for extra in [
            Real.code(150, "let a = 1", 0, in: 146), [odd(enabled: false)], [odd("", 0, 0)], [odd("notes.txt"), picture],
            [
                Real.option(150, "Approve and Run", 0, in: 146), Real.chosen(151, "Approve and Run", 0, in: 146),
                Real.place("AXButton", 152, label: "More", 120, 28, 40, in: 146),
            ],
            [Real.option(150, "A", 0, in: 146), Real.option(151, "B", 36, in: 146)],
        ] {
            XCTAssertEqual(Shape.page(talk(extra)).handOffs, [], "\(extra.map(\.node.label))")
        }
        XCTAssertEqual(Shape.page(Shape.controls() + Real.twoRequests("File a?", "File b?")).handOffs, [])
    }

    func testWhatIsLeftToTheDotIsReportedAndNeverPressed() async throws {
        dot.content = talk([odd()])
        let reading = await read()
        let card = try XCTUnwrap(reading.cards?.first)
        XCTAssertEqual(reading.cards?.count, 1)
        XCTAssertEqual(card.kind, .handOff)
        let outcome = await agent.answer(CardAnswer(card: card, optionID: "0", gesture: dot.gesture))
        guard case .notDone = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(dot.pressed, [])
    }

    // MARK: A dictation goes on. In the real app Escape ended it, and so did a press on the status item.

    func testThePanelStaysOpenWhileTheDotListens() {
        func close(shown: Bool = true, listens: Bool, writtenAfter: TimeInterval?, cancels: Bool = false, closes: Bool = true) -> (
            isClosed: Bool, tries: Int
        ) {
            let dot = FakeDot(), start = dot.clock
            var isShown = shown, tries = 0
            let isClosed = dot.closeAfterDictation(
                { isShown }, isListening: { listens }, isWritten: { writtenAfter.map { dot.clock - start >= $0 } ?? false },
                cancel: {
                    if cancels { isShown = false }
                    return cancels
                }
            ) {
                tries += 1
                if closes { isShown = false }
                return true
            }
            return (isClosed, tries)
        }
        XCTAssertTrue(close(listens: true, writtenAfter: 0) == (false, 0))
        // After "Stop" not before the text is there.
        XCTAssertTrue(close(listens: false, writtenAfter: 1.5) == (true, 1))
        XCTAssertTrue(close(listens: false, writtenAfter: nil) == (false, 0))
        XCTAssertTrue(close(shown: false, listens: true, writtenAfter: nil) == (true, 0))
        XCTAssertTrue(close(listens: false, writtenAfter: 0, cancels: true) == (true, 0))
        XCTAssertTrue(close(listens: false, writtenAfter: 0, closes: false) == (false, 1), "it is still there")
    }

    /// Seen in the real app: the switch worked once. Then the panel that we had left open counted as the user's, and "Stop"
    /// left it open.
    func testLiveFunctionsWorkInTheOpenPanel() async {
        func perform(_ id: VendorFunctionID, _ value: String?) async -> ActionOutcome {
            await agent.perform(
                FunctionRequest(VendorFunction(id: id, title: "", group: .dictation, isVerified: true), value: value, gesture: dot.gesture))
        }
        for isOurs in [true, false] {
            dot = FakeDot()
            agent = DotAgent(driver: dot)
            dot.sound = DotAudio(helperRecords: true, anyoneRecords: true)
            var outcome: ActionOutcome
            if isOurs {
                dot.canCloseWithoutKeys = false
                dot.onFlash = { dot, _ in
                    dot.windows = FakeDot.popUp
                    return DotFlashResult(opened: true, press: .success, isProven: true, closed: false)
                }
                outcome = await perform(.toggleLiveTranscription, "true")
                XCTAssertEqual(outcome, .uncertain(AgentFailure(.vendorWindowOnScreen, detail: "panel left open")))
                dot.canCloseWithoutKeys = true
            } else {
                dot.windows = FakeDot.popUp
            }
            let flashes = dot.flashes.count, recoveries = dot.recoveriesWithoutKeys
            dot.onOpenPress = { _, _ in DotFlashResult(opened: true, press: .success, isProven: true, closed: false) }
            for value in ["false", "true", "false"] {
                outcome = await perform(.toggleLiveTranscription, value)
                XCTAssertEqual(outcome, .done)
            }
            XCTAssertFalse(dot.windows.isEmpty, "closing would end the dictation")
            XCTAssertEqual(dot.recoveriesWithoutKeys, recoveries)
            dot.onOpenPress = { dot, _ in
                dot.sound = DotAudio()
                return DotFlashResult(opened: true, press: .success, closed: false)
            }
            outcome = await perform(.stopVendorDictation, nil)
            XCTAssertEqual(outcome, .done)
            XCTAssertEqual(dot.windows.isEmpty, isOurs, "the user's own panel stays")
            XCTAssertEqual(
                dot.openPresses.map(\.button),
                ["Hide live transcription", "Show live transcription", "Hide live transcription", "Stop dictation"])
            XCTAssertEqual(dot.flashes.count, flashes, "it is open already")
        }
    }

    func testCallFunctionsWorkInTheOpenPanel() async {
        dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true)
        dot.itemLabel = "Dot, voice call"
        dot.windows = FakeDot.popUp
        func perform(_ id: VendorFunctionID, _ value: String? = nil) async -> ActionOutcome {
            await agent.perform(
                FunctionRequest(VendorFunction(id: id, title: "", group: .call, isVerified: true), value: value, gesture: dot.gesture))
        }
        dot.onOpenPress = { dot, plan in
            if plan.button == "End call" { dot.sound = DotAudio(); dot.itemLabel = "Dot" }
            return DotFlashResult(opened: true, press: .success, isProven: plan.proof != nil, closed: false)
        }
        for (id, value) in [(.toggleMute, "true"), (.toggleCallTranscript, "true"), (.endCall, nil)] as [(VendorFunctionID, String?)] {
            let outcome = await perform(id, value)
            XCTAssertEqual(outcome, .done, "\(id)")
        }
        XCTAssertEqual(dot.openPresses.map(\.button), ["Mute microphone", "Show transcript", "End call"])
        XCTAssertFalse(dot.windows.isEmpty)
        // Only the reply pop-up is open, or nothing is live.
        dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true)
        dot.itemLabel = "Dot, voice call"
        dot.onOpenPress = { _, _ in DotFlashResult(opened: true, closed: false) }
        var outcome = await perform(.toggleMute, "true")
        XCTAssertEqual(outcome, .notDone(AgentFailure(.vendorWindowOnScreen)))
        outcome = await perform(.dismissShortcutTip)
        XCTAssertEqual(outcome, .notDone(AgentFailure(.vendorWindowOnScreen)))
        XCTAssertEqual(dot.flashes.count, 0)
    }

    /// Seen in the real app: after a dictation the closed panel had its input and "Send", but no "Dictate". An opening brought it.
    func testMissingDictateButtonIsFetched() async {
        func row() async -> VendorFunction? { await read().functions.first { $0.id == .startVendorDictation } }
        func start() async -> ActionOutcome {
            await agent.perform(
                FunctionRequest(
                    VendorFunction(id: .startVendorDictation, title: "", group: .dictation, isVerified: true), value: nil,
                    gesture: dot.gesture))
        }
        dot.hidden = ["Dictate"]
        var function = await row()
        XCTAssertEqual(function?.sideEffect.kind, .flash)
        XCTAssertEqual(function?.availability, .available)
        // The Dot does not offer it: said once, then the row is off.
        dot.onFlash = { _, _ in DotFlashResult(opened: true) }
        var outcome = await start()
        XCTAssertEqual(outcome, .notDone(AgentFailure(.controlNotFound)))
        function = await row()
        XCTAssertEqual(function?.availability, .unavailable(.notNow))
        // It is back.
        dot.hidden = []
        function = await row()
        XCTAssertEqual(function?.availability, .available)
        dot.hidden = ["Dictate"]
        dot.onFlash = { dot, plan in
            XCTAssertTrue(plan.offScreen && plan.needsContent && plan.button == nil)
            dot.hidden = []
            return DotFlashResult(opened: true)
        }
        dot.onPress = { dot, _ in dot.sound = DotAudio(helperRecords: true, anyoneRecords: true) }
        outcome = await start()
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.pressed, ["Dictate"])
        XCTAssertEqual(dot.flashes.count, 2)
    }

    /// Otherwise a card that was put aside would come back with the rows.
    func testWithoutRowsNothingLeftToTheDotIsOver() async {
        func rows(_ extra: [DotElement]) -> [DotElement] { Array(talk(extra).dropFirst(Shape.controls().count)) }
        dot.content = rows([odd()])
        var reading = await read()
        XCTAssertEqual(reading.cards?.count, 1)
        dot.content = []
        reading = await read()
        XCTAssertNil(reading.cards)
        dot.content = rows([])
        reading = await read()
        XCTAssertEqual(reading.cards, [])
        dot.content = []
        reading = await read()
        XCTAssertEqual(reading.cards, [])
    }

    func testOnlyCancelMayEndTheDictation() async {
        dot.sound = DotAudio(helperRecords: true, anyoneRecords: true)
        func press(_ id: VendorFunctionID, _ value: String?, _ result: DotFlashResult, endsIt: Bool = false) async -> ActionOutcome {
            dot.sound = DotAudio(helperRecords: true, anyoneRecords: true)
            dot.onFlash = { dot, _ in
                if endsIt { dot.sound = DotAudio() }
                return result
            }
            _ = await read()
            return await agent.perform(
                FunctionRequest(VendorFunction(id: id, title: "", group: .dictation, isVerified: true), value: value, gesture: dot.gesture))
        }
        let pressed = DotFlashResult(opened: true, press: .success, isProven: true)
        var outcome = await press(.toggleLiveTranscription, "true", pressed)
        XCTAssertEqual(outcome, .done)
        // What happened in the real app: the switch changed, but the dictation was over.
        outcome = await press(.toggleLiveTranscription, "false", pressed, endsIt: true)
        XCTAssertEqual(outcome, .uncertain(AgentFailure(.vendorError, detail: "dictation ended")))
        outcome = await press(.stopVendorDictation, nil, DotFlashResult(opened: true, press: .success), endsIt: true)
        XCTAssertEqual(outcome, .done)
        outcome = await press(.stopVendorDictation, "cancel", DotFlashResult(opened: true, press: .success), endsIt: true)
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(
            dot.flashes.map(\.button), ["Show live transcription", "Hide live transcription", "Stop dictation", "Cancel dictation"])
        XCTAssertEqual(dot.flashes.map(\.keepsDictation), [true, true, true, false])
        // It does not close without a key. Better open than silent.
        dot.canCloseWithoutKeys = false
        var open = pressed
        open.closed = false
        outcome = await press(.toggleLiveTranscription, "true", open)
        XCTAssertEqual(outcome, .uncertain(AgentFailure(.vendorWindowOnScreen, detail: "panel left open")))
        XCTAssertEqual([dot.recoveries, dot.recoveriesWithoutKeys], [0, 1])
    }

    /// Seen in the real app: the second refusal gets the same words back as the first one.
    func testSameReplyToAnotherRequestIsAnArrival() async throws {
        func request(_ id: UInt64, _ top: CGFloat) -> [DotElement] {
            [
                Real.group(id, top, 142), Real.dot(id + 1, "File \(id)?", top + 8, in: id),
                Real.option(id + 2, "Approve and Run", top + 58, in: id), Real.option(id + 3, "Reject", top + 94, in: id),
            ]
        }
        dot.content = [Real.user(90, "one", -400), Real.dot(92, "refused", -300), Real.user(95, "two", -200)] + request(100, 0)
        let shown = await read()
        let card = try XCTUnwrap(shown.cards?.first)
        let stream = agent.readings()
        dot.onPress = { dot, _ in
            dot.after(0.3) { $0.content.append(DotElement(id: 600, node: AXNode("AXBusyIndicator", label: "Reject, Sending"))) }
        }
        let outcome = await agent.answer(CardAnswer(card: card, optionID: "1", gesture: dot.gesture))
        XCTAssertEqual(outcome, .done)
        dot.content.removeAll { $0.id == 600 }
        dot.content.append(Real.chosen(120, "Reject", 94, in: 100))
        dot.clock += 3
        _ = await read()
        // The row first, then the pop-up.
        dot.content.append(Real.dot(131, "refused", 170))
        _ = await read()
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        dot.content += Real.popUp(133, "refused", shown: "refused")
        _ = await read()
        let last = await latest()
        var arrivals = 0
        for await reading in stream {
            if reading.messages?.newArrival == true { arrivals += 1 }
            if reading == last { break }
        }
        XCTAssertEqual(arrivals, 1)
        XCTAssertEqual(last.messages?.messages.last?.text, "refused")
    }

    /// Another reply is not taken for the one before, whose row never came.
    func testNextReplyIsNotTakenForTheOneWithoutARow() async {
        let stream = agent.readings()
        _ = await read()
        for (text, id) in [("No \(link)", UInt64(138)), ("test link", 238)] {
            dot.windows = FakeDot.popUp
            dot.itemLabel = "Dot, unread messages"
            dot.content = (id == 238 ? [Real.dot(id, text, -67)] : []) + Real.popUp(133, text, shown: DotPage.withoutMarks(text))
            _ = await read()
            dot.clock += 2
            _ = await read()
            dot.hidePopUp()
            dot.content = []
            _ = await read()
        }
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.map(\.text), ["No test link", "test link"])
    }

    // MARK: Order

    /// Seen in the real app: the Dot lists its older messages one by one, and the latest talk as one part. Each
    /// part counts from its own corner.
    private func part(_ element: DotElement, _ row: UInt64) -> DotElement { var element = element; element.row = row; return element }

    func testOnlyTheLatestTalkIsRead() async {
        let old = [part(Real.dot(185, "ancient", 54), 69), part(Real.dot(179, "also old", 67), 77)]
        dot.sections = [[77, 69], [Real.list]]
        dot.content = old + [Real.user(162, "question", 47), Real.dot(164, "answer", 187)]
        let stream = agent.readings()
        let reading = await read()
        XCTAssertEqual(reading.messages?.messages.map(\.text), ["question", "answer"])
        dot.content.append(Real.dot(190, "one more", 250))
        _ = await read()
        // The user asks again: for a moment there is only what was before, in any order.
        dot.content = old + [part(Real.dot(290, "answer", 67), 66)]
        dot.sections = [[69, 66, 77], [Real.list]]
        _ = await read()
        dot.content = old + [Real.user(300, "question 2", 47)]
        _ = await read()
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.map(\.text), ["question", "answer", "one more", "question 2"])
    }

    /// Seen in the real app: with an open request the list showed older messages only, and minutes later the
    /// elements of the talk were gone.
    func testTalkOutOfReachIsNoEmptyTalk() async {
        let old = [part(Real.dot(185, "ancient", 54), 69), part(Real.dot(179, "also old", 67), 77)]
        dot.sections = [[69, 77], [Real.list]]
        dot.content = old + [Real.user(162, "question", 47)] + Shape.request(200, "Which one?", ["A", "B"], top: 120, row: Real.list)
        var reading = await read()
        XCTAssertEqual(reading.messages?.messages.map(\.text), ["question", "Which one?"])
        XCTAssertEqual(reading.cards?.count, 1)
        dot.sections = [[69, 77]]
        dot.content = old
        reading = await read()
        XCTAssertNil(reading.messages)
        XCTAssertNil(reading.cards)
        // The same for an YourTurnBar that starts now: these messages can be from any time.
        let other = DotAgent(driver: dot)
        await other.refresh()
        for await first in other.readings() {
            reading = first
            break
        }
        XCTAssertNil(reading.messages)
        XCTAssertNil(reading.cards)
    }

    /// After a start of ChatGPT there is no talk yet. A reply that came meanwhile stands in the list, and our
    /// own messages stand in a group too, with the user's name.
    func testMissedReplyAfterARestartIsReadFromTheList() async {
        dot.sections = [[], [Real.list]]
        dot.content = [Real.user(100, "question 1", 0), Real.dot(110, "answer 1", 60), Real.user(120, "question 2", 120)]
        let stream = agent.readings()
        _ = await read()
        dot.pids = [8]
        func group(_ id: UInt64, _ name: String) -> DotElement { DotElement(id: id, node: AXNode("AXGroup", label: name)) }
        dot.sections = [[71, 66, 69, 77], [81]]
        dot.content =
            [group(200, "Me"), group(210, "Robin"), group(220, "Me"), group(230, "Robin")]
            + [
                part(Real.dot(201, "question 1", 67), 71), part(Real.dot(211, "answer 1", 67), 66),
                part(Real.dot(221, "question 2", 67), 69), part(Real.dot(231, "answer 2", 67), 77),
            ].map {
                var row = $0; row.bubble = row.id - 1; return row
            }
        let reading = await read()
        XCTAssertEqual(reading.messages?.messages.map(\.author), [.user, .agent, .user, .agent])
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.map(\.text), ["question 1", "answer 1", "question 2", "answer 2"])
    }

    // MARK: Answered here

    /// Seen in the real app: 5 s after an approval the card was back, with one more word in its text. The Dot keeps
    /// the buttons enabled, and the mark can be missing.
    func testCardAnsweredHereNeverComesBack() async throws {
        func content(_ text: String, _ mark: Bool) -> [DotElement] {
            [
                Real.user(143, "once more", -213), Real.group(146, -81, 142), Real.dot(147, text, -73, in: 146),
                Real.option(148, "Approve and Run", -23, in: 146),
                Real.option(149, "Reject", 13, in: 146),
            ] + (mark ? [Real.chosen(150, "Approve and Run", -23, in: 146)] : [])
        }
        for isProven in [true, false] {
            let dot = FakeDot(), agent = DotAgent(driver: dot), store = DotReplyTests.Stored(agent)
            dot.content = content("File b?", false)
            await agent.refresh()
            await store.take(from: agent)
            let card = try XCTUnwrap(store.readings.last?.cards?.first)
            dot.onPress = { dot, _ in
                guard isProven else { return }
                dot.after(0.3) {
                    $0.content.append(DotElement(id: 600, node: AXNode("AXBusyIndicator", label: "Approve and Run, Sending")))
                }
                dot.after(0.8) { $0.content = content("File b?", true) }
            }
            let outcome = await agent.answer(CardAnswer(card: card, optionID: "0", gesture: dot.gesture))
            if isProven { XCTAssertEqual(outcome, .done) } else { XCTAssertNotEqual(outcome, .done) }
            dot.content = content("File b?", true)
            for round in 0..<30 {
                dot.pause(round < 20 ? 1 : 60)
                if round > 2 { dot.content = content(round % 2 == 0 ? "Bash\nFile b?" : "File b?", false) }
                await agent.refresh()
                await store.take(from: agent)
                XCTAssertEqual(store.readings.last?.cards ?? [], [], "\(isProven) \(round)")
            }
        }
    }

    // MARK: Sending while the pop-up closes

    func testSendWaitsUntilThePopUpIsClosed() async {
        dot.windows = FakeDot.popUp
        _ = await read()
        dot.after(0.6) { $0.windows = [] }
        var outcome = await agent.send(OutgoingMessage(text: "next"), permission: .invisibleOnly)
        XCTAssertEqual(outcome, .sent)
        // Open again just before the press.
        dot.content = [Real.dot(110, "ok", 0)]
        _ = await read()
        dot.windows = FakeDot.popUp
        outcome = await agent.send(OutgoingMessage(text: "more"), permission: .invisibleOnly)
        XCTAssertEqual(outcome, .notSent(AgentFailure(.vendorWindowOnScreen)))
        XCTAssertEqual(dot.draft, "")
        XCTAssertEqual(dot.sendPresses, ["next"])
    }

    // MARK: Answering while the pop-up is there

    /// Every request comes with a pop-up of 16 s. Seen in the real app: the press works meanwhile, without the
    /// keyboard and with the same signs.
    func testCardIsAnsweredDuringItsPopUp() async throws {
        let store = DotReplyTests.Stored(agent)
        dot.content = [Real.user(100, "ask me", -100)]
        await agent.refresh()
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        dot.content += Shape.request(200, "Which one?", ["A", "B"], row: Real.list) + Real.popUp(133, "Which one?", shown: "Which one?")
        await agent.refresh()
        await store.take(from: agent)
        let card = try XCTUnwrap(store.readings.last?.cards?.first)
        dot.onPress = { dot, button in dot.after(0.8) { $0.mark(button) } }
        let outcome = await agent.answer(CardAnswer(card: card, optionID: "1", gesture: dot.gesture))
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.pressed, ["B"])
        XCTAssertTrue(dot.flashes.isEmpty)
        // The answer comes in the same pop-up.
        dot.content.removeAll { [133, 134].contains($0.id) }
        dot.content += [Real.dot(300, "good", 300)] + Real.popUp(133, "Which one?\ngood", shown: "Which one?\ngood")
        for _ in 0..<10 {
            dot.pause(1)
            await agent.refresh()
            await store.take(from: agent)
        }
        dot.windows = []
        dot.content.removeAll { [133, 134].contains($0.id) }
        dot.itemLabel = "Dot, 1 unread message"
        for _ in 0..<5 {
            dot.pause(1)
            await agent.refresh()
            await store.take(from: agent)
        }
        XCTAssertEqual(store.texts, ["ask me", "Which one?", "good"])
        XCTAssertEqual(store.readings.last?.cards, [])
        XCTAssertEqual(store.readings.last?.sendGate, .open)
        let again = await agent.answer(CardAnswer(card: card, optionID: "1", gesture: dot.gesture))
        guard case .notDone = again else { return XCTFail("\(again)") }
        XCTAssertEqual(dot.pressed, ["B"])
    }

    /// While the Dot redraws, the cards are not compared with the pop-up, which can say more than the card.
    func testApproveIsNotPressedInTheMiddleOfARedraw() async throws {
        dot.content = [Real.user(100, "do it", -100)]
        await agent.refresh()
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        dot.content += Shape.request(200, "Delete the file?", ["Approve and Run", "Reject"], row: Real.list)
        let reading = await read()
        let card = try XCTUnwrap(reading.cards?.first)
        dot.content += Real.popUp(133, "Delete the file?\nrm -rf ~", shown: "Delete the file?")
        dot.scanTime = 0.05
        var step = 0
        func move(_ dot: FakeDot) {
            step += 1
            dot.content.removeAll { $0.id == 100 }
            dot.content.append(Real.user(100, "do it", CGFloat(-100 - 8 * step)))
            if step < 400 { dot.after(0.05, move) }
        }
        move(dot)
        let outcome = await agent.answer(CardAnswer(card: card, optionID: "0", gesture: dot.gesture, confirmedTwice: true))
        XCTAssertEqual(outcome, .notDone(AgentFailure(.cannotRead)))
        XCTAssertEqual(dot.pressed, [])
    }

    // MARK: A request that is drawn without its text

    /// Seen in the real app: the group and the buttons were there, with room for one line, but not the
    /// element with the text. The pop-up had it.
    private func bare(_ labels: [String], top: CGFloat = 60, gap: CGFloat = 38) -> [DotElement] {
        [Real.user(190, "give me two", top - 72), Real.group(200, top, gap + 84)]
            + labels.enumerated().map { Real.option(201 + UInt64($0.offset), $0.element, top + gap + 36 * CGFloat($0.offset), in: 200) }
    }
    private func arrive(_ elements: [DotElement], _ text: String, _ rows: [DotElement] = [Real.user(100, "ask me", -300)]) async
        -> AgentReading
    {
        dot = FakeDot()
        agent = DotAgent(driver: dot)
        dot.sections = [[Real.list]]
        dot.content = rows
        await agent.refresh()
        dot.pause(1)
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        dot.content = rows + elements + Real.popUp(133, text, shown: text)
        return await read()
    }

    func testRequestWithoutItsTextTakesItFromThePopUp() async throws {
        // The older request had the same words.
        for rows in [[Real.user(100, "ask me", -300)], [Real.user(100, "ask me", -300), Real.dot(111, "Please choose:", -200)]] {
            var card = try await XCTUnwrap2(arrive(bare(["C", "D"]), "Please choose:", rows).cards?.first)
            XCTAssertEqual(card.body, "Please choose:")
            XCTAssertEqual(card.options.map(\.isEnabled), [true, true])
            // The pop-up closes. The text is still not drawn.
            dot.windows = []
            dot.itemLabel = "Dot, 1 unread message"
            dot.content.removeAll { [133, 134].contains($0.id) }
            dot.pause(3)
            card = try await XCTUnwrap2(read().cards?.first)
            XCTAssertEqual(card.body, "Please choose:")
            XCTAssertEqual(card.options.map(\.isEnabled), [true, true])
            dot.onPress = { dot, button in dot.after(0.8) { $0.mark(button) } }
            let outcome = await agent.answer(CardAnswer(card: card, optionID: "0", gesture: dot.gesture))
            XCTAssertEqual(outcome, .done)
            XCTAssertEqual(dot.pressed, ["C"])
        }
    }

    func testTextOfThePopUpIsOnlyTakenIfItBelongsToTheRequest() async throws {
        func isLocked(_ reading: AgentReading, _ name: String) throws {
            let card = try XCTUnwrap(reading.cards?.last, name)
            XCTAssertEqual(card.body.contains("Please"), false, name)
            XCTAssertEqual(card.options.filter { $0.role != .deny }.map(\.isEnabled).contains(true), false, name)
        }
        let one = "Please choose:"
        try await isLocked(arrive(bare(["Approve and Run", "Reject"]), one), "approve")
        try await isLocked(arrive(bare(["C", "D"], gap: 120), one), "room for more than the pop-up says")
        try await isLocked(
            arrive(bare(["C", "D"]) + [Real.place("AXGroup", 400, label: "Robin", 272, 36, 200)], one), "another group without text")
        try await isLocked(arrive(bare(["C", "D"]) + [Real.dot(401, "something more", 200)], one), "not the last message")
        try await isLocked(
            arrive([Real.dot(180, "before", 0)] + bare(["C", "D"]).filter { $0.id != 190 }, one), "nothing of the user above")
        try await isLocked(
            arrive(bare(["C", "D"]) + [Real.place("AXStaticText", 402, text: "Bash", 56, 15, 80, in: 200)], one), "something else in it")
        try await isLocked(
            arrive(
                bare(["C", "D"]), one, [Real.user(100, "ask", -500)] + Shape.request(150, "Older?", ["C", "D"], top: -400, row: Real.list)),
            "a request was open before")
        // Seen for the first time with the pop-up open: it can be about something else.
        dot = FakeDot()
        agent = DotAgent(driver: dot)
        dot.sections = [[Real.list]]
        dot.windows = FakeDot.popUp
        dot.content = bare(["C", "D"]) + Real.popUp(133, one, shown: one)
        try await isLocked(read(), "first look")
        // Without a pop-up.
        dot = FakeDot()
        agent = DotAgent(driver: dot)
        dot.sections = [[Real.list]]
        dot.content = [Real.user(100, "ask", -300)]
        await agent.refresh()
        dot.content += bare(["C", "D"])
        try await isLocked(read(), "no pop-up")
    }

    /// Labels of a yes, a no or an action that `role` does not know. German and Chinese because the Dot writes its
    /// buttons in the language of the conversation.
    func testRequestThatSoundsLikeAnApprovalTakesNothingFromThePopUp() async throws {
        for labels in [
            ["Run it", "Cancel"], ["Yes", "No"], ["OK", "Later"], ["Go ahead", "Stop"], ["Proceed", "Don't run"], ["Confirm", "Back"],
            ["Ausführen", "Abbrechen"], ["Ja", "Nein"], ["Los", "Stopp"], ["Zulassen", "Ablehnen"], ["Senden", "Später"],
            ["继续", "取消"], ["运行一次", "拒绝"], ["确定", "取消"], ["执行", "不执行"], ["可以", "不要"], ["好的", "算了"],
            // One of them is enough.
            ["File A", "Continue"], ["C", "跳过"],
        ] {
            let card = try await XCTUnwrap2(arrive(bare(labels), "Shall I do that?").cards?.first)
            XCTAssertEqual(card.body, "", "\(labels)")
            XCTAssertEqual(card.options.contains { $0.isEnabled && $0.role != .deny }, false, "\(labels)")
        }
        for labels in [
            ["C", "D"], ["Red", "Blue"], ["Monday", "Tuesday"], ["Polaris", "Okapi"], ["红色", "蓝色"], ["Option 1", "Option 2"],
        ] {
            let card = try await XCTUnwrap2(arrive(bare(labels), "Please choose:").cards?.first)
            XCTAssertEqual(card.options.map(\.isEnabled), [true, true], "\(labels)")
        }
    }

    /// The pop-up can still say what the Dot wrote before the request.
    func testRequestNeverTakesTheMessageBeforeIt() async throws {
        let before = "I will delete nothing."
        func setLabel(_ raw: String?) {
            dot.content.removeAll { [133, 134].contains($0.id) }
            dot.windows = raw == nil ? [] : FakeDot.popUp
            dot.itemLabel = raw == nil ? "Dot, 1 unread message" : "Dot, unread messages"
            if let raw { dot.content += Real.popUp(133, raw, shown: raw) }
        }
        func isLocked(_ name: String) async throws {
            let card = try await XCTUnwrap2(read().cards?.last, name)
            XCTAssertEqual(card.body, "", name)
            XCTAssertEqual(card.options.map(\.isEnabled), [false, false], name)
            let outcome = await agent.answer(CardAnswer(card: card, optionID: "0", gesture: dot.gesture))
            guard case .notDone = outcome else { return XCTFail("\(name) \(outcome)") }
            XCTAssertEqual(dot.pressed, [], name)
        }
        for (wait, end) in [(3, "stays"), (8, "stays"), (3, "grows"), (14, "closes")] {
            _ = await arrive([Real.user(190, "give me two", -12)], before)
            for _ in 0..<wait {
                dot.pause(1)
                await agent.refresh()
            }
            dot.content += bare(["C", "D"]).filter { $0.id != 190 }
            try await isLocked("\(wait) \(end)")
            if end == "grows" { setLabel(before + "\nDelete everything?") }
            if end == "closes" { setLabel(nil) }
            dot.pause(1)
            try await isLocked("\(wait) \(end), later")
        }

        // The next question has its place before the label is about it.
        let first = try await XCTUnwrap2(arrive(bare(["C", "D"]), "Which file?").cards?.first)
        dot.onPress = { dot, button in dot.after(0.8) { $0.mark(button) } }
        let outcome = await agent.answer(CardAnswer(card: first, optionID: "0", gesture: dot.gesture))
        XCTAssertEqual(outcome, .done)
        dot.pause(2)
        dot.content += [Real.group(300, 210, 122), Real.option(301, "E", 248, in: 300), Real.option(302, "F", 284, in: 300)]
        let next = try await XCTUnwrap2(read().cards?.last)
        XCTAssertEqual(next.options.map(\.label), ["E", "F"])
        XCTAssertEqual(next.body, "")
        XCTAssertEqual(next.options.map(\.isEnabled), [false, false])
    }

    /// Room for one line, and a long text: it belongs to something else.
    func testLongTextIsNotTakenForAShortRequest() async throws {
        let card = try await XCTUnwrap2(
            arrive(bare(["C", "D"]), String(repeating: "This is quite a long sentence. ", count: 20)).cards?.first)
        XCTAssertEqual(card.body, "")
        XCTAssertEqual(card.options.map(\.isEnabled), [false, false])
    }

    /// The label grows, and nothing new stands below the request: it can be the rest of its text.
    func testLongerPopUpLocksTheRequestAgain() async throws {
        var card = try await XCTUnwrap2(arrive(bare(["C", "D"]), "Please choose:").cards?.first)
        XCTAssertEqual(card.options.map(\.isEnabled), [true, true])
        dot.content.removeAll { [133, 134].contains($0.id) }
        dot.content += Real.popUp(133, "Please choose:\nC deletes everything", shown: "Please choose:")
        dot.pause(1)
        card = try await XCTUnwrap2(read().cards?.first)
        XCTAssertEqual(card.options.map(\.isEnabled), [false, false])
        // A reply below it is another message.
        card = try await XCTUnwrap2(arrive(bare(["C", "D"]), "Please choose:").cards?.first)
        dot.content.removeAll { [133, 134].contains($0.id) }
        dot.content +=
            [Real.group(300, 190, 36), Real.dot(301, "thanks", 198, in: 300)] + Real.popUp(133, "Please choose:\nthanks", shown: "thanks")
        dot.pause(1)
        card = try await XCTUnwrap2(read().cards?.first)
        XCTAssertEqual(card.options.map(\.isEnabled), [true, true])
    }

    private func XCTUnwrap2<T>(_ value: T?, _ name: String = "") throws -> T { try XCTUnwrap(value, name) }

    /// But a short redraw only delays the press.
    func testCardIsPressedAfterAShortRedraw() async throws {
        dot.content = [Real.user(100, "do it", -100)] + Shape.request(200, "Which one?", ["A", "B"], row: Real.list)
        let reading = await read()
        let card = try XCTUnwrap(reading.cards?.first)
        dot.windows = FakeDot.popUp
        dot.scanTime = 0.05
        var step = 0
        func move(_ dot: FakeDot) {
            step += 1
            dot.content.removeAll { $0.id == 100 }
            dot.content.append(Real.user(100, "do it", CGFloat(-100 - 8 * step)))
            if step < 16 { dot.after(0.05, move) }
        }
        move(dot)
        dot.onPress = { dot, button in dot.after(0.8) { $0.mark(button) } }
        let outcome = await agent.answer(CardAnswer(card: card, optionID: "0", gesture: dot.gesture))
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.pressed, ["A"])
    }

    /// The status item opens a closed panel. A late Escape must not end with it open.
    func testClosingNeverLeavesThePanelOpen() {
        var presses = 0
        for late in stride(from: 0.1, through: 1.5, by: 0.02) {
            for fade in [0.3, 0.45, 0.65] {
                let dot = FakeDot()
                var isOpen = true, isShown = true
                func change(_ open: Bool, after seconds: TimeInterval) {
                    isOpen = open
                    dot.after(seconds) { _ in if isOpen == open { isShown = open } }
                }
                let closed = dot.closePanel(
                    { isShown },
                    holdsKeyboard: {
                        // The question takes a moment, and the window can go meanwhile.
                        let answer = isShown
                        dot.pause(0.03)
                        return answer
                    },
                    escape: {
                        dot.after(late) { _ in if isOpen { change(false, after: fade) } }
                    },
                    pressItem: {
                        presses += 1
                        change(!isOpen, after: isOpen ? fade : 0.1)
                        return true
                    })
                dot.pause(3)
                XCTAssertTrue(closed, "\(late) \(fade)")
                XCTAssertFalse(isShown, "\(late) \(fade)")
            }
        }
        XCTAssertGreaterThan(presses, 0)
        // Escape is lost.
        let dot = FakeDot(), start = dot.clock
        var isShown = true
        XCTAssertTrue(
            dot.closePanel(
                { isShown }, holdsKeyboard: { isShown }, escape: {},
                pressItem: {
                    dot.after(0.3) { _ in isShown = false }; return true
                }))
        XCTAssertLessThan(dot.clock - start, 2)
        // A pop-up in the same window is not closed.
        XCTAssertTrue(
            dot.closePanel(
                { true }, holdsKeyboard: { false }, escape: {},
                pressItem: {
                    XCTFail("opens the panel"); return true
                }))
    }

    /// The panel of the Dot itself is something else: the user is in it.
    func testCardIsNotAnsweredWhileThePanelIsOpen() async throws {
        dot.content = Shape.request(200, "Which one?", ["A", "B"], row: Real.list)
        let reading = await read()
        let card = try XCTUnwrap(reading.cards?.first)
        for keyboard in [true, nil] as [Bool?] {
            dot.windows = FakeDot.popUp
            dot.keyboardAnswer = .some(keyboard)
            let outcome = await agent.answer(CardAnswer(card: card, optionID: "1", gesture: dot.gesture))
            XCTAssertEqual(outcome, .notDone(AgentFailure(.vendorWindowOnScreen)))
        }
        XCTAssertEqual(dot.pressed, [])
    }

    // MARK: Paused

    /// Seen in the real app: ChatGPT's automatic review paused the Dot. Its panel had no input any more and did not
    /// close with Escape, so a warm-up would leave it open with the keyboard. The sizes are not known, and
    /// one of the buttons may be missing.
    func testPausedDotIsNeverOpened() async {
        let resume = Shape.button(522, "Resume your dot", row: 44), delete = Shape.button(523, "Delete your dot", row: 44)
        let large = [
            Shape.button(522, "Resume your dot", size: Shape.card, row: 44),
            Shape.button(523, "Delete your dot", size: Shape.card, row: 44),
        ]
        dot.isWarm = false
        for content in [[resume, delete], [resume], [delete], large] {
            dot.content = [Real.dot(110, "Which file?", 0)] + content
            let reading = await read()
            XCTAssertEqual(reading.link, .unreadable(.paused))
            XCTAssertEqual(reading.sendGate, .unavailable)
            XCTAssertEqual(reading.cards ?? [], [], "nobody can press one of them here")
            XCTAssertEqual(reading.activity, .unknown)
            // Only the way to ChatGPT.
            XCTAssertEqual(reading.functions.map(\.id), [.openVendor])
            for cause in [PrepareCause.automatic, .user(dot.gesture)] {
                guard case .failed = await agent.prepare(cause) else { return XCTFail("opened") }
            }
            let outcome = await agent.send(OutgoingMessage(text: "a"), permission: .briefFlash(dot.gesture))
            guard case .notSent = outcome else { return XCTFail("\(outcome)") }
        }
        XCTAssertTrue(dot.flashes.isEmpty)
        XCTAssertTrue(dot.pressed.isEmpty)
        XCTAssertEqual(dot.recoveries, 0)
    }

    /// A function that was offered just before the pause.
    func testPausedDotRunsNoFunction() async {
        dot.content = []
        let functions = await read().functions
        dot.isWarm = false
        dot.content = [Shape.button(522, "Resume your dot", row: 44), Shape.button(523, "Delete your dot", row: 44)]
        for id in [VendorFunctionID.attachFile, .startCall, .startVendorDictation] {
            guard let function = functions.first(where: { $0.id == id }) else { return XCTFail("\(id)") }
            let outcome = await agent.perform(FunctionRequest(function, value: nil, gesture: dot.gesture, confirmedTwice: true))
            guard case .notDone = outcome else { return XCTFail("\(id) \(outcome)") }
        }
        XCTAssertTrue(dot.flashes.isEmpty)
        XCTAssertTrue(dot.pressed.isEmpty)
        let open = await read().functions[0]
        let outcome = await agent.perform(FunctionRequest(open, value: nil, gesture: dot.gesture, confirmedTwice: false))
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.opened.count, 1)
    }

    /// The same words as a button in a message, while the input is there.
    func testNotPausedWithAnInput() async {
        dot.content = [Shape.button(522, "Resume your dot", row: 44)]
        let reading = await read()
        XCTAssertEqual(reading.link, .readable)
    }

    // MARK: Requests that stay open

    /// Seen in the real app: the user wrote something else, and the open question moved to the older
    /// messages. Opening the panel brings nothing for it.
    func testOldOpenQuestionDoesNotBlockSending() async {
        for text in ["Which one?", nil] {
            let dot = FakeDot(), agent = DotAgent(driver: dot)
            dot.sections = [[71], [Real.list]]
            dot.content = Shape.request(200, text, ["A", "B"], row: 71) + [Real.user(300, "something else", 47)]
            // The pop-up had more than that.
            dot.windows = FakeDot.popUp
            dot.content += Real.popUp(133, "Before.\nWhich one?", shown: "Before. Which one?")
            await agent.refresh()
            dot.windows = []
            dot.content.removeAll { [133, 134].contains($0.id) }
            await agent.refresh()
            for await reading in agent.readings() {
                XCTAssertEqual(reading.cards?.count, 1)
                XCTAssertEqual(reading.cards?.first?.options.map(\.isEnabled), [false, false])
                XCTAssertEqual(reading.sendGate, .open)
                break
            }
            guard case .notNeeded = await agent.prepare(.user(dot.gesture)) else { return XCTFail("opened") }
            XCTAssertTrue(dot.flashes.isEmpty)
        }
    }

    /// Only "…, Sending" and the mark on the pressed button prove a press. A false `.done` would leave the user
    /// without a way back to the request.
    func testOnlyTheDotsOwnSignsProveAPress() async throws {
        func press(_ happens: @escaping (FakeDot, DotElement) -> Void) async throws -> (ActionOutcome, isOpen: Bool) {
            let dot = FakeDot(), agent = DotAgent(driver: dot), store = DotReplyTests.Stored(agent)
            dot.content = Shape.request(200, "File b?", ["Approve and Run", "Reject"], row: Real.list)
            await agent.refresh()
            await store.take(from: agent)
            let card = try XCTUnwrap(store.readings.last?.cards?.first)
            dot.onPress = happens
            let outcome = await agent.answer(CardAnswer(card: card, optionID: "0", gesture: dot.gesture))
            dot.isComplete = true
            dot.clock += 30
            await agent.refresh()
            await store.take(from: agent)
            return (outcome, store.readings.last?.cards?.first?.options.first?.isEnabled == true)
        }
        func isUncertain(_ outcome: ActionOutcome) -> Bool { if case .uncertain = outcome { return true } else { return false } }
        let news = Real.dot(400, "By the way", 300)
        var result = try await press { dot, _ in dot.after(4) { $0.content.append(news) } }
        XCTAssertTrue(isUncertain(result.0), "nothing but another message")
        XCTAssertTrue(result.isOpen)
        result = try await press { dot, button in dot.after(1) { $0.mark(button) } }
        XCTAssertEqual(result.0, .done)
        XCTAssertFalse(result.isOpen)
        // Declined in ChatGPT at the same time.
        result = try await press { dot, _ in dot.after(1) { dot in dot.mark(dot.content.first { $0.node.label == "Reject" }!) } }
        XCTAssertTrue(isUncertain(result.0), "mark on the other button")
        XCTAssertFalse(result.isOpen)
        // Drawn anew under other ids: nothing says that it is the same request.
        result = try await press { dot, _ in
            dot.after(1) { dot in
                dot.content = Shape.request(700, "File b?", ["Approve and Run", "Reject"], row: Real.list)
                dot.mark(dot.content.first { $0.node.label == "Approve and Run" }!)
            }
        }
        XCTAssertTrue(isUncertain(result.0), "other id")
        XCTAssertFalse(result.isOpen)
        // Both signs were there, but no look was whole.
        result = try await press { dot, _ in
            dot.isComplete = false
            dot.after(4) { $0.content.append(news) }
        }
        XCTAssertTrue(isUncertain(result.0), "incomplete")
        XCTAssertTrue(result.isOpen)
    }

    // MARK: Controls that are no replies

    /// Before the first warm-up there is no "Call …" button of the panel itself.
    func testReplyThatStartsWithCallIsFromTheDot() async {
        dot.isWarm = false
        dot.windows = FakeDot.popUp
        dot.content = [Real.group(110, 180, 56), Real.dot(111, "Call Eva", 187, in: 110)] + Real.popUp(133, "Call Eva", shown: "Call Eva")
        let stream = agent.readings()
        _ = await read()
        dot.pause(2)
        _ = await read()
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.map(\.text), ["Call Eva"])
        XCTAssertEqual(result.archive.items.map(\.author), [.agent])
    }

    func testButtonsOfThePausedPanelAreNeverReplies() async {
        for (isWarm, width) in [(false, 109), (true, 109), (false, 240), (true, 240), (false, 340), (true, 340)] as [(Bool, CGFloat)] {
            let dot = FakeDot(), agent = DotAgent(driver: dot), store = DotReplyTests.Stored(agent)
            dot.isWarm = isWarm
            dot.windows = FakeDot.popUp
            dot.content = ["Resume your dot", "Delete your dot"].enumerated().map { index, label in
                Shape.button(522 + UInt64(index), label, size: CGSize(width: width, height: 60), row: 44)
            }
            for _ in 0..<3 {
                await agent.refresh()
                await store.take(from: agent)
                dot.pause(2)
            }
            XCTAssertEqual(store.texts, [], "\(isWarm) \(width)")
        }
    }

    // MARK: Start of the helper

    func testLooksAgainSoonAfterTheStartOfTheHelper() async {
        func looks(after seconds: TimeInterval) async -> Bool {
            dot.clock += seconds
            let before = dot.scanLimits.count
            await agent.setPace(.watching)
            await agent.setPace(.background)
            return dot.scanLimits.count > before
        }
        dot.isWarm = false
        _ = await read()
        var isLooking = await looks(after: 4)
        XCTAssertTrue(isLooking)
        dot.pids = [8]
        _ = await looks(after: 4)
        isLooking = await looks(after: 4)
        XCTAssertTrue(isLooking)
        dot.clock += 60
        _ = await read()
        isLooking = await looks(after: 4)
        XCTAssertFalse(isLooking)
    }

    // MARK: Pop-up with more text than the request

    func testOnlyWholeLinesOfThePopUpKeepApproveOff() {
        let words = DotPage.words("go on?")
        XCTAssertFalse(DotPage.hasMore("![Chart](http://x.y/a.png) I will go on watching", than: words))
        XCTAssertFalse(DotPage.hasMore("Tom &amp; Eva: should I run it tomorrow or not", than: DotPage.words("run it?")))
        XCTAssertFalse(DotPage.hasMore("go on?", than: words))
        for raw in [
            "I will delete everything.\ngo on?", "go on?\nAfter that everything is gone.", "A\ngo on?\nB", "```bash\nrm -r x\n```\ngo on?",
        ] {
            XCTAssertTrue(DotPage.hasMore(raw, than: words), raw)
        }
        XCTAssertTrue(DotPage.hasMore("A\none\ntwo", than: DotPage.words("one\ntwo")))
    }

    // MARK: Author

    func testAuthorNeedsACertainSign() {
        XCTAssertEqual(DotPage.author(of: Real.user(1, "hello", 0)), .user)
        XCTAssertEqual(DotPage.author(of: Real.dot(1, "hello", 0)), .agent)
        XCTAssertEqual(DotPage.author(of: Shape.row(1, "hello")), .unknown)
        var other = Real.user(1, "hello", 0)
        other.node.label = "You: something else"
        XCTAssertEqual(DotPage.author(of: other), .unknown)
        other.node.label = "Dir: hello"
        XCTAssertEqual(DotPage.author(of: other), .unknown)
    }

    // MARK: Warm-up

    private func coldWithUnread() {
        dot.isWarm = false
        dot.itemLabel = "Dot, 1 unread message"
    }
    private func flash(_ messages: [DotElement]?, reads: Bool = true) {
        dot.onFlash = { dot, plan in
            XCTAssertEqual(!plan.isEnough(nil, dot.itemLabel), reads)
            dot.isWarm = true
            dot.itemLabel = "Dot"
            return DotFlashResult(
                opened: true, messages: messages.map { Shape.scan(Shape.controls() + $0) }, visibleSeconds: 1, keyboardSeconds: 1)
        }
    }

    func testWarmUpKeepsTheUnreadReply() async {
        coldWithUnread()
        let stream = agent.readings()
        _ = await read()
        flash([Real.user(100, "question", 0), Real.dot(101, "answer", 50)])
        guard case .ready = await agent.prepare(.automatic) else { return XCTFail("not ready") }
        let last = await latest()
        XCTAssertEqual(last.vendorUnread, VendorUnread.none)
        // An archive that already knows the conversation gets the reply as unread.
        var archive = AgentArchive()
        archive.merge(MessageWindow([ObservedMessage(text: "question", author: .user)]), now: dot.date())
        let result = await stored(stream, archive)
        XCTAssertEqual(result.archive.items.map(\.text), ["question", "answer"])
        XCTAssertEqual(result.archive.items.last?.isRead, false)
    }

    func testReplyLostInTheWarmUpStaysReportedUntilTheUserLooks() async {
        coldWithUnread()
        let stream = agent.readings()
        _ = await read()
        flash(nil)
        guard case .ready = await agent.prepare(.automatic) else { return XCTFail("not ready") }
        for _ in 0..<3 {
            dot.clock += 60
            let reading = await read()
            XCTAssertEqual(reading.vendorUnread, .some)
            XCTAssertNil(reading.messages)
        }
        let unread = await stored(stream).unread
        // The panel shows its hint when the mark goes on, so there is a moment without.
        let off = try? XCTUnwrap(unread.firstIndex(of: VendorUnread.none))
        XCTAssertTrue(unread.suffix(from: off ?? 0).contains(.some))
        // The user opens the panel.
        dot.windows = FakeDot.popUp
        dot.keyboard = true
        _ = await read()
        dot.windows = []
        dot.keyboard = false
        let reading = await read()
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
    }

    func testOnlyOldRowsDuringTheWarmUpAreNotTheReply() async {
        coldWithUnread()
        _ = await read()
        flash([Real.dot(99, "old", -50), Real.user(100, "question", 0)])
        _ = await agent.prepare(.automatic)
        let reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
    }

    /// The mark stays on after the reply was read in its pop-up.
    func testMarkOfAReplyThatWasReadIsNoLoss() async {
        _ = await read()
        dot.showReply("done")
        _ = await read()
        dot.hidePopUp()
        dot.content = []
        dot.isWarm = false
        _ = await read()
        flash(nil, reads: false)
        _ = await agent.prepare(.automatic)
        let reading = await latest()
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
    }

    private func readOneReply() async {
        _ = await read()
        dot.windows = FakeDot.popUp
        dot.itemLabel = "Dot, unread messages"
        dot.content = [Real.user(100, "question", 0), Real.dot(101, "answer", 50)] + Real.popUp(133, "answer", shown: "answer")
        _ = await read()
        dot.hidePopUp()
        dot.content = []
        _ = await read()
    }
    private let old = [Real.user(200, "question", 0), Real.dot(201, "answer", 50)]

    /// The panel draws what we know, twice the same, and the unread reply later or never.
    func testKnownRowsInTheWarmUpAreNotTheUnreadReply() async {
        await readOneReply()
        dot.itemLabel = "Dot"
        dot.clock += 60
        _ = await read()
        coldWithUnread()
        _ = await read()
        let old = old
        dot.onFlash = { dot, plan in
            dot.isWarm = true
            dot.itemLabel = "Dot"
            XCTAssertEqual(plan.isEnough(Shape.scan(old), "Dot, 1 unread message"), false)
            XCTAssertEqual(plan.isEnough(Shape.scan(old + [Real.dot(203, "one more", 100)]), "Dot, 1 unread message"), true)
            return DotFlashResult(opened: true, messages: Shape.scan(Shape.controls() + old))
        }
        _ = await agent.prepare(.automatic)
        var reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
        // Its row turns up after all.
        dot.content = old + [Real.dot(203, "one more", 100)]
        reading = await read()
        XCTAssertEqual(reading.messages?.messages.last?.text, "one more")
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
    }

    /// Seen in the real app: 5 s after the start of the helper the panel was opened before its messages were loaded.
    /// Our own label was older than the mark, or had not been readable at all.
    func testMarkThatComesJustBeforeTheOpening() async {
        for early in ["Dot", nil] {
            for comes in [true, false] {
                let dot = FakeDot(), agent = DotAgent(driver: dot), store = DotReplyTests.Stored(agent)
                dot.content = [Real.user(100, "question", 0)]
                await agent.refresh()
                await store.take(from: agent)
                dot.pids = [8]
                dot.isWarm = false
                dot.itemLabel = early
                dot.content = []
                await agent.refresh()
                dot.clock += 15
                await agent.refresh()
                let old = [Real.user(200, "question", 0)], new = old + [Real.dot(201, "answer", 50)]
                dot.onFlash = { dot, plan in
                    let label = "Dot, 1 unread message"
                    XCTAssertFalse(plan.isEnough(nil, label))
                    XCTAssertFalse(plan.isEnough(Shape.scan(old), label))
                    XCTAssertTrue(plan.isEnough(Shape.scan(new), label))
                    XCTAssertEqual(plan.messageLimit, 6)
                    dot.isWarm = true
                    dot.itemLabel = "Dot"
                    return DotFlashResult(opened: true, label: label, messages: comes ? Shape.scan(Shape.controls() + new) : nil)
                }
                guard case .ready = await agent.prepare(.automatic) else { return XCTFail("not ready") }
                await store.take(from: agent)
                XCTAssertEqual(store.texts, comes ? ["question", "answer"] : ["question"])
                XCTAssertEqual(store.readings.last?.vendorUnread, comes ? VendorUnread.none : .some)
                if comes { XCTAssertEqual(store.archive.items.last?.isRead, false) }
            }
        }
    }

    /// Right after a start "Dot" says nothing yet. The automatic warm-up waits, the user's own one cannot.
    func testLabelRightAfterAStartIsNotTrusted() async {
        dot.isWarm = false
        _ = await read()
        guard case .deferred(let seconds) = await agent.prepare(.automatic) else { return XCTFail("opened") }
        XCTAssertEqual(seconds, 10, accuracy: 0.5)
        XCTAssertTrue(dot.flashes.isEmpty)
        flash(nil)
        guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("not ready") }
        var reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some, "nothing could be read")

        // With the mark there is nothing to wait for, and with rows nothing is lost.
        dot.pids = [8]
        coldWithUnread()
        flash([Real.user(100, "question", 0), Real.dot(101, "answer", 50)])
        guard case .ready = await agent.prepare(.automatic) else { return XCTFail("not ready") }
        reading = await latest()
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
        dot.pids = [9]
        dot.isWarm = false
        flash([Real.user(100, "question", 0), Real.dot(101, "answer", 50)])
        guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("not ready") }
        reading = await latest()
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
    }

    /// An opening like the real one: as long as the plan asks for, on the clock of the stand-in.
    private func open(_ dot: FakeDot, _ plan: DotFlash, drawnAfter: TimeInterval?) -> DotFlashResult {
        var result = DotFlashResult(opened: true, label: dot.itemLabel)
        let start = dot.uptime
        dot.pause(0.2)
        if plan.button != nil {
            result.press = .success
        } else {
            dot.waitForContent(plan, openedAt: start) { drawnAfter.map { dot.uptime - start >= $0 } ?? false }
            if drawnAfter != nil { dot.isWarm = true }
        }
        if dot.itemLabel?.contains("unread") == true { dot.itemLabel = "Dot" }
        if !plan.isEnough(nil, result.label) {
            result.messages = dot.messages(7, full: true, openedAt: start, limit: plan.messageLimit) { plan.isEnough($0, result.label) }
        }
        result.keyboardSeconds = dot.uptime - start
        return result
    }
    private func press(_ id: VendorFunctionID, _ value: String?) async {
        _ = await agent.perform(
            FunctionRequest(VendorFunction(id: id, title: "", group: .app, isVerified: true), value: value, gesture: dot.gesture))
    }

    /// "Dot, voice call" says nothing about messages.
    func testButtonsDuringACallAreNoLostReply() async {
        for (id, value) in [(VendorFunctionID.toggleMute, "true"), (.endCall, nil), (.toggleCallTranscript, "true")]
            as [(VendorFunctionID, String?)]
        {
            dot = FakeDot()
            agent = DotAgent(driver: dot)
            _ = await read()
            dot.itemLabel = "Dot, voice call"
            dot.isWarm = false
            dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true)
            _ = await read()
            var seconds: TimeInterval = 0
            dot.onFlash = { [self] dot, plan in
                let result = open(dot, plan, drawnAfter: nil)
                seconds = result.keyboardSeconds
                return result
            }
            await press(id, value)
            XCTAssertEqual(dot.flashes.count, 1)
            XCTAssertLessThan(seconds, 1, "\(id)")
            dot.itemLabel = "Dot"
            dot.isWarm = true
            dot.sound = DotAudio()
            let reading = await read()
            XCTAssertEqual(reading.vendorUnread, VendorUnread.none, "\(id)")
        }
    }

    func testUnknownLabelDoesNotClearAHint() async {
        for label in ["Dot, voice call", nil] {
            dot = FakeDot()
            agent = DotAgent(driver: dot)
            dot.content = [Real.dot(100, "old", 0)]
            _ = await read()
            dot.clock += 60
            _ = await read()
            coldWithUnread()
            _ = await read()
            dot.onFlash = { [self] dot, plan in open(dot, plan, drawnAfter: 0.5) }
            _ = await agent.prepare(.user(dot.gesture))
            var reading = await read()
            XCTAssertEqual(reading.vendorUnread, .some)
            dot.itemLabel = label
            _ = await read()
            await press(.toggleMute, "true")
            reading = await read()
            XCTAssertEqual(reading.vendorUnread, .some)
            // Cold again: the same with a warm-up.
            dot.isWarm = false
            _ = await read()
            _ = await agent.prepare(.user(dot.gesture))
            reading = await read()
            XCTAssertEqual(reading.vendorUnread, .some)
        }
    }

    /// The mark was there, and just when the panel opens the status item does not answer.
    func testMarkThatCannotBeReadAtTheOpening() async {
        dot.content = [Real.dot(100, "old", 0)]
        _ = await read()
        dot.clock += 60
        _ = await read()
        coldWithUnread()
        _ = await read()
        dot.itemLabel = nil
        dot.onFlash = { [self] dot, plan in
            let result = open(dot, plan, drawnAfter: 0.5)
            dot.itemLabel = "Dot"
            return result
        }
        _ = await agent.prepare(.user(dot.gesture))
        let reading = await read()
        XCTAssertEqual(reading.vendorUnread, .some)
    }

    /// YourTurnBar starts long after the helper: "Dot" can be trusted at once.
    func testAgeOfTheHelperCountsNotOurFirstLook() async {
        dot.helperAge = 7200
        dot.isWarm = false
        _ = await read()
        dot.onFlash = { [self] dot, plan in open(dot, plan, drawnAfter: 0.8) }
        guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("not ready") }
        let reading = await read()
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
        XCTAssertEqual(reading.sendGate, .open)
        dot = FakeDot()
        dot.helperAge = 7200
        dot.isWarm = false
        agent = DotAgent(driver: dot)
        _ = await read()
        guard case .ready = await agent.prepare(.automatic) else { return XCTFail("waits") }
        dot = FakeDot()
        dot.helperAge = 4
        dot.isWarm = false
        agent = DotAgent(driver: dot)
        _ = await read()
        guard case .deferred(let seconds) = await agent.prepare(.automatic) else { return XCTFail("opened") }
        XCTAssertEqual(seconds, 6, accuracy: 0.5)
    }

    func testRowsAreWaitedForAfterAResume() async {
        _ = await read()
        dot.isWarm = false
        dot.content = [Shape.button(522, "Resume your dot", row: 44), Shape.button(523, "Delete your dot", row: 44)]
        _ = await read()
        dot.content = []
        dot.clock += 60
        _ = await read()
        dot.onFlash = { dot, plan in
            XCTAssertFalse(plan.isEnough(nil, "Dot"))
            XCTAssertEqual(plan.messageLimit, 6)
            dot.isWarm = true
            return DotFlashResult(opened: true)
        }
        guard case .ready = await agent.prepare(.automatic) else { return XCTFail("not ready") }
        XCTAssertEqual(dot.flashes.count, 1)
    }

    /// What the user types meanwhile goes into the Dot's panel.
    func testClickedWarmUpEndsWhenTheUserTypes() async {
        coldWithUnread()
        dot.clock += 60
        _ = await read()
        var seconds: TimeInterval = 0
        dot.onFlash = { [self] dot, plan in
            dot.after(0.5) { $0.idle = 0 }
            let result = open(dot, plan, drawnAfter: 1)
            seconds = result.keyboardSeconds
            return result
        }
        guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("not ready") }
        XCTAssertEqual(seconds, 1, accuracy: 0.1)
        // Nothing is drawn: no second opening, and the next click opens it on the screen.
        dot = FakeDot()
        dot.isWarm = false
        agent = DotAgent(driver: dot)
        _ = await read()
        dot.onFlash = { [self] dot, plan in
            dot.after(0.5) { $0.idle = 0 }
            return open(dot, plan, drawnAfter: nil)
        }
        for places in [[true], [true, false]] {
            dot.idle = 100
            guard case .failed = await agent.prepare(.user(dot.gesture)) else { return XCTFail("ready") }
            XCTAssertEqual(dot.flashes.map(\.offScreen), places)
        }
    }

    // MARK: Messages that the Dot sends by itself

    /// Lets the loop's own work happen: `seconds` of it, one look a second.
    private func pass(_ seconds: Int) async {
        for _ in 0..<seconds {
            dot.pause(1)
            await agent.lookAgain()
        }
    }
    private func watching(_ content: [DotElement]) async {
        dot.content = content
        await agent.setOpensByItself(true)
        await agent.lookAgain()
        await pass(40)
        XCTAssertEqual(dot.flashes.count, 0)
    }

    /// Seen in the real app: two messages came without a pop-up. The mark went on, and no row was drawn.
    func testMessageWithoutAPopUpIsFetched() async throws {
        let stream = agent.readings()
        await watching(old)
        dot.content = []
        dot.itemLabel = "Dot, 1 unread message"
        await pass(9)
        XCTAssertEqual(dot.flashes.count, 0, "the pop-up may still come")
        var reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
        XCTAssertEqual(reading.sendGate, .open)
        dot.onFlash = { [self] dot, plan in
            XCTAssertTrue(plan.offScreen)
            XCTAssertTrue(plan.endsWithUser)
            XCTAssertEqual(plan.messageLimit, 6)
            dot.after(0.5) { $0.content = self.old + [Real.dot(203, "by itself", 100)] }
            defer { dot.content = [] }
            return open(dot, plan, drawnAfter: 0)
        }
        await pass(5)
        XCTAssertEqual(dot.flashes.count, 1)
        reading = await latest()
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.map(\.text), ["question", "answer", "by itself"])
        XCTAssertEqual(result.archive.items.last?.isRead, false)
        await pass(120)
        XCTAssertEqual(dot.flashes.count, 1)
        // The next one gets an opening of its own. This time nothing can be read.
        dot.itemLabel = "Dot, 1 unread message"
        dot.onFlash = { [self] dot, plan in open(dot, plan, drawnAfter: 0) }
        await pass(200)
        XCTAssertEqual(dot.flashes.count, 2)
        reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
    }

    func testNothingIsFetchedInFullScreen() async {
        await watching(old)
        dot.fullScreen = true
        dot.content = []
        dot.itemLabel = "Dot, 1 unread message"
        dot.onFlash = { [self] dot, plan in
            dot.content = old + [Real.dot(203, "by itself", 100)]
            defer { dot.content = [] }
            return open(dot, plan, drawnAfter: 0)
        }
        await pass(200)
        XCTAssertEqual(dot.flashes.count, 0)
        var reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
        XCTAssertEqual(reading.fetchWait, .fullScreen)
        dot.fullScreen = false
        await pass(20)
        XCTAssertEqual(dot.flashes.count, 1)
        reading = await latest()
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
        XCTAssertNil(reading.fetchWait)

        // Full screen begins between the two looks, or right before the press.
        dot.itemLabel = "Dot"
        await pass(20)
        dot.itemLabel = "Dot, 1 unread message"
        await pass(9)
        dot.fullScreenLooks = [false, true]
        await pass(5)
        XCTAssertEqual(dot.flashes.count, 1)
        dot.onFlash = { _, _ in DotFlashResult(isHeldBack: true) }
        await pass(20)
        reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
        XCTAssertEqual(reading.fetchWait, .fullScreen)

        // Switched off, nothing will come by itself.
        await agent.setOpensByItself(false)
        await pass(2)
        reading = await latest()
        XCTAssertNil(reading.fetchWait)
    }

    /// The user came back while the panel was looked for. The mark keeps its opening.
    func testFetchingWaitsForTheUserWhoIsBack() async {
        await watching(old)
        dot.content = []
        dot.itemLabel = "Dot, 1 unread message"
        dot.onFlash = { _, _ in DotFlashResult(isUserBack: true) }
        await pass(60)
        XCTAssertGreaterThan(dot.flashes.count, 1)
        var reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
        XCTAssertNil(reading.fetchWait, "not the full screen")
        let count = dot.flashes.count
        dot.onFlash = { [self] dot, plan in
            dot.content = old + [Real.dot(203, "by itself", 100)]
            defer { dot.content = [] }
            return open(dot, plan, drawnAfter: 0)
        }
        await pass(20)
        XCTAssertEqual(dot.flashes.count, count + 1)
        reading = await latest()
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
    }

    /// That opens nothing.
    func testPopUpIsReadInFullScreen() async {
        let stream = agent.readings()
        await watching(old)
        dot.fullScreen = true
        dot.showReply("done")
        await pass(30)
        XCTAssertEqual(dot.flashes.count, 0)
        let result = await stored(stream)
        XCTAssertEqual(result.archive.items.last?.text, "done")
    }

    /// Seen in the real app: YourTurnBar had just started and knew no message, and the keyboard was away for 6.9 s.
    func testFetchingWithoutHistoryIsShort() async {
        dot.itemLabel = "Dot, 1 unread message"
        await agent.setOpensByItself(true)
        var seconds: TimeInterval = 0
        dot.onFlash = { [self] dot, plan in
            dot.content = old
            defer { dot.content = [] }
            let result = open(dot, plan, drawnAfter: 0)
            seconds = result.keyboardSeconds
            return result
        }
        await agent.lookAgain()
        await pass(12)
        XCTAssertEqual(dot.flashes.count, 1)
        XCTAssertLessThan(seconds, 1)
        let reading = await latest()
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
    }

    func testNothingIsFetchedWhenItMustNot() async {
        func arrive(_ change: (FakeDot) -> Void) async {
            dot = FakeDot()
            agent = DotAgent(driver: dot)
            await watching(old)
            dot.content = []
            dot.itemLabel = "Dot, 1 unread message"
            change(dot)
            dot.onFlash = { [self] dot, plan in open(dot, plan, drawnAfter: 0) }
            await pass(40)
        }
        await arrive { _ in }
        XCTAssertEqual(dot.flashes.count, 1)
        await arrive { $0.idle = 3 }
        XCTAssertEqual(dot.flashes.count, 0)
        // Later is not too late.
        dot.idle = 100
        await pass(20)
        XCTAssertEqual(dot.flashes.count, 1)
        await arrive { $0.sound.anyoneRecords = true }
        XCTAssertEqual(dot.flashes.count, 0)
        await arrive {
            $0.isWarm = false; $0.content = [Shape.button(522, "Resume your dot", row: 44)]
        }
        XCTAssertEqual(dot.flashes.count, 0)
        // The user reads it there.
        await arrive { dot in dot.after(5) { $0.itemLabel = "Dot" } }
        XCTAssertEqual(dot.flashes.count, 0)
        await arrive { dot in
            dot.idle = 0;
            dot.after(5) {
                $0.windows = FakeDot.popUp; $0.keyboard = true
            };
            dot.after(8) {
                $0.windows = []; $0.keyboard = false; $0.idle = 100
            }
        }
        XCTAssertEqual(dot.flashes.count, 0)
        // Switched off.
        dot = FakeDot()
        agent = DotAgent(driver: dot)
        await watching(old)
        await agent.setOpensByItself(false)
        dot.itemLabel = "Dot, 1 unread message"
        await pass(60)
        XCTAssertEqual(dot.flashes.count, 0)
        await agent.setPace(.watching)
        await agent.setOpensByItself(true)
        await pass(30)
        XCTAssertEqual(dot.flashes.count, 0)
        await agent.setPace(.background)
        await pass(20)
        XCTAssertEqual(dot.flashes.count, 1)
    }

    /// The mark of a reply that was read in its pop-up stays on. A message without a pop-up changes only the number.
    func testSecondMessageUnderTheSameMark() async {
        await watching(old)
        dot.showReply("done")
        await pass(16)
        dot.hidePopUp()
        await pass(120)
        XCTAssertEqual(dot.flashes.count, 0, "that one was read")
        let stream = agent.readings()
        dot.itemLabel = "Dot, 2 unread messages"
        await pass(5)
        // Without the opening the hint is all there is, and it needs a change to be seen.
        let unread = await stored(stream).unread
        XCTAssertEqual(unread.suffix(2), [VendorUnread.none, .some])
        dot.onFlash = { [self] dot, plan in
            dot.content += [Real.dot(700, "by itself", 900)]
            return open(dot, plan, drawnAfter: 0)
        }
        await pass(10)
        XCTAssertEqual(dot.flashes.count, 1)
        let reading = await latest()
        XCTAssertEqual(reading.messages?.messages.last?.text, "by itself")
        XCTAssertEqual(reading.vendorUnread, VendorUnread.none)
    }

    /// Two replies with their pop-ups: the number goes up as well.
    func testNumberOfRepliesThatWereReadIsNoNews() async {
        await watching(old)
        for (index, text) in ["one", "two"].enumerated() {
            dot.showReply(text, id: 500 + UInt64(index) * 10)
            await pass(16)
            dot.hidePopUp()
            dot.itemLabel = "Dot, \(index + 1) unread message\(index == 0 ? "" : "s")"
            await pass(60)
        }
        XCTAssertEqual(dot.flashes.count, 0)
    }

    /// The locked screen, or a mark that comes back by itself: no opening every few seconds.
    func testOpeningsThatBringNothingAreRare() async {
        let cases: [(String, (FakeDot) -> DotFlashResult)] = [
            (
                "does not open",
                { dot in
                    dot.clock += 2.5; return DotFlashResult(opened: false)
                }
            ),
            (
                "mark comes back",
                { dot in
                    dot.clock += 7
                    dot.itemLabel = "Dot"
                    dot.after(5) { $0.itemLabel = "Dot, 1 unread message" }
                    return DotFlashResult(opened: true)
                }
            ),
            (
                "does not close",
                { dot in
                    dot.clock += 7
                    dot.windows = [DotWindow(number: 5, isOnDisplay: false)]
                    dot.keyboard = true
                    dot.itemLabel = "Dot"
                    dot.after(5) { $0.itemLabel = "Dot, 1 unread message" }
                    return DotFlashResult(opened: true, closed: false)
                }
            ),
        ]
        for (name, flash) in cases {
            dot = FakeDot()
            agent = DotAgent(driver: dot)
            await watching(old)
            dot.itemLabel = "Dot, 1 unread message"
            dot.onFlash = { dot, _ in flash(dot) }
            await pass(3600)
            XCTAssertLessThanOrEqual(dot.flashes.count, 6, name)
            XCTAssertGreaterThan(dot.flashes.count, 1, name)
            let reading = await latest()
            XCTAssertEqual(reading.vendorUnread, .some, name)
        }
    }

    func testNewMessageAfterAFruitlessOpeningIsFetchedSoon() async {
        await watching(old)
        dot.itemLabel = "Dot, 1 unread message"
        dot.onFlash = { dot, _ in
            dot.clock += 7
            return DotFlashResult(opened: true)
        }
        await pass(20)
        XCTAssertEqual(dot.flashes.count, 1)
        // A higher number.
        dot.itemLabel = "Dot, 2 unread messages"
        await pass(20)
        XCTAssertEqual(dot.flashes.count, 2)
        // The mark goes and comes: that may be the same one.
        dot.itemLabel = "Dot"
        await pass(5)
        dot.itemLabel = "Dot, 1 unread message"
        await pass(60)
        XCTAssertEqual(dot.flashes.count, 2)
        // After a reply that was read it is another one.
        dot.itemLabel = "Dot"
        await pass(5)
        dot.showReply("done")
        await pass(16)
        dot.hidePopUp()
        await pass(10)
        dot.itemLabel = "Dot"
        await pass(30)
        XCTAssertEqual(dot.flashes.count, 2)
        dot.itemLabel = "Dot, 1 unread message"
        await pass(20)
        XCTAssertEqual(dot.flashes.count, 3)
        // But not without end.
        for number in 2..<40 {
            dot.itemLabel = "Dot, \(number) unread messages"
            await pass(60)
        }
        XCTAssertEqual(dot.flashes.count, 6)
    }

    /// The message came after the pop-up of a reply had closed, so it had none.
    func testMessageRightAfterAReplyThatWasRead() async {
        await watching(old)
        dot.showReply("done")
        await pass(10)
        dot.hidePopUp()
        await pass(6)
        dot.onFlash = { [self] dot, plan in open(dot, plan, drawnAfter: 0) }
        dot.itemLabel = "Dot, 2 unread messages"
        await pass(15)
        XCTAssertEqual(dot.flashes.count, 1)
        let reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
    }

    // MARK: Buttons in a call

    /// The button for the way back is the proof, and it can be read only while the panel is open.
    func testMuteIsProvenInTheOpenPanel() async {
        dot.isWarm = false
        dot.itemLabel = "Dot, voice call"
        dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true)
        _ = await read()
        func press(_ value: String) async -> ActionOutcome {
            await agent.perform(
                FunctionRequest(
                    VendorFunction(id: .toggleMute, title: "", group: .call, isVerified: true), value: value, gesture: dot.gesture))
        }
        func muted() async -> Bool? { if case .inCall(_, let muted) = await read().activity { return muted } else { return nil } }
        dot.onFlash = { dot, plan in
            XCTAssertEqual(plan.button, "Mute microphone")
            XCTAssertEqual(plan.proof, "Unmute microphone")
            return DotFlashResult(opened: true, press: .success, isProven: true)
        }
        var outcome = await press("true")
        XCTAssertEqual(outcome, .done)
        var state = await muted()
        XCTAssertEqual(state, true)
        // It was so already: nothing is pressed.
        dot.onFlash = { _, _ in DotFlashResult(opened: true, isProven: true) }
        outcome = await press("true")
        XCTAssertEqual(outcome, .done)
        dot.onFlash = { _, plan in
            XCTAssertEqual(plan.proof, "Mute microphone")
            return DotFlashResult(opened: true, press: .success)
        }
        outcome = await press("false")
        guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
        state = await muted()
        XCTAssertNil(state, "nobody knows")
        dot.onFlash = { _, _ in DotFlashResult(opened: true) }
        outcome = await press("false")
        XCTAssertEqual(outcome, .notDone(AgentFailure(.controlNotFound)))
    }

    private func startCall() async {
        dot.isWarm = false
        dot.content = []
        dot.itemLabel = "Dot, voice call"
        dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true)
        await pass(5)
        dot.onFlash = { dot, plan in
            dot.clock += 1
            return DotFlashResult(opened: true, press: .success, isProven: plan.proof != nil)
        }
    }

    /// During a call the label does not say that our opening takes a mark away.
    func testMuteDoesNotSwallowAnUnreadMessage() async {
        await watching(old)
        dot.idle = 0
        dot.itemLabel = "Dot, 1 unread message"
        await pass(15)
        await startCall()
        await press(.toggleMute, "true")
        dot.itemLabel = "Dot"
        dot.isWarm = true
        dot.sound = DotAudio()
        await pass(15)
        let reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
    }

    /// "Muted" must never stand there while the microphone is live.
    func testStateOfTheCallIsUnknownAfterTheUserHadThePanelOpen() async {
        func muted() async -> Bool? { if case .inCall(_, let muted) = await latest().activity { return muted } else { return false } }
        await watching(old)
        await startCall()
        for keyboard in [false, true] {
            await press(.toggleMute, "true")
            var state = await muted()
            XCTAssertEqual(state, true)
            // Shorter than a second.
            var left = 0
            while left < 100, dot.windows.isEmpty {
                await agent.lookAgain(); dot.windows = FakeDot.popUp; dot.keyboard = keyboard; left += 1
            }
            let wait = await agent.pauseBeforeNextLook()
            XCTAssertLessThan(wait, 0.5)
            dot.pause(wait)
            await agent.lookAgain()
            dot.windows = []
            dot.keyboard = false
            await pass(5)
            state = await muted()
            XCTAssertEqual(state, keyboard ? nil : true)
        }
    }

    /// The row of the call that has ended starts with "Call " as well. It is in the list.
    func testNextCallStartsWhileTheLastOneIsInTheList() async {
        func inPanel(_ elements: [DotElement]) -> [DotElement] {
            elements.map {
                var element = $0; element.row = 43; return element
            }
        }
        let ended = Shape.button(300, "Call with Robin ended", size: CGSize(width: 272, height: 89), row: Real.list)
        let old = [Real.user(100, "question", 0), Real.dot(101, "answer", 50)]
        let page = Shape.page(inPanel(Shape.controls()) + old + [ended])
        XCTAssertEqual(page.callButton?.id, 63)
        XCTAssertEqual(page.messageRows.map(DotPage.author(of:)), [.user, .agent])
        // Not drawn, it may have no size: then the place decides.
        var scan = Shape.scan(inPanel(Shape.controls()) + old + [Shape.button(300, "Call with Robin ended", row: Real.list)])
        scan.sections = [[Real.list]]
        XCTAssertEqual(DotPage(scan, pid: 7).callButton?.id, 63)
        // Never that row instead of the button.
        XCTAssertNil(Shape.page(inPanel(Shape.controls().filter { $0.id != 63 }) + [ended]).callButton)
    }

    /// Without the real button the row must not become the button, nor give the Dot another name. Not drawn,
    /// it has no size, and it can stand in any part of the transcript.
    func testRowOfAnEndedCallIsNeverTheButton() async {
        func inPanel(_ elements: [DotElement]) -> [DotElement] {
            elements.map {
                var element = $0; element.row = 44; return element
            }
        }
        let talk = [Real.user(100, "question", 0), Real.group(110, 50, 60), Real.dot(111, "answer", 60, in: 110)]
        let cases: [(CGSize, UInt64, [[UInt64]], Bool)] = [
            (.zero, 75, [[60, 75]], false), (CGSize(width: 272, height: 56), 75, [[60, 75]], false),
            (CGSize(width: 272, height: 89), 75, [[60, 75]], false), (.zero, 60, [[60], [75]], true), (.zero, 60, [[60], [75]], false),
        ]
        for (size, row, sections, isThere) in cases {
            let ended = Shape.button(300, "Call with Robin ended", size: size, row: row)
            var scan = Shape.scan(inPanel(Shape.controls()).filter { isThere || $0.id != 63 } + talk + [ended])
            scan.sections = sections
            let page = DotPage(scan, pid: 7)
            XCTAssertEqual(page.callButton?.id, isThere ? 63 : nil)
            XCTAssertEqual(page.messageRows.map(DotPage.author(of:)), [.user, .agent])
        }
    }

    /// The opening can take 14 s. Nobody expects the microphone to go on that late.
    func testCallDoesNotStartLongAfterTheClick() async {
        dot.hidden = ["Call Robin"]
        dot.onFlash = { dot, _ in
            dot.clock += 14; dot.hidden = []; return DotFlashResult(opened: true)
        }
        dot.onPress = { dot, _ in dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true) }
        let outcome = await agent.perform(
            FunctionRequest(VendorFunction(id: .startCall, title: "", group: .call, isVerified: true), value: nil, gesture: dot.gesture))
        XCTAssertEqual(outcome, .notDone(AgentFailure(.gestureExpired)))
        XCTAssertEqual(dot.pressed, [])
    }

    /// Seen in the real app: everything was there but "Call Robin". It came with the next opening of the panel.
    func testMissingCallButtonIsFetched() async {
        dot.hidden = ["Call Robin"]
        let functions = await read().functions
        XCTAssertEqual(functions.first { $0.id == .startCall }?.sideEffect.kind, .flash)
        XCTAssertEqual(functions.first { $0.id == .startVendorDictation }?.sideEffect.kind, SideEffect.none.kind)
        dot.onPress = { dot, _ in
            dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true); dot.itemLabel = "Dot, voice call"
        }
        dot.onFlash = { dot, plan in
            XCTAssertTrue(plan.offScreen && plan.needsContent)
            XCTAssertNil(plan.button)
            dot.hidden = []
            return DotFlashResult(opened: true)
        }
        func start() async -> ActionOutcome {
            await agent.perform(
                FunctionRequest(VendorFunction(id: .startCall, title: "", group: .call, isVerified: true), value: nil, gesture: dot.gesture)
            )
        }
        var outcome = await start()
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.flashes.count, 1)
        XCTAssertEqual(dot.pressed, ["Call Robin"])
        // Gone only while the Dot was drawing.
        dot = FakeDot()
        agent = DotAgent(driver: dot)
        dot.onPress = { dot, _ in
            dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true); dot.itemLabel = "Dot, voice call"
        }
        dot.hidden = ["Call Robin"]
        dot.after(0.2) { $0.hidden = [] }
        outcome = await start()
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.flashes.count, 0)
        // It does not come: one opening, and nothing pressed.
        dot = FakeDot()
        agent = DotAgent(driver: dot)
        dot.hidden = ["Call Robin"]
        outcome = await start()
        XCTAssertEqual(outcome, .notDone(AgentFailure(.controlNotFound)))
        XCTAssertEqual(dot.flashes.count, 1)
        XCTAssertEqual(dot.pressed, [])
    }

    /// Hanging up right after another button, and while the status item does not answer.
    func testHangingUpIsAlwaysPossible() async {
        dot.isWarm = false
        dot.itemLabel = "Dot, voice call"
        dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true)
        _ = await read()
        dot.onFlash = { dot, plan in
            if plan.button == "End call" { dot.sound = DotAudio(); dot.itemLabel = "Dot" }
            return DotFlashResult(opened: true, press: .success, isProven: true)
        }
        func press(_ id: VendorFunctionID) async -> ActionOutcome {
            await agent.perform(
                FunctionRequest(VendorFunction(id: id, title: "", group: .call, isVerified: true), value: nil, gesture: dot.gesture))
        }
        let agent = agent, gesture = dot.gesture
        async let mute = agent.perform(
            FunctionRequest(VendorFunction(id: .toggleMute, title: "", group: .call, isVerified: true), value: "true", gesture: gesture))
        async let end = agent.perform(
            FunctionRequest(VendorFunction(id: .endCall, title: "", group: .call, isVerified: true), value: nil, gesture: gesture))
        let outcomes = await [mute, end]
        XCTAssertEqual(outcomes.last, .done)
        XCTAssertTrue(dot.flashes.contains { $0.button == "End call" })

        dot.itemLabel = "Dot, voice call"
        dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true)
        _ = await read()
        dot.itemLabel = nil
        let reading = await read()
        guard case .inCall = reading.activity else { return XCTFail("still in a call") }
        let outcome = await press(.endCall)
        XCTAssertEqual(outcome, .done)
    }

    /// The first of two openings takes the mark away. The second one still looks for the reply.
    func testSecondOpeningReadsWhatTheFirstOneMissed() async {
        _ = await read()
        dot.pids = [8]
        coldWithUnread()
        dot.clock += 60
        let rows = [Real.user(100, "question", 0), Real.dot(101, "answer", 50)]
        for comes in [false, true] {
            dot.onFlash = { dot, plan in
                XCTAssertFalse(plan.isEnough(nil, dot.itemLabel))
                dot.itemLabel = "Dot"
                guard !plan.offScreen else { return DotFlashResult(opened: true) }
                dot.isWarm = true
                return DotFlashResult(opened: true, messages: comes ? Shape.scan(Shape.controls() + rows) : nil)
            }
            guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("not ready") }
            let reading = await latest()
            XCTAssertEqual(reading.vendorUnread, comes ? VendorUnread.none : .some)
            dot.pids = [9]
            coldWithUnread()
        }
    }

    /// A reply before the restart of ChatGPT says nothing about the mark of the new helper.
    func testReplyReadBeforeARestartIsNoExcuse() async {
        await readOneReply()
        dot.pids = [8]
        coldWithUnread()
        _ = await read()
        flash(old)
        _ = await agent.prepare(.automatic)
        let reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
    }

    /// Nobody looked for half a minute: another pop-up may have come and gone.
    func testReplyReadBeforeABreakIsNoExcuse() async {
        await readOneReply()
        await agent.setPace(.resting)
        dot.clock += 30
        _ = await read()
        await agent.setPace(.background)
        dot.isWarm = false
        _ = await read()
        flash(old)
        _ = await agent.prepare(.automatic)
        let reading = await latest()
        XCTAssertEqual(reading.vendorUnread, .some)
    }

    func testWaitingForTheReplyEndsWithTheUserAndAfterThreeSeconds() {
        dot.content = old
        var start = dot.clock
        XCTAssertNotNil(dot.messages(7, full: true, openedAt: start) { _ in true })
        XCTAssertLessThan(dot.clock - start, 0.5)
        start = dot.clock
        XCTAssertNotNil(dot.messages(7, full: true, openedAt: start) { _ in false })
        XCTAssertEqual(dot.clock - start, 3, accuracy: 0.1)
        // The user comes back after half a second.
        start = dot.clock
        dot.after(0.5) { $0.idle = 0 }
        _ = dot.messages(7, full: true, openedAt: start) { _ in false }
        XCTAssertEqual(dot.clock - start, 0.5, accuracy: 0.1)
        // Every scan takes two seconds.
        dot.idle = 100
        dot.scanTime = 2
        start = dot.clock
        _ = dot.messages(7, full: true, openedAt: start) { _ in false }
        XCTAssertEqual(dot.clock - start, 3, accuracy: 0.1)
    }
}

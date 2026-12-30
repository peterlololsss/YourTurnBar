import AgentCore
import AXKit
import XCTest
@testable import DotAgent

/// Shapes of the real Dot, invented texts.
enum Shape {
    static let card = CGSize(width: 240, height: 32)
    static func composer(_ id: UInt64 = 79, _ text: String = "") -> DotElement {
        DotElement(id: id, node: AXNode("AXTextArea", text: text), isSettable: true)
    }
    static func row(_ id: UInt64, _ text: String, row: UInt64? = nil) -> DotElement {
        DotElement(id: id, node: AXNode("AXTextArea", text: text), row: row)
    }
    static func button(_ id: UInt64, _ label: String, enabled: Bool = true, size: CGSize = .zero, row: UInt64? = nil) -> DotElement {
        DotElement(id: id, node: AXNode("AXButton", label: label, isEnabled: enabled, size: size), row: row)
    }
    static func text(_ id: UInt64, _ text: String, row: UInt64? = nil) -> DotElement {
        DotElement(id: id, node: AXNode("AXStaticText", text: text), row: row)
    }
    /// A request as the real Dot draws it: a named group around the text and the buttons. The buttons get
    /// the ids after `id`.
    static func request(_ id: UInt64, _ text: String?, _ labels: [String], top: CGFloat = 0, row: UInt64? = 190) -> [DotElement] {
        func place(_ element: DotElement, _ top: CGFloat, _ size: CGSize) -> DotElement {
            var element = element
            element.top = top
            element.node.size = size
            return element
        }
        var parts = [place(DotElement(id: id + 50_000, node: AXNode("AXGroup", label: "Robin")), top, CGSize(width: 272, height: 142))]
        if let text { parts.append(place(self.row(id, text, row: row), top + 8, CGSize(width: 220, height: 40))) }
        for (index, label) in labels.enumerated() {
            parts.append(place(button(id + 1 + UInt64(index), label, row: row), top + 58 + 36 * CGFloat(index), card))
        }
        for index in parts.indices.dropFirst() { parts[index].bubble = id + 50_000 }
        return parts
    }
    /// The closed, warm panel.
    static func controls(_ draft: String = "") -> [DotElement] {
        [
            button(47, "Open Robin in ChatGPT"), text(50, "tip one"), button(54, "Dismiss shortcut tip"), composer(79, draft),
            button(59, "Add attachment"), button(60, "Dictate"), button(61, "Send", enabled: !draft.isEmpty),
            text(62, "Robin"), button(63, "Call Robin"),
        ]
    }
    static func scan(_ elements: [DotElement], complete: Bool = true) -> DotScan {
        DotScan(elements: elements.sorted { $0.id < $1.id }, isComplete: complete)
    }
    static func page(_ elements: [DotElement], complete: Bool = true) -> DotPage { DotPage(scan(elements, complete: complete), pid: 7) }
}

final class DotRecognizerTests: TimedTestCase {
    func testLabels() {
        XCTAssertEqual(DotLabel("Dot")?.unread, VendorUnread.none)
        for text in ["Dot, unread messages", "Dot, 1 unread message", "Dot, 2 unread messages", "Dot, more than 99 unread messages"] {
            XCTAssertEqual(DotLabel(text)?.unread, .some, text)
            XCTAssertEqual(DotLabel(text)?.inCall, false)
        }
        XCTAssertEqual(DotLabel("Dot, voice call")?.inCall, true)
        XCTAssertEqual(DotLabel("Dot, voice call")?.unread, .unknown)
        XCTAssertEqual(DotLabel("Dot, something new")?.unread, .unknown)
        XCTAssertNil(DotLabel("Dotted"))
        XCTAssertNil(DotLabel(""))
    }

    func testClosedWarmPanel() {
        let page = Shape.page(Shape.controls())
        XCTAssertTrue(page.isWarm)
        XCTAssertEqual(page.send?.id, 61)
        XCTAssertEqual(page.callButton?.id, 63)
        XCTAssertEqual(page.rows, [])
        XCTAssertEqual(page.cards, [])
    }

    func testMissingAndDoubleComposer() {
        let cold = Shape.page([Shape.text(50, "tip")])
        XCTAssertEqual(cold.composer, .missing)
        XCTAssertFalse(cold.isWarm)
        XCTAssertEqual(Shape.page(Shape.controls() + [Shape.composer(300)]).composer, .ambiguous)
    }

    func testPopUpReplyThatIsAlsoARow() {
        // The control's label keeps formatting marks that the message does not have.
        let page = Shape.page(
            Shape.controls() + [
                Shape.row(200, "Question one"), Shape.row(210, "Shall I run echo hello now?"),
                Shape.button(220, "Shall I run `echo hello` now?", size: CGSize(width: 340, height: 77)),
                Shape.button(221, "Expand transcript", size: CGSize(width: 340, height: 72)),
            ])
        XCTAssertEqual(page.popUpTexts, ["Shall I run echo hello now?"])
        XCTAssertEqual(page.popUpOnly, [])
    }

    func testPopUpReplyWithoutARow() {
        let page = Shape.page(
            Shape.controls() + [
                Shape.text(219, "new and done"), Shape.button(220, "`new` and done", size: CGSize(width: 340, height: 60)),
            ])
        XCTAssertEqual(page.popUpOnly, ["new and done"])
    }

    func testOpenPanelIsNoReply() {
        let page = Shape.page(
            Shape.controls() + [
                Shape.row(200, "old"),
                Shape.button(221, "Expand transcript", size: CGSize(width: 340, height: 72)),
            ])
        XCTAssertEqual(page.popUpTexts, [])
    }

    func testChoiceCard() throws {
        let page = Shape.page(Shape.controls() + Shape.request(200, "Which one?", ["A", "B"]))
        let card = try XCTUnwrap(page.cards.first)
        XCTAssertEqual(page.cards.count, 1)
        XCTAssertEqual(card.card.kind, .choice)
        XCTAssertEqual(card.card.body, "Which one?")
        XCTAssertEqual(card.card.options.map(\.label), ["A", "B"])
        XCTAssertTrue(card.card.options.allSatisfy { $0.isEnabled && $0.role == .choice })
        XCTAssertEqual(card.buttons["1"]?.id, 202)
        XCTAssertTrue(card.card.staysAfterAnswer)
    }

    /// Chinese labels: the Dot names its buttons in the language of the conversation.
    func testApprovalRoles() throws {
        let page = Shape.page(Shape.request(200, "May I?", ["批准运行", "拒绝", "始终允许"]))
        let card = try XCTUnwrap(page.cards.first?.card)
        XCTAssertEqual(card.kind, .approval)
        XCTAssertEqual(card.options.map(\.role), [.approve, .approveAlways, .deny])
        XCTAssertEqual(DotPage.role(of: "不批准"), .deny)
        XCTAssertEqual(DotPage.role(of: "允许，以后总是这样"), .approveAlways)
        XCTAssertEqual(DotPage.role(of: "A"), .choice)
    }

    /// Nobody may agree to something whose text is missing or could belong to another request.
    func testAgreeingNeedsItsOwnText() throws {
        let labels = ["Approve and Run", "Always allow", "Reject"]
        func options(_ elements: [DotElement]) throws -> [Bool] {
            try XCTUnwrap(Shape.page(Shape.controls() + elements).cards.first).card.options.map(\.isEnabled)
        }
        let all = Shape.request(200, "ls?", labels, top: 100)
        XCTAssertEqual(try options(all), [true, true, true])
        XCTAssertEqual(try options(Shape.request(200, nil, labels)), [false, false, true])
        XCTAssertEqual(try options(Shape.request(200, " ", labels)), [false, false, true])
        // The group is not there, or has no place: a first part of the text may be missing.
        XCTAssertEqual(try options(Array(all.dropFirst())), [false, false, true])
        var other = all
        other[0].top = nil
        XCTAssertEqual(try options(other), [false, false, true])
        // Buttons without a group belong to nobody: not to the only other text, and not to the one right above.
        other = Array(all.dropFirst())
        for index in other.indices { other[index].bubble = nil }
        XCTAssertEqual(try options(other), [false, false, true])
        other[0].node.label = "You: ls?"
        XCTAssertEqual(try options(other), [false, false, true])
        XCTAssertEqual(Shape.page(other).cards.first?.card.body, "")
        // The same for a choice: it can say "yes, run it".
        XCTAssertEqual(try options(Shape.request(200, "Go?", ["Yes, run it", "Cancel"])), [true, true])
        XCTAssertEqual(try options(Shape.request(200, nil, ["Yes, run it", "Cancel"])), [false, true])
    }

    func testAnswerThatIsCalledLikeAControl() throws {
        let page = Shape.page(Shape.controls("text") + Shape.request(200, "Send it?", ["Send", "Cancel"]))
        XCTAssertEqual(page.cards.first?.card.options.map(\.label), ["Send", "Cancel"])
        XCTAssertEqual(page.send?.id, 61)
    }

    func testLinkInAMessageIsNoControl() {
        var controls = Shape.controls()
        let link = DotElement(id: 300, node: AXNode("AXLink", label: "Call support"), row: 190, bubble: 299)
        XCTAssertEqual(Shape.page(controls + [link]).callButton?.id, 63)
        controls.removeAll { $0.id == 63 }
        XCTAssertNil(Shape.page(controls + [link]).callButton)
        var button = Shape.button(301, "Dictate", row: 190)
        button.bubble = 299
        XCTAssertEqual(Shape.page(controls + [button]).control("Dictate")?.id, 60)
    }

    func testMarkerAndDisabledButtonsAreNoCard() {
        // After a restart: disabled buttons and a small enabled marker with the same label.
        XCTAssertEqual(
            Shape.page([
                Shape.row(200, "May I?", row: 190),
                Shape.button(201, "Approve and Run", enabled: false, size: Shape.card, row: 190),
                Shape.button(203, "Approve and Run", size: CGSize(width: 61, height: 16), row: 190),
            ]).cards, [])
        // Before it: enabled buttons, and the chosen label as text on top of its button.
        let open = Shape.request(200, "Which one?", ["A", "B"])
        func marked(_ change: (inout DotElement) -> Void = { _ in }) -> [DotPage.Card] {
            var mark = open[2]
            mark.id = 230
            mark.node = AXNode("AXStaticText", text: "A", size: Shape.card)
            change(&mark)
            return Shape.page(open + [mark]).cards
        }
        XCTAssertEqual(marked(), [])
        // The same text somewhere else says nothing about this card.
        XCTAssertEqual(marked { $0.top! += 36 }.count, 1)
        XCTAssertEqual(marked { $0.bubble = 299 }.count, 1)
        XCTAssertEqual(marked { $0.row = 69 }.count, 1)
    }

    func testTwoCardsWithEqualButtons() {
        let page = Shape.page(Shape.request(200, "One?", ["Approve and Run"]) + Shape.request(300, "Two?", ["Approve and Run"], top: 200))
        XCTAssertEqual(page.cards.map(\.card.body), ["One?", "Two?"])
        XCTAssertTrue(page.cards.allSatisfy { $0.card.options[0].isEnabled })
        XCTAssertEqual(page.cards.map { $0.buttons["0"]?.id }, [201, 301])
        XCTAssertNotEqual(page.cards[0].card.id, page.cards[1].card.id)
        // Neither groups nor places: never guess, and refuse nothing by guessing either.
        let loose = Shape.page([Shape.button(201, "Reject", size: Shape.card), Shape.button(301, "Reject", size: Shape.card)]).cards
        XCTAssertTrue(loose.allSatisfy { $0.card.options.allSatisfy { !$0.isEnabled } })
    }

    func testTwoEqualButtonsInOneCard() {
        let page = Shape.page(Shape.request(200, "Which one?", ["A", "A"]))
        XCTAssertEqual(page.cards.first?.card.options.map(\.isEnabled), [false, false])
    }

    func testAnswerDoesNotChangeTheFingerprint() throws {
        func card(_ a: UInt64, _ b: UInt64, message: UInt64 = 200) throws -> ActionCard {
            var parts = Shape.request(200, "Which one?", ["A", "B"])
            (parts[1].id, parts[2].id, parts[3].id) = (message, a, b)
            return try XCTUnwrap(Shape.page(parts).cards.first?.card)
        }
        // The pressed A is drawn anew with a higher id than B.
        XCTAssertEqual(try card(201, 202).fingerprint, try card(260, 202).fingerprint)
        // The message as well.
        XCTAssertEqual(try card(201, 202).fingerprint, try card(201, 202, message: 300).fingerprint)
    }

    func testSendingIsSeen() {
        let page = Shape.page(Shape.controls() + [DotElement(id: 400, node: AXNode("AXBusyIndicator", label: "Approve and Run, Sending"))])
        XCTAssertEqual(page.sendingLabels, ["Approve and Run"])
    }
}

import AgentCore
@testable import AXKit
@testable import GeminiAgent
import XCTest

/// Trees with the shape that was read from Gemini 1.159.5, with invented text. Nothing here touches Gemini.
/// The height of a row stands for its element id.
final class GeminiAgentTests: XCTestCase {
    // MARK: Building blocks

    private func row(_ text: String, width: CGFloat = 575, id: Int = 0, children: [AXNode] = []) -> AXNode {
        AXNode("AXButton", text: text, size: CGSize(width: width, height: CGFloat(id)), children: children)
    }
    private func thumbs() -> [AXNode] {
        ["up", "down"].map { AXNode("AXButton", label: "Good response", identifier: "your_gemini_reply_reaction_thumbs_" + $0) }
    }
    private func agent(_ text: String, id: Int = 0) -> [AXNode] { [row(text, width: 300, id: id)] + thumbs() }
    private var typing: AXNode { AXNode("AXButton", label: "Thinking…", identifier: "your_gemini_typing_indicator") }
    private func button(_ label: String, enabled: Bool = true) -> AXNode { AXNode("AXButton", label: label, isEnabled: enabled) }
    private func words(_ text: String) -> AXNode { AXNode("AXStaticText", text: text) }
    private func choice(_ title: String, _ options: [String], last: String = "Skip", id: Int = 0, field: String = "") -> AXNode {
        AXNode(
            "AXButton", size: CGSize(width: 543, height: id),
            children: [AXNode("AXHeading", label: title)] + options.map { button($0) }
                + [AXNode("AXTextField", label: "Add something else", text: field), button(last)])
    }
    private func request(
        _ content: [AXNode], _ labels: [String] = ["Don't allow", "Allow once", "Always allow"], label: String = "", id: Int = 70
    ) -> AXNode {
        AXNode("AXButton", label: label, size: CGSize(width: 543, height: id), children: content + labels.map { button($0) })
    }
    private func page(_ rows: [AXNode]?, composer: String? = "", working: Bool = false, extra: [AXNode] = []) -> AXNode {
        var kids = [
            AXNode("AXButton", label: "Agent", identifier: "your_gemini_current_task_pill_accessibility", isEnabled: working),
            AXNode("AXButton", label: "Gemini", text: "Resting", identifier: "your_gemini_presence_spark"), button("Attach"),
        ]
        if let composer { kids.append(AXNode("AXScrollArea", children: [AXNode("AXTextArea", label: "Ask Gemini", text: composer)])) }
        if composer?.isEmpty == false { kids.append(AXNode("AXButton", label: "Send", identifier: "your_gemini_send_button")) }
        if working { kids.append(AXNode("AXButton", label: "Stop", identifier: "your_gemini_stop_button")) }
        if let rows {
            kids.append(
                AXNode(
                    "AXScrollArea",
                    children: [
                        AXNode(
                            "AXOpaqueProviderGroup", subrole: "AXOpaqueProviderList", size: CGSize(width: 575, height: 400), children: rows)
                    ]))
        }
        return AXNode("AXGroup", subrole: "AXHostingView", children: kids + extra)
    }
    private func read(_ root: AXNode, sheet: Bool = false) -> GeminiPage {
        GeminiRecognizer.read(root, process: "7", hasSheet: sheet, id: { $0.size.height > 0 ? UInt64($0.size.height) : nil })
    }
    private func turns(_ rows: [AXNode]) -> [GeminiTurn] { read(page(rows)).turns ?? [] }
    private func turn(_ author: MessageAuthor, _ text: String, _ id: UInt64? = nil) -> GeminiTurn {
        GeminiTurn(author: author, text: text, id: id)
    }

    // MARK: Conversation

    func testAuthors() {
        let link = AXNode("AXLink", label: "example")
        let answered = AXNode("AXButton", label: "Which one?", children: [button("A")])
        XCTAssertEqual(
            turns(
                [words("Today 9:00"), row("a question"), row("short start", width: 543), row("long rest", width: 483, children: [link])]
                    + thumbs()
                    + [answered, row("A"), row("nobody knows", width: 200), typing]),
            [
                turn(.user, "a question"), turn(.agent, "short start"), turn(.agent, "long rest"), turn(.user, "A"),
                turn(.unknown, "nobody knows"),
            ])
        // The reactions decide, but only for the row directly above.
        XCTAssertEqual(turns([row("wide")] + thumbs()), [turn(.agent, "wide")])
        XCTAssertEqual(
            turns([row("mine"), words("9:01"), row("yours", width: 300)] + thumbs()), [turn(.user, "mine"), turn(.agent, "yours")])
    }

    /// While the window is resized a row can be wider than the list for a moment. Whose it is, nobody knows.
    func testRowsWiderThanTheListAreNobodys() {
        XCTAssertEqual(
            turns([row("earlier", width: 700), row("answer", width: 300)] + thumbs() + [row("do it", width: 700)] + thumbs()),
            [turn(.unknown, "earlier"), turn(.agent, "answer"), turn(.unknown, "do it")])
    }

    func testRecognizedNativeConfirmationPreviewsTheCardWithoutAcceptingReplies() throws {
        let collapsed = AXNode("AXButton", label: "Previously handled", identifier: "remy_confirmation_card_collapsed_row")
        var confirmation = AXNode(
            "AXButton", identifier: "remy_confirmation_card",
            children: [
                AXNode("AXHeading", label: "Check the form", identifier: "remy_confirmation_card_header"),
                AXNode("AXButton", label: "Send to the external site", identifier: "remy_confirmation_card_body"),
                AXNode("AXStaticText", text: "The site will receive the form.", identifier: "remy_confirmation_card_disclaimer"),
                AXNode("AXButton", label: "Allow once", identifier: "remy_confirmation_card_action_button"),
                AXNode("AXButton", label: "Don't allow", identifier: "remy_confirmation_card_action_button"),
            ])
        let result = read(page(agent("The form is prepared.") + [collapsed, confirmation]))
        let card = try XCTUnwrap(result.cards.first?.card)
        XCTAssertEqual(result.cards.count, 1)
        XCTAssertEqual(card.kind, .handOff)
        XCTAssertEqual(card.title, "Check the form")
        XCTAssertEqual(card.body, "Send to the external site\nThe site will receive the form.")
        XCTAssertEqual(card.handOffFunction, .openVendor)
        XCTAssertTrue(card.options.isEmpty)
        XCTAssertEqual(result.turnsAboveCard, 1)
        XCTAssertEqual(GeminiAgent.status(result, isComplete: true, busySince: nil).gate, .unavailable)
        XCTAssertEqual(GeminiAgent.refusal(toSendIn: result, isComplete: true, isBusy: false, evenIfBusy: true)?.code, .userMustFinish)
        confirmation.children[3].isEnabled = false
        let closed = read(page([collapsed, confirmation]))
        let reference = try XCTUnwrap(closed.cards.first?.card)
        XCTAssertEqual(closed.cards.count, 1)
        XCTAssertEqual(reference.kind, .reference)
        XCTAssertEqual(reference.title, card.title)
        XCTAssertEqual(reference.body, card.body)
        XCTAssertTrue(reference.options.isEmpty)
        XCTAssertNil(reference.handOffFunction)
        XCTAssertFalse(closed.hasPendingConfirmation)
        XCTAssertEqual(GeminiAgent.status(closed, isComplete: true, busySince: nil).gate, .open)
        var state = AgentState(identity: .gemini)
        state.cards = [CardState(card: reference, firstSeenAt: Date())]
        XCTAssertTrue(AttentionRules.derive(state).isEmpty)
    }

    func testNativeLinksAndParagraphsReachTheTranscriptWithoutChangingTheMessageText() throws {
        let first = try XCTUnwrap(URL(string: "https://example.com/guide"))
        let second = try XCTUnwrap(URL(string: "https://example.com/reference"))
        let text = "Open \u{FFFC}the guide or \u{FFFC}the reference.\n\nThe second paragraph stays separate."
        let links = [
            AXNode("AXImage", subrole: "AXTextAttachment"),
            AXNode("AXLink", subrole: "AXTextLink", label: "the guide", link: first),
            AXNode("AXLink", subrole: "AXTextLink", label: "the reference", link: second),
        ]
        let result = read(page([row(text, width: 543, children: links)] + thumbs()))
        var transcript = GeminiTranscript()
        let reading = GeminiAgent.content(result, isComplete: true, transcript: &transcript, now: Date()).messages
        let message = try XCTUnwrap(reading?.messages.first)
        XCTAssertEqual(message.author, .agent)
        XCTAssertEqual(message.text, text)
        let blocks = try XCTUnwrap(message.layout?.blocks)
        XCTAssertEqual(blocks.count, 2)
        guard case .paragraph(let firstParagraph) = blocks[0] else { return XCTFail("Missing the first paragraph") }
        XCTAssertEqual(firstParagraph.compactMap(\.safeLink), [first, second])
        XCTAssertEqual(firstParagraph.map(\.text).joined(), "Open the guide or the reference.")
        XCTAssertEqual(blocks[1], .paragraph([MessageSpan("The second paragraph stays separate.")]))
    }

    func testNativeHeadingAndCodeUseTheSharedPresentation() throws {
        let header = "Summary"
        let code = "let result = 1\n\n    print(result)"
        let raw = header + "\n\n" + code
        let native = NSMutableAttributedString(string: raw)
        let font = NSAttributedString.Key("AXFont")
        native.addAttribute(
            font, value: ["AXFontName": "Test-Bold", "AXFontSize": 24],
            range: NSRange(location: 0, length: header.utf16.count))
        native.addAttribute(
            font, value: ["AXFontName": "Menlo-Regular", "AXFontSize": 16],
            range: NSRange(location: header.utf16.count + 2, length: code.utf16.count))
        let layout = try XCTUnwrap(GeminiMessageLayout.make(raw, attributed: native, links: []))
        XCTAssertEqual(layout.blocks, [.heading([MessageSpan(header, bold: true)], level: 2), .code(code, language: nil)])
    }

    func testBusy() {
        XCTAssertFalse(read(page([])).isWorking)
        // The spark says `Resting` in both.
        XCTAssertTrue(read(page([], working: true)).isWorking)
        XCTAssertTrue(read(page([row("hello"), typing])).isWorking)
    }

    func testAFailedMessage() {
        XCTAssertTrue(read(page([row("hello"), button("Retry failed message")])).hasFailedMessage)
        XCTAssertTrue(read(page([row("hello"), words("Failed to send")])).hasFailedMessage)
        XCTAssertFalse(read(page([row("hello"), words("Failed to send"), row("again")])).hasFailedMessage)
        XCTAssertFalse(read(page([row("hello")] + agent("Failed to send"))).hasFailedMessage)
    }

    private func texts(_ transcript: inout GeminiTranscript, _ rows: [AXNode], _ working: Bool, _ now: Date) -> [String] {
        GeminiAgent.content(read(page(rows, working: working)), isComplete: true, transcript: &transcript, now: now).messages?.messages.map(
            \.text) ?? []
    }

    /// Gemini can pause in the middle of a row for longer than any time that we could wait.
    func testTheRowThatIsBeingWrittenWaitsForTheEnd() {
        var transcript = GeminiTranscript()
        let start = Date()
        func look(_ rows: [AXNode], _ working: Bool, _ seconds: TimeInterval) -> [String] {
            texts(&transcript, rows, working, start + seconds)
        }
        let old = agent("old", id: 1) + [row("question", id: 2)]
        XCTAssertEqual(look(old, true, 0), ["old", "question"])
        for second in 1...30 { XCTAssertEqual(look(old + agent("I looked at", id: 3), true, TimeInterval(second)), ["old", "question"]) }
        XCTAssertTrue(transcript.isWaiting)
        // Another row follows, so the first one is finished.
        let both = old + [row("I looked at it.", width: 300, id: 3), row("More", width: 300, id: 4)] + thumbs()
        XCTAssertEqual(look(both, true, 31), ["old", "question"])
        XCTAssertEqual(look(both, true, 33), ["old", "question", "I looked at it."])
        XCTAssertEqual(look(both, true, 60), ["old", "question", "I looked at it."])
        XCTAssertEqual(look(both, false, 61), ["old", "question", "I looked at it.", "More"])
        XCTAssertFalse(transcript.isWaiting)
        // Busy again: what was reported does not go away.
        XCTAssertEqual(look(both, true, 62), ["old", "question", "I looked at it.", "More"])
    }

    /// Gemini can stay busy until the card is answered.
    func testAnOpenCardEndsTheRowAboveIt() {
        var transcript = GeminiTranscript()
        let start = Date(), card = choice("Which one?", ["A"], id: 9)
        let above = [row("question", id: 2)] + agent("Two ways.", id: 3) + [card]
        XCTAssertEqual(texts(&transcript, above, true, start), ["question"])
        XCTAssertEqual(texts(&transcript, above, true, start + 2), ["question", "Two ways."])
        // A card further up says nothing about the row that is written now.
        var other = GeminiTranscript()
        let below = [row("question", id: 2), card] + agent("Meanwhile I", id: 3)
        for second in 0...10 { XCTAssertEqual(texts(&other, below, true, start + TimeInterval(second)), ["question"]) }
    }

    func testOnlyTheEndIsReported() {
        var transcript = GeminiTranscript()
        let rows = (0..<100).map { turn(.user, "\($0)") }
        let messages = transcript.window(rows, isWorking: false, now: Date()).messages
        XCTAssertEqual(messages.count, 60)
        XCTAssertEqual(messages.last?.text, "99")
    }

    func testAnArrivalIsReportedOnce() {
        var transcript = GeminiTranscript()
        let now = Date()
        func arrives(_ turns: [GeminiTurn], _ working: Bool = false) -> Bool {
            transcript.window(turns, isWorking: working, now: now).newArrival
        }
        let first = [turn(.user, "a", 1), turn(.agent, "OK", 2), turn(.user, "b", 3)]
        XCTAssertFalse(arrives(first, true), "nothing is known about the first look")
        XCTAssertTrue(arrives(first + [turn(.agent, "OK", 4)]))
        XCTAssertFalse(arrives(first + [turn(.agent, "OK", 4)]))
        // Without having been busy, and drawn anew.
        XCTAssertFalse(arrives(first + [turn(.agent, "OK", 4), turn(.agent, "OK", 5)]))
        XCTAssertFalse(arrives(first + [turn(.agent, "OK", 4), turn(.agent, "OK", 5)], true))
        XCTAssertFalse(arrives(first + [turn(.agent, "OK", 4), turn(.agent, "OK", 6)]))
    }

    /// A message was lost that went out before the answer to the one before had begun.
    func testBusyFromTheMessageToTheAnswer() {
        let start = Date()
        var busy = GeminiBusy()
        func since(_ rows: [AXNode], _ seconds: TimeInterval, working: Bool = false) -> TimeInterval? {
            busy.read(read(page(rows, working: working)), now: start + seconds)
            return busy.since?.timeIntervalSince(start)
        }
        XCTAssertNil(since(agent("old"), 0))
        busy.expectAnswer(start + 1)
        XCTAssertEqual(since(agent("old"), 1), 1, "not on the page yet")
        XCTAssertEqual(since(agent("old") + [row("mine")], 7), 1, "no answer yet")
        XCTAssertEqual(since(agent("old") + [row("mine")] + agent("new"), 9, working: true), 1)
        XCTAssertNil(since(agent("old") + [row("mine")] + agent("new"), 12))
        XCTAssertEqual(since([row("mine")], 20), 20)
        XCTAssertNil(since([row("mine")], 81), "it will not answer any more")
        XCTAssertNil(since([row("other"), choice("Which?", ["A"])], 90), "a card is an answer")
    }

    // MARK: Cards

    func testChoice() {
        let cards = read(page([choice("Which one?", ["A", "B"], id: 9)], working: true)).cards
        XCTAssertEqual(
            cards.map(\.card),
            [
                ActionCard(
                    id: "7.9", kind: .choice, title: "", body: "Which one?",
                    options: [
                        CardOption(id: "0", label: "A", role: .choice), CardOption(id: "1", label: "B", role: .choice),
                        CardOption(id: "skip", label: "Skip", role: .choice),
                    ], staysAfterAnswer: false)
            ])
        XCTAssertNil(cards[0].submit)
        let half = read(page([choice("Which one?", ["A", "B"], last: "Submit", id: 9)])).cards[0]
        XCTAssertEqual(half.card.options.map(\.label), ["A", "B"])
        XCTAssertNotNil(half.submit)
        // Without element ids.
        let equal = read(page([choice("Which one?", ["A"]), choice("Which one?", ["A"])])).cards.map(\.card.id)
        XCTAssertEqual(Set(equal).count, 2)
        XCTAssertEqual(read(page([choice("Which one?", ["A"], last: "Submit"), choice("Which one?", ["A"])])).cards.map(\.card.id), equal)
    }

    func testChoiceKeepsItsExplanatoryTextAndNativeLink() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/terms"))
        var question = choice("Which plan?", ["Preview", "Continue"], id: 9)
        question.children.insert(AXNode("AXLink", label: "Review the terms", link: url), at: 1)
        let card = try XCTUnwrap(read(page([question])).cards.first?.card)
        XCTAssertEqual(card.body, "Which plan?\nReview the terms")
        XCTAssertEqual(
            card.bodyLayout?.blocks,
            [
                .heading([MessageSpan("Which plan?")], level: 3),
                .paragraph([MessageSpan("Review the terms", link: url)]),
            ])
        XCTAssertFalse(card.isQuickReply)
        XCTAssertEqual(card.options.map(\.label), ["Preview", "Continue", "Skip"])
    }

    func testAnAnsweredCardIsNoCard() {
        XCTAssertTrue(read(page([AXNode("AXButton", label: "Which one?", children: [button("A")]), button("Which one?")])).cards.isEmpty)
        XCTAssertTrue(read(page([AXNode("AXButton", children: [AXNode("AXImage", label: "picture")])])).cards.isEmpty)
    }

    // MARK: Buttons without a known meaning. No real sample exists, so the shapes are invented.

    func testButtonsOfOtherRowsAreLeftToGemini() {
        let group = AXNode("AXGroup", children: [words("Connect your calendar?"), button("Connect")])
        let menu = AXNode("AXButton", size: CGSize(width: 543, height: 9), children: [AXNode("AXPopUpButton", label: "Pick one")])
        let result = read(page([row("do it", id: 1), group, menu]))
        XCTAssertTrue(result.cards.isEmpty)
        XCTAssertEqual(result.handOffs.map(\.body), ["Connect your calendar?\nConnect", "Pick one"])
        XCTAssertTrue(result.handOffs.allSatisfy { $0.kind == .handOff && $0.options.isEmpty })
        XCTAssertEqual(refusal(GeminiAgent.option(for: answer(result.handOffs[0], "0"), in: result, now: Date())), .cardGone)
        // Older turns.
        XCTAssertTrue(read(page([row("do it", id: 1), group, menu, row("yes", id: 10)])).handOffs.isEmpty)
    }

    func testAButtonInTheTextOfAMessageAsksNothing() {
        let sources = AXNode("AXButton", label: "Sources", size: CGSize(width: 80, height: 28))
        let result = read(page([row("do it", id: 1), row("Here.", width: 300, id: 9, children: [sources])] + thumbs()))
        XCTAssertTrue(result.handOffs.isEmpty)
        XCTAssertEqual(result.turns?.last?.text, "Here. Sources")
    }

    func testToolsLinksAndAttachmentsAreNotLeftToGemini() {
        let link = AXNode("AXLink", label: "site", children: [button("site")])
        let picture = AXNode("AXButton", label: "photo.png", children: [AXNode("AXImage")])
        let copy = AXNode("AXButton", label: "Copy code", size: CGSize(width: 24, height: 24))
        let more = AXNode("AXButton", label: "More", identifier: "your_gemini_reply_more")
        for own in [[link], [picture], [copy], [more], [button("Done", enabled: false)], [AXNode("AXGroup", children: [copy, link])]] {
            XCTAssertTrue(
                read(page([row("do it", id: 1), row("Here you are.", width: 300, id: 9, children: own)] + thumbs())).handOffs.isEmpty)
        }
        // The user's own file.
        XCTAssertTrue(read(page([row("look", id: 1, children: [button("notes.txt")]), typing])).handOffs.isEmpty)
    }

    /// A label means that a card was answered. Only if nothing of the user follows it, that is not certain.
    func testACardWithALabelIsLeftToGeminiUntilTheAnswerIsThere() {
        let card = AXNode("AXButton", label: "Which one?", size: CGSize(width: 543, height: 9), children: [button("A"), button("B")])
        let open = read(page([row("do it", id: 1), card])).handOffs
        XCTAssertEqual(open.map(\.title), ["Which one?"])
        XCTAssertEqual(open.map(\.body), ["A\nB"])
        XCTAssertTrue(read(page([row("do it", id: 1), card, row("A", id: 10)])).handOffs.isEmpty)
        // Gemini went on without an answer.
        XCTAssertTrue(read(page([row("do it", id: 1), card, row("Fine, I go on.", width: 300, id: 11)] + thumbs())).handOffs.isEmpty)
        XCTAssertTrue(read(page([card])).handOffs.isEmpty)
        let now = Date()
        var watch = GeminiHandOffs()
        // Not read, and not "nothing there": it may have been put aside before.
        XCTAssertNil(watch.added(open, to: [], now: now))
        XCTAssertNil(watch.added(open, to: [], now: now + 2.9))
        XCTAssertEqual(watch.added(open, to: [], now: now + 3), open)
        XCTAssertEqual(watch.added([], to: [], now: now + 4), [])
        XCTAssertNil(watch.added(open, to: [], now: now + 5))
    }

    private func answer(_ card: ActionCard, _ option: String, twice: Bool = false) -> CardAnswer {
        CardAnswer(card: card, optionID: option, gesture: UserGesture(), confirmedTwice: twice)
    }
    private func refusal<T>(_ result: Result<T, AgentFailure>) -> AgentFailure.Code? {
        if case .failure(let failure) = result { return failure.code }
        return nil
    }

    func testApproval() {
        let page = read(
            page([
                request(
                    [AXNode("AXHeading", label: "Create a file"), words("notes.txt"), words("notes.txt")],
                    ["Don\u{2019}t allow", "Allow once", "Always allow"])
            ]))
        let card = page.cards[0].card
        XCTAssertEqual(card.kind, .approval)
        XCTAssertEqual(card.body, "Create a file\nnotes.txt")
        XCTAssertEqual(card.options.map(\.role), [.deny, .approve, .approveAlways])
        XCTAssertTrue(card.options.allSatisfy(\.isEnabled))
        XCTAssertNil(refusal(GeminiAgent.option(for: answer(card, "approve"), in: page, now: Date())))
        XCTAssertEqual(refusal(GeminiAgent.option(for: answer(card, "approveAlways"), in: page, now: Date())), .needsSecondClick)
        XCTAssertNil(refusal(GeminiAgent.option(for: answer(card, "approveAlways", twice: true), in: page, now: Date())))
    }

    /// Whatever is missing: no approving button works, neither in the panel nor here. Denying always does.
    func testAnApprovalWithoutWordsIsNeverOnOffer() {
        // The words on the buttons themselves say nothing about the request.
        let wordy = AXNode("AXButton", label: "Allow once", children: [words("Allow once")])
        let contents: [[AXNode]] = [[], [words("")], [words("  \n ")], [AXNode("AXHeading")], [button("Show details")]]
        var rows = contents.map { request($0) }
        rows.append(AXNode("AXButton", size: CGSize(width: 543, height: 70), children: [button("Deny"), wordy]))
        for row in rows {
            let page = read(page([row])), card = page.cards[0].card
            XCTAssertEqual(card.kind, .approval)
            XCTAssertEqual(card.body, "")
            for option in card.options {
                let code = refusal(GeminiAgent.option(for: answer(card, option.id, twice: true), in: page, now: Date()))
                XCTAssertEqual(option.isEnabled, option.role == .deny)
                XCTAssertEqual(code == nil, option.role == .deny, "\(option.role)")
            }
            // Even if somebody switches the button on again.
            var forged = card
            for index in forged.options.indices { forged.options[index].isEnabled = true }
            XCTAssertEqual(CardGuard.refusal(answer(card, "approve"), current: forged, now: Date())?.code, .detailsHidden)
        }
    }

    /// What decides may stand in any kind of element.
    func testAnApprovalShowsEveryWord() {
        let heading = AXNode("AXHeading", label: "Permission needed")
        for role in ["AXGroup", "AXLink", "AXImage"] {
            let card = read(page([request([heading, AXNode(role, label: "Delete files", text: "in Documents")])])).cards[0].card
            XCTAssertEqual(card.kind, .approval)
            XCTAssertEqual(card.body, "Permission needed\nDelete files\nin Documents", role)
        }
        let both = read(page([request([AXNode("AXStaticText", label: "Delete files", text: "in Documents")])])).cards[0].card
        XCTAssertEqual(both.body, "Delete files\nin Documents")
        // Only the name of a picture does not say what is allowed.
        XCTAssertEqual(read(page([request([AXNode("AXImage", label: "icon")])])).cards[0].card.kind, .handOff)
    }

    func testWordsWithoutAPlaceAreLeftToGemini() {
        let heading = AXNode("AXHeading", label: "Permission needed")
        for odd in [
            AXNode("AXUnknown", label: "Delete all"), AXNode("AXCheckBox", label: "For all sites"),
            AXNode("AXPopUpButton", text: "Everything"),
        ] {
            let card = read(page([request([heading, odd])])).cards[0].card
            XCTAssertEqual(card.kind, .handOff, odd.role)
            XCTAssertTrue(card.options.isEmpty)
            XCTAssertTrue(card.body.contains(odd.label + odd.text))
        }
        // A button that says more than its name.
        let wide = AXNode("AXButton", label: "Allow once", children: [words("Allow once"), words("for all files")])
        let row = AXNode("AXButton", size: CGSize(width: 543, height: 70), children: [heading, button("Deny"), wide])
        XCTAssertEqual(read(page([row])).cards[0].card.kind, .handOff)
    }

    func testHiddenDetails() {
        for label in ["Show details", "See more"] {
            let card = read(page([request([words("Create a file"), button(label)])])).cards[0]
            XCTAssertEqual(card.card.details, .collapsed)
            XCTAssertEqual(card.disclosure?.label, label)
            XCTAssertEqual(card.card.options.filter(\.isEnabled).map(\.role), [.deny])
        }
        let open = read(page([request([words("Create a file"), words("notes.txt"), button("Hide details")])])).cards[0]
        XCTAssertEqual(open.card.details, CardDetails.none)
        XCTAssertTrue(open.card.options.allSatisfy(\.isEnabled))
    }

    func testWhatIsNotKnownIsLeftToGemini() {
        let secret = AXNode("AXTextField", subrole: "AXSecureTextField")
        let rows = [
            request([words("Buy it")], ["Don't allow", "Allow once", "Check out"]),
            request([words("One of two")], ["Deny", "Allow", "Next"]),
            request([words("x")], ["Deny", "Allow", "Something new"]), request([words("x")], ["Deny", "Allow", "Allow once"]),
            request([words("x"), secret], ["Deny", "Allow"]), request([words("x")], ["Allow"]), request([words("x")], ["Send"]),
            request([words("x")], ["Continue in browser"]), request([words("x")], ["Deny", "Allow"], label: "Answered?"),
            choice("Pay?", ["Set up purchase", "No"]), choice("", ["A"]), choice("Allow it?", ["Always allow", "No"]),
        ]
        for row in rows {
            let card = read(page([row])).cards.first?.card
            XCTAssertEqual(card?.kind, .handOff)
            XCTAssertEqual(card?.options, [])
            XCTAssertEqual(card?.handOffFunction, .openVendor)
        }
    }

    func testASheet() {
        let pages = [
            read(page([]), sheet: true), read(page([], extra: [AXNode("AXSheet")])),
            read(page([], extra: [AXNode("AXGroup", identifier: "your_gemini_payment_authorization_sheet")])),
        ]
        for page in pages {
            XCTAssertEqual(page.cards.map(\.card.kind), [.handOff])
            XCTAssertEqual(GeminiAgent.status(page, isComplete: true, busySince: nil).gate, .locked(.blocked(.dialog(title: ""))))
            XCTAssertEqual(GeminiAgent.refusal(toSendIn: page, isComplete: true, isBusy: false, evenIfBusy: true)?.code, .dialogOpen)
        }
    }

    // MARK: Answering

    func testSubmitOnlyForTheWantedOption() {
        let shown = read(page([choice("Which one?", ["A", "B"], id: 9)])).cards[0].card
        func submit(_ row: AXNode, _ selected: Set<String>, sheet: Bool = false) -> AgentFailure.Code? {
            refusal(GeminiAgent.submit("0", of: shown, in: read(page([row]), sheet: sheet)) { selected.contains($0.label) })
        }
        let ready = choice("Which one?", ["A", "B"], last: "Submit", id: 9)
        XCTAssertNil(submit(ready, ["A"]))
        XCTAssertEqual(submit(ready, []), .controlNotFound)
        XCTAssertEqual(submit(ready, ["A", "B"]), .cardChanged)
        XCTAssertEqual(submit(ready, ["B"]), .cardChanged)
        XCTAssertEqual(submit(choice("Which one?", ["A", "B"], id: 9), ["A"]), .controlNotFound)
        XCTAssertEqual(submit(choice("Which two?", ["A", "B"], last: "Submit", id: 9), ["A"]), .cardChanged)
        XCTAssertEqual(submit(choice("Which one?", ["A", "C"], last: "Submit", id: 9), ["A"]), .cardChanged)
        XCTAssertEqual(submit(choice("Which one?", ["A", "B"], last: "Submit", id: 10), ["A"]), .cardGone)
        XCTAssertEqual(submit(choice("Which one?", ["A", "B"], last: "Submit", id: 9, field: "mine"), ["A"]), .foreignDraft)
        XCTAssertEqual(submit(ready, ["A"], sheet: true), .dialogOpen)
        XCTAssertEqual(refusal(GeminiAgent.submit("0", of: shown, in: read(page([ready]))) { _ in nil }), .cannotRead)
    }

    func testAChangedCardIsNotAnswered() {
        let card = read(page([choice("Which one?", ["A", "B"], id: 9)])).cards[0].card
        func first(_ rows: [AXNode]) -> AgentFailure.Code? {
            refusal(GeminiAgent.option(for: answer(card, "0"), in: read(page(rows)), now: Date()))
        }
        XCTAssertNil(first([choice("Which one?", ["A", "B"], id: 9)]))
        XCTAssertEqual(first([]), .cardGone)
        XCTAssertEqual(first([choice("Which one?", ["B", "A"], id: 9)]), .cardChanged)
        XCTAssertEqual(
            refusal(
                GeminiAgent.option(
                    for: answer(card, "0"), in: read(page([choice("Which one?", ["A", "B"], id: 9)])),
                    now: Date() + 60)), .gestureExpired)
    }

    // MARK: Status

    private func status(_ root: AXNode, isComplete: Bool = true, busy: Date? = nil) -> (
        link: AgentLink, gate: SendGate, blockers: [Blocker]
    ) {
        GeminiAgent.status(read(root), isComplete: isComplete, busySince: busy)
    }

    func testStatusOfAPage() {
        let now = Date()
        XCTAssertEqual(status(page([])).link, .readable)
        XCTAssertEqual(status(page([])).gate, .open)
        XCTAssertEqual(status(page([], composer: "mine")).gate, .locked(.blocked(.foreignDraft)))
        XCTAssertEqual(status(page([], composer: "mine")).blockers, [.foreignDraft])
        XCTAssertEqual(status(page([]), busy: now).gate, .locked(.awaitingReply(since: now)))
        XCTAssertEqual(status(page(nil)).link, .partial(.interfaceChanged(code: "list")))
        XCTAssertEqual(status(page([], composer: nil)).link, .partial(.interfaceChanged(code: "composer")))
        XCTAssertEqual(status(page([], composer: nil)).gate, .unavailable)
        XCTAssertEqual(status(page([]), isComplete: false).link, .partial(.timedOut))
        XCTAssertEqual(status(page([]), isComplete: false).gate, .unavailable)
    }

    /// Gemini shows Send only when there is something to send. Without text that is a file of the user.
    func testAnAttachmentOfTheUser() {
        let root = page([], extra: [AXNode("AXButton", label: "Send", identifier: "your_gemini_send_button")])
        XCTAssertEqual(status(root).gate, .locked(.blocked(.foreignDraft)))
        XCTAssertEqual(status(root).blockers, [.foreignDraft])
        XCTAssertEqual(GeminiAgent.refusal(toSendIn: read(root), isComplete: true, isBusy: false, evenIfBusy: true)?.code, .foreignDraft)
        for enabled in [true, false] {
            // That is its name in the other chats.
            let send = AXNode("AXButton", label: "Submit", identifier: "send_button", isEnabled: enabled)
            let view = other([GeminiSight.Window(tree: window(AXNode("AXGroup", children: chat([""]).children + [send])))])
            XCTAssertEqual(view?.draft, enabled ? .some : .unknown)
        }
    }

    func testWithoutTheConversationNothingIsSent() {
        XCTAssertEqual(status(page(nil)).gate, .unavailable)
        XCTAssertEqual(GeminiAgent.refusal(toSendIn: read(page(nil)), isComplete: true, isBusy: false, evenIfBusy: true)?.code, .cannotRead)
        // Not read is not the same as "nothing is going on".
        let start = Date()
        var busy = GeminiBusy()
        busy.read(read(page([row("mine")])), now: start)
        busy.read(read(page(nil)), now: start + 10)
        XCTAssertEqual(busy.since, start)
    }

    func testWhatWasNotReadIsNotEmpty() {
        var transcript = GeminiTranscript()
        for (root, isComplete) in [(page([]), false), (page(nil), true), (page([], composer: nil), true)] {
            let content = GeminiAgent.content(read(root), isComplete: isComplete, transcript: &transcript, now: Date())
            XCTAssertNil(content.messages)
            XCTAssertNil(content.cards)
        }
        XCTAssertEqual(GeminiAgent.content(read(page([])), isComplete: true, transcript: &transcript, now: Date()).cards, [])
    }

    func testStatusWithoutAPage() {
        typealias Miss = GeminiAgent.Miss
        func status(_ miss: Miss, read: Bool = true) -> (link: AgentLink, gate: SendGate, blockers: [Blocker]) {
            GeminiAgent.status(miss, hasBeenRead: read)
        }
        XCTAssertEqual(status(Miss(reason: nil), read: false).link, .connecting)
        XCTAssertEqual(status(Miss(reason: nil)).link, .unreadable(.timedOut))
        for reason in [UnreadableReason.noPermission, .notRunning, .interfaceChanged(code: "two instances")] {
            XCTAssertEqual(status(Miss(reason: reason)).link, .unreadable(reason))
            XCTAssertEqual(status(Miss(reason: reason)).gate, .unavailable)
        }
        XCTAssertEqual(status(Miss(reason: .needsWarmUp)).gate, .locked(.needsWarmUp))
        XCTAssertEqual(status(Miss(reason: .needsWarmUp, draft: .unknown)).gate, .locked(.needsWarmUp))
        XCTAssertEqual(status(Miss(reason: .needsWarmUp, draft: .some)).gate, .locked(.blocked(.foreignDraft)))
        let open = status(Miss(reason: .needsWarmUp, draft: .some, isOnScreen: true))
        XCTAssertEqual(open.gate, .locked(.needsWarmUp))
        XCTAssertEqual(open.blockers, [.vendorWindowOnScreen])
    }

    func testCapabilitiesAndFunctions() {
        XCTAssertEqual(GeminiAgent.capabilities(canRead: true)[.noticeActivity], .limited(.pollingOnly))
        XCTAssertEqual(GeminiAgent.capabilities(canRead: false).missing.count, Capability.allCases.count - 1)
        XCTAssertEqual(GeminiAgent.functions(isRunning: false).map(\.title), ["Start Gemini"])
        let functions = GeminiAgent.functions(isRunning: true)
        XCTAssertEqual(Set(functions.map(\.id)), [.openVendor, .quickChat, .vendorSettings, .checkForUpdates, .quitVendor])
        XCTAssertEqual(functions.filter(\.needsSecondClick).map(\.id), [.quitVendor])
        XCTAssertEqual(functions.first { $0.id == .vendorSettings }?.availability, .userFinishes)
    }

    func testIntervals() {
        XCTAssertEqual([PollingPace.watching, .background, .resting].map { GeminiAgent.interval($0, isEager: false) }, [2, 10, 30])
        XCTAssertEqual([PollingPace.watching, .background, .resting].map { GeminiAgent.interval($0, isEager: true) }, [1, 1, 30])
    }

    // MARK: Sending

    func testWhyNothingIsWritten() {
        func code(_ root: AXNode, isComplete: Bool = true, busy: Bool = false, anyway: Bool = false) -> AgentFailure.Code? {
            GeminiAgent.refusal(toSendIn: read(root), isComplete: isComplete, isBusy: busy, evenIfBusy: anyway)?.code
        }
        XCTAssertNil(code(page([])))
        XCTAssertEqual(code(page([]), isComplete: false), .cannotRead)
        XCTAssertEqual(code(page([], composer: nil)), .cannotRead)
        XCTAssertEqual(code(AXNode("AXGroup", children: [AXNode("AXScrollArea", children: [AXNode("AXTextArea")])])), .cannotRead)
        XCTAssertEqual(code(page([], composer: "mine")), .foreignDraft)
        XCTAssertEqual(code(page([], composer: "mine"), anyway: true), .foreignDraft)
        XCTAssertEqual(code(page([]), busy: true), .busy)
        XCTAssertNil(code(page([]), busy: true, anyway: true))
    }

    func testSendButton() {
        func code(_ root: AXNode, anyway: Bool = false) -> AgentFailure.Code? {
            refusal(GeminiAgent.sendButton(in: read(root), evenIfBusy: anyway))
        }
        let send = AXNode("AXButton", identifier: "your_gemini_send_button")
        var off = send
        off.isEnabled = false
        XCTAssertNil(code(page([], composer: "ours")))
        XCTAssertEqual(code(page([])), .controlNotFound)
        XCTAssertEqual(code(page([], composer: "ours", extra: [send])), .ambiguousControl)
        XCTAssertEqual(code(page([], extra: [off])), .controlDisabled)
        XCTAssertEqual(code(page([], composer: "ours", working: true)), .busy)
        XCTAssertNil(code(page([], composer: "ours", working: true), anyway: true))
    }

    /// The last look before the press compares every letter.
    func testOnlyOurOwnTextIsOurs() {
        XCTAssertTrue(GeminiAgent.isSame("a\nb", "a\r\nb"))
        for other in ["a\nb ", "a\nb\n", "a b", "a\nbc", ""] { XCTAssertFalse(GeminiAgent.isSame(other, "a\nb"), other) }
    }

    func testOutcomeOfAPress() {
        let failed = AXCode(rawValue: -25200), never = AXCode(rawValue: -25206), dead = AXCode(rawValue: -25202)
        func outcome(_ code: AXCode, empty: Bool = false, page: Bool? = false, ours: Bool = true) -> SendOutcome {
            GeminiAgent.outcome(code, isEmptied: empty, isInPage: { page }, holdsOurs: { ours }, takeBack: { true })
        }
        XCTAssertEqual(outcome(failed, empty: true), .sent)
        XCTAssertEqual(outcome(failed, page: true), .sent)
        guard case .notSent = outcome(never) else { return XCTFail() }
        for unclear in [outcome(failed), outcome(.success), outcome(dead), outcome(never, page: nil), outcome(never, ours: false)] {
            guard case .uncertain = unclear else { return XCTFail("\(unclear)") }
        }
    }

    func testOurMessageOnThePage() {
        let before = [turn(.user, "same"), turn(.agent, "other")]
        XCTAssertFalse(GeminiAgent.isNew("same", before: before, now: before))
        XCTAssertTrue(GeminiAgent.isNew("same", before: before, now: before + [turn(.user, "same ")]))
        XCTAssertFalse(GeminiAgent.isNew("same", before: before, now: before + [turn(.agent, "same")]))
    }

    // MARK: Finding the page

    private func window(_ main: AXNode, sidebar: [AXNode]? = nil) -> AXNode {
        let side = AXNode("AXGroup", subrole: "AXHostingView", children: sidebar ?? [button("New chat"), button("Agent")])
        return AXNode(
            "AXWindow",
            children: [
                AXNode(
                    "AXGroup", subrole: "AXHostingView",
                    children: [
                        AXNode("AXSplitGroup", children: [side, AXNode("AXSplitter"), main])
                    ])
            ])
    }
    private func chat(_ drafts: [String]) -> AXNode {
        AXNode(
            "AXGroup", subrole: "AXHostingView", children: drafts.map { AXNode("AXScrollArea", children: [AXNode("AXTextArea", text: $0)]) }
        )
    }
    private func other(_ windows: [GeminiSight.Window]) -> GeminiSight.OtherView? {
        if case .other(let view) = GeminiSight.judge(windows) { return view }
        return nil
    }

    func testJudgingTheWindows() {
        typealias Window = GeminiSight.Window
        guard case .none = GeminiSight.judge([]), case .none = GeminiSight.judge([Window(isMinimized: true, tree: window(page([])))]) else {
            return XCTFail()
        }
        guard case .agent(let spark) = GeminiSight.judge([Window(tree: window(chat([""]))), Window(tree: window(page([])))]) else {
            return XCTFail()
        }
        XCTAssertEqual(spark.identifier, GeminiRecognizer.spark)

        XCTAssertEqual(other([Window(tree: window(chat([""])))])?.draft, GeminiSight.Draft.none)
        XCTAssertNotNil(other([Window(tree: window(chat([""])))])?.sidebar)
        XCTAssertEqual(other([Window(tree: window(chat(["", "mine"])))])?.draft, .some)
        XCTAssertNil(other([Window(tree: window(chat([""]), sidebar: [button("New chat")]))])?.sidebar)
        XCTAssertNil(other([Window(tree: window(chat([""]), sidebar: [button("Agent"), button("Agent")]))])?.sidebar)
        // Unknown is not "no draft".
        XCTAssertEqual(other([Window(tree: window(chat([])))])?.draft, .unknown)
        XCTAssertEqual(other([Window(tree: window(chat([""])), isComplete: false)])?.draft, .unknown)
        XCTAssertEqual(other([Window(tree: nil, isComplete: false)])?.draft, .unknown)
        // The settings alone are not the main window.
        let settings = Window(
            tree: AXNode(
                "AXWindow",
                children: [
                    AXNode(
                        "AXSplitGroup",
                        children: [
                            AXNode("AXGroup", children: [AXNode("AXTextField", identifier: "settings_search_field"), button("General")]),
                            AXNode("AXGroup", children: [AXNode("AXCheckBox", label: "Show in Menu Bar")]),
                        ])
                ]))
        guard case .none = GeminiSight.judge([settings]), case .none = GeminiSight.judge([settings, Window(isMinimized: true)]) else {
            return XCTFail()
        }
        // The settings beside the main window.
        XCTAssertNotNil(other([Window(tree: AXNode("AXWindow")), Window(tree: window(chat([""])))])?.sidebar)
    }

    /// Seen in the real app: a finished message in a chat is a text area as well, and the switch was refused because of it.
    func testAFinishedMessageIsNoDraft() {
        func draft(input: String, message: String, isFinished: Bool) -> GeminiSight.Draft? {
            var main = chat([input])
            main.children.insert(
                AXNode(
                    "AXOutline",
                    children: [
                        AXNode(
                            "AXRow",
                            children: [
                                AXNode("AXCell", children: [AXNode("AXTextArea", text: message)])
                            ])
                    ]), at: 0)
            let result = GeminiSight.judge([GeminiSight.Window(tree: window(main))]) { $0.text == message && isFinished }
            if case .other(let view) = result { return view.draft }
            return nil
        }
        XCTAssertEqual(draft(input: "", message: "old", isFinished: true), GeminiSight.Draft.none)
        XCTAssertEqual(draft(input: "mine", message: "old", isFinished: true), .some)
        // A message that is being edited in its row.
        XCTAssertEqual(draft(input: "", message: "edited", isFinished: false), .some)
        // The input itself always counts, whatever it says about itself.
        XCTAssertEqual(draft(input: "same", message: "same", isFinished: true), .some)
        // Without an answer nothing is taken for finished.
        XCTAssertFalse(GeminiSight.isFinished(AXNode("AXTextArea", text: "x")))
    }

    func testWhenTheSidebarIsPressed() {
        func may(_ draft: GeminiSight.Draft, hidden: Bool = true, button: AXNode? = AXNode("AXButton"), last: TimeInterval = 30) -> Bool {
            GeminiSight.maySwitch(GeminiSight.OtherView(sidebar: button, draft: draft), isHidden: hidden, sinceLast: last)
        }
        XCTAssertTrue(may(.none))
        XCTAssertFalse(may(.some))
        XCTAssertFalse(may(.unknown))
        XCTAssertFalse(may(.none, hidden: false))
        XCTAssertFalse(may(.none, button: nil))
        XCTAssertFalse(may(.none, last: 29))
    }

    // MARK: Preparing

    func testWhenItMayOpenByItself() {
        let quiet = GeminiRule(idle: 20)
        XCTAssertNil(quiet.refusal)
        func refusal(_ change: (inout GeminiRule) -> Void) -> PrepareOutcome? {
            var rule = quiet
            change(&rule)
            return rule.refusal
        }
        for change: (inout GeminiRule) -> Void in [
            { $0.pace = .watching }, { $0.showsWindow = true }, { $0.anyoneRecords = true },
            { $0.isAnythingHeld = true }, { $0.idle = 19 },
        ] {
            XCTAssertEqual(refusal(change), .deferred(retryAfter: 15))
        }
        XCTAssertEqual(refusal { $0.pace = .resting }, .deferred(retryAfter: 60))
        XCTAssertEqual(refusal { $0.isFullScreen = true }, .waiting(.fullScreen, retryAfter: 15))
        XCTAssertEqual(refusal { $0.isOnOtherDesktop = true }, .waiting(.otherDesktop, retryAfter: 15))
    }

    /// The second half of a double click on "Prepare Now" lands on our panel, which floats above everything.
    func testAnyClickIntoTheWindowTakesOver() {
        let gemini: pid_t = 7, ours: pid_t = 1, other: pid_t = 3
        func window(_ owner: pid_t, _ layer: Int, _ box: CGRect) -> WindowInfo {
            WindowInfo(number: 1, owner: owner, layer: layer, bounds: box, isOnScreen: true)
        }
        let panel = window(ours, 25, CGRect(x: 0, y: 0, width: 100, height: 100)),
            main = window(gemini, 0, CGRect(x: 0, y: 0, width: 800, height: 600))
        // As Notification Center has while a notification is shown: nobody sees it.
        let veil = window(other, 23, CGRect(x: 0, y: 0, width: 2000, height: 2000)),
            editor = window(other, 0, CGRect(x: 0, y: 0, width: 2000, height: 2000))
        func lands(_ x: CGFloat, _ windows: [WindowInfo]) -> Bool {
            GeminiRule.landsInGemini(CGPoint(x: x, y: 50), windows, gemini: gemini, ours: ours)
        }
        XCTAssertTrue(lands(500, [panel, veil, main, editor]))
        XCTAssertFalse(lands(50, [panel, veil, main, editor]))
        XCTAssertFalse(lands(900, [panel, veil, main, editor]))
        XCTAssertFalse(lands(500, [panel, editor, main]))

        var clicks = GeminiClicks()
        func taken(_ click: TimeInterval, _ shown: TimeInterval?, _ lands: Bool = true) -> Bool {
            clicks.note(click, shown: shown) { lands }
            return clicks.isTakenOver
        }
        XCTAssertFalse(taken(10.1, nil))
        XCTAssertFalse(taken(10.1, 10.2), "before there was anything to click on")
        XCTAssertFalse(taken(10.3, 10.2, false), "on our panel")
        XCTAssertFalse(taken(10.3, 10.2), "the pointer went there later, without a click")
        XCTAssertTrue(taken(10.35, 10.2))
        XCTAssertTrue(taken(10.5, 10.2, false), "once it is the user's, it stays so")
    }

    /// The search after the window was closed takes a few looks. Until then the last answer holds, not "timed out".
    func testClosedOnAnotherChat() {
        let status = GeminiAgent.status(GeminiAgent.Miss(reason: nil), hasBeenRead: true, hadNoPage: true)
        XCTAssertEqual(status.link, .unreadable(.needsWarmUp))
        XCTAssertEqual(status.gate, .locked(.needsWarmUp))
        XCTAssertEqual(status.blockers, [])
    }

    func testOpeningKeepsWhatIsWrittenElsewhere() {
        func holds(_ main: AXNode) -> Bool { GeminiSight.holdsDraftElsewhere([GeminiSight.Window(tree: window(main))]) }
        XCTAssertTrue(holds(chat(["mine"])))
        XCTAssertFalse(holds(chat([""])))
        XCTAssertFalse(holds(page([], composer: "mine")), "that is the Agent page itself")
        XCTAssertFalse(GeminiSight.holdsDraftElsewhere([]))
    }

    /// Whatever keeps it restless: it ends, and starts anew only after some rest.
    func testLookingEverySecondEnds() {
        var pulse = GeminiPulse()
        let start = Date()
        XCTAssertTrue(pulse.isEager(true, now: start))
        XCTAssertTrue(pulse.isEager(true, now: start + 599))
        XCTAssertFalse(pulse.isEager(true, now: start + 600))
        XCTAssertFalse(pulse.isEager(true, now: start + 7200))
        XCTAssertFalse(pulse.isEager(false, now: start + 7201))
        XCTAssertTrue(pulse.isEager(true, now: start + 7202))
    }

    func testAWindowOfTheUserIsNeverTakenAway() {
        func may(_ shown: Bool, _ elsewhere: Bool, _ taken: Bool) -> Bool {
            GeminiRule.mayHide(showedWindow: shown, wasOnOtherDesktop: elsewhere, isTakenOver: taken)
        }
        XCTAssertTrue(may(false, false, false))
        XCTAssertFalse(may(true, false, false))
        XCTAssertFalse(may(false, true, false))
        XCTAssertFalse(may(false, false, true))
    }
}

import AgentCore
@testable import AXKit
import XCTest
@testable import MuseAgent

/// Trees with the shape that was read from Muse 20.1, with invented text. Nothing here touches Muse.
final class MuseAgentTests: XCTestCase {
    // MARK: Building blocks. The identifier stands for the element id.

    private func group(_ children: [AXNode], _ subrole: String = "", label: String = "", id: UInt64? = nil, busy: Bool = false) -> AXNode {
        AXNode("AXGroup", subrole: subrole, label: label, identifier: id.map(String.init) ?? "", isBusy: busy, children: children)
    }
    private func words(_ text: String, id: UInt64? = nil) -> AXNode {
        AXNode("AXStaticText", text: text, identifier: id.map(String.init) ?? "")
    }
    private func button(_ label: String, enabled: Bool = true, id: UInt64? = nil) -> AXNode {
        AXNode("AXButton", label: label, identifier: id.map(String.init) ?? "", isEnabled: enabled)
    }
    private var tools: [AXNode] {
        [
            group([AXNode("AXPopUpButton", label: "React")]), group([button("Reply")]),
            group([AXNode("AXPopUpButton", label: "More options")]),
        ]
    }
    private func user(_ text: String, _ id: UInt64, busy: Bool = false) -> [AXNode] {
        [group([words("You:"), group([words(text)])], id: id, busy: busy), group([button("Copy response")])]
    }
    private func agent(_ bubbles: [AXNode], _ id: UInt64) -> AXNode {
        group([group([group(bubbles + tools)])], id: id)
    }
    private func agent(_ text: String, _ id: UInt64) -> AXNode { agent([group([words(text)])], id) }
    private func flat(_ text: String, _ id: UInt64) -> [AXNode] { [group([], "AXEmptyGroup"), words(text, id: id)] }

    private func page(_ blocks: [AXNode], composer: String? = "", extra: [AXNode] = []) -> AXNode {
        let input = composer.map { [AXNode("AXTextArea", label: "Message", text: $0)] } ?? []
        return AXNode(
            "AXWebArea",
            children: [group([group([button("Home")]), group(blocks, "AXApplicationLog", label: "Conversation")] + input + extra)])
    }
    private func read(_ root: AXNode) -> MusePage { MuseRecognizer.read(root, page: "7") { UInt64($0.identifier) } }
    private func status(_ page: MusePage, isComplete: Bool = true, isLoading: Bool = false) -> (
        link: AgentLink, gate: SendGate, blockers: [Blocker]
    ) {
        MuseAgent.status(page, isComplete: isComplete, isLoading: isLoading)
    }

    // MARK: Conversation

    func testNormalPage() {
        let result = read(
            page(
                [group([words("Today 9:00 AM")])]
                    + flat("User message: first", 1) + flat("Assistant message: **second** and `third`", 2)
                    + user("a question", 3) + [agent([group([words("one")]), group([words("two")])], 4)]))
        XCTAssertEqual(
            result.turns,
            [
                MuseTurn(author: .user, text: "first", element: 1),
                MuseTurn(author: .agent, text: "second and third", element: 2, layout: .markdown("**second** and `third`")),
                MuseTurn(author: .user, text: "a question", element: 3),
                MuseTurn(author: .agent, text: "one\ntwo", element: 4),
            ])
        XCTAssertEqual(result.answerStart, 3)
        XCTAssertFalse(result.isGenerating)
        XCTAssertTrue(result.cards.isEmpty)
        XCTAssertEqual(status(result).link, .readable)
        XCTAssertEqual(status(result).gate, .open)
    }

    func testLinkInsideASentence() {
        let link = AXNode("AXLink", label: "https://example.com", children: [words("https://example.com")])
        XCTAssertEqual(
            read(page([agent([group([words("see "), link, words(" today")])], 1)])).turns?.first?.text,
            "see https://example.com today")
    }

    func testBothFormsOfAMessageHaveOneKey() {
        let shown = "Two files:\nalpha.txt\nbeta.txt\nShall I go on?"
        let markdown = "Two **files**:\n\n- `alpha.txt`\n- `beta.txt`\n\nShall I go on?\n\n[[quick_reply:ab12cd-34]]"
        XCTAssertEqual(MuseRecognizer.plain(markdown), shown)
        XCTAssertEqual(MuseRecognizer.key(MuseRecognizer.plain(markdown)), MuseRecognizer.key(shown))
        for mark in ["?", "\u{FF1F}"] { XCTAssertNotEqual(MuseRecognizer.key("go on"), MuseRecognizer.key("go on" + mark)) }
        XCTAssertEqual(MuseRecognizer.plain("1. one\n2. [two](https://example.com/2)"), "one\ntwo")
        XCTAssertFalse(MuseRecognizer.key("👍").isEmpty)
    }

    func testTaskCardIsNotAMessageButAQuestionWithAButtonIs() {
        let task = agent([AXNode("AXHeading", label: "Plan", children: [words("Plan")]), group([words("Every day")]), button("Open")], 1)
        // A full-width question mark, as in Chinese and Japanese, counts as well.
        let question = agent([group([words("Create this file\u{FF1F}")]), button("Yes, create the file")], 2)
        XCTAssertEqual(read(page([task, question])).turns, [MuseTurn(author: .agent, text: "Create this file\u{FF1F}", element: 2)])
    }

    // MARK: Working, failed

    func testBusy() {
        let sending = read(page(user("go", 1, busy: true) + [group([words("Still sending")], "AXApplicationStatus")]))
        XCTAssertTrue(sending.isGenerating)
        XCTAssertEqual(sending.turns?.count, 1)
        XCTAssertTrue(read(page(user("go", 1), extra: [group([button("Stop")])])).isGenerating)
        let now = Date()
        XCTAssertEqual(MuseAgent.activity(generatingSince: nil, now: now), .idle)
        XCTAssertEqual(MuseAgent.activity(generatingSince: now - 59, now: now), .working(since: now - 59))
        XCTAssertEqual(MuseAgent.activity(generatingSince: now - 61, now: now), .stuck(since: now - 61))
    }

    func testFailedTurn() throws {
        let failure = [group([words("Delivery not confirmed")], "AXApplicationAlert"), button("Try again", id: 9)]
        let card = try XCTUnwrap(read(page(user("go", 1) + failure)).cards.first)
        XCTAssertEqual(card.card.kind, .retry)
        XCTAssertEqual(card.card.id, "muse-7-9")
        XCTAssertEqual(card.card.title, "Delivery not confirmed")
        XCTAssertEqual(card.card.options.map(\.role), [.retry])
        XCTAssertNotNil(card.buttons["retry"])
        // The user went on afterwards, so nobody waits for this any more.
        XCTAssertTrue(read(page(user("go", 1) + failure + user("next", 2))).cards.isEmpty)
    }

    // MARK: Approval

    private func approval(_ opener: String, _ details: [AXNode], allow: [AXNode]? = nil) -> AXNode {
        group(
            [words("Allow the assistant to rename a file?"), button("It wants to rename a file. " + opener)] + details
                + (allow ?? [button("Allow")]) + [button("Always allow"), button("Deny")],
            "AXApplicationGroup", label: "Approval request for Manage files", id: 50)
    }
    private func path(_ text: String) -> AXNode { group([group([words(text)], "AXCodeStyleGroup")], "AXPreformattedStyleGroup") }

    func testApprovalHiddenAndShown() throws {
        let hidden = try XCTUnwrap(read(page(user("go", 1), extra: [approval("See details", [])])).cards.first)
        XCTAssertEqual(hidden.card.details, .collapsed)
        XCTAssertEqual(hidden.card.title, "Manage files")
        XCTAssertNotNil(hidden.disclosure)
        XCTAssertEqual(hidden.card.responseWindow, .muse)
        XCTAssertFalse(hidden.card.staysAfterAnswer)
        XCTAssertEqual(
            CardGuard.refusal(CardAnswer(card: hidden.card, optionID: "allow", gesture: UserGesture()), current: hidden.card, now: Date())?
                .code,
            .detailsHidden)

        let paths = [words("Request"), path("/Users/x/a.txt"), path("/Users/x/b.txt")]
        let shown = try XCTUnwrap(read(page(user("go", 1), extra: [approval("Hide details", paths)])).cards.first)
        XCTAssertEqual(shown.card.details, .shown([CardDetail(.path, "/Users/x/a.txt"), CardDetail(.path, "/Users/x/b.txt")]))
        XCTAssertEqual(shown.card.baseFingerprint, hidden.card.baseFingerprint)
        XCTAssertEqual(Set(shown.card.options.map(\.role)), [.approve, .approveAlways, .deny])
        XCTAssertNil(
            CardGuard.refusal(CardAnswer(card: shown.card, optionID: "allow", gesture: UserGesture()), current: shown.card, now: Date()))
        XCTAssertEqual(
            CardGuard.refusal(CardAnswer(card: shown.card, optionID: "always", gesture: UserGesture()), current: shown.card, now: Date())?
                .code,
            .needsSecondClick)
    }

    func testApprovalWithoutPathStaysHiddenAndTwoButtonsAreRefused() throws {
        let vague = try XCTUnwrap(read(page([], extra: [approval("Hide details", [words("Something")])])).cards.first)
        XCTAssertEqual(vague.card.details, .collapsed)
        let double = try XCTUnwrap(
            read(page([], extra: [approval("Hide details", [path("/a")], allow: [button("Allow"), button("Allow")])])).cards.first)
        XCTAssertEqual(
            CardGuard.refusal(CardAnswer(card: double.card, optionID: "allow", gesture: UserGesture()), current: double.card, now: Date())?
                .code,
            .ambiguousControl)
    }

    func testFolderCard() throws {
        let block = agent(
            [
                AXNode(
                    "AXHeading", label: "Allow access to Documents", identifier: "20",
                    children: [words("Allow access to Documents")]), button("Allow access"),
            ], 3)
        let result = read(page(user("go", 1) + [block]))
        let card = try XCTUnwrap(result.cards.first)
        XCTAssertEqual(card.card.kind, .handOff)
        XCTAssertEqual(card.card.title, "Allow access to Documents")
        XCTAssertEqual(card.card.handOffFunction, .openVendor)
        XCTAssertTrue(card.card.options.isEmpty && card.buttons.isEmpty)
        XCTAssertEqual(result.turns?.count, 1)
        XCTAssertTrue(read(page(user("go", 1) + [block] + user("next", 4))).cards.isEmpty)
    }

    // MARK: Quick replies. Shape read from Muse 20.1, open and answered.

    private let question = "OK? I will create an empty file x.txt."
    private func asking(_ answers: [AXNode], _ id: UInt64 = 4, text: String? = nil) -> AXNode {
        agent([wide(group([words(text ?? question), group([], "AXCodeStyleGroup")]))] + answers.map(wide), id)
    }
    /// A quick reply is as wide as the message above it.
    private func wide(_ node: AXNode) -> AXNode {
        var node = node
        node.size = CGSize(width: 582, height: 42)
        node.children = node.children.map { $0.role == "AXStaticText" ? $0 : wide($0) }
        return node
    }
    /// The user's block with its tools, each in a block of its own.
    private func asked(_ text: String = "create a file", _ id: UInt64 = 3, busy: Bool = false) -> [AXNode] {
        [
            group([words("You:"), group([words(text)])], id: id, busy: busy), group([AXNode("AXPopUpButton", label: "More options")]),
            group([button("Copy response")]), group([button("Reply")]),
        ]
    }

    func testQuickReplyIsACardWithTheWordsOfThePage() throws {
        let result = read(page(asked() + [asking([button("go on")])]))
        XCTAssertEqual(result.cards.count, 1)
        let card = try XCTUnwrap(result.cards.first)
        XCTAssertEqual(card.card.kind, .choice)
        XCTAssertEqual(card.card.id, "muse-7-4")
        XCTAssertEqual(card.card.options, [CardOption(id: "0", label: "go on", role: .choice)])
        XCTAssertTrue(card.isQuickReply)
        XCTAssertTrue(card.card.isQuickReply)
        XCTAssertFalse(card.card.staysAfterAnswer)
        // The panel leaves out the body if it is the last message, so both must have the same words.
        XCTAssertEqual(result.turns?.last, MuseTurn(author: .agent, text: question, element: 4))
        XCTAssertEqual(card.card.body, question)
        XCTAssertNil(CardGuard.refusal(CardAnswer(card: card.card, optionID: "0", gesture: UserGesture()), current: card.card, now: Date()))
    }

    func testQuickRepliesKeepOrderNumberAndWords() throws {
        let labels = ["Deny", "Later, maybe", "Allow", "Reply", "Always allow", "Allow it"]
        for row in [
            labels.map { button($0) }, [group(labels.map { button($0) })],
            [group(labels.map { button($0) }, "AXApplicationGroup", label: "Answers")],
        ] {
            let result = read(page(asked() + [asking(row)]))
            XCTAssertEqual(result.cards.count, 1)
            let card = try XCTUnwrap(result.cards.first).card
            XCTAssertEqual(card.options.map(\.label), labels)
            XCTAssertEqual(card.options.map(\.role), [.deny, .choice, .approve, .choice, .approveAlways, .choice])
            XCTAssertEqual(card.kind, .approval)
            XCTAssertEqual(result.turns?.last?.text, question)
        }
        let same = try XCTUnwrap(read(page(asked() + [asking([button("A"), button("A"), button("B")])])).cards.first).card
        XCTAssertEqual(same.options.map(\.isEnabled), [false, false, true])
    }

    /// Nothing here depends on the English names of the tools. Chinese labels, as Muse shows them on a Chinese system.
    func testQuickReplyInAnotherLanguage() throws {
        func bar(_ names: [String]) -> [AXNode] {
            [
                group([AXNode("AXPopUpButton", label: names[0])]), group([button(names[1])]),
                group([AXNode("AXPopUpButton", label: names[2])]),
            ]
        }
        func block(_ own: [AXNode]) -> AXNode {
            group([group([group([wide(group([words(question)]))] + own.map(wide) + bar(["回应", "回复", "更多"]))])], id: 4)
        }
        let start = [asked()[0], group([AXNode("AXPopUpButton", label: "更多")]), group([button("拷贝")]), group([button("回复")])]
        XCTAssertEqual(read(page(start + [block([button("可以")])])).cards.first?.card.options.map(\.label), ["可以"])
        let plain = read(page(start + [block([])]))
        XCTAssertTrue(plain.cards.isEmpty)
        XCTAssertEqual(plain.turns?.last?.text, question)
    }

    func testAnsweredOrPassedQuickReplyIsPlainText() {
        let open = asking([button("go on")]), done = asking([button("go on", enabled: false)])
        for blocks in [
            asked() + [done], asked() + [done] + asked("go on", 5), asked() + [open] + asked("no, something else", 5),
            asked() + [open] + asked("go on", 5) + [agent("Done.", 6)],
        ] {
            let result = read(page(blocks))
            XCTAssertTrue(result.cards.isEmpty)
            XCTAssertEqual(result.turns?[1], MuseTurn(author: .agent, text: question, element: 4))
        }
        XCTAssertTrue(read(page(asked(busy: true) + [open])).cards.isEmpty)
    }

    func testToolsLinksAndCodeAreNoCard() {
        let link = AXNode("AXLink", label: "site", children: [button("site")])
        let code = group([
            group([words("swift"), button("Copy code")]),
            group([group([words("let a = 1")], "AXCodeStyleGroup")], "AXPreformattedStyleGroup"),
        ])
        for bubble in [
            [group([words("Just an answer.")])], [group([words("You will find it all on this page: "), link])],
            [group([words("Here is the code for it:"), code])],
        ] {
            let result = read(page(asked() + [agent(bubble, 4)]))
            XCTAssertTrue(result.cards.isEmpty)
            XCTAssertEqual(result.turns?.count, 2)
        }
    }

    func testNativeMessageKeepsCodeIndentationAndLinkDestination() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/docs"))
        let heading = AXNode("AXHeading", label: "Usage", headingLevel: 2)
        let link = AXNode("AXLink", children: [words("guide")], link: url)
        let code = group([group([words("if ready {\n    run()\n}")], "AXCodeStyleGroup")], "AXPreformattedStyleGroup")
        let reply = agent(
            [
                heading, group([words("Read the "), link, words(" first.")]),
                button("Copy code"), button("Download code"), code,
            ], 4)
        let result = read(page(asked() + [reply]))
        let layout = try XCTUnwrap(result.turns?.last?.layout)
        guard case .heading(_, level: 2) = layout.blocks[0],
            case .paragraph(let spans) = layout.blocks[1],
            case .code(let source, language: nil) = layout.blocks[2]
        else { return XCTFail("Unexpected native structure") }
        XCTAssertTrue(spans.contains { $0.text == "guide" && $0.safeLink == url })
        XCTAssertEqual(source, "if ready {\n    run()\n}")
        XCTAssertTrue(result.cards.isEmpty)
        var transcript = MuseTranscript()
        let content = MuseAgent.content(result, isComplete: true, transcript: &transcript)
        XCTAssertEqual(content.messages?.messages.last?.layout, layout)
    }

    func testCodeToolbarSiblingsAreNeitherTextNorActions() throws {
        func code(_ content: String) -> AXNode {
            group([group([words(content)], "AXCodeStyleGroup")], "AXPreformattedStyleGroup")
        }
        let block = agent(
            [
                words("The next block documents Copy code."),
                button("Copy code"), button("Download code"), code("let a = 1"),
                group([words("Then run the following:")]),
                group([button("Copy code"), button("Download code")]), code("print(a)"),
            ], 4)
        let result = read(page(asked() + [block]))
        XCTAssertTrue(result.cards.isEmpty)
        let reply = try XCTUnwrap(result.turns?.last)
        XCTAssertEqual(reply.text, "The next block documents Copy code.\nlet a = 1\nThen run the following:\nprint(a)")
        let wrapped = agent(
            [
                group([
                    words("Example:"), button("Copy code"), button("Download code"),
                    code("let a = 1"), words("Then run it."),
                ])
            ], 4)
        let corrected = try XCTUnwrap(read(page(asked() + [wrapped])).turns?.last)
        let previous = try XCTUnwrap(corrected.formerly.first { $0.contains("Copy code Download code") })
        XCTAssertEqual(corrected.text, "Example:\nlet a = 1\nThen run it.")

        // A restart refreshes previously stored text using the old form and its neighbours.
        let context = [
            ObservedMessage(text: "First example", author: .user),
            ObservedMessage(text: "Here is a shorter one.", author: .agent),
        ]
        var archive = AgentArchive()
        archive.merge(MessageWindow(context + [ObservedMessage(text: previous, author: .agent)]), now: Date())
        let storedID = archive.items.last?.id
        archive.merge(
            MessageWindow(
                context + [
                    ObservedMessage(
                        text: corrected.text, author: .agent,
                        formerly: corrected.formerly)
                ]),
            now: Date(), isTimeKnown: false)
        XCTAssertEqual(archive.items.count, 3)
        XCTAssertEqual(archive.items.last?.id, storedID)
        XCTAssertEqual(archive.items.last?.text, corrected.text)

        // The same words can be a real control elsewhere in a message.
        let normal = agent([group([words("Choose a way to export.")]), button("Download code")], 4)
        XCTAssertEqual(read(page(asked() + [normal])).cards.first?.card.body, "Download code")
    }

    func testCardOfMusesOwnAndUnknownButtonsAreLeftToMuse() throws {
        let plan = agent([AXNode("AXHeading", label: "Plan", children: [words("Plan")]), group([words("Every day")]), button("Open")], 4)
        let inside = agent([group([group([words("I need your calendar for this task.")]), button("Connect")])], 4)
        let mixed = agent([group([words("I need your calendar for this task."), button("Connect")]), button("OK")], 4)
        let noTools = group([group([words("I need your calendar for this task.")]), button("Connect")], id: 4)
        for (block, title, body) in [
            (plan, "Plan", "Every day\nOpen"), (inside, "", "Connect"), (mixed, "", "OK"), (noTools, "", "Connect"),
            (button("Connect", id: 4), "", "Connect"),
        ] {
            let result = read(page(asked() + [block]))
            XCTAssertEqual(result.cards.count, 1)
            let card = try XCTUnwrap(result.cards.first)
            XCTAssertEqual(card.card.kind, .handOff)
            XCTAssertEqual(card.card.handOffFunction, .openVendor)
            XCTAssertEqual([card.card.title, card.card.body], [title, body])
            XCTAssertTrue(card.card.options.isEmpty && card.buttons.isEmpty)
            XCTAssertTrue(read(page(asked() + [block] + asked("next", 5))).cards.isEmpty)
        }
        XCTAssertEqual(read(page(asked() + [inside])).turns?.last?.text, "I need your calendar for this task.")
    }

    func testQuickReplyIsReadAgainAndPressedOnce() throws {
        let turn = asked() + [asking([button("go on", id: 9)])]
        let seen = read(page(turn))
        let answer = CardAnswer(card: try XCTUnwrap(seen.cards.first).card, optionID: "0", gesture: UserGesture())
        func control(_ now: [AXNode]) -> Result<AXNode, AgentFailure> {
            MuseAgent.control(for: answer, in: seen, now: Date(), id: { UInt64($0.identifier) }) { old in
                AXCapture(root: now[turn.firstIndex(of: old)!], isComplete: true)
            }
        }
        func code(_ now: [AXNode]) -> AgentFailure.Code? {
            if case .failure(let failure) = control(now) { return failure.code } else { return nil }
        }
        XCTAssertEqual(try control(turn).get().identifier, "9")
        XCTAssertEqual(code(asked() + [asking([button("Delete all")])]), .cardChanged)
        XCTAssertEqual(code(asked() + [asking([button("go on"), button("No")])]), .cardChanged)
        XCTAssertEqual(code(asked() + [asking([button("go on")], text: "OK? I will delete x.txt.")]), .cardChanged)
        // Pressed before, here or in Muse.
        XCTAssertEqual(code(asked() + [asking([button("go on", enabled: false)])]), .cardGone)
        XCTAssertEqual(code(asked(busy: true) + [asking([button("go on")])]), .cardGone)
    }

    func testOnlyANewMessageOfTheUserProvesAQuickReply() {
        let before = asked("go on", 1) + [agent("What next?", 2)] + asked() + [asking([button("go on")])]
        let off = Array(before.dropLast()) + [asking([button("go on", enabled: false)])]
        func isAnswered(_ blocks: [AXNode]) -> Bool { MuseAgent.isAnswered("go on", before: read(page(before)), now: read(page(blocks))) }
        XCTAssertFalse(isAnswered(before))
        XCTAssertFalse(isAnswered(off))
        XCTAssertFalse(isAnswered(off + asked("no", 5)))
        XCTAssertFalse(isAnswered(off + [agent("go on", 5)]))
        XCTAssertTrue(isAnswered(off + asked("go on", 5)))
        XCTAssertFalse(MuseAgent.isAnswered("go on", before: read(page(before)), now: read(AXNode("AXWebArea"))))
    }

    /// The way through the session: it waits like an approval, and the answered one does not come back.
    func testQuickReplyWaitsForTheUser() throws {
        var transcript = MuseTranscript()
        func state(_ blocks: [AXNode]) -> AgentState {
            let content = MuseAgent.content(read(page(blocks)), isComplete: true, transcript: &transcript)
            var state = AgentState(identity: .muse)
            state.link = .readable
            state.cards = (content.cards ?? []).map { CardState(card: $0, firstSeenAt: Date(), notSeenAt: nil) }
            return state
        }
        XCTAssertEqual(AttentionRules.derive(state(asked() + [asking([button("go on")])])).map(\.kind), [.choice])
        XCTAssertEqual(
            AttentionRules.derive(state(asked() + [asking([button("go on", enabled: false)])] + asked("go on", 5))).map(\.kind), [])
    }

    // MARK: Codes of the Markdown form. Only `quick_reply` was ever seen, and its argument is an id.

    func testCodesAreParsed() {
        let (codes, rest) = MuseCode.split(
            "Go on? [[quick_reply:ab12cd-34]] [[pick-list:x y]] `[[quick_reply:a]]`\n```\n[[quick_reply:b]]\n``` [[:alpha:]]")
        XCTAssertEqual(codes.map(\.raw), ["[[quick_reply:ab12cd-34]]", "[[pick-list:x y]]"])
        XCTAssertEqual(codes.map(\.kind), [.quickReply, .unknown])
        XCTAssertEqual(rest, "Go on?  [[pick-list:x y]] `[[quick_reply:a]]`\n```\n[[quick_reply:b]]\n``` [[:alpha:]]")
        XCTAssertEqual(MuseRecognizer.key("Go on? [[pick-list:x y]]"), MuseRecognizer.key("Go on?"))
    }

    func testHostedWidgetHasNoPendingAction() throws {
        let widget = "[[hatch_widget:widget-123]]"
        let archived = "Summary. " + widget
        let reading = read(page(asked() + flat("Assistant message: " + archived, 4)))
        XCTAssertTrue(reading.cards.isEmpty)
        XCTAssertEqual(reading.turns?.last?.text, archived)
        let turn = try XCTUnwrap(reading.turns?.last)
        let shown = MuseWidgetReference.presentation(text: turn.text, layout: turn.layout)
        XCTAssertEqual(shown.text, "Summary. [Interactive widget in Muse]")
        XCTAssertTrue(read(self.page(asked() + flat("Assistant message: " + widget, 4))).cards.isEmpty)

        let reply = read(self.page(asked() + flat("Assistant message: Continue? " + widget + " [[quick_reply:ab]]", 4)))
        XCTAssertEqual(reply.cards.map(\.card.kind), [.handOff])
        XCTAssertTrue(reply.cards.first?.showsMessage == true)

        let nativeLayout = MessageLayout([.paragraph([MessageSpan("See "), MessageSpan(widget)]), .code(widget, language: nil)])
        let native = MuseWidgetReference.presentation(text: "See " + widget, layout: nativeLayout)
        XCTAssertEqual(
            native.layout?.blocks,
            [.paragraph([MessageSpan("See "), MessageSpan("[Interactive widget in Muse]")]), .code(widget, language: nil)])
        let literal = MessageLayout([.paragraph([MessageSpan(widget, code: true)])])
        XCTAssertEqual(MuseWidgetReference.presentation(text: widget, layout: literal).layout, literal)
    }

    func testACodeWithoutButtonsIsLeftToMuse() {
        let reply = read(page(asked() + flat("Assistant message: Shall I **go on**? [[quick_reply:ab]]", 4)))
        XCTAssertEqual(
            reply.cards.map(\.card),
            [
                ActionCard(
                    id: "muse-7-4", kind: .handOff, title: "", body: "Shall I go on?", options: [],
                    handOffFunction: .openVendor, staysAfterAnswer: false)
            ])
        let unknown = read(page(asked() + flat("Assistant message: Choose. [[pick-list:x]]", 4)))
        XCTAssertEqual(unknown.cards.map(\.card.kind), [.handOff])
        XCTAssertEqual(unknown.cards.map(\.card.body), ["[[pick-list:x]]"])
        XCTAssertEqual(unknown.turns?.last?.text, "Choose. [[pick-list:x]]")
        // Older turns, and what the user wrote.
        XCTAssertTrue(read(page(asked() + flat("Assistant message: Go on? [[quick_reply:ab]]", 4) + asked("yes", 5))).cards.isEmpty)
        XCTAssertTrue(read(page(flat("User message: what is [[quick_reply:ab]]?", 3))).cards.isEmpty)
    }

    func testBothFormsOfAQuestionAreOneCard() throws {
        var transcript = MuseTranscript()
        func cards(_ blocks: [AXNode]) throws -> [ActionCard] {
            try XCTUnwrap(MuseAgent.content(read(page(blocks)), isComplete: true, transcript: &transcript).cards)
        }
        let markdown = asked() + flat("Assistant message: I will create **x.txt** now. OK? [[quick_reply:ab]]", 4)
        let bubble = group([words("I will create"), group([words("x.txt")]), words("now. OK?")])
        let tree = asked() + [agent([wide(bubble), wide(button("go on"))], 24)]
        let first = try cards(markdown)[0], second = try cards(tree)[0], third = try cards(markdown)[0]
        XCTAssertEqual([first.id, second.id, third.id], ["muse-7-4", "muse-7-4", "muse-7-4"])
        // The words of the stored message, so that the panel shows them once.
        XCTAssertEqual(Set([first, second, third].map(\.body)), ["I will create x.txt now. OK?"])
        XCTAssertEqual(second.options, [CardOption(id: "0", label: "go on", role: .choice)])
        XCTAssertEqual(third.options, [CardOption(id: "0", label: "go on", role: .choice, isEnabled: false)])
        XCTAssertEqual(second.fingerprint, third.fingerprint)
        // The code says what the place alone does not.
        let narrow = asked() + [agent([wide(bubble), button("go on")], 25)]
        XCTAssertEqual(read(page(narrow)).cards.map(\.card.kind), [.handOff])
        XCTAssertEqual(try cards(narrow), [second])
    }

    func testAJoinedCardCanBePressed() throws {
        var transcript = MuseTranscript()
        let turn = asked() + [agent([wide(group([words("I will create"), group([words("x.txt")])])), button("go on", id: 9)], 24)]
        _ = MuseAgent.content(
            read(page(asked() + flat("Assistant message: I will create **x.txt** [[quick_reply:ab]]", 4))), isComplete: true,
            transcript: &transcript)
        var seen = read(page(turn))
        let card = try XCTUnwrap(MuseAgent.content(seen, isComplete: true, transcript: &transcript).cards?.first)
        seen.cards = transcript.join(seen)
        let answer = CardAnswer(card: card, optionID: "0", gesture: UserGesture())
        let control = MuseAgent.control(for: answer, in: seen, now: Date(), id: { UInt64($0.identifier) }) {
            AXCapture(root: $0, isComplete: true)
        }
        XCTAssertEqual(try control.get().identifier, "9")
    }

    // MARK: Lists, sources and other shapes in a message

    func testButtonsInsideAListAreNoRequest() {
        let code = group([
            group([
                group([words("bash"), button("Copy code")]),
                group([group([words("let a = 1")], "AXCodeStyleGroup")], "AXPreformattedStyleGroup"),
            ])
        ])
        let steps = group([group([words("Run this:"), code]), group([words("Then restart.")])], "AXApplicationGroup")
        let result = read(page(asked() + [agent([group([words("Do this:"), steps])], 4)]))
        XCTAssertTrue(result.cards.isEmpty)
        XCTAssertEqual(result.turns?.last?.text, "Do this:\nRun this:\nlet a = 1\nThen restart.")
        let cite = group([group([words("Paris is the capital."), button("Source 1")]), group([words("Rome too.")])], "AXApplicationGroup")
        for sources in [
            cite,
            group(
                [group([words("Paris is the capital."), group([button("Source 1")])]), group([words("Rome too.")])], "AXApplicationGroup"),
        ] {
            let cited = read(page(asked() + [agent([group([words("Facts:"), sources])], 4)]))
            XCTAssertTrue(cited.cards.isEmpty)
            XCTAssertEqual(cited.turns?.last?.text, "Facts:\nParis is the capital. Source 1\nRome too.")
        }
        // The other form may not name it. It is the same message.
        var transcript = MuseTranscript()
        func texts(_ block: [AXNode]) -> [String]? {
            MuseAgent.content(read(page(asked() + block + asked("next", 6))), isComplete: true, transcript: &transcript).messages?.messages
                .map(\.text)
        }
        let first = texts([agent([group([words("Facts:"), cite])], 4)])
        XCTAssertEqual(texts(flat("Assistant message: Facts:\n- Paris is the capital.\n- Rome too.", 14)), first)
    }

    /// Answers fill the width of the question, one by one, side by side, or in a group with a margin.
    func testShapesOfSeveralAnswers() {
        func sized(_ node: AXNode, _ width: CGFloat) -> AXNode {
            var node = node
            node.size = CGSize(width: width, height: 42)
            return node
        }
        let text = group([words("Shall I continue?")]), labels = ["continue", "No need"]
        func row(_ width: CGFloat) -> [AXNode] { labels.map { sized(button($0), width) } }
        for parts in [
            [sized(text, 582)] + row(582), [sized(text, 582)] + row(287),
            [sized(group([words("A wide table.")]), 688), sized(text, 582)] + row(582),
            [sized(text, 120), sized(group(row(100)), 120)], [sized(text, 95)] + row(95),
        ] {
            let cards = read(page(asked() + [agent(parts, 4)])).cards
            XCTAssertEqual(cards.map(\.card.kind), [.choice])
            XCTAssertEqual(cards.first?.card.options.map(\.label), labels)
        }
        // Only the question right above counts.
        XCTAssertEqual(
            read(
                page(asked() + [agent([sized(group([words("A wide table.")]), 688), sized(text, 582), sized(button("continue"), 582)], 4)])
            ).cards.map(\.card.kind), [.choice])
        for parts in [[sized(text, 582)] + row(90), [sized(text, 582), sized(group(row(90)), 582)]] {
            XCTAssertEqual(read(page(asked() + [agent(parts, 4)])).cards.map(\.card.kind), [.handOff])
        }
    }

    /// The panel can put any card aside through the session. A choice that is none must not wait for ever.
    func testAChoiceCanBePutAside() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MuseAgentTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = AgentSession(backend: FakeAgent(.muse, scenario: .choiceCard, speed: 0), store: LocalStore(folder: folder))
        await session.start()
        for _ in 0..<100 where session.current.cards.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        let current = session.current
        let card = try XCTUnwrap(current.cards.first).card
        XCTAssertEqual(card.kind, .choice)
        let isSettled = await session.settle(card: card.id, fingerprint: card.fingerprint)
        XCTAssertTrue(isSettled)
        let after = session.current
        XCTAssertFalse(AttentionRules.derive(after).contains { $0.kind == .choice })
        await session.stop()
    }

    func testAnAnswerWithOtherSignsIsNew() {
        func added(_ stored: [String], _ now: [String]) -> [String] {
            func window(_ texts: [String]) -> MessageWindow {
                MessageWindow(texts.map { ObservedMessage(text: $0, author: $0.count < 6 ? .user : .agent) })
            }
            var archive = AgentArchive()
            archive.merge(window(stored), now: Date() - 100)
            return archive.merge(window(now), now: Date(), isTimeKnown: false).map(\.text)
        }
        XCTAssertTrue(added(["one", "Well done.", "two", "Finished!"], ["three", "Finished."]).contains("Finished."))
        XCTAssertTrue(added(["one", "Finished!"], ["Finished."]).contains("Finished."))
        XCTAssertEqual(added(["one", "Well done.", "two", "Finished!"], ["one", "Well done.", "two", "Finished."]), [])
    }

    func testAQuickReplyIsNotPressedWhileMuseIsIdle() throws {
        let turn = asked() + [asking([button("go on", id: 9)])]
        func code(_ status: String?) throws -> AgentFailure.Code? {
            let seen = read(page(turn, extra: status.map { [group([words($0)], "AXApplicationStatus")] } ?? []))
            let answer = CardAnswer(card: try XCTUnwrap(seen.cards.first).card, optionID: "0", gesture: UserGesture())
            let control = MuseAgent.control(for: answer, in: seen, now: Date(), id: { UInt64($0.identifier) }) {
                AXCapture(root: $0, isComplete: true)
            }
            if case .failure(let failure) = control { return failure.code } else { return nil }
        }
        XCTAssertEqual(try code("Robin is idle"), .needsWarmUp)
        XCTAssertEqual(try code("Warming up"), .needsWarmUp)
        XCTAssertNil(try code(nil))
    }

    func testAMessageOnItsWayOrLostIsNoAnswer() {
        let before = read(page(asked() + [asking([button("go on")])])), off = asked() + [asking([button("go on", enabled: false)])]
        let hanging = read(page(off + [asked("go on", 5, busy: true)[0], group([words("Still sending")], "AXApplicationStatus")]))
        let lost = read(
            page(off + [asked("go on", 5)[0], group([words("Delivery not confirmed")], "AXApplicationAlert"), button("Try again")]))
        XCTAssertFalse(MuseAgent.isAnswered("go on", before: before, now: hanging))
        XCTAssertFalse(MuseAgent.isAnswered("go on", before: before, now: lost))
        XCTAssertTrue(MuseAgent.isAnswered("go on", before: before, now: read(page(off + asked("go on", 5)))))
    }

    /// Otherwise the record of the answer is forgotten, and the card can be pressed a second time.
    func testCardsWaitWhileMuseWrites() throws {
        var transcript = MuseTranscript()
        func cards(_ blocks: [AXNode], extra: [AXNode] = []) -> [String]? {
            MuseAgent.content(read(page(blocks, extra: extra)), isComplete: true, transcript: &transcript).cards?.map(\.id)
        }
        let turn = asked() + [asking([button("go on")])], stop = [button("Stop")]
        // Not known what waited before.
        XCTAssertNil(cards(turn, extra: stop))
        XCTAssertEqual(cards(turn), ["muse-7-4"])
        XCTAssertEqual(cards(turn, extra: stop), ["muse-7-4"])
        XCTAssertEqual(cards(asked(busy: true) + [asking([button("go on")])]), ["muse-7-4"])
        // A request is still reported.
        XCTAssertEqual(cards(turn, extra: stop + [approval("Hide details", [path("/a")])])?.count, 2)
        // The user went on.
        XCTAssertEqual(cards(turn + asked("no", 5, busy: true)), [])
        XCTAssertEqual(cards(turn), ["muse-7-4"])
    }

    func testANewBlockStopsThePress() throws {
        let turn = asked() + [asking([button("go on", id: 9)])], seen = read(page(turn))
        let answer = CardAnswer(card: try XCTUnwrap(seen.cards.first).card, optionID: "0", gesture: UserGesture())
        func code(_ now: [UInt64?]?) -> AgentFailure.Code? {
            let control = MuseAgent.control(
                for: answer, in: seen, now: Date(), id: { UInt64($0.identifier) }, capture: { AXCapture(root: $0, isComplete: true) },
                blocks: { _ in now })
            if case .failure(let failure) = control { return failure.code } else { return nil }
        }
        XCTAssertNil(code([3, nil, nil, nil, 4]))
        XCTAssertEqual(code([3, nil, nil, nil, 4, 5]), .cardGone)
        XCTAssertEqual(code(nil), .cannotRead)
    }

    /// The first look after an update or a start: other words for the same message are not a new message.
    func testStoredMessagesKeepTheirPlaceWhenTheyAreReadDifferently() {
        func upgraded(_ stored: String, _ now: [AXNode]) -> [String] {
            let head = asked("one", 1) + [agent("answer one is here", 2)] + asked("go", 7)
            var archive = AgentArchive(), transcript = MuseTranscript()
            let old = ["one", "answer one is here", "go", stored].enumerated().map {
                ObservedMessage(text: $1, author: $0 % 2 == 0 ? .user : .agent)
            }
            archive.merge(MessageWindow(old), now: Date() - 100)
            archive.markAllRead()
            for isTimeKnown in [false, true] {
                let window = MuseAgent.content(read(page(head + now)), isComplete: true, transcript: &transcript).messages!
                XCTAssertEqual(archive.merge(window, now: Date(), isTimeKnown: isTimeKnown).count, 0)
            }
            XCTAssertTrue(archive.items.allSatisfy(\.isRead))
            return archive.items.map(\.text)
        }
        let short = agent(
            [
                wide(group([group([words("Shall I continue?")]), group([words("About three minutes")])])),
                wide(button("go on", enabled: false)),
            ], 8)
        XCTAssertEqual(upgraded("Shall I continue?", [short]).last, "Shall I continue?\nAbout three minutes")
        let list = group([group([group([words("alpha")]), words(" is first")]), group([words("beta")])], "AXApplicationGroup")
        XCTAssertEqual(upgraded("Two files:\nalpha is first\nbeta", [agent([group([words("Two files:"), list])], 8)]).count, 4)
    }

    func testNothingIsLostSilently() throws {
        let code = group([group([words("let a = 1")], "AXCodeStyleGroup")], "AXPreformattedStyleGroup")
        let after = group([words("Connect your calendar first."), code, button("Connect")])
        let choices = [AXNode("AXRadioButton", label: "Red"), AXNode("AXCheckBox", label: "Blue")]
        for (block, labels) in [
            (agent([after], 4), "Connect"), (agent([group([words("Which one do you want?")])] + choices, 4), "Red\nBlue"),
        ] {
            let result = read(page(asked() + [block]))
            XCTAssertEqual(result.cards.map(\.card.kind), [.handOff])
            XCTAssertEqual(result.cards.map(\.card.body), [labels])
        }
        func request(_ details: [AXNode]) -> AXNode {
            group(
                [words("Allow writing a file?")] + details + [button("Allow"), button("Reject")], "AXApplicationGroup",
                label: "Request: write a file", id: 50)
        }
        let shown = read(page(asked(), extra: [request([path("/a/b.txt")])])).cards.map(\.card)
        XCTAssertEqual(shown.map(\.kind), [.approval])
        XCTAssertEqual(shown.first?.options.map(\.label), ["Allow", "Reject"])
        let hidden = read(page(asked(), extra: [request([])])).cards.map(\.card)
        XCTAssertEqual(hidden.map(\.kind), [.handOff])
        XCTAssertEqual(hidden.first?.body, "Allow writing a file?\nAllow\nReject")
    }

    /// The same place as an answer, but not its shape.
    func testOtherButtonsBelowAMessageAreNoChoice() {
        let text = wide(group([words("Here is a long answer about it.")]))
        func sized(_ node: AXNode, _ side: CGFloat) -> AXNode {
            var node = node
            node.size = CGSize(width: side, height: 28)
            return node
        }
        for own in [button("Show more"), sized(button("Show more"), 90), group([button("Open image")])] {
            let result = read(page(asked() + [agent([text, own], 4)]))
            XCTAssertEqual(result.cards.map(\.card.kind), [.handOff])
            XCTAssertTrue(result.cards.allSatisfy { !$0.isQuickReply && $0.buttons.isEmpty })
        }
        // An unknown tool looks like the ones next to it.
        let bar = [
            group([sized(button("Read aloud"), 28)]), group([sized(AXNode("AXPopUpButton", label: "React"), 27)]),
            group([sized(button("Reply"), 28)]),
        ]
        let result = read(page(asked() + [group([group([group([text] + bar)])], id: 4)]))
        XCTAssertTrue(result.cards.isEmpty)
        XCTAssertEqual(result.turns?.last?.text, "Here is a long answer about it.")
    }

    func testListInAMessageIsNoRequestAndIsNotLost() {
        let list = group([group([words("alpha")]), group([words("beta")])], "AXApplicationGroup")
        let result = read(page(asked() + [agent([group([words("Two files:")]), list, group([words("That is all.")])], 4)]))
        XCTAssertTrue(result.cards.isEmpty)
        XCTAssertEqual(result.turns?.last?.text, "Two files:\nalpha\nbeta\nThat is all.")
    }

    /// Chinese labels, as Muse shows them on a Chinese system.
    func testRequestInAnotherLanguage() throws {
        func request(_ details: [AXNode]) -> AXNode {
            group(
                [words("要允许重命名文件吗？")] + details + [button("允许"), button("始终允许"), button("拒绝")], "AXApplicationGroup", label: "请求：管理文件",
                id: 50)
        }
        let shown = try XCTUnwrap(read(page(asked() + [request([path("/Users/x/a.txt")])])).cards.first).card
        XCTAssertEqual(shown.kind, .approval)
        XCTAssertEqual(shown.title, "请求：管理文件")
        XCTAssertEqual(shown.options.map(\.label), ["允许", "始终允许", "拒绝"])
        XCTAssertEqual(shown.options.map(\.role), [.choice, .choice, .choice])
        XCTAssertTrue(shown.options.allSatisfy(\.isEnabled))
        // Nobody knows which of them allows something, so none can be pressed without the details.
        let hidden = try XCTUnwrap(read(page(asked() + [request([])])).cards.first).card
        XCTAssertEqual(hidden.options.map(\.isEnabled), [false, false, false])
        XCTAssertTrue(read(page(asked() + [request([])] + asked("next", 5))).cards.isEmpty)
    }

    func testUnknownButtonOfAnApprovalIsShown() throws {
        let extra = approval("Hide details", [path("/a")], allow: [button("Allow"), button("Allow for one hour")])
        let card = try XCTUnwrap(read(page([], extra: [extra])).cards.first).card
        XCTAssertEqual(card.options.map(\.label), ["Allow", "Allow for one hour", "Always allow", "Deny"])
        XCTAssertEqual(card.options.map(\.role), [.approve, .choice, .approveAlways, .deny])
    }

    // MARK: Blocked, unknown, incomplete

    func testDialog() {
        let dialog = group([button("Close"), button("")], "AXApplicationDialog", label: "Settings")
        let result = read(page([agent("old", 1)], composer: nil, extra: [dialog]))
        XCTAssertNotNil(result.dialogClose)
        XCTAssertEqual(status(result).blockers, [.dialog(title: "Settings")])
        XCTAssertEqual(status(result).gate, .locked(.blocked(.dialog(title: "Settings"))))
        let alone = read(AXNode("AXWebArea", children: [dialog]))
        XCTAssertEqual(status(alone).link, .partial(.interfaceChanged(code: "dialog")))
    }

    func testForeignDraft() {
        XCTAssertEqual(status(read(page([agent("old", 1)], composer: "half a sentence"))).gate, .locked(.blocked(.foreignDraft)))
    }

    func testUnknownPage() {
        let unknown = read(AXNode("AXWebArea", children: [group([words("something else")])]))
        XCTAssertNil(unknown.turns)
        XCTAssertEqual(status(unknown).link, .unreadable(.interfaceChanged(code: "conversation")))
        XCTAssertEqual(status(unknown).gate, .unavailable)
        XCTAssertEqual(status(unknown, isLoading: true).link, .connecting)
        XCTAssertEqual(status(read(page([agent("old", 1)], composer: nil))).link, .partial(.interfaceChanged(code: "composer")))
    }

    func testIncompleteCapture() {
        let result = status(read(page([])), isComplete: false)
        XCTAssertEqual(result.link, .partial(.timedOut))
        XCTAssertEqual(result.gate, .unavailable)
    }

    // MARK: Same answer twice

    private func turns(_ texts: [(MessageAuthor, String, UInt64)]) -> [MuseTurn] {
        texts.map { MuseTurn(author: $0.0, text: $0.1, element: $0.2) }
    }

    func testSecondEqualAnswerIsAnArrivalOnce() {
        var transcript = MuseTranscript()
        let one = turns([(.user, "ping", 1), (.agent, "ok", 2)]), two = one + turns([(.user, "ping", 3), (.agent, "ok", 4)])
        XCTAssertFalse(transcript.window(one, answerStart: 1, isGenerating: false).newArrival)
        XCTAssertFalse(transcript.window(Array(two.prefix(3)), answerStart: 3, isGenerating: true).newArrival)
        // Half written: neither shown nor counted.
        let writing = transcript.window(two, answerStart: 3, isGenerating: true)
        XCTAssertEqual(writing.messages.count, 3)
        XCTAssertFalse(writing.newArrival)
        XCTAssertTrue(transcript.window(two, answerStart: 3, isGenerating: false).newArrival)
        XCTAssertFalse(transcript.window(two, answerStart: 3, isGenerating: false).newArrival)
    }

    func testRedrawnOlderAndRebuiltPagesAreNoArrival() {
        let start = turns([(.user, "ping", 1), (.agent, "ok", 2)])
        var redrawn = MuseTranscript()
        _ = redrawn.window(start, answerStart: 1, isGenerating: false)
        XCTAssertFalse(redrawn.window(turns([(.user, "ping", 1), (.agent, "ok", 8)]), answerStart: 1, isGenerating: false).newArrival)
        var older = MuseTranscript()
        _ = older.window(start, answerStart: 1, isGenerating: false)
        XCTAssertFalse(older.window(turns([(.agent, "ok", 9)]) + start, answerStart: 2, isGenerating: false).newArrival)
        var rebuilt = MuseTranscript()
        _ = rebuilt.window(start, answerStart: 1, isGenerating: false)
        XCTAssertFalse(
            rebuilt.window(turns([(.agent, "ok", 20), (.user, "ping", 21), (.agent, "ok", 22)]), answerStart: 2, isGenerating: false)
                .newArrival)
    }

    func testWordingStaysWhenAMessageScrollsAway() {
        var transcript = MuseTranscript()
        let first = transcript.window(turns([(.agent, "Use alpha.txt - now", 1)]), answerStart: 0, isGenerating: false)
        let later = transcript.window(turns([(.agent, "Use alpha.txt now", 5), (.user, "next", 6)]), answerStart: 2, isGenerating: false)
        XCTAssertEqual(later.messages.first, first.messages.first)
    }

    func testArchiveStoresTheSecondEqualAnswer() {
        var transcript = MuseTranscript(), archive = AgentArchive()
        func take(_ list: [MuseTurn], generating: Bool = false) {
            let start = (list.lastIndex { $0.author == .user } ?? -1) + 1
            archive.merge(transcript.window(list, answerStart: start, isGenerating: generating), now: Date())
        }
        var list = turns([(.agent, "hello", 1)])
        take(list)
        for round in 0..<3 {
            let message = OutgoingMessage(text: "ping")
            archive.beginSend(message, now: Date())
            archive.finishSend(message.id, .sent)
            list += turns([(.user, "ping", UInt64(10 + round * 2))])
            take(list, generating: true)
            list += turns([(.agent, "ok", UInt64(11 + round * 2))])
            take(list)
            take(list)
        }
        XCTAssertEqual(archive.items.map(\.text), ["hello", "ping", "ok", "ping", "ok", "ping", "ok"])
    }

    // MARK: Pace and functions

    func testIntervals() {
        XCTAssertEqual([PollingPace.watching, .background, .resting].map { MuseAgent.interval($0, isEager: false) }, [2, 10, 30])
        XCTAssertEqual([PollingPace.watching, .background, .resting].map { MuseAgent.interval($0, isEager: true) }, [1, 1, 30])
    }

    func testFunctions() {
        func available(_ list: [VendorFunction]) -> Set<VendorFunctionID> { Set(list.filter { $0.availability == .available }.map(\.id)) }
        XCTAssertEqual(
            MuseAgent.functions(isRunning: false, activity: .unknown, dialog: false, isRecording: false).map(\.id), [.openVendor])
        XCTAssertEqual(
            available(MuseAgent.functions(isRunning: true, activity: .idle, dialog: false, isRecording: false)),
            [.startCall, .startVendorDictation, .quickChat, .openVendor, .checkForUpdates, .quitVendor])
        let call = MuseAgent.functions(isRunning: true, activity: .inCall(since: Date(), muted: false), dialog: true, isRecording: true)
        XCTAssertTrue(available(call).isSuperset(of: [.endCall, .toggleMute, .closeVendorDialog]))
        XCTAssertTrue(available(call).isDisjoint(with: [.startCall, .startVendorDictation, .stopVendorDictation]))
        XCTAssertEqual(call.first { $0.id == .quitVendor }?.needsSecondClick, true)
    }

    func testUnreadableClaimsNothing() {
        let set = MuseAgent.capabilities(canRead: false)
        XCTAssertFalse(set.has(.readMessages) || set.has(.noticeActivity) || set.has(.answerCards) || set.has(.sendMessage))
    }

    // MARK: Copier

    /// A page behind closures instead of Accessibility. `reads` counts captures per block.
    private final class FakePage {
        var frame: AXCapture?
        var blocks: [(id: UInt64, node: AXNode)]?
        var broken: Set<UInt64> = []
        var reads: [UInt64: Int] = [:]
        init(_ frame: AXNode, _ blocks: [(id: UInt64, node: AXNode)]?) {
            self.frame = AXCapture(root: frame, isComplete: true)
            self.blocks = blocks
        }
        var reader: MuseCopier.Reader {
            MuseCopier.Reader(
                frame: { _ in self.frame },
                blocks: { _ in
                    self.blocks?.map { block in
                        MuseCopier.Block(id: block.id) { _ in
                            self.reads[block.id, default: 0] += 1
                            return AXCapture(root: block.node, isComplete: !self.broken.contains(block.id))
                        }
                    }
                })
        }
    }
    private func history(_ first: AXNode, count: Int = 30) -> [(id: UInt64, node: AXNode)] {
        [(1, first)] + (2...UInt64(count)).map { ($0, agent("text \($0)", $0)) }
    }

    func testCopierKeepsOldTextButNeverABlockWithACardOrAStatus() {
        let retry = button("Try again", id: 1)
        let folder = agent([AXNode("AXHeading", label: "Allow access to Documents"), button("Allow access")], 1)
        let alert = group([words("Delivery not confirmed")], "AXApplicationAlert", id: 1)
        let status = group([words("Still sending")], "AXApplicationStatus", id: 1)
        let request = approval("Hide details", [path("/a.txt")])
        for (node, wanted) in [
            (agent("old", 1), 1), (user("old", 1)[0], 1), (retry, 2), (folder, 2), (alert, 2), (status, 2), (request, 2),
            (user("old", 1, busy: true)[0], 2),
        ] {
            let fake = FakePage(page([]), history(node))
            var copier = MuseCopier()
            _ = copier.copy(fake.reader, limit: 1)
            _ = copier.copy(fake.reader, limit: 1)
            XCTAssertEqual(fake.reads[1], wanted, node.subrole + node.label)
            XCTAssertEqual(fake.reads[30], 2)
        }
    }

    func testCopierReportsAnIncompleteCapture() throws {
        for broken in [UInt64(2), 30] {
            let fake = FakePage(page([]), history(agent("old", 1)))
            var copier = MuseCopier()
            fake.broken = [broken]
            XCTAssertFalse(try XCTUnwrap(copier.copy(fake.reader, limit: 1)).isComplete)
            fake.broken = []
            let whole = try XCTUnwrap(copier.copy(fake.reader, limit: 1))
            XCTAssertTrue(whole.isComplete)
            XCTAssertEqual(read(whole.root).turns?.count, 30)
        }
        let silent = FakePage(page([]), nil)
        var copier = MuseCopier()
        XCTAssertFalse(try XCTUnwrap(copier.copy(silent.reader, limit: 1)).isComplete)
        let cut = FakePage(page([]), [])
        cut.frame?.isComplete = false
        XCTAssertFalse(try XCTUnwrap(copier.copy(cut.reader, limit: 1)).isComplete)
        cut.frame = nil
        XCTAssertNil(copier.copy(cut.reader, limit: 1))
    }

    func testIncompletePageHasNeitherMessagesNorCards() {
        var transcript = MuseTranscript()
        let full = read(page(user("go", 1) + [button("Try again", id: 9)]))
        XCTAssertEqual(full.cards.count, 1)
        let cut = MuseAgent.content(full, isComplete: false, transcript: &transcript)
        XCTAssertNil(cut.messages)
        XCTAssertNil(cut.cards)
        let unknown = MuseAgent.content(read(AXNode("AXWebArea")), isComplete: true, transcript: &transcript)
        XCTAssertNil(unknown.messages)
        XCTAssertNil(unknown.cards)
        let whole = MuseAgent.content(full, isComplete: true, transcript: &transcript)
        XCTAssertEqual(whole.messages?.messages.count, 1)
        XCTAssertEqual(whole.cards?.count, 1)
    }

    // MARK: Card read again before the press

    func testAnswerUsesThePresentCardNotTheCopy() throws {
        let old = approval("Hide details", [path("/Users/x/a.txt")]), other = approval("Hide details", [path("/Users/x/b.txt")])
        let seen = read(page(user("go", 1), extra: [old]))
        let answer = CardAnswer(card: try XCTUnwrap(seen.cards.first).card, optionID: "allow", gesture: UserGesture())
        func control(_ now: AXCapture?) -> Result<AXNode, AgentFailure> {
            MuseAgent.control(for: answer, in: seen, now: Date(), id: { UInt64($0.identifier) }) { _ in now }
        }
        func code(_ now: AXCapture?) -> AgentFailure.Code? {
            if case .failure(let failure) = control(now) { return failure.code } else { return nil }
        }
        XCTAssertEqual(try control(AXCapture(root: old, isComplete: true)).get().label, "Allow")
        XCTAssertEqual(code(AXCapture(root: other, isComplete: true)), .cardChanged)
        XCTAssertEqual(code(AXCapture(root: group([]), isComplete: true)), .cardGone)
        XCTAssertEqual(code(AXCapture(root: old, isComplete: false)), .cannotRead)
        XCTAssertEqual(code(nil), .cannotRead)
    }

    func testRetryIsReadAgainToo() throws {
        let turn = user("go", 1) + [group([words("Delivery not confirmed")], "AXApplicationAlert"), button("Try again", id: 9)]
        let seen = read(page(turn))
        let answer = CardAnswer(card: try XCTUnwrap(seen.cards.first).card, optionID: "retry", gesture: UserGesture())
        func control(_ change: @escaping (AXNode) -> AXNode) -> Result<AXNode, AgentFailure> {
            MuseAgent.control(for: answer, in: seen, now: Date(), id: { UInt64($0.identifier) }) {
                AXCapture(root: change($0), isComplete: true)
            }
        }
        XCTAssertEqual(try control { $0 }.get().identifier, "9")
        // The user pressed it in Muse in the meantime: the message is on its way again.
        XCTAssertThrowsError(
            try control { node in
                var node = node
                if node.identifier == "1" { node.isBusy = true }
                return node
            }.get())
    }

    // MARK: After the press on Send

    func testAfterThePressNotSentNeedsProof() {
        let timeout = AXCode(rawValue: -25204), never = AXCode(rawValue: -25205), dead = AXCode(rawValue: -25202)
        func outcome(_ code: AXCode, emptied: Bool = false, inPage: Bool? = false, ours: Bool = true, takenBack: Bool = true) -> (
            SendOutcome, Bool
        ) {
            var tookBack = false
            let result = MuseAgent.outcome(
                code, isEmptied: emptied, isInPage: { inPage }, holdsOurs: { ours },
                takeBack: {
                    tookBack = true
                    return takenBack
                })
            return (result, tookBack)
        }
        func isUncertain(_ outcome: SendOutcome) -> Bool { if case .uncertain = outcome { return true } else { return false } }
        func isNotSent(_ outcome: SendOutcome) -> Bool { if case .notSent = outcome { return true } else { return false } }
        XCTAssertEqual(outcome(timeout, emptied: true).0, .sent)
        XCTAssertEqual(outcome(timeout, inPage: true).0, .sent)
        for code in [AXCode.success, timeout, dead] {
            // The press may still work. The text stays where it is, and the outcome does not deny the send.
            XCTAssertTrue(isUncertain(outcome(code).0))
            XCTAssertFalse(outcome(code).1)
            XCTAssertTrue(isUncertain(outcome(code, inPage: nil).0))
        }
        // The press never reached the button and our text is still there: proof.
        XCTAssertTrue(isNotSent(outcome(never).0))
        XCTAssertTrue(outcome(never).1)
        XCTAssertTrue(isUncertain(outcome(never, ours: false).0))
        XCTAssertTrue(isUncertain(outcome(never, inPage: nil).0))
    }

    func testOurMessageInThePageIsNewOnlyAfterThePreviousTail() {
        let before = turns([(.user, "ping", 1), (.agent, "ok", 2)])
        XCTAssertTrue(MuseAgent.isNew("ping", before: before, now: before + turns([(.user, "ping", 3)])))
        XCTAssertFalse(MuseAgent.isNew("ping", before: before, now: before))
        XCTAssertFalse(MuseAgent.isNew("ping", before: before, now: turns([(.user, "ping", 9)]) + before))  // older history
        XCTAssertFalse(MuseAgent.isNew("a-b", before: before, now: before + turns([(.user, "ab", 3)])))
        XCTAssertTrue(MuseAgent.isNew("ping", before: [], now: turns([(.user, "ping", 3)])))
    }

    // MARK: Wording and arrivals

    func testSimilarMessagesKeepTheirOwnWords() {
        func texts(_ window: MessageWindow) -> [String] { window.messages.map(\.text) }
        var transcript = MuseTranscript()
        let first = turns([(.user, "a-b", 1), (.agent, "ab", 2), (.agent, "/a/b", 3), (.agent, "/ab", 4)])
        XCTAssertEqual(texts(transcript.window(first, answerStart: 1, isGenerating: false)), ["a-b", "ab", "/a/b", "/ab"])
        // All redrawn, and one is gone.
        let redrawn = turns([(.user, "a-b", 11), (.agent, "ab", 12), (.agent, "/ab", 14)])
        XCTAssertEqual(texts(transcript.window(redrawn, answerStart: 1, isGenerating: false)), ["a-b", "ab", "/ab"])
        // A new one that only looks similar.
        XCTAssertEqual(
            texts(transcript.window(redrawn + turns([(.user, "x", 15), (.agent, "/a/b", 16)]), answerStart: 4, isGenerating: false)),
            ["a-b", "ab", "/ab", "x", "/a/b"])
    }

    func testWordingFollowsTheSameMessageIntoItsOtherForm() {
        var transcript = MuseTranscript()
        _ = transcript.window(turns([(.user, "q", 1), (.agent, "He said “yes”", 2), (.user, "r", 3)]), answerStart: 3, isGenerating: false)
        let later = transcript.window(
            turns([(.user, "q", 1), (.agent, "He said \"yes\"", 8), (.user, "r", 3), (.agent, "s", 4)]), answerStart: 3, isGenerating: false
        )
        XCTAssertEqual(later.messages[1].text, "He said “yes”")
        XCTAssertFalse(later.newArrival && later.messages.last?.text != "s")
    }

    func testOlderHistoryPlusRedrawnLastAnswerIsNoArrival() {
        let start = turns([(.user, "ping", 1), (.agent, "ok", 2)])
        var transcript = MuseTranscript()
        _ = transcript.window(start, answerStart: 1, isGenerating: false)
        let loaded = turns([(.user, "ping", 20), (.agent, "ok", 21), (.user, "ping", 1), (.agent, "ok", 8)])
        XCTAssertFalse(transcript.window(loaded, answerStart: 3, isGenerating: false).newArrival)
        // The next real answer still counts, even when the previous one is redrawn at the same time.
        let next = turns([(.user, "ping", 1), (.agent, "ok", 9), (.user, "ping", 30), (.agent, "ok", 31)])
        XCTAssertTrue(transcript.window(next, answerStart: 3, isGenerating: false).newArrival)
    }

    // MARK: Shortcuts, call window, focus

    func testShortcutWithoutVisibleEffectIsUncertain() {
        XCTAssertEqual(MuseAgent.outcome(.posted) { true }, .done)
        XCTAssertEqual(MuseAgent.outcome(.posted) { false }, .uncertain(AgentFailure(.timedOut)))
        XCTAssertEqual(MuseAgent.outcome(.modifiersHeld) { true }, .notDone(AgentFailure(.busy, detail: "modifier held")))
    }

    func testCallStateIsUnknownAfterAnyFailedRead() {
        typealias Window = MuseHost.CallWindow
        func window(_ code: Int32 = 0, id: String? = nil, _ capture: AXCapture? = nil) -> Window {
            Window(identifier: { (AXCode(rawValue: code), id as AnyObject?) }, capture: { capture })
        }
        func name(_ state: MuseHost.CallState) -> String {
            switch state {
            case .none: return "none";
            case .call: return "call";
            case .unknown: return "unknown"
            }
        }
        let call = group([AXNode("AXButton", identifier: "voice-call-end-control")]), other = window(id: "main")
        XCTAssertEqual(name(MuseHost.callState(nil)), "unknown")
        XCTAssertEqual(name(MuseHost.callState([])), "none")
        XCTAssertEqual(name(MuseHost.callState([other, window(-25212)])), "none")  // it has no identifier
        for code: Int32 in [-25200, -25202, -25204] { XCTAssertEqual(name(MuseHost.callState([window(code), other])), "unknown") }
        XCTAssertEqual(name(MuseHost.callState([window(id: "AmbientPanel", nil)])), "unknown")
        XCTAssertEqual(name(MuseHost.callState([window(id: "AmbientPanel", AXCapture(root: group([]), isComplete: false))])), "unknown")
        XCTAssertEqual(name(MuseHost.callState([window(id: "AmbientPanel", AXCapture(root: group([]), isComplete: true))])), "none")
        XCTAssertEqual(
            name(MuseHost.callState([window(-25204), window(id: "AmbientPanel", AXCapture(root: call, isComplete: true))])), "call")
    }

    /// Controls of the call window as read from Muse 20.1: `Mute speaker` ⇄ `Unmute speaker`, captions Off ⇄ On.
    func testSpeakerAndCaptionsOfACall() throws {
        func controls(_ speaker: String?, _ captions: AnyObject?) throws -> MuseHost.CallControls {
            var nodes = [
                AXNode("AXButton", label: "End call", identifier: "voice-call-end-control"),
                AXNode("AXCheckBox", subrole: "AXToggle", label: "Captions", identifier: "voice-call-captions-control"),
            ]
            if let speaker { nodes.append(AXNode("AXButton", label: speaker, identifier: "voice-call-speaker-control")) }
            let window = MuseHost.CallWindow(
                identifier: { (.success, "AmbientPanel" as NSString) }, capture: { AXCapture(root: self.group(nodes), isComplete: true) })
            return try XCTUnwrap(MuseHost.callState([window], value: { $0.role == "AXCheckBox" ? captions : nil }).controls)
        }
        XCTAssertEqual(try controls("Mute speaker", nil).isSpeakerOn, true)
        XCTAssertEqual(try controls("Unmute speaker", nil).isSpeakerOn, false)
        XCTAssertNil(try controls("Other words", nil).isSpeakerOn)
        XCTAssertNil(try controls(nil, nil).isSpeakerOn)
        for (value, isOn) in [
            (NSNumber(value: 0), false), (NSNumber(value: true), true), ("Off" as NSString, false), ("On" as NSString, true),
        ] as [(AnyObject, Bool)] {
            XCTAssertEqual(try controls("Mute speaker", value).showsCaptions, isOn)
        }
        XCTAssertNil(try controls("Mute speaker", nil).showsCaptions)

        func functions(_ call: MuseHost.CallControls?, _ activity: AgentActivity) -> [VendorFunction] {
            MuseAgent.functions(isRunning: true, activity: activity, dialog: false, isRecording: true, call: call)
                .filter { [.toggleSpeaker, .toggleCaptions].contains($0.id) }
        }
        let inCall = AgentActivity.inCall(since: Date(), muted: false)
        let known = functions(try controls("Unmute speaker", NSNumber(value: 1)), inCall)
        XCTAssertEqual(known.map(\.title), ["Speaker", "Captions"])
        XCTAssertEqual(known.map(\.control), [.toggle(isOn: false), .toggle(isOn: true)])
        XCTAssertEqual(known.map(\.availability), [.available, .available])
        XCTAssertTrue(functions(try controls("Other words", nil), inCall).allSatisfy { $0.availability == .unavailable(.notNow) })
        XCTAssertTrue(functions(nil, .idle).allSatisfy { $0.availability == .unavailable(.notNow) })
    }

    func testASwitchIsPressedOnceAndReadBack() {
        var presses = 0, wanted: [Bool] = []
        func toggle(_ before: Bool?, _ value: String?, reached: Bool, code: Int32 = 0) -> ActionOutcome {
            (presses, wanted) = (0, [])
            return MuseAgent.toggle(
                from: before, wanted: value,
                press: {
                    presses += 1; return AXCode(rawValue: code)
                },
                reaches: {
                    wanted.append($0); return reached
                })
        }
        XCTAssertEqual(toggle(false, "true", reached: true, code: -25200), .done)
        XCTAssertEqual(wanted, [true])
        XCTAssertEqual(presses, 1)
        // It is already as the user wants it.
        XCTAssertEqual(toggle(true, "true", reached: false), .done)
        XCTAssertEqual(presses, 0)
        if case .notDone = toggle(nil, "true", reached: true) {} else { XCTFail("pressed without a known state") }
        XCTAssertEqual(presses, 0)
        if case .uncertain = toggle(false, "true", reached: false) {} else { XCTFail("no effect was seen") }
        XCTAssertEqual(presses, 1)
    }

    /// Seen in the real app: "End Call" was refused as "not running" while Muse was running.
    func testOneEmptyListOfProcessesIsNotTheEnd() {
        var held = Processes.Held(), list: [pid_t] = [], paths: [pid_t: String] = [:]
        func running() -> [pid_t] { held.running("x", list: { _ in list }, path: { paths[$0] }) }
        XCTAssertEqual(running(), [])
        (list, paths) = ([5], [5: "/Muse"])
        XCTAssertEqual(running(), [5])
        list = []
        XCTAssertEqual(running(), [5])
        // The number belongs to another program now.
        paths = [5: "/Other"]
        XCTAssertEqual(running(), [])
        paths = [5: "/Muse"]
        XCTAssertEqual(running(), [])
        list = [5]
        XCTAssertEqual(running(), [5])
        (list, paths) = ([], [:])
        XCTAssertEqual(running(), [])
        list = [5, 6]
        XCTAssertEqual(running(), [5, 6])
    }

    func testFocusGoesBackOnlyWhileMuseTookIt() {
        let muse: pid_t = 10, before: pid_t = 20, third: pid_t = 30
        func rule(back: pid_t? = 20) -> MuseHost.FocusRule { MuseHost.FocusRule(start: 100, muse: muse, back: back) }
        func step(
            _ rule: inout MuseHost.FocusRule, _ now: TimeInterval, _ front: pid_t?, alive: Bool = true, switched: Bool = false,
            cancelled: Bool = false
        ) -> MuseHost.FocusRule.Step {
            rule.step(now: now, front: front, isBackAlive: alive, userSwitched: switched, isCancelled: cancelled)
        }
        var normal = rule()
        XCTAssertEqual(step(&normal, 100.1, muse), .wait)
        XCTAssertEqual(step(&normal, 100.5, muse), .giveBack)
        XCTAssertEqual(step(&normal, 100.6, before), .wait)
        XCTAssertEqual(step(&normal, 100.9, muse), .giveBack)  // Muse takes it a second time
        XCTAssertEqual(step(&normal, 101, third), .stop)
        XCTAssertEqual(step(&normal, 102, muse), .stop)  // and stays stopped
        for (alive, switched, cancelled) in [(false, false, false), (true, true, false), (true, false, true)] {
            var rule = rule()
            XCTAssertEqual(step(&rule, 100.5, muse, alive: alive, switched: switched, cancelled: cancelled), .stop)
            XCTAssertEqual(step(&rule, 101, muse), .stop)
        }
        var unknown = rule(back: nil)
        XCTAssertEqual(step(&unknown, 100.5, muse), .stop)
        var late = rule()
        XCTAssertEqual(step(&late, 107.1, muse), .stop)
    }

    // MARK: Delivery

    func testDeliveryStates() {
        let sending = group([words("Still sending")], "AXApplicationStatus"),
            alert = group([words("Delivery not confirmed")], "AXApplicationAlert")
        let again = button("Try again", id: 9)
        func state(_ blocks: [AXNode], extra: [AXNode] = []) -> MuseTurnState { read(page(blocks, extra: extra)).state }
        XCTAssertEqual(state(user("go", 1)), .idle)
        XCTAssertEqual(state(user("go", 1, busy: true)), .working)
        XCTAssertEqual(state(user("go", 1, busy: true) + [sending]), .sending)
        XCTAssertEqual(state(user("go", 1, busy: true) + [sending], extra: [button("Stop")]), .sending)
        XCTAssertEqual(state(user("go", 1) + [alert, again]), .notConfirmed)
        XCTAssertEqual(state(user("go", 1) + [group([words("Something went wrong")], "AXApplicationAlert"), again]), .failed)
        XCTAssertEqual(state(user("go", 1) + [alert, again] + user("next", 2)), .idle)
        // The words alone, said by the agent, are no state.
        XCTAssertEqual(state(user("go", 1) + [agent("Still sending", 2), agent("Delivery not confirmed", 3)]), .idle)
    }

    private func sending(_ text: String = "go", _ id: UInt64 = 1) -> [AXNode] {
        user(text, id, busy: true) + [group([words("Still sending")], "AXApplicationStatus")]
    }

    func testPendingKeepsItsStartTime() {
        var delivery = MuseDelivery()
        let start = Date(timeIntervalSince1970: 1000)
        func take(_ blocks: [AXNode], _ seconds: TimeInterval, complete: Bool = true) -> VendorDelivery {
            delivery.read(read(page(blocks)), isComplete: complete, now: start + seconds)
        }
        XCTAssertEqual(take(user("go", 1, busy: true), -1), .unknown)
        XCTAssertEqual(take(sending(), 0), .pending(since: start))
        XCTAssertEqual(take(sending(), 90), .pending(since: start))
        // Not read is unknown, but it is no new start.
        XCTAssertEqual(take(sending(), 100, complete: false), .unknown)
        XCTAssertEqual(delivery.read(read(AXNode("AXWebArea")), isComplete: true, now: start + 101), .unknown)
        // The same message in a new block.
        XCTAssertEqual(take(sending("go", 5), 110), .pending(since: start))
        // The next message with the same words has its own start.
        XCTAssertEqual(take(user("go", 5) + sending("go", 6), 120), .pending(since: start + 120))
        let alert = [group([words("Delivery not confirmed")], "AXApplicationAlert"), button("Try again", id: 9)]
        for time in [400.0, 500] { XCTAssertEqual(take(user("go", 6) + alert, time), .notConfirmed) }
        XCTAssertEqual(read(page(user("go", 6) + alert)).cards.map(\.card.kind), [.retry])
        // "Try again" is a new try.
        XCTAssertEqual(take(sending("go", 7), 510), .pending(since: start + 510))
        // An answer alone is not Muse saying "delivered".
        XCTAssertEqual(take(user("go", 7) + [agent("ok", 8)], 520), .unknown)
    }

    func testSendingIsNotTheAgentWorking() {
        XCTAssertFalse(MuseAgent.isWorking(read(page(sending(), extra: [button("Stop")]))))
        XCTAssertTrue(MuseAgent.isWorking(read(page(user("go", 1, busy: true)))))
        XCTAssertFalse(MuseAgent.isWorking(read(page(user("go", 1)))))
    }

    // MARK: Unanswered is not missing

    private struct Item { var name: String?; var code: Int32 = 0; var below: [Item] = [] }
    private func name(_ lookup: Lookup<Item>) -> String {
        switch lookup {
        case .found(let item): return item.name ?? "";
        case .missing: return "missing";
        case .unanswered: return "unanswered"
        }
    }

    func testUnansweredListIsNotMissing() {
        func first(_ code: Int32, _ items: [Item]) -> String {
            name(.first(in: (AXCode(rawValue: code), items), where: { $0.name.map { $0 == "x" } }))
        }
        XCTAssertEqual(first(0, [Item(name: "a"), Item(name: "x")]), "x")
        XCTAssertEqual(first(0, [Item(name: "a")]), "missing")
        XCTAssertEqual(first(-25212, []), "missing")
        for code: Int32 in [-25204, -25202] { XCTAssertEqual(first(code, []), "unanswered") }
        XCTAssertEqual(first(0, [Item(name: nil), Item(name: "a")]), "unanswered")
        XCTAssertEqual(first(0, [Item(name: nil), Item(name: "x")]), "x")
    }

    func testUnansweredTreeIsNotMissing() {
        func search(_ item: Item, seconds: TimeInterval = 5) -> String {
            name(
                .below(
                    item, until: Date() + seconds, matches: { $0.name.map { $0 == "x" } },
                    children: { (AXCode(rawValue: $0.code), $0.below) }))
        }
        let silent = Item(name: "b", code: -25204)
        XCTAssertEqual(search(Item(name: "a", below: [silent, Item(name: "x")])), "x")
        XCTAssertEqual(search(Item(name: "a", below: [silent, Item(name: "c")])), "unanswered")
        XCTAssertEqual(search(Item(name: "a", below: [Item(name: nil)])), "unanswered")
        XCTAssertEqual(search(Item(name: "a", below: [Item(name: "c")])), "missing")
        XCTAssertEqual(search(Item(name: "a"), seconds: -1), "unanswered")
    }

    func testDeadControlAfterAPressIsUncertain() {
        func isNotDone(_ code: Int32) -> Bool {
            if case .notDone = MuseAgent.outcome(AXCode(rawValue: code)) { return true } else { return false }
        }
        XCTAssertFalse(isNotDone(-25202))
        XCTAssertFalse(isNotDone(-25204))
        XCTAssertFalse(isNotDone(0))
        XCTAssertTrue(isNotDone(-25205))
    }

    // MARK: The driver's own refusals, call window, start

    func testDriverRefusesToSend() throws {
        let dialog = group([button("Close")], "AXApplicationDialog", label: "Settings"), send = button("Send")
        func start(_ composer: String?, _ extra: [AXNode] = []) -> AgentFailure.Code? {
            MuseAgent.refusal(toSendIn: read(page([agent("old", 1)], composer: composer, extra: extra)))?.code
        }
        XCTAssertNil(start(""))
        XCTAssertEqual(start("", [dialog]), .dialogOpen)
        XCTAssertEqual(start("half a sentence", [dialog]), .dialogOpen)
        XCTAssertEqual(start(nil, [dialog]), .dialogOpen)
        XCTAssertEqual(start("half a sentence"), .foreignDraft)
        XCTAssertEqual(start(nil), .cannotRead)
        // The dialog opens after our text was written: `Send` is there and is not pressed.
        func press(_ extra: [AXNode]) -> Result<AXNode, AgentFailure> {
            MuseAgent.sendButton(in: read(page([], composer: "ours", extra: extra)))
        }
        func code(_ extra: [AXNode]) -> AgentFailure.Code? {
            if case .failure(let failure) = press(extra) { return failure.code } else { return nil }
        }
        XCTAssertEqual(try press([send]).get().label, "Send")
        XCTAssertEqual(code([send, dialog]), .dialogOpen)
        XCTAssertEqual(code([send, send]), .ambiguousControl)
        XCTAssertEqual(code([button("Send", enabled: false)]), .controlDisabled)
        XCTAssertEqual(code([]), .controlNotFound)
    }

    func testCallWindowMayTakeSixSecondsButIsNotWaitedForLonger() {
        // 2.7 s were measured.
        XCTAssertEqual(MuseHost.callWindowTime, 6)
        let host = MuseHost(pid: 0), start = Date()
        var looks = 0
        XCTAssertTrue(
            host.wait(MuseHost.callWindowTime, step: 1000) {
                looks += 1
                return looks == 3
            })
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testWindowIsClosedAfterAStart() {
        func step(_ rule: inout MuseHost.LaunchRule, _ now: TimeInterval, window: Bool, tookOver: Bool = false, cancelled: Bool = false)
            -> MuseHost.LaunchRule.Step
        {
            rule.step(now: now, showsWindow: window, tookOver: tookOver, isCancelled: cancelled)
        }
        var normal = MuseHost.LaunchRule(start: 100)
        XCTAssertEqual(step(&normal, 101, window: false), .wait)
        XCTAssertEqual(step(&normal, 101.2, window: true), .close)
        XCTAssertEqual(step(&normal, 101.4, window: true), .wait)
        XCTAssertEqual(step(&normal, 101.6, window: false), .wait)
        XCTAssertEqual(step(&normal, 102.5, window: true), .close)  // Muse shows it once more
        XCTAssertEqual(step(&normal, 103, window: false), .wait)
        XCTAssertEqual(step(&normal, 105.1, window: false), .end(.closed))
        var stubborn = MuseHost.LaunchRule(start: 100)
        XCTAssertEqual(step(&stubborn, 101, window: true), .close)
        XCTAssertEqual(step(&stubborn, 109.1, window: true), .end(.stillOpen))
        var none = MuseHost.LaunchRule(start: 100)
        XCTAssertEqual(step(&none, 109, window: false), .wait)
        XCTAssertEqual(step(&none, 110.1, window: false), .end(.noWindow))
        for (tookOver, cancelled) in [(true, false), (false, true)] {
            var rule = MuseHost.LaunchRule(start: 100)
            XCTAssertEqual(step(&rule, 101, window: true, tookOver: tookOver, cancelled: cancelled), .end(.left))
        }
        XCTAssertEqual(MuseAgent.outcome(MuseHost.LaunchRule.End.closed), .done)
        XCTAssertEqual(MuseAgent.outcome(MuseHost.LaunchRule.End.left), .done)
        XCTAssertEqual(MuseAgent.outcome(MuseHost.LaunchRule.End.noWindow), .done)
        XCTAssertEqual(
            MuseAgent.outcome(MuseHost.LaunchRule.End.stillOpen),
            .uncertain(AgentFailure(.vendorWindowOnScreen, detail: "window still open")))
    }

    func testTakingOverIsNotTheSameAsHavingNobodyToGiveBackTo() {
        func tookOver(front: pid_t?, switched: Bool = false) -> Bool {
            // Before Muse an app was in front that must not be activated by us.
            var rule = MuseHost.FocusRule(start: 100, muse: 10, back: nil, before: 40)
            _ = rule.step(now: 100.1, front: front, isBackAlive: false, userSwitched: switched, isCancelled: false)
            return rule.tookOver
        }
        XCTAssertFalse(tookOver(front: 10))
        XCTAssertFalse(tookOver(front: 40))
        XCTAssertFalse(tookOver(front: nil))
        XCTAssertTrue(tookOver(front: 30))
        XCTAssertTrue(tookOver(front: 10, switched: true))
    }

    /// The window goes away again by itself after a start, so the panel must not announce that it stays.
    func testStartIsAFlashAndOpenIsNot() {
        func open(_ isRunning: Bool) -> VendorFunction? {
            MuseAgent.functions(isRunning: isRunning, activity: .idle, dialog: false, isRecording: false).first { $0.id == .openVendor }
        }
        XCTAssertEqual(open(false)?.sideEffect.kind, .flash)
        XCTAssertEqual(open(true)?.sideEffect.kind, .opensWindow)
    }

    // MARK: Formatted messages

    private func pre(_ pieces: AXNode...) -> AXNode { group([group(pieces, "AXCodeStyleGroup")], "AXPreformattedStyleGroup") }
    private func inlineCode(_ text: String) -> AXNode { group([words(text)], "AXCodeStyleGroup") }
    private func link(_ text: String) -> AXNode { AXNode("AXLink", children: [words(text)], link: URL(string: "https://example.com")) }
    private func turn(_ bubbles: [AXNode]) -> MuseTurn? { read(page(asked() + [agent(bubbles, 4)])).turns?.last }
    /// Every block as its kind and its words.
    private func shape(_ bubbles: [AXNode]) -> [String]? {
        turn(bubbles)?.layout?.blocks.map { block in
            func said(_ spans: [MessageSpan]) -> String { spans.map(\.text).joined() }
            switch block {
            case .paragraph(let spans): return "p " + said(spans)
            case .heading(let spans, _): return "h " + said(spans)
            case .listItem(let spans, let ordinal, let depth): return "\(ordinal.map(String.init) ?? "•")\(depth) " + said(spans)
            case .listText(let spans, _, let depth): return "+\(depth) " + said(spans)
            case .quote(let spans): return "> " + said(spans)
            case .code(let code, _): return "code " + code
            case .table(let rows, _): return "table " + rows.map { $0.map(said).joined(separator: "|") }.joined(separator: "/")
            case .divider: return "-"
            }
        }
    }

    func testLayoutNeverOutlivesItsText() {
        var transcript = MuseTranscript()
        func last(_ block: [AXNode]) -> ObservedMessage? {
            MuseAgent.content(read(page(asked() + block)), isComplete: true, transcript: &transcript).messages?.messages.last
        }
        XCTAssertNotNil(last([agent([group([words("Checking "), inlineCode("build.log"), words(" now.")])], 4)])?.layout)
        let finished = last([agent([group([words("Finished. Two tests failed.")])], 4)])
        XCTAssertEqual(finished?.text, "Finished. Two tests failed.")
        XCTAssertNil(finished?.layout)
        // The other form of the same words says more.
        XCTAssertNotNil(last(flat("Assistant message: **Finished.** Two tests failed.", 14))?.layout)
        XCTAssertEqual(last([agent([group([words("Finished. Two tests failed.")])], 24)])?.layout?.source, .markdown)
        // The same element is a request now.
        let request = last([agent([AXNode("AXHeading", label: "Plan"), group([words("Finished. Two tests failed.")]), button("Open")], 24)])
        XCTAssertEqual(request?.text, "Finished. Two tests failed.")
        XCTAssertNil(request?.layout)
        XCTAssertEqual(request?.isPlain, true)
    }

    func testStoredButtonNamesAreFoundInTheMarkdownForm() throws {
        let context = [
            ObservedMessage(text: "u1", author: .user), ObservedMessage(text: "a1", author: .agent),
            ObservedMessage(text: "u2", author: .user),
        ]
        let block = flat("Assistant message: ## Use\n\n```sh\nls\n```\nExample:\n\n```swift\nlet a = 1\n```\n\nThen run it.", 4)
        let now = try XCTUnwrap(read(page(asked() + block)).turns?.last)
        XCTAssertEqual(now.text, "Use\nls\nExample:\nlet a = 1\nThen run it.")
        for old in [
            "Use\nls\nExample: Copy code Download code\nlet a = 1\nThen run it.",
            "Use\nls\nExample:\nswift Copy code Download code\nlet a = 1\nThen run it.",
            "Use Copy code Download code\nls\nExample: Copy code Download code\nlet a = 1\nThen run it.",
        ] {
            var archive = AgentArchive()
            archive.merge(MessageWindow(context + [ObservedMessage(text: old, author: .agent)]), now: Date())
            archive.markAllRead()
            let new = archive.merge(
                MessageWindow(context + [ObservedMessage(text: now.text, author: .agent, formerly: now.formerly, layout: now.layout)]),
                now: Date(), isTimeKnown: false)
            XCTAssertTrue(new.isEmpty, old)
            XCTAssertEqual(archive.items.count, 4)
            XCTAssertEqual(archive.items.last?.text, now.text)
            XCTAssertEqual(archive.items.last?.isRead, true)
        }
        XCTAssertEqual(read(page(flat("Assistant message: no **code**", 4))).turns?.last?.formerly, [])
    }

    func testButtonsOfACodeBlockAreNoAnswers() {
        let bar = [button("Copy code"), button("Download code")]
        for tools in [bar, [group([words("bash")] + bar)], [button("Copied"), button("Download code")]] {
            for name in ["Approval request for Run", "Run command"] {
                let request = group(
                    [words("Run this?")] + tools + [pre(words("rm x")), button("Deny"), button("Copy code"), button("Allow")],
                    "AXApplicationGroup", label: name, id: 50)
                for root in [page(asked() + [request]), page(asked(), extra: [request])] {
                    let cards = read(root).cards.map(\.card)
                    XCTAssertEqual(cards.map { $0.options.map(\.label) }, [["Deny", "Copy code", "Allow"]], name)
                    XCTAssertEqual(cards.first?.details, .shown([CardDetail(.command, "rm x")]))
                }
            }
        }
    }

    func testNativeLayoutKeepsParagraphsAndLines() {
        let heading = AXNode("AXHeading", label: "H", headingLevel: 2)
        XCTAssertEqual(
            shape([
                group([group([words("First paragraph.")]), group([words("Second.")]), group([words("See "), link("guide"), words(".")])])
            ]),
            ["p First paragraph.", "p Second.", "p See guide."])
        XCTAssertEqual(
            shape([group([words("Status: ok"), words("Path "), inlineCode("a.txt"), words("Next line")])]),
            ["p Status: ok\nPath a.txt\nNext line"])
        XCTAssertEqual(shape([group([heading, words("Read "), link("this"), words(" now.")])]), ["h H", "p Read this now."])
        XCTAssertEqual(shape([heading, words("Read "), link("this"), words(" now.")]), ["h H", "p Read this now."])
        // Chinese letters have no spaces around code.
        XCTAssertEqual(shape([group([words("\u{6587}"), inlineCode("a.txt"), words("\u{5DF2}")])]), ["p \u{6587}a.txt\u{5DF2}"])
        XCTAssertEqual(
            shape([group([words("Ignore ("), inlineCode("a"), words("):"), words(".gitignore")])]), ["p Ignore (a):\n.gitignore"])
        let inner = group([group([group([words("inner")])])], "AXApplicationGroup")
        XCTAssertEqual(
            shape([
                group([
                    group(
                        [
                            group([group([words("Use "), inlineCode("x")]), group([words("More")])]),
                            group([words("Use "), inlineCode("x"), words(" and "), link("y"), inner]),
                        ], "AXApplicationGroup"), group([words("end")]),
                ])
            ]),
            ["•0 Use x", "+0 More", "•0 Use x and y", "•1 inner", "p end"])
        XCTAssertEqual(
            shape([AXNode("AXGroup", subrole: "AXBlockQuote", children: [group([words("one")]), group([words("two")])])]),
            ["> one", "> two"])
        // Nobody can tell whether this is one line or two.
        XCTAssertNil(shape([group([link("guide"), words("Next line")])]))
        XCTAssertNil(shape([heading, group([words("goes "), group([words("on")])])]))
        for bubbles in [[group([link("guide"), words("Next line")])], [heading, group([words("goes "), group([words("on")])])]] {
            XCTAssertFalse(turn(bubbles)?.text.isEmpty ?? true)
        }
    }

    func testCodeBarWithALanguageOrAPressedButton() throws {
        let code = pre(words("let a = 1")), buttons = [button("Copy code"), button("Download code")],
            clean = "Example:\nlet a = 1\nThen run it."
        let labelled = [group([words("swift")] + buttons), code], pressed = [button("Copied"), button("Download code"), code]
        for bar in [labelled, pressed, [group([words("swift"), group([button("Copied")])]), code]] {
            let message = try XCTUnwrap(turn([group([words("Example:")] + bar + [words("Then run it.")])]))
            XCTAssertEqual(message.text, clean)
            XCTAssertEqual(message.layout?.copyText, "Example:\n\nlet a = 1\n\nThen run it.")
        }
        let old = turn([group([words("Example:")] + labelled + [words("Then run it.")])])?.formerly
        XCTAssertEqual(old, ["Example:\nswift Copy code Download code\nlet a = 1\nThen run it."])
        // What the last version stored, which knew one of the two bars.
        let mixed = turn([group([words("Example:")] + buttons + [code, words("Then:")] + pressed)])
        XCTAssertEqual(mixed?.text, "Example:\nlet a = 1\nThen:\nlet a = 1")
        XCTAssertEqual(mixed?.formerly.last, "Example:\nlet a = 1\nThen: Copied let a = 1")

        // Words of the message stay.
        XCTAssertEqual(turn([group([words("First:"), group([words("Example")] + buttons), code])])?.text, "First:\nExample\nlet a = 1")
        XCTAssertEqual(turn([group([words("First:"), words("swift")] + buttons + [code])])?.text, "First:\nswift\nlet a = 1")
        let sentence = [group([words("First:"), group([words("Press this to copy the code.")] + buttons), code])]
        XCTAssertEqual(turn(sentence)?.text, "First:\nPress this to copy the code. Copy code Download code\nlet a = 1")
        XCTAssertEqual(
            turn([group([words("Press")] + buttons), group([words("Then go on.")]), code])?.text,
            "Press Copy code Download code\nThen go on.\nlet a = 1")
    }

    func testPiecesOfCodeKeepTheirLines() {
        func code(_ node: AXNode) -> String? { shape([node])?.first }
        XCTAssertEqual(code(pre(words("func"), words(" run() {\n    "), words("go"), words("()\n}"))), "code func run() {\n    go()\n}")
        XCTAssertEqual(code(pre(words("let "), words("x"), words(" = 1"))), "code let x = 1")
        XCTAssertEqual(
            code(pre(group([words("if ready {")]), group([]), group([words("    "), words("run"), words("()")]), group([words("}")]))),
            "code if ready {\n\n    run()\n}")
        var own = pre(words("let"), words("x"))
        own.text = "let x\n  = 1"
        XCTAssertEqual(code(own), "code let x\n  = 1")
        // Lines or words? The tree does not tell.
        XCTAssertNil(code(pre(words("let"), words("x"), words("= 1"))))
        XCTAssertNil(code(pre(words("if ready {"), words("    run()"), words("}"))))
        XCTAssertEqual(turn([pre(words("let"), words("x"), words("= 1"))])?.text, "let\nx\n= 1")
    }

    func testUnlistedLanguageGivesNoAnswers() {
        let bar = [words("mermaid"), button("Copy code"), button("Download code")], code = pre(words("graph TD"))
        for frame in [
            [group([group(bar), code])], [group(bar), code], [group(bar + [code])], [group([group(bar), group([code])])], bar + [code],
        ] {
            for name in ["Approval request for Run", "Run command"] {
                let request = group(
                    [words("Run this?")] + frame + [button("Deny"), button("Allow")], "AXApplicationGroup", label: name, id: 50)
                for root in [page(asked() + [request]), page(asked(), extra: [request])] {
                    XCTAssertEqual(read(root).cards.map { $0.card.options.map(\.label) }, [["Deny", "Allow"]])
                }
            }
        }
    }

    /// What the archive holds after each of these looks.
    private func stored(_ looks: [[AXNode]]) -> [String] {
        var transcript = MuseTranscript(), archive = AgentArchive()
        for (index, look) in looks.enumerated() {
            guard let window = MuseAgent.content(read(page(look)), isComplete: true, transcript: &transcript).messages else { continue }
            archive.merge(window, now: Date(), isTimeKnown: index > 0)
        }
        return archive.items.filter { $0.author == .agent }.map(\.text)
    }

    func testFirstWordsStayAfterAChangeOfForm() {
        let markdown = asked() + flat("Assistant message: Use the file `a.txt` for this step.", 14)
        func native(_ more: String = "", id: UInt64 = 4, busy: Bool = false) -> [AXNode] {
            asked(busy: busy) + [agent([group([words("Use the file "), inlineCode("a.txt"), words(" for this step." + more)])], id)]
        }
        let lines = "Use the file\na.txt\nfor this step."
        XCTAssertEqual(stored([markdown, native(), native(), native()]), ["Use the file a.txt for this step."])
        XCTAssertEqual(stored([native(), markdown, markdown]), [lines])
        XCTAssertEqual(stored([native(), markdown, markdown, native(id: 24), native(id: 24), markdown]), [lines])
        // Redrawn while the next part is being written.
        XCTAssertEqual(stored([markdown, native(busy: true), native(busy: true), native()]), ["Use the file a.txt for this step."])
        // Really changed: reported as before, and once.
        let grown = " Then restart."
        XCTAssertEqual(stored([markdown, native(), native(grown), native(grown)]), ["Use the file a.txt for this step.", lines + grown])
        XCTAssertEqual(
            stored([
                native(busy: true), native(grown, busy: true), native(grown),
                asked() + flat("Assistant message: Use the file `a.txt` for this step. Then restart.", 14), native(grown, id: 24),
                native(grown, id: 24),
            ]),
            [lines + grown])
    }

    func testWordAboveCodeIsMatchedInBothForms() throws {
        let buttons = [button("Copy code"), button("Download code")], code = pre(words("graph TD"))
        func native(_ label: String, _ id: UInt64 = 4) -> [AXNode] {
            asked() + [agent([group([words("First:"), group([words(label)] + buttons), code])], id)]
        }
        func markdown(_ above: String, _ language: String) -> [AXNode] {
            asked() + flat("Assistant message: First:\n\(above)\n```\(language)\ngraph TD\n```", 14)
        }
        for (label, above, language) in [("mermaid", "", "mermaid"), ("Mermaid", "", "mermaid"), ("Example", "Example", "")] {
            let page = native(label), flat = markdown(above, language)
            let kept = "First:\n\(label)\ngraph TD"
            XCTAssertEqual(stored([page, flat, flat, native(label, 24)]), [kept])
            XCTAssertEqual(stored([flat, page, page, flat]).count, 1)
            // After a restart.
            let context = [ObservedMessage(text: "u1", author: .user), ObservedMessage(text: "a1", author: .agent)]
            func message(_ look: [AXNode]) throws -> ObservedMessage {
                let turn = try XCTUnwrap(read(self.page(look)).turns?.last)
                return ObservedMessage(text: turn.text, author: .agent, formerly: turn.formerly)
            }
            for (before, now) in [(page, flat), (flat, page)] {
                var archive = AgentArchive()
                archive.merge(MessageWindow(context + [try message(before)]), now: Date())
                XCTAssertTrue(archive.merge(MessageWindow(context + [try message(now)]), now: Date(), isTimeKnown: false).isEmpty, label)
            }
        }
        // A message that is only a piece of code, and two labels of which one is a word of the message.
        XCTAssertEqual(
            stored([
                asked() + [agent([group([words("mermaid")] + buttons), code], 4)],
                asked() + flat("Assistant message: ```mermaid\ngraph TD\n```", 14),
            ]),
            ["mermaid\ngraph TD"])
        let two = agent(
            [
                group([
                    words("First:"), group([words("Example")] + buttons), code, words("Then:"), group([words("mermaid")] + buttons), code,
                ])
            ], 4)
        XCTAssertEqual(
            stored([
                asked() + [two],
                asked() + flat("Assistant message: First:\nExample\n```\ngraph TD\n```\nThen:\n```mermaid\ngraph TD\n```", 14),
            ]).count, 1)
    }
}

import AgentCore
import XCTest
@testable import AgentUI

@MainActor
final class ActionTests: XCTestCase {
    /// A click on something that has been there for a while.
    private func click(_ title: String, in stage: Stage) {
        stage.skipClickDelay()
        stage.click(title)
    }

    private func write(_ text: String, to agent: AgentID, in stage: Stage) {
        stage.model.drafts[agent] = text
        stage.model.send(agent)
    }

    // MARK: Text is never lost

    func testRejectedTextReturns() async {
        let stage = await Stage(.rejectedSend)
        stage.model.route = .agent(.muse)
        write("Keep Thursday free too", to: .muse, in: stage)
        XCTAssertEqual(stage.model.draft(.muse), "")
        await stage.wait("returned") { stage.model.draft(.muse) == "Keep Thursday free too" }
        XCTAssertEqual(stage.model.notice, "Not sent. Muse did not accept the text. The text is back in the field.")
        await stage.end()
    }

    func testReturnedTextDoesNotReplaceNewText() async {
        let stage = await Stage(.quiet)
        stage.model.drafts[.muse] = "new"
        stage.model.restore("old", to: .muse)
        XCTAssertEqual(stage.model.draft(.muse), "old\nnew")
        await stage.end()
    }

    func testUncertainSend() async {
        let stage = await Stage(.uncertainSend)
        stage.model.route = .agent(.muse)
        write("Keep Thursday free too", to: .muse, in: stage)
        await stage.wait("uncertain") { stage.button("Mark as Not Sent") != nil }
        stage.model.drafts[.muse] = "something else"
        XCTAssertEqual(stage.model.conversation?.input?.send.isEnabled, false)
        stage.model.send(.muse)
        XCTAssertEqual(stage.model.draft(.muse), "something else")
        stage.model.drafts[.muse] = ""
        click("Mark as Not Sent", in: stage)
        await stage.wait("text back") { stage.model.draft(.muse) == "Keep Thursday free too" }
        await stage.end()
    }

    func testQueueAndTakeBack() async {
        let stage = await Stage(.needsWarmUp, on: .dot)
        stage.model.route = .agent(.dot)
        write("Leave out the third item for now", to: .dot, in: stage)
        await stage.wait("queued") { stage.button("Edit") != nil }
        XCTAssertTrue(stage.model.hasUnsentText)
        click("Edit", in: stage)
        await stage.wait("text back") { stage.model.draft(.dot) == "Leave out the third item for now" }
        // Queue again and send with the flash that was announced.
        stage.model.send(.dot)
        await stage.wait("queued") { stage.button("Send Now") != nil }
        await stage.wait("not busy") { stage.button("Send Now")?.isEnabled == true }
        click("Send Now", in: stage)
        await stage.wait("sent") {
            stage.state(.dot).items.contains { $0.text == "Leave out the third item for now" && $0.delivery == .sent }
        }
        await stage.wait("panel may close") { !stage.model.keepsPanelOpen }
        await stage.end()
    }

    func testQuitAsksWhileTextWaits() async {
        let stage = await Stage(.quiet)
        stage.model.drafts[.muse] = "not finished"
        stage.click("Quit YourTurnBar")
        XCTAssertEqual(stage.quits, 0)
        stage.click("Quit YourTurnBar")
        XCTAssertEqual(stage.quits, 1)
        stage.model.panelDidClose()
        XCTAssertEqual(stage.model.draft(.muse), "not finished")
        await stage.end()
    }

    // MARK: Cards

    func testApprovalIsPressedOnceAndOnlyAfterTheDelay() async {
        let backend = ScriptedBackend(.muse)
        let card = ActionCard(
            id: "1", kind: .approval, title: "T", details: .shown([CardDetail(.path, "~/a")]),
            options: [
                CardOption(id: "0", label: "Allow", role: .approve),
                CardOption(id: "1", label: "Always allow", role: .approveAlways),
            ])
        backend.show(cards: [card])
        let stage = await Stage(backends: [backend])
        stage.click("Allow Once")
        await stage.settle(0.1)
        XCTAssertEqual(backend.answers.count, 0, "just appeared")

        // The second click for a lasting permission must not come from a double click.
        stage.skipClickDelay()
        stage.click("Always Allow…")
        stage.click("Always Allow")
        await stage.settle(0.1)
        XCTAssertEqual(backend.answers.count, 0)
        stage.click("Cancel")
        stage.skipClickDelay()
        stage.click("Cancel")
        XCTAssertNil(stage.button("Always Allow"))

        stage.skipClickDelay()
        let button = stage.button("Allow Once")!
        XCTAssertEqual(button.help, "Original button: “Allow”")
        stage.model.press(button, gesture: UserGesture())
        stage.model.press(button, gesture: UserGesture())
        await stage.settle()
        XCTAssertEqual(backend.answers.map(\.optionID), ["0"])
        XCTAssertEqual(backend.answers.first?.confirmedTwice, false)
        await stage.end()
    }

    func testLastingPermission() async {
        let stage = await Stage(.approvalUrgent)
        stage.skipClickDelay()
        stage.click("Always Allow…")
        XCTAssertEqual(stage.card?.title, "Always allow “Manage files”?")
        XCTAssertEqual(stage.card?.body, "Muse won’t ask again for this kind of action.")
        XCTAssertEqual(stage.card?.details.count, 3, "still the same complete details")
        stage.skipClickDelay()
        stage.click("Always Allow")
        await stage.settle()
        let answers = await stage.fakes[.muse]!.answers
        XCTAssertEqual(answers.map(\.confirmedTwice), [true])
        await stage.end()
    }

    func testChangedCardIsNotPressed() async {
        let backend = ScriptedBackend(.muse)
        func card(_ path: String) -> ActionCard {
            ActionCard(
                id: "1", kind: .approval, title: "T", details: .shown([CardDetail(.path, path)]),
                options: [CardOption(id: "0", label: "Allow", role: .approve)])
        }
        backend.show(cards: [card("~/a")])
        let stage = await Stage(backends: [backend])
        let seen = stage.button("Allow Once")!
        backend.show(cards: [card("~/b")])
        await stage.settle()
        stage.skipClickDelay()
        stage.model.press(seen, gesture: UserGesture())
        await stage.wait("refused") { stage.model.notice?.contains("The content just changed.") == true }
        XCTAssertEqual(backend.answers.count, 0)
        await stage.end()
    }

    func testUncertainAnswerAndSettle() async {
        let backend = ScriptedBackend(.muse)
        backend.answerOutcome = .uncertain(AgentFailure(.timedOut))
        backend.show(cards: [ActionCard(id: "1", kind: .approval, title: "T", options: [CardOption(id: "0", label: "Deny", role: .deny)])])
        let stage = await Stage(backends: [backend])
        stage.skipClickDelay()
        stage.click("Deny")
        await stage.wait("uncertain") { stage.card?.title == "Result of “Deny” unknown" }
        stage.click("Open Muse")
        XCTAssertEqual(stage.opened, [.muse])
        stage.skipClickDelay()
        stage.click("Mark as Done")
        await stage.wait("gone") { stage.card == nil }
        XCTAssertEqual(backend.answers.count, 1)
        await stage.end()
    }

    func testLooksAnswered() async {
        let stage = await Stage(.repeatedApproval, on: .dot)
        stage.skipClickDelay()
        stage.click("Allow Once")
        await stage.wait("answered") { stage.model.home.cards.isEmpty }
        await stage.settle()
        await stage.fakes[.dot]!.play(.repeatedApproval)
        await stage.wait("asks") { stage.button("Treat as New") != nil }
        XCTAssertNil(stage.button("Allow Once"))
        stage.skipClickDelay()
        stage.click("Treat as New")
        stage.skipClickDelay()
        stage.click("Allow Once")
        await stage.settle()
        let answers = await stage.fakes[.dot]!.answers
        XCTAssertEqual(answers.map(\.treatAsNew), [false, true])
        await stage.end()
    }

    func testFolderAccessOpensMuse() async {
        let stage = await Stage(.folderAccess)
        stage.skipClickDelay()
        stage.click(id: "handoff")
        await stage.settle()
        let performed = await stage.fakes[.muse]!.performed, answers = await stage.fakes[.muse]!.answers
        XCTAssertEqual(performed, [.openVendor])
        XCTAssertEqual(answers.count, 0)
        await stage.end()
    }

    func testOrderHoldsWhilePointerIsInside() async {
        let stage = await Stage([(.dot, .waitingQuestion), (.muse, .quiet)])
        stage.model.pointerInside = true
        await stage.fakes[.muse]!.play(.approvalUrgent)
        await stage.wait("both") { stage.model.home.cards.count == 2 }
        XCTAssertEqual(stage.model.home.cards.map(\.agent.id), [.dot, .muse])
        XCTAssertEqual(stage.model.waiting.map(\.agent), [.muse, .dot])
        stage.model.pointerInside = false
        XCTAssertEqual(stage.model.home.cards.map(\.agent.id), [.muse, .dot])
        await stage.end()
    }

    // MARK: Functions

    func testSecondClickAndFlash() async {
        let stage = await Stage(.quiet)
        stage.model.route = .agent(.muse)
        stage.click("Actions")
        click("Quit Muse", in: stage)
        stage.click("Click Again to Quit Muse")
        await stage.settle(0.1)
        var performed = await stage.fakes[.muse]!.performed
        XCTAssertEqual(performed, [], "a double click is one click")
        stage.skipClickDelay()
        stage.click("Click Again to Quit Muse")
        await stage.settle()
        performed = await stage.fakes[.muse]!.performed
        XCTAssertEqual(performed, [.quitVendor])
        XCTAssertEqual(stage.model.conversation?.isOff, true)
        await stage.end()
    }

    func testFlashKeepsThePanelOpenAndLocksInput() async {
        let stage = await Stage(.dialogOpen, speed: 1)
        stage.model.route = .agent(.muse)
        click("Close Dialog", in: stage)
        await stage.wait("flash") { stage.model.keepsPanelOpen }
        XCTAssertEqual(stage.model.conversation?.input?.isEditable, false)
        await stage.wait("over") { !stage.model.keepsPanelOpen }
        XCTAssertEqual(stage.model.conversation?.input?.isEditable, true)
        XCTAssertEqual(stage.model.focus, .input)
        await stage.end()
    }

    func testCallFunctions() async {
        let stage = await Stage(.inCall, on: .dot)
        stage.model.route = .agent(.dot)
        click("Mute", in: stage)
        await stage.wait("muted") { stage.button("Unmute")?.isEnabled == true }
        click("End Call", in: stage)
        await stage.wait("over") { stage.model.conversation?.top.isEmpty == true }
        await stage.end()
    }

    // MARK: Own dictation

    func testDictationNeverOverwritesTyping() async {
        let source = FakeDictation()
        let stage = await Stage([(.muse, .quiet)], dictation: source)
        stage.model.route = .agent(.muse)
        stage.model.drafts[.muse] = "first"
        stage.click("Start Dictation")
        source.say("tidy")
        source.say("tidy the report")
        await stage.wait("text") { stage.model.draft(.muse) == "first tidy the report" }
        stage.model.drafts[.muse] = "first tidy the report!"
        source.say("tidy the report and the log")
        await stage.wait("stopped") { !source.isRunning }
        XCTAssertEqual(stage.model.draft(.muse), "first tidy the report!")
        await stage.end()
    }
}

@MainActor
private final class FakeDictation: DictationSource {
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?
    private(set) var isRunning = false
    func start(locale: String) -> AsyncThrowingStream<String, Error> {
        isRunning = true
        return AsyncThrowingStream { continuation = $0 }
    }
    func stop() { isRunning = false }
    func say(_ text: String) { continuation?.yield(text) }
}

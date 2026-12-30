import AgentCore
import XCTest
@testable import AgentUI

/// Gemini's own words, and the buttons that go with them.
@MainActor
final class GeminiTests: XCTestCase {
    private var stage: Stage!
    private let backend = ScriptedBackend(.gemini)
    override func tearDown() async throws { await stage?.end() }

    private func open() async {
        stage = await Stage(backends: [backend])
        stage.model.route = .agent(.gemini)
        await stage.settle(0.2)
    }
    private func link(_ blockers: [Blocker] = [], gate: SendGate = .locked(.needsWarmUp)) {
        backend.hub.publish(
            AgentReading(
                agent: .gemini, capturedAt: Date(), nextReadingBy: Date().addingTimeInterval(3600), link: .unreadable(.needsWarmUp),
                capabilities: CapabilitySet([.vendorFunctions: .available]), sendGate: gate, blockers: blockers,
                functions: [VendorFunction(id: .quitVendor, title: "Quit Gemini", group: .app, needsSecondClick: true, isVerified: true)]))
    }
    private var bottom: BannerModel? { stage.model.conversation?.bottom.first }
    private var top: BannerModel? { stage.model.conversation?.top.first }

    func testABusyGeminiDoesNotMakeTheQueueLookDead() async {
        let since = Date().addingTimeInterval(-600)
        backend.show(["OK."], gate: .locked(.awaitingReply(since: since)), activity: .working(since: since))
        await open()
        XCTAssertEqual(
            bottom?.said,
            ["Gemini has been working for 10 min", "A message sent now may be lost, so new messages are queued until Gemini finishes."])
        stage.model.drafts[.gemini] = "Remind me tomorrow"
        stage.click("Queue")
        await stage.wait("queued") { self.bottom?.id == "queue" }
        XCTAssertEqual(bottom?.said, ["Sends when Gemini finishes", "Remind me tomorrow", "Gemini has been working for 10 min."])
        XCTAssertEqual(bottom?.hint, "A message sent now may be lost. Only one message can be queued.")
        XCTAssertEqual(backend.sent, [])
        stage.skipClickDelay()
        stage.click("Send Now")
        await stage.wait("sent") { self.backend.sent == ["Remind me tomorrow"] }
        guard case .briefFlash = backend.permissions.last else { return XCTFail("the backend would refuse") }
    }

    func testTheWordsAboutADraftGoWithIt() async {
        backend.show(["OK."])
        backend.sendOutcome = .notSent(AgentFailure(.foreignDraft))
        await open()
        stage.model.drafts[.gemini] = "Remind me tomorrow"
        stage.model.send(.gemini)
        await stage.wait("refused") { self.stage.model.notice?.hasPrefix("Not sent.") ?? false }
        func show(_ blockers: [Blocker]) {
            backend.hub.publish(
                AgentReading(
                    agent: .gemini, capturedAt: Date(), nextReadingBy: Date().addingTimeInterval(3600), link: .readable,
                    capabilities: .all, sendGate: blockers.first.map { .locked(.blocked($0)) } ?? .open, blockers: blockers))
        }
        show([.foreignDraft])
        await stage.settle()
        XCTAssertNotNil(stage.model.notice)
        show([])
        await stage.wait("gone") { self.stage.model.notice == nil }
        XCTAssertEqual(stage.model.drafts[.gemini], "Remind me tomorrow")
    }

    func testAShortAnswerIsNotCounted() async {
        backend.show(["OK."], gate: .locked(.awaitingReply(since: Date())), activity: .working(since: Date()))
        await open()
        XCTAssertEqual(
            bottom?.said, ["Gemini is replying", "A message sent now may be lost, so new messages are queued until Gemini finishes."])
    }

    /// The message went out only when it was free, and then lost the race.
    func testAQueuedMessageStaysWhenGeminiBeginsAgain() async {
        backend.show(["OK."], gate: .locked(.awaitingReply(since: Date())), activity: .working(since: Date()))
        backend.sendOutcome = .notSent(AgentFailure(.busy))
        await open()
        stage.model.drafts[.gemini] = "Remind me tomorrow"
        stage.click("Queue")
        await stage.wait("queued") { self.bottom?.id == "queue" }
        backend.show(["OK.", "All done."])
        await stage.wait("tried") { self.backend.sent.count == 1 }
        await stage.settle()
        backend.sendOutcome = .sent
        backend.show(["OK.", "All done.", "One more thing."])
        await stage.wait("sent") { self.backend.sent.count == 2 && self.bottom == nil }
    }

    func testPreparing() async {
        link()
        await open()
        XCTAssertEqual(top?.title, "Preparation required")
        XCTAssertTrue(top?.text.hasPrefix("The Agent page in Gemini must be opened first.") ?? false)
        XCTAssertTrue(
            top?.text.contains("Preparation starts automatically after about 20 s without input while YourTurnBar’s panel is closed.")
                ?? false, top?.text ?? "")
        XCTAssertEqual(top?.hint, "Preparing shows Gemini for about 0.4 s (1 s if minimized).")
        XCTAssertNotNil(stage.button("Prepare Now"))
        // The menu commands do not need the page.
        stage.click("Actions")
        XCTAssertEqual(stage.button("Quit Gemini")?.isEnabled, true)
    }

    /// Never by itself, but one press switches the page.
    func testTheUsersOwnPageIsSwitchedOnlyByAPress() async {
        link([.vendorWindowOnScreen])
        await open()
        XCTAssertEqual(top?.text, "The Gemini window shows another chat.")
        XCTAssertNil(stage.button("Prepare Now"))
        let before = backend.prepareCauses.count
        stage.click("Switch to Agent Page")
        await stage.wait("asked") { self.backend.prepareCauses.count > before }
        guard case .user? = backend.prepareCauses.last else { return XCTFail("not the user's press") }
        link([.foreignDraft], gate: .locked(.blocked(.foreignDraft)))
        await stage.wait("draft") { self.top?.text.contains("Another Gemini chat has unsent text or attachments") ?? false }
        XCTAssertNil(stage.button("Prepare Now"))
    }

    func testOnlyTheUserDecidesAboutAPageThatCannotBeRead() async {
        backend.prepareOutcome = .waiting(.unknownDraft, retryAfter: 60)
        link()
        await open()
        await stage.wait("waits") { self.top?.text.contains("preparation must be started manually") ?? false }
        XCTAssertFalse(top?.text.contains("20 s") ?? true, top?.text ?? "")
        XCTAssertEqual(stage.button("Prepare Now")?.isEnabled, true)
    }

    /// Opening the app alone would leave it on another chat.
    func testOpenGoesToTheAgentPage() async {
        let open = VendorFunction(id: .openVendor, title: "Open Gemini", group: .app, sideEffect: .opensWindow, isVerified: true)
        func show(_ link: AgentLink, _ blockers: [Blocker]) {
            backend.hub.publish(
                AgentReading(
                    agent: .gemini, capturedAt: Date(), nextReadingBy: Date().addingTimeInterval(3600), link: link,
                    capabilities: CapabilitySet([.vendorFunctions: .available]), sendGate: .locked(.needsWarmUp), blockers: blockers,
                    functions: [open]))
        }
        show(.unreadable(.needsWarmUp), [.vendorWindowOnScreen])
        await self.open()
        stage.click("Open Gemini")
        await stage.wait("performed") { self.backend.performed.map(\.id) == [.openVendor] }
        XCTAssertEqual(stage.opened, [])
        // Text of the user is there: only the app comes to the front.
        show(.unreadable(.needsWarmUp), [.foreignDraft])
        await stage.wait("draft") { self.top?.text.contains("Another Gemini chat has unsent text or attachments") ?? false }
        stage.click("Open Gemini")
        await stage.wait("opened") { self.stage.opened == [.gemini] }
        // The function would start it and hide it again.
        show(.unreadable(.notRunning), [])
        await stage.wait("gone") { self.stage.model.agents.first?.link.problem == .notRunning }
        stage.click("Open Gemini")
        await stage.wait("opened") { self.stage.opened == [.gemini, .gemini] }
        XCTAssertEqual(backend.performed.count, 1)
    }

    func testDemoColdPageHasItsOwnWords() async {
        stage = await Stage(.needsWarmUp, on: .gemini)
        stage.model.route = .agent(.gemini)
        await stage.settle(0.2)
        XCTAssertEqual(bottom?.title, "Preparation required before sending")
        XCTAssertTrue(
            bottom?.text.hasPrefix("The Agent page in Gemini must be opened first. Messages written now are queued.") ?? false,
            bottom?.text ?? "")
        // Gemini has no panel of its own, only a window.
        XCTAssertFalse(bottom?.hint.contains("Gemini’s panel") ?? true)
        XCTAssertFalse(bottom?.text.contains("panel must be opened") ?? true)
    }

    func testAnApprovalWithoutWordsCannotBeAllowed() async {
        let options = [
            CardOption(id: "deny", label: "Don't allow", role: .deny),
            CardOption(id: "approve", label: "Allow once", role: .approve, isEnabled: false),
        ]
        backend.show(["OK."], cards: [ActionCard(id: "c", kind: .approval, title: "", options: options, staysAfterAnswer: false)])
        await open()
        stage.skipClickDelay()
        XCTAssertEqual(stage.button("Allow Once")?.isEnabled, false)
        XCTAssertEqual(stage.button("Deny")?.isEnabled, true)
        XCTAssertEqual(stage.card?.note, "The request doesn’t show what it allows, so it can’t be allowed here.")
    }
}

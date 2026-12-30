import AgentCore
import XCTest
@testable import AgentUI

/// Settling, approvals without details, the queue, delivery, the store and stopping, as the panel shows them.
@MainActor
final class CoreStatesTests: XCTestCase {
    private func approval(details: CardDetails, body: String = "") -> ActionCard {
        ActionCard(
            id: "1", kind: .approval, title: "Manage files", body: body, details: details,
            options: [
                CardOption(id: "0", label: "Allow", role: .approve), CardOption(id: "1", label: "Always allow", role: .approveAlways),
                CardOption(id: "2", label: "Deny", role: .deny),
            ])
    }

    // MARK: Settling

    func testSettlingAGoneCardSaysSo() async {
        let backend = ScriptedBackend(.muse)
        backend.show(cards: [ActionCard(id: "1", kind: .handOff, title: "a", options: [])])
        let stage = await Stage(backends: [backend])
        stage.skipClickDelay()
        let shown = stage.button("Mark as Done")!
        backend.show(cards: [ActionCard(id: "1", kind: .handOff, title: "b", options: [])])
        await stage.settle()
        stage.skipClickDelay()
        stage.model.press(shown, gesture: UserGesture())
        await stage.settle(0.1)
        XCTAssertEqual(stage.model.notice, "The content just changed. Review it again.")
        XCTAssertEqual(stage.card?.title, "b")
        backend.show()
        await stage.settle()
        stage.skipClickDelay()
        stage.model.press(shown, gesture: UserGesture())
        await stage.settle(0.1)
        XCTAssertEqual(stage.model.notice, "This item is no longer open.")
        await stage.end()
    }

    // MARK: Approvals that do not say what they allow

    func testNoApprovalWithoutContents() async {
        for details in [CardDetails.none, .shown([]), .shown([CardDetail(.path, " ")])] {
            let backend = ScriptedBackend(.muse)
            backend.show(cards: [approval(details: details)])
            let stage = await Stage(backends: [backend])
            for route in [PanelRoute.home, .agent(.muse)] {
                stage.model.route = route
                stage.skipClickDelay()
                XCTAssertEqual(stage.button("Allow Once")?.isEnabled, false)
                XCTAssertEqual(stage.button("Always Allow…")?.isEnabled, false)
                XCTAssertEqual(stage.button("Deny")?.isEnabled, true)
                XCTAssertNotNil(stage.button("Open Muse"))
                XCTAssertEqual(stage.card?.note, "The request doesn’t show what it allows, so it can’t be allowed here.")
            }
            await stage.end()
        }
        let backend = ScriptedBackend(.muse)
        backend.show(cards: [approval(details: .none, body: "Rename a.md to b.md?")])
        let stage = await Stage(backends: [backend])
        XCTAssertEqual(stage.button("Allow Once")?.isEnabled, true)
        XCTAssertEqual(stage.card?.note, "")
        await stage.end()
    }

    // MARK: Queue

    /// The Dot has replied and still shows its pop-up. That is not "awaiting reply".
    func testRepliedDotWithItsPopUpOpenIsNotAwaited() async {
        let backend = ScriptedBackend(.dot), since = Date()
        let locked = SendGate.locked(.awaitingReply(since: since))
        backend.show(["Hello."], gate: locked, mine: "Reply ok", activity: .working(since: since), blockers: [.vendorWindowOnScreen])
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.dot)
        func strip() -> BannerModel? { stage.model.conversation?.bottom.first }
        // Still working with a window open: the reply is awaited.
        await stage.wait("working") { strip()?.title == "Awaiting reply" }

        backend.show(["Hello.", "ok"], gate: locked, blockers: [.vendorWindowOnScreen])
        await stage.wait("pop-up") { strip()?.title == "Dot’s pop-up is open" }
        XCTAssertEqual(strip()?.text, "New messages are queued until it closes.")
        stage.model.route = .home
        XCTAssertEqual(stage.model.home.rows.first?.status, "Pop-up open")
        // The Actions page has the full status in its header.
        stage.model.route = .agent(.dot)
        stage.skipClickDelay()
        stage.model.press(PanelButton(id: "x", title: "x", action: .toggleFunctions), gesture: UserGesture())
        XCTAssertEqual(stage.model.conversation?.subtitle, "Pop-up open")
        XCTAssertEqual(stage.model.conversation?.isWorking, false)
        stage.skipClickDelay()
        stage.model.press(PanelButton(id: "x", title: "x", action: .toggleFunctions), gesture: UserGesture())
        stage.model.drafts[.dot] = "Next one"
        stage.model.send(.dot)
        await stage.wait("queued") { strip()?.title == "Sends when Dot’s window closes" }
        XCTAssertEqual(backend.sent, [])
        backend.show(["Hello.", "ok"])
        await stage.wait("sent") { backend.sent == ["Next one"] }
        await stage.end()

        // Without a window it is awaited as before, and other agents have no pop-up.
        for (agent, blockers) in [(AgentIdentity.dot, []), (.muse, [.vendorWindowOnScreen])] as [(AgentIdentity, [Blocker])] {
            let backend = ScriptedBackend(agent)
            backend.show(["Hello."], gate: locked, blockers: blockers)
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(agent.id)
            await stage.wait("awaited") { stage.model.conversation?.bottom.first?.title == "Awaiting reply" }
            await stage.end()
        }
    }

    func testUnreadableReplyHoldsTheQueue() async {
        let backend = ScriptedBackend(.dot)
        backend.show(["OK."], gate: .locked(.awaitingReply(since: Date())), mine: "Write the first item")
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.dot)
        stage.model.drafts[.dot] = "Leave out the third item for now"
        stage.model.send(.dot)
        await stage.wait("queued") { stage.button("Send Now") != nil }
        backend.show(["OK."], unread: .some, mine: "Write the first item")
        await stage.wait("held") { stage.button("Send Anyway") != nil }
        let banner = stage.model.conversation?.bottom.first { $0.id == "queue" }
        XCTAssertEqual(
            banner?.said, ["Not sent: the reply can’t be read", "Leave out the third item for now", "Dot may have asked a question."])
        XCTAssertEqual(banner?.buttons.map(\.title), ["Send Anyway", "Edit"])
        XCTAssertEqual(backend.sent, [])
        stage.skipClickDelay()
        stage.click("Send Anyway")
        await stage.wait("sent") { backend.sent == ["Leave out the third item for now"] }
        await stage.end()
    }

    // MARK: Delivery

    func testPendingDelivery() async {
        let stage = await Stage(backends: [FakeAgent(.muse, delivery: .deliveryPending, speed: 0)])
        XCTAssertEqual(stage.model.home.rows.first?.status, "1 message not delivered yet")
        XCTAssertEqual(stage.model.home.count, 0)
        stage.model.route = .agent(.muse)
        XCTAssertEqual(stage.model.conversation?.messages.last?.delivery, "Not delivered yet")
        XCTAssertEqual(stage.model.conversation?.input?.isEditable, true)
        await stage.end()
    }

    func testOldPendingMessageIsNotStillOnItsWay() async {
        let backend = ScriptedBackend(.muse)
        backend.show(["OK."], mine: "one", delivery: .pending(since: Date()))
        let stage = await Stage(backends: [backend])
        stage.model.drafts[.muse] = "two"
        stage.model.send(.muse)
        await stage.wait("sent") { stage.state().items.last?.delivery == .sent }
        stage.model.route = .agent(.muse)
        XCTAssertEqual(stage.model.conversation?.messages.suffix(2).map(\.delivery), ["No delivery confirmation seen", ""])
        await stage.end()
    }

    func testUnconfirmedDeliveryHasItsOwnWords() async {
        let backend = ScriptedBackend(.muse)
        backend.show(["OK."], mine: "Keep Thursday afternoon free too", delivery: .notConfirmed)
        let stage = await Stage(backends: [backend])
        XCTAssertEqual(stage.card?.kind, "Unconfirmed")
        XCTAssertEqual(stage.card?.title, "Delivery not confirmed")
        XCTAssertEqual(stage.card?.body, "Keep Thursday afternoon free too")
        XCTAssertEqual(stage.card?.note, "The message may have arrived. YourTurnBar won’t resend it.")
        XCTAssertEqual(stage.card?.buttons.map(\.title), ["Open Muse", "Dismiss"])
        stage.model.route = .agent(.muse)
        XCTAssertEqual(
            stage.model.conversation?.bottom.map(\.said),
            [["Muse didn’t confirm delivery", "The message may have arrived. YourTurnBar won’t resend it."]])
        XCTAssertEqual(stage.model.conversation?.messages.last?.delivery, "Delivery not confirmed")
        XCTAssertNil(stage.button("Mark as Not Sent"))
        stage.skipClickDelay()
        stage.click("Dismiss")
        await stage.wait("settled") { stage.model.waiting.isEmpty }
        XCTAssertEqual(stage.model.conversation?.bottom.count, 0)
        XCTAssertEqual(stage.model.conversation?.messages.last?.delivery, "Delivery not confirmed")
        await stage.end()
    }

    /// With Muse's own button. One notice per message, also when the card goes away later.
    func testUnconfirmedDeliveryWithTryAgain() async {
        let card = ActionCard(
            id: "1", kind: .retry, title: "Delivery not confirmed",
            options: [CardOption(id: "0", label: "Try again", role: .retry)], staysAfterAnswer: false)
        let backend = ScriptedBackend(.muse)
        backend.show(["OK."], cards: [card], mine: "Keep Thursday afternoon free too", delivery: .notConfirmed)
        let stage = await Stage(backends: [backend])
        XCTAssertEqual(stage.model.home.cards.map(\.title), ["Delivery not confirmed"])
        XCTAssertEqual(stage.card?.buttons.map(\.title), ["Retry", "Dismiss"])
        XCTAssertEqual(stage.card?.buttonNote, "If the message already arrived, Muse receives it twice.")
        stage.model.route = .agent(.muse)
        XCTAssertEqual(stage.model.conversation?.cards.map(\.title), ["Muse didn’t confirm delivery"])
        XCTAssertEqual(stage.model.conversation?.bottom.count, 0, "the card says it")
        stage.skipClickDelay()
        stage.click("Dismiss")
        await stage.wait("settled") { stage.model.waiting.isEmpty }
        backend.show(["OK."], mine: "Keep Thursday afternoon free too", delivery: .notConfirmed)
        await stage.settle()
        XCTAssertEqual(stage.model.waiting, [])
        await stage.end()
    }

    // MARK: Store

    func testDamagedHistoryStaysUntilSeen() async {
        let stage = await Stage(backends: [FakeAgent(.dot, speed: 0), FakeAgent(.muse, speed: 0)]) { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["dot", "muse"] { try Data("x".utf8).write(to: folder.appendingPathComponent(name + ".json")) }
        }
        XCTAssertEqual(
            stage.model.home.banners.map(\.said),
            [
                [
                    "History file damaged",
                    "The history files of Dot and Muse were set aside and new ones were started. Earlier messages are not shown.",
                ]
            ])
        stage.model.route = .agent(.muse)
        XCTAssertEqual(
            stage.model.conversation?.top.map(\.said),
            [
                [
                    "History file damaged",
                    "The history file was set aside and a new one was started. Earlier messages are not shown.",
                ]
            ])
        stage.skipClickDelay()
        stage.click("Hide Notice")
        await stage.wait("seen") { stage.state().loadProblem == nil }
        XCTAssertEqual(stage.model.conversation?.top.count, 0)
        stage.model.route = .home
        XCTAssertEqual(
            stage.model.home.banners.map(\.said),
            [
                [
                    "History file damaged",
                    "The history file of Dot was set aside and a new one was started. Earlier messages are not shown.",
                ]
            ])
        stage.skipClickDelay()
        stage.click("Hide Notice")
        await stage.wait("seen") { stage.model.home.banners.isEmpty }
        await stage.end()
    }

    func testSaveProblemStaysUntilSolved() async throws {
        var folder: URL?
        let backend = ScriptedBackend(.muse)
        backend.show(["OK."])
        // A file where the folder should be.
        let stage = await Stage(backends: [backend]) {
            folder = $0
            try Data().write(to: $0)
        }
        XCTAssertEqual(
            stage.model.home.banners.map(\.said),
            [
                [
                    "History can’t be saved",
                    "New messages from Muse can’t be saved and are lost when YourTurnBar quits.",
                ]
            ])
        XCTAssertEqual(stage.model.home.banners.flatMap(\.buttons), [])
        try FileManager.default.removeItem(at: XCTUnwrap(folder))
        backend.show(["OK.", "Finished."])
        await stage.wait("saved") { stage.model.home.banners.isEmpty }
        await stage.end()
    }

    // MARK: Stopping

    func testStopWaitsForRefusedText() async {
        let backend = ScriptedBackend(.muse)
        backend.show(["OK."])
        backend.delay = 0.4
        backend.sendOutcome = .notSent(AgentFailure(.textRejected))
        let stage = await Stage(backends: [backend])
        stage.model.drafts[.muse] = "do not lose this"
        stage.model.send(.muse)
        await stage.model.stop()
        XCTAssertEqual(stage.model.draft(.muse), "do not lose this")
        await stage.end()
    }

    func testStopDoesNotWaitForever() async {
        let backend = ScriptedBackend(.muse)
        backend.show(["OK."])
        backend.delay = 5
        let stage = await Stage(backends: [backend])
        stage.model.drafts[.muse] = "x"
        stage.model.send(.muse)
        let start = Date()
        await stage.model.stop(limit: 0.2)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        await stage.end()
    }
}

import AgentCore
import AppKit
import SwiftUI
import XCTest
@testable import AgentUI

/// Ids stay the same while what they stand for changes. Nothing the user chose may carry over.
@MainActor
final class ChangedContentTests: XCTestCase {
    private func approval(_ paths: [String], id: String = "1", window: ResponseWindow? = nil) -> ActionCard {
        ActionCard(
            id: id, kind: .approval, title: "Manage files", body: "Allow?", details: .shown(paths.map { CardDetail(.path, $0) }),
            options: [
                CardOption(id: "0", label: "Allow", role: .approve), CardOption(id: "1", label: "Always allow", role: .approveAlways),
                CardOption(id: "2", label: "Deny", role: .deny),
            ], responseWindow: window)
    }

    private func row(_ title: String, token: String, twice: Bool = false, effect: SideEffect = .none) -> VendorFunction {
        VendorFunction(
            id: .menuRow([2]), title: title, group: .app, sideEffect: effect, needsSecondClick: twice, isVerified: true, token: token)
    }

    private func focusButton(_ stage: Stage, _ title: String) {
        for _ in 0..<40 {
            stage.model.handle(.tab(backwards: false))
            if case .button(let id)? = stage.model.focus, stage.buttons.contains(where: { $0.id == id && $0.title == title }) { return }
        }
        XCTFail("no focus on \(title)")
    }

    // MARK: Keyboard focus on a card

    func testSpaceDoesNotApproveChangedCard() async {
        for route in [PanelRoute.home, .agent(.muse)] {
            let backend = ScriptedBackend(.muse)
            backend.show(cards: [approval(["~/a"])])
            let stage = await Stage(backends: [backend])
            stage.model.route = route
            focusButton(stage, "Allow Once")
            backend.show(cards: [approval(["~/b"])])
            await stage.settle()
            stage.skipClickDelay()
            stage.model.handle(.space)
            await stage.settle()
            XCTAssertEqual(backend.answers.count, 0, "\(route)")
            // Focusing what is shown now works.
            focusButton(stage, "Allow Once")
            stage.model.handle(.space)
            await stage.settle()
            XCTAssertEqual(backend.answers.map(\.shownFingerprint), [approval(["~/b"]).fingerprint])
            await stage.end()
        }
    }

    /// The mouse goes down on one text and up after the card has changed.
    func testClickCarriesWhatWasShown() async {
        let backend = ScriptedBackend(.muse)
        backend.show(cards: [approval(["~/a"])])
        let stage = await Stage(backends: [backend])
        let shown = stage.button("Allow Once")!
        backend.show(cards: [approval(["~/b"])])
        await stage.settle()
        stage.skipClickDelay()
        XCTAssertNotEqual(shown.identity, stage.button("Allow Once")!.identity, "a changed button is a new view")
        stage.model.press(shown, gesture: UserGesture())
        await stage.settle()
        XCTAssertEqual(backend.answers.count, 0)
        await stage.end()
    }

    func testSettleDoesNotHideAChangedCard() async {
        let backend = ScriptedBackend(.muse)
        backend.answerOutcome = .uncertain(AgentFailure(.timedOut))
        backend.show(cards: [approval(["~/a"])])
        let stage = await Stage(backends: [backend])
        stage.skipClickDelay()
        stage.click("Deny")
        await stage.wait("uncertain") { stage.button("Mark as Done") != nil }
        let shown = stage.button("Mark as Done")!
        var other = approval(["~/b"])
        other.body = "Something else?"
        backend.show(cards: [other])
        await stage.settle()
        stage.skipClickDelay()
        stage.model.press(shown, gesture: UserGesture())
        await stage.settle()
        XCTAssertNotNil(stage.button("Allow Once"), "the new request must stay")
        await stage.end()
    }

    func testDecisionsBelongToOneCard() async {
        let backend = ScriptedBackend(.muse)
        backend.show(cards: [approval(["~/a"], id: "1"), approval(["~/a"], id: "2")])
        let stage = await Stage(backends: [backend])
        stage.skipClickDelay()
        // Two cards with the same buttons: by what they stand for, not by title.
        let always = stage.buttons.filter { if case .askAlways = $0.action { return true } else { return false } }
        XCTAssertEqual(always.count, 2)
        XCTAssertNotEqual(always.first?.action, always.last?.action)
        stage.model.press(always[0], gesture: UserGesture())
        XCTAssertEqual(stage.model.home.cards.map { $0.title == "Always allow “Manage files”?" }, [true, false])
        XCTAssertEqual(stage.model.home.cards.map { $0.buttons.contains { $0.id.hasSuffix("/confirm") } }, [true, false])
        await stage.end()
    }

    func testNewIsForgottenWhenTheDetailsChange() async {
        let backend = ScriptedBackend(.dot)
        backend.show(cards: [approval(["~/a"], id: "1")])
        let stage = await Stage(backends: [backend])
        stage.skipClickDelay()
        stage.click("Allow Once")
        await stage.wait("answered") { stage.model.home.cards.isEmpty }
        stage.model.route = .agent(.dot)
        backend.show(cards: [approval(["~/a"], id: "2")])
        await stage.wait("asks") { stage.button("Treat as New") != nil }
        stage.skipClickDelay()
        stage.click("Treat as New")
        XCTAssertNotNil(stage.button("Allow Once"))
        backend.show(cards: [approval(["~/b"], id: "2")])
        await stage.settle()
        backend.show(cards: [approval(["~/a"], id: "2")])
        await stage.settle()
        XCTAssertNotNil(stage.button("Treat as New"), "asked again after the contents went away and came back")
        await stage.end()
    }

    // MARK: Functions

    func testSecondClickDoesNotConfirmAnotherRow() async {
        let backend = ScriptedBackend(.duet)
        backend.show(functions: [row("Stop Sharing", token: "a", twice: true)])
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.duet)
        stage.click("Actions")
        stage.skipClickDelay()
        stage.click("Stop Sharing")
        XCTAssertNotNil(stage.button("Click Again to Stop Sharing"))
        backend.show(functions: [row("Sign Out", token: "b", twice: true)])
        await stage.settle()
        XCTAssertNotNil(stage.button("Sign Out"), "no longer armed")
        stage.skipClickDelay()
        stage.click("Sign Out")
        await stage.settle()
        XCTAssertEqual(backend.performed.count, 0)
        // Coming back does not arm it again either.
        backend.show(functions: [row("Stop Sharing", token: "a", twice: true)])
        await stage.settle()
        XCTAssertNotNil(stage.button("Stop Sharing"))
        await stage.end()
    }

    func testChangedMenuIgnoresClicksAndLosesFocus() async {
        let backend = ScriptedBackend(.duet)
        backend.show(functions: [row("Settings…", token: "a")])
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.duet)
        stage.click("Actions")
        stage.skipClickDelay()
        stage.model.handle(.down)
        XCTAssertEqual(stage.model.focus, .item("fn:menu.2"))
        backend.show(functions: [row("Pause", token: "b")])
        await stage.settle()
        stage.click("Pause")
        await stage.settle(0.1)
        XCTAssertEqual(backend.performed.count, 0, "just appeared")
        stage.skipClickDelay()
        stage.model.handle(.enter)
        stage.model.handle(.space)
        await stage.settle(0.1)
        XCTAssertEqual(backend.performed.count, 0, "the focus was on another row")
        stage.model.handle(.down)
        stage.model.handle(.enter)
        await stage.settle()
        XCTAssertEqual(backend.performed.map(\.token), ["b"])
        await stage.end()
    }

    func testReturnNeitherArmsNorConfirms() async {
        let backend = ScriptedBackend(.duet)
        backend.show(functions: [row("Stop Sharing", token: "a", twice: true)])
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.duet)
        stage.click("Actions")
        stage.skipClickDelay()
        stage.model.handle(.down)
        stage.model.handle(.enter)
        XCTAssertNil(stage.button("Click Again to Stop Sharing"))
        stage.model.handle(.space)
        XCTAssertNotNil(stage.button("Click Again to Stop Sharing"))
        stage.skipClickDelay()
        stage.model.handle(.enter)
        await stage.settle(0.1)
        XCTAssertEqual(backend.performed.count, 0)
        stage.model.handle(.space)
        await stage.settle()
        XCTAssertEqual(backend.performed.map(\.confirmedTwice), [true])
        await stage.end()
    }

    // MARK: Queue

    func testSendNowDoesNotBecomeSendAnyway() async {
        let backend = ScriptedBackend(.dot)
        backend.show(["OK."], gate: .locked(.awaitingReply(since: Date())))
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.dot)
        stage.model.drafts[.dot] = "Leave out the third item for now"
        stage.model.send(.dot)
        await stage.wait("queued") { stage.button("Send Now")?.isEnabled == true }
        focusButton(stage, "Send Now")
        backend.show(["OK.", "Who is the third item about?"])
        await stage.wait("held") { stage.button("Send Anyway") != nil }
        stage.click("Send Anyway")
        await stage.settle(0.1)
        XCTAssertEqual(backend.sent, [], "the button changed under the pointer")
        stage.skipClickDelay()
        stage.model.handle(.space)
        await stage.settle(0.1)
        XCTAssertEqual(backend.sent, [], "the focus was on another decision")
        stage.click("Send Anyway")
        await stage.wait("sent") { backend.sent == ["Leave out the third item for now"] }
        await stage.end()
    }

    // MARK: Keyboard away

    func testFlashLocksEveryInput() async {
        let dot = ScriptedBackend(.dot), muse = ScriptedBackend(.muse)
        dot.delay = 0.4
        dot.show(["OK."], functions: [row("End Call", token: "a", effect: SideEffect(.flash, visibleSeconds: 0.1))])
        muse.show(["OK."])
        let stage = await Stage(backends: [dot, muse])
        stage.model.route = .agent(.dot)
        stage.click("Actions")
        stage.skipClickDelay()
        stage.click("End Call")
        await stage.wait("flash") { stage.model.keepsPanelOpen }
        stage.model.route = .agent(.muse)
        stage.model.drafts[.muse] = "x"
        XCTAssertEqual(stage.model.conversation?.input?.isEditable, false)
        XCTAssertEqual(stage.model.conversation?.input?.send.isEnabled, false)
        stage.model.send(.muse)
        XCTAssertEqual(stage.model.draft(.muse), "x")
        // The flash is over, but the keyboard has not come back yet.
        stage.model.windowKeyChanged(false)
        await stage.wait("over") { !stage.model.keepsPanelOpen }
        XCTAssertEqual(stage.model.conversation?.input?.isEditable, false)
        stage.model.windowKeyChanged(true)
        XCTAssertEqual(stage.model.conversation?.input?.isEditable, true)
        await stage.end()
    }

    // MARK: Room for the input field

    func testInputStaysInsideWithManyCards() async throws {
        for height in [PanelView.maxHeight, 340] {
            let backend = ScriptedBackend(.muse)
            let long = (1...12).map { "~/Documents/" + String(repeating: "A folder with a very long name/", count: 5) + "draft-\($0).md" }
            backend.show(["OK."], cards: [approval(long, id: "1"), approval(long, id: "2"), approval(["~/a"], id: "3")])
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(.muse)
            let panel = OffscreenPanel(PanelView(model: stage.model))
            panel.fix(height: height)
            await stage.settle(0.1)
            let field = try XCTUnwrap(panel.find(InputScrollView.self))
            let frame = field.convert(field.bounds, to: panel.host)
            XCTAssertEqual(panel.host.frame.height, height)
            XCTAssertTrue(panel.host.bounds.contains(frame), "\(height): \(frame)")
            XCTAssertGreaterThanOrEqual(frame.height, MessageInput.minHeight)
            await stage.end()
        }
    }
}

import AgentCore
import AppKit
import XCTest
@testable import AgentUI

/// A bad reading must not take away what the user is writing. A text that may be wrong must not look trustworthy.
@MainActor
final class InputFieldTests: XCTestCase {
    private let none = NSRange(location: NSNotFound, length: 0)

    // MARK: The input field

    func testFieldSurvivesBadReadings() async throws {
        for link in [
            AgentLink.partial(.timedOut), .partial(.interfaceChanged(code: "composer")), .unreadable(.timedOut), .unreadable(.stale),
        ] {
            let backend = ScriptedBackend(.muse)
            backend.show(["OK."])
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(.muse)
            let panel = OffscreenPanel(PanelView(model: stage.model))
            await stage.settle(0.1)
            let field = try XCTUnwrap(panel.find(MessageTextView.self))
            field.insertText("Thursday afternoon", replacementRange: none)
            field.setSelectedRange(NSRange(location: 9, length: 0))
            field.setMarkedText("la", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
            await stage.settle(0.1)

            backend.show(["OK."], gate: .unavailable, link: link)
            await stage.wait("\(link)") { stage.state().link == link }
            await stage.settle(0.15)
            panel.resize()
            XCTAssertTrue(panel.find(MessageTextView.self) === field, "\(link): the same field")
            XCTAssertTrue(panel.window.firstResponder === field, "\(link)")
            XCTAssertTrue(field.hasMarkedText(), "\(link)")
            XCTAssertTrue(field.isEditable, "\(link)")
            XCTAssertEqual(stage.model.focus, .input)
            XCTAssertEqual(stage.model.conversation?.input?.send.isEnabled, false)

            field.insertText("late ", replacementRange: none)
            XCTAssertEqual(stage.model.draft(.muse), "Thursday late afternoon")
            XCTAssertEqual(field.selectedRange(), NSRange(location: 14, length: 0))
            stage.model.send(.muse)
            await stage.settle(0.1)
            XCTAssertEqual(backend.sent, [])
            XCTAssertEqual(stage.model.draft(.muse), "Thursday late afternoon")

            backend.show(["OK."])
            await stage.wait("readable") { stage.model.conversation?.input?.send.isEnabled == true }
            await stage.settle(0.1)
            XCTAssertTrue(panel.window.firstResponder === field)
            XCTAssertEqual(field.selectedRange(), NSRange(location: 14, length: 0))
            await stage.end()
        }
    }

    /// Nothing written yet: the next key must still arrive somewhere.
    func testEmptyFieldWithTheFocusStays() async {
        let backend = ScriptedBackend(.muse)
        backend.show(["OK."])
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.muse)
        backend.show(gate: .unavailable, link: .unreadable(.notRunning))
        await stage.wait("off") { stage.state().link != .readable }
        XCTAssertEqual(stage.model.focus, .input)
        XCTAssertEqual(stage.model.conversation?.input?.isEditable, true)
        // Opened anew there is nothing to keep, also when the focus was in another agent's field.
        stage.model.route = .home
        stage.model.route = .agent(.muse)
        XCTAssertNil(stage.model.conversation?.input)
        XCTAssertNil(stage.model.focus)
        await stage.end()
    }

    func testDraftStaysEditableWhileUnreadable() async {
        for reason in [UnreadableReason.notRunning, .noPermission, .timedOut, .interfaceChanged(code: "x")] {
            let backend = ScriptedBackend(.muse)
            backend.show(gate: .unavailable, link: .unreadable(reason))
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(.muse)
            XCTAssertNil(stage.model.conversation?.input, "\(reason): never read, nothing written")
            stage.model.route = .home
            stage.model.drafts[.muse] = "not finished"
            stage.model.route = .agent(.muse)
            XCTAssertEqual(stage.model.conversation?.input?.isEditable, true, "\(reason)")
            XCTAssertEqual(stage.model.conversation?.input?.send.isEnabled, false)
            XCTAssertEqual(stage.model.focus, .input)
            // Deleting everything does not close the field under the cursor.
            stage.model.drafts[.muse] = ""
            XCTAssertNotNil(stage.model.conversation?.input)
            await stage.end()
        }
    }

    func testFocusDoesNotOpenAnotherAgentsField() async {
        let dot = ScriptedBackend(.dot), muse = ScriptedBackend(.muse)
        dot.show(["OK."])
        muse.show(gate: .unavailable, link: .unreadable(.notRunning))
        let stage = await Stage(backends: [dot, muse])
        stage.model.route = .agent(.dot)
        XCTAssertEqual(stage.model.focus, .input)
        stage.model.handle(.agent(2))
        XCTAssertNil(stage.model.conversation?.input)
        await stage.end()
    }

    /// "Refresh" only reads. It must not take the field away from the user.
    func testReadingAgainKeepsTheFieldEditable() async {
        let backend = ScriptedBackend(.muse)
        backend.show(gate: .unavailable, link: .unreadable(.timedOut))
        let stage = await Stage(backends: [backend])
        stage.model.drafts[.muse] = "x"
        stage.model.route = .agent(.muse)
        stage.click("Refresh")
        XCTAssertEqual(stage.button("Refresh")?.isEnabled, false)
        XCTAssertEqual(stage.model.conversation?.input?.isEditable, true)
        await stage.end()
    }

    // MARK: The vendor's text cannot be tied to the card

    private func approval(enabled: Bool) -> ActionCard {
        ActionCard(
            id: "1", kind: .approval, title: "", body: "May I run swift test in the terminal?",
            options: [
                CardOption(id: "0", label: "Yes", role: .approve, isEnabled: enabled),
                CardOption(id: "1", label: "Always", role: .approveAlways, isEnabled: enabled),
                CardOption(id: "2", label: "No", role: .deny),
            ])
    }

    func testDisabledApprovalSaysThatTheTextMayBeWrong() async {
        let backend = ScriptedBackend(.dot)
        backend.show(cards: [approval(enabled: true)])
        let stage = await Stage(backends: [backend])
        XCTAssertEqual(stage.card?.note, "")
        XCTAssertNil(stage.button("Open ChatGPT"))
        stage.skipClickDelay()
        stage.click("Always Allow…")
        XCTAssertNotNil(stage.button("Always Allow"))
        backend.show(cards: [approval(enabled: false)])
        await stage.wait("disabled") { stage.button("Allow Once")?.isEnabled == false }
        for route in [PanelRoute.home, .agent(.dot)] {
            stage.model.route = route
            stage.skipClickDelay()
            XCTAssertEqual(
                stage.card?.note,
                "Some buttons are unavailable. YourTurnBar can’t confirm that this request is still open or shown in full. Review in ChatGPT."
            )
            XCTAssertEqual(stage.button("Always Allow…")?.isEnabled, false)
            XCTAssertEqual(stage.button("Deny")?.isEnabled, true)
            stage.click("Open ChatGPT")
        }
        XCTAssertEqual(stage.opened, [.dot, .dot])
        // Allowed again: not for a click that was already on its way.
        backend.show(cards: [approval(enabled: true)])
        await stage.wait("enabled") { stage.button("Allow Once")?.isEnabled == true }
        stage.click("Allow Once")
        await stage.settle(0.1)
        XCTAssertEqual(backend.answers.count, 0)
        await stage.end()
    }

    // MARK: Our own updates while a word is being composed

    private func composing(_ text: String, _ marked: String) async throws -> (ScriptedBackend, Stage, OffscreenPanel, MessageTextView) {
        let none = NSRange(location: NSNotFound, length: 0)
        let backend = ScriptedBackend(.muse)
        backend.show(["b"])
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.muse)
        let panel = OffscreenPanel(PanelView(model: stage.model))
        await stage.settle(0.1)
        let field = try XCTUnwrap(panel.find(MessageTextView.self))
        field.insertText(text, replacementRange: none)
        field.setMarkedText(marked, selectedRange: NSRange(location: marked.count, length: 0), replacementRange: none)
        await stage.settle(0.1)
        return (backend, stage, panel, field)
    }

    func testReturnedTextIsNotLostWhileComposing() async throws {
        let (_, stage, panel, field) = try await composing("new ", "ni")
        stage.model.restore("not sent", to: .muse)
        let draft = stage.model.draft(.muse)
        XCTAssertTrue(draft.contains("not sent"))
        await stage.settle(0.2)
        XCTAssertEqual(stage.model.draft(.muse), draft)
        XCTAssertEqual(field.string, draft)
        await stage.end()
        _ = panel
    }

    func testSentTextDoesNotStayWhileComposing() async throws {
        let (backend, stage, panel, field) = try await composing("Thursday", "xia wu")
        stage.model.send(.muse)
        await stage.settle(0.2)
        XCTAssertEqual(backend.sent.count, 1)
        XCTAssertEqual(stage.model.draft(.muse), "")
        XCTAssertEqual(field.string, "")
        await stage.end()
        _ = panel
    }
}

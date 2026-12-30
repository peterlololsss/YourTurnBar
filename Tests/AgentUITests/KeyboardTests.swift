import AgentCore
import AppKit
import SwiftUI
import XCTest
@testable import AgentUI

@MainActor
final class KeyboardTests: XCTestCase {
    private func event(
        _ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [], in panel: OffscreenPanel,
        isRepeat: Bool = false
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code)!
    }

    /// The way a key takes in a window: ⌘ keys through the view tree, the rest to the first responder.
    private func type(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [], in panel: OffscreenPanel) async {
        let event = event(code, characters, flags, in: panel)
        if flags.contains(.command) {
            _ = panel.window.performKeyEquivalent(with: event)
        } else {
            panel.window.firstResponder?.keyDown(with: event)
        }
        try? await Task.sleep(nanoseconds: 60_000_000)
        panel.resize()
    }

    private func field(_ panel: OffscreenPanel) throws -> MessageTextView { try XCTUnwrap(panel.find(MessageTextView.self)) }

    // MARK: Return never approves

    func testReturnNeverPressesACardButton() async {
        for scenario in [FakeScenario.approvalUrgent, .repeatedApproval, .choiceCard, .failedTurn] {
            for route in [PanelRoute.home, .agent(.muse)] {
                let stage = await Stage(scenario)
                stage.model.route = route
                stage.skipClickDelay()
                var stops = Set<PanelFocus>()
                for _ in 0..<30 {
                    stage.model.handle(.tab(backwards: false))
                    guard case .button(let id)? = stage.model.focus, id.contains("/") else { continue }
                    stops.insert(.button(id))
                    stage.skipClickDelay()
                    stage.model.handle(.enter)
                }
                XCTAssertFalse(stops.isEmpty)
                await stage.settle(0.1)
                let answers = await stage.fakes[.muse]!.answers
                XCTAssertEqual(answers.count, 0, "\(scenario) \(route)")
                await stage.end()
            }
        }
    }

    func testSpaceOnAFocusedButtonApproves() async {
        let stage = await Stage(.approvalUrgent)
        stage.model.handle(.down)
        stage.model.handle(.tab(backwards: false))
        stage.model.handle(.tab(backwards: false))
        XCTAssertTrue("\(stage.model.focus!)".contains("option.0"))
        stage.model.handle(.space)
        stage.skipClickDelay()
        stage.model.handle(.space, isRepeat: true)
        await stage.settle(0.1)
        var answers = await stage.fakes[.muse]!.answers
        XCTAssertEqual(answers.count, 0, "too early, or a held key")
        stage.model.handle(.space)
        await stage.settle()
        answers = await stage.fakes[.muse]!.answers
        XCTAssertEqual(answers.map(\.optionID), ["0"])
        await stage.end()
    }

    // MARK: Moving

    func testFullPassWithoutAMouse() async throws {
        let stage = await Stage([(.dot, .waitingQuestion), (.muse, .quiet)])
        let panel = OffscreenPanel(PanelView(model: stage.model))
        await stage.settle(0.1)
        XCTAssertTrue(panel.window.firstResponder is KeyCatcherView)
        await type(125, in: panel)
        await type(125, in: panel)
        await type(125, in: panel)
        XCTAssertEqual(stage.model.focus, .item("agent:muse"))
        await type(126, in: panel)
        await type(36, "\r", in: panel)
        XCTAssertEqual(stage.model.route, .agent(.dot))
        let text = try field(panel)
        XCTAssertTrue(panel.window.firstResponder === text)

        text.insertText("Move it to 3 PM", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(stage.model.draft(.dot), "Move it to 3 PM")
        await type(36, "\r", [.shift], in: panel)
        XCTAssertEqual(stage.model.draft(.dot), "Move it to 3 PM\n")
        text.deleteBackward(nil)
        await type(36, "\r", in: panel)
        await stage.settle()
        let sent = await stage.fakes[.dot]!.sentTexts
        XCTAssertEqual(sent, ["Move it to 3 PM"])
        XCTAssertEqual(text.string, "")

        // Tab leaves the field and comes back to it, Esc goes back and then closes.
        await type(48, "\t", in: panel)
        XCTAssertTrue(panel.window.firstResponder is KeyCatcherView)
        for _ in 0..<10 where stage.model.focus != .input { await type(48, "\t", in: panel) }
        XCTAssertTrue(panel.window.firstResponder is MessageTextView)
        await type(19, "2", [.command], in: panel)
        XCTAssertEqual(stage.model.route, .agent(.muse))
        XCTAssertTrue(panel.window.firstResponder is MessageTextView)
        await type(53, "\u{1b}", in: panel)
        XCTAssertEqual(stage.model.route, .home)
        XCTAssertEqual(stage.model.focus, .item("agent:muse"))
        await type(53, "\u{1b}", in: panel)
        XCTAssertEqual(stage.closed, 1)
        await stage.end()
    }

    // MARK: Input methods and other tools

    func testReturnDuringCompositionDoesNotSend() async throws {
        let stage = await Stage(.quiet)
        stage.model.route = .agent(.muse)
        let panel = OffscreenPanel(PanelView(model: stage.model))
        await stage.settle(0.1)
        let text = try field(panel)
        text.setMarkedText(
            "ni hao", selectedRange: NSRange(location: 6, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(text.hasMarkedText())
        // The view is redrawn while composing: the composition must survive that.
        await stage.fakes[.muse]!.refresh()
        await stage.settle(0.1)
        XCTAssertTrue(text.hasMarkedText())

        XCTAssertTrue(text.handleCommand(#selector(NSResponder.insertNewline(_:))))
        XCTAssertTrue(text.handleCommand(#selector(NSResponder.cancelOperation(_:))))
        XCTAssertEqual(stage.model.route, .agent(.muse))
        text.insertText("hello", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(text.hasMarkedText())
        XCTAssertEqual(stage.model.draft(.muse), "hello")
        await stage.settle(0.1)
        var sent = await stage.fakes[.muse]!.sentTexts
        XCTAssertEqual(sent, [])

        await type(36, "\r", in: panel)
        await stage.settle()
        sent = await stage.fakes[.muse]!.sentTexts
        XCTAssertEqual(sent, ["hello"])
        await stage.end()
    }

    /// An input method that commits on Return and then passes the Return on: still not a send.
    func testReturnThatCommitsIsSwallowed() {
        let view = CommittingTextView.make()
        var submits = 0
        view.onSubmit = { submits += 1 }
        view.setMarkedText(
            "hao", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let key = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        view.keyDown(with: key)
        XCTAssertEqual(submits, 0)
        XCTAssertEqual(view.string, "good")
        view.keyDown(with: key)
        XCTAssertEqual(submits, 1)
    }

    func testOtherToolsCanWrite() async throws {
        let stage = await Stage(.quiet)
        stage.model.route = .agent(.muse)
        let panel = OffscreenPanel(PanelView(model: stage.model))
        await stage.settle(0.1)
        let text = try field(panel)
        XCTAssertEqual(text.accessibilityRole(), .textArea)
        XCTAssertEqual(text.accessibilityLabel(), "Message Muse")
        text.setAccessibilityValue("dictated text")
        XCTAssertEqual(stage.model.draft(.muse), "dictated text")
        await stage.settle(0.1)
        XCTAssertEqual(text.string, "dictated text")
        text.setAccessibilitySelectedText("!")
        XCTAssertEqual(stage.model.draft(.muse), text.string)
        XCTAssertTrue(text.string.contains("!"))

        // ⌘A and ⌘Z work without an Edit menu. The clipboard is left alone here.
        await type(0, "a", [.command], in: panel)
        XCTAssertEqual(text.selectedRange().length, (text.string as NSString).length)
        text.insertText("new", replacementRange: text.selectedRange())
        XCTAssertEqual(stage.model.draft(.muse), "new")
        await type(6, "z", [.command], in: panel)
        XCTAssertEqual(stage.model.draft(.muse), text.string)
        XCTAssertNotEqual(text.string, "new")

        // Text from outside reaches the field.
        stage.model.restore("old", to: .muse)
        await stage.settle(0.1)
        XCTAssertTrue(text.string.hasPrefix("old\n"))
        await stage.end()
    }

    func testShortcutNames() {
        XCTAssertEqual(Shortcut.name(code: 49, modifiers: AppSettings().hotKeyModifiers), "⌃⌥Space")
        XCTAssertNil(Shortcut.carbonModifiers([.shift]))
        XCTAssertEqual(Shortcut.carbonModifiers([.control, .option]), AppSettings().hotKeyModifiers)
    }
}

private final class CommittingTextView: MessageTextView {
    override func interpret(_ event: NSEvent) {
        if hasMarkedText() { insertText("good", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        _ = handleCommand(#selector(insertNewline(_:)))
    }
}

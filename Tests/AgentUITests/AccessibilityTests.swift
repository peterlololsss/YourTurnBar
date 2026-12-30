import AgentCore
import AppKit
import SwiftUI
import XCTest
@testable import AgentUI

/// What VoiceOver gets: the tree of the real views, not the view models.
@MainActor
final class AccessibilityTests: XCTestCase {
    private struct Node {
        var role: String, label: String, value: String, actions: [String], isEnabled: Bool, element: NSObject
        var spoken: String { [label, value].filter { !$0.isEmpty }.joined(separator: "|") }
    }

    /// SwiftUI's elements answer the accessibility methods without declaring the protocol.
    private func read(_ object: NSObject, _ name: String) -> Any? {
        object.responds(to: Selector((name))) ? object.perform(Selector((name)))?.takeUnretainedValue() : nil
    }

    private func tree(_ object: NSObject) -> [Node] {
        let node = Node(
            role: read(object, "accessibilityRole") as? String ?? "", label: read(object, "accessibilityLabel") as? String ?? "",
            value: read(object, "accessibilityValue") as? String ?? "",
            actions: (read(object, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []).map(\.name),
            isEnabled: (object.value(forKey: "accessibilityEnabled") as? Bool) ?? false, element: object)
        return [node] + (read(object, "accessibilityChildren") as? [NSObject] ?? []).flatMap(tree)
    }

    private func nodes(_ stage: Stage) async -> [Node] {
        let panel = OffscreenPanel(PanelView(model: stage.model))
        // SwiftUI builds its tree only once something asks for it.
        askForTree(true)
        await stage.settle(0.3)
        shown.append(panel)
        return tree(panel.host)
    }

    /// What an assistive app does. By name, because the Swift declaration is deprecated and has no successor.
    private func askForTree(_ isOn: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: isOn),
            with: "AXEnhancedUserInterface")
    }
    private var shown: [OffscreenPanel] = []

    override func tearDown() async throws {
        askForTree(false)
        shown = []
    }

    func testMessagesAreTexts() async {
        let cases: [(VendorDelivery, String)] = [
            (.pending(since: Date()), ", Delivering…"), (.notConfirmed, ", Delivery not confirmed"), (.unknown, ""),
        ]
        for (delivery, state) in cases {
            let backend = ScriptedBackend(.muse)
            backend.show(["All sorted."], mine: "Keep Thursday afternoon free too", delivery: delivery)
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(.muse)
            await stage.settle(0.1)
            let nodes = await nodes(stage)
            XCTAssertEqual(nodes.filter { $0.role == "AXUnknown" }.map(\.spoken), [])
            // Each one once, with the vendor's word about it, and with the command of its context menu.
            let messages = nodes.filter { $0.actions == ["Copy"] }
            XCTAssertEqual(messages.map(\.value), ["Muse: All sorted.", "You: Keep Thursday afternoon free too" + state])
            XCTAssertEqual(messages.map(\.role), ["AXStaticText", "AXStaticText"])
            XCTAssertEqual(nodes.filter { $0.spoken.contains("Thursday afternoon") }.count, 1)
            await stage.end()
        }
    }

    /// Buttons that are off: the reason and the way out are there on both kinds of card, on both pages.
    func testReasonForButtonsThatAreOff() async {
        let kinds: [(CardKind, OptionRole, OptionRole, String)] = [
            (.choice, .choice, .choice, "Yes, run it"), (.approval, .approve, .deny, "Allow Once"),
        ]
        for (kind, yes, no, title) in kinds {
            for isOn in [false, true] {
                let backend = ScriptedBackend(.dot)
                backend.show(
                    ["OK."],
                    cards: [
                        ActionCard(
                            id: "1", kind: kind, title: "", body: "Run swift test?",
                            options: [
                                CardOption(id: "0", label: "Yes, run it", role: yes, isEnabled: isOn),
                                CardOption(id: "1", label: "No", role: no),
                            ])
                    ])
                let stage = await Stage(backends: [backend])
                for route in [PanelRoute.home, .agent(.dot)] {
                    stage.model.route = route
                    let nodes = await nodes(stage)
                    let name = "\(kind) \(isOn) \(route)"
                    XCTAssertEqual(nodes.first { $0.role == "AXButton" && $0.label == title }?.isEnabled, isOn, name)
                    XCTAssertEqual(
                        nodes.filter {
                            $0.role == "AXStaticText"
                                && $0.value
                                    == "Some buttons are unavailable. YourTurnBar can’t confirm that this request is still open or shown in full. Review in ChatGPT."
                        }.count, isOn ? 0 : 1, name)
                    XCTAssertEqual(
                        nodes.filter { $0.role == "AXLink" && $0.label == "Open ChatGPT" && $0.isEnabled }.count, isOn ? 0 : 1, name)
                }
                await stage.end()
            }
        }
    }

    /// Preparing failed: say so, and offer the vendor's app next to another try.
    func testWayOutAfterFailedPreparation() async {
        let backend = ScriptedBackend(.dot)
        backend.show(["OK."], gate: .locked(.needsWarmUp), link: .partial(.needsWarmUp))
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.dot)
        await stage.wait("waiting") { stage.state(.dot).preparation == .waitingForQuietMoment }
        XCTAssertNotNil(stage.button("Prepare Now"))
        XCTAssertNil(stage.button("Open ChatGPT"))

        backend.prepareOutcome = .failed(AgentFailure(.timedOut))
        stage.skipClickDelay()
        stage.click("Prepare Now")
        await stage.wait("failed") { stage.state(.dot).preparation == .failed(AgentFailure(.timedOut)) }
        var nodes = await nodes(stage)
        XCTAssertTrue(nodes.contains { $0.role == "AXStaticText" && $0.value == "Preparation failed" })
        XCTAssertTrue(nodes.contains { $0.role == "AXStaticText" && $0.value.hasPrefix("ChatGPT did not respond in time.") })
        XCTAssertTrue(nodes.contains { $0.value == "Preparing shows Dot’s panel for up to 0.6 s and takes keyboard focus for 1–2 s." })
        for title in ["Prepare Now", "Open ChatGPT"] {
            XCTAssertEqual(nodes.filter { $0.role == "AXButton" && $0.label == title && $0.isEnabled }.count, 1, title)
        }
        stage.skipClickDelay()
        stage.click("Open ChatGPT")
        XCTAssertEqual(stage.opened, [.dot])

        stage.model.route = .home
        nodes = await self.nodes(stage)
        XCTAssertEqual(
            nodes.filter { $0.role == "AXButton" && $0.label.hasPrefix("Dot, Preparation failed, sending unavailable") }.count, 1)
        await stage.end()
    }

    /// The same with a message that waits. Sending now prepares by itself, so there is no second button for that.
    func testWayOutForQueuedMessageAfterFailedPreparation() async {
        let backend = ScriptedBackend(.dot)
        backend.show(["OK."], gate: .locked(.needsWarmUp), link: .partial(.needsWarmUp))
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.dot)
        stage.model.drafts[.dot] = "Leave out the third item for now"
        stage.model.send(.dot)
        await stage.wait("queued") { stage.button("Edit") != nil }
        XCTAssertNil(stage.button("Open ChatGPT"))
        await stage.end()

        let failing = ScriptedBackend(.dot)
        failing.prepareOutcome = .failed(AgentFailure(.timedOut))
        failing.sendOutcome = .notSent(AgentFailure(.timedOut))
        failing.show(["OK."], gate: .locked(.needsWarmUp), link: .partial(.needsWarmUp))
        let second = await Stage(backends: [failing])
        second.model.route = .agent(.dot)
        await second.wait("failed") { second.state(.dot).preparation == .failed(AgentFailure(.timedOut)) }
        second.model.drafts[.dot] = "Leave out the third item for now"
        second.model.send(.dot)
        await second.wait("queued") { second.button("Edit")?.isEnabled == true }

        func check(_ texts: [String], _ send: String) async {
            let nodes = await nodes(second)
            for text in texts { XCTAssertEqual(nodes.filter { $0.role == "AXStaticText" && $0.value == text }.count, 1, text) }
            XCTAssertEqual(
                nodes.filter {
                    $0.value
                        == "Preparing shows Dot’s panel for up to 0.6 s and takes keyboard focus for 1–2 s. Only one message can be queued."
                }.count, 1, send)
            for title in [send, "Open ChatGPT", "Edit"] {
                XCTAssertEqual(nodes.filter { $0.role == "AXButton" && $0.label == title && $0.isEnabled }.count, 1, title)
            }
            XCTAssertNil(second.button("Prepare Now"))
        }
        await check(
            [
                "Preparation failed", "Leave out the third item for now",
                "ChatGPT did not respond in time. The message is not sent yet. "
                    + "It is sent automatically once Dot is prepared.",
            ], "Send Now")
        second.model.route = .home
        let row = await nodes(second).filter { $0.role == "AXButton" && $0.label.hasPrefix("Dot, Preparation failed, 1 message queued") }
        XCTAssertEqual(row.count, 1)

        // Sending now fails for the same reason: the way out stays, and nothing goes out by itself any more.
        second.model.route = .agent(.dot)
        second.skipClickDelay()
        second.click("Send Now")
        await second.wait("not sent") { second.button("Send Again")?.isEnabled == true }
        await check(["Not sent", "Leave out the third item for now", "ChatGPT did not respond in time."], "Send Again")
        second.skipClickDelay()
        second.click("Open ChatGPT")
        XCTAssertEqual(second.opened, [.dot])
        second.click("Edit")
        await second.wait("text back") { second.model.draft(.dot) == "Leave out the third item for now" }
        await second.end()
    }

    func testUnreadAndQuestion() async {
        let backend = ScriptedBackend(.muse)
        let stage = await Stage(backends: [backend])
        // Closed: nothing is marked as read.
        stage.model.panelDidClose()
        stage.model.route = .agent(.muse)
        backend.show(["All sorted."])
        await stage.settle()
        backend.show(["All sorted.", "Move it to 3 PM?"])
        await stage.wait("unread") { stage.state().unreadCount == 1 }
        let messages = await nodes(stage).filter { !$0.actions.isEmpty }
        XCTAssertEqual(messages.map(\.value), ["Muse: All sorted.", "Muse: Move it to 3 PM?, Unread, Awaiting your reply"])
        await stage.end()
    }

    func testButtonsBetweenMessagesCanBePressed() async throws {
        let backend = ScriptedBackend(.muse)
        backend.show(
            ["All sorted."],
            cards: [
                ActionCard(
                    id: "1", kind: .approval, title: "Manage files", body: "Rename a.md?",
                    options: [CardOption(id: "0", label: "Allow", role: .approve), CardOption(id: "1", label: "Deny", role: .deny)])
            ],
            mine: "Keep Thursday afternoon free too", delivery: .notConfirmed)
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.muse)
        let buttons = await nodes(stage).filter { $0.role == "AXButton" }
        XCTAssertEqual(buttons.map(\.label), ["Back", "Actions", "Deny", "Allow Once", "Open Muse", "Dismiss", "Send"])
        stage.skipClickDelay()
        let deny = try XCTUnwrap(buttons.first { $0.label == "Deny" }).element
        _ = deny.perform(NSSelectorFromString("accessibilityPerformPress"))
        await stage.wait("answered") { backend.answers.map(\.optionID) == ["1"] }
        await stage.end()
    }

    /// A switch without visible words has no press action of its own, so VoiceOver could not use the list of agents.
    func testAgentSwitchesCanBePressed() async throws {
        final class Box { var settings = AppSettings() }
        let stage = await Stage(.quiet, on: .dot), box = Box()
        let panel = OffscreenPanel(
            SettingsView(
                settings: Binding(get: { box.settings }, set: { box.settings = $0 }),
                installed: [.dot: "1", .muse: "1", .duet: "1"], clearHistory: { _ in }
            ).frame(height: 1100))
        askForTree(true)
        await stage.settle(0.3)
        shown.append(panel)
        func press(_ words: String) throws {
            let all = tree(panel.host).filter { $0.label == words }
            let node = try XCTUnwrap(all.first, words)
            _ = node.element.perform(NSSelectorFromString("accessibilityPerformPress"))
        }
        try press("Show Duet")
        XCTAssertEqual(box.settings.hiddenAgents, ["duet"])
        try press("Notify for Dot")
        XCTAssertTrue(box.settings.notifies(.dot))
        // Without its app there is nothing to show.
        try press("Show Gemini")
        XCTAssertEqual(box.settings.hiddenAgents, ["duet"])
        await stage.end()
    }

    func testCopiedGoesBackToCopy() async throws {
        var copied: [String] = []
        let panel = OffscreenPanel(TranscriptCodeBlock(text: "let a = 1", language: "swift") { copied.append($0) }.frame(width: 300))
        askForTree(true)
        shown.append(panel)
        func label() -> String? { tree(panel.host).map(\.label).first { $0 == "Copy code" || $0 == "Code copied" } }
        try await Task.sleep(for: .seconds(0.3))
        let copy = try XCTUnwrap(tree(panel.host).first { $0.label == "Copy code" }).element
        _ = copy.perform(NSSelectorFromString("accessibilityPerformPress"))
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(label(), "Code copied")
        try await Task.sleep(for: .seconds(1.8))
        XCTAssertEqual(label(), "Copy code")
        XCTAssertEqual(copied, ["let a = 1"])
    }
}

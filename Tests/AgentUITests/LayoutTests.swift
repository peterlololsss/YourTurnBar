import AgentCore
import AppKit
import SwiftUI
import XCTest
@testable import AgentUI

/// Where things stand in the real views, and what a press at that place does.
@MainActor
final class LayoutTests: XCTestCase {
    private struct Spot {
        var role: String, words: String, isEnabled: Bool
        /// From the top left corner of the window, which stays where it is while the panel grows.
        var frame: CGRect
    }

    private var shown: [OffscreenPanel] = []

    override func tearDown() async throws {
        askForTree(false)
        shown = []
    }

    private func askForTree(_ isOn: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: isOn),
            with: "AXEnhancedUserInterface")
    }

    private func open(_ stage: Stage, height: CGFloat? = nil) async -> OffscreenPanel {
        let panel = OffscreenPanel(PanelView(model: stage.model))
        if let height { panel.fix(height: height) }
        shown.append(panel)
        askForTree(true)
        await stage.settle(0.3)
        panel.resize()
        return panel
    }

    private func spots(_ panel: OffscreenPanel) -> [Spot] {
        func read(_ object: NSObject, _ name: String) -> Any? {
            object.responds(to: Selector((name))) ? object.perform(Selector((name)))?.takeUnretainedValue() : nil
        }
        func tree(_ object: NSObject) -> [Spot] {
            let words = [read(object, "accessibilityLabel") as? String, read(object, "accessibilityValue") as? String].compactMap { $0 }
                .filter { !$0.isEmpty }
            let screen = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero
            let frame = panel.window.convertFromScreen(screen)
            let spot = Spot(
                role: read(object, "accessibilityRole") as? String ?? "", words: words.joined(separator: "|"),
                isEnabled: (object.value(forKey: "accessibilityEnabled") as? Bool) ?? false,
                frame: CGRect(x: frame.minX, y: panel.window.frame.height - frame.maxY, width: frame.width, height: frame.height))
            return [spot] + (read(object, "accessibilityChildren") as? [NSObject] ?? []).flatMap(tree)
        }
        return tree(panel.host)
    }

    private func approval(_ id: String, title: String = "Manage files", paths: Int = 1, window: ResponseWindow? = nil) -> ActionCard {
        ActionCard(
            id: id, kind: .approval, title: title, body: "Move or rename \(paths) files.",
            details: .shown(
                (1...max(1, paths)).map { CardDetail(.path, "~/Documents/Quarterly planning/Drafts/2026/section-\(id)-\($0).md") }),
            options: [
                CardOption(id: "0", label: "Allow", role: .approve), CardOption(id: "1", label: "Deny", role: .deny),
                CardOption(id: "2", label: "Always allow", role: .approveAlways),
            ], responseWindow: window)
    }

    /// Every page of every made-up scenario, for every agent.
    private func everywhere(_ look: (Stage, String) async -> Void) async {
        for scenario in FakeScenario.allCases {
            let stage = await Stage(AgentIdentity.all.map { ($0, scenario) })
            for route in [PanelRoute.home] + AgentIdentity.all.map({ .agent($0.id) }) {
                stage.model.route = route
                await look(stage, "\(scenario) \(route)")
            }
            await stage.end()
        }
        for scenario in FakeDeliveryScenario.allCases {
            let stage = await Stage(backends: AgentIdentity.all.map { FakeAgent($0, delivery: scenario, speed: 0) })
            for route in [PanelRoute.home] + AgentIdentity.all.map({ .agent($0.id) }) {
                stage.model.route = route
                await look(stage, "\(scenario) \(route)")
            }
            await stage.end()
        }
    }

    // MARK: Permission is never the loudest thing

    private func grants(_ button: PanelButton) -> Bool {
        switch button.action {
        case .askAlways: return true
        case .answer(_, let card, let id, _): return [.approve, .approveAlways].contains(card.options.first { $0.id == id }?.role)
        default: return false
        }
    }

    func testPermissionIsNeverFilled() async {
        var seen = 0
        func check(_ stage: Stage, _ name: String) {
            for button in stage.buttons where grants(button) {
                seen += 1
                XCTAssertNotEqual(button.style, .prominent, "\(name): \(button.title)")
            }
            // Treating it as new is one step before allowing it.
            if let new = stage.button(id: "new") { XCTAssertNotEqual(new.style, .prominent, name) }
        }
        await everywhere { stage, name in
            check(stage, name)
            guard let always = stage.button(id: "option.2"), case .askAlways = always.action, always.isEnabled else { return }
            stage.skipClickDelay()
            stage.model.press(always, gesture: UserGesture())
            check(stage, name + ", second step")
            stage.skipClickDelay()
            stage.click(id: "cancel", always.action.agent)
        }
        XCTAssertGreaterThan(seen, 20)
    }

    /// A second click at the same place, after any time, must not grant the lasting permission.
    func testSecondStepIsNotUnderThePointer() async throws {
        for agent in AgentIdentity.all {
            for route in [PanelRoute.home, .agent(agent.id)] {
                let backend = ScriptedBackend(agent)
                backend.show(["Done."], cards: [approval("a", paths: 2)])
                let stage = await Stage(backends: [backend])
                stage.model.route = route
                let panel = await open(stage)
                let first = try XCTUnwrap(spots(panel).first { $0.words.hasPrefix("Always Allow…") }, "\(agent.name) \(route)")
                stage.skipClickDelay()
                stage.click(id: "option.2")
                let confirm = try XCTUnwrap(stage.button(id: "confirm"))
                XCTAssertFalse(confirm.isTrailing)
                await stage.settle(0.1)
                panel.resize()
                let after = spots(panel)
                let second = try XCTUnwrap(
                    after.first { $0.role == "AXButton" && $0.words.hasPrefix("Always Allow") }, "\(agent.name) \(route)")
                XCTAssertFalse(second.frame.isEmpty)
                XCTAssertFalse(second.frame.intersects(first.frame), "\(agent.name) \(route): \(first.frame) and \(second.frame)")
                // Nothing else is there either.
                XCTAssertEqual(
                    after.filter { ["AXButton", "AXLink"].contains($0.role) && $0.isEnabled && $0.frame.intersects(first.frame) }.map(
                        \.words), [])
                await stage.end()
            }
        }
    }

    // MARK: What a decision needs is in sight

    func testFocusOnADecisionShowsRecapAndDeadline() async throws {
        let backend = ScriptedBackend(.muse)
        backend.show(["Done."])
        let stage = await Stage(backends: [backend])
        backend.show(
            ["Done."], cards: [approval("a", paths: 9, window: .muse), approval("b", title: "Delete files", paths: 9, window: .muse)])
        await stage.wait("cards") { stage.model.home.cards.count == 2 }
        for route in [PanelRoute.home, .agent(.muse)] {
            stage.model.route = route
            stage.model.setFocus(nil)
            let panel = await open(stage, height: 420)
            let cards = route == .home ? stage.model.home.cards : stage.model.conversation!.cards
            var checked = 0
            for backwards in [false, true] {
                for _ in 0..<24 {
                    stage.model.handle(.tab(backwards: backwards))
                    guard case .button(let id)? = stage.model.focus, let card = cards.first(where: { id.hasPrefix($0.id + "/option") })
                    else { continue }
                    await stage.settle(0.12)
                    panel.resize()
                    let recap = card.recap, deadline = card.hint
                    XCTAssertFalse(recap.isEmpty)
                    XCTAssertFalse(deadline.isEmpty)
                    let button = try XCTUnwrap(card.buttons.first { $0.id == id })
                    let all = spots(panel)
                    let area = visibleArea(panel)
                    for words in [recap, deadline, button.title] {
                        XCTAssertTrue(
                            all.contains {
                                $0.words.hasPrefix(words) && !$0.frame.isEmpty && area.insetBy(dx: -1, dy: -1).contains($0.frame)
                            },
                            "\(route) \(id): “\(words)” is not in \(area): \(all.filter { $0.words.hasPrefix(words) }.map(\.frame))")
                    }
                    checked += 1
                }
            }
            XCTAssertGreaterThan(checked, 8)
        }
        await stage.end()
    }

    /// The part of the window in which the scrolled page is visible.
    private func visibleArea(_ panel: OffscreenPanel) -> CGRect {
        // In a conversation the transcript is one as well. What waits for an answer comes after it, and the field scrolls too.
        func all(_ view: NSView) -> [NSScrollView] { [view as? NSScrollView].compactMap { $0 } + view.subviews.flatMap(all) }
        let pages = all(panel.host).filter { !($0.documentView is NSTextView) }
            .sorted { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }
        guard let scroll = pages.last else {
            XCTFail("nothing scrolls")
            return .zero
        }
        let frame = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
        return CGRect(x: frame.minX, y: panel.window.frame.height - frame.maxY, width: frame.width, height: frame.height)
    }

    /// With many long options the decision is higher than the page. Then the button itself has to be in sight.
    func testTabThroughManyLongOptionsKeepsEachInSight() async throws {
        let labels = (1...12).map { "Option \($0): move all sections into the new document and leave a link behind in the old one" }
        for height in [600, 420] as [CGFloat] {
            for route in [PanelRoute.home, .agent(.muse)] {
                let backend = ScriptedBackend(.muse)
                backend.show(["Done."], cards: [VendorChoices.card("How should the old document be handled?", labels)])
                let stage = await Stage(backends: [backend])
                stage.model.route = route
                stage.model.setFocus(nil)
                let panel = await open(stage, height: height)
                for backwards in [false, true] {
                    var seen = Set<String>()
                    for _ in 0..<40 where seen.count < labels.count {
                        stage.model.handle(.tab(backwards: backwards))
                        guard case .button(let id)? = stage.model.focus, let button = stage.card?.buttons.first(where: { $0.id == id })
                        else { continue }
                        await stage.settle(0.12)
                        panel.resize()
                        let place = "\(height) \(route)\(backwards ? " backwards" : ""): \(button.title.prefix(12))",
                            area = visibleArea(panel)
                        let spot = try XCTUnwrap(
                            spots(panel).first { ["AXButton", "AXLink"].contains($0.role) && $0.words.hasPrefix(button.title) }, place)
                        XCTAssertGreaterThan(spot.frame.height, 20, place)
                        XCTAssertTrue(
                            area.insetBy(dx: -8, dy: -0.5).contains(spot.frame), "\(place) at \(spot.frame) is not inside \(area)")
                        if labels.contains(button.title) { seen.insert(button.title) }
                    }
                    XCTAssertEqual(seen.count, labels.count, "\(height) \(route): every option had the focus")
                }
                await stage.end()
            }
        }
    }

    /// A message that waits must not hide that the agent works. Both look the same otherwise.
    func testTheHeaderSaysThatTheAgentWorksWhileAMessageWaits() async {
        for works in [true, false] {
            let backend = ScriptedBackend(.dot)
            backend.show(
                ["Done."], gate: .locked(.awaitingReply(since: Date())), mine: "Summarize the notes",
                activity: works ? .working(since: Date()) : .idle)
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(.dot)
            stage.model.drafts[.dot] = "Leave out the third one"
            stage.model.send(.dot)
            await stage.wait("queued") { stage.button("Edit") != nil }
            XCTAssertEqual(stage.model.conversation?.subtitle, works ? "Working, 1 message queued" : "1 message queued")
            XCTAssertEqual(stage.model.conversation?.isWorking, works)
            await stage.end()
        }
    }

    // MARK: Nothing moves under the pointer

    private func frame(_ panel: OffscreenPanel, _ words: String, _ roles: [String] = ["AXButton", "AXLink"]) throws -> CGRect {
        panel.resize()
        return try XCTUnwrap(spots(panel).first { roles.contains($0.role) && $0.words.hasPrefix(words) }, "\(words) is not drawn").frame
    }

    private func assertSame(_ first: CGRect, _ second: CGRect, _ what: String, line: UInt = #line) {
        XCTAssertFalse(first.isEmpty, what, line: line)
        for (a, b) in [(first.minX, second.minX), (first.minY, second.minY), (first.width, second.width), (first.height, second.height)] {
            XCTAssertEqual(a, b, accuracy: 0.5, "\(what) moved from \(first) to \(second)", line: line)
        }
    }

    /// The question asks for a second click, so the button has to stay where the pointer is.
    func testQuitStaysWhereItIsWhenItAsks() async throws {
        // Nothing, one item, and more than the highest panel can show.
        for items in [0, 1, 4] {
            let backend = ScriptedBackend(.muse)
            backend.show(["Done."], cards: (0..<items).map { approval("\($0)", title: "Manage files \($0)", paths: items > 1 ? 9 : 1) })
            let stage = await Stage(backends: [backend])
            stage.model.drafts[.muse] = "not sent yet"
            stage.model.route = .home
            let panel = await open(stage)
            let before = try frame(panel, "Quit YourTurnBar")
            stage.skipClickDelay()
            stage.click(id: "quit")
            XCTAssertEqual(stage.model.notice, "Unsent text for Muse will be lost. Click Quit again to quit.")
            XCTAssertEqual(stage.quits, 0)
            await stage.settle(0.3)
            assertSame(before, try frame(panel, "Quit YourTurnBar"), "Quit, \(items) items")
            XCTAssertTrue(
                spots(panel).contains { $0.words.hasPrefix("Unsent text for Muse will be lost.") && !$0.frame.isEmpty },
                "the question is drawn")
            stage.click(id: "quit")
            XCTAssertEqual(stage.quits, 1)
            await stage.end()
        }
    }

    func testTheFieldStaysWhereItIsWhenANoticeComes() async throws {
        for (agent, count) in AgentIdentity.all.flatMap({ [($0, 1), ($0, 40)] }) {
            let backend = ScriptedBackend(agent)
            let update = VendorFunction(id: .checkForUpdates, title: "Check for Updates…", group: .app, isVerified: true)
            backend.show((1...count).map { "Message \($0)" }, functions: [update])
            backend.performOutcome = .notDone(AgentFailure(.timedOut))
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(agent.id)
            stage.model.drafts[agent.id] = "a text"
            let panel = await open(stage)
            let fields = ["AXTextArea", "AXTextField"]
            let send = try frame(panel, "Send"), field = try frame(panel, "", fields)
            stage.skipClickDelay()
            stage.model.press(PanelButton(id: "x", title: "x", action: .perform(agent.id, update, value: nil)), gesture: UserGesture())
            await stage.wait("notice") { stage.model.notice?.hasPrefix("Couldn’t complete") == true }
            await stage.settle(0.3)
            XCTAssertTrue(
                spots(panel).contains { $0.words.hasPrefix("Couldn’t complete") && !$0.frame.isEmpty }, "\(agent.name): the notice is drawn"
            )
            assertSame(send, try frame(panel, "Send"), "\(agent.name), \(count) messages: Send")
            assertSame(field, try frame(panel, "", fields), "\(agent.name), \(count) messages: the field")
            await stage.end()
        }
    }

    /// The answer that has to be pressed again must not be under the line that says so.
    func testANoticeCoversNoDecision() async throws {
        for (paths, height) in [(1, nil), (4, 420), (6, 420), (9, nil), (9, 600), (18, nil)] as [(Int, CGFloat?)] {
            let backend = ScriptedBackend(.muse)
            let update = VendorFunction(id: .checkForUpdates, title: "Check for Updates…", group: .app, isVerified: true)
            backend.show((1...40).map { "Message \($0)" }, cards: [approval("a", paths: paths)], functions: [update])
            backend.performOutcome = .notDone(AgentFailure(.timedOut))
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(.muse)
            let panel = await open(stage, height: height), place = "\(paths) paths, \(height ?? 0)"
            let names = ["Deny", "Allow Once", "Always Allow…"]
            func decisions() -> [Spot] { spots(panel).filter { spot in names.contains { spot.words.hasPrefix($0) } } }
            // At the end of the item, where the buttons are.
            for _ in 0..<12 {
                stage.model.handle(.tab(backwards: false))
                await stage.settle(0.05)
                if case .button(let id)? = stage.model.focus, stage.buttons.contains(where: { $0.id == id && $0.title == "Always Allow…" })
                {
                    break
                }
            }
            await stage.settle(0.4)
            let before = decisions(), field = try frame(panel, "", ["AXTextArea", "AXTextField"])
            XCTAssertEqual(before.count, 3, place)
            XCTAssertTrue(before.allSatisfy { $0.frame.maxY <= field.minY }, "\(place): in sight before")
            stage.skipClickDelay()
            stage.model.press(PanelButton(id: "x", title: "x", action: .perform(.muse, update, value: nil)), gesture: UserGesture())
            await stage.wait("notice") { stage.model.notice?.hasPrefix("Couldn’t complete") == true }
            await stage.settle(0.3)
            let line = try XCTUnwrap(spots(panel).first { $0.words.hasPrefix("Couldn’t complete") }, place).frame.insetBy(dx: 0, dy: -8)
            for (old, new) in zip(before, decisions()) {
                assertSame(old.frame, new.frame, "\(place): \(old.words)")
                XCTAssertFalse(new.frame.intersects(line), "\(place): the notice at \(line) covers \(new.words) at \(new.frame)")
            }
            await stage.end()
        }
    }

    /// The text view was 100 pt wider than the field, so long text moved sideways.
    func testTheTextIsAsWideAsTheField() async throws {
        for (count, height) in [(0, nil), (40, nil), (40, 420)] as [(Int, CGFloat?)] {
            let backend = ScriptedBackend(.muse)
            backend.show(["Done."] + (0..<count).map { "Message \($0)" })
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(.muse)
            let panel = await open(stage, height: height)
            let scroll = try XCTUnwrap(panel.find(InputScrollView.self)), view = scroll.textView
            for text in [
                "", "short", String(repeating: "a longer text with many words ", count: 12), String(repeating: "m", count: 300),
                "short again",
            ] {
                stage.model.drafts[.muse] = text
                await stage.settle(0.15)
                panel.resize()
                view.scrollRangeToVisible(NSRange(location: (text as NSString).length, length: 0))
                let place = "\(count) messages, \(text.count) characters"
                // The app is linked for macOS 14, and there AppKit adds the first width of the text view. The test runner is not,
                // so the wrong width is set here.
                view.setFrameSize(NSSize(width: scroll.contentSize.width + 100, height: view.frame.height))
                scroll.tile()
                XCTAssertGreaterThan(scroll.contentSize.width, 250, place)
                XCTAssertEqual(view.frame.width, scroll.contentSize.width, accuracy: 0.5, place)
                XCTAssertEqual(view.textContainer!.size.width, view.frame.width - 2 * view.textContainerInset.width, accuracy: 0.5, place)
                XCTAssertEqual(scroll.contentView.bounds.minX, 0, accuracy: 0.01, place)
                view.layoutManager!.ensureLayout(for: view.textContainer!)
                XCTAssertLessThanOrEqual(view.layoutManager!.usedRect(for: view.textContainer!).maxX, view.frame.width, place)
            }
            await stage.end()
        }
    }

    func testTypingDoesNotMoveTheButtonsOfAQueuedMessage() async throws {
        let backend = ScriptedBackend(.dot)
        backend.show(["Done."], gate: .locked(.awaitingReply(since: Date())), mine: "Summarize the notes")
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.dot)
        stage.model.drafts[.dot] = "Leave out the third one"
        stage.model.send(.dot)
        await stage.wait("queued") { stage.button("Edit") != nil }
        let panel = await open(stage)
        // Longer than the guard, and the clock of the panel has seen the page.
        await stage.settle(1.8)
        let before = try ["Send Now", "Edit"].map { try frame(panel, $0) }
        XCTAssertTrue(stage.model.acceptsCardClicks)

        stage.model.drafts[.dot] = "a"
        await stage.settle(0.1)
        for (name, old) in zip(["Send Now", "Edit"], before) { assertSame(old, try frame(panel, name), name) }
        // Presses for a message that is no longer there go through the guard and do nothing.
        let edit = try XCTUnwrap(stage.button("Edit"))
        let nothing = PanelButton(id: "x", title: "x", action: .takeBackQueued(.dot, OutgoingMessage(text: "another")))
        XCTAssertTrue(edit.action.needsSettledLayout)
        XCTAssertTrue(nothing.action.needsSettledLayout)
        for step in 1...20 {
            stage.model.press(nothing, gesture: UserGesture())
            XCTAssertNil(stage.model.notice, "refused \(Double(step) / 10) s after typing")
            await stage.settle(0.1)
        }
        for (name, old) in zip(["Send Now", "Edit"], before) { assertSame(old, try frame(panel, name), name + ", later") }
        stage.model.press(edit, gesture: UserGesture())
        await stage.wait("back in the field") { stage.model.drafts[.dot] == "Leave out the third one\na" }
        await stage.end()
    }

    // MARK: The keyboard after a click on text

    private func press(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], in panel: OffscreenPanel) async {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: panel.window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        if flags.contains(.command), panel.window.performKeyEquivalent(with: event) {
        } else {
            panel.window.firstResponder?.keyDown(with: event)
        }
        try? await Task.sleep(nanoseconds: 80_000_000)
        panel.resize()
    }

    /// A click, a double click, and a selection by dragging.
    private func select(_ frame: CGRect, in panel: OffscreenPanel) async {
        func event(_ type: NSEvent.EventType, _ x: CGFloat, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: frame.minX + x, y: panel.window.frame.height - frame.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.window.windowNumber, context: nil,
                eventNumber: 1, clickCount: clicks, pressure: 1)!
        }
        for clicks in [1, 2] {
            // A text view waits for the release in a loop of its own.
            NSApplication.shared.postEvent(event(.leftMouseUp, 30, clicks: clicks), atStart: false)
            panel.window.sendEvent(event(.leftMouseDown, 30, clicks: clicks))
            panel.window.sendEvent(event(.leftMouseUp, 30, clicks: clicks))
        }
        NSApplication.shared.postEvent(event(.leftMouseUp, 120), atStart: false)
        panel.window.sendEvent(event(.leftMouseDown, 20))
        for x in stride(from: CGFloat(30), through: 120, by: 15) { panel.window.sendEvent(event(.leftMouseDragged, x)) }
        panel.window.sendEvent(event(.leftMouseUp, 120))
        try? await Task.sleep(nanoseconds: 100_000_000)
        panel.resize()
    }

    func testKeyboardWorksAfterAClickOnEvidence() async throws {
        let path = "~/Documents/Quarterly planning/Drafts/2026/section-a-1.md"
        for route in [PanelRoute.home, .agent(.dot)] {
            let dot = ScriptedBackend(.dot), muse = ScriptedBackend(.muse)
            dot.show(["Done."], cards: [approval("a", paths: 2)])
            muse.show(["Done."])
            let stage = await Stage(backends: [dot, muse])
            func openAndClick() async throws -> OffscreenPanel {
                stage.model.route = route
                // In a conversation the field has the keyboard at first, and there the arrows belong to the text.
                if route != .home { stage.model.handle(.tab(backwards: false)) }
                let panel = await open(stage)
                XCTAssertTrue(panel.window.firstResponder is KeyCatcherView, "\(route)")
                let text = try XCTUnwrap(spots(panel).first { $0.words.contains(path) }, "\(route)")
                await select(text.frame, in: panel)
                return panel
            }
            var panel = try await openAndClick()
            // Arrow down goes to the next item at home, and moves the transcript in a conversation.
            let before = stage.model.focus
            var scrolled: [CGFloat] = []
            if route != .home { stage.model.scrollTranscript = { scrolled.append(CGFloat($0)) } }
            await press(125, "\u{F701}", in: panel)
            let responder = String(describing: panel.window.firstResponder)
            if route == .home {
                XCTAssertNotNil(stage.model.focus, "arrow down, first responder \(responder)")
                XCTAssertNotEqual(stage.model.focus, before)
            } else {
                XCTAssertEqual(scrolled, [1], "arrow down, first responder \(responder)")
            }
            panel = try await openAndClick()
            await press(19, "2", [.command], in: panel)
            XCTAssertEqual(stage.model.route, .agent(.muse), "\(route): ⌘2")
            panel = try await openAndClick()
            let closed = stage.closed
            await press(53, "\u{1b}", in: panel)
            if route == .home { XCTAssertEqual(stage.closed, closed + 1, "esc") } else { XCTAssertEqual(stage.model.route, .home, "esc") }
            let answers = dot.answers.count
            XCTAssertEqual(answers, 0)
            await stage.end()
        }
    }

    // MARK: Buttons fit

    /// Lines of buttons are planned, not the result of what happens to fit. `StartsLine` begins one on purpose.
    private func assertRowsFit(_ stage: Stage, _ name: String) {
        let groups: [[PanelButton]]
        if let conversation = stage.model.conversation {
            groups = (conversation.top + conversation.bottom).filter { !$0.isFlat }.map(\.buttons) + conversation.cards.map(\.buttons)
        } else {
            groups = stage.model.home.banners.map(\.buttons) + stage.model.home.cards.map(\.buttons)
        }
        for group in groups {
            var rows: [[PanelButton]] = []
            for button in group {
                if rows.isEmpty || button.startsLine { rows.append([button]) } else { rows[rows.count - 1].append(button) }
            }
            // The answers of a choice are the vendor's words, of any length, and may wrap.
            for row in rows where !row.contains(where: { isVendorsChoice($0) }) {
                let widths = row.map { NSHostingView(rootView: PanelButtonView(model: stage.model, button: $0)).fittingSize.width }
                let width = widths.reduce(0, +) + CGFloat(row.count - 1) * 8
                XCTAssertLessThanOrEqual(width, 340, "\(name): \(row.map(\.title)) is \(width)")
                if width > widest.0 { widest = (width, row.map(\.title).joined(separator: " + ")) }
            }
        }
    }
    private var widest: (CGFloat, String) = (0, "")
    private func isVendorsChoice(_ button: PanelButton) -> Bool {
        guard case .answer(_, let card, let id, _) = button.action else { return false }
        return card.options.first { $0.id == id }?.role == .choice
    }

    func testNoRowOfButtonsIsTooWide() async {
        await everywhere { stage, name in
            assertRowsFit(stage, name)
            guard let always = stage.button(id: "option.2"), case .askAlways = always.action, always.isEnabled else { return }
            stage.skipClickDelay()
            stage.model.press(always, gesture: UserGesture())
            assertRowsFit(stage, name + ", second step")
            stage.skipClickDelay()
            stage.click(id: "cancel", always.action.agent)
        }
        // What the scenarios leave out: every reason for a way to the vendor, and an uncertain send.
        for agent in AgentIdentity.all {
            var hidden = approval("a"), off = approval("b")
            hidden.details = .collapsed
            off.options[1].isEnabled = false
            for card in [hidden, off] {
                let backend = ScriptedBackend(agent)
                backend.show(["Done."], cards: [card])
                backend.sendOutcome = .uncertain(AgentFailure(.timedOut))
                let stage = await Stage(backends: [backend])
                for route in [PanelRoute.home, .agent(agent.id)] {
                    stage.model.route = route
                    assertRowsFit(stage, "\(agent.name) \(card.id) \(route)")
                }
                stage.model.drafts[agent.id] = "Remind me tomorrow"
                stage.model.send(agent.id)
                await stage.settle()
                assertRowsFit(stage, "\(agent.name), after sending")
                await stage.end()
            }
        }
        print("---- widest row of buttons: \(widest)")
        XCTAssertGreaterThan(widest.0, 200)
    }

    // MARK: The column of the authors

    /// Pixels with ink, and the columns from the first to the last of them, in a part of a view on a plain ground.
    private func ink(_ view: NSView, _ part: CGRect) throws -> (count: Int, width: Int) {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        func alpha(_ x: Int, _ y: Int) -> [CGFloat] {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return [0, 0, 0] }
            // On white, as the ground may be clear.
            return [color.redComponent, color.greenComponent, color.blueComponent].map {
                $0 * color.alphaComponent + 1 - color.alphaComponent
            }
        }
        let ground = alpha(Int(part.minX * scale), Int(part.minY * scale))
        var columns = Set<Int>(), count = 0
        for x in Int(part.minX * scale)..<Int(part.maxX * scale) {
            for y in Int(part.minY * scale)..<Int(part.maxY * scale) where zip(alpha(x, y), ground).contains(where: { abs($0 - $1) > 0.25 })
            {
                columns.insert(x)
                count += 1
            }
        }
        return (count, columns.isEmpty ? 0 : columns.max()! - columns.min()! + 1)
    }

    /// "You" is as wide as its column. Cut to "Y…" it would say nothing.
    func testYouIsNotCut() async throws {
        let word = NSHostingView(
            rootView: Text("You").font(Style.label.weight(.semibold)).foregroundStyle(Style.ink2).fixedSize().padding(4))
        word.appearance = NSAppearance(named: .aqua)
        word.frame = CGRect(origin: .zero, size: word.fittingSize)
        word.layoutSubtreeIfNeeded()
        let whole = try ink(word, word.bounds)
        XCTAssertGreaterThan(whole.count, 40, "the word itself is drawn")

        for agent in AgentIdentity.all {
            let backend = ScriptedBackend(agent)
            backend.show(["Done."], mine: "Summarize the notes")
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(agent.id)
            let panel = await open(stage)
            panel.window.appearance = NSAppearance(named: .aqua)
            await stage.settle(0.1)
            let row = try XCTUnwrap(
                spots(panel).first { $0.role == "AXStaticText" && $0.words.contains("Summarize the notes") }, agent.name)
            // From the margin to where the ground of the message begins.
            let drawn = try ink(panel.host, CGRect(x: 14, y: row.frame.minY, width: 23, height: 16))
            XCTAssertEqual(CGFloat(drawn.width), CGFloat(whole.width), accuracy: 1, agent.name)
            XCTAssertEqual(CGFloat(drawn.count), CGFloat(whole.count), accuracy: CGFloat(whole.count) * 0.15, agent.name)
            await stage.end()
        }
    }

    // MARK: Options in the vendor's words

    /// Any number of any length: each one complete, in its order, in lines that fit, and none looks like a permission.
    func testOptionsOfTheVendorAreShownInFull() async throws {
        for agent in AgentIdentity.all {
            for (name, question, labels) in VendorChoices.all {
                let backend = ScriptedBackend(agent)
                backend.show(["Done."], cards: [VendorChoices.card(question, labels)])
                let stage = await Stage(backends: [backend])
                for route in [PanelRoute.home, .agent(agent.id)] {
                    stage.model.route = route
                    let place = "\(agent.name) \(name) \(route)"
                    let options = try XCTUnwrap(stage.card).buttons.filter { isVendorsChoice($0) }
                    XCTAssertEqual(options.map(\.title), labels, place)
                    XCTAssertEqual(options.map(\.help), labels.map { _ in nil }, place)
                    XCTAssertEqual(options.map(\.isEnabled), labels.map { _ in true }, place)
                    // By role alone. "Send it" says yes, but the vendor did not call it a permission.
                    XCTAssertEqual(Set(options.map(\.style)), [.normal], place)
                    XCTAssertEqual(stage.buttons.filter { ["Allow Once", "Deny", "Always Allow…"].contains($0.title) }, [], place)

                    let panel = await open(stage)
                    let all = spots(panel)
                    let drawn = try labels.map { label in
                        try XCTUnwrap(all.first { $0.role == "AXButton" && $0.words == label }, "\(place): \(label)")
                    }
                    for (label, spot) in zip(labels, drawn) {
                        XCTAssertLessThanOrEqual(spot.frame.width, 340.5, "\(place): \(label)")
                        XCTAssertGreaterThanOrEqual(spot.frame.minX, 43.5, "\(place): \(label)")
                        XCTAssertLessThanOrEqual(spot.frame.maxX, 384.5, "\(place): \(label)")
                        // As high as the words need at this width. A cut text would need less.
                        let font = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
                        let need = (label as NSString).boundingRect(
                            with: NSSize(width: spot.frame.width - 19, height: 1000), options: [.usesLineFragmentOrigin],
                            attributes: [.font: font]
                        ).height
                        XCTAssertGreaterThanOrEqual(spot.frame.height + 1, need + 8, "\(place): \(label) in \(spot.frame)")
                    }
                    for (first, second) in zip(drawn, drawn.dropFirst()) {
                        XCTAssertTrue(
                            second.frame.minY > first.frame.maxY || second.frame.minX > first.frame.maxX,
                            "\(place): order of \(first) and \(second)")
                    }
                    // The words of the quiet button end where the text ends, alone on its line or not. Its frame reaches 8 pt further.
                    if route == .home {
                        let text = try XCTUnwrap(all.first { $0.role == "AXLink" && $0.words.hasPrefix("Reply in Text") }, place)
                        XCTAssertEqual(text.frame.maxX, 392, accuracy: 0.75, place)
                    }
                    // Lines as drawn, with whatever else stands in them.
                    let dismiss = try XCTUnwrap(all.first { $0.role == "AXButton" && $0.words.hasPrefix("Dismiss") }, place)
                    XCTAssertTrue(
                        dismiss.frame.minY > drawn.last!.frame.maxY || dismiss.frame.minX > drawn.last!.frame.maxX,
                        "\(place): not after the options")
                    let end = all.filter { $0.role == "AXLink" && $0.words.hasPrefix("Reply in Text") }.map(\.frame.maxY).max() ?? 0
                    let buttons = all.filter {
                        ["AXButton", "AXLink"].contains($0.role) && $0.frame.minY >= drawn[0].frame.minY - 1
                            && $0.frame.maxY <= max(dismiss.frame.maxY, end) + 1
                    }
                    XCTAssertTrue(buttons.contains { $0.words == dismiss.words }, place)
                    for line in Dictionary(grouping: buttons, by: { Int($0.frame.midY.rounded()) }).values {
                        // Words stand on the text edges, 44 and 384. A quiet button has no edge of its own and reaches 8 pt over them.
                        func isQuiet(_ spot: Spot) -> Bool { spot.role == "AXLink" || spot.words == dismiss.words }
                        let sorted = line.sorted { $0.frame.minX < $1.frame.minX }, first = sorted[0], last = sorted[sorted.count - 1]
                        let what = "\(place): \(sorted.map(\.words)) from \(first.frame.minX) to \(last.frame.maxX)"
                        // Alone at the end of its line, Reply in Text does not begin it.
                        if !(sorted.count == 1 && first.words.hasPrefix("Reply in Text")) {
                            XCTAssertEqual(first.frame.minX, isQuiet(first) ? 36 : 44, accuracy: 0.5, what)
                        }
                        XCTAssertLessThanOrEqual(last.frame.maxX, isQuiet(last) ? 392.5 : 384.5, what)
                    }
                }
                // The last one can be pressed, and is the one that is sent.
                stage.model.route = .home
                stage.skipClickDelay()
                stage.click(labels.last!)
                await stage.wait("answered") { backend.answers.map(\.optionID) == ["\(labels.count - 1)"] }
                await stage.end()
            }
        }
    }

    /// A vendor's word for yes that is a permission by its role gets our title, and its own word in the help.
    /// The label is Chinese because vendors name their buttons in the system's language.
    func testAPermissionInAnotherLanguageLooksLikeEveryPermission() async {
        let backend = ScriptedBackend(.dot)
        backend.show(
            ["Done."],
            cards: [
                ActionCard(
                    id: "1", kind: .approval, title: "", body: "Run the script?",
                    options: [CardOption(id: "0", label: "可以", role: .approve)])
            ])
        let stage = await Stage(backends: [backend])
        for route in [PanelRoute.home, .agent(.dot)] {
            stage.model.route = route
            let button = stage.button("Allow Once")
            XCTAssertEqual(button?.style, .action)
            XCTAssertEqual(button?.help, "Original button: “可以”")
            XCTAssertNil(stage.button("Deny"), "nothing is offered that the vendor does not have")
        }
        await stage.end()
    }

    /// The same in the drawn page: nothing reaches over the right edge, nothing lies on something else.
    func testDrawnButtonsStayInsideAndApart() async {
        for scenario in [
            FakeScenario.approval, .approvalLate, .repeatedApproval, .choiceCard, .failedTurn, .uncertainSend, .folderAccess, .notRunning,
        ] {
            for agent in AgentIdentity.all {
                let stage = await Stage(scenario, on: agent)
                for route in [PanelRoute.home, .agent(agent.id)] {
                    stage.model.route = route
                    let panel = await open(stage)
                    let drawn = spots(panel).filter { ["AXButton", "AXLink"].contains($0.role) && !$0.frame.isEmpty }
                    XCTAssertFalse(drawn.isEmpty)
                    for (index, spot) in drawn.enumerated() {
                        XCTAssertGreaterThanOrEqual(spot.frame.minX, 0, "\(scenario) \(agent.name): \(spot)")
                        // The rows of the list are as wide as the panel.
                        XCTAssertLessThanOrEqual(
                            spot.frame.maxX, spot.frame.minX == 0 ? PanelView.width : PanelView.width - 8,
                            "\(scenario) \(agent.name): \(spot)")
                        for other in drawn[(index + 1)...] {
                            let shared = spot.frame.intersection(other.frame)
                            XCTAssertTrue(
                                shared.isNull || shared.width < 1 || shared.height < 1,
                                "\(scenario) \(agent.name) \(route): \(spot.words) on \(other.words)")
                        }
                    }
                }
                await stage.end()
            }
        }
    }
}

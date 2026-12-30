import AgentCore
import AppKit
import SwiftUI
import XCTest
@testable import AgentUI

/// Renders every state of the panel off screen. Writes files only if YOURTURNBAR_SCREENS names a folder:
/// YOURTURNBAR_SCREENS=/tmp/screens swift test --filter ScreenTests
final class ScreenTests: XCTestCase {
    @MainActor
    override func setUp() async throws { AgentArtwork.isOn = false }
    @MainActor
    override func tearDown() async throws { AgentArtwork.isOn = true }

    @MainActor
    private func shoot(_ stage: Stage, _ name: String) async throws {
        await stage.settle(0.1)
        for dark in [false, true] {
            let panel = OffscreenPanel(PanelView(model: stage.model), dark: dark)
            await stage.settle(0.15)
            try save(XCTUnwrap(panel.png(dark: dark)), name + (dark ? "-dark" : "-light"))
            XCTAssertEqual(panel.host.frame.width, PanelView.width)
            XCTAssertLessThanOrEqual(panel.host.frame.height, PanelView.maxHeight)
        }
    }

    private func save(_ data: Data, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["YOURTURNBAR_SCREENS"] else { return }
        let folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    }

    @MainActor
    private func trio(_ dot: FakeScenario = .quiet, _ muse: FakeScenario = .quiet, _ duet: FakeScenario = .menuOnly) async -> Stage {
        await Stage([(.dot, dot), (.muse, muse), (.duet, duet)])
    }

    @MainActor
    func testHomePages() async throws {
        let pages: [(String, FakeScenario, FakeScenario, FakeScenario)] = [
            ("home-quiet", .quiet, .quiet, .menuOnly), ("home-reply", .quiet, .newReply, .menuOnly),
            ("home-many", .choiceCard, .approval, .menuNeedsYou), ("home-urgent", .quiet, .approvalUrgent, .menuOnly),
            ("home-late", .quiet, .approvalLate, .menuOnly), ("home-folder", .quiet, .folderAccess, .menuOnly),
            ("home-dialog", .needsWarmUp, .dialogOpen, .menuOnly), ("home-stuck", .working, .stuck, .menuOnly),
            ("home-failed", .quiet, .failedTurn, .menuOnly), ("home-broken", .quiet, .cannotRead, .menuOnly),
            ("home-down", .helperNotRunning, .notRunning, .menuOnly), ("home-permission", .noPermission, .noPermission, .noPermission),
            ("home-call", .inCall, .foreignDraft, .timedOut), ("home-asleep", .quiet, .asleep, .menuOnly),
        ]
        for (name, dot, muse, duet) in pages {
            let stage = await trio(dot, muse, duet)
            try await shoot(stage, name)
            await stage.end()
        }
    }

    /// All four, as in daily use: quiet, and with three items from three of them. Duet has its menu only.
    /// Scripts/make-pictures.sh uses home-four-items.
    @MainActor
    func testHomeWithFourAgents() async throws {
        let pages: [(String, [FakeScenario], Int)] = [
            ("home-four-quiet", [.quiet, .quiet, .menuOnly, .newReply], 0),
            ("home-four-items", [.choiceCard, .approval, .menuOnly, .waitingQuestion], 3),
            ("home-four-mixed", [.inCall, .asleep, .menuOnly, .cannotRead], 0),
        ]
        for (name, scenarios, count) in pages {
            let stage = await Stage(Array(zip(AgentIdentity.all, scenarios)))
            XCTAssertEqual(stage.model.home.rows.map(\.agent.id), [.dot, .muse, .duet, .gemini])
            XCTAssertEqual(stage.model.home.rows.map(\.number), [1, 2, 3, 4])
            XCTAssertEqual(stage.model.home.cards.count, count, name)
            try await shoot(stage, name)
            await stage.end()
        }
    }

    @MainActor
    func testConversations() async throws {
        let pages: [(String, AgentIdentity, FakeScenario)] = [
            ("talk-quiet", .dot, .quiet), ("talk-question", .dot, .waitingQuestion), ("talk-choice", .dot, .choiceCard),
            ("talk-approval", .muse, .approvalUrgent), ("talk-dot-approval", .dot, .repeatedApproval),
            ("talk-folder", .muse, .folderAccess), ("talk-warmup", .dot, .needsWarmUp), ("talk-asleep", .muse, .asleep),
            ("talk-dialog", .muse, .dialogOpen),
            ("talk-foreign", .muse, .foreignDraft), ("talk-call", .dot, .inCall), ("talk-stuck", .muse, .stuck),
            ("talk-working", .muse, .working), ("talk-failed", .muse, .failedTurn), ("talk-broken", .muse, .cannotRead),
            ("talk-down", .muse, .notRunning), ("talk-helper", .dot, .helperNotRunning), ("talk-permission", .muse, .noPermission),
            ("talk-menu-only", .duet, .menuOnly), ("talk-menu-needs-you", .duet, .menuNeedsYou),
            ("talk-not-connected", .muse, .notConnected),
            ("talk-gemini-choice", .gemini, .choiceCard), ("talk-gemini-warmup", .gemini, .needsWarmUp),
        ]
        for (name, agent, scenario) in pages {
            let stage = await Stage(scenario, on: agent)
            stage.model.route = .agent(agent.id)
            try await shoot(stage, name)
            await stage.end()
        }
    }

    /// One option up to eight, long ones, and words in the vendor's language.
    @MainActor
    func testChoices() async throws {
        for (name, question, labels) in VendorChoices.all {
            let backend = ScriptedBackend(.muse)
            backend.show(["Done. Saved in Documents, four to-dos in total."], cards: [VendorChoices.card(question, labels)])
            let stage = await Stage(backends: [backend])
            try await shoot(stage, "home-choice-" + name)
            stage.model.route = .agent(.muse)
            try await shoot(stage, "talk-choice-" + name)
            await stage.end()
        }
    }

    @MainActor
    func testStepsLeftToTheVendorAndSwitchesOfACall() async throws {
        for (name, body) in [("one", "Continue"), ("two", "Yes, go on\nNot yet"), ("nothing", "")] {
            let backend = ScriptedBackend(.gemini)
            backend.show(
                ["Shall I go on?"],
                cards: [ActionCard(id: "1", kind: .handOff, title: "", body: body, options: [], handOffFunction: .openVendor)])
            let stage = await Stage(backends: [backend])
            try await shoot(stage, "home-untitled-step-" + name)
            stage.model.route = .agent(.gemini)
            try await shoot(stage, "talk-untitled-step-" + name)
            await stage.end()
        }
        let backend = ScriptedBackend(.muse)
        func toggle(_ id: VendorFunctionID, _ title: String, _ isOn: Bool?) -> VendorFunction {
            VendorFunction(id: id, title: title, group: .call, control: .toggle(isOn: isOn), isVerified: false)
        }
        backend.show(
            ["Done."],
            functions: [
                toggle(.toggleMute, "Mute", false), toggle(.toggleSpeaker, "Speaker", true), toggle(.toggleCaptions, "Captions", nil),
            ],
            activity: .inCall(since: Date().addingTimeInterval(-73), muted: false))
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.muse)
        try await shoot(stage, "talk-call-switches")
        stage.click("Actions")
        try await shoot(stage, "functions-call-switches")
        await stage.end()
    }

    @MainActor
    func testStatesAfterAnAction() async throws {
        let sleeping = ScriptedBackend(.muse)
        sleeping.prepareOutcome = .failed(AgentFailure(.cannotGiveBack))
        sleeping.show(["Done. Saved in Documents, four to-dos in total."], gate: .locked(.asleep))
        let asleep = await Stage(backends: [sleeping])
        asleep.model.route = .agent(.muse)
        asleep.model.drafts[.muse] = "Remind me tomorrow morning"
        asleep.model.send(.muse)
        await asleep.wait("failed") { asleep.button("Send Anyway")?.isEnabled == true }
        try await shoot(asleep, "talk-wake-failed")
        await asleep.end()

        // Details still closed
        var stage = await Stage([(.dot, .quiet), (.muse, .approval)], speed: 20)
        try await shoot(stage, "home-expanding")
        await stage.end()

        // Second click for a lasting permission
        stage = await trio(.quiet, .approval)
        stage.skipClickDelay()
        stage.click("Always Allow…")
        try await shoot(stage, "home-always")
        await stage.end()

        // Sending
        stage = await Stage(.slowSend, on: .dot, speed: 1)
        stage.model.route = .agent(.dot)
        stage.model.drafts[.dot] = "Also send me the to-dos as a list"
        stage.model.send(.dot)
        await stage.settle()
        try await shoot(stage, "talk-sending")
        await stage.end()

        // Locked, queued, long draft
        stage = await Stage(.sendLocked, on: .dot, speed: 1)
        stage.model.route = .agent(.dot)
        stage.model.drafts[.dot] = "Also send me the to-dos as a list"
        stage.model.send(.dot)
        await stage.wait("locked") { if case .locked = stage.state(.dot).send { return true } else { return false } }
        try await shoot(stage, "talk-locked")
        stage.model.drafts[.dot] = "Leave out the third to-do for now"
        stage.model.send(.dot)
        await stage.wait("queued") { if case .queued = stage.state(.dot).send { return true } else { return false } }
        stage.model.drafts[.dot] =
            "Change the second to-do like this:\nStart with the conclusion, then the reasons, and end with the owner. This line is long and wraps to the next one."
        try await shoot(stage, "talk-queued")
        await stage.end()

        // The agent asks while a message waits
        stage = await Stage(.needsWarmUp, on: .dot)
        stage.model.route = .agent(.dot)
        stage.model.drafts[.dot] = "Leave out the third to-do for now"
        stage.model.send(.dot)
        await stage.wait("queued") { if case .queued = stage.state(.dot).send { return true } else { return false } }
        try await shoot(stage, "talk-queued-warmup")
        await stage.end()

        // The agent asks while a message waits
        let backend = ScriptedBackend(.dot)
        backend.show(["Done. Saved in Documents, four to-dos in total."], gate: .locked(.awaitingReply(since: Date())))
        stage = await Stage(backends: [backend])
        stage.model.route = .agent(.dot)
        stage.model.drafts[.dot] = "Leave out the third to-do for now"
        stage.model.send(.dot)
        await stage.wait("queued") { if case .queued = stage.state(.dot).send { return true } else { return false } }
        backend.show(["Done. Saved in Documents, four to-dos in total.", "Who owns the third to-do?"])
        await stage.wait("held") { if case .queued(_, .agentAskedMeanwhile) = stage.state(.dot).send { return true } else { return false } }
        XCTAssertEqual(backend.sent, [])
        try await shoot(stage, "talk-held")
        await stage.end()

        // Send with unknown result
        stage = await trio(.quiet, .uncertainSend)
        stage.model.drafts[.muse] = "Keep Thursday free as well"
        stage.model.send(.muse)
        await stage.wait("uncertain") { stage.state().send != .ready }
        await stage.settle()
        try await shoot(stage, "home-uncertain-send")
        stage.model.route = .agent(.muse)
        try await shoot(stage, "talk-uncertain-send")
        await stage.end()

        // Answered, then the same card again
        stage = await Stage(.repeatedApproval, on: .dot, speed: 1)
        stage.model.route = .agent(.dot)
        stage.skipClickDelay()
        stage.click("Allow Once")
        await stage.wait("answered") { stage.card?.tone == .done }
        try await shoot(stage, "talk-answered")
        await stage.fakes[.dot]!.play(.repeatedApproval)
        await stage.wait("looks answered") { stage.button("Treat as New") != nil }
        try await shoot(stage, "talk-again")
        await stage.end()

        // Preparing failed
        let failing = ScriptedBackend(.dot)
        failing.prepareOutcome = .failed(AgentFailure(.timedOut))
        failing.show(["Done. Saved in Documents, four to-dos in total."], gate: .locked(.needsWarmUp), link: .partial(.needsWarmUp))
        stage = await Stage(backends: [failing])
        await stage.wait("failed") { stage.state(.dot).preparation == .failed(AgentFailure(.timedOut)) }
        try await shoot(stage, "home-warmup-failed")
        stage.model.route = .agent(.dot)
        try await shoot(stage, "talk-warmup-failed")
        stage.model.drafts[.dot] = "Leave out the third to-do for now"
        stage.model.send(.dot)
        await stage.wait("queued") { stage.button("Edit")?.isEnabled == true }
        try await shoot(stage, "talk-queued-warmup-failed")
        stage.model.route = .home
        try await shoot(stage, "home-queued-warmup-failed")
        await stage.end()

        // Preparing now
        stage = await Stage(.needsWarmUp, on: .dot, speed: 3)
        stage.model.route = .agent(.dot)
        stage.click("Prepare Now")
        await stage.wait("running") { stage.model.keepsPanelOpen }
        try await shoot(stage, "talk-preparing")
        await stage.end()

        // Hanging up stays possible while mute runs
        stage = await Stage(.inCall, on: .dot, speed: 8)
        stage.model.route = .agent(.dot)
        stage.skipClickDelay()
        let mute = stage.button("Mute")!
        stage.click("Mute")
        await stage.wait("running") { stage.model.keepsPanelOpen }
        stage.model.press(mute, gesture: UserGesture())
        try await shoot(stage, "talk-call-busy")
        await stage.end()

        for agent in AgentIdentity.all {
            stage = await Stage(agent.id == .dot ? .inCall : agent.id == .duet ? .menuOnly : .quiet, on: agent)
            stage.model.route = .agent(agent.id)
            stage.click("Actions")
            stage.skipClickDelay()
            if agent.id == .muse {
                stage.click("Quit Muse")
            }
            try await shoot(stage, "functions-\(agent.id.rawValue)")
            await stage.end()
        }
    }

    /// Delivery, damaged history, a queue that waits for an unreadable reply, an approval without contents.
    @MainActor
    func testCoreStates() async throws {
        for (name, scenario) in [("pending", FakeDeliveryScenario.deliveryPending), ("unconfirmed-retry", .deliveryNotConfirmed)] {
            let stage = await Stage(backends: [FakeAgent(.dot, speed: 0), FakeAgent(.muse, delivery: scenario, speed: 0)])
            try await shoot(stage, "home-delivery-" + name)
            stage.model.route = .agent(.muse)
            try await shoot(stage, "talk-delivery-" + name)
            await stage.end()
        }

        var backend = ScriptedBackend(.muse)
        backend.show(
            ["Done. Saved in Documents, four to-dos in total."], mine: "Keep Thursday afternoon free as well", delivery: .notConfirmed)
        var stage = await Stage(backends: [backend])
        try await shoot(stage, "home-delivery-unconfirmed")
        stage.model.route = .agent(.muse)
        try await shoot(stage, "talk-delivery-unconfirmed")
        await stage.end()

        backend = ScriptedBackend(.dot)
        backend.show(
            ["Done. Saved in Documents, four to-dos in total."], gate: .locked(.awaitingReply(since: Date())),
            mine: "Start with the first to-do")
        stage = await Stage(backends: [backend])
        stage.model.route = .agent(.dot)
        stage.model.drafts[.dot] = "Leave out the third to-do for now"
        stage.model.send(.dot)
        await stage.wait("queued") { stage.button("Send Now") != nil }
        backend.show(["Done. Saved in Documents, four to-dos in total."], unread: .some, mine: "Start with the first to-do")
        await stage.wait("held") { stage.button("Send Anyway") != nil }
        try await shoot(stage, "talk-held-unreadable")
        await stage.end()

        backend = ScriptedBackend(.muse)
        backend.show(
            ["Done. Saved in Documents, four to-dos in total."],
            cards: [
                ActionCard(
                    id: "1", kind: .approval, title: "Manage files", body: "", details: .none,
                    options: [
                        CardOption(id: "0", label: "Allow", role: .approve),
                        CardOption(id: "1", label: "Always allow", role: .approveAlways),
                        CardOption(id: "2", label: "Deny", role: .deny),
                    ])
            ])
        stage = await Stage(backends: [backend])
        try await shoot(stage, "home-approval-blank")
        stage.model.route = .agent(.muse)
        try await shoot(stage, "talk-approval-blank")
        await stage.end()

        // Text that is being written while a reading fails, for a moment and for longer
        for (name, link) in [("partial", AgentLink.partial(.timedOut)), ("down", .unreadable(.notRunning))] {
            backend = ScriptedBackend(.muse)
            backend.show(["Done. Saved in Documents, four to-dos in total."])
            stage = await Stage(backends: [backend])
            stage.model.route = .agent(.muse)
            stage.model.drafts[.muse] = "Keep Thursday afternoon free as well"
            backend.show(["Done. Saved in Documents, four to-dos in total."], gate: .unavailable, link: link)
            await stage.wait("bad reading") { stage.state().link == link }
            try await shoot(stage, "talk-draft-" + name)
            await stage.end()
        }

        backend = ScriptedBackend(.dot)
        backend.show(
            ["Done. Saved in Documents, four to-dos in total."],
            cards: [
                ActionCard(
                    id: "1", kind: .approval, title: "", body: "Run “swift test” in the terminal?",
                    options: [
                        CardOption(id: "0", label: "Yes", role: .approve, isEnabled: false), CardOption(id: "1", label: "No", role: .deny),
                    ])
            ])
        stage = await Stage(backends: [backend])
        try await shoot(stage, "home-approval-unmatched")
        stage.model.route = .agent(.dot)
        try await shoot(stage, "talk-approval-unmatched")
        await stage.end()

        backend = ScriptedBackend(.dot)
        backend.show(
            ["Done. Saved in Documents, four to-dos in total."],
            cards: [
                ActionCard(
                    id: "1", kind: .choice, title: "", body: "Run swift test in the terminal?",
                    options: [
                        CardOption(id: "0", label: "Yes, run it", role: .choice, isEnabled: false),
                        CardOption(id: "1", label: "No", role: .choice),
                    ])
            ])
        stage = await Stage(backends: [backend])
        try await shoot(stage, "home-choice-unmatched")
        stage.model.route = .agent(.dot)
        try await shoot(stage, "talk-choice-unmatched")
        await stage.end()

        for isDamaged in [true, false] {
            stage = await Stage(backends: [FakeAgent(.dot, speed: 0), FakeAgent(.muse, speed: 0)]) { folder in
                guard isDamaged else { return try Data().write(to: folder) }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: folder.appendingPathComponent("muse.json"))
            }
            let name = isDamaged ? "damaged" : "unsaved"
            try await shoot(stage, "home-" + name)
            stage.model.route = .agent(.muse)
            try await shoot(stage, "talk-" + name)
            await stage.end()
        }
    }

    /// The Dot shows something unread that was not read here.
    @MainActor
    func testUnreadHint() async throws {
        let backend = ScriptedBackend(.dot)
        backend.show(["Done. Saved in Documents, four to-dos in total."])
        let stage = await Stage(backends: [backend])
        for _ in 0..<60 { stage.skipClickDelay() }
        backend.show(["Done. Saved in Documents, four to-dos in total."], unread: .some)
        await stage.settle()
        for _ in 0..<11 { stage.skipClickDelay() }
        await stage.wait("hint") { stage.model.home.rows[0].hasNews }
        try await shoot(stage, "home-unread-hint")
        stage.model.route = .agent(.dot)
        try await shoot(stage, "talk-unread-hint")
        await stage.end()
    }

    /// The offer to notify, below what waits. The question was there before the first look.
    @MainActor
    func testOffer() async throws {
        for (name, text) in [("home-offer", "Done. Saved in Documents, four to-dos in total."), ("home-offer-waiting", "Move it to 3 PM?")]
        {
            let backend = ScriptedBackend(.muse)
            backend.show([text])
            let stage = await Stage(backends: [backend])
            stage.model.notificationOffer = [.muse]
            try await shoot(stage, name)
            await stage.end()
        }
    }

    /// More than fits: the input field stays, cards scroll.
    @MainActor
    func testCrowdedPanel() async throws {
        func card(_ id: String, _ paths: [String]) -> ActionCard {
            ActionCard(
                id: id, kind: .approval, title: "Manage files", body: "Allow the assistant to move or rename a file?",
                details: .shown(paths.map { CardDetail(.path, $0) }),
                options: [
                    CardOption(id: "0", label: "Allow", role: .approve), CardOption(id: "1", label: "Always allow", role: .approveAlways),
                    CardOption(id: "2", label: "Deny", role: .deny),
                ], responseWindow: .muse)
        }
        let long = (1...9).map { "~/Documents/" + String(repeating: "A folder with a long name/", count: 4) + "draft-\($0).md" }
        let backend = ScriptedBackend(.muse)
        backend.show(
            ["Done. Saved in Documents, four to-dos in total."], cards: [card("1", long), card("2", ["~/Documents/a.md"]), card("3", long)])
        let stage = await Stage(backends: [backend])
        stage.model.drafts[.muse] = "This text has not been sent yet."
        try await shoot(stage, "home-crowded")
        stage.model.route = .agent(.muse)
        try await shoot(stage, "talk-crowded")
        // The focus brings the buttons of the long card into view.
        for dark in [false, true] {
            stage.model.setFocus(.input)
            let panel = OffscreenPanel(PanelView(model: stage.model), dark: dark)
            panel.fix(height: 340)
            await stage.settle(0.1)
            for _ in 0..<20 {
                stage.model.handle(.tab(backwards: false))
                if case .button(let id)? = stage.model.focus, id.hasSuffix("3/option.0") { break }
            }
            await stage.settle(0.2)
            try save(XCTUnwrap(panel.png(dark: dark)), "talk-crowded-focus" + (dark ? "-dark" : "-light"))
        }
        for (name, height) in [("talk-crowded-low", CGFloat(340))] {
            for dark in [false, true] {
                let panel = OffscreenPanel(PanelView(model: stage.model), dark: dark)
                panel.fix(height: height)
                await stage.settle(0.1)
                try save(XCTUnwrap(panel.png(dark: dark)), name + (dark ? "-dark" : "-light"))
            }
        }
        await stage.end()
    }

    /// States no scenario reaches by itself.
    @MainActor
    func testCardWithUnknownResult() async throws {
        var state = AgentState(identity: .muse)
        state.link = .readable
        state.capabilities = .all
        let card = ActionCard(
            id: "1", kind: .approval, title: "Manage files", body: "Allow the assistant to move or rename a file?",
            details: .shown([CardDetail(.path, "~/Documents/a.md")]),
            options: [CardOption(id: "0", label: "Allow", role: .approve)])
        let record = AnsweredCard(card: card, option: card.options[0], answeredAt: Date().addingTimeInterval(-40), isCertain: false)
        state.cards = [CardState(card: card, firstSeenAt: Date().addingTimeInterval(-50), progress: .uncertain(record))]
        let model = PanelModel(sessions: [])
        let shown = Presenter(now: Date()).card(state.cards[0], state, id: "x", isHome: true)
        XCTAssertEqual(shown.title, "Result of “Allow Once” unknown")
        XCTAssertEqual(shown.buttons.map(\.title), ["Open Muse", "Mark as Done"])
        for dark in [false, true] {
            let panel = OffscreenPanel(CardView(model: model, card: shown).padding(10).frame(width: 400), dark: dark)
            try save(XCTUnwrap(panel.png(dark: dark)), "card-uncertain" + (dark ? "-dark" : "-light"))
        }
    }

    @MainActor
    func testHighContrastAndSettings() async throws {
        let stage = await trio(.choiceCard, .approval, .waitingQuestion)
        for dark in [false, true] {
            var panel = OffscreenPanel(PanelView(model: stage.model), dark: dark, highContrast: true)
            try save(XCTUnwrap(panel.png(dark: dark)), "home-many-contrast" + (dark ? "-dark" : "-light"))
            var settings = AppSettings()
            settings.usesOwnDictation = true
            panel = OffscreenPanel(
                SettingsView(
                    settings: .constant(settings), clearHistory: { _ in },
                    shortcutProblem: "This shortcut can’t be used. Another app may be using it. Choose a different one."
                ).frame(height: 1100), dark: dark)
            await stage.settle()
            try save(XCTUnwrap(panel.png(dark: dark)), "settings" + (dark ? "-dark" : "-light"))
            // All four agents: as after the first start, and with one hidden and one silent.
            settings = AppSettings()
            for name in ["settings-four", "settings-four-mixed"] {
                XCTAssertEqual(AgentIdentity.all.count, 4)
                panel = OffscreenPanel(SettingsView(settings: .constant(settings), clearHistory: { _ in }).frame(height: 1100), dark: dark)
                await stage.settle()
                try save(XCTUnwrap(panel.png(dark: dark)), name + (dark ? "-dark" : "-light"))
                settings.hiddenAgents = [AgentID.duet.rawValue]
                settings.notifies[AgentID.gemini.rawValue] = false
            }
        }
        await stage.end()
    }

    @MainActor
    func testFormattedMessage() throws {
        let sample = """
            ## Release check

            Open the [install guide](https://example.com/docs), run `swift build`, or sign in at [bank.example](https://evil.example/login).

            1 Main St
            **City**

            1. Check state
               - Nested point with a longer line that has to wrap in the narrow panel
            2. Run it

               Second paragraph of step two.

            ```swift
            let veryLongLine = someFunction(argumentOne: 1, argumentTwo: "two", final: true)
            print("short")
            ```

            | Option | What it changes |
            |---|---|
            | Keep | Nothing is deleted and the old folder stays |
            | Clean up | Deletes the old folder but keeps the backup copy on the disk |

            | Name | State | Owner | Comment |
            |---|---|---|---|
            | Build | Ready | Robin | A longer comment that has to wrap somewhere in its cell |
            | https://example.com/a/very/long/path/without/spaces | Failed |  | x |

            > Quoted words
            > on two lines
            """
        let layout = try XCTUnwrap(MessageLayout.markdown(sample))
        for dark in [false, true] {
            let view = MessageBodyView(text: sample, layout: layout).foregroundStyle(Style.ink).padding(16).frame(width: 356).background(
                Style.panel)
            let panel = OffscreenPanel(view, dark: dark)
            XCTAssertEqual(panel.host.fittingSize.width, 356, accuracy: 1)
            try save(XCTUnwrap(panel.png(dark: dark)), "message-formatted" + (dark ? "-dark" : "-light"))
        }
    }
}

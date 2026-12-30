import AgentCore
import XCTest
@testable import AgentUI

/// Muse asleep: said quietly, with one button that wakes it, and never as "delivered".
@MainActor
final class AsleepTests: XCTestCase {
    private var stage: Stage!
    private let backend = ScriptedBackend(.muse)
    private var talk: ConversationModel? { stage.model.conversation }
    private var row: RowModel? { stage.model.home.rows.first }

    private func open(_ delivery: VendorDelivery = .unknown, mine: String? = nil, gate: SendGate = .locked(.asleep)) async {
        backend.show(["OK."], gate: gate, mine: mine, delivery: delivery)
        stage = await Stage(backends: [backend])
        stage.model.route = .agent(.muse)
        await stage.wait("read") { !self.stage.state(.muse).items.isEmpty }
    }
    override func tearDown() async throws { await stage?.end() }
    private func queue() async {
        stage.model.drafts[.muse] = "Remind me tomorrow"
        stage.model.send(.muse)
        await stage.wait("queued") { self.stage.button("Edit") != nil }
    }

    func testNothingWaits() async {
        await open()
        XCTAssertEqual(row?.status, "Idle")
        XCTAssertTrue(stage.model.home.banners.isEmpty)
        XCTAssertEqual(stage.model.home.count, 0)
        XCTAssertEqual(talk?.bottom.map(\.said), [["Muse is idle", "New messages are queued and sent after reconnecting."]])
        XCTAssertEqual(talk?.bottom.first?.isWarning, false)
        XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Reconnect"])
        XCTAssertEqual(talk?.input?.send.title, "Queue")
        XCTAssertEqual(stage.state(.muse).preparation, .none)
    }

    func testQueued() async {
        await open()
        await queue()
        await stage.wait("waiting") { self.stage.state(.muse).preparation == .waitingForQuietMoment }
        XCTAssertEqual(row?.status, "1 message queued")
        XCTAssertEqual(talk?.bottom.map(\.said), [["Sends once Muse reconnects", "Remind me tomorrow"]])
        XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Reconnect", "Edit"])
        XCTAssertEqual(
            talk?.bottom.first?.hint.hasPrefix(
                "Reconnecting starts automatically after about 20 s without input while YourTurnBar’s panel is closed."), true)
        XCTAssertEqual(backend.sent, [])
    }

    func testFailedWakeSaysThatNothingWasSent() async {
        await open()
        await queue()
        backend.prepareOutcome = .failed(AgentFailure(.timedOut))
        stage.skipClickDelay()
        stage.click("Reconnect")
        await stage.wait("failed") { self.stage.state(.muse).preparation == .failed(AgentFailure(.timedOut)) }
        XCTAssertEqual(row?.status, "Reconnect failed, 1 message queued")
        XCTAssertEqual(
            talk?.bottom.map(\.said),
            [["Reconnect failed", "Remind me tomorrow", "Muse did not respond in time. The message was not sent."]])
        XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Reconnect", "Send Anyway", "Open Muse", "Edit"])
        XCTAssertEqual(
            talk?.bottom.first?.hint, "If sent now, the message may not be delivered until Muse reconnects. Only one message can be queued."
        )
        XCTAssertEqual(backend.sent, [])
        stage.skipClickDelay()
        stage.click("Send Anyway")
        await stage.wait("sent") { self.backend.sent == ["Remind me tomorrow"] }
        XCTAssertEqual(backend.permissions, [.evenIfAsleep])
    }

    /// Muse may have woken although the keyboard could not be given back. Only its own status says whether it did.
    func testKeyboardNotGivenBackDoesNotSayStillAsleep() async {
        await open()
        backend.prepareOutcome = .failed(AgentFailure(.cannotGiveBack))
        stage.skipClickDelay()
        stage.click("Reconnect")
        await stage.wait("said") { self.stage.model.notice == "Focus can’t be returned to the current app automatically." }
        XCTAssertEqual(talk?.bottom.map(\.said), [["Reconnect failed", "Focus can’t be returned to the current app automatically."]])
    }

    /// "Reconnect failed" must not stay beside a Muse that is connected.
    func testFailureIsTakenBackWhenMuseIsConnected() async {
        await open()
        backend.prepareOutcome = .failed(AgentFailure(.timedOut))
        let words = "Reconnect failed. Muse did not respond in time."
        func press() { stage.model.press(PanelButton(id: "x", title: "x", action: .prepare(.muse)), gesture: UserGesture()) }
        press()
        await stage.wait("said") { self.stage.model.notice == words }
        // On its way, or not readable: not known yet.
        backend.show(["OK."], gate: .locked(.wakingUp))
        await stage.wait("waking") { self.stage.state(.muse).isWakingUp }
        XCTAssertEqual(stage.model.notice, words)
        backend.show(link: .unreadable(.timedOut))
        await stage.wait("unreadable") { self.stage.state(.muse).link.problem != nil }
        XCTAssertEqual(stage.model.notice, words)
        backend.show(["OK."])
        await stage.wait("connected") {
            self.stage.model.agents.first?.link.problem == nil && self.stage.model.agents.first?.isAsleep == false
                && self.stage.model.agents.first?.isWakingUp == false
        }
        XCTAssertNil(stage.model.notice)

        // Another notice is not taken away with it.
        backend.show(["OK."], gate: .locked(.asleep))
        await stage.wait("asleep") { self.stage.model.agents.first?.isAsleep == true }
        press()
        await stage.wait("said again") { self.stage.model.notice == words }
        backend.performOutcome = .notDone(AgentFailure(.timedOut))
        let update = VendorFunction(id: .checkForUpdates, title: "Check for Updates…", group: .app, isVerified: true)
        stage.skipClickDelay()
        stage.model.press(PanelButton(id: "y", title: "y", action: .perform(.muse, update, value: nil)), gesture: UserGesture())
        await stage.wait("other") { self.stage.model.notice?.hasPrefix("Couldn’t complete") == true }
        backend.show(["OK."])
        await stage.wait("connected again") { self.stage.model.agents.first?.isAsleep == false }
        XCTAssertEqual(stage.model.notice?.hasPrefix("Couldn’t complete"), true)
    }

    func testHangingMessage() async {
        await open(.pending(since: Date()), mine: "Are you there?")
        XCTAssertEqual(row?.status, "1 message not delivered yet")
        XCTAssertEqual(talk?.messages.last?.delivery, "Not delivered yet")
        XCTAssertEqual(
            talk?.bottom.map(\.said),
            [
                [
                    "Previous message not delivered yet",
                    "Delivery continues after reconnecting. YourTurnBar won’t resend it.",
                ]
            ])
        XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Reconnect"])
        // With another one behind it there is still only one button.
        await queue()
        XCTAssertEqual(talk?.bottom.flatMap(\.buttons).filter { $0.title == "Reconnect" }.count, 1)
        XCTAssertEqual(talk?.bottom.count, 2)
        backend.show(["OK."], gate: .locked(.asleep), mine: "Are you there?")
        await stage.wait("mark gone") { self.talk?.messages.last?.delivery == "" }
    }

    /// The connection can hang before Muse says that it is idle.
    func testHangingWithoutTheStatus() async {
        await open(.pending(since: Date().addingTimeInterval(-3)), mine: "Are you there?", gate: .open)
        XCTAssertEqual(talk?.messages.last?.delivery, "Delivering…")
        XCTAssertEqual(talk?.bottom.count, 0)
        backend.show(["OK."], mine: "Are you there?", delivery: .pending(since: Date().addingTimeInterval(-30)))
        await stage.wait("hanging") { self.talk?.messages.last?.delivery == "Not delivered yet" }
        XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Reconnect"])
        XCTAssertEqual(talk?.input?.send.title, "Send")
    }

    func testWakingUp() async {
        await open(gate: .locked(.wakingUp))
        XCTAssertEqual(row?.status, "Reconnecting…")
        XCTAssertEqual(talk?.bottom.map(\.said), [["Reconnecting", "New messages are sent in a few seconds."]])
        XCTAssertEqual(talk?.bottom.first?.buttons, [])
        await queue()
        XCTAssertEqual(talk?.bottom.map(\.said), [["Reconnecting. Sends in a few seconds", "Remind me tomorrow"]])
        XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Edit"])
    }

    /// "In a few seconds" is only true for a while.
    func testNotConnectedAfterHalfAMinute() async {
        func pass(_ seconds: TimeInterval) { stage.model.now = { start.addingTimeInterval(seconds) } }
        let quick = ["Reconnecting", "New messages are sent in a few seconds."]
        let slow = ["Muse is not connecting", "This may be a network problem. New messages are queued and sent once connected."]
        await open(gate: .locked(.wakingUp))
        let start = Date()
        pass(29)
        await stage.settle(1.5)
        XCTAssertEqual(talk?.bottom.map(\.said), [quick])
        // Another look at the same header does not start it again.
        backend.show(["OK."], gate: .locked(.wakingUp))
        await stage.settle()
        pass(30.5)
        await stage.wait("not connected") { self.talk?.bottom.first?.isBusy == false }
        XCTAssertEqual(talk?.bottom.map(\.said), [slow])
        XCTAssertEqual(talk?.bottom.first?.isWarning, true)
        XCTAssertEqual(talk?.bottom.first?.isBusy, false)
        XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Open Muse"])
        // Connected in between: a new waking has its own time.
        backend.show(["OK."])
        await stage.wait("open") { self.talk?.bottom.isEmpty == true }
        backend.show(["OK."], gate: .locked(.wakingUp))
        await stage.wait("again") { self.stage.state(.muse).isWakingUp }
        XCTAssertEqual(talk?.bottom.map(\.said), [quick])
    }

    func testQueuedAndNotConnectedAfterHalfAMinute() async {
        await open(gate: .locked(.wakingUp))
        await queue()
        stage.model.now = { Date().addingTimeInterval(31) }
        await stage.wait("not connected") { self.talk?.bottom.first?.isBusy == false }
        XCTAssertEqual(
            talk?.bottom.map(\.said),
            [
                [
                    "Sends once Muse connects", "Remind me tomorrow",
                    "Muse is not connecting. This may be a network problem.",
                ]
            ])
        XCTAssertEqual(talk?.bottom.first?.isWarning, true)
        XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Open Muse", "Edit"])
        XCTAssertEqual(backend.sent, [])
    }

    /// The button appears where another one was just before.
    func testSendAnywayNeedsASettledLayout() async {
        await open()
        await queue()
        backend.prepareOutcome = .failed(AgentFailure(.timedOut))
        // The clock stands still.
        let time = Date().addingTimeInterval(1)
        stage.model.now = { time }
        stage.click("Reconnect")
        await stage.wait("failed") { self.stage.button("Send Anyway") != nil }
        XCTAssertFalse(stage.model.acceptsCardClicks)
        stage.click("Send Anyway")
        XCTAssertEqual(stage.model.notice, "The panel just changed. The click was ignored.")
        // The notice is no change of the page. The clock ticks once meanwhile.
        stage.model.now = { time.addingTimeInterval(0.5) }
        await stage.settle(1.2)
        XCTAssertEqual(backend.sent, [])
        XCTAssertFalse(stage.model.acceptsCardClicks)
        stage.model.now = { time.addingTimeInterval(0.7) }
        XCTAssertTrue(stage.model.acceptsCardClicks)
        stage.click("Send Anyway")
        await stage.wait("sent") { self.backend.sent == ["Remind me tomorrow"] }
    }

    /// Whatever moves a banner button by itself starts the 0.6 s, for every agent. Running times do not.
    func testBannersThatChangeByThemselves() async {
        for agent in AgentIdentity.all {
            await stage?.end()
            let backend = ScriptedBackend(agent)
            let mute = VendorFunction(id: .toggleMute, title: "Mute", group: .call, control: .toggle(isOn: false), isVerified: true)
            backend.show(["OK."], functions: [mute])
            stage = await Stage(backends: [backend])
            stage.model.route = .agent(agent.id)
            await stage.wait("read") { !self.stage.state(agent.id).items.isEmpty }
            var time = Date()
            stage.model.now = { time }
            func changes(_ what: String, _ expected: Bool = true, _ change: () -> Void) async {
                time.addTimeInterval(5)
                XCTAssertTrue(stage.model.acceptsCardClicks, "\(agent.name), before: \(what)")
                change()
                await stage.settle(1.2)
                XCTAssertEqual(stage.model.acceptsCardClicks, !expected, "\(agent.name): \(what)")
            }
            let start = time
            await changes("cold") { backend.show(["OK."], gate: .locked(.needsWarmUp), functions: [mute]) }
            await changes("asleep") { backend.show(["OK."], gate: .locked(.asleep), functions: [mute]) }
            await changes("waking") { backend.show(["OK."], gate: .locked(.wakingUp), functions: [mute]) }
            await changes("not connected") { time.addTimeInterval(40) }
            await changes("a dialog") { backend.show(["OK."], gate: .locked(.blocked(.dialog(title: "x"))), functions: [mute]) }
            await changes("a draft") { backend.show(["OK."], gate: .locked(.blocked(.foreignDraft)), functions: [mute]) }
            await changes("a call") { backend.show(["OK."], functions: [mute], activity: .inCall(since: start, muted: false)) }
            await changes("its clock", false) { time.addTimeInterval(7) }
            await changes("muted") { backend.show(["OK."], functions: [mute], activity: .inCall(since: start, muted: true)) }
            await changes("stuck") { backend.show(["OK."], functions: [mute], activity: .stuck(since: start)) }
        }
    }

    func testWhyItIsNotWokenByItself() async {
        for (reason, words) in [
            (PrepareWait.fullScreen, "Reconnecting starts after you leave full screen."),
            (
                .otherDesktop,
                "The Muse window is on another desktop, and automatic reconnecting would switch the screen. "
                    + "It starts after switching there, or after moving or closing that window."
            ),
            (.frontApp, "Focus can’t be returned to the current app automatically. Reconnecting starts after switching to another app."),
        ] {
            await stage?.end()
            backend.prepareOutcome = .waiting(reason, retryAfter: 60)
            await open()
            await queue()
            await stage.wait("reason") { self.stage.state(.muse).preparation == .waiting(reason) }
            XCTAssertEqual(talk?.bottom.first?.hint.hasPrefix(words), true, talk?.bottom.first?.hint ?? "")
            XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Reconnect", "Edit"])
        }
    }

    /// "Click Quit again" is no longer true once the text has gone out.
    func testQuitQuestionGoesWithTheText() async {
        await open()
        await queue()
        stage.model.route = .home
        stage.click("Quit YourTurnBar")
        XCTAssertEqual(stage.model.notice, "Unsent text for Muse will be lost. Click Quit again to quit.")
        backend.show(["OK."])
        await stage.wait("sent") { !self.stage.model.hasUnsentText }
        await stage.wait("notice gone") { self.stage.model.notice == nil }
        XCTAssertEqual(stage.quits, 0)
    }

    func testAwakeAgain() async {
        await open()
        await queue()
        backend.show(["OK."])
        await stage.wait("sent") { self.backend.sent == ["Remind me tomorrow"] }
        await stage.wait("no banner") { self.talk?.bottom.isEmpty == true }
        XCTAssertEqual(row?.status, "")
    }

    /// Awake again, but the message before is still on its way: say why this one waits, and leave a way on.
    func testQueuedBehindAHangingMessage() async {
        await open(.pending(since: Date()), mine: "Are you there?")
        await queue()
        backend.show(["OK."], mine: "Are you there?", delivery: .pending(since: Date()))
        await stage.wait("awake") { !self.stage.state(.muse).isAsleep }
        XCTAssertEqual(talk?.bottom.map(\.said), [["Sends after the previous message is delivered", "Remind me tomorrow"]])
        XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Send Anyway", "Edit"])
        XCTAssertEqual(backend.sent, [])
        stage.skipClickDelay()
        stage.click("Send Anyway")
        await stage.wait("sent") { self.backend.sent == ["Remind me tomorrow"] }
    }

    func testDraftInMuseHoldsTheQueue() async {
        await open()
        await queue()
        let reading = AgentReading(
            agent: .muse, capturedAt: Date(), nextReadingBy: Date().addingTimeInterval(3600), link: .readable,
            capabilities: .all, activity: .idle, sendGate: .locked(.blocked(.foreignDraft)), blockers: [.foreignDraft])
        backend.hub.publish(reading)
        await stage.wait("blocked") { self.stage.state(.muse).blockers == [.foreignDraft] }
        XCTAssertEqual(
            talk?.bottom.map(\.said),
            [
                [
                    "Not sent: Muse has unsent text", "Remind me tomorrow",
                    "That text was not written here and stays unchanged.",
                ]
            ])
        XCTAssertEqual(talk?.bottom.first?.buttons.map(\.title), ["Open Muse", "Edit"])
        // No button here sends it, so nothing is said about sending now.
        XCTAssertEqual(talk?.bottom.first?.hint, "Only one message can be queued.")
    }

    /// Muse came back, but text of the user is in its field. Nothing may say that it did not reconnect.
    func testDraftFoundWhileReconnectingIsNotAFailedConnection() async {
        await open()
        await queue()
        backend.prepareOutcome = .failed(AgentFailure(.foreignDraft))
        stage.skipClickDelay()
        stage.click("Reconnect")
        await stage.wait("said") { self.stage.model.notice == "Muse has unsent text that was not written here." }
        func show(_ blockers: [Blocker], mine: Date? = nil) {
            backend.hub.publish(
                AgentReading(
                    agent: .muse, capturedAt: Date(), nextReadingBy: Date().addingTimeInterval(3600), link: .readable,
                    capabilities: .all, activity: .idle,
                    messages: MessageWindow(
                        [ObservedMessage(text: "OK.", author: .agent)]
                            + (mine == nil ? [] : [ObservedMessage(text: "Are you there?", author: .user)])),
                    sendGate: blockers.first.map { .locked(.blocked($0)) } ?? .locked(.asleep), blockers: blockers,
                    delivery: mine.map { .pending(since: $0) } ?? .unknown))
        }
        func said() -> [String] {
            (talk?.bottom ?? []).flatMap(\.said) + (talk?.top ?? []).flatMap(\.said) + [
                row?.status ?? "", talk?.subtitle ?? "", stage.model.notice ?? "",
            ]
        }
        show([.foreignDraft])
        await stage.wait("blocked") { self.stage.model.agents.first?.blockers == [.foreignDraft] }
        XCTAssertEqual(row?.status, "1 message queued")
        XCTAssertEqual(talk?.bottom.first?.title, "Not sent: Muse has unsent text")
        XCTAssertEqual(said().filter { $0.lowercased().contains("failed") }, [])
        // The same while an earlier message hangs.
        show([.foreignDraft], mine: Date().addingTimeInterval(-60))
        await stage.wait("hanging") { self.stage.model.agents.first?.items.last?.text == "Are you there?" }
        XCTAssertEqual(said().filter { $0.lowercased().contains("failed") }, [])
        XCTAssertEqual(backend.sent, [])
        show([])
        await stage.wait("draft gone") { self.stage.model.agents.first?.blockers == [] }
        XCTAssertNil(stage.model.notice)
    }

    /// The strip that says it may be out of sight below a long item.
    func testHeaderSaysWhyNothingCanBeSentWhileAnItemIsOpen() async {
        await open()
        XCTAssertEqual(talk?.subtitle.hasPrefix("Updated"), true)
        let card = ActionCard(
            id: "a", kind: .approval, title: "Manage files", options: [CardOption(id: "0", label: "Allow", role: .approve)])
        backend.show(["OK."], cards: [card], gate: .locked(.asleep))
        await stage.wait("item") { self.talk?.cards.count == 1 }
        XCTAssertEqual(talk?.subtitle, "Idle")
        for (blocker, words) in [
            (Blocker.foreignDraft, "Blocked by unsent text in Muse"), (.dialog(title: "Settings"), "Blocked by a dialog"),
        ] {
            backend.hub.publish(
                AgentReading(
                    agent: .muse, capturedAt: Date(), nextReadingBy: Date().addingTimeInterval(3600), link: .readable, capabilities: .all,
                    activity: .idle, cards: [card], sendGate: .locked(.blocked(blocker)), blockers: [blocker]))
            await stage.wait(words) { self.talk?.subtitle == words }
        }
        backend.show(["OK."], cards: [card])
        await stage.wait("free") { self.talk?.subtitle.hasPrefix("Updated") == true }
    }

    func testFailureWords() {
        XCTAssertTrue(Wording.waking.contains("about 0.5 s"))
        XCTAssertTrue(SettingsView.wakeText.contains("about 0.5 s"))
        XCTAssertEqual(Wording.failure(AgentFailure(.needsWarmUp), .muse), "Muse is idle.")
        XCTAssertEqual(Wording.failure(AgentFailure(.needsWarmUp), .dot), "Dot must be prepared first.")
    }
}

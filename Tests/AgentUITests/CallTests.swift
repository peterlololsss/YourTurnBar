import AgentCore
import XCTest
@testable import AgentUI

/// Hanging up while something else runs, and what mute and "Call Transcript" show afterwards.
@MainActor
final class CallTests: XCTestCase {
    private let flash = SideEffect(.flash, visibleSeconds: 0.1, keyboardFocusSeconds: 1.1)
    private let start = Date()

    private nonisolated func show(_ backend: ScriptedBackend, muted: Bool? = false, text: Bool? = false) {
        backend.show(
            ["OK."],
            functions: [
                VendorFunction(id: .endCall, title: "End Call", group: .call, sideEffect: flash, isVerified: true),
                VendorFunction(
                    id: .toggleMute, title: "Mute", group: .call, control: .toggle(isOn: muted), sideEffect: flash, isVerified: false),
                VendorFunction(
                    id: .toggleCallTranscript, title: "Call Transcript", group: .call, control: .toggle(isOn: text), sideEffect: flash,
                    isVerified: false),
                VendorFunction(id: .openVendor, title: "Open Dot in ChatGPT", group: .app, sideEffect: .opensWindow, isVerified: true),
            ], activity: .inCall(since: start, muted: muted))
    }

    private func call() async -> (ScriptedBackend, Stage) {
        let backend = ScriptedBackend(.dot)
        show(backend)
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.dot)
        stage.skipClickDelay()
        return (backend, stage)
    }

    func testHangingUpWhileMuteRuns() async {
        let (backend, stage) = await call()
        backend.delays = [.toggleMute: 0.3, .endCall: 1]
        backend.onPerform = { [unowned self] in if $0.id == .toggleMute { self.show(backend, muted: true) } }
        stage.click("Mute")
        await stage.wait("mute runs") { stage.model.keepsPanelOpen && stage.button("Mute")?.isEnabled == false }
        // The keyboard is away as well.
        stage.model.windowKeyChanged(false)
        XCTAssertNil(stage.model.notice)
        stage.click("End Call")
        await stage.wait("both sent") { backend.performed.map(\.id) == [.toggleMute, .endCall] }
        // Mute is done first. The other one still runs.
        await stage.wait("muted") { stage.button("Unmute") != nil }
        await stage.settle(0.2)
        XCTAssertEqual(stage.button("Unmute")?.isEnabled, false)
        XCTAssertTrue(stage.model.keepsPanelOpen)
        stage.model.windowKeyChanged(true)
        await stage.wait("over") { stage.button("Unmute")?.isEnabled == true }
        XCTAssertFalse(stage.model.keepsPanelOpen)
        await stage.end()
    }

    func testDoubleClickHangsUpOnce() async {
        let (backend, stage) = await call()
        backend.delay = 0.4
        stage.click("End Call")
        stage.click("End Call")
        XCTAssertEqual(stage.model.notice, "Ending call…")
        await stage.wait("runs") { stage.model.keepsPanelOpen }
        stage.click("End Call")
        await stage.wait("over") { !stage.model.keepsPanelOpen }
        XCTAssertEqual(backend.performed.map(\.id), [.endCall])
        // The call is still there, so the user may try again.
        stage.click("End Call")
        await stage.wait("again") { backend.performed.count == 2 }
        await stage.end()
    }

    /// The new text of the mute button moves nothing that matters to hanging up.
    func testHangingUpRightAfterMute() async {
        let (backend, stage) = await call()
        backend.onPerform = { [unowned self] in if $0.id == .toggleMute { self.show(backend, muted: true) } }
        stage.click("Mute")
        await stage.wait("muted") { stage.button("Unmute")?.isEnabled == true }
        XCTAssertFalse(stage.model.acceptsCardClicks)
        stage.click("End Call")
        await stage.wait("sent") { backend.performed.last?.id == .endCall }
        await stage.end()
    }

    func testHangingUpFromTheFunctionList() async {
        let (backend, stage) = await call()
        backend.delay = 0.4
        stage.click("Actions")
        stage.skipClickDelay()
        stage.click("Call Transcript")
        // A button is disabled as soon as the action is scheduled. Wait until the backend is actually running it.
        await stage.wait("transcript runs") {
            backend.performed.map(\.id) == [.toggleCallTranscript] && stage.button("Call Transcript")?.isEnabled == false
        }
        stage.click("End Call")
        await stage.wait("both sent") { backend.performed.map(\.id) == [.toggleCallTranscript, .endCall] }
        await stage.wait("over") { !stage.model.keepsPanelOpen }
        await stage.end()
    }

    func testLostPressIsAnnounced() async {
        let (backend, stage) = await call()
        backend.delay = 0.5
        let drawn = stage.button("Mute")!
        stage.click("Mute")
        // From a view that was drawn before, and from one that is up to date.
        stage.model.press(drawn, gesture: UserGesture())
        XCTAssertEqual(stage.model.notice, "The previous action is still running.")
        await stage.wait("runs") { stage.button("Mute")?.isEnabled == false }
        stage.model.press(stage.button("Mute")!, gesture: UserGesture())
        XCTAssertEqual(stage.model.notice, "The previous action is still running.")
        await stage.wait("over") { stage.button("Mute")?.isEnabled == true }
        XCTAssertEqual(backend.performed.count, 1)
        // Only for a moment.
        await stage.wait("gone") { stage.model.notice == nil }
        // A button that is off for another reason says why itself.
        var off = drawn
        off.isEnabled = false
        stage.model.press(off, gesture: UserGesture())
        XCTAssertNil(stage.model.notice)
        await stage.end()
    }

    func testTextsFollowTheState() async {
        let (backend, stage) = await call()
        backend.onPerform = { [unowned self] request in
            let isOn = request.value == "true"
            if request.id == .toggleMute { self.show(backend, muted: isOn) } else { self.show(backend, text: isOn) }
        }
        stage.click("Mute")
        await stage.wait("muted") { stage.button("Unmute")?.isEnabled == true }
        XCTAssertTrue(stage.model.conversation!.top[0].text.hasSuffix(" · Muted"))
        stage.skipClickDelay()
        stage.click("Unmute")
        await stage.wait("not muted") { stage.button("Mute")?.isEnabled == true }
        XCTAssertFalse(stage.model.conversation!.top[0].text.contains("Mute"))
        XCTAssertEqual(backend.performed.map(\.value), ["true", "false"])

        stage.click("Actions")
        func row(_ title: String) -> FunctionModel? { stage.model.conversation?.functions.flatMap(\.rows).first { $0.title == title } }
        XCTAssertEqual(row("Call Transcript")?.state, "Off")
        for (value, state) in [("true", "On"), ("false", "Off")] {
            stage.skipClickDelay()
            stage.click("Call Transcript")
            await stage.wait(state) { row("Call Transcript")?.state == state && stage.button("Call Transcript")?.isEnabled == true }
            XCTAssertEqual(backend.performed.last?.value, value)
        }

        // Not sure: no state is claimed, and the message names what was pressed.
        show(backend, muted: true)
        stage.click("Back to Conversation")
        await stage.wait("muted") { stage.button("Unmute")?.isEnabled == true }
        backend.performOutcome = .uncertain(AgentFailure(.timedOut))
        backend.onPerform = { [unowned self] _ in self.show(backend, muted: nil) }
        stage.skipClickDelay()
        stage.click("Unmute")
        await stage.wait("not sure") { stage.model.notice == "Result of “Unmute” unknown. YourTurnBar won’t try again." }
        await stage.wait("no claim") { stage.button("Mute")?.isEnabled == true }
        XCTAssertFalse(stage.model.conversation!.top[0].text.contains("Mute"))
        await stage.end()
    }

    func testSettingSaysWhatPreparingDoes() {
        for part in [
            "before messages can be sent", "can only be read that way", "about 20 s without input", "off screen", "0.6 s", "1–2 s",
            "about 7 s", "unread mark",
        ] {
            XCTAssertTrue(SettingsView.warmUpText.contains(part), part)
        }
        XCTAssertFalse(SettingsView.warmUpText.contains("about 2 s"))
    }

    /// The state is unknown before the first press. Afterwards the backend knows it, or the notice says that nobody does.
    func testSwitchOfUnknownStateSaysWhatBecameOfIt() async throws {
        func live(_ isOn: Bool?) -> VendorFunction {
            VendorFunction(
                id: .toggleLiveTranscription, title: "Live Transcription", group: .dictation, control: .toggle(isOn: isOn),
                sideEffect: .opensWindow, isVerified: true)
        }
        let open = ActionOutcome.uncertain(AgentFailure(.vendorWindowOnScreen, detail: "panel left open"))
        for (after, outcome, words) in [
            (true, open, "“Live Transcription” turned on. Dot’s panel stays open during dictation."),
            (false, .done, "“Live Transcription” turned off"),
            (nil, .done, "“Live Transcription” switched, state unknown"),
            (nil, open, "“Live Transcription” switched, state unknown. Dot’s panel stays open during dictation."),
        ] as [(Bool?, ActionOutcome, String)] {
            let backend = ScriptedBackend(.dot)
            backend.show(["Done."], functions: [live(nil)])
            backend.performOutcome = outcome
            backend.onPerform = { [weak backend] _ in backend?.show(["Done."], functions: [live(after)]) }
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(.dot)
            await stage.wait("read") { !stage.state(.dot).functions.isEmpty }
            stage.skipClickDelay()
            stage.model.press(PanelButton(id: "x", title: "x", action: .perform(.dot, live(nil), value: nil)), gesture: UserGesture())
            await stage.wait(words) { stage.model.notice == words }
            await stage.end()
        }
    }

    /// The action worked, only the window did not close. That is not "result unknown".
    func testWindowLeftOpenIsNotAnUnknownResult() async throws {
        let live = VendorFunction(
            id: .toggleLiveTranscription, title: "Live Transcription", group: .dictation, control: .toggle(isOn: false),
            sideEffect: .opensWindow, isVerified: false)
        XCTAssertEqual(Wording.sideEffect(of: live, .dot), "Opens Dot’s panel, which stays open during dictation")
        for (agent, function, value, words) in [
            (AgentIdentity.dot, live, "true", "“Live Transcription” turned on. Dot’s panel stays open during dictation."),
            (
                .dot, VendorFunction(id: .stopVendorDictation, title: "Stop Dot Dictation", group: .dictation, isVerified: true), nil,
                "“Stop Dot Dictation” completed. Dot’s panel is still open."
            ),
            (
                .muse, VendorFunction(id: .openVendor, title: "Start Muse", group: .app, isVerified: true), nil,
                "“Start Muse” completed. The Muse window is still open."
            ),
        ] as [(AgentIdentity, VendorFunction, String?, String)] {
            let backend = ScriptedBackend(agent)
            backend.show(["Done."], functions: [function])
            backend.performOutcome = .uncertain(AgentFailure(.vendorWindowOnScreen, detail: "panel left open"))
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(agent.id)
            await stage.wait("read") { !stage.state(agent.id).functions.isEmpty }
            stage.skipClickDelay()
            stage.model.press(PanelButton(id: "x", title: "x", action: .perform(agent.id, function, value: value)), gesture: UserGesture())
            await stage.wait("said") { stage.model.notice == words }
            await stage.end()
        }
    }
}

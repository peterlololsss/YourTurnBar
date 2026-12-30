import AgentCore
import AppKit
import AXKit

extension MuseAgent {
    static func functions(isRunning: Bool, activity: AgentActivity, dialog: Bool, isRecording: Bool, call: MuseHost.CallControls? = nil)
        -> [VendorFunction]
    {
        let open = VendorFunction(
            id: .openVendor, title: isRunning ? "Open Muse" : "Start Muse", group: .app,
            sideEffect: isRunning ? .opensWindow : SideEffect(.flash, visibleSeconds: 0.9, keyboardFocusSeconds: 0.9),
            isVerified: true)
        guard isRunning else { return [open] }
        var inCall = false
        var muted: Bool?
        if case .inCall(_, let state) = activity {
            inCall = true
            muted = state
        }
        func when(_ condition: Bool) -> FunctionAvailability { condition ? .available : .unavailable(.notNow) }
        return [
            VendorFunction(
                id: .startCall, title: "Start Call", group: .call, availability: when(!inCall && !isRecording),
                sideEffect: .opensWindow, isVerified: true),
            VendorFunction(id: .endCall, title: "End Call", group: .call, availability: when(inCall), isVerified: true),
            VendorFunction(
                id: .toggleMute, title: "Mute", group: .call, control: .toggle(isOn: muted),
                availability: when(inCall && muted != nil), isVerified: false),
            VendorFunction(
                id: .toggleSpeaker, title: "Speaker", group: .call, control: .toggle(isOn: call?.isSpeakerOn),
                availability: when(inCall && call?.isSpeakerOn != nil), isVerified: false),
            VendorFunction(
                id: .toggleCaptions, title: "Captions", group: .call, control: .toggle(isOn: call?.showsCaptions),
                availability: when(inCall && call?.showsCaptions != nil), isVerified: false),
            VendorFunction(
                id: .startVendorDictation, title: "Start Muse Dictation", group: .dictation,
                availability: when(!inCall && !isRecording), sideEffect: .opensWindow, isVerified: true),
            VendorFunction(
                id: .stopVendorDictation, title: "Stop Muse Dictation", group: .dictation,
                availability: when(!inCall && isRecording), isVerified: true),
            VendorFunction(id: .quickChat, title: "Open Quick Chat", group: .conversation, sideEffect: .opensWindow, isVerified: true),
            VendorFunction(
                id: .closeVendorDialog, title: "Close Dialog", group: .conversation, availability: when(dialog),
                sideEffect: SideEffect(.flash, visibleSeconds: 0.5, keyboardFocusSeconds: 0.5), isVerified: true),
            open,
            VendorFunction(id: .checkForUpdates, title: "Check for Updates…", group: .app, sideEffect: .opensWindow, isVerified: true),
            VendorFunction(
                id: .quitVendor, title: "Quit Muse", group: .app, sideEffect: SideEffect(.quitsVendor),
                needsSecondClick: true, isVerified: true),
        ]
    }

    /// Runs one function once. `page` is a fresh look at Muse's page.
    func run(_ request: FunctionRequest, host: MuseHost?, look: () -> MusePage?) -> ActionOutcome {
        guard let host else {
            guard request.id == .openVendor else { return .notDone(AgentFailure(.notRunning)) }
            return launch()
        }
        switch request.id {
        case .openVendor:
            guard Processes.sendReopen(to: host.pid) else { return .notDone(AgentFailure(.vendorError, detail: "reopen")) }
            return host.wait(4) { host.isInFront } ? .done : .uncertain(AgentFailure(.timedOut))

        case .startCall:
            // Without a readable page nobody knows whether a call is running.
            guard let page = look() else { return .notDone(AgentFailure(.cannotRead)) }
            let call = host.callState()
            if case .unknown = call { return .notDone(AgentFailure(.cannotRead)) }
            guard call.isNone, !host.isRecording, page.endCall == nil else { return .notDone(AgentFailure(.audioInUse)) }
            return post(MuseHost.Shortcut.call) {
                host.wait(MuseHost.callWindowTime) { host.callState().controls != nil } || look()?.endCall != nil
            }

        case .endCall:
            guard let button = host.callState().controls?.end ?? look()?.endCall?.element else {
                return .notDone(AgentFailure(.controlNotFound))
            }
            let code = button.press()
            if host.wait(3, { host.callState().isNone }), let page = look(), page.endCall == nil { return .done }
            return Self.outcome(code)

        case .toggleMute:
            return toggle(request, host) { ($0.mute, $0.isMuted) }
        case .toggleSpeaker:
            return toggle(request, host) { ($0.speaker, $0.isSpeakerOn) }
        case .toggleCaptions:
            return toggle(request, host) { ($0.captions, $0.showsCaptions) }

        case .startVendorDictation, .stopVendorDictation:
            // One shortcut starts and stops, so the state decides whether it may be sent.
            let starts = request.id == .startVendorDictation
            let call = host.callState()
            if case .unknown = call { return .notDone(AgentFailure(.cannotRead)) }
            guard call.isNone else { return .notDone(AgentFailure(.audioInUse)) }
            guard host.isRecording != starts else { return .done }
            return post(MuseHost.Shortcut.dictation) { host.wait(2) { host.isRecording == starts } }

        case .quickChat:
            let before = Set(host.windowsOnScreen.map(\.number))
            return post(MuseHost.Shortcut.quickChat) {
                host.wait(2) { host.windowsOnScreen.contains { !before.contains($0.number) && $0.bounds.height > 300 } }
            }

        case .closeVendorDialog:
            guard let button = look()?.dialogClose?.element else { return .notDone(AgentFailure(.controlNotFound)) }
            let wasOnScreen = host.showsMainWindow
            let code = button.press()
            let isGone = { () -> Bool in look().map { $0.dialogTitle == nil } ?? false }
            if host.wait(0.6, step: 200_000, isGone) { return .done }
            // Muse removes the dialog only when it draws the page again.
            guard !wasOnScreen else { return Self.outcome(code) }
            let count = stops.value
            let (done, isFree) = host.flashWindow(until: isGone, isCancelled: { [stops] in stops.value != count })
            // If the user went to Muse in the meantime, the window is theirs.
            if done, isFree { _ = host.closeMainWindow() }
            return done ? .done : Self.outcome(code)

        case .checkForUpdates:
            // Its window looks like any other, so the code is the only sign.
            switch host.pressMenu(startingWith: "Check for") {
            case .success(let code): return code.isSuccess ? .done : Self.outcome(code)
            case .failure(let failure): return .notDone(failure)
            }

        case .quitVendor:
            guard request.confirmedTwice else { return .notDone(AgentFailure(.needsSecondClick)) }
            switch host.pressMenu(startingWith: "Quit") {
            case .success(let code): return host.wait(10, step: 100_000) { !Processes.isAlive(host.pid) } ? .done : Self.outcome(code)
            case .failure(let failure): return .notDone(failure)
            }

        default: return .notDone(AgentFailure(.notSupported))
        }
    }

    /// One press on a switch of the call window. Done once Muse itself shows the other state.
    private func toggle(_ request: FunctionRequest, _ host: MuseHost, _ find: (MuseHost.CallControls) -> (button: AXElement?, isOn: Bool?))
        -> ActionOutcome
    {
        // State and button from one look, so that they belong together.
        guard let controls = host.callState().controls, let button = find(controls).button else {
            return .notDone(AgentFailure(.controlNotFound))
        }
        return Self.toggle(from: find(controls).isOn, wanted: request.value, press: button.press) { isOn in
            host.wait(1.5) { host.callState().controls.flatMap { find($0).isOn } == isOn }
        }
    }
    static func toggle(from before: Bool?, wanted: String?, press: () -> AXCode, reaches: (Bool) -> Bool) -> ActionOutcome {
        guard let before else { return .notDone(AgentFailure(.controlNotFound)) }
        if let wanted, wanted == String(before) { return .done }
        let code = press()
        return reaches(!before) ? .done : outcome(code)
    }

    /// After a press whose effect was not seen.
    static func outcome(_ code: AXCode) -> ActionOutcome {
        code.wasNeverPressed
            ? .notDone(AgentFailure(.controlNotFound, detail: code.text))
            : .uncertain(AgentFailure(.timedOut, detail: code.text))
    }

    /// The shortcuts exist only while they are set inside Muse, but no effect in time does not prove
    /// that nothing happens: a call may start later.
    private func post(_ combo: KeyCombo, hasEffect: () -> Bool) -> ActionOutcome {
        Self.outcome(Keyboard.postGlobal(combo), hasEffect: hasEffect)
    }
    static func outcome(_ result: Keyboard.PostResult, hasEffect: () -> Bool) -> ActionOutcome {
        switch result {
        case .modifiersHeld: return .notDone(AgentFailure(.busy, detail: "modifier held"))
        case .failed: return .notDone(AgentFailure(.vendorError, detail: "key event"))
        case .modifierStuck:
            _ = hasEffect()
            return .uncertain(AgentFailure(.vendorError, detail: "modifier stuck"))
        case .posted: return hasEffect() ? .done : .uncertain(AgentFailure(.timedOut))
        }
    }

    /// Muse runs in all cases. Only a window that would not close is worth a word.
    static func outcome(_ end: MuseHost.LaunchRule.End) -> ActionOutcome {
        end == .stillOpen ? .uncertain(AgentFailure(.vendorWindowOnScreen, detail: "window still open")) : .done
    }

    private func launch() -> ActionOutcome {
        let id = AgentIdentity.muse.vendorBundleID
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            return .notDone(AgentFailure(.controlNotFound))
        }
        let back = MuseHost.FocusReturn(), since = ProcessInfo.processInfo.systemUptime, count = stops.value
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        let end = Date().addingTimeInterval(10)
        while Date() < end {
            if let pid = Processes.running(id).first {
                return Self.outcome(MuseHost(pid: pid).hideAfterStart(back: back, since: since) { [stops] in stops.value != count })
            }
            usleep(100_000)
        }
        return .uncertain(AgentFailure(.timedOut))
    }
}

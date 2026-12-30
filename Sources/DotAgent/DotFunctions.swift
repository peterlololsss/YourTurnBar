import AgentCore
import Foundation

/// The functions of the Dot's menu bar item.
enum DotFunctions {
    static let dotsPage = URL(string: "codex://dots")!
    static let shortcutPage = URL(string: "codex://settings/keyboard-shortcuts?category=dots")!

    struct Situation {
        var helperRuns = false
        /// Only the user may end that, in ChatGPT. Everything else opens the panel or needs its controls.
        var isPaused = false
        /// The controls answer while the panel is closed.
        var isWarm = false
        /// "Call <name>" can be missing. Then the panel opens once for it.
        var hasCallButton = true
        /// The same for "Dictate".
        var hasDictateButton = true
        /// An opening did not bring "Dictate" either: the Dot does not offer it now.
        var lacksDictation = false
        var inCall = false
        var dictates = false
        var isMuted: Bool?
        var showsCallText: Bool?
        var showsLiveText: Bool?
        var hasTip = false
        var showsFullTranscript: Bool?
    }

    static func list(_ now: Situation) -> [VendorFunction] {
        let open = VendorFunction(id: .openVendor, title: "Open Dot in ChatGPT", group: .app, sideEffect: .opensWindow, isVerified: true)
        guard now.helperRuns else {
            return [
                open,
                VendorFunction(
                    id: .restoreVendorIcon, title: "Restore Menu Bar Icon…", group: .app,
                    availability: .userFinishes, sideEffect: .opensWindow, isVerified: true),
            ]
        }
        if now.isPaused { return [open] }
        // Measured: 1 s, and 3.8 s when Escape was lost twice. Now the second try is the status item.
        let callFlash = SideEffect(.flash, visibleSeconds: 0.1, keyboardFocusSeconds: 2)
        let flash = SideEffect(.flash, visibleSeconds: 0.12, keyboardFocusSeconds: 0.8)
        let isBusy = now.inCall || now.dictates
        let whenWarm: FunctionAvailability = now.isWarm && !isBusy ? .available : .unavailable(.notNow)

        var list: [VendorFunction] = []
        if now.inCall {
            list += [
                VendorFunction(id: .endCall, title: "End Call", group: .call, sideEffect: callFlash, isVerified: true),
                VendorFunction(
                    id: .toggleMute, title: "Mute", group: .call, control: .toggle(isOn: now.isMuted),
                    sideEffect: callFlash, isVerified: true),
                VendorFunction(
                    id: .toggleCallTranscript, title: "Call Transcript", group: .call,
                    control: .toggle(isOn: now.showsCallText), sideEffect: callFlash, isVerified: true),
            ]
        } else {
            list.append(
                VendorFunction(
                    id: .startCall, title: "Start Call", group: .call, availability: whenWarm,
                    sideEffect: now.hasCallButton ? .none : flash, isVerified: true))
        }
        if now.dictates {
            list += [
                VendorFunction(
                    id: .stopVendorDictation, title: "Stop Dot Dictation", group: .dictation, sideEffect: flash, isVerified: true),
                // The panel stays open: closing it would end the dictation.
                VendorFunction(
                    id: .toggleLiveTranscription, title: "Live Transcription", group: .dictation,
                    control: .toggle(isOn: now.showsLiveText), sideEffect: .opensWindow, isVerified: true),
            ]
        } else {
            list.append(
                VendorFunction(
                    id: .startVendorDictation, title: "Start Dot Dictation", group: .dictation,
                    availability: now.lacksDictation ? .unavailable(.notNow) : whenWarm,
                    sideEffect: now.hasDictateButton ? .none : flash, isVerified: true))
        }
        list.append(
            VendorFunction(
                id: .attachFile, title: "Attach Files…", group: .conversation,
                availability: isBusy ? .unavailable(.notNow) : .userFinishes,
                sideEffect: .opensWindow, isVerified: true))
        list.append(
            VendorFunction(
                id: .appearance, title: "Panel Size", group: .settings,
                control: .choice(
                    current: now.showsFullTranscript.map { $0 ? "expanded" : "compact" },
                    values: ["compact", "expanded"]), isVerified: true))
        list.append(
            VendorFunction(
                id: .shortcutSettings, title: "Open Shortcut Settings", group: .settings, sideEffect: .opensWindow, isVerified: true))
        if now.hasTip {
            list.append(
                VendorFunction(id: .dismissShortcutTip, title: "Hide Shortcut Tip", group: .settings, sideEffect: flash, isVerified: true))
        }
        list += [
            open,
            VendorFunction(
                id: .removeVendorIcon, title: "Remove Menu Bar Icon…", group: .app, availability: .userFinishes,
                sideEffect: .opensWindow, needsSecondClick: true, isVerified: true),
        ]
        return list
    }
}

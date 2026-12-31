import AgentCore
import Foundation

/// Our own icon is not in the menu bar. The same words in the panel and in the settings.
public struct IconNotice: Hashable, Sendable {
    public let title: String
    public let text: String

    /// `isRegistered`: the shortcut works. Never name one that does not.
    public static func words(code: UInt32, modifiers: UInt32, isRegistered: Bool) -> IconNotice {
        let way =
            isRegistered
            ? "Open YourTurnBar with \(Shortcut.name(code: code, modifiers: modifiers))."
            : "Open YourTurnBar again from Finder to show the panel."
        return IconNotice(
            title: "No room for the YourTurnBar icon in the menu bar",
            text: way + " To make room, hide the Dot, Muse, or Gemini icon in System Settings › Menu Bar. "
                + "YourTurnBar still works with them. Keep the Duet icon.")
    }
}

/// All words that are not tied to one button. Pure functions, so every reason can be tested.
/// English on every Mac, so dates and lists do not follow the system's language.
/// Units stay "s", "min", "h", "d": a plural that comes and goes would count as a changed layout.
public enum Wording {
    static let locale = Locale(identifier: "en_US")

    /// "Dot", "Dot and Muse", "Dot, Muse, and Duet"
    public static func list(_ names: [String]) -> String { names.formatted(.list(type: .and).locale(locale)) }
    static func list(_ agents: [AgentIdentity]) -> String { list(agents.map(\.name)) }

    // MARK: Time

    static func ago(_ date: Date, now: Date, inSentence: Bool = false) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date).rounded()))
        switch seconds {
        case ..<5: return inSentence ? "just now" : "Just now"
        case ..<60: return "\(seconds) s ago"
        case ..<3600: return "\(seconds / 60) min ago"
        case ..<86_400: return "\(seconds / 3600) h ago"
        default: return "\(seconds / 86_400) d ago"
        }
    }

    static func date(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }

    static func time(of message: MessageModel) -> String {
        let time = date(message.seenAt)
        return message.isTimeKnown ? time : "Time unknown. First seen by YourTurnBar: \(time)"
    }

    /// Between two turns: without the day if that is today.
    static func pause(_ date: Date, now: Date) -> String {
        guard Calendar.current.isDate(date, inSameDayAs: now) else {
            return date.formatted(Date.FormatStyle(locale: locale).month(.abbreviated).day().hour().minute())
        }
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
    }

    /// Seconds stay visible for a while, because the limits we know are in seconds.
    static func duration(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded()))
        if seconds < 180 { return "\(seconds) s" }
        return seconds < 7200 ? "\(seconds / 60) min" : "\(seconds / 3600) h"
    }

    static func clock(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        let rest = String(format: "%02d", seconds % 60)
        guard seconds >= 3600 else { return "\(seconds / 60):\(rest)" }
        return "\(seconds / 3600):" + String(format: "%02d", seconds / 60 % 60) + ":" + rest
    }

    private static func seconds(_ value: TimeInterval) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    static func items(_ number: Int) -> String { number == 1 ? "1 item" : "\(number) items" }

    // MARK: Permission

    static let permissionRequired = "Permission required"

    /// The page in System Settings that holds the permission. macOS 27.3 gave it another name.
    static func permissionPage(_ system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        (system.majorVersion, system.minorVersion) >= (27, 3) ? "System & App Protection Override" : "Accessibility"
    }

    static func allow(_ system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        "Turn YourTurnBar on in System Settings under “\(permissionPage(system))”."
    }

    // MARK: Cannot read

    struct Problem: Equatable {
        var title: String
        var text: String
        var offersRetry: Bool
        var offersVendor: Bool
    }

    static func problem(_ reason: UnreadableReason, _ agent: AgentIdentity, conversationName: String? = nil) -> Problem {
        let name = agent.name, app = agent.vendorAppName
        switch reason {
        case .notRunning:
            return Problem(
                title: "Not running", text: "\(app) must be running to read and send messages.", offersRetry: false, offersVendor: true)
        case .helperNotRunning:
            // Usual after switching to an account without it, so it reads as a fact and not as a fault.
            return Problem(
                title: "Not detected",
                text: "\(name) is not running. The current \(app) account may not include \(name), or its menu bar icon was removed.",
                offersRetry: true, offersVendor: true)
        case .noPermission:
            return Problem(
                title: permissionRequired, text: "\(allow()) Reading then resumes automatically.",
                offersRetry: false, offersVendor: false)
        case .needsWarmUp:
            return Problem(title: "Preparation required", text: opening(agent), offersRetry: false, offersVendor: true)
        case .paused:
            // No retry: reading again changes nothing, and only the user decides whether it goes on.
            return Problem(
                title: "\(name) is paused",
                text: "Probably paused by the automatic review in \(app). Check the reason there before resuming.",
                offersRetry: false, offersVendor: true)
        case .menuUnavailable:
            return Problem(
                title: "Menu can’t be read",
                text: "The menu bar icon is probably off. Turn it on in System Settings › Menu Bar. No restart is needed.",
                offersRetry: true, offersVendor: true)
        case .duetChannelUnavailable:
            return Problem(
                title: "Duet conversation window not available",
                text: "Reconnect to reopen \(conversationName ?? "Everything") in Claude Duet. The window can stay in the background.",
                offersRetry: true, offersVendor: true)
        case .interfaceChanged(code: "duet-message-rows"):
            return Problem(
                title: "Some Duet messages can’t be read",
                text: "YourTurnBar shows the messages and details it could read. Some items are still incomplete.",
                offersRetry: true, offersVendor: true)
        case .interfaceChanged:
            return Problem(
                title: "Unsupported version of \(app)",
                text: "\(app) was probably updated. Reading resumes when YourTurnBar supports the new version.",
                offersRetry: true, offersVendor: true)
        case .timedOut:
            return Problem(
                title: "Reading timed out", text: "\(name) may be busy or not responding.", offersRetry: true, offersVendor: true)
        case .stale:
            return Problem(
                title: "No recent reading", text: "\(name) may be busy or not responding.", offersRetry: true, offersVendor: true)
        case .notConnected:
            return Problem(
                title: "Not connected", text: "YourTurnBar has no connection to \(name), so open items are unknown.",
                offersRetry: false, offersVendor: true)
        }
    }

    /// Why an agent must be prepared.
    static func opening(_ agent: AgentIdentity) -> String {
        agent.id == .gemini
            ? "The Agent page in Gemini must be opened first." : "\(agent.name)’s panel must be opened once after each start."
    }

    // MARK: Failures

    static let stillBusy = "The previous action is still running."
    static let changed = "The content just changed. Review it again."
    static let gone = "This item is no longer open."

    /// Whole sentences. They stand after a title or another sentence, never inside one.
    static func failure(_ failure: AgentFailure, _ agent: AgentIdentity) -> String {
        let name = agent.name, app = agent.vendorAppName
        switch failure.code {
        case .needsWarmUp:
            switch agent.id {
            case .muse: return "Muse is idle."
            case .gemini: return "The Agent page in Gemini is not open."
            default: return "\(name) must be prepared first."
            }
        case .busy: return agent.id == .gemini ? "Gemini is still replying." : stillBusy
        case .notRunning: return "\(app) is not running."
        case .noPermission: return "YourTurnBar has no permission. \(allow())"
        case .cannotRead: return "\(name) can’t be read now."
        case .notSupported: return "This is not supported here."
        case .userMustFinish: return "The last step must be completed in \(app)."
        case .vendorWindowOnScreen: return "The \(app) window is open."
        case .dialogOpen: return "A dialog in \(app) blocks input."
        case .foreignDraft: return "\(app) has unsent text that was not written here."
        case .stagedDraftUnverified: return "Send was not pressed. Check whether a draft was left in Duet."
        case .audioInUse: return "The microphone is in use."
        case .controlNotFound: return "The button was not found in \(app)."
        case .controlDisabled: return "The button in \(app) is disabled."
        case .ambiguousControl: return "\(app) shows two identical buttons, so none was pressed."
        case .textRejected: return "\(app) did not accept the text."
        case .cardGone: return gone
        case .cardChanged: return changed
        case .cardAnswered: return "This item was already answered."
        case .detailsHidden: return "The request doesn’t show what it allows."
        case .needsSecondClick: return "A second click is required."
        case .gestureExpired: return "Too much time passed. Click again."
        case .cannotGiveBack: return "Focus can’t be returned to the current app automatically."
        case .userIsActive: return "Stopped because the keyboard or mouse was in use."
        case .timedOut: return "\(app) did not respond in time."
        case .vendorError: return "\(app) reported an error."
        case .storage: return "History can’t be saved on this Mac."
        }
    }

    /// For answers and menu actions, where "busy" means our own action before and not a reply that goes on.
    static func actionFailure(_ failure: AgentFailure, _ agent: AgentIdentity) -> String {
        failure.code == .busy ? stillBusy : self.failure(failure, agent)
    }

    // MARK: Side effects

    /// What appears when the agent is opened for a moment. Dot shows its small panel and not the window of ChatGPT.
    static func surface(_ agent: AgentIdentity) -> String { agent.id == .dot ? "Dot’s panel" : agent.vendorAppName }

    static func sideEffect(of function: VendorFunction, _ agent: AgentIdentity) -> String {
        let name = agent.name, app = agent.vendorAppName
        switch function.availability {
        case .unavailable(.notConnected): return "Not connected"
        case .unavailable(.noKnownWay): return "Not supported"
        case .unavailable(.notNow): return notNow
        case .userFinishes where agent.id == .gemini && function.id == .vendorSettings:
            return "Opens \(app)’s settings, including the menu bar icon setting"
        case .userFinishes:
            return function.id == .attachFile ? "Opens \(name)’s panel to choose files" : "Opens \(app), where the last step is completed"
        case .available: break
        }
        switch function.id {
        case .removeVendorIcon: return "Stops \(name)’s helper. YourTurnBar can then no longer read \(name)."
        case .quitVendor: return quits(name)
        case .toggleLiveTranscription where function.sideEffect.kind == .opensWindow:
            return "Opens \(name)’s panel, which stays open during dictation"
        default: break
        }
        switch function.sideEffect.kind {
        // Never tried: saying nothing would look like "no effect".
        case .none: return function.isVerified ? "" : "Effect outside YourTurnBar unknown"
        case .flash: return flash(function.sideEffect, agent)
        case .opensWindow: return "Opens a \(app) window"
        case .quitsVendor: return quits(name)
        }
    }
    static let notNow = "Not available now"
    /// Added to a result that worked, when a window of the vendor could not be closed again.
    static func leftOpen(_ function: VendorFunctionID, _ agent: AgentIdentity) -> String {
        switch agent.id {
        case .dot where function == .toggleLiveTranscription: return "\(agent.name)’s panel stays open during dictation."
        case .dot: return "\(agent.name)’s panel is still open."
        default: return "The \(agent.vendorAppName) window is still open."
        }
    }
    private static func quits(_ name: String) -> String { "No messages from \(name) arrive until \(name) is started again." }

    /// Measured on 2026-12-25, for Gemini on 2026-12-28.
    static func preparing(_ agent: AgentIdentity) -> String {
        agent.id == .gemini
            ? "Preparing shows Gemini for about 0.4 s (1 s if minimized)."
            : "Preparing shows \(agent.name)’s panel for up to 0.6 s and takes keyboard focus for 1–2 s."
    }
    static func isPreparing(_ agent: AgentIdentity) -> String {
        agent.id == .gemini
            ? "Gemini appears briefly."
            : "Keyboard focus is taken for 1–2 s. Right after a start, preparing can take up to about 7 s."
    }
    static let sendingWhileBusy = "A message sent now may be lost."
    static let startsByItself = "Preparation starts automatically after about 20 s without input while YourTurnBar’s panel is closed."

    /// It is the active app for 0.4 to 0.5 s. Out of the Dock its window is on top 0.6 to 0.8 s before that (round 20).
    static let waking = "Reconnecting shows Muse for about 0.5 s (1 s if minimized) and takes keyboard focus for about 0.5 s."
    static let isWaking = "Reconnecting…"
    static let wakesByItself = "Reconnecting starts automatically after about 20 s without input while YourTurnBar’s panel is closed."

    /// Why it is not reconnected or prepared by itself, and how the user can change that.
    static func wait(_ reason: PrepareWait, _ agent: AgentIdentity) -> String {
        let app = agent.vendorAppName, isMuse = agent.id == .muse
        switch reason {
        case .fullScreen:
            return isMuse ? "Reconnecting starts after you leave full screen." : "Preparation starts after you leave full screen."
        case .unknownDraft:
            return isMuse
                ? "Muse may have unsent text, so reconnecting must be started manually."
                : "\(app) may have unsent text, so preparation must be started manually."
        case .otherDesktop:
            return
                "The \(app) window is on another desktop, and automatic \(isMuse ? "reconnecting" : "preparation") would switch the screen. "
                + "It starts after switching there, or after moving or closing that window."
        case .frontApp:
            return "Focus can’t be returned to the current app automatically. "
                + (isMuse ? "Reconnecting starts after switching to another app." : "Preparation starts after switching to another app.")
        }
    }

    static func flash(_ effect: SideEffect, _ agent: AgentIdentity) -> String {
        // "Its": with the name the line would be one word too long for the row. The page has the name at the top.
        let shown =
            "Shows " + (agent.id == .dot ? "its panel" : agent.vendorAppName)
            + (effect.visibleSeconds.map { " for about \(seconds($0)) s" } ?? " briefly")
        guard let away = effect.keyboardFocusSeconds else { return shown }
        return shown + ", takes keyboard focus for about \(seconds(away)) s"
    }

    static func group(_ group: FunctionGroup) -> String {
        switch group {
        case .call: return "Call"
        case .dictation: return "Dictation"
        case .conversation: return "Conversation"
        case .settings: return "Settings"
        case .app: return "App"
        }
    }

    static func choice(_ value: String) -> String {
        switch value {
        case "compact": return "Compact"
        case "expanded": return "Expanded"
        default: return value
        }
    }
}

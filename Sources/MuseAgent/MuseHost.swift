import AgentCore
import AppKit
import AXKit

/// Muse's own process: windows, app menu, call controls, microphone. No page content here.
struct MuseHost {
    let pid: pid_t
    private var app: AXElement { .application(pid, timeout: 2) }

    enum Shortcut {
        // Set inside Muse. If the user changed or removed them there, the keys reach the front app instead.
        static let call = KeyCombo(16, [.control, .option, .command])  // Y
        static let dictation = KeyCombo(34, [.control, .option, .command])  // I
        static let quickChat = KeyCombo(32, [.control, .option, .command])  // U
    }

    // MARK: State

    /// The call window came 0.2 s and once 2.7 s after the shortcut.
    static let callWindowTime: TimeInterval = 6

    var windowsOnScreen: [WindowInfo] { WindowServer.windows().filter { $0.owner == pid } }
    var showsMainWindow: Bool { windowsOnScreen.contains { $0.layer == 0 && $0.bounds.width >= 600 } }
    var isInFront: Bool { WindowServer.frontOwner() == pid }
    var isRecording: Bool { AudioUse.isRecording(pid) }

    struct CallControls {
        var end: AXElement?
        var mute: AXElement?
        var isMuted: Bool?
        var speaker: AXElement?
        /// false = muted.
        var isSpeakerOn: Bool?
        var captions: AXElement?
        var showsCaptions: Bool?
    }
    enum CallState {
        case none
        case call(CallControls)
        /// The windows did not answer. Not the same as "no call".
        case unknown
        var isNone: Bool { if case .none = self { return true } else { return false } }
        var controls: CallControls? { if case .call(let controls) = self { return controls } else { return nil } }
    }
    /// The small call window.
    func callState() -> CallState {
        guard windowsOnScreen.contains(where: { $0.bounds.width < 600 && $0.bounds.height > 60 }) else { return .none }
        // One read. A second one could fail and look like "no window".
        let (code, windows) = app.readElements("AXWindows")
        return Self.callState(
            !code.isSuccess
                ? nil
                : windows.map { window in
                    CallWindow(identifier: { window.read("AXIdentifier") }, capture: { AXNode.capture(window, maxNodes: 500, limit: 1) })
                })
    }

    struct CallWindow {
        var identifier: () -> (code: AXCode, value: AnyObject?)
        var capture: () -> AXCapture?
    }
    /// `windows`: nil if the list could not be read.
    /// `value`: AXValue of a switch. The copy of the tree keeps only texts.
    static func callState(_ windows: [CallWindow]?, value: (AXNode) -> AnyObject? = { $0.element?.read("AXValue").value }) -> CallState {
        guard let windows else { return .unknown }
        var isCertain = true
        for window in windows {
            let (code, id) = window.identifier()
            guard let id = id as? String else {
                // "No value" and "unsupported" are answers: this window has no identifier.
                if !code.isSuccess, ![-25212, -25205].contains(code.rawValue) { isCertain = false }
                continue
            }
            guard ["AmbientPanel", "VoiceCallPictureInPicture"].contains(id) else { continue }
            guard let capture = window.capture() else {
                isCertain = false
                continue
            }
            let nodes = capture.root.all
            let end = nodes.first { $0.identifier == "voice-call-end-control" || MuseRecognizer.endCallLabels.contains($0.label) }
            guard let end else {
                if !capture.isComplete { isCertain = false }
                continue
            }
            let mute = nodes.first { $0.identifier == "voice-call-microphone-control" }
            // Muse 20.1: the button of the speaker is named after what it will do, the captions are a switch.
            let speaker = nodes.first { $0.identifier == "voice-call-speaker-control" }
            let captions = nodes.first { $0.identifier == "voice-call-captions-control" }
            return .call(
                CallControls(
                    end: end.element, mute: mute?.element, isMuted: mute.map { $0.label != "Mute" },
                    speaker: speaker?.element, isSpeakerOn: speaker.flatMap { ["Mute speaker": true, "Unmute speaker": false][$0.label] },
                    captions: captions?.element, showsCaptions: captions.flatMap { isOn(value($0) ?? $0.text as NSString) }))
        }
        return isCertain ? .none : .unknown
    }

    /// nil if the value says nothing that we know.
    static func isOn(_ value: AnyObject?) -> Bool? {
        if let number = value as? NSNumber { return [0: false, 1: true][number.intValue] }
        return (value as? String).flatMap {
            ["0": false, "off": false, "false": false, "1": true, "on": true, "true": true][$0.lowercased()]
        }
    }

    // MARK: Windows

    /// Gives the keyboard back to the process that was in front before Muse. Never to an unknown one,
    /// and never to another instance of the same app.
    struct FocusReturn {
        /// Only the bundle id is compared. YourTurnBar never starts or activates Duet.
        private static let excluded: Set<String> = [AgentIdentity.muse.vendorBundleID, AgentIdentity.duet.vendorBundleID]
        let pid: pid_t?
        /// The app in front before Muse, also if it must not be activated by us. Only to compare.
        let before: pid_t?
        private let bundleID: String?
        private let launched: Date?

        /// `windowlessOver`: Muse. The active app is taken if it has no window on the screen, or if only Muse's lies on
        /// top, like the Finder after a click on the desktop.
        init(windowlessOver muse: pid_t? = nil) {
            let active = muse == nil ? nil : NSWorkspace.shared.frontmostApplication?.processIdentifier, top = WindowServer.frontOwner()
            if let muse { before = Self.before(top: top, active: active, muse: muse) } else { before = top }
            let app = (before ?? active).flatMap { NSRunningApplication(processIdentifier: $0) }
            let isAllowed = app?.bundleIdentifier.map { !Self.excluded.contains($0) } ?? false
            pid = isAllowed ? app?.processIdentifier : nil
            bundleID = app?.bundleIdentifier
            launched = app?.launchDate
        }

        /// Muse only if it has the keyboard. nil: an app without a window has it, or nobody.
        static func before(top: pid_t?, active: pid_t?, muse: pid_t) -> pid_t? {
            if let top, top != muse { return top }
            return active == muse ? muse : nil
        }

        /// The same process, not another one that got its number.
        private var app: NSRunningApplication? {
            guard let pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                app.bundleIdentifier == bundleID, app.launchDate == launched
            else { return nil }
            return app
        }
        var isAlive: Bool { app != nil }

        func run() {
            guard let app, let pid else { return }
            // Without a window on the screen `AXFrontmost` says success and does nothing (6 of 6), `activate` works
            // (12 of 12).
            guard before != nil else {
                app.activate()
                return
            }
            // `activate` alone may be refused, because YourTurnBar is not the active app.
            let element = AXElement.application(pid, timeout: 0.5)
            if !element.set("AXFrontmost", kCFBooleanTrue).isSuccess { app.activate() }
            // Otherwise Muse's window can stay on top of it. Nothing of the window is read.
            element.readElement("AXMainWindow").element?.raise()
        }
    }

    /// When the front has to be given back. Pure, so that it can be tested.
    struct FocusRule {
        enum Step { case wait, giveBack, stop }
        let start: TimeInterval
        let muse: pid_t
        let back: pid_t?
        private(set) var isStopped = false
        private var count = 0
        private var last: TimeInterval = 0
        /// The user went to Muse or to another app. Then Muse's window is theirs.
        private(set) var tookOver = false
        private let before: pid_t?
        private let limit: TimeInterval
        /// `before`: the app in front before Muse, if it is not `back`.
        init(start: TimeInterval, muse: pid_t, back: pid_t?, before: pid_t? = nil, limit: TimeInterval = 7) {
            (self.start, self.muse, self.back, self.before, self.limit) = (start, muse, back, before ?? back, limit)
        }

        /// `userSwitched`: the user clicked or held Command since the start.
        mutating func step(now: TimeInterval, front: pid_t?, isBackAlive: Bool, userSwitched: Bool, isCancelled: Bool) -> Step {
            // A third app in front was chosen by somebody else. Then nothing is given back any more.
            if userSwitched { tookOver = true }
            if let front, front != muse, front != before { tookOver = true }
            if back == nil || !isBackAlive || tookOver || isCancelled || now - start > limit { isStopped = true }
            if isStopped { return .stop }
            // Not before 450 ms: an earlier hand-back was answered by Muse taking the front again.
            guard now - start >= 0.45, now - last > 0.3, count < 4, front == muse else { return .wait }
            count += 1
            last = now
            return .giveBack
        }
    }

    /// After a start the user wants Muse to run, not to see it. Pure, so that it can be tested.
    struct LaunchRule {
        enum End { case closed, noWindow, left, stillOpen }
        enum Step: Equatable { case wait, close, end(End) }
        let start: TimeInterval
        private var firstSeen: TimeInterval?
        private var lastSeen: TimeInterval = 0
        private var lastClose: TimeInterval = 0
        init(start: TimeInterval) { self.start = start }

        /// `tookOver`: the user went to Muse or to another app. `.left`: then the window stays as it is.
        mutating func step(now: TimeInterval, showsWindow: Bool, tookOver: Bool, isCancelled: Bool) -> Step {
            if tookOver || isCancelled { return .end(.left) }
            guard showsWindow else {
                guard firstSeen != nil else { return now - start > 10 ? .end(.noWindow) : .wait }
                // Muse may show it once more while it starts.
                return now - lastSeen > 2 ? .end(.closed) : .wait
            }
            let first = firstSeen ?? now
            (firstSeen, lastSeen) = (first, now)
            if now - first > 8 { return .end(.stillOpen) }
            guard now - lastClose > 1 else { return .wait }
            lastClose = now
            return .close
        }
    }

    /// Closes the window that a start of Muse shows and gives the focus back. `back` and `since` are
    /// from before the start. Blocks until the window has stayed away for 2 s.
    func hideAfterStart(back: FocusReturn, since: TimeInterval, isCancelled: @escaping @Sendable () -> Bool) -> LaunchRule.End {
        let start = ProcessInfo.processInfo.systemUptime
        var guardian = Guardian(
            rule: FocusRule(start: start, muse: pid, back: back.pid, before: back.before, limit: 20), back: back,
            since: since, isCancelled: isCancelled)
        var rule = LaunchRule(start: start)
        while true {
            guardian.tick()
            switch rule.step(
                now: ProcessInfo.processInfo.systemUptime, showsWindow: showsMainWindow, tookOver: guardian.rule.tookOver,
                isCancelled: isCancelled())
            {
            case .wait: usleep(10_000)
            case .close: _ = closeMainWindow()
            case .end(let end): return end
            }
        }
    }

    /// Shows Muse's window once and gives the front back. Returns when `isDone` holds and Muse is no
    /// longer in front, or after 4 s. A guard goes on until 7 s after the event.
    /// `isFree`: nobody else took over the focus in the meantime.
    func flashWindow(until isDone: () -> Bool, isCancelled: @escaping @Sendable () -> Bool) -> (done: Bool, isFree: Bool) {
        let back = FocusReturn()
        let start = ProcessInfo.processInfo.systemUptime
        guard Processes.sendReopen(to: pid) else { return (false, true) }
        var guardian = Guardian(
            rule: FocusRule(start: start, muse: pid, back: back.pid, before: back.before), back: back,
            since: start, isCancelled: isCancelled)
        var done = false
        while ProcessInfo.processInfo.systemUptime - start < 4 {
            guardian.tick()
            if !done, ProcessInfo.processInfo.systemUptime - start > 0.45 { done = isDone() }
            if done, guardian.rule.isStopped || !isInFront { break }
            if isCancelled() { break }
            usleep(10_000)
        }
        let isFree = !guardian.rule.tookOver && !isCancelled()
        if !guardian.rule.isStopped {
            Thread.detachNewThread { [guardian] in
                var guardian = guardian
                while guardian.tick() != .stop { usleep(20_000) }
            }
        }
        return (done, isFree)
    }

    private struct Guardian: @unchecked Sendable {
        var rule: FocusRule
        let back: FocusReturn
        /// A click after this is the user's own choice.
        let since: TimeInterval
        let isCancelled: @Sendable () -> Bool

        @discardableResult
        mutating func tick() -> FocusRule.Step {
            let now = ProcessInfo.processInfo.systemUptime
            let sinceClick = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
            let switched = sinceClick < now - since || Keyboard.heldModifiers().contains(.command)
            let step = rule.step(
                now: now, front: WindowServer.frontOwner(), isBackAlive: back.isAlive, userSwitched: switched, isCancelled: isCancelled())
            if step == .giveBack { back.run() }
            return step
        }
    }

    /// Takes the main window off the screen. The page goes on running.
    func closeMainWindow() -> Bool {
        let small = ["AmbientPanel", "VoiceCallPictureInPicture", "quick-chat-view"]
        func isMain(_ window: AXElement) -> Bool? {
            guard let subrole = window.answered("AXSubrole"), let id = window.answered("AXIdentifier") else { return nil }
            return subrole == "AXStandardWindow" && !small.contains(id) && (window.size?.width ?? 0) >= 600
        }
        // Only the search is repeated, never the press.
        var button: AXElement?
        for _ in 0..<3 {
            switch Lookup.first(in: app.readElements("AXWindows"), where: isMain) {
            case .found(let window):
                let answer = window.readElement("AXCloseButton")
                button = answer.element
                if button == nil, answer.code.isUnanswered { continue }
            case .missing: break
            case .unanswered: continue
            }
            break
        }
        guard let button else { return false }
        _ = button.press()
        return wait(1) { !showsMainWindow }
    }

    // MARK: App menu

    /// Presses one row of the menu "Muse". Other menus, the Apple menu included, are not read.
    /// A failure means that nothing was pressed.
    func pressMenu(startingWith title: String) -> Result<AXCode, AgentFailure> {
        func child(of parent: AXElement, where matches: (AXElement) -> Bool?) -> Result<AXElement, AgentFailure> {
            switch Lookup.first(in: parent.readElements("AXChildren"), where: matches) {
            case .found(let element): return .success(element)
            case .missing: return .failure(AgentFailure(.controlNotFound))
            case .unanswered: return .failure(AgentFailure(.cannotRead))
            }
        }
        let (code, bar) = app.readElement("AXMenuBar")
        guard let bar else { return .failure(AgentFailure(code.isUnanswered ? .cannotRead : .controlNotFound)) }
        return child(of: bar) { $0.answered("AXTitle").map { $0 == "Muse" } }
            .flatMap { child(of: $0) { _ in true } }
            .flatMap { child(of: $0) { $0.answered("AXTitle").map { $0.hasPrefix(title) } } }
            .flatMap { $0.isEnabled == false ? .failure(AgentFailure(.controlDisabled)) : .success($0.press()) }
    }

    // MARK: Waiting

    @discardableResult
    func wait(_ seconds: TimeInterval, step: useconds_t = 50_000, _ condition: () -> Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while true {
            if condition() { return true }
            if ProcessInfo.processInfo.systemUptime >= end { return false }
            usleep(step)
        }
    }
}

/// A number that any thread may read and raise.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() { lock.withLock { count += 1 } }
}

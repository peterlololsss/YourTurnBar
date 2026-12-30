import AgentCore
import AppKit
import AXKit

/// What speaks against bringing Gemini to the front. Pure, so that it can be tested.
struct GeminiRule {
    var pace = PollingPace.background
    /// Any window of Gemini, also the mini chat or its settings.
    var showsWindow = false
    var isOnOtherDesktop = false
    var isFullScreen = false
    var anyoneRecords = false
    var isAnythingHeld = false
    var idle: TimeInterval = 0
    static let quietTime: TimeInterval = 20

    /// Why it must not happen by itself now. nil = nobody is disturbed.
    var refusal: PrepareOutcome? {
        if pace == .resting { return .deferred(retryAfter: 60) }
        if isFullScreen { return .waiting(.fullScreen, retryAfter: 15) }
        if isOnOtherDesktop { return .waiting(.otherDesktop, retryAfter: 15) }
        let isFree = pace != .watching && !showsWindow && !anyoneRecords && !isAnythingHeld && idle >= Self.quietTime
        return isFree ? nil : .deferred(retryAfter: 15)
    }

    /// Hiding takes away every window of Gemini, so there must have been none.
    static func mayHide(showedWindow: Bool, wasOnOtherDesktop: Bool, isTakenOver: Bool) -> Bool {
        !showedWindow && !wasOnOtherDesktop && !isTakenOver
    }

    /// Whether a click there is meant for Gemini. `windows`: from front to back. Our panel floats above everything, and the
    /// second half of a double click on its button lands there. Windows of others above layer 0 can be invisible.
    static func landsInGemini(_ point: CGPoint, _ windows: [WindowInfo], gemini: pid_t, ours: pid_t) -> Bool {
        windows.first { $0.bounds.contains(point) && ($0.owner == gemini || $0.owner == ours || $0.layer == 0) }?.owner == gemini
    }
}

/// Clicks since a window of Gemini was brought up.
struct GeminiClicks {
    private var last: TimeInterval = 0
    private(set) var isTakenOver = false

    /// `click`: when the last one was, `shown`: since when there has been a window.
    mutating func note(_ click: TimeInterval, shown: TimeInterval?, landsInGemini: () -> Bool) {
        // The same click is measured a little differently each time.
        guard click > last + 0.005 else { return }
        last = click
        if let shown, click > shown, landsInGemini() { isTakenOver = true }
    }
}

extension GeminiAgent {
    func surroundings(_ host: GeminiHost) -> GeminiRule {
        GeminiRule(
            pace: pace, showsWindow: !host.windowsOnScreen.isEmpty, isOnOtherDesktop: host.isOnOtherDesktop,
            isFullScreen: Spaces.isAnyFullScreen(),
            anyoneRecords: AudioUse.users().contains { user in
                // macOS's own listener always runs.
                user.recordsInput && Processes.path(of: user.process)?.hasSuffix("/corespeechd") != true
            },
            isAnythingHeld: Self.isAnythingHeld, idle: Keyboard.idleSeconds())
    }

    /// Reads states, never which text was typed.
    private static var isAnythingHeld: Bool {
        if !Keyboard.heldModifiers().isEmpty { return true }
        if [CGMouseButton.left, .right, .center].contains(where: { CGEventSource.buttonState(.combinedSessionState, button: $0) }) {
            return true
        }
        // 57 is Caps Lock, which stays on.
        return (0..<128).contains { $0 != 57 && CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }
    }

    /// Opens the Agent page with Gemini's own menu command and takes the window away again. Needed when the page has
    /// no elements: after a restart, or when the window was closed on another chat or lies in the Dock.
    func makeReady(_ cause: PrepareCause) -> PrepareOutcome {
        let isAutomatic = cause == .automatic
        if case .user(let gesture) = cause, !gesture.isFresh(at: Date()) { return .failed(AgentFailure(.gestureExpired)) }
        guard AXElement.isTrusted else { return .failed(AgentFailure(.noPermission)) }
        let hosts = processes.running(identity.vendorBundleID)
        guard let pid = hosts.first else { return .failed(AgentFailure(.notRunning)) }
        guard hosts.count == 1 else { return .failed(AgentFailure(.ambiguousControl)) }
        let host = GeminiHost(pid: pid)
        // Quiet or not, this one is only for the user to decide. The panel must not promise more.
        if isAutomatic, isDraftUnknown { return .waiting(.unknownDraft, retryAfter: 15) }
        // First, so that waiting for a quiet moment costs Gemini nothing.
        if isAutomatic, let refusal = surroundings(host).refusal { return refusal }

        switch read() {
        case .success: return .notNeeded
        case .failure(let miss):
            // What the user has written there may be lost with the page.
            if miss.draft == .some { return isAutomatic ? .deferred(retryAfter: 30) : .failed(AgentFailure(.foreignDraft)) }
            if isAutomatic, miss.draft == .unknown { return .waiting(.unknownDraft, retryAfter: 15) }
            // Not known to be needed.
            if isAutomatic, miss.reason != .needsWarmUp { return .deferred(retryAfter: 15) }
        }

        let item: AXElement
        switch host.menuRow(.agent) {
        case .success(let element): item = element
        case .failure(let failure): return .failed(failure)
        }
        let before = surroundings(host), count = stops.value, stops = stops
        // The last look before the press.
        if isAutomatic, let refusal = before.refusal { return refusal }
        if stops.value != count { return .failed(AgentFailure(.busy, detail: "stopped")) }

        var shown = Span(), front = Span()
        var clicks = GeminiClicks()
        // From the press on, not from the first window we saw: one look can take most of a second, and the
        // window and the click may both come within it.
        let pressed = ProcessInfo.processInfo.systemUptime
        func isTakenOver() -> Bool { host.isTakenOver(&clicks, shown: pressed) }
        func note() {
            let now = ProcessInfo.processInfo.systemUptime
            shown.note(!host.windowsOnScreen.isEmpty, now)
            front.note(host.isInFront, now)
        }
        let code = item.press()
        // Reading it from the window is also what makes its elements known.
        var isFound = false
        host.wait(3, step: 20_000) {
            note()
            // Every look counts: only the last click can be seen.
            _ = isTakenOver()
            if case .found = finder.find(host, limit: 0.2) { isFound = true }
            return isFound || code.wasNeverPressed || stops.value != count
        }

        if GeminiRule.mayHide(showedWindow: before.showsWindow, wasOnOtherDesktop: before.isOnOtherDesktop, isTakenOver: isTakenOver()) {
            func hide() -> Bool {
                host.hide(limit: 2) {
                    note()
                    return isTakenOver()
                }
            }
            var isGone = hide()
            // Another one may follow, as after a start.
            if isGone,
                host.wait(
                    1, step: 20_000,
                    {
                        note()
                        return !host.windowsOnScreen.isEmpty || isTakenOver()
                    }), !isTakenOver()
            {
                isGone = hide()
            }
            let isBack = host.wait(1, step: 20_000) {
                note()
                return !host.isInFront || isTakenOver()
            }
            note()
            if !isGone || !isBack { return .failed(AgentFailure(.cannotGiveBack, detail: isGone ? "still active" : "still shown")) }
        }
        guard isFound else {
            return .failed(
                code.wasNeverPressed ? AgentFailure(.controlNotFound, detail: code.text) : AgentFailure(.timedOut, detail: code.text))
        }
        // One of its windows was open before, so everything stays open: there was no flash.
        return .ready(
            before.showsWindow
                ? PrepareReport(visibleSeconds: 0, keyboardFocusSeconds: 0)
                : PrepareReport(visibleSeconds: shown.seconds, keyboardFocusSeconds: front.seconds))
    }

    /// From the first to the last time that something was seen.
    private struct Span {
        private(set) var first: TimeInterval?
        private(set) var seconds: TimeInterval = 0
        mutating func note(_ isThere: Bool, _ now: TimeInterval) {
            guard isThere else { return }
            first = first ?? now
            seconds = now - first!
        }
    }

    // MARK: Starting

    /// Gemini always shows its window when it starts and comes to the front. It is taken away as soon as it is there.
    func launch() -> ActionOutcome {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identity.vendorBundleID) else {
            return .notDone(AgentFailure(.controlNotFound))
        }
        let since = ProcessInfo.processInfo.systemUptime, count = stops.value
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        let end = since + 10
        var pid: pid_t?
        while pid == nil, ProcessInfo.processInfo.systemUptime < end {
            pid = Processes.running(identity.vendorBundleID).first
            if pid == nil { usleep(50_000) }
        }
        guard let pid else { return .uncertain(AgentFailure(.timedOut)) }
        let host = GeminiHost(pid: pid, timeout: 2)
        var shown: TimeInterval?, clicks = GeminiClicks()
        func isOver() -> Bool {
            if shown == nil, !host.windowsOnScreen.isEmpty { shown = ProcessInfo.processInfo.systemUptime }
            return stops.value != count || host.isTakenOver(&clicks, shown: shown)
        }
        // Nothing to take away: that is fine as well.
        guard host.wait(10, step: 10_000, { host.showsMainWindow || isOver() }), !isOver() else { return .done }
        let isGone = host.hide(limit: 8, isStopped: isOver)
        // Another one may follow while it starts.
        if isGone, host.wait(1, { !host.windowsOnScreen.isEmpty || isOver() }), !isOver() { _ = host.hide(limit: 4, isStopped: isOver) }
        return isOver() || host.windowsOnScreen.isEmpty
            ? .done : .uncertain(AgentFailure(.vendorWindowOnScreen, detail: "window still open"))
    }
}

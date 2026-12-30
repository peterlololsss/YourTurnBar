import AppKit
import AXKit
import Foundation

/// A shown window of the helper: its panel or its reply pop-up.
struct DotWindow: Equatable, Sendable {
    var number: CGWindowID
    var isOnDisplay: Bool
}

struct DotAudio: Equatable, Sendable {
    /// The Dot's own dictation.
    var helperRecords = false
    /// A process inside ChatGPT.app other than the helper records. During a call it is a second process with a name of its own.
    var chatGPTRecords = false
    /// Any app records. The system's own listener (corespeechd) does not count.
    var anyoneRecords = false
}

/// What to do while the panel is open for a moment.
struct DotFlash {
    /// Keep the window off every display. The first opening after a start is seen for a moment.
    var offScreen: Bool
    /// Button to press once in the open panel. nil = only wake the controls up.
    var button: String?
    /// The Dot is listening. Escape would end that. See `closeAfterDictation`.
    var keepsDictation = false
    /// Attach: the panel has to stay for the user.
    var staysOpen = false
    /// Waited for after the press, at most `effectLimit` seconds, before the panel closes.
    var hasEffect: () -> Bool = { true }
    var effectLimit: TimeInterval = 1
    /// The button that is there instead once the press has worked. If it is there before, nothing is pressed.
    var proof: String?
    /// The Dot is not ready: stay open until the input and Send are drawn, at most `contentLimit` seconds.
    /// A panel that closes earlier stays as it was, also when its window is an old one.
    var needsContent = false
    static let contentLimit: TimeInterval = 4
    /// An automatic opening ends when the user comes back. It does not begin beside a full screen, or before the
    /// user has been quiet for `quietTime`.
    var endsWithUser = false
    static let quietTime: TimeInterval = 20
    /// Gets the label as it was just before the opening. Asked without a scan first: false = something is or
    /// may be unread. Then the panel stays open until this is true for what can be read, at most
    /// `messageLimit` seconds more, and only until the user comes back.
    var isEnough: (DotScan?, String?) -> Bool = { _, _ in true }
    var messageLimit: TimeInterval = 3
}

struct DotFlashResult: Equatable {
    var opened = false
    /// Nothing was opened: it was automatic, and a display shows a full screen.
    var isHeldBack = false
    /// Nothing was opened: it was automatic, and the user has come back while the panel was looked for.
    var isUserBack = false
    var wasTried: Bool { !isHeldBack && !isUserBack }
    /// nil = the button was not found and nothing was pressed.
    var press: AXCode?
    /// `proof` was seen in the open panel.
    var isProven = false
    /// The status item just before the opening, which takes the unread mark away.
    var label: String?
    /// What was readable while the panel was open, if there was a message at all.
    var messages: DotScan?
    var closed = true
    var visibleSeconds: TimeInterval = 0
    var keyboardSeconds: TimeInterval = 0
}

/// Everything the driver does to the outside world. Tests replace it, so that no vendor app is touched.
protocol DotDriver: AnyObject {
    var uptime: TimeInterval { get }
    func pause(_ seconds: TimeInterval)
    func date() -> Date

    func isTrusted() -> Bool
    func hasPrivateAPI() -> Bool
    func isChatGPTRunning() -> Bool
    func helpers() -> [pid_t]
    func isAlive(_ pid: pid_t) -> Bool
    /// Seconds since the process was started. nil = not known.
    func age(_ pid: pid_t) -> TimeInterval?
    func shownWindows(_ pid: pid_t) -> [DotWindow]
    func holdsKeyboard(_ pid: pid_t) -> Bool?
    /// nil if the status item cannot be reached.
    func label(_ pid: pid_t) -> String?
    func audio(_ pid: pid_t) -> DotAudio
    func idleSeconds() -> TimeInterval
    /// Whether any display shows a full-screen Space.
    func isFullScreen() -> Bool

    func scan(_ pid: pid_t, full: Bool, limit: TimeInterval, isCancelled: @escaping () -> Bool) -> DotScan
    func text(of element: DotElement) -> String?
    func isEnabled(_ element: DotElement) -> Bool?
    func canPress(_ element: DotElement) -> Bool
    @discardableResult func write(_ text: String, to element: DotElement) -> AXCode
    func press(_ element: DotElement) -> AXCode

    func flash(_ pid: pid_t, _ plan: DotFlash) -> DotFlashResult
    /// Presses `plan.button` in a panel that is open already, and leaves it open.
    func pressInOpenPanel(_ pid: pid_t, _ plan: DotFlash) -> DotFlashResult
    /// Brings a panel that is open outside every display back and closes it. True if it is closed.
    /// `keepsDictation`: it stays open while the Dot listens, but where the user can see it.
    func recover(_ pid: pid_t, keepsDictation: Bool) -> Bool

    func open(_ url: URL) -> Bool
    func showsFullTranscript() -> Bool?
    func setShowsFullTranscript(_ on: Bool) -> Bool
}

extension DotDriver {
    func scan(_ pid: pid_t, full: Bool) -> DotScan { scan(pid, full: full, limit: 5) { false } }
    func recover(_ pid: pid_t) -> Bool { recover(pid, keepsDictation: false) }

    /// The only way to an opening. Finding the panel can take some seconds, so an automatic one looks once more,
    /// directly before `open`. False if nothing was opened.
    func begin(_ plan: DotFlash, _ result: inout DotFlashResult, _ open: () -> Bool) -> Bool {
        if plan.endsWithUser {
            result.isHeldBack = isFullScreen()
            // Comes last: the panel takes the keyboard.
            if !result.isHeldBack { result.isUserBack = idleSeconds() < DotFlash.quietTime }
        }
        return result.wasTried && open()
    }

    /// Reads the open panel. nil if there was no message, or nothing complete.
    func messages(_ pid: pid_t, full: Bool, openedAt: TimeInterval, limit: TimeInterval = 3, _ isEnough: (DotScan) -> Bool) -> DotScan? {
        let end = uptime + limit
        // Something was typed or moved after we had opened it.
        let isUserBack = { [self] in idleSeconds() < uptime - openedAt }
        var before: [String] = [], best: DotScan?
        while uptime < end, !isUserBack() {
            let scan = scan(pid, full: full, limit: end - uptime, isCancelled: isUserBack)
            let texts = DotPage(scan, pid: pid).rows
            // Twice the same: nothing is still being drawn.
            if scan.isComplete, !texts.isEmpty, texts == before {
                best = scan
                if isEnough(scan) { break }
            }
            before = scan.isComplete ? texts : []
            pause(0.05)
        }
        return best
    }

    /// Waits in the open panel until its controls are drawn.
    func wait(_ limit: TimeInterval, step: TimeInterval, _ isTrue: () -> Bool) -> Bool {
        let end = uptime + limit
        repeat {
            if isTrue() { return true }
            pause(step)
        } while uptime < end
        return isTrue()
    }
    func closePanel(_ isShown: () -> Bool, holdsKeyboard: () -> Bool?, escape: () -> Void, pressItem: () -> Bool) -> Bool {
        for attempt in 0..<5 {
            guard isShown() else { return true }
            // A paused Dot has no input, and its panel does not answer to Escape. The
            // status item closes it like it opened it, best with AXCancel. Escape takes 0.5 s, or it is lost.
            let usesItem = attempt > 0 && holdsKeyboard() == true
            // The first Escape may have worked late. The status item would open the panel again.
            if usesItem, !isShown() { return true }
            if !usesItem || !pressItem() { escape() }
            if wait(attempt < 1 ? 0.8 : 1, step: 0.02, { !isShown() }) {
                if attempt < 1 { return true }
                // It still can, in between.
                pause(0.4)
                if !isShown() { return true }
            }
            // A reply that arrived meanwhile shows its pop-up in the same window. That one has no keyboard.
            if holdsKeyboard() == false {
                pause(0.1)
                if holdsKeyboard() == false { return true }
            }
            pause(0.25)
        }
        return !isShown()
    }
    /// While the Dot listens nothing closes the panel and leaves the dictation alone: Escape
    /// and a press on the status item end it, and AXCancel is not offered. So the panel stays open then. During a call
    /// Escape ends nothing. After "Stop" the Dot still writes down what was said: `isWritten` says when it is through.
    /// True only if the panel was seen to be gone.
    /// `cancel`: AXCancel, false if it is not offered, as after a dictation. Then Escape does it, also
    /// when the Dot has lost the keyboard.
    func closeAfterDictation(_ isShown: () -> Bool, isListening: () -> Bool, isWritten: () -> Bool, cancel: () -> Bool, close: () -> Bool)
        -> Bool
    {
        guard isShown() else { return true }
        guard !isListening(), wait(3, step: 0.05, { !isShown() || isWritten() }) else { return false }
        if isShown(), cancel(), wait(2, step: 0.02, { !isShown() }) { return true }
        // `close` takes a window without the keyboard for a pop-up, which is not to be closed.
        return !isShown() || close() && !isShown()
    }
    func waitForContent(_ plan: DotFlash, openedAt: TimeInterval, _ isDrawn: () -> Bool) {
        guard plan.needsContent else { return pause(0.1) }
        let end = uptime + DotFlash.contentLimit
        while !isDrawn(), uptime < end, !plan.endsWithUser || idleSeconds() >= uptime - openedAt { pause(0.05) }
    }
}

/// The real one. Use it on one queue only.
final class LiveDotDriver: DotDriver {
    static let helperBundleID = "com.openai.sky.app"
    static let chatGPTBundleID = "com.openai.codex"
    private static let allIDs: UInt64 = 14_000
    /// Another one only for checks against a stand-in app of our own.
    private let helperBundleID: String

    init(helperBundleID: String = LiveDotDriver.helperBundleID) { self.helperBundleID = helperBundleID }

    private var item: (pid: pid_t, element: AXElement)?
    private var itemMissingUntil: TimeInterval = 0
    /// Since when the item of this process is being looked for.
    private var searched: (pid: pid_t, since: TimeInterval) = (0, 0)
    private var windows: (pid: pid_t, numbers: [CGWindowID], until: TimeInterval) = (0, [], 0)
    /// The highest id in the panel so far. New elements get the next ones: 398 after 5 hours, 594 on another day. With 14 000 tried every time
    /// that cost 0.2 s of the helper's work each. 0 = nothing was found yet.
    private var highestID: UInt64 = 0
    static func lastID(full: Bool, highest: UInt64) -> UInt64 { full || highest == 0 ? allIDs : min(allIDs, highest + 2000) }

    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }
    func date() -> Date { Date() }

    func isTrusted() -> Bool { AXElement.isTrusted }
    func hasPrivateAPI() -> Bool {
        !PrivateAPIStatus.missing.contains { $0.hasPrefix("_AXUIElementCreate") || $0 == "_AXUIElementGetWindow" }
    }
    func isChatGPTRunning() -> Bool { !Processes.running(Self.chatGPTBundleID).isEmpty }
    private var processes = Processes.Held()
    func helpers() -> [pid_t] { processes.running(helperBundleID) }
    func isAlive(_ pid: pid_t) -> Bool { Processes.isAlive(pid) }
    /// `NSRunningApplication.launchDate` is nil for the Dot's helper.
    func age(_ pid: pid_t) -> TimeInterval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return max(0, Date().timeIntervalSince1970 - TimeInterval(info.pbi_start_tvsec))
    }

    // MARK: Look

    private static func isPanel(_ window: WindowInfo) -> Bool {
        window.layer > 0 && window.layer < 100 && window.bounds.width > 300
    }

    func shownWindows(_ pid: pid_t) -> [DotWindow] {
        // The panel keeps its window and number while it is closed, and the pop-up uses the same one.
        // So the whole list is needed only now and then.
        if windows.pid != pid || windows.numbers.isEmpty || uptime >= windows.until {
            let mine = WindowServer.windows(onScreenOnly: false).filter { $0.owner == pid && $0.layer > 0 && $0.layer < 100 }
            windows = (pid, mine.map(\.number), uptime + 5)
        }
        return WindowServer.windows(windows.numbers)
            .filter { $0.owner == pid && $0.isOnScreen && Self.isPanel($0) }
            .map { DotWindow(number: $0.number, isOnDisplay: WindowServer.isOnADisplay($0)) }
    }

    func holdsKeyboard(_ pid: pid_t) -> Bool? { AXElement.application(pid, timeout: 0.5).holdsKeyboard }

    func label(_ pid: pid_t) -> String? {
        guard let element = statusItem(pid) else { return nil }
        let label = element.label
        if label.hasPrefix("Dot") { return label }
        item = nil
        return statusItem(pid)?.label
    }

    private func statusItem(_ pid: pid_t) -> AXElement? {
        if let item, item.pid == pid, item.element.role != nil { return item.element }
        item = nil
        // The search tries 600 ids, too much for every look.
        guard uptime >= itemMissingUntil else { return nil }
        let bar = AXElement.application(pid, timeout: 1).element("AXExtrasMenuBar")
        var found = bar?.children.first { $0.label.hasPrefix("Dot") }
        if found == nil {
            TokenScan.run(process: pid, presenter: 0, ids: 0..<600, elementTimeout: 0.3, limit: 2) { hit in
                guard hit.role == "AXMenuBarItem" || hit.role == "AXButton" else { return true }
                // A control inside the panel has a window. No answer does not mean that it has none.
                let window = hit.element.readWindowNumber()
                guard window.number == nil, !window.code.isUnanswered,
                    hit.element.label.hasPrefix("Dot")
                else { return true }
                found = hit.element
                return false
            }
        }
        if let found {
            item = (pid, found)
        } else {
            // It comes some seconds after the helper. Without it nobody knows whether something is unread.
            if searched.pid != pid { searched = (pid, uptime) }
            itemMissingUntil = uptime + (uptime - searched.since < 30 ? 1 : 10)
        }
        return found
    }

    func audio(_ pid: pid_t) -> DotAudio {
        var result = DotAudio()
        for user in AudioUse.users() where user.recordsInput {
            if user.process == pid {
                result.helperRecords = true
                result.anyoneRecords = true
                continue
            }
            let path = Processes.path(of: user.process) ?? ""
            if path.hasSuffix("/corespeechd") { continue }
            result.anyoneRecords = true
            if path.contains("/ChatGPT.app/") { result.chatGPTRecords = true }
        }
        return result
    }

    func isFullScreen() -> Bool { Spaces.isAnyFullScreen() }
    func idleSeconds() -> TimeInterval { Keyboard.heldModifiers().isEmpty ? Keyboard.idleSeconds() : 0 }

    // MARK: Scan

    func scan(_ pid: pid_t, full: Bool, limit: TimeInterval, isCancelled: @escaping () -> Bool) -> DotScan {
        let deadline = uptime + limit
        var elements: [DotElement] = []
        var seen = Set<UInt64>()
        var timeouts = 0
        var isComplete = true
        /// Hosting views that were asked for their messages, and named groups → their hosting view.
        var listed = Set<UInt64>(), parts: [UInt64: UInt64] = [:]
        var transcript: AXElement?

        /// A read without an answer is no "no".
        func note(_ code: AXCode) { if code.isUnanswered { isComplete = false } }
        /// Stricter: only a value will do, or the word that there is none (no value, no such attribute).
        func check(_ code: AXCode) {
            if !code.isSuccess, code.rawValue != -25212, code.rawValue != -25205 { isComplete = false }
        }
        func string(_ attribute: String, of element: AXElement) -> String? {
            let (code, value) = element.read(attribute)
            check(code)
            return value as? String
        }
        /// Fills in the hosting view and the named group around it. A message without its group would
        /// look like one of the user, and its buttons like nobody's.
        func locate(_ found: inout DotElement, _ element: AXElement) {
            var next = element.readElement(kAXParentAttribute)
            for _ in 0..<12 {
                check(next.code)
                guard let current = next.element else { return }
                let subrole = current.read(kAXSubroleAttribute)
                check(subrole.code)
                if subrole.value as? String == "AXHostingView" {
                    found.row = current.token?.element
                    if found.bubble != nil, let part = found.row, listed.insert(part).inserted { list(current, part) }
                    return
                }
                if found.bubble == nil {
                    let role = string(kAXRoleAttribute, of: current)
                    if role == nil { isComplete = false }
                    if role == "AXGroup" {
                        let name = string(kAXDescriptionAttribute, of: current) ?? ""
                        if !(name.isEmpty ? string(kAXTitleAttribute, of: current) ?? "" : name).isEmpty, let id = current.token?.element {
                            found.bubble = id
                            // Its edges and buttons are needed, and it has no window while the panel is closed.
                            add(current, id, 0)
                        }
                    }
                }
                next = current.readElement(kAXParentAttribute)
            }
        }
        /// Every message in this part, also one without anything in it yet: a request must not look
        /// complete while the group above it is empty.
        func list(_ view: AXElement, _ part: UInt64) {
            let below = view.readElements(kAXChildrenAttribute)
            check(below.code)
            for child in below.elements {
                guard let token = child.token, token.process == pid, string(kAXRoleAttribute, of: child) == "AXGroup" else { continue }
                parts[token.element] = part
                add(child, token.element, 0)
            }
        }
        /// The parts of the transcript in the order in which the Dot shows them: history, then the latest talk.
        func order(_ transcript: AXElement) -> [[UInt64]] {
            func below(_ element: AXElement) -> [AXElement] {
                let found = element.readElements(kAXChildrenAttribute)
                check(found.code)
                return found.elements
            }
            return below(transcript).filter { string(kAXSubroleAttribute, of: $0) == "AXSectionList" }.map { section in
                below(section).flatMap(below).filter { string(kAXSubroleAttribute, of: $0) == "AXHostingView" }.compactMap {
                    $0.token?.element
                }
            }
        }
        func add(_ element: AXElement, _ id: UInt64, _ depth: Int) {
            guard seen.insert(id).inserted else { return }
            guard uptime < deadline, !isCancelled() else {
                isComplete = false
                return
            }
            guard let copy = AXNode.capture(element, limit: min(1, deadline - uptime), prune: { _ in true }) else {
                // It answered a moment ago, so it has just been redrawn.
                isComplete = false
                return
            }
            if !copy.isComplete { isComplete = false }
            var found = DotElement(id: id, node: copy.root)
            switch found.node.role {
            case "AXTextArea":
                let settable = element.readSettable(kAXValueAttribute)
                // It could be the input or a message. Taking one for the other is worse than leaving it out.
                note(settable.code)
                guard !settable.code.isUnanswered else { return }
                found.isSettable = settable.isSettable
                if !found.isSettable { locate(&found, element) }
            case "AXList" where string(kAXSubroleAttribute, of: element) == "AXCollectionList":
                transcript = element
            case "AXButton", "AXStaticText":
                // Controls of the panel itself lose their size while it is closed. Rows keep it.
                if found.node.role == "AXStaticText" || found.node.size.width > 0 { locate(&found, element) }
            default: break
            }
            if found.node.size.height > 0 {
                let place = element.readPosition()
                note(place.code)
                found.top = place.position?.y
            }
            elements.append(found)
            guard depth < 15 else { return }
            let below = element.readElements(kAXChildrenAttribute)
            note(below.code)
            for child in below.elements {
                guard let token = child.token, token.process == pid else { continue }
                add(child, token.element, depth + 1)
            }
        }

        func visit(_ hit: TokenScan.Hit) -> Bool {
            let window = hit.element.readWindowNumber()
            note(window.code)
            if window.number != nil {
                add(hit.element, hit.id, 0)
                highestID = max(highestID, hit.id)
            } else if hit.role == "AXStaticText", hit.element.parent?.role == "AXButton" {
                // The sign of a chosen answer lies inside its button and has no window while the panel is closed.
                add(hit.element, hit.id, 15)
            }
            return true
        }
        // What is found on the way can move the end.
        var next: UInt64 = 0
        while case let end = Self.lastID(full: full, highest: highestID), next < end {
            let result = TokenScan.run(
                process: pid, presenter: 0, ids: next..<end, elementTimeout: 0.3, limit: deadline - uptime,
                isCancelled: { timeouts > 3 || isCancelled() }, onTimeout: { _ in timeouts += 1 }, visit: visit)
            guard result == .finished else {
                isComplete = false
                break
            }
            next = end
        }
        if timeouts > 0 { isComplete = false }
        for index in elements.indices { if let part = parts[elements[index].id] { elements[index].row = part } }
        let sections = transcript.map(order) ?? []
        return DotScan(elements: elements.sorted { $0.id < $1.id }, isComplete: isComplete, sections: sections)
    }

    // MARK: Touch

    func text(of element: DotElement) -> String? { element.node.element?.text }
    func isEnabled(_ element: DotElement) -> Bool? { element.node.element?.isEnabled }
    func canPress(_ element: DotElement) -> Bool { element.node.element?.actions.contains(kAXPressAction) ?? false }
    func write(_ text: String, to element: DotElement) -> AXCode {
        element.node.element?.setText(text) ?? AXCode(rawValue: -25201)
    }
    func press(_ element: DotElement) -> AXCode { element.node.element?.press() ?? AXCode(rawValue: -25201) }

    func open(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }

    private static let transcriptKey = "spotShowFullTranscript"
    func showsFullTranscript() -> Bool? {
        CFPreferencesAppSynchronize(Self.helperBundleID as CFString)
        return CFPreferencesCopyAppValue(Self.transcriptKey as CFString, Self.helperBundleID as CFString) as? Bool
    }
    func setShowsFullTranscript(_ on: Bool) -> Bool {
        CFPreferencesSetAppValue(Self.transcriptKey as CFString, on as CFBoolean, Self.helperBundleID as CFString)
        return CFPreferencesAppSynchronize(Self.helperBundleID as CFString)
    }

    // MARK: Panel

    /// The panel's window. Reachable through its controls also while it is closed.
    private func panelWindow(_ pid: pid_t) -> AXElement? {
        var window: AXElement?
        TokenScan.run(process: pid, presenter: 0, ids: 0..<900, elementTimeout: 0.3, limit: 3) { hit in
            guard hit.role == "AXTextArea" || hit.role == "AXGroup", hit.element.windowNumber != nil else { return true }
            window = hit.element.window
            return window == nil
        }
        return window
    }

    func flash(_ pid: pid_t, _ plan: DotFlash) -> DotFlashResult {
        let window = plan.offScreen ? panelWindow(pid) : nil
        let meter = DotPanelMeter(pid: pid, number: window?.windowNumber)
        var start = window?.position
        var result = flash(pid, plan, window, &start)
        // Also after a failure. Never leave it open where nobody can see it: it would hold the keyboard.
        // The handle from before the opening is dead by now, so get the window anew.
        // Nothing was moved if it was not tried. A panel that is open now is the user's.
        if start != nil, result.wasTried {
            let home = start.flatMap { $0.x > -3000 ? $0 : nil } ?? Self.homePosition
            for _ in 0..<5 {
                let current = panelWindow(pid)
                _ = current?.setPosition(home)
                pause(0.12)
                if let now = current?.position, now.x > -3000 { break }
            }
            // It opened after we had given up.
            if !result.opened, !shownWindows(pid).isEmpty, holdsKeyboard(pid) == true {
                result.closed = recover(pid, keepsDictation: plan.keepsDictation)
            }
        }
        (result.visibleSeconds, result.keyboardSeconds) = meter.stop()
        return result
    }

    private func flash(_ pid: pid_t, _ plan: DotFlash, _ window: AXElement?, _ start: inout CGPoint?) -> DotFlashResult {
        var result = DotFlashResult()
        itemMissingUntil = 0
        let item = statusItem(pid)
        result.label = label(pid)
        let openedAt = uptime

        var pusher: DotPanelPusher?
        let hasBegun = begin(plan, &result) {
            guard let window, let item else { return Processes.sendReopen(to: pid) }
            pusher = DotPanelPusher(window)
            _ = item.press()
            return true
        }
        guard hasBegun else { return result }
        func isShown() -> Bool {
            if let number = window?.windowNumber { return WindowServer.window(number)?.isOnScreen ?? false }
            return WindowServer.windows().contains { $0.owner == pid && Self.isPanel($0) }
        }
        result.opened = wait(pusher == nil ? 4 : 1.5, step: 0.004, isShown)
        // It may still be about to open. Do not leave it behind.
        if !result.opened { result.opened = wait(1, step: 0.02, isShown) }
        guard result.opened else {
            pusher?.stop()
            return result
        }

        let app = AXElement.application(pid, timeout: 1)
        // The first opening after a start: the window can be reached only now.
        if plan.offScreen, pusher == nil {
            var found: AXElement?
            _ = wait(0.3, step: 0.004) {
                found = app.windows.first { ($0.size?.width ?? 0) > 300 }
                return found != nil
            }
            if let found {
                start = found.position ?? Self.homePosition
                pusher = DotPanelPusher(found)
            }
        }
        if let button = plan.button {
            press(button, plan, app, &result)
        } else {
            // Walking the tree is what makes the controls answer later.
            waitForContent(plan, openedAt: openedAt) {
                let nodes = app.windows.compactMap { AXNode.capture($0, maxDepth: 45, limit: 1)?.root.all }.flatMap { $0 }
                return nodes.contains { $0.role == "AXTextArea" } && nodes.contains { $0.label == DotControl.send }
            }
        }

        let label = result.label
        if !plan.staysOpen, !plan.isEnough(nil, label) {
            result.messages = messages(pid, full: window == nil || plan.needsContent, openedAt: openedAt, limit: plan.messageLimit) {
                plan.isEnough($0, label)
            }
        }

        if plan.staysOpen {
            pusher?.stop()
            result.closed = result.press == nil ? close(pid, keepsDictation: plan.keepsDictation, isShown) : false
            return result
        }
        result.closed = close(pid, keepsDictation: plan.keepsDictation, isShown)
        pusher?.stop()
        return result
    }

    func pressInOpenPanel(_ pid: pid_t, _ plan: DotFlash) -> DotFlashResult {
        var result = DotFlashResult(opened: true, closed: false)
        if let button = plan.button { press(button, plan, AXElement.application(pid, timeout: 1), &result) }
        return result
    }

    /// Walks the open panel: a button that has just been drawn answers only after that.
    private func press(_ button: String, _ plan: DotFlash, _ app: AXElement, _ result: inout DotFlashResult) {
        let end = uptime + 2
        func isProven(until end: TimeInterval) -> Bool {
            plan.proof.map { proof in app.windows.contains { find(proof, in: $0, 0, until: end) != nil } } ?? false
        }
        while result.press == nil, !result.isProven, uptime < end {
            for window in app.windows {
                if let hit = find(button, in: window, 0, until: end) {
                    result.press = hit.press()
                    break
                }
            }
            if result.press == nil {
                result.isProven = isProven(until: end)
                pause(0.02)
            }
        }
        if result.press != nil {
            let end = uptime + plan.effectLimit
            _ = wait(plan.effectLimit, step: 0.02) {
                result.isProven = isProven(until: end)
                return result.isProven || plan.hasEffect()
            }
        }
    }

    /// Escape, checked after a full second: the closing animation takes about 0.65 s.
    private func close(_ pid: pid_t, keepsDictation: Bool, _ isShown: () -> Bool) -> Bool {
        func close() -> Bool {
            closePanel(
                isShown, holdsKeyboard: { self.holdsKeyboard(pid) }, escape: { Keyboard.postEscape(to: pid) },
                pressItem: { self.cancelItem(pid) || self.statusItem(pid)?.press().isSuccess == true })
        }
        guard keepsDictation else { return close() }
        let app = AXElement.application(pid, timeout: 1)
        return closeAfterDictation(
            isShown, isListening: { self.audio(pid).helperRecords },
            isWritten: {
                let end = self.uptime + 1
                return app.windows.contains { self.find(DotControl.dictate, in: $0, 0, until: end) != nil }
            }, cancel: { self.cancelItem(pid) }, close: close)
    }

    /// AXCancel is there only if a press on the item has opened the panel, not a reopen event, and only on the element
    /// from the menu bar, not on the one found by its token. Unlike a press it never opens the panel.
    private func cancelItem(_ pid: pid_t) -> Bool {
        AXElement.application(pid, timeout: 1).element("AXExtrasMenuBar")?.children.first { $0.label.hasPrefix("Dot") }?.cancel() ?? false
    }

    func recover(_ pid: pid_t, keepsDictation: Bool) -> Bool {
        if let window = panelWindow(pid) ?? AXElement.application(pid, timeout: 1).windows.first {
            _ = window.setPosition(Self.homePosition)
        }
        return close(pid, keepsDictation: keepsDictation) { !self.shownWindows(pid).isEmpty }
    }

    private static var homePosition: CGPoint {
        CGPoint(x: CGDisplayBounds(CGMainDisplayID()).midX - 238, y: 0)
    }

    private func find(_ label: String, in element: AXElement, _ depth: Int, until end: TimeInterval) -> AXElement? {
        // Every call can take its full timeout when the helper does not answer.
        guard uptime < end else { return nil }
        let role = element.role
        if role == "AXButton" { return element.label == label && element.isEnabled != false ? element : nil }
        // The transcript is long and holds none of the panel's own buttons.
        guard depth < 40, role != "AXList" else { return nil }
        for child in element.children { if let hit = find(label, in: child, depth + 1, until: end) { return hit } }
        return nil
    }
}

// MARK: - Helpers for the flash

private final class DotStopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }
}

/// Moves the window off every display again and again, because the Dot puts it back when it opens or resizes.
private final class DotPanelPusher {
    private let flag = DotStopFlag()
    private let done = DispatchSemaphore(value: 0)

    init(_ window: AXElement) {
        let flag = flag, done = done
        Thread.detachNewThread {
            while !flag.isStopped {
                _ = window.setPosition(CGPoint(x: -6000, y: -6000))
                usleep(1000)
            }
            done.signal()
        }
    }

    /// Returns when the last move is through, so that a move back is not undone.
    func stop() {
        flag.stop()
        _ = done.wait(timeout: .now() + 2)
    }
    deinit { flag.stop() }
}

/// Measures how long the panel is on a display and how long the helper holds the keyboard.
private final class DotPanelMeter {
    private final class Sum: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: TimeInterval = 0
        func add(_ more: TimeInterval) { lock.withLock { seconds += more } }
        var value: TimeInterval { lock.withLock { seconds } }
    }
    private let flag = DotStopFlag()
    private let visible = Sum(), keyboard = Sum()

    init(pid: pid_t, number: CGWindowID?) {
        Self.sample(flag, visible, every: number == nil ? 10_000 : 2_000) {
            if let number { return WindowServer.window(number).map(WindowServer.isOnADisplay) ?? false }
            return WindowServer.windows().contains {
                $0.owner == pid && $0.layer > 0 && $0.layer < 100 && $0.bounds.width > 300 && WindowServer.isOnADisplay($0)
            }
        }
        let app = AXElement.application(pid, timeout: 0.5)
        Self.sample(flag, keyboard, every: 8_000) { app.holdsKeyboard == true }
    }

    private static func sample(_ flag: DotStopFlag, _ sum: Sum, every step: UInt32, _ isOn: @escaping () -> Bool) {
        Thread.detachNewThread {
            var last = ProcessInfo.processInfo.systemUptime
            while !flag.isStopped {
                let on = isOn()
                let now = ProcessInfo.processInfo.systemUptime
                if on { sum.add(now - last) }
                last = now
                usleep(step)
            }
        }
    }

    func stop() -> (visible: TimeInterval, keyboard: TimeInterval) {
        flag.stop()
        return (visible.value, keyboard.value)
    }
    deinit { flag.stop() }
}

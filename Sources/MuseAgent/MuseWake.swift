import AgentCore
import AppKit
import AXKit

/// After some minutes without use Muse closes its only connection. The page then says "… is idle", and what is
/// sent through Accessibility hangs on "Still sending". It connects again once it has been in front for a moment
/// and the system has had some input lately. After a long pause we give that input ourselves: one mouse-moved
/// where the pointer already is. No click, so nothing has to be aimed at.
/// Measured on macOS 27.3: 5 of 5 with 0.34 to 0.37 s in front: "is warming up"
/// after 0.25 to 0.5 s, an empty header 3 to 4.5 s after the front. Without input it stayed asleep (1 of 1), and
/// input alone did nothing (0 of 7). Then Muse stays awake for 10 to 11 min.

// MARK: When

/// What speaks against disturbing the user. Pure, so that it can be tested.
struct WakeRule {
    var pace = PollingPace.background
    var isMuseInFront = false
    /// Also true if it cannot be told.
    var isInCall = false
    var anyoneRecords = false
    var isAnythingHeld = false
    var idle: TimeInterval = 0
    var isFullScreen = false
    /// Muse's window is open on a desktop that is not shown.
    var isOnOtherDesktop = false
    /// False: the app in front could not be given back.
    var canGiveBack = true

    static let quietTime: TimeInterval = 20
    /// Between two looks at a reason that the user can end.
    static let lastingTime: TimeInterval = 15

    /// Seconds to wait before an automatic waking. nil = nobody is disturbed now.
    var wait: TimeInterval? {
        if pace == .resting || !canGiveBack { return 60 }
        if isFullScreen || isOnOtherDesktop { return Self.lastingTime }
        if pace == .watching || isMuseInFront || isInCall { return 15 }
        if anyoneRecords { return 30 }
        if isAnythingHeld { return 5 }
        return idle < Self.quietTime ? max(1, Self.quietTime - idle) : nil
    }
    /// Also counts when the user asked for it: spoken text would be lost.
    var obstacle: AgentFailure? {
        if isInCall || anyoneRecords { return AgentFailure(.audioInUse) }
        return canGiveBack ? nil : AgentFailure(.cannotGiveBack)
    }

    /// Asked every time before Muse is brought to the front. `sinceFlash`: the first time, before a second try.
    func refusal(isAutomatic: Bool, sinceFlash: TimeInterval?, keyIdle: TimeInterval) -> PrepareOutcome? {
        guard isAutomatic else {
            // Since then the user has gone on typing somewhere else.
            if let sinceFlash, keyIdle < sinceFlash { return .failed(AgentFailure(.userIsActive)) }
            return obstacle.map(PrepareOutcome.failed)
        }
        // First, because the user should read them, also while the panel is open.
        if pace != .resting {
            if isFullScreen { return .waiting(.fullScreen, retryAfter: Self.lastingTime) }
            if isOnOtherDesktop { return .waiting(.otherDesktop, retryAfter: Self.lastingTime) }
            if !canGiveBack { return .waiting(.frontApp, retryAfter: Self.lastingTime) }
        }
        return wait.map(PrepareOutcome.deferred)
    }
}

/// The tries in their order, and what may be said about the result.
enum MuseWake {
    enum Attempt: Equatable {
        /// The seconds that Muse was in front. Whether it wakes, only the header says.
        case done(TimeInterval)
        /// The user typed or clicked when Muse had been called to the front. It may wake all the same. The failure is what
        /// to say if it does not.
        case interrupted(TimeInterval, AgentFailure)
        /// The user is busy, and nothing was shown yet.
        case cutShort
        /// Nothing was shown yet.
        case waiting(PrepareWait)
        case failed(AgentFailure)
    }

    /// What the page asks for just before a try.
    enum Next {
        case flash
        /// It is waking already. The front would only be taken again for nothing.
        case wait
        /// Only words that nobody knows are left. They are not taken for asleep, as everywhere.
        case done
    }

    /// How long Muse stays in front. 0.34 to 0.37 s was enough 5 of 5 times.
    static let hold: TimeInterval = 0.35
    /// The second try, only for the button. The session asks again for an automatic one, after its own pauses.
    static let longerHold: TimeInterval = 0.5
    /// About 4 s are needed, and one more in which the header stays empty.
    static let limit: TimeInterval = 10

    /// `next`: one more look before every try, nil if the page could not be read. `mayTakeFront`: asked after it.
    /// `isAwake`: waits until Muse is awake for good.
    static func run(
        isAutomatic: Bool, mayTakeFront: () -> PrepareOutcome?, next: (_ hasFlashed: Bool) -> Next?, isAwake: () -> Bool,
        flash: (_ hold: TimeInterval) -> Attempt
    ) -> PrepareOutcome {
        var front: TimeInterval = 0, hasFlashed = false
        var report: PrepareReport { PrepareReport(visibleSeconds: front, keyboardFocusSeconds: front) }
        for hold in isAutomatic ? [Self.hold, nil] : [Self.hold, longerHold, nil] {
            switch next(hasFlashed) {
            case .flash?: break
            case .wait?: return isAwake() ? .ready(report) : .failed(AgentFailure(.timedOut, detail: "still warming up"))
            case .done?: return .ready(report)
            case nil: return .failed(AgentFailure(.cannotRead))
            }
            guard let hold else { break }
            if let refusal = mayTakeFront() { return refusal }
            switch flash(hold) {
            case .done(let seconds): (front, hasFlashed) = (front + seconds, true)
            case .interrupted(let seconds, let failure):
                front += seconds
                if isAwake() { return .ready(report) }
                // No second try beside a user who is busy. "It did not wake" only if the page says so now.
                return next(true) == .flash ? .failed(failure) : .notNeeded
            case .cutShort: return .deferred(retryAfter: 60)
            case .waiting(let reason): return .waiting(reason, retryAfter: WakeRule.lastingTime)
            // Another try would only flash again.
            case .failed(let failure): return .failed(failure)
            }
            if isAwake() { return .ready(report) }
        }
        return .failed(AgentFailure(.timedOut, detail: "still idle"))
    }

    /// Right after connecting the first tries were closed again, so one look is not enough.
    static func isStable(
        limit: TimeInterval = limit, for stable: TimeInterval = 1, now: () -> TimeInterval, pause: (TimeInterval) -> Void,
        isCancelled: () -> Bool, isAwake: () -> Bool?
    ) -> Bool {
        let end = now() + limit
        var since: TimeInterval?
        while !isCancelled() {
            switch isAwake() {
            case true?:
                since = since ?? now()
                if now() - since! >= stable { return true }
            case false?: since = nil
            // Not read. That says neither.
            case nil: break
            }
            // Awake, but only just: that second is still waited for.
            if now() >= end + (since == nil ? 0 : stable) { return false }
            pause(0.2)
        }
        return false
    }
}

/// Muse may wake by itself, or by the user's click. It is ready once the header has stayed empty for a second.
struct HeaderCalm {
    private var isRestless = false
    private var since: TimeInterval?

    mutating func read(_ header: MuseHeader, now: TimeInterval) -> Bool {
        if header == .idle || header == .warmingUp {
            (isRestless, since) = (true, nil)
            return false
        }
        guard isRestless else { return true }
        let start = since ?? now
        since = start
        isRestless = now - start < 1
        return !isRestless
    }
}

// MARK: The short time in front

/// What a wake touches. Replaced in tests.
protocol WakeDesk: AnyObject {
    var uptime: TimeInterval { get }
    func pause(_ seconds: TimeInterval)
    /// Seconds without any input of the user. Our own mouse-moved does not count.
    var idle: TimeInterval { get }
    /// The same for typed keys only.
    var keyIdle: TimeInterval { get }
    /// A key or a mouse button is down.
    var isAnythingHeld: Bool { get }
    /// The process that owns the top window.
    var front: pid_t? { get }
    /// Muse is the active app. Its window can be the top one before that, on its way out of the Dock.
    var isMuseActive: Bool { get }
    /// Muse's main window is on the screen, not only the small call or chat window.
    var showsMuse: Bool { get }
    /// A normal window of this process is on the screen.
    func showsWindow(of pid: pid_t) -> Bool
    /// Any display shows a full-screen Space.
    var isFullScreen: Bool { get }
    /// Muse's window is in the Dock.
    var isMinimised: Bool { get }
    /// Muse's window is open on a desktop that is not shown. Not asked for a shown or minimised one.
    var isOnOtherDesktop: Bool { get }
    /// There is text in Muse's input now.
    var hasDraft: Bool { get }
    /// One mouse-moved where the pointer is.
    func nudge()
    /// `opensWindow`: there is none on this screen.
    func raiseMuse(opensWindow: Bool)
    /// The app that was in front, with its window.
    func giveFrontBack()
    func closeWindow()
    func minimiseWindow()
}

struct WakeFlash {
    let desk: any WakeDesk
    let muse: pid_t
    /// It does not begin before the user has been quiet for `WakeRule.quietTime`.
    let isAutomatic: Bool
    /// Counts from the moment when Muse is the active app and its window is in front.
    var hold = MuseWake.hold

    /// How long Muse may take to come to the front.
    static let raiseTime: TimeInterval = 3
    /// How long its window may then take. What the user types meanwhile goes to Muse. Also how long Muse may be the active
    /// app under another window, but only if its window was on the screen before. Else it may still be coming.
    static let windowTime: TimeInterval = 1
    /// The same if the screen has to slide away from a full screen first, or if the window comes out of the Dock: there
    /// Muse became the active app only 0.57 to 0.83 s after its window was on top.
    static let slowTime: TimeInterval = 2
    /// In front this long without being the active app: it is asked once more.
    static let activeTime: TimeInterval = 0.3
    /// Another app's window on top while Muse keeps the keyboard. After a click on that window it lasts a few ms only.
    static let strandedTime: TimeInterval = 0.3
    /// Muse was the active app under another window, and is not any more. After this long the user has turned to another app.
    static let lostTime: TimeInterval = 0.3

    func run() -> MuseWake.Attempt {
        let start = desk.uptime
        // The user's own click on our button may still be down.
        while desk.isAnythingHeld {
            if isAutomatic { return .cutShort }
            guard desk.uptime - start < 1 else { return .failed(AgentFailure(.userIsActive)) }
            desk.pause(0.02)
        }
        // Muse's window on top does not mean that it has the keyboard. Then another app is active, without a window there.
        let top = desk.front, wasActive = desk.isMuseActive,
            before = MuseHost.FocusReturn.before(top: top, active: wasActive ? muse : nil, muse: muse)
        let wasShown = desk.showsMuse, wasMinimised = !wasShown && desk.isMinimised
        // Typing since the click.
        if !isAutomatic, desk.keyIdle < desk.uptime - start { return .failed(AgentFailure(.userIsActive)) }
        // Leaving a full screen moves the whole screen aside. Only the user may want that. Asked late, just before it.
        let isFullScreen = desk.isFullScreen
        if isFullScreen, isAutomatic { return .waiting(.fullScreen) }
        let wasElsewhere = !wasShown && !wasMinimised && desk.isOnOtherDesktop
        if wasElsewhere, isAutomatic { return .waiting(.otherDesktop) }
        // Back since the rule was asked: all these looks take time. The last one, directly before the front is taken.
        // A held key is seen at once, a typed one only later.
        if isAutomatic, desk.isAnythingHeld || desk.idle < WakeRule.quietTime { return .cutShort }
        desk.nudge()
        let raised = desk.uptime
        if before != muse || !wasShown { desk.raiseMuse(opensWindow: !wasShown) }

        var stranded: Stranded?
        let limit = isFullScreen || wasMinimised ? Self.slowTime : Self.windowTime
        let end = stay(
            start, raised, limit: limit, coveredLimit: wasShown ? limit : Self.raiseTime, needsActive: before != muse || !wasShown,
            &stranded)
        // The windows of the app before are gone: macOS has changed to another Space.
        let isOtherSpace = isFullScreen || wasElsewhere || before.map { $0 != muse && !desk.showsWindow(of: $0) } ?? false

        // From here on everything goes back to its place, whatever happened.
        let away = giveBack(before, raised, stranded), keepsKeyboard = !wasActive && desk.isMuseActive
        // Still in front: the user has turned to Muse, or nobody was there before.
        if !wasShown, top == nil || before == nil || desk.front != muse {
            // Also when it is on another Space, where the list does not show it.
            if wasMinimised {
                desk.minimiseWindow()
            }
            // Perhaps it was open on the other Space all the time. Then it stays.
            else if !isOtherSpace, desk.showsMuse {
                desk.closeWindow()
            }
        }
        let seconds = before == muse ? 0 : away
        // Typed in that moment. It is the user's, never touch it. If Muse wakes, the reading says why the message waits.
        if desk.hasDraft { return .interrupted(seconds, AgentFailure(.foreignDraft)) }
        // The next key would land in Muse. Another try would only make it worse.
        if keepsKeyboard { return .failed(AgentFailure(.cannotGiveBack, detail: "still active")) }
        if let end, end.code == .userIsActive { return .interrupted(seconds, end) }
        return end.map(MuseWake.Attempt.failed) ?? .done(seconds)
    }

    /// The window on top while Muse is the active app, and since when.
    private typealias Stranded = (front: pid_t?, since: TimeInterval)

    /// Returns when Muse has been in front long enough, or when its window does not come. A key ends it at once: it would
    /// land in Muse. `needsActive`: false if we did not raise it. `stranded`: set only if another window stayed on top.
    private func stay(
        _ start: TimeInterval, _ raised: TimeInterval, limit: TimeInterval, coveredLimit: TimeInterval,
        needsActive: Bool, _ stranded: inout Stranded?
    ) -> AgentFailure? {
        var inFrontSince: TimeInterval?, shownSince: TimeInterval?, wasAskedAgain = false
        var activeSince: TimeInterval?, lostSince: TimeInterval?, cover: Stranded?
        while true {
            // A held key is seen at once, a typed one only 0.2 to 0.5 s later.
            if desk.isAnythingHeld || desk.keyIdle < desk.uptime - start { return AgentFailure(.userIsActive) }
            let front = desk.front, isInFront = front == muse, hasKeyboard = desk.isMuseActive, isActive = !needsActive || hasKeyboard
            let isShown = isInFront && isActive && desk.showsMuse, now = desk.uptime
            if isInFront {
                inFrontSince = inFrontSince ?? now
                if isShown { shownSince = shownSince ?? now }
                // The user has turned to another app.
            } else if inFrontSince != nil {
                return nil
            }
            if let shownSince, now - shownSince >= hold { return nil }
            if let inFrontSince {
                if !isActive, !wasAskedAgain, now - inFrontSince >= Self.activeTime {
                    wasAskedAgain = true
                    desk.raiseMuse(opensWindow: false)
                }
                // Without its window, or not active, it may still have woken. The header will say.
                if shownSince == nil, now - inFrontSince >= limit { return nil }
            } else {
                if !hasKeyboard {
                    if activeSince != nil { lostSince = now }
                    (activeSince, cover) = (nil, nil)
                } else {
                    (activeSince, lostSince) = (activeSince ?? now, nil)
                    if cover == nil || cover!.front != front { cover = (front, now) }
                }
                let isTooLate = now - raised >= Self.raiseTime
                // Active under another window. It may have woken as well. No button is down, so this is no click on that window.
                if let activeSince, isTooLate || now - activeSince >= coveredLimit {
                    stranded = cover
                    return nil
                }
                // It was active, so this is no failure either.
                if let lostSince, isTooLate || now - lostSince >= Self.lostTime { return nil }
                if isTooLate { return AgentFailure(.timedOut, detail: "did not come to the front") }
            }
            desk.pause(0.01)
        }
    }

    /// Returns how long Muse was in front or had the keyboard. `stranded`: that time has passed already, or a part of it.
    private func giveBack(_ before: pid_t?, _ raised: TimeInterval, _ stranded: Stranded?) -> TimeInterval {
        guard before != muse else { return 0 }
        let start = desk.uptime
        var last = -Double.infinity, left = raised, hasBeenInFront = false
        var stranded = stranded
        // Muse may come late, or take the front once more. Another app in front was chosen by the user.
        while desk.uptime - start < 3 {
            let now = desk.uptime
            // Also when its window is no longer the top one, but the keyboard is still with it.
            // An app without a window: Muse's stays the top one, so after the first time only the active app counts.
            let front = desk.front, isOnTop = front == muse && (before != nil || last < 0)
            let isActive = desk.isMuseActive, isStranded = isActive && front != before && front != muse
            if !isStranded { stranded = nil } else if stranded.map({ $0.front != front }) ?? true { stranded = (front, now) }
            if isOnTop || isActive && (!isStranded || now - stranded!.since >= Self.strandedTime) {
                if before != nil || isActive { hasBeenInFront = true }
                left = now
                if now - last > 0.3 {
                    desk.giveFrontBack()
                    last = now
                }
            } else if !isActive, now - max(left, start) > (hasBeenInFront ? 0.15 : 2) {
                break
            }
            desk.pause(0.01)
        }
        return left - raised
    }
}

// MARK: The real desk

final class MacDesk: WakeDesk {
    private let host: MuseHost
    private let box: AXElement
    private let back: MuseHost.FocusReturn
    init(host: MuseHost, box: AXElement) { (self.host, self.box, back) = (host, box, MuseHost.FocusReturn(windowlessOver: host.pid)) }

    /// Muse is in front already, or the app in front is one that we may activate.
    var canGiveBack: Bool { Self.canGiveBack(before: back.before, muse: host.pid, isAlive: back.isAlive) }
    static func canGiveBack(before: pid_t?, muse: pid_t, isAlive: Bool) -> Bool { before == muse || isAlive }
    /// The active app has no window here, but one on another desktop. Activating it can slide the screen there.
    var slidesBack: Bool { back.before == nil && back.pid.map { Spaces.hidesWindow(of: $0, minWidth: 1) } ?? false }

    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    func pause(_ seconds: TimeInterval) { usleep(useconds_t(seconds * 1_000_000)) }
    var idle: TimeInterval { Keyboard.idleSeconds() }
    var keyIdle: TimeInterval { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) }
    /// Reads states, never which text was typed.
    var isAnythingHeld: Bool {
        if !Keyboard.heldModifiers().isEmpty { return true }
        if [CGMouseButton.left, .right, .center].contains(where: { CGEventSource.buttonState(.combinedSessionState, button: $0) }) {
            return true
        }
        // 57 is Caps Lock, which stays on.
        return (0..<128).contains { $0 != 57 && CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }
    }

    var front: pid_t? { WindowServer.frontOwner() }
    var isMuseActive: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == host.pid }
    var showsMuse: Bool { host.showsMainWindow }
    func showsWindow(of pid: pid_t) -> Bool { WindowServer.windows().contains { $0.owner == pid && $0.layer == 0 } }
    var isFullScreen: Bool { Spaces.isAnyFullScreen() }
    var hasDraft: Bool { box.text?.isEmpty == false }
    var isMinimised: Bool {
        AXElement.application(host.pid, timeout: 1).windows.contains { $0.bool("AXMinimized") == true && ($0.size?.width ?? 0) >= 600 }
    }

    var isOnOtherDesktop: Bool { Spaces.hidesWindow(of: host.pid, minWidth: 600) }

    func nudge() { Keyboard.nudge() }
    func raiseMuse(opensWindow: Bool) {
        if opensWindow { _ = Processes.sendReopen(to: host.pid) }
        // `activate` alone may be refused, because YourTurnBar is not the active app.
        if !AXElement.application(host.pid, timeout: 0.5).set("AXFrontmost", kCFBooleanTrue).isSuccess {
            NSRunningApplication(processIdentifier: host.pid)?.activate()
        }
    }
    func giveFrontBack() { back.run() }
    func closeWindow() { _ = host.closeMainWindow() }
    func minimiseWindow() {
        let window = AXElement.application(host.pid, timeout: 1).windows.first {
            $0.subrole == "AXStandardWindow" && ($0.size?.width ?? 0) >= 600
        }
        _ = window?.set("AXMinimized", kCFBooleanTrue)
    }
}

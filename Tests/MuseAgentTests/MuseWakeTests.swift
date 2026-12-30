import AgentCore
import AXKit
import XCTest
@testable import MuseAgent

/// Shapes from B_muse_after1 and 2, V_muse_30_notices and M_card2: the idle status stands behind the input in
/// the tree, next to it, and the conversation has status elements of its own. No test touches Muse or the mouse.
final class MuseWakeTests: XCTestCase {
    private func group(_ children: [AXNode], _ subrole: String = "", label: String = "") -> AXNode {
        AXNode("AXGroup", subrole: subrole, label: label, children: children)
    }
    private func words(_ text: String) -> AXNode { AXNode("AXStaticText", text: text) }
    private func status(_ text: String) -> AXNode { group([words(text)], "AXApplicationStatus") }
    private func user(_ text: String) -> AXNode { group([words("You:"), group([words(text)])]) }
    private func page(_ blocks: [AXNode], composer: String = "", _ extra: [AXNode] = []) -> MusePage {
        let send = AXNode("AXButton", label: "Send")
        return MuseRecognizer.read(
            AXNode(
                "AXWebArea",
                children: [
                    group(
                        [
                            group([AXNode("AXButton", label: "Home")]), group(blocks, "AXApplicationLog"),
                            AXNode("AXTextArea", label: "Message", text: composer, children: [group([words("Message")])]), group([send]),
                        ] + extra)
                ]), page: "7"
        ) { _ in nil }
    }
    private func gate(_ page: MusePage) -> SendGate { MuseAgent.status(page, isComplete: true, isLoading: false).gate }

    // MARK: Recognition

    func testIdleStatusClosesTheGate() {
        let asleep = page([user("hi")], [status("Robin is idle")])
        XCTAssertTrue(asleep.isAsleep)
        XCTAssertEqual(gate(asleep), .locked(.asleep))
        XCTAssertEqual(MuseAgent.status(asleep, isComplete: true, isLoading: false).link, .readable)
        XCTAssertEqual(MuseAgent.refusal(toSendIn: asleep)?.code, .needsWarmUp)
        let awake = page([user("hi")])
        XCTAssertFalse(awake.isAsleep)
        XCTAssertEqual(gate(awake), .open)
        // Text of the user in Muse's input goes first.
        XCTAssertEqual(gate(page([user("hi")], composer: "draft", [status("Robin is idle")])), .locked(.blocked(.foreignDraft)))
        // Both at once, as in B_muse_after1.
        let hanging = page([user("hi"), status("Still sending")], [status("Robin is idle")])
        XCTAssertTrue(hanging.isAsleep)
        XCTAssertEqual(hanging.state, .sending)
    }

    func testTheSameWordsInAMessageDoNotCount() {
        for block in [
            user("Robin is idle"), status("Robin is idle"), group([group([status("Robin is idle")])]),
            words("Assistant message: Robin is idle"),
        ] {
            XCTAssertFalse(page([user("hi"), block]).isAsleep)
        }
        XCTAssertFalse(page([user("hi")], composer: "Robin is idle").isAsleep)
        XCTAssertFalse(page([user("hi")], [group([status("Robin is idle")], "AXApplicationDialog")]).isAsleep)
        XCTAssertFalse(page([user("hi")], [group([words("Robin is idle")])]).isAsleep)
    }

    /// Muse shows its status in the system's language, hence the Chinese and German ones.
    func testWordsOfTheStatus() {
        for text in ["Robin is idle", "My own name is idle.", "is is idle", "Robin 空闲", "Robin 处于闲置", "Robin ist inaktiv"] {
            XCTAssertTrue(MuseRecognizer.saysIdle(text), text)
        }
        for text in [
            "", "Microphone inactive", "Voice is idle", "Robin's microphone is idle", "Audio is idle", "麦克风空闲", "语音闲置",
            "Connection inactive", "2 agents idle", "Robin is typing", "Idle is typing", "Still sending", "Delivery not confirmed",
            "Robin is online",
        ] {
            XCTAssertFalse(MuseRecognizer.saysIdle(text), text)
        }
        XCTAssertTrue(page([], [group([], "AXApplicationStatus", label: "Robin is idle")]).isAsleep)
    }

    /// After the click the header went from idle to warming up to empty.
    func testWarmingUpIsNotReady() {
        let warming = page([user("hi")], composer: "", [status("Robin is warming up")])
        XCTAssertEqual(warming.header, .warmingUp)
        XCTAssertEqual(gate(warming), .locked(.wakingUp))
        XCTAssertEqual(MuseAgent.status(warming, isComplete: true, isLoading: false).link, .readable)
        for evenIfAsleep in [false, true] {
            XCTAssertEqual(MuseAgent.refusal(toSendIn: warming, evenIfAsleep: evenIfAsleep)?.code, .needsWarmUp)
            guard
                case .failure(let failure) = MuseAgent.sendButton(
                    in: page([], composer: "text", [status("Robin is warming up…")]), evenIfAsleep: evenIfAsleep)
            else { return XCTFail() }
            XCTAssertEqual(failure.code, .needsWarmUp)
        }
        XCTAssertEqual(page([user("hi"), status("Robin is warming up")]).header, .empty, "in the conversation")
        XCTAssertEqual(page([], [status("Robin 正在预热")]).header, .warmingUp)
        XCTAssertEqual(page([], [status("Robin is thinking")]).header, .unknown)
        XCTAssertEqual(gate(page([], [status("Robin is thinking")])), .open)
        XCTAssertEqual(page([], [status("Microphone is idle")]).header, .empty)
    }

    /// "Reconnect": after the first try the user has gone on typing. The keys would land in Muse.
    func testSecondTry() {
        func refusal(_ rule: WakeRule = WakeRule(), automatic: Bool = false, flash: TimeInterval?, key: TimeInterval) -> PrepareOutcome? {
            rule.refusal(isAutomatic: automatic, sinceFlash: flash, keyIdle: key)
        }
        XCTAssertNil(refusal(flash: nil, key: 0.1), "the first one was asked for")
        XCTAssertNil(refusal(flash: 10, key: 12))
        XCTAssertEqual(refusal(flash: 10, key: 9), .failed(AgentFailure(.userIsActive)))
        XCTAssertEqual(refusal(WakeRule(anyoneRecords: true), flash: 10, key: 12), .failed(AgentFailure(.audioInUse)))
        XCTAssertEqual(refusal(WakeRule(idle: 5), automatic: true, flash: nil, key: 99), .deferred(retryAfter: 15))
        XCTAssertNil(refusal(WakeRule(idle: 20), automatic: true, flash: nil, key: 99))
    }

    /// Not even the button takes the front for a Muse that is waking already.
    func testWhatToDoBeforeATry() {
        func next(_ words: String?, hangs: Bool = false, flashed: Bool) -> MuseWake.Next {
            let blocks = hangs ? [user("hi"), status("Still sending")] : [user("hi")]
            return MuseAgent.next(page(blocks, words.map { [status($0)] } ?? []), waitsForDelivery: hangs, hasFlashed: flashed)
        }
        for flashed in [false, true] {
            XCTAssertEqual(next("Robin is idle", flashed: flashed), .flash)
            XCTAssertEqual(next("Robin is warming up", flashed: flashed), .wait)
            XCTAssertEqual(next("Robin is warming up", hangs: true, flashed: flashed), .wait)
            XCTAssertEqual(next(nil, flashed: flashed), .wait)
            XCTAssertEqual(next(nil, hangs: true, flashed: flashed), .flash)
        }
        XCTAssertEqual(next("Robin is thinking", flashed: true), .done)
        XCTAssertTrue(MuseAgent.needsWaking(page([], [status("Robin is warming up")]), .automatic))
    }

    /// What `MuseWake.run` does with these answers, and how long Muse was held in front each time.
    private func tries(
        automatic: Bool = false, _ next: [MuseWake.Next?], awake: [Bool] = [], refusal: PrepareOutcome? = nil,
        _ attempt: MuseWake.Attempt = .done(0.4)
    ) -> (outcome: PrepareOutcome, holds: [TimeInterval]) {
        var holds: [TimeInterval] = [], next = next, awake = awake
        let outcome = MuseWake.run(
            isAutomatic: automatic, mayTakeFront: { refusal }, next: { _ in next.removeFirst() },
            isAwake: { awake.removeFirst() },
            flash: {
                holds.append($0); return attempt
            })
        XCTAssertEqual(next.count + awake.count, 0, "asked less often")
        return (outcome, holds)
    }
    private func isReady(_ outcome: PrepareOutcome) -> Bool { if case .ready = outcome { return true } else { return false } }

    func testNoTryWhileWarmingUp() {
        var result = tries([.wait], awake: [true])
        XCTAssertEqual(result.outcome, .ready(PrepareReport(visibleSeconds: 0, keyboardFocusSeconds: 0)))
        XCTAssertEqual(result.holds, [])
        result = tries([.flash, .wait], awake: [false, true])
        XCTAssertTrue(isReady(result.outcome))
        XCTAssertEqual(result.holds.count, 1)
        result = tries([.flash, .wait], awake: [false, false])
        XCTAssertFalse(isReady(result.outcome))
        XCTAssertEqual(result.holds.count, 1)
        XCTAssertTrue(isReady(tries([.flash, .done], awake: [false]).outcome))
        result = tries([.flash, nil], awake: [false])
        XCTAssertFalse(isReady(result.outcome))
        XCTAssertEqual(result.holds.count, 1, "not read, so not tried")
        // The only automatic try may also just need longer.
        result = tries(automatic: true, [.flash, .wait], awake: [false, true])
        XCTAssertTrue(isReady(result.outcome))
        XCTAssertEqual(result.holds.count, 1)
    }

    /// The gate opens only after the header has been empty for a second.
    func testHeaderMustStayEmpty() {
        var calm = HeaderCalm()
        func isCalm(_ header: MuseHeader, _ time: TimeInterval) -> Bool { calm.read(header, now: time) }
        XCTAssertTrue(isCalm(.empty, 0), "never seen asleep")
        XCTAssertFalse(isCalm(.idle, 10))
        XCTAssertFalse(isCalm(.empty, 11))
        XCTAssertFalse(isCalm(.warmingUp, 11.5))
        XCTAssertFalse(isCalm(.empty, 12))
        XCTAssertFalse(isCalm(.empty, 12.9))
        XCTAssertTrue(isCalm(.empty, 13))
        XCTAssertTrue(isCalm(.unknown, 14))
    }

    /// The last look before the press.
    func testNoPressOnceItSleeps() {
        guard case .failure(let failure) = MuseAgent.sendButton(in: page([], composer: "text", [status("Robin is idle")])) else {
            return XCTFail()
        }
        XCTAssertEqual(failure.code, .needsWarmUp)
        guard case .success = MuseAgent.sendButton(in: page([], composer: "text")) else { return XCTFail() }
    }

    func testWhoMayWakeForWhat() {
        let asleep = page([user("hi")], [status("Robin is idle")]), hanging = page([user("hi"), status("Still sending")])
        let click = PrepareCause.user(UserGesture())
        XCTAssertTrue(MuseAgent.needsWaking(asleep, .automatic))
        XCTAssertTrue(MuseAgent.needsWaking(asleep, click))
        XCTAssertFalse(MuseAgent.needsWaking(hanging, .automatic))
        XCTAssertTrue(MuseAgent.needsWaking(hanging, click))
        XCTAssertFalse(MuseAgent.needsWaking(page([user("hi")]), click))
    }

    // MARK: Rules and steps

    func testAutomaticWakingWaits() {
        XCTAssertNil(WakeRule(idle: 20).wait)
        XCTAssertEqual(WakeRule(idle: 5).wait, 15)
        for rule in [
            WakeRule(pace: .resting, idle: 99), WakeRule(pace: .watching, idle: 99), WakeRule(isMuseInFront: true, idle: 99),
            WakeRule(isInCall: true, idle: 99), WakeRule(anyoneRecords: true, idle: 99), WakeRule(isAnythingHeld: true, idle: 99),
            WakeRule(idle: 99, canGiveBack: false),
        ] { XCTAssertNotNil(rule.wait) }
        XCTAssertNil(WakeRule(pace: .watching, idle: 0).obstacle)
        XCTAssertEqual(WakeRule(isInCall: true).obstacle?.code, .audioInUse)
        XCTAssertEqual(WakeRule(canGiveBack: false).obstacle?.code, .cannotGiveBack)
    }

    /// The button may try once more, and longer. An automatic one leaves that to the pauses of the session.
    func testTries() {
        let idle = PrepareOutcome.failed(AgentFailure(.timedOut, detail: "still idle"))
        var result = tries([.flash], awake: [true])
        XCTAssertEqual(result.outcome, .ready(PrepareReport(visibleSeconds: 0.4, keyboardFocusSeconds: 0.4)))
        XCTAssertEqual(result.holds, [0.35])
        result = tries([.flash, .flash], awake: [false, true])
        XCTAssertEqual(result.outcome, .ready(PrepareReport(visibleSeconds: 0.8, keyboardFocusSeconds: 0.8)))
        XCTAssertEqual(result.holds, [0.35, 0.5])
        result = tries([.flash, .flash, .flash], awake: [false, false])
        XCTAssertEqual(result.outcome, idle)
        XCTAssertEqual(result.holds, [0.35, 0.5])
        result = tries(automatic: true, [.flash, .flash], awake: [false])
        XCTAssertEqual(result.outcome, idle)
        XCTAssertEqual(result.holds, [0.35])
        for (attempt, outcome) in [
            (MuseWake.Attempt.cutShort, PrepareOutcome.deferred(retryAfter: 60)),
            (.waiting(.fullScreen), .waiting(.fullScreen, retryAfter: 15)),
            (.failed(AgentFailure(.userIsActive)), .failed(AgentFailure(.userIsActive))),
        ] {
            result = tries([.flash], attempt)
            XCTAssertEqual(result.outcome, outcome)
            XCTAssertEqual(result.holds.count, 1)
        }
        result = tries([.flash], refusal: .deferred(retryAfter: 9))
        XCTAssertEqual(result.outcome, .deferred(retryAfter: 9))
        XCTAssertEqual(result.holds, [])
    }

    /// Seen in the real app: a key ended the wake after 0.83 s. Muse was awake 3 s later, but the panel said that it was not.
    func testAnInterruptedWakeIsNoFailureBeforeThePageSaysSo() {
        let interrupted = MuseWake.Attempt.interrupted(0.8, AgentFailure(.userIsActive))
        for automatic in [false, true] {
            var result = tries(automatic: automatic, [.flash], awake: [true], interrupted)
            XCTAssertEqual(result.outcome, .ready(PrepareReport(visibleSeconds: 0.8, keyboardFocusSeconds: 0.8)))
            // Still asleep after a fresh look. No second try beside a user who types.
            result = tries(automatic: automatic, [.flash, .flash], awake: [false], interrupted)
            XCTAssertEqual(result.outcome, .failed(AgentFailure(.userIsActive)))
            XCTAssertEqual(result.holds, [0.35])
            for unsure in [MuseWake.Next.wait, .done, nil] {
                XCTAssertEqual(tries(automatic: automatic, [.flash, unsure], awake: [false], interrupted).outcome, .notNeeded)
            }
        }
        // Only if Muse had been called at all.
        let desk = Desk()
        desk.onPause = { if $0.uptime > 100.1, !$0.log.contains("back") { $0.lastKey = $0.uptime } }
        guard case .interrupted = run(desk) else { return XCTFail() }
        let held = Desk()
        held.isAnythingHeld = true
        XCTAssertEqual(run(held), .failed(AgentFailure(.userIsActive)))
    }

    /// Seen in the real app: a "1" typed during the wake landed in Muse's input. Muse was awake, but the panel said that it was
    /// not. What the message waits for is the text.
    func testAwakeWithAForeignDraftIsAwake() {
        let desk = Desk()
        desk.onPause = {
            guard $0.uptime > 100.1, !$0.hasDraft else { return }
            ($0.hasDraft, $0.lastKey) = (true, $0.uptime)
        }
        let attempt = run(desk)
        guard case .interrupted(let seconds, let failure) = attempt else { return XCTFail("\(attempt)") }
        XCTAssertEqual(failure, AgentFailure(.foreignDraft))
        XCTAssertTrue(desk.hasDraft)
        XCTAssertEqual(
            tries([.flash], awake: [true], attempt).outcome, .ready(PrepareReport(visibleSeconds: seconds, keyboardFocusSeconds: seconds)))
        XCTAssertEqual(gate(page([user("hi")], composer: "1")), .locked(.blocked(.foreignDraft)))
        let asleep = tries([.flash, .flash], awake: [false], attempt)
        XCTAssertEqual(asleep.outcome, .failed(failure))
        XCTAssertEqual(asleep.holds.count, 1, "the next key would land there too")
        // The button once more, while the header has not been empty for a second.
        XCTAssertEqual(MuseAgent.outcome(failure, .empty, isCalm: false), .notNeeded)
        XCTAssertEqual(MuseAgent.outcome(failure, .warmingUp, isCalm: false), .notNeeded)
        XCTAssertEqual(MuseAgent.outcome(failure, .idle, isCalm: false), .failed(failure))
        XCTAssertEqual(MuseAgent.outcome(failure, .empty, isCalm: true), .failed(failure), "a message hangs")
    }

    func testAwakeMustLast() {
        func stable(_ look: @escaping (TimeInterval) -> Bool?) -> (Bool, TimeInterval) {
            var time: TimeInterval = 0
            return (MuseWake.isStable(now: { time }, pause: { time += $0 }, isCancelled: { false }, isAwake: { look(time) }), time)
        }
        XCTAssertFalse(stable { _ in false }.0)
        XCTAssertFalse(stable { _ in nil }.0)
        let flapping = stable { $0 > 0.5 && $0 < 1 || $0 > 2 }
        XCTAssertTrue(flapping.0)
        XCTAssertGreaterThan(flapping.1, 3)
        XCTAssertLessThan(stable { _ in false }.1, 10.5)
    }

    // MARK: The short time in front

    private static let muse: pid_t = 10, other: pid_t = 20

    /// Muse comes to the front at once. The user does nothing unless a test says so.
    private final class Desk: WakeDesk {
        var uptime: TimeInterval = 100
        var lastInput: TimeInterval = 0, lastKey: TimeInterval = 0
        var isAnythingHeld = false, isFullScreen = false, hasDraft = false
        var front: pid_t? = MuseWakeTests.other
        var isShown = true, isMinimised = false, comesToFront = true, opensWindow = true
        /// Raising Muse takes the screen to its Space: the windows of the other app leave the list.
        var changesSpace = false
        /// Called when it is asked for a window on another desktop, the last slow look.
        var onLook: (Desk) -> Void = { _ in }
        var isElsewhere = false
        var isOnOtherDesktop: Bool {
            get { onLook(self); return isElsewhere }
            set { isElsewhere = newValue }
        }
        /// nil: active as soon as its window is the top one.
        var active: Bool?
        var isMuseActive: Bool { active ?? (front == MuseWakeTests.muse) }
        var log: [String] = [], frontTime: TimeInterval = 0
        var onPause: (Desk) -> Void = { _ in }

        var idle: TimeInterval { uptime - max(lastInput, lastKey) }
        var keyIdle: TimeInterval { uptime - lastKey }
        func pause(_ seconds: TimeInterval) {
            if front == MuseWakeTests.muse { frontTime += seconds }
            uptime += seconds
            onPause(self)
        }
        private var isAway: Bool { changesSpace && front == MuseWakeTests.muse }
        var showsMuse: Bool { isShown }
        func showsWindow(of pid: pid_t) -> Bool { pid == MuseWakeTests.muse ? isShown : !isAway }
        func nudge() { log.append("nudge") }
        func raiseMuse(opensWindow: Bool) {
            log.append(opensWindow ? "open" : "raise")
            guard comesToFront else { return }
            front = MuseWakeTests.muse
            if self.opensWindow { isShown = true }
        }
        func giveFrontBack() {
            log.append("back")
            // Its window is not on this Space.
            if changesSpace { isShown = false }
            front = MuseWakeTests.other
        }
        func closeWindow() { log.append("close"); isShown = false }
        func minimiseWindow() { log.append("minimise"); isShown = false }
    }
    private func run(_ desk: Desk, automatic: Bool = false, hold: TimeInterval = MuseWake.hold) -> MuseWake.Attempt {
        WakeFlash(desk: desk, muse: Self.muse, isAutomatic: automatic, hold: hold).run()
    }
    private func code(_ attempt: MuseWake.Attempt) -> AgentFailure.Code? {
        if case .interrupted(_, let failure) = attempt { return failure.code }
        if case .failed(let failure) = attempt { return failure.code } else { return nil }
    }

    /// The sequence that woke Muse 5 of 5 times: input first, then the front, then everything back.
    func testShortTimeInFrontAndBack() {
        for isAutomatic in [false, true] {
            for hold in [0.35, 0.5] {
                let desk = Desk()
                guard case .done(let away) = run(desk, automatic: isAutomatic, hold: hold) else { return XCTFail() }
                XCTAssertEqual(desk.log, ["nudge", "raise", "back"])
                XCTAssertEqual(away, hold, accuracy: 0.03)
                XCTAssertEqual(desk.frontTime, hold, accuracy: 0.03)
                XCTAssertEqual(desk.front, Self.other)
            }
        }
    }

    func testClosedAndMinimisedWindowGoBack() {
        for (isMinimised, last) in [(false, "close"), (true, "minimise")] {
            let desk = Desk()
            (desk.isShown, desk.isMinimised) = (false, isMinimised)
            guard case .done = run(desk) else { return XCTFail() }
            XCTAssertEqual(desk.log, ["nudge", "open", "back", last])
        }
    }

    /// The time counts from the moment when the window is on the screen as well.
    func testLateFrontAndLateWindow() {
        for isFullScreen in [false, true] {
            let desk = Desk()
            (desk.isShown, desk.comesToFront, desk.opensWindow, desk.isFullScreen) = (false, false, false, isFullScreen)
            desk.onPause = {
                if $0.uptime >= 100.5, !$0.log.contains("back") { $0.front = Self.muse }
                if $0.uptime >= 101.2, !$0.log.contains("close") { $0.isShown = true }
            }
            guard case .done = run(desk) else { return XCTFail() }
            XCTAssertEqual(desk.frontTime, 0.7 + 0.35, accuracy: 0.05)
        }
    }

    /// Out of the Dock the window was the top one at once, but Muse was not the active app yet. It stayed asleep.
    func testTimeCountsFromTheActiveApp() {
        for isAutomatic in [false, true] {
            let desk = Desk()
            (desk.isShown, desk.isMinimised, desk.active) = (false, true, false)
            desk.onPause = { if $0.uptime >= 101.2, $0.active == false { $0.active = nil } }
            guard case .done = run(desk, automatic: isAutomatic) else { return XCTFail() }
            XCTAssertEqual(desk.frontTime, 1.2 + 0.35, accuracy: 0.05)
            XCTAssertEqual(desk.log, ["nudge", "open", "raise", "back", "minimise"])
        }
        // It never becomes active: asked once more, and it does not stay for long.
        let never = Desk()
        never.active = false
        guard case .done = run(never) else { return XCTFail() }
        XCTAssertEqual(never.log, ["nudge", "raise", "raise", "back"])
        XCTAssertEqual(never.frontTime, 1, accuracy: 0.05)
        // The top window has changed back, the keyboard not yet.
        let late = Desk()
        late.onPause = { if $0.log.contains("back") { $0.active = $0.log.filter { $0 == "back" }.count < 2 } }
        guard case .done = run(late) else { return XCTFail() }
        XCTAssertEqual(late.log, ["nudge", "raise", "back", "back"])
        XCTAssertEqual(late.front, Self.other)
    }

    /// Muse never stays in front for long, and the header says whether it was enough.
    func testUpperLimits() {
        for (isFullScreen, limit) in [(false, 1.0), (true, 2.0)] {
            let desk = Desk()
            (desk.isShown, desk.opensWindow, desk.isFullScreen) = (false, false, isFullScreen)
            guard case .done = run(desk) else { return XCTFail() }
            XCTAssertEqual(desk.frontTime, limit, accuracy: 0.05)
            XCTAssertEqual(desk.front, Self.other)
        }
        let absent = Desk()
        absent.comesToFront = false
        XCTAssertEqual(code(run(absent)), .timedOut)
        XCTAssertLessThan(absent.uptime, 106)
    }

    func testUserWasBackBeforeTheStart() {
        let held = Desk()
        held.isAnythingHeld = true
        XCTAssertEqual(run(held, automatic: true), .cutShort)
        XCTAssertEqual(code(run(held)), .userIsActive)
        XCTAssertEqual(held.log, [])
        // Input between the question and the start.
        let late = Desk()
        late.lastInput = 100.5
        XCTAssertEqual(run(late, automatic: true), .cutShort)
        XCTAssertEqual(late.log, [])
        // The button is still down for a moment.
        let button = Desk()
        button.isAnythingHeld = true
        button.onPause = { if $0.uptime > 100.2 { $0.isAnythingHeld = false } }
        guard case .done = run(button) else { return XCTFail() }
    }

    /// The rule had read 20 s. Before `run`, or during its own looks, the user came back.
    func testNoAutomaticWakeOnceTheUserIsBack() {
        for last in [80.1, 95, 99.95] {
            for isKey in [false, true] {
                let desk = Desk()
                if isKey { desk.lastKey = last } else { desk.lastInput = last }
                XCTAssertEqual(run(desk, automatic: true), .cutShort)
                XCTAssertEqual(desk.log, [], "nothing was shown, no input either")
                // The user's own click is input as well.
                guard case .done = run(desk) else { return XCTFail("asked for") }
                XCTAssertEqual(desk.log, ["nudge", "raise", "back"])
            }
        }
        let quiet = Desk()
        quiet.lastInput = 80
        guard case .done = run(quiet, automatic: true) else { return XCTFail() }

        // Looking for the window takes time.
        let changes: [(Desk) -> Void] = [{ $0.lastKey = $0.uptime }, { $0.isAnythingHeld = true }]
        for change in changes {
            let slow = Desk()
            slow.isShown = false
            slow.onLook = {
                $0.uptime += 1; change($0)
            }
            XCTAssertEqual(run(slow, automatic: true), .cutShort)
            XCTAssertEqual(slow.log, [])
        }
        XCTAssertEqual(tries(automatic: true, [.flash], .cutShort).outcome, .deferred(retryAfter: 60))
    }

    /// Typed text would land in Muse.
    func testAKeyGivesTheFrontBackAtOnce() {
        let changes: [(String, (Desk) -> Void)] = [("held", { $0.isAnythingHeld = true }), ("typed", { $0.lastKey = $0.uptime })]
        for (name, change) in changes {
            for isAutomatic in [false, true] {
                let desk = Desk()
                desk.onPause = { if $0.uptime > 100.1, !$0.log.contains("back") { change($0) } }
                XCTAssertEqual(code(run(desk, automatic: isAutomatic)), .userIsActive, name)
                XCTAssertLessThan(desk.frontTime, 0.15, name)
                XCTAssertEqual(desk.front, Self.other, name)
            }
            // Before Muse is there. It does not stay when it comes.
            let late = Desk()
            late.comesToFront = false
            late.onPause = {
                if $0.uptime > 100.1, $0.uptime < 100.2 { change($0) }
                if $0.uptime > 100.7, !$0.log.contains("back") { $0.front = Self.muse }
            }
            XCTAssertEqual(code(run(late)), .userIsActive, name)
            XCTAssertEqual(late.front, Self.other, name)
        }
    }

    /// There is no click that it could spoil.
    func testPointerMovementChangesNothing() {
        for isAutomatic in [false, true] {
            let desk = Desk()
            desk.onPause = { $0.lastInput = $0.uptime }
            guard case .done = run(desk, automatic: isAutomatic) else { return XCTFail() }
            XCTAssertEqual(desk.frontTime, 0.35, accuracy: 0.03)
        }
    }

    func testUserTurnsToAnotherApp() {
        let desk = Desk()
        desk.onPause = { if $0.uptime > 100.1 { $0.front = 30 } }
        guard case .done = run(desk) else { return XCTFail() }
        XCTAssertEqual(desk.front, 30)
        XCTAssertFalse(desk.log.contains("back"))
    }

    /// Another app's window is on top, but Muse has kept the keyboard.
    func testKeyboardLeftWithMuseUnderAThirdApp() {
        for isWindowless in [false, true] {
            let desk = Desk()
            if isWindowless { (desk.isShown, desk.front, desk.active) = (false, nil, false) }
            var since: TimeInterval?, back: TimeInterval?
            desk.onPause = {
                if $0.log.contains("back") {
                    (back, $0.active) = (back ?? $0.uptime, false)
                } else if $0.uptime > 100.1 {
                    (since, $0.front, $0.active) = (since ?? $0.uptime, 30, true)
                }
            }
            guard case .done = run(desk) else { return XCTFail() }
            XCTAssertEqual(desk.log.filter { $0 == "back" }.count, 1)
            XCTAssertEqual((back ?? 0) - (since ?? 0), 0.3, accuracy: 0.04)
            XCTAssertFalse(desk.isMuseActive)
        }
    }

    /// 19 ms after Muse became active another app's window lay on top of it. Muse's window was never the top one.
    func testCoveredFromTheFirstMoment() {
        for isAutomatic in [false, true] {
            // The window on top is a third app's, or still that of the app before.
            for cover in [30, Self.other] {
                for wasShown in [true, false] {
                    let desk = Desk()
                    (desk.comesToFront, desk.active, desk.isShown) = (false, false, wasShown)
                    desk.onPause = {
                        if $0.log.contains("back") {
                            $0.active = false
                        } else if $0.uptime >= 100.05 {
                            ($0.front, $0.active, $0.isShown) = (cover, true, true)
                        }
                    }
                    guard case .done(let away) = run(desk, automatic: isAutomatic) else { return XCTFail("\(cover)") }
                    // Muse's own window is closed only if we had opened it.
                    XCTAssertEqual(desk.log, wasShown ? ["nudge", "raise", "back"] : ["nudge", "open", "back", "close"])
                    // One that was closed may still be coming.
                    let limit = wasShown ? 1.05 : 3
                    XCTAssertEqual(away, limit, accuracy: 0.05, "no second wait of 0.3 s")
                    XCTAssertLessThan(desk.uptime, 100 + limit + 0.35)
                    XCTAssertFalse(desk.isMuseActive)
                }
            }
        }
    }

    func testCoveredOutOfAFullScreenOrTheDock() {
        // Shown: the full screen is on another display.
        for (wasShown, isMinimised, limit) in [(false, false, 3.0), (false, true, 3), (true, false, 2)] {
            let desk = Desk()
            (desk.comesToFront, desk.active, desk.isShown, desk.isMinimised, desk.isFullScreen) = (
                false, false, wasShown, isMinimised, !isMinimised
            )
            desk.onPause = {
                if $0.log.contains("back") { $0.active = false } else { ($0.front, $0.active, $0.isShown) = (30, true, true) }
            }
            guard case .done(let away) = run(desk) else { return XCTFail() }
            XCTAssertEqual(away, limit, accuracy: 0.05)
            // Out of a full screen nobody knows whether it was open there, so it stays.
            XCTAssertEqual(desk.log, ["nudge", wasShown ? "raise" : "open", "back"] + (isMinimised ? ["minimise"] : []))
        }
    }

    /// Active first, its window later: the time counts from the window, as always.
    func testCoveredAndThenItsWindowComes() {
        for delay in [0.05, 0.4, 0.9] {
            let desk = Desk()
            (desk.comesToFront, desk.active) = (false, true)
            desk.onPause = {
                if $0.log.contains("back") { $0.active = false } else if $0.uptime >= 100 + delay { $0.front = Self.muse }
            }
            guard case .done(let away) = run(desk) else { return XCTFail() }
            XCTAssertEqual(desk.log, ["nudge", "raise", "back"])
            XCTAssertEqual(desk.frontTime, 0.35, accuracy: 0.03)
            XCTAssertEqual(away, delay + 0.35, accuracy: 0.03)
        }
    }

    /// Given up early, it would come after the clean-up and stay open.
    func testClosedWindowThatComesLateIsClosedAgain() {
        let desk = Desk()
        (desk.isShown, desk.comesToFront, desk.opensWindow, desk.active) = (false, false, false, true)
        desk.onPause = {
            if $0.log.contains("back") { $0.active = false } else if $0.uptime >= 101.8 { ($0.front, $0.isShown) = (Self.muse, true) }
        }
        guard case .done(let away) = run(desk) else { return XCTFail() }
        XCTAssertEqual(desk.log, ["nudge", "open", "back", "close"])
        XCTAssertEqual(desk.frontTime, 0.35, accuracy: 0.03)
        XCTAssertEqual(away, 1.8 + 0.35, accuracy: 0.03)
        XCTAssertEqual(desk.front, Self.other)
    }

    func testTimeUnderAnotherWindowStartsAgain() {
        // Not active for a moment at 0.8 s.
        let twice = Desk()
        (twice.comesToFront, twice.active) = (false, false)
        twice.onPause = { $0.active = !$0.log.contains("back") && !(100.8..<100.9).contains($0.uptime) }
        guard case .done(let away) = run(twice) else { return XCTFail() }
        XCTAssertEqual(away, 1.9, accuracy: 0.05)
        // Active only at the end: it never takes longer than without this.
        let late = Desk()
        (late.comesToFront, late.active) = (false, false)
        late.onPause = { $0.active = !$0.log.contains("back") && $0.uptime >= 102.5 }
        guard case .done(let lateAway) = run(late) else { return XCTFail() }
        XCTAssertEqual(lateAway, 3, accuracy: 0.05)
    }

    /// Muse was active under another window. Then another app became active, and no button was seen down: a tap on
    /// the trackpad, or an app that had just started.
    func testKeyboardTakenFromACoveredMuseIsNoFailure() {
        for wasShown in [true, false] {
            // The last one: shortly before the time for Muse is over.
            for (lost, end) in [(100.02, 100.32), (100.5, 100.8), (100.9, 101.2), (102.9, 103)] where !wasShown || lost < 101 {
                let desk = Desk()
                (desk.comesToFront, desk.active, desk.isShown) = (false, false, wasShown)
                desk.onPause = { ($0.front, $0.active) = (30, $0.uptime < lost) }
                guard case .done = run(desk) else { return XCTFail("\(wasShown) \(lost)") }
                XCTAssertEqual(desk.uptime, end + 2, accuracy: 0.05, "2 s in which Muse may still come")
                XCTAssertEqual(desk.front, 30)
                XCTAssertFalse(desk.log.contains("back"))
            }
        }
    }

    /// A click on the window above Muse ends the time at once, and the choice stays.
    func testClickOnTheWindowAboveMuseIsKept() {
        // While the button is down, and on another window just before the limit, too short to be seen.
        for isSeen in [true, false] {
            let desk = Desk()
            (desk.comesToFront, desk.active) = (false, false)
            let click = isSeen ? 100.6 : 100.98
            desk.onPause = {
                ($0.front, $0.active) = (30, $0.uptime < click + 0.1)
                if isSeen { $0.isAnythingHeld = (click..<click + 0.08).contains($0.uptime) } else if $0.uptime >= click { $0.front = 40 }
            }
            let result = run(desk)
            XCTAssertEqual(code(result), isSeen ? .userIsActive : nil)
            XCTAssertFalse(desk.log.contains("back"))
            XCTAssertEqual(desk.front, isSeen ? 30 : 40)
        }
    }

    /// Neither active nor on top, whatever else happens on the screen.
    func testNeverActiveStillTimesOut() {
        for isFullScreen in [false, true] {
            let desk = Desk()
            (desk.comesToFront, desk.active, desk.isFullScreen) = (false, false, isFullScreen)
            desk.onPause = { if $0.uptime > 100.1 { $0.front = 30 } }
            XCTAssertEqual(code(run(desk)), .timedOut)
            XCTAssertFalse(desk.log.contains("back"))
            XCTAssertGreaterThan(desk.uptime, 103)
        }
    }

    /// The user clicks a third app. It becomes active a moment after its window is on top.
    func testClickOnAThirdAppIsNeverUndone() {
        // During the time in front, and while Muse does not let go.
        for isLate in [false, true] {
            for delay in [0.005, 0.05, 0.25] {
                let desk = Desk()
                var clicked: TimeInterval?
                desk.onPause = {
                    if isLate, clicked == nil, $0.log.contains("back") { ($0.front, $0.active) = (Self.muse, true) }
                    if clicked == nil, $0.uptime > (isLate ? 100.5 : 100.1) { (clicked, $0.front, $0.active) = ($0.uptime, 30, true) }
                    if let clicked, $0.uptime >= clicked + delay { $0.active = false }
                }
                guard case .done = run(desk) else { return XCTFail() }
                XCTAssertEqual(desk.front, 30, "\(isLate) \(delay)")
                XCTAssertEqual(desk.log.filter { $0 == "back" }.count, isLate ? 1 : 0)
            }
        }
        // From one app to the next: each one gets its time.
        let twice = Desk()
        twice.onPause = {
            if $0.uptime > 100.1 { ($0.front, $0.active) = ($0.uptime < 100.3 ? 30 : 40, $0.uptime < 100.5) }
        }
        guard case .done = run(twice) else { return XCTFail() }
        XCTAssertEqual(twice.front, 40)
        XCTAssertFalse(twice.log.contains("back"))
    }

    /// The next key would land in Muse. That is no success, and Muse must not come to the front once more.
    func testHandBackThatNeverWorksIsAFailure() {
        for third in [nil, 30] as [pid_t?] {
            func stuck() -> Desk {
                let desk = Desk()
                desk.onPause = { if $0.log.contains("back") { ($0.front, $0.active) = (third ?? Self.muse, true) } }
                return desk
            }
            let desk = stuck()
            XCTAssertEqual(code(run(desk)), .cannotGiveBack)
            XCTAssertGreaterThan(desk.log.filter { $0 == "back" }.count, 5)
            XCTAssertLessThan(desk.uptime, 103.5)

            let draft = stuck()
            draft.hasDraft = true
            XCTAssertEqual(code(run(draft)), .foreignDraft)
        }
        let result = tries([.flash], .failed(AgentFailure(.cannotGiveBack)))
        XCTAssertEqual(result.outcome, .failed(AgentFailure(.cannotGiveBack)))
        XCTAssertEqual(result.holds.count, 1)
    }

    func testMuseInFrontAlready() {
        let desk = Desk()
        desk.front = Self.muse
        XCTAssertEqual(run(desk), .done(0))
        XCTAssertEqual(desk.log, ["nudge"])
    }

    /// A click on the empty desktop: Muse's window is still the top one, but the Finder is active.
    func testMuseOnTopButNotActive() {
        let desk = Desk()
        (desk.front, desk.active) = (Self.muse, false)
        desk.onPause = { if $0.log.contains("raise") { $0.active = nil } }
        guard case .done = run(desk) else { return XCTFail() }
        XCTAssertEqual(desk.log, ["nudge", "raise", "back"])
        XCTAssertEqual(desk.front, Self.other)
    }

    /// A key ends it before Muse is active. Then it still becomes active, after the first hand-back.
    func testLateMuseDoesNotKeepTheKeyboardOfAWindowlessApp() {
        for (front, comes) in [(Self.muse, 100.1), (Self.muse, 100.5), (nil, 100.1), (nil, 100.5)] {
            let desk = Desk()
            (desk.isShown, desk.front, desk.active) = (front != nil, front, false)
            desk.onPause = {
                if $0.uptime >= 100.03, $0.lastKey == 0 { $0.lastKey = $0.uptime }
                if $0.uptime >= comes, $0.active == false { ($0.front, $0.active) = (Self.muse, nil) }
            }
            XCTAssertEqual(code(run(desk)), .userIsActive)
            for _ in 0..<50 { desk.pause(0.01) }
            XCTAssertFalse(desk.isMuseActive, "typing would land in Muse")
            XCTAssertEqual(desk.front, Self.other)
        }
    }

    func testDraftThatLandedInMuseIsReported() {
        for isKeySeen in [false, true] {
            let desk = Desk()
            desk.onPause = {
                guard $0.uptime > 100.1, !$0.hasDraft else { return }
                $0.hasDraft = true
                if isKeySeen { $0.lastKey = $0.uptime }
            }
            XCTAssertEqual(code(run(desk)), .foreignDraft)
            XCTAssertEqual(desk.front, Self.other)
        }
    }

    /// The wake must not pull the user out of a full screen, twice.
    func testNoAutomaticWakeInFullScreen() {
        let desk = Desk()
        desk.isFullScreen = true
        XCTAssertEqual(run(desk, automatic: true), .waiting(.fullScreen))
        XCTAssertEqual(desk.log, [], "no input either")
    }

    /// "Reconnect": the user wants it.
    func testUserMayLeaveFullScreen() {
        for changesSpace in [true, false] {
            let desk = Desk()
            (desk.isFullScreen, desk.isShown, desk.changesSpace) = (true, false, changesSpace)
            guard case .done = run(desk) else { return XCTFail() }
            // Open behind it or closed, nobody can tell. So it stays.
            XCTAssertEqual(desk.log, ["nudge", "open", "back"])
            // Out of the Dock, that is certain, also where the list does not show it any more.
            let minimised = Desk()
            (minimised.isFullScreen, minimised.isShown, minimised.isMinimised, minimised.changesSpace) = (true, false, true, changesSpace)
            guard case .done = run(minimised) else { return XCTFail() }
            XCTAssertEqual(minimised.log, ["nudge", "open", "back", "minimise"])
        }
    }

    func testWindowOnAnotherDesktopStaysOpen() {
        let desk = Desk()
        (desk.isShown, desk.changesSpace) = (false, true)
        guard case .done = run(desk) else { return XCTFail() }
        XCTAssertEqual(desk.log, ["nudge", "open", "back"])
    }

    /// The screen would slide there and back. Only the user's own button may do that.
    func testOpenOnAnotherDesktopIsNotWokenByItself() {
        let desk = Desk()
        (desk.isShown, desk.isOnOtherDesktop) = (false, true)
        XCTAssertEqual(run(desk, automatic: true), .waiting(.otherDesktop))
        XCTAssertEqual(desk.log, [], "nothing was shown, no input either")
        // Closed or in the Dock: it comes up on this desktop.
        desk.isMinimised = true
        guard case .done = run(desk, automatic: true) else { return XCTFail() }

        XCTAssertEqual(
            WakeRule(idle: 99, isOnOtherDesktop: true).refusal(isAutomatic: true, sinceFlash: nil, keyIdle: 0),
            .waiting(.otherDesktop, retryAfter: 15))
        XCTAssertNil(WakeRule(isOnOtherDesktop: true).refusal(isAutomatic: false, sinceFlash: nil, keyIdle: 0))
        XCTAssertNotNil(WakeRule(idle: 99, isOnOtherDesktop: true).wait)
    }

    /// The other app has a window on a second display as well, so the list does not tell that the desktop changed.
    func testButtonLeavesTheWindowOnTheOtherDesktopOpen() {
        let desk = Desk()
        (desk.isShown, desk.isOnOtherDesktop) = (false, true)
        guard case .done = run(desk) else { return XCTFail() }
        XCTAssertEqual(desk.log, ["nudge", "open", "back"])
    }

    /// The Finder on an empty desktop: no window is in front, but it has the keyboard.
    func testKeyboardGoesBackToAnAppWithoutWindow() {
        for isAutomatic in [false, true] {
            let desk = Desk()
            (desk.isShown, desk.front) = (false, nil)
            guard case .done = run(desk, automatic: isAutomatic) else { return XCTFail() }
            XCTAssertEqual(desk.log, ["nudge", "open", "back", "close"])
        }
        // The user has turned to another app meanwhile.
        let left = Desk()
        (left.isShown, left.front) = (false, nil)
        left.onPause = { if $0.uptime > 100.2 { $0.front = 30 } }
        _ = run(left)
        XCTAssertFalse(left.log.contains("back"))
    }

    /// The user closed Muse's window, and Muse stayed the active app: nobody to give back to, so no time is lost with it.
    func testActiveMuseWithoutWindowIsClosedAtOnce() {
        for (isMinimised, last) in [(false, "close"), (true, "minimise")] {
            let desk = Desk()
            (desk.isShown, desk.isMinimised, desk.front, desk.active) = (false, isMinimised, nil, true)
            guard case .done = run(desk) else { return XCTFail() }
            XCTAssertEqual(desk.log, ["nudge", "open", last])
            XCTAssertEqual(desk.frontTime, 0.35, accuracy: 0.03)
        }
    }

    /// Muse's window on top says nothing about the active app. Duet is one, and it is never activated.
    func testWhoWasInFront() {
        func before(_ top: pid_t?, _ active: pid_t?) -> pid_t? { MuseHost.FocusReturn.before(top: top, active: active, muse: Self.muse) }
        XCTAssertEqual(before(Self.other, Self.muse), Self.other)
        XCTAssertEqual(before(Self.muse, Self.muse), Self.muse)
        XCTAssertEqual(before(nil, Self.muse), Self.muse, "its window was closed, nobody else has the keyboard")
        for active in [Self.other, nil] {
            XCTAssertNil(before(Self.muse, active))
            XCTAssertNil(before(nil, active))
        }
        for (before, isAlive, can) in [(nil, false, false), (nil, true, true), (Self.other, false, false), (Self.muse, false, true)]
            as [(pid_t?, Bool, Bool)]
        {
            XCTAssertEqual(MacDesk.canGiveBack(before: before, muse: Self.muse, isAlive: isAlive), can)
        }
    }

    func testReasonsThatLast() {
        func refusal(_ rule: WakeRule, automatic: Bool = true) -> PrepareOutcome? {
            rule.refusal(isAutomatic: automatic, sinceFlash: nil, keyIdle: 0)
        }
        XCTAssertEqual(
            refusal(WakeRule(pace: .watching, isFullScreen: true)), .waiting(.fullScreen, retryAfter: 15), "said while the panel is open")
        XCTAssertEqual(refusal(WakeRule(pace: .watching, canGiveBack: false)), .waiting(.frontApp, retryAfter: 15))
        XCTAssertNil(refusal(WakeRule(isFullScreen: true), automatic: false))
        XCTAssertNotNil(WakeRule(idle: 99, isFullScreen: true).wait)
    }
}

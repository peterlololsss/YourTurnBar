import AgentCore
import AXKit
import XCTest
@testable import DotAgent

/// A Dot made of values. Time passes only in `pause`.
final class FakeDot: DotDriver, @unchecked Sendable {
    var clock: TimeInterval = 1000
    var trusted = true, chatGPT = true, pids: [pid_t] = [7]
    var windows: [DotWindow] = []
    var keyboard = false
    var itemLabel: String? = "Dot"
    var sound = DotAudio()
    var idle: TimeInterval = 100
    var isWarm = true, isComplete = true
    var draft = ""
    /// Everything in the transcript and the pop-up.
    var content: [DotElement] = []
    var sections: [[UInt64]] = []
    /// Send lights up when the composer holds text.
    var acceptsText = true
    var writeWorks = true
    var onSend: (FakeDot) -> Void = { $0.draft = "" }
    var onPress: (FakeDot, DotElement) -> Void = { _, _ in }
    var onFlash: (FakeDot, DotFlash) -> DotFlashResult = { dot, _ in
        dot.isWarm = true
        dot.acceptsText = true
        return DotFlashResult(opened: true, visibleSeconds: 0.1, keyboardSeconds: 0.8)
    }
    var events: [(at: TimeInterval, run: (FakeDot) -> Void)] = []
    private(set) var sendPresses: [String] = []
    private(set) var pressed: [String] = []
    private(set) var writes: [String] = []
    private(set) var flashes: [DotFlash] = []
    private(set) var opened: [URL] = []
    private(set) var recoveries = 0

    var uptime: TimeInterval { clock }
    func pause(_ seconds: TimeInterval) {
        clock += seconds
        let due = events.filter { $0.at <= clock }
        events.removeAll { $0.at <= clock }
        due.forEach { $0.run(self) }
    }
    func after(_ seconds: TimeInterval, _ run: @escaping (FakeDot) -> Void) { events.append((clock + seconds, run)) }
    func date() -> Date { Date(timeIntervalSinceReferenceDate: clock) }
    var gesture: UserGesture { UserGesture(at: date()) }

    func isTrusted() -> Bool { trusted }
    func hasPrivateAPI() -> Bool { true }
    func isChatGPTRunning() -> Bool { chatGPT }
    func helpers() -> [pid_t] { pids }
    func isAlive(_ pid: pid_t) -> Bool { pids.contains(pid) }
    func shownWindows(_ pid: pid_t) -> [DotWindow] { windows }
    var keyboardAnswer: Bool?? = .none
    func holdsKeyboard(_ pid: pid_t) -> Bool? { keyboardAnswer ?? keyboard }
    func label(_ pid: pid_t) -> String? { itemLabel }
    /// nil = not known, as if we had seen the start.
    var helperAge: TimeInterval?
    func age(_ pid: pid_t) -> TimeInterval? { helperAge }
    func audio(_ pid: pid_t) -> DotAudio { sound }
    func idleSeconds() -> TimeInterval { idle }
    var fullScreen = false
    /// The answers of the next looks, before `fullScreen` counts.
    var fullScreenLooks: [Bool] = []
    func isFullScreen() -> Bool { fullScreenLooks.isEmpty ? fullScreen : fullScreenLooks.removeFirst() }
    /// Controls that are missing in the tree.
    var hidden: Set<String> = []
    /// Seconds that one scan takes.
    var scanTime: TimeInterval = 0
    private(set) var scanLimits: [TimeInterval] = []
    /// Whether all ids were tried, one per scan.
    var fullScans: [Bool] = []
    /// Like the real driver: a scan that is not full finds nothing far above the highest known id, and still ends as complete.
    var hidesFarIDs = false
    private(set) var highestID: UInt64 = 0
    func scan(_ pid: pid_t, full: Bool, limit: TimeInterval, isCancelled: @escaping () -> Bool) -> DotScan {
        scanLimits.append(limit)
        fullScans.append(full)
        if scanTime > 0 {
            pause(min(scanTime, limit))
            if scanTime > limit { return DotScan(elements: [], isComplete: false) }
        }
        guard !pids.isEmpty else { return DotScan(elements: [], isComplete: false) }
        var controls = isWarm ? Shape.controls(draft) : []
        if let index = controls.firstIndex(where: { $0.node.label == "Send" }) {
            controls[index].node.isEnabled = !draft.isEmpty && acceptsText
        }
        controls.removeAll { hidden.contains($0.node.label) }
        let end = hidesFarIDs ? LiveDotDriver.lastID(full: full, highest: highestID) : .max
        let found = (controls + content).filter { $0.id < end }
        if hidesFarIDs { highestID = max(highestID, found.map(\.id).max() ?? 0) }
        var scan = Shape.scan(found, complete: isComplete)
        scan.sections = sections
        return scan
    }
    func text(of element: DotElement) -> String? {
        guard !pids.isEmpty else { return nil }
        return element.isSettable ? draft : content.first { $0.id == element.id }?.node.text
    }
    func isEnabled(_ element: DotElement) -> Bool? {
        guard !pids.isEmpty else { return nil }
        return element.node.label == "Send" ? !draft.isEmpty && acceptsText : element.node.isEnabled
    }
    var pressCode = AXCode(rawValue: -25200)
    func canPress(_ element: DotElement) -> Bool { true }
    func write(_ text: String, to element: DotElement) -> AXCode {
        writes.append(text)
        if writeWorks { draft = text }
        return .success
    }
    func press(_ element: DotElement) -> AXCode {
        if element.node.label == "Send" {
            sendPresses.append(draft)
            onSend(self)
        } else {
            pressed.append(element.node.label)
            onPress(self, element)
        }
        return pressCode
    }
    func flash(_ pid: pid_t, _ plan: DotFlash) -> DotFlashResult {
        flashes.append(plan)
        let label = itemLabel
        var result = onFlash(self, plan)
        if result.label == nil { result.label = label }
        return result
    }
    private(set) var openPresses: [DotFlash] = []
    var onOpenPress: (FakeDot, DotFlash) -> DotFlashResult = { _, _ in DotFlashResult(opened: true, press: .success, closed: false) }
    func pressInOpenPanel(_ pid: pid_t, _ plan: DotFlash) -> DotFlashResult {
        openPresses.append(plan)
        return onOpenPress(self, plan)
    }
    private(set) var recoveriesWithoutKeys = 0
    var canCloseWithoutKeys = true
    func recover(_ pid: pid_t, keepsDictation: Bool) -> Bool {
        if keepsDictation {
            recoveriesWithoutKeys += 1
            if !canCloseWithoutKeys { return false }
        } else {
            recoveries += 1
        }
        windows = []
        return true
    }
    func open(_ url: URL) -> Bool { opened.append(url); return true }
    var full: Bool? = true
    func showsFullTranscript() -> Bool? { full }
    func setShowsFullTranscript(_ on: Bool) -> Bool { full = on; return true }

    static let popUp = [DotWindow(number: 5, isOnDisplay: true)]
    func showReply(_ text: String, id: UInt64 = 500) {
        windows = Self.popUp
        itemLabel = "Dot, unread messages"
        let last = content.last { $0.node.role == "AXTextArea" }
        var row = Shape.row(id, text, row: last?.row)
        row.top = last?.top.map { $0 + 200 }
        content.append(row)
        content.append(Shape.button(9000, text, size: CGSize(width: 340, height: 60)))
    }
    /// The Dot's own mark of the chosen answer on this button.
    func mark(_ button: DotElement) {
        var mark = button
        mark.id += 10_000
        mark.node = AXNode("AXStaticText", text: button.node.label, size: button.node.size)
        content.append(mark)
    }
    func hidePopUp() {
        windows = []
        itemLabel = "Dot, 1 unread message"
        content.removeAll { $0.id == 9000 }
    }
    func showCard(_ labels: [String] = ["A", "B"]) {
        content = Shape.request(200, "Which one?", labels)
    }
}

/// A test that waits for something that never comes stops the run with its name, instead of blocking it.
class TimedTestCase: XCTestCase {
    private var watchdog: DispatchWorkItem?
    override func setUp() {
        super.setUp()
        let name = name
        let item = DispatchWorkItem { fatalError("\(name) did not finish within 60 s") }
        watchdog = item
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 60, execute: item)
    }
    override func tearDown() {
        watchdog?.cancel()
        super.tearDown()
    }
}

final class DotAgentTests: TimedTestCase {
    private let dot = FakeDot()
    private lazy var agent = DotAgent(driver: dot)

    private func latest() async -> AgentReading {
        for await reading in agent.readings() { return reading }
        fatalError("no reading")
    }
    private func read() async -> AgentReading {
        await agent.refresh()
        return await latest()
    }
    private func send(_ text: String = "hello", _ permission: SideEffectPermission = .invisibleOnly) async -> SendOutcome {
        await agent.send(OutgoingMessage(text: text), permission: permission)
    }
    private func code(_ outcome: SendOutcome) -> AgentFailure.Code? {
        switch outcome {
        case .sent: return nil;
        case .notSent(let f), .uncertain(let f): return f.code
        }
    }

    // MARK: States

    func testProblemsHaveTheirOwnReason() async {
        dot.trusted = false
        var reading = await read()
        XCTAssertEqual(reading.link, .unreadable(.noPermission))
        dot.trusted = true
        dot.pids = []
        reading = await read()
        XCTAssertEqual(reading.link, .unreadable(.helperNotRunning))
        XCTAssertTrue(reading.functions.contains { $0.id == .restoreVendorIcon })
        dot.chatGPT = false
        reading = await read()
        XCTAssertEqual(reading.link, .unreadable(.notRunning))
        XCTAssertNil(reading.messages)
        XCTAssertNil(reading.cards)
    }

    func testColdIsNotQuiet() async {
        dot.isWarm = false
        let reading = await read()
        XCTAssertEqual(reading.link, .partial(.needsWarmUp))
        XCTAssertEqual(reading.sendGate, .locked(.needsWarmUp))
        XCTAssertNil(reading.messages)
        XCTAssertNil(reading.cards)
    }

    func testIncompleteScanIsNotEmpty() async {
        dot.showCard()
        dot.isComplete = false
        let reading = await read()
        XCTAssertEqual(reading.link, .partial(.timedOut))
        XCTAssertNil(reading.messages)
        XCTAssertNil(reading.cards)
        XCTAssertEqual(reading.sendGate, .unavailable)
    }

    func testUnreadWithoutText() async {
        dot.itemLabel = "Dot, 1 unread message"
        let reading = await read()
        XCTAssertEqual(reading.vendorUnread, .some)
        XCTAssertNil(reading.messages)
        XCTAssertEqual(reading.sendGate, .open)
    }

    func testForeignDraft() async {
        dot.draft = "from the user"
        let reading = await read()
        XCTAssertEqual(reading.sendGate, .locked(.blocked(.foreignDraft)))
        let outcome = await send()
        XCTAssertEqual(outcome, .notSent(AgentFailure(.foreignDraft)))
        XCTAssertEqual(dot.draft, "from the user")
        XCTAssertEqual(dot.writes, [])
    }

    func testCallAndPanel() async {
        dot.itemLabel = "Dot, voice call"
        dot.isWarm = false
        var reading = await read()
        guard case .inCall = reading.activity else { return XCTFail("no call") }
        XCTAssertEqual(reading.sendGate, .unavailable)
        XCTAssertTrue(reading.functions.contains { $0.id == .endCall })
        dot.itemLabel = "Dot"
        dot.isWarm = true
        dot.windows = FakeDot.popUp
        dot.keyboard = true
        reading = await read()
        XCTAssertEqual(reading.sendGate, .locked(.blocked(.vendorWindowOnScreen)))
        XCTAssertEqual(reading.blockers, [.vendorWindowOnScreen])
    }

    /// Measured: 398 was the highest id in use, and all 14 000 were tried every 5 s with the panel open.
    func testAllIDsOnlyAfterAChange() async {
        await agent.setPace(.watching)
        for _ in 0..<130 {
            dot.clock += 1
            await agent.lookAgain()
        }
        dot.fullScans = []
        // As often as before, but not as deep.
        for _ in 0..<60 {
            dot.clock += 1
            await agent.lookAgain()
        }
        XCTAssertEqual(dot.fullScans, Array(repeating: false, count: 12))
        for _ in 0..<300 {
            dot.clock += 1
            await agent.lookAgain()
        }
        XCTAssertEqual(dot.fullScans.filter { $0 }.count, 1)
        dot.fullScans = []
        dot.itemLabel = "Dot, unread messages"
        dot.clock += 2
        await agent.lookAgain()
        XCTAssertEqual(dot.fullScans.first, true)
        dot.fullScans = []
        await agent.refresh()
        XCTAssertEqual(dot.fullScans.first, true)
    }

    /// Lets the agent look once a second until the time has come for all ids, and stops right after it.
    private func quiet(until isDone: (Bool) -> Bool = { $0 }) async {
        for _ in 0..<1000 {
            dot.fullScans = []
            dot.clock += 1
            await agent.lookAgain()
            if let last = dot.fullScans.last, isDone(last) { return }
        }
        XCTFail("no such scan")
    }

    /// The group of `Shape.request` has an id above 50 000, which only the real driver finds as a parent.
    private func request(_ id: UInt64) -> [DotElement] {
        Shape.request(id, "Which one?", ["A", "B"]).map { element in
            var element = element
            if element.id >= 50_000 { element.id = id + 10 } else { element.bubble = id + 10 }
            return element
        }
    }

    func testCardDrawnAnewFarAboveIsNotGone() async {
        dot.hidesFarIDs = true
        dot.content = request(200)
        await agent.setPace(.watching)
        for _ in 0..<130 {
            dot.clock += 1
            await agent.lookAgain()
        }
        await quiet()
        let before = await latest()
        XCTAssertEqual(before.cards?.count, 1)
        dot.content = request(dot.highestID + 2500)
        for _ in 0..<20 {
            dot.clock += 1
            await agent.lookAgain()
            let reading = await latest()
            XCTAssertNotEqual(reading.cards, [])
        }
        let after = await latest()
        XCTAssertEqual(after.cards?.count, 1)
    }

    /// The mark was on before, so it is no change. What it stands for appears far above.
    func testUnexplainedMarkLooksEverywhere() async {
        dot.hidesFarIDs = true
        dot.itemLabel = "Dot, unread messages"
        await agent.setPace(.watching)
        for _ in 0..<130 {
            dot.clock += 1
            await agent.lookAgain()
        }
        dot.content = request(dot.highestID + 2500)
        for _ in 0..<6 {
            dot.clock += 1
            await agent.lookAgain()
        }
        let reading = await latest()
        XCTAssertEqual(reading.cards?.count, 1)
    }

    func testInterruptedFullScanIsRepeated() async {
        await agent.setPace(.watching)
        for _ in 0..<130 {
            dot.clock += 1
            await agent.lookAgain()
        }
        await quiet()
        // The next one with all ids gets no answer.
        await quiet(until: { !$0 })
        dot.clock += 300
        dot.isComplete = false
        await quiet()
        dot.isComplete = true
        dot.fullScans = []
        for _ in 0..<5 where dot.fullScans.isEmpty {
            dot.clock += 1
            await agent.lookAgain()
        }
        XCTAssertEqual(dot.fullScans.first, true)
        // Only until one is through.
        for _ in 0..<5 {
            dot.clock += 1
            await agent.lookAgain()
        }
        await quiet(until: { !$0 })
    }

    func testLastID() {
        XCTAssertEqual(LiveDotDriver.lastID(full: false, highest: 0), 14_000)
        XCTAssertEqual(LiveDotDriver.lastID(full: true, highest: 398), 14_000)
        XCTAssertEqual(LiveDotDriver.lastID(full: false, highest: 398), 2398)
        XCTAssertEqual(LiveDotDriver.lastID(full: false, highest: 13_500), 14_000)
    }

    func testPanelLeftOffScreenIsBroughtBack() async {
        dot.windows = [DotWindow(number: 5, isOnDisplay: false)]
        dot.keyboard = true
        _ = await read()
        XCTAssertEqual(dot.recoveries, 0)
        dot.clock += 6
        _ = await read()
        XCTAssertEqual(dot.recoveries, 1)
    }

    // MARK: Messages

    func testReplyIsReportedAsArrivalOnce() async {
        let stream = agent.readings()
        _ = await read()
        dot.showReply("done")
        _ = await read()
        _ = await read()
        dot.hidePopUp()
        let last = await read()
        XCTAssertEqual(last.messages?.messages.map(\.text), ["done"])
        XCTAssertEqual(last.messages?.newArrival, false)
        await agent.stop()
        var arrivals = 0, authors = Set<MessageAuthor>()
        for await reading in stream {
            if reading.messages?.newArrival == true {
                arrivals += 1
                authors.formUnion(reading.messages?.messages.map(\.author) ?? [])
            }
            if reading == last { break }
        }
        XCTAssertEqual(arrivals, 1)
        XCTAssertEqual(authors, [.agent])
    }

    func testTextThatStillGrowsIsLeftOut() async {
        dot.content = [Shape.row(500, "half")]
        dot.after(0.1) { $0.content = [Shape.row(500, "half done")] }
        let store = DotReplyTests.Stored(agent)
        for _ in 0..<2 {
            await agent.refresh()
            await store.take(from: agent)
        }
        XCTAssertEqual(store.texts, ["half done"])
        // It never stands still: nothing to report.
        for round in 0..<40 { dot.after(Double(round) * 0.1) { $0.content = [Shape.row(500, "half done \(round)")] } }
        dot.pause(0.05)
        await agent.refresh()
        await store.take(from: agent)
        XCTAssertNil(store.readings.last?.messages)
        XCTAssertEqual(store.texts, ["half done"])
    }

    // MARK: Sending

    func testSendAndGate() async {
        let outcome = await send()
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(dot.sendPresses, ["hello"])
        dot.content = [Shape.row(490, "hello")]
        var reading = await read()
        guard case .locked(.awaitingReply) = reading.sendGate else { return XCTFail("\(reading.sendGate)") }
        guard case .working = reading.activity else { return XCTFail("not working") }
        XCTAssertEqual(reading.messages?.messages.first?.author, .user)
        dot.clock += 4
        dot.showReply("done")
        reading = await read()
        guard case .locked(.awaitingReply) = reading.sendGate else { return XCTFail("open during the pop-up") }
        // The reply was read. What is still in the way is the pop-up: the panel tells the two apart by this.
        XCTAssertEqual(reading.activity, .idle)
        XCTAssertEqual(reading.blockers, [.vendorWindowOnScreen])
        dot.hidePopUp()
        reading = await read()
        XCTAssertEqual(reading.sendGate, .open)
        XCTAssertEqual(reading.activity, .idle)
    }

    func testTextThatStaysIsTakenBack() async {
        dot.onSend = { _ in }
        let outcome = await send()
        guard case .notSent = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(dot.sendPresses.count, 1)
        XCTAssertEqual(dot.draft, "")
    }

    func testVendorQuitsDuringSendIsNeverSent() async {
        dot.onSend = { $0.pids = [] }
        var outcome = await send()
        guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(dot.sendPresses.count, 1)

        dot.pids = [8]
        dot.draft = ""
        dot.onSend = { dot in
            dot.after(0.05) {
                $0.pids = []; $0.draft = ""
            }
        }
        outcome = await send()
        guard case .uncertain = outcome else { return XCTFail("\(outcome)") }

        dot.pids = [9]
        dot.draft = ""
        dot.writeWorks = false
        dot.after(0.5) { $0.pids = [] }
        outcome = await send()
        guard case .notSent = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(dot.sendPresses.count, 2)
    }

    func testChangedInputAfterPressIsUncertain() async {
        dot.onSend = { $0.draft = "something else" }
        let outcome = await send()
        guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(dot.draft, "something else")
    }

    func testLockedSend() async {
        dot.acceptsText = false
        let outcome = await send()
        XCTAssertEqual(code(outcome), .controlDisabled)
        XCTAssertEqual(dot.sendPresses, [])
        XCTAssertEqual(dot.draft, "")
        XCTAssertEqual(dot.flashes.count, 0)
        let second = await send("hello", .briefFlash(dot.gesture))
        XCTAssertEqual(second, .sent)
        XCTAssertEqual(dot.flashes.count, 1)
        XCTAssertEqual(dot.sendPresses, ["hello"])
    }

    func testColdSendNeedsPermissionForTheFlash() async {
        dot.isWarm = false
        let first = await send()
        XCTAssertEqual(code(first), .needsWarmUp)
        XCTAssertEqual(dot.flashes.count, 0)
        let second = await send("hello", .briefFlash(dot.gesture))
        XCTAssertEqual(second, .sent)
        XCTAssertEqual(dot.flashes.count, 1)
    }

    func testNoSendWhileADotWindowIsShown() async {
        dot.windows = FakeDot.popUp
        let outcome = await send()
        XCTAssertEqual(code(outcome), .vendorWindowOnScreen)
        XCTAssertEqual(dot.writes, [])
    }

    // MARK: Cards

    private func answer(_ card: ActionCard, _ option: String = "0") async -> ActionOutcome {
        await agent.answer(CardAnswer(card: card, optionID: option, gesture: dot.gesture))
    }

    func testCardPressIsProvenBySending() async throws {
        dot.showCard()
        let shown = await read()
        let card = try XCTUnwrap(shown.cards?.first)
        dot.onPress = { dot, _ in
            dot.after(0.5) { $0.content.append(DotElement(id: 600, node: AXNode("AXBusyIndicator", label: "B, Sending"))) }
            dot.after(1.2) { $0.content.removeAll { $0.id == 600 } }
        }
        let outcome = await answer(card, "1")
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.pressed, ["B"])
    }

    func testCardPressProvenByReply() async throws {
        dot.showCard()
        let shown = await read()
        dot.onPress = { dot, button in
            dot.after(5) {
                $0.mark(button); $0.showReply("good")
            }
        }
        let outcome = await answer(try XCTUnwrap(shown.cards?.first))
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.pressed, ["A"])
    }

    func testCardPressWithoutProofIsUncertain() async throws {
        dot.showCard()
        let shown = await read()
        let outcome = await answer(try XCTUnwrap(shown.cards?.first))
        guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(dot.pressed, ["A"])
    }

    /// The helper answers so slowly that every scan hits its limit.
    func testCardPressOnASlowHelperEnds() async throws {
        dot.showCard()
        let shown = await read()
        dot.onPress = { dot, _ in
            dot.scanTime = 5; dot.isComplete = false
        }
        let start = dot.clock
        let outcome = await answer(try XCTUnwrap(shown.cards?.first))
        guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
        XCTAssertLessThan(dot.clock - start, 30)
    }

    func testChangedOrHiddenCardIsNotPressed() async throws {
        dot.showCard()
        let shown = await read()
        let card = try XCTUnwrap(shown.cards?.first)
        dot.content[1].node.text = "Something else?"
        var outcome = await answer(card)
        XCTAssertEqual(outcome, .notDone(AgentFailure(.cardChanged)))
        dot.content = []
        outcome = await answer(card)
        XCTAssertEqual(outcome, .notDone(AgentFailure(.cardGone)))
        dot.showCard()
        dot.isComplete = false
        outcome = await answer(card)
        XCTAssertEqual(outcome, .notDone(AgentFailure(.cannotRead)))
        dot.isComplete = true
        // The panel, not the pop-up.
        dot.keyboard = true
        dot.windows = FakeDot.popUp
        outcome = await answer(card)
        XCTAssertEqual(outcome, .notDone(AgentFailure(.vendorWindowOnScreen)))
        dot.windows = []
        dot.keyboard = false
        outcome = await agent.answer(CardAnswer(card: card, optionID: "0", gesture: UserGesture(at: dot.date().addingTimeInterval(-60))))
        XCTAssertEqual(outcome, .notDone(AgentFailure(.gestureExpired)))
        XCTAssertEqual(dot.pressed, [])
    }

    // MARK: Warm-up

    func testAutomaticWarmUpWaitsForAQuietMoment() async {
        dot.isWarm = false
        func isDeferred() async -> Bool { if case .deferred = await agent.prepare(.automatic) { return true } else { return false } }
        dot.idle = 5
        var waits = await isDeferred()
        XCTAssertTrue(waits)
        dot.idle = 100
        dot.sound.anyoneRecords = true
        waits = await isDeferred()
        XCTAssertTrue(waits)
        dot.sound.anyoneRecords = false
        dot.windows = FakeDot.popUp
        waits = await isDeferred()
        XCTAssertTrue(waits)
        dot.windows = []
        await agent.setPace(.watching)
        waits = await isDeferred()
        XCTAssertTrue(waits)
        XCTAssertEqual(dot.flashes.count, 0)
        await agent.setPace(.background)
        dot.clock += 10
        let outcome = await agent.prepare(.automatic)
        XCTAssertEqual(outcome, .ready(PrepareReport(visibleSeconds: 0.1, keyboardFocusSeconds: 0.8)))
        let again = await agent.prepare(.automatic)
        XCTAssertEqual(again, .notNeeded)
        XCTAssertEqual(dot.flashes.count, 1)
    }

    /// Nothing opens by itself beside a full-screen app. It costs no try, and goes on afterwards.
    func testNoAutomaticWarmUpInFullScreen() async {
        dot.isWarm = false
        await agent.refresh()
        dot.clock += 60
        dot.fullScreen = true
        // Also while the user is busy there: the reason is the full screen.
        for idle in [3.0, 100, 100, 100] {
            dot.idle = idle
            let outcome = await agent.prepare(.automatic)
            XCTAssertEqual(outcome, .waiting(.fullScreen, retryAfter: 15))
        }
        XCTAssertEqual(dot.flashes.count, 0)
        dot.fullScreen = false
        guard case .ready = await agent.prepare(.automatic) else { return XCTFail("not ready") }
        XCTAssertEqual(dot.flashes.count, 1)
    }

    func testFullScreenThatBeginsJustBeforeTheOpening() async {
        dot.isWarm = false
        await agent.refresh()
        dot.clock += 60
        dot.fullScreenLooks = [false, true]
        var outcome = await agent.prepare(.automatic)
        XCTAssertEqual(outcome, .waiting(.fullScreen, retryAfter: 15))
        XCTAssertEqual(dot.flashes.count, 0)
        // The driver looks once more, right before it presses.
        dot.onFlash = { _, _ in DotFlashResult(isHeldBack: true) }
        for _ in 0..<3 {
            outcome = await agent.prepare(.automatic)
            XCTAssertEqual(outcome, .waiting(.fullScreen, retryAfter: 15))
        }
    }

    /// Finding the panel took some seconds, and the user is back. The panel would take the keyboard.
    func testNoAutomaticOpeningOnceTheUserIsBack() {
        func begin(automatic: Bool, idle: TimeInterval, fullScreen: Bool = false) -> (result: DotFlashResult, hasOpened: Bool) {
            let dot = FakeDot()
            (dot.idle, dot.fullScreen) = (idle, fullScreen)
            var result = DotFlashResult(), hasOpened = false
            let hasBegun = dot.begin(DotFlash(offScreen: true, button: nil, endsWithUser: automatic), &result) {
                hasOpened = true; return true
            }
            XCTAssertEqual(hasBegun, hasOpened)
            return (result, hasOpened)
        }
        for idle in [0, 0.5, 19.9] {
            let back = begin(automatic: true, idle: idle)
            XCTAssertFalse(back.hasOpened, "\(idle)")
            XCTAssertEqual(back.result, DotFlashResult(isUserBack: true), "not the full screen")
            // The user's own click is input as well.
            let asked = begin(automatic: false, idle: idle, fullScreen: true)
            XCTAssertTrue(asked.hasOpened, "\(idle)")
            XCTAssertEqual(asked.result, DotFlashResult())
        }
        XCTAssertTrue(begin(automatic: true, idle: 20).hasOpened)
        XCTAssertEqual(begin(automatic: true, idle: 0, fullScreen: true).result, DotFlashResult(isHeldBack: true))
        XCTAssertFalse(begin(automatic: true, idle: 100, fullScreen: true).hasOpened)
    }

    /// The same through the agent: it waits for the next quiet moment, and that costs no try.
    func testUserWhoComesBackBeforeTheOpeningDefersIt() async {
        dot.isWarm = false
        await agent.refresh()
        dot.clock += 60
        var opened = 0
        dot.onFlash = { dot, plan in
            dot.clock += 3
            dot.idle = 0.5
            var result = DotFlashResult()
            result.opened = dot.begin(plan, &result) {
                opened += 1; dot.isWarm = true; return true
            }
            return result
        }
        for _ in 0..<3 {
            dot.idle = 100
            let outcome = await agent.prepare(.automatic)
            XCTAssertEqual(outcome, .deferred(retryAfter: 19.5), "no longer pauses, nothing was shown")
        }
        XCTAssertEqual(opened, 0)
        dot.idle = 0.5
        guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("asked for") }
        XCTAssertEqual(opened, 1)
    }

    /// The first opening drew nothing, and the second one would be on the screen.
    func testFullScreenBetweenTwoOpenings() async {
        dot.isWarm = false
        await agent.refresh()
        dot.clock += 60
        dot.onFlash = { dot, _ in
            dot.fullScreen = true
            return DotFlashResult(opened: true)
        }
        var outcome = await agent.prepare(.automatic)
        XCTAssertEqual(outcome, .waiting(.fullScreen, retryAfter: 15))
        outcome = await agent.prepare(.automatic)
        XCTAssertEqual(outcome, .waiting(.fullScreen, retryAfter: 15))
        XCTAssertEqual(dot.flashes.map(\.offScreen), [true])
        dot.fullScreen = false
        dot.onFlash = { dot, _ in
            dot.isWarm = true
            return DotFlashResult(opened: true)
        }
        guard case .ready = await agent.prepare(.automatic) else { return XCTFail("not ready") }
        XCTAssertEqual(dot.flashes.map(\.offScreen), [true, false])
    }

    func testTheUserMayPrepareInFullScreen() async {
        dot.isWarm = false
        await agent.refresh()
        dot.clock += 60
        dot.fullScreen = true
        guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("not ready") }
        XCTAssertEqual(dot.flashes.count, 1)
    }

    func testTypingDuringTheFlashIsKept() async {
        dot.isWarm = false
        dot.onFlash = { dot, _ in
            dot.isWarm = true
            dot.draft = "typed"
            return DotFlashResult(opened: true)
        }
        let outcome = await agent.prepare(.user(dot.gesture))
        XCTAssertEqual(outcome, .failed(AgentFailure(.foreignDraft)))
        let reading = await latest()
        XCTAssertEqual(reading.sendGate, .locked(.blocked(.foreignDraft)))
        XCTAssertEqual(dot.draft, "typed")
    }

    func testPanelWithoutTheExpectedControls() async {
        dot.isWarm = false
        dot.onFlash = { _, _ in DotFlashResult(opened: true) }
        var outcome = await agent.prepare(.user(dot.gesture))
        XCTAssertEqual(outcome, .failed(AgentFailure(.timedOut, detail: "no input in the panel")))
        // Off the screen first, then where the user can see it. From then on only there.
        XCTAssertEqual(dot.flashes.map(\.offScreen), [true, false])
        XCTAssertEqual(dot.flashes.map(\.needsContent), [true, true])
        dot.clock += 60
        outcome = await agent.prepare(.automatic)
        XCTAssertEqual(outcome, .failed(AgentFailure(.timedOut, detail: "no input in the panel")))
        XCTAssertEqual(dot.flashes.map(\.offScreen), [true, false, false])
        // Nobody knows of an update of ChatGPT.
        let reading = await latest()
        XCTAssertEqual(reading.link, .partial(.needsWarmUp))
        // No third one by itself, and no other text than that it did not work.
        for _ in 0..<3 {
            dot.clock += 600
            outcome = await agent.prepare(.automatic)
            XCTAssertEqual(outcome, .failed(AgentFailure(.timedOut, detail: "no input in the panel")))
        }
        XCTAssertEqual(dot.flashes.count, 3)
        // The user may try again.
        dot.onFlash = { dot, _ in
            dot.isWarm = true
            return DotFlashResult(opened: true)
        }
        guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("not ready") }
        dot.isWarm = false
        dot.clock += 60
        guard case .failed = await agent.prepare(.automatic) else { return }
        XCTFail("the count starts anew")
    }

    /// A warm Dot needs only the short opening, a cold one always the long one (after a
    /// Resume the window was there and three short openings did nothing).
    func testOnlyAWarmDotIsOpenedShortly() async {
        _ = await agent.send(OutgoingMessage(text: "a"), permission: .invisibleOnly)
        guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("not ready") }
        dot.isWarm = false
        guard case .ready = await agent.prepare(.user(dot.gesture)) else { return XCTFail("not ready") }
        XCTAssertEqual(dot.flashes.map(\.needsContent), [false, true])
        XCTAssertEqual(dot.flashes.map(\.endsWithUser), [false, false])
        XCTAssertEqual(dot.flashes.map { $0.isEnough(nil, "Dot") }, [true, true])
    }

    func testTheUserEndsAnAutomaticWarmUp() async {
        dot.isWarm = false
        dot.onFlash = { dot, plan in
            XCTAssertTrue(plan.endsWithUser)
            dot.clock += 1
            dot.idle = 0.1
            return DotFlashResult(opened: true)
        }
        await agent.refresh()
        dot.clock += 60
        var waits: [TimeInterval] = []
        for _ in 0..<3 {
            dot.idle = 100
            guard case .deferred(let seconds) = await agent.prepare(.automatic) else { return XCTFail("no failure of the Dot") }
            waits.append(seconds)
        }
        XCTAssertEqual(waits, [60, 120, 240])
        XCTAssertEqual(dot.flashes.map(\.offScreen), [true, true, true])
    }

    func testWaitingForTheContent() {
        var plan = DotFlash(offScreen: true, button: nil)
        func wait(_ drawnAfter: TimeInterval, _ change: (FakeDot) -> Void = { _ in }) -> TimeInterval {
            let dot = FakeDot(), start = dot.uptime
            change(dot)
            dot.waitForContent(plan, openedAt: start) { dot.uptime - start >= drawnAfter }
            return dot.uptime - start
        }
        XCTAssertEqual(wait(1), 0.1, accuracy: 0.01)
        plan.needsContent = true
        XCTAssertEqual(wait(0), 0, accuracy: 0.01)
        XCTAssertEqual(wait(1.3), 1.3, accuracy: 0.06)
        XCTAssertEqual(wait(60), DotFlash.contentLimit, accuracy: 0.06)
        let comesBack: (FakeDot) -> Void = { $0.after(0.5) { $0.idle = 0 } }
        XCTAssertEqual(wait(1.3, comesBack), 1.3, accuracy: 0.06)
        plan.endsWithUser = true
        XCTAssertEqual(wait(1.3, comesBack), 0.5, accuracy: 0.06)
    }

    // MARK: Functions

    private func perform(_ id: VendorFunctionID, _ value: String? = nil) async -> ActionOutcome {
        let function = VendorFunction(id: id, title: "", group: .app, isVerified: true)
        return await agent.perform(FunctionRequest(function, value: value, gesture: dot.gesture))
    }

    func testCallStartsClosedAndEndsOffScreen() async {
        dot.onPress = { dot, _ in
            dot.sound = DotAudio(chatGPTRecords: true, anyoneRecords: true); dot.itemLabel = "Dot, voice call"; dot.isWarm = false
        }
        var outcome = await perform(.startCall)
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.pressed, ["Call Robin"])
        XCTAssertEqual(dot.flashes.count, 0)
        dot.onFlash = { dot, _ in
            dot.sound = DotAudio()
            dot.itemLabel = "Dot"
            return DotFlashResult(opened: true, press: .success)
        }
        outcome = await perform(.endCall)
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.flashes.map(\.button), ["End call"])
        XCTAssertEqual(dot.flashes.map(\.offScreen), [true])
        let reading = await latest()
        XCTAssertEqual(reading.sendGate, .locked(.needsWarmUp))
    }

    func testLinksAppearanceAndSecondClick() async {
        var outcome = await perform(.openVendor)
        XCTAssertEqual(outcome, .done)
        outcome = await perform(.removeVendorIcon)
        XCTAssertEqual(outcome, .notDone(AgentFailure(.needsSecondClick)))
        XCTAssertEqual(dot.opened, [DotFunctions.dotsPage])
        outcome = await perform(.appearance, "compact")
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(dot.full, false)
    }

    func testMissingButtonIsNotDone() async {
        dot.onFlash = { _, _ in DotFlashResult(opened: true) }
        let outcome = await perform(.dismissShortcutTip)
        XCTAssertEqual(outcome, .notDone(AgentFailure(.controlNotFound)))
    }
}

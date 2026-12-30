import AgentCore
import AgentUI
import XCTest
@testable import YourTurnBar

final class ShellRulesTests: XCTestCase {
    // MARK: Hiding an agent

    private func store() -> LocalStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("YourTurnBarTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return LocalStore(folder: folder)
    }

    private func wait(_ session: AgentSession, _ matches: (AgentState) -> Bool) async -> AgentState {
        for await state in session.states() where matches(state) { return state }
        fatalError("states ended")
    }

    @MainActor
    func testHiddenAgentHasNoBackend() async {
        var made = 0
        let backend = SwitchableBackend(.duet, isShown: false) {
            made += 1; return FakeAgent(.duet, speed: 0)
        }
        let session = AgentSession(backend: backend, store: store())
        await session.start()
        await session.setPace(.watching)
        await session.refresh()
        XCTAssertEqual(made, 0)
        await backend.setShown(true)
        _ = await wait(session) { $0.link == .readable }
        XCTAssertEqual(made, 1)
        await backend.setShown(false)
        _ = await wait(session) { $0.link == .unreadable(.notConnected) }
        let sent = await session.send("x")
        XCTAssertEqual(sent, .returned(AgentFailure(.cannotRead)))
        await session.stop()
    }

    @MainActor
    func testQuickChangesNeverMakeTwoBackends() async {
        var alive: [Weak] = []
        let backend = SwitchableBackend(.muse, isShown: true) {
            XCTAssertTrue(alive.allSatisfy { $0.value == nil }, "the earlier one still exists")
            let fake = FakeAgent(.muse, speed: 0)
            alive.append(Weak(fake))
            return fake
        }
        await backend.start()
        async let a: Void = backend.setShown(false)
        async let b: Void = backend.setShown(true)
        async let c: Void = backend.setShown(false)
        async let d: Void = backend.setShown(true)
        _ = await (a, b, c, d)
        await backend.stop()
    }
    private final class Weak { weak var value: FakeAgent?; init(_ value: FakeAgent) { self.value = value } }

    @MainActor
    func testHidingWaitsForARunningSend() async {
        let backend = SwitchableBackend(.muse, isShown: true) { FakeAgent(.muse, scenario: .slowSend, speed: 0.1) }
        let session = AgentSession(backend: backend, store: store())
        await session.start()
        _ = await wait(session) { $0.send == .ready }
        let sending = Task { await session.send("hello") }
        _ = await wait(session) { if case .sending = $0.send { return true } else { return false } }
        // The session says so just before the backend has it. Hidden in between, it would come back as not sent.
        try? await Task.sleep(nanoseconds: 100_000_000)
        await backend.setShown(false)
        let result = await sending.value
        XCTAssertEqual(result, .sent)
        let state = await wait(session) { $0.link == .unreadable(.notConnected) }
        XCTAssertEqual(state.items.last { $0.text == "hello" }?.delivery, .sent)
        await session.stop()
    }

    @MainActor
    func testTheOthersKeepRunningAndTextStays() async {
        let dot = SwitchableBackend(.dot, isShown: true) { FakeAgent(.dot, scenario: .slowSend, speed: 0.1) }
        let muse = SwitchableBackend(.muse, isShown: true) { FakeAgent(.muse, scenario: .needsWarmUp, speed: 0) }
        let store = store()
        let sessions = [AgentSession(backend: dot, store: store), AgentSession(backend: muse, store: store)]
        let model = PanelModel(sessions: sessions)
        model.start()
        _ = await wait(sessions[0]) { $0.send == .ready }
        _ = await wait(sessions[1]) { $0.send == .locked(.needsWarmUp) }
        model.drafts[.muse] = "draft"
        let queued = await sessions[1].send("queued")
        XCTAssertEqual(queued, .queued)
        let sending = Task { await sessions[0].send("hello") }
        _ = await wait(sessions[0]) { if case .sending = $0.send { return true } else { return false } }

        model.hiddenAgents = [.muse]
        await PanelApp.prepareToHide(sessions[1], in: model)
        await muse.setShown(false)
        XCTAssertEqual(model.agents.map(\.id), [.dot])
        if case .uncertain = sessions[0].current.send { XCTFail("a restart made the running send uncertain") }
        let result = await sending.value
        XCTAssertEqual(result, .sent)
        XCTAssertTrue(model.hasUnsentText)

        model.hiddenAgents = []
        await muse.setShown(true)
        XCTAssertEqual(model.drafts[.muse], "queued\ndraft")
        let back = await wait(sessions[1]) { $0.link == .partial(.needsWarmUp) }
        XCTAssertEqual(back.send, .locked(.needsWarmUp))
        XCTAssertFalse(back.items.contains { $0.text == "queued" }, "it was sent by itself")
        await model.stop()
    }

    @MainActor
    func testResultIsStoredBeforeAnAgentIsHiddenOrTheAppEnds() async {
        for isQuitting in [false, true] {
            let session = AgentSession(backend: FakeAgent(.muse, scenario: .slowSend, speed: 0.1), store: store())
            let model = PanelModel(sessions: [session])
            model.start()
            _ = await wait(session) { $0.send == .ready }
            let sending = Task { await session.send("hello") }
            _ = await wait(session) { if case .sending = $0.send { return true } else { return false } }
            if isQuitting {
                let isIdle = await Quitting.settle([session], limit: 5) { false }
                XCTAssertTrue(isIdle)
            } else {
                await PanelApp.prepareToHide(session, in: model)
            }
            let isActing = await session.isActing
            XCTAssertFalse(isActing)
            XCTAssertEqual(session.current.items.last { $0.text == "hello" }?.delivery, .sent)
            _ = await sending.value
            await model.stop()
        }
    }

    @MainActor
    func testQuittingDoesNotWaitForeverForASend() async {
        let session = AgentSession(backend: FakeAgent(.muse, scenario: .slowSend, speed: 1), store: store())
        await session.start()
        _ = await wait(session) { $0.send == .ready }
        let sending = Task { await session.send("hello") }
        _ = await wait(session) { if case .sending = $0.send { return true } else { return false } }
        let start = Date()
        let isIdle = await Quitting.settle([session], limit: 0.3) { false }
        XCTAssertFalse(isIdle)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        _ = await sending.value
        await session.stop()
    }

    // MARK: Notifications

    @MainActor
    func testUnconfirmedDeliveryHasItsOwnWords() async throws {
        let session = AgentSession(backend: FakeAgent(.muse, delivery: .deliveryNotConfirmed, speed: 0), store: store())
        await session.start()
        var state = await wait(session) { $0.attention.contains { $0.kind == .failed } }
        let withCard = try XCTUnwrap(state.attention.first { $0.kind == .failed })
        XCTAssertEqual(Notifier.text(withCard, state), "Muse: delivery not confirmed")
        // The same without the "Try again" card is the same news, so it has the same key.
        state.cards = []
        let without = try XCTUnwrap(AttentionRules.derive(state).first { $0.kind == .uncertain })
        XCTAssertEqual(Notifier.text(without, state), "Muse: delivery not confirmed")
        XCTAssertEqual(Notifier.key(without, state), Notifier.key(withCard, state))
        await session.stop()
    }

    @MainActor
    func testOtherFailuresKeepTheirWords() async throws {
        let session = AgentSession(backend: FakeAgent(.muse, scenario: .failedTurn, speed: 0), store: store())
        await session.start()
        let state = await wait(session) { $0.attention.contains { $0.kind == .failed } }
        let failed = try XCTUnwrap(state.attention.first { $0.kind == .failed })
        XCTAssertEqual(Notifier.text(failed, state), "Muse: task failed")
        await session.stop()
    }

    // MARK: Quitting

    @MainActor
    func testQuittingWaitsForAnActionButNotForever() async {
        let end = Date().addingTimeInterval(0.3)
        let finished = await Quitting.waitUntilIdle(limit: 5) { Date() < end }
        XCTAssertTrue(finished)
        XCTAssertGreaterThanOrEqual(Date(), end)
        let start = Date()
        let gaveUp = await Quitting.waitUntilIdle(limit: 0.2) { true }
        XCTAssertFalse(gaveUp)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertGreaterThanOrEqual(Quitting.longestAction, 15)
    }

    @MainActor
    func testARunningFunctionCountsAsBusy() async {
        let backend = SwitchableBackend(.dot, isShown: true) { FakeAgent(.dot, speed: 1) }
        await backend.start()
        let function = VendorFunction(id: .endCall, title: "", group: .call, isVerified: true)
        let action = Task { await backend.perform(FunctionRequest(function, gesture: UserGesture())) }
        try? await Task.sleep(nanoseconds: 150_000_000)
        let during = await backend.isBusy
        XCTAssertTrue(during)
        _ = await action.value
        let after = await backend.isBusy
        XCTAssertFalse(after)
        await backend.stop()
    }

    /// While the question is open, the message can go out by itself.
    @MainActor func testQuitQuestionEndsWhenTheTextIsGone() {
        var hasText = true, count = 0
        let timer = Quitting.watch(hasText: { hasText }, gone: { count += 1 })
        RunLoop.main.add(timer, forMode: .modalPanel)
        func run(_ seconds: TimeInterval) { RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(seconds)) }
        for _ in 0..<3 { run(0.3) }
        XCTAssertEqual(count, 0)
        hasText = false
        for _ in 0..<3 { run(0.3) }
        XCTAssertEqual(count, 1, "once")
        XCTAssertFalse(timer.isValid)
        timer.invalidate()
    }

    // MARK: Focus after a flash

    func testUserWhoLeavesDuringAFlash() {
        func watch(_ steps: (inout FlashWatch) -> Void) -> Bool {
            var watch = FlashWatch()
            watch.panelOpened(front: "editor")
            watch.flash(true)
            steps(&watch)
            watch.flash(false)
            return watch.userLeft
        }
        XCTAssertFalse(watch { _ in })
        XCTAssertTrue(watch { $0.clickedOutside() })
        XCTAssertTrue(watch { $0.activated("browser") })
        // Muse shows its window and gives the focus back.
        XCTAssertFalse(
            watch {
                $0.activated("com.meta.endo"); $0.activated("editor")
            })
        XCTAssertFalse(watch { $0.activated("com.openai.sky.app") })
        XCTAssertFalse(
            watch {
                $0.clickedOutside(); $0.returned()
            })
        // Before the flash nothing is remembered.
        var watch = FlashWatch()
        watch.panelOpened(front: "editor")
        watch.activated("browser")
        watch.clickedOutside()
        watch.flash(true)
        watch.activated("browser")
        XCTAssertFalse(watch.userLeft)
    }

    // MARK: Words of the icon

    func testIconNeverClaimsMoreThanIsKnown() {
        var dot = AgentState(identity: .dot), duet = AgentState(identity: .duet)
        XCTAssertEqual(IconWords.text(.quiet, agents: [dot, duet], unknown: [dot, duet]), "Status of Dot and Duet unknown")
        dot.link = .readable
        duet.link = .readable
        XCTAssertEqual(
            IconWords.text(.quiet, agents: [dot, duet], unknown: [duet]), "No open items in the agents checked. Status of Duet unknown")
        XCTAssertEqual(
            IconWords.text(.cannotRead, agents: [dot, duet], unknown: [duet]), "No open items in the agents checked. Status of Duet unknown"
        )
        XCTAssertEqual(
            IconWords.text(.needsUser(count: 2), agents: [dot, duet], unknown: [duet]), "2 items need attention. Status of Duet unknown")
        XCTAssertEqual(IconWords.text(.news, agents: [dot, duet], unknown: []), "New reply")
        XCTAssertEqual(IconWords.text(.quiet, agents: [dot, duet], unknown: []), "Nothing needs attention")
        XCTAssertEqual(IconWords.text(.quiet, agents: [], unknown: []), "No agents shown")
    }

    // MARK: Demo folders

    func testOnlyFoldersOfEndedDemosAreRemoved() throws {
        let files = FileManager.default
        let parent = files.temporaryDirectory.appendingPathComponent("YourTurnBarTests-\(UUID().uuidString)")
        defer { try? files.removeItem(at: parent) }
        let ended = DemoFolder.make(in: parent, process: 11), alive = DemoFolder.make(in: parent, process: 22)
        let others = ["YourTurnBarDemo-\(UUID().uuidString)", "YourTurnBarDemo-11-notes", "Other-11-\(UUID().uuidString)"].map(
            parent.appendingPathComponent)
        for folder in [ended, alive] + others { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        DemoFolder.removeStale(in: parent) { $0 == 11 }
        XCTAssertFalse(files.fileExists(atPath: ended.path))
        for folder in [alive] + others { XCTAssertTrue(files.fileExists(atPath: folder.path), folder.lastPathComponent) }
        // The real check: we ourselves are running.
        let mine = DemoFolder.make(in: parent)
        try files.createDirectory(at: mine, withIntermediateDirectories: true)
        DemoFolder.removeStale(in: parent)
        XCTAssertTrue(files.fileExists(atPath: mine.path))
    }

    // MARK: Panel on another Space

    func testPanelOnAnotherSpaceIsNotHere() {
        XCTAssertEqual(PanelSight(isVisible: false, isOnActiveSpace: false), .closed)
        XCTAssertEqual(PanelSight(isVisible: false, isOnActiveSpace: true), .closed)
        XCTAssertEqual(PanelSight(isVisible: true, isOnActiveSpace: true), .here)
        XCTAssertEqual(PanelSight(isVisible: true, isOnActiveSpace: false), .elsewhere)
    }
}

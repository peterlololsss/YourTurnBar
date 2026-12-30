import AgentCore
import AgentMenus
import XCTest
@testable import DuetAgent

/// Always inject a menu here. The default one reads the real Duet.
@MainActor
private final class FakeMenu: AgentMenuAdapter {
    nonisolated(unsafe) var onChange: (() -> Void)?
    nonisolated(unsafe) var result: Result<MenuSnapshot, MenuFailure>
    nonisolated(unsafe) var answer: MenuFailure?
    nonisolated(unsafe) var isSilent = false
    nonisolated(unsafe) var pressed: [[Int]] = []

    init(_ result: Result<MenuSnapshot, MenuFailure>) { self.result = result }

    nonisolated func refresh(_ completion: @escaping (Result<MenuSnapshot, MenuFailure>) -> Void) {
        if !isSilent { DispatchQueue.main.async { completion(self.result) } }
    }
    nonisolated func perform(_ path: [Int], in shown: MenuSnapshot, completion: @escaping (MenuFailure?) -> Void) {
        // The same comparison as in DuetAdapter.dispatch.
        guard case .success(let current) = result, current == shown else { return completion(.changed) }
        pressed.append(path)
        if !isSilent { completion(answer) }
    }
}

private func menu(_ extra: [MenuRow] = [], status: String? = nil, pid: Int32 = 7) -> MenuSnapshot {
    MenuSnapshot(
        pid: pid, title: "Claude Duet", status: status,
        rows: [
            MenuRow(title: "Some state", enabled: false),
            MenuRow(title: "", enabled: false),
            MenuRow(title: "Stop Sharing", enabled: true),
            MenuRow(title: "Same", enabled: true), MenuRow(title: "Same", enabled: true),
            MenuRow(title: "More", enabled: true, children: [MenuRow(title: "Inside", enabled: true, mark: "✓")]),
            MenuRow(title: "Settings…", enabled: true),
        ] + extra)
}

@MainActor
final class DuetAgentTests: XCTestCase {
    private func latest(_ agent: DuetAgent) async -> AgentReading {
        for await reading in agent.readings() { return reading }
        fatalError("no reading")
    }

    private func function(_ path: [Int], _ agent: DuetAgent) async throws -> VendorFunction {
        let functions = await latest(agent).functions
        return try XCTUnwrap(functions.first { $0.id == .menuRow(path) })
    }

    // MARK: Menu only

    func testMenuRowsBecomeFunctions() async throws {
        let agent = DuetAgent(menu: FakeMenu(.success(menu())))
        await agent.start()
        let reading = await latest(agent)
        XCTAssertEqual(reading.functions.map(\.title), ["Some state", "Stop Sharing", "Same", "Same", "More", "Inside", "Settings…"])
        XCTAssertEqual(reading.functions.map(\.id.rawValue), ["menu.0", "menu.2", "menu.3", "menu.4", "menu.5", "menu.5.0", "menu.6"])
        XCTAssertEqual(reading.functions.map(\.control), [.label, .button, .label, .label, .label, .toggle(isOn: true), .button])
        XCTAssertEqual(reading.functions.map(\.needsSecondClick), [false, true, false, false, false, false, false])
        XCTAssertEqual(Set(reading.functions.map(\.token)).count, 1)
        XCTAssertTrue(reading.functions.last!.isVerified)
        XCTAssertFalse(reading.functions[1].isVerified)
        await agent.stop()
    }

    func testMissingConversationIsShownAsMissing() async {
        let agent = DuetAgent(menu: FakeMenu(.success(menu())))
        await agent.start()
        let reading = await latest(agent)
        XCTAssertEqual(reading.link, .readable)
        XCTAssertEqual(reading.sendGate, .unavailable)
        XCTAssertNil(reading.messages)
        XCTAssertEqual(reading.cards, [], "only says that the menu has no \"Needs you\"")
        for capability in [Capability.readMessages, .sendMessage, .answerCards, .expandDetails] {
            XCTAssertEqual(reading.capabilities[capability], .unavailable(.notConnected))
        }
        XCTAssertTrue(reading.capabilities.has(.vendorFunctions))
        let sent = await agent.send(OutgoingMessage(text: "x"), permission: .invisibleOnly)
        XCTAssertNotEqual(sent, .sent)
        await agent.stop()
    }

    func testMenuFailures() async {
        for (failure, reason) in [
            (MenuFailure.notRunning, UnreadableReason.notRunning), (.needsPermission, .noPermission),
            (.unavailable, .menuUnavailable),
        ] {
            let agent = DuetAgent(menu: FakeMenu(.failure(failure)))
            await agent.start()
            let reading = await latest(agent)
            XCTAssertEqual(reading.link, .unreadable(reason))
            XCTAssertTrue(reading.functions.isEmpty)
            XCTAssertFalse(reading.capabilities.has(.vendorFunctions))
            await agent.stop()
        }
    }

    func testStatusIsOnlyAHint() {
        XCTAssertEqual(DuetMenu.unread(menu(status: "2 new replies")), .some)
        XCTAssertEqual(DuetMenu.unread(menu(status: "Needs you")), .some)
        XCTAssertEqual(DuetMenu.unread(menu(status: "At your desk")), .unknown)
        XCTAssertEqual(DuetMenu.unread(menu()), .unknown, "no status does not mean that nobody waits")
        XCTAssertEqual(DuetMenu.functions(menu(status: "At your desk")).first?.title, "At your desk")
    }

    func testRowsThatNeedASecondClick() {
        for title in ["Stop Sharing", "Resume Sharing…", "Always Allow", "Sign Out", "Quit Claude Duet"] {
            XCTAssertTrue(DuetMenu.needsSecondClick(title), title)
        }
        for title in ["Turn Off Always Allow", "Ask Each Time", "Pause Sharing", "Settings…", "Sign In"] {
            XCTAssertFalse(DuetMenu.needsSecondClick(title), title)
        }
    }

    /// Labels of Duet's Simplified and Traditional Chinese menu, from its Localizable.loctable.
    func testChineseRowsLikeTheEnglishOnes() {
        func function(_ title: String) -> VendorFunction? { DuetMenu.functions(menu([MenuRow(title: title, enabled: true)])).last }
        for (title, twice, effect) in [
            ("停止共享", true, SideEffect.none), ("停止分享", true, .none), ("恢复共享…", true, .opensWindow), ("繼續分享…", true, .opensWindow),
            ("始终允许", true, .opensWindow), ("一律允許", true, .opensWindow), ("不再询问", true, .opensWindow), ("不再詢問", true, .opensWindow),
            ("退出登录", true, .opensWindow), ("登出", true, .opensWindow), ("退出 Claude Duet", true, .opensWindow),
            ("結束 Claude Duet", true, .opensWindow),
            ("关闭“始终允许”", false, .none), ("關閉「一律允許」", false, .none), ("每次询问", false, .none), ("每次詢問", false, .none),
            ("暂停共享", false, .none), ("暫停分享", false, .none), ("设置…", false, .opensWindow), ("Partage", false, .opensWindow),
        ] {
            XCTAssertEqual(function(title)?.needsSecondClick, twice, title)
            XCTAssertEqual(function(title)?.sideEffect, effect, title)
        }
    }

    func testChineseRowNeedsTheSecondClick() async throws {
        for title in ["停止共享", "恢复共享…", "停止分享", "繼續分享…"] {
            let fake = FakeMenu(.success(menu([MenuRow(title: title, enabled: true)])))
            let agent = DuetAgent(menu: fake)
            await agent.start()
            let row = try await function([7], agent)
            let once = await agent.perform(FunctionRequest(row, gesture: UserGesture()))
            XCTAssertEqual(once, .notDone(AgentFailure(.needsSecondClick)), title)
            XCTAssertEqual(fake.pressed, [])
            let twice = await agent.perform(FunctionRequest(row, gesture: UserGesture(), confirmedTwice: true))
            XCTAssertEqual(twice, .done, title)
            XCTAssertEqual(fake.pressed, [[7]])
            await agent.stop()
        }
    }

    func testChineseSignals() {
        for title in ["需要您处理", "待您處理"] {
            let row = MenuRow(title: title, enabled: true)
            XCTAssertEqual(DuetMenu.waiting(menu(status: title)).map(\.title), ["Needs you"], title)
            let cards = DuetMenu.waiting(menu([row]))
            XCTAssertEqual(cards.map(\.title), ["Needs you"], "the row alone: \(title)")
            XCTAssertEqual(cards.first?.handOffFunction, .menuRow([7]))
            XCTAssertEqual(DuetMenu.unread(menu(status: title)), .some)
        }
        for title in ["2 条新回复", "2 則新回覆"] {
            XCTAssertEqual(DuetMenu.unread(menu(status: title)), .some, title)
            XCTAssertEqual(DuetMenu.unread(menu([MenuRow(title: title, enabled: true)])), .some, "the row alone: \(title)")
            XCTAssertEqual(DuetMenu.waiting(menu(status: title)), [])
        }
        for title in ["项目 2 条新回复", "2 条新回复 项目", "两 条新回复", "条新回复", "需要您处理的事"] {
            XCTAssertEqual(DuetMenu.unread(menu([MenuRow(title: title, enabled: true)], status: title)), .unknown, title)
            XCTAssertEqual(DuetMenu.waiting(menu([MenuRow(title: title, enabled: true)], status: title)), [], title)
        }
    }

    func testMenuThatNeverAnswersIsNotQuiet() async {
        let fake = FakeMenu(.success(menu()))
        fake.isSilent = true
        let agent = DuetAgent(menu: fake, deadline: 0.05)
        await agent.start()
        let reading = await latest(agent)
        XCTAssertEqual(reading.link, .unreadable(.timedOut))
        await agent.stop()
    }

    func testChangeInTheMenuIsRead() async throws {
        let fake = FakeMenu(.success(menu()))
        let agent = DuetAgent(menu: fake)
        await agent.start()
        fake.result = .success(menu([MenuRow(title: "New", enabled: true)]))
        fake.onChange?()
        for await reading in agent.readings() where reading.functions.last?.title == "New" { break }
        await agent.stop()
    }

    // MARK: "Needs you"

    /// Measured: 6 rows of which 5 can be pressed, with a waiting task 8 rows of which 6 can.
    private func measured(waiting: Bool) -> MenuSnapshot {
        let rows = [
            MenuRow(title: "Open Claude Duet", enabled: true), MenuRow(title: "Verify Again…", enabled: true),
            MenuRow(title: "Stop Sharing", enabled: true), MenuRow(title: "", enabled: false),
            MenuRow(title: "Settings…", enabled: true), MenuRow(title: "Quit Claude Duet", enabled: true),
        ]
        let extra = [MenuRow(title: "Needs you", enabled: true), MenuRow(title: "", enabled: false)]
        return MenuSnapshot(
            pid: 7, title: waiting ? "Needs you" : "Claude Duet", status: waiting ? "Needs you" : nil,
            rows: (waiting ? extra : []) + rows)
    }

    func testNeedsYouBecomesACardAndGoesWithTheRow() async throws {
        let fake = FakeMenu(.success(measured(waiting: false)))
        let agent = DuetAgent(menu: fake)
        await agent.start()
        var reading = await latest(agent)
        XCTAssertEqual(reading.cards, [])
        XCTAssertNotEqual(reading.vendorUnread, .none, "no row does not mean that nobody waits")

        fake.result = .success(measured(waiting: true))
        await agent.refresh()
        reading = await latest(agent)
        let card = try XCTUnwrap(reading.cards?.first)
        XCTAssertEqual(card.kind, .handOff)
        XCTAssertEqual(card.title, "Needs you")
        XCTAssertTrue(card.options.isEmpty)
        XCTAssertEqual(card.handOffFunction, .menuRow([0]))
        XCTAssertEqual(reading.vendorUnread, .unknown, "it is a task that waits, not a new message")
        let function = try await function([0], agent)
        XCTAssertEqual(function.sideEffect, .opensWindow)
        XCTAssertTrue(function.isVerified)
        XCTAssertEqual(reading.functions.filter { $0.control != .label }.count, 6)

        fake.result = .success(measured(waiting: false))
        await agent.refresh()
        reading = await latest(agent)
        XCTAssertEqual(reading.cards, [])
        await agent.stop()
    }

    func testUnreadableMenuDoesNotClearNeedsYou() async {
        let fake = FakeMenu(.success(measured(waiting: true)))
        let agent = DuetAgent(menu: fake)
        await agent.start()
        fake.result = .failure(.unavailable)
        await agent.refresh()
        let reading = await latest(agent)
        XCTAssertEqual(reading.link, .unreadable(.menuUnavailable))
        XCTAssertNil(reading.cards)
        await agent.stop()
    }

    func testOtherSignalsAreNoCard() async {
        for status in ["2 new replies", "Draft to send", "Request ready to send"] {
            let rows = [MenuRow(title: status, enabled: true), MenuRow(title: "Needs you to know", enabled: true)]
            let agent = DuetAgent(menu: FakeMenu(.success(MenuSnapshot(pid: 7, title: "Claude Duet", status: status, rows: rows))))
            await agent.start()
            let reading = await latest(agent)
            XCTAssertEqual(reading.cards, [], status)
            await agent.stop()
        }
    }

    /// The title was seen to change about a second before the row came.
    func testTitleAloneIsAlreadyASign() async {
        var early = measured(waiting: false)
        early = MenuSnapshot(pid: 7, title: "Needs you", status: "Needs you", rows: early.rows)
        let agent = DuetAgent(menu: FakeMenu(.success(early)))
        await agent.start()
        let reading = await latest(agent)
        XCTAssertEqual(reading.cards?.count, 1)
        XCTAssertNil(reading.cards?.first?.handOffFunction)
        await agent.stop()
    }

    // MARK: Pressing a row

    func testPressesTheRowOnceAndReadsAgain() async throws {
        let fake = FakeMenu(.success(menu()))
        let agent = DuetAgent(menu: fake)
        await agent.start()
        let request = FunctionRequest(try await function([6], agent), gesture: UserGesture())
        let first = await agent.perform(request)
        let second = await agent.perform(request)
        XCTAssertEqual(first, .done)
        XCTAssertEqual(second, .notDone(AgentFailure(.gestureExpired)))
        XCTAssertEqual(fake.pressed, [[6]])
        await agent.stop()
    }

    func testChangedMenuIsRefused() async throws {
        let fake = FakeMenu(.success(menu()))
        let agent = DuetAgent(menu: fake)
        await agent.start()
        let old = try await function([6], agent)
        // Changed, and we have not noticed yet: the adapter refuses.
        fake.result = .success(menu([MenuRow(title: "New", enabled: true)]))
        let unnoticed = await agent.perform(FunctionRequest(old, gesture: UserGesture()))
        XCTAssertEqual(unnoticed, .notDone(AgentFailure(.cardChanged)))
        // Now we have read the new menu, and the token is old.
        let noticed = await agent.perform(FunctionRequest(old, gesture: UserGesture()))
        XCTAssertEqual(noticed, .notDone(AgentFailure(.cardChanged)))
        XCTAssertTrue(fake.pressed.isEmpty)
        await agent.stop()
    }

    func testRefusals() async throws {
        let fake = FakeMenu(.success(menu()))
        let agent = DuetAgent(menu: fake)
        await agent.start()
        let stop = try await function([2], agent)
        let once = await agent.perform(FunctionRequest(stop, gesture: UserGesture()))
        XCTAssertEqual(once, .notDone(AgentFailure(.needsSecondClick)))
        let old = await agent.perform(
            FunctionRequest(stop, gesture: UserGesture(at: Date(timeIntervalSinceNow: -60)), confirmedTwice: true))
        XCTAssertEqual(old, .notDone(AgentFailure(.gestureExpired)))
        let label = await agent.perform(FunctionRequest(try await function([3], agent), gesture: UserGesture()))
        XCTAssertEqual(label, .notDone(AgentFailure(.controlDisabled)))
        XCTAssertTrue(fake.pressed.isEmpty)
        let twice = await agent.perform(FunctionRequest(stop, gesture: UserGesture(), confirmedTwice: true))
        XCTAssertEqual(twice, .done)
        await agent.stop()
    }

    func testUnclearResultIsNotRepeated() async throws {
        for silent in [false, true] {
            let fake = FakeMenu(.success(menu()))
            fake.answer = .uncertain
            let agent = DuetAgent(menu: fake, deadline: 0.1)
            await agent.start()
            let request = FunctionRequest(try await function([6], agent), gesture: UserGesture())
            fake.isSilent = silent
            let outcome = await agent.perform(request)
            XCTAssertEqual(outcome, .uncertain(AgentFailure(.timedOut)))
            _ = await agent.perform(request)
            XCTAssertEqual(fake.pressed.count, 1)
            await agent.stop()
        }
    }

    func testAnEarlierRequestIsNotRepeatedAfterAnotherOne() async throws {
        let fake = FakeMenu(.success(menu([MenuRow(title: "Other", enabled: true)])))
        let agent = DuetAgent(menu: fake)
        await agent.start()
        let now = Date()
        let a = FunctionRequest(try await function([6], agent), gesture: UserGesture(at: now.addingTimeInterval(-1)))
        let b = FunctionRequest(try await function([7], agent), gesture: UserGesture(at: now))
        fake.answer = .uncertain
        let first = await agent.perform(a)
        XCTAssertEqual(first, .uncertain(AgentFailure(.timedOut)))
        fake.answer = nil
        let other = await agent.perform(b)
        XCTAssertEqual(other, .done)
        let again = await agent.perform(a)
        XCTAssertEqual(again, .notDone(AgentFailure(.gestureExpired)))
        XCTAssertEqual(fake.pressed, [[6], [7]])
        await agent.stop()
    }
}

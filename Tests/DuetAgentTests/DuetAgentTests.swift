import AgentCore
import AgentMenus
import AXKit
import XCTest
@testable import DuetAgent

/// Always inject a menu here. The default one reads the real Duet.
@MainActor
private final class FakeMenu: AgentMenuAdapter {
    nonisolated let displayName = "Duet"
    nonisolated let bundleIdentifier = "test"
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
        for conversation in [nil, UnconnectedBackend(.duet)] {
            let agent = DuetAgent(menu: FakeMenu(.success(menu())), conversation: conversation)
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

    /// Texts from Duet's Localizable.loctable.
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
        let agent = DuetAgent(menu: fake, conversation: nil, deadline: 0.05)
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

    /// Measured on 2026-12-26: 6 rows of which 5 can be pressed, with a waiting task 8 rows of which 6 can.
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
            let agent = DuetAgent(menu: fake, conversation: nil, deadline: 0.1)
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

    // MARK: With a conversation backend

    func testBothHalves() async throws {
        let talk = FakeAgent(.duet, scenario: .choiceCard, speed: 0)
        let agent = DuetAgent(menu: FakeMenu(.success(menu())), conversation: talk)
        let session = AgentSession(backend: agent, store: MemoryStore())
        await session.start()
        let state = await state(of: session) { !$0.cards.isEmpty && !$0.functions.isEmpty }
        XCTAssertEqual(state.link, .readable)
        XCTAssertTrue(state.capabilities.missing.isEmpty)
        XCTAssertTrue(state.functions.contains { $0.title == "Settings…" })

        // A menu reading in between neither removes nor renews the card.
        await agent.setPace(.watching)
        let after = await self.state(of: session) { $0.lastReadAt != state.lastReadAt }
        XCTAssertEqual(after.cards, state.cards)
        XCTAssertEqual(after.items, state.items)

        let card = try XCTUnwrap(after.cards.first).card
        let outcome = await session.answer(CardAnswer(card: card, optionID: "0", gesture: UserGesture()))
        XCTAssertEqual(outcome, .done)
        let answers = await talk.answers
        XCTAssertEqual(answers.count, 1)
        await session.stop()
    }

    func testMessageGoesThroughTheConversationBackend() async {
        let talk = FakeAgent(.duet, speed: 0)
        let agent = DuetAgent(menu: FakeMenu(.success(menu())), conversation: talk)
        await agent.start()
        let outcome = await agent.send(OutgoingMessage(text: "你好"), permission: .invisibleOnly)
        XCTAssertEqual(outcome, .sent)
        // The reading that follows from the send is out before the result returns.
        let reading = await latest(agent)
        XCTAssertTrue(reading.messages?.messages.contains { $0.text == "你好" } == true)
        await agent.stop()
    }

    func testMenuWaitCoexistsWithInlineQuestionAndClearsIndependently() async {
        let waiting = MenuRow(title: "Needs you", enabled: true)
        let native = FakeMenu(.success(menu([waiting], status: "Needs you")))
        let agent = DuetAgent(menu: native, conversation: FakeAgent(.duet, scenario: .choiceCard, speed: 0))
        let session = AgentSession(backend: agent, store: MemoryStore())
        await session.start()
        let both = await state(of: session) { $0.cards.count == 2 }
        XCTAssertEqual(Set(both.cards.map(\.card.kind)), [.choice, .handOff])

        native.result = .success(menu())
        await agent.refresh()
        let remaining = await state(of: session) { $0.cards.count == 1 }
        XCTAssertEqual(remaining.cards.first?.card.kind, .choice)
        await session.stop()
    }

    func testChannelDirectoryRequiresTheNativeChannelActions() {
        let native = ["AXPress", "Name:Open in New Window\n", "Name:Rename\n", "Name:Archive\n"]
        XCTAssertTrue(DuetChannelDirectory.isChannelRow(native))
        XCTAssertFalse(DuetChannelDirectory.isChannelRow(Array(native.dropLast())))
        XCTAssertFalse(DuetChannelDirectory.isChannelRow(Array(native.dropFirst())))
        let everything = ["AXPress", "Name:Copy Link\n", "Name:Open in New Window\n"]
        XCTAssertTrue(DuetChannelDirectory.isChannelRow(everything, isEverything: true))
        XCTAssertFalse(DuetChannelDirectory.isChannelRow(everything))
        XCTAssertEqual(DuetChannel("Test Channel")?.slug, "test-channel")
        XCTAssertEqual(DuetChannelDirectory.sidebarChannel("test-channel, New activity")?.slug, "test-channel")
        XCTAssertEqual(DuetChannelDirectory.sidebarChannel("test, 2 unread messages")?.slug, "test")
        XCTAssertNil(DuetChannelDirectory.sidebarChannel("test, Unrecognized action"))
        XCTAssertEqual(DuetChannel("测试 频道")?.slug, "测试-频道")
        XCTAssertNil(DuetChannel("../a"))
    }

    func testDuetComposerChecksTheExactPinnedChannel() {
        XCTAssertTrue(DuetWindow.isComposer("Message #\u{2060}test-channel", channel: "test-channel"))
        XCTAssertFalse(DuetWindow.isComposer("Message #everything", channel: "test-channel"))
        XCTAssertTrue(DuetWindow.isComposer("Message Claude Duet", channel: "everything"))
        XCTAssertTrue(DuetWindow.isComposer("Message Claude Duet", channel: "Everything"))
        XCTAssertFalse(DuetWindow.isComposer("Message Claude Duet", channel: "test-channel"))
        XCTAssertFalse(DuetWindow.isComposer("Message #test-channel-copy", channel: "test-channel"))
        XCTAssertFalse(DuetWindow.isComposer("Message #testchannel", channel: "test-channel"))
    }

    func testChannelNavigationUsesOnlyTheExplicitNewWindowAction() {
        let action = "Name:Open in New Window\n"
        XCTAssertEqual(DuetChannelDirectory.newWindowAction(["AXPress", action]), action)
        XCTAssertNil(DuetChannelDirectory.newWindowAction(["AXPress", "Name:Open\n"]))
        XCTAssertNil(DuetChannelDirectory.newWindowAction(["AXPress", action, action]))
    }

    func testDuetSeparatesTheUserMessageFromItsPosition() {
        XCTAssertEqual(DuetWindow.userText("You: 左边, 右边, 2 of 9"), "左边, 右边")
        XCTAssertNil(DuetWindow.userText("Other user: event, 2 of 9"))
        XCTAssertNil(DuetWindow.userText("You: no position"))
    }

    func testDuetUsesScreenOrderWhenVisibleRowsComeBeforeOlderRows() throws {
        let actions = ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"]
        let recent = DuetHistory.Row(node: AXNode("AXStaticText", label: "Claude, 178 of 178", text: "Newest"), actions: actions)
        let earlier = DuetHistory.Row(node: AXNode("AXStaticText", label: "Claude, 177 of 178", text: "Earlier"), actions: actions)
        let user = DuetHistory.Row(node: AXNode("AXStaticText", label: "You: Ask, 176 of 178"), actions: [])
        let continuation = DuetHistory.Row(node: AXNode("AXStaticText", text: "Continuation"), actions: actions)
        let rows = [recent, user, continuation, earlier]
        let positions = [CGPoint(x: 20, y: 160), CGPoint(x: 10, y: -50), CGPoint(x: 20, y: 196), CGPoint(x: 20, y: 80)]
        XCTAssertFalse(DuetWindow.positionsIncrease(in: rows.map(\.node)))
        let order = try XCTUnwrap(DuetWindow.visualOrder(positions))
        let sorted = order.map { rows[$0] }
        XCTAssertTrue(DuetWindow.positionsIncrease(in: sorted.map(\.node)))
        let history = DuetHistory(rows: sorted, working: false)
        XCTAssertEqual(history.messages.map(\.text), ["Ask", "Earlier", "Newest", "Continuation"])
        XCTAssertTrue(history.lastMessageIsAtEnd)
        XCTAssertNil(DuetWindow.visualOrder([CGPoint.zero, nil]))
    }

    func testDuetRepairsCachedOrderAndKeepsReadAndSendState() throws {
        let now = Date()
        let old = ObservedMessage(text: "An older message outside the viewport", author: .agent)
        let earlier = ObservedMessage(text: "Earlier", author: .agent)
        let later = ObservedMessage(text: "Later", author: .agent)
        let final = ObservedMessage(text: "Most recent", author: .agent)
        var archive = AgentArchive()
        archive.merge(MessageWindow([old, later, final, earlier], importsHistory: true), now: now)
        let cached = Dictionary(uniqueKeysWithValues: archive.items.map { ($0.text, $0.id) })
        let sent = OutgoingMessage(text: "Next question")
        archive.beginSend(sent, now: now)
        archive.finishSend(sent.id, .uncertain(AgentFailure(.timedOut)))

        let current = MessageWindow([earlier, later, final], importsHistory: true, reconcilesLatestOrder: true)
        XCTAssertTrue(archive.merge(current, now: now).isEmpty)
        XCTAssertEqual(archive.items.map(\.text), [old.text, earlier.text, later.text, final.text, sent.text])
        XCTAssertTrue(archive.items.allSatisfy(\.isRead))
        for item in archive.items where item.id != sent.id { XCTAssertEqual(item.id, cached[item.text]) }
        XCTAssertEqual(archive.items.first { $0.id == sent.id }?.delivery, .uncertain)

        let reply = ObservedMessage(text: "New reply", author: .agent)
        let reception = MessageWindow(
            [final, .init(text: sent.text, author: .user), reply],
            importsHistory: true, reconcilesLatestOrder: true)
        XCTAssertEqual(archive.merge(reception, now: now).map(\.text), [reply.text])
        XCTAssertEqual(archive.items.suffix(3).map(\.text), [final.text, sent.text, reply.text])
        XCTAssertEqual(archive.items.first { $0.id == sent.id }?.delivery, .sent)
        XCTAssertFalse(try XCTUnwrap(archive.items.last).isRead)
        XCTAssertTrue(archive.merge(reception, now: now).isEmpty)

        archive.clearHistory()
        XCTAssertTrue(archive.merge(reception, now: now).isEmpty)
        XCTAssertTrue(archive.items.isEmpty)
    }

    func testDuetDoesNotStoreAPausedStreamAsASecondMessage() {
        let prefix = DuetHistory.Row(node: AXNode("AXStaticText", label: "You: test, 1 of 2", text: "12:01 PM"), actions: [])
        let partial = DuetHistory.Row(node: AXNode("AXStaticText", label: "Claude, 2 of 2", text: "partial"), actions: [])
        let complete = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 2 of 2", text: "partial and rest"),
            actions: ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"])
        var archive = AgentArchive()
        let start = Date()
        for offset in [0.0, 2, 20] {
            let history = DuetHistory(rows: [prefix, partial], working: false)
            XCTAssertTrue(history.hasUnreadRows)
            archive.merge(MessageWindow(history.messages, importsHistory: true), now: start.addingTimeInterval(offset))
        }
        XCTAssertEqual(archive.items.map(\.text), ["test"])
        let history = DuetHistory(rows: [prefix, complete], working: false)
        XCTAssertFalse(history.hasUnreadRows)
        archive.merge(MessageWindow(history.messages), now: start.addingTimeInterval(21))
        XCTAssertEqual(archive.items.map(\.text), ["test", "partial and rest"])
    }

    func testDuetImportsOnlyFirstHistoryAsReadAndKeepsOfflineReplyUnreadAfterReload() throws {
        var archive = AgentArchive()
        let previous = ObservedMessage(text: "first", author: .user)
        let olderQuestion = ObservedMessage(text: "Previous reply.", author: .agent)
        archive.merge(MessageWindow([previous, olderQuestion], importsHistory: true), now: Date())
        XCTAssertEqual(archive.items.last?.isRead, true)
        XCTAssertEqual(archive.items.last?.isSettled, true)
        archive = try JSONDecoder().decode(AgentArchive.self, from: JSONEncoder().encode(archive))
        let newQuestion = ObservedMessage(text: "Can you see the new reply?", author: .agent)
        archive.merge(MessageWindow([previous, olderQuestion, newQuestion], importsHistory: true), now: Date())
        XCTAssertEqual(archive.items.last?.text, newQuestion.text)
        XCTAssertEqual(archive.items.last?.isRead, false)
        XCTAssertEqual(archive.items.last?.isSettled, false)
        var state = AgentState(identity: .duet)
        state.items = archive.items
        XCTAssertTrue(AttentionRules.derive(state).contains { $0.kind == .question })
    }

    func testDuetFirstImportSurfacesOnlyTheLatestUnansweredQuestion() {
        let rows: [ObservedMessage] = [
            .init(text: "Older question?", author: .agent),
            .init(text: "Yes", author: .user),
            .init(text: "Do you want to continue?", author: .agent),
        ]
        var archive = AgentArchive()
        archive.merge(MessageWindow(rows, importsHistory: true), now: Date())
        XCTAssertEqual(archive.items.map(\.isRead), [true, true, false])
        XCTAssertEqual(archive.items.last?.isSettled, false)
    }

    func testDuetFirstEmptyReadDoesNotMakeLaterLoadedHistoryUnread() {
        var archive = AgentArchive()
        archive.merge(MessageWindow([], importsHistory: true), now: Date())
        let history = (0..<60).map { ObservedMessage(text: "History \($0)", author: .agent) }
        archive.merge(MessageWindow(history, importsHistory: true), now: Date())
        XCTAssertEqual(archive.items.count, 20)
        XCTAssertTrue(archive.items.allSatisfy(\.isRead))
        archive.merge(
            MessageWindow(
                history + [ObservedMessage(text: "new reply", author: .agent)],
                importsHistory: true), now: Date())
        XCTAssertEqual(archive.items.last?.isRead, false)
    }

    func testDuetReplyToFirstLocalSendIsUnread() {
        var archive = AgentArchive()
        archive.merge(MessageWindow([], importsHistory: true), now: Date())
        let outgoing = OutgoingMessage(text: "First local send")
        archive.beginSend(outgoing, now: Date())
        archive.finishSend(outgoing.id, .sent)
        archive.merge(
            MessageWindow(
                [
                    ObservedMessage(text: outgoing.text, author: .user),
                    ObservedMessage(text: "New reply", author: .agent),
                ], importsHistory: true), now: Date())
        XCTAssertEqual(archive.items.map(\.text), [outgoing.text, "New reply"])
        XCTAssertEqual(archive.items.last?.isRead, false)
    }

    func testDuetOpaqueRowsArePartialAndBlockSafeRelease() {
        let heading = DuetHistory.Row(node: AXNode("AXHeading", label: "Today"), actions: [])
        let reply = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 2 of 2", text: "Finished."),
            actions: ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"])
        let opaque = DuetHistory.Row(node: AXNode("AXGroup", children: [AXNode("AXImage", label: "Attachment")]), actions: [])
        XCTAssertNotNil(DuetHistory(rows: [heading, reply], working: false).releaseReply)
        let partial = DuetHistory(rows: [heading, opaque, reply], working: false)
        XCTAssertTrue(partial.hasUnreadRows)
        XCTAssertEqual(partial.messages.map(\.text), ["Finished."])
        XCTAssertNil(partial.releaseReply)
        let olderReply = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 2 of 4", text: "Earlier."),
            actions: reply.actions)
        XCTAssertNil(DuetHistory(rows: [olderReply], working: false).releaseReply)
    }

    func testDuetUnknownHeadingsAndSeparatorsBlockSafeRelease() {
        let reply = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 2 of 2", text: "Finished."),
            actions: ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"])
        let headings = [
            AXNode("AXHeading", label: "Approval required…"),
            AXNode("AXHeading", text: "Approval required…"),
            AXNode("AXHeading", label: "Approval required Today 1:08\u{202f}AM"),
            AXNode("AXHeading", label: "Today", text: "Approval required…"),
            AXNode("AXSeparator", label: "Approval required…", text: "Approval required…"),
        ]
        for heading in headings {
            let history = DuetHistory(rows: [.init(node: heading, actions: []), reply], working: false)
            XCTAssertFalse(history.hasUnreadRows)
            XCTAssertTrue(history.hasUnverifiedControls, "\(heading.role): \(heading.label) \(heading.text)")
            let displayed = history.permissionRequests + history.references
            XCTAssertTrue(displayed.contains { $0.body.contains("Approval required") })
            XCTAssertNil(history.releaseReply)
        }
    }

    func testDuetRespectsGenerationThatStartedDuringTranscriptCapture() {
        let pane = AXNode("AXGroup", children: [AXNode("AXScrollArea", label: "Messages")])
        let transcript = AXNode("AXScrollArea", label: "Messages", isBusy: true)
        XCTAssertFalse(DuetWindow.isWorking(pane))
        XCTAssertTrue(DuetWindow.isWorking(pane, transcript: transcript))
    }

    func testDuetReadsNativeDateRowsAndCodeTextAreas() throws {
        let date = DuetHistory.Row(node: AXNode("AXStaticText", label: "Today 4:05 PM"), actions: ["AXPress"])
        let complete = ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"]
        let text = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 3 of 3", text: "Example:"),
            actions: complete)
        let copy = DuetHistory.Row(node: AXNode("AXButton", label: "Copy code"), actions: ["AXPress"])
        let codeText = "let example = 1\n    print(example)"
        let code = DuetHistory.Row(
            node: AXNode("AXTextArea", label: "Plain text", text: codeText),
            actions: ["AXShowMenu"] + complete)
        let result = DuetHistory(rows: [date, text, copy, code], working: false)
        XCTAssertFalse(result.hasUnreadRows)
        XCTAssertFalse(result.hasUnverifiedControls)
        let reply = try XCTUnwrap(result.releaseReply)
        XCTAssertEqual(result.messages.count, 1)
        XCTAssertEqual(reply.text, "Example:")
        XCTAssertEqual(
            reply.layout?.blocks,
            [
                .paragraph([MessageSpan("Example:")]), .code(codeText, language: nil),
            ])
        XCTAssertTrue(reply.retainsLayoutWhenMissing)

        let detached = DuetHistory(rows: [copy, code], working: false)
        XCTAssertTrue(detached.messages.isEmpty)
        XCTAssertFalse(detached.hasUnreadRows)
        XCTAssertEqual(detached.references.first?.bodyLayout?.blocks, [.code(codeText, language: nil)])

        let continuation = DuetHistory.Row(node: AXNode("AXStaticText", text: "Continued:"), actions: complete)
        let clipped = DuetHistory(rows: [continuation, copy, code], working: false)
        XCTAssertNil(clipped.messages.last?.layout)
        XCTAssertEqual(clipped.references.first?.bodyLayout?.blocks, [.code(codeText, language: nil)])
        let withPosition = DuetHistory(rows: [date, text, continuation, copy, code], working: false)
        XCTAssertEqual(
            withPosition.messages.last?.layout?.blocks,
            [
                .paragraph([MessageSpan("Continued:")]), .code(codeText, language: nil),
            ])

        let generating = DuetHistory(rows: [date, text, copy, code], working: true)
        XCTAssertFalse(generating.hasUnreadRows)
        XCTAssertNil(generating.messages.last?.layout)
        XCTAssertFalse(DuetHistory(rows: [text, copy], working: false).hasUnreadRows)
        XCTAssertTrue(DuetHistory(rows: [text, copy], working: false).hasUnverifiedControls)
    }

    func testDuetPreservesNativeLinkRowsInTheOwningReply() throws {
        let complete = ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"]
        let earlier = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 3 of 4", text: "See the sources."),
            actions: complete)
        let continuation = DuetHistory.Row(node: AXNode("AXStaticText", text: "Comparison:"), actions: complete)
        let labelOnly = DuetHistory.Row(
            node: AXNode("AXLink", label: "First source"),
            actions: ["AXPress", "Name:Copy Link\n"])
        let url = try XCTUnwrap(URL(string: "https://example.com/source"))
        let link = DuetHistory.Row(node: AXNode("AXLink", label: "Second source", link: url), actions: [])
        let divider = DuetHistory.Row(node: AXNode("AXHeading", label: "New replies"), actions: [])
        let latest = DuetHistory.Row(node: AXNode("AXStaticText", label: "Claude, 4 of 4", text: "Done."), actions: complete)

        let reading = DuetHistory(rows: [earlier, continuation, labelOnly, link, divider, latest], working: false)
        XCTAssertFalse(reading.hasUnreadRows)
        XCTAssertFalse(reading.hasUnverifiedControls)
        XCTAssertEqual(reading.references.map(\.title), ["Duet links"])
        XCTAssertEqual(
            reading.references.first?.bodyLayout?.blocks,
            [
                .paragraph([MessageSpan("First source")]), .paragraph([MessageSpan("Second source", link: url)]),
            ])
        XCTAssertEqual(reading.messages.map(\.text), ["See the sources.", "Comparison:", "Done."])
        XCTAssertEqual(
            reading.messages[1].layout?.blocks,
            [
                .paragraph([MessageSpan("Comparison:")]), .paragraph([MessageSpan("First source")]),
                .paragraph([MessageSpan("Second source", link: url)]),
            ])
        XCTAssertEqual(reading.releaseReply?.text, "Done.")

        let detached = DuetHistory(rows: [earlier, divider, labelOnly, latest], working: false)
        XCTAssertFalse(detached.hasUnreadRows)
        XCTAssertNil(detached.messages.first?.layout)
        XCTAssertEqual(detached.references.first?.body, "First source")

        let opaqueLink = DuetHistory.Row(node: AXNode("AXLink"), actions: ["AXPress"])
        let incomplete = DuetHistory(rows: [latest, opaqueLink], working: false)
        XCTAssertTrue(incomplete.hasUnreadRows)
        XCTAssertNil(incomplete.releaseReply)
    }

    func testDuetDocumentViewerControlsDoNotBlockSending() {
        let reply = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 2 of 2", text: "Report ready."),
            actions: ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"])
        let controls = ["Full screen", "Zoom in", "Zoom out"].map { AXNode("AXButton", label: $0) }
        let outline = AXNode(
            "AXScrollArea",
            children: [
                AXNode("AXOutline", children: [AXNode("AXRow", children: [AXNode("AXStaticText", text: "Report")])])
            ])
        func reading(_ children: [AXNode]) -> DuetHistory {
            let viewer = DuetHistory.Row(node: AXNode("AXGroup", subrole: "AXHostingView", children: children), actions: [])
            return DuetHistory(rows: [reply, viewer], working: false)
        }
        let report = reading(controls + [outline])
        XCTAssertFalse(report.hasUnreadRows)
        XCTAssertFalse(report.hasUnverifiedControls)
        XCTAssertNotNil(report.releaseReply)

        XCTAssertTrue(reading(controls).hasUnverifiedControls)
        XCTAssertTrue(reading(controls + [outline, AXNode("AXButton", label: "Approve")]).hasUnverifiedControls)
        let permission = AXNode("AXScrollArea", children: [AXNode("AXOutline", children: [AXNode("AXButton", label: "Allow")])])
        XCTAssertTrue(reading(controls + [permission]).hasUnverifiedControls)
    }

    func testDuetRendersHostedCardDetailsWithoutOfferingUnknownActions() throws {
        let card = DuetHistory.Row(
            node: AXNode(
                "AXGroup", subrole: "AXHostingView",
                children: [
                    AXNode("AXHeading", label: "Scheduled check"),
                    AXNode(
                        "AXScrollArea",
                        children: [
                            AXNode(
                                "AXOutline",
                                children: [
                                    AXNode("AXRow", children: [AXNode("AXCell", children: [AXNode("AXStaticText", text: "Every Friday")])]),
                                    AXNode(
                                        "AXRow", children: [AXNode("AXCell", children: [AXNode("AXStaticText", text: "Compare versions")])]),
                                ])
                        ]),
                    AXNode("AXButton", label: "Review schedule"),
                ]), actions: [])
        let result = DuetHistory(rows: [card], working: false)
        XCTAssertFalse(result.hasUnreadRows)
        XCTAssertTrue(result.hasUnverifiedControls)
        let reference = try XCTUnwrap(result.references.first)
        XCTAssertEqual(reference.kind, .reference)
        XCTAssertTrue(reference.options.isEmpty)
        XCTAssertEqual(
            reference.bodyLayout?.blocks,
            [
                .heading([MessageSpan("Scheduled check")], level: 3),
                .paragraph([MessageSpan("Every Friday")]), .paragraph([MessageSpan("Compare versions")]),
                .paragraph([MessageSpan("Review schedule")]),
            ])

        let user = DuetHistory.Row(node: AXNode("AXStaticText", label: "You: A new topic, 4 of 5"), actions: [])
        let reply = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 5 of 5", text: "A completed answer."),
            actions: ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"])
        let past = DuetHistory(rows: [card, user, reply], working: false)
        XCTAssertFalse(past.hasUnverifiedControls)
        XCTAssertEqual(past.releaseReply?.text, "A completed answer.")
    }

    func testDuetPermissionHeadingStaysVisibleWhenNativeButtonsAreMissing() {
        let status = DuetHistory.Row(node: AXNode("AXHeading", label: "Approval required…"), actions: [])
        let history = DuetHistory(rows: [status], working: false)
        XCTAssertEqual(history.permissionRequests.first?.body, "Approval required…")
        XCTAssertTrue(history.hasUnverifiedControls)
        XCTAssertNil(history.releaseReply)

        let text = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 2 of 2", text: "Approval required…"),
            actions: ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"])
        XCTAssertTrue(DuetHistory(rows: [text], working: false).permissionRequests.isEmpty)
    }

    func testDuetShowsAnActivePermissionCardWithoutOfferingApprovalActions() throws {
        let heading = AXNode("AXHeading", label: "Approval required")
        let detail = AXNode("AXStaticText", text: "Read the sample calendar")
        let allow = AXNode("AXButton", label: "Allow once")
        let deny = AXNode("AXButton", label: "Deny")
        let native = AXNode("AXGroup", subrole: "AXHostingView", children: [heading, detail, allow, deny])
        let reading = DuetHistory(rows: [.init(node: native, actions: [])], working: false)
        let card = try XCTUnwrap(reading.permissionRequests.first)
        XCTAssertEqual(card.kind, .approval)
        XCTAssertTrue(card.body.contains("Read the sample calendar"))
        XCTAssertTrue(card.options.isEmpty)
        XCTAssertTrue(reading.hasUnverifiedControls)
        XCTAssertFalse(reading.hasUnreadRows)
        XCTAssertTrue(reading.references.isEmpty)
        XCTAssertNil(reading.releaseReply)

        let sheet = AXNode("AXSheet", label: "Permission request", children: [detail, allow, deny])
        XCTAssertTrue(DuetPermission.isDialog(sheet))
        XCTAssertEqual(DuetPermission.card(in: sheet)?.kind, .approval)

        var disabledAllow = allow
        disabledAllow.isEnabled = false
        var disabledDeny = deny
        disabledDeny.isEnabled = false
        XCTAssertNil(DuetPermission.card(in: AXNode("AXGroup", children: [heading, disabledAllow, disabledDeny])))
        XCTAssertNil(DuetPermission.card(in: AXNode("AXGroup", children: [AXNode("AXStaticText", text: "Describe approval required")])))

        let choices = AXNode("AXGroup", label: "Answer with one click: Allow once, Deny", children: [allow, deny])
        XCTAssertNil(DuetPermission.card(in: AXNode("AXGroup", children: [choices])))
    }

    func testDuetUsageFooterPreservesNoticeWithoutTreatingItAsAMessageOrAnswer() {
        let reply = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 2 of 2", text: "Finished."),
            actions: ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"])
        let button = DuetHistory.Row(node: AXNode("AXButton", label: "See usage"), actions: ["AXPress"])
        let text = "You’ve used 75% of your weekly limit"
        let notice = DuetHistory.Row(node: AXNode("AXStaticText", label: text), actions: [])
        let options = DuetHistory.Row(
            node: AXNode(
                "AXGroup", subrole: "AXHostingView",
                children: [
                    AXNode(
                        "AXGroup", label: "Answer with one click: Yes, No",
                        children: [
                            AXNode("AXButton", label: "Yes"), AXNode("AXButton", label: "No"),
                        ])
                ]), actions: [])

        for footer in [[button, notice], [notice, button]] {
            let history = DuetHistory(rows: [reply] + footer, working: false)
            XCTAssertEqual(history.messages.map(\.text), ["Finished."])
            XCTAssertEqual(history.references.map(\.title), ["Duet usage"])
            XCTAssertEqual(history.references.map(\.body), [text])
            XCTAssertFalse(history.hasUnreadRows)
            XCTAssertFalse(history.hasUnverifiedControls)
            XCTAssertEqual(history.releaseReply?.text, "Finished.")

            let question = DuetHistory(rows: [reply, options] + footer, working: false)
            XCTAssertEqual(question.replyLabels, ["Yes", "No"])
            XCTAssertNil(question.releaseReply)
        }

        let other = DuetHistory.Row(node: AXNode("AXStaticText", label: "Review this request"), actions: [])
        XCTAssertTrue(DuetHistory(rows: [reply, button, other], working: false).hasUnreadRows)
        let approve = DuetHistory.Row(node: AXNode("AXButton", label: "Approve"), actions: ["AXPress"])
        XCTAssertTrue(DuetHistory(rows: [reply, approve, button, notice], working: false).hasUnreadRows)
    }

    func testDuetDecorationsDoNotHideASettledReply() {
        let heading = DuetHistory.Row(node: AXNode("AXHeading", label: "Today", text: "Today"), actions: ["AXPress"])
        let reply = DuetHistory.Row(
            node: AXNode("AXStaticText", label: "Claude, 2 of 2", text: "Finished."),
            actions: ["Name:Reply\n", "Name:Report Content\n", "Name:Share\n"])
        let blank = DuetHistory.Row(node: AXNode("AXGroup", label: " "), actions: [])
        let placeholder = DuetHistory.Row(node: AXNode("AXStaticText", label: "Claude, 2 of 2", text: "partial"), actions: [])
        let timed = DuetHistory.Row(node: AXNode("AXHeading", label: "Today 1:08\u{202f}AM"), actions: ["AXPress"])
        let complete = DuetHistory(rows: [heading, timed, reply, blank], working: false)
        XCTAssertFalse(complete.hasUnreadRows)
        XCTAssertEqual(complete.releaseReply?.text, "Finished.")
        XCTAssertFalse(DuetHistory(rows: [heading, placeholder, blank], working: true).hasUnreadRows)
        XCTAssertTrue(DuetHistory(rows: [heading, placeholder, blank], working: false).hasUnreadRows)
        let opaque = DuetHistory.Row(node: AXNode("AXGroup", identifier: "unknown-request"), actions: [])
        XCTAssertTrue(DuetHistory(rows: [reply, opaque], working: false).hasUnreadRows)
    }

    func testDuetDraftMustBeStableAcrossChannelCapture() {
        func gate(_ before: String?, _ after: String?) -> SendGate {
            DuetConversation.sendGate(workingSince: nil, draft: DuetWindow.stableDraft(before: before, after: after))
        }
        XCTAssertEqual(gate("", ""), .open)
        XCTAssertEqual(gate(nil, ""), .unavailable)
        XCTAssertEqual(gate("", "pending native text"), .unavailable)
        XCTAssertEqual(gate("pending native text", ""), .unavailable)
        XCTAssertEqual(gate("native draft", "native draft"), .locked(.blocked(.foreignDraft)))
        XCTAssertEqual(gate("draft A", "draft B"), .unavailable)
    }

    func testDuetDraftMatchesOnlyEquivalentLineEndings() {
        XCTAssertTrue(DuetConversation.matchesDraft("first\r\nsecond", "first\nsecond"))
        XCTAssertFalse(DuetConversation.matchesDraft("first\nsecond edited", "first\nsecond"))
        XCTAssertFalse(DuetConversation.matchesDraft(nil, "first"))
    }

    func testDuetCanQueueWhileWorkingWithoutAComposer() {
        let start = Date()
        XCTAssertEqual(DuetConversation.sendGate(workingSince: start, draft: nil), .locked(.awaitingReply(since: start)))
        XCTAssertEqual(DuetConversation.sendGate(workingSince: nil, draft: nil), .unavailable)
        XCTAssertEqual(DuetConversation.sendGate(workingSince: nil, draft: "draft"), .locked(.blocked(.foreignDraft)))
    }

    func testDuetDifferentTurnsWithIdenticalWordsHaveDistinctCardIdentity() async {
        let options = [CardOption(id: "0", label: "是", role: .choice)]
        let turn = DuetTurn(
            position: 2,
            transcript: [
                .init(position: 1, text: "test", isUser: true), .init(position: 2, text: "可以吗？", isUser: false),
            ])
        let first = DuetConversation.choice(
            channel: "test-channel", turnKey: ["2", "12:01 PM", "test"],
            text: "可以吗？", options: options, nativeTurn: turn)
        let same = DuetConversation.choice(
            channel: "test-channel", turnKey: ["2", "12:01 PM", "test"],
            text: "可以吗？", options: options, nativeTurn: turn)
        let moved = DuetConversation.choice(
            channel: "test-channel", turnKey: ["2", "00:01", "test"],
            text: "可以吗？", options: options, nativeTurn: turn)
        let next = DuetConversation.choice(
            channel: "test-channel", turnKey: ["4", "12:01 PM", "another request"],
            text: "可以吗？", options: options)
        XCTAssertTrue(first.isQuickReply)
        XCTAssertEqual(first.id, same.id)
        XCTAssertNotEqual(first.id, next.id)
        XCTAssertEqual(first.fingerprint, next.fingerprint)

        let store = MemoryStore()
        await store.update(.duet) {
            $0.recordAnswer(AnsweredCard(card: first, option: options[0], answeredAt: Date(), isCertain: true))
        }
        let talk = DuetReviewBackend()
        let native = FakeMenu(.success(menu()))
        let agent = DuetAgent(menu: native, conversation: talk)
        let session = AgentSession(backend: agent, store: store)
        talk.report(pid: 7, cards: [same])
        await session.start()
        let restored = await state(of: session) { $0.cards.first?.card.id == same.id }
        XCTAssertEqual(restored.attention.filter(\.kind.needsUser).count, 0)
        native.result = .success(menu(pid: 8))
        await agent.refresh()
        _ = await state(of: session) { $0.link.problem == .duetChannelUnavailable && $0.cards.isEmpty }
        talk.report(pid: 8, cards: [moved])
        let redrawn = await state(of: session) { $0.cards.first?.card.id == moved.id }
        if case .answered = redrawn.cards.first?.progress {} else { XCTFail("redrawing is not a new turn") }
        XCTAssertFalse(redrawn.attention.contains { $0.kind == .choice && $0.cardID == moved.id })
        let refused = await session.answer(CardAnswer(card: moved, optionID: "0", gesture: UserGesture()))
        XCTAssertEqual(refused, .notDone(AgentFailure(.cardAnswered)))
        talk.report(pid: 8, cards: [next])
        let repeated = await state(of: session) { $0.cards.first?.card.id == next.id }
        XCTAssertEqual(repeated.cards.first?.progress, .open)
        await session.stop()
    }

    func testDuetRepeatingIdenticalQuickRepliesOpensANewTurnWithoutManualClassification() async {
        let talk = DuetReviewBackend()
        let session = AgentSession(backend: talk, store: MemoryStore())
        let options = [CardOption(id: "0", label: "是", role: .choice)]
        let row = DuetTurn.Row(position: 1, text: "是", isUser: true)
        let first = DuetConversation.choice(
            channel: "test-channel", turnKey: ["1", "9:00 AM", "是"], text: "", options: options,
            nativeTurn: DuetTurn(position: 1, transcript: [row]))
        let repeated = DuetConversation.choice(
            channel: "test-channel", turnKey: ["2", "9:00 AM", "是"], text: "", options: options,
            nativeTurn: DuetTurn(position: 2, transcript: [row, .init(position: 2, text: "是", isUser: true)]))
        let yes = ObservedMessage(text: "是", author: .user)
        talk.report(pid: 7, cards: [first], messages: [yes])
        await session.start()
        _ = await state(of: session) { $0.cards.first?.id == first.id }
        let answer = await session.answer(CardAnswer(card: first, optionID: "0", gesture: UserGesture()))
        XCTAssertEqual(answer, .done)
        talk.report(pid: 7, cards: [], messages: [yes, yes])
        _ = await state(of: session) { $0.cards.isEmpty }
        talk.report(pid: 7, cards: [repeated], messages: [yes, yes])
        let seen = await state(of: session) { $0.cards.first?.id == repeated.id }
        XCTAssertTrue(seen.attention.contains { $0.kind == .choice && $0.cardID == repeated.id })
        XCTAssertEqual(seen.cards.first?.progress, .open)
        let accepted = await session.answer(CardAnswer(card: repeated, optionID: "0", gesture: UserGesture()))
        XCTAssertEqual(accepted, .done)
        await session.stop()
    }

    func testDuetQueueNeedsAnExplicitSendAfterASettledReply() async {
        let talk = DuetReviewBackend()
        let session = AgentSession(backend: talk, store: MemoryStore())
        let user = ObservedMessage(text: "previous message", author: .user)
        let reply = ObservedMessage(text: "Finished.", author: .agent)
        talk.report(pid: 7, cards: [], messages: [user], gate: .locked(.awaitingReply(since: Date())))
        await session.start()
        _ = await state(of: session) { $0.items.last?.text == user.text }
        let queued = await session.send("next message")
        XCTAssertEqual(queued, .queued)
        talk.report(pid: 7, cards: [], messages: [user], gate: .open)
        _ = await state(of: session) {
            if case .queued(_, .waitingForReply) = $0.send { return true }; return false
        }
        XCTAssertNil(talk.lastSend)
        // A recognized reply with an unreadable neighbor still cannot release the queue.
        talk.report(
            pid: 7, cards: [], messages: [user, reply], gate: .open,
            link: .partial(.interfaceChanged(code: "duet-message-rows")))
        _ = await state(of: session) {
            if case .queued(_, .replyNotReadable) = $0.send { return true }; return false
        }
        XCTAssertNil(talk.lastSend)
        let token = UUID()
        talk.report(pid: 7, cards: [], messages: [user, reply], gate: .open, token: token)
        let ready = await state(of: session) {
            if case .queued(_, .awaitingConfirmation) = $0.send { return true }; return false
        }
        XCTAssertTrue(ready.attention.contains { $0.kind == .draftReady })
        XCTAssertNil(talk.lastSend)
        let result = await session.sendQueuedNow(permission: .invisibleOnly)
        XCTAssertEqual(result, .sent)
        XCTAssertEqual(talk.lastSend?.queuedSendToken, token)
        await session.stop()
    }

    func testDuetFailedQueueRetryStopsForANewQuestionBeforeAnySecondSend() async {
        for working in [false, true] {
            let talk = DuetReviewBackend(outcome: .notSent(AgentFailure(.controlDisabled)))
            let session = AgentSession(backend: talk, store: MemoryStore())
            let user = ObservedMessage(text: "previous message", author: .user)
            let reply = ObservedMessage(text: "Finished.", author: .agent)
            let busy = SendGate.locked(.awaitingReply(since: Date()))
            talk.report(pid: 7, cards: [], messages: [user], gate: busy)
            await session.start()
            _ = await state(of: session) { $0.items.last?.text == user.text }
            let queued = await session.send("unrelated draft")
            XCTAssertEqual(queued, .queued)
            talk.report(pid: 7, cards: [], messages: [user, reply], gate: .open, token: UUID())
            _ = await state(of: session) {
                if case .queued(_, .awaitingConfirmation) = $0.send { return true }; return false
            }
            let first = await session.sendQueuedNow(permission: .invisibleOnly)
            XCTAssertEqual(first, .queued)
            let failed = await state(of: session) {
                if case .queued(_, .failed) = $0.send { return true }; return false
            }
            guard case .queued(let oldButton, _) = failed.send else { return XCTFail("failed draft missing") }
            let question = ObservedMessage(text: "Do you want to continue?", author: .agent)
            talk.report(
                pid: 7, cards: [], messages: [user, reply, question],
                gate: working ? busy : .open, token: working ? nil : UUID())
            _ = await state(of: session) { $0.items.last?.text == question.text }
            let staleClick = await session.sendQueuedNow(permission: .invisibleOnly, expecting: oldButton)
            XCTAssertEqual(staleClick, .queued)
            guard case .queued(let held, .agentAskedMeanwhile) = session.current.send else {
                return XCTFail("new question must hold a failed draft")
            }
            XCTAssertEqual(held.text, "unrelated draft")
            XCTAssertEqual(talk.sendCount, 1)
            await session.stop()
        }
    }

    func testDuetQueueBecomesReviewableWhenReplyPredatesQueueOrHistoryIsCleared() async {
        for clear in [false, true] {
            let talk = DuetReviewBackend()
            let session = AgentSession(backend: talk, store: MemoryStore())
            let reply = ObservedMessage(text: "Done.", author: .agent)
            talk.report(pid: 7, cards: [], messages: [reply], gate: .locked(.awaitingReply(since: Date())))
            await session.start()
            _ = await state(of: session) { $0.items.last?.text == reply.text }
            let queued = await session.send("next")
            XCTAssertEqual(queued, .queued)
            if clear { await session.clearHistory() }
            talk.report(pid: 7, cards: [], messages: [reply], gate: .open, token: UUID())
            _ = await state(of: session) {
                if case .queued(_, .awaitingConfirmation) = $0.send { return true }; return false
            }
            XCTAssertNil(talk.lastSend)
            await session.stop()
        }
    }

    func testDuetLateQuickRepliesHoldAnUnsentDraftEvenWithoutAQuestionMark() async {
        let talk = DuetReviewBackend()
        let session = AgentSession(backend: talk, store: MemoryStore())
        let user = ObservedMessage(text: "previous message", author: .user)
        let reply = ObservedMessage(text: "Choose whether to continue.", author: .agent)
        talk.report(pid: 7, cards: [], messages: [user], gate: .locked(.awaitingReply(since: Date())))
        await session.start()
        _ = await state(of: session) { $0.items.last?.text == user.text }
        let queued = await session.send("unrelated next message")
        XCTAssertEqual(queued, .queued)
        talk.report(pid: 7, cards: [], messages: [user, reply], gate: .open, token: UUID())
        _ = await state(of: session) {
            if case .queued(_, .awaitingConfirmation) = $0.send { return true }; return false
        }
        XCTAssertNil(talk.lastSend)
        let late = DuetConversation.choice(
            channel: "test-channel", turnKey: ["2", "9:00 AM", user.text], text: reply.text,
            options: [CardOption(id: "0", label: "Yes", role: .choice)])
        talk.report(pid: 7, cards: [late], messages: [user, reply], gate: .open)
        _ = await state(of: session) {
            if case .queued(_, .agentAskedMeanwhile) = $0.send { return true }; return false
        }
        XCTAssertNil(talk.lastSend)
        await session.stop()
    }

    func testDuetQueueStopsForQuestionEvenWithSettledReplyEvidence() async {
        let talk = DuetReviewBackend()
        let session = AgentSession(backend: talk, store: MemoryStore())
        let user = ObservedMessage(text: "previous message", author: .user)
        talk.report(pid: 7, cards: [], messages: [user], gate: .locked(.awaitingReply(since: Date())))
        await session.start()
        _ = await state(of: session) { $0.items.last?.text == user.text }
        let queued = await session.send("unrelated answer")
        XCTAssertEqual(queued, .queued)
        talk.report(
            pid: 7, cards: [], messages: [user, ObservedMessage(text: "Are you there?", author: .agent)],
            gate: .open, token: UUID())
        _ = await state(of: session) {
            if case .queued(_, .agentAskedMeanwhile) = $0.send { return true }; return false
        }
        XCTAssertNil(talk.lastSend)
        await session.stop()
    }

    func testOnlyAnExplicitSuggestedReplyGroupBecomesAQuestion() {
        let buttons = [AXNode("AXButton", label: "是"), AXNode("AXButton", label: "否")]
        XCTAssertEqual(
            DuetWindow.suggestedReplies(AXNode("AXGroup", label: "Answer with one click: 是, 否", children: buttons)),
            ["是", "否"])
        XCTAssertNil(DuetWindow.suggestedReplies(AXNode("AXGroup", label: "Answer with one click: 否, 是", children: buttons)))
        XCTAssertNil(
            DuetWindow.suggestedReplies(
                AXNode(
                    "AXGroup", label: "Permission",
                    children: [
                        AXNode("AXButton", label: "Allow Once"), AXNode("AXButton", label: "Deny"),
                    ])))
    }

    func testDeliveryIsPassedOnButNotRepeated() async {
        let agent = DuetAgent(menu: FakeMenu(.success(menu())), conversation: FakeAgent(.duet, delivery: .deliveryNotConfirmed, speed: 0))
        var seen: [AgentReading] = []
        let readings = agent.readings()
        await agent.start()
        await agent.setPace(.watching)
        for await reading in readings {
            seen.append(reading)
            if reading.messages == nil, seen.contains(where: { $0.delivery == .notConfirmed }) { break }
        }
        XCTAssertTrue(seen.contains { $0.delivery == .notConfirmed && $0.messages != nil })
        // Under a new time it would be taken for the state of a message that was sent in the meantime.
        for reading in seen where reading.messages == nil { XCTAssertEqual(reading.delivery, .unknown) }
        await agent.stop()
    }

    func testMissingMenu() async {
        let agent = DuetAgent(menu: FakeMenu(.failure(.unavailable)), conversation: FakeAgent(.duet, speed: 0))
        await agent.start()
        let reading = await latest(agent)
        XCTAssertEqual(reading.link, .partial(.menuUnavailable))
        XCTAssertEqual(reading.sendGate, .open)
        XCTAssertTrue(reading.capabilities.has(.readMessages))
        XCTAssertFalse(reading.capabilities.has(.vendorFunctions))
        await agent.stop()
    }

    func testMissingConversationHalf() async {
        let agent = DuetAgent(menu: FakeMenu(.success(menu())), conversation: FakeAgent(.duet, scenario: .cannotRead, speed: 0))
        await agent.start()
        let reading = await latest(agent)
        XCTAssertEqual(reading.link, .partial(.interfaceChanged(code: "composer")))
        XCTAssertEqual(reading.sendGate, .unavailable)
        XCTAssertNil(reading.messages)
        XCTAssertFalse(reading.functions.isEmpty)
        await agent.stop()
    }

    func testBothMissing() async {
        let agent = DuetAgent(menu: FakeMenu(.failure(.notRunning)), conversation: FakeAgent(.duet, scenario: .notRunning, speed: 0))
        await agent.start()
        let reading = await latest(agent)
        XCTAssertEqual(reading.link, .unreadable(.notRunning))
        await agent.stop()
    }

    func testSilentConversationIsNotHiddenByTheMenu() async throws {
        let agent = DuetAgent(menu: FakeMenu(.success(menu())), conversation: FakeAgent(.duet, scenario: .silent, speed: 0))
        await agent.start()
        // The scenario promises its next reading within 2 s and never delivers it.
        try await Task.sleep(nanoseconds: 2_200_000_000)
        await agent.setPace(.watching)
        let reading = await latest(agent)
        XCTAssertEqual(reading.link, .partial(.stale))
        XCTAssertEqual(reading.sendGate, .unavailable)
        XCTAssertFalse(reading.capabilities.has(.readMessages))
        await agent.stop()
    }

    private func state(of session: AgentSession, line: UInt = #line, where matches: (AgentState) -> Bool) async -> AgentState {
        for _ in 0..<300 {
            let state = session.current
            if matches(state) { return state }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Expected session state was not published", line: line)
        return session.current
    }
}

private final class DuetReviewBackend: AgentBackend {
    let identity = AgentIdentity.duet
    private let hub = Broadcast<AgentReading>(keepAll: true)
    private let sends = Broadcast<[OutgoingMessage]>(keepAll: true)
    private let outcome: SendOutcome
    var lastSend: OutgoingMessage? { sends.value?.last }
    var sendCount: Int { sends.value?.count ?? 0 }

    init(outcome: SendOutcome = .sent) { self.outcome = outcome }

    func report(
        pid: Int32, cards: [ActionCard]?, messages: [ObservedMessage]? = nil,
        gate: SendGate = .unavailable, link: AgentLink = .readable, token: UUID? = nil
    ) {
        var reading = AgentReading(
            agent: .duet, capturedAt: Date(), nextReadingBy: .distantFuture,
            link: link, capabilities: .all, messages: messages.map { MessageWindow($0, importsHistory: true) },
            cards: cards, sendGate: gate)
        reading.sourceProcessID = pid
        reading.queuedSendToken = token
        hub.publish(reading)
    }

    func readings() -> AsyncStream<AgentReading> { hub.stream() }
    func start() async {}
    func stop() async {}
    func setPace(_ pace: PollingPace) async {}
    func refresh() async {}
    func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        sends.publish((sends.value ?? []) + [message])
        return outcome
    }
    func answer(_ answer: CardAnswer) async -> ActionOutcome { .done }
    func expandDetails(cardID: String) async -> ActionOutcome { .notDone(AgentFailure(.notSupported)) }
    func perform(_ request: FunctionRequest) async -> ActionOutcome { .notDone(AgentFailure(.notSupported)) }
    func prepare(_ cause: PrepareCause) async -> PrepareOutcome { .notNeeded }
}

private actor MemoryStore: AgentStore {
    private var archives: [AgentID: AgentArchive] = [:]
    func archive(of agent: AgentID) -> AgentArchive { archives[agent] ?? AgentArchive() }
    func update<T: Sendable>(_ agent: AgentID, _ change: @Sendable (inout AgentArchive) -> T) -> T {
        var archive = archives[agent] ?? AgentArchive()
        defer { archives[agent] = archive }
        return change(&archive)
    }
    func clearHistory(_ agent: AgentID?) {
        for id in agent.map({ [$0] }) ?? Array(archives.keys) {
            archives[id]?.clearHistory()
        }
    }
    func problem() -> AgentFailure? { nil }
}

private final class UnconnectedBackend: AgentBackend {
    let identity: AgentIdentity
    private let hub: Broadcast<AgentReading>

    init(_ identity: AgentIdentity) {
        self.identity = identity
        hub = Broadcast(.unreadable(identity.id, .notConnected, at: Date(), nextReadingBy: .distantFuture), keepAll: true)
    }
    func readings() -> AsyncStream<AgentReading> { hub.stream() }
    func start() async {}
    func stop() async {}
    func setPace(_ pace: PollingPace) async {}
    func refresh() async {}
    func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        .notSent(AgentFailure(.notSupported))
    }
    func expandDetails(cardID: String) async -> ActionOutcome { .notDone(AgentFailure(.notSupported)) }
    func answer(_ answer: CardAnswer) async -> ActionOutcome { .notDone(AgentFailure(.notSupported)) }
    func perform(_ request: FunctionRequest) async -> ActionOutcome { .notDone(AgentFailure(.notSupported)) }
    func prepare(_ cause: PrepareCause) async -> PrepareOutcome { .notNeeded }
}

import AgentCore
import AgentMenus
import DuetAgent
import XCTest
@testable import YourTurnBar
@testable import AgentUI

/// Always a made-up menu. The real adapter would read Duet.
@MainActor
private final class MadeUpMenu: AgentMenuAdapter {
    nonisolated(unsafe) var onChange: (() -> Void)?
    nonisolated(unsafe) var result: Result<MenuSnapshot, MenuFailure>
    nonisolated(unsafe) var pressed: [String] = []
    init(_ result: Result<MenuSnapshot, MenuFailure>) { self.result = result }

    nonisolated func refresh(_ completion: @escaping (Result<MenuSnapshot, MenuFailure>) -> Void) {
        DispatchQueue.main.async { completion(self.result) }
    }
    nonisolated func perform(_ path: [Int], in shown: MenuSnapshot, completion: @escaping (MenuFailure?) -> Void) {
        guard case .success(let current) = result, current == shown else { return completion(.changed) }
        pressed.append(shown.actionableRow(at: path)?.title ?? "?")
        completion(nil)
    }
}

/// From the menu to the panel, the icon and the notification.
final class DuetNeedsYouTests: XCTestCase {
    /// The numbers of rows measured: 6 without and 8 with a waiting task.
    private func menu(waiting: Bool, extra: [MenuRow] = []) -> MenuSnapshot {
        let rows = ["Open Claude Duet", "Verify Again…", "Stop Sharing", "", "Settings…", "Quit Claude Duet"]
            .map { MenuRow(title: $0, enabled: !$0.isEmpty) }
        return MenuSnapshot(
            pid: 7, title: waiting ? "Needs you" : "Claude Duet", status: waiting ? "Needs you" : nil,
            rows: extra + (waiting ? [MenuRow(title: "Needs you", enabled: true), MenuRow(title: "", enabled: false)] : []) + rows)
    }

    @MainActor
    private func open(_ fake: MadeUpMenu) async throws -> (PanelModel, AgentSession, () -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("YourTurnBarTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let session = AgentSession(backend: DuetAgent(menu: fake), store: LocalStore(folder: folder))
        let model = PanelModel(sessions: [session])
        var skipped: TimeInterval = 0
        model.now = { Date().addingTimeInterval(skipped) }
        model.start()
        model.panelDidOpen()
        try await wait { model.agents[0].link == .readable }
        return (model, session, { skipped += 1 })
    }

    @MainActor
    private func wait(line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition(), "not reached", line: line)
    }

    @MainActor
    private func words(_ model: PanelModel) -> String { IconWords.text(model.iconState, agents: model.agents, unknown: model.unknown) }

    @MainActor
    func testShownLikeEveryOtherWaitingItem() async throws {
        let fake = MadeUpMenu(.success(menu(waiting: false)))
        let (model, session, skip) = try await open(fake)
        XCTAssertEqual(model.home.emptyTitle, "Can’t tell if anything needs attention")
        XCTAssertEqual(words(model), "Status of Duet unknown")

        fake.result = .success(menu(waiting: true))
        await session.refresh()
        try await wait { !model.home.cards.isEmpty }
        guard !model.home.cards.isEmpty else { return }
        XCTAssertEqual(model.iconState, .needsUser(count: 1))
        XCTAssertEqual(words(model), "1 item needs attention")
        XCTAssertEqual(model.home.count, 1)
        XCTAssertEqual(model.home.rows[0].status, "Needs attention, menu only")
        XCTAssertFalse(model.home.rows[0].hasNews)
        let card = model.home.cards[0]
        XCTAssertEqual(card.title, "Duet needs attention")
        XCTAssertEqual(card.kind, "Finish in Claude Duet")
        XCTAssertEqual(card.body, "")
        XCTAssertEqual(card.buttons.map(\.title), ["Open Claude Duet"])
        XCTAssertEqual(card.buttonNote, "Opens a Claude Duet window")
        let attention = try XCTUnwrap(model.waiting.first)
        XCTAssertEqual(Notifier.text(attention, model.agents[0]), "Duet needs attention")
        XCTAssertFalse(AppSettings().notifies(.duet))

        skip()
        model.press(card.buttons[0], gesture: UserGesture())
        try await wait { !fake.pressed.isEmpty }
        XCTAssertEqual(fake.pressed, ["Needs you"])

        fake.result = .success(menu(waiting: false))
        await session.refresh()
        try await wait { model.home.cards.isEmpty }
        XCTAssertEqual(words(model), "Status of Duet unknown")
        await model.stop()
    }

    /// The panel recognises the card by its English title.
    @MainActor
    func testChineseMenuShowsTheSameCard() async throws {
        for words in ["需要您处理", "待您處理"] {
            let rows = [words, "停止共享"].map { MenuRow(title: $0, enabled: true) }
            let fake = MadeUpMenu(.success(MenuSnapshot(pid: 7, title: words, status: words, rows: rows)))
            let (model, _, skip) = try await open(fake)
            try await wait { !model.home.cards.isEmpty }
            let card = try XCTUnwrap(model.home.cards.first)
            XCTAssertEqual(card.title, "Duet needs attention")
            XCTAssertEqual(model.home.rows[0].status, "Needs attention, menu only")
            XCTAssertEqual(card.buttons.map(\.title), ["Open Claude Duet"])
            skip()
            model.press(card.buttons[0], gesture: UserGesture())
            try await wait { !fake.pressed.isEmpty }
            XCTAssertEqual(fake.pressed, [words])
            await model.stop()
        }
    }

    @MainActor
    func testPressIsBoundToTheMenuThatWasShown() async throws {
        let fake = MadeUpMenu(.success(menu(waiting: true)))
        let (model, session, skip) = try await open(fake)
        let old = try XCTUnwrap(model.home.cards.first?.buttons.first)
        // The same place now holds another row.
        fake.result = .success(menu(waiting: true, extra: [MenuRow(title: "Sign In", enabled: true)]))
        skip()
        model.press(old, gesture: UserGesture())
        try await wait { model.notice?.hasPrefix("Couldn’t complete “") == true }
        await session.refresh()
        try await wait { model.home.cards.first?.buttons.first?.action != old.action }
        skip()
        model.press(old, gesture: UserGesture())
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(fake.pressed, [])
        model.press(try XCTUnwrap(model.home.cards.first?.buttons.first), gesture: UserGesture())
        try await wait { !fake.pressed.isEmpty }
        XCTAssertEqual(fake.pressed, ["Needs you"])
        await model.stop()
    }

    @MainActor
    func testUnreadableMenuIsUnknownNotCleared() async throws {
        let fake = MadeUpMenu(.success(menu(waiting: true)))
        let (model, session, _) = try await open(fake)
        fake.result = .failure(.unavailable)
        await session.refresh()
        try await wait { model.agents[0].link == .unreadable(.menuUnavailable) }
        let card = try XCTUnwrap(model.home.cards.first)
        XCTAssertEqual(card.title, "Duet needed attention when last read")
        XCTAssertEqual(card.note, "The menu can’t be read now, so the current state is unknown.")
        XCTAssertEqual(card.buttons.map(\.title), ["Open Claude Duet"])
        XCTAssertTrue(words(model).contains("Status of Duet unknown"))
        model.route = .agent(.duet)
        let text = try XCTUnwrap(model.conversation?.top.first?.text)
        XCTAssertTrue(text.contains("System Settings › Menu Bar"), text)
        XCTAssertFalse(text.localizedCaseInsensitiveContains("Duet’s settings"), text)

        fake.result = .failure(.notRunning)
        await session.refresh()
        try await wait { model.home.cards.isEmpty }
        XCTAssertEqual(model.home.emptyTitle, "Can’t tell if anything needs attention")
        XCTAssertTrue(words(model).contains("Status of Duet unknown"))
        await model.stop()
    }

    @MainActor
    func testFunctionsExplainTheIconRequirementForMenuMirroring() async throws {
        let (model, _, _) = try await open(MadeUpMenu(.success(menu(waiting: false))))
        model.route = .agent(.duet)
        model.press(try XCTUnwrap(model.conversation?.more), gesture: UserGesture())
        let rows = try XCTUnwrap(model.conversation?.functions.last?.rows)
        XCTAssertEqual(rows.last?.title, "These actions need Duet’s menu bar icon")
        XCTAssertNil(rows.last?.button)
        await model.stop()
    }
}

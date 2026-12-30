import AgentCore
import SwiftUI
import XCTest
@testable import AgentUI

/// Choosing which agents to show, and in which order.
@MainActor
final class AgentChoiceTests: XCTestCase {
    func testOrderAndHidingChangeRowsAndShortcuts() async {
        let stage = await Stage([(.dot, .quiet), (.muse, .quiet), (.duet, .quiet), (.gemini, .quiet)])
        stage.model.agentOrder = [.gemini, .dot]
        XCTAssertEqual(stage.model.home.rows.map(\.agent.id), [.gemini, .dot, .muse, .duet])
        stage.model.hiddenAgents = [.dot]
        XCTAssertEqual(stage.model.home.rows.map(\.agent.id), [.gemini, .muse, .duet])
        XCTAssertEqual(stage.model.home.rows.map(\.number), [1, 2, 3])
        stage.model.handle(.agent(2))
        XCTAssertEqual(stage.model.route, .agent(.muse))
        // The page that is open goes away with its agent.
        stage.model.hiddenAgents = [.dot, .muse]
        XCTAssertEqual(stage.model.route, .home)
        await stage.end()
    }

    func testManageStaysWhenNoAgentIsShown() async throws {
        let stage = await Stage([(.dot, .quiet)])
        var opened = 0
        stage.model.host.openSettings = { opened += 1 }
        stage.model.hiddenAgents = [.dot]
        XCTAssertEqual(stage.model.home.title, "No agents shown")
        XCTAssertTrue(stage.model.home.rows.isEmpty)
        stage.skipClickDelay()
        stage.model.press(try XCTUnwrap(stage.model.home.manage), gesture: UserGesture())
        XCTAssertEqual(opened, 1)
        await stage.end()
    }

    /// A message that waited comes back as a draft when its agent is hidden. It must not be forgotten.
    func testDraftIsNamedOnTheHomePageAndBeforeQuitting() async {
        let stage = await Stage([(.dot, .quiet), (.muse, .quiet), (.gemini, .newReply)])
        stage.model.drafts = [.muse: "Free up\nThursday", .dot: "  \n", .gemini: "Later"]
        let rows = stage.model.home.rows
        XCTAssertEqual(rows[1].line, "Draft: Free up Thursday")
        XCTAssertFalse(rows[1].isShort)
        XCTAssertFalse(rows[0].line.hasPrefix("Draft"), "only spaces")
        XCTAssertTrue(rows[2].hasNews)
        XCTAssertFalse(rows[2].line.hasPrefix("Draft"), "a new reply counts more")
        stage.model.hiddenAgents = [.muse]
        XCTAssertEqual(stage.model.agentsWithUnsentText.map(\.id), [.muse, .gemini])
        XCTAssertEqual(stage.model.unsentTextWarning, "Unsent text for Muse and Gemini will be lost.")
        await stage.end()
    }

    func testMovingARow() {
        let order = ["dot", "muse", "duet", "gemini"]
        XCTAssertEqual(SettingsView.order(order, moving: "gemini", to: "dot"), ["gemini", "dot", "muse", "duet"])
        XCTAssertEqual(SettingsView.order(order, moving: "dot", to: "duet"), ["muse", "duet", "dot", "gemini"])
        XCTAssertNil(SettingsView.order(order, moving: "dot", to: "dot"))
        XCTAssertNil(SettingsView.order(order, moving: "some dropped text", to: "dot"))
    }

    func testOrderIsStoredAndNewAgentsComeLast() throws {
        var settings = AppSettings()
        XCTAssertEqual(settings.ordered(AgentIdentity.all, id: \.id), AgentIdentity.all)
        settings.agentOrder = ["duet", "dot"]
        settings = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(settings.ordered(AgentIdentity.all, id: \.id).map(\.id), [.duet, .dot, .muse, .gemini])
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).agentOrder, [])
    }

    func testPictures() async throws {
        AgentArtwork.isOn = false
        defer { AgentArtwork.isOn = true }
        let stage = await Stage([(.dot, .quiet), (.muse, .quiet), (.duet, .menuOnly), (.gemini, .quiet)])
        var settings = AppSettings()
        settings.hiddenAgents = ["duet"]
        settings.agentOrder = ["gemini", "dot"]
        let installed: [AgentID: String] = [.dot: "1.2026.350", .duet: "1.4", .gemini: "3.1.0"]
        for dark in [false, true] {
            var panel = OffscreenPanel(
                SettingsView(settings: .constant(settings), installed: installed, unsent: [.duet, .dot], clearHistory: { _ in }).frame(
                    height: 1100), dark: dark)
            await stage.settle()
            try save(XCTUnwrap(panel.png(dark: dark)), "settings-agents" + (dark ? "-dark" : "-light"))
            stage.model.hiddenAgents = [.muse, .duet]
            panel = OffscreenPanel(PanelView(model: stage.model), dark: dark)
            await stage.settle()
            try save(XCTUnwrap(panel.png(dark: dark)), "home-two-agents" + (dark ? "-dark" : "-light"))
            stage.model.hiddenAgents = [.dot, .muse, .duet, .gemini]
            panel = OffscreenPanel(PanelView(model: stage.model), dark: dark)
            await stage.settle()
            try save(XCTUnwrap(panel.png(dark: dark)), "home-no-agents" + (dark ? "-dark" : "-light"))
        }
        await stage.end()
    }

    private func save(_ data: Data, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["YOURTURNBAR_SCREENS"] else { return }
        let folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(name + ".png"))
    }
}

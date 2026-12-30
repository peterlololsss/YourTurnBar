import AgentCore
import XCTest
@testable import AgentUI

/// ChatGPT has paused the Dot. The panel only shows the way there.
@MainActor final class PausedTests: XCTestCase {
    func testPanelOnlyOffersTheWayToTheVendor() async {
        let backend = ScriptedBackend(.dot)
        backend.show(["OK."])
        let stage = await Stage(backends: [backend])
        backend.show(["OK."], gate: .locked(.awaitingReply(since: Date())))
        await stage.settle(0.1)
        _ = await stage.model.session(.dot)?.send("second message")
        backend.show(["OK."], gate: .unavailable, unread: .some, link: .unreadable(.paused))
        await stage.wait("paused") { stage.state(.dot).link == .unreadable(.paused) }

        let home = stage.model.home
        XCTAssertEqual(home.rows[0].status, "Dot is paused")
        XCTAssertEqual(home.emptyTitle, "Can’t tell if anything needs attention")
        XCTAssertEqual(stage.model.iconState, .cannotRead)

        stage.model.route = .agent(.dot)
        guard let talk = stage.model.conversation, let banner = talk.top.first(where: { $0.id == "link" }) else { return XCTFail() }
        XCTAssertEqual(banner.title, "Dot is paused")
        XCTAssertTrue(banner.text.contains("Check the reason there before resuming."))
        XCTAssertEqual(talk.top.flatMap(\.buttons).map(\.title), ["Open ChatGPT"])
        XCTAssertEqual(talk.top.flatMap(\.buttons).map(\.action), [.openVendor(.dot)])
        // The waiting text is there, and can only be taken back.
        XCTAssertTrue(talk.bottom.contains { $0.quote == "second message" })
        XCTAssertEqual(talk.bottom.flatMap(\.buttons).map(\.title), ["Edit"])
        XCTAssertEqual(backend.sent, [])
        await stage.end()
    }

    func testTextInTheFieldStays() async {
        let backend = ScriptedBackend(.dot)
        backend.show(gate: .unavailable, link: .unreadable(.paused))
        let stage = await Stage(backends: [backend])
        stage.model.drafts[.dot] = "not finished"
        stage.model.route = .agent(.dot)
        XCTAssertEqual(stage.model.conversation?.input?.isEditable, true)
        XCTAssertEqual(stage.model.conversation?.input?.send.isEnabled, false)
        stage.model.send(.dot)
        XCTAssertEqual(stage.model.drafts[.dot], "not finished")
        await stage.end()
    }
}

import AgentCore
import XCTest
@testable import AgentUI

/// Every FakeScenario must end in the right words, banners and enabled buttons.
@MainActor
final class ScenarioTests: XCTestCase {
    private struct Expected {
        var status = ""
        /// Kind, title and body of the first item.
        var card: [String]?
        /// Buttons on the home page card, disabled ones in brackets.
        var buttons: [String] = []
        /// Ids of banners in the conversation.
        var banners: [String] = []
        var send: String? = "Send"
        var isOff = false
        var emptyTitle = "Nothing needs attention"
    }

    private func expected(_ scenario: FakeScenario) -> Expected {
        let approval = ["Deny", "Allow Once", "Always Allow…"]
        switch scenario {
        case .quiet, .slowSend, .sendLocked, .uncertainSend, .rejectedSend, .newReply: return Expected()
        case .waitingQuestion:
            return Expected(card: ["Question", "", "Move Friday’s review to 3 PM?"], buttons: ["Reply", "Dismiss"], emptyTitle: "")
        case .choiceCard:
            return Expected(
                card: ["Choice", "", "Both drafts are ready. Which one should be sent?"],
                buttons: ["Formal", "Short", "Dismiss", "Reply in Text"],
                emptyTitle: "")
        case .approval, .approvalUrgent, .approvalLate:
            return Expected(
                card: ["Approval", "Manage files", "Allow the assistant to move or rename a file?"], buttons: approval, emptyTitle: "")
        case .repeatedApproval:
            return Expected(card: ["Approval", "", "Run “swift test” in the terminal?"], buttons: ["Deny", "Allow Once"], emptyTitle: "")
        case .folderAccess:
            return Expected(
                card: ["Finish in Muse", "Access to the Documents folder is required", ""], buttons: ["Open Muse", "Mark as Done"],
                emptyTitle: "")
        case .working: return Expected(status: "Working")
        case .stuck: return Expected(status: "Working for 95 s, longer than usual", banners: ["stuck"])
        case .failedTurn:
            return Expected(
                card: ["Failed", "Something went wrong while running the task", ""], buttons: ["Retry", "Dismiss"], emptyTitle: "")
        case .needsWarmUp:
            return Expected(
                status: "Preparation required", banners: ["prepare"], send: "Queue", emptyTitle: "Can’t tell if anything needs attention")
        case .asleep: return Expected(status: "Idle", banners: ["prepare"], send: "Queue")
        case .dialogOpen:
            return Expected(
                status: "Blocked by a dialog", card: ["Input blocked", "Dialog “Settings” is open in Muse", ""],
                buttons: ["Show Conversation"], banners: ["blocked"], emptyTitle: "")
        case .foreignDraft: return Expected(status: "Blocked by unsent text in Muse", banners: ["blocked"])
        case .inCall: return Expected(status: "In call", banners: ["call"])
        case .cannotRead: return off("Unsupported version of Muse")
        case .timedOut: return off("Reading timed out")
        case .silent: return off("No recent reading")
        case .notRunning: return off("Not running")
        case .helperNotRunning: return off("Not detected")
        case .noPermission: return Expected(status: "Permission required", banners: ["link"], send: nil, isOff: true, emptyTitle: "")
        case .notConnected: return off("Not connected")
        case .menuOnly:
            return Expected(status: "Menu only", banners: ["link"], send: nil, emptyTitle: "Can’t tell if anything needs attention")
        case .menuNeedsYou:
            return Expected(
                status: "Menu only", card: ["Finish in Muse", "Needs you", ""], buttons: ["Open Muse", "Mark as Done"], banners: ["link"],
                send: nil,
                emptyTitle: "")
        }
    }

    private func off(_ status: String) -> Expected {
        Expected(status: status, banners: ["link"], send: nil, isOff: true, emptyTitle: "Can’t tell if anything needs attention")
    }

    func testEveryScenario() async {
        for scenario in FakeScenario.allCases {
            let stage = await Stage(scenario)
            if scenario == .silent { await stage.wait("stale") { stage.state().link == .unreadable(.stale) } }
            let want = expected(scenario), home = stage.model.home, name = scenario.rawValue
            XCTAssertEqual(home.rows.first?.status.replacingOccurrences(of: "96", with: "95"), want.status, name)
            XCTAssertEqual(home.rows.first?.isOff, want.isOff, name)
            XCTAssertEqual(home.cards.first.map { [$0.kind, $0.title, $0.body] }, want.card, name)
            XCTAssertEqual(home.cards.first?.buttons.map { $0.isEnabled ? $0.title : "[\($0.title)]" } ?? [], want.buttons, name)
            XCTAssertEqual(home.emptyTitle, want.emptyTitle, name)
            XCTAssertEqual(
                home.rows.first?.hasNews, [.newReply, .waitingQuestion, .choiceCard, .repeatedApproval].contains(scenario), name)
            XCTAssertEqual(home.banners.map(\.id), scenario == .noPermission ? ["permission"] : [], name)

            stage.model.route = .agent(.muse)
            stage.model.drafts[.muse] = "x"
            let talk = stage.model.conversation
            XCTAssertEqual(((talk?.top ?? []) + (talk?.bottom ?? [])).map(\.id), want.banners, name)
            XCTAssertEqual(talk?.input?.send.title, want.send ?? "Send", name)
            XCTAssertEqual(talk?.input?.send.isEnabled ?? false, want.send != nil && !["dialogOpen", "foreignDraft"].contains(name), name)
            // Without a way to send there is no field, except for text that is there already.
            XCTAssertEqual(talk?.input?.isEditable, true, name)
            var empty = stage.model.agents[0]
            empty.lastReadAt = nil
            XCTAssertEqual(Presenter(now: Date()).conversation(empty, showsFunctions: false).input == nil, want.send == nil, name)
            await stage.settle(0.1)
            XCTAssertEqual(stage.state().unreadCount, 0, name)
            await stage.end()
        }
    }

    /// The ChatGPT account may have no Dot. That is no fault, unless there is nothing else to look at.
    func testAnAgentThatIsNotDetectedLeavesTheIconAlone() async {
        var stage = await Stage([(.dot, .helperNotRunning), (.muse, .quiet)])
        XCTAssertEqual(stage.model.iconState, .quiet)
        XCTAssertEqual(stage.model.home.emptyText, "Dot is not detected.")
        await stage.end()
        stage = await Stage([(.dot, .helperNotRunning), (.muse, .timedOut)])
        XCTAssertEqual(stage.model.iconState, .cannotRead)
        XCTAssertEqual(stage.model.home.emptyText, "Dot is not detected. Muse can’t be read.")
        await stage.end()
        stage = await Stage([(.dot, .helperNotRunning)])
        XCTAssertEqual(stage.model.iconState, .cannotRead)
        await stage.end()
    }

    func testEveryReasonAndFailureHasWords() {
        let reasons: [UnreadableReason] = [
            .notRunning, .helperNotRunning, .noPermission, .needsWarmUp, .paused, .menuUnavailable,
            .interfaceChanged(code: "secret-code"), .timedOut, .stale, .notConnected,
        ]
        let problems = reasons.map { Wording.problem($0, .dot) }
        XCTAssertEqual(Set(problems.map(\.title)).count, reasons.count)
        XCTAssertFalse(problems.contains { ($0.title + $0.text).contains("secret") })
    }

    func testUrgencyAndHiddenDetails() async {
        var stage = await Stage(.approvalUrgent)
        XCTAssertTrue(stage.card!.hint.hasPrefix("Expires soon, about 1 minute after the request"))
        XCTAssertTrue(stage.card!.hintIsWarning)
        await stage.end()
        stage = await Stage(.approvalLate)
        XCTAssertTrue(stage.card!.hint.contains("Probably expired. If allowed, a follow-up message is needed."))
        await stage.end()

        stage = await Stage(.approval, speed: 20)
        XCTAssertTrue(stage.card!.isExpanding)
        XCTAssertEqual(stage.card!.buttons.filter(\.isEnabled).map(\.title), ["Deny"])
        var state = stage.state()
        state.cards[0].firstSeenAt -= 10
        let late = Presenter(now: Date()).card(state.cards[0], state, id: "x", isHome: true)
        XCTAssertFalse(late.isExpanding)
        XCTAssertEqual(late.buttons.filter(\.isEnabled).map(\.title), ["Deny", "Open Muse"])
        await stage.end()
    }

    func testUnknownAgentsAreNamed() async {
        let stage = await Stage([(.dot, .quiet), (.muse, .notRunning), (.duet, .menuOnly)])
        XCTAssertEqual(stage.model.home.emptyTitle, "No open items in the agents checked")
        XCTAssertTrue(stage.model.home.emptyText.contains("Muse and Duet can’t be read and may need attention."))
        stage.model.hiddenAgents = [.muse, .duet]
        XCTAssertEqual(stage.model.home.emptyTitle, "Nothing needs attention")
        XCTAssertEqual(stage.model.iconState, .quiet)
        await stage.end()
    }

    func testVendorUnreadWithoutText() async {
        let backend = ScriptedBackend(.dot)
        backend.show(["OK."], unread: .some)
        let stage = await Stage(backends: [backend])
        // On the first look the mark stands for the newest reply. That one is there to be read.
        XCTAssertTrue(stage.model.home.rows[0].hasNews)
        XCTAssertEqual(stage.model.home.rows[0].status, "")
        stage.model.route = .agent(.dot)
        await stage.wait("read") { stage.state(.dot).unreadCount == 0 }
        stage.model.route = .home
        XCTAssertFalse(stage.model.home.rows[0].hasNews)
        backend.show(["OK."], unread: .none)
        await stage.settle(0.1)
        // A minute later the mark comes on again and no text follows.
        for _ in 0..<60 { stage.skipClickDelay() }
        backend.show(["OK."], unread: .some)
        await stage.settle(0.1)
        XCTAssertFalse(stage.model.home.rows[0].hasNews)
        for _ in 0..<11 { stage.skipClickDelay() }
        await stage.settle(1.1)
        XCTAssertEqual(stage.model.home.rows[0].status, "Unread, not readable here")
        XCTAssertTrue(stage.model.home.rows[0].hasNews)
        await stage.end()
    }

    /// The window can be lower than the panel wants to be. The input must not be what gets cut off.
    func testSmallScreen() async throws {
        let stage = await Stage(.approvalUrgent)
        stage.model.route = .agent(.muse)
        let panel = OffscreenPanel(PanelView(model: stage.model))
        panel.fix(height: 340)
        panel.host.layoutSubtreeIfNeeded()
        let field = try XCTUnwrap(panel.find(InputScrollView.self))
        XCTAssertTrue(panel.host.bounds.contains(field.convert(field.bounds, to: panel.host)))
        await stage.end()
    }
}

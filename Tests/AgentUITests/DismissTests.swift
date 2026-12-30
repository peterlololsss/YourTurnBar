import AgentCore
import XCTest
@testable import AgentUI

/// "Dismiss" on a choice, and steps that are left to the vendor's app.
@MainActor
final class DismissTests: XCTestCase {
    private func dismiss(_ stage: Stage, _ cardID: String) -> PanelButton? {
        stage.buttons.first {
            guard case .settleCard(_, let shown, _) = $0.action else { return false }
            return shown.id == cardID
        }
    }

    /// Requests that can still be answered or put aside, on both pages. A settled one may stay in the state, but not in sight.
    private func shown(_ stage: Stage, _ agent: AgentID) -> [[String]] {
        let route = stage.model.route
        defer { stage.model.route = route }
        return [PanelRoute.home, .agent(agent)].map { page in
            stage.model.route = page
            let cards = page == .home ? stage.model.home.cards : stage.model.conversation?.cards ?? []
            return cards.compactMap { card in
                for button in card.buttons { if case .settleCard(_, let state, _) = button.action { return state.id } }
                return "without a button: " + card.said.joined(separator: " ")
            }
        }
    }

    func testDismissPutsAsideThatChoiceAndSendsNothing() async throws {
        for agent in AgentIdentity.all {
            for route in [PanelRoute.home, .agent(agent.id)] {
                let place = "\(agent.name) \(route)"
                let backend = ScriptedBackend(agent)
                let cards = [
                    VendorChoices.card("Which first?", ["A", "B"], id: "1"), VendorChoices.card("Which second?", ["C", "D"], id: "2"),
                    VendorChoices.card("Which third?", ["E"], id: "3"),
                ]
                backend.show(["Done."], cards: cards)
                let stage = await Stage(backends: [backend])
                stage.model.route = route
                XCTAssertEqual(shown(stage, agent.id), [["1", "2", "3"], ["1", "2", "3"]], place)
                let button = try XCTUnwrap(dismiss(stage, "2"), place)
                XCTAssertEqual(button.title, "Dismiss", place)
                XCTAssertEqual(button.style, .quiet, place)
                XCTAssertTrue(button.isEnabled, place)
                XCTAssertEqual(button.help, "Removes this item from YourTurnBar. \(agent.name) is not notified.", place)
                stage.skipClickDelay()
                stage.model.press(button, gesture: UserGesture())
                await stage.wait(place) { shown(stage, agent.id) == [["1", "3"], ["1", "3"]] }
                // The vendor still shows it. It does not come back.
                backend.show(["Done."], cards: cards)
                await stage.settle()
                XCTAssertEqual(shown(stage, agent.id), [["1", "3"], ["1", "3"]], place)
                XCTAssertEqual(backend.answers.count, 0, place)
                XCTAssertEqual(backend.performed.count, 0, place)
                XCTAssertEqual(backend.sent, [], place)
                await stage.end()
            }
        }
    }

    /// What was on the screen is what is put aside, not what stands there by now.
    func testDismissOfAChangedChoiceLeavesTheNewOne() async throws {
        let backend = ScriptedBackend(.muse)
        backend.show(["Done."], cards: [VendorChoices.card("Which one?", ["A", "B"])])
        let stage = await Stage(backends: [backend])
        let old = try XCTUnwrap(dismiss(stage, "1"))
        backend.show(["Done."], cards: [VendorChoices.card("Delete which one?", ["A", "B"])])
        await stage.wait("changed") { stage.card?.body == "Delete which one?" }
        stage.skipClickDelay()
        stage.model.press(old, gesture: UserGesture())
        await stage.settle()
        XCTAssertEqual(stage.card?.body, "Delete which one?")
        XCTAssertEqual(backend.answers.count, 0)
        await stage.end()
    }

    func testNoDismissWhileAnAnswerIsOnItsWay() async {
        for agent in AgentIdentity.all {
            let backend = ScriptedBackend(agent)
            backend.answerDelay = 1.2
            backend.show(["Done."], cards: [VendorChoices.card("Which one?", ["A", "B"])])
            let stage = await Stage(backends: [backend])
            stage.model.route = .home
            XCTAssertNotNil(dismiss(stage, "1"), agent.name)
            stage.skipClickDelay()
            stage.click("A")
            await stage.wait("on its way") { backend.answers.count == 1 }
            for route in [PanelRoute.home, .agent(agent.id)] {
                stage.model.route = route
                XCTAssertNotNil(stage.card, "\(agent.name) \(route)")
                XCTAssertNil(dismiss(stage, "1"), "\(agent.name) \(route)")
                XCTAssertNil(stage.button("Dismiss"), "\(agent.name) \(route)")
            }
            XCTAssertEqual(backend.answers.map(\.optionID), ["0"], agent.name)
            await stage.end()
        }
    }

    /// The new backends know such a step only by the words of its buttons, or by nothing at all.
    func testAStepWithoutATitle() async {
        for agent in AgentIdentity.all {
            for body in ["Continue", "Yes, go on\nNot yet", ""] {
                let backend = ScriptedBackend(agent)
                backend.show(
                    ["Done."],
                    cards: [
                        ActionCard(
                            id: "1", kind: .handOff, title: "", body: body, options: [], handOffFunction: .openVendor,
                            staysAfterAnswer: false)
                    ])
                let stage = await Stage(backends: [backend])
                for route in [PanelRoute.home, .agent(agent.id)] {
                    let place = "\(agent.name) \(route) \(body)"
                    stage.model.route = route
                    XCTAssertEqual(stage.card?.kind, "Finish in \(agent.vendorAppName)", place)
                    XCTAssertEqual(stage.card?.title, "", place)
                    XCTAssertEqual(stage.card?.body, body, place)
                    XCTAssertEqual(stage.card?.note, "This step can only be completed in \(agent.vendorAppName).", place)
                    XCTAssertEqual(stage.card?.buttons.map(\.title), ["Open \(agent.vendorAppName)", "Mark as Done"], place)
                }
                XCTAssertEqual(stage.model.home.cards.count, 1, agent.name)
                stage.skipClickDelay()
                stage.click(id: "settle")
                await stage.wait("done") { shown(stage, agent.id) == [[], []] }
                XCTAssertEqual(backend.answers.count, 0)
                XCTAssertEqual(backend.performed.count, 0)
                await stage.end()
            }
        }
    }
}

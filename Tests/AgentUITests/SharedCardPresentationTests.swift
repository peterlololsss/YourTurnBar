import AgentCore
import SwiftUI
import XCTest
@testable import AgentUI

@MainActor
final class SharedCardPresentationTests: XCTestCase {
    private let prompt = "Which version should I use?"
    private let choices = [
        CardOption(id: "short", label: "Use the short draft", role: .choice),
        CardOption(id: "detailed", label: "Use the version with a full explanation and examples", role: .choice),
    ]

    func testQuickReplyGoesToTheSelectedVendorOnce() async {
        for agent in [AgentIdentity.muse, .gemini, .duet] {
            let backend = ScriptedBackend(agent)
            let card = ActionCard(
                id: agent.id.rawValue, kind: .choice, title: "", body: prompt,
                options: choices, isQuickReply: agent.id != .gemini)
            backend.show([prompt], cards: [card])
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(agent.id)
            await stage.wait("card for \(agent.name)") { stage.card != nil }
            XCTAssertEqual(stage.card?.kind, agent.id == .gemini ? "Choice" : "Quick replies")
            XCTAssertEqual(stage.card?.body, "", "The prompt is already immediately above the options")
            XCTAssertEqual(stage.card?.buttons.prefix(2).map(\.title), choices.map(\.label))
            XCTAssertEqual(backend.answers.count, 0)
            stage.skipClickDelay()
            stage.click(id: "option.detailed", agent.id)
            await stage.wait("one answer for \(agent.name)") { backend.answers.count == 1 }
            XCTAssertEqual(backend.answers.map(\.optionID), ["detailed"])
            XCTAssertEqual(backend.answers.first?.shownFingerprint, card.fingerprint)
            await stage.end()
        }
    }

    func testSharedCardsFitAndKeepApprovalEvidence() throws {
        let details = [
            CardDetail(.path, "~/Documents/preview/report.md"),
            CardDetail(.command, "build-preview --check-only"),
        ]
        let approve = ActionCard(
            id: "muse", kind: .approval, title: "Create a local preview?",
            body: "Muse wants to run the command below on this Mac.",
            details: .shown(details),
            options: [
                CardOption(id: "deny", label: "Deny", role: .deny),
                CardOption(id: "allow", label: "Allow", role: .approve),
            ])
        let geminiBody = "Which plan should I use?\nThe preview step can be reviewed before anything is published."
        let gemini = ActionCard(
            id: "gemini", kind: .choice, title: "", body: geminiBody, options: choices,
            bodyLayout: MessageLayout([
                .heading([MessageSpan("Which plan should I use?")], level: 3),
                .paragraph([MessageSpan("The preview step can be reviewed before anything is published.")]),
            ]))
        let duet = ActionCard(
            id: "duet", kind: .choice, title: "", body: prompt,
            options: choices, isQuickReply: true)
        let model = PanelModel(sessions: [])
        let presenter = Presenter(now: Date())
        let now = Date()
        let cards = [(AgentIdentity.muse, approve), (.gemini, gemini), (.duet, duet)].map { agent, card in
            let state = AgentState(identity: agent)
            return presenter.card(CardState(card: card, firstSeenAt: now, notSeenAt: now), state, id: card.id, isHome: false)
        }
        XCTAssertEqual(cards[0].details, details)
        XCTAssertNil(cards[0].bodyLineLimit)
        XCTAssertEqual(cards[1].bodyLayout, gemini.bodyLayout)
        XCTAssertTrue(cards[2].isQuickReply)
        var withoutDetails = approve
        withoutDetails.details = .collapsed
        let hidden = presenter.card(
            CardState(card: withoutDetails, firstSeenAt: now), AgentState(identity: .muse),
            id: "hidden", isHome: false)
        XCTAssertEqual(hidden.buttons.first { $0.id.hasSuffix("/option.allow") }?.isEnabled, false)

        for (width, dark): (CGFloat, Bool) in [(320, true), (380, false)] {
            let content = VStack(spacing: 4) {
                ForEach(cards) { CardView(model: model, card: $0) }
            }
            .padding(.vertical, 8)
            .foregroundStyle(Style.ink)
            .frame(width: width)
            .background(Style.panel)
            .environment(\.colorScheme, dark ? .dark : .light)
            let panel = OffscreenPanel(content, dark: dark)
            XCTAssertEqual(panel.host.fittingSize.width, width, accuracy: 1)
            XCTAssertGreaterThan(panel.host.fittingSize.height, 310)
            if let output = ProcessInfo.processInfo.environment["YOURTURNBAR_CARD_PREVIEW_DIR"] {
                let name = dark ? "cards-dark.png" : "cards-light.png"
                try XCTUnwrap(panel.png(dark: dark)).write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
            }
        }
    }
}

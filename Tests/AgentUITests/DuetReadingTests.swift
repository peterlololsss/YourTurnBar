import AgentCore
import XCTest
@testable import AgentUI

final class DuetReadingTests: XCTestCase {
    func testDuetPermissionAppearsInAttentionAndOffersNativeReviewOnly() throws {
        let now = Date()
        var state = AgentState(identity: .duet)
        state.link = .readable
        state.cards = [
            CardState(
                card: ActionCard(
                    id: "duet-permission.example", kind: .approval,
                    title: "Duet requests permission", body: "Read the sample calendar", options: []),
                firstSeenAt: now)
        ]
        let waiting = AttentionRules.derive(state)
        XCTAssertEqual(waiting.map(\.kind), [.approval])
        let presenter = Presenter(now: now)
        let home = presenter.home(agents: [state], waiting: waiting, unknown: [])
        let conversation = presenter.conversation(state, showsFunctions: false)
        for cards in [home.cards, conversation.cards] {
            let card = try XCTUnwrap(cards.first)
            XCTAssertEqual(card.body, "Read the sample calendar")
            XCTAssertEqual(card.buttons.map(\.action), [.openVendor(.duet)])
        }
    }

    func testDuetLinkReferenceShowsOnlyLinksOutsideTheTranscript() {
        let now = Date()
        let inline = MessageBlock.paragraph([MessageSpan("Source in the reply")])
        let detached = MessageBlock.paragraph([MessageSpan("Source from an older reply")])
        let links = MessageLayout([inline, detached])
        var state = AgentState(identity: .duet)
        let item = ConversationItem(
            author: .agent, text: "Comparison", seenAt: now,
            layout: MessageLayout([.paragraph([MessageSpan("Comparison")]), inline]))
        state.items = [item]
        state.cards = [
            CardState(
                card: ActionCard(
                    id: "duet-transcript-links.test", kind: .reference, title: "Duet links",
                    body: links.copyText, options: [], bodyLayout: links), firstSeenAt: now)
        ]

        let presenter = Presenter(now: now)
        let presentation = presenter.conversation(state, showsFunctions: false)
        XCTAssertEqual(presentation.messages.first?.layout?.blocks.last, inline)
        XCTAssertEqual(presentation.cards.first?.bodyLayout?.blocks, [detached])
        XCTAssertEqual(presentation.cards.first?.body, "Source from an older reply")
        state.items.append(ConversationItem(author: .agent, text: "Older reply", seenAt: now, layout: MessageLayout([detached])))
        XCTAssertTrue(presenter.conversation(state, showsFunctions: false).cards.isEmpty)
    }

    func testRepeatedDuetCodeIsShownOncePerReplyAndRemainsAvailableAcrossTurns() {
        let code = MessageBlock.code("let result = 1\n    print(result)", language: nil)
        let now = Date()
        func message(_ text: String, author: MessageAuthor = .agent) -> ConversationItem {
            let layout = author == .agent ? MessageLayout([.paragraph([MessageSpan(text)]), code]) : nil
            return ConversationItem(author: author, text: text, seenAt: now, layout: layout)
        }
        var state = AgentState(identity: .duet)
        state.items = [message("First segment"), message("Another segment"), message("Next turn", author: .user), message("Same example")]
        state.cards = [
            CardState(
                card: ActionCard(
                    id: "clipped", kind: .reference, title: "Code block",
                    body: "code", options: [], bodyLayout: MessageLayout([code])), firstSeenAt: now)
        ]
        let presentation = Presenter(now: now).conversation(state, showsFunctions: false)
        XCTAssertEqual(presentation.messages.map(\.text), state.items.map(\.text))
        let shown = presentation.messages.map { $0.layout?.blocks.contains(code) ?? false }
        XCTAssertEqual(shown, [true, false, false, true])
        XCTAssertTrue(presentation.cards.isEmpty)
        XCTAssertTrue(state.items[1].layout?.blocks.contains(code) == true)
    }
}

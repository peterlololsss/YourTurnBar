import AgentCore
import XCTest
@testable import AgentUI

@MainActor
final class TimeAndOfferTests: XCTestCase {
    private func approval(_ id: String, window: ResponseWindow?) -> ActionCard {
        ActionCard(
            id: id, kind: .approval, title: "Manage files", body: "Rename \(id).md?",
            options: [CardOption(id: "0", label: "Allow", role: .approve), CardOption(id: "1", label: "Deny", role: .deny)],
            responseWindow: window)
    }

    // MARK: What was there before we looked

    func testQuestionAndMessageOfUnknownAge() async {
        let backend = ScriptedBackend(.muse)
        backend.show(["Move it to 3 PM?"])
        let stage = await Stage(backends: [backend])
        XCTAssertEqual(stage.card?.age, "Time unknown")
        backend.show(["Move it to 3 PM?", "Or to 4 PM?"])
        await stage.wait("second") { stage.card?.body == "Or to 4 PM?" }
        XCTAssertEqual(stage.card?.age, "Just now")
        stage.model.route = .agent(.muse)
        let messages = stage.model.conversation?.messages ?? []
        XCTAssertEqual(messages.map(\.isTimeKnown), [false, true])
        // In English on every Mac.
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "en_US"))
        let time = Wording.date(messages[0].seenAt)
        XCTAssertEqual(Wording.time(of: messages[0]), "Time unknown. First seen by YourTurnBar: \(time)")
        XCTAssertEqual(Wording.time(of: messages[1]), messages[1].seenAt.formatted(style))
        await stage.end()
    }

    func testCardOfUnknownAge() async {
        for window in [nil, ResponseWindow.muse] {
            let backend = ScriptedBackend(.muse)
            backend.show(cards: [approval("a", window: window)])
            let stage = await Stage(backends: [backend])
            XCTAssertEqual(stage.card?.age, "Time unknown")
            if window != nil { XCTAssertEqual(stage.card?.hint, "Age unknown. May have expired.") }
            stage.model.route = .agent(.muse)
            XCTAssertEqual(stage.card?.age, "Time unknown")
            backend.show(cards: [approval("b", window: window)])
            await stage.wait("second") { stage.card?.body == "Rename b.md?" }
            XCTAssertNotEqual(stage.card?.age, "Time unknown")
            await stage.end()
        }
    }

    /// Nobody saw it begin. Then the time is a lower limit, and the line says so.
    func testDeadlineOfUnknownAge() async {
        let backend = ScriptedBackend(.muse)
        backend.show(cards: [approval("a", window: .muse)])
        let stage = await Stage(backends: [backend])
        let start = Date()
        var state = stage.state(.muse)
        for (seconds, hint) in [
            (5, "Age unknown. May have expired."), (48, "Age unknown, at least 48 s. May have expired."),
            (107, "Age unknown, at least 107 s. May have expired."),
            (109, "Age unknown, at least 109 s. Probably expired. If allowed, a follow-up message is needed."),
        ] {
            state.cards[0].firstSeenAt = start.addingTimeInterval(-Double(seconds))
            let card = Presenter(now: start).card(state.cards[0], state, id: "x", isHome: true)
            XCTAssertEqual(card.hint, hint)
            XCTAssertTrue(card.hintIsWarning)
            XCTAssertEqual(card.age, "Time unknown")
        }
        await stage.end()
    }

    func testUnconfirmedMessageOfUnknownAge() async {
        let backend = ScriptedBackend(.muse)
        backend.show(["OK."], mine: "Thursday", delivery: .notConfirmed)
        let stage = await Stage(backends: [backend])
        XCTAssertEqual(stage.card?.title, "Delivery not confirmed")
        XCTAssertEqual(stage.card?.age, "Time unknown")
        await stage.end()
    }

    // MARK: The offer to notify

    func testOfferComesAfterEverythingThatWaits() async {
        let backend = ScriptedBackend(.muse)
        backend.show(cards: [approval("a", window: nil)])
        let stage = await Stage(backends: [backend])
        stage.model.notificationOffer = [.muse]
        stage.skipClickDelay()
        XCTAssertEqual(stage.model.home.banners.filter(\.isOffer).map(\.title), ["Turn on notifications?"])
        var titles: [String] = []
        for _ in 0..<4 {
            stage.model.handle(.tab(backwards: false))
            if case .button(let id)? = stage.model.focus { titles.append(stage.buttons.first { $0.id == id }?.title ?? "") }
        }
        XCTAssertEqual(titles, ["Deny", "Allow Once", "Turn On Notifications…", "Not Now"])
        await stage.end()
    }

    /// The answer is about the agents that were named.
    func testAnswerBelongsToTheNamedAgents() async {
        let backend = ScriptedBackend(.muse)
        backend.show(["OK."])
        let stage = await Stage(backends: [backend])
        var answers: [Bool] = []
        stage.model.host.answerNotificationOffer = { answers.append($0) }
        stage.model.notificationOffer = [.muse]
        stage.skipClickDelay()
        let old = stage.button("Not Now")!
        stage.model.handle(.tab(backwards: false))
        stage.model.handle(.tab(backwards: false))
        XCTAssertEqual(stage.model.focus, .button(old.id))
        stage.model.notificationOffer = [.dot, .muse]
        XCTAssertNil(stage.model.focus)
        stage.click("Not Now")
        XCTAssertEqual(answers, [], "just changed")
        stage.skipClickDelay()
        stage.model.press(old, gesture: UserGesture())
        XCTAssertEqual(answers, [], "it named only Muse")
        stage.click("Not Now")
        XCTAssertEqual(answers, [false])
        await stage.end()
    }

    /// One thing at a time: without the permission to read there is nothing to notify about.
    func testNoOfferWhileNothingCanBeRead() async {
        let stage = await Stage(.noPermission)
        stage.model.notificationOffer = [.muse]
        XCTAssertEqual(stage.model.home.banners.map(\.id), ["permission"])
        await stage.end()
    }
}

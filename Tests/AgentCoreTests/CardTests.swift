import XCTest
@testable import AgentCore

final class CardTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let options = [
        CardOption(id: "0", label: "Allow", role: .approve),
        CardOption(id: "1", label: "Always allow", role: .approveAlways),
        CardOption(id: "2", label: "Deny", role: .deny),
    ]
    private func card(_ details: CardDetails = .shown([CardDetail(.path, "/a")]), title: String = "Write a file") -> ActionCard {
        ActionCard(id: "c", kind: .approval, title: title, details: details, options: options, responseWindow: .muse)
    }
    private func check(_ option: String, shown: ActionCard, current: ActionCard?, twice: Bool = false, age: TimeInterval = 0)
        -> AgentFailure.Code?
    {
        CardGuard.refusal(
            CardAnswer(
                card: shown, optionID: option, gesture: UserGesture(at: now.addingTimeInterval(-age)),
                confirmedTwice: twice), current: current, now: now)?.code
    }

    func testGuard() {
        XCTAssertNil(check("0", shown: card(), current: card()))
        XCTAssertEqual(check("0", shown: card(), current: nil), .cardGone)
        XCTAssertEqual(check("0", shown: card(), current: card(title: "Manage files")), .cardChanged)
        XCTAssertEqual(check("0", shown: card(), current: card(.shown([CardDetail(.path, "/b")]))), .cardChanged)
        XCTAssertEqual(check("0", shown: card(.collapsed), current: card(.collapsed)), .detailsHidden)
        XCTAssertNil(check("2", shown: card(.collapsed), current: card(.collapsed)))
        XCTAssertEqual(check("1", shown: card(), current: card()), .needsSecondClick)
        XCTAssertNil(check("1", shown: card(), current: card(), twice: true))
        XCTAssertEqual(check("0", shown: card(), current: card(), age: 60), .gestureExpired)
        XCTAssertEqual(check("9", shown: card(), current: card()), .ambiguousControl)
        var disabled = card()
        disabled.options[0].isEnabled = false
        XCTAssertEqual(check("0", shown: card(), current: disabled), .controlDisabled)
    }

    func testFingerprintIsStableAndUnambiguous() {
        XCTAssertEqual(ActionCard.digest(["a"]), "4162fddd39a3e4225e8e2392eced237fbeb34e6e218b5647d27bd4d2b9c0da24")
        XCTAssertNotEqual(ActionCard.digest(["ab", "c"]), ActionCard.digest(["a", "bc"]))
        XCTAssertEqual(card(.collapsed).baseFingerprint, card().baseFingerprint)
        XCTAssertNotEqual(card(.collapsed).fingerprint, card().fingerprint)
    }

    func testUrgencyUsesWorstCaseAge() {
        func urgency(_ age: TimeInterval) -> CardUrgency {
            CardState(card: card(), firstSeenAt: now.addingTimeInterval(-1), notSeenAt: now.addingTimeInterval(-age)).urgency(at: now)
        }
        XCTAssertEqual(urgency(17), .inTime(secondsLeft: 40))
        XCTAssertEqual(urgency(80), .mayBeTooLate)
        XCTAssertEqual(urgency(120), .probablyTooLate)
        // Already there on the first look: its real age is unknown.
        XCTAssertEqual(CardState(card: card(), firstSeenAt: now).urgency(at: now), .mayBeTooLate)
    }
}

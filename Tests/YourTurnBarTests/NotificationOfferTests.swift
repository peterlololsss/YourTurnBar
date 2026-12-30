import AgentCore
import XCTest
@testable import YourTurnBar
@testable import AgentUI

/// The system's dialog may only follow a click. Until then the panel and the settings explain.
final class NotificationOfferTests: XCTestCase {
    @MainActor
    func testOfferedOnlyWhileTheSystemHasNotAsked() {
        let all = AgentIdentity.all
        var settings = AppSettings()
        XCTAssertEqual(Notifier.offer(.notAsked, settings, shown: all), [.muse, .gemini])
        settings.notifies["gemini"] = false
        XCTAssertEqual(Notifier.offer(.notAsked, settings, shown: all), [.muse])
        for access in [Notifier.Access.unknown, .allowed, .denied] {
            XCTAssertEqual(Notifier.offer(access, settings, shown: all), [])
        }
        XCTAssertEqual(Notifier.offer(.notAsked, settings, shown: [.dot]), [])
        settings.hiddenAgents = ["muse"]
        XCTAssertEqual(Notifier.offer(.notAsked, settings, shown: all), [])
        settings.hiddenAgents = []
        settings.notifies["muse"] = false
        XCTAssertEqual(Notifier.offer(.notAsked, settings, shown: all), [])
    }

    @MainActor
    func testLookingUpTheStateIsNotAsking() async {
        let notifier = Notifier(.console)
        var seen: [Notifier.Access] = []
        notifier.onAccess = { seen.append($0) }
        await notifier.checkPermission()
        XCTAssertEqual(seen, [.notAsked])
        notifier.askForPermission()
        XCTAssertEqual(notifier.access, .allowed)
    }

    @MainActor
    func testThePanelExplainsAndPassesOnTheClick() async {
        var answers: [Bool] = []
        let model = PanelModel(sessions: [], host: PanelHost(answerNotificationOffer: { answers.append($0) }))
        var now = Date()
        model.now = { now }
        model.panelDidOpen()
        XCTAssertEqual(model.home.banners, [])
        model.notificationOffer = [.muse]
        XCTAssertEqual(answers, [], "nothing without a click")
        let banner = model.home.banners.first
        XCTAssertEqual(
            banner?.text,
            "Get notified when Muse needs attention. Notifications never include message text. macOS asks for permission next.")
        for button in banner?.buttons ?? [] { model.press(button, gesture: UserGesture()) }
        XCTAssertEqual(answers, [], "it has only just appeared under the pointer")
        now += 1
        for button in banner?.buttons ?? [] { model.press(button, gesture: UserGesture()) }
        XCTAssertEqual(answers, [true, false])
        model.notificationOffer = []
        XCTAssertEqual(model.home.banners, [])
        await model.stop()
    }
}

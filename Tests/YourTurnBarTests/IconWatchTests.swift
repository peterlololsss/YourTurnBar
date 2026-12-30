import AgentCore
import AppKit
import Carbon.HIToolbox
import XCTest
@testable import YourTurnBar
@testable import AgentUI

/// macOS drops our icon without a word when the menu bar is full.
final class IconWatchTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 1710, height: 1112)
    private let notch: ClosedRange<CGFloat> = 751...959

    private func sight(drawn: Bool = true, frame: NSRect? = nil, bar: Bool = true, resting: Bool = false) -> IconSight {
        IconSight.of(
            isDrawn: drawn, frame: frame ?? NSRect(x: 1025, y: 1074, width: 51, height: 38), screen: screen,
            notch: notch, isBarShown: bar, isResting: resting)
    }

    func testWhatCountsAsMissing() {
        XCTAssertEqual(sight(), .shown)
        // Measured on macOS 27.3: a dropped item keeps a frame that looks right, but nothing of it is drawn.
        XCTAssertEqual(sight(drawn: false), .missing)
        XCTAssertEqual(sight(frame: NSRect(x: 800, y: 1074, width: 51, height: 38)), .missing, "behind the notch")
        XCTAssertEqual(sight(frame: NSRect(x: -4000, y: 1074, width: 51, height: 38)), .missing)
        XCTAssertEqual(sight(frame: .zero), .missing)
        // Then no icon at all is drawn, and that says nothing about room.
        XCTAssertEqual(sight(drawn: false, bar: false), .unknown, "full screen, or a bar that hides itself")
        XCTAssertEqual(sight(drawn: false, resting: true), .unknown)
    }

    func testOnlyAfterAWhile() {
        let start = Date()
        var watch = IconWatch()
        func see(_ sight: IconSight, _ seconds: TimeInterval) -> Bool {
            watch.see(sight, at: start.addingTimeInterval(seconds))
            return watch.isMissing
        }
        XCTAssertFalse(see(.missing, 0))
        XCTAssertFalse(see(.missing, 9))
        // Another app with shorter menus is in front.
        XCTAssertFalse(see(.shown, 9.5))
        XCTAssertFalse(see(.missing, 12))
        // Full screen for a while: the time before it does not count.
        XCTAssertFalse(see(.unknown, 20))
        XCTAssertFalse(see(.missing, 25))
        XCTAssertFalse(see(.missing, 34))
        XCTAssertTrue(see(.missing, 35))
        XCTAssertTrue(see(.unknown, 36), "nothing new is known")
        XCTAssertFalse(see(.shown, 37))
    }

    func testFirstStartWithoutAnIconOpensThePanelOnce() {
        let start = Date()
        func opens(_ sights: [(IconSight, TimeInterval)], isFirst: Bool = true) -> Int {
            var first = FirstStart(isFirst: isFirst, at: start)
            return sights.filter { first.shouldOpen($0.0, at: start.addingTimeInterval($0.1)) }.count
        }
        XCTAssertEqual(opens([(.missing, 0), (.missing, 1), (.missing, 3), (.missing, 4), (.missing, 60)]), 1)
        XCTAssertEqual(opens([(.missing, 0), (.missing, 4)], isFirst: false), 0)
        XCTAssertEqual(opens([(.missing, 0), (.shown, 1), (.missing, 2), (.missing, 9)]), 0, "the user has seen it")
        XCTAssertEqual(opens([(.unknown, 0), (.unknown, 8)]), 0)
        XCTAssertEqual(opens([(.unknown, 0), (.missing, 60), (.missing, 70)]), 0, "too late, that would be a surprise")
    }

    func testWordsNameTheRealShortcut() {
        var words = IconNotice.words(code: 0, modifiers: UInt32(controlKey | optionKey), isRegistered: true)
        XCTAssertEqual(words.title, "No room for the YourTurnBar icon in the menu bar")
        XCTAssertTrue(words.text.hasPrefix("Open YourTurnBar with ⌃⌥A."), words.text)
        XCTAssertTrue(words.text.contains("Dot, Muse, or Gemini"))
        XCTAssertTrue(words.text.contains("Keep the Duet icon."))
        words = IconNotice.words(code: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey), isRegistered: true)
        XCTAssertEqual(words.title, "No room for the YourTurnBar icon in the menu bar")
        XCTAssertTrue(words.text.hasPrefix("Open YourTurnBar with ⇧⌘Space."), words.text)
        words = IconNotice.words(code: 0, modifiers: UInt32(controlKey | optionKey), isRegistered: false)
        XCTAssertFalse((words.title + words.text).contains("⌃⌥A"), "it would not work")
        XCTAssertTrue(words.text.contains("from Finder"))
    }

    @MainActor
    func testThePanelSaysItUntilTheUserHasSeenIt() async {
        var seen = 0
        let model = PanelModel(sessions: [], host: PanelHost(dismissIconNotice: { seen += 1 }))
        var now = Date()
        model.now = { now }
        model.panelDidOpen()
        XCTAssertEqual(model.home.banners, [])
        let notice = IconNotice.words(code: 0, modifiers: UInt32(controlKey | optionKey), isRegistered: true)
        model.iconNotice = notice
        XCTAssertEqual(model.home.banners.map(\.title), [notice.title])
        XCTAssertTrue(model.home.banners[0].isOffer, "below everything that waits")
        now += 1
        model.press(model.home.banners[0].buttons[0], gesture: UserGesture())
        XCTAssertEqual(seen, 1)
        await model.stop()
    }
}

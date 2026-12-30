import AppKit
import ApplicationServices
import XCTest
@testable import AXKit

/// Pure parts only. Nothing here reads or drives another app.
final class SpacesTests: XCTestCase {
    func testWindowOnAnotherSpace() {
        XCTAssertTrue(Spaces.isElsewhere([[5]], current: [3, 4]))
        XCTAssertFalse(Spaces.isElsewhere([[4]], current: [3, 4]))
        XCTAssertFalse(Spaces.isElsewhere([[3, 5]], current: [3]), "on all desktops")
        XCTAssertFalse(Spaces.isElsewhere([[]], current: [3]), "closed")
        XCTAssertFalse(Spaces.isElsewhere([], current: nil))
        XCTAssertTrue(Spaces.isElsewhere([[], [5]], current: [3]))
        // Not known: rather wait.
        XCTAssertTrue(Spaces.isElsewhere([nil], current: [3]))
        XCTAssertTrue(Spaces.isElsewhere([[5]], current: nil))
    }

    /// The rule needs this of macOS. The window is never shown.
    @MainActor func testClosedWindowIsOnNoSpace() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let number = CGWindowID(window.windowNumber)
        XCTAssertTrue(WindowServer.windows(onScreenOnly: false).contains { $0.number == number && !$0.isOnScreen })
        XCTAssertEqual(Spaces.spaces(of: number), [])
        XCTAssertNotNil(Spaces.currentNumbers())
        XCTAssertFalse(Spaces.hidesWindow(of: getpid(), minWidth: 600))
    }

    private let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112), left = CGRect(x: -1000, y: 0, width: 1000, height: 800)
    /// Full screen beside the camera, or a maximised window with a hidden Dock: the same place.
    private let below = CGRect(x: 0, y: 38, width: 1710, height: 1074)

    func testTypes() {
        func display(_ type: Any?) -> [String: Any] {
            [
                "Display Identifier": "x", "Current Space": type.map { ["type": $0, "ManagedSpaceID": 3] as [String: Any] } ?? [:],
                "Spaces": [["type": 4]],
            ]
        }
        XCTAssertEqual(Spaces.types([display(0)]), [0], "a full-screen Space that is not shown does not count")
        XCTAssertEqual(Spaces.types([display(0), display(4)]), [0, 4])
        XCTAssertNil(Spaces.types([]))
        XCTAssertNil(Spaces.types([display(0), display(nil)]))
        XCTAssertNil(Spaces.types([display("4")]))
        XCTAssertNil(Spaces.types([["Display Identifier": "x"]]))
    }

    func testTheTypeDecides() {
        let displays = [screen, left]
        XCTAssertTrue(Spaces.isFullScreen(types: [4], windows: [], displays: displays))
        XCTAssertTrue(Spaces.isFullScreen(types: [0, 4], windows: [], displays: displays), "any display")
        XCTAssertFalse(Spaces.isFullScreen(types: [0, 0], windows: [below], displays: displays), "only a large window")
    }

    func testShapeIfTheTypeIsNotKnown() {
        func isFull(_ window: CGRect) -> Bool { Spaces.isFullScreen(types: nil, windows: [window], displays: [screen, left]) }
        XCTAssertTrue(isFull(screen))
        XCTAssertTrue(isFull(below))
        XCTAssertTrue(isFull(left))
        XCTAssertFalse(isFull(CGRect(x: 0, y: 38, width: 1710, height: 1000)), "the Dock is there")
        XCTAssertFalse(isFull(CGRect(x: 0, y: 38, width: 1200, height: 1074)))
        XCTAssertFalse(Spaces.isFullScreen(types: nil, windows: [], displays: [screen]))
    }

    /// Reads the window server of this Mac. Whatever it says, nothing may crash.
    func testReading() { XCTAssertNotEqual(Spaces.currentTypes(), []) }
}

/// Our own mouse-moved wakes Muse. For everything of ours that waits for a quiet moment it is no input.
final class OwnMovesTests: XCTestCase {
    func testOurOwnIsNoInput() {
        var own = OwnMoves()
        XCTAssertEqual(own.idle(5, count: 40, now: 1000), 5, "nothing posted")
        // The user moved the pointer 30 s ago.
        own.willPost(idle: 30, count: 40, now: 1000)
        XCTAssertEqual(own.idle(30.1, count: 40, now: 1000.1), 30.1, accuracy: 0.001, "the counters are late")
        XCTAssertEqual(own.idle(0.2, count: 41, now: 1000.3), 30.3, accuracy: 0.001)
        XCTAssertEqual(own.idle(700, count: 41, now: 1700), 730, accuracy: 0.001)
        // A second one.
        own.willPost(idle: 700, count: 41, now: 1700)
        XCTAssertEqual(own.idle(0.2, count: 42, now: 1700.2), 730.2, accuracy: 0.001)
        // Then the user, also right after it.
        XCTAssertEqual(own.idle(0.1, count: 43, now: 1700.3), 0.1)
        XCTAssertEqual(own.idle(8, count: 43, now: 1708), 8)
        own.willPost(idle: 9, count: 43, now: 1709)
        XCTAssertEqual(own.idle(1, count: 44, now: 1710), 10, accuracy: 0.001)
    }

    /// Counted late, movements from before ours look like later ones. That only makes us wait longer.
    func testLateCountIsTheUser() {
        var own = OwnMoves()
        own.willPost(idle: 3, count: 40, now: 1000)
        XCTAssertEqual(own.idle(0.4, count: 47, now: 1000.4), 0.4)
    }

    func testCountStartsAgain() {
        var own = OwnMoves()
        own.willPost(idle: 30, count: .max, now: 1000)
        XCTAssertEqual(own.idle(1, count: 0, now: 1001), 31, accuracy: 0.001)
        XCTAssertEqual(own.idle(1, count: 1, now: 1001), 1)
    }
}

final class AXKitTests: XCTestCase {
    func testTokenLayout() throws {
        let token = RemoteToken(process: 0x0102_0304, presenter: 7, element: 4242)
        XCTAssertEqual(Array(token.data.prefix(12)), [4, 3, 2, 1, 7, 0, 0, 0, 0x6f, 0x63, 0x6f, 0x63])
        XCTAssertEqual(token.data.count, 20)
        XCTAssertEqual(RemoteToken(data: token.data), token)
        XCTAssertNil(RemoteToken(data: token.data.dropLast()))
        var wrongMark = token.data
        wrongMark[8] = 0
        XCTAssertNil(RemoteToken(data: wrongMark))
    }

    func testPrivateFunctionsExistOnThisSystem() { XCTAssertEqual(PrivateAPIStatus.missing, []) }

    func testCodes() {
        XCTAssertTrue(AXCode(rawValue: -25202).meansNothingHappened)
        XCTAssertFalse(AXCode(rawValue: -25200).meansNothingHappened)
        XCTAssertFalse(AXCode(rawValue: -25204).meansNothingHappened)
    }

    func testDeadElementIsNoAnswer() {
        for code: Int32 in [-25202, -25204] { XCTAssertTrue(AXCode(rawValue: code).isUnanswered) }
        // Success, "no such attribute", "no value".
        for code: Int32 in [0, -25205, -25212] { XCTAssertFalse(AXCode(rawValue: code).isUnanswered) }
        // A control can be gone because of its own press.
        XCTAssertFalse(AXCode(rawValue: -25202).wasNeverPressed)
        XCTAssertTrue(AXCode(rawValue: -25206).wasNeverPressed)

        // No process has this id. The short forms say "nothing there", the long ones that nobody answered.
        let nobody = AXElement.application(9_999_999, timeout: 0.2)
        XCTAssertFalse(nobody.isSettable(kAXValueAttribute))
        XCTAssertFalse(nobody.readSettable(kAXValueAttribute).code.isSuccess)
        XCTAssertEqual(nobody.children, [])
        XCTAssertFalse(nobody.readElements(kAXChildrenAttribute).code.isSuccess)
        XCTAssertNil(nobody.windowNumber)
        XCTAssertFalse(nobody.readWindowNumber().code.isSuccess)
        XCTAssertNil(nobody.position)
        XCTAssertFalse(nobody.readPosition().code.isSuccess)
    }

    func testIdleCountsPointerAndWheel() {
        let types: [CGEventType] = [
            .keyDown, .scrollWheel, .mouseMoved, .leftMouseDragged, .rightMouseDragged,
            .otherMouseDragged, .otherMouseDown, .leftMouseDown, .rightMouseDown,
        ]
        for type in types { XCTAssertTrue(Keyboard.userInput.contains(type), "\(type.rawValue)") }
        XCTAssertGreaterThanOrEqual(Keyboard.idleSeconds(), 0)
    }

    func testNodeOrder() {
        let tree = AXNode(
            "AXGroup",
            children: [
                AXNode("AXHeading", label: "a", children: [AXNode("AXStaticText", text: "b")]),
                AXNode("AXButton", label: "c"),
            ])
        XCTAssertEqual(tree.all.map(\.role), ["AXGroup", "AXHeading", "AXStaticText", "AXButton"])
        XCTAssertEqual(tree.first { $0.role == "AXButton" }?.label, "c")
    }
}

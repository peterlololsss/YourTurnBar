import AgentCore
import AppKit
import XCTest
@testable import YourTurnBar

/// The real window with the real settings in it. It is laid out, but never put on the screen.
final class SettingsWindowTests: XCTestCase {
    @MainActor
    private func open(_ prepare: (ShellSettings) -> Void = { _ in }) async throws -> (window: NSWindow, scroll: NSScrollView) {
        _ = NSApplication.shared
        let settings = ShellSettings(AppSettings())
        prepare(settings)
        let window = SettingsWindow(settings) { _ in }.window
        for _ in 0..<5 {
            window.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        func find(_ view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first
        }
        return (window, try XCTUnwrap(window.contentView.flatMap(find)))
    }

    @MainActor
    private func assertUsable(_ window: NSWindow, _ scroll: NSScrollView, line: UInt = #line) throws {
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.height, 300, line: line)
        XCTAssertGreaterThanOrEqual(window.contentLayoutRect.width, 460, line: line)
        // What is seen of the list, and whether its end can be scrolled to.
        XCTAssertGreaterThanOrEqual(scroll.contentView.bounds.height, 250, line: line)
        let document = try XCTUnwrap(scroll.documentView)
        XCTAssertGreaterThan(document.frame.height, 500, "sections are missing", line: line)
        document.scroll(NSPoint(x: 0, y: document.isFlipped ? document.frame.height : 0))
        let visible = scroll.documentVisibleRect
        XCTAssertEqual(
            document.isFlipped ? visible.maxY : visible.minY, document.isFlipped ? document.frame.maxY : 0,
            accuracy: 40, "the end cannot be reached", line: line)
        // The list ends inside the window.
        let place = scroll.convert(scroll.bounds, to: nil)
        XCTAssertGreaterThanOrEqual(place.minY, -1, line: line)
        XCTAssertLessThanOrEqual(place.maxY, window.frame.height + 1, line: line)
    }

    @MainActor
    func testWindowHasAUsableSize() async throws {
        let (window, scroll) = try await open()
        try assertUsable(window, scroll)
        XCTAssertTrue(window.styleMask.contains(.resizable))
        if let screen = NSScreen.main { XCTAssertLessThanOrEqual(window.frame.height, screen.visibleFrame.height) }
    }

    @MainActor
    func testEveryProblemAtOnceStillFits() async throws {
        let (window, scroll) = try await open {
            $0.value.usesOwnDictation = true
            for topic in [ShellSettings.Topic.hotKey, .login, .notifications, .dictation] {
                $0.report(topic, "Notifications are turned off for YourTurnBar. Turn them on in System Settings › Notifications.")
            }
        }
        try assertUsable(window, scroll)
    }

    /// An accessory app is often not allowed to become the front app. The keyboard must not depend on it.
    @MainActor
    func testWindowTakesTheKeyboardWithoutTheAppInFront() async throws {
        let (window, _) = try await open()
        XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(window.canBecomeKey)
        XCTAssertFalse(window.hidesOnDeactivate)
        XCTAssertFalse((window as? NSPanel)?.becomesKeyOnlyIfNeeded ?? false)
    }

    @MainActor
    func testSmallScreen() async throws {
        let (window, scroll) = try await open()
        let area = NSRect(x: 100, y: 50, width: 1024, height: 420)
        SettingsWindow.place(window, in: area)
        window.layoutIfNeeded()
        XCTAssertTrue(area.contains(window.frame), "\(window.frame)")
        try assertUsable(window, scroll)
    }
}

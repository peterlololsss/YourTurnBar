import AgentCore
import AgentUI
import XCTest
@testable import YourTurnBar

/// Which agents appear: those whose app is there and that the user has not switched off.
final class VendorAppsTests: XCTestCase {
    func testOnlyInstalledAgentsThatAreOnAppear() {
        var settings = AppSettings()
        XCTAssertEqual(VendorApps.hidden(settings, installed: nil), [], "nobody has looked, as in the demo")
        XCTAssertEqual(VendorApps.hidden(settings, installed: [.dot: "1", .gemini: ""]), [.muse, .duet])
        XCTAssertEqual(VendorApps.hidden(settings, installed: [:]), [.dot, .muse, .duet, .gemini])
        settings.hiddenAgents = ["gemini"]
        XCTAssertEqual(VendorApps.hidden(settings, installed: [.dot: "1", .gemini: ""]), [.muse, .duet, .gemini])
        // Installing an app does not undo the user's choice.
        XCTAssertEqual(VendorApps.hidden(settings, installed: [.dot: "1", .muse: "1", .duet: "1", .gemini: "1"]), [.gemini])
    }

    func testFindsVersionsAndIgnoresDeletedApps() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("Some.app"), trashed = folder.appendingPathComponent(".Trash/Some.app")
        for url in [app, trashed] {
            try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        }
        XCTAssertEqual(VendorApps.version(of: app), "")
        try XCTUnwrap(NSDictionary(dictionary: ["CFBundleShortVersionString": "2.1"])).write(
            to: app.appendingPathComponent("Contents/Info.plist"))
        XCTAssertEqual(VendorApps.version(of: app), "2.1")
        XCTAssertTrue(VendorApps.isUsable(app))
        XCTAssertFalse(VendorApps.isUsable(trashed))
        XCTAssertFalse(VendorApps.isUsable(folder.appendingPathComponent("Gone.app")))
    }
}

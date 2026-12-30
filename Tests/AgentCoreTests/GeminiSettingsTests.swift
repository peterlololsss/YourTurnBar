import AgentCore
import XCTest

final class GeminiSettingsTests: XCTestCase {
    private func decode(_ json: String) throws -> AppSettings { try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)) }

    func testOldSettingsKeepTheirValuesAndGeminiGetsItsDefault() throws {
        let old = try decode(#"{"notifies":{"dot":true,"muse":false,"duet":true},"warmsUpAutomatically":false}"#)
        XCTAssertEqual(old.notifies, ["dot": true, "muse": false, "duet": true, "gemini": true])
        XCTAssertTrue(old.preparesAutomatically(.gemini))
        XCTAssertFalse(old.preparesAutomatically(.dot))
        XCTAssertTrue(old.preparesAutomatically(.muse))
    }

    func testTheSwitchIsStored() throws {
        var settings = AppSettings()
        settings.preparesGeminiAutomatically = false
        settings.notifies["gemini"] = false
        let again = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(again, settings)
        XCTAssertFalse(again.preparesAutomatically(.gemini))
        XCTAssertTrue(again.preparesAutomatically(.dot))
        XCTAssertFalse(again.notifies(.gemini))
    }
}

import XCTest

@testable import AgentCore

/// The language of our own dictation starts as the user's language, or as English if we do not offer that.
final class DictationLanguageTests: XCTestCase {
    func testStartsWithTheLanguageOfTheSystem() {
        for (system, offered) in [
            ("en-US", "en-US"), ("en-GB", "en-GB"), ("en-CA", "en-US"), ("en", "en-US"), ("ja-JP", "ja-JP"), ("ja-US", "ja-JP"),
            ("zh-Hans-CN", "zh-CN"), ("zh-Hans-US", "zh-CN"), ("zh-Hant-TW", "zh-TW"), ("zh-Hant-HK", "zh-HK"), ("zh-Hant-US", "zh-TW"),
            ("de-DE", "en-US"), ("fr-CA", "en-US"),
        ] {
            XCTAssertEqual(AppSettings.dictationLocale(for: [system, "en-GB"]), offered, system)
        }
        XCTAssertEqual(AppSettings.dictationLocale(for: []), "en-US")
        XCTAssertEqual(AppSettings.dictationLocales.first, "en-US")
        XCTAssertTrue(AppSettings.dictationLocales.contains(AppSettings().dictationLocale))
    }

    func testAChosenLanguageStays() throws {
        var settings = AppSettings()
        settings.dictationLocale = "ko-KR"
        let stored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(stored.dictationLocale, "ko-KR")
    }
}

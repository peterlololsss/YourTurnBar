import AgentCore
import XCTest
@testable import YourTurnBar

final class ShellTests: XCTestCase {
    private func fails(_ a: String...) { XCTAssertThrowsError(try LaunchOptions(a), "\(a)") }
    func testOptions() throws {
        XCTAssertEqual(try LaunchOptions([]).mode, .panel)
        XCTAssertEqual(try LaunchOptions([]).visibleAgents(hidden: []), [.dot, .muse, .duet, .gemini])
        XCTAssertEqual(try LaunchOptions([]).visibleAgents(hidden: ["duet"]), [.dot, .muse, .gemini])
        for a in [["--agents", "dot,muse"], ["--agents=muse,dot"]] {
            XCTAssertEqual(try LaunchOptions(a).visibleAgents(hidden: []), [.dot, .muse])
            XCTAssertEqual(try LaunchOptions(a).visibleAgents(hidden: ["dot"]), [.muse])
        }
        XCTAssertEqual(try LaunchOptions(["--demo", "dot=quiet", "--open-panel"]).opensPanel, true)
        if case .demo(let s) = try LaunchOptions(["--demo", "approval", "--agents", "muse"]).mode {
            XCTAssertEqual(s[.muse], .approval)
        } else {
            XCTFail()
        }
        XCTAssertEqual(try LaunchOptions(["-NSDocumentRevisionsDebugMode", "YES"]).mode, .panel)
        fails("--agents"); fails("--agents", "dto"); fails("--agents", ""); fails("--agents="); fails("--agent", "dot"); fails("dot")
        fails("--agents", "--demo"); fails("--demo", "nope"); fails("--demo", "--demo"); fails("--verbose")
        for s in FakeScenario.allCases { XCTAssertNoThrow(try LaunchOptions(["--demo", s.rawValue])) }
    }
    /// The demo shows nothing that the real app cannot do: Duet has a menu and no conversation.
    func testDemoOfDuetIsItsMenu() throws {
        func demo(_ arguments: String...) throws -> [AgentID: FakeScenario] {
            guard case .demo(let scenarios) = try LaunchOptions(["--demo"] + arguments).mode else { return [:] }
            return scenarios
        }
        XCTAssertEqual(try demo()[.duet], .menuOnly)
        for scenario in ["approval", "approvalUrgent", "choiceCard", "waitingQuestion", "quiet", "newReply", "inCall"] {
            XCTAssertEqual(try demo(scenario)[.duet], .menuOnly, scenario)
            XCTAssertEqual(try demo(scenario)[.muse]?.rawValue, scenario)
        }
        XCTAssertEqual(try demo("menuNeedsYou"), [.dot: .quiet, .muse: .quiet, .duet: .menuNeedsYou, .gemini: .quiet])
        XCTAssertEqual(try demo("noPermission")[.duet], .noPermission)
        XCTAssertEqual(try demo("duet=menuNeedsYou")[.duet], .menuNeedsYou)
        fails("--demo", "duet=approval"); fails("--demo", "muse=menuOnly")
    }
    func testGemini() throws {
        XCTAssertEqual(try LaunchOptions(["--agents", "gemini"]).visibleAgents(hidden: []), [.gemini])
        guard case .demo(let scenarios) = try LaunchOptions(["--demo"]).mode else { return XCTFail() }
        XCTAssertEqual(scenarios[.gemini], .waitingQuestion)
        guard case .demo(let same) = try LaunchOptions(["--demo", "working"]).mode else { return XCTFail() }
        XCTAssertEqual(same[.gemini], .working)
        // Every agent that can be started has an identity, or the shell would leave it out.
        XCTAssertEqual(AgentIdentity.all.map(\.id), LaunchOptions.allAgents)
        XCTAssertEqual(AgentIdentity.gemini.monogram, "Ge")
    }
    func testGeminisFlashIsNotTheUserLeaving() {
        for app in ["com.google.GeminiMacOS", "com.google.GeminiMacOS.launcher"] {
            var watch = FlashWatch()
            watch.panelOpened(front: "com.example.editor")
            watch.flash(true)
            watch.activated(app)
            XCTAssertFalse(watch.userLeft, app)
        }
    }
    func testTranscript() {
        var t = Transcript()
        XCTAssertEqual(t.take("hello", endsPhrase: false), "hello")
        XCTAssertEqual(t.take("Hello world,", endsPhrase: true), "Hello world,")
        XCTAssertEqual(t.take("second", endsPhrase: false), "Hello world, second")
        XCTAssertEqual(t.take("second sentence", endsPhrase: false), "Hello world, second sentence")
        XCTAssertEqual(t.take("", endsPhrase: true), "Hello world, second sentence")
        // Chinese and Japanese have no spaces between sentences.
        var wide = Transcript()
        _ = wide.take("\u{4F60}\u{597D}", endsPhrase: true)
        XCTAssertEqual(wide.take("\u{4E16}", endsPhrase: false), "\u{4F60}\u{597D}\u{4E16}")
        var u = Transcript()
        _ = u.take("one", endsPhrase: true)
        XCTAssertEqual(u.take("one two", endsPhrase: true), "one two")
    }
}

import XCTest
@testable import AgentCore

final class ArchiveTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func agent(_ texts: String...) -> MessageWindow { MessageWindow(texts.map { ObservedMessage(text: $0, author: .agent) }) }

    func testMergerFindsOnlyNewMessages() {
        func merge(_ trail: [String], _ visible: [String], _ arrival: Bool = false) -> [Int] {
            TranscriptMerger.merge(trail: trail, visible: visible, newArrival: arrival).newIndices
        }
        XCTAssertEqual(merge(["a", "b", "c"], ["a", "b", "c"]), [])
        XCTAssertEqual(merge(["a", "b", "c"], ["b", "c", "d"]), [2])
        // Fewer messages visible than before is not news.
        XCTAssertEqual(merge(["a", "b", "c"], ["c"]), [])
        XCTAssertEqual(merge(["a", "b", "c"], ["b"]), [])
        // Nothing in common.
        XCTAssertEqual(merge(["a", "b"], ["x", "y"]), [0, 1])
        // A repeated short answer in the middle must not be taken for the old one.
        XCTAssertEqual(merge(["q1", "ok"], ["q1", "ok", "q2", "ok"]), [2, 3])
        // Older history scrolled in above.
        XCTAssertEqual(merge(["b", "c"], ["a", "b", "c", "d"]), [3])
        // Same text twice: only the arrival signal can tell.
        XCTAssertEqual(merge(["q", "ok"], ["ok"]), [])
        XCTAssertEqual(merge(["q", "ok"], ["ok"], true), [0])
    }

    func testFirstReadIsBaselineAndLaterMessagesAreUnread() {
        var archive = AgentArchive()
        archive.merge(agent("one", "two"), now: t0)
        XCTAssertEqual(archive.items.map(\.isRead), [true, true])
        archive.merge(agent("one", "two", "three?"), now: t0)
        XCTAssertEqual(archive.items.map(\.text), ["one", "two", "three?"])
        XCTAssertFalse(archive.items[2].isRead)
        XCTAssertTrue(archive.items[2].looksLikeQuestion)
    }

    func testClearedHistoryDoesNotComeBackAsNew() {
        var archive = AgentArchive()
        archive.merge(agent("one", "two"), now: t0)
        archive.clearHistory()
        XCTAssertTrue(archive.merge(agent("one", "two"), now: t0).isEmpty)
        XCTAssertEqual(archive.merge(agent("one", "two", "three"), now: t0).map(\.text), ["three"])
    }

    func testOwnMessageIsNotDuplicatedAndSettlesAnUncertainSend() {
        var archive = AgentArchive()
        let message = OutgoingMessage(text: "hello")
        archive.beginSend(message, now: t0)
        archive.finishSend(message.id, .uncertain(AgentFailure(.timedOut)))
        archive.merge(MessageWindow([.init(text: "hello", author: .user), .init(text: "yes", author: .agent)]), now: t0)
        XCTAssertEqual(archive.items.map(\.text), ["hello", "yes"])
        XCTAssertEqual(archive.items[0].delivery, .sent)

        let second = OutgoingMessage(text: "continue")
        archive.beginSend(second, now: t0)
        archive.finishSend(second.id, .sent)
        archive.merge(MessageWindow([.init(text: "yes", author: .agent), .init(text: "continue", author: .user)]), now: t0)
        XCTAssertEqual(archive.items.map(\.text), ["hello", "yes", "continue"])
    }

    func testRetention() {
        var archive = AgentArchive()
        archive.merge(agent("old"), now: t0)
        archive.merge(agent("old", "new"), now: t0.addingTimeInterval(40 * 86_400))
        archive.prune(Retention(), now: t0.addingTimeInterval(40 * 86_400))
        XCTAssertEqual(archive.items.map(\.text), ["new"])
    }

    func testStorePermissionsRoundTripClearAndDamage() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AgentCoreTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let window = agent("secret")
        let time = Date()
        let store = LocalStore(folder: folder)
        await store.update(.dot) { _ = $0.merge(window, now: time) }
        let file = folder.appendingPathComponent("dot.json")
        func mode(_ url: URL) throws -> Int {
            try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        }
        XCTAssertEqual(try mode(folder), 0o700)
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["dot.json"])

        let reloaded = await LocalStore(folder: folder).archive(of: .dot)
        XCTAssertEqual(reloaded.items.map(\.text), ["secret"])

        await store.clearHistory(nil)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("secret"))

        try Data("{".utf8).write(to: file)
        let damaged = LocalStore(folder: folder)
        let empty = await damaged.archive(of: .dot)
        let problem = await damaged.problem()
        XCTAssertTrue(empty.items.isEmpty)
        XCTAssertEqual(problem?.code, .storage)
        await damaged.clearHistory(.dot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + ".damaged"))
    }

    /// The privacy page promises it: too old means gone from the disk, not only from the panel.
    func testOldMessagesLeaveTheDiskWhenTheStoreIsOpened() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = t0
        let first = LocalStore(folder: folder, now: { start })
        await first.update(.dot) { $0.items.append(ConversationItem(author: .agent, text: "stored", seenAt: start)) }
        let file = folder.appendingPathComponent("dot.json")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("stored"))

        let later = LocalStore(folder: folder, now: { start.addingTimeInterval(31 * 86_400) })
        await later.setRetention(Retention())
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("stored"))
    }

    func testClearingOneAgentLeavesTheOthers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalStore(folder: folder)
        for id in [AgentID.duet, .dot] {
            await store.update(id) { $0.items.append(ConversationItem(author: .agent, text: "stored", seenAt: Date())) }
        }
        let later = LocalStore(folder: folder)
        await later.clearHistory(.duet)
        let duet = await later.archive(of: .duet).items.count, dot = await later.archive(of: .dot).items.count
        XCTAssertEqual([duet, dot], [0, 1])
    }

    func testSettingsKeepDefaultsForMissingKeys() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"usesOwnDictation":true}"#.utf8))
        XCTAssertTrue(settings.usesOwnDictation)
        XCTAssertFalse(settings.notifies(.dot))
        XCTAssertTrue(settings.notifies(.muse))
        XCTAssertEqual(settings.retention.days, 30)
    }
}

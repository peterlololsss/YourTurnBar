import XCTest
@testable import AgentCore

/// The first look at a conversation, with nothing stored: what the vendor marks as unread is not old.
final class FirstLookTests: XCTestCase {
    private var folder: URL!
    private let now = Date()

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("FirstLookTests-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// "u…" is the user, "?…" an unknown author, all others the agent.
    private func message(_ text: String) -> ObservedMessage {
        ObservedMessage(text: text, author: text.hasPrefix("u") ? .user : text.hasPrefix("?") ? .unknown : .agent)
    }
    private func unread(_ archive: AgentArchive) -> [String] { archive.items.filter { !$0.isRead }.map(\.text) }
    private func look(_ page: [String], _ mark: VendorUnread) -> AgentArchive {
        var archive = AgentArchive()
        archive.merge(MessageWindow(page.map(message)), now: now, vendorUnread: mark)
        XCTAssertEqual(archive.items.map(\.text), page)
        XCTAssertTrue(archive.items.allSatisfy { !$0.isTimeKnown }, "nobody knows how old they are")
        return archive
    }

    func testOnlyTheNewestMessageIsUnread() {
        XCTAssertEqual(unread(look(["a1", "u1", "a2", "a3"], .some)), ["a3"], "the vendor gives no count")
        XCTAssertEqual(unread(look(["a1", "a2"], .some)), ["a2"], "no message of the user")
        XCTAssertEqual(unread(look(["u1", "?2"], .some)), ["?2"])
    }

    func testOwnMessageAtTheEndOrNoMarkChangesNothing() {
        XCTAssertEqual(unread(look(["a1", "u1"], .some)), [])
        XCTAssertEqual(unread(look(["u1", "a1"], .none)), [])
        XCTAssertEqual(unread(look(["u1", "a1"], .unknown)), [])
    }

    func testLaterLooksBringNothingBack() {
        var archive = look(["u1", "a1"], .some)
        archive.markAllRead()
        archive.merge(MessageWindow(["u1", "a1"].map(message)), now: now, vendorUnread: .some)
        XCTAssertEqual(unread(archive), [])
        // The text is gone, but it is still known.
        archive.clearHistory()
        archive.merge(MessageWindow(["u1", "a1"].map(message)), now: now, vendorUnread: .some)
        XCTAssertEqual(archive.items, [])
        // Read as old on the first look. A mark that turns up later is about something else.
        archive = look(["u1", "a1"], .unknown)
        archive.merge(MessageWindow(["u1", "a1"].map(message)), now: now, vendorUnread: .some)
        XCTAssertEqual(unread(archive), [])
    }

    /// Something was sent before the first look: the newest part counts as new already, with or without a mark.
    func testFirstLookAfterSendingNeedsNoMark() {
        for mark in [VendorUnread.unknown, .some] {
            for (page, expected) in [(["a1", "u1", "a2"], ["a2"]), (["a1", "a2"], ["a2"]), (["a1", "u1"], [])] {
                var archive = AgentArchive()
                let sent = OutgoingMessage(text: "u1")
                archive.beginSend(sent, now: now)
                archive.finishSend(sent.id, .sent)
                archive.merge(MessageWindow(page.map(message)), now: now, vendorUnread: mark)
                XCTAssertEqual(unread(archive), expected, "\(page) \(mark)")
            }
        }
    }

    func testSessionShowsItOnceAcrossRestarts() async throws {
        let page = ["u1", "a1"].map(message)
        func start() async -> (AgentSession, ScriptedBackend) {
            let backend = ScriptedBackend()
            let session = AgentSession(backend: backend, store: LocalStore(folder: folder), warmsUpAutomatically: false)
            await session.start()
            backend.read(.open, page, cards: [], unread: .some)
            try? await Task.sleep(nanoseconds: 100_000_000)
            return (session, backend)
        }
        var (session, _) = await start()
        let notice = try XCTUnwrap(session.current.attention.first)
        XCTAssertEqual(session.current.attention.count, 1)
        XCTAssertEqual(notice.kind, .newReply)
        XCTAssertFalse(notice.isTimeKnown)
        XCTAssertEqual(session.current.unreadCount, 1)
        await session.stop()
        // Not read yet: still the same one.
        (session, _) = await start()
        XCTAssertEqual(session.current.attention.map(\.itemID), [notice.itemID])
        XCTAssertEqual(session.current.items.count, 2)
        await session.markRead()
        await session.stop()
        let (last, backend) = await start()
        XCTAssertEqual(last.current.unreadCount, 0)
        backend.read(.open, page, cards: [], unread: .some)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(last.current.unreadCount, 0)
        XCTAssertTrue(last.current.attention.isEmpty)
        await last.stop()
    }
}

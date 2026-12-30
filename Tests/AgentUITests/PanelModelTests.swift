import AgentCore
import XCTest
@testable import AgentUI

final class PanelModelTests: XCTestCase {
    @MainActor
    func testWaitingListAndIcon() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PanelModelTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalStore(folder: folder)
        let model = PanelModel(
            sessions: [
                FakeAgent(.dot, scenario: .waitingQuestion, speed: 0),
                FakeAgent(.muse, scenario: .approval, speed: 0),
                FakeAgent(.duet, scenario: .cannotRead, speed: 0),
            ]
            .map { AgentSession(backend: $0, store: store) })
        model.start()
        for _ in 0..<200 where model.waiting.count < 2 || model.unreadable.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.waiting.map(\.agent), [.muse, .dot])
        XCTAssertEqual(model.iconState, .needsUser(count: 2))
        XCTAssertEqual(model.unreadable.map(\.id), [.duet])
        XCTAssertEqual(model.unknown.map(\.id), [.duet])
        await model.stop()
    }
}

import XCTest
@testable import AgentMenus

final class DuetAdapterTests: XCTestCase {
    private let open = MenuRow(title: "Open Claude Duet", enabled: true)
    private let stop = MenuRow(title: "Stop Sharing", enabled: true)

    private func snapshot(_ rows: [MenuRow], pid: Int32 = 17) -> MenuSnapshot {
        MenuSnapshot(pid: pid, title: "Claude Duet", status: nil, rows: rows)
    }

    func testOnlyUniqueEnabledLeavesAreActionable() {
        let separator = MenuRow(title: "", enabled: false)
        let menu = snapshot([
            separator, open, stop, stop, MenuRow(title: "Disabled", enabled: false),
            MenuRow(title: " ", enabled: true),
        ])
        XCTAssertTrue(separator.isSeparator)
        XCTAssertEqual(menu.actionableRow(at: [1]), open)
        for path in [[], [-1], [0], [2], [3], [4], [5], [6], [1, 0]] {
            XCTAssertNil(menu.actionableRow(at: path))
        }
    }

    func testOnlyNativeSignalsProduceAttentionIndicator() {
        func indicator(_ rows: [MenuRow]) -> String? {
            DuetAdapter.indicator(title: "Claude Duet", description: nil, rows: rows)
        }
        XCTAssertNil(indicator([open, stop, MenuRow(title: "Project 2 new replies", enabled: true)]))
        for title in ["Needs you", "1 new reply", "12 new replies", "Draft to send"] {
            XCTAssertEqual(indicator([MenuRow(title: title, enabled: false)]), title)
        }
        XCTAssertEqual(
            DuetAdapter.indicator(
                title: "Claude Duet", description: "Meeting in 5 min",
                rows: [open]), "Meeting in 5 min")
    }

    func testSubmenusRequireUnambiguousEnabledParent() {
        let group = MenuRow(title: "Recent", enabled: true, children: [open])
        XCTAssertEqual(snapshot([group]).actionableRow(at: [0, 0]), open)
        XCTAssertNil(snapshot([group]).actionableRow(at: [0]))
        XCTAssertNil(snapshot([group, group]).actionableRow(at: [0, 0]))
        XCTAssertNil(
            snapshot([MenuRow(title: "Recent", enabled: false, children: [open])])
                .actionableRow(at: [0, 0]))
    }

    func testRaceOrReplacedProcessCannotRedirectPress() {
        let shown = snapshot([open, stop])
        for current in [
            snapshot([stop, open]), snapshot([open, stop], pid: 18), snapshot([open]),
            snapshot([open, MenuRow(title: "Stop Sharing", enabled: false)]),
        ] {
            let result = DuetAdapter.dispatch([0], shown: shown, current: current, nativeOpen: false) {
                XCTFail("Stale command dispatched")
                return nil
            }
            XCTAssertEqual(result, .changed)
        }
    }

    func testNativeMenuOpenBlocksForwarding() {
        let menu = snapshot([open])
        XCTAssertEqual(
            DuetAdapter.dispatch([0], shown: menu, current: menu, nativeOpen: true) {
                XCTFail("Native menu was open")
                return nil
            }, .nativeMenuOpen)
    }

    func testNoRetryAfterUncertainResult() {
        let menu = snapshot([open])
        var count = 0
        let result = DuetAdapter.dispatch([0], shown: menu, current: menu, nativeOpen: false) {
            count += 1
            return .uncertain
        }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(result, .uncertain)
    }
}

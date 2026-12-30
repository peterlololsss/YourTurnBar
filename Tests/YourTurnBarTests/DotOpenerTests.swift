import AgentCore
import XCTest
@testable import YourTurnBar

/// Whether the Dot's backend may open its panel by itself follows the setting. Never the real DotAgent here.
final class DotOpenerTests: XCTestCase {
    private actor FakeDot: OpensByItself {
        nonisolated let identity = AgentIdentity.dot
        private(set) var opens: Bool
        init(_ opens: Bool) { self.opens = opens }
        func setOpensByItself(_ on: Bool) { opens = on }

        nonisolated func readings() -> AsyncStream<AgentReading> { AsyncStream { $0.finish() } }
        func start() {}
        func stop() {}
        func setPace(_ pace: PollingPace) {}
        func refresh() {}
        func send(_ message: OutgoingMessage, permission: SideEffectPermission) -> SendOutcome { .sent }
        func expandDetails(cardID: String) -> ActionOutcome { .done }
        func answer(_ answer: CardAnswer) -> ActionOutcome { .done }
        func perform(_ request: FunctionRequest) -> ActionOutcome { .done }
        func prepare(_ cause: PrepareCause) -> PrepareOutcome { .notNeeded }
    }

    @MainActor
    private final class Made { var dots: [FakeDot] = [], startedWith: [Bool] = [] }

    @MainActor
    private func dot(_ isOn: Bool) -> (DotOpener, SwitchableBackend, Made) {
        let made = Made()
        let opener = DotOpener(isOn: isOn) { on in
            let new = FakeDot(on)
            made.dots.append(new)
            made.startedWith.append(on)
            return new
        }
        return (opener, SwitchableBackend(.dot, isShown: true) { opener.make() }, made)
    }

    @MainActor
    func testStartsWithTheSetting() async {
        for isOn in [true, false] {
            let (_, backend, made) = dot(isOn)
            await backend.start()
            let opens = await made.dots[0].opens
            XCTAssertEqual(opens, isOn)
            await backend.stop()
        }
    }

    @MainActor
    func testChangeReachesTheRunningOne() async {
        let (opener, backend, made) = dot(true)
        await backend.start()
        for isOn in [false, true, false] {
            await opener.set(isOn)
            let opens = await made.dots[0].opens
            XCTAssertEqual(opens, isOn)
        }
        XCTAssertEqual(made.dots.count, 1)
        await backend.stop()
    }

    @MainActor
    func testANewOneGetsTheCurrentValue() async {
        let (opener, backend, made) = dot(false)
        await backend.start()
        await opener.set(true)
        await backend.setShown(false)
        await backend.setShown(true)
        // Changed while there is none.
        await backend.setShown(false)
        await opener.set(false)
        await backend.setShown(true)
        XCTAssertEqual(made.startedWith, [false, true, false])
        // The newest one is the one that is told.
        await opener.set(true)
        let told = await made.dots[2].opens
        XCTAssertTrue(told)
        await backend.stop()
    }
}

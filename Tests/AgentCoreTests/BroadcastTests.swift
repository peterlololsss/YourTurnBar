import AgentCore
import XCTest

final class BroadcastTests: XCTestCase {
    /// Hiding an agent or quitting ends a subscription while its backend may publish at the same moment.
    /// Both once waited for each other forever, with the main thread among them.
    func testEndingASubscriptionWhilePublishingNeverHangs() {
        let hub = Broadcast<Int>(0, keepAll: true)
        let isOver = expectation(description: "every subscription ended")
        let stop = Flag()
        for _ in 0..<2 {
            Thread.detachNewThread { while !stop.isSet { hub.publish(1) } }
        }
        Thread.detachNewThread {
            for _ in 0..<20_000 {
                let task = Task.detached { for await _ in hub.stream() {} }
                usleep(20)
                task.cancel()
            }
            isOver.fulfill()
        }
        wait(for: [isOver], timeout: 30)
        stop.set()
    }

    func testEverySubscriberGetsEveryValueInOrder() async {
        let hub = Broadcast<Int>(0, keepAll: true)
        var stream = hub.stream().makeAsyncIterator()
        for value in 1...1000 { hub.publish(value) }
        for value in 0...1000 {
            let next = await stream.next()
            XCTAssertEqual(next, value)
        }
        XCTAssertEqual(hub.value, 1000)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}

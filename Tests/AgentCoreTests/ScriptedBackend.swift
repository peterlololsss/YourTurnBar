import Foundation
import XCTest
@testable import AgentCore

/// Driven by hand: publishes exactly the readings a test wants.
final class ScriptedBackend: AgentBackend, @unchecked Sendable {
    let identity = AgentIdentity.dot
    private let hub = Broadcast<AgentReading>(keepAll: true)
    private let lock = NSLock()
    private var texts: [String] = []
    private var prepareCount = 0
    private var presses = 0
    private var refreshCount = 0
    private var expandIDs: [String] = []
    var outcome: SendOutcome = .sent
    var sendDelay = 0.0
    var prepareOutcome: PrepareOutcome = .failed(AgentFailure(.timedOut))

    var sent: [String] { lock.withLock { texts } }
    var prepares: Int { lock.withLock { prepareCount } }
    var refreshes: Int { lock.withLock { refreshCount } }
    var answerOutcome: ActionOutcome = .done
    var expands: [String] { lock.withLock { expandIDs } }
    var expandOutcome: ActionOutcome = .notDone(AgentFailure(.controlNotFound))
    var answers: Int { lock.withLock { presses } }

    func readings() -> AsyncStream<AgentReading> { hub.stream() }
    func start() async {}
    func stop() async {}
    func setPace(_ pace: PollingPace) async {}
    func refresh() async { lock.withLock { refreshCount += 1 } }
    func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        if sendDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(sendDelay * 1e9)) }
        lock.withLock { texts.append(message.text) }
        return outcome
    }
    func expandDetails(cardID: String) async -> ActionOutcome {
        lock.withLock { expandIDs.append(cardID) }
        return expandOutcome
    }
    func answer(_ answer: CardAnswer) async -> ActionOutcome {
        lock.withLock { presses += 1 }
        return answerOutcome
    }
    func perform(_ request: FunctionRequest) async -> ActionOutcome { .done }
    func prepare(_ cause: PrepareCause) async -> PrepareOutcome {
        lock.withLock { prepareCount += 1 }
        return prepareOutcome
    }

    func read(
        _ gate: SendGate, link: AgentLink = .readable, _ messages: [ObservedMessage]? = nil, arrival: Bool = false,
        cards: [ActionCard]? = nil, unread: VendorUnread = .none, at time: Date = Date()
    ) {
        hub.publish(
            AgentReading(
                agent: .dot, capturedAt: time, nextReadingBy: time.addingTimeInterval(1000), link: link,
                capabilities: .all, activity: .idle, vendorUnread: unread,
                messages: messages.map { MessageWindow($0, newArrival: arrival) }, cards: cards, sendGate: gate))
    }
    func publish(_ reading: AgentReading) { hub.publish(reading) }
}

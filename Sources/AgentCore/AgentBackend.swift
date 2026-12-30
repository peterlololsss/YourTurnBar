import Foundation

/// How often a backend should look. It maps this to its own intervals.
public enum PollingPace: String, Hashable, Sendable {
    /// Our panel is open on this agent.
    case watching
    /// Normal background work.
    case background
    /// Screen locked or display asleep.
    case resting
}

/// One vendor. Implement it as an actor whose executor is its own serial DispatchQueue, because
/// Accessibility calls block. One page scan was measured at 83 s: every scan needs a deadline.
///
/// Rules for every implementation:
/// 1. Never press an answer, approval or lasting-permission control without a `CardAnswer`. Re-read
///    the card and run `CardGuard` immediately before the press.
/// 2. Press or send once. If the result is unclear return `.uncertain`. Never retry.
/// 3. Never overwrite text in the vendor's input that is not ours.
/// 4. Show a vendor window or take keyboard focus only in `prepare`, in `perform`, or in `send` with
///    `.briefFlash`. For automatic work wait until keyboard and mouse are idle.
/// 5. If the expected structure is missing, report `.unreadable` or `.partial`, not an empty list.
/// 6. Publish the reading that follows from a send, an answer or a function before returning its result.
/// 7. Never log message text, names, paths, tokens or account data.
public protocol AgentBackend: AnyObject, Sendable {
    var identity: AgentIdentity { get }

    /// Yields the latest reading at once, then every change, in order. Safe to call more than once.
    func readings() -> AsyncStream<AgentReading>

    func start() async
    func stop() async
    func setPace(_ pace: PollingPace) async
    /// Look now. Returns when the resulting reading has been published.
    func refresh() async

    func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome
    /// Shows hidden details in the vendor's interface. Approves nothing, so it may run by itself.
    func expandDetails(cardID: String) async -> ActionOutcome
    func answer(_ answer: CardAnswer) async -> ActionOutcome
    func perform(_ request: FunctionRequest) async -> ActionOutcome
    /// Makes sending possible again (Dot). Others answer `.notNeeded`.
    func prepare(_ cause: PrepareCause) async -> PrepareOutcome
}

/// Latest value plus any number of subscribers. Used by backends and by AgentSession.
public final class Broadcast<Value: Sendable>: @unchecked Sendable {
    /// Held while values go out, so that every subscriber gets them in the same order. Always taken before `lock`.
    private let sending = NSLock()
    /// Guards the two values below. Never held during `yield`: a task that is being cancelled holds a lock of
    /// the system that `yield` needs, and waits for this one in `onTermination`.
    private let lock = NSLock()
    private var latest: Value?
    private var subscribers: [UUID: AsyncStream<Value>.Continuation] = [:]
    private let keepAll: Bool

    /// `keepAll`: a slow subscriber still gets every value. Readings need this, because a reply may
    /// be visible in one reading only. States do not.
    public init(_ initial: Value? = nil, keepAll: Bool) {
        latest = initial
        self.keepAll = keepAll
    }

    public var value: Value? { lock.withLock { latest } }

    public func publish(_ value: Value) {
        sending.withLock {
            let targets = lock.withLock {
                latest = value
                return Array(subscribers.values)
            }
            for target in targets { target.yield(value) }
        }
    }

    public func stream() -> AsyncStream<Value> {
        AsyncStream(bufferingPolicy: keepAll ? .unbounded : .bufferingNewest(1)) { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                _ = self.lock.withLock { self.subscribers.removeValue(forKey: id) }
            }
            sending.withLock {
                let latest = lock.withLock {
                    subscribers[id] = continuation
                    return self.latest
                }
                if let latest { continuation.yield(latest) }
            }
        }
    }
}

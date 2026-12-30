import AgentCore
import AgentUI
import Foundation

/// Did the user turn to something else while one of our actions had taken the keyboard away?
/// Vendor apps come and go by themselves during a flash, so only a click counts for them.
struct FlashWatch {
    private static let vendors: Set<String> = [
        AgentIdentity.dot.vendorBundleID, "com.openai.sky.app", AgentIdentity.muse.vendorBundleID, AgentIdentity.duet.vendorBundleID,
        AgentIdentity.gemini.vendorBundleID, "com.google.GeminiMacOS.launcher",
    ]
    /// The app the user works in, as far as we know.
    private var front: String?
    private var isFlashing = false
    private(set) var userLeft = false

    mutating func panelOpened(front: String?) {
        userLeft = false
        self.front = front.flatMap { Self.vendors.contains($0) ? nil : $0 }
    }
    mutating func flash(_ isRunning: Bool) {
        if isRunning, !isFlashing { userLeft = false }
        isFlashing = isRunning
    }
    mutating func clickedOutside() { if isFlashing { userLeft = true } }
    mutating func returned() { userLeft = false }
    mutating func activated(_ app: String?) {
        if let app, Self.vendors.contains(app) { return }
        // Getting the focus back from a flash activates the app that had it before.
        if isFlashing, app != front { userLeft = true }
        front = app
    }
}

enum IconWords {
    /// Never "nobody waits" while that is not known for every agent shown.
    static func text(_ state: IconState, agents: [AgentState], unknown: [AgentState]) -> String {
        guard !agents.isEmpty else { return "No agents shown" }
        let missing = unknown.isEmpty ? nil : "Status of \(Wording.list(unknown.map(\.identity.name))) unknown"
        let known: String?
        switch state {
        case .needsUser(let count): known = count == 1 ? "1 item needs attention" : "\(count) items need attention"
        case .news: known = "New reply"
        case .quiet, .cannotRead:
            known = missing == nil ? "Nothing needs attention" : unknown.count < agents.count ? "No open items in the agents checked" : nil
        }
        return [known, missing].compactMap { $0 }.joined(separator: ". ")
    }
}

enum Quitting {
    /// The question about unsent text answers itself when that text goes out meanwhile. Runs while the dialog is open.
    @MainActor
    static func watch(hasText: @escaping @MainActor () -> Bool, gone: @escaping @MainActor () -> Void) -> Timer {
        Timer(timeInterval: 0.2, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard !hasText() else { return }
                timer.invalidate()
                gone()
            }
        }
    }

    /// A flash was seen to take up to 15 s. Ending in the middle could leave a vendor window off-screen
    /// with the keyboard.
    static let longestAction: TimeInterval = 20

    /// True once nothing runs any more, false if that takes longer than `limit`.
    @MainActor
    static func waitUntilIdle(limit: TimeInterval = longestAction, isBusy: () async -> Bool) async -> Bool {
        let start = Date()
        while await isBusy() {
            guard Date().timeIntervalSince(start) < limit else { return false }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return true
    }

    /// Before any `stop()`: first the sends and presses, so that their results are stored, then the rest
    /// (`isBusy`: functions, warm-up, a flash). One limit for everything.
    @MainActor
    static func settle(_ sessions: [AgentSession], limit: TimeInterval = longestAction, isBusy: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(limit)
        await withTaskGroup(of: Void.self) { group in
            for session in sessions { group.addTask { await session.quiesce(limit: limit) } }
        }
        return await waitUntilIdle(limit: max(0, end.timeIntervalSinceNow)) {
            // A queued message may have started in between.
            for session in sessions where await session.isActing { return true }
            return await isBusy()
        }
    }
}

/// Where a demo keeps its records. The name holds the process id, so that a later demo can clean up
/// after one that was killed.
enum DemoFolder {
    private static let prefix = "YourTurnBarDemo-"

    static func make(in parent: URL = FileManager.default.temporaryDirectory, process: Int32 = getpid()) -> URL {
        parent.appendingPathComponent("\(prefix)\(process)-\(UUID().uuidString)", isDirectory: true)
    }

    static func removeStale(
        in parent: URL = FileManager.default.temporaryDirectory,
        isGone: (Int32) -> Bool = { kill($0, 0) != 0 && errno == ESRCH }
    ) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            let parts = name.dropFirst(prefix.count).split(separator: "-", maxSplits: 1)
            // Names of an older version have no process id. Nobody can tell whose they are.
            guard parts.count == 2, UUID(uuidString: String(parts[1])) != nil,
                let process = Int32(parts[0]), process > 0, isGone(process)
            else { continue }
            try? FileManager.default.removeItem(at: parent.appendingPathComponent(name))
        }
    }
}

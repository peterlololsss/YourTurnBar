import Foundation

public protocol AgentStore: Sendable {
    func archive(of agent: AgentID) async -> AgentArchive
    /// Changes and saves in one step. Limits are applied on every save.
    @discardableResult
    func update<T: Sendable>(_ agent: AgentID, _ change: @Sendable (inout AgentArchive) -> T) async -> T
    /// nil = all agents. Duet stands for all of its channels.
    func clearHistory(_ agent: AgentID?) async
    /// Any problem of any agent. The app keeps working from memory and must say so.
    func problem() async -> AgentFailure?
    /// Set while the last save for this agent failed.
    func saveProblem(of agent: AgentID) async -> AgentFailure?
    /// Set after a damaged file was moved aside, also after a restart, until it is acknowledged.
    func loadProblem(of agent: AgentID) async -> AgentFailure?
    func acknowledgeLoadProblem(of agent: AgentID) async
}

public extension AgentStore {
    func saveProblem(of agent: AgentID) async -> AgentFailure? { await problem() }
    func loadProblem(of agent: AgentID) async -> AgentFailure? { nil }
    func acknowledgeLoadProblem(of agent: AgentID) async {}
}

/// One JSON file per agent in ~/Library/Application Support/YourTurnBar. Folder 0700, files 0600,
/// excluded from backups, never uploaded, never logged.
public actor LocalStore: AgentStore {
    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YourTurnBar", isDirectory: true)
    }

    private let folder: URL
    private let now: @Sendable () -> Date
    private var retention: Retention
    private var cache: [AgentID: AgentArchive] = [:]
    private var saveFailures: [AgentID: AgentFailure] = [:]
    private var loadFailures: Set<AgentID> = []

    public init(
        folder: URL = LocalStore.defaultFolder, retention: Retention = Retention(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.folder = folder
        self.retention = retention
        self.now = now
    }

    public func setRetention(_ retention: Retention) {
        self.retention = retention
        for agent in storedAgents() { update(agent) { _ in } }
    }

    public func archive(of agent: AgentID) -> AgentArchive {
        if let cached = cache[agent] { return cached }
        var loaded = AgentArchive()
        let file = url(agent)
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                loaded = try Self.decoder.decode(AgentArchive.self, from: Data(contentsOf: file))
            } catch {
                // Keep one unreadable copy for a manual look. "Clear history" removes it as well.
                // One step: if it fails, both this file and an older copy are still there.
                rename(file.path, url(agent, Self.damaged).path)
                loadFailures.insert(agent)
            }
        }
        // Moved aside in an earlier run, and nobody has said that they saw it.
        if FileManager.default.fileExists(atPath: url(agent, Self.damaged).path) { loadFailures.insert(agent) }
        // What is too old also leaves the disk, even if nothing new is written for a while.
        let stored = loaded
        loaded.prune(retention, now: now())
        cache[agent] = loaded
        if loaded != stored { save(loaded, agent) }
        return loaded
    }

    @discardableResult
    public func update<T: Sendable>(_ agent: AgentID, _ change: @Sendable (inout AgentArchive) -> T) -> T {
        let before = archive(of: agent)
        var archive = before
        let result = change(&archive)
        archive.prune(retention, now: now())
        cache[agent] = archive
        if archive != before || !FileManager.default.fileExists(atPath: url(agent).path) { save(archive, agent) }
        return result
    }

    public func clearHistory(_ agent: AgentID?) {
        let ids =
            switch agent {
            case nil: storedAgents()
            case .duet?: [.duet] + storedAgents().filter { $0 != .duet && DuetChannel.isArchive($0) }
            case let agent?: [agent]
            }
        for id in ids {
            update(id) { $0.clearHistory() }
            for suffix in [Self.damaged, Self.damagedSeen] { try? FileManager.default.removeItem(at: url(id, suffix)) }
            loadFailures.remove(id)
        }
    }

    public func problem() -> AgentFailure? { saveFailures.values.first ?? loadFailures.first.map { _ in Self.loadFailure } }
    // `async`, or an async caller that holds a `LocalStore` would get the default of the protocol instead.
    public func saveProblem(of agent: AgentID) async -> AgentFailure? { saveFailures[agent] }
    public func loadProblem(of agent: AgentID) async -> AgentFailure? { loadFailures.contains(agent) ? Self.loadFailure : nil }

    /// The copy stays until the history is cleared. Its name says that the user knows.
    public func acknowledgeLoadProblem(of agent: AgentID) async {
        guard loadFailures.remove(agent) != nil else { return }
        try? FileManager.default.removeItem(at: url(agent, Self.damagedSeen))
        try? FileManager.default.moveItem(at: url(agent, Self.damaged), to: url(agent, Self.damagedSeen))
    }

    private static let loadFailure = AgentFailure(.storage, detail: "load")
    private static let damaged = ".damaged", damagedSeen = ".damaged-seen"

    // MARK: Files

    private func storedAgents() -> [AgentID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let onDisk = names.compactMap { name -> AgentID? in
            for suffix in [".json", ".json" + Self.damaged, ".json" + Self.damagedSeen] where name.hasSuffix(suffix) {
                return AgentID(rawValue: String(name.dropLast(suffix.count)))
            }
            return nil
        }
        return Array(Set(onDisk).union(cache.keys))
    }

    private func url(_ agent: AgentID, _ suffix: String = "") -> URL {
        folder.appendingPathComponent(agent.rawValue + ".json" + suffix)
    }

    private func save(_ archive: AgentArchive, _ agent: AgentID) {
        do {
            let files = FileManager.default
            try files.createDirectory(
                at: folder, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var backedOut = folder
            try? backedOut.setResourceValues(values)

            // Created with 0600 before any text is written, then moved into place.
            let temporary = folder.appendingPathComponent("." + UUID().uuidString)
            defer { try? files.removeItem(at: temporary) }
            guard files.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw AgentFailure(.storage, detail: "create")
            }
            let handle = try FileHandle(forWritingTo: temporary)
            try handle.write(contentsOf: Self.encoder.encode(archive))
            try handle.close()
            guard rename(temporary.path, url(agent).path) == 0 else {
                throw AgentFailure(.storage, detail: "rename \(errno)")
            }
            saveFailures[agent] = nil
        } catch {
            saveFailures[agent] = error as? AgentFailure ?? AgentFailure(.storage, detail: "save")
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}

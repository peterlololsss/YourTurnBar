import Foundation

/// Value-only menu snapshot. Never retain chat text, account state or a window tree.
public struct MenuRow: Equatable, Sendable {
    public let title: String
    public let enabled: Bool
    public let mark: String?
    public let children: [MenuRow]

    public init(title: String, enabled: Bool, mark: String? = nil, children: [MenuRow] = []) {
        self.title = title
        self.enabled = enabled
        self.mark = mark
        self.children = children
    }

    public var isSeparator: Bool { title.isEmpty && !enabled && children.isEmpty }
}

public struct MenuSnapshot: Equatable, Sendable {
    public let pid: Int32
    public let title: String
    public let status: String?
    public let rows: [MenuRow]

    public init(pid: Int32, title: String, status: String?, rows: [MenuRow]) {
        self.pid = pid
        self.title = title
        self.status = status
        self.rows = rows
    }

    /// A repeated or unnamed item is not safe to invoke by index.
    public func actionableRow(at path: [Int]) -> MenuRow? {
        var siblings = rows
        var result: MenuRow?
        for index in path {
            guard siblings.indices.contains(index) else { return nil }
            let row = siblings[index]
            guard row.enabled, !row.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                siblings.filter({ $0.title == row.title }).count == 1
            else { return nil }
            result = row
            siblings = row.children
        }
        return siblings.isEmpty ? result : nil
    }
}

public enum MenuFailure: Error, Equatable, Sendable {
    case notRunning, needsPermission, unavailable, changed, nativeMenuOpen, uncertain
}

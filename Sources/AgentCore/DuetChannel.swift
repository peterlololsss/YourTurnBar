import Foundation

/// The slug in Duet's window title and composer. The sidebar may capitalize it or use spaces.
public struct DuetChannel: Hashable, Sendable, Identifiable {
    public let slug: String
    public let name: String
    public var id: String { slug }

    public init?(_ name: String) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: "-")
        guard slug.utf8.count <= 100,
            slug.range(of: #"^[\p{L}\p{N}]+(?:[-_][\p{L}\p{N}]+)*$"#, options: .regularExpression) != nil
        else { return nil }
        self.slug = slug
        self.name = title
    }

    public var archiveID: AgentID {
        AgentID(rawValue: Self.archivePrefix + slug)
    }

    private static let archivePrefix = "duet-channel-"
    static func isArchive(_ id: AgentID) -> Bool { id == .duet || id.rawValue.hasPrefix(archivePrefix) }
}

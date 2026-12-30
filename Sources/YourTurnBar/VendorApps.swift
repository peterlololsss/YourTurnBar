import AgentCore
import AppKit

/// Which agents this Mac has. Asks only the system where an app lies, never the app itself.
enum VendorApps {
    /// The version of each app that was found, "" if it does not say.
    @MainActor
    static func installed() -> [AgentID: String] {
        var result: [AgentID: String] = [:]
        for agent in AgentIdentity.all {
            // A running app is there, whatever the system's list says.
            let found =
                NSWorkspace.shared.urlsForApplications(withBundleIdentifier: agent.vendorBundleID)
                + NSRunningApplication.runningApplications(withBundleIdentifier: agent.vendorBundleID).compactMap(\.bundleURL)
            guard let app = found.first(where: isUsable) else { continue }
            result[agent.id] = version(of: app)
        }
        return result
    }

    /// The system still knows apps that were deleted or put into the Trash.
    static func isUsable(_ app: URL) -> Bool {
        !app.pathComponents.contains(".Trash") && !app.pathComponents.contains(".Trashes")
            && FileManager.default.fileExists(atPath: app.path)
    }

    /// Not with `Bundle`, which keeps the version from before an update.
    static func version(of app: URL) -> String {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        return info?["CFBundleShortVersionString"] as? String ?? ""
    }

    /// `installed` is nil if nobody has looked.
    static func hidden(_ settings: AppSettings, installed: [AgentID: String]?) -> Set<AgentID> {
        let off = Set(settings.hiddenAgents.map(AgentID.init(rawValue:)))
        guard let installed else { return off }
        return off.union(AgentIdentity.all.map(\.id).filter { installed[$0] == nil })
    }
}

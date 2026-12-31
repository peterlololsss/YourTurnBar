import AgentCore
import AppKit
import ApplicationServices
import AXKit
import Dispatch

/// Finds channels through Duet's public window and sidebar controls.
public actor DuetChannelDirectory {
    private nonisolated let queue = DispatchSerialQueue(label: "YourTurnBar.DuetChannelDirectory", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    public init() {}

    public func channels() -> [DuetChannel] {
        guard let app = application() else { return [] }
        let windows = windows(of: app)
        var names: [String: DuetChannel] = [:]
        for window in windows {
            if let title = window.string("AXTitle"), let channel = DuetChannel(title),
                channel.slug == title.lowercased()
            {
                names[channel.slug] = channel
            }
            for row in rows(in: window) { names[row.channel.slug] = row.channel }
        }
        return names.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Used only as part of opening or reconnecting a conversation from the panel.
    /// Ask macOS to reopen Duet only when there is no existing conversation window.
    public func connect(_ channel: DuetChannel) async -> Result<Void, AgentFailure> {
        guard AXElement.isTrusted else { return .failure(AgentFailure(.noPermission)) }
        let apps = Self.runningApplications
        guard apps.count <= 1 else { return .failure(AgentFailure(.ambiguousControl)) }
        if let app = apps.first {
            let result = AXElement.application(app.processIdentifier, timeout: 0.25).readElements("AXWindows")
            guard result.code.isSuccess || result.code.rawValue == -25212 else {
                return .failure(AgentFailure(result.code.isTimeout ? .timedOut : .cannotRead))
            }
            if result.elements.contains(where: { $0.subrole == "AXStandardWindow" }) {
                return await select(channel)
            }
        }
        guard !Task.isCancelled, await Self.reopenInBackground() else { return .failure(AgentFailure(.notRunning)) }
        for _ in 0..<25 {
            guard !Task.isCancelled else { return .failure(AgentFailure(.cannotRead)) }
            if let app = application(), !windows(of: app).isEmpty { return await select(channel) }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return .failure(AgentFailure(.cannotRead))
    }

    @MainActor
    private static func reopenInBackground() async -> Bool {
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: DuetWindow.bundleID) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        return await withCheckedContinuation { continuation in
            workspace.openApplication(at: url, configuration: configuration) { app, error in
                continuation.resume(returning: app != nil && error == nil)
            }
        }
    }

    public func select(_ channel: DuetChannel) async -> Result<Void, AgentFailure> {
        guard AXElement.isTrusted else { return .failure(AgentFailure(.noPermission)) }
        guard let app = application() else { return .failure(AgentFailure(.notRunning)) }
        let candidates = windows(of: app)
        let opened = candidates.filter { DuetWindow.isChannel($0, channel: channel.slug) }
        if opened.count == 1 { return await waitForChannel(channel, in: app) }
        guard opened.isEmpty else { return .failure(AgentFailure(.ambiguousControl)) }

        let main = app.readElement("AXMainWindow").element
        let routes = candidates.compactMap { window -> (AXElement, AXElement)? in
            let matching = rows(in: window).filter { $0.channel.slug == channel.slug }
            guard matching.count == 1, let match = matching.first else { return nil }
            return (window, match.element)
        }
        guard let (window, row) = routes.first(where: { $0.0 == main }) ?? (routes.count == 1 ? routes.first : nil),
            Self.sidebarChannel(row.text ?? "")?.slug == channel.slug
        else {
            return .failure(AgentFailure(.controlNotFound))
        }
        let foreground = await Self.frontmostPID
        guard !Task.isCancelled, Self.sidebarChannel(row.text ?? "")?.slug == channel.slug,
            row.window == window
        else { return .failure(AgentFailure(.controlNotFound)) }
        let nowOpen = windows(of: app).filter { DuetWindow.isChannel($0, channel: channel.slug) }
        if nowOpen.count == 1 { return await waitForChannel(channel, in: app) }
        guard nowOpen.isEmpty else { return .failure(AgentFailure(.ambiguousControl)) }
        // Use only the vendor’s explicit new-window action. The normal press changes the user's current channel.
        guard !Task.isCancelled, Self.sidebarChannel(row.text ?? "")?.slug == channel.slug,
            row.window == window, let action = Self.newWindowAction(row.actions)
        else {
            return .failure(AgentFailure(.controlNotFound))
        }
        let result = AXCode(rawValue: AXUIElementPerformAction(row.raw, action as CFString).rawValue)
        // AX can report failure after navigation took effect. The observed target is the receipt.
        let outcome = await waitForChannel(channel, in: app, after: result)
        await Self.restoreForeground(foreground)
        return outcome
    }

    private func waitForChannel(
        _ channel: DuetChannel, in app: AXElement,
        after press: AXCode? = nil
    ) async -> Result<Void, AgentFailure> {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        var previous: DuetWindow?
        repeat {
            guard !Task.isCancelled else { return .failure(AgentFailure(.cannotRead)) }
            let matches = windows(of: app).filter { DuetWindow.isChannel($0, channel: channel.slug) }
            guard matches.count < 2 else { return .failure(AgentFailure(.ambiguousControl)) }
            if let match = matches.first {
                if case .success(let page) = DuetWindow.read(channel: channel.slug, includeHistory: false),
                    page.window == match, page.working || page.composerDraft != nil || !page.permissionRequests.isEmpty
                {
                    if let previous, previous.window == page.window, previous.composer == page.composer,
                        previous.composerDraft == page.composerDraft, previous.working == page.working,
                        previous.permissionRequests.map(\.id) == page.permissionRequests.map(\.id)
                    {
                        return .success(())
                    }
                    previous = page
                } else {
                    previous = nil
                }
            } else {
                previous = nil
                if press?.wasNeverPressed == true { return .failure(AgentFailure(.controlDisabled)) }
            }
            try? await Task.sleep(for: .milliseconds(80))
        } while clock.now < deadline
        return .failure(AgentFailure(.timedOut))
    }

    @MainActor private static var frontmostPID: pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    @MainActor private static func restoreForeground(_ previous: pid_t?) {
        guard let previous, let now = NSWorkspace.shared.frontmostApplication,
            now.processIdentifier != previous, now.bundleIdentifier == DuetWindow.bundleID
        else { return }
        _ = NSRunningApplication(processIdentifier: previous)?.activate()
    }

    private func application() -> AXElement? {
        guard AXElement.isTrusted else { return nil }
        let running = Self.runningApplications
        return running.count == 1 ? running.first.map { AXElement.application($0.processIdentifier, timeout: 0.25) } : nil
    }

    private static var runningApplications: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: DuetWindow.bundleID).filter { !$0.isTerminated }
    }

    private func windows(of app: AXElement) -> [AXElement] {
        app.readElements("AXWindows").elements.filter { $0.subrole == "AXStandardWindow" }
    }

    private func rows(in window: AXElement) -> [(channel: DuetChannel, element: AXElement)] {
        let end = ProcessInfo.processInfo.systemUptime + 0.75
        var count = 0
        var rows: [(channel: DuetChannel, element: AXElement)] = []
        func walk(_ node: AXElement, depth: Int, isSidebar: Bool) {
            guard depth < 23, count < 350, ProcessInfo.processInfo.systemUptime < end, !Task.isCancelled else { return }
            count += 1
            guard let role = node.role else { return }
            if ["AXToolbar", "AXTextArea", "AXTable"].contains(role) || role == "AXScrollArea" && node.label == "Messages" {
                return
            }
            if isSidebar && role == "AXStaticText" {
                if let title = node.text, let channel = Self.sidebarChannel(title),
                    Self.isChannelRow(node.actions, isEverything: channel.slug == "everything")
                {
                    rows.append((channel, node))
                }
                return
            }
            let outlineRows = role == "AXOutline" ? node.readElements("AXRows").elements : []
            let children = outlineRows.isEmpty ? node.readElements("AXChildren").elements : outlineRows
            for child in children {
                walk(child, depth: depth + 1, isSidebar: isSidebar || role == "AXOutline")
            }
        }
        walk(window, depth: 0, isSidebar: false)
        return rows
    }

    static func sidebarChannel(_ value: String) -> DuetChannel? {
        // Duet appends an accessibility-only activity mark to unread channel labels.
        let title = value.replacingOccurrences(
            of: #", (?:New activity|Needs you|[0-9]+ unread messages?)$"#,
            with: "", options: [.regularExpression, .caseInsensitive])
        return DuetChannel(title)
    }

    static func newWindowAction(_ actions: [String]) -> String? {
        let matches = actions.filter { $0.hasPrefix("Name:Open in New Window\n") }
        return matches.count == 1 ? matches[0] : nil
    }

    static func isChannelRow(_ actions: [String], isEverything: Bool = false) -> Bool {
        guard actions.contains("AXPress"), DuetWindow.hasAction("Open in New Window", actions) else { return false }
        // Everything is built in, so its sidebar row cannot be renamed or archived.
        if isEverything { return DuetWindow.hasAction("Copy Link", actions) }
        return DuetWindow.hasAction("Rename", actions) && DuetWindow.hasAction("Archive", actions)
    }
}

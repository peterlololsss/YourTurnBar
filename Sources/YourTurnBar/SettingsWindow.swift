import AgentCore
import AgentUI
import AppKit
import Observation
import SwiftUI

/// The settings together with what the system said about them.
@MainActor
@Observable
final class ShellSettings {
    enum Topic { case hotKey, login, notifications, dictation }
    var value: AppSettings {
        didSet { if value != oldValue { onChange(oldValue) } }
    }
    /// See `SettingsView`. nil in the demo, where no real app is needed.
    var installed: [AgentID: String]?
    var unsent: Set<AgentID> = []
    private(set) var problems: [Topic: String] = [:]
    @ObservationIgnored var onChange: (AppSettings) -> Void = { _ in }

    init(_ value: AppSettings) { self.value = value }
    func report(_ topic: Topic, _ text: String?) { problems[topic] = text }

    /// Agents whose notifications are on, while the system has not asked the user yet.
    fileprivate(set) var notificationOffer: [AgentIdentity] = []
    var iconNotice: IconNotice?
    @ObservationIgnored var allowNotifications: () -> Void = {}
    func offerNotifications(_ agents: [AgentIdentity]) { notificationOffer = agents }
}

/// All symbols take the same width, so that the titles stand in one line.
private struct NoticeRow: View {
    let symbol: String
    let title: String
    var text = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                // `.secondary` is too pale on the light window.
                if !text.isEmpty { Text(text).foregroundStyle(Color(nsColor: .labelColor).opacity(0.72)) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding([.horizontal, .top], 20)
        .accessibilityElement(children: .combine)
    }
}

private struct SettingsRoot: View {
    @Bindable var settings: ShellSettings
    let clearHistory: (AgentID?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem = settings.problems[.notifications] { NoticeRow(symbol: "exclamationmark.triangle", title: problem) }
            if let notice = settings.iconNotice { NoticeRow(symbol: "menubar.rectangle", title: notice.title, text: notice.text) }
            if !settings.notificationOffer.isEmpty {
                HStack(alignment: .top) {
                    NoticeRow(
                        symbol: "bell",
                        title: "Notifications for \(Wording.list(settings.notificationOffer.map(\.name))) appear once macOS allows them.")
                    Button("Turn On Notifications…") { settings.allowNotifications() }
                        .padding([.trailing, .top], 20)
                }
            }
            // The notices stay while the settings scroll below them.
            if settings.problems[.notifications] != nil || settings.iconNotice != nil || !settings.notificationOffer.isEmpty {
                Divider().padding(.top, 16)
            }
            SettingsView(
                settings: $settings.value, installed: settings.installed, unsent: settings.unsent, clearHistory: clearHistory,
                shortcutProblem: settings.problems[.hotKey], loginProblem: settings.problems[.login],
                dictationProblem: settings.problems[.dictation])
        }
    }
}

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    private var previousApp: NSRunningApplication?

    init(_ settings: ShellSettings, clearHistory: @escaping (AgentID?) -> Void) {
        // Like the panel it takes the keyboard without the app being in front: macOS often refuses to
        // activate an app that has only a menu bar icon.
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: true)
        let hosting = NSHostingController(rootView: SettingsRoot(settings: settings, clearHistory: clearHistory))
        // The form scrolls and has no height of its own. Asked for one, it answers 0.
        hosting.sizingOptions = []
        panel.contentViewController = hosting
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        // The app is hardly ever the active one, and some reasons stand only in tooltips.
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window = panel
        super.init()
        window.title = "YourTurnBar Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(Self.size)
        window.contentMinSize = NSSize(width: Self.size.width, height: 300)
        window.contentMaxSize = NSSize(width: Self.size.width, height: 1400)
    }

    private static let size = NSSize(width: 460, height: 640)

    /// In the middle of the screen, and no higher than the screen allows. A height the user chose stays.
    static func place(_ window: NSWindow, in area: NSRect) {
        let height = min(window.frame.height, area.height - 20)
        window.setFrame(
            NSRect(
                x: (area.midX - window.frame.width / 2).rounded(), y: (area.midY - height / 2).rounded(),
                width: window.frame.width, height: height), display: true)
    }

    func show() {
        let front = NSWorkspace.shared.frontmostApplication
        if front != .current { previousApp = front }
        if !window.isVisible {
            if let screen = NSScreen.main { Self.place(window, in: screen.visibleFrame) }
            // "Manage" leads here, and the agents stand first.
            window.contentView.flatMap(Self.list)?.documentView.map { $0.scroll(NSPoint(x: 0, y: $0.isFlipped ? 0 : $0.frame.height)) }
        }
        NSApp.activate()
        // macOS may refuse the activation. The window must be in front and have the keyboard all the same.
        window.orderFrontRegardless()
        window.makeKey()
    }

    private static func list(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(list).first
    }

    func windowWillClose(_ notification: Notification) {
        guard NSApp.isActive, let previousApp, !previousApp.isTerminated else { return }
        NSApp.yieldActivation(to: previousApp)
        previousApp.activate()
    }
}

import AgentCore
import AgentUI
import AppKit
import UserNotifications

/// Our own notifications. They say who waits and for what, never what was written.
@MainActor
final class Notifier: NSObject {
    enum Output { case system, console }
    /// What the system says. `notAsked`: its dialog would come up, so only a click may lead there.
    enum Access: Equatable { case unknown, notAsked, allowed, denied }
    var onClick: (AgentID) -> Void = { _ in }
    var onAccess: (Access) -> Void = { _ in }
    private(set) var access = Access.unknown { didSet { if access != oldValue { onAccess(access) } } }
    private let output: Output
    private var known: [AgentID: Set<String>] = [:]

    init(_ output: Output) {
        // Without an app bundle the system's notification center does not exist and would crash us.
        self.output = Bundle.main.bundleIdentifier == nil ? .console : output
        super.init()
        if self.output == .system { UNUserNotificationCenter.current().delegate = self }
    }

    /// Agents to offer notifications for. They are switched on, but the system has not been asked yet.
    static func offer(_ access: Access, _ settings: AppSettings, shown: [AgentIdentity]) -> [AgentIdentity] {
        access == .notAsked ? shown.filter { settings.notifies($0.id) && !settings.hiddenAgents.contains($0.id.rawValue) } : []
    }

    /// Brings up the system's dialog. Only for a click on "allow", or on the switch of a notification.
    func askForPermission() {
        // The offer goes away at once. If the user ignores the dialog, it is back after the next start.
        if access == .notAsked { access = .unknown }
        guard output == .system else {
            FileHandle.standardError.write(Data("notification: would ask the system for permission\n".utf8))
            access = .allowed
            return
        }
        Task {
            let center = UNUserNotificationCenter.current()
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            await checkPermission()
        }
    }

    func checkPermission() async {
        guard output == .system else { return access = .notAsked }
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: access = .notAsked
        case .denied: access = .denied
        default: access = .allowed
        }
    }

    /// `isQuiet`: the panel is open, the user sees it anyway.
    func update(_ agents: [AgentState], settings: AppSettings, isQuiet: Bool) {
        for agent in agents where agent.link != .connecting {
            let current = Dictionary(
                agent.attention.filter { $0.kind != .stuck }.map { (Self.key($0, agent), $0) },
                uniquingKeysWith: { first, _ in first })
            defer {
                // While an agent cannot be read its cards vanish. They are not new when they come back.
                if agent.link == .readable {
                    known[agent.id] = Set(current.keys)
                } else {
                    known[agent.id, default: []].formUnion(current.keys)
                }
            }
            // What was already there at the start is on the icon.
            guard let before = known[agent.id] else { continue }
            if agent.link == .readable { withdraw(before.subtracting(current.keys)) }
            guard settings.notifies(agent.id), !isQuiet else { continue }
            for (key, attention) in current where !before.contains(key) {
                post(key, Self.text(attention, agent), agent.id)
            }
        }
    }

    /// Not the attention's id: the vendor may redraw a card under a new one. `since` stays.
    static func key(_ attention: Attention, _ agent: AgentState) -> String {
        if let message = unconfirmedMessage(attention, agent) { return "\(agent.id.rawValue).unconfirmed.\(message)" }
        return "\(attention.agent.rawValue).\(attention.kind.rawValue).\(Int(attention.since.timeIntervalSince1970 * 1000))"
    }

    /// The user's last message, if the notice is about the vendor not confirming it. With a "Try again"
    /// card it arrives as a failure, without one as an unclear result.
    private static func unconfirmedMessage(_ attention: Attention, _ agent: AgentState) -> UUID? {
        guard let message = agent.items.last(where: { $0.author == .user }), message.isUnconfirmed else { return nil }
        return attention.kind == .failed || attention.kind == .uncertain && attention.itemID == message.id ? message.id : nil
    }

    static func text(_ attention: Attention, _ state: AgentState) -> String {
        let agent = state.identity
        if unconfirmedMessage(attention, state) != nil { return "\(agent.name): delivery not confirmed" }
        switch attention.kind {
        case .approval: return "\(agent.name): approval requested"
        case .choice: return "\(agent.name): choice requested"
        case .question: return "\(agent.name): new question"
        case .handOff where state.id == .duet && state.cards.contains { $0.id == attention.cardID && $0.card.isDuetWaiting }:
            return "\(agent.name) needs attention"
        case .handOff: return "\(agent.name): finish in \(agent.vendorAppName)"
        case .uncertain: return "\(agent.name): result unknown"
        case .blocked: return "\(agent.name): input blocked by a dialog"
        case .failed: return "\(agent.name): task failed"
        case .stuck: return "\(agent.name): working longer than usual"
        case .newReply: return "\(agent.name): new reply"
        case .draftReady: return "\(agent.name): draft ready for review"
        }
    }

    private func post(_ key: String, _ text: String, _ agent: AgentID) {
        guard output == .system else {
            FileHandle.standardError.write(Data("notification: \(text)\n".utf8))
            return
        }
        let content = UNMutableNotificationContent()
        content.title = text
        content.sound = .default
        content.threadIdentifier = agent.rawValue
        content.userInfo = ["agent": agent.rawValue]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil))
    }

    private func withdraw(_ keys: Set<String>) {
        guard output == .system, !keys.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: Array(keys))
    }
}

extension Notifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions
    { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
            let agent = response.notification.request.content.userInfo["agent"] as? String
        else { return }
        await MainActor.run { onClick(AgentID(rawValue: agent)) }
    }
}

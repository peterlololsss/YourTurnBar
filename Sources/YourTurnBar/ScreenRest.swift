import AppKit
import CoreGraphics

/// Tells whether anybody can see this Mac's screen: not while it is locked, asleep or another user is in front.
@MainActor
final class ScreenRest {
    private enum Reason { case locked, displaysAsleep, otherUser }
    var onChange: () -> Void = {}
    var isResting: Bool { !reasons.isEmpty }
    private var reasons = Set<Reason>()

    func start() {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { reasons.insert(.locked) }

        let system = DistributedNotificationCenter.default()
        listen(system, Notification.Name("com.apple.screenIsLocked"), .locked, true)
        listen(system, Notification.Name("com.apple.screenIsUnlocked"), .locked, false)
        let workspace = NSWorkspace.shared.notificationCenter
        listen(workspace, NSWorkspace.screensDidSleepNotification, .displaysAsleep, true)
        listen(workspace, NSWorkspace.screensDidWakeNotification, .displaysAsleep, false)
        listen(workspace, NSWorkspace.sessionDidResignActiveNotification, .otherUser, true)
        listen(workspace, NSWorkspace.sessionDidBecomeActiveNotification, .otherUser, false)
        // After a sleep without a lock the readings are old even though nothing else changed.
        _ = workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange() }
        }
    }

    private func listen(_ center: NotificationCenter, _ name: Notification.Name, _ reason: Reason, _ begins: Bool) {
        _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if begins { self.reasons.insert(reason) } else { self.reasons.remove(reason) }
                self.onChange()
            }
        }
    }
}

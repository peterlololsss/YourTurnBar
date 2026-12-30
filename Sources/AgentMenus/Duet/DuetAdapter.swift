import AppKit
import ApplicationServices

/// Only the status item and its menu descendants are accessed. No window lookup.
public final class DuetAdapter: AgentMenuAdapter {
    private let bundleIdentifier = "com.anthropic.aibo.macOS"
    private let displayName = "Claude Duet"
    public var onChange: (() -> Void)?

    private let queue = DispatchQueue(label: "YourTurnBar.Duet", qos: .userInitiated)
    private var observer: AXObserver?
    private var observedMenu: AXUIElement?
    private var registered = false
    private var pendingRefresh: DispatchWorkItem?
    public init() {}

    deinit {
        pendingRefresh?.cancel()
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    public func refresh(_ completion: @escaping (Result<MenuSnapshot, MenuFailure>) -> Void) {
        queue.async {
            let result = self.capture()
            DispatchQueue.main.async {
                switch result {
                case .success(let read):
                    self.watch(read)
                    completion(.success(read.snapshot))
                case .failure(let reason):
                    self.stopWatching()
                    completion(.failure(reason))
                }
            }
        }
    }

    public func perform(
        _ path: [Int], in shown: MenuSnapshot,
        completion: @escaping (MenuFailure?) -> Void
    ) {
        queue.async {
            let error: MenuFailure?
            switch self.capture() {
            case .failure(let reason):
                error = reason
            case .success(let current):
                error = Self.dispatch(
                    path, shown: shown, current: current.snapshot,
                    nativeOpen: current.nativeOpen
                ) {
                    guard let target = current.targets[path],
                        Self.string(target, kAXRoleAttribute) == kAXMenuItemRole,
                        Self.string(target, kAXTitleAttribute) == shown.actionableRow(at: path)?.title,
                        Self.attribute(target, kAXEnabledAttribute) as? Bool == true
                    else { return .changed }
                    // An AX timeout does not tell us whether the action already ran. Never retry.
                    return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
                        ? nil : .uncertain
                }
            }
            DispatchQueue.main.async { completion(error) }
        }
    }

    static func dispatch(
        _ path: [Int], shown: MenuSnapshot, current: MenuSnapshot,
        nativeOpen: Bool, press: () -> MenuFailure?
    ) -> MenuFailure? {
        guard !nativeOpen else { return .nativeMenuOpen }
        guard shown == current, shown.actionableRow(at: path) != nil else { return .changed }
        return press()
    }

    private struct Capture {
        let snapshot: MenuSnapshot
        let menu: AXUIElement
        let nativeOpen: Bool
        let targets: [[Int]: AXUIElement]
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func capture() -> Result<Capture, MenuFailure> {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated }
        guard !running.isEmpty else { return .failure(.notRunning) }
        guard AXIsProcessTrusted() else { return .failure(.needsPermission) }
        guard running.count == 1, let pid = running.first?.processIdentifier else { return .failure(.unavailable) }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        guard let rawBar = Self.attribute(app, "AXExtrasMenuBar"),
            CFGetTypeID(rawBar) == AXUIElementGetTypeID()
        else { return .failure(.unavailable) }
        let bar = rawBar as! AXUIElement
        let items = Self.children(bar).filter {
            Self.string($0, kAXRoleAttribute) == kAXMenuBarItemRole && Self.string($0, kAXSubroleAttribute) == "AXMenuExtra"
        }
        guard items.count == 1, let item = items.first,
            let menu = Self.children(item).first(where: { Self.string($0, kAXRoleAttribute) == kAXMenuRole })
        else { return .failure(.unavailable) }

        var targets: [[Int]: AXUIElement] = [:]
        func read(_ parent: AXUIElement, path: [Int]) -> [MenuRow]? {
            let elements = Self.children(parent)
            guard !elements.isEmpty, elements.count <= 200, path.count < 6 else { return nil }
            var rows: [MenuRow] = []
            for (index, child) in elements.enumerated() {
                guard Self.string(child, kAXRoleAttribute) == kAXMenuItemRole,
                    let enabled = Self.attribute(child, kAXEnabledAttribute) as? Bool
                else { return nil }
                let key = path + [index]
                let title = Self.string(child, kAXTitleAttribute) ?? ""
                let mark = Self.string(child, kAXMenuItemMarkCharAttribute)
                let submenus = Self.children(child)
                var nested: [MenuRow] = []
                if !submenus.isEmpty {
                    guard submenus.count == 1, Self.string(submenus[0], kAXRoleAttribute) == kAXMenuRole,
                        let submenu = read(submenus[0], path: key)
                    else { return nil }
                    nested = submenu
                } else if !title.isEmpty && enabled {
                    targets[key] = child
                }
                rows.append(MenuRow(title: title, enabled: enabled, mark: mark, children: nested))
            }
            return rows
        }
        guard let rows = read(menu, path: []), let selected = Self.attribute(item, kAXSelectedAttribute) as? Bool
        else { return .failure(.unavailable) }
        let title = Self.string(item, kAXTitleAttribute) ?? displayName
        let status = Self.indicator(title: title, description: Self.string(item, kAXDescriptionAttribute), rows: rows)
        let snapshot = MenuSnapshot(pid: pid, title: title, status: status, rows: rows)
        return .success(Capture(snapshot: snapshot, menu: menu, nativeOpen: selected, targets: targets))
    }

    /// Never infer Duet's counts from the sidebar.
    static func indicator(title: String, description: String?, rows: [MenuRow]) -> String? {
        let label = [description, title].compactMap { $0 }.first { !$0.isEmpty && $0 != "Claude Duet" }
        return label
            ?? rows.first {
                ["Needs you", "Draft to send", "Request ready to send"].contains($0.title)
                    || $0.title.range(of: #"^[0-9]+ new repl(y|ies)$"#, options: .regularExpression) != nil
            }?.title
    }

    // Main run loop only. Observe AXMenu because Duet rejects observers on AXMenuExtra.
    private func watch(_ read: Capture) {
        if let observedMenu, CFEqual(observedMenu, read.menu), registered { return }
        stopWatching()
        var candidate: AXObserver?
        let callback: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            let adapter = Unmanaged<DuetAdapter>.fromOpaque(context).takeUnretainedValue()
            adapter.scheduleRefresh()
        }
        guard AXObserverCreate(read.snapshot.pid, callback, &candidate) == .success, let candidate else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for event in [
            "AXTitleChanged", "AXValueChanged", "AXLayoutChanged", "AXCreated",
            "AXUIElementDestroyed", "AXMenuOpened", "AXMenuClosed",
        ] {
            if AXObserverAddNotification(candidate, read.menu, event as CFString, context) == .success {
                registered = true
            }
        }
        guard registered else { return }
        observer = candidate
        observedMenu = read.menu
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(candidate), .commonModes)
    }

    private func scheduleRefresh() {
        pendingRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange?() }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func stopWatching() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        registered = false
        observer = nil
        observedMenu = nil
    }
}

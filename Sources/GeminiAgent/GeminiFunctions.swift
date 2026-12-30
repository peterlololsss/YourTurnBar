import AgentCore
import AppKit
import AXKit
import Foundation

extension GeminiAgent {
    static func functions(isRunning: Bool) -> [VendorFunction] {
        let open = VendorFunction(
            id: .openVendor, title: isRunning ? "Open Gemini" : "Start Gemini", group: .app,
            sideEffect: isRunning ? .opensWindow : SideEffect(.flash, visibleSeconds: 1.2, keyboardFocusSeconds: 1.2),
            isVerified: true)
        guard isRunning else { return [open] }
        return [
            VendorFunction(id: .quickChat, title: "Open Mini Chat", group: .conversation, sideEffect: .opensWindow, isVerified: true),
            VendorFunction(
                id: .vendorSettings, title: "Open Settings…", group: .settings, availability: .userFinishes,
                sideEffect: .opensWindow, isVerified: true),
            open,
            VendorFunction(id: .checkForUpdates, title: "Check for Updates…", group: .app, sideEffect: .opensWindow, isVerified: true),
            VendorFunction(
                id: .quitVendor, title: "Quit Gemini", group: .app, sideEffect: SideEffect(.quitsVendor),
                needsSecondClick: true, isVerified: true),
        ]
    }

    /// Runs one function once.
    func run(_ request: FunctionRequest, host: GeminiHost?) -> ActionOutcome {
        guard let host else {
            guard request.id == .openVendor else { return .notDone(AgentFailure(.notRunning)) }
            return launch()
        }
        switch request.id {
        case .openVendor:
            // The menu command leaves the page that is shown, and with it what the user has written there.
            if let windows = host.mainWindows(), GeminiSight.holdsDraftElsewhere(windows) { return bringForward(host) }
            return press(.agent, host) { host.wait(4) { host.showsMainWindow } }
        case .quickChat:
            let before = Set(host.windowsOnScreen.map(\.number))
            return press(.miniChat, host) {
                host.wait(2) { host.windowsOnScreen.contains { !before.contains($0.number) && $0.bounds.width >= 300 } }
            }
        case .vendorSettings:
            return press(.settings, host) { host.wait(3) { host.windowsOnScreen.contains { (650...750).contains($0.bounds.width) } } }
        case .checkForUpdates:
            // Its message looks like any other window, so the code is the only sign.
            return press(.updates, host) { false }
        case .quitVendor:
            guard request.confirmedTwice else { return .notDone(AgentFailure(.needsSecondClick)) }
            return press(.quit, host) { host.wait(10, step: 100_000) { !Processes.isAlive(host.pid) } }
        default: return .notDone(AgentFailure(.notSupported))
        }
    }

    private func bringForward(_ host: GeminiHost) -> ActionOutcome {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identity.vendorBundleID) else {
            return .notDone(AgentFailure(.controlNotFound))
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return host.wait(4) { host.isInFront && host.showsMainWindow } ? .done : .uncertain(AgentFailure(.timedOut))
    }

    private func press(_ row: GeminiHost.Row, _ host: GeminiHost, hasEffect: () -> Bool) -> ActionOutcome {
        switch host.menuRow(row) {
        case .failure(let failure): return .notDone(failure)
        case .success(let item):
            let code = item.press()
            if hasEffect() || row == .updates && code.isSuccess { return .done }
            return code.wasNeverPressed
                ? .notDone(AgentFailure(.controlNotFound, detail: code.text))
                : .uncertain(AgentFailure(.timedOut, detail: code.text))
        }
    }
}

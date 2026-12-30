import AppKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let options: LaunchOptions
do { options = try LaunchOptions(Array(CommandLine.arguments.dropFirst())) } catch {
    fail("YourTurnBar: \(error)\n\n\(LaunchOptions.help)")
}

MainActor.assumeIsolated {
    let delegate: NSObject & NSApplicationDelegate
    switch options.mode {
    case .help:
        print(LaunchOptions.help)
        exit(0)
    case .demo:
        delegate = PanelApp(options)
    case .panel:
        // Two copies would both press buttons and both send queued messages.
        if !SingleInstance.claim() { fail("YourTurnBar is already running.") }
        delegate = PanelApp(options)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}

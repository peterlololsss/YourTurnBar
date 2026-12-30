import AgentCore
import AppKit

@MainActor
enum AgentArtwork {
    private struct Key: Hashable {
        let agent: AgentID
        let dark: Bool
    }

    /// Off for pictures that must look the same on every Mac and hold no vendor's artwork. Then the letters are shown.
    static var isOn = true

    private static var images: [Key: NSImage] = [:]

    static func image(for agent: AgentIdentity, dark: Bool) -> NSImage? {
        guard isOn else { return nil }
        let key = Key(agent: agent.id, dark: dark)
        if let image = images[key] { return image }
        guard let asset = assetName(for: agent.id),
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: agent.vendorBundleID),
            var bundle = Bundle(url: url)
        else { return nil }
        if agent.id == .dot {
            guard let helper = bundle.resourceURL?.appendingPathComponent("Spot.app"),
                let dot = Bundle(url: helper)
            else { return nil }
            bundle = dot
        }

        var image: NSImage?
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            image = bundle.image(forResource: asset)
        }
        if let image { images[key] = image }
        return image
    }

    private static func assetName(for agent: AgentID) -> String? {
        switch agent {
        case .dot: return "DotCircleOutline"
        case .muse: return "AppMenuBarIcon"
        case .duet: return "LaunchMascot"
        case .gemini: return "luminous_symbols/agent_mode_symbol_32"
        default: return nil
        }
    }
}

import AgentCore
import AgentMenus
import DotAgent
import DuetAgent
import Foundation
import GeminiAgent
import MuseAgent

/// The only place that creates a real backend. An agent that is hidden or left out by `--agents` is
/// never passed in here, so for Duet no DuetAdapter exists then.
enum Backends {
    @MainActor
    static func make(_ agent: AgentID, dot: DotOpener, duetChannel: String = "everything") -> any AgentBackend {
        switch agent {
        case .dot: return dot.make()
        case .muse: return MuseAgent()
        case .duet: return DuetAgent(menu: DuetAdapter(), conversation: DuetConversation(channel: duetChannel))
        case .gemini: return GeminiAgent()
        default: preconditionFailure("unknown agent")
        }
    }
}

/// A backend that may open the vendor's panel without a click, if the user's setting allows it.
protocol OpensByItself: AgentBackend, AnyObject {
    func setOpensByItself(_ on: Bool) async
}

extension DotAgent: OpensByItself {}

/// Passes the setting for automatic warm-ups on to the Dot's backend, which SwitchableBackend hides from
/// us. Switching the Dot off and on makes a new one, and that one starts with the current value.
@MainActor
final class DotOpener {
    private var isOn: Bool
    private weak var current: (any OpensByItself)?
    private let create: @MainActor (Bool) -> any OpensByItself

    init(isOn: Bool, create: @escaping @MainActor (Bool) -> any OpensByItself = { DotAgent(opensByItself: $0) }) {
        self.isOn = isOn
        self.create = create
    }

    func make() -> any AgentBackend {
        let new = create(isOn)
        current = new
        return new
    }

    func set(_ isOn: Bool) async {
        self.isOn = isOn
        await current?.setOpensByItself(isOn)
    }
}

/// Held until the process ends, however it ends.
enum SingleInstance {
    private static var handle: Int32 = -1

    static func claim() -> Bool {
        let folder = LocalStore.defaultFolder
        try? FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        handle = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        // Without a lock file we cannot tell. Starting is better than never starting.
        guard handle >= 0 else { return true }
        return flock(handle, LOCK_EX | LOCK_NB) == 0
    }
}

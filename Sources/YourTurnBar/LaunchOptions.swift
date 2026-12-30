import AgentCore
import Foundation

/// Strict on purpose: a mistyped option must not start the app with an agent that was meant to stay out.
struct LaunchOptions: Equatable {
    enum Mode: Equatable {
        case panel
        case demo([AgentID: FakeScenario])
        case help
    }
    struct Problem: Error, CustomStringConvertible { let description: String }

    var mode = Mode.panel
    /// nil = all.
    var agents: [AgentID]?
    var opensPanel = false

    static let allAgents: [AgentID] = [.dot, .muse, .duet, .gemini]
    static let help = """
        YourTurnBar                      the panel, connected to Dot, Muse, Duet and Gemini
          --agents dot,muse              create only these agents, nothing exists for the others
          --open-panel                   open the panel at once
        YourTurnBar --demo               scripted agents, touches no other app, keeps nothing
          --demo approval                the same scenario for every agent that can have it
          --demo dot=choiceCard,muse=inCall,duet=menuNeedsYou

        Scenarios: \(FakeScenario.allCases.map(\.rawValue).joined(separator: ", "))
        Duet has a menu only: \(duetScenarios.map(\.rawValue).joined(separator: ", "))
        """

    /// What can happen with Duet, of which YourTurnBar supports the menu and no conversation.
    private static let duetScenarios: [FakeScenario] = [.menuOnly, .menuNeedsYou, .notRunning, .noPermission, .timedOut, .silent]

    init(_ arguments: [String]) throws {
        var modes: [Mode] = []
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
            /// The value after "=", or the next argument unless that is an option.
            func value() -> String? {
                if parts.count == 2 { return parts[1] }
                guard let next = rest.first, !next.hasPrefix("-") else { return nil }
                return rest.popFirst()
            }
            switch parts.first ?? "" {
            case "--agents":
                guard let list = value() else { throw Problem(description: "--agents needs a list, for example dot,muse") }
                agents = try list.split(separator: ",").map { try Self.agent(String($0)) }
                if agents == [] { throw Problem(description: "--agents needs at least one agent") }
            case "--demo": modes.append(.demo(try Self.scenarios(value())))
            case "--open-panel": opensPanel = true
            case "--help", "-h": modes = [.help]; rest = []
            // Added by Xcode and LaunchServices, for example -NSDocumentRevisionsDebugMode YES, -psn_0_123.
            case let name where name.hasPrefix("-NS") || name.hasPrefix("-Apple"): _ = value()
            case let name where name.hasPrefix("-psn"): break
            default: throw Problem(description: "unknown option \(argument)")
            }
        }
        guard modes.count <= 1 else { throw Problem(description: "choose one mode") }
        mode = modes.first ?? .panel
    }

    private static func agent(_ name: String) throws -> AgentID {
        guard let agent = allAgents.first(where: { $0.rawValue == name }) else {
            throw Problem(description: "unknown agent \(name)")
        }
        return agent
    }

    private static func scenario(_ name: String) throws -> FakeScenario {
        guard let scenario = FakeScenario(rawValue: name) else { throw Problem(description: "unknown scenario \(name)") }
        return scenario
    }

    private static func canPlay(_ scenario: FakeScenario, _ agent: AgentID) -> Bool {
        agent == .duet ? duetScenarios.contains(scenario) : ![.menuOnly, .menuNeedsYou].contains(scenario)
    }

    private static func scenarios(_ text: String?) throws -> [AgentID: FakeScenario] {
        var result: [AgentID: FakeScenario] = [.dot: .choiceCard, .muse: .approval, .duet: .menuOnly, .gemini: .waitingQuestion]
        guard let text else { return result }
        guard text.contains("=") else {
            let one = try scenario(text)
            for agent in allAgents { result[agent] = canPlay(one, agent) ? one : agent == .duet ? .menuOnly : .quiet }
            return result
        }
        for part in text.split(separator: ",") {
            let pair = part.split(separator: "=").map(String.init)
            guard pair.count == 2 else { throw Problem(description: "expected agent=scenario, got \(part)") }
            let agent = try agent(pair[0]), scenario = try scenario(pair[1])
            guard canPlay(scenario, agent) else { throw Problem(description: "\(agent.rawValue) has no scenario \(scenario.rawValue)") }
            result[agent] = scenario
        }
        return result
    }

    /// Agents that get a backend. `--agents` is a limit that the settings cannot widen.
    func visibleAgents(hidden: Set<String>) -> [AgentID] {
        Self.allAgents.filter { (agents?.contains($0) ?? true) && !hidden.contains($0.rawValue) }
    }
}

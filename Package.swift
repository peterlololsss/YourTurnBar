// swift-tools-version: 5.9
import PackageDescription

// One directory per target. Only the executable knows every target.
let package = Package(
    name: "YourTurnBar",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AgentMenus", targets: ["AgentMenus"]),
        .library(name: "AgentCore", targets: ["AgentCore"]),
        .executable(name: "YourTurnBar", targets: ["YourTurnBar"]),
    ],
    targets: [
        // Contract, store, session logic, FakeAgent. No AppKit, no vendor knowledge.
        .target(name: "AgentCore"),
        // Low-level Accessibility, window server, key, audio-state and process helpers. No agent knowledge.
        .target(name: "AXKit"),
        .target(name: "DotAgent", dependencies: ["AgentCore", "AXKit"]),
        .target(name: "MuseAgent", dependencies: ["AgentCore", "AXKit"]),
        .target(name: "GeminiAgent", dependencies: ["AgentCore", "AXKit"]),
        // Reads the menu of Claude Duet's menu bar item and presses its rows.
        .target(name: "AgentMenus"),
        .target(name: "DuetAgent", dependencies: ["AgentCore", "AgentMenus", "AXKit"]),
        // SwiftUI panel and view models. Knows only AgentCore, never a vendor target.
        .target(name: "AgentUI", dependencies: ["AgentCore"]),
        .executableTarget(
            name: "YourTurnBar",
            dependencies: [
                "AgentCore", "AgentUI", "DotAgent", "MuseAgent", "DuetAgent", "GeminiAgent", "AgentMenus",
            ]),
        .testTarget(name: "AgentCoreTests", dependencies: ["AgentCore"]),
        .testTarget(name: "AXKitTests", dependencies: ["AXKit"]),
        .testTarget(name: "DotAgentTests", dependencies: ["DotAgent"]),
        .testTarget(name: "MuseAgentTests", dependencies: ["MuseAgent"]),
        .testTarget(name: "GeminiAgentTests", dependencies: ["GeminiAgent"]),
        .testTarget(name: "AgentMenusTests", dependencies: ["AgentMenus"]),
        .testTarget(name: "DuetAgentTests", dependencies: ["DuetAgent", "AXKit"]),
        .testTarget(name: "AgentUITests", dependencies: ["AgentUI"]),
        .testTarget(name: "YourTurnBarTests", dependencies: ["YourTurnBar", "AgentCore"]),
    ]
)

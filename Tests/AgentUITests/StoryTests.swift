import AgentCore
import AppKit
import XCTest
@testable import AgentUI

/// The states behind assets/demo-*.gif: three agents wait, the user answers all of them, nothing is left.
/// Runs the real panel on scripted agents, so it also checks that this path works from start to end.
/// Writes files only if YOURTURNBAR_SCREENS names a folder. Scripts/make-pictures.sh puts them together.
final class StoryTests: XCTestCase {
    @MainActor
    override func setUp() async throws { AgentArtwork.isOn = false }
    @MainActor
    override func tearDown() async throws { AgentArtwork.isOn = true }

    @MainActor
    func testAnswerThreeAgents() async throws {
        let scenarios: [FakeScenario] = [.choiceCard, .approval, .menuOnly, .waitingQuestion]
        let stage = await Stage(Array(zip(AgentIdentity.all, scenarios)))
        await stage.wait("three items") { stage.model.home.cards.count == 3 }
        try await shoot(stage, "story-1-three")

        stage.skipClickDelay()
        stage.click("Allow Once")
        await stage.wait("approved") { stage.model.home.cards.count == 2 }
        try await shoot(stage, "story-2-allowed")

        stage.skipClickDelay()
        stage.click("Formal")
        await stage.wait("chosen") { stage.model.home.cards.count == 1 }
        try await shoot(stage, "story-3-chosen")

        stage.skipClickDelay()
        stage.click("Reply")
        await stage.wait("conversation") { stage.model.route == .agent(.gemini) }
        try await shoot(stage, "story-4-open")
        for (index, text) in ["Yes,", "Yes, 3 PM", "Yes, 3 PM works."].enumerated() {
            stage.model.drafts[.gemini] = text
            try await shoot(stage, "story-5-typing-\(index + 1)")
        }
        stage.skipClickDelay()
        stage.model.send(.gemini)
        await stage.wait("sent") { stage.state(.gemini).attention.isEmpty && stage.model.drafts[.gemini, default: ""].isEmpty }
        try await shoot(stage, "story-6-sent")

        stage.model.route = .home
        await stage.wait("nothing left") { stage.model.home.cards.isEmpty }
        try await shoot(stage, "story-7-done")
        await stage.end()
    }

    @MainActor
    private func shoot(_ stage: Stage, _ name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["YOURTURNBAR_SCREENS"] else { return }
        let folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await stage.settle()
        for dark in [false, true] {
            let panel = OffscreenPanel(PanelView(model: stage.model), dark: dark)
            await stage.settle(0.15)
            try XCTUnwrap(panel.png(dark: dark)).write(to: folder.appendingPathComponent(name + (dark ? "-dark.png" : "-light.png")))
        }
    }
}

import AgentCore
import XCTest
@testable import AgentUI

/// The vendor says "unread". Whether that is something we have, nobody tells us.
@MainActor
final class UnreadHintTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private let hint = "Dot shows an unread message, possibly a new reply."

    /// `texts` nil = the conversation was not read this time, as with the real Dot after a warm-up.
    private func show(
        _ backend: ScriptedBackend, _ texts: [String]?, _ unread: VendorUnread, link: AgentLink = .readable,
        ago: TimeInterval = 0, newArrival: Bool = false, capabilities: CapabilitySet = .all, functions: [VendorFunction] = []
    ) {
        backend.hub.publish(
            AgentReading(
                agent: backend.identity.id, capturedAt: Date().addingTimeInterval(-ago), nextReadingBy: Date().addingTimeInterval(3600),
                link: link,
                capabilities: capabilities, activity: .idle, vendorUnread: unread,
                messages: texts.map { MessageWindow($0.map { ObservedMessage(text: $0, author: .agent) }, newArrival: newArrival) },
                cards: [], sendGate: link == .readable ? .open : .unavailable, functions: functions))
    }

    private func pass(_ seconds: Int, _ stage: Stage) async {
        for _ in 0..<seconds { stage.skipClickDelay() }
        await stage.settle(1.1)
    }

    private func isHinted(_ stage: Stage, _ id: AgentID = .dot) -> Bool {
        let row = stage.model.home.rows.first { $0.agent.id == id }!
        let banner = Presenter(now: stage.model.clock, memory: stage.model.memory)
            .conversation(stage.state(id), showsFunctions: false).top.contains { $0.id == "news" }
        XCTAssertEqual(row.hasNews, banner)
        XCTAssertEqual(row.status.contains("Unread"), banner, row.status)
        return banner
    }

    /// A stage whose newest reply was stored `ago` seconds back, before the mark was seen.
    private func stage(_ backend: ScriptedBackend, stored ago: TimeInterval) async -> Stage {
        show(backend, ["OK."], .unknown, ago: ago)
        return await Stage(backends: [backend])
    }

    func testDuetKeepsPartialRowWarningInConversationInsteadOfFailingMenuIcon() async {
        let backend = ScriptedBackend(.duet)
        show(backend, nil, .unknown, link: .partial(.interfaceChanged(code: "duet-message-rows")))
        let stage = await Stage(backends: [backend])
        XCTAssertEqual(stage.model.iconState, .quiet)
        let conversation = Presenter(now: stage.model.clock, memory: stage.model.memory)
            .conversation(stage.state(.duet), showsFunctions: false)
        XCTAssertTrue(conversation.top.contains { $0.id == "link" })

        var capabilities = CapabilitySet.all
        capabilities[.vendorFunctions] = .unavailable(.notNow)
        show(backend, nil, .unknown, link: .partial(.interfaceChanged(code: "duet-message-rows")), capabilities: capabilities)
        await stage.settle(0.1)
        XCTAssertEqual(stage.model.iconState, .cannotRead)
        await stage.end()
    }

    func testRefreshingPartialDuetKeepsThePartialBannerWithoutASecondFailureNotice() async {
        let backend = ScriptedBackend(.duet)
        show(backend, ["Readable reply"], .unknown, link: .partial(.interfaceChanged(code: "duet-message-rows")))
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.duet)
        stage.skipClickDelay()
        stage.click("Refresh")
        await stage.wait("refresh finished") { !stage.model.memory.refreshing.contains(.duet) }
        XCTAssertNil(stage.model.notice)
        XCTAssertEqual(
            stage.model.conversation?.top.first(where: { $0.id == "link" })?.title,
            "Some Duet messages can’t be read")
        await stage.end()
    }

    /// The Dot's rows vanish some time after a reply, and records can be cleared. That is not "no conversation".
    func testNothingStoredIsNotNoConversation() async {
        func texts(_ stage: Stage) -> [String?] {
            stage.model.route = .agent(.dot)
            return [stage.model.home.rows.first?.line, stage.model.conversation?.emptyText]
        }
        let backend = ScriptedBackend(.dot), record = "No messages stored",
            both = [record, "No messages stored. New messages appear here."]
        var capabilities = CapabilitySet.all
        capabilities[.readMessages] = .limited(.shortLivedText)
        show(backend, nil, .none, capabilities: capabilities)
        let stage = await Stage(backends: [backend])
        XCTAssertEqual(texts(stage), both)
        // An unread mark, and nothing came of it: no promise under that banner.
        show(backend, nil, .some, capabilities: capabilities)
        await stage.settle(0.1)
        await pass(11, stage)
        XCTAssertTrue(isHinted(stage))
        XCTAssertEqual(texts(stage), [record, record])
        // Before it is prepared nothing can be shown.
        capabilities[.readMessages] = .unavailable(.notNow)
        show(backend, nil, .none, link: .partial(.needsWarmUp), capabilities: capabilities)
        await stage.settle(0.1)
        XCTAssertEqual(texts(stage), [record, record])
        // The next message takes the place of the words, until the records are cleared.
        show(backend, ["OK."], .none)
        await stage.settle(0.1)
        XCTAssertEqual(texts(stage), ["OK.", ""])
        await stage.sessions[0].clearHistory()
        show(backend, ["OK."], .none)
        await stage.settle(0.1)
        XCTAssertEqual(texts(stage), both)
    }

    func testMarkThatIsThereAtTheStart() async {
        let backend = ScriptedBackend(.dot)
        let stage = await stage(backend, stored: day)
        // Not read yet: "Preparation required" says enough.
        show(backend, nil, .some, link: .partial(.needsWarmUp))
        await stage.settle(0.1)
        await pass(20, stage)
        XCTAssertFalse(isHinted(stage))
        // Read, and nothing came of it.
        show(backend, nil, .some)
        await stage.settle(0.1)
        XCTAssertFalse(isHinted(stage), "the text may follow")
        await pass(11, stage)
        XCTAssertTrue(isHinted(stage))
        stage.model.route = .agent(.dot)
        XCTAssertEqual(stage.model.conversation?.top.first { $0.id == "news" }?.text, hint)
        XCTAssertNotNil(stage.button("Open ChatGPT"))
        // The mark goes.
        show(backend, nil, .none)
        await stage.settle(0.1)
        XCTAssertFalse(isHinted(stage))
        await stage.end()
    }

    private let waits = "Preparation starts after you leave full screen."

    func testFullScreenKeepsTheUnreadHint() async {
        let backend = ScriptedBackend(.dot)
        let stage = await stage(backend, stored: day)
        func show(_ wait: PrepareWait?) async {
            var reading = AgentReading(
                agent: .dot, capturedAt: Date(), nextReadingBy: Date().addingTimeInterval(3600), link: .readable,
                capabilities: .all, activity: .idle, vendorUnread: .some, cards: [], sendGate: .open)
            reading.fetchWait = wait
            backend.hub.publish(reading)
            await stage.settle(0.1)
        }
        await show(.fullScreen)
        await pass(11, stage)
        XCTAssertTrue(isHinted(stage))
        XCTAssertTrue(stage.model.home.emptyText.hasSuffix("It may need attention.\n" + waits), stage.model.home.emptyText)
        stage.model.route = .agent(.dot)
        let banner = stage.model.conversation?.top.first { $0.id == "news" }
        XCTAssertEqual(banner?.text, hint)
        XCTAssertEqual(banner?.hint, waits)
        XCTAssertEqual(banner?.buttons.map(\.title), ["Open ChatGPT"])
        await show(nil)
        XCTAssertTrue(isHinted(stage))
        XCTAssertEqual(stage.model.conversation?.top.first { $0.id == "news" }?.hint, "")
        XCTAssertFalse(stage.model.home.emptyText.contains("full screen"))
        await stage.end()
    }

    func testFullScreenWhenItIsNotPrepared() async {
        let backend = ScriptedBackend(.dot)
        backend.prepareOutcome = .waiting(.fullScreen, retryAfter: 60)
        backend.show(["OK."], gate: .locked(.needsWarmUp))
        let stage = await Stage(backends: [backend])
        stage.model.route = .agent(.dot)
        await stage.wait("reason") { stage.state(.dot).preparation == .waiting(.fullScreen) }
        XCTAssertEqual(
            stage.model.conversation?.bottom.first?.said,
            [
                "Preparation required before sending",
                "Dot’s panel must be opened once after each start. Messages written now are queued. " + waits,
            ])
        XCTAssertNotNil(stage.button("Prepare Now"))
        stage.model.drafts[.dot] = "Remind me tomorrow"
        stage.model.send(.dot)
        await stage.wait("queued") { stage.button("Edit") != nil }
        XCTAssertEqual(stage.model.conversation?.bottom.first?.said, ["Sends once Dot is prepared", "Remind me tomorrow"])
        XCTAssertEqual(stage.model.conversation?.bottom.first?.hint.hasPrefix(waits), true)
        XCTAssertNotNil(stage.button("Send Now"))
        XCTAssertEqual(backend.sent, [])
        await stage.end()
    }

    func testHintGoesWithANewReply() async {
        let backend = ScriptedBackend(.dot)
        let stage = await stage(backend, stored: day)
        show(backend, nil, .some)
        await stage.settle(0.1)
        await pass(11, stage)
        XCTAssertTrue(isHinted(stage))
        show(backend, ["OK.", "Finished."], .some)
        await stage.settle(0.1)
        stage.model.route = .agent(.dot)
        await stage.wait("read") { stage.state(.dot).unreadCount == 0 }
        await pass(60, stage)
        XCTAssertFalse(isHinted(stage), "the mark stays on, but we have it")
        await stage.end()
    }

    func testTextWithinTheDelay() async {
        let backend = ScriptedBackend(.dot)
        let stage = await stage(backend, stored: day)
        show(backend, nil, .some)
        await stage.settle(0.1)
        await pass(5, stage)
        show(backend, ["OK.", "Finished."], .some)
        await stage.settle(0.1)
        await pass(60, stage)
        XCTAssertEqual(stage.model.conversation?.top.contains { $0.id == "news" } ?? false, false)
        stage.model.route = .agent(.dot)
        await stage.wait("read") { stage.state(.dot).unreadCount == 0 }
        await pass(11, stage)
        XCTAssertFalse(isHinted(stage))
        await stage.end()
    }

    /// Stored a few minutes before YourTurnBar was started again.
    func testRecentReplyExplainsTheMark() async {
        let backend = ScriptedBackend(.dot)
        let stage = await stage(backend, stored: 300)
        show(backend, nil, .some)
        await stage.settle(0.1)
        await pass(60, stage)
        XCTAssertFalse(isHinted(stage))
        // A failed look in between, much later: still the same mark.
        for _ in 0..<1200 { stage.skipClickDelay() }
        show(backend, nil, .unknown, link: .unreadable(.timedOut))
        await stage.settle(0.1)
        show(backend, nil, .some)
        await stage.settle(0.1)
        await pass(11, stage)
        XCTAssertFalse(isHinted(stage))
        await stage.end()
    }

    /// Nobody watched while the Dot was away, so the mark may be another one now.
    func testMarkAfterTheHelperWasGone() async {
        let backend = ScriptedBackend(.dot)
        let stage = await stage(backend, stored: 300)
        show(backend, nil, .some)
        await stage.settle(0.1)
        show(backend, nil, .unknown, link: .unreadable(.helperNotRunning))
        await stage.settle(0.1)
        for _ in 0..<1200 { stage.skipClickDelay() }
        show(backend, nil, .some)
        await stage.settle(0.1)
        await pass(11, stage)
        XCTAssertTrue(isHinted(stage))
        await stage.end()
    }

    /// Old, but still unread here at the start, or read here a moment ago: then it is what the mark means.
    func testReplyReadHereExplainsTheMark() async {
        let backend = ScriptedBackend(.dot)
        show(backend, ["OK."], .unknown, ago: day)
        let stage = await Stage(backends: [backend])
        show(backend, ["OK.", "Finished."], .unknown, ago: day - 60)
        await stage.settle(0.1)
        XCTAssertEqual(stage.state(.dot).unreadCount, 1)
        show(backend, nil, .some)
        await stage.settle(0.1)
        stage.model.route = .agent(.dot)
        await stage.wait("read") { stage.state(.dot).unreadCount == 0 }
        await pass(60, stage)
        XCTAssertFalse(isHinted(stage))
        show(backend, nil, .unknown, link: .unreadable(.helperNotRunning))
        await stage.settle(0.1)
        show(backend, nil, .some)
        await stage.settle(0.1)
        await pass(11, stage)
        XCTAssertFalse(isHinted(stage))
        await stage.end()
    }

    func testNothingStoredAtAll() async {
        let backend = ScriptedBackend(.dot)
        show(backend, nil, .some, link: .partial(.needsWarmUp))
        let stage = await Stage(backends: [backend])
        await pass(20, stage)
        XCTAssertFalse(isHinted(stage))
        show(backend, nil, .some)
        await stage.settle(0.1)
        await pass(11, stage)
        XCTAssertTrue(isHinted(stage))
        await stage.end()
    }

    /// Duet: only the menu. There is nothing that could be read, and its page says so.
    func testNoHintForMenuOnlyAndUnknown() async {
        let duet = ScriptedBackend(.duet), muse = ScriptedBackend(.muse)
        let menu = CapabilitySet([.noticeActivity: .limited(.noExplicitWaitingSignal), .vendorFunctions: .available])
        show(duet, nil, .some, capabilities: menu)
        show(muse, ["OK."], .unknown, ago: day)
        let stage = await Stage(backends: [duet, muse])
        show(muse, ["OK."], .unknown)
        await stage.settle(0.1)
        await pass(20, stage)
        XCTAssertFalse(isHinted(stage, .duet))
        XCTAssertFalse(isHinted(stage, .muse))
        await stage.end()
    }

    /// The unread text may be a question.
    func testHomeDoesNotClaimThatNobodyWaits() async {
        let dot = ScriptedBackend(.dot), muse = ScriptedBackend(.muse)
        show(dot, ["OK."], .unknown, ago: day)
        show(muse, ["OK."], .unknown, ago: day)
        let stage = await Stage(backends: [dot, muse])
        show(dot, nil, .some)
        await stage.settle(0.1)
        XCTAssertEqual(stage.model.home.emptyTitle, "Nothing needs attention")
        XCTAssertEqual(stage.model.unknown.map(\.id), [])
        await pass(11, stage)
        XCTAssertEqual(stage.model.home.emptyTitle, "No open items in the agents checked")
        XCTAssertEqual(stage.model.home.emptyText, "Dot shows an unread message that can’t be read here. It may need attention.")
        // The icon's text for VoiceOver is made from this list.
        XCTAssertEqual(stage.model.unknown.map(\.id), [.dot])
        show(dot, nil, .none)
        await stage.settle(0.1)
        XCTAssertEqual(stage.model.home.emptyTitle, "Nothing needs attention")
        XCTAssertEqual(stage.model.unknown.map(\.id), [])
        await stage.end()
    }

    /// The banner comes with the clock, not with a reading. It moves what is below it.
    func testClickProtectionWhenTheHintAppears() async {
        let backend = ScriptedBackend(.dot)
        let stage = await stage(backend, stored: day)
        stage.model.route = .agent(.dot)
        show(backend, nil, .some)
        await stage.settle(0.1)
        for _ in 0..<11 { stage.skipClickDelay() }
        XCTAssertTrue(stage.model.acceptsCardClicks)
        await stage.wait("hint") { stage.button("Open ChatGPT") != nil }
        XCTAssertFalse(stage.model.acceptsCardClicks)
        await stage.end()
    }

    /// The backend forgets the missed reply only if the way leads through its own function.
    func testLookingGoesThroughTheBackend() async {
        let backend = ScriptedBackend(.dot)
        let stage = await stage(backend, stored: day)
        show(
            backend, nil, .some,
            functions: [
                VendorFunction(id: .openVendor, title: "Open Dot in ChatGPT", group: .app, sideEffect: .opensWindow, isVerified: true)
            ])
        await stage.settle(0.1)
        stage.model.route = .agent(.dot)
        await pass(11, stage)
        stage.skipClickDelay()
        stage.click("Open ChatGPT")
        await stage.wait("performed") { backend.performed.map(\.id) == [.openVendor] }
        XCTAssertEqual(stage.opened, [])
        await stage.end()
    }
}

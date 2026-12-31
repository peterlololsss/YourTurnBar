import AgentCore
import XCTest
@testable import AgentUI

/// The words themselves: whole English sentences in every place, nothing left in another language, one word per action.
@MainActor
final class CopyTests: XCTestCase {
    private static let codes: [AgentFailure.Code] = [
        .notRunning, .noPermission, .cannotRead, .notSupported, .userMustFinish, .needsWarmUp, .vendorWindowOnScreen, .dialogOpen,
        .foreignDraft, .stagedDraftUnverified, .audioInUse, .controlNotFound, .controlDisabled, .ambiguousControl, .textRejected, .cardGone,
        .cardChanged,
        .cardAnswered, .detailsHidden, .needsSecondClick, .gestureExpired, .cannotGiveBack, .userIsActive, .timedOut, .vendorError,
        .busy, .storage,
    ]

    /// Does not compile once a code is added. Then it belongs into the list above as well.
    private static func isListed(_ code: AgentFailure.Code) -> Bool {
        switch code {
        case .notRunning, .noPermission, .cannotRead, .notSupported, .userMustFinish, .needsWarmUp, .vendorWindowOnScreen, .dialogOpen,
            .foreignDraft, .stagedDraftUnverified, .audioInUse, .controlNotFound, .controlDisabled, .ambiguousControl, .textRejected,
            .cardGone, .cardChanged,
            .cardAnswered, .detailsHidden, .needsSecondClick, .gestureExpired, .cannotGiveBack, .userIsActive, .timedOut, .vendorError,
            .busy, .storage:
            return codes.contains(code)
        }
    }

    // MARK: Sentences

    /// What is wrong with a text made of whole sentences. Empty if nothing is.
    private func faults(_ text: String) -> [String] {
        var found: [String] = []
        func check(_ pattern: String, _ what: String) {
            if text.range(of: pattern, options: .regularExpression) != nil { found.append(what) }
        }
        check("^[^A-Z0-9“]", "does not begin with a capital letter")
        check("[^.?…”]$", "has no full stop")
        check("[.,:;?!…]{2,}", "double punctuation")
        check(" [.,:;?!]", "space before punctuation")
        check("  |^ | $", "stray space")
        check("[a-z’”)][.?!][A-Za-z“]", "no space after a sentence")
        check("[a-z’”)][.?!…] +[a-z]", "sentence begins with a small letter")
        check("['\"]", "straight quotation mark")
        check("[\\u{2E80}-\\u{9FFF}\\u{FF00}-\\u{FFEF}]", "not English")
        check("\\\\\\(|Optional\\(|\\bnil\\b", "raw code")
        return found
    }

    func testTheCheckItselfFindsFaults() {
        XCTAssertEqual(faults("Reconnect failed. Muse did not respond in time."), [])
        XCTAssertEqual(faults("Shows ChatGPT for 0.1 s, takes keyboard focus for 1–2 s."), [])
        for bad in [
            "muse is idle.", "Muse is idle", "Muse is idle..", "Muse is idle.The message", "Not sent: Muse is idle. the text is back.",
            "Muse is idle .", "Muse  is idle.", "Muse \u{7761}\u{7740}.", "Muse is idle\u{FF0C}really.", "Can't be read.",
        ] {
            XCTAssertNotEqual(faults(bad), [], bad)
        }
    }

    /// Every failure code, for every agent, in the pages.
    func testEveryFailureIsASentenceInEveryBanner() {
        let message = OutgoingMessage(text: "Remind me tomorrow")
        var list: [String] = []
        for code in Self.codes {
            XCTAssertTrue(Self.isListed(code))
            let failure = AgentFailure(code, detail: "ax -25204")
            for agent in AgentIdentity.all where agent.id != .duet {
                let words = Wording.failure(failure, agent)
                XCTAssertEqual(faults(words), [], "\(agent.name) \(code): \(words)")
                func look(_ place: String, _ change: (inout AgentState) -> Void) {
                    var state = AgentState(identity: agent)
                    state.link = .readable
                    state.capabilities = .all
                    state.lastReadAt = Date()
                    change(&state)
                    let talk = Presenter(now: Date()).conversation(state, showsFunctions: false)
                    let name = "\(place), \(agent.name), \(code)"
                    let banners = (talk.top + talk.bottom).filter { $0.text.contains(words) }
                    XCTAssertEqual(banners.count, 1, "\(name): not shown once in \((talk.top + talk.bottom).map(\.said))")
                    for banner in banners {
                        XCTAssertEqual(faults(banner.text), [], "\(name): \(banner.text)")
                        if !banner.hint.isEmpty { XCTAssertEqual(faults(banner.hint), [], "\(name): \(banner.hint)") }
                        XCTAssertFalse(banner.title.isEmpty, name)
                        XCTAssertFalse(banner.title.hasSuffix("."), "\(name): \(banner.title)")
                        XCTAssertFalse(banner.said.joined().contains("-25204"), name)
                        list.append("\(place.padding(toLength: 22, withPad: " ", startingAt: 0))| \(banner.title) | \(banner.text)")
                    }
                }
                look("queued, sending failed") { $0.send = .queued(message, .failed(failure)) }
                if agent.id == .muse {
                    look("idle, reconnecting") { ($0.isAsleep, $0.send, $0.preparation) = (true, .locked(.asleep), .failed(failure)) }
                    look("queued, reconnecting") {
                        ($0.isAsleep, $0.send, $0.preparation) = (true, .queued(message, .waitingForWarmUp), .failed(failure))
                    }
                } else {
                    look("preparing") { ($0.send, $0.preparation) = (.locked(.needsWarmUp), .failed(failure)) }
                    look("queued, preparing") { ($0.send, $0.preparation) = (.queued(message, .waitingForWarmUp), .failed(failure)) }
                }
                if agent.id == .gemini {
                    look("unreadable, preparing") {
                        ($0.link, $0.send, $0.preparation) = (.unreadable(.needsWarmUp), .unavailable, .failed(failure))
                    }
                }
            }
        }
        print("---- failures in banners")
        Set(list).sorted().forEach { print($0) }
    }

    /// The same in the line that reports the result of an action. Through the real buttons.
    func testEveryFailureIsASentenceInTheNotice() async {
        var list: [String] = []
        for agent in [AgentIdentity.dot, .muse, .gemini] {
            let backend = ScriptedBackend(agent)
            let open = VendorFunction(id: .checkForUpdates, title: "Check for Updates…", group: .app, isVerified: true)
            let card = ActionCard(
                id: "1", kind: .choice, title: "", body: "Which one?", options: [CardOption(id: "0", label: "A", role: .choice)])
            backend.show(["Done."], cards: [card], functions: [open])
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(agent.id)
            /// A result is said before the page has the new state. Until then the buttons are off, for the user as well, and a press does nothing.
            func notice(_ what: String, _ code: AgentFailure.Code, _ expected: String, _ button: () -> PanelButton?, _ press: () -> Void)
                async
            {
                await stage.wait("\(agent.name) \(what) \(code): the button is on") {
                    button()?.isEnabled == true && stage.state(agent.id).preparation != .running
                }
                stage.skipClickDelay()
                press()
                await stage.wait("\(agent.name) \(what) \(code): \(expected)") { stage.model.notice == expected }
                if stage.model.notice != expected { XCTFail("it says: \(stage.model.notice ?? "-")") }
                XCTAssertEqual(faults(expected), [], "\(agent.name) \(what) \(code): \(expected)")
                list.append(expected)
            }
            var sends = 0
            for code in Self.codes {
                let failure = AgentFailure(code), words = Wording.failure(failure, agent)
                // Of an action, "busy" says that our own one before is not over, and not that the agent replies.
                let ofAction = code == .busy ? "The previous action is still running." : words
                backend.performOutcome = .notDone(failure)
                await notice("action", code, "Couldn’t complete “Check for Updates”. \(ofAction)", { stage.button("A") }) {
                    stage.model.press(
                        PanelButton(id: "x", title: "x", action: .perform(agent.id, open, value: nil)), gesture: UserGesture())
                }
                backend.answerOutcome = .notDone(failure)
                await notice("answer", code, "Not pressed. \(ofAction)", { stage.button("A") }) { stage.click("A") }
                backend.prepareOutcome = .failed(failure)
                let prefix =
                    agent.id != .muse
                    ? "Preparation failed. " : [.cannotGiveBack, .foreignDraft].contains(code) ? "" : "Reconnect failed. "
                await notice("prepare", code, prefix + words, { stage.button("A") }) {
                    stage.model.press(PanelButton(id: "x", title: "x", action: .prepare(agent.id)), gesture: UserGesture())
                }
                // This one waits instead, and the banner says why.
                guard code != .needsWarmUp else { continue }
                backend.sendOutcome = .notSent(failure)
                stage.model.drafts[agent.id] = "x"
                sends += 1
                await notice("send", code, "Not sent. \(words) The text is back in the field.", { stage.model.conversation?.input?.send }) {
                    stage.model.send(agent.id)
                }
            }
            XCTAssertEqual(backend.sent.count, sends, "\(agent.name): each send went out once")
            XCTAssertGreaterThan(sends, 20)
            await stage.end()
        }
        print("---- failures in the notice line")
        Set(list).sorted().forEach { print($0) }
    }

    /// The name of the page changed with macOS 27.3.
    func testPermissionNamesThePageOfTheSystem() {
        func page(_ major: Int, _ minor: Int, _ patch: Int = 0) -> String {
            Wording.permissionPage(OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch))
        }
        for (major, minor) in [(14, 0), (26, 5), (27, 0), (27, 2)] { XCTAssertEqual(page(major, minor, 9), "Accessibility") }
        for (major, minor) in [(27, 3), (27, 4), (28, 0)] { XCTAssertEqual(page(major, minor), "System & App Protection Override") }
        for system in [
            OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0),
            OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 1),
        ] {
            XCTAssertEqual(faults(Wording.allow(system)), [])
            XCTAssertTrue(Wording.allow(system).contains("“\(Wording.permissionPage(system))”"))
        }
        XCTAssertTrue(Wording.problem(.noPermission, .muse).text.contains(Wording.permissionPage()))
        XCTAssertTrue(Wording.failure(AgentFailure(.noPermission), .muse).contains(Wording.permissionPage()))
    }

    func testEveryReasonIsASentence() {
        let reasons: [UnreadableReason] = [
            .notRunning, .helperNotRunning, .noPermission, .needsWarmUp, .paused, .menuUnavailable,
            .interfaceChanged(code: "secret-code"), .timedOut, .stale, .notConnected,
        ]
        for agent in AgentIdentity.all {
            for reason in reasons {
                let words = Wording.problem(reason, agent)
                XCTAssertEqual(faults(words.text), [], "\(agent.name) \(reason): \(words.text)")
                XCTAssertFalse(words.title.hasSuffix("."), words.title)
                XCTAssertEqual(faults(words.title + "."), [], words.title)
                for isStored in [false, true] {
                    var state = AgentState(identity: agent)
                    state.capabilities = .all
                    state.link = .unreadable(reason)
                    if isStored { state.items = [ConversationItem(author: .agent, text: "Done.", seenAt: Date())] }
                    let presenter = Presenter(now: Date())
                    for banner in presenter.conversation(state, showsFunctions: false).top {
                        XCTAssertEqual(faults(banner.text), [], "\(agent.name) \(reason): \(banner.text)")
                    }
                    let home = presenter.home(agents: [state], waiting: [], unknown: [state])
                    for line in home.emptyText.split(separator: "\n") { XCTAssertEqual(faults(String(line)), [], String(line)) }
                }
            }
        }
    }

    // MARK: Numbers

    func testTimesForOneAndTwo() {
        let now = Date()
        func ago(_ seconds: TimeInterval) -> String { Wording.ago(now.addingTimeInterval(-seconds), now: now) }
        XCTAssertEqual([0, 1, 2, 4].map(ago), Array(repeating: "Just now", count: 4))
        XCTAssertEqual([5, 59, 60, 120, 3599].map(ago), ["5 s ago", "59 s ago", "1 min ago", "2 min ago", "59 min ago"])
        XCTAssertEqual([3600, 7200, 86_399].map(ago), ["1 h ago", "2 h ago", "23 h ago"])
        XCTAssertEqual([86_400, 172_800].map(ago), ["1 d ago", "2 d ago"])
        // Never in the future.
        XCTAssertEqual(ago(-30), "Just now")
        XCTAssertEqual([0, 1, 2, 179].map(Wording.duration), ["0 s", "1 s", "2 s", "179 s"])
        XCTAssertEqual([180, 3600, 7199, 7200, 10_800].map(Wording.duration), ["3 min", "60 min", "119 min", "2 h", "3 h"])
    }

    /// The click guard leaves out digits only. A unit that changes with the number would switch the buttons off for a moment.
    func testRunningTimesChangeOnlyInTheirDigits() {
        func shape(_ text: String) -> String { text.filter { !$0.isNumber } }
        let now = Date()
        for (from, to) in [(5, 59), (60, 3599), (3600, 86_399), (86_400, 864_000)] {
            XCTAssertEqual(
                shape(Wording.ago(now.addingTimeInterval(-Double(from)), now: now)),
                shape(Wording.ago(now.addingTimeInterval(-Double(to)), now: now)))
        }
        for (from, to) in [(0, 179), (180, 7199), (7200, 86_400)] {
            XCTAssertEqual(shape(Wording.duration(Double(from))), shape(Wording.duration(Double(to))))
        }
    }

    func testListsOfAgents() {
        let all = AgentIdentity.all
        func state(_ agent: AgentIdentity, _ link: AgentLink) -> AgentState {
            var state = AgentState(identity: agent)
            state.link = link
            state.capabilities = .all
            return state
        }
        func home(_ missing: Int, _ link: AgentLink = .unreadable(.timedOut)) -> HomeModel {
            let agents = all.enumerated().map { state($1, $0 < missing ? link : .readable) }
            return Presenter(now: Date()).home(agents: agents, waiting: [], unknown: Array(agents.prefix(missing)))
        }
        XCTAssertEqual(home(0).emptyTitle, "Nothing needs attention")
        XCTAssertEqual(home(0).emptyText, "")
        XCTAssertEqual(home(1).emptyText, "Dot can’t be read and may need attention.")
        XCTAssertEqual(home(2).emptyText, "Dot and Muse can’t be read and may need attention.")
        XCTAssertEqual(home(3).emptyText, "Dot, Muse, and Duet can’t be read and may need attention.")
        XCTAssertEqual(home(4).emptyTitle, "Can’t tell if anything needs attention")
        XCTAssertEqual(home(4).emptyText, "Dot, Muse, Duet, and Gemini can’t be read.")
        XCTAssertEqual(home(1, .connecting).emptyText, "Connecting to Dot…")
        // The account may simply not include it.
        XCTAssertEqual(home(1, .unreadable(.helperNotRunning)).emptyTitle, "No open items in the agents checked")
        XCTAssertEqual(home(1, .unreadable(.helperNotRunning)).emptyText, "Dot is not detected.")
        XCTAssertEqual(home(1, .unreadable(.helperNotRunning)).rows.first?.status, "Not detected")
        XCTAssertEqual(home(1, .unreadable(.helperNotRunning)).rows.first?.line, "This account may not include Dot")
        XCTAssertEqual(home(1, .unreadable(.timedOut)).rows.first?.line, "Not read since YourTurnBar started")
        XCTAssertEqual(home(2, .connecting).emptyText, "Connecting to Dot and Muse…")
        XCTAssertEqual(home(4, .connecting).emptyTitle, "Checking…")
        let none = Presenter(now: Date()).home(agents: [], waiting: [], unknown: [])
        XCTAssertEqual(
            [none.emptyTitle, none.emptyText],
            ["No agents shown", "Choose Manage to turn agents on. Agents appear when their apps are installed."])

        for (count, names, verb) in [(1, "Dot", "needs"), (2, "Dot and Muse", "need"), (3, "Dot, Muse, and Duet", "need")] {
            let model = PanelModel(sessions: [])
            model.notificationOffer = Array(all.prefix(count))
            XCTAssertEqual(
                model.home.banners.first { $0.id == "notifications" }?.text,
                "Get notified when \(names) \(verb) attention. Notifications never include message text. macOS asks for permission next.")
        }
    }

    /// The row says that something is open, and how much.
    func testNumberOfItemsInTheRow() async {
        let cards = (0..<2).map {
            ActionCard(
                id: "\($0)", kind: .approval, title: "Manage files", body: "Rename \($0).md?",
                options: [CardOption(id: "0", label: "Allow", role: .approve)])
        }
        for count in 0...2 {
            let backend = ScriptedBackend(.muse)
            backend.show(["Done."], cards: Array(cards.prefix(count)))
            let stage = await Stage(backends: [backend])
            XCTAssertEqual(stage.model.home.count, count)
            XCTAssertEqual(stage.model.home.rows.first?.itemCount, count)
            await stage.end()
        }
    }

    // MARK: Nothing left in another language

    /// Every text in a view model, also inside of buttons and their actions.
    private func texts(_ value: Any) -> [String] {
        if let text = value as? String { return [text] }
        return Mirror(reflecting: value).children.flatMap { texts($0.value) }
    }

    /// Without what a button carries along for the backend.
    private func shownTexts(_ value: Any) -> [String] {
        if let text = value as? String { return [text] }
        return Mirror(reflecting: value).children.filter { $0.label != "action" }.flatMap { shownTexts($0.value) }
    }

    /// `data`: words of the vendor or the user, which are shown as they are.
    private func assertEnglish(_ value: Any, _ name: String, data: [String] = [], line: UInt = #line) {
        let own = texts(value).map { text in data.reduce(text) { $0.replacingOccurrences(of: $1, with: "") } }
        let found = own.filter { $0.range(of: "[\\u{2E80}-\\u{9FFF}\\u{FF00}-\\u{FFEF}]", options: .regularExpression) != nil }
        XCTAssertEqual(Set(found), [], name, line: line)
    }

    private func assertEnglishPages(_ stage: Stage, _ name: String) {
        stage.model.route = .home
        assertEnglish(stage.model.home, "\(name), home")
        XCTAssertFalse(texts(stage.model.home).isEmpty)
        for agent in stage.model.agents {
            for showsFunctions in [false, true] {
                let page = Presenter(now: stage.model.clock, memory: stage.model.memory).conversation(agent, showsFunctions: showsFunctions)
                assertEnglish(page, "\(name), \(agent.identity.name)")
                XCTAssertGreaterThan(texts(page).count, 5)
            }
        }
    }

    func testNoOtherLanguageInAnyScenario() async {
        for scenario in FakeScenario.allCases {
            let stage = await Stage(AgentIdentity.all.map { ($0, scenario) })
            assertEnglishPages(stage, scenario.rawValue)
            stage.model.notificationOffer = [.muse, .gemini]
            stage.model.iconNotice = IconNotice.words(code: 49, modifiers: AppSettings().hotKeyModifiers, isRegistered: true)
            assertEnglish(stage.model.home, scenario.rawValue)
            // What the last button of every item leads to.
            for card in stage.model.home.cards {
                guard let button = card.buttons.last(where: \.isEnabled) else { continue }
                stage.skipClickDelay()
                stage.model.press(button, gesture: UserGesture())
            }
            await stage.settle(0.1)
            assertEnglishPages(stage, scenario.rawValue + ", pressed")
            assertEnglish(stage.model.notice ?? "", scenario.rawValue)
            // And a message.
            for agent in stage.model.agents {
                stage.model.drafts[agent.id] = "Remind me tomorrow"
                stage.model.send(agent.id)
            }
            await stage.settle(0.1)
            assertEnglishPages(stage, scenario.rawValue + ", sent")
            assertEnglish(stage.model.notice ?? "", scenario.rawValue)
            await stage.end()
        }
        for scenario in FakeDeliveryScenario.allCases {
            let stage = await Stage(backends: AgentIdentity.all.map { FakeAgent($0, delivery: scenario, speed: 0) })
            assertEnglishPages(stage, scenario.rawValue)
            await stage.end()
        }
    }

    /// Options in the vendor's language stay as they are, and everything around them is English.
    func testOnlyTheOptionsMayBeInAnotherLanguage() async {
        for agent in AgentIdentity.all {
            for (name, question, labels) in VendorChoices.all {
                let backend = ScriptedBackend(agent)
                backend.show(["Done."], cards: [VendorChoices.card(question, labels)])
                backend.answerOutcome = .uncertain(AgentFailure(.timedOut))
                let stage = await Stage(backends: [backend])
                func check(_ what: String) {
                    for route in [PanelRoute.home, .agent(agent.id)] {
                        stage.model.route = route
                        assertEnglish(stage.model.home, "\(agent.name) \(name) \(what)", data: labels)
                        if let page = stage.model.conversation { assertEnglish(page, "\(agent.name) \(name) \(what)", data: labels) }
                    }
                }
                check("open")
                stage.model.route = .home
                stage.skipClickDelay()
                stage.click(labels[0])
                await stage.wait("uncertain") { stage.card?.title == "Result of “\(labels[0])” unknown" }
                check("unknown result")
                await stage.end()
            }
        }
    }

    // MARK: The vendor's words

    /// Our titles are the same for every agent. The vendor's own stays readable wherever ours differs.
    func testTheVendorsLabelIsShownWhereOursDiffers() async {
        let options = [
            CardOption(id: "0", label: "Allow", role: .approve), CardOption(id: "1", label: "Allow Once", role: .approve),
            CardOption(id: "2", label: "Deny", role: .deny), CardOption(id: "3", label: "Reject", role: .deny),
            CardOption(id: "4", label: "Always allow", role: .approveAlways),
        ]
        let backend = ScriptedBackend(.muse)
        backend.show(
            ["Done."], cards: [ActionCard(id: "1", kind: .approval, title: "Manage files", body: "Rename a.md?", options: options)])
        let stage = await Stage(backends: [backend])
        for route in [PanelRoute.home, .agent(.muse)] {
            stage.model.route = route
            func help(_ id: String) -> String? { stage.button(id: id)?.help }
            XCTAssertEqual(help("option.0"), "Original button: “Allow”")
            XCTAssertNil(help("option.1"))
            XCTAssertNil(help("option.2"))
            XCTAssertEqual(help("option.3"), "Original button: “Reject”")
            XCTAssertEqual(help("option.4"), "Original button: “Always allow”")
            stage.skipClickDelay()
            stage.click(id: "option.4")
            XCTAssertNil(stage.button(id: "option.4"))
            XCTAssertEqual(help("confirm"), "Original button: “Always allow”")
            stage.skipClickDelay()
            stage.click(id: "cancel")
        }
        await stage.end()
    }

    func testAFailedItemShowsTheVendorsAlert() async {
        func failed(_ title: String) -> ActionCard {
            ActionCard(
                id: "1", kind: .retry, title: title, options: [CardOption(id: "0", label: "Try again", role: .retry)],
                staysAfterAnswer: false)
        }
        // Without an alert the backend only has the button's own label.
        for (vendor, title) in [("The model is overloaded", "The model is overloaded"), ("Try again", "Task failed"), ("", "Task failed")] {
            let backend = ScriptedBackend(.muse)
            backend.show(["Done."], cards: [failed(vendor)])
            let stage = await Stage(backends: [backend])
            for route in [PanelRoute.home, .agent(.muse)] {
                stage.model.route = route
                XCTAssertEqual(stage.card?.kind, "Failed", vendor)
                XCTAssertEqual(stage.card?.title, title, vendor)
                XCTAssertEqual(stage.card?.buttonNote, "Retry restarts the task from the beginning.", vendor)
            }
            await stage.end()
        }
    }

    /// Switches of a call follow the same rules as Mute, also one that nobody knows yet.
    func testAnySwitchOfACallSaysWhatItDid() async {
        for (id, name) in [
            (VendorFunctionID.toggleSpeaker, "Speaker"), (.toggleCaptions, "Captions"), (VendorFunctionID(rawValue: "call.other"), "Other"),
        ] {
            func function(_ isOn: Bool?) -> VendorFunction {
                VendorFunction(id: id, title: name, group: .call, control: .toggle(isOn: isOn), isVerified: true)
            }
            let backend = ScriptedBackend(.muse)
            backend.show(["Done."], functions: [function(false)])
            let stage = await Stage(backends: [backend])
            stage.model.route = .agent(.muse)
            stage.click("Actions")
            var row: FunctionModel? { stage.model.conversation?.functions.flatMap(\.rows).first { $0.title == name } }
            XCTAssertEqual(row?.isSwitch, true, name)
            XCTAssertEqual(stage.button(name)?.isEnabled, false, "\(name): no call")
            for isOn in [true, false] {
                backend.show(["Done."], functions: [function(!isOn)], activity: .inCall(since: Date(), muted: false))
                await stage.wait("call") { stage.button(name)?.isEnabled == true && row?.state == (isOn ? "Off" : "On") }
                stage.skipClickDelay()
                stage.click(name)
                await stage.wait("said") { stage.model.notice == "“\(name)” turned " + (isOn ? "on" : "off") }
                XCTAssertEqual(backend.performed.last?.value, isOn ? "true" : "false")
                XCTAssertEqual(backend.performed.last?.id, id)
            }
            backend.performOutcome = .uncertain(AgentFailure(.timedOut))
            stage.skipClickDelay()
            await stage.wait("free") { stage.button(name)?.isEnabled == true }
            stage.click(name)
            await stage.wait("not sure") { stage.model.notice == "Result of “\(name)” unknown. YourTurnBar won’t try again." }
            // Not known is neither on nor off.
            backend.show(["Done."], functions: [function(nil)], activity: .inCall(since: Date(), muted: false))
            await stage.wait("unknown") { row?.state == "" }
            XCTAssertEqual(row?.isSwitch, true)
            await stage.end()
        }
    }

    // MARK: One word per action

    /// "Refresh" only reads. "Retry" is the vendor's own button and starts something.
    func testRefreshAndRetryAreNeverMixed() async {
        var refreshes = 0, retries = 0
        func check(_ stage: Stage, _ name: String) {
            for route in [PanelRoute.home] + stage.model.agents.map({ .agent($0.id) }) {
                stage.model.route = route
                for button in stage.buttons {
                    var isRefresh = false, isRetry = false
                    switch button.action {
                    case .refresh: isRefresh = true
                    case .answer(_, let card, let option, _): isRetry = card.options.first { $0.id == option }?.role == .retry
                    default: break
                    }
                    XCTAssertEqual(button.title == "Refresh", isRefresh, "\(name): \(button.title)")
                    XCTAssertEqual(button.title == "Retry", isRetry, "\(name): \(button.title)")
                    refreshes += isRefresh ? 1 : 0
                    retries += isRetry ? 1 : 0
                }
            }
        }
        for scenario in FakeScenario.allCases {
            let stage = await Stage(scenario)
            check(stage, scenario.rawValue)
            await stage.end()
        }
        let stage = await Stage(backends: [FakeAgent(.muse, delivery: .deliveryNotConfirmed, speed: 0)])
        check(stage, "delivery")
        await stage.end()
        XCTAssertGreaterThan(refreshes, 2)
        XCTAssertGreaterThan(retries, 2)
    }

    // MARK: The click guard sees every visible text

    /// Every text that takes room. If a field is added to a model, it has to be put here, and into `PanelModel.shape`.
    func testEveryVisibleTextCountsAsLayout() {
        let banner = BannerModel(id: "a"), card = CardModel(id: "a", agent: .muse, symbol: "", title: "")
        let ofBanner: [String: WritableKeyPath<BannerModel, String>] = ["title": \.title, "quote": \.quote, "text": \.text, "hint": \.hint]
        let ofCard: [String: WritableKeyPath<CardModel, String>] = [
            "kind": \.kind, "title": \.title, "body": \.body, "note": \.note,
            "recap": \.recap, "buttonNote": \.buttonNote, "hint": \.hint,
        ]
        func names(_ value: Any) -> Set<String> {
            Set(Mirror(reflecting: value).children.filter { $0.value is String }.compactMap(\.label))
        }
        XCTAssertEqual(names(banner).subtracting(["id"]), Set(ofBanner.keys))
        // The age has a place of its own at the end of a line, and the symbol a fixed size.
        XCTAssertEqual(names(card).subtracting(["id", "symbol", "age"]), Set(ofCard.keys))
        for (name, path) in ofBanner {
            var other = banner
            other[keyPath: path] = "words"
            XCTAssertNotEqual(PanelModel.shape(banner), PanelModel.shape(other), "banner \(name)")
        }
        for (name, path) in ofCard {
            var other = card
            other[keyPath: path] = "words"
            XCTAssertNotEqual(PanelModel.shape(card), PanelModel.shape(other), "card \(name)")
        }
    }
}

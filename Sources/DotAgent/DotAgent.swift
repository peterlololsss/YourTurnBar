import AgentCore
import AXKit
import Dispatch
import Foundation

/// Backend for the ChatGPT Dot. Works on the closed panel of its helper through Accessibility.
///
/// Everything that touches the Dot runs without a suspension point, so a look never gets between
/// the steps of a send, a press or a warm-up. Policy is here, shapes are in `DotPage`, calls in `DotDriver`.
public actor DotAgent: AgentBackend {
    public nonisolated let identity = AgentIdentity.dot
    public static let helperBundleID = LiveDotDriver.helperBundleID

    // Accessibility calls block, so this actor runs on its own queue instead of the shared thread pool.
    private nonisolated let queue = DispatchSerialQueue(label: "YourTurnBar.Dot", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private nonisolated let hub = Broadcast<AgentReading>(keepAll: true)

    private let driver: any DotDriver
    private var loop: Task<Void, Never>?
    private var pace = PollingPace.background

    // What the last looks saw
    private var pid: pid_t?
    private var label: DotLabel? {
        didSet { noteMark() }
    }
    /// What the label said when it last said something about messages.
    private var lastMark = VendorUnread.unknown
    /// The user has had the panel open since the mark came on.
    private var isMarkSeen = false
    /// The highest number in the label since the mark is on.
    private var markCount = 0
    /// Something is unread since `since`, and we have not read a message since `readFrom`.
    private var missing: (since: TimeInterval, readFrom: TimeInterval)?
    /// The mark was on already. Whoever shows it notices only a change.
    private var showsMarkAnew = false
    /// A message that the Dot sends by itself can come without a pop-up. Its row is drawn only in the open
    /// panel. True = open it for that, under the rules of an automatic warm-up.
    private var opensByItself = false
    private var fetchesAgainAt: TimeInterval = -.infinity
    /// Openings of the last hour that brought no text, and the highest number in the label by then.
    private var fruitless: [(at: TimeInterval, count: Int)] = []
    private var flashCount = 0
    private var popUpClosedAt: TimeInterval = -.infinity
    private var labelReadAt: TimeInterval = -.infinity
    private var audio = DotAudio()
    private var audioReadAt: TimeInterval = -.infinity
    private var isWindowShown = false
    /// The open panel is one that we had to leave open for a dictation.
    private var isLeftOpen = false
    private var isPopUp = false
    private var offDisplaySince: TimeInterval?
    private var popUpSince: Date?
    private var page: DotPage?
    private var scannedAt: TimeInterval = -.infinity
    private var scanWanted = true
    /// When all ids were last tried, to the end.
    private var fullyScannedAt = -TimeInterval.infinity
    /// Everything that the last complete scan found.
    private var knownIDs: Set<UInt64> = []
    private var startedAt: TimeInterval = -.infinity
    /// nil = not readable at the moment.
    private var messages: [ObservedMessage]?
    private var cards: [ActionCard]?
    /// This helper has shown a talk of its own, so its older messages say nothing new.
    private var hadTalk = false
    /// What two looks in a row agreed on last.
    private var agreed: [String] = []
    private var fullTranscript: Bool?

    /// How often each text was visible at once since the helper started, by its letters. What is in
    /// here can come back when the Dot draws its rows anew, so it proves nothing.
    private var seen: [String: Int] = [:]
    /// The words of every row that was seen, by its id. Certain as long as the Dot keeps the row.
    private var seenRows: [UInt64: String] = [:]
    /// Unread, but its text never showed up. Then the visible rows are old and must not pass for the reply.
    private var isReplyUnread = false
    /// Opening the panel cleared the unread mark, and nobody has read the reply: not we, and not the
    /// user. Reported as unread until the user opens the panel, or its text is read after all.
    private var hasMissedReply = false
    /// Why `missing` is not fetched now.
    private var fetchWait: PrepareWait?
    /// When something of the Dot was last reported.
    private var newsReadAt: TimeInterval = -.infinity
    /// The last message of the last merge is from the Dot and was not in `trail`.
    private var endsWithNews = false
    /// When we last looked for a pop-up, and since when without a break. One lasts 16 s.
    private var windowReadAt: TimeInterval = -.infinity
    private var watchedSince: TimeInterval = -.infinity

    /// A pop-up appeared and its reply has not been reported yet.
    private var arrivalPending = false
    /// What the pop-up said last. Another reply can show up in the pop-up of the one before.
    private var popUpWords: String?
    private var popUpParts: [String] = []
    /// Raw Markdown in this pop-up → words of its row, where they differ.
    private var shownAs: [String: String] = [:]
    /// Reported from the pop-up before the row was there: raw Markdown and what was reported.
    private var rowless: [(raw: String, text: String, at: TimeInterval)] = []
    /// Words of a row → the text under which it was already reported.
    private var reportedAs: [String: String] = [:]
    /// Not looked at this helper yet. A pop-up that is already there may have been reported before we were started.
    private var isFirstLook = true
    /// Letters of a reply that this scan found without its pop-up.
    private var freshReply: String?
    /// The lock as it was in the last scan, which may have released it. For the next report only.
    private var scannedLock: Lock?
    /// Which replies were reported, by their letters: a reply is an arrival once, whether its row or its pop-up is read first.
    private var reported: [String: (turn: Int, at: TimeInterval)] = [:]
    /// The conversation as whoever stores our readings has it. Tells which rows are stored already
    /// when their pop-up shows up.
    private var trail: [String] = []
    /// Grows with everything that we send. After that the same words are another reply.
    private var turn = 0
    /// When the status item last said "nothing unread".
    private var quietAt: TimeInterval = -.infinity
    private var fastUntil: TimeInterval = -.infinity
    private var published: (reading: AgentReading, at: TimeInterval)?

    // Our own doings
    private var sent: [Sent] = []
    private var ownDraft: String?
    private var lock: Lock?
    private var callSince: Date?
    private var dictationSince: Date?
    private var lacksDictation = false
    /// Something was left to the Dot when its rows were last there, or they were never read. Without rows that is
    /// not over, and a list without it would forget that the user has put it aside.
    private var mayHandOff = true
    private var isMuted: Bool?
    private var showsCallText: Bool?
    private var showsLiveText: Bool?
    /// Raw labels of pop-ups that the rows did not show in full yet.
    private var undrawn: [String] = []
    /// Rows with the words of this pop-up that are older than it.
    private var olderRows = Set<UInt64>()
    /// Answered here. The Dot keeps their buttons enabled, so nothing of that says that they are open again.
    private var pressedCards = Set<String>()
    /// Pressed here without a proof. The mark of the answer is one, however late.
    private var triedCards = Set<String>()
    /// Ids of answered requests, and since when their mark is missing.
    private var answeredCards: [String: TimeInterval?] = [:]
    /// Openings in a row that did not bring the text of a request. Counted for all together, because
    /// the Dot can draw the same request anew under another id.
    private var textTries = 0
    /// The raw text from the pop-up for requests that are drawn without one, by card id.
    private var borrowed: [String: String] = [:]
    /// Once only: after the label has changed, nobody knows any more what belongs to the request.
    private var hasBorrowed: Set<String> = []
    /// The talk was there when the pop-up came, and no request was open.
    private var popUpFollowsNoRequest = false
    /// The label of the pop-up, and since when it says that.
    private var popUpLabel: (raw: Set<String>, at: TimeInterval) = ([], 0)
    /// Since when each request is there.
    private var cardSince: [String: TimeInterval] = [:]
    /// Warm-ups in a row that opened the panel without finding the expected controls.
    /// Warm-ups after which the input was still missing.
    private var emptyWarmUps = 0
    /// Automatic ones that the user ended.
    private var cutShort = 0
    /// The controls did not come while the panel was off the screen. Next time it opens where it belongs.
    private var needsDisplay = false
    /// This helper has been ready before, so its messages were loaded.
    private var wasWarm = false

    /// The Dot takes no message until it has replied.
    private struct Lock {
        var since: Date
        /// Ours is one of the messages, so a reply stands below it.
        var sent: UUID?
        /// We started something, so the Dot is working. False if we only found Send switched off.
        var isWorking: Bool
        /// The status item said "nothing unread" since then, so "unread" now means a reply.
        /// (Measured: a send clears an older unread mark within 1.5 s.)
        var sawNothingUnread = false
        /// The text of the reply was read. Stays true when its row vanishes again.
        var isAnswered = false
        /// What the Dot wrote while we were sending, by its letters. It is no reply to this message.
        var crossed = Set<String>()
    }

    /// A message of ours. It owns one row, so a reply with the same words stays a reply.
    private struct Sent {
        let id = UUID()
        var text: String
        /// Rows that were there before.
        var olderRows: Set<UInt64>
        var row: UInt64?
    }

    /// `opensByItself`: the user's setting for automatic warm-ups, see `setOpensByItself`.
    public init(opensByItself: Bool = false) {
        driver = LiveDotDriver()
        self.opensByItself = opensByItself
    }
    init(driver: any DotDriver) { self.driver = driver }
    deinit { loop?.cancel() }

    public nonisolated func readings() -> AsyncStream<AgentReading> { hub.stream() }

    public func start() async {
        guard loop == nil else { return }
        look()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let seconds = await self?.pauseBeforeNextLook() else { return }
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.lookAgain()
            }
        }
    }

    public func stop() async {
        loop?.cancel()
        loop = nil
    }

    public func setPace(_ pace: PollingPace) async {
        guard pace != self.pace else { return }
        let wasResting = self.pace == .resting
        self.pace = pace
        // The last reading promised the next one in the old pace.
        published = nil
        look(wasResting ? .scan : .whatIsDue)
    }

    public func refresh() async { look(.scan) }

    /// The user's setting for automatic warm-ups. Off until somebody says so.
    public func setOpensByItself(_ on: Bool) { opensByItself = on }

    func lookAgain() {
        look()
        fetchMissing()
    }

    /// For checks after an update of the Dot: what a scan finds, without any text.
    public func structure() async -> [String] {
        guard let pid = findHelper() else { return [] }
        let scan = driver.scan(pid, full: true)
        return ["complete \(scan.isComplete)"]
            + scan.elements.map { element in
                let node = element.node
                let name = DotControl.fixed.contains(node.label) ? "\"\(node.label)\"" : "\(node.label.count) chars"
                return "\(element.id) \(node.role) label \(name) text \(node.text.count) chars "
                    + "\(Int(node.size.width))x\(Int(node.size.height)) top \(element.top.map { "\(Int($0))" } ?? "-") "
                    + "row \(element.row.map(String.init) ?? "-")\(element.bubble.map { " in \($0)" } ?? "")\(node.isEnabled ? "" : " off")\(element.isSettable ? " settable" : "")"
            }
    }

    // MARK: - Looking

    private enum Depth { case whatIsDue, scan }

    func pauseBeforeNextLook() -> TimeInterval {
        if driver.uptime < fastUntil { return 0.2 }
        // "Muted" must not stay when the user opens the panel for a moment and switches it off.
        if isMuted == true { return 0.3 }
        return pace == .resting ? 30 : 1
    }

    private func scanInterval() -> TimeInterval {
        if arrivalPending { return 0.2 }
        // Somebody talks to the Dot in its own panel: only the latest talk can be read.
        if isWindowShown || driver.uptime < fastUntil { return 1 }
        // A helper that has just started answers a little later. And an unfinished look is no look.
        if pace != .resting, driver.uptime - startedAt < (page?.isComplete == true ? 30 : 120) { return 3 }
        switch pace {
        case .watching: return 5
        case .background: return 60
        case .resting: return .infinity
        }
    }

    private func look(_ depth: Depth = .whatIsDue) {
        guard driver.isTrusted() else { return reportUnreadable(.noPermission) }
        guard driver.hasPrivateAPI() else { return reportUnreadable(.interfaceChanged(code: "private.api")) }
        guard let pid = findHelper() else { return }

        lookAtWindow(pid)
        let now = driver.uptime
        if depth == .scan || now - labelReadAt >= 1.9 {
            labelReadAt = now
            let before = label?.unread
            label = driver.label(pid).flatMap(DotLabel.init)
            if label?.unread == VendorUnread.none {
                lock?.sawNothingUnread = true
                isReplyUnread = false
                quietAt = now
            }
            if let unread = label?.unread, let before, unread != before {
                scanWanted = true
                if unread == .some { fastUntil = now + 20 }
            }
        }
        if depth == .scan || now - audioReadAt >= (pace == .watching ? 1.9 : 4.9) { readAudio(pid) }
        if depth == .scan || scanWanted || now - scannedAt >= scanInterval() {
            // While nothing happens only the known ids and 2000 above, and all of them every five minutes.
            let isQuiet = depth != .scan && !scanWanted && !isWindowShown && now >= fastUntil && now - fullyScannedAt < 300
            // The Dot's mark says that there is something, and it was not found yet.
            let isMissing = missing != nil || hasMissedReply
            scan(pid, full: !arrivalPending && (!isQuiet || isMissing))
        }
        if showsMarkAnew {
            showsMarkAnew = false
            publish(hidesMark: true)
        }
        publish()
    }

    private func findHelper() -> pid_t? {
        if let pid, driver.isAlive(pid) { return pid }
        let found = driver.helpers()
        if found.count == 1 {
            forgetHelper()
            pid = found[0]
            startedAt = driver.uptime
            return pid
        }
        forgetHelper()
        reportUnreadable(
            found.count > 1
                ? .interfaceChanged(code: "helper.count")
                : driver.isChatGPTRunning() ? .helperNotRunning : .notRunning)
        return nil
    }

    /// Nothing that was seen in the old process holds for a new one.
    private func forgetHelper() {
        pid = nil
        label = nil
        lastMark = .unknown
        markCount = 0
        missing = nil
        showsMarkAnew = false
        fetchesAgainAt = -.infinity
        popUpClosedAt = -.infinity
        labelReadAt = -.infinity
        audio = DotAudio()
        audioReadAt = -.infinity
        isWindowShown = false
        isPopUp = false
        offDisplaySince = nil
        popUpSince = nil
        page = nil
        messages = nil
        cards = nil
        seen = [:]
        seenRows = [:]
        agreed = []
        hadTalk = false
        pressedCards = []
        triedCards = []
        startedAt = -.infinity
        textTries = 0
        answeredCards = [:]
        undrawn = []
        borrowed = [:]
        hasBorrowed = []
        fullyScannedAt = -.infinity
        knownIDs = []
        popUpFollowsNoRequest = false
        popUpLabel = ([], 0)
        cardSince = [:]
        olderRows = []
        isReplyUnread = false
        arrivalPending = false
        popUpWords = nil
        popUpParts = []
        shownAs = [:]
        rowless = []
        reportedAs = [:]
        scannedLock = nil
        newsReadAt = -.infinity
        quietAt = -.infinity
        windowReadAt = -.infinity
        isFirstLook = true
        freshReply = nil
        reported = [:]
        // The new one counts its elements from the start.
        for index in sent.indices {
            sent[index].olderRows = []
            sent[index].row = nil
        }
        scanWanted = true
        ownDraft = nil
        lock = nil
        callSince = nil
        dictationSince = nil
        isMuted = nil
        showsCallText = nil
        showsLiveText = nil
        lacksDictation = false
        emptyWarmUps = 0
        cutShort = 0
        needsDisplay = false
        wasWarm = false
    }

    private func userLooked() {
        hasMissedReply = false
        isMarkSeen = true
        missing = nil
    }

    private func noteMark() {
        guard let label, label.unread != .unknown else { return }
        guard label.unread == .some else {
            lastMark = .none
            markCount = 0
            missing = nil
            return
        }
        let now = driver.uptime
        if lastMark != .some {
            // The mark comes a moment after the pop-up. The same 10 s as in `isArrival`, and our own two.
            missing = (now, now - 12)
            isMarkSeen = false
        } else if label.count > markCount, markCount > 0 {
            // The number changes when the pop-up closes, after 16 s. At any other time nothing was read of it.
            let readFrom = isWindowShown || now - popUpClosedAt < 4 ? now - 20 : now
            missing = (now, readFrom)
            isMarkSeen = false
            showsMarkAnew = newsReadAt < readFrom && !isWindowShown
        }
        lastMark = .some
        markCount = max(markCount, label.count)
    }

    /// One opening for one mark, if no pop-up has brought the text.
    private func fetchMissing() {
        if let missing, newsReadAt >= missing.readFrom { self.missing = nil }
        let now = driver.uptime
        guard opensByItself, let missing, let pid else { return fetchWait = nil }
        guard now - missing.since >= 10, now >= fetchesAgainAt,
            page?.isComplete == true, page?.isWarm == true, label != nil
        else { return }
        fetchWait = nil
        fruitless.removeAll { now - $0.at >= 3600 }
        guard fruitless.count < 6 else { return }
        // Not again and again, unless there is something new for certain.
        if let last = fruitless.last, now - last.at < 600, newsReadAt < last.at, markCount <= last.count { return }
        switch reasonToWait(pid) {
        case .deferred(let wait): return fetchesAgainAt = now + min(wait, 15)
        case .waiting(let reason, let wait):
            fetchWait = reason
            return fetchesAgainAt = now + wait
        default: break
        }
        let count = markCount, flashes = flashCount
        let outcome = warmUp(pid, isAutomatic: true)
        if case .waiting(let reason, let wait) = outcome {
            fetchWait = reason
            fetchesAgainAt = now + wait
        } else if flashCount == flashes {
            // A window came up, or somebody records.
            fetchesAgainAt = now + 15
        } else if newsReadAt < now {
            fruitless.append((driver.uptime, count))
        }
        look(.scan)
    }

    private func lookAtWindow(_ pid: pid_t) {
        if driver.uptime - windowReadAt > 10 { watchedSince = driver.uptime }
        windowReadAt = driver.uptime
        let shown = driver.shownWindows(pid)
        let was = isWindowShown
        isWindowShown = !shown.isEmpty
        if !isWindowShown { isLeftOpen = false }
        defer { isFirstLook = false }
        if isWindowShown, !was {
            // The pop-up takes no keyboard focus. The panel does as soon as it opens.
            isPopUp = driver.holdsKeyboard(pid) != true
            popUpFollowsNoRequest = cards?.isEmpty == true && page?.hasTalk == true && page?.cards.isEmpty == true
            popUpWords = nil
            popUpLabel = ([], 0)
            popUpParts = []
            shownAs = [:]
            olderRows = []
            if !isPopUp { userLooked() }
            popUpSince = isPopUp ? driver.date() : nil
            if isPopUp { arrivalPending = !isFirstLook }
            fastUntil = driver.uptime + 20
            scanWanted = true
        } else if isWindowShown, isPopUp, driver.holdsKeyboard(pid) == true {
            isPopUp = false
            arrivalPending = false
            userLooked()
        } else if !isWindowShown, was {
            if isPopUp {
                popUpClosedAt = driver.uptime
            } else {
                // The user may have switched it there after our last look.
                (isMuted, showsCallText, showsLiveText) = (nil, nil, nil)
                lacksDictation = false
            }
            isPopUp = false
            popUpSince = nil
            arrivalPending = false
            scanWanted = true
        }

        // Open where nobody can see it, it holds the keyboard. Measured once: 88 s.
        // Five seconds, so that an off-screen opening by somebody else can finish.
        if isWindowShown, shown.allSatisfy({ !$0.isOnDisplay }) {
            let since = offDisplaySince ?? driver.uptime
            offDisplaySince = since
            if driver.uptime - since > 5 {
                _ = driver.recover(pid, keepsDictation: dictationSince != nil)
                offDisplaySince = nil
            }
        } else {
            offDisplaySince = nil
        }
    }

    private func readAudio(_ pid: pid_t) {
        audioReadAt = driver.uptime
        audio = driver.audio(pid)
        dictationSince = audio.helperRecords ? (dictationSince ?? driver.date()) : nil
        // No answer from the status item does not end a call.
        let isInCall = label?.inCall ?? (callSince != nil && audio.chatGPTRecords)
        callSince = isInCall ? (callSince ?? driver.date()) : nil
        if callSince == nil {
            isMuted = nil
            showsCallText = nil
        }
        if dictationSince == nil { showsLiveText = nil }
    }

    private func scan(_ pid: pid_t, full: Bool) {
        scanWanted = false
        var isFull = full
        var (scan, isAgreed) = settled(driver.scan(pid, full: full), pid, full: full)
        // Something known is not there. It is gone, or the Dot has drawn it anew with ids far above.
        if !full, scan.isComplete, !knownIDs.isSubset(of: scan.elements.map(\.id)) {
            isFull = true
            (scan, isAgreed) = settled(driver.scan(pid, full: true), pid, full: true)
        }
        // One that was broken off is repeated with the next look.
        if isFull { fullyScannedAt = scan.isComplete ? driver.uptime : -.infinity }
        if scan.isComplete { knownIDs = Set(scan.elements.map(\.id)) }
        take(scan, pid, isAgreed: isAgreed)
    }

    /// A request can be drawn without the element with its text. The pop-up that came with
    /// it has the text. It belongs to this request for certain: before the pop-up no request was open, now
    /// there is one, it is the last of the transcript, right below the user's message, and the pop-up says
    /// one thing only. Never for an approval.
    private func takeTextFromPopUp(_ page: inout DotPage) {
        borrowed = borrowed.filter { text in page.cards.contains { $0.card.id == text.key } }
        let label = Set(page.popUp.map(\.raw)), now = driver.uptime
        if label != popUpLabel.raw { popUpLabel = (label, now) }
        for card in page.cards where cardSince[card.card.id] == nil { cardSince[card.card.id] = now }
        for index in page.cards.indices where page.cards[index].bareLines != nil {
            let card = page.cards[index]
            if isPopUp, card.isLast, let text = borrowed[card.card.id], !label.isEmpty, label != [text] { borrowed[card.card.id] = nil }
            if isPopUp, popUpFollowsNoRequest, borrowed.isEmpty, page.cards.count == 1, card.isLast, popUpParts.count <= 1,
                label.count == 1, let raw = label.first,
                cardSince[card.card.id]! - popUpLabel.at <= 1, !hasBorrowed.contains(card.card.id),
                card.hasRoom(for: DotPage.withoutMarks(raw))
            {
                borrowed[card.card.id] = raw
                hasBorrowed.insert(card.card.id)
            }
            if let raw = borrowed[card.card.id] { page.cards[index].takeText(DotPage.withoutMarks(raw)) }
        }
    }

    private func read(_ scan: DotScan, _ pid: pid_t) -> DotPage {
        DotPage(scan, pid: pid, popUpBefore: isPopUp ? popUpParts : [], withHistory: !hadTalk)
    }

    private func take(_ scan: DotScan, _ pid: pid_t, isAgreed: Bool = true) {
        scannedAt = driver.uptime
        fullTranscript = driver.showsFullTranscript()
        var page = read(scan, pid)
        guard isAgreed || !page.isComplete else {
            // In the middle of a redraw. Only the controls count, and what was read before stays in the store.
            self.page = page
            messages = nil
            cards = nil
            scanWanted = true
            fastUntil = max(fastUntil, driver.uptime + 3)
            return
        }
        if page.isComplete, page.hasTalk { hadTalk = true }
        if isPopUp, !page.popUp.isEmpty {
            popUpParts = page.popUp.reduce(into: []) { if $0.last != $1.raw || $1.row == nil { $0.append($1.raw) } }
        }
        if page.isComplete { takeTextFromPopUp(&page) }
        // The pop-up can have more text of a request than what is drawn so far.
        for label in page.undrawnLabels where !undrawn.contains(label) { undrawn = (undrawn + [label]).suffix(10) }
        if page.isComplete { undrawn.removeAll { page.shows(DotPage.words($0)) } }
        for index in page.cards.indices {
            let words = DotPage.words(page.cards[index].card.body)
            if undrawn.contains(where: { DotPage.hasMore($0, than: words) }) {
                page.cards[index].forbidAgreeing()
                page.cards[index].lacksText = !page.cards[index].isOld
            }
        }
        leaveOldRows(&page)
        findRows(&page)
        let words = page.popUp.isEmpty ? nil : page.popUpTexts.map(DotPage.letters).joined()
        if isPopUp, let words {
            if words != popUpWords, popUpWords != nil {
                popUpSince = driver.date()
                arrivalPending = true
            }
            popUpWords = words
            // The row has the text in the form in which it is seen later. It can come a moment after the pop-up.
            if !page.popUpOnly.isEmpty, let popUpSince, driver.date().timeIntervalSince(popUpSince) < 1.5 {
                page.popUp = []
                fastUntil = max(fastUntil, driver.uptime + 2)
                scanWanted = true
            }
        }
        // The mark of an answered request is missing for a moment while the Dot redraws.
        // It stands in the same group as its button, so it is proof: nobody may agree to that one again.
        pressedCards.formUnion(page.answeredCards.map(\.card.id).filter(triedCards.contains))
        page.cards.removeAll { pressedCards.contains($0.card.id) }
        for card in page.answeredCards { answeredCards[card.card.id] = .some(nil) }
        for index in page.cards.indices.reversed() {
            guard let missingSince = answeredCards[page.cards[index].card.id] else { continue }
            let now = driver.uptime
            if page.isComplete { answeredCards[page.cards[index].card.id] = .some(missingSince ?? now) }
            if let missingSince, now - missingSince > 5 {
                // Not for a moment. A request must not disappear for ever.
                page.cards[index].forbidAgreeing()
                page.cards[index].lacksText = false
            } else {
                fastUntil = max(fastUntil, now + 7)
                page.cards.remove(at: index)
            }
        }
        self.page = page
        guard page.isComplete else {
            // Unknown, not empty. What was read before stays in the store.
            messages = nil
            cards = nil
            fastUntil = max(fastUntil, driver.uptime + 1)
            return
        }

        if page.isWarm || page.isPaused { emptyWarmUps = 0 }
        // After a Resume the messages have to be loaded again.
        if page.isPaused { wasWarm = false } else if page.isWarm { wasWarm = true }
        if !page.cards.isEmpty, !page.cards.contains(where: \.lacksText) { textTries = 0 }
        let (observed, fresh, crossed) = authored(page) ?? ([], [], [])
        if lock?.sent != nil, let known = lock?.crossed, !crossed.isSubset(of: known) {
            lock?.crossed.formUnion(crossed)
        }
        // After such a message the unread mark is no sign of a reply while our own row is there to
        // be read: a reply would stand below it.
        let ownRow = sent.first { $0.id == lock?.sent }?.row
        let marksReply = lock?.crossed.isEmpty != false || !page.messageRows.contains { $0.id == ownRow }
        // The pop-up is a reply for certain, also with words that were seen before.
        let isInPopUp = isPopUp && !page.popUpTexts.isEmpty
        if isInPopUp, let popUpSince, let lock, popUpSince >= lock.since,
            !page.popUpTexts.allSatisfy({ lock.crossed.contains(DotPage.letters($0)) })
        {
            self.lock?.isAnswered = true
        }
        if !fresh.isEmpty { lock?.isAnswered = true }
        if isInPopUp || !fresh.isEmpty || !crossed.isEmpty { isReplyUnread = false }
        freshReply = lock?.sent != nil ? fresh.last.flatMap { $0 == observed.count - 1 ? DotPage.letters(observed[$0].text) : nil } : nil
        scannedLock = lock
        if let lock, !isWindowShown, lock.isAnswered || (marksReply && lock.sawNothingUnread && label?.unread == .some) {
            // Released by the unread mark alone: say that the reply was not read.
            isReplyUnread = !lock.isAnswered
            self.lock = nil
        }
        // The rows vanish some time after a reply. Then there is nothing to read, which is not "no messages".
        messages = observed.isEmpty || isReplyUnread ? nil : observed
        // While a choice is on its way the buttons are being redrawn.
        let open = page.cards.map(\.card) + page.handOffs
        cards = page.isWarm && !page.isTalkOut || !open.isEmpty ? (page.sendingLabels.isEmpty ? open : nil) : nil
        if !page.messageRows.isEmpty { mayHandOff = !page.handOffs.isEmpty }

        if page.control(DotControl.dictate) != nil { lacksDictation = false }
        if page.control(DotControl.unmute) != nil { isMuted = true } else if page.control(DotControl.mute) != nil { isMuted = false }
        if page.control(DotControl.hideTranscript) != nil {
            showsCallText = true
        } else if page.control(DotControl.showTranscript) != nil {
            showsCallText = false
        }
        if page.control(DotControl.hideLiveText) != nil {
            showsLiveText = true
        } else if page.control(DotControl.showLiveText) != nil {
            showsLiveText = false
        }

        if case .ready(let composer) = page.composer, composer.node.text.isEmpty { ownDraft = nil }
    }

    /// The Dot often says the same few words. While the row of a new reply is not drawn, an older row with
    /// these words above a message of the user is not it.
    private func leaveOldRows(_ page: inout DotPage) {
        guard isPopUp, let last = page.popUp.last, let id = last.row,
            let row = page.messageRows.first(where: { $0.id == id })
        else { return }
        if arrivalPending, !olderRows.contains(id) {
            let words = DotPage.letters(row.node.text)
            func isBelow(_ other: DotElement) -> Bool { (other.top ?? 0, other.id) > (row.top ?? 0, row.id) && other.row == row.row }
            let isAboveUser = page.messageRows.contains { other in
                isBelow(other) && (DotPage.author(of: other) == .user || sent.contains { $0.row == other.id })
            }
            // Something that crossed our message does stand above it.
            let isNews =
                lock?.crossed.contains(words) == true
                || (seenRows[id] == nil
                    && page.messageRows.filter { DotPage.letters($0.node.text) == words }.count > seen[words] ?? 0)
            if isAboveUser, !isNews { olderRows.insert(id) }
        }
        guard olderRows.contains(id) else { return }
        // All rows of this label were found together.
        let start = page.popUp.lastIndex { $0.raw != last.raw }.map { $0 + 1 } ?? 0
        page.popUp.replaceSubrange(start..., with: [.init(text: DotPage.withoutMarks(last.raw), row: nil, raw: last.raw)])
    }

    /// A reply whose row shows other letters than its raw Markdown is still one reply. Its row is the first
    /// new one of the Dot after it.
    private func findRows(_ page: inout DotPage) {
        guard page.isComplete else { return }
        // Later it is more likely another message.
        rowless.removeAll { driver.uptime - $0.at > 60 }
        for index in page.messageRows.indices {
            let row = page.messageRows[index]
            guard DotPage.author(of: row) == .agent, !olderRows.contains(row.id) else { continue }
            let words = DotPage.letters(row.node.text), isTaken = page.popUp.contains { $0.row == row.id }
            if seenRows[row.id] == nil,
                let place = rowless.firstIndex(where: {
                    DotPage.words($0.raw) == DotPage.words(row.node.text) || (!isTaken && DotPage.canShow(row.node.text, $0.raw))
                })
            {
                let known = rowless.remove(at: place)
                shownAs[known.raw] = words
                if known.text != row.node.text { reportedAs[words] = known.text }
                for reply in page.popUp.indices where page.popUp[reply].row == nil && page.popUp[reply].raw == known.raw {
                    page.popUp[reply].row = row.id
                }
            } else if seenRows[row.id] == nil, !isTaken, reportedAs[words] == nil,
                let reply = page.popUp.lastIndex(where: {
                    $0.row == nil && DotPage.canShow(row.node.text, $0.raw)
                })
            {
                page.popUp[reply].row = row.id
                shownAs[page.popUp[reply].raw] = words
            } else if !isTaken, let reply = page.popUp.lastIndex(where: { $0.row == nil && shownAs[$0.raw] == words }) {
                page.popUp[reply].row = row.id
            }
            if let text = reportedAs[words] { page.messageRows[index].node.text = text }
            for reply in page.popUp.indices where page.popUp[reply].row == row.id {
                page.popUp[reply].text = page.messageRows[index].node.text
            }
        }
    }

    /// The visible messages with their authors, the positions of those that can only be a reply to
    /// what we sent last (never seen before, and below our message if that is visible), and the
    /// letters of new ones above it.
    /// nil while two rows have the words of the message that waits for its reply, and nothing tells
    /// whether the other one is an old row drawn anew or a reply that repeats them.
    private func authored(_ page: DotPage) -> (messages: [ObservedMessage], fresh: [Int], crossed: Set<String>)? {
        let tops = page.messageRows.compactMap(\.top)
        let hasPlaces = tops.count == page.messageRows.count && Set(tops).count == tops.count
        let rows = hasPlaces ? page.messageRows.sorted { $0.top! < $1.top! } : page.messageRows
        let pending = lock.flatMap { $0.isAnswered ? nil : $0.sent }
        let authors = rows.map(DotPage.author(of:))

        // Each of our messages owns one row: the one it had, or else the last one with its words that
        // stands above our next message. While a message waits, its row is only a guess and is looked
        // for again every time, because the Dot may draw old rows first.
        var owner: [Int: Int] = [:]
        for index in sent.indices where sent[index].id != pending {
            if let row = rows.firstIndex(where: { $0.id == sent[index].row }) { owner[row] = index }
        }
        var isOpen = false
        var end = rows.count
        for index in sent.indices.reversed() {
            if let row = owner.first(where: { $0.value == index })?.key {
                end = min(end, row)
                continue
            }
            let words = DotPage.letters(sent[index].text)
            var free = rows.indices.filter {
                $0 < end && owner[$0] == nil && authors[$0] != .agent && !sent[index].olderRows.contains(rows[$0].id)
                    && DotPage.letters(rows[$0].node.text) == words
            }
            let isExact = free.contains { rows[$0].node.text == sent[index].text }
            if isExact { free.removeAll { rows[$0].node.text != sent[index].text } }
            // The pop-up repeats our words: the last row is the reply.
            if sent[index].id == pending, free.count > 1, authors[free.last!] == .unknown,
                page.popUpTexts.contains(where: { DotPage.letters($0) == words })
            {
                free.removeLast()
            }
            guard let row = free.last else { continue }
            sent[index].row = rows[row].id
            owner[row] = index
            end = row
            if sent[index].id == pending { isOpen = free.count > 1 }
        }

        // Our own text as we sent it, not as the Dot shows it: it is stored that way.
        var messages = rows.enumerated().map { index, row in
            owner[index].map { ObservedMessage(text: sent[$0].text, author: .user) }
                ?? ObservedMessage(text: row.node.text, author: authors[index])
        }
        let question = messages.lastIndex { $0.author == .user } ?? -1
        for reply in page.popUp {
            let own = rows.firstIndex { $0.id == reply.row }.flatMap { messages[$0].author != .user ? $0 : nil }
            if let index = own
                ?? messages.indices.last(where: { $0 > question && messages[$0].author != .user && messages[$0].text == reply.text })
            {
                messages[index].author = .agent
            } else {
                messages.append(ObservedMessage(text: reply.text, author: .agent))
            }
        }

        let asked = lock?.sent.flatMap { id in owner.first { sent[$0.value].id == id }?.key }
        let pendingWords = pending.flatMap { id in sent.first { $0.id == id } }.map { DotPage.letters($0.text) }
        var count: [String: Int] = [:]
        var fresh: [Int] = []
        for (index, message) in messages.enumerated() {
            let words = DotPage.letters(message.text)
            count[words, default: 0] += 1
            guard message.author != .user else { continue }
            // Only the pop-up can say that a reply repeats our words.
            guard count[words]! > seen[words] ?? 0,
                index >= rows.count || words != pendingWords || authors[index] == .agent
            else { continue }
            if index >= rows.count || index > asked ?? -1 { fresh.append(index) }
        }
        // One of the rows may belong to an older message of ours. That one has found it by now.
        // Nothing counts as seen then, because nothing of it is reported.
        if isOpen, fresh.isEmpty, page.popUpTexts.isEmpty, let pendingWords,
            rows.indices.contains(where: {
                owner[$0] == nil && authors[$0] == .unknown && DotPage.letters(rows[$0].node.text) == pendingWords
            })
        {
            return nil
        }

        // Above our last message there is what was read before we sent it, and history from before our
        // time. A new row below a known one is neither: it came while we were sending, or could not be
        // read earlier. A row that was drawn anew is known by its words, the lowest ones first.
        let last = owner.max { $0.value < $1.value }?.key ?? 0
        var below: [String: Int] = [:]
        var known = Set<Int>()
        for index in rows.indices.reversed() {
            let words = DotPage.letters(messages[index].text)
            below[words, default: 0] += 1
            let isOurs = owner[index].map { sent[$0].id != pending } ?? false
            if isOurs || seenRows[rows[index].id] == words || (words != pendingWords && below[words]! <= seen[words] ?? 0) {
                known.insert(index)
            }
        }
        func markSeen(_ from: Int, _ to: Int) {
            for row in rows[from..<to] { seenRows[row.id] = DotPage.letters(row.node.text) }
            seen.merge(Dictionary(messages[from..<to].map { (DotPage.letters($0.text), 1) }, uniquingKeysWith: +)) { max($0, $1) }
        }
        var new =
            known.min().map { start in
                rows.indices.filter { $0 > start && $0 < last && !known.contains($0) && owner[$0] == nil }
            } ?? []
        var first = last
        if let gap = new.first {
            // Known rows above show whoever stores this where the new ones belong. As few as are
            // enough for storing the new ones and nothing twice.
            let context = (max(known.min()!, gap - 3)..<gap).last { from in
                let found = TranscriptMerger.merge(trail: trail, visible: messages[from...].map(\.text), newArrival: false)
                    .newIndices.map { $0 + from }.filter { $0 <= last }
                return found == new || (pending == nil && found == new + [last])
            }
            // After a restart of the helper nothing counts as seen, but most of it is stored.
            if context == nil { new.removeAll { trail.contains(messages[$0].text) } }
            if let context {
                first = context
            } else if new.isEmpty {
                first = last
            } else if page.popUpTexts.isEmpty {
                // No place for them: report them alone, and the rest with the next look.
                markSeen(0, last)
                scanWanted = true
                fastUntil = max(fastUntil, driver.uptime + 1)
                return (new.map { messages[$0] }, [], Set(new.map { DotPage.letters(messages[$0].text) }))
            } else {
                // The pop-up first. They stay new until it is gone.
                for row in rows where !new.contains(where: { rows[$0].id == row.id }) { seenRows[row.id] = DotPage.letters(row.node.text) }
                for index in new { count[DotPage.letters(messages[index].text)]! -= 1 }
                seen.merge(count) { max($0, $1) }
                return (Array(messages[last...]), fresh.map { $0 - last }.filter { $0 >= 0 }, [])
            }
        }
        for row in rows { seenRows[row.id] = DotPage.letters(row.node.text) }
        seen.merge(count) { max($0, $1) }
        return (
            Array(messages[first...]), fresh.filter { $0 >= first }.map { $0 - first },
            Set(new.map { DotPage.letters(messages[$0].text) })
        )
    }

    /// Nothing goes into the history from a look at a transcript that is just being drawn: something new
    /// counts when two looks in a row agree on it.
    private func settled(_ first: DotScan, _ pid: pid_t, full: Bool) -> (scan: DotScan, isAgreed: Bool) {
        var scan = first
        for _ in 0..<6 {
            let page = read(scan, pid), signature = page.signature
            if !scan.isComplete { return (scan, false) }
            if signature == agreed { return (scan, true) }
            // An answer is on its way. That shows for half a second only.
            if !page.sendingLabels.isEmpty { return (scan, false) }
            driver.pause(0.25)
            let next = driver.scan(pid, full: full)
            if next.isComplete, read(next, pid).signature == signature {
                agreed = signature
                return (next, true)
            }
            scan = next
        }
        return (scan, false)
    }

    // MARK: - Reporting

    private func reportUnreadable(_ reason: UnreadableReason) {
        let now = driver.date()
        let functions = reason == .noPermission ? [] : DotFunctions.list(.init(helperRuns: pid != nil))
        yield(
            .unreadable(
                .dot, reason, at: now, nextReadingBy: now.addingTimeInterval(patience),
                capabilities: CapabilitySet([
                    .noticeActivity: .unavailable(.notNow), .readMessages: .unavailable(.notNow), .sendMessage: .unavailable(.notNow),
                    .answerCards: .unavailable(.notNow), .expandDetails: .unavailable(.noKnownWay),
                    .vendorFunctions: functions.isEmpty ? .unavailable(.notNow) : .available,
                ]), functions: functions))
    }

    /// The longest single action is a warm-up with five closing attempts, about 15 s.
    private var patience: TimeInterval { pace == .resting ? 90 : 30 }

    private func publish(hidesMark: Bool = false) {
        guard pid != nil else { return }
        let now = driver.date()
        let isBusy = callSince != nil || dictationSince != nil
        let isWarm = page?.isWarm == true

        var link = AgentLink.readable
        if page?.isComplete != true {
            guard label != nil else { return reportUnreadable(.timedOut) }
            link = .partial(.timedOut)
        } else if case .ambiguous? = page?.composer {
            link = .partial(.interfaceChanged(code: "composer.count"))
        } else if page?.isPaused == true {
            link = .unreadable(.paused)
        } else if !isWarm, !isBusy {
            link = .partial(.needsWarmUp)
        }

        var blockers: [Blocker] = []
        if isWindowShown { blockers.append(.vendorWindowOnScreen) }
        if hasForeignDraft { blockers.append(.foreignDraft) }

        var state = CapabilitySet([
            .noticeActivity: .limited(.noExplicitWaitingSignal), .expandDetails: .unavailable(.noKnownWay),
            .vendorFunctions: .available,
        ])
        let isReadable = isWarm && page?.isComplete == true
        state[.readMessages] = isReadable || messages != nil ? .limited(.shortLivedText) : .unavailable(.notNow)
        state[.answerCards] = isReadable || cards != nil ? .available : .unavailable(.notNow)
        state[.sendMessage] = isReadable && !isBusy ? .available : .unavailable(.notNow)

        let activity: AgentActivity
        if let callSince {
            activity = .inCall(since: callSince, muted: isMuted)
        } else if let dictationSince {
            activity = .dictating(since: dictationSince)
        } else if page?.isPaused == true {
            activity = .unknown
        } else if let lock, lock.isWorking, !lock.isAnswered {
            // Replies took 3 to 16 s.
            activity = now.timeIntervalSince(lock.since) > 120 ? .stuck(since: lock.since) : .working(since: lock.since)
        } else {
            activity = label == nil ? .unknown : .idle
        }

        let hasNews = page?.isComplete == true && messages != nil && isArrival()
        let hasRows = page?.messageRows.isEmpty == false
        let shownCards = mayHandOff && !hasRows && cards?.isEmpty == true ? nil : cards
        var reading = AgentReading(
            agent: .dot, capturedAt: now, nextReadingBy: now.addingTimeInterval(patience), link: link, capabilities: state,
            activity: activity, vendorUnread: hidesMark ? .none : hasMissedReply ? .some : label?.unread ?? .unknown,
            messages: messages.map { MessageWindow($0, newArrival: hasNews) }, cards: shownCards,
            sendGate: gate(link, isWarm: isWarm, isBusy: isBusy), blockers: blockers, functions: functions)
        reading.fetchWait = missing == nil || !opensByItself ? nil : fetchWait
        yield(reading)
        if hasNews {
            fastUntil = min(fastUntil, driver.uptime + 2)
            // A late subscriber gets the latest reading. It must not count the same arrival again.
            reading.messages?.newArrival = false
            yield(reading)
        }
    }

    /// Whether this reading is the first one that holds a reply. Notes down what gets reported.
    private func isArrival() -> Bool {
        let now = driver.uptime
        let popUp = isPopUp ? page?.popUpTexts.last.map(DotPage.letters) : nil
        var isNew = false
        if let words = popUp ?? freshReply, popUp == nil || arrivalPending {
            if let last = reported[words] {
                // The same words again: another reply only if something happened in between.
                // 10 s, because the row can be readable a moment before the pop-up and the unread mark.
                isNew = last.turn < turn || last.at + 10 < quietAt
            } else {
                isNew = true
            }
        }
        if popUp != nil { arrivalPending = false }
        if let words = popUp, isNew || reported[words]?.turn == turn { reported[words] = (turn, now) }
        if let words = freshReply, isNew { reported[words] = (turn, now) }
        freshReply = nil
        let visible = messages ?? []
        // Words that were there before, now in a new row of the Dot below our question. If this reading did
        // not count, the pop-up would not either: the reply is noted down as reported by then.
        // The same after an answer to a card, which has no row of its own.
        if !isNew, let lock = scannedLock ?? lock, visible.count > 1, let last = visible.last, last.author == .agent, !trail.isEmpty,
            lock.sent == nil
                || visible.dropLast().last(where: { $0.author == .user })?.text == sent.first(where: { $0.id == lock.sent })?.text,
            TranscriptMerger.merge(trail: trail, visible: visible.map(\.text), newArrival: false).newIndices.last == visible.count - 1
        {
            isNew = true
        }
        scannedLock = nil
        let merged = TranscriptMerger.merge(trail: trail, visible: visible.map(\.text), newArrival: isNew)
        trail = Array(merged.trail.suffix(200))
        let news = merged.newIndices.filter { visible[$0].author != .user }
        if isNew || !news.isEmpty { newsReadAt = now }
        // More than what has just arrived: the reply that we could not read is there after all.
        if news.count > (isNew ? 1 : 0) { hasMissedReply = false }
        endsWithNews = visible.last?.author == .agent && merged.newIndices.last == visible.count - 1
        if popUp != nil {
            for reply in page?.popUp ?? [] where reply.row == nil && !rowless.contains(where: { $0.raw == reply.raw }) {
                rowless.append((reply.raw, reply.text, now))
            }
        }
        for (index, message) in visible.enumerated() where message.author != .user {
            let words = DotPage.letters(message.text)
            if reported[words] == nil || merged.newIndices.contains(index) { reported[words] = (turn, now) }
        }
        return isNew
    }

    private func gate(_ link: AgentLink, isWarm: Bool, isBusy: Bool) -> SendGate {
        if isBusy { return .unavailable }
        switch link {
        case .partial(.needsWarmUp): return .locked(.needsWarmUp)
        case .readable: break
        default: return .unavailable
        }
        // During its own pop-up a message waits instead of coming back to the user. It is over after 16 s.
        if isPopUp { return .locked(.awaitingReply(since: lock?.since ?? popUpSince ?? driver.date())) }
        if isWindowShown { return .locked(.blocked(.vendorWindowOnScreen)) }
        if hasForeignDraft { return .locked(.blocked(.foreignDraft)) }
        if let lock { return .locked(.awaitingReply(since: lock.since)) }
        return needsCardText ? .locked(.needsWarmUp) : .open
    }

    /// A request without its text cannot be approved. The panel has to be opened once, like for a warm-up.
    private var needsCardText: Bool {
        page?.isWarm == true && textTries < 2 && lacksCardText
    }
    private var lacksCardText: Bool { page?.cards.contains(where: \.lacksText) == true }

    /// Whether the last message in this scan is one of the Dot that we have not reported yet. Right after
    /// a start of the helper nobody can tell old rows from new ones: then wait as long as allowed.
    private func bringsNews(_ scan: DotScan) -> Bool {
        guard let pid else { return false }
        let page = read(scan, pid)
        let rows = page.messageRows.sorted { ($0.top ?? 0, $0.id) < ($1.top ?? 0, $1.id) }
        guard let last = rows.last, DotPage.author(of: last) == .agent else { return false }
        // This helper has long loaded its messages, and draws them at once.
        guard !trail.isEmpty else { return wasWarm }
        return TranscriptMerger.merge(trail: trail, visible: rows.map(\.node.text), newArrival: false).newIndices.last == rows.count - 1
    }

    private var hasForeignDraft: Bool {
        guard case .ready(let composer)? = page?.composer else { return false }
        return !composer.node.text.isEmpty && composer.node.text != ownDraft
    }

    private var functions: [VendorFunction] {
        DotFunctions.list(
            .init(
                helperRuns: true, isPaused: page?.isPaused == true, isWarm: page?.isWarm == true,
                hasCallButton: page?.callButton != nil, hasDictateButton: page?.control(DotControl.dictate) != nil,
                lacksDictation: lacksDictation, inCall: callSince != nil, dictates: dictationSince != nil,
                isMuted: isMuted, showsCallText: showsCallText, showsLiveText: showsLiveText,
                hasTip: page?.control(DotControl.dismissTip) != nil, showsFullTranscript: fullTranscript))
    }

    /// Only changes, and a sign of life in between.
    private func yield(_ reading: AgentReading) {
        if let published, driver.uptime - published.at < (pace == .resting ? 25 : 10) {
            var same = reading
            same.capturedAt = published.reading.capturedAt
            same.nextReadingBy = published.reading.nextReadingBy
            if same == published.reading { return }
        }
        published = (reading, driver.uptime)
        hub.publish(reading)
    }

    // MARK: - Sending

    public func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        let outcome = transmit(message.text, permission)
        look(.scan)
        return outcome
    }

    /// The pop-up takes half a second to close and can be there again for a moment. A message that waited
    /// for its end must not fail because of that. Not if it brings another reply: that may be a question.
    private func waitForPopUpToClose() -> Bool {
        let end = driver.uptime + 2.5
        while isWindowShown, isPopUp, !arrivalPending, driver.uptime < end {
            driver.pause(0.1)
            look()
        }
        return !isWindowShown
    }

    private func transmit(_ text: String, _ permission: SideEffectPermission) -> SendOutcome {
        look(.scan)
        if isWindowShown, waitForPopUpToClose() { look(.scan) }
        guard let pid else { return .notSent(AgentFailure(.notRunning)) }
        if let failure = obstacle() { return .notSent(failure) }
        var mayFlash = false
        if case .briefFlash(let gesture) = permission { mayFlash = gesture.isFresh(at: driver.date()) }

        guard page?.isPaused != true else { return .notSent(AgentFailure(.controlDisabled, detail: "dot paused")) }
        if page?.isWarm != true || lock != nil, mayFlash {
            if case .failed(let failure) = warmUp(pid) { return .notSent(failure) }
            mayFlash = false
            if let failure = obstacle() { return .notSent(failure) }
        }
        var hasWaited = false
        while true {
            switch place(text, pid) {
            case .failure(let failure):
                if failure.code == .vendorWindowOnScreen, !hasWaited {
                    hasWaited = true
                    look(.scan)
                    if waitForPopUpToClose() {
                        look(.scan)
                        if obstacle() == nil, lock == nil { continue }
                    }
                }
                guard failure.code == .controlDisabled else { return .notSent(failure) }
                // Still waiting for a reply, perhaps to a message sent before we were started.
                if lock == nil { lock = Lock(since: driver.date(), sent: nil, isWorking: false) }
                guard mayFlash else { return .notSent(failure) }
                mayFlash = false
                if case .failed(let failure) = warmUp(pid) { return .notSent(failure) }
                if let failure = obstacle() { return .notSent(failure) }
            case .success(let (composer, button)):
                return pressSend(text, composer, button, pid)
            }
        }
    }

    /// Why nothing may be written or pressed now.
    private func obstacle(exceptPopUp: Bool = false) -> AgentFailure? {
        guard page?.isComplete == true else { return AgentFailure(.cannotRead) }
        if isWindowShown, !(exceptPopUp && isPopUp) { return AgentFailure(.vendorWindowOnScreen) }
        if callSince != nil || dictationSince != nil { return AgentFailure(.audioInUse) }
        return nil
    }

    /// Writes the text and waits for Send. Presses nothing, and leaves nothing behind if it fails.
    private func place(_ text: String, _ pid: pid_t) -> Result<(DotElement, DotElement), AgentFailure> {
        guard let page, page.isWarm, case .ready(let composer) = page.composer else { return .failure(AgentFailure(.needsWarmUp)) }
        guard let present = driver.text(of: composer) else { return .failure(AgentFailure(.cannotRead)) }
        guard present.isEmpty || present == ownDraft else { return .failure(AgentFailure(.foreignDraft)) }

        ownDraft = text
        let code = driver.write(text, to: composer)
        guard waitUntil(1.5, step: 0.01, { driver.text(of: composer) == text }) else {
            clear(composer)
            return .failure(AgentFailure(.textRejected, detail: code.text))
        }
        // The buttons may have been redrawn, so look for Send again until it can be pressed.
        var button = page.send
        let isReady = waitUntil(1.2, step: 0.02) {
            if let button, driver.isEnabled(button) == true { return true }
            button = DotPage(driver.scan(pid, full: false), pid: pid).send
            return button.map { driver.isEnabled($0) == true } ?? false
        }
        guard isReady, let button else {
            clear(composer)
            return .failure(AgentFailure(.controlDisabled))
        }
        // Last check before the only press.
        guard driver.shownWindows(pid).isEmpty else {
            clear(composer)
            return .failure(AgentFailure(.vendorWindowOnScreen))
        }
        guard driver.text(of: composer) == text else { return .failure(AgentFailure(.foreignDraft)) }
        return .success((composer, button))
    }

    private func pressSend(_ text: String, _ composer: DotElement, _ button: DotElement, _ pid: pid_t) -> SendOutcome {
        let olderRows = Set(page?.messageRows.map(\.id) ?? [])
        let code = driver.press(button)
        func isSent() -> SendOutcome {
            ownDraft = nil
            let mine = Sent(text: text, olderRows: olderRows)
            sent = Array((sent + [mine]).suffix(50))
            trail.append(text)
            began(sent: mine.id)
            fastUntil = driver.uptime + 20
            scanWanted = true
            return .sent
        }
        func uncertain(_ reason: String) -> SendOutcome { .uncertain(AgentFailure(.timedOut, detail: "\(code.text) \(reason)")) }

        // The return code says nothing. The input says it: empty again, and Send disabled.
        if waitUntil(
            1.2, step: 0.01,
            {
                driver.text(of: composer) == "" && driver.isEnabled(button) == false && driver.isAlive(pid)
            })
        {
            return isSent()
        }

        guard driver.isAlive(pid) else { return uncertain("helper gone") }
        var input = composer
        var left = driver.text(of: composer)
        if left == nil || left == "" {
            // The input row was redrawn. Look at the new one.
            let page = DotPage(driver.scan(pid, full: true), pid: pid)
            guard page.isComplete, case .ready(let fresh) = page.composer else { return uncertain("input unreadable") }
            input = fresh
            left = driver.text(of: fresh)
            if left == "" {
                return page.send.map { driver.isEnabled($0) == false } == true && driver.isAlive(pid)
                    ? isSent() : uncertain("send still enabled")
            }
        }
        guard left == text else { return uncertain("input changed") }
        // The text is still there: nothing went out. Take it back.
        clear(input)
        guard driver.text(of: input) == "" else { return uncertain("not cleared") }
        return .notSent(AgentFailure(.vendorError, detail: code.text))
    }

    /// The Dot starts to work on something of ours.
    private func began(sent id: UUID?, isAnswered: Bool = false) {
        lock = Lock(since: driver.date(), sent: id, isWorking: true, isAnswered: isAnswered)
        isReplyUnread = false
        rowless = []
        hadTalk = true
        turn += 1
    }

    /// Only for text that we have just written ourselves.
    private func clear(_ composer: DotElement) {
        driver.write("", to: composer)
        if waitUntil(0.5, step: 0.02, { driver.text(of: composer) == "" }) { ownDraft = nil }
    }

    private func waitUntil(_ limit: TimeInterval, step: TimeInterval, _ isTrue: () -> Bool) -> Bool {
        let end = driver.uptime + limit
        while true {
            if isTrue() { return true }
            guard driver.uptime < end else { return false }
            driver.pause(step)
        }
    }

    // MARK: - Cards

    /// The Dot shows everything in the message text.
    public func expandDetails(cardID: String) async -> ActionOutcome { .notDone(AgentFailure(.notSupported)) }

    public func answer(_ answer: CardAnswer) async -> ActionOutcome {
        let outcome = pressOption(answer)
        look(.scan)
        return outcome
    }

    private func pressOption(_ answer: CardAnswer) -> ActionOutcome {
        look(.scan)
        // A new pop-up is still being drawn. The press must not fail because of that.
        if cards == nil, page?.isComplete == true {
            _ = waitUntil(1.5, step: 0.1) {
                look(.scan)
                return cards != nil
            }
        }
        guard let pid else { return .notDone(AgentFailure(.notRunning)) }
        if let failure = obstacle(exceptPopUp: true) { return .notDone(failure) }
        guard let page, page.sendingLabels.isEmpty else { return .notDone(AgentFailure(.busy)) }
        // In the middle of a redraw they were not compared with the pop-up, which can say more than the card.
        guard cards != nil else { return .notDone(AgentFailure(.cannotRead)) }

        let current = page.cards.first { $0.card.id == answer.cardID }
        if let refusal = CardGuard.refusal(answer, current: current?.card, now: driver.date()) { return .notDone(refusal) }
        guard let buttons = current?.buttons, let button = buttons[answer.optionID] else { return .notDone(AgentFailure(.controlNotFound)) }
        guard driver.isEnabled(button) == true, driver.canPress(button) else { return .notDone(AgentFailure(.controlDisabled)) }
        // Every request comes with a pop-up of 16 s. The button works meanwhile, and the keyboard stays where
        // it is. In the open panel the user may be about to press it.
        guard driver.shownWindows(pid).isEmpty || driver.holdsKeyboard(pid) == false else {
            return .notDone(AgentFailure(.vendorWindowOnScreen))
        }

        // A reply stands below the card. Anything else may be an old row that was drawn anew.
        let seenBefore = seen
        func isReply(_ row: DotElement) -> Bool {
            guard seenBefore[DotPage.letters(row.node.text)] == nil else { return false }
            return buttons.values.allSatisfy { DotPage.isBelow(row, $0) ?? (row.id > $0.id) }
        }
        let code = driver.press(button)
        if code.wasNeverPressed { return .notDone(AgentFailure(.controlNotFound, detail: code.text)) }

        triedCards.insert(answer.cardID)

        // "…, Sending" shows after about 0.5 s for about 0.5 s. A reply took 5 to 6 s.
        let label = button.node.label
        let start = driver.uptime
        fastUntil = start + 20
        var isTaken = false, isAnswered = false
        // Only the Dot's own signs prove the press. A message below the card can be about something else.
        while !isTaken, driver.uptime - start < 12, driver.isAlive(pid) {
            driver.pause(driver.uptime - start < 3 ? 0.05 : 0.4)
            lookAtWindow(pid)
            scan(pid, full: false)
            publish()
            guard let now = self.page else { break }
            isTaken =
                now.sendingLabels.contains(label)
                || now.answeredCards.contains { $0.card.id == answer.cardID && $0.answers.contains(label) }
            if now.isComplete, now.messageRows.contains(where: isReply) { isAnswered = true }
        }
        if isTaken { pressedCards.insert(answer.cardID) }
        guard isTaken else { return .uncertain(AgentFailure(.timedOut, detail: code.text)) }
        began(sent: nil, isAnswered: isAnswered)
        scanWanted = true
        return .done
    }

    // MARK: - Warm-up

    public func prepare(_ cause: PrepareCause) async -> PrepareOutcome {
        look(.scan)
        guard let pid else { return .failed(AgentFailure(.notRunning)) }
        guard page?.isComplete == true else { return .deferred(retryAfter: 15) }
        guard page?.isPaused != true else { return .failed(AgentFailure(.controlDisabled, detail: "dot paused")) }
        let isCold = page?.isWarm != true || needsCardText

        if case .user(let gesture) = cause {
            guard gesture.isFresh(at: driver.date()) else { return .failed(AgentFailure(.gestureExpired)) }
            guard isCold || lock != nil else { return .notNeeded }
            if let failure = obstacle() { return .failed(failure) }
        } else {
            guard isCold else { return .notNeeded }
            // Not again and again. The user can still ask for it, or open the panel.
            guard emptyWarmUps < 2 else { return .failed(Self.notDrawn) }
            if let wait = reasonToWait(pid) { return wait }
        }
        let outcome = warmUp(pid, isAutomatic: cause == .automatic)
        look(.scan)
        return outcome
    }

    private static let notDrawn = AgentFailure(.timedOut, detail: "no input in the panel")

    /// Every automatic opening waits for this. nil = nobody is disturbed now.
    private func reasonToWait(_ pid: pid_t) -> PrepareOutcome? {
        // Comes first: the user is told, and it can last for hours.
        if driver.isFullScreen() { return Self.inFullScreen }
        if pace == .resting { return .deferred(retryAfter: 60) }
        if pace == .watching || isWindowShown || callSince != nil || dictationSince != nil { return .deferred(retryAfter: 15) }
        if driver.audio(pid).anyoneRecords { return .deferred(retryAfter: 30) }
        let idle = driver.idleSeconds()
        if idle < DotFlash.quietTime { return Self.untilQuiet(idle) }
        // The mark comes some seconds after the helper, and the messages with it.
        return isLoading ? .deferred(retryAfter: max(1, Self.loadingTime - helperAge)) : nil
    }
    private static let inFullScreen = PrepareOutcome.waiting(.fullScreen, retryAfter: 15)
    private static func untilQuiet(_ idle: TimeInterval) -> PrepareOutcome { .deferred(retryAfter: max(1, DotFlash.quietTime - idle)) }

    /// Right after a start "Dot" does not mean that nothing is unread: the mark came 1.7 s later.
    private static let loadingTime: TimeInterval = 10
    private var isLoading: Bool { !wasWarm && label?.unread != .some && helperAge < Self.loadingTime }
    /// We may have been started long after the helper.
    private var helperAge: TimeInterval { max(driver.uptime - startedAt, pid.flatMap(driver.age) ?? 0) }

    private func warmUp(_ pid: pid_t, isAutomatic: Bool = false) -> PrepareOutcome {
        guard driver.shownWindows(pid).isEmpty else { return .failed(AgentFailure(.vendorWindowOnScreen)) }
        // The panel takes the keyboard, and dictated text would land in it.
        guard !driver.audio(pid).anyoneRecords else { return .failed(AgentFailure(.audioInUse)) }
        var visible: TimeInterval = 0, keyboard: TimeInterval = 0
        while true {
            let isCold = page?.isWarm != true
            let plan = DotFlash(offScreen: !(isCold && needsDisplay), button: nil, needsContent: isCold, endsWithUser: isAutomatic)
            // It may have begun since then, or during the opening before this one.
            guard !isAutomatic || !driver.isFullScreen() else { return Self.inFullScreen }
            let openedAt = driver.uptime
            let result = flash(pid, plan)
            guard !result.isHeldBack else { return Self.inFullScreen }
            // Nothing was shown, so it does not count as cut short.
            guard !result.isUserBack else { return Self.untilQuiet(driver.idleSeconds()) }
            visible += result.visibleSeconds
            keyboard += result.keyboardSeconds
            guard result.opened else { return .failed(AgentFailure(.timedOut, detail: "panel did not open")) }
            afterFlash(pid)
            guard result.closed || driver.recover(pid) else {
                return .failed(AgentFailure(.vendorWindowOnScreen, detail: "panel did not close"))
            }
            guard page?.isPaused != true else { return .failed(AgentFailure(.controlDisabled, detail: "dot paused")) }
            guard page?.isComplete == true else { return .failed(AgentFailure(.cannotRead)) }
            if page?.isWarm == true { break }
            let isUserBack = driver.idleSeconds() < driver.uptime - openedAt
            // Cut short by the user. That says nothing about the Dot.
            if isAutomatic, isUserBack {
                cutShort += 1
                return .deferred(retryAfter: 30 * pow(2, Double(min(cutShort, 6))))
            }
            guard plan.offScreen, !needsDisplay, driver.shownWindows(pid).isEmpty, !driver.audio(pid).anyoneRecords else {
                emptyWarmUps += 1
                return .failed(Self.notDrawn)
            }
            needsDisplay = true
            // Keys would go into the panel. The next click opens it on the screen.
            guard !isUserBack else { return .failed(Self.notDrawn) }
        }
        lock = nil
        // Keys typed during the flash land in the Dot's input. They are the user's: report, never delete.
        if hasForeignDraft { return .failed(AgentFailure(.foreignDraft)) }
        return .ready(PrepareReport(visibleSeconds: visible, keyboardFocusSeconds: keyboard))
    }

    /// Opening the panel marks everything as read in the Dot. So the unread reply is read while the panel
    /// is open: its row exists then, and is gone once the panel is closed.
    private func flash(_ pid: pid_t, _ plan: DotFlash) -> DotFlashResult {
        var plan = plan
        // The mark stays on after we have read the reply in its pop-up. 10 s: see `isArrival`.
        // But only if no other pop-up can have come and gone since then.
        let isKnown =
            newsReadAt >= watchedSince && newsReadAt + 10 >= quietAt && driver.uptime - windowReadAt <= 10
            && missing.map { newsReadAt >= $0.readFrom } ?? true
        let isCardOpen = needsCardText, isWarmUp = plan.button == nil
        // The messages of this helper may still have to be loaded.
        let isFirst = plan.needsContent && !wasWarm, wasLoading = isLoading, isMissed = hasMissedReply
        // The label just before the opening counts: ours is up to 2 s old, and a reply may have arrived since.
        func mark(_ text: String?) -> VendorUnread {
            if isWarmUp, isMissed, !isKnown { return .some }
            var unread = text.flatMap(DotLabel.init)?.unread ?? .unknown
            // "Dot, voice call" says nothing about messages, and a button is no reason to look for them.
            if !isWarmUp, unread != .some { return .none }
            // No answer does not take a mark away that was there.
            if unread == .unknown, lastMark == .some, !isMarkSeen { unread = .some }
            if unread == .none { return wasLoading ? .unknown : .none }
            return isKnown ? .none : unread
        }
        plan.messageLimit = isFirst || missing != nil ? 6 : 3
        plan.isEnough = { [self] scan, label in
            let isUnread = mark(label) != .none
            guard let scan else { return !isFirst && !isCardOpen && !isUnread }
            return (!isUnread || bringsNews(scan)) && (!isCardOpen || !DotPage(scan, pid: pid).cards.contains(where: \.lacksText))
        }
        let result = driver.flash(pid, plan)
        if result.wasTried { flashCount += 1 }
        if result.opened, isCardOpen { textTries += 1 }
        // Read or not: there is no second opening for it.
        if result.opened {
            // During a call the label does not say what this opening takes away.
            if !isWarmUp, let missing, newsReadAt < missing.readFrom { hasMissedReply = true }
            missing = nil
        }
        let unread = mark(result.label)
        guard result.opened, unread != .none || result.messages != nil else {
            if result.opened, isKnown { hasMissedReply = false }
            return result
        }

        var isRead = false
        if let scan = result.messages {
            isWindowShown = !driver.shownWindows(pid).isEmpty
            take(scan, pid)
            // The buttons are gone with the panel, so nothing here can be pressed.
            cards = nil
            if messages != nil {
                endsWithNews = false
                publish()
                // Old rows are drawn first, so only a new message is the unread one.
                isRead = endsWithNews || unread == .unknown
            }
        }
        if isRead {
            hasMissedReply = false
        } else if unread != .none {
            // First the mark as it is now, then ours: whoever shows it notices the change.
            label = driver.label(pid).flatMap(DotLabel.init)
            publish()
            hasMissedReply = true
        }
        return result
    }

    /// Our own opening is no arrival.
    private func afterFlash(_ pid: pid_t) {
        isWindowShown = !driver.shownWindows(pid).isEmpty
        isPopUp = isWindowShown && driver.holdsKeyboard(pid) == false
        popUpSince = isPopUp ? driver.date() : nil
        arrivalPending = isPopUp
        label = driver.label(pid).flatMap(DotLabel.init)
        labelReadAt = driver.uptime
        readAudio(pid)
        scan(pid, full: true)
    }

    // MARK: - Functions

    public func perform(_ request: FunctionRequest) async -> ActionOutcome {
        guard request.gesture.isFresh(at: driver.date()) else { return .notDone(AgentFailure(.gestureExpired)) }
        let outcome = run(request)
        look(.scan)
        return outcome
    }

    private func run(_ request: FunctionRequest) -> ActionOutcome {
        func opened(_ url: URL) -> ActionOutcome { driver.open(url) ? .done : .notDone(AgentFailure(.vendorError)) }
        switch request.id {
        case .openVendor:
            guard driver.open(DotFunctions.dotsPage) else { return .notDone(AgentFailure(.vendorError)) }
            // The user goes to read it there.
            hasMissedReply = false
            return .done
        case .restoreVendorIcon: return opened(DotFunctions.dotsPage)
        case .shortcutSettings: return opened(DotFunctions.shortcutPage)
        case .removeVendorIcon:
            return request.confirmedTwice ? opened(DotFunctions.dotsPage) : .notDone(AgentFailure(.needsSecondClick))
        case .appearance:
            guard let value = request.value, ["compact", "expanded"].contains(value) else { return .notDone(AgentFailure(.notSupported)) }
            guard driver.setShowsFullTranscript(value == "expanded") else { return .notDone(AgentFailure(.vendorError)) }
            fullTranscript = driver.showsFullTranscript()
            return fullTranscript == (value == "expanded") ? .done : .uncertain(AgentFailure(.vendorError))
        default: break
        }

        look(.scan)
        guard let pid else { return .notDone(AgentFailure(.notRunning)) }
        // These work in an open panel too, whoever opened it.
        let isLive = callSince != nil || dictationSince != nil
        guard !isWindowShown || isLive && Self.liveFunctions.contains(request.id) else {
            return .notDone(AgentFailure(.vendorWindowOnScreen))
        }
        guard page?.isPaused != true else { return .notDone(AgentFailure(.controlDisabled, detail: "dot paused")) }
        switch request.id {
        case .startCall:
            fetch({ $0.callButton }, pid)
            // That can take 14 s. Nobody expects the microphone to go on so late.
            guard request.gesture.isFresh(at: driver.date()) else { return .notDone(AgentFailure(.gestureExpired)) }
            return begin(page?.callButton, pid) { driver.audio(pid).chatGPTRecords || driver.label(pid) == "Dot, voice call" }
        case .startVendorDictation:
            if fetch({ $0.control(DotControl.dictate) }, pid) { lacksDictation = true }
            guard request.gesture.isFresh(at: driver.date()) else { return .notDone(AgentFailure(.gestureExpired)) }
            return begin(page?.control(DotControl.dictate), pid) { driver.audio(pid).helperRecords }
        case .endCall:
            guard callSince != nil else { return .notDone(AgentFailure(.controlNotFound)) }
            return pressInPanel(DotControl.endCall, pid) { [driver] in !driver.audio(pid).chatGPTRecords }
        case .stopVendorDictation:
            guard dictationSince != nil else { return .notDone(AgentFailure(.controlNotFound)) }
            return pressInPanel(stopLabel(request), pid) { [driver] in !driver.audio(pid).helperRecords }
        case .toggleMute:
            return toggle(request, isOn: isMuted, on: DotControl.mute, off: DotControl.unmute, pid) { self.isMuted = $0 }
        case .toggleCallTranscript:
            return toggle(request, isOn: showsCallText, on: DotControl.showTranscript, off: DotControl.hideTranscript, pid) {
                self.showsCallText = $0
            }
        case .toggleLiveTranscription:
            return toggle(request, isOn: showsLiveText, on: DotControl.showLiveText, off: DotControl.hideLiveText, pid) {
                self.showsLiveText = $0
            }
        case .dismissShortcutTip:
            guard page?.control(DotControl.dismissTip) != nil else { return .notDone(AgentFailure(.controlNotFound)) }
            let outcome = pressInPanel(DotControl.dismissTip, pid) { true }
            if case .notDone = outcome { return outcome }
            guard page?.isComplete == true else { return .uncertain(AgentFailure(.cannotRead)) }
            return page?.control(DotControl.dismissTip) == nil ? .done : .uncertain(AgentFailure(.timedOut))
        case .attachFile:
            // The user picks the file, so the panel stays open and visible.
            let result = driver.flash(
                pid, DotFlash(offScreen: false, button: DotControl.attach, keepsDictation: dictationSince != nil, staysOpen: true))
            if result.opened { hasMissedReply = false }
            guard result.press != nil else { return .notDone(AgentFailure(result.opened ? .controlNotFound : .timedOut)) }
            return .done
        default: return .notDone(AgentFailure(.notSupported))
        }
    }

    /// What there is only during a call or a dictation.
    private static let liveFunctions: Set<VendorFunctionID> = [
        .endCall, .toggleMute, .toggleCallTranscript, .stopVendorDictation, .toggleLiveTranscription,
    ]

    /// "cancel" throws the dictated text away. Without it the text stays in the Dot's own input.
    private func stopLabel(_ request: FunctionRequest) -> String {
        request.value == "cancel" ? DotControl.cancelDictation : DotControl.stopDictation
    }

    /// "Call" and "Dictate" can be missing in a panel that is otherwise there, the latter after every dictation. The next
    /// opening brings them. True if it did not, although it could be read.
    @discardableResult private func fetch(_ button: (DotPage) -> DotElement?, _ pid: pid_t) -> Bool {
        func isMissing() -> Bool { page.map { $0.isComplete && $0.isWarm && button($0) == nil } ?? false }
        guard isMissing(), callSince == nil, dictationSince == nil else { return false }
        // While the Dot draws, it is gone for up to 0.3 s.
        let isThere = waitUntil(0.6, step: 0.1) {
            look(.scan)
            return page.flatMap(button) != nil
        }
        guard !isThere, isMissing(), driver.shownWindows(pid).isEmpty, !driver.audio(pid).anyoneRecords else { return false }
        let result = flash(pid, DotFlash(offScreen: true, button: nil, needsContent: true))
        if !result.closed { _ = driver.recover(pid) }
        afterFlash(pid)
        return result.opened && isMissing()
    }

    /// Starts a call or a dictation with the panel closed.
    private func begin(_ button: DotElement?, _ pid: pid_t, _ isLive: () -> Bool) -> ActionOutcome {
        guard page?.isComplete == true else { return .notDone(AgentFailure(.cannotRead)) }
        guard callSince == nil, !driver.audio(pid).anyoneRecords else { return .notDone(AgentFailure(.audioInUse)) }
        guard page?.isWarm == true else { return .notDone(AgentFailure(.needsWarmUp)) }
        guard let button else { return .notDone(AgentFailure(.controlNotFound)) }
        guard !isWindowShown else { return .notDone(AgentFailure(.vendorWindowOnScreen)) }
        guard driver.isEnabled(button) == true else { return .notDone(AgentFailure(.controlDisabled)) }
        let code = driver.press(button)
        if code.wasNeverPressed { return .notDone(AgentFailure(.controlNotFound, detail: code.text)) }
        return waitUntil(4, step: 0.05, isLive) ? .done : .uncertain(AgentFailure(.timedOut, detail: code.text))
    }

    /// These controls exist only while the panel is open. It opens outside the displays.
    private func pressInPanel(_ label: String, _ pid: pid_t, proof: String? = nil, _ hasEffect: @escaping () -> Bool) -> ActionOutcome {
        // During a call or a dictation of the Dot itself it is the Dot that records.
        if callSince == nil, dictationSince == nil, driver.audio(pid).anyoneRecords { return .notDone(AgentFailure(.audioInUse)) }
        // After "Stop" it still writes down what was said, so only "Cancel" may be followed by Escape.
        let keepsDictation = dictationSince != nil && label != DotControl.cancelDictation
        let plan = DotFlash(
            offScreen: true, button: label, keepsDictation: keepsDictation, hasEffect: hasEffect, effectLimit: 2, proof: proof)
        let wasShown = isWindowShown, result = wasShown ? driver.pressInOpenPanel(pid, plan) : flash(pid, plan)
        // A pop-up has no such button.
        if wasShown, result.press == nil, !result.isProven { return .notDone(AgentFailure(.vendorWindowOnScreen)) }
        // An open panel stays, unless it is ours and the dictation for which it was left open is over.
        let staysOpen = wasShown && !(isLeftOpen && dictationSince != nil && !driver.audio(pid).helperRecords)
        let isClosed = result.closed || staysOpen || driver.recover(pid, keepsDictation: keepsDictation)
        if !isClosed { isLeftOpen = true }
        afterFlash(pid)
        if keepsDictation, result.isProven || result.press?.wasNeverPressed == false {
            // It was only a switch, but the Dot does not listen any more.
            if label != DotControl.stopDictation, dictationSince == nil {
                return .uncertain(AgentFailure(.vendorError, detail: "dictation ended"))
            }
            if !isClosed, result.isProven || hasEffect() {
                return .uncertain(AgentFailure(.vendorWindowOnScreen, detail: "panel left open"))
            }
        }
        if result.isProven { return .done }
        guard let code = result.press else { return .notDone(AgentFailure(result.opened ? .controlNotFound : .timedOut)) }
        if code.wasNeverPressed { return .notDone(AgentFailure(.controlNotFound, detail: code.text)) }
        return hasEffect() ? .done : .uncertain(AgentFailure(.timedOut, detail: code.text))
    }

    /// `on` is the button that switches it on. It exists only while it is off. So the other one is the proof.
    /// After a press with the panel closed neither can be read.
    private func toggle(_ request: FunctionRequest, isOn: Bool?, on: String, off: String, _ pid: pid_t, _ note: (Bool?) -> Void)
        -> ActionOutcome
    {
        let wanted = request.value.map { $0 == "true" } ?? !(isOn ?? false)
        let outcome = pressInPanel(wanted ? on : off, pid, proof: wanted ? off : on) { false }
        switch outcome {
        // It was seen to change. Only the panel was left open.
        case .done, .uncertain(AgentFailure(.vendorWindowOnScreen, detail: "panel left open")): note(wanted)
        case .uncertain: note(nil)
        case .notDone: break
        }
        return outcome
    }
}

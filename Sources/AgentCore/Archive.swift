import CryptoKit
import Foundation

public enum Delivery: String, Codable, Hashable, Sendable {
    case sending, sent, uncertain
}

public struct ConversationItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var author: MessageAuthor
    public var text: String
    public var layout: MessageLayout?
    /// When we saw or sent it. The vendors' own times are not read.
    public var seenAt: Date
    /// Only for messages sent from here. `.sent` means that it left our side.
    public var delivery: Delivery?
    /// What the vendor said afterwards, about a message of the user. nil = nothing.
    public internal(set) var vendorDelivery: VendorDelivery?
    /// When the vendor first gave up on it. Stays, so that it raises attention once.
    public internal(set) var unconfirmedSince: Date?
    /// true = nobody looked when the vendor gave up, so `unconfirmedSince` says only when we saw it.
    private var gaveUpUnseen: Bool?
    public var isRead: Bool
    /// true = `seenAt` says only when we saw it. The message may be much older.
    private var hasUnknownAge: Bool?
    /// The user said that this question needs no answer.
    public var isSettled: Bool

    public init(
        id: UUID = UUID(), author: MessageAuthor, text: String, seenAt: Date,
        delivery: Delivery? = nil, isRead: Bool = false, isSettled: Bool = false, layout: MessageLayout? = nil
    ) {
        self.id = id
        self.author = author
        self.text = text
        self.layout = layout
        self.seenAt = seenAt
        self.delivery = delivery
        self.isRead = isRead
        self.isSettled = isSettled
    }

    /// False if the message was already there when we looked for the first time, or again after a long
    /// break. Then `seenAt` is no answer to "how long ago": show "Time unknown" or nothing.
    public var isTimeKnown: Bool {
        get { hasUnknownAge != true }
        set { hasUnknownAge = newValue ? nil : true }
    }

    /// Stays when the vendor says nothing about it any more. See `AgentArchive.setDelivery`.
    public var isUnconfirmed: Bool { vendorDelivery == .notConfirmed }

    /// False if the vendor had already given up on it when we looked again after a break.
    public internal(set) var isUnconfirmedTimeKnown: Bool {
        get { gaveUpUnseen != true }
        set { gaveUpUnseen = newValue ? nil : true }
    }

    /// The only sign of a plain-text question. All questions measured on Dot and Muse ended this way.
    public var looksLikeQuestion: Bool {
        guard author != .user, let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return last == "?" || last == "？"
    }
}

/// Holds no message text, so it survives "clear history". Otherwise an answered Dot card, whose
/// buttons stay pressable, would be offered again.
public struct AnsweredCard: Codable, Hashable, Sendable {
    public var cardID: String
    public var fingerprint: String
    public var baseFingerprint: String
    /// nil = the user put the card aside without pressing anything ("Mark as Done").
    public var role: OptionRole?
    public var optionID: String?
    public var answeredAt: Date
    public var isCertain: Bool
    public var staysAfterAnswer: Bool
    public var continuityKey: String?
    public var duetTurn: DuetTurn?

    public init(card: ActionCard, option: CardOption?, answeredAt: Date, isCertain: Bool) {
        cardID = card.id
        fingerprint = card.fingerprint
        baseFingerprint = card.baseFingerprint
        role = option?.role
        optionID = option?.id
        staysAfterAnswer = card.staysAfterAnswer
        continuityKey = card.continuityKey
        duetTurn = card.duetTurn
        self.answeredAt = answeredAt
        self.isCertain = isCertain
    }

    func describes(_ card: ActionCard) -> Bool {
        fingerprint == card.fingerprint || (card.details == .collapsed && baseFingerprint == card.baseFingerprint)
    }

    /// The user pressed a button of the vendor, and it took effect.
    var isPressed: Bool { isCertain && role != nil }

    /// The card shows details that are not those of the answered one. Details that were still hidden
    /// when it was answered say nothing.
    func showsOtherDetails(_ card: ActionCard) -> Bool {
        guard case .shown = card.details, fingerprint != card.fingerprint else { return false }
        var hidden = card
        hidden.details = .collapsed
        return fingerprint != hidden.fingerprint
    }
}

public struct Retention: Codable, Hashable, Sendable {
    public var days: Int
    public var itemsPerAgent: Int
    public init(days: Int = 30, itemsPerAgent: Int = 500) {
        self.days = days
        self.itemsPerAgent = itemsPerAgent
    }
    static let trailLength = 200
    static let answeredCards = 200
    /// How much of an already existing conversation is taken over on the first read.
    static let firstImport = 20
}

/// Everything stored for one agent. All rules are plain functions here, so they can be tested without a disk.
public struct AgentArchive: Codable, Hashable, Sendable {
    public var items: [ConversationItem] = []
    /// Digests of the last messages in vendor order. Used to find out what is new.
    public private(set) var trail: [String] = []
    public var answered: [AnsweredCard] = []
    /// Digests of messages whose sending is not settled. Holds no text, so it survives `clearHistory`.
    private var pending: [UUID: String] = [:]
    /// Sent, but not seen on the vendor's page yet. Oldest first. Their place in `trail` and `items` is a guess.
    private var awaited: [Awaited] = []
    private struct Awaited: Codable, Hashable, Sendable {
        var id: UUID
        var digest: String
        var since: Date
    }
    /// Our own messages in `trail` and `pending`: digest of the words without formatting marks → digest.
    /// The Dot shows a message of the user without them.
    private var own: [String: String] = [:]
    /// The vendor's conversation was seen at least once.
    private var hasBaseline = false
    /// Grows with every change, so that a late result never replaces a newer one.
    public internal(set) var revision = 0

    public init() {}

    private enum CodingKeys: String, CodingKey { case items, trail, answered, pending, awaited, own, hasBaseline, revision }

    /// A key that an older version did not write gets a default. Otherwise the file would count as damaged.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        items = try values.decode([ConversationItem].self, forKey: .items)
        trail = try values.decode([String].self, forKey: .trail)
        answered = try values.decode([AnsweredCard].self, forKey: .answered)
        revision = try values.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        pending = try values.decodeIfPresent([UUID: String].self, forKey: .pending) ?? [:]
        awaited = try values.decodeIfPresent([Awaited].self, forKey: .awaited) ?? []
        hasBaseline = try values.decodeIfPresent(Bool.self, forKey: .hasBaseline) ?? !trail.isEmpty
        if let known = try values.decodeIfPresent([String: String].self, forKey: .own) {
            own = known
        } else {
            // Written when digests did not tidy the lines yet.
            for item in items {
                adoptOldDigest(of: item.text)
                if item.delivery != nil { own[Self.plainDigest(item.text)] = Self.digest(item.text) }
            }
        }
    }

    // MARK: Messages

    /// Takes over what is visible now. Returns the items that are new.
    /// `isTimeKnown` false: nobody looked before, so new messages may be of any age.
    /// `vendorUnread`: the vendor's mark. Counts only on the first look, when nothing else tells new from old.
    /// `delivery`: what the vendor says in the same reading. See `setDelivery`.
    @discardableResult
    public mutating func merge(
        _ window: MessageWindow, now: Date, isTimeKnown: Bool = true,
        vendorUnread: VendorUnread = .unknown, delivery: VendorDelivery = .unknown
    ) -> [ConversationItem] {
        let messages = window.messages.filter { !Self.normalized($0.text).isEmpty }
        // An empty first read can be the vendor's loading state. Import history on the first
        // real transcript, or use the local send journal if the user has already sent a message.
        guard !messages.isEmpty else { return [] }
        let initialHistory = window.importsHistory && !hasBaseline && trail.isEmpty && pending.isEmpty
        awaited.removeAll { now.timeIntervalSince($0.since) > Self.placeOpenFor }
        if !isTimeKnown { adoptNewWording(messages) }
        let digests = messages.map { knownDigest(of: $0) }
        defer {
            forgetOldOwn()
            // While the vendor itself still says "not confirmed", no message below it proves the opposite.
            if delivery != .notConfirmed { takeReplyAsDelivery(messages) }
        }
        if window.reconcilesLatestOrder {
            return reconcileLatest(
                messages, digests, now: now, isTimeKnown: isTimeKnown,
                initialHistory: initialHistory, vendorUnread: vendorUnread)
        }
        if !hasBaseline {
            hasBaseline = true
            if !trail.isEmpty || !pending.isEmpty {
                return mergeFirst(messages, digests, now: now, isTimeKnown: isTimeKnown)
            }
        }
        let isFirstRead = trail.isEmpty && items.isEmpty
        confirmPlaces(messages, digests)
        // What counts as known if every guess is right. Without a known author nothing else tells late from new.
        let known =
            awaited.isEmpty
            ? []
            : Set(messages.indices)
                .subtracting(TranscriptMerger.merge(trail: trail, visible: digests, newArrival: false).newIndices)
        let guesses = takeGuessesOutOfTrail()
        let result = TranscriptMerger.merge(trail: trail, visible: digests, newArrival: window.newArrival)
        trail = result.trail
        // From here on the page has the word. Nothing before this index was moved.
        let firstNew = result.newIndices.first.map { trail.count - (messages.count - $0) } ?? trail.count

        var fresh = result.newIndices
        if isFirstRead { fresh = Array(fresh.suffix(Retention.firstImport)) }
        let hasOpen = !awaited.isEmpty || !pending.isEmpty
        let isInside = fresh.first.map { fresh.count < messages.count - $0 } ?? false
        var places = !fresh.isEmpty && (hasOpen || isInside) ? locate(digests, except: Set(result.newIndices)) : [:]
        if messages.contains(where: { $0.layout != nil }) || items.contains(where: { $0.layout != nil }) {
            let knownPlaces = places.isEmpty ? locate(digests, except: Set(result.newIndices)) : places
            for (visible, id) in knownPlaces {
                let message = messages[visible]
                guard let stored = items.firstIndex(where: { $0.id == id && $0.author == message.author }) else { continue }
                if !message.isPlain, message.retainsLayoutWhenMissing, message.layout == nil { continue }
                items[stored].layout = message.isPlain ? nil : .latest(message.layout, after: items[stored].layout)
            }
        }
        var ours: [Int] = [], added: [(index: Int, item: ConversationItem)] = []
        for index in fresh {
            let message = messages[index], isLatestArrival = window.newArrival && index == fresh.last
            // Our own message shows up in the vendor's page: that settles an open or uncertain send.
            if message.author != .agent,
                let claim = claim(
                    digests[index], at: index, places, author: message.author,
                    isKnown: known.contains(index), isArrival: isLatestArrival)
            {
                ours.append(index)
                places[index] = claim.item
                continue
            }
            // The vendor gives no count, so its mark stands for the newest one only.
            let isMarked = vendorUnread == .some && index == messages.count - 1
            let old = (initialHistory || isFirstRead && !window.importsHistory) && !isLatestArrival && !isMarked
            var item = ConversationItem(
                author: message.author, text: message.text, seenAt: now,
                isRead: message.author == .user || old, layout: message.layout)
            if initialHistory && old && message.author != .user {
                if index == messages.count - 1 && item.looksLikeQuestion {
                    item.isRead = false
                } else {
                    item.isSettled = true
                }
            }
            // Below a message that we have just sent it cannot be old.
            if !ours.isEmpty { item.isTimeKnown = true } else { item.isTimeKnown = isTimeKnown && !isFirstRead }
            added.append((index, item))
        }
        moveOurs(ours, places)
        insert(added, places)
        putBack(guesses, before: firstNew)
        trail = Array(trail.suffix(Retention.trailLength))
        return added.map(\.item)
    }

    /// Repair the cached suffix using a native viewport whose order and end are verified.
    /// Consume occurrences individually, including repeated words and a local send waiting to be seen.
    private mutating func reconcileLatest(
        _ messages: [ObservedMessage], _ digests: [String], now: Date,
        isTimeKnown: Bool, initialHistory: Bool, vendorUnread: VendorUnread
    ) -> [ConversationItem] {
        let previouslyRead = hasBaseline
        hasBaseline = true
        var storedByDigest = Dictionary(grouping: items.indices, by: { Self.digest(items[$0].text) })
        var trailByDigest = Dictionary(grouping: trail.indices, by: { trail[$0] })
        var usedTrail = Set<Int>()
        var matches: [Int: Int] = [:]
        var alreadySeen = Set<Int>()
        for index in messages.indices.reversed() {
            let digest = digests[index]
            if let old = trailByDigest[digest]?.popLast() {
                usedTrail.insert(old)
                alreadySeen.insert(index)
            }
            if let position = storedByDigest[digest]?.lastIndex(where: { items[$0].author == messages[index].author }),
                let old = storedByDigest[digest]?.remove(at: position)
            {
                matches[index] = old
            }
        }
        // A gap above an observed old message is history filling in, including after a short capture.
        let lastKnown = alreadySeen.union(matches.keys).max() ?? -1
        let laterHistory = !previouslyRead && !initialHistory && lastKnown >= 0
        var visible: [ConversationItem] = []
        var fresh: [ConversationItem] = []
        for index in messages.indices {
            let message = messages[index]
            if let old = matches[index] {
                let id = items[old].id
                if message.author == .user { settle(digests[index], id) }
                var item = items[old]
                item.layout = message.isPlain ? nil : message.layout
                visible.append(item)
            } else if message.author == .user,
                claim(
                    digests[index], at: index, [:], author: .user,
                    isKnown: alreadySeen.contains(index), isArrival: false) != nil
            {
                continue
            } else if !alreadySeen.contains(index) {
                let latest = index == messages.count - 1
                let marked = latest && vendorUnread == .some
                let old = (initialHistory || (laterHistory || previouslyRead) && index < lastKnown) && !marked
                var item = ConversationItem(
                    author: message.author, text: message.text, seenAt: now,
                    isRead: message.author == .user || old, layout: message.layout)
                item.isTimeKnown = isTimeKnown && !old
                if old && message.author != .user {
                    item.isSettled = !(initialHistory && latest && item.looksLikeQuestion)
                    if !item.isSettled { item.isRead = false }
                }
                visible.append(item)
                if !old || !item.isSettled && !item.isRead { fresh.append(item) }
            }
        }
        let used = Set(matches.values)
        let scope = used.min() ?? items.endIndex
        let matchedTexts = Dictionary(grouping: matches.keys, by: { messages[$0].author })
            .mapValues { Set($0.map { digests[$0] }) }
        // Prior versions could store the same viewport in two enumeration orders. Only remove
        // excess copies of rows confirmed in the overlap, never an unmatched local send.
        let retained = items.enumerated().filter { index, item in
            !used.contains(index)
                && (matches.count < 2 || index < scope || item.delivery != nil
                    || matchedTexts[item.author]?.contains(Self.digest(item.text)) != true)
        }.map(\.element)
        let openIDs = Set(pending.keys).union(awaited.map(\.id))
        items = retained.filter { !openIDs.contains($0.id) } + visible + retained.filter { openIDs.contains($0.id) }
        trail = Array(
            (trail.enumerated().filter { !usedTrail.contains($0.offset) }.map(\.element) + digests)
                .suffix(Retention.trailLength))
        return fresh
    }

    /// The first look at a conversation in which we have already sent something. The old part is not news.
    private mutating func mergeFirst(_ messages: [ObservedMessage], _ digests: [String], now: Date, isTimeKnown: Bool) -> [ConversationItem]
    {
        let own = Set(trail).union(pending.values)
        let sent = messages.indices.last { messages[$0].author != .agent && own.contains(digests[$0]) }
        // Our message is not visible: the last one may be its reply. Better one unread too many than a missed reply.
        let split = sent.map { $0 + 1 } ?? messages.count - 1
        func item(_ index: Int, isOld: Bool) -> (index: Int, item: ConversationItem) {
            var item = ConversationItem(
                author: messages[index].author, text: messages[index].text, seenAt: now,
                isRead: isOld || messages[index].author == .user, layout: messages[index].layout)
            // Below our message it can only be younger than that.
            item.isTimeKnown = !isOld && (isTimeKnown || sent != nil)
            return (index, item)
        }
        let old = messages.indices.prefix(split).filter { !own.contains(digests[$0]) }
            .suffix(Retention.firstImport).map { item($0, isOld: true) }
        let added = messages.indices.suffix(from: split).map { item($0, isOld: false) }
        if sent == nil {
            trail = digests.prefix(split) + trail + digests.suffix(from: split)
            items = old.map(\.item) + items + added.map(\.item)
        } else {
            let visible = messages.indices.prefix(split).filter { own.contains(digests[$0]) }
            let places = locate(digests, except: Set(messages.indices).subtracting(visible))
            for index in visible { settle(digests[index], places[index]) }
            trail = trail.filter { !digests.contains($0) } + digests
            insert(old + added, places)
        }
        trail = Array(trail.suffix(Retention.trailLength))
        return added.map(\.item)
    }

    // MARK: Order
    //
    // The vendor's page has the order. Our own message is stored when it is sent, so until the page shows
    // it, its place is a guess: Muse once delivered one 28 s late, below a question that we had not seen.
    // The first page that shows it decides. After that nothing is moved any more.

    /// How long a sent message is looked for. Muse gives up after about 300 s. Later the same words are
    /// more likely another message.
    private static let placeOpenFor: TimeInterval = 600

    /// The page shows our message with the same neighbours as the trail: the guess was right.
    private mutating func confirmPlaces(_ messages: [ObservedMessage], _ digests: [String]) {
        guard !awaited.isEmpty, let anchor = TranscriptMerger.anchor(trail: trail, visible: digests) else { return }
        var end = trail.count, guesses: [(id: UUID, place: Int)] = []
        for message in awaited.reversed() {
            guard let place = trail[..<end].lastIndex(of: message.digest) else { continue }
            end = place
            guesses.append((message.id, place))
        }
        // Several guesses in a row say nothing about each other: an unseen message may stand above them.
        // They need three messages above whose places are known, or everything up to the top of the page.
        let run = (anchor.trail - anchor.length + 1)...anchor.trail
        let isTop = anchor.visible - anchor.length + 1 == 0
        for guess in guesses where run.contains(guess.place) {
            let known = (run.lowerBound..<guess.place).filter { place in !guesses.contains { $0.place == place } }.count
            guard isTop || known >= 3, messages[anchor.visible - (anchor.trail - guess.place)].author != .agent else { continue }
            awaited.removeAll { $0.id == guess.id }
        }
    }

    /// Removes the messages whose place is a guess from the trail and returns where they stood.
    private mutating func takeGuessesOutOfTrail() -> [(id: UUID, digest: String, place: Int)] {
        var taken: [(id: UUID, digest: String, place: Int)] = []
        for message in awaited.reversed() {
            guard let place = trail.lastIndex(of: message.digest) else { continue }
            trail.remove(at: place)
            taken = taken.map { ($0.id, $0.digest, $0.place > place ? $0.place - 1 : $0.place) }
            taken.append((message.id, message.digest, place))
        }
        return taken.reversed()
    }

    /// Those that the page did not show stay a guess, above what is new.
    private mutating func putBack(_ guesses: [(id: UUID, digest: String, place: Int)], before firstNew: Int) {
        var shift = 0
        for guess in guesses where awaited.contains(where: { $0.id == guess.id }) {
            trail.insert(guess.digest, at: min(guess.place, firstNew) + shift)
            shift += 1
        }
    }

    /// The stored items of known visible messages, by visible index. From the end, because the page ends
    /// with the latest messages. In the stored order only, so a repeated text does not lead astray.
    private func locate(_ digests: [String], except skipped: Set<Int>) -> [Int: UUID] {
        let stored = items.map { Self.digest($0.text) }
        var result: [Int: UUID] = [:], end = stored.count
        for index in digests.indices.reversed() where !skipped.contains(index) {
            guard let place = stored[..<end].lastIndex(of: digests[index]) else { continue }
            result[index] = items[place].id
            end = place
        }
        return result
    }

    /// `item` is nil if its text was cleared.
    private struct Claim { var item: UUID? }

    /// Whether the new visible message is one that we sent.
    private mutating func claim(
        _ digest: String, at index: Int, _ places: [Int: UUID], author: MessageAuthor,
        isKnown: Bool, isArrival: Bool
    ) -> Claim? {
        // Something that has just arrived is a reply, even if it repeats our words.
        let maySettleGuess = author == .user || !isArrival
        let open =
            pending.filter { $0.value == digest }.map(\.key)
            + (maySettleGuess ? awaited.filter { $0.digest == digest }.map(\.id) : [])
        guard !open.isEmpty else { return nil }
        let candidates = items.indices.filter { open.contains(items[$0].id) }
        guard !candidates.isEmpty else {
            settle(digest, open[0])
            return Claim(item: nil)
        }
        let position = Dictionary(items.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { $1 })
        let above = places.filter { $0.key < index }.compactMap { position[$0.value] }.max() ?? -1
        let below = places.filter { $0.key > index }.compactMap { position[$0.value] }.min() ?? items.count
        // One that fits where the page has it. Else it was delivered late.
        let late = author == .user || isKnown ? candidates.last : candidates.last { pending[items[$0].id] != nil }
        guard let place = candidates.first(where: { $0 > above && $0 < below }) ?? late else { return nil }
        let id = items[place].id
        settle(digest, id)
        return Claim(item: id)
    }

    /// The page shows it: it went out, and its place is known.
    private mutating func settle(_ digest: String, _ id: UUID?) {
        guard let id = id ?? pending.first(where: { $0.value == digest })?.key ?? awaited.first(where: { $0.digest == digest })?.id
        else { return }
        if pending.removeValue(forKey: id) != nil, let index = items.firstIndex(where: { $0.id == id }) { items[index].delivery = .sent }
        awaited.removeAll { $0.id == id }
    }

    /// Below everything that the page shows above it.
    private mutating func moveOurs(_ ours: [Int], _ places: [Int: UUID]) {
        for index in ours {
            guard let id = places[index], let place = items.firstIndex(where: { $0.id == id }) else { continue }
            let above = Set(places.filter { $0.key < index }.values)
            guard let last = items.lastIndex(where: { above.contains($0.id) }), last > place else { continue }
            items.insert(items.remove(at: place), at: last)
        }
    }

    /// Each one right above the next message of the page that is stored, or at the end.
    private mutating func insert(_ new: [(index: Int, item: ConversationItem)], _ places: [Int: UUID]) {
        for (index, item) in new {
            let next = places.filter { $0.key > index }.min { $0.key < $1.key }?.value
            items.insert(item, at: next.flatMap { id in items.firstIndex { $0.id == id } } ?? items.count)
        }
    }

    /// The digest under which this message is already known, or its own.
    private mutating func knownDigest(of message: ObservedMessage) -> String {
        let digest = Self.digest(message.text)
        func isKnown(_ digest: String) -> Bool { trail.contains(digest) || pending.values.contains(digest) }
        if isKnown(digest) { return digest }
        adoptOldDigest(of: message.text)
        if message.author != .agent, !isKnown(digest), let ours = own[Self.plainDigest(message.text)], isKnown(ours) { return ours }
        return digest
    }

    private mutating func adoptOldDigest(of text: String) {
        let old = ActionCard.digest([text.trimmingCharacters(in: .whitespacesAndNewlines)]), new = Self.digest(text)
        guard old != new else { return }
        trail = trail.map { $0 == old ? new : $0 }
        pending = pending.mapValues { $0 == old ? new : $0 }
    }

    /// The first look after a start. What is stored may have been read in Muse's other form, or by a version that
    /// read it differently. Then the stored message gets the words of now, or it would be stored twice.
    /// "Finished." can also be a new answer after "Finished!", so two messages beside it have to be the same too.
    private mutating func adoptNewWording(_ messages: [ObservedMessage]) {
        let shown = Set(messages.map { Self.digest($0.text) })
        var taken: Set<String> = []
        func forms(_ message: ObservedMessage) -> Set<String> { Set(([message.text] + message.formerly).map(Self.letters)) }
        func hasSameNeighbours(_ index: Int, _ place: Int) -> Bool {
            func isSame(_ step: Int) -> Bool {
                guard messages.indices.contains(index + step), items.indices.contains(place + step) else { return false }
                return messages[index + step].author == items[place + step].author
                    && forms(messages[index + step]).contains(Self.letters(items[place + step].text))
            }
            return isSame(-1) && (isSame(-2) || isSame(1)) || isSame(1) && isSame(2)
        }
        for (index, message) in messages.enumerated().reversed() where message.author == .agent {
            let new = Self.digest(message.text)
            guard !trail.contains(new), !taken.contains(new) else { continue }
            let forms = forms(message)
            guard
                let place = items.indices.last(where: {
                    let old = Self.digest(items[$0].text)
                    return items[$0].author == .agent && !shown.contains(old) && trail.contains(old)
                        && forms.contains(Self.letters(items[$0].text))
                        && hasSameNeighbours(index, $0)
                })
            else { continue }
            let old = Self.digest(items[place].text)
            taken.insert(new)
            trail = trail.map { $0 == old ? new : $0 }
            for index in items.indices where items[index].author == .agent && Self.digest(items[index].text) == old {
                (items[index].text, items[index].layout) = (message.text, message.layout)
            }
        }
    }

    private mutating func forgetOldOwn() {
        let known = Set(trail).union(pending.values)
        own = own.filter { known.contains($0.value) }
    }

    /// False once the result is known, from the backend or because the vendor shows the message.
    public func isSendOpen(_ id: UUID) -> Bool { pending[id] != nil }

    /// Attaches the vendor's word to the latest message of the user, unless its sending is still open. `read`: the conversation was read at all.
    /// "Not confirmed" stays when the vendor says nothing any more: Muse drops such a message from its page
    /// after a restart, and then it would look sent. It ends with another word of the vendor, with a reply
    /// below the message, or when the user puts it aside.
    /// `isTimeKnown` false: nobody looked before, so the vendor may have given up long ago.
    public mutating func setDelivery(_ delivery: VendorDelivery, read: Bool, at time: Date, isTimeKnown: Bool = true) {
        settleOlder(delivery, read: read, at: time, isTimeKnown: isTimeKnown)
        guard read || delivery != .unknown,
            let index = items.lastIndex(where: { $0.author == .user }),
            items[index].delivery == .sent || items[index].delivery == nil, items[index].seenAt <= time
        else { return }
        if delivery == .unknown, items[index].isUnconfirmed, !items[index].isSettled { return }
        items[index].vendorDelivery = delivery == .unknown ? nil : delivery
        if delivery == .notConfirmed, items[index].unconfirmedSince == nil {
            items[index].unconfirmedSince = time
            items[index].isUnconfirmedTimeKnown = isTimeKnown
        }
    }

    /// The vendor speaks about the last message only. An older one that was still on its way has left once
    /// a later look finds nothing on its way any more.
    private mutating func settleOlder(_ delivery: VendorDelivery, read: Bool, at time: Date, isTimeKnown: Bool) {
        if case .pending = delivery { return }
        // Given up: the older one hung on the same connection.
        let isLost = delivery == .notConfirmed
        guard read || isLost, let last = items.lastIndex(where: { $0.author == .user }) else { return }
        for index in items[..<last].indices where items[index].seenAt <= time {
            guard case .pending? = items[index].vendorDelivery else { continue }
            items[index].vendorDelivery = isLost ? .notConfirmed : nil
            if isLost { (items[index].unconfirmedSince, items[index].isUnconfirmedTimeKnown) = (time, isTimeKnown) }
        }
    }

    /// The page shows the message that was not confirmed, with a reply: it arrived.
    private mutating func takeReplyAsDelivery(_ messages: [ObservedMessage]) {
        guard let index = items.lastIndex(where: { $0.author == .user }), items[index].isUnconfirmed,
            showsReply(to: index, messages)
        else { return }
        items[index].vendorDelivery = nil
    }

    /// Whether the page proves that the user's last message arrived. Asked after the page was merged.
    /// What is visible around it has to be what is stored around it, with at least one message below. An older
    /// message with the same words must not fit as well. If in doubt, false: the user can put the note aside.
    func showsReply(to index: Int, _ messages: [ObservedMessage]) -> Bool {
        let messages = messages.filter { !Self.normalized($0.text).isEmpty }
        guard let at = messages.lastIndex(where: { $0.author == .user }), at + 1 < messages.count else { return false }
        let ours = Self.plainDigest(items[index].text)
        guard Self.plainDigest(messages[at].text) == ours else { return false }
        let page = messages.map { Self.letters($0.text) }, stored = items.map { Self.letters($0.text) }
        // What hung as well may be gone from the page.
        func isSure(_ place: Int) -> Bool { items[place].vendorDelivery == nil || items[place].vendorDelivery == .delivered }

        /// How many messages directly above match. Two are enough: further up the page can show some that were never
        /// stored, because nobody looked for a while. Fewer only where one of both begins. nil: something else is there.
        func above(_ row: Int, _ place: Int, _ found: Int = 0) -> Int? {
            guard row >= 0, place >= 0 else { return found }
            if page[row] == stored[place], let all = above(row - 1, place - 1, found + 1) { return all }
            if !isSure(place), let all = above(row, place - 1, found) { return all }
            return found >= 2 ? found : nil
        }
        func fit(_ place: Int) -> Int? {
            // If the page shows an older one that did arrive, ours may be missing.
            let below = stored.indices[(place + 1)...].filter { !(place < index && $0 == index && isSure(place)) }.map { stored[$0] }
            return below.starts(with: page[(at + 1)...]) ? above(at - 1, place - 1) : nil
        }
        guard let context = fit(index) else { return false }
        let older = items[..<index].indices.filter { items[$0].author != .agent && Self.plainDigest(items[$0].text) == ours }
        if older.contains(where: { fit($0) ?? -1 >= context }) { return false }
        // Nothing stored above it speaks for it. Then one that is known, but not stored any more, may be meant.
        let digest = Self.digest(items[index].text)
        return context > 0 || trail.filter { $0 == digest }.count <= items.filter { Self.digest($0.text) == digest }.count
    }

    public mutating func beginSend(_ message: OutgoingMessage, now: Date) {
        // It looked sent before, because the user had typed the same words in the vendor's app. That one is another message.
        for index in items.indices where items[index].id == message.id { items[index].id = UUID() }
        awaited.removeAll { $0.id == message.id }
        pending[message.id] = Self.digest(message.text)
        own[Self.plainDigest(message.text)] = Self.digest(message.text)
        items.append(
            ConversationItem(
                id: message.id, author: .user, text: message.text, seenAt: now,
                delivery: .sending, isRead: true))
    }

    public mutating func finishSend(_ id: UUID, _ outcome: SendOutcome) {
        let index = items.firstIndex { $0.id == id }
        // Neither: a reading has already proved that it went out.
        guard let digest = pending[id] ?? index.flatMap({ items[$0].delivery == .sent ? nil : Self.digest(items[$0].text) })
        else { return }
        switch outcome {
        case .sent:
            pending[id] = nil
            trail = Array((trail + [digest]).suffix(Retention.trailLength))
            // Cleared meanwhile: no time is stored any more, so it cannot be told when to give up.
            guard let index else { return }
            // What was read while it was on its way stood on the page before it, as in `trail`.
            var item = items.remove(at: index)
            item.delivery = .sent
            items.append(item)
            awaited.append(Awaited(id: id, digest: digest, since: item.seenAt))
        case .uncertain:
            pending[id] = digest
            if let index { items[index].delivery = .uncertain }
        case .notSent:
            pending[id] = nil
            if let index { items.remove(at: index) }
        }
    }

    public mutating func markAllRead() {
        for index in items.indices { items[index].isRead = true }
    }

    public mutating func settle(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isSettled = true
        items[index].isRead = true
    }

    // MARK: Cards

    public mutating func recordAnswer(_ answer: AnsweredCard) {
        answered.removeAll { $0.cardID == answer.cardID }
        answered.append(answer)
    }

    /// A complete reading without an answered card that the vendor removes: the same words later are a new request.
    public mutating func forgetVanishedAnswers(visible: [ActionCard], at time: Date) {
        answered.removeAll { record in
            !record.staysAfterAnswer && record.answeredAt < time
                && !visible.contains { $0.id == record.cardID || record.describes($0) }
        }
    }

    // MARK: Limits

    public mutating func prune(_ retention: Retention, now: Date) {
        let oldest = now.addingTimeInterval(-Double(retention.days) * 86_400)
        items = Array(items.filter { $0.seenAt >= oldest }.suffix(max(1, retention.itemsPerAgent)))
        answered = Array(answered.filter { $0.answeredAt >= oldest }.suffix(Retention.answeredCards))
    }

    /// Removes all text. Digests stay, so that the vendor's visible history does not come back as new.
    public mutating func clearHistory() {
        items = []
        revision += 1
    }

    /// For comparing only. Muse shows a text without blank lines and without spaces around its lines.
    static func normalized(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// The words without the marks that formatting removes. Everything else counts, so that an answer
    /// that only resembles our message is not taken for it.
    static func plainDigest(_ text: String) -> String {
        var plain = normalized(text)
        for (pattern, replacement) in [
            (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"), (#"(?m)^(#{1,6}|>|[-*+•])\s+"#, ""),
            (#"\*|__|`|~~"#, ""), (#"\s+"#, " "),
        ] {
            plain = plain.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return plain.isEmpty ? digest(text) : digest(plain)
    }
    /// Only for the neighbours of a message. Muse shows an answer in two forms, with other line breaks and list marks.
    static func letters(_ text: String) -> String {
        let bare = text.replacingOccurrences(of: #"(?m)^\s*([-*+•]|\d+[.)])(\s+|$)"#, with: "", options: .regularExpression)
        let letters = String(bare.filter { $0.isLetter || $0.isNumber })
        return letters.isEmpty ? normalized(text) : letters
    }
    static func digest(_ text: String) -> String { ActionCard.digest([normalized(text)]) }
}

/// Finds what is new in a visible part of a conversation when messages have neither ids nor times.
public enum TranscriptMerger {
    public struct Result: Equatable {
        public var newIndices: [Int]
        public var trail: [String]
    }

    public static func merge(trail: [String], visible: [String], newArrival: Bool) -> Result {
        var result: Result
        if let anchor = anchor(trail: trail, visible: visible) {
            // Known messages after the anchor that the visible part does not show at the same place.
            var leftover = Array(trail[(anchor.trail + 1)...])
            var fresh: [Int] = []
            for index in visible.indices where index > anchor.visible {
                if let known = leftover.firstIndex(of: visible[index]) {
                    leftover.remove(at: known)
                } else {
                    fresh.append(index)
                }
            }
            // What is not shown any more came before what is new. The other order would hide the known
            // neighbours of the next message and store it twice.
            result = Result(
                newIndices: fresh,
                trail: Array(trail[...anchor.trail]) + leftover + visible[(anchor.visible + 1)...])
        } else {
            result = Result(newIndices: Array(visible.indices), trail: trail + visible)
        }
        // The same text twice in a row looks like nothing new. The arrival signal decides.
        if newArrival, result.newIndices.isEmpty, let last = visible.indices.last {
            result.newIndices = [last]
            result.trail.append(visible[last])
        }
        return result
    }

    /// The latest visible message that is certainly known: up to three messages in a row must match.
    /// The same texts and whole runs of them return, so a match counts only as part of the best way to lay
    /// the page over the trail: the one with the most messages in the same order. Neither side has to be
    /// the longer one, because the vendor may show more old history at the top after a restart.
    /// `length`: how many match without a break up to there.
    static func anchor(trail: [String], visible: [String]) -> (visible: Int, trail: Int, length: Int)? {
        guard !trail.isEmpty, !visible.isEmpty else { return nil }
        // Something on one side only, in between: worth more than one matching message, less than two.
        let match = 2, gap = 3
        // Above the match both sides go on, but differently. Where one of them just begins, there is
        // nothing to explain. An end of the trail that the page does not show costs by its length: one
        // message may be gone, a whole block hardly.
        let conflict = 3
        typealias Place = (visible: Int, trail: Int, length: Int)
        /// The best way that ends with this pair, and the latest certain pair on it.
        struct Way { var score: Int, run: Int, certain: Place? }
        var numbers: [String: Int] = [:]
        func number(_ text: String) -> Int {
            if let known = numbers[text] { return known }
            numbers[text] = numbers.count
            return numbers.count - 1
        }
        let old = trail.map(number), page = visible.map(number)
        // By trail index, for the row above. `reach`: the best way that ends anywhere above and before.
        var above = [Way?](repeating: nil, count: old.count), reach = above
        var best: (score: Int, trail: Int, certain: Place)?
        for v in page.indices {
            var row = [Way?](repeating: nil, count: old.count), rowReach = row
            for t in old.indices {
                if page[v] == old[t] {
                    var way = Way(score: v == 0 || t == 0 ? 0 : -conflict, run: 0, certain: nil)
                    if t > 0, let far = reach[t - 1], far.score - gap > way.score {
                        way = Way(score: far.score - gap, run: 0, certain: far.certain)
                    }
                    if t > 0, let next = above[t - 1], next.score >= way.score { way = next }
                    way.score += match
                    way.run += 1
                    let needed = min(3, v + 1, t + 1)
                    if way.run >= needed { way.certain = (v, t, way.run) }
                    row[t] = way
                    if let certain = way.certain {
                        // The last look ended with the end of the trail, so that should be on the page.
                        let score = way.score - min(conflict, old.count - 1 - t)
                        // Of equal ones the latest in the trail, and then the one that leaves more as new:
                        // better one unread too many than a missed reply.
                        if best.map({ (score, t) > ($0.score, $0.trail) }) ?? true { best = (score, t, certain) }
                    }
                }
                var far = reach[t]
                if let way = row[t], way.score > far?.score ?? .min { far = way }
                if t > 0, let way = rowReach[t - 1], way.score > far?.score ?? .min { far = way }
                rowReach[t] = far
            }
            above = row
            reach = rowReach
        }
        return best?.certain
    }
}

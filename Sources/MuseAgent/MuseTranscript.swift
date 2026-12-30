import AgentCore
import Foundation

/// Turns what the page shows into a `MessageWindow`. Remembers the last page, because the page alone
/// does not tell two equal answers apart.
struct MuseTranscript {
    /// How much of the page is reported. The page holds days of conversation.
    static let length = 60

    /// The last page with the words that were reported. nil = nothing read yet.
    private var last: [MuseTurn]?
    /// The quick replies that were shown with their buttons, by `MuseTurn.origin`.
    private var replies: [UInt64: ActionCard] = [:]
    /// What waited when Muse began to write. nil = the page was never read at rest.
    private var held: [MuseCard]?

    /// `answerStart`: index of the first turn after the user's last message.
    mutating func window(_ turns: [MuseTurn], answerStart: Int, isGenerating: Bool) -> MessageWindow {
        // An answer that is still being written is left out, but not what was complete before, also if it was redrawn.
        let old = last ?? [], known = Set(old.compactMap(\.element))
        let shown = zip(turns, Self.align(old, turns)).enumerated().filter { index, pair in
            !isGenerating || index < answerStart || pair.0.author == .user || pair.1 != nil || pair.0.element.map(known.contains) ?? false
        }.map(\.element)
        var settled = shown.map(\.0)
        let partners = shown.map(\.1)
        // A message further up is exposed as Markdown. The same message keeps the words that were
        // reported first, or it would count as a new one.
        for (index, partner) in partners.enumerated() {
            settled[index].origin = partner.flatMap { old[$0].origin } ?? settled[index].element
            guard let partner else { continue }
            if settled[index].codes.isEmpty { settled[index].codes = old[partner].codes }
            // The element of a later form goes on saying its own words.
            if old[partner].element != settled[index].element || old[partner].own == settled[index].text {
                settled[index].own = settled[index].text
                settled[index].text = old[partner].text
                settled[index].plainer = old[partner].plainer
                settled[index].variants = old[partner].variants
            }
            if !settled[index].isPlain, settled[index].text == old[partner].text {
                settled[index].layout = .latest(settled[index].layout, after: old[partner].layout)
            }
        }

        // A new block after the end of the last page. If no block survived, the page was rebuilt.
        var arrived = false
        if let newest = settled.last, newest.author == .agent, newest.element != nil,
            settled.contains(where: { $0.element.map(known.contains) ?? false })
        {
            arrived = Self.isNew(settled.count - 1, partners, oldCount: old.count)
        }
        last = settled
        return MessageWindow(
            settled.suffix(Self.length).map {
                ObservedMessage(text: $0.text, author: $0.author, formerly: $0.formerly, layout: $0.layout, isPlain: $0.isPlain)
            }, newArrival: arrived)
    }

    /// Another page or a restarted Muse: element ids mean nothing any more.
    mutating func pageChanged() {
        (replies, held) = ([:], nil)
        last = last?.map {
            MuseTurn(author: $0.author, text: $0.text, element: nil, plainer: $0.plainer, variants: $0.variants, layout: $0.layout)
        }
    }

    // MARK: Cards

    /// The cards of the page that was given to `window` just before. nil = not read. While Muse writes, a card
    /// may be there or not, so what waited before goes on waiting: otherwise the answer to it would be forgotten,
    /// and it could be pressed a second time.
    mutating func cards(_ page: MusePage) -> [MuseCard]? {
        let found = join(page)
        guard page.isGenerating else {
            held = found.filter(\.waitsForWholeTurn)
            replies = replies.filter { reply in last?.contains { $0.origin == reply.key } ?? false }
            for card in found where card.isQuickReply {
                if let origin = turn(of: card)?.origin { replies[origin] = card.card }
            }
            return found
        }
        guard let held else { return found.isEmpty ? nil : found }
        // Nothing waits above a new message of the user.
        let answerStart = last?.lastIndex { $0.author == .user }.map { $0 + 1 } ?? 0
        return found
            + held.filter { card in
                last?.firstIndex { $0.origin != nil && $0.origin.map { MuseRecognizer.cardID(page.name, $0) } == card.card.id }.map {
                    $0 >= answerStart
                } ?? true
            }
    }

    private func turn(of card: MuseCard) -> MuseTurn? { card.turn.flatMap { element in last?.last { $0.element == element } } }

    /// Both forms of a message give one card: with the name and the words of the form that was seen first.
    func join(_ page: MusePage) -> [MuseCard] {
        page.cards.map { card in
            guard let turn = turn(of: card), let origin = turn.origin else { return card }
            var card = card
            let isReply = turn.codes.contains { $0.kind == .quickReply }
            if isReply, !card.isQuickReply, let reply = card.ifQuickReply.first { card = reply }
            card.read = card.card
            card.card.id = MuseRecognizer.cardID(page.name, origin)
            if card.showsMessage {
                card.card.body = turn.text
                card.card.bodyLayout = turn.layout
            }
            // The buttons are not in this form, so they are shown, but off.
            if isReply, !card.isQuickReply, card.showsMessage, let known = replies[origin] {
                card.card = known
                for index in card.card.options.indices { card.card.options[index].isEnabled = false }
            }
            return card
        }
    }

    /// Does this turn stand behind the last turn of the earlier page?
    static func isNew(_ index: Int, _ partners: [Int?], oldCount: Int) -> Bool {
        guard oldCount > 0 else { return true }
        guard let tail = partners.firstIndex(of: oldCount - 1) else { return false }
        return index > tail
    }

    // MARK: Which turn of the earlier page is this?

    /// For every new turn the index of the same turn in the earlier page. Blocks that kept their
    /// element are certain. Between them a redrawn block is the same turn if author, words and order
    /// agree. History is loaded at the top, answers are added at the bottom.
    static func align(_ old: [MuseTurn], _ new: [MuseTurn]) -> [Int?] {
        var partners = [Int?](repeating: nil, count: new.count)
        var places: [UInt64: Int] = [:]
        for (index, turn) in old.enumerated() { if let element = turn.element { places[element] = index } }
        var before = (old: -1, new: -1)
        for (index, turn) in new.enumerated() {
            guard let place = turn.element.flatMap({ places[$0] }), place > before.old, old[place].author == turn.author else { continue }
            partners[index] = place
            fill(before, (place, index))
            before = (place, index)
        }
        fill(before, (old.count, new.count))
        return partners

        func fill(_ start: (old: Int, new: Int), _ end: (old: Int, new: Int)) {
            let olds = Array(start.old + 1..<end.old), news = Array(start.new + 1..<end.new)
            guard !olds.isEmpty, !news.isEmpty else { return }
            // Neighbours on both sides and nothing added or lost: here similar words are enough.
            if start.old >= 0, end.old < old.count, olds.count == news.count {
                for (a, b) in zip(olds, news) where old[a].author == new[b].author && old[a].key == new[b].key { partners[b] = a }
                return
            }
            let pairs = start.old < 0 ? common(olds.reversed(), news.reversed()) : common(olds, news)
            for (a, b) in pairs { partners[b] = a }
        }

        /// Longest common sequence. Equal choices go to the front.
        func common(_ olds: [Int], _ news: [Int]) -> [(Int, Int)] {
            let a = olds.map { old[$0].forms }, b = news.map { new[$0].forms }
            func isSame(_ i: Int, _ j: Int) -> Bool { old[olds[i]].author == new[news[j]].author && !a[i].isDisjoint(with: b[j]) }
            var length = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
            for i in a.indices.reversed() {
                for j in b.indices.reversed() {
                    length[i][j] = isSame(i, j) ? length[i + 1][j + 1] + 1 : max(length[i + 1][j], length[i][j + 1])
                }
            }
            var pairs: [(Int, Int)] = [], i = 0, j = 0
            while i < a.count, j < b.count {
                if isSame(i, j) {
                    pairs.append((olds[i], news[j]))
                    (i, j) = (i + 1, j + 1)
                } else if length[i + 1][j] >= length[i][j + 1] {
                    i += 1
                } else {
                    j += 1
                }
            }
            return pairs
        }
    }
}

import AgentCore
import AXKit
import Foundation

/// What Muse says about the user's last message, with the time since when it is on its way.
struct MuseDelivery {
    /// The conversation when this message was first seen as "Still sending".
    private var pending: (since: Date, turns: [MuseTurn])?

    /// Muse 20.1 has no words for "delivered", and an answer is not such a word either.
    mutating func read(_ page: MusePage, isComplete: Bool, now: Date) -> VendorDelivery {
        guard isComplete, let turns = page.turns else { return .unknown }
        guard page.state == .sending else {
            pending = nil
            return page.state == .notConfirmed ? .notConfirmed : .unknown
        }
        var since = now
        // Muse redraws the block of the same message. A later message counts from its own start.
        if let pending, let message = turns.lastIndex(where: { $0.author == .user }),
            !MuseTranscript.isNew(message, MuseTranscript.align(pending.turns, turns), oldCount: pending.turns.count)
        {
            since = pending.since
        }
        pending = (since, turns)
        return .pending(since: since)
    }
}

/// Result of looking for an element. An element that did not answer is never "missing".
enum Lookup<Element> {
    case found(Element), missing, unanswered

    /// `matches`: nil if the element did not answer.
    static func first(in list: (code: AXCode, elements: [Element]), where matches: (Element) -> Bool?) -> Lookup {
        var isCertain = !list.code.isUnanswered
        for element in list.elements {
            switch matches(element) {
            case true?: return .found(element)
            case false?: break
            case nil: isCertain = false
            }
        }
        return isCertain ? .missing : .unanswered
    }

    /// Searches a whole tree.
    static func below(
        _ element: Element, depth: Int = 0, until end: Date, matches: (Element) -> Bool?,
        children: (Element) -> (code: AXCode, elements: [Element])
    ) -> Lookup {
        guard depth < 60, Date() < end, let isMatch = matches(element) else { return .unanswered }
        if isMatch { return .found(element) }
        let list = children(element)
        var isCertain = !list.code.isUnanswered
        for child in list.elements {
            switch below(child, depth: depth + 1, until: end, matches: matches, children: children) {
            case .found(let hit): return .found(hit)
            case .missing: break
            case .unanswered: isCertain = false
            }
        }
        return isCertain ? .missing : .unanswered
    }
}

extension AXElement {
    /// Text of an attribute, "" if there is none, nil if the element did not answer.
    func answered(_ attribute: String) -> String? {
        let (code, value) = read(attribute)
        return code.isUnanswered ? nil : value as? String ?? ""
    }
}

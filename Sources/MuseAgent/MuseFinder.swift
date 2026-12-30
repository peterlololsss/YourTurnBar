import AXKit
import AgentCore
import Foundation

/// Finds the web area of Muse's chat page and keeps it. Works with the window closed, because the page
/// goes on running in its own process. Used only on MuseAgent's queue.
final class MuseFinder {
    enum Result {
        case found(AXElement, page: pid_t)
        /// nil = Muse has just started or is being woken up. Look again in a second.
        case notYet(UnreadableReason?)
    }

    private static let ids: Range<UInt64> = 0..<8000
    private var host: pid_t = 0
    private var firstLook = Date()
    private var known: (area: AXElement, page: pid_t, isChat: Bool, since: Date)?
    private var timeouts = 0
    /// The last searched page left something open, so "not found" proves nothing.
    private var isUnanswered = false
    /// Where an interrupted scan goes on, and what it had found by then.
    private var pending: [pid_t: (next: UInt64, others: [AXElement])] = [:]

    /// Muse was started, or first seen by us, only a moment ago.
    var isStarting: Bool { Date().timeIntervalSince(firstLook) < 20 }

    func forget() {
        known = nil
        timeouts = 0
        pending = [:]
    }

    /// Blocks for about `limit` seconds at most. An interrupted search goes on with the next call.
    func find(host: pid_t, limit: TimeInterval) -> Result {
        if host != self.host {
            forget()
            self.host = host
            firstLook = Date()
        }
        if let known, Processes.isAlive(known.page), known.isChat || Date().timeIntervalSince(known.since) < 30 {
            let (code, role) = known.area.read("AXRole")
            if role as? String == "AXWebArea" {
                timeouts = 0
                return .found(known.area, page: known.page)
            }
            // The page of a closed window can be too slow for a while. Searching it again would not help.
            timeouts += 1
            if code.isTimeout, timeouts < 10 { return .notYet(.timedOut) }
        }
        known = nil
        timeouts = 0

        guard let pages = Processes.webContent(of: host) else { return .notYet(.interfaceChanged(code: "webcontent api")) }
        guard !pages.isEmpty else { return .notYet(isStarting ? nil : .interfaceChanged(code: "webcontent")) }
        pending = pending.filter { pages.contains($0.key) }
        let end = Date().addingTimeInterval(limit)
        for page in pages {
            isUnanswered = false
            if let hit = search(page, until: end) {
                // Longer than for the search, where most requests have no answer.
                let area = AXElement(raw: hit.element.raw, timeout: 1.5)
                known = (area, page, hit.isChat, Date())
                return .found(area, page: page)
            }
            // It may be this page. Another one must not be taken for the chat.
            if isUnanswered { break }
            if pending[page] != nil { return .notYet(isStarting ? nil : .timedOut) }
        }
        // Nothing in the page answers until somebody has read Muse's own process once. Measured: the
        // page answers 1 to 3 s later.
        TokenScan.run(
            process: host, presenter: host, ids: Self.ids, elementTimeout: 0.5,
            limit: max(1, end.timeIntervalSinceNow)
        ) { _ in true }
        return .notYet(isStarting ? nil : .timedOut)
    }

    private func search(_ page: pid_t, until end: Date) -> (element: AXElement, isChat: Bool)? {
        var others = pending[page]?.others ?? []
        var chat: AXElement?
        let start = pending[page]?.next ?? Self.ids.lowerBound
        let result = TokenScan.run(
            process: page, presenter: host, ids: start..<Self.ids.upperBound, elementTimeout: 0.5,
            limit: max(0.2, end.timeIntervalSinceNow)
        ) { hit in
            if hit.role == "AXWebArea", Self.isChat(hit.element) {
                chat = hit.element
                return false
            }
            if others.count < 200 { others.append(hit.element) }
            return true
        }
        pending[page] = nil
        if let chat { return (chat, true) }
        if case .interrupted(let next) = result {
            pending[page] = (next, others)
            return nil
        }
        // Just after the wake-up only the application and one group answer. The page hangs below them.
        var fallback = others.first { $0.role == "AXWebArea" }
        if fallback == nil, others.count < 10 {
            let limit = Date().addingTimeInterval(2)
            search: for element in others {
                switch Lookup.below(
                    element, until: limit, matches: { $0.answered("AXRole").map { $0 == "AXWebArea" } },
                    children: { $0.readElements("AXChildren") })
                {
                case .found(let area):
                    fallback = area
                    break search
                case .missing: break
                case .unanswered: isUnanswered = true
                }
            }
        }
        return fallback.map { ($0, Self.isChat($0)) }
    }

    private static func isChat(_ area: AXElement) -> Bool {
        AXNode.capture(area, limit: 2)?.root.first {
            $0.subrole == "AXApplicationLog" || $0.subrole == "AXApplicationDialog" || ($0.role == "AXTextArea" && $0.label == "Message")
        } != nil
    }
}

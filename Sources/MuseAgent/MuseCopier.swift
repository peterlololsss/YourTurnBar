import ApplicationServices
import AXKit
import Foundation

/// Copies Muse's page. With the window closed macOS runs the page at background priority, so on a busy
/// Mac every single request can take long. Most of the page is old conversation that no longer changes:
/// those blocks are read once and then kept.
struct MuseCopier {
    /// One block of the conversation that has not been read yet.
    struct Block {
        var id: UInt64?
        var capture: (_ limit: TimeInterval) -> AXCapture?
    }
    /// Where the page comes from. Replaceable for tests.
    struct Reader {
        /// The page without the blocks of the conversation.
        var frame: (_ limit: TimeInterval) -> AXCapture?
        /// nil if the conversation does not answer.
        var blocks: (_ log: AXNode) -> [Block]?
    }

    /// The last blocks can still change (answer being written, cards, "Try again").
    static let live = 16
    private var kept: [UInt64: AXNode] = [:]

    mutating func forget() { kept = [:] }

    /// nil if the page does not answer at all.
    mutating func copy(_ area: AXElement, limit: TimeInterval) -> AXCapture? { copy(Reader(area), limit: limit) }

    mutating func copy(_ reader: Reader, limit: TimeInterval) -> AXCapture? {
        let end = Date().addingTimeInterval(limit)
        guard var capture = reader.frame(limit) else { return nil }
        guard let log = capture.root.first(where: { $0.subrole == "AXApplicationLog" }) else { return capture }
        guard let blocks = reader.blocks(log) else {
            capture.isComplete = false
            return capture
        }
        var children: [AXNode] = []
        var keep: [UInt64: AXNode] = [:]
        for (index, block) in blocks.enumerated() {
            let isOld = index < blocks.count - Self.live
            if isOld, let id = block.id, let node = kept[id] {
                keep[id] = node
                children.append(node)
                continue
            }
            guard let copy = block.capture(max(0.01, end.timeIntervalSinceNow)), copy.isComplete else {
                // What was read so far is kept, so the next attempt gets further.
                capture.isComplete = false
                break
            }
            if isOld, let id = block.id, Self.mayKeep(copy.root) { keep[id] = copy.root }
            children.append(copy.root)
        }
        if capture.isComplete { kept = keep } else { kept.merge(keep) { $1 } }
        capture.root = capture.root.replacingLog(with: children)
        return capture
    }

    /// Only plain text with the usual tools. A block with a control of its own may be a card.
    static func mayKeep(_ block: AXNode) -> Bool {
        !block.all.contains { node in
            node.isBusy || node.subrole.hasPrefix("AXApplication")
                || (node.role == "AXButton" && !MuseRecognizer.toolLabels.contains(node.label))
        }
    }
}

private extension MuseCopier.Reader {
    init(_ area: AXElement) {
        frame = { AXNode.capture(area, limit: $0, prune: { $0.subrole == "AXApplicationLog" }) }
        blocks = { log in
            guard let element = log.element, let list = element.read("AXChildren").value as? [AnyObject] else { return nil }
            return list.filter { CFGetTypeID($0) == AXUIElementGetTypeID() }.map {
                let block = AXElement(raw: $0 as! AXUIElement, timeout: element.timeout)
                return MuseCopier.Block(id: block.token?.element) { AXNode.capture(block, limit: $0) }
            }
        }
    }
}

extension AXNode {
    func replacingLog(with blocks: [AXNode]) -> AXNode {
        var node = self
        if node.subrole == "AXApplicationLog" {
            node.children = blocks
        } else {
            node.children = node.children.map { $0.replacingLog(with: blocks) }
        }
        return node
    }
}

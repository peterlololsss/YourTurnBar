import ApplicationServices
import Foundation

/// A copied piece of an Accessibility tree. Drivers recognise messages, cards and controls on this
/// value type, so their recognisers can be tested with trees built by hand.
public struct AXNode: Equatable, Sendable {
    public var role: String
    public var subrole: String
    /// Description, or the title if there is no description.
    public var label: String
    /// AXValue, if it is text.
    public var text: String
    public var identifier: String
    public var isEnabled: Bool
    public var isBusy: Bool
    public var size: CGSize
    public var children: [AXNode]
    /// nil in tests.
    public var element: AXElement?
    public var link: URL?
    public var headingLevel: Int?

    public init(
        _ role: String, subrole: String = "", label: String = "", text: String = "", identifier: String = "",
        isEnabled: Bool = true, isBusy: Bool = false, size: CGSize = .zero, children: [AXNode] = [],
        element: AXElement? = nil, link: URL? = nil, headingLevel: Int? = nil
    ) {
        self.role = role
        self.subrole = subrole
        self.label = label
        self.text = text
        self.identifier = identifier
        self.isEnabled = isEnabled
        self.isBusy = isBusy
        self.size = size
        self.children = children
        self.element = element
        self.link = link
        self.headingLevel = headingLevel
    }

    /// This node and everything below it, in reading order.
    public var all: [AXNode] {
        var result: [AXNode] = []
        func add(_ node: AXNode) {
            result.append(node)
            node.children.forEach(add)
        }
        add(self)
        return result
    }

    public func first(where matches: (AXNode) -> Bool) -> AXNode? {
        if matches(self) { return self }
        for child in children { if let hit = child.first(where: matches) { return hit } }
        return nil
    }
}

public struct AXCapture: Sendable {
    public var root: AXNode
    /// False if a limit was hit or an element stopped answering. Then a missing card or message
    /// must be reported as "cannot read", not as "nothing there".
    public var isComplete: Bool
}

extension AXNode {
    private static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXDescriptionAttribute, kAXTitleAttribute,
        kAXValueAttribute, kAXIdentifierAttribute, kAXEnabledAttribute, kAXElementBusyAttribute,
        kAXSizeAttribute, kAXChildrenAttribute, kAXURLAttribute,
    ]

    /// Copies the tree below `root`. nil if the root itself does not answer.
    /// `prune` returns true for elements whose children are not wanted.
    public static func capture(
        _ root: AXElement, maxDepth: Int = 60, maxNodes: Int = 20_000, limit: TimeInterval = 5,
        isCancelled: () -> Bool = { false },
        childLimit: (AXNode) -> Int? = { _ in nil },
        orderChildren: ((AXNode, [AXElement]) -> [AXElement])? = nil,
        prune: (AXNode) -> Bool = { _ in false }
    ) -> AXCapture? {
        let end = ProcessInfo.processInfo.systemUptime + limit
        var count = 0
        var isComplete = true

        func copy(_ element: AXElement, _ depth: Int) -> AXNode? {
            guard count < maxNodes, ProcessInfo.processInfo.systemUptime < end, !isCancelled() else {
                isComplete = false
                return nil
            }
            count += 1
            guard let (values, allAnswered) = readAll(element), let role = values[0] as? String else {
                isComplete = false
                return nil
            }
            if !allAnswered { isComplete = false }
            func text(_ index: Int) -> String { values[index] as? String ?? "" }
            var size = CGSize.zero
            if let value = values[8], CFGetTypeID(value) == AXValueGetTypeID() {
                AXValueGetValue(value as! AXValue, .cgSize, &size)
            }
            let description = text(2)
            var node = AXNode(
                role, subrole: text(1), label: description.isEmpty ? text(3) : description, text: text(4),
                identifier: text(5), isEnabled: values[6] as? Bool ?? true,
                isBusy: values[7] as? Bool ?? false, size: size, element: element,
                link: role == "AXLink" ? values[10] as? URL : nil,
                headingLevel: role == "AXHeading" ? values[4] as? Int : nil)
            guard !prune(node) else { return node }
            let below = values[9] as? [AXUIElement] ?? []
            if depth >= maxDepth {
                if !below.isEmpty { isComplete = false }
                return node
            }
            if let orderChildren {
                let children = below.map { AXElement(raw: $0, timeout: element.timeout) }
                let ordered = orderChildren(node, children)
                let selected = childLimit(node).map { ordered.suffix(max(0, $0)) } ?? ordered[...]
                node.children = selected.compactMap { copy($0, depth + 1) }
            } else {
                let selected = childLimit(node).map { below.suffix(max(0, $0)) } ?? below[...]
                node.children = selected.compactMap { copy(AXElement(raw: $0, timeout: element.timeout), depth + 1) }
            }
            return node
        }

        guard let node = copy(root, 0) else { return nil }
        return AXCapture(root: node, isComplete: isComplete)
    }

    /// One round trip for all attributes. Missing ones are nil. `allAnswered` is false if a value is
    /// missing because the element died or did not answer in time, not because it has none.
    private static func readAll(_ element: AXElement) -> (values: [AnyObject?], allAnswered: Bool)? {
        var allAnswered = true
        func note(_ code: AXCode) { if code.isTimeout || code.rawValue == -25202 { allAnswered = false } }
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(element.raw, attributes as CFArray, [], &values)
        guard error == .success, let list = values as? [AnyObject], list.count == attributes.count else {
            // Gone or not answering: asking ten more times would only cost ten more timeouts.
            if error == .cannotComplete || error == .invalidUIElement { return nil }
            // Some elements refuse the combined call. Ask one by one.
            let single = attributes.map { name -> AnyObject? in
                let answer = element.read(name)
                note(answer.code)
                return answer.value
            }
            return single[0] == nil ? nil : (single, allAnswered)
        }
        let known = list.map { value -> AnyObject? in
            // A missing attribute comes back as an AXValue that holds an error.
            guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError else { return value }
            var reason = AXError.success
            AXValueGetValue(value as! AXValue, .axError, &reason)
            note(AXCode(reason))
            return nil
        }
        return (known, allAnswered)
    }
}

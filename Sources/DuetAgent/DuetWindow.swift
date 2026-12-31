import AgentCore
import AppKit
import AXKit
import Foundation

/// The conversation pane of one channel, independently of the native status item.
struct DuetWindow {
    static let bundleID = "com.anthropic.aibo.macOS"
    let window: AXElement
    let pane: AXNode
    let transcript: AXNode
    let composer: AXElement?
    /// The value belongs to the same channel before and after capturing the transcript.
    let composerDraft: String?
    let history: DuetHistory
    let hasVisualOrder: Bool
    let modalPermissions: [ActionCard]
    var permissionRequests: [ActionCard] {
        var seen = Set<String>()
        return (modalPermissions + history.permissionRequests).filter { seen.insert($0.id).inserted }
    }
    var messages: [ObservedMessage] { history.messages }

    enum Failure: Error {
        case notRunning, noPermission, channelUnavailable, interfaceChanged, timedOut

        var action: AgentFailure {
            switch self {
            case .notRunning: return AgentFailure(.notRunning)
            case .noPermission: return AgentFailure(.noPermission)
            case .channelUnavailable: return AgentFailure(.cannotRead)
            case .interfaceChanged: return AgentFailure(.controlNotFound)
            case .timedOut: return AgentFailure(.timedOut)
            }
        }
    }

    static func read(channel: String, includeHistory: Bool = true) -> Result<Self, Failure> {
        guard AXElement.isTrusted else { return .failure(.noPermission) }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
        guard apps.count == 1, let app = apps.first else { return .failure(.notRunning) }
        let windows = AXElement.application(app.processIdentifier, timeout: 0.4).readElements("AXWindows")
        guard windows.code.isSuccess else {
            return .failure(windows.code.isTimeout ? .timedOut : .channelUnavailable)
        }
        let matches = windows.elements.filter { isChannel($0, channel: channel) }
        guard matches.count == 1, let window = matches.first else { return .failure(.channelUnavailable) }
        // Read the channel chrome separately from its messages. The sidebar has an outline,
        // and so do some task cards inside the message list.
        guard
            let shell = AXNode.capture(
                window, maxDepth: 30, maxNodes: 450, limit: 1.5,
                isCancelled: { Task.isCancelled },
                prune: {
                    ["AXOutline", "AXToolbar", "AXTable"].contains($0.role) || isTranscript($0)
                }), shell.isComplete
        else { return .failure(.timedOut) }
        let modalPermissions = shell.root.all.filter(DuetPermission.isDialog).compactMap { DuetPermission.card(in: $0) }
        func modalOnly() -> Result<Self, Failure>? {
            guard !modalPermissions.isEmpty, isChannel(window, channel: channel) else { return nil }
            var history = DuetHistory(rows: [], working: false)
            history.hasUnreadRows = true
            return .success(
                Self(
                    window: window, pane: shell.root, transcript: shell.root, composer: nil, composerDraft: nil,
                    history: history, hasVisualOrder: false, modalPermissions: modalPermissions))
        }
        guard
            let pane = shell.root.all.only(where: { node in
                node.role == "AXGroup" && node.children.contains(where: isTranscript)
            }), let list = pane.children.only(where: isTranscript)
        else { return modalOnly() ?? .failure(.interfaceChanged) }
        let input = controls(in: pane).filter { $0.role == "AXTextArea" && $0.identifier == "chat-input" }
        let composer = input.first?.element
        guard input.count < 2 else { return .failure(.interfaceChanged) }
        let working = isWorking(pane)
        guard working || composer != nil || !modalPermissions.isEmpty else { return .failure(.interfaceChanged) }
        // A navigation during capture must not pair the new transcript with the old window title.
        guard isChannel(window, channel: channel),
            composer.map({ isComposer($0.label, channel: channel) }) ?? (working || !modalPermissions.isEmpty)
        else {
            return .failure(.channelUnavailable)
        }
        let draftBefore = composer?.text
        let transcript: AXNode
        var hasVisualOrder = false
        if includeHistory {
            guard let element = list.element else { return .failure(.interfaceChanged) }
            func capture(_ tail: Int, limit: TimeInterval) -> AXCapture? {
                let orderDeadline = ProcessInfo.processInfo.systemUptime + limit / 2
                return AXNode.capture(
                    element, maxDepth: 27, maxNodes: 900, limit: limit,
                    isCancelled: { Task.isCancelled },
                    childLimit: { $0.element == element ? tail : nil },
                    orderChildren: { node, children in
                        guard node.element == element else { return children }
                        let positions = children.map { child in
                            Task.isCancelled || ProcessInfo.processInfo.systemUptime >= orderDeadline ? nil : child.position
                        }
                        guard let order = visualOrder(positions) else {
                            hasVisualOrder = false
                            return children
                        }
                        hasVisualOrder = true
                        return order.map { children[$0] }
                    })
            }
            let preferred = capture(80, limit: 1.5)
            let recent = preferred?.isComplete == true || Task.isCancelled ? preferred : capture(20, limit: 1.2)
            guard let recent, recent.isComplete, isTranscript(recent.root) else { return modalOnly() ?? .failure(.timedOut) }
            transcript = recent.root
            hasVisualOrder = hasVisualOrder && positionsIncrease(in: transcript.children)
        } else {
            transcript = list
        }
        guard let history = readMessages(in: transcript, working: working || transcript.isBusy) else { return .failure(.timedOut) }
        let draftAfter = composer?.text
        guard isChannel(window, channel: channel),
            composer.map({ isComposer($0.label, channel: channel) }) ?? (working || !modalPermissions.isEmpty)
        else {
            return .failure(.channelUnavailable)
        }
        return .success(
            Self(
                window: window, pane: pane, transcript: transcript, composer: composer,
                composerDraft: stableDraft(before: draftBefore, after: draftAfter),
                history: history, hasVisualOrder: hasVisualOrder, modalPermissions: modalPermissions))
    }

    // The native scroll area enumerates onscreen rows before some earlier, offscreen rows.
    static func visualOrder(_ positions: [CGPoint?]) -> [Int]? {
        let located = positions.compactMap { $0 }
        guard located.count == positions.count, located.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        return located.indices.sorted {
            let a = located[$0], b = located[$1]
            return (a.y, a.x, $0) < (b.y, b.x, $1)
        }
    }

    static func positionsIncrease(in rows: [AXNode]) -> Bool {
        let positions = rows.compactMap { messagePosition($0.label).flatMap(Int.init) }
        return zip(positions, positions.dropFirst()).allSatisfy { $0.0 < $0.1 }
    }

    private static func isTranscript(_ node: AXNode) -> Bool { node.role == "AXScrollArea" && node.label == "Messages" }

    static func isChannel(_ window: AXElement, channel: String) -> Bool {
        window.subrole == "AXStandardWindow" && window.string("AXTitle")?.caseInsensitiveCompare(channel) == .orderedSame
    }

    static func isComposer(_ label: String, channel: String) -> Bool {
        // Everything has its own composer label, but only in its exact window.
        let text = label.replacingOccurrences(of: "\u{2060}", with: "")
        if channel.lowercased() == "everything", text == "Message Claude Duet" { return true }
        return text.caseInsensitiveCompare("Message #" + channel) == .orderedSame
    }

    func stillInChannel(_ channel: String) -> Bool {
        Self.isChannel(window, channel: channel) && composer.map { Self.isComposer($0.label, channel: channel) } == true
    }

    static func stableDraft(before: String?, after: String?) -> String? {
        before == after ? after : nil
    }

    /// Check the native editor again immediately before changing it or navigating away.
    func currentDraft(in channel: String) -> String? {
        guard stillInChannel(channel), let value = composer?.text, stillInChannel(channel) else { return nil }
        return value
    }

    var sendButton: AXElement? {
        Self.controls(in: pane).only { $0.role == "AXButton" && $0.label == "Send" }?.element
    }

    var working: Bool { Self.isWorking(pane, transcript: transcript) }

    private static func controls(in pane: AXNode) -> [AXNode] {
        pane.children.filter { $0.role == "AXGroup" }.flatMap(\.all)
    }

    static func isWorking(_ pane: AXNode, transcript: AXNode? = nil) -> Bool {
        pane.isBusy || transcript?.isBusy == true || pane.children.contains { isTranscript($0) && $0.isBusy }
            || controls(in: pane).contains { $0.role == "AXButton" && ["Stop", "Stop generating", "Stop response"].contains($0.label) }
    }

    private static func readMessages(in transcript: AXNode, working: Bool) -> DuetHistory? {
        let end = ProcessInfo.processInfo.systemUptime + 1.5
        var rows: [DuetHistory.Row] = []
        for node in transcript.children.reversed() {
            guard !Task.isCancelled else { return nil }
            if ProcessInfo.processInfo.systemUptime >= end { break }
            let needsActions =
                ["AXStaticText", "AXTextArea", "AXButton"].contains(node.role) || DuetHistory.Row.isDecorationCandidate(node)
            rows.append(DuetHistory.Row(node: node, actions: needsActions ? node.element?.actions ?? [] : []))
        }
        var history = DuetHistory(rows: rows.reversed(), working: working)
        if rows.count < transcript.children.count { history.hasUnreadRows = true }
        return history
    }

    var question: DuetQuestion? {
        guard permissionRequests.isEmpty else { return nil }
        // Suggested replies are a separate hosting group at the end of the transcript.
        // A toolbar, attachment, or permission button is never a suggested reply.
        let rows = transcript.children
        func decoration(_ node: AXNode) -> Bool {
            history.usageFooterNodes.contains(node)
                || DuetHistory.Row.isDecoration(node, actions: { node.element?.actions ?? [] })
        }
        guard let end = rows.lastIndex(where: { !decoration($0) }),
            let preceding = rows[..<end].last(where: { !decoration($0) })
        else { return nil }
        let host = rows[end]
        guard host.role == "AXGroup", host.subrole == "AXHostingView", host.children.count == 1,
            let group = host.children.first, let groupElement = group.element,
            let labels = Self.suggestedReplies(group)
        else { return nil }
        guard preceding.role == "AXStaticText", let precedingElement = preceding.element,
            let position = Self.messagePosition(preceding.label),
            let turn = rows[..<end].last(where: { Self.userText($0.label) != nil }),
            let turnText = Self.userText(turn.label)
        else { return nil }
        let prompt: AXElement?
        if Self.userText(preceding.label) != nil {
            // Duet can return the choices by themselves, without a separate question bubble.
            prompt = nil
        } else {
            guard !preceding.text.isEmpty, Self.hasAction("Report Content", precedingElement.actions) else { return nil }
            prompt = precedingElement
        }
        let buttons = group.children.compactMap(\.element)
        guard buttons.count == labels.count,
            buttons.allSatisfy({ $0.string("AXHelp") == "Sends it as your reply" && $0.actions.contains("AXPress") })
        else { return nil }
        let options = zip(labels, buttons).enumerated().map { index, pair in
            CardOption(id: String(index), label: pair.0, role: .choice, isEnabled: pair.1.isEnabled == true)
        }
        return DuetQuestion(
            group: groupElement, preceding: precedingElement, precedingPosition: position,
            text: prompt == nil ? "" : preceding.text,
            turnKey: [position, turn.text, turnText],
            turn: Int(position).map { DuetTurn(position: $0, transcript: history.turnRows) },
            options: options, buttons: buttons)
    }

    static func suggestedReplies(_ group: AXNode) -> [String]? {
        let buttons = group.children
        guard group.role == "AXGroup", !buttons.isEmpty,
            buttons.allSatisfy({ $0.role == "AXButton" && !$0.label.isEmpty })
        else { return nil }
        let labels = buttons.map(\.label)
        guard Set(labels).count == labels.count,
            group.label == "Answer with one click: " + labels.joined(separator: ", ")
        else { return nil }
        return labels
    }

    static func userText(_ description: String) -> String? {
        // Duet exposes the user message and its position in AXDescription. AXValue is the clock time.
        guard description.hasPrefix("You: "), let separator = description.range(of: ", ", options: .backwards),
            separator.lowerBound > description.index(description.startIndex, offsetBy: 5),
            messagePosition(description) != nil
        else { return nil }
        return String(description[description.index(description.startIndex, offsetBy: 5)..<separator.lowerBound])
    }

    static func messagePosition(_ description: String) -> String? {
        messagePositionParts(description)?.first.map(String.init)
    }

    static func isLastMessage(_ description: String) -> Bool {
        guard let parts = messagePositionParts(description), let first = parts.first, let last = parts.last else { return false }
        return first == last
    }

    private static func messagePositionParts(_ description: String) -> [Substring]? {
        guard let match = description.range(of: #", [0-9]+ of [0-9]+$"#, options: .regularExpression) else { return nil }
        return description[match].dropFirst(2).split(separator: " of ")
    }

    static func hasAction(_ name: String, _ actions: [String]) -> Bool {
        actions.contains { $0.hasPrefix("Name:" + name + "\n") }
    }
}

struct DuetQuestion {
    let group: AXElement
    let preceding: AXElement
    let precedingPosition: String
    let text: String
    let turnKey: [String]
    let turn: DuetTurn?
    let options: [CardOption]
    let buttons: [AXElement]

    func stillFollowsSameMessage() -> Bool {
        guard DuetWindow.messagePosition(preceding.label) == precedingPosition else { return false }
        if text.isEmpty { return DuetWindow.userText(preceding.label) == turnKey.last }
        return preceding.text == text
    }
}

private extension Array {
    func only(where matches: (Element) -> Bool) -> Element? {
        let matches = filter(matches)
        return matches.count == 1 ? matches.first : nil
    }
}

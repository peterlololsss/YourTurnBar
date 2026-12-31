import AgentCore
import AXKit
import Foundation

struct DuetHistory {
    struct Row {
        let node: AXNode
        let actions: [String]

        func has(_ action: String) -> Bool { DuetWindow.hasAction(action, actions) }

        var isDecoration: Bool { Self.isDecoration(node, actions: { actions }) }

        var isCompletedText: Bool {
            has("Report Content") && has("Share") && has("Reply") && !node.text.isEmpty
        }

        var isCodeBody: Bool { node.role == "AXTextArea" && node.identifier.isEmpty && isCompletedText }

        var linkBlock: MessageBlock? {
            guard node.role == "AXLink", node.children.isEmpty, !node.isBusy,
                DuetWindow.messagePosition(node.label) == nil
            else { return nil }
            let title = node.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let words = title.isEmpty ? value : title
            guard !words.isEmpty else { return nil }
            return .paragraph([MessageSpan(words, link: node.link)])
        }

        var isProvisionalReply: Bool {
            guard actions.isEmpty, node.children.isEmpty else { return false }
            if node.role == "AXStaticText", DuetWindow.isLastMessage(node.label) { return true }
            return ["AXStaticText", "AXUnknown"].contains(node.role) && node.label.isEmpty && node.text.isEmpty
        }

        var isCopyCode: Bool {
            node.role == "AXButton" && node.children.isEmpty && node.text.isEmpty
                && node.label.caseInsensitiveCompare("Copy code") == .orderedSame && actions == ["AXPress"]
        }

        static func isDecorationCandidate(_ node: AXNode) -> Bool {
            guard node.children.isEmpty, !node.isBusy, DuetWindow.messagePosition(node.label) == nil else { return false }
            let words = Set([node.label, node.text].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            if ["AXHeading", "AXStaticText", "AXSeparator"].contains(node.role), words.count == 1, let title = words.first {
                if ["New", "New messages", "New replies", "新消息"].contains(title) { return true }
                // A date header is exposed as a heading or as a static text row with AXPress.
                let clock = #"[, ]+[0-9]{1,2}:[0-9]{2}[ \u00a0\u202f]*[AP]M$"#
                let day = title.replacingOccurrences(of: clock, with: "", options: .regularExpression)
                if ["Today", "Yesterday", "今天", "昨天"].contains(day) { return true }
                let date =
                    #"^(?:(?:Mon(?:day)?|Tue(?:sday)?|Wed(?:nesday)?|Thu(?:rsday)?|Fri(?:day)?|Sat(?:urday)?|Sun(?:day)?),? )?(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?) [0-9]{1,2}(?:, [0-9]{4})?$"#
                if day.range(of: date, options: .regularExpression) != nil
                    || day.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil
                {
                    return true
                }
            }
            return words.isEmpty
                && (["AXHeading", "AXSeparator"].contains(node.role)
                    || ["AXGroup", "AXStaticText"].contains(node.role) && node.identifier.isEmpty && node.subrole.isEmpty
                        && (node.role != "AXGroup" || node.size.height <= 12))
        }

        static func isDecoration(_ node: AXNode, actions: () -> [String]) -> Bool {
            guard isDecorationCandidate(node) else { return false }
            return actions().allSatisfy {
                $0 == "AXPress" && (node.role == "AXHeading" || node.role == "AXStaticText" && (!node.label.isEmpty || !node.text.isEmpty))
            }
        }

        var suggestedReplies: [String]? {
            guard node.role == "AXGroup", node.subrole == "AXHostingView", node.children.count == 1, let group = node.children.first else {
                return nil
            }
            return DuetWindow.suggestedReplies(group)
        }
    }

    var messages: [ObservedMessage] = []
    var turnRows: [DuetTurn.Row] = []
    var hasUnreadRows = false
    var replyLabels: [String] = []
    var hasReplyControls: Bool { !replyLabels.isEmpty }
    var hasUnverifiedControls = false
    var permissionRequests: [ActionCard] = []
    var references: [ActionCard] = []
    private(set) var usageFooterNodes: [AXNode] = []
    private(set) var lastMessageIsAtEnd = false

    init(rows: [Row], working: Bool) {
        let usage = Self.usageFooter(in: rows)
        let lastContent = rows.indices.last { index in
            usage?.indices.contains(index) != true && !rows[index].isDecoration && !rows[index].isCopyCode
        }
        if let usage {
            usageFooterNodes = rows[usage.indices].map(\.node)
        }
        let lastUser = rows.lastIndex { $0.node.role == "AXStaticText" && DuetWindow.userText($0.node.label) != nil } ?? -1
        var detailOwner: Int?
        var linkBlocks: [MessageBlock] = []
        var hasPositionedReply = false
        for (index, row) in rows.enumerated() {
            let node = row.node
            if let usage, usage.indices.contains(index) {
                if index == usage.indices.upperBound {
                    addReference(Self.reference(title: "Duet usage", blocks: [.paragraph([MessageSpan(usage.notice)])]))
                }
                continue
            }
            if row.isDecoration {
                detailOwner = nil
                hasPositionedReply = false
                continue
            }
            if let labels = row.suggestedReplies {
                if index == lastContent { replyLabels = labels }
                detailOwner = nil
                hasPositionedReply = false
                continue
            }
            if let permission = DuetPermission.card(in: node) ?? DuetPermission.statusCard(node, actions: row.actions) {
                if !permissionRequests.contains(where: { $0.id == permission.id }) { permissionRequests.append(permission) }
                hasUnverifiedControls = true
                detailOwner = nil
                hasPositionedReply = false
                continue
            }
            if row.isCopyCode {
                let hasBody = rows.indices.contains(index + 1) && rows[index + 1].isCodeBody
                if !hasBody && index > lastUser && index > (lastContent ?? -1) { hasUnverifiedControls = true }
                continue
            }
            if node.role == "AXStaticText", let text = DuetWindow.userText(node.label) {
                append(text, author: .user, label: node.label)
                detailOwner = nil
                hasPositionedReply = false
                continue
            }
            // A provisional reply lacks the completed message's actions.
            if node.role == "AXStaticText", row.isCompletedText {
                if !node.isBusy, !working || index != lastContent {
                    append(node.text, author: .agent, label: node.label)
                    hasPositionedReply = hasPositionedReply || DuetWindow.messagePosition(node.label) != nil
                    detailOwner = hasPositionedReply ? messages.indices.last : nil
                } else {
                    if !working { hasUnreadRows = true }
                    detailOwner = nil
                    hasPositionedReply = false
                }
                continue
            }
            if row.isCodeBody {
                if !node.isBusy, !working || index != lastContent {
                    let code = MessageBlock.code(node.text, language: nil)
                    if let detailOwner {
                        addDetail(code, to: detailOwner)
                    } else {
                        addReference(Self.reference(title: "Code block", blocks: [code]))
                    }
                } else if !working {
                    hasUnreadRows = true
                }
                continue
            }
            if let link = row.linkBlock {
                if let detailOwner { addDetail(link, to: detailOwner) }
                if !linkBlocks.contains(link) { linkBlocks.append(link) }
                continue
            }
            detailOwner = nil
            hasPositionedReply = false
            if working, index == lastContent, row.isProvisionalReply { continue }
            if let context = Self.visibleContext(row) {
                addReference(context)
                if index > lastUser && Self.needsReview(row) { hasUnverifiedControls = true }
            } else {
                hasUnreadRows = true
            }
        }
        if !linkBlocks.isEmpty {
            // Duet can expose links whose owning reply is outside YourTurnBar's stored history.
            addReference(Self.reference(title: "Duet links", blocks: linkBlocks), idPrefix: "duet-transcript-links")
        }
    }

    /// A usage notice and its link are sibling rows at the end of the native Messages scroll area.
    /// Neither participates in the chat or its reply controls.
    private static func usageFooter(in rows: [Row]) -> (indices: ClosedRange<Int>, notice: String)? {
        guard let last = rows.lastIndex(where: { !$0.isDecoration }), last > rows.startIndex else { return nil }
        let indices = (last - 1)...last
        let pair = rows[indices]
        guard pair.allSatisfy({ !$0.node.isBusy && $0.node.children.isEmpty && $0.node.identifier.isEmpty }),
            let button = pair.first(where: { $0.node.role == "AXButton" }),
            button.node.label == "See usage", button.node.text.isEmpty, button.actions == ["AXPress"],
            let line = pair.first(where: { $0.node.role == "AXStaticText" }), line.actions.isEmpty
        else { return nil }
        let notice = (line.node.text.isEmpty ? line.node.label : line.node.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^You['’]ve used ([0-9]{1,2}|100)% of your weekly limit\.?$"#
        guard notice.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return (indices, notice)
    }

    private mutating func append(_ text: String, author: MessageAuthor, label: String) {
        messages.append(ObservedMessage(text: text, author: author, retainsLayoutWhenMissing: author == .agent))
        if let position = DuetWindow.messagePosition(label).flatMap(Int.init) {
            lastMessageIsAtEnd = DuetWindow.isLastMessage(label)
            turnRows.append(DuetTurn.Row(position: position, text: text, isUser: author == .user))
        }
    }

    private mutating func addDetail(_ block: MessageBlock, to owner: Int) {
        var blocks = messages[owner].layout?.blocks ?? [.paragraph([MessageSpan(messages[owner].text)])]
        blocks.append(block)
        messages[owner].layout = MessageLayout(blocks)
    }

    private mutating func addReference(_ card: ActionCard, idPrefix: String = "duet-reference") {
        var card = card
        let occurrences = references.filter { $0.baseFingerprint == card.baseFingerprint }.count
        card.id = "\(idPrefix).\(card.baseFingerprint).\(occurrences)"
        references.append(card)
    }

    static func reference(title: String, blocks: [MessageBlock]) -> ActionCard {
        let layout = MessageLayout(blocks)
        return ActionCard(
            id: "duet-reference", kind: .reference, title: title, body: layout.copyText,
            options: [], staysAfterAnswer: false, bodyLayout: layout)
    }

    /// These rows belong to the selected transcript. Show their exposed content without treating
    /// the controls as replies or a task card as the completion of a chat turn.
    private static func visibleContext(_ row: Row) -> ActionCard? {
        let node = row.node
        guard !node.isBusy, DuetWindow.messagePosition(node.label) == nil else { return nil }
        let nodes: [AXNode]
        if node.role == "AXGroup", node.subrole == "AXHostingView" {
            nodes = node.all
        } else if ["AXStaticText", "AXHeading", "AXSeparator"].contains(node.role) {
            nodes = [node]
        } else {
            return nil
        }
        var seen = Set<String>()
        var blocks: [MessageBlock] = []
        for piece in nodes where ["AXHeading", "AXSeparator", "AXStaticText", "AXImage", "AXLink", "AXButton"].contains(piece.role) {
            let words = (piece.text.isEmpty ? piece.label : piece.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty, piece.role != "AXButton" || !utility(words), seen.insert(words).inserted else { continue }
            let spans = [MessageSpan(words, link: piece.link)]
            if piece.role == "AXHeading" {
                blocks.append(.heading(spans, level: piece.headingLevel ?? 3))
            } else {
                blocks.append(.paragraph(spans))
            }
        }
        guard !blocks.isEmpty else { return nil }
        let title = node.role == "AXStaticText" ? "Duet notice" : "Duet details"
        return reference(title: title, blocks: blocks)
    }

    private static func utility(_ label: String) -> Bool {
        ["copy", "copy code", "copy link", "share", "close", "show more", "show less"].contains(label.lowercased())
    }

    private static func needsReview(_ row: Row) -> Bool {
        if ["AXHeading", "AXSeparator"].contains(row.node.role) { return true }
        if row.node.role == "AXStaticText" { return !row.actions.isEmpty }
        let documentControls = Self.documentViewerControls(row.node)
        return row.node.all.contains {
            ["AXButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea", "AXSecureTextField"].contains($0.role)
                && $0.isEnabled && !utility($0.label) && !documentControls.contains($0)
        }
    }

    /// Duet puts the document's toolbar next to its scrollable outline, inside the same reference row.
    /// The same labels elsewhere could belong to suggested replies or a different control group.
    private static func documentViewerControls(_ node: AXNode) -> [AXNode] {
        guard node.role == "AXGroup", node.subrole == "AXHostingView",
            node.children.contains(where: { child in
                child.role == "AXScrollArea" && child.children.contains { $0.role == "AXOutline" }
            })
        else { return [] }
        let buttons = node.children.filter { $0.role == "AXButton" && $0.children.isEmpty }
        let labels = Set(buttons.map(\.label))
        guard buttons.count == 3, labels == ["Full screen", "Zoom in", "Zoom out"] else { return [] }
        return buttons
    }

    /// Release depends on a settled reply at the end and the absence of any unexplained item.
    var releaseReply: ObservedMessage? {
        guard lastMessageIsAtEnd, !hasUnreadRows, !hasUnverifiedControls, !hasReplyControls,
            let last = messages.last, last.author == .agent
        else { return nil }
        return last
    }
}

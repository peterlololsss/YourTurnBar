import AgentCore
import AXKit
import CoreGraphics
import Foundation

/// One row of the conversation. An answer can take several rows, and each stays a message of its own: a
/// row that was reported while the next one was still being written must not come back with other words.
struct GeminiTurn: Equatable {
    var author: MessageAuthor
    var text: String
    /// Element id of the row. nil if there is none, as in tests.
    var id: UInt64?
    var layout: MessageLayout? = nil
}

struct GeminiCard {
    var card: ActionCard
    /// `CardOption.id` → button.
    var options: [String: AXNode] = [:]
    /// Only there once an option is selected.
    var submit: AXNode?
    /// "Show details". Approves nothing.
    var disclosure: AXNode?
    /// Text that the user wrote into the card's own field. `Submit` would send it as well.
    var hasDraft = false
}

struct GeminiPage {
    enum Composer: Equatable { case missing, holds(String) }
    /// The element that everything was looked for in. False: this is not the Agent page (any more).
    var isAgentPage = false
    /// nil = no conversation list.
    var turns: [GeminiTurn]?
    var composer = Composer.missing
    var composerNode: AXNode?
    var sendButtons: [AXNode] = []
    var isWorking = false
    var cards: [GeminiCard] = []
    /// Buttons of the current turn that have no known meaning. Only Gemini can take them. See `GeminiHandOffs`.
    var handOffs: [ActionCard] = []
    /// A sheet of Gemini covers the page: sign-in, payment, permission.
    var hasSheet = false
    var hasFailedMessage = false
    var hasPendingConfirmation = false
    /// So many turns stand above the last open card. They are finished, even if Gemini is still busy.
    var turnsAboveCard = 0

    /// Send is there, but no text: a file of the user waits to be sent.
    var hasAttachment: Bool { composer == .holds("") && !sendButtons.isEmpty }
    /// Something of the user's waits in the input.
    var hasDraft: Bool {
        if case .holds(let text) = composer, !text.isEmpty { return true }
        return hasAttachment
    }

    /// Which expected part is missing, for `.interfaceChanged(code:)`.
    var missingPart: String? {
        if !isAgentPage { return "area" }
        if turns == nil { return "list" }
        return composer == .missing ? "composer" : nil
    }
}

/// Turns a copy of Gemini's Agent page into what the backend needs. Pure. Shapes measured on Gemini
/// 1.159.5, except for approvals: those are known only from the texts inside the app.
enum GeminiRecognizer {
    static let spark = "your_gemini_presence_spark"
    static let listSubrole = "AXOpaqueProviderList"
    private static let sendButton = "your_gemini_send_button", stopButton = "your_gemini_stop_button"
    private static let confirmation = "remy_confirmation_card"
    private static let typing = "your_gemini_typing_indicator", thumbsUp = "your_gemini_reply_reaction_thumbs_up"
    private static let sheets: Set<String> = [
        "your_gemini_pending_input_sheet", "your_gemini_remy_authorization_modal",
        "your_gemini_payment_authorization_sheet",
    ]

    /// `area`: the parent of the spark. `process`: makes card ids unique across restarts of Gemini.
    static func read(
        _ area: AXNode, process: String, hasSheet: Bool = false,
        format: (AXNode, UInt64?) -> MessageLayout? = { row, _ in GeminiMessageLayout.make(row.text, links: GeminiMessageLayout.links(row))
        },
        id: (AXNode) -> UInt64? = { $0.element?.token?.element }
    ) -> GeminiPage {
        var page = GeminiPage()
        page.isAgentPage = area.children.contains { $0.identifier == spark }
        page.hasSheet = hasSheet || area.first { $0.role == "AXSheet" || sheets.contains($0.identifier) } != nil
        page.sendButtons = area.children.filter { $0.identifier == sendButton }
        page.isWorking = area.children.contains { $0.identifier == stopButton }

        let scrolls = area.children.filter { $0.role == "AXScrollArea" }
        let boxes = scrolls.flatMap(\.children).filter { $0.role == "AXTextArea" }
        if boxes.count == 1 {
            page.composer = .holds(boxes[0].text)
            page.composerNode = boxes[0]
        }
        let lists = scrolls.flatMap(\.children).filter { $0.subrole == listSubrole }
        if lists.count == 1 { read(lists[0], into: &page, process, id, format) }
        if page.hasSheet {
            page.cards.append(GeminiCard(card: handOff("\(process).sheet", "")))
        }
        return page
    }

    // MARK: Conversation

    private static func read(
        _ list: AXNode, into page: inout GeminiPage, _ process: String,
        _ id: (AXNode) -> UInt64?, _ format: (AXNode, UInt64?) -> MessageLayout?
    ) {
        var turns: [GeminiTurn] = []
        /// Rows narrower than the list, directly above. Whose they are is known once the reactions follow.
        var open: [Int] = []
        /// `turn`: how many messages stand above it.
        var left: [(turn: Int, isLabelled: Bool, card: ActionCard)] = []
        func leave(_ row: AXNode) {
            let buttons = ownButtons(row), content = Card(row)
            guard !buttons.isEmpty, !isFailure(row) else { return }
            let labels = buttons.map { $0.label.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let words = content.words.filter { $0 != row.label && !labels.contains($0) } + labels
            var card = handOff("", words.joined(separator: "\n"))
            card.title = row.label
            card.id = "\(process).left." + (id(row).map(String.init) ?? "\(card.baseFingerprint).\(left.count)")
            left.append((turns.count, !row.label.isEmpty, card))
        }
        let firstFormatted = max(0, list.children.count - GeminiTranscript.length * 4)
        for (index, row) in list.children.enumerated() {
            if row.role == "AXButton", row.identifier == confirmation {
                open = []
                if let card = confirmationCard(row, process: process, id: id(row), place: page.cards.count) {
                    page.cards.append(GeminiCard(card: card))
                    if card.kind == .handOff {
                        page.hasPendingConfirmation = true
                        page.turnsAboveCard = turns.count
                    }
                }
                continue
            }
            if row.identifier == thumbsUp {
                for index in open { turns[index].author = .agent }
                open = []
                continue
            }
            if row.identifier == typing { page.isWorking = true }
            if turns.contains(where: { $0.author == .user }), isFailure(row) { page.hasFailedMessage = true }
            guard row.role == "AXButton", row.identifier.isEmpty else {
                open = []
                if row.identifier.isEmpty { leave(row) }
                continue
            }
            guard row.label.isEmpty, !row.text.isEmpty else {
                open = []
                let content = Card(row)
                // An answered card has a label. One that still offers an approval is not taken for answered.
                if row.label.isEmpty ? content.asksSomething : content.offersApproval {
                    let place = page.cards.count
                    page.cards.append(card(content, isLabelled: !row.label.isEmpty, id: id(row).map { "\(process).\($0)" }, process, place))
                    page.turnsAboveCard = turns.count
                } else {
                    leave(row)
                }
                continue
            }
            // The user's rows always fill the list, the agent's never do.
            // A row that is wider yet belongs to another moment than the list, as while the window is resized.
            let rowID = id(row)
            if row.size.width - list.size.width > 1 {
                open = []
                turns.append(
                    GeminiTurn(
                        author: .unknown, text: row.text, id: rowID,
                        layout: index >= firstFormatted ? format(row, rowID) : nil))
                continue
            }
            let isFull = list.size.width > 0 && abs(row.size.width - list.size.width) <= 1
            // Only the row directly above the reactions may fill the list and be the agent's all the same.
            if isFull || open.last.map({ turns[$0].author == .user }) ?? false { open = [] }
            open.append(turns.count)
            // What stands in a message is part of its text, like its links. A button there asks nothing.
            let inline = isFull || isFailure(row) ? [] : ownButtons(row).map(\.label).filter { !$0.isEmpty && !row.text.contains($0) }
            let text = ([row.text] + inline).joined(separator: " ")
            var layout = index >= firstFormatted ? format(row, rowID) : nil
            if !inline.isEmpty { layout?.blocks.append(.paragraph([MessageSpan(inline.joined(separator: " "))])) }
            turns.append(GeminiTurn(author: isFull ? .user : .unknown, text: text, id: rowID, layout: layout))
            if isFull { page.hasFailedMessage = isFailure(row) }
        }
        page.turns = turns
        // A row with a label is an answered card (measured), unless nothing at all follows it.
        let start = answerStart(turns)
        page.handOffs = left.filter { $0.turn >= start && (!$0.isLabelled || start > 0 && $0.turn == turns.count) }.map(\.card)
    }

    /// Buttons in a row, without links, the reactions, attachments (a picture in the button) and small tools.
    private static func ownButtons(_ row: AXNode) -> [AXNode] {
        row.children.flatMap { node -> [AXNode] in
            if node.role == "AXLink" { return [] }
            guard ["AXButton", "AXPopUpButton", "AXMenuButton", "AXRadioButton", "AXCheckBox", "AXComboBox"].contains(node.role) else {
                return ownButtons(node)
            }
            let isTool =
                node.identifier.hasPrefix("your_gemini_reply_") || (1...30).contains(node.size.width) && (1...30).contains(node.size.height)
            return isTool || !node.isEnabled || node.first { $0.role == "AXImage" } != nil ? [] : [node]
        }
    }

    private static func isFailure(_ row: AXNode) -> Bool {
        let words: Set<String> = ["Failed to send", "Retry failed message"]
        // The words of a message are its text and prove nothing.
        if row.role == "AXButton", row.label.isEmpty, row.identifier.isEmpty {
            return row.children.contains { $0.first { words.contains($0.label) } != nil }
        }
        return row.first { words.contains($0.label) || $0.role == "AXStaticText" && words.contains($0.text) } != nil
    }

    /// The first turn after the user's last message.
    static func answerStart(_ turns: [GeminiTurn]) -> Int { (turns.lastIndex { $0.author == .user } ?? -1) + 1 }

    // MARK: Cards

    private static func confirmationCard(_ row: AXNode, process: String, id: UInt64?, place: Int) -> ActionCard? {
        let actions = row.children.filter { $0.role == "AXButton" && $0.identifier == "remy_confirmation_card_action_button" }
        let approvals = actions.filter { role(plain($0.label)) == .approve || role(plain($0.label)) == .approveAlways }
        guard !approvals.isEmpty else { return nil }
        let pending = approvals.contains(where: \.isEnabled)
        let title =
            row.children.first { $0.identifier == "remy_confirmation_card_header" }.map { $0.text.isEmpty ? $0.label : $0.text } ?? ""
        let body = row.children.filter { ["remy_confirmation_card_body", "remy_confirmation_card_disclaimer"].contains($0.identifier) }
            .map { plain($0.text.isEmpty ? $0.label : $0.text) }.filter { !$0.isEmpty }.joined(separator: "\n")
        guard pending || !body.isEmpty else { return nil }
        var result =
            pending
            ? handOff("", body)
            : ActionCard(id: "", kind: .reference, title: "", body: body, options: [], staysAfterAnswer: false)
        result.title = title
        result.id = "\(process).confirmation." + (id.map(String.init) ?? "\(result.baseFingerprint).\(place)")
        return result
    }

    /// What a row with controls holds.
    private struct Card {
        var buttons: [AXNode] = []
        var headings: [String] = []
        var links: [GeminiMessageLayout.Link] = []
        /// Every text, without those that belong to a button or a field.
        var words: [String] = []
        var fields: [AXNode] = []
        /// More than the names of pictures.
        var hasSentence = false
        /// Something is there that nobody knows how to show.
        var hasUnplaced = false

        init(_ row: AXNode) { row.children.forEach { add($0) } }

        private mutating func add(_ node: AXNode) {
            let texts = [node.label, node.text].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            switch node.role {
            // The name of a button does not say what it allows. What else is written on it might.
            case "AXButton":
                buttons.append(node)
                let more = node.all.flatMap { [$0.label, $0.text] }.map(GeminiRecognizer.plain).filter {
                    !$0.isEmpty && $0 != GeminiRecognizer.plain(node.label)
                }
                if !more.isEmpty {
                    hasUnplaced = true
                    more.forEach { note($0, &words) }
                }
                return
            case "AXTextField", "AXTextArea", "AXSecureTextField":
                fields.append(node)
                return
            case "AXHeading":
                if let text = texts.last { note(text, &headings) }
                if !texts.isEmpty { hasSentence = true }
            case "AXLink":
                if let link = MessageSpan("", link: node.link).safeLink, let label = texts.last {
                    links.append(GeminiMessageLayout.Link(label: label, url: link, element: node.element))
                }
                if !texts.isEmpty { hasSentence = true }
            case "AXStaticText", "AXGroup", "AXScrollArea", "AXList", "AXOpaqueProviderGroup":
                if !texts.isEmpty { hasSentence = true }
            case "AXImage", "AXSplitter", "AXScrollBar": break
            // A box to tick, a menu, or something new. Its words are shown, but it cannot be used here.
            default: if !texts.isEmpty { hasUnplaced = true }
            }
            texts.forEach { note($0, &words) }
            node.children.forEach { add($0) }
        }
        private func note(_ text: String, _ list: inout [String]) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, !list.contains(text) { list.append(text) }
        }
        var names: [String] { buttons.map { GeminiRecognizer.plain($0.label) } }
        /// Picture and file rows have no label either. They ask nothing.
        var asksSomething: Bool { !buttons.isEmpty || !fields.isEmpty }
        var offersApproval: Bool {
            names.contains { GeminiRecognizer.role($0) == .approve } && names.contains { GeminiRecognizer.role($0) == .deny }
        }
        var hasPassword: Bool { fields.contains { $0.role == "AXSecureTextField" || $0.subrole == "AXSecureTextField" } }
    }

    static func plain(_ label: String) -> String {
        label.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func role(_ name: String) -> OptionRole? {
        switch name {
        case "Don't allow", "Deny", "Not now": return .deny
        case "Allow once", "Allow": return .approve
        case "Always allow": return .approveAlways
        default: return nil
        }
    }
    private static let opensDetails: Set<String> = ["Show details", "See more"]
    /// What the same button is probably called once they are open.
    private static let closesDetails: Set<String> = ["Hide details", "See less", "Show less"]

    /// Steps that are never pressed from here, whatever they are part of.
    private static func isVendorsOnly(_ name: String) -> Bool {
        ["Next", "Send"].contains(name) || ["Continue in browser", "Check out", "Set up purchase"].contains(where: name.contains)
    }

    private static func handOff(_ id: String, _ body: String) -> ActionCard {
        ActionCard(id: id, kind: .handOff, title: "", body: body, options: [], handOffFunction: .openVendor, staysAfterAnswer: false)
    }

    private static func card(_ content: Card, isLabelled: Bool, id: String?, _ process: String, _ place: Int) -> GeminiCard {
        let names = content.names, words = content.words.joined(separator: "\n")
        // Without an element id: the words, and which one it is from the top.
        let what = (content.headings + names.filter { $0 != "Skip" && $0 != "Submit" }).joined(separator: "\n")
        let id = id ?? "\(process).\(handOff("", what).baseFingerprint).\(place)"
        let other = GeminiCard(card: handOff(id, words))
        guard !isLabelled, !content.hasPassword, !names.contains(where: isVendorsOnly) else { return other }

        if content.offersApproval {
            let roles = names.map(role), others = zip(names, roles).filter { $1 == nil }.map(\.0)
            // One button for each meaning, and nothing that nobody knows.
            guard content.fields.isEmpty, !content.hasUnplaced, content.hasSentence || content.words.isEmpty,
                others.allSatisfy({ opensDetails.contains($0) || closesDetails.contains($0) }),
                Set(roles.compactMap { $0 }).count == roles.compactMap({ $0 }).count
            else { return other }
            let disclosure = content.buttons.first { opensDetails.contains(plain($0.label)) }
            var result = GeminiCard(
                card: ActionCard(
                    id: id, kind: .approval, title: "", body: words,
                    details: disclosure == nil ? .none : .collapsed, options: [], staysAfterAnswer: false),
                disclosure: disclosure)
            let saysWhat = result.card.saysWhatItAllows
            for (button, role) in zip(content.buttons, roles) {
                guard let role else { continue }
                // An approval of something that nobody can see is never on offer.
                let isEnabled = button.isEnabled && (role == .deny || saysWhat)
                result.card.options.append(CardOption(id: role.rawValue, label: button.label, role: role, isEnabled: isEnabled))
                result.options[role.rawValue] = button
            }
            return result
        }

        // A question: heading, options, a field for other words, and `Skip` or `Submit` at the end.
        guard let last = names.last, last == "Skip" || last == "Submit", names.count > 1, !content.headings.isEmpty,
            content.fields.count == 1, content.fields[0].label == "Add something else",
            !names.dropLast().contains(where: { $0.isEmpty || role($0) == .approve || role($0) == .approveAlways })
        else { return other }
        // Keep the prompt and any explanatory text above the native options.
        let supporting = content.words.filter { !content.headings.contains($0) }
        let question = (content.headings + supporting).joined(separator: "\n")
        let headings = content.headings.map { MessageBlock.heading([MessageSpan($0)], level: 3) }
        let paragraphs = supporting.flatMap { text in
            GeminiMessageLayout.make(text, links: content.links)?.blocks ?? [.paragraph([MessageSpan(text)])]
        }
        let layout = paragraphs.isEmpty ? nil : MessageLayout(headings + paragraphs)
        var result = GeminiCard(
            card: ActionCard(
                id: id, kind: .choice, title: "", body: question,
                options: [], staysAfterAnswer: false, bodyLayout: layout),
            hasDraft: !content.fields[0].text.isEmpty)
        for (index, button) in content.buttons.dropLast().enumerated() {
            result.card.options.append(CardOption(id: String(index), label: button.label, role: .choice, isEnabled: button.isEnabled))
            result.options[String(index)] = button
        }
        if last == "Submit" {
            result.submit = content.buttons.last
        } else {
            result.card.options.append(CardOption(id: skip, label: "Skip", role: .choice, isEnabled: content.buttons.last!.isEnabled))
            result.options[skip] = content.buttons.last
        }
        return result
    }
    static let skip = "skip"
}

// MARK: What may be reported

/// Remembers the rows of the last look, because the page alone does not tell whether a text is finished
/// or whether an equal answer is a second one.
struct GeminiTranscript {
    static let length = 60
    /// A row with something below it is finished, once it has not changed for so long.
    static let settleTime: TimeInterval = 2

    /// Texts after the user's last message, and since when they look like this.
    private var seen: [String: Date] = [:]
    private var last: [GeminiTurn] = []
    private var wasWorking = false

    /// True while text is held back.
    private(set) var isWaiting = false

    mutating func window(_ turns: [GeminiTurn], isWorking: Bool, turnsAboveCard: Int = 0, now: Date) -> MessageWindow {
        let start = GeminiRecognizer.answerStart(turns)
        let tail = turns[start...]
        seen = Dictionary(
            tail.map { ($0.text, seen[$0.text] ?? (isWorking ? now : .distantPast)) }, uniquingKeysWith: { first, _ in first })
        // Gemini can pause in the middle of the last row for any time, so that one waits until Gemini has finished or asks
        // something below it. Half an answer would be stored as a message of its own.
        let finished = max(turns.count - 1, turnsAboveCard)
        // In order: nothing is reported before the row above it.
        let ready = zip(tail.indices, tail).prefix { index, turn in
            !isWorking || index < finished && turn.author == .agent && now.timeIntervalSince(seen[turn.text]!) >= Self.settleTime
                || last.contains { $0.id != nil && $0.id == turn.id && $0.text == turn.text }
        }
        isWaiting = ready.count < tail.count
        let shown = Array(turns[..<start]) + ready.map(\.1)
        defer {
            last = shown
            wasWorking = wasWorking || isWorking
        }
        let arrived = wasWorking && hasArrived(shown)
        if arrived { wasWorking = false }
        return MessageWindow(
            shown.suffix(Self.length).map { ObservedMessage(text: $0.text, author: $0.author, layout: $0.layout) }, newArrival: arrived)
    }

    /// The last row is an answer that the last look did not have. If no row survived, the page was rebuilt, and
    /// the same words as often as before are the same message drawn anew.
    private func hasArrived(_ shown: [GeminiTurn]) -> Bool {
        guard let newest = shown.last, newest.author == .agent, let id = newest.id else { return false }
        let known = Set(last.compactMap(\.id))
        func count(_ turns: [GeminiTurn]) -> Int { turns.filter { $0.text == newest.text }.count }
        return !known.contains(id) && shown.contains { $0.id.map(known.contains) ?? false } && count(shown) > count(last)
    }

    mutating func forget() { self = GeminiTranscript() }
}

/// An answered card looks for a moment like one that nobody answered, and an answer is drawn piece by piece. So
/// what is left to Gemini is only reported once it has stayed for a while.
struct GeminiHandOffs {
    static let settleTime: TimeInterval = 3
    private var since: [String: Date] = [:]

    mutating func settled(_ cards: [ActionCard], now: Date) -> [ActionCard] {
        since = Dictionary(cards.map { ($0.id, since[$0.id] ?? now) }, uniquingKeysWith: { first, _ in first })
        return cards.filter { now.timeIntervalSince(since[$0.id]!) >= Self.settleTime }
    }
    /// nil = not read: one that has not settled may have been put aside before a restart of YourTurnBar, and that
    /// would be forgotten by a list without it.
    mutating func added(_ cards: [ActionCard], to others: [ActionCard], now: Date) -> [ActionCard]? {
        let all = others + settled(cards, now: now)
        return all.isEmpty && !cards.isEmpty ? nil : all
    }
}

/// Since when Gemini has been busy. What is sent to it then is lost (measured once: the message had gone
/// out before the answer to the one before had even begun). So a message of the user without an answer
/// counts as well, for a while.
struct GeminiBusy {
    /// Answers began after 3 to 10 s.
    static let answerTime: TimeInterval = 60
    /// Until our message is on the page.
    static let landingTime: TimeInterval = 5
    private(set) var since: Date?
    private var sentAt = Date.distantPast
    private var unanswered: (turn: GeminiTurn, since: Date)?

    mutating func expectAnswer(_ now: Date) { sentAt = now }

    mutating func read(_ page: GeminiPage, now: Date) {
        // Not read is not the same as "nothing is going on".
        guard page.missingPart == nil else { return }
        if let turn = page.turns?.last, turn.author == .user, page.cards.allSatisfy({ $0.card.kind == .reference }), !page.hasFailedMessage
        {
            if unanswered?.turn.id != turn.id || unanswered?.turn.text != turn.text { unanswered = (turn, now) }
        } else {
            unanswered = nil
        }
        let waits = unanswered.map { now.timeIntervalSince($0.since) < Self.answerTime } ?? false
        since = page.isWorking || waits || now.timeIntervalSince(sentAt) < Self.landingTime ? since ?? now : nil
    }
}

/// How long it looks every second. One look costs Gemini about 45 ms. A task can take hours, a card can stay open for days
/// and a page can stay unreadable, so that ends after a while, whatever the reason is.
struct GeminiPulse {
    static let limit: TimeInterval = 600
    private var since: Date?

    /// `isRestless`: something is going on or not known yet.
    mutating func isEager(_ isRestless: Bool, now: Date) -> Bool {
        since = isRestless ? since ?? now : nil
        return since.map { now.timeIntervalSince($0) < Self.limit } ?? false
    }
}

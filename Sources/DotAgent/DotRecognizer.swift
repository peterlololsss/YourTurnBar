import AgentCore
import AXKit
import Foundation

/// One element of the Dot's panel. Its id stays the same while the Dot keeps the element.
struct DotElement: Equatable, Sendable {
    var id: UInt64
    /// Without children.
    var node: AXNode
    /// True for a text area whose value can be set: the composer. Message rows are read-only.
    var isSettable = false
    /// Element id of the nearest hosting view above it: a part of the transcript with many messages
    ///. nil if the Dot did not say.
    var row: UInt64?
    /// The group with the Dot's name around one of its messages. The text and the buttons of the message
    /// share it. A message of the user has none.
    var bubble: UInt64?
    /// In the group with the user's name. Old messages of the user have no "You: ". Set by `DotPage`.
    var isOfUser = false
    /// Upper edge on the screen, for elements that have a size.
    var top: CGFloat?
    /// Lower edge, for elements that have a place.
    var bottom: CGFloat { (top ?? 0) + node.size.height }
}

/// Everything reachable at one moment, in the order of the element ids. That is the order in which
/// the Dot lists messages (checked on message rows only).
struct DotScan: Equatable, Sendable {
    var elements: [DotElement]
    /// False if the scan ran out of time or an element did not answer. Then nothing may be
    /// concluded from what is missing.
    var isComplete: Bool
    /// Hosting views in the order in which the Dot lists them, by sections. An older
    /// message has a view of its own, and only a few of them are there. The latest talk has one view, in the
    /// last section if there are two. Empty if the Dot did not say.
    var sections: [[UInt64]] = []
}

/// What the status item says. The number is only good for "unread or not".
struct DotLabel: Equatable {
    var unread: VendorUnread
    var inCall: Bool
    /// 0 = it names none.
    var count = 0

    /// nil if this is not the Dot's label.
    init?(_ text: String) {
        guard text == "Dot" || text.hasPrefix("Dot,") else { return nil }
        let rest = text.dropFirst(4).trimmingCharacters(in: .whitespaces)
        inCall = rest == "voice call"
        if rest.isEmpty {
            unread = .none
        } else if rest.hasSuffix("unread message") || rest.hasSuffix("unread messages") {
            unread = .some
            count = Int(rest.prefix { $0.isNumber }) ?? 0
        } else {
            unread = .unknown
        }
    }
}

enum DotControl {
    static let send = "Send"
    static let dictate = "Dictate"
    static let cancelDictation = "Cancel dictation"
    static let stopDictation = "Stop dictation"
    static let showLiveText = "Show live transcription"
    static let hideLiveText = "Hide live transcription"
    static let endCall = "End call"
    static let mute = "Mute microphone"
    static let unmute = "Unmute microphone"
    static let showTranscript = "Show transcript"
    static let hideTranscript = "Hide transcript"
    static let attach = "Add attachment"
    static let dismissTip = "Dismiss shortcut tip"
    /// ChatGPT's automatic review can pause the Dot. Then this is there instead of the input.
    static let resume = "Resume your dot"
    static let delete = "Delete your dot"
    /// Followed by the name of the dot.
    static let callPrefix = "Call "

    static let fixed: Set<String> = [
        send, dictate, cancelDictation, stopDictation, showLiveText, hideLiveText,
        endCall, mute, unmute, showTranscript, hideTranscript, attach, dismissTip, resume, delete,
        "Expand transcript", "Collapse transcript", "Settings",
    ]
}

/// Turns a scan into messages, cards and controls. Pure, so it is tested with invented trees.
struct DotPage: Equatable {
    enum Composer: Equatable {
        case missing
        case ambiguous
        case ready(DotElement)
    }

    struct Card: Equatable {
        var card: ActionCard
        /// Option id to button.
        var buttons: [String: DotElement]
        /// The Dot has not drawn its text yet. Opening the panel brings it.
        var lacksText = false
        /// It stands among the older messages, because the user wrote something else. Opening the panel
        /// brings nothing for it, so it never lacks text.
        var isOld = false
        /// The Dot marks one of its buttons as the chosen answer.
        var isAnswered: Bool { !answers.isEmpty }
        /// The labels of those buttons.
        var answers: Set<String> = []
        /// Set if nothing at all is drawn but its buttons, right below a message of the user or another
        /// request: the lines there is room for.
        var bareLines: Int?
        /// Nothing of the transcript stands below it.
        var isLast = false
        /// For a choice only, and only with a text that is certainly its own, all of it.
        mutating func takeText(_ text: String) {
            card.body = text
            lacksText = false
            for index in card.options.indices {
                card.options[index].isEnabled = card.options.filter { $0.label == card.options[index].label }.count == 1
            }
        }
        /// Whether that text needs no less room. Otherwise something else is missing too, like a command.
        func hasRoom(for text: String) -> Bool {
            guard let bareLines, bareLines > 0 else { return false }
            let lines = text.components(separatedBy: .newlines).map { line in
                max(1, Int((line.unicodeScalars.reduce(0.0) { $0 + ($1.value > 0x2E80 ? 16 : 9) } / 200).rounded(.up)))
            }
            // Not much more room either: 13 points for a wide letter, 5 for another one.
            let least = Int((text.unicodeScalars.reduce(0.0) { $0 + ($1.value > 0x2E80 ? 13 : 5) } / 240).rounded(.up))
            return bareLines <= lines.reduce(0, +) && bareLines >= least
        }
        /// Leaves only the refusal.
        mutating func forbidAgreeing() {
            for index in card.options.indices where card.options[index].role != .deny { card.options[index].isEnabled = false }
        }
    }

    var isComplete: Bool
    var composer: Composer
    var send: DotElement?
    /// The rows are the latest talk, not older messages.
    var hasTalk: Bool
    /// The list shows older messages only, so the talk cannot be read, with its requests.
    var isTalkOut: Bool
    /// The message rows from top to bottom, without what is still open.
    var messageRows: [DotElement]
    /// What the reply pop-up shows, oldest first. Certainly from the Dot.
    var popUp: [PopUpText]
    /// The raw labels of the replies in it that the rows do not show in full, each as one.
    var undrawnLabels: [String] = []
    var cards: [Card]
    var answeredCards: [Card]
    /// Buttons in the Dot's messages that have no known meaning. Never pressed from here: only the Dot can take them.
    var handOffs: [ActionCard] = []
    /// An answer is on its way ("…, Sending"). The buttons are being redrawn, so cards say nothing now.
    var sendingLabels: [String]
    private var controls: [String: [DotElement]]

    struct PopUpText: Equatable {
        var text: String
        /// nil if it is not among the rows.
        var row: UInt64?
        /// The label: raw Markdown.
        var raw = ""
    }

    /// Whether an element holds text of a message.
    static func isMessageText(_ element: DotElement) -> Bool {
        element.node.role == "AXTextArea" && !element.isSettable || element.node.role == "AXStaticText" && element.bubble != nil
    }
    /// Whether rows of one part of the transcript, one below the other, have exactly these words.
    func shows(_ words: String) -> Bool {
        Dictionary(grouping: messageRows.filter { Self.author(of: $0) != .user }, by: \.row).values.contains { rows in
            Self.run(of: rows.sorted { ($0.top ?? 0, $0.id) < ($1.top ?? 0, $1.id) }, with: words) != nil
        }
    }
    /// Whether the label has a message with exactly these words in whole lines, and more than that. A word
    /// in the middle of a sentence is no sign.
    static func hasMore(_ raw: String, than words: String) -> Bool {
        let lines = withoutMarks(raw).components(separatedBy: .newlines).filter { !isBlank($0) }.map(letters)
        guard lines.joined() != words else { return false }
        return lines.indices.contains { start in
            var joined = ""
            for line in lines[start...] {
                joined += line
                if joined.count >= words.count { break }
            }
            return joined == words
        }
    }
    var rows: [String] { messageRows.map(\.node.text) }
    var popUpTexts: [String] { popUp.map(\.text) }
    var popUpOnly: [String] { popUp.filter { $0.row == nil }.map(\.text) }

    /// `popUpBefore`: the replies that the same pop-up showed on the last look, each as its raw label.
    /// `withHistory`: read the older messages if there is no talk yet, as after a start of the Dot. Later
    /// they come and go in no useful way.
    init(_ scan: DotScan, pid: pid_t, popUpBefore: [String] = [], withHistory: Bool = true) {
        isComplete = scan.isComplete
        var elements = scan.elements
        // The name of the dot, as in "Call <name>". A message in a group with another name is the user's.
        let main = Self.talk(scan)
        callButtons = Self.callButtons(elements, Set(scan.sections.joined()))
        let calls = Set(callButtons.map { String($0.node.label.dropFirst(DotControl.callPrefix.count)) })
        let name = calls.count == 1 ? calls.first : nil
        if let name {
            let others = Set(elements.filter { $0.node.role == "AXGroup" && !$0.node.label.isEmpty && $0.node.label != name }.map(\.id))
            for index in elements.indices where elements[index].bubble.map(others.contains) == true { elements[index].isOfUser = true }
        }

        let inputs = elements.filter { $0.node.role == "AXTextArea" && $0.isSettable }
        composer = inputs.isEmpty ? .missing : inputs.count == 1 ? .ready(inputs[0]) : .ambiguous

        let buttons = elements.filter { $0.node.role == "AXButton" }
        // A message can hold links and buttons with any name. They are none of the panel's own.
        controls = Dictionary(grouping: buttons.filter { $0.bubble == nil && !Self.isCardSized($0.node) }, by: \.node.label)
        // Of any size, and one is enough: taken for a request or for a cold start they could be pressed.
        isPaused = composer == .missing && buttons.contains { [DotControl.resume, DotControl.delete].contains($0.node.label) }
        let sends = controls[DotControl.send] ?? []
        send = sends.count == 1 ? sends[0] : nil

        let all = Self.messages(elements).sorted { ($0.top ?? 0, $0.id) < ($1.top ?? 0, $1.id) }
        var messageRows = all.filter { $0.row == main }
        hasTalk = !messageRows.isEmpty
        isTalkOut = !hasTalk && scan.sections.count == 1 && scan.sections[0].count > 1
        // Without the place of the talk the list may stand anywhere in the past.
        if withHistory, !hasTalk, name != nil, scan.sections.count > 1 {
            // Every part counts from its own corner.
            for (place, part) in scan.sections.dropLast().joined().enumerated() {
                messageRows += all.filter { $0.row == part }.map { row in
                    var row = row
                    row.top = row.top.map { $0 + CGFloat(place) * 100_000 }
                    return row
                }
            }
        }
        self.messageRows = messageRows

        // The pop-up shows a reply as one wide control. Its label is the raw Markdown, the row has the
        // text as it is shown. Several replies stand in one label, one below the other.
        let statics = elements.filter { $0.node.role == "AXStaticText" }.map(\.node.text)
        let theirs = messageRows.filter { Self.author(of: $0) != .user }.sorted { ($0.top ?? 0, $0.id) < ($1.top ?? 0, $1.id) }
        var undrawn: [String] = []
        popUp = buttons.filter { Self.isReplyControl($0.node) }.flatMap { button -> [PopUpText] in
            func find(_ label: String) -> [PopUpText]? {
                Self.run(of: theirs, with: Self.words(label))?.map { PopUpText(text: $0.node.text, row: $0.id, raw: label) }
            }
            let label = button.node.label
            if let all = find(label) { return all }
            // Another reply below the one before. Its row can come later.
            var parts = [label]
            let before = popUpBefore.joined(separator: "\n")
            if !popUpBefore.isEmpty {
                if label == before { parts = popUpBefore }
                if label.hasPrefix(before + "\n") { parts = popUpBefore + [String(label.dropFirst(before.count + 1))] }
            }
            undrawn += parts.filter { find($0) == nil }
            return parts.flatMap { find($0) ?? Self.pieces($0) }.flatMap { part -> [PopUpText] in
                if part.row != nil { return [part] }
                if let known = find(part.raw) { return known }
                let words = Self.words(part.raw)
                return [PopUpText(text: statics.last { Self.words($0) == words } ?? part.text, row: nil, raw: part.raw)]
            }
        }

        undrawnLabels = undrawn
        sendingLabels = elements.map(\.node.label).filter { $0.hasSuffix(", Sending") }
            .map { String($0.dropLast(", Sending".count)) }
        let found: (cards: [Card], alone: [DotElement]) = isPaused ? ([], []) : Self.cards(elements, main, pid: pid)
        cards = found.cards.filter { !$0.isAnswered }
        answeredCards = found.cards.filter(\.isAnswered)
        if !isPaused, let main, main != 0 { handOffs = Self.handOffs(elements, main, messageRows, alone: found.alone, pid: pid) }
    }

    private let callButtons: [DotElement]

    /// The only control with this label. nil if there is none or more than one.
    func control(_ label: String) -> DotElement? {
        guard let hits = controls[label], hits.count == 1 else { return nil }
        return hits[0]
    }

    var callButton: DotElement? { callButtons.count == 1 ? callButtons[0] : nil }

    /// The row of a call that has ended starts with "Call " as well. It stands in the list, 272 x 89.
    private static func callButtons(_ elements: [DotElement], _ transcript: Set<UInt64>) -> [DotElement] {
        elements.filter {
            $0.node.role == "AXButton" && $0.bubble == nil && $0.node.label.hasPrefix(DotControl.callPrefix)
                && $0.node.size.width <= 60 && $0.node.size.height <= 60
                // Not drawn, the row has no size.
                && $0.row.map(transcript.contains) != true
        }
    }

    /// The panel answers while it is closed. After a start, a call or a dictation it does not.
    var isWarm: Bool {
        if case .ready = composer { return send != nil }
        return false
    }

    /// Only the user may end that, in ChatGPT.
    private(set) var isPaused = false

    // MARK: Messages

    /// Where the latest talk is. Only there the messages of the user say "You: ". It holds everything since
    /// the last redraw, in order, in one part. If the list shows older messages, the talk is outside of it:
    /// then its elements belong to no part (nil), and some texts are missing.
    /// 0 = there is none.
    private static func talk(_ scan: DotScan) -> UInt64? {
        let content = scan.elements.filter { isMessageText($0) || $0.bubble != nil }
        let own = content.filter { $0.bubble == nil && $0.node.label.hasPrefix("You: ") }
        let last = scan.sections.last?.last
        if !own.isEmpty { return own.contains { $0.row == last } ? last : own.last!.row }
        // The talk stands in a section of its own, or alone.
        if scan.sections.count > 1 || scan.sections.first?.count == 1 { return last ?? 0 }
        if content.contains(where: { $0.row == nil }) { return nil }
        return scan.sections.isEmpty ? content.compactMap(\.row).max() ?? 0 : 0
    }

    /// What the rows will be: the Dot ends its group after a code block.
    static func pieces(_ raw: String) -> [PopUpText] {
        var pieces = [""], isInCode = false
        for line in raw.components(separatedBy: "\n") {
            pieces[pieces.count - 1] += (pieces.last!.isEmpty ? "" : "\n") + line
            guard let mark = ["```", "~~~"].first(where: { line.trimmingCharacters(in: .whitespaces).hasPrefix($0) }) else { continue }
            isInCode = isInCode ? line.trimmingCharacters(in: .whitespaces) != mark : true
            if !isInCode { pieces.append("") }
        }
        return pieces.filter { !isBlank($0) }.map { PopUpText(text: withoutMarks($0), row: nil, raw: $0) }
    }

    /// Everything about the transcript that has to be the same in two looks before it counts. While the Dot
    /// redraws or moves, parts are missing or stand somewhere else.
    var signature: [String] {
        let start = messageRows.first?.top ?? 0
        return messageRows.map {
            "\($0.id) \(Self.author(of: $0).rawValue) \(Int((($0.top ?? 0) - start).rounded(.toNearestOrEven) / 4)) \($0.node.text)"
        }
            + (cards + answeredCards).map { "\($0.card.id) \($0.isAnswered) \($0.card.body) \($0.card.options)" } + popUp.map(\.raw)
            + handOffs.map { "\($0.id) \($0.body)" }
    }

    /// What a message of the Dot consists of, from top to bottom. A code block stands beside the text
    /// area: its language, a small button for copying, and the code.
    private struct Part {
        var element: DotElement
        var isCode = false
        /// Language and button.
        var isFrame = false
    }
    private static func parts(of bubble: UInt64, _ elements: [DotElement]) -> [Part] {
        let all = elements.filter { $0.bubble == bubble && !isBlank($0.node.text + $0.node.label) }
        let areas = all.filter { $0.node.role == "AXTextArea" && !$0.isSettable && !isBlank($0.node.text) }
        let copies = all.filter {
            $0.node.role == "AXButton" && $0.top != nil && isIcon($0.node)
        }
        var parts = areas.map { Part(element: $0) } + copies.map { Part(element: $0, isCode: true, isFrame: true) }
        // The mark of a chosen answer has the words of its button.
        let answers = Set(all.filter { $0.node.role == "AXButton" && isCardSized($0.node) }.map(\.node.label))
        for text in all where text.node.role == "AXStaticText" && !answers.contains(text.node.text) {
            guard let top = text.top, let copy = copies.filter({ $0.top! <= top + 6 }).max(by: { $0.top! < $1.top! }),
                !areas.contains(where: { ($0.top ?? top) > copy.top! && ($0.top ?? top) <= top })
            else { continue }
            // The language stands beside the button, and right before it in the tree.
            let isLanguage =
                abs(top - copy.top!) <= 6
                || copies.contains { copy in
                    copy.id > text.id && !all.contains { $0.id > text.id && $0.id < copy.id }
                }
            parts.append(Part(element: text, isCode: true, isFrame: isLanguage))
        }
        return parts.sorted { ($0.element.top ?? 0, $0.element.id) < ($1.element.top ?? 0, $1.element.id) }
    }

    /// One row for each text area, and one for a whole message with code.
    private static func messages(_ elements: [DotElement]) -> [DotElement] {
        var rows = elements.filter { $0.node.role == "AXTextArea" && !$0.isSettable && !isBlank($0.node.text) }
        for bubble in Set(elements.compactMap(\.bubble)) {
            let all = parts(of: bubble, elements), texts = all.filter { !$0.isFrame }
            // The code is still missing: half a message would be stored as one of its own.
            if all.indices.contains(where: { all[$0].isFrame && ($0 + 1 == all.count || !all[$0 + 1].isCode) }) {
                rows.removeAll { $0.bubble == bubble }
                continue
            }
            guard texts.contains(where: \.isCode), var row = texts.first?.element, let last = texts.last?.element else { continue }
            row.node.role = "AXTextArea"
            row.node.text = texts.map(\.element.node.text).joined(separator: "\n")
            row.node.size.height = last.bottom - (row.top ?? 0)
            rows.removeAll { $0.bubble == bubble }
            rows.insert(row, at: rows.firstIndex { $0.id > row.id } ?? rows.count)
        }
        return rows
    }

    // MARK: Shapes

    /// Option and approval buttons measured 240×32.
    static func isCardSized(_ node: AXNode) -> Bool {
        (200...300).contains(node.size.width) && (26...40).contains(node.size.height)
    }
    /// A small tool like the copy button of a piece of code.
    private static func isIcon(_ node: AXNode) -> Bool { (1...30).contains(node.size.width) && (1...30).contains(node.size.height) }
    private static func isReplyControl(_ node: AXNode) -> Bool {
        node.size.width > 300 && node.size.height > 40 && !node.label.isEmpty && !DotControl.fixed.contains(node.label)
    }
    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// For comparing a message with a copy of it that may lack formatting marks.
    static func letters(_ text: String) -> String {
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
        return kept.isEmpty ? text : kept
    }

    /// What formatting leaves of a text.
    static func withoutMarks(_ text: String) -> String {
        var plain = text
        for (pattern, replacement) in [
            (#"(?m)^\s*(```|~~~).*$\n?"#, ""), (#"(?i)<br\s*/?>"#, "\n"), (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),
            (#"(?m)^\s*(#{1,6}|>|[-*+•])\s+"#, ""), (#"\*|__|`|~~"#, ""),
        ] {
            plain = plain.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return isBlank(plain) ? text : plain.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Whether a row can be what the Dot shows for this raw Markdown although its letters differ, as for
    /// a picture. Only good for a row that is new: every line comes from there, and most of it is there.
    static func canShow(_ row: String, _ raw: String) -> Bool {
        let source = letters(raw), shown = row.components(separatedBy: .newlines).map(letters).filter { !$0.isEmpty }
        return !shown.isEmpty && shown.allSatisfy(source.contains) && shown.joined().count * 2 >= words(raw).count
    }
    /// The same for a message and for its raw Markdown.
    static func words(_ text: String) -> String { letters(withoutMarks(text)) }

    /// The latest rows, one below the other, that have exactly these words together.
    private static func run(of rows: [DotElement], with words: String) -> [DotElement]? {
        let all = rows.map { Self.words($0.node.text) }
        for end in rows.indices.reversed() {
            var joined = "", start = end
            while true {
                joined = all[start] + joined
                if joined == words { return Array(rows[start...end]) }
                guard start > 0, joined.count < words.count else { break }
                start -= 1
            }
        }
        return nil
    }

    /// Only what two independent signs of the real Dot say. The label of
    /// a message of the user is "You: " and the text. A wrong author is worse than none.
    static func author(of row: DotElement) -> MessageAuthor {
        let label = row.node.label
        if row.isOfUser { return .user }
        if label.hasPrefix("You: "), words(String(label.dropFirst(5))) == words(row.node.text) { return .user }
        return label.isEmpty && row.bubble != nil ? .agent : .unknown
    }

    // The Dot's buttons were seen in Chinese in an English app: it names them in the language of the conversation. So the
    // two functions below know English, Chinese and, to be careful, German words.

    /// Yes, no, or the name of an action, also in words that `role` does not know. Too many is harmless.
    static func soundsLikeApproval(_ label: String) -> Bool {
        if role(of: label) != .choice { return true }
        let text = label.trimmingCharacters(in: .whitespaces).lowercased()
        let wide = ["继续", "运行", "执行", "确定", "确认", "是", "好", "可以", "行", "发送", "删除", "安装", "提交", "接受", "授权", "开始", "不", "别", "算了", "停", "跳过"]
        if wide.contains(where: text.hasPrefix) { return true }
        let words = [
            "yes", "yeah", "no", "not", "ok", "okay", "sure", "go", "run", "execute", "proceed", "continue", "confirm", "accept", "agree",
            "authorize", "grant", "permit", "submit", "send", "delete", "remove", "install", "start", "do", "don't", "don’t", "stop",
            "skip", "abort", "refuse", "never",
            "ja", "nein", "nicht", "los", "weiter", "ausführen", "fortfahren", "bestätigen", "genehmigen", "erlauben", "zulassen",
            "zustimmen", "akzeptieren", "senden", "löschen", "installieren", "starten", "ablehnen", "abbrechen", "verweigern", "stopp",
            "überspringen",
        ]
        return text.split { !$0.isLetter && $0 != "'" && $0 != "’" }.contains { words.contains(String($0)) }
    }

    static func role(of label: String) -> OptionRole {
        let text = label.trimmingCharacters(in: .whitespaces).lowercased()
        func starts(_ words: [String]) -> Bool { words.contains { text.hasPrefix($0) } }
        if starts(["拒绝", "不批准", "不允许", "不同意", "deny", "reject", "decline", "don't allow", "don’t allow"]) { return .deny }
        if ["cancel", "取消", "no", "否", "不"].contains(text) { return .deny }
        if starts(["始终", "总是", "一直允许", "always"]) { return .approveAlways }
        if starts(["批准", "允许", "同意", "approve", "allow"]) {
            return text.contains("始终") || text.contains("总是") || text.contains("always") ? .approveAlways : .approve
        }
        return .choice
    }

    /// Whether `a` stands below `b` in the transcript. nil if only the ids could tell: a row that is
    /// drawn anew gets a higher id, so that order is a hint and no proof.
    static func isBelow(_ a: DotElement, _ b: DotElement) -> Bool? {
        guard let x = a.top, let y = b.top, x != y else { return nil }
        return x > y
    }

    // MARK: Cards

    /// What `cards` cannot offer, in the current turn: a button of another shape or without words in a message
    /// of the Dot, or a single one outside every message (`alone`). No real sample exists, so what a press
    /// would do is not known. Older turns, answered requests and buttons that are off ask nothing.
    private static func handOffs(_ elements: [DotElement], _ main: UInt64, _ rows: [DotElement], alone: [DotElement], pid: pid_t)
        -> [ActionCard]
    {
        let users = rows.filter { $0.row == main && author(of: $0) == .user }
        func isCurrent(_ button: DotElement) -> Bool { !users.contains { isBelow($0, button) ?? ($0.id > button.id) } }
        /// An attachment: a picture is drawn in the button, and stands right behind it in the tree.
        func showsPicture(_ button: DotElement) -> Bool {
            guard let top = button.top else { return false }
            return elements.contains { picture in
                guard picture.node.role == "AXImage", picture.id > button.id, let place = picture.top, place >= top - 2,
                    picture.bottom <= button.bottom + 2
                else { return false }
                return !elements.contains { $0.id > button.id && $0.id < picture.id && ["AXButton", "AXTextArea"].contains($0.node.role) }
            }
        }
        let own =
            elements.filter { button in
                let node = button.node
                guard node.role == "AXButton", node.isEnabled, button.row == main, button.bubble != nil, !button.isOfUser else {
                    return false
                }
                // Not drawn yet, or a tool like the one for copying code.
                if node.size.width <= 0 || node.size.height <= 0 || isIcon(node) { return false }
                return !(isCardSized(node) && !node.label.isEmpty) && !showsPicture(button)
            } + alone.filter { $0.row == main }
        let groups = Dictionary(grouping: own.filter(isCurrent)) { $0.bubble ?? $0.id }
        return groups.sorted { $0.key < $1.key }.compactMap { key, buttons in
            if let bubble = buttons[0].bubble {
                let all = elements.filter { $0.bubble == bubble && $0.node.role == "AXButton" }
                guard !elements.contains(where: { isMark($0, of: all) }) else { return nil }
            }
            let labels = buttons.sorted { ($0.top ?? 0, $0.id) < ($1.top ?? 0, $1.id) }.map(\.node.label).filter { !isBlank($0) }
            return ActionCard(
                id: "dot-\(pid)-h\(key)", kind: .handOff, title: "", body: labels.joined(separator: "\n"), options: [],
                handOffFunction: .openVendor, staysAfterAnswer: false)
        }
    }

    private static func cards(_ elements: [DotElement], _ main: UInt64?, pid: pid_t) -> (cards: [Card], alone: [DotElement]) {
        // Disabled buttons belong to cards answered before the Dot was last restarted. The panel's own
        // buttons have other sizes, so a card may well say "Send".
        let buttons = elements.filter {
            $0.node.role == "AXButton" && $0.node.isEnabled && isCardSized($0.node) && !$0.node.label.isEmpty
        }.sorted { ($0.top ?? 0, $0.id) < ($1.top ?? 0, $1.id) }
        // `isApart`: known which buttons are the ones of this card.
        // `isTied`: known that `body` is their text, and all of it.
        struct Group {
            var key: String; var body: String; var isApart: Bool; var isTied: Bool; var buttons: [DotElement]; var bareLines: Int?;
            var isLast = false
        }
        var groups: [Group] = []
        // Measured: 10 points from the text to its first button, 4 between buttons, 28 to the next message.
        func isRightBelow(_ lower: DotElement, _ upper: DotElement) -> Bool {
            guard let top = lower.top, upper.top != nil else { return false }
            return (-2...20).contains(top - upper.bottom)
        }

        // The Dot puts a message and its buttons into one named group. Nothing else ties a text to a
        // button: places repeat in every part of the transcript, and ids change with every drawing.
        for (index, button) in buttons.enumerated() {
            guard let bubble = button.bubble, !buttons[..<index].contains(where: { $0.bubble == bubble }) else { continue }
            // The Dot can spread one message over several groups, for example after a code block.
            // Nothing tells where a message ends, so everything of the Dot up to the last message of the
            // user or the request before belongs to the text.
            var chain = [bubble], drawn = parts(of: bubble, elements).map { (part: $0, bubble: bubble) }
            var end = -CGFloat.infinity, hasStranger = false
            let part = button.row
            while let edge = drawn.first?.part.element.top ?? button.top {
                // Buttons too: also an answered or disabled request ends the text.
                let above = elements.filter {
                    guard let bubble = $0.bubble, $0.row == part, !chain.contains(bubble), $0.top != nil else {
                        return $0.row == part && $0.bubble == nil && $0.node.role == "AXTextArea" && !isBlank($0.node.text)
                            && ($0.top ?? edge) < edge
                    }
                    return $0.top! < edge
                }.max { $0.top! < $1.top! }
                guard let above else { break }
                end = above.top!
                guard let upper = above.bubble else {
                    hasStranger = author(of: above) != .user
                    break
                }
                if elements.contains(where: { $0.bubble == upper && $0.node.role == "AXButton" && isCardSized($0.node) }) { break }
                end = -.infinity
                chain.append(upper)
                drawn = parts(of: upper, elements).map { ($0, upper) } + drawn
            }
            let texts = drawn.filter { !$0.part.isFrame }.map(\.part.element)
            let known = Set(drawn.map(\.part.element.id)), answers = Set(buttons.filter { $0.bubble == bubble }.map(\.node.label))
            let isLost =
                hasStranger
                || elements.contains { other in
                    // A group that is there without anything in it.
                    if other.node.role == "AXGroup" {
                        return other.row == button.row && !other.node.label.isEmpty && !chain.contains(other.id)
                            && !elements.contains { $0.bubble == other.id && !isBlank($0.node.text + $0.node.label) }
                            && (other.top.map { $0 > end && $0 < button.top ?? .infinity } ?? true)
                    }
                    guard let group = other.bubble, !isBlank(other.node.text) else { return false }
                    // Something of this part of the transcript has no place, so it could belong here.
                    if other.row == button.row, other.top == nil { return true }
                    // Some text that is neither the message nor the mark of an answer.
                    return other.node.role == "AXStaticText" && chain.contains(group) && !known.contains(other.id)
                        && !answers.contains(other.node.text)
                }
            // Drawn without a hole from the upper edge to the first button. Otherwise a part may be missing.
            // Measured: 10 points from the text to its first button, about 21 to the text of the next group.
            // Around code there is more room: 28 points above its frame, 13 below it.
            drawn.append((Part(element: button), bubble))
            let areFramed = chain.allSatisfy { group in
                guard let start = elements.first(where: { $0.id == group })?.top,
                    let first = drawn.first(where: { $0.bubble == group })?.part.element.top
                else { return false }
                return (-2...20).contains(first - start)
            }
            // An old part holds one group only, so the command of the request may stand in another one.
            let isWhole =
                part == main && !isLost && areFramed && texts.allSatisfy { author(of: $0) == .agent }
                && zip(drawn.dropFirst(), drawn).allSatisfy { next, last in
                    let (lower, upper) = (next.part, last.part)
                    guard let top = lower.element.top, upper.element.top != nil else { return false }
                    // The language and the button stand side by side.
                    if lower.isFrame, upper.isFrame, abs(top - upper.element.top!) <= 6 { return true }
                    // Below the frame there has to be code.
                    if upper.isFrame, !lower.isCode || lower.isFrame { return false }
                    let room: CGFloat = lower.isCode || upper.isCode ? 30 : next.bubble == last.bubble ? 20 : 24
                    return (-2...room).contains(top - upper.element.bottom)
                }
            let own = buttons.filter { $0.bubble == bubble }
            let isLast = !elements.contains { other in
                guard other.id != bubble, other.bubble != bubble, other.row == part, let top = other.top else { return false }
                return top > (own.last?.top ?? 0) && !isBlank(other.node.text + other.node.label)
            }
            // Seen in the real Dot: the group with its buttons, and room for one line, but no element with a text.
            var bareLines: Int?
            if part == main, !isLost, end.isFinite, chain.count == 1, let top = elements.first(where: { $0.id == bubble })?.top,
                let first = own.first?.top,
                !elements.contains(where: { other in
                    other.bubble == bubble && !own.contains { $0.id == other.id } && !isBlank(other.node.text + other.node.label)
                })
            {
                // Measured: 8 points above the text, 20 for a line, 10 below.
                bareLines = Int(((first - top - 20) / 20).rounded(.up))
            }
            groups.append(
                Group(
                    key: "g\(bubble)", body: texts.map(\.node.text).joined(separator: "\n"), isApart: true,
                    isTied: isWhole, buttons: own, bareLines: bareLines, isLast: isLast))
        }
        // Buttons without such a group. Their places can still say which of them stand together.
        let loose = buttons.filter { $0.bubble == nil }
        let hasPlaces =
            loose.allSatisfy { $0.top != nil && $0.row != nil && $0.row == loose[0].row } && Set(loose.map(\.top)).count == loose.count
        for (index, button) in loose.enumerated() {
            if index > 0, !hasPlaces || isRightBelow(button, loose[index - 1]) {
                groups[groups.count - 1].buttons.append(button)
            } else {
                groups.append(Group(key: "b\(button.id)", body: "", isApart: hasPlaces, isTied: false, buttons: [button]))
            }
        }
        // One button alone, outside every message, is no request: the pop-up has that size while it closes.
        let alone = groups.filter { $0.buttons.count == 1 && $0.buttons[0].bubble == nil }.map { $0.buttons[0] }
        groups.removeAll { $0.buttons.count == 1 && $0.buttons[0].bubble == nil }
        let cards = groups.map { group in
            let isOld = main.map { $0 != 0 && $0 != group.buttons[0].row } ?? false
            // Two buttons with one label cannot be told apart, unless each is known to be in its own card.
            let rivals = group.isApart ? group.buttons : buttons
            // Nobody may agree to something whose text is missing or could belong to another request.
            let mayAgree = group.isTied && !isBlank(group.body)
            var handles: [String: DotElement] = [:]
            let options = inFixedOrder(group.buttons).enumerated().map { index, button -> CardOption in
                let isUnique = rivals.filter { $0.node.label == button.node.label }.count == 1
                handles["\(index)"] = button
                let role = role(of: button.node.label)
                return CardOption(id: "\(index)", label: button.node.label, role: role, isEnabled: isUnique && (mayAgree || role == .deny))
            }
            let approves = options.contains { $0.role == .approve || $0.role == .approveAlways }
            return Card(
                card: ActionCard(
                    id: "dot-\(pid)-\(group.key)", kind: approves ? .approval : .choice, title: "",
                    body: group.body, options: options), buttons: handles,
                lacksText: group.key.hasPrefix("g") && !group.isTied && !isOld, isOld: isOld,
                answers: Set(elements.filter { isMark($0, of: group.buttons) }.map(\.node.text)),
                bareLines: approves || options.contains { soundsLikeApproval($0.label) } ? nil : group.bareLines, isLast: group.isLast)
        }
        return (cards, alone)
    }

    /// The chosen answer: a text on top of its button, with the same words, place and size, in the same
    /// message. The button stays enabled. The same words and place elsewhere say nothing about this card.
    private static func isMark(_ other: DotElement, of buttons: [DotElement]) -> Bool {
        guard other.node.role == "AXStaticText", let top = other.top else { return false }
        return buttons.contains { button in
            guard let place = button.top, button.node.label == other.node.text, other.bubble == button.bubble,
                other.row == button.row, button.bubble != nil || button.row != nil
            else { return false }
            return abs(top - place) <= 2 && abs(other.node.size.height - button.node.size.height) <= 2
                && abs(other.node.size.width - button.node.size.width) <= 2
        }
    }

    /// The pressed button is drawn anew and gets a new id, so the order of the ids changes with an
    /// answer. The card's fingerprint must not, or an answered card would be offered again.
    private static func inFixedOrder(_ buttons: [DotElement]) -> [DotElement] {
        func rank(_ label: String) -> Int {
            switch role(of: label) {
            case .approve: return 0
            case .approveAlways: return 1
            case .choice, .retry: return 2
            case .deny: return 3
            }
        }
        return buttons.sorted { a, b in
            let (x, y) = (a.node.label, b.node.label)
            if rank(x) != rank(y) { return rank(x) < rank(y) }
            let order = x.compare(y, options: .numeric)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }
}

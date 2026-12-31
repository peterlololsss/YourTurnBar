import AgentCore
import AXKit
import Foundation

/// One message of Muse's page.
struct MuseTurn: Equatable {
    var author: MessageAuthor
    var text: String
    /// Element id of the block in the conversation. New for every new block.
    var element: UInt64?
    /// Muse's own marks in the Markdown form. The other form does not have them.
    var codes: [MuseCode] = []
    /// `element` of the first form in which this message was seen. Stays when the page redraws it. See `MuseTranscript`.
    var origin: UInt64?
    /// What earlier versions made of this message, if it was something else.
    var formerly: [String] = []
    /// Without the names of buttons in the text, which only one of the two forms may have. nil = there are none.
    var plainer: String?
    /// Without short words above a piece of code. They can be the name of its language, which the Markdown form leaves out.
    var variants: [String] = []
    /// What this element says, if the message keeps the words of an earlier form. See `MuseTranscript`.
    var own: String?
    var layout: MessageLayout?
    /// A request. See `ObservedMessage.isPlain`.
    var isPlain = false
    /// The same for both ways in which the page exposes a message (see `MuseRecognizer.turns`).
    var key: String { MuseRecognizer.key(plainer ?? text) }
    /// The same message has one of these in common.
    var forms: Set<String> { Set(([plainer ?? text] + variants).map(MuseRecognizer.form)) }
}

/// `[[name:argument]]` in the Markdown form of a message. This says what Muse means, so it comes before every
/// conclusion from the place of a button.
struct MuseCode: Equatable {
    enum Kind { case quickReply, widget, unknown }
    var name: String
    var argument: String
    /// All that were ever seen. The argument of a quick reply is an id, not the words of its buttons.
    private static let known: [String: Kind] = ["quick_reply": .quickReply]
    var kind: Kind {
        if name == MuseWidgetReference.name, MuseWidgetReference.isValidID(argument) { return .widget }
        return Self.known[name] ?? .unknown
    }
    var raw: String { "[[\(name):\(argument)]]" }

    private static let pattern = try! NSRegularExpression(
        pattern: #"(?s)```.*?(?:```|\z)|`[^`\n]*`|\[\[([A-Za-z][A-Za-z0-9_-]*):([^\]]*)\]\]"#)

    /// Only quick replies are stripped here. Widget references stay in the message and are formatted for display.
    /// In a piece of code the same signs are only text.
    static func split(_ markdown: String) -> (codes: [MuseCode], rest: String) {
        let text = markdown as NSString
        var codes: [MuseCode] = [], rest = "", end = 0
        for match in pattern.matches(in: markdown, range: NSRange(location: 0, length: text.length))
        where match.range(at: 1).location != NSNotFound {
            let code = MuseCode(name: text.substring(with: match.range(at: 1)), argument: text.substring(with: match.range(at: 2)))
            codes.append(code)
            guard code.kind == .quickReply else { continue }
            rest += text.substring(with: NSRange(location: end, length: match.range.location - end))
            end = match.range.location + match.range.length
        }
        return (codes, rest + text.substring(from: end))
    }
}

struct MuseCard {
    var card: ActionCard
    /// Option id to the control that has to be pressed.
    var buttons: [String: AXNode]
    /// Opens the hidden details. Approves nothing.
    var disclosure: AXNode?
    /// The blocks that this card was recognised in. They are read again before a press.
    var source: [AXNode] = []
    /// Muse's quick reply: a press sends the words of the button as a message of the user.
    var isQuickReply = false
    /// Element of the message that the card belongs to.
    var turn: UInt64?
    /// The body is the message itself, so it has to have the same words.
    var showsMessage = false
    /// Not offered while an answer is being written, because it may not be complete.
    var waitsForWholeTurn = false
    /// The same buttons as a quick reply. Only a code of Muse makes it one: the place alone is not certain.
    var ifQuickReply: [MuseCard] = []
    /// As the page has it, before `MuseTranscript` joined both forms of the message.
    var read: ActionCard?
}

extension MuseCard {
    fileprivate func from(_ blocks: [AXNode]) -> MuseCard {
        var card = self
        card.source = blocks
        card.ifQuickReply = card.ifQuickReply.map { $0.from(blocks) }
        return card
    }
}

/// What the page says about the user's last message.
enum MuseTurnState {
    case idle, working
    /// Muse shows "Still sending". The message has not reached its server.
    case sending
    /// Muse gave up after about 300 s and shows "Delivery not confirmed".
    case notConfirmed
    /// Another failure with a "Try again" button.
    case failed
}

/// The status in the header.
enum MuseHeader: Equatable {
    case empty
    /// "… is idle": Muse has closed its connection and delivers nothing.
    case idle
    /// "… is warming up": it is connecting again. Took about 3 s after a click.
    case warmingUp
    /// Words that were never seen.
    case unknown
}

/// Everything we recognize in one capture of Muse's page. Pure, no Accessibility calls.
struct MusePage {
    enum Composer: Equatable {
        case missing
        case holds(String)
    }

    /// The name in the card ids.
    var name = ""
    /// nil = the conversation is not in the page.
    var turns: [MuseTurn]?
    var log: AXNode?
    /// Index of the first turn after the user's last message.
    var answerStart = 0
    var isGenerating = false
    var state = MuseTurnState.idle
    var cards: [MuseCard] = []
    var dialogTitle: String?
    var dialogClose: AXNode?
    var composer = Composer.missing
    var composerNode: AXNode?
    var sendButtons: [AXNode] = []
    var endCall: AXNode?
    var header = MuseHeader.empty
    var isAsleep: Bool { header == .idle }

    /// Name of the first missing part, for `.interfaceChanged`. A dialog explains missing parts.
    var missingPart: String? {
        guard dialogTitle == nil else { return nil }
        if turns == nil { return "conversation" }
        if composer == .missing { return "composer" }
        return nil
    }
}

/// Muse 20.1, labels in English. The shapes were read from the real app.
enum MuseRecognizer {
    static let endCallLabels: Set<String> = ["End call", "End voice call", "Cancel voice call", "Calling. Cancel voice call"]
    private static let flatPrefixes: [(String, MessageAuthor)] = [("User message:", .user), ("Assistant message:", .agent)]
    private static let approvalPrefix = "Approval request for"
    private static let folderPrefix = "Allow access"

    /// `id` is replaceable for tests, where nodes have no element.
    static func read(_ root: AXNode, page: String, id: (AXNode) -> UInt64? = { $0.element?.token?.element }) -> MusePage {
        var result = MusePage(name: page)
        let all = root.all

        if let dialog = all.first(where: { $0.subrole == "AXApplicationDialog" || $0.subrole == "AXApplicationAlertDialog" }) {
            result.dialogTitle = dialog.label
            let closers = dialog.all.filter { $0.role == "AXButton" && $0.label == "Close" }
            result.dialogClose = closers.count == 1 ? closers[0] : nil
        }
        let boxes = all.filter { $0.role == "AXTextArea" && $0.label == "Message" }
        if boxes.count == 1 {
            result.composerNode = boxes[0]
            result.composer = .holds(boxes[0].text)
        }
        let buttons = all.filter { $0.role == "AXButton" }
        result.sendButtons = buttons.filter { $0.label == "Send" }
        result.endCall = buttons.first { endCallLabels.contains($0.label) }

        result.header = header(root)

        let log = all.first { $0.subrole == "AXApplicationLog" }
        var current: [AXNode] = []
        if var log {
            var originalBlocks: [Int: AXNode] = [:]
            for index in log.children.indices {
                let block = log.children[index]
                if let cleaned = withoutCodeToolbars(block) {
                    originalBlocks[index] = block
                    log.children[index] = cleaned
                }
            }
            let found = turns(log, originalBlocks: originalBlocks, id: id)
            result.turns = found.turns
            result.log = log
            result.answerStart = found.answerStart
            current = Array(log.children[found.lastUserBlock...])
            // The page marks the user's own block as busy while the answer is on its way.
            result.isGenerating =
                log.isBusy
                || current.contains { block in
                    block.subrole == "AXApplicationStatus" || block.all.contains(where: \.isBusy)
                }
        }
        if buttons.contains(where: { $0.label == "Stop" }) { result.isGenerating = true }

        func cardID(_ node: AXNode, _ order: Int) -> String { id(node).map { Self.cardID(page, $0) } ?? "muse-\(page)-n\(order)" }
        // The buttons of a piece of code are no answers.
        let cleaned = withoutCodeToolbars(root) ?? root
        var approvals = cleaned.all.filter { $0.subrole == "AXApplicationGroup" && $0.label.hasPrefix(approvalPrefix) }
        // The same shape in the current turn, whatever its name or language is.
        for request in current.flatMap(requests) where !request.label.hasPrefix(approvalPrefix) { approvals.append(request) }
        for (order, group) in approvals.enumerated() { result.cards.append(approval(group, id: cardID(group, order)).from([group])) }
        for group in requestsOutside(cleaned) where !group.label.hasPrefix(approvalPrefix) {
            // Without a path or a command it could be any part of the window, so nothing can be pressed.
            let saysWhat = group.first { $0.subrole == "AXCodeStyleGroup" || $0.role == "AXStaticText" && isPath(trimmed($0.text)) } != nil
            let id = cardID(group, 0)
            result.cards.append((saysWhat ? approval(group, id: id) : leftToMuse(group, id: id)).from([group]))
        }
        // Older folder cards and failures stay in the conversation. Only the current turn waits for the user.
        for (order, block) in current.enumerated() {
            for card in folderCards(block) { result.cards.append(folder(card, id: cardID(card, order)).from([block])) }
        }
        let quickReplies = current.map { ownControls($0).options }
        // A ready-made answer may have any words, also "Try again".
        let scope = log == nil ? [] : zip(current, quickReplies).flatMap { $1.isEmpty ? $0.all : [] }
        if let retry = retry(scope, isGenerating: result.isGenerating, id: { cardID($0, 0) }) { result.cards.append(retry.from(current)) }
        // While an answer is being written its controls are not complete.
        if !result.isGenerating {
            let hasRetry = result.cards.contains { $0.card.kind == .retry }
            let toolsOfUser = current.dropFirst().prefix(while: isLoneControl).count
            for (order, block) in current.enumerated() where order > toolsOfUser || order == 0 && !isUser(block) {
                let name = cardID(block, order)
                var found = coded(block, id: name) ?? quickReply(block, quickReplies[order], id: name)
                if found == nil, folderCards(block).isEmpty { found = unplaced(block, afterRetry: hasRetry, id: name) }
                guard var card = found else { continue }
                (card.turn, card.waitsForWholeTurn) = (id(block), true)
                card.ifQuickReply =
                    quickReply(block, ownControls(block).candidates, id: name).map {
                        var reply = $0
                        (reply.turn, reply.waitsForWholeTurn) = (card.turn, true)
                        return [reply]
                    } ?? []
                // The whole turn, so that a new message on its way is noticed before the press.
                result.cards.append(card.from(current))
            }
        }

        func says(_ text: String, _ subrole: String) -> Bool { current.contains { $0.subrole == subrole && Self.text(of: $0) == text } }
        if says("Still sending", "AXApplicationStatus") {
            result.state = .sending
        } else if result.isGenerating {
            result.state = .working
        } else if says("Delivery not confirmed", "AXApplicationAlert") {
            result.state = .notConfirmed
        } else if scope.contains(where: { $0.role == "AXButton" && $0.label == "Try again" }) {
            result.state = .failed
        }
        return result
    }

    // MARK: Header

    /// The status stands in the header on the screen, but behind the input in the tree. So its place is told by
    /// what it is not part of: the conversation has status elements of its own, and messages may say anything.
    private static func header(_ node: AXNode) -> MuseHeader {
        if ["AXApplicationLog", "AXApplicationDialog", "AXApplicationAlertDialog"].contains(node.subrole) || node.role == "AXTextArea" {
            return .empty
        }
        guard node.subrole == "AXApplicationStatus" else {
            let found = node.children.map(header)
            return [.idle, .warmingUp, .unknown].first(where: found.contains) ?? .empty
        }
        let words = [node.label, text(of: node)].first { !tidy($0).isEmpty } ?? ""
        if words.isEmpty || isAboutAudio(words) { return .empty }
        return saysIdle(words) ? .idle : saysWarmingUp(words) ? .warmingUp : .unknown
    }

    private static func bare(_ status: String) -> String {
        tidy(status).lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }

    /// The status of the microphone or of a call, not of the agent. An agent with such a name is only noticed later.
    /// Muse shows it in the system's language, hence the Chinese, Japanese and Korean words.
    private static func isAboutAudio(_ status: String) -> Bool {
        let words = bare(status)
        let audio: Set<Substring> = ["microphone", "mic", "voice", "audio", "speaker", "sound", "call", "dictation"]
        return !audio.isDisjoint(with: words.split { !$0.isLetter })
            || ["麦克风", "麥克風", "语音", "語音", "音频", "音訊", "声音", "聲音", "通话", "通話", "听写", "聽寫", "マイク", "音声", "마이크", "음성"].contains(
                where: words.contains)
    }

    /// Muse shows its status in the system's language. English as seen in the real app, the other languages are guesses.
    static func saysWarmingUp(_ status: String) -> Bool {
        let words = bare(status)
        guard words.count <= 80, !isAboutAudio(status) else { return false }
        return words == "warming up"
            || [
                " is warming up", "预热", "预热中", "预热当中", "暖机中", "預熱", "預熱中", "暖機中", "正在唤醒", "唤醒中", "正在喚醒", "喚醒中", "正在启动", "启动中",
                "正在啟動", "啟動中", "ウォームアップ中", "起動中", "준비 중", "워밍업 중", " wärmt sich auf", " wird aufgewärmt", " se prépare",
                " est en préchauffage",
                " se está preparando", " está aquecendo", " si sta preparando", " warmt op", " прогревается",
            ].contains { words.hasSuffix($0) }
    }

    /// The name in front is the user's choice and is not looked at. Other languages are guesses.
    /// An unknown status is not taken for idle: a message that then hangs is noticed and can still be released,
    /// but a gate that is closed by mistake would never open.
    static func saysIdle(_ status: String) -> Bool {
        let words = bare(status)
        guard words.count <= 80, !isAboutAudio(status) else { return false }
        if words == "idle" || words.hasSuffix(" is idle") { return true }
        // At the end, and with the verb where the language has one.
        return [
            "空闲", "闲置", "空閒", "閒置", "休眠", "アイドル", "アイドル状態", "アイドル中", "유휴", "유휴 상태", " ist inaktiv", " est inactif", " est inactive",
            " está inactivo", " está inactiva", " está inativo", " está inativa", " è inattivo", " è inattiva", " is inactief",
            " неактивен", " неактивна",
        ]
        .contains { words.hasSuffix($0) }
    }

    /// The card as it is now. `capture` reads one block again. Throws `.cannotRead` or `.cardGone`.
    static func again(
        _ card: MuseCard, in page: MusePage, id: (AXNode) -> UInt64? = { $0.element?.token?.element },
        capture: (AXNode) -> AXCapture?
    ) throws -> MuseCard {
        let blocks = try card.source.map { block -> AXNode in
            guard let copy = capture(block), copy.isComplete else { throw AgentFailure(.cannotRead) }
            return copy.root
        }
        let now = read(AXNode("AXGroup", subrole: "AXApplicationLog", children: blocks), page: page.name, id: id)
        let read = card.read ?? card.card
        guard var found = now.cards.first(where: { $0.card.id == read.id }) else { throw AgentFailure(.cardGone) }
        if card.isQuickReply, !found.isQuickReply, let reply = found.ifQuickReply.first { found = reply }
        // The page says the same as before. The user saw it with the name and the words of its first form.
        if found.card.body == read.body { (found.card.id, found.card.body) = (card.card.id, card.card.body) }
        return found
    }

    // MARK: Messages

    /// The page exposes a message in two ways. Near the visible part: a full tree, where the user's
    /// block starts with a hidden "You:" and the agent's block ends with a "React" button. Further up:
    /// one text in Markdown with "User message: " or "Assistant message: " in front, without the cards.
    private static func turns(_ log: AXNode, originalBlocks: [Int: AXNode], id: (AXNode) -> UInt64?)
        -> (turns: [MuseTurn], answerStart: Int, lastUserBlock: Int)
    {
        var turns: [MuseTurn] = []
        var answerStart = 0, lastUserBlock = 0
        for (index, block) in log.children.enumerated() {
            guard let (author, text) = message(block), !text.isEmpty else { continue }
            var alternatives = formerly(block, text), variants: [String] = []
            if author == .agent, let original = originalBlocks[index] {
                if let marked = withoutCodeToolbars(original, .marked) {
                    variants = withoutLabels(message(marked, withButtons: false)?.1 ?? "")
                }
                for old in [message(original)?.1, message(withoutCodeToolbars(original, .asBefore) ?? original)?.1].compactMap({ $0 })
                    + variants
                where !old.isEmpty && old != text && !alternatives.contains(old) { alternatives.append(old) }
            }
            let isPlain = author == .agent && isRequest(block)
            turns.append(
                MuseTurn(
                    author: author, text: text, element: id(block), codes: codes(of: block), formerly: alternatives, variants: variants,
                    layout: author == .agent && !isPlain ? messageLayout(block, text) : nil, isPlain: isPlain))
            // Only a group has buttons.
            if block.role == "AXGroup", let bare = message(block, withButtons: false)?.1, bare != text {
                turns[turns.count - 1].plainer = bare
            }
            if author == .user {
                answerStart = turns.count
                lastUserBlock = index
            }
        }
        return (turns, answerStart, lastUserBlock)
    }

    /// `withButtons`: with the names of the buttons that stand in the text.
    private static func message(_ block: AXNode, withButtons: Bool = true) -> (MessageAuthor, String)? {
        if block.role == "AXStaticText" {
            for (prefix, author) in flatPrefixes where block.text.hasPrefix(prefix) {
                return (
                    author,
                    author == .user
                        ? tidy(String(block.text.dropFirst(prefix.count)))
                        : plain(String(block.text.dropFirst(prefix.count)))
                )
            }
            return (.unknown, tidy(block.text))
        }
        // Status, alert, approval and empty placeholders are not messages.
        guard block.role == "AXGroup", block.subrole.isEmpty else { return nil }
        if isUser(block) { return (.user, text(of: block.children[1])) }
        // A lone text is a time separator. Lone buttons belong to the message before.
        if block.children.count == 1, block.children[0].role == "AXStaticText" || isTool(block) { return nil }
        guard !block.all.contains(where: { $0.subrole == "AXApplicationAlert" || isNamedRequest($0) }) else { return nil }
        let parts = ownControls(block)
        let bubbles = parts.bubbles
        // The buttons are known to be answers, so everything else is what the agent said.
        if !parts.options.isEmpty {
            return (.agent, tidy(bubbles.map { text(of: $0, withButtons: withButtons) }.filter { !$0.isEmpty }.joined(separator: "\n")))
        }
        // A card of Muse's own starts with a heading. Its short lines are not in the Markdown form.
        let isCard = hasOwnButton(bubbles) && bubbles.contains { $0.role == "AXHeading" || $0.first { $0.role == "AXHeading" } != nil }
        let words = isCard ? bubbles.map(sentences) : bubbles.map { text(of: $0, withButtons: withButtons) }
        return (.agent, tidy(words.filter { !$0.isEmpty }.joined(separator: "\n")))
    }
    private static func hasOwnButton(_ nodes: [AXNode]) -> Bool {
        nodes.contains { $0.first { $0.role == "AXButton" && !toolLabels.contains($0.label) } != nil }
    }

    private static func codes(of block: AXNode) -> [MuseCode] {
        guard block.role == "AXStaticText", let prefix = flatPrefixes.first(where: { block.text.hasPrefix($0.0) }), prefix.1 == .agent
        else { return [] }
        return MuseCode.split(String(block.text.dropFirst(prefix.0.count))).codes
    }

    /// The forms in which older versions stored this message, so that it is not taken for a new one: every message with a
    /// button lost its short lines.
    private static func formerly(_ block: AXNode, _ text: String) -> [String] {
        if let prefix = flatPrefixes.first(where: { $0.1 == .agent && block.role == "AXStaticText" && block.text.hasPrefix($0.0) }) {
            return withToolbars(String(block.text.dropFirst(prefix.0.count))).filter { $0 != text }
        }
        guard block.role == "AXGroup", !isUser(block), hasOwnButton([block]) else { return [] }
        let old = tidy((toolHolder(block)?.children ?? [block]).map(sentences).joined(separator: "\n"))
        return old.isEmpty || old == text ? [] : [old]
    }

    /// Older versions kept the buttons above a piece of code, and its language beside them, as part of the text, except
    /// where no text stood right above them.
    private static func withToolbars(_ markdown: String) -> [String] {
        guard markdown.contains("```") else { return [] }
        // Private characters keep the places, so that the Markdown is read once and not for every form.
        let belowText: Character = "\u{E000}", elsewhere: Character = "\u{E001}"
        var lines: [String] = [], isInside = false, isBelowText = false
        for line in markdown.components(separatedBy: .newlines) {
            let words = trimmed(line)
            if words.hasPrefix("```") {
                isInside.toggle()
                if isInside { lines.append(String(isBelowText ? belowText : elsewhere) + words.drop { $0 == "`" }) }
                isBelowText = false
            } else if !isInside, !words.isEmpty {
                isBelowText = !words.hasPrefix("#")
            }
            lines.append(line)
        }
        let marked = plain(lines.joined(separator: "\n")).components(separatedBy: "\n")
        var forms: [String] = []
        for (hasLanguage, needsText) in [(false, true), (true, true), (false, false), (true, false)] {
            let form = tidy(
                marked.map { line in
                    guard let mark = line.first, mark == belowText || mark == elsewhere else { return line }
                    return mark == elsewhere && needsText ? "" : (hasLanguage ? line.dropFirst() + " " : "") + "Copy code Download code"
                }.joined(separator: "\n"))
            if !forms.contains(form) { forms.append(form) }
        }
        // A language that is not in the list stays in the text, in the spelling of the page.
        for isCapital in [false, true] {
            let form = tidy(
                marked.map { line in
                    guard let mark = line.first, mark == belowText || mark == elsewhere else { return line }
                    let language = String(line.dropFirst())
                    return languages.contains(language.lowercased())
                        ? "" : isCapital ? language.prefix(1).uppercased() + language.dropFirst() : language
                }.joined(separator: "\n"))
            if !forms.contains(form) { forms.append(form) }
        }
        return forms
    }

    /// Every choice of the marked labels left out. Beyond the third they go together.
    private static func withoutLabels(_ marked: String) -> [String] {
        let parts = marked.components(separatedBy: labelMarks.start)
        guard parts.count > 1 else { return [] }
        return (1..<1 << min(3, parts.count - 1)).map { choice in
            tidy(
                parts.enumerated().map { index, part in
                    let isLeftOut = index > 0 && choice & 1 << min(2, index - 1) != 0
                    return isLeftOut
                        ? part.components(separatedBy: labelMarks.end).dropFirst().joined()
                        : part.replacingOccurrences(of: labelMarks.end, with: "")
                }.joined())
        }
    }
    private static let labelMarks = (start: "\u{E000}", end: "\u{E001}")

    private static func isUser(_ block: AXNode) -> Bool {
        block.role == "AXGroup" && block.subrole.isEmpty && block.children.count == 2
            && block.children[0].role == "AXStaticText" && block.children[1].role == "AXGroup"
    }

    // MARK: Controls of a message. Told apart by their place, not by their words.

    static let toolLabels: Set<String> = ["React", "Reply", "More options", "Copy response"]
    private static func isTool(_ node: AXNode) -> Bool {
        toolLabels.contains(node.label) || (node.children.count == 1 && toolLabels.contains(node.children[0].label))
    }
    /// A group around one single control. Muse wraps every tool like this, but never a ready-made answer.
    private static func isLoneControl(_ node: AXNode) -> Bool {
        node.role == "AXGroup" && node.subrole.isEmpty && node.children.count == 1
            && ["AXButton", "AXPopUpButton"].contains(node.children[0].role)
    }
    private static let controlRoles: Set<String> = [
        "AXButton", "AXPopUpButton", "AXMenuButton", "AXRadioButton", "AXCheckBox", "AXComboBox",
    ]
    private static func isLoneMenu(_ node: AXNode) -> Bool { isLoneControl(node) && node.children[0].role == "AXPopUpButton" }

    /// The group that holds the bubbles of an answer next to its tools (React, Reply, More options).
    private static func toolHolder(_ node: AXNode) -> AXNode? { node.first(where: isToolHolder) }
    private static func isToolHolder(_ node: AXNode) -> Bool {
        node.children.contains { isLoneMenu($0) || $0.label == "React" || ($0.children.count == 1 && $0.children[0].label == "React") }
    }
    /// The tools: lone controls side by side, the first of them a menu.
    private static func toolBar(_ children: [AXNode]) -> Range<Int> {
        guard let last = children.lastIndex(where: isLoneMenu) else { return children.endIndex..<children.endIndex }
        let start = children[...last].lastIndex { !isLoneControl($0) }.map { $0 + 1 } ?? 0
        let end = children[last...].firstIndex { !isLoneControl($0) } ?? children.endIndex
        var first = children[start..<end].firstIndex(where: isLoneMenu) ?? start
        // A tool that nobody here knows has the size of its neighbours.
        let size = children[first].children[0].size
        func isAlike(_ node: AXNode) -> Bool {
            let other = node.children[0].size
            return size.width > 0 && size.height > 0 && abs(other.width - size.width) <= 4 && abs(other.height - size.height) <= 4
        }
        while first > start, isAlike(children[first - 1]) { first -= 1 }
        return first..<end
    }

    /// Nothing but buttons with words on them. nil if there is anything else.
    private static func buttonRow(_ node: AXNode) -> [AXNode]? {
        if node.role == "AXButton" { return tidy(node.label).isEmpty ? nil : [node] }
        guard node.role == "AXGroup", !node.children.isEmpty else { return nil }
        let rows = node.children.map(buttonRow)
        return rows.contains { $0 == nil } ? nil : rows.flatMap { $0 ?? [] }
    }

    struct OwnControls {
        /// What the agent said.
        var bubbles: [AXNode]
        /// Ready-made answers, in the order of the page. Answered ones are still there, but off.
        var options: [AXNode] = []
        /// They stand where answers stand, but look different. Also part of `unplaced`.
        var candidates: [AXNode] = []
        /// Controls whose meaning the page does not tell.
        var unplaced: [AXNode] = []
        /// The name of a card of Muse's own.
        var headings: [String] = []
    }

    /// Muse 20.1: a quick reply is a button right below the bubble, next to the
    /// wrapped tools, not wrapped itself and as wide as the bubble above it. "Show more" could stand there too, so
    /// buttons that do not fill that width, one by one or side by side, are left to Muse. A card of Muse's own (plan, folder access) has its button at the
    /// same place, but starts with a heading. Class names and DOM ids say nothing: both are made by the build.
    static func ownControls(_ block: AXNode) -> OwnControls {
        guard block.role == "AXGroup", block.subrole.isEmpty, !isUser(block), !isLoneControl(block) else {
            return OwnControls(bubbles: [block])
        }
        guard let holder = toolHolder(block) else {
            // Without tools it is no message, so its buttons are no answers.
            return OwnControls(bubbles: [block], unplaced: unknownControls(block))
        }
        let children = holder.children, bar = toolBar(children)
        func isKnownTool(_ node: AXNode) -> Bool {
            // A bare button below the bubble is an answer, even if it says "Reply".
            isTool(node) && !(node.role == "AXButton" && !bar.isEmpty)
        }
        let above = children[..<bar.lowerBound].filter { !isKnownTool($0) }
        let below = children[bar.upperBound...].filter { !isKnownTool($0) }
        let row = Array(above.reversed().prefix { buttonRow($0) != nil }.reversed())
        let bubbles = Array(above.dropLast(row.count)) + below
        let headings = above.filter { $0.role == "AXHeading" }.map(heading)
        let options = row.flatMap { buttonRow($0) ?? [] }, others = bubbles.flatMap(unknownControls)
        let says = !tidy(bubbles.map(text(of:)).joined(separator: "\n")).isEmpty
        let canAnswer =
            !options.isEmpty && headings.isEmpty && says && !others.contains(where: \.isEnabled) && !row.contains(where: isLoneControl)
        // Several can share a line, or stand in a group with a margin.
        func fill(_ buttons: [AXNode], _ width: CGFloat) -> Bool {
            let widths = buttons.map(\.size.width)
            return width > 0
                && (widths.allSatisfy { $0 >= width * 0.95 }
                    || widths.count > 1 && (widths.allSatisfy { $0 >= width * 0.8 } || widths.reduce(0, +) >= width * 0.8))
        }
        let width = above.dropLast(row.count).last?.size.width ?? 0, bare = row.filter { $0.role == "AXButton" }
        let isWide =
            (bare.isEmpty || fill(bare, width))
            && row.allSatisfy { group in
                group.role == "AXButton" || group.size.width >= width * 0.95 && fill(buttonRow(group) ?? [], group.size.width)
            }
        if canAnswer, width > 0, isWide { return OwnControls(bubbles: bubbles, options: options) }
        return OwnControls(bubbles: above + below, candidates: canAnswer ? options : [], unplaced: others + options, headings: headings)
    }

    /// Buttons in a message, without links, the tools and the copy button of a piece of code.
    private static func unknownControls(_ node: AXNode) -> [AXNode] {
        if controlRoles.contains(node.role) { return isTool(node) ? [] : [node] }
        if node.role == "AXLink" || isCode(node) || isCodeFrame(node) { return [] }
        // Requests and failures have cards of their own.
        if isNamedRequest(node) { return [] }
        let inline = inlineControls(node.children)
        return node.children.enumerated().flatMap { inline.contains($0) ? [] : unknownControls($1) }
    }

    /// Which children stand in the running text, right beside words or a link: a source, for example. They ask
    /// nothing. A button after a piece of code or below the bubble does not stand in the text.
    private static func inlineControls(_ children: [AXNode]) -> Set<Int> {
        var inline: Set<Int> = []
        func isControl(_ index: Int) -> Bool { controlRoles.contains(children[index].role) || isLoneControl(children[index]) }
        func isText(_ index: Int) -> Bool {
            guard children.indices.contains(index) else { return false }
            return inline.contains(index) || children[index].role == "AXLink"
                || children[index].role == "AXStaticText" && !tidy(children[index].text).isEmpty
        }
        for index in children.indices where isControl(index) && isText(index - 1) { inline.insert(index) }
        for index in children.indices.reversed() where isControl(index) && isText(index + 1) { inline.insert(index) }
        return inline
    }

    private static func isCode(_ node: AXNode) -> Bool { node.subrole == "AXPreformattedStyleGroup" }

    /// The piece of code alone in groups around it.
    private static func isWrappedCode(_ node: AXNode) -> Bool {
        isCode(node) || node.role == "AXGroup" && node.subrole.isEmpty && node.children.count == 1 && isWrappedCode(node.children[0])
    }

    private enum CodeBarUse {
        case text
        /// Labels that may be a language have `labelMarks` around them.
        case marked
        /// Only what older versions removed.
        case asBefore
    }

    /// WebKit also exposes a code toolbar as sibling buttons immediately before its preformatted body.
    /// Remove it before reading either the message or its possible actions. nil = there is none.
    private static func withoutCodeToolbars(_ node: AXNode, _ use: CodeBarUse = .text) -> AXNode? {
        guard !isCode(node), !node.children.isEmpty else { return nil }
        var children: [AXNode] = []
        var changed = false
        for child in node.children {
            if use == .asBefore ? isCode(child) : isWrappedCode(child) {
                let count = children.count
                while let previous = children.last,
                    isCodeToolbar(previous, use == .asBefore ? ["Copy code", "Download code"] : codeButtons)
                {
                    children.removeLast()
                    changed = true
                }
                func mark(_ label: AXNode) -> AXNode {
                    var label = label
                    if use == .marked { label.text = labelMarks.start + label.text + labelMarks.end }
                    return label
                }
                if use != .asBefore, let bar = children.last {
                    if let label = codeLabel(bar) {
                        // The only word of a frame is no word of the message. Elsewhere it may be one.
                        if languages.contains(tidy(label.text).lowercased()) || isCodeFrame(node) && !isToolHolder(node) {
                            children.removeLast()
                        } else {
                            children[children.count - 1].children = [mark(label)]
                        }
                        changed = true
                    } else if children.count < count, bar.role == "AXStaticText", isShortLabel(tidy(bar.text)) {
                        children[children.count - 1] = mark(bar)
                    }
                }
            }
            if let cleaned = withoutCodeToolbars(child, use) {
                children.append(cleaned)
                changed = true
            } else {
                children.append(child)
            }
        }
        guard changed else { return nil }
        var cleaned = node
        cleaned.children = children
        return cleaned
    }

    private static let codeButtons: Set<String> = ["Copy code", "Download code", "Copied"]
    private static func isCodeToolbar(_ node: AXNode, _ buttons: Set<String>) -> Bool {
        if node.role == "AXButton" { return buttons.contains(node.label) }
        return node.role == "AXGroup" && node.subrole.isEmpty && !node.children.isEmpty
            && node.children.allSatisfy { isCodeToolbar($0, buttons) }
    }

    private static let languages: Set<String> = [
        "applescript", "assembly", "bash", "batch", "c", "c#", "c++", "clojure", "cmake", "console", "cpp", "csharp", "css", "csv", "dart",
        "diff",
        "dockerfile", "elixir", "erlang", "f#", "fish", "go", "graphql", "groovy", "haskell", "html", "http", "ini", "java", "javascript",
        "js",
        "json", "jsonc", "jsx", "julia", "kotlin", "latex", "less", "lua", "makefile", "markdown", "matlab", "md", "nginx", "nim", "objc",
        "objective-c", "ocaml", "perl", "php", "plain text", "plaintext", "powershell", "protobuf", "py", "python", "r", "rb", "ruby",
        "rust",
        "sass", "scala", "scss", "sh", "shell", "sql", "svelte", "swift", "terminal", "tex", "text", "toml", "ts", "tsx", "txt",
        "typescript",
        "vim", "vue", "xml", "yaml", "yml", "zig", "zsh",
    ]

    /// The only words of a bar that holds nothing else but the buttons of a piece of code.
    private static func codeLabel(_ bar: AXNode) -> AXNode? {
        var labels: [AXNode] = [], buttons = 0
        func isBar(_ node: AXNode) -> Bool {
            if node.role == "AXStaticText" {
                labels.append(node)
            } else if isCodeToolbar(node, codeButtons) {
                buttons += 1
            } else {
                return node.role == "AXGroup" && node.subrole.isEmpty && node.children.allSatisfy(isBar)
            }
            return true
        }
        guard bar.role == "AXGroup", isBar(bar), buttons > 0, labels.count == 1, isShortLabel(tidy(labels[0].text)) else { return nil }
        return labels[0]
    }
    private static func isShortLabel(_ words: String) -> Bool {
        !words.isEmpty && words.count <= 20 && words.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?:。！？：…")) == nil
    }

    /// A piece of code with its bar. The bar holds the language and the buttons, and no sentence.
    private static func isCodeFrame(_ node: AXNode) -> Bool {
        guard node.children.contains(where: isCode) else { return false }
        let words = node.children.filter { !isCode($0) }.flatMap(\.all).filter { $0.role == "AXStaticText" }.map { tidy($0.text) }.filter {
            !$0.isEmpty
        }
        return words.count <= 1 && words.allSatisfy(isShortLabel)
    }

    /// A block with a button of its own is a card (title, short line, button), which the Markdown form
    /// leaves out, or a question with a ready-made answer. Never lose the question.
    private static func sentences(_ node: AXNode) -> String {
        var parts: [String] = []
        func add(_ node: AXNode) {
            switch node.role {
            case "AXButton", "AXPopUpButton", "AXHeading": return
            case "AXStaticText":
                let words = tidy(node.text)
                if words.count >= 20 || asks(words) { parts.append(words) }
            default: node.children.forEach(add)
            }
        }
        add(node)
        return parts.joined(separator: "\n")
    }

    private static func text(of node: AXNode) -> String { text(of: node, withButtons: false) }
    private static func text(of node: AXNode, withButtons: Bool) -> String {
        if node.role == "AXButton" || node.role == "AXPopUpButton" { return "" }
        if node.role == "AXStaticText" { return node.text }
        // A link splits the sentence that it stands in. The parts keep their spaces.
        let isLine = node.children.contains { $0.role == "AXLink" }
        // The bar of a piece of code is not what the agent said. The Markdown form does not have it either.
        let hasBar = isCodeFrame(node) && node.first { $0.role == "AXButton" } != nil
        let children = hasBar ? node.children.filter(isCode) : node.children
        let inline = withButtons ? inlineControls(children) : []
        var parts = "", isAfterButton = false
        for (index, child) in children.enumerated() {
            let isButton = inline.contains(index)
            let words =
                isButton ? tidy(child.first { controlRoles.contains($0.role) }?.label ?? "") : text(of: child, withButtons: withButtons)
            if words.isEmpty { continue }
            parts += (parts.isEmpty ? "" : isButton || isAfterButton ? " " : isLine ? "" : "\n") + words
            isAfterButton = isButton
        }
        return node.role == "AXLink" ? parts : tidy(parts)
    }

    // MARK: One wording for both forms

    /// Same line breaks for both forms: no blank lines, no space at the ends.
    static func tidy(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Markdown to the words that the page shows.
    static func plain(_ markdown: String) -> String {
        var text = MuseCode.split(markdown).rest
        for (mark, replacement) in marks {
            text = mark.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
        }
        return tidy(text)
    }
    /// Compiled once: every message further up goes through them with every look.
    private static let marks: [(NSRegularExpression, String)] = [
        (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),  // link
        (#"(?m)^\s*(```.*|---+|#{1,6}\s+)"#, ""),
        (#"(?m)^\s*(>\s*)+"#, ""),
        (#"(?m)^\s*([-*+]|\d+[.)])\s+"#, ""),
        (#"\*\*|__|`|~~"#, ""),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    /// Letters and digits, plus whether it asks. Enough to know a message again at the same place.
    static func key(_ text: String) -> String {
        let bare = withoutCodes(text).replacingOccurrences(of: #"(?m)^\s*([-*+•]|\d+[.)])(\s+|$)"#, with: "", options: .regularExpression)
        let letters = String(bare.filter { $0.isLetter || $0.isNumber })
        return letters.isEmpty ? tidy(text) : letters + (asks(withoutCodes(text)) ? "?" : "")
    }

    /// The words without what only one of the two forms shows: line breaks, list marks, Markdown marks.
    /// Unlike `key` it keeps every other sign, so "/a/b" and "/ab" stay two messages.
    static func form(_ text: String) -> String {
        let bare = withoutCodes(text).replacingOccurrences(of: #"(?m)^\s*([-*+•]|\d+[.)])(\s+|$)"#, with: "", options: .regularExpression)
        let marks: Set<Character> = ["*", "`", "~", "|", "-", "\\"]
        let words = bare.split(whereSeparator: \.isWhitespace).filter { !$0.allSatisfy(marks.contains) }
        let result = words.joined().filter { $0 != "*" && $0 != "`" && $0 != "\\" }
        return result.isEmpty ? tidy(text) : result
    }

    /// Only one of the two forms has them.
    private static func withoutCodes(_ text: String) -> String {
        MuseCode.split(text).codes.reduce(text) { $0.replacingOccurrences(of: $1.raw, with: "") }
    }

    static func asks(_ text: String) -> Bool {
        guard let last = text.last(where: { !$0.isWhitespace }) else { return false }
        return last == "?" || last == "？"
    }

    // MARK: Cards

    /// Only an exact word gives a button a meaning. All others are shown as they are.
    private static let roles: [String: (id: String, role: OptionRole)] = [
        "Deny": ("deny", .deny), "Allow": ("allow", .approve), "Always allow": ("always", .approveAlways),
    ]

    static func cardID(_ page: String, _ element: UInt64) -> String { "muse-\(page)-\(element)" }

    /// A list in an ordinary message has the same subrole, but no name. Its items can have
    /// buttons, for example for copying code.
    private static func isNamedRequest(_ node: AXNode) -> Bool {
        node.subrole == "AXApplicationGroup" && !node.label.isEmpty && buttonRow(node) == nil
            && (node.label.hasPrefix(approvalPrefix) || node.first { $0.role == "AXButton" } != nil)
    }

    /// Requests of Muse itself: a group with words and buttons that are on. It has a name, or it is a block of
    /// its own (`isInside` false).
    private static func requests(_ block: AXNode) -> [AXNode] { requests(block, isInside: false) }
    private static func requests(_ node: AXNode, isInside: Bool) -> [AXNode] {
        if ["AXApplicationDialog", "AXApplicationAlertDialog", "AXApplicationAlert", "AXApplicationStatus"].contains(node.subrole) {
            return []
        }
        guard node.subrole == "AXApplicationGroup", !isInside || !node.label.isEmpty else {
            return node.children.flatMap { requests($0, isInside: true) }
        }
        let content = node.all.dropFirst()
        let isRequest =
            buttonRow(node) == nil && !text(of: node).isEmpty && !content.contains { $0.role == "AXTextArea" || $0.role == "AXTextField" }
            && content.contains { $0.role == "AXButton" && $0.isEnabled && !tidy($0.label).isEmpty && !isTool($0) }
        return isRequest ? [node] : []
    }
    /// The same with a name in the rest of the page, and with a choice of at least two.
    private static func requestsOutside(_ node: AXNode) -> [AXNode] {
        if ["AXApplicationLog", "AXApplicationDialog", "AXApplicationAlertDialog"].contains(node.subrole) { return [] }
        if node.subrole == "AXApplicationGroup", !node.label.isEmpty {
            return requests(node).filter { answers($0).filter(\.isEnabled).count > 1 }
        }
        return node.children.flatMap(requestsOutside)
    }
    private static func leftToMuse(_ group: AXNode, id: String) -> MuseCard {
        let words = tidy(text(of: group)).components(separatedBy: "\n") + answers(group).filter(\.isEnabled).map { tidy($0.label) }
        return MuseCard(
            card: ActionCard(
                id: id, kind: .handOff, title: tidy(group.label), body: words.joined(separator: "\n"), options: [],
                handOffFunction: .openVendor, staysAfterAnswer: false), buttons: [:])
    }

    /// The Markdown form says that Muse offers something here, but not with which words, and it has no buttons.
    private static func coded(_ block: AXNode, id: String) -> MuseCard? {
        let codes = codes(of: block), unknown = codes.filter { $0.kind == .unknown }.map(\.raw)
        let isReply = codes.contains { $0.kind == .quickReply }
        // A hosted widget in the transcript is a reference, with no pending action on its own.
        guard isReply || !unknown.isEmpty, let (_, text) = message(block) else { return nil }
        return MuseCard(
            card: ActionCard(
                id: id, kind: .handOff, title: "", body: isReply ? text : unknown.joined(separator: "\n"), options: [],
                handOffFunction: .openVendor, staysAfterAnswer: false), buttons: [:], showsMessage: isReply)
    }

    /// The question with every ready-made answer in the words of the page. nil if there is none, or if it was
    /// answered: Muse switches the button off then and adds the answer as a message of the user.
    private static func quickReply(_ block: AXNode, _ found: [AXNode], id: String) -> MuseCard? {
        guard found.contains(where: \.isEnabled), let (_, question) = message(block) else { return nil }
        var options: [CardOption] = [], buttons: [String: AXNode] = [:]
        for (index, node) in found.enumerated() {
            // Two buttons with one label cannot be told apart by the user.
            let isUnique = found.filter { $0.label == node.label }.count == 1
            options.append(
                CardOption(
                    id: String(index), label: node.label, role: roles[node.label]?.role ?? .choice, isEnabled: node.isEnabled && isUnique))
            buttons[String(index)] = node
        }
        let approves = options.contains { $0.role == .approve || $0.role == .approveAlways }
        return MuseCard(
            card: ActionCard(
                id: id, kind: approves ? .approval : .choice, title: "", body: question, options: options, staysAfterAnswer: false,
                isQuickReply: !approves),
            buttons: buttons, isQuickReply: true, showsMessage: true)
    }

    /// Buttons that the page does not explain. Never pressed from here and never left out.
    private static func unplaced(_ block: AXNode, afterRetry: Bool, id: String) -> MuseCard? {
        // The answer of a failed turn has the retry card.
        if block.subrole == "AXApplicationStatus" || afterRetry && message(block) == nil { return nil }
        var parts = OwnControls(bubbles: [block])
        if block.role == "AXButton" || isLoneControl(block) || block.subrole == "AXApplicationAlert" {
            parts.unplaced = unknownControls(block)
        } else {
            parts = ownControls(block)
        }
        let open = parts.unplaced.filter { $0.isEnabled && !(afterRetry && $0.label == "Try again") }
        guard !open.isEmpty else { return nil }
        // The message above the card has the rest.
        let shown = Set((message(block, withButtons: false)?.1 ?? "").components(separatedBy: "\n") + parts.headings)
        let words = tidy(parts.bubbles.map(text(of:)).joined(separator: "\n")).components(separatedBy: "\n").filter {
            !$0.isEmpty && !shown.contains($0)
        }
        let labels = open.map { tidy($0.label) }.filter { !$0.isEmpty }
        return MuseCard(
            card: ActionCard(
                id: id, kind: .handOff, title: parts.headings.joined(separator: "\n"), body: (words + labels).joined(separator: "\n"),
                options: [], handOffFunction: .openVendor, staysAfterAnswer: false), buttons: [:])
    }

    private static func approval(_ group: AXNode, id: String) -> MuseCard {
        let content = group.all.dropFirst()
        let opener = content.first { $0.role == "AXButton" && $0.label.hasSuffix("See details") }
        let description =
            content.first { $0.role == "AXButton" && ($0.label.hasSuffix("See details") || $0.label.hasSuffix("Hide details")) }
            .map { tidy(String($0.label.dropLast($0.label.hasSuffix("See details") ? 11 : 12))) } ?? ""

        var question = ""
        var lines: [CardDetail] = []
        func add(_ node: AXNode, inCode: Bool) {
            let inCode = inCode || node.subrole == "AXCodeStyleGroup" || node.subrole == "AXPreformattedStyleGroup"
            if node.role == "AXButton" { return }
            if node.role == "AXStaticText" {
                let words = trimmed(node.text)
                if words.isEmpty || words == "Request" { return }
                if inCode || isPath(words) {
                    lines.append(CardDetail(isPath(words) ? .path : .command, words))
                } else if question.isEmpty {
                    question = words
                } else if words != description {
                    lines.append(CardDetail(.text, words))
                }
            }
            node.children.forEach { add($0, inCode: inCode) }
        }
        group.children.forEach { add($0, inCode: false) }
        // Without a path or a command the user cannot know what is being approved.
        let saysWhat = lines.contains { $0.kind != .text }
        let isShown = opener == nil && saysWhat
        var options: [CardOption] = []
        var buttons: [String: AXNode] = [:]
        for (index, node) in answers(group).enumerated() {
            // Two buttons with one label give two options with one id. CardGuard refuses those.
            let known = roles[node.label], id = known?.id ?? "other\(index)"
            // It may allow something in words that nobody here knows, so it needs the details as well.
            options.append(
                CardOption(id: id, label: node.label, role: known?.role ?? .choice, isEnabled: node.isEnabled && (known != nil || isShown)))
            buttons[id] = node
        }
        let name = group.label.hasPrefix(approvalPrefix) ? String(group.label.dropFirst(approvalPrefix.count)) : group.label
        let card = ActionCard(
            id: id, kind: .approval, title: trimmed(name),
            body: [question, description].filter { !$0.isEmpty }.joined(separator: "\n"),
            details: isShown ? .shown(lines) : .collapsed,
            options: options, responseWindow: .muse, staysAfterAnswer: false)
        return MuseCard(card: card, buttons: buttons, disclosure: opener)
    }

    /// Every button of a request except those that only open, close or copy its details.
    private static func answers(_ node: AXNode) -> [AXNode] {
        if node.role == "AXButton" {
            return tidy(node.label).isEmpty || node.label.hasSuffix("See details") || node.label.hasSuffix("Hide details") ? [] : [node]
        }
        return node.role == "AXLink" || node.subrole == "AXPreformattedStyleGroup" ? [] : node.children.flatMap(answers)
    }

    static func isPath(_ text: String) -> Bool { text.hasPrefix("/") || text.hasPrefix("~") }

    /// Headings "Allow access to …" that still have their button. The button only opens Muse's settings,
    /// so it is never offered.
    private static func folderCards(_ block: AXNode) -> [AXNode] {
        guard block.first(where: { $0.role == "AXButton" && $0.label == folderPrefix }) != nil else { return [] }
        return block.all.filter { $0.role == "AXHeading" && heading($0).hasPrefix(folderPrefix) }
    }
    private static func heading(_ node: AXNode) -> String { node.label.isEmpty ? text(of: node) : tidy(node.label) }
    private static func folder(_ node: AXNode, id: String) -> MuseCard {
        MuseCard(
            card: ActionCard(
                id: id, kind: .handOff, title: heading(node), options: [],
                handOffFunction: .openVendor, staysAfterAnswer: false), buttons: [:])
    }

    /// "Delivery not confirmed" or a failed answer, with a "Try again" button.
    private static func retry(_ turn: [AXNode], isGenerating: Bool, id: (AXNode) -> String) -> MuseCard? {
        let buttons = turn.filter { $0.role == "AXButton" && $0.label == "Try again" }
        guard !isGenerating, let last = buttons.last else { return nil }
        let alert = turn.last { $0.subrole == "AXApplicationAlert" }.map(text(of:)) ?? ""
        // More than one gives two options with one id, which CardGuard refuses.
        let options = buttons.map { CardOption(id: "retry", label: "Try again", role: .retry, isEnabled: $0.isEnabled) }
        return MuseCard(
            card: ActionCard(
                id: id(last), kind: .retry, title: alert.isEmpty ? "Try again" : alert,
                options: options, staysAfterAnswer: false), buttons: ["retry": last])
    }

    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension MuseRecognizer {
    /// Keep vendor structure separate from the text sent to delivery and card recognition.
    private static func messageLayout(_ block: AXNode, _ text: String) -> MessageLayout? {
        if block.role == "AXStaticText", let prefix = flatPrefixes.first(where: { $0.1 == .agent && block.text.hasPrefix($0.0) }) {
            return .markdown(MuseCode.split(String(block.text.dropFirst(prefix.0.count))).rest)
        }
        guard let content = try? layoutBlocks(ownControls(block).bubbles, depth: 0),
            content.contains(where: { block in
                if case .paragraph(let spans) = block { return spans.contains { !$0.isPlain } }
                return true
            })
        else { return nil }
        let layout = MessageLayout(content)
        // Everything that the plain text says has to be there, in the same order.
        var rest = form(layout.copyText)[...]
        for character in form(text) {
            guard let place = rest.firstIndex(of: character) else { return nil }
            rest = rest[rest.index(after: place)...]
        }
        return layout
    }

    private static func isRequest(_ block: AXNode) -> Bool {
        guard block.role == "AXGroup" else { return false }
        let parts = ownControls(block)
        return !parts.unplaced.isEmpty && parts.bubbles.contains { $0.first { $0.role == "AXHeading" } != nil }
    }

    /// The tree does not tell how its pieces belong together. The plain text is better than a wrong form.
    private struct Unclear: Error {}

    private static func layoutBlocks(_ node: AXNode, depth: Int) throws -> [MessageBlock] {
        if isCode(node) {
            let code = try codeText(node)
            return code.isEmpty ? [] : [.code(code, language: nil)]
        }
        if isCodeFrame(node), node.first(where: { $0.role == "AXButton" }) != nil {
            return try node.children.filter(isCode).flatMap { try layoutBlocks($0, depth: depth) }
        }
        if node.role == "AXHeading" {
            let spans = try layoutSpans(node)
            return spans.isEmpty
                ? node.label.isEmpty ? [] : [.heading([MessageSpan(node.label)], level: node.headingLevel ?? 2)]
                : [.heading(spans, level: node.headingLevel ?? 2)]
        }
        if node.role == "AXTable" {
            let rows = node.children.filter { $0.role == "AXRow" }
            let cells = rows.map { $0.children.filter { $0.role == "AXCell" || $0.role == "AXColumnHeader" } }
            guard !cells.isEmpty, cells.allSatisfy({ !$0.isEmpty }) else { throw Unclear() }
            let header = cells.first?.contains { $0.role == "AXColumnHeader" || $0.subrole == "AXColumnHeader" } ?? false
            return [.table(try cells.map { try $0.map(layoutSpans) }, hasHeader: header)]
        }
        if nativeList(node) {
            return try node.children.filter { !isTool($0) }.flatMap { item -> [MessageBlock] in
                let marker = item.children.first { $0.role == "AXListMarker" }.map { $0.text.isEmpty ? $0.label : $0.text }
                let ordinal = marker.flatMap { Int($0.prefix(while: \.isNumber)) }
                return try layoutBlocks(item, depth: depth + 1).enumerated().map { index, block in
                    guard case .paragraph(let spans) = block else { return block }
                    return index == 0 ? .listItem(spans, ordinal: ordinal, depth: depth) : .listText(spans, ordinal: ordinal, depth: depth)
                }
            }
        }
        let blocks = try layoutBlocks(node.children, inline: inlineControls(node.children), depth: depth)
        guard node.subrole == "AXBlockQuote" else { return blocks }
        return blocks.map { if case .paragraph(let spans) = $0 { return .quote(spans) } else { return $0 } }
    }

    /// Text, links and inline code side by side are one paragraph. Every other element stands on its own.
    private static func layoutBlocks(_ children: [AXNode], inline: Set<Int> = [], depth: Int) throws -> [MessageBlock] {
        var blocks: [MessageBlock] = [], line: [InlinePiece] = [], isBelowGroup = false
        func endLine(beforeGroup: Bool) throws {
            defer { line = [] }
            let spans = try joined(line)
            guard let first = spans.first?.text.first, let last = spans.last?.text.last,
                spans.contains(where: { !$0.text.allSatisfy(\.isWhitespace) })
            else { return }
            // A space there says that the sentence goes on.
            if isBelowGroup && first.isWhitespace || beforeGroup && last.isWhitespace { throw Unclear() }
            blocks.append(.paragraph(spans))
            isBelowGroup = false
        }
        for (index, child) in children.enumerated() {
            if inline.contains(index) {
                if let control = child.first(where: { controlRoles.contains($0.role) }) {
                    line.append(InlinePiece(.control, [MessageSpan(control.label)]))
                }
            } else if let piece = try inlinePiece(child) {
                line.append(piece)
            } else if !controlRoles.contains(child.role), !isTool(child), child.role != "AXListMarker", child.role != "AXImage" {
                let own = try layoutBlocks(child, depth: depth)
                guard !own.isEmpty else { continue }
                let isGroup = child.role == "AXGroup" && child.subrole.isEmpty && !isCodeFrame(child)
                try endLine(beforeGroup: isGroup)
                blocks += own
                isBelowGroup = isGroup
            }
        }
        try endLine(beforeGroup: false)
        return blocks
    }

    private static func nativeList(_ node: AXNode) -> Bool {
        node.role == "AXList"
            || (node.subrole == "AXApplicationGroup" && node.label.isEmpty
                && !node.children.isEmpty && node.children.allSatisfy { $0.role == "AXGroup" || $0.role == "AXListItem" })
    }

    /// For places that hold no blocks: a heading and a table cell.
    private static func layoutSpans(_ node: AXNode) throws -> [MessageSpan] {
        try layoutBlocks(node.children, inline: inlineControls(node.children), depth: 0).reduce(into: []) { spans, block in
            guard case .paragraph(let next) = block else { throw Unclear() }
            spans += (spans.isEmpty ? [] : [MessageSpan("\n")]) + next
        }
    }

    private struct InlinePiece {
        enum Kind { case text, code, link, control }
        var kind: Kind
        var spans: [MessageSpan]
        init(_ kind: Kind, _ spans: [MessageSpan]) { (self.kind, self.spans) = (kind, spans) }
    }

    /// nil = not part of a line.
    private static func inlinePiece(_ node: AXNode) throws -> InlinePiece? {
        if node.role == "AXStaticText" { return InlinePiece(.text, [MessageSpan(node.text.isEmpty ? node.label : node.text)]) }
        if node.role == "AXLink" {
            let text = text(of: node)
            return InlinePiece(.link, [MessageSpan(text.isEmpty ? node.label : text, link: node.link ?? URL(string: node.label))])
        }
        if node.subrole == "AXCodeStyleGroup" { return InlinePiece(.code, [MessageSpan(try codeText(node, isLine: true), code: true)]) }
        guard node.subrole.hasSuffix("StyleGroup"), !isCode(node) else { return nil }
        return InlinePiece(.text, try layoutSpans(node))
    }

    /// Spaces show what belongs together. Without them two texts are two lines, as in the plain text.
    private static func joined(_ line: [InlinePiece]) throws -> [MessageSpan] {
        var spans: [MessageSpan] = [], before = InlinePiece.Kind.text
        let hasLink = line.contains { $0.kind == .link }
        for piece in line {
            let words = piece.spans.map(\.text).joined()
            guard let first = words.first else { continue }
            if let last = spans.last(where: { !$0.text.isEmpty })?.text.last, !last.isWhitespace, !first.isWhitespace {
                let isText = before == .text && piece.kind == .text
                // ".gitignore" begins with a full stop, but does not end a sentence.
                let ends =
                    ".,;:!?)]}%…。，、；：！？）】》」』".contains(first)
                    && !(words.dropFirst().first.map { $0.isLetter || $0.isNumber } ?? false && first.isASCII)
                if before == .control || piece.kind == .control {
                    spans.append(MessageSpan(" "))
                } else if ends || "([{（【《「『".contains(last)
                    || !isText && ("\"'“‘«/=@#-".contains(last) || "\"'”’»/-".contains(first) || isWide(last) || isWide(first))
                {
                    // They touch each other.
                } else if isText || !hasLink {
                    spans.append(MessageSpan("\n"))
                } else {
                    throw Unclear()
                }
            }
            spans += piece.spans
            before = piece.kind
        }
        return spans
    }

    /// Chinese and Japanese have no spaces between words.
    private static func isWide(_ character: Character) -> Bool { character.unicodeScalars.first.map { $0.value >= 0x2E80 } ?? false }

    /// The block's own value has the real lines. Otherwise groups are lines, and texts side by side are pieces of one
    /// text if they show it by their line breaks or spaces.
    private static func codeText(_ node: AXNode, isLine: Bool = false) throws -> String {
        if !node.text.isEmpty { return node.text }
        let children = node.children.filter { !controlRoles.contains($0.role) && $0.role != "AXImage" }
        if children.count == 1 { return try codeText(children[0], isLine: isLine) }
        let areLines = !isLine && children.allSatisfy { $0.role == "AXGroup" }
        let parts = try children.map { try codeText($0, isLine: isLine || areLines) }
        if areLines { return parts.map { $0.hasSuffix("\n") ? String($0.dropLast()) : $0 }.joined(separator: "\n") }
        let pieces = parts.filter { !$0.isEmpty }
        guard pieces.count > 1 else { return pieces.first ?? "" }
        guard isLine || !children.contains(where: { $0.role == "AXGroup" }) else { throw Unclear() }
        let areJoined = isLine || pieces.contains { $0.contains("\n") || $0.last == " " || $0.first == " " && !$0.hasPrefix("  ") }
        func isWord(_ character: Character?) -> Bool { character.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false }
        // A highlighter splits no word, so a space or a line break between them was lost.
        guard areJoined, !zip(pieces, pieces.dropFirst()).contains(where: { isWord($0.last) && isWord($1.first) }) else { throw Unclear() }
        return pieces.joined()
    }
}

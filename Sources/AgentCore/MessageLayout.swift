import Foundation

/// Optional presentation alongside the plain text used for matching and delivery.
public struct MessageLayout: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable { case native, markdown }

    public var blocks: [MessageBlock]
    public var source: Source

    public init(_ blocks: [MessageBlock], source: Source = .native) {
        self.blocks = blocks
        self.source = source
    }

    /// For one and the same text. Markdown says more than the page. Otherwise the last reading counts, also if it has none.
    public static func latest(_ new: Self?, after old: Self?) -> Self? {
        old?.source == .markdown && new?.source != .markdown ? old : new
    }

    public var copyText: String { blocks.map(\.copyText).joined(separator: "\n\n") }

    public static func markdown(_ source: String) -> Self? {
        guard let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)) else { return nil }
        var slices: [MarkdownSlice] = []
        for run in parsed.runs {
            let parts = run.presentationIntent?.components ?? []
            if slices.last?.parts != parts { slices.append(MarkdownSlice(parts: parts)) }
            let inline = run.inlinePresentationIntent ?? []
            // The plain text shows a single line break as one, so the formatted text does too.
            let text = inline.contains(.softBreak) ? "\n" : String(parsed[run.range].characters)
            let span = MessageSpan(
                text, bold: inline.contains(.stronglyEmphasized),
                italic: inline.contains(.emphasized), code: inline.contains(.code),
                strike: inline.contains(.strikethrough), link: run.link)
            slices[slices.count - 1].spans.append(span)
        }

        var blocks: [MessageBlock] = []
        var index = slices.startIndex
        var items: Set<Int> = []
        while index < slices.endIndex {
            let slice = slices[index]
            if let table = slice.table {
                let cells = slices[index...].prefix { $0.table?.identity == table.identity }
                blocks.append(.table(MarkdownSlice.tableRows(cells, columns: table.columns), hasHeader: true))
                index += cells.count
            } else {
                if case .listItem(let spans, let ordinal, let depth) = slice.block, let item = slice.item,
                    !items.insert(slice.parts[item].identity).inserted
                {
                    blocks.append(.listText(spans, ordinal: ordinal, depth: depth))
                } else {
                    blocks.append(slice.block)
                }
                index += 1
            }
        }
        guard !blocks.isEmpty else { return nil }
        if blocks.count == 1, case .paragraph(let spans) = blocks[0], spans.allSatisfy(\.isPlain) {
            return nil
        }
        return Self(blocks, source: .markdown)
    }
}

public struct MessageSpan: Codable, Hashable, Sendable {
    public var text: String
    public var bold: Bool
    public var italic: Bool
    public var code: Bool
    public var strike: Bool
    public var link: URL?

    public init(
        _ text: String, bold: Bool = false, italic: Bool = false, code: Bool = false,
        strike: Bool = false, link: URL? = nil
    ) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.code = code
        self.strike = strike
        self.link = link
    }

    public var safeLink: URL? {
        guard let link, let scheme = link.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return nil }
        return link
    }

    public var isPlain: Bool { !bold && !italic && !code && !strike && safeLink == nil }

    /// Neighbouring spans with the same link are one link for the reader.
    public static func pieces(_ spans: [MessageSpan]) -> [LinkedText] {
        spans.reduce(into: []) { pieces, span in
            if pieces.last?.link == span.safeLink, !pieces.isEmpty {
                pieces[pieces.count - 1].spans.append(span)
            } else {
                pieces.append(LinkedText(spans: [span], link: span.safeLink))
            }
        }
    }
}

public struct LinkedText {
    public var spans: [MessageSpan]
    public var link: URL?
    public var words: String { spans.map(\.text).joined() }

    /// The full address, unless the words already are the address.
    public var target: String? {
        guard let link else { return nil }
        let address = link.scheme?.lowercased() == "mailto" ? String(link.absoluteString.dropFirst(7)) : link.absoluteString
        let shown = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return [address, link.absoluteString].contains { $0 == shown || $0 == shown + "/" } ? nil : address
    }

    /// Where the link really leads, if its words name another place.
    public var otherHost: String? {
        guard let link, let target else { return nil }
        let isMail = link.scheme?.lowercased() == "mailto"
        let place = isMail ? String(target.prefix { $0 != "?" }) : link.host ?? target
        let host = Self.host(place)
        let named = words.split(whereSeparator: \.isWhitespace).compactMap { Self.host(String($0), skipsFiles: true) }
        return named.contains { $0 != host } ? place : nil
    }

    private static let address = try! NSRegularExpression(
        pattern:
            #"^(?:[a-z][a-z0-9+.-]*:/*)?(?:[^/@\s]*@)?((?:\d{1,3}\.){3}\d{1,3}|(?:[\p{L}\p{M}\p{N}_-]+\.)+[\p{L}\p{M}][\p{L}\p{M}\p{N}-]+)\.?(?::\d+)?(?:[/?#\\].*)?$"#,
        options: .caseInsensitive)

    /// Only those that are rare as the end of an address.
    private static let fileEndings: Set<String> = [
        "bash", "bat", "bmp", "cfg", "conf", "cpp", "cs", "css", "csv", "cxx", "dmg", "doc", "docx", "entitlements", "env", "gif",
        "gitignore", "gradle",
        "gz", "heic", "hpp", "htm", "html", "ini", "ipynb", "java", "jpeg", "jpg", "js", "json", "jsonl", "jsx", "kt", "lock", "log", "lua",
        "md", "mdx",
        "mjs", "mp3", "mp4", "pdf", "php", "pkg", "plist", "png", "ppt", "pptx", "ps1", "py", "rb", "rs", "rtf", "sass", "scss", "sh",
        "sql",
        "storyboard", "svg", "swift", "tex", "toml", "ts", "tsx", "txt", "vue", "wav", "webp", "xcodeproj", "xls", "xlsx", "xml", "yaml",
        "yml", "zsh",
    ]

    /// nil if this does not look like an address. `skipsFiles`: nor for the bare name of a file.
    private static func host(_ word: String, skipsFiles: Bool = false) -> String? {
        let word = word.trimmingCharacters(in: CharacterSet(charactersIn: "()[]{}<>\"'“”‘’«»,;:!?。，；：！？（）"))
        guard let match = address.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)),
            let range = Range(match.range(at: 1), in: word)
        else { return nil }
        let labels = word[range].lowercased().split(separator: ".").map(String.init)
        if skipsFiles, word == word[range] || word == word[range] + ".", labels[0] != "www", fileEndings.contains(labels[labels.count - 1]),
            Set(["com", "co", "org", "net"]).isDisjoint(with: labels)
        {
            return nil
        }
        // Letters that only look alike differ in the form that is used for the connection.
        let host = (URL(string: "https://\(word[range])")?.host ?? String(word[range])).lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

public enum MessageBlock: Codable, Hashable, Sendable {
    case paragraph([MessageSpan])
    case heading([MessageSpan], level: Int)
    case listItem([MessageSpan], ordinal: Int?, depth: Int)
    /// A further paragraph of the item above, which has the marker.
    case listText([MessageSpan], ordinal: Int?, depth: Int)
    case quote([MessageSpan])
    case code(String, language: String?)
    case table([[[MessageSpan]]], hasHeader: Bool)
    case divider

    var copyText: String {
        func words(_ spans: [MessageSpan]) -> String {
            MessageSpan.pieces(spans).map { piece in piece.words + (piece.target.map { " (\($0))" } ?? "") }.joined()
        }
        func item(_ spans: [MessageSpan], _ ordinal: Int?, _ depth: Int, isFirst: Bool) -> String {
            let marker = ordinal.map { "\($0). " } ?? "• "
            let margin = String(repeating: "  ", count: max(0, min(depth, 12))),
                below = margin + String(repeating: " ", count: marker.count)
            return (isFirst ? margin + marker : below) + words(spans).replacingOccurrences(of: "\n", with: "\n" + below)
        }
        switch self {
        case .paragraph(let spans), .heading(let spans, _): return words(spans)
        case .listItem(let spans, let ordinal, let depth): return item(spans, ordinal, depth, isFirst: true)
        case .listText(let spans, let ordinal, let depth): return item(spans, ordinal, depth, isFirst: false)
        case .quote(let spans): return "> " + words(spans).replacingOccurrences(of: "\n", with: "\n> ")
        case .code(let code, _): return code
        case .table(let rows, _): return rows.map { $0.map(words).joined(separator: "\t") }.joined(separator: "\n")
        case .divider: return "—"
        }
    }
}

private struct MarkdownSlice {
    var parts: [PresentationIntent.IntentType]
    var spans: [MessageSpan] = []

    var table: (identity: Int, columns: Int)? {
        for part in parts {
            if case .table(let columns) = part.kind { return (part.identity, columns.count) }
        }
        return nil
    }

    var item: Int? {
        parts.firstIndex {
            if case .listItem = $0.kind { return true }; return false
        }
    }

    static func tableRows(_ cells: ArraySlice<Self>, columns: Int) -> [[[MessageSpan]]] {
        var rows: [[[MessageSpan]]] = []
        var rowID: Int?
        for cell in cells {
            guard
                let row = cell.parts.first(where: {
                    switch $0.kind {
                    case .tableHeaderRow, .tableRow: return true;
                    default: return false
                    }
                }), let first = cell.parts.first, case .tableCell(let column) = first.kind,
                (0..<columns).contains(column)
            else { continue }
            if row.identity != rowID {
                rows.append(Array(repeating: [], count: columns))
                rowID = row.identity
            }
            rows[rows.count - 1][column].append(contentsOf: cell.spans)
        }
        return rows
    }

    var block: MessageBlock {
        switch parts.first?.kind {
        case .header(let level): return .heading(spans, level: level)
        case .codeBlock(let language): return .code(spans.map(\.text).joined(), language: language)
        case .thematicBreak: return .divider
        default: break
        }
        if let item, case .listItem(let ordinal) = parts[item].kind {
            let ordered = parts.dropFirst(item + 1).first?.kind == .orderedList
            let depth = parts.dropFirst(item + 1).filter {
                if case .listItem = $0.kind { return true }; return false
            }.count
            return .listItem(spans, ordinal: ordered ? ordinal : nil, depth: depth)
        }
        if parts.contains(where: { $0.kind == .blockQuote }) { return .quote(spans) }
        return .paragraph(spans)
    }
}

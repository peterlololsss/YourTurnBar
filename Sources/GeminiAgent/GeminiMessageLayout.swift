import AgentCore
import ApplicationServices
import AXKit
import Foundation

/// Gemini exposes its already formatted text and child links separately.
enum GeminiMessageLayout {
    struct Link: Equatable {
        var label: String
        var url: URL
        var element: AXElement?
    }

    static func links(_ row: AXNode) -> [Link] {
        row.children.flatMap(\.all).compactMap { child in
            guard child.role == "AXLink", let url = MessageSpan("", link: child.link).safeLink else { return nil }
            let label = child.text.isEmpty ? child.label : child.text
            return Link(label: label, url: url, element: child.element)
        }
    }

    static func attributedText(_ row: AXNode) -> NSAttributedString? {
        guard let element = row.element, (1...16_000).contains(row.text.utf16.count) else { return nil }
        var range = CFRange(location: 0, length: row.text.utf16.count)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var value: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element.raw, kAXAttributedStringForRangeParameterizedAttribute as CFString,
                parameter, &value) == .success,
            let result = value as? NSAttributedString, result.string.utf16.elementsEqual(row.text.utf16)
        else { return nil }
        return result
    }

    static func make(_ text: String, attributed: NSAttributedString? = nil, links: [Link]) -> MessageLayout? {
        let fontKey = NSAttributedString.Key(kAXFontTextAttribute.takeUnretainedValue() as String)
        let linkKey = NSAttributedString.Key(kAXLinkTextAttribute.takeUnretainedValue() as String)
        let strikeKey = NSAttributedString.Key(kAXStrikethroughTextAttribute.takeUnretainedValue() as String)
        let fontName = kAXFontNameKey.takeUnretainedValue() as String
        let fontSize = kAXFontSizeKey.takeUnretainedValue() as String
        var linkRanges: [(NSRange, URL)] = []
        let value = text as NSString
        for link in links where !link.label.isEmpty {
            let range = value.range(of: link.label)
            guard range.location != NSNotFound, !linkRanges.contains(where: { NSIntersectionRange($0.0, range).length > 0 }) else {
                continue
            }
            let end = NSMaxRange(range)
            let remainder = NSRange(location: end, length: value.length - end)
            if value.range(of: link.label, options: [], range: remainder).location == NSNotFound {
                linkRanges.append((range, link.url))
            }
        }

        var needsLayout = text.contains("\u{FFFC}")
        guard attributed != nil || !linkRanges.isEmpty || needsLayout else { return nil }
        let source: NSAttributedString
        if let attributed, attributed.string.utf16.elementsEqual(text.utf16) {
            source = attributed
        } else {
            source = NSAttributedString(string: text)
        }
        let marked = NSMutableAttributedString(attributedString: source)
        let knownLink = NSAttributedString.Key("YourTurnBarGeminiTextLink")
        for (range, url) in linkRanges { marked.addAttribute(knownLink, value: url, range: range) }

        var blocks: [MessageBlock] = [], spans: [MessageSpan] = [], sizes: [Double] = []
        var position = 0
        var blankLines = 0
        func finish() {
            guard !spans.isEmpty else { return }
            let words = spans.map(\.text).joined()
            let meaningful = spans.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !meaningful.isEmpty, meaningful.allSatisfy({ $0.code && $0.link == nil }) {
                if case .code(let previous, _)? = blocks.last, blankLines > 0 {
                    let breakCount = blankLines + 1
                    blocks[blocks.count - 1] = .code(previous + String(repeating: "\n", count: breakCount) + words, language: nil)
                } else {
                    blocks.append(.code(words, language: nil))
                }
            } else if sizes.count == meaningful.count, let smallest = sizes.min(), smallest >= 20, !words.contains("\n") {
                blocks.append(.heading(spans, level: smallest >= 24 ? 2 : 3))
                needsLayout = true
            } else {
                blocks.append(.paragraph(spans))
            }
            spans.removeAll(keepingCapacity: true)
            sizes.removeAll(keepingCapacity: true)
            blankLines = 0
        }
        let lines = text.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let length = line.utf16.count
            let range = NSRange(location: position, length: length)
            position += length + 1
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                finish()
                blankLines += 1
                continue
            }
            marked.enumerateAttributes(in: range) { attributes, part, _ in
                let words = value.substring(with: part).replacingOccurrences(of: "\u{FFFC}", with: "")
                guard !words.isEmpty else { return }
                let font = attributes[fontKey] as? [String: Any]
                let name = (font?[fontName] as? String ?? "").lowercased()
                let code = ["mono", "menlo", "monaco", "courier", "sanscode"].contains { name.contains($0) }
                var url = attributes[knownLink] as? URL
                if let linkedElement = attributes[linkKey], CFGetTypeID(linkedElement as CFTypeRef) == AXUIElementGetTypeID(),
                    let link = links.first(where: { $0.element.map { CFEqual($0.raw, linkedElement as CFTypeRef) } ?? false })
                {
                    url = link.url
                }
                let span = MessageSpan(
                    words, bold: ["bold", "semibold", "demi", "heavy"].contains { name.contains($0) },
                    italic: name.contains("italic") || name.contains("oblique"), code: code,
                    strike: attributes[strikeKey] as? Bool == true, link: url)
                spans.append(span)
                if !span.isPlain { needsLayout = true }
                if !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let size = font?[fontSize] as? NSNumber {
                    sizes.append(size.doubleValue)
                }
            }
            // Long native replies use blank lines between paragraphs and a single newline within them.
            if index + 1 < lines.count, !lines[index + 1].trimmingCharacters(in: .whitespaces).isEmpty, !spans.isEmpty {
                spans.append(MessageSpan("\n"))
            } else {
                finish()
            }
        }
        finish()
        return needsLayout && !blocks.isEmpty ? MessageLayout(blocks) : nil
    }
}

/// Optional styling never prevents the transcript from being read. Bound the extra AX work per reading.
struct GeminiLayoutCache {
    private struct Entry {
        var text: String
        var links: [GeminiMessageLayout.Link]
        var layout: MessageLayout?
    }

    private var entries: [UInt64: Entry] = [:]

    mutating func layout(_ row: AXNode, id: UInt64?, limit: inout Int, deadline: TimeInterval) -> MessageLayout? {
        let links = GeminiMessageLayout.links(row)
        guard let id else { return GeminiMessageLayout.make(row.text, links: links) }
        if let old = entries[id], old.text == row.text, old.links == links { return old.layout }
        guard limit > 0, ProcessInfo.processInfo.systemUptime < deadline else {
            return GeminiMessageLayout.make(row.text, links: links)
        }
        limit -= 1
        let layout = GeminiMessageLayout.make(row.text, attributed: GeminiMessageLayout.attributedText(row), links: links)
        if entries.count >= 256 { entries.removeAll(keepingCapacity: true) }
        entries[id] = Entry(text: row.text, links: links, layout: layout)
        return layout
    }
}

import Foundation

/// A hosted Muse widget referenced by the text of an assistant message.
public enum MuseWidgetReference {
    public static let name = "hatch_widget"
    private static let idPattern = #"[A-Za-z0-9._:-]+"#
    private static let id = try! NSRegularExpression(pattern: "\\A" + idPattern + "\\z")
    private static let marker = try! NSRegularExpression(pattern: "\\[\\[" + name + ":" + idPattern + "\\]\\]")

    public static func isValidID(_ value: String) -> Bool {
        id.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
    }

    private static func replacingReferences(in text: String) -> String {
        guard text.contains("[[" + name + ":") else { return text }
        return marker.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "[Interactive widget in Muse]")
    }

    /// The raw reference remains in the archive so re-reading Muse preserves message identity.
    public static func presentation(text: String, layout: MessageLayout?) -> (text: String, layout: MessageLayout?) {
        guard let layout else { return (replacingReferences(in: text), nil) }
        func prose(_ spans: [MessageSpan]) -> [MessageSpan] {
            spans.map { span in
                guard !span.code else { return span }
                var shown = span
                shown.text = replacingReferences(in: span.text)
                return shown
            }
        }
        let blocks = layout.blocks.map { block -> MessageBlock in
            switch block {
            case .paragraph(let spans): return .paragraph(prose(spans))
            case .heading(let spans, let level): return .heading(prose(spans), level: level)
            case .listItem(let spans, let ordinal, let depth): return .listItem(prose(spans), ordinal: ordinal, depth: depth)
            case .listText(let spans, let ordinal, let depth): return .listText(prose(spans), ordinal: ordinal, depth: depth)
            case .quote(let spans): return .quote(prose(spans))
            case .table(let rows, let hasHeader): return .table(rows.map { $0.map(prose) }, hasHeader: hasHeader)
            case .code, .divider: return block
            }
        }
        guard blocks != layout.blocks else { return (text, layout) }
        let shown = MessageLayout(blocks, source: layout.source)
        return (shown.copyText, shown)
    }
}

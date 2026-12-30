import AgentCore
import AppKit
import SwiftUI

/// YourTurnBar's transcript typography. Vendors supply meaning and text, not view styling.
struct MessageBodyView: View {
    let text: String
    let layout: MessageLayout?

    var body: some View {
        Group {
            if let layout, !layout.blocks.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(layout.blocks.indices, id: \.self) { index in
                        block(layout.blocks[index])
                            .padding(.top, index == 0 ? 0 : spacing(layout.blocks[index], after: layout.blocks[index - 1]))
                    }
                }
            } else {
                Text(text).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func block(_ block: MessageBlock) -> some View {
        switch block {
        case .paragraph(let spans):
            messageText(spans)
        case .heading(let spans, let level):
            messageText(spans)
                .font(.system(size: level <= 2 ? 16 : 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        case .listItem(let spans, let ordinal, let depth):
            item(spans, ordinal, depth)
        case .listText(let spans, let ordinal, let depth):
            item(spans, ordinal, depth, isFirst: false)
        case .quote(let spans):
            messageText(spans)
                .foregroundStyle(Style.ink2)
                .padding(.leading, 11)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1).fill(Style.edge).frame(width: 2).accessibilityHidden(true)
                }
        case .code(let text, let language):
            TranscriptCodeBlock(text: text, language: language)
        case .table(let rows, let hasHeader):
            table(rows, hasHeader: hasHeader)
        case .divider:
            Hairline().accessibilityHidden(true)
        }
    }

    /// The marker of a further paragraph is invisible, so that both have the same edge.
    private func item(_ spans: [MessageSpan], _ ordinal: Int?, _ depth: Int, isFirst: Bool = true) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(ordinal.map { "\($0)." } ?? "•")
                .font(Style.label.monospacedDigit())
                .foregroundStyle(Style.ink2)
                .frame(minWidth: 14, alignment: .trailing)
                .opacity(isFirst ? 1 : 0)
                .accessibilityHidden(ordinal == nil || !isFirst)
            messageText(spans)
        }
        .padding(.leading, CGFloat(max(0, min(depth, 4))) * 12)
    }

    private func spacing(_ block: MessageBlock, after previous: MessageBlock) -> CGFloat {
        switch (previous, block) {
        case (.listItem, .listItem), (.listText, .listItem): return 3
        case (.quote, .quote): return 4
        case (_, .heading): return 13
        case (_, .code), (_, .table), (.code, _), (.table, _): return 11
        default: return 7
        }
    }

    private func table(_ rows: [[[MessageSpan]]], hasHeader: Bool) -> some View {
        let columns = rows.map(\.count).max() ?? 0
        return ScrollView(.horizontal) {
            TableGrid(columns: columns) {
                ForEach(0..<rows.count * columns, id: \.self) { index in
                    let (row, column) = index.quotientAndRemainder(dividingBy: columns), isHeader = row == 0 && hasHeader
                    messageText(rows[row].indices.contains(column) ? rows[row][column] : [])
                        .font(.callout.weight(isHeader ? .semibold : .regular))
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(isHeader ? Style.well : Style.field)
                        .overlay(alignment: .bottom) {
                            if row < rows.count - 1 { Hairline() }
                        }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Style.wideRadius))
            .overlay { RoundedRectangle(cornerRadius: Style.wideRadius).strokeBorder(Style.line).allowsHitTesting(false) }
        }
    }

    @ViewBuilder private func messageText(_ spans: [MessageSpan]) -> some View {
        let text = Text(Self.attributed(spans))
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
        let targets = Self.targets(spans)
        if targets.isEmpty { text } else { text.help(targets) }
    }

    /// SwiftUI has no tooltip for a part of a text, so the paragraph names where each of its links leads.
    static func targets(_ spans: [MessageSpan]) -> String {
        MessageSpan.pieces(spans).filter { $0.link != nil }
            .map { piece in piece.target.map { "\(piece.words): \($0)" } ?? piece.words }.joined(separator: "\n")
    }

    static func attributed(_ spans: [MessageSpan]) -> AttributedString {
        var text = AttributedString()
        for piece in MessageSpan.pieces(spans) {
            for span in piece.spans {
                var run = AttributedString(span.text)
                var intent = InlinePresentationIntent()
                if span.bold { intent.insert(.stronglyEmphasized) }
                if span.italic { intent.insert(.emphasized) }
                if span.strike { intent.insert(.strikethrough) }
                if !intent.isEmpty { run.inlinePresentationIntent = intent }
                if span.code {
                    run.font = Style.code
                }
                run.link = span.safeLink
                text += run
            }
            if let host = piece.otherHost { text += AttributedString(" (\(host))") }
        }
        return text
    }
}

/// Columns as wide as their longest text within limits, rows as high as their highest cell. `Grid` asks for the
/// height before it knows the width.
private struct TableGrid: Layout {
    let columns: Int

    private func measure(_ cells: Subviews) -> (widths: [CGFloat], heights: [CGFloat]) {
        let widths = (0..<columns).map { column in
            stride(from: column, to: cells.count, by: columns).map {
                min(144, max(72, cells[$0].sizeThatFits(.unspecified).width.rounded(.up)))
            }.max() ?? 0
        }
        let heights = stride(from: 0, to: cells.count, by: columns).map { row in
            (0..<columns).map { cells[row + $0].sizeThatFits(ProposedViewSize(width: widths[$0], height: nil)).height.rounded(.up) }.max()
                ?? 0
        }
        return (widths, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard columns > 0 else { return .zero }
        let (widths, heights) = measure(subviews)
        return CGSize(width: widths.reduce(0, +), height: heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard columns > 0 else { return }
        let (widths, heights) = measure(subviews)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            var x = bounds.minX
            for (column, width) in widths.enumerated() {
                subviews[row * columns + column].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: width, height: height))
                x += width
            }
            y += height
        }
    }
}

struct TranscriptCodeBlock: View {
    /// How long the button says "Copied".
    static let copiedFor: TimeInterval = 2

    let text: String
    let language: String?
    var copy: (String) -> Void = {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString($0, forType: .string)
    }
    @State private var expanded = false
    @State private var copied = false
    @State private var copies = 0

    private var lines: [Substring] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    var body: some View {
        let lines = lines
        let long = lines.count > 8
        let shown = long && !expanded ? lines.prefix(8).joined(separator: "\n") : lines.joined(separator: "\n")
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left.forwardslash.chevron.right").accessibilityHidden(true)
                Text(language.flatMap { $0.isEmpty ? nil : $0 } ?? "Code")
                    .fontWeight(.medium).lineLimit(1)
                Spacer(minLength: 6)
                Button {
                    copy(text)
                    copied = true
                    copies += 1
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "document.on.document")
                        .padding(.horizontal, 5).padding(.vertical, 3)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(copied ? "Code copied" : "Copy code")
                .task(id: copies) {
                    try? await Task.sleep(for: .seconds(Self.copiedFor))
                    if !Task.isCancelled { copied = false }
                }
            }
            .font(Style.label)
            .foregroundStyle(Style.ink2)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Style.well)
            Hairline()
            ScrollView(.horizontal) {
                Text(shown)
                    .font(Style.code)
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 9)
            }
            if long {
                Hairline()
                Button {
                    expanded.toggle()
                } label: {
                    Label(
                        expanded ? "Show less" : "Show all \(lines.count) lines",
                        systemImage: expanded ? "chevron.up" : "chevron.down"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                }
                .font(Style.label)
                .foregroundStyle(Style.action)
                .buttonStyle(.plain)
                .background(Style.well)
            }
        }
        .background(Style.field, in: RoundedRectangle(cornerRadius: Style.wideRadius))
        .clipShape(RoundedRectangle(cornerRadius: Style.wideRadius))
        .overlay { RoundedRectangle(cornerRadius: Style.wideRadius).strokeBorder(Style.line).allowsHitTesting(false) }
    }
}

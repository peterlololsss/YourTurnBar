import AgentCore
import SwiftUI

/// The panel behind the menu bar icon. Draws its own material, corners and border, so the window
/// around it should be borderless and clear. Its size is its content: fixed width, at most `maxHeight` high.
public struct PanelView: View {
    private let model: PanelModel
    @Environment(\.drawsPanelMaterial) private var drawsMaterial
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency
    public init(model: PanelModel) { self.model = model }

    public static let width: CGFloat = 400
    public static let maxHeight: CGFloat = 600
    public static let cornerRadius: CGFloat = 13

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        CappedStack(maxHeight: Self.maxHeight) {
            if let conversation = model.conversation {
                ConversationView(model: model, content: conversation, notice: notice)
            } else {
                HomeView(model: model, content: model.home, notice: notice)
            }
        }
        .frame(width: Self.width)
        .font(.body)
        .foregroundStyle(Style.ink)
        .background {
            KeyCatcher(
                focusRequest: model.focusRequest, wantsFocus: model.focus != .input,
                onWindowKey: { model.windowKeyChanged($0) }
            ) { model.handle($0, isRepeat: $1) }
            .accessibilityHidden(true)
        }
        .background { Rectangle().fill(Style.panel).opacity(isOpaque ? 1 : 0.94) }
        .background { if drawsMaterial { PanelMaterial() } }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Style.line, lineWidth: 1).allowsHitTesting(false) }
        .onHover { model.pointerInside = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("YourTurnBar")
    }

    private var isOpaque: Bool { !drawsMaterial || contrast == .increased || reducesTransparency }

    /// What became of the last action. `CappedStack` finds a place for it that moves nothing one may click again.
    private var notice: NoticeLine? { model.notice.map { NoticeLine(text: $0, isWarning: model.noticeIsWarning) } }
}

struct NoticeLine: View {
    let text: String
    let isWarning: Bool

    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(alignment: .firstTextBaseline, spacing: Style.gap) {
                Image(systemName: isWarning ? "exclamationmark.triangle" : "info.circle")
                    .foregroundStyle(isWarning ? Style.attention : Style.ink2)
                    .frame(width: Style.mark)
                    .accessibilityHidden(true)
                Text(text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(Style.label)
            .padding(.horizontal, Style.margin)
            .padding(.vertical, 8)
        }
    }
}

// MARK: Shared pieces

extension View {
    /// Keeps the control that has the keyboard focus in sight. A button of an item brings along what stands
    /// directly above it: who asks, for how much, and until when. Not for a choice: its options can be higher than
    /// the page, and then the focused one would stay out of sight.
    func followsFocus(_ model: PanelModel, _ proxy: ScrollViewProxy) -> some View {
        onChange(of: model.focusRequest) {
            switch model.focus {
            case .item(let id)?: proxy.scrollTo(id)
            case .button(let id)?:
                let cards = model.conversation?.cards ?? model.home.cards
                let card = cards.first { $0.buttons.contains { $0.id == id } }
                proxy.scrollTo(card.map { $0.isChoice ? id : CardView.decisionID($0) } ?? id)
            case .input?, nil: break
            }
        }
    }

    /// A scroll target with some room around it, so that the edge cuts no focus ring. Measured: scrolling ignores
    /// offsets, positions and negative padding. It does see the size and the alignment of a view of its own.
    func scrollTarget(_ id: String) -> some View {
        background(alignment: .top) {
            Taller { Color.clear.id(id) }.alignmentGuide(.top) { _ in Taller.room }.accessibilityHidden(true)
        }
    }
}

/// As high as the place it is given, and `room` more above and below.
private struct Taller: Layout {
    static let room: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: (proposal.height ?? 0) + 2 * Self.room)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}

/// Scrolls once there is no more room, and then says that there is more: a line and an arrow, not only a cut text.
struct ScrollingArea<Content: View>: View {
    let model: PanelModel
    /// There is a line above or below already.
    var startsAtLine = false
    var endsAtLine = false
    @ViewBuilder let content: Content
    @State private var visible: CGFloat = 0
    @State private var edges = Edges.Value()
    /// Unique, because two of these stand on one page.
    @Namespace private var space

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
                    .background {
                        GeometryReader {
                            Color.clear.preference(key: Edges.self, value: Edges.Value($0.frame(in: .named(space)), visible: visible))
                        }
                    }
            }
            .coordinateSpace(.named(space))
            .scrollBounceBehavior(.basedOnSize)
            .followsFocus(model, proxy)
            .onPreferenceChange(Edges.self) { value in MainActor.assumeIsolated { edges = value } }
            .background {
                GeometryReader { size in
                    Color.clear
                        .onAppear { visible = size.size.height }
                        .onChange(of: size.size.height) { _, height in visible = height }
                }
            }
            .overlay(alignment: .top) { if edges.isCutAbove, !startsAtLine { Hairline().allowsHitTesting(false) } }
            .overlay(alignment: .bottomTrailing) { if edges.isCutBelow { MoreMark(hasLine: !endsAtLine) } }
        }
    }
}

/// Whether some of the content that scrolls is out of sight. Only that, and not where it ends: so nothing is
/// drawn again while it scrolls in between.
private struct Edges: PreferenceKey {
    struct Value: Equatable {
        var isCutAbove = false
        var isCutBelow = false
        init() {}
        init(_ frame: CGRect, visible: CGFloat) { (isCutAbove, isCutBelow) = (frame.minY < -1, visible > 0 && frame.maxY > visible + 4) }
    }
    static let defaultValue = Value()
    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.isCutAbove = value.isCutAbove || next.isCutAbove
        value.isCutBelow = value.isCutBelow || next.isCutBelow
    }
}

/// The arrow stands in the margin, so it covers no text. Takes no clicks.
private struct MoreMark: View {
    let hasLine: Bool
    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Image(systemName: "chevron.down")
                .font(Style.smallSymbol)
                .foregroundStyle(Style.ink)
                .frame(width: Style.margin, height: 16)
            if hasLine { Hairline() }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PanelButtonView: View {
    let model: PanelModel
    let button: PanelButton
    /// Another look for the same button, for example a send button with nothing to send.
    var weight: PanelButtonStyle.Weight?

    var body: some View {
        Button(button.title) { model.press(button, gesture: UserGesture()) }
            .buttonStyle(PanelButtonStyle(weight: weight ?? ownWeight))
            // Those that only lead somewhere are links for VoiceOver.
            .accessibilityRemoveTraits(button.style == .link ? .isButton : [])
            .accessibilityAddTraits(button.style == .link ? .isLink : [])
            .disabled(!button.isEnabled)
            // Our own focus works without the system's "keyboard navigation" switch. Two would get in each other's way.
            .focusable(false)
            .modifier(FocusRing(isOn: model.focus == .button(button.id)))
            .help(button.help ?? "")
            .scrollTarget(button.id)
            .layoutValue(key: ActionLine.Trailing.self, value: button.isTrailing)
            .layoutValue(key: ActionLine.StartsLine.self, value: button.startsLine)
            .layoutValue(key: ActionLine.Outset.self, value: (weight ?? ownWeight) == .quiet ? PanelButtonStyle.quietPadding : 0)
    }

    private var ownWeight: PanelButtonStyle.Weight {
        switch button.style {
        case .normal: return .plain
        case .prominent: return .filled
        case .action: return .action
        case .quiet, .link: return .quiet
        }
    }
}

struct IconButton: View {
    let model: PanelModel
    let button: PanelButton
    let symbol: String
    var isOn = false
    @State private var isHovered = false

    var body: some View {
        Button {
            model.press(button, gesture: UserGesture())
        } label: {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(isOn ? Style.action : Style.ink2)
                .frame(width: 28, height: 24)
                .background(
                    isHovered && button.isEnabled ? Style.hover : Style.clear,
                    in: RoundedRectangle(cornerRadius: Style.radius, style: .continuous)
                )
                .opacity(button.isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!button.isEnabled)
        .focusable(false)
        .onHover { isHovered = $0 }
        .modifier(FocusRing(isOn: model.focus == .button(button.id), inset: 0))
        .help(button.title)
        .accessibilityLabel(button.title)
    }
}

struct SectionLabel: View {
    let title: String
    var body: some View {
        Text(title)
            .font(Style.label.weight(.semibold))
            .foregroundStyle(Style.ink2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 10, leading: Style.margin, bottom: 4, trailing: Style.margin))
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row that is one control, `margin` inside the edges of the panel.
struct HoverRowStyle: ButtonStyle {
    static let margin: CGFloat = 8
    let isFocused: Bool
    var isArmed = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, isFocused: isFocused, isArmed: isArmed) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let isFocused: Bool
        let isArmed: Bool
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Style.wideRadius, style: .continuous)
            configuration.label
                .background {
                    shape.fill(
                        isArmed
                            ? Style.well
                            : isFocused ? Style.selected : configuration.isPressed || isHovered && isEnabled ? Style.hover : Style.clear
                    )
                    .modifier(FocusRing(isOn: isFocused, radius: Style.wideRadius, inset: 0))
                }
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}

/// The left column: a mark or a symbol, as high as the first line of the text next to it.
struct MarkColumn<Mark: View, Content: View>: View {
    @ViewBuilder let mark: Mark
    @ViewBuilder let content: Content
    var body: some View {
        HStack(alignment: .top, spacing: Style.gap) {
            mark.frame(width: Style.mark, height: Style.mark)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Style.margin)
    }
}

/// A notice: what is the case, the text it is about, what follows from it, what can be done. No fill, so that
/// colour stays with the few symbols that need a person.
struct BannerView: View {
    let model: PanelModel
    let banner: BannerModel

    var body: some View {
        MarkColumn {
            if banner.isBusy {
                BusyMark()
            } else {
                Image(systemName: banner.symbol ?? (banner.isWarning ? "exclamationmark.triangle" : "info.circle"))
                    .font(Style.symbol)
                    .foregroundStyle(banner.isWarning && !banner.isOffer ? Style.attention : Style.ink2)
                    .accessibilityHidden(true)
            }
        } content: {
            if banner.isFlat {
                HStack(spacing: 8) {
                    Text(banner.text).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(banner.buttons, id: \.identity) { PanelButtonView(model: model, button: $0) }
                }
                .frame(minHeight: 24)
                .padding(.vertical, -2)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    if !banner.title.isEmpty { Text(banner.title).font(Style.title).lineSpacing(0).frame(minHeight: Style.mark) }
                    if !banner.quote.isEmpty { Text(banner.quote).textSelection(.disabled) }
                    if !banner.text.isEmpty {
                        Text(banner.text).font(banner.title.isEmpty ? .body : Style.label).foregroundStyle(
                            banner.title.isEmpty ? Style.ink : Style.ink2)
                    }
                    if !banner.hint.isEmpty { Text(banner.hint).font(Style.label).foregroundStyle(Style.ink2) }
                    if !banner.buttons.isEmpty {
                        ActionLine { ForEach(banner.buttons, id: \.identity) { PanelButtonView(model: model, button: $0) } }.padding(
                            .top, 6)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, banner.isFlat ? 8 : 9)
        .accessibilityElement(children: .contain)
    }
}

/// One item that waits: who, what kind, what, the evidence, what follows, the buttons. Always in this order.
struct CardView: View {
    let model: PanelModel
    let card: CardModel
    /// In the conversation the page says who it is, so the symbol of the kind takes the place of the mark.
    var isHome = true

    static func decisionID(_ card: CardModel) -> String { card.id + "/decision" }

    var body: some View {
        MarkColumn {
            if isHome { AgentMark(agent: card.agent) } else { symbol.font(Style.symbol) }
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                meta
                VStack(alignment: .leading, spacing: card.usesSharedCardStyle ? 5 : 2) {
                    if !card.title.isEmpty { Text(card.title).font(Style.title).accessibilityAddTraits(.isHeader) }
                    if !card.body.isEmpty { request }
                }
                if card.isExpanding || !card.details.isEmpty { evidence.padding(.top, 6) }
                if !card.note.isEmpty { Text(card.note).font(Style.label).foregroundStyle(Style.ink2).padding(.top, 4) }
                if !card.buttons.isEmpty || !card.hint.isEmpty { decision }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 9)
        .background {
            let surface = RoundedRectangle(cornerRadius: Style.wideRadius, style: .continuous)
            surface.fill(card.usesSharedCardStyle ? Style.field : Style.clear)
                .overlay {
                    if card.usesSharedCardStyle { surface.strokeBorder(Style.line) }
                }
                .modifier(FocusRing(isOn: model.focus == .item(card.id), radius: Style.wideRadius, inset: 0))
                .padding(.horizontal, HoverRowStyle.margin)
                .padding(.vertical, 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            [card.agent.name, card.kind, card.title.isEmpty ? card.body : card.title].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    private var meta: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                if isHome { Text(card.agent.name).font(Style.label.weight(.semibold)) }
                HStack(spacing: 4) {
                    if isHome { symbol }
                    Text(card.kind).foregroundStyle(tint)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Text(card.age).fontWeight(.regular).monospacedDigit().foregroundStyle(Style.ink2).fixedSize()
        }
        .font(Style.label.weight(.medium))
        // The chosen option has no other place, so it is never cut.
        .lineLimit(card.tone == .done ? nil : 1)
        .frame(minHeight: Style.mark)
    }

    private var symbol: some View { Image(systemName: card.symbol).foregroundStyle(tint).accessibilityHidden(true) }

    /// Without a title of its own the request is the title, as long as it reads as one.
    @ViewBuilder private var request: some View {
        let isTitle = card.title.isEmpty && card.body.count <= 120
        if card.usesSharedCardStyle, let layout = card.bodyLayout, card.bodyLineLimit == nil {
            MessageBodyView(text: card.body, layout: layout)
        } else {
            Text(card.body)
                .font(isTitle ? Style.title : .body)
                .lineSpacing(card.usesSharedCardStyle ? 3 : 0)
                .lineLimit(card.bodyLineLimit)
                .accessibilityAddTraits(card.title.isEmpty ? .isHeader : [])
        }
    }

    private var tint: AdaptiveColor {
        switch card.tone {
        case .waiting: return Style.attention
        case .neutral: return Style.ink2
        case .failed: return Style.failure
        case .done: return Style.success
        }
    }

    /// Always complete: nobody can approve a path they cannot see.
    private var evidence: some View {
        let isNumbered = card.details.filter { $0.kind == .path }.count > 3
        return VStack(alignment: .leading, spacing: 2) {
            if card.isExpanding {
                HStack(spacing: 6) {
                    BusyMark()
                    Text("Loading details…").font(Style.label).foregroundStyle(Style.ink2)
                }
            }
            ForEach(Array(card.details.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if isNumbered, line.kind == .path {
                        Text("\(card.details[...index].filter { $0.kind == .path }.count)")
                            .font(Style.label).monospacedDigit().foregroundStyle(Style.ink2)
                            .frame(minWidth: 14, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                    Text(line.value)
                        .font(line.kind == .text ? Style.label : Style.code)
                        .foregroundStyle(line.kind == .text ? Style.ink2 : Style.ink)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Style.well, in: RoundedRectangle(cornerRadius: Style.radius, style: .continuous))
        .overlay {
            if card.usesSharedCardStyle {
                RoundedRectangle(cornerRadius: Style.radius, style: .continuous)
                    .strokeBorder(Style.line).allowsHitTesting(false)
            }
        }
    }

    private var decision: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !card.recap.isEmpty { Text(card.recap).font(Style.label.weight(.medium)) }
            if !card.hint.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "clock").accessibilityHidden(true)
                    Text(card.hint).monospacedDigit()
                }
                .font(Style.label)
                .foregroundStyle(card.hintIsWarning ? Style.attention : Style.ink2)
            }
            if !card.buttonNote.isEmpty { Text(card.buttonNote).font(Style.label).foregroundStyle(Style.ink2) }
            if !card.buttons.isEmpty {
                if card.usesSharedCardStyle, !card.body.isEmpty || !card.details.isEmpty {
                    Hairline().padding(.top, 5)
                }
                actions.padding(.top, 6)
            }
        }
        .padding(.top, card.recap.isEmpty && card.hint.isEmpty && card.buttonNote.isEmpty ? 2 : 6)
        .scrollTarget(Self.decisionID(card))
    }

    @ViewBuilder private var actions: some View {
        let options = card.usesSharedCardStyle && card.isChoice ? card.buttons.filter(Self.isAnswer) : []
        if options.isEmpty {
            actionLine(card.buttons)
        } else {
            actionLine(options, weight: card.isQuickReply ? .quickReply : nil)
            let other = card.buttons.filter { !Self.isAnswer($0) }
            if !other.isEmpty { actionLine(other).padding(.top, 3) }
        }
    }

    private static func isAnswer(_ button: PanelButton) -> Bool {
        if case .answer = button.action { return true }
        return false
    }

    private func actionLine(_ buttons: [PanelButton], weight: PanelButtonStyle.Weight? = nil) -> some View {
        ActionLine { ForEach(buttons, id: \.identity) { PanelButtonView(model: model, button: $0, weight: weight) } }
    }
}

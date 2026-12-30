import AgentCore
import SwiftUI

struct HomeView: View {
    let model: PanelModel
    let content: HomeModel
    var notice: NoticeLine?

    private var notices: [BannerModel] { content.banners.filter { !$0.isOffer } }
    private var offers: [BannerModel] { content.banners.filter(\.isOffer) }
    private var hasItems: Bool { !content.banners.isEmpty || !content.cards.isEmpty }

    var body: some View {
        header

        ScrollingArea(model: model, endsAtLine: true) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(notices.enumerated()), id: \.element.id) { index, banner in
                    if index > 0 { inner }
                    BannerView(model: model, banner: banner)
                }
                ForEach(Array(content.cards.enumerated()), id: \.element.id) { index, card in
                    if index > 0 || !notices.isEmpty { inner }
                    CardView(model: model, card: card).id(card.id)
                }
                ForEach(Array(offers.enumerated()), id: \.element.id) { index, banner in
                    if index > 0 || !notices.isEmpty || !content.cards.isEmpty { inner }
                    BannerView(model: model, banner: banner)
                }
                if hasItems { Hairline() }
                SectionLabel(title: "Agents")
                    .overlay(alignment: .bottomTrailing) {
                        if let manage = content.manage {
                            WordButton(model: model, button: manage, word: "Manage", height: 22).padding(.trailing, 9)
                        }
                    }
                ForEach(content.rows) { AgentRow(model: model, row: $0).id($0.id) }
            }
            .padding(.bottom, 4)
        }
        .layoutValue(key: CappedStack.Flexible.self, value: .init(order: 0, minimum: 0))

        footer
        if let notice { notice.layoutValue(key: CappedStack.Notice.self, value: true) }
    }

    private var inner: some View { Hairline(leading: Style.edgeX, trailing: Style.margin) }

    /// While nothing waits the heading says so. There is no second block for it.
    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(content.title).font(Style.title)
                if content.count > 0 {
                    Text("\(content.count)").monospacedDigit().foregroundStyle(Style.ink2).accessibilityLabel(Wording.items(content.count))
                }
                Spacer(minLength: 0)
            }
            if !content.emptyText.isEmpty {
                Text(content.emptyText).font(Style.label).foregroundStyle(Style.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Style.margin)
        .padding(.vertical, content.emptyText.isEmpty ? 0 : 10)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .overlay(alignment: .bottom) { if !hasItems { Hairline() } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 12) {
                KeyHint(key: "↑↓", word: "Select")
                // Return opens a page. It never presses a button, so do not say so there.
                if isOnButton { KeyHint(key: "space", word: "Press") } else { KeyHint(key: "↩", word: "Open") }
                KeyHint(key: "esc", word: "Close")
                Spacer(minLength: 0)
                HStack(spacing: 16) {
                    ForEach(content.footer) { button in
                        if button.id == "settings" {
                            IconButton(model: model, button: button, symbol: "gearshape")
                        } else {
                            WordButton(model: model, button: button, word: "Quit")
                        }
                    }
                }
            }
            .padding(.leading, Style.margin)
            .padding(.trailing, 9)
            .frame(height: 32)
        }
    }

    private var isOnButton: Bool { if case .button? = model.focus { return true } else { return false } }
}

private struct KeyHint: View {
    let key: String
    let word: String
    var body: some View {
        HStack(spacing: 4) {
            Text(key).fontWeight(.medium)
            Text(word).foregroundStyle(Style.ink2)
        }
        .font(Style.label)
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// "Quit" and "Manage", in a word: a symbol for quitting would look like shutting something down.
private struct WordButton: View {
    let model: PanelModel
    let button: PanelButton
    let word: String
    var height: CGFloat = 24
    @State private var isHovered = false
    var body: some View {
        Button {
            model.press(button, gesture: UserGesture())
        } label: {
            Text(word)
                .font(Style.label)
                .foregroundStyle(Style.ink2)
                .padding(.horizontal, 7)
                .frame(height: height)
                .background(isHovered ? Style.hover : Style.clear, in: RoundedRectangle(cornerRadius: Style.radius, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { isHovered = $0 }
        .modifier(FocusRing(isOn: model.focus == .button(button.id), inset: 0))
        .help(button.help ?? button.title)
        .accessibilityLabel(button.title)
    }
}

private struct AgentRow: View {
    let model: PanelModel
    let row: RowModel

    private var items: String { row.itemCount > 0 ? Wording.items(row.itemCount) : "" }
    private var showsItemsBelow: Bool { !row.hidesStatus && !items.isEmpty }

    var body: some View {
        Button {
            model.press(PanelButton(id: row.id, title: row.agent.name, action: .openAgent(row.agent.id)), gesture: UserGesture())
        } label: {
            HStack(alignment: .top, spacing: Style.gap) {
                AgentMark(agent: row.agent, isOff: row.isOff, isMenuOnly: row.isMenuOnly)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(row.agent.name).fontWeight(row.hasNews ? .semibold : .medium)
                        if row.hasNews { news }
                        Spacer(minLength: 4)
                        status.font(Style.label).foregroundStyle(Style.ink2)
                        Text("⌘\(row.number)").font(Style.label).foregroundStyle(Style.ink2).frame(width: 24, alignment: .trailing)
                    }
                    .lineLimit(1)
                    .frame(height: Style.mark)
                    if !row.isShort {
                        Text(showsItemsBelow ? "\(items) · \(row.line)" : row.line)
                            .font(Style.label)
                            .foregroundStyle(row.hasNews && !row.isNewsUnreadable ? Style.ink : Style.ink2)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, Style.margin - HoverRowStyle.margin)
            .padding(.top, 3)
            .padding(.bottom, row.isShort ? 3 : 4)
        }
        .buttonStyle(HoverRowStyle(isFocused: model.focus == .item(row.id)))
        .padding(.horizontal, HoverRowStyle.margin)
        .focusable(false)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(
            [row.agent.name, row.hasNews ? "Unread" : "", row.status, items, row.line]
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: ", ")
        )
        .accessibilityAction { model.press(PanelButton(id: row.id, title: "", action: .openAgent(row.agent.id)), gesture: UserGesture()) }
    }

    /// Full: it can be read here. A ring: the vendor says so, and nothing arrived.
    @ViewBuilder private var news: some View {
        if row.isNewsUnreadable {
            Circle().strokeBorder(Style.action, lineWidth: 1.5).frame(width: 7, height: 7)
        } else {
            Circle().fill(Style.action).frame(width: 6, height: 6)
        }
    }

    /// Either its own state, or that something of it stands above. What and how urgent is said there only.
    @ViewBuilder private var status: some View {
        if !row.hidesStatus {
            HStack(spacing: 4) {
                if !row.statusSymbol.isEmpty { Image(systemName: row.statusSymbol) }
                Text(row.status)
            }
        } else if !items.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: row.itemSymbol)
                Text(items)
            }
        }
    }
}

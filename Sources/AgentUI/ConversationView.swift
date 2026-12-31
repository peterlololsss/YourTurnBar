import AgentCore
import AppKit
import SwiftUI

struct ConversationView: View {
    let model: PanelModel
    let content: ConversationModel
    var notice: NoticeLine?
    @State private var showsDuetReferences = false

    var body: some View {
        header
        if content.agent.id == .duet, let channel = model.duetChannel {
            duetChannelPicker(channel)
        }
        if content.showsFunctions {
            FunctionsView(model: model, groups: content.functions)
                .layoutValue(key: CappedStack.Flexible.self, value: .init(order: 0, minimum: 0))
        } else {
            // The transcript gives way first, then the cards. The input field never does.
            if !content.top.isEmpty {
                ScrollingArea(model: model, startsAtLine: true, endsAtLine: true) {
                    VStack(spacing: 0) {
                        ForEach(content.top) { banner in
                            BannerView(model: model, banner: banner)
                            Hairline()
                        }
                    }
                }
                .layoutValue(key: CappedStack.Flexible.self, value: .init(order: 2, minimum: 60))
            }
            TranscriptView(model: model, content: content)
                .id(content.agent.id == .duet ? model.duetChannelVisit : nil)
                .layoutValue(
                    key: CappedStack.Flexible.self,
                    value: .init(
                        order: 0, minimum: 60, ideal: TranscriptView.ideal(content),
                        measuredIdeal: TranscriptView.fillsViewport(content) ? PanelView.maxHeight : nil
                    ))
            if !content.cards.isEmpty || !content.bottom.isEmpty {
                ScrollingArea(model: model) {
                    VStack(spacing: 0) {
                        let references = content.agent.id == .duet ? content.cards.filter(\.isReference) : []
                        let active = references.isEmpty ? content.cards : content.cards.filter { !$0.isReference }
                        ForEach(active) { card in
                            Hairline(leading: card.id == active.first?.id ? 0 : Style.edgeX)
                            CardView(model: model, card: card, isHome: false).id(card.id)
                        }
                        if !references.isEmpty {
                            Hairline()
                            DisclosureGroup("Duet details (\(references.count))", isExpanded: $showsDuetReferences) {
                                ForEach(references) { card in
                                    CardView(model: model, card: card, isHome: false).id(card.id)
                                }
                            }
                            .font(Style.label)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .onChange(of: model.duetChannelVisit) { _, _ in showsDuetReferences = false }
                        }
                        ForEach(content.bottom) { banner in
                            Hairline()
                            BannerView(model: model, banner: banner)
                        }
                    }
                }
                .layoutValue(key: CappedStack.Flexible.self, value: .init(order: 1, minimum: 120))
            }
            if let input = content.input {
                InputLine(model: model, agent: content.agent.id, input: input).id(content.agent.id)
                    .id(content.agent.id == .duet ? model.duetChannelVisit : nil)
                    .padding(
                        EdgeInsets(top: content.cards.isEmpty && content.bottom.isEmpty ? 8 : 3, leading: 12, bottom: 12, trailing: 12))
            }
        }
        if let notice { notice.layoutValue(key: CappedStack.Notice.self, value: true) }
    }

    private func duetChannelPicker(_ channel: DuetChannel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                model.toggleDuetChannelPicker()
            } label: {
                Label(
                    model.switchingDuetChannel ? "Switching channel…" : channel.name,
                    systemImage: "number"
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) {
                    Image(systemName: "chevron.up.chevron.down").font(Style.label)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Channel, " + channel.name)
            .disabled(model.switchingDuetChannel)
            if model.showsDuetChannels {
                if model.loadingDuetChannels { Text("Reading channels…").foregroundStyle(Style.ink2) }
                if !model.loadingDuetChannels && !model.duetChannels.isEmpty {
                    Text("Selecting a channel can open a new Duet window. Existing windows stay on their channels.").foregroundStyle(
                        Style.ink2)
                }
                if !model.loadingDuetChannels && model.duetChannels.isEmpty {
                    Text("Open a window in Claude Duet to list its channels.").foregroundStyle(Style.ink2)
                }
                if let problem = model.duetChannelProblem { Text(problem).foregroundStyle(Style.ink2) }
                if !model.duetChannels.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(model.duetChannels) { item in
                                Button {
                                    model.chooseDuetChannel(item)
                                } label: {
                                    Label(item.name, systemImage: item.slug == channel.slug ? "checkmark" : "number")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 145)
                    .disabled(model.loadingDuetChannels || model.switchingDuetChannel)
                }
                HStack {
                    Button("Refresh Channels") { model.reloadDuetChannels() }
                        .disabled(model.loadingDuetChannels || model.switchingDuetChannel)
                    Button("Open Claude Duet") { model.host.openVendorApp(.duet) }
                        .disabled(model.switchingDuetChannel)
                }
            }
        }
        .font(Style.label)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Hairline() }
    }

    private var header: some View {
        HStack(spacing: Style.gap) {
            IconButton(model: model, button: content.back, symbol: "chevron.left")
            HStack(spacing: Style.gap) {
                AgentMark(agent: content.agent, isOff: content.isOff, isMenuOnly: content.isMenuOnly)
                Text(content.agent.name).font(Style.title).accessibilityAddTraits(.isHeader).fixedSize()
            }
            HStack(spacing: 4) {
                if content.isWorking {
                    BusyMark()
                } else if !content.statusSymbol.isEmpty {
                    Image(systemName: content.statusSymbol).accessibilityHidden(true)
                }
                Text(content.subtitle.isEmpty ? " " : content.subtitle).monospacedDigit().lineLimit(1)
            }
            .font(Style.label)
            .foregroundStyle(Style.ink2)
            Spacer(minLength: 0)
            IconButton(model: model, button: content.more, symbol: content.showsFunctions ? "bubble.left" : "ellipsis")
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .overlay(alignment: .bottom) { Hairline() }
    }
}

/// A log and no chat: who wrote it stands in the mark column, once per turn, and all text has one edge.
private struct TranscriptView: View {
    let model: PanelModel
    let content: ConversationModel
    static let ideal: CGFloat = 96
    /// Nothing at all is said where only the menu is available. Then there is no empty field either.
    static func ideal(_ content: ConversationModel) -> CGFloat { content.messages.isEmpty && content.emptyText.isEmpty ? 0 : ideal }
    /// Little text stands at the bottom, next to what follows. The room it fills is less when cards need it.
    @State private var visibleHeight = TranscriptView.ideal

    // Each row is at least 16 points and has at least 12 points between rows.
    static func fillsViewport(_ content: ConversationModel) -> Bool {
        CGFloat(content.messages.count) * 28 - 12 >= PanelView.maxHeight
    }

    private var unread: Set<UUID> {
        let items = model.agents.first { $0.id == content.agent.id }?.items ?? []
        return Set(items.filter { !$0.isRead && $0.author != .user }.map(\.id))
    }

    var body: some View {
        let fillsViewport = Self.fillsViewport(content)
        ScrollViewReader { proxy in
            ScrollView {
                Group {
                    if fillsViewport {
                        LazyVStack(alignment: .leading, spacing: 0) { rows }
                    } else {
                        VStack(alignment: .leading, spacing: 0) { rows }
                    }
                }
                .padding(.vertical, Self.ideal(content) > 0 ? 12 : 0)
                .frame(
                    maxWidth: .infinity, minHeight: fillsViewport ? 0 : min(Self.ideal(content), visibleHeight),
                    alignment: .bottomLeading
                )
                .background { TranscriptScroller { model.scrollTranscript = $0 }.accessibilityHidden(true) }
            }
            .defaultScrollAnchor(.bottom)
            .background {
                if !fillsViewport {
                    GeometryReader { space in
                        Color.clear
                            .onAppear { visibleHeight = space.size.height }
                            .onChange(of: space.size.height) { _, height in visibleHeight = height }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: content.messages.last?.id) { _, last in
                if let last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var rows: some View {
        let unread = unread
        ForEach(Array(content.messages.enumerated()), id: \.element.id) { index, message in
            let startsTurn = index == 0 || content.messages[index - 1].author != message.author || !message.pause.isEmpty
            MessageView(
                message: message, agent: content.agent, isUnread: unread.contains(message.id),
                startsTurn: startsTurn, isStored: content.isOff
            )
            .padding(.top, index == 0 ? 0 : startsTurn ? 12 : 17)
            .overlay(alignment: .top) {
                if !startsTurn && message.author != .user {
                    Hairline(leading: Style.edgeX)
                        .padding(.trailing, Style.margin)
                        .offset(y: 8)
                        .accessibilityHidden(true)
                }
            }
            .id(message.id)
        }
        if !content.emptyText.isEmpty {
            Text(content.emptyText).font(Style.label).foregroundStyle(Style.ink2)
                .padding(.leading, Style.edgeX).padding(.trailing, Style.margin)
        }
    }
}

private struct MessageView: View {
    let message: MessageModel
    let agent: AgentIdentity
    let isUnread: Bool
    let startsTurn: Bool
    /// From before the agent could no longer be read.
    let isStored: Bool

    var body: some View {
        let isMine = message.author == .user
        VStack(spacing: 6) {
            if !message.pause.isEmpty { Text(message.pause).font(Style.label).foregroundStyle(Style.ink2).padding(.bottom, 4) }
            HStack(alignment: .top, spacing: Style.gap) {
                Group {
                    if startsTurn { author } else { Color.clear }
                }
                .frame(width: Style.mark, height: 16, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    MessageBodyView(text: message.text, layout: message.layout)
                        .foregroundStyle(isStored ? Style.ink2 : Style.ink)
                    if !message.delivery.isEmpty { Text(message.delivery).font(Style.label).foregroundStyle(Style.ink2) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, isMine ? 6 : 0)
                // The user's own turns can be found at one glance. The text keeps its edge.
                .background {
                    if isMine {
                        RoundedRectangle(cornerRadius: Style.radius, style: .continuous).fill(Style.well).padding(.leading, -6).padding(
                            .vertical, -4)
                    }
                }
                .overlay(alignment: .leading) {
                    if message.isOpenQuestion { Rectangle().fill(Style.attention).frame(width: 2).offset(x: -5) }
                }
            }
            .padding(.horizontal, Style.margin)
        }
        .help(Wording.time(of: message))
        .contextMenu {
            Button("Copy", action: copy)
        }
        .accessibilityElement(children: message.layout == nil ? .ignore : .contain)
        .accessibilityAddTraits(message.layout == nil ? .isStaticText : [])
        .accessibilityLabel(spoken)
        .accessibilityAction(named: "Copy", copy)
    }

    /// The vendor does not always say who wrote it. Then neither do we.
    @ViewBuilder private var author: some View {
        switch message.author {
        case .user: Text("You").font(Style.label.weight(.semibold)).foregroundStyle(Style.ink2).fixedSize()
        case .agent: AgentMark(agent: agent)
        case .unknown: Color.clear
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message.layout?.copyText ?? message.text, forType: .string)
    }

    private var spoken: String {
        let who: String
        switch message.author {
        case .user: who = "You: "
        case .agent: who = "\(agent.name): "
        case .unknown: who = ""
        }
        let description = message.layout == nil ? who + message.text : String(who.dropLast(2))
        return ([description, isUnread ? "Unread" : "", message.delivery, message.isOpenQuestion ? "Awaiting your reply" : ""])
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// One container for the text, the microphone and the button.
private struct InputLine: View {
    let model: PanelModel
    let agent: AgentID
    let input: InputModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Style.wideRadius, style: .continuous)
        let scoped = agent == .duet && model.duetChannel != nil
        let visit = model.duetChannelVisit
        var send = input.send
        if scoped { send.action = .sendDuet(visit); send.isEnabled = send.isEnabled && !model.switchingDuetChannel }
        return HStack(alignment: .bottom, spacing: 4) {
            MessageInput(
                text: model.draft(agent), placeholder: input.placeholder,
                isEditable: input.isEditable && (!scoped || !model.switchingDuetChannel),
                focusRequest: model.focusRequest, wantsFocus: model.focus == .input,
                onChange: { if scoped { model.editDuetDraft($0, visit: visit) } else { model.drafts[agent] = $0 } },
                onSubmit: { if scoped { model.sendDuet(visit: visit) } else { model.send(agent) } },
                onKey: { model.handle($0) }, onFocus: { model.inputTookFocus() })
            if let dictation = input.dictation {
                IconButton(model: model, button: dictation, symbol: input.isDictating ? "mic.fill" : "mic", isOn: input.isDictating)
                    .frame(height: MessageInput.minHeight)
            }
            // With nothing to send it is only a word. It must not call for a press.
            PanelButtonView(model: model, button: send, weight: send.isEnabled ? nil : .quiet).frame(height: MessageInput.minHeight)
        }
        .padding(4)
        .background(input.isEditable ? Style.field : Style.panel, in: shape)
        .overlay { shape.strokeBorder(Style.edge, lineWidth: 1).allowsHitTesting(false) }
        // No ring on a field that takes no text.
        .modifier(FocusRing(isOn: model.focus == .input && input.isEditable, radius: Style.wideRadius, inset: 0))
    }
}

struct FunctionsView: View {
    let model: PanelModel
    let groups: [FunctionGroupModel]

    var body: some View {
        ScrollingArea(model: model, startsAtLine: true) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(groups) { group in
                    SectionLabel(title: group.title)
                    ForEach(group.rows) { FunctionRow(model: model, row: $0).id($0.id) }
                }
                if groups.isEmpty {
                    Text("Actions can’t be read now.").font(Style.label).foregroundStyle(Style.ink2).padding(Style.margin)
                }
            }
            .padding(.bottom, 10)
        }
    }
}

private struct FunctionRow: View {
    let model: PanelModel
    let row: FunctionModel

    var body: some View {
        if let button = row.button {
            Button {
                model.press(button, gesture: UserGesture())
            } label: {
                label(isEnabled: button.isEnabled)
            }
            .buttonStyle(HoverRowStyle(isFocused: model.focus == .item(row.id), isArmed: row.isArmed))
            .disabled(!button.isEnabled)
            .focusable(false)
            .padding(.horizontal, HoverRowStyle.margin)
            .accessibilityValue(!row.isSwitch ? "" : row.state.isEmpty ? "State unknown" : row.state)
        } else {
            label(isEnabled: row.choices.isEmpty || row.choices.contains(where: \.isEnabled))
                .background {
                    Color.clear.modifier(FocusRing(isOn: model.focus == .item(row.id), radius: Style.wideRadius, inset: 0))
                }
                .padding(.horizontal, HoverRowStyle.margin)
        }
    }

    /// The effect has the whole width, also below a switch.
    private func label(isEnabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if row.isArmed { Image(systemName: "exclamationmark.triangle").accessibilityHidden(true) }
                    Text(row.title).fontWeight(row.isArmed ? .semibold : .regular).fixedSize(horizontal: false, vertical: true)
                    if !row.isVerified {
                        Text("Untested").font(Style.label).foregroundStyle(Style.ink2).help(
                            "This action has not been tried with the real app.")
                    }
                }
                .foregroundStyle(row.isArmed ? Style.failure : Style.ink)
                .opacity(isEnabled ? 1 : 0.4)
                Spacer(minLength: 4)
                if row.isSwitch {
                    if row.state.isEmpty {
                        Text("State unknown").font(Style.label).foregroundStyle(Style.ink2)
                    } else {
                        SwitchMark(isOn: row.state == "On").opacity(isEnabled ? 1 : 0.4)
                    }
                }
                if !row.choices.isEmpty { choices }
            }
            // The reason stays readable when the action is off.
            if !row.effect.isEmpty {
                Text(row.effect).font(Style.label).foregroundStyle(Style.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, Style.margin - HoverRowStyle.margin)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
    }

    private var choices: some View {
        let shape = RoundedRectangle(cornerRadius: Style.radius, style: .continuous)
        return HStack(spacing: 0) {
            ForEach(row.choices, id: \.identity) { choice in
                let isChosen = choice.id == "\(row.id)/\(row.chosen ?? "")"
                Button {
                    model.press(choice, gesture: UserGesture())
                } label: {
                    HStack(spacing: 4) {
                        // The mark says which one is on without relying on colour.
                        if isChosen { Image(systemName: "checkmark").font(Style.smallSymbol).accessibilityHidden(true) }
                        Text(choice.title)
                    }
                    .font(Style.button)
                    .foregroundStyle(isChosen ? Style.ink : Style.ink2)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background { shape.fill(isChosen ? Style.selected : Style.clear) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(choice.isEnabled ? 1 : 0.4)
                .disabled(!choice.isEnabled)
                .focusable(false)
                .modifier(FocusRing(isOn: model.focus == .button(choice.id), inset: 0))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .scrollTarget(choice.id)
            }
        }
        .background { shape.fill(Style.control) }
        .overlay { shape.strokeBorder(Style.edge, lineWidth: 1).allowsHitTesting(false) }
        .fixedSize()
    }
}

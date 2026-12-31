import AgentCore
import AppKit
import SwiftUI

/// Every colour, font and measure of the panel. Colours for light, dark and Increase Contrast.
/// Meaning is always carried by a shape and words as well.
enum Style {
    static let panel = dynamic(light: rgb(0xFAFAFB), dark: rgb(0x1F2023), lightHigh: rgb(0xFFFFFF), darkHigh: rgb(0x000000))
    /// Evidence, the user's own messages, and a row that waits for its second click.
    static let well = dynamic(light: rgb(0xF0F1F3), dark: rgb(0x18191B), lightHigh: rgb(0xF2F2F4), darkHigh: rgb(0x17181A))
    static let field = dynamic(light: rgb(0xFFFFFF), dark: rgb(0x18191B), lightHigh: rgb(0xFFFFFF), darkHigh: rgb(0x101113))
    static let control = dynamic(light: rgb(0xFFFFFF), dark: rgb(0x303236), lightHigh: rgb(0xFFFFFF), darkHigh: rgb(0x1C1D20))
    static let hover = dynamic(light: rgb(0xEFF0F2), dark: rgb(0x2A2B2F), lightHigh: rgb(0xE4E5E8), darkHigh: rgb(0x2C2D31))
    static let selected = dynamic(light: rgb(0xE9EDF5), dark: rgb(0x29313F), lightHigh: rgb(0xD9E3F6), darkHigh: rgb(0x1F2C45))
    static let line = dynamic(light: rgb(0xE2E3E7), dark: rgb(0x3A3C41), lightHigh: rgb(0x6A6D74), darkHigh: rgb(0xA0A3AA))
    static let edge = dynamic(light: rgb(0xBFC2C9), dark: rgb(0x55585F), lightHigh: rgb(0x3E4046), darkHigh: rgb(0xC4C6CC))
    static let ink = dynamic(light: rgb(0x1B1C1F), dark: rgb(0xECEDEF), lightHigh: rgb(0x000000), darkHigh: rgb(0xFFFFFF))
    static let ink2 = dynamic(light: rgb(0x5A5D65), dark: rgb(0xA9ACB4), lightHigh: rgb(0x36383D), darkHigh: rgb(0xDADCE0))
    static let attention = dynamic(light: rgb(0x964700), dark: rgb(0xF0A850), lightHigh: rgb(0x6E3300), darkHigh: rgb(0xFFC685))
    static let failure = dynamic(light: rgb(0xB3261E), dark: rgb(0xFF8F86), lightHigh: rgb(0x8C1D18), darkHigh: rgb(0xFFB4AC))
    static let success = dynamic(light: rgb(0x1C7038), dark: rgb(0x72C78E), lightHigh: rgb(0x0F5226), darkHigh: rgb(0xA5E3B8))
    /// Focus, the unread mark, allowing something. Not the system accent: yellow or graphite would fail the contrast.
    static let action = dynamic(light: rgb(0x0B5CD5), dark: rgb(0x82B4FF), lightHigh: rgb(0x0A46A3), darkHigh: rgb(0xB0D0FF))
    static let fill = dynamic(light: rgb(0x0B5CD5), dark: rgb(0x2C6BD6), lightHigh: rgb(0x0A46A3), darkHigh: rgb(0xB0D0FF))
    static let onFill = dynamic(light: .white, dark: .white, lightHigh: .white, darkHigh: .black)
    /// Laid over `fill` under the pointer. The opposite of `onFill`, so that the words only get clearer.
    static let fillHover = dynamic(light: .black, dark: .black, lightHigh: .black, darkHigh: .white)
    static let clear = dynamic(light: .clear, dark: .clear, lightHigh: .clear, darkHigh: .clear)

    static let title = Font.body.weight(.semibold)
    static let button = Font.callout.weight(.medium)
    static let label = Font.subheadline
    static let code = Font.callout.monospaced()
    /// In the mark column.
    static let symbol = Font.system(size: 14)
    /// The check mark of a chosen value, the arrow for more content.
    static let smallSymbol = Font.system(size: 9, weight: .bold)

    /// The two columns of every page: marks from `margin`, all text from `edgeX`.
    static let margin: CGFloat = 16
    static let mark: CGFloat = 20
    static let gap: CGFloat = 8
    static let edgeX: CGFloat = 44
    static let radius: CGFloat = 6
    static let wideRadius: CGFloat = 8

    static func markPalette(_ agent: AgentID) -> (surface: AdaptiveColor, glyph: AdaptiveColor) {
        let colors: (lightSurface: Int, darkSurface: Int, lightGlyph: Int, darkGlyph: Int)
        switch agent {
        case .dot: colors = (0xDCEFE9, 0x1A3934, 0x146B5A, 0x7BDAC4)
        case .muse: colors = (0xE4EDFF, 0x232F53, 0x1657AA, 0x99BDFF)
        case .duet: colors = (0xFBE7DF, 0x462B27, 0xA8482A, 0xFFB39B)
        case .gemini: colors = (0xEEE7FC, 0x35284F, 0x5B3DAB, 0xD7BBFF)
        default: colors = (0xE8E9EC, 0x35373D, 0x464952, 0xD9DBE1)
        }
        let light = rgb(colors.lightSurface), dark = rgb(colors.darkSurface)
        let ink = rgb(colors.lightGlyph), brightInk = rgb(colors.darkGlyph)
        return (
            dynamic(light: light, dark: dark, lightHigh: light, darkHigh: dark),
            dynamic(light: ink, dark: brightInk, lightHigh: ink, darkHigh: brightInk)
        )
    }

    private static func rgb(_ hex: Int) -> Color {
        Color(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }

    private static func dynamic(light: Color, dark: Color, lightHigh: Color, darkHigh: Color) -> AdaptiveColor {
        AdaptiveColor(light: light, dark: dark, lightHigh: lightHigh, darkHigh: darkHigh)
    }
}

struct AdaptiveColor: ShapeStyle {
    var light, dark, lightHigh, darkHigh: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        let isHigh = environment.colorSchemeContrast == .increased
        return environment.colorScheme == .dark ? (isHigh ? darkHigh : dark) : (isHigh ? lightHigh : light)
    }
}

/// The agent's own artwork with a separate outline for unavailable states.
struct AgentMark: View {
    let agent: AgentIdentity
    var isOff = false
    var isMenuOnly = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Style.radius, style: .continuous)
        let isOutline = isOff || isMenuOnly
        let image = AgentArtwork.image(for: agent, dark: colorScheme == .dark)
        let palette = Style.markPalette(agent.id)
        let foreground = isOutline ? Style.ink2 : palette.glyph
        Group {
            if let image {
                let size: CGFloat = agent.id == .duet ? 29 : 16
                Image(nsImage: image)
                    .renderingMode(image.isTemplate ? .template : .original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .foregroundStyle(foreground)
                    .opacity(isOutline && !image.isTemplate ? 0.6 : 1)
            } else {
                Text(agent.monogram)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(foreground)
            }
        }
        .frame(width: Style.mark, height: Style.mark)
        .background { shape.fill(palette.surface).opacity(isOutline ? 0.55 : 1) }
        .overlay {
            if isOutline {
                shape.strokeBorder(Style.ink2, style: StrokeStyle(lineWidth: 1, dash: isOff ? [2.5, 2] : []))
            } else {
                shape.strokeBorder(palette.glyph, lineWidth: contrast == .increased ? 1 : 0.5)
                    .opacity(contrast == .increased ? 0.65 : 0.3)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A ring for our own keyboard focus.
struct FocusRing: ViewModifier {
    let isOn: Bool
    var radius: CGFloat = Style.radius
    /// Negative: around the control. Zero: inside its edge.
    var inset: CGFloat = -3
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content.overlay {
            if isOn {
                // An inset shape changes its corner radius along with it.
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .inset(by: inset)
                    .strokeBorder(Style.action, lineWidth: contrast == .increased ? 3 : 2)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Four weights. Filled is for the one step that goes on, `action` allows something, quiet has no edge.
struct PanelButtonStyle: ButtonStyle {
    enum Weight { case filled, action, plain, quiet, quickReply }
    static let quietPadding: CGFloat = 8
    let weight: Weight

    func makeBody(configuration: Configuration) -> some View { Face(weight: weight, configuration: configuration) }

    private struct Face: View {
        let weight: Weight
        let configuration: ButtonStyleConfiguration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: weight == .quickReply ? 9 : Style.radius, style: .continuous)
            // A filled button that is off must not look like the thing to press.
            let isFilled = weight == .filled && isEnabled
            configuration.label
                .font(Style.button)
                .multilineTextAlignment(.leading)
                .foregroundStyle(isFilled ? Style.onFill : weight == .action || weight == .quickReply ? Style.action : Style.ink)
                .padding(.horizontal, weight == .quiet ? PanelButtonStyle.quietPadding : 10)
                .padding(.vertical, 4)
                .frame(minHeight: 24)
                .background { if isFilled { shape.fill(Style.fill) } else if weight != .quiet { shape.fill(Style.control) } }
                .overlay {
                    if !isFilled, weight != .quiet { shape.strokeBorder(weight == .action ? Style.action : Style.edge, lineWidth: 1) }
                }
                .overlay {
                    if isEnabled, isHovered || configuration.isPressed {
                        shape.fill(isFilled ? Style.fillHover : Style.ink).opacity(configuration.isPressed ? 0.14 : 0.07).allowsHitTesting(
                            false)
                    }
                }
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(shape)
                .onHover { isHovered = $0 }
        }
    }
}

/// Looks like a small switch. The whole row is the control, so this one takes no clicks.
struct SwitchMark: View {
    let isOn: Bool
    var body: some View {
        Capsule()
            .fill(isOn ? Style.fill : Style.control)
            .overlay { if !isOn { Capsule().strokeBorder(Style.ink2, lineWidth: 1) } }
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(isOn ? Style.onFill : Style.ink2).frame(width: 9, height: 9).padding(3)
            }
            .frame(width: 26, height: 15)
            .accessibilityHidden(true)
    }
}

struct Hairline: View {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    var body: some View {
        Rectangle().fill(Style.line).frame(height: 1).padding(.leading, leading).padding(.trailing, trailing).accessibilityHidden(true)
    }
}

/// Turns only when motion is wanted.
struct BusyMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if reduceMotion {
                Image(systemName: "hourglass").font(Style.label).foregroundStyle(Style.ink2)
            } else {
                ProgressView().controlSize(.small).scaleEffect(0.75)
            }
        }
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    }
}

/// Lays buttons and notes out in lines. Children marked as trailing go to the end of their line.
struct ActionLine: Layout {
    var spacing: CGFloat = 8

    struct Trailing: LayoutValueKey { static let defaultValue = false }
    /// Begins a new line even if there is room.
    struct StartsLine: LayoutValueKey { static let defaultValue = false }
    /// How far a button without an edge may reach over the end of a line, so that its words stand on the edge of the text.
    struct Outset: LayoutValueKey { static let defaultValue: CGFloat = 0 }

    private struct Line {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func lines(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines = [Line()]
        for (index, view) in subviews.enumerated() {
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            let gap = lines[lines.count - 1].items.isEmpty ? 0 : spacing
            if gap > 0, view[StartsLine.self] || lines[lines.count - 1].width + gap + size.width > width + 0.5 { lines.append(Line()) }
            let last = lines.count - 1
            lines[last].width += (lines[last].items.isEmpty ? 0 : spacing) + size.width
            lines[last].height = max(lines[last].height, size.height)
            lines[last].items.append((index, size))
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let lines = lines(subviews, width: width)
        return CGSize(
            width: width.isFinite ? width : lines.map(\.width).max() ?? 0,
            height: lines.map(\.height).reduce(0, +) + spacing * CGFloat(lines.count - 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            let start = line.items.first.map { subviews[$0.index][Trailing.self] ? 0 : subviews[$0.index][Outset.self] } ?? 0
            var x = bounds.minX - start
            // What the start reaches over the edge is free as well.
            var free = max(0, bounds.width - line.width + start)
            for (index, size) in line.items {
                if subviews[index][Trailing.self] {
                    x += free + subviews[index][Outset.self]
                    free = 0
                }
                subviews[index].place(at: CGPoint(x: x, y: y + line.height / 2), anchor: .leading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }
}

/// Stacks its children. Those marked as flexible have their own height as long as everything fits.
/// After that they shrink and scroll, one after the other.
struct CappedStack: Layout {
    let maxHeight: CGFloat

    struct Flex {
        /// The lowest gives way first.
        var order: Int
        /// Kept until all others have shrunk to theirs.
        var minimum: CGFloat
        /// At least this high while there is room, even with little inside.
        var ideal: CGFloat = 0
        /// Fixed ideal when measuring every child of a scroll view cannot affect its allocation.
        var measuredIdeal: CGFloat? = nil
    }
    struct Flexible: LayoutValueKey { static let defaultValue: Flex? = nil }
    /// A line that comes and goes. It must not push anything away from under the pointer: with room left it stands
    /// at the bottom, otherwise one of the flexible ones makes room for it at its lower end.
    struct Notice: LayoutValueKey { static let defaultValue = false }

    /// The children from top to bottom with their heights.
    /// `limit`: the window may have less room than we would like, for example on a small screen.
    private func rows(_ subviews: Subviews, width: CGFloat, limit: CGFloat?) -> [(view: LayoutSubview, height: CGFloat)] {
        let limit = min(maxHeight, limit ?? maxHeight)
        func ideal(_ view: LayoutSubview) -> CGFloat {
            let flex = view[Flexible.self]
            if let measured = flex?.measuredIdeal { return measured }
            return max(flex?.ideal ?? 0, view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
        }
        let others = subviews.filter { !$0[Notice.self] }, flex = others.map { $0[Flexible.self] }, ideals = others.map(ideal)
        func rows(to limit: CGFloat) -> [(view: LayoutSubview, height: CGFloat)] {
            Array(zip(others, Self.shrink(ideals, flex, to: limit))).map { ($0, $1) }
        }
        let without = rows(to: limit)
        guard let notice = subviews.first(where: { $0[Notice.self] }) else { return without }
        let height = ideal(notice)
        guard without.reduce(height, { $0 + $1.height }) > limit + 0.5 else { return without + [(notice, height)] }
        // One of them gives all of it, so that the others and what is inside this one stay where they are.
        let order = flex.indices.filter { flex[$0] != nil }.sorted { flex[$0]!.order < flex[$1]!.order }
        // The first in order, even below its minimum: the next one has the buttons of a decision at its lower end.
        guard let place = order.first(where: { without[$0].height >= height }) else { return rows(to: limit - height) + [(notice, height)] }
        var result = without
        result[place].height -= height
        result.insert((notice, height), at: place + 1)
        return result
    }

    static func shrink(_ ideal: [CGFloat], _ flex: [Flex?], to limit: CGFloat) -> [CGFloat] {
        var heights = ideal
        var excess = heights.reduce(0, +) - limit
        let order = flex.indices.filter { flex[$0] != nil }.sorted { flex[$0]!.order < flex[$1]!.order }
        for keepsMinimum in [true, false] {
            for index in order where excess > 0 {
                let cut = min(excess, max(0, heights[index] - (keepsMinimum ? flex[index]!.minimum : 0)))
                heights[index] -= cut
                excess -= cut
            }
        }
        return heights
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? PanelView.width
        return CGSize(width: width, height: rows(subviews, width: width, limit: proposal.height).reduce(0) { $0 + $1.height }.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (view, height) in rows(subviews, width: bounds.width, limit: bounds.height) {
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height
        }
    }
}

private struct DrawsPanelMaterialKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    /// Off only for renders without a window behind, where a material has nothing to sample.
    var drawsPanelMaterial: Bool {
        get { self[DrawsPanelMaterialKey.self] }
        set { self[DrawsPanelMaterialKey.self] = newValue }
    }
}

struct PanelMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

@MainActor
enum Announcer {
    /// Spoken by VoiceOver without moving its cursor.
    static func announce(_ text: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app.mainWindow ?? app, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

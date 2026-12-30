import AgentUI
import AppKit
import SwiftUI

/// Takes the keyboard without making YourTurnBar the front app. PanelView draws the background and corners.
final class PanelWindow: NSPanel {
    var onEscape: () -> Void = {}
    private var hosting: NSHostingController<PanelView>?
    private var sizeObservation: NSKeyValueObservation?
    /// Upper left corner. The height follows the content, the top stays where it is.
    private var corner = NSPoint.zero

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: PanelView.width, height: 200),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        title = "YourTurnBar"
        level = .statusBar
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .utilityWindow
        // The app is hardly ever the active one, and some reasons stand only in tooltips.
        allowsToolTipsWhenApplicationIsInactive = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Arrives here only if the panel's own views did not use the key.
    override func cancelOperation(_ sender: Any?) { onEscape() }

    func show(_ model: PanelModel) {
        hosting?.view.removeFromSuperview()
        let hosting = NSHostingController(rootView: PanelView(model: model))
        hosting.sizingOptions = .preferredContentSize
        hosting.view.frame = contentView?.bounds ?? .zero
        hosting.view.autoresizingMask = [.width, .height]
        contentView?.addSubview(hosting.view)
        self.hosting = hosting
        sizeObservation = hosting.observe(\.preferredContentSize) { [weak self] _, _ in
            // Not inside SwiftUI's own layout pass.
            DispatchQueue.main.async { self?.fit() }
        }
    }

    func open(below icon: NSRect?) {
        let mouse = NSEvent.mouseLocation
        let near = icon.map { NSPoint(x: $0.midX, y: $0.midY) } ?? mouse
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(near) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        // macOS may hide our item. Then the panel opens in the upper right corner of the screen in use.
        let left = icon.map { $0.midX - PanelView.width / 2 } ?? area.maxX
        corner = NSPoint(
            x: min(max(left, area.minX + 8), area.maxX - PanelView.width - 8),
            y: min(icon?.minY ?? area.maxY, area.maxY) - 4)
        contentView?.layoutSubtreeIfNeeded()
        fit()
        makeKeyAndOrderFront(nil)
    }

    private func fit() {
        guard let hosting else { return }
        let wanted = hosting.preferredContentSize.height
        guard wanted > 0 else { return }
        let bottom = (NSScreen.screens.first { $0.frame.contains(corner) } ?? screen)?.visibleFrame.minY ?? 0
        let height = min(wanted.rounded(.up), PanelView.maxHeight, max(120, corner.y - bottom - 8))
        let frame = NSRect(x: corner.x, y: corner.y - height, width: PanelView.width, height: height)
        guard frame != self.frame else { return }
        setFrame(frame, display: true)
        invalidateShadow()
    }
}

/// `isVisible` alone is also true for a panel on another Space.
enum PanelSight: Equatable {
    case closed, here, elsewhere

    init(isVisible: Bool, isOnActiveSpace: Bool) {
        self = !isVisible ? .closed : isOnActiveSpace ? .here : .elsewhere
    }

    @MainActor init(_ panel: NSWindow) {
        self.init(isVisible: panel.isVisible, isOnActiveSpace: panel.isOnActiveSpace)
    }
}

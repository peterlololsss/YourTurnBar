import AgentUI
import AppKit

/// Our menu bar item. Four shapes, all template images.
@MainActor
final class StatusIcon: NSObject {
    /// The user clicked the item.
    var onOpen: () -> Void = {}
    /// The menu bar ended the open state, for example because another item was opened.
    var onEnd: () -> Void = {}
    private var lastClick = 0.0
    private var shown: (state: IconState, words: String)?
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    init(autosaveName: String) {
        super.init()
        item.autosaveName = autosaveName
        item.button?.imagePosition = .imageLeading
        // The documented way since macOS 27. The action stays for a press through accessibility and for
        // older systems. If one click arrives both ways, only the first counts.
        #if compiler(>=6.4)
            if #available(macOS 27, *) { item.expandedInterfaceDelegate = self }
        #endif
        item.button?.target = self
        item.button?.action = #selector(clicked)
        show(.quiet, words: "Connecting")
    }

    /// Screen position of the item, or nil if macOS does not show it.
    var frame: NSRect? {
        guard let window = item.button?.window else { return nil }
        let frame = window.frame
        // A dropped item keeps a frame that looks right.
        guard window.occlusionState.contains(.visible), frame.width > 0,
            let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) }),
            frame.minY >= screen.frame.maxY - 60
        else { return nil }
        return frame
    }

    func sight(isResting: Bool) -> IconSight {
        let window = item.button?.window
        let frame = window?.frame ?? .zero, isDrawn = window?.occlusionState.contains(.visible) ?? false
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) }
        var notch: ClosedRange<CGFloat>?
        if let left = screen?.auxiliaryTopLeftArea, let right = screen?.auxiliaryTopRightArea, left.maxX < right.minX {
            notch = left.maxX...right.minX
        }
        return .of(
            isDrawn: isDrawn, frame: frame, screen: screen?.frame, notch: notch,
            isBarShown: isDrawn || IconSight.isBarShown, isResting: isResting)
    }

    func show(_ state: IconState, words: String) {
        // Called with every reading. Setting the same image again would still draw it.
        if let shown, shown == (state, words) { return }
        shown = (state, words)
        var title = ""
        let image: NSImage?
        switch state {
        case .quiet:
            image = Self.symbol("square.stack.3d.up")
        case .news:
            image = Self.withDot(Self.symbol("square.stack.3d.up"))
        case .needsUser(let count):
            title = "\(count)"
            image = Self.symbol("hand.raised.fill")
        case .cannotRead:
            image = Self.symbol("square.stack.3d.up.slash")
        }
        item.button?.image = image
        item.button?.title = title
        item.button?.toolTip = "YourTurnBar: " + words
        item.button?.setAccessibilityLabel("YourTurnBar, " + words)
    }

    func panelChanged(isOpen: Bool) {
        #if compiler(>=6.4)
            if #available(macOS 27, *) {
                if !isOpen { item.expandedInterfaceSession?.cancel() }
                return
            }
        #endif
        // The button clears its highlight after the click, so set it afterwards.
        DispatchQueue.main.async { [weak self] in self?.item.button?.highlight(isOpen) }
    }

    @objc private func clicked() { once(onOpen) }

    private func once(_ body: () -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastClick > 0.3 else { return }
        lastClick = now
        body()
    }

    private static func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        image?.isTemplate = true
        return image
    }

    private static func withDot(_ base: NSImage?) -> NSImage? {
        guard let base else { return nil }
        let size = NSSize(width: base.size.width + 5, height: base.size.height)
        let image = NSImage(size: size, flipped: false) { _ in
            base.draw(in: NSRect(origin: .zero, size: base.size))
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: size.width - 6, y: size.height - 6.5, width: 6, height: 6)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}

// The protocol is new in the macOS 27 SDK. Without it, with Xcode 26, `clicked` opens and closes the panel.
#if compiler(>=6.4)
    @available(macOS 27, *)
    extension StatusIcon: @preconcurrency NSStatusItemExpandedInterfaceDelegate {
        func statusItem(_ statusItem: NSStatusItem, didBegin expandedInterfaceSession: NSStatusItemExpandedInterfaceSession) {
            once(onOpen)
        }
        func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) { once(onEnd) }
    }
#endif

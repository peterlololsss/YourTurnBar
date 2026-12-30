import AppKit

/// Whether the user can see our menu bar icon.
enum IconSight: Equatable {
    case shown
    /// The menu bar is there, but our icon is not in it.
    case missing
    /// No icon at all can be seen now: full screen, a menu bar that hides itself, a locked screen.
    case unknown

    /// `isDrawn` decides. Measured on macOS 27.3 with a full menu bar: the item's window keeps a frame
    /// inside the menu bar, `isVisible` stays true, and only the occlusion state tells that it is gone.
    static func of(
        isDrawn: Bool, frame: NSRect, screen: NSRect?, notch: ClosedRange<CGFloat>?,
        isBarShown: Bool, isResting: Bool
    ) -> IconSight {
        let isInPlace =
            screen.map { frame.width > 0 && $0.minX <= frame.midX && frame.midX <= $0.maxX && frame.minY >= $0.maxY - 60 } ?? false
        if isDrawn, isInPlace, notch?.contains(frame.midX) != true { return .shown }
        return isBarShown && !isResting ? .missing : .unknown
    }

    @MainActor
    static var isBarShown: Bool {
        // The options of the app in front, not ours.
        let hidden: NSApplication.PresentationOptions = [.fullScreen, .hideMenuBar, .autoHideMenuBar]
        guard NSApp.currentSystemPresentationOptions.isDisjoint(with: hidden),
            let screen = NSScreen.screens.first, screen.visibleFrame.maxY < screen.frame.maxY
        else { return false }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { $0[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)) }
    }
}

/// Room depends on the menus of the app in front, so only a lasting gap counts.
struct IconWatch {
    static let limit: TimeInterval = 10
    private(set) var isMissing = false
    private var since: Date?

    mutating func see(_ sight: IconSight, at now: Date) {
        switch sight {
        case .shown: (since, isMissing) = (nil, false)
        case .unknown: since = nil
        case .missing:
            let start = since ?? now
            since = start
            if now.timeIntervalSince(start) >= Self.limit { isMissing = true }
        }
    }

    /// The panel has just opened by itself for this reason, and has to say why.
    mutating func confirm() { isMissing = true }
}

/// Without an icon a first start would look like nothing happened.
struct FirstStart {
    /// The item needs a moment to get its place.
    static let patience: TimeInterval = 3
    static let end: TimeInterval = 15
    private var isWaiting: Bool
    private let start: Date
    private var since: Date?

    init(isFirst: Bool, at now: Date) {
        isWaiting = isFirst
        start = now
    }

    /// True at most once.
    mutating func shouldOpen(_ sight: IconSight, at now: Date) -> Bool {
        guard isWaiting else { return false }
        if sight == .shown || now.timeIntervalSince(start) > Self.end {
            isWaiting = false
            return false
        }
        guard sight == .missing else { since = nil; return false }
        let begin = since ?? now
        since = begin
        guard now.timeIntervalSince(begin) >= Self.patience else { return false }
        isWaiting = false
        return true
    }
}

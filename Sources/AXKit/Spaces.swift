import AppKit

/// Which kind of Space every display shows. Asked of the window server, never of another app.
public enum Spaces {
    static let fullScreenType = 4

    /// One number per display: 0 = desktop, 4 = full screen or split view. nil = not known.
    public static func currentTypes() -> [Int]? {
        guard let connection = PrivateAPI.mainConnection, let copy = PrivateAPI.copyDisplaySpaces,
            let displays = copy(connection())?.takeRetainedValue() as? [[String: Any]]
        else { return nil }
        return types(displays)
    }

    /// This process has a normal window, at least this wide, on a Space that no display shows. Raising it would
    /// slide the screen there. What cannot be read counts as well. A minimised window has to be ruled out before.
    public static func hidesWindow(of pid: pid_t, minWidth: CGFloat) -> Bool {
        let hidden = WindowServer.windows(onScreenOnly: false).filter {
            $0.owner == pid && $0.layer == 0 && !$0.isOnScreen && $0.bounds.width >= minWidth && $0.bounds.height > 60
        }
        guard !hidden.isEmpty else { return false }
        return isElsewhere(hidden.map { spaces(of: $0.number) }, current: currentNumbers())
    }

    /// The Spaces of one window. Empty = closed. One that is only hidden keeps its last Space (tried with a window
    /// of our own), so on another desktop it cannot be told from an open one. nil = not known.
    static func spaces(of window: CGWindowID) -> [Int]? {
        guard let connection = PrivateAPI.mainConnection, let copy = PrivateAPI.copyWindowSpaces else { return nil }
        // 7 = current, other and full-screen Spaces.
        return copy(connection(), 7, [window] as CFArray)?.takeRetainedValue() as? [Int]
    }
    static func currentNumbers() -> [Int]? {
        guard let connection = PrivateAPI.mainConnection, let copy = PrivateAPI.copyDisplaySpaces,
            let displays = copy(connection())?.takeRetainedValue() as? [[String: Any]]
        else { return nil }
        let numbers = displays.map { ($0["Current Space"] as? [String: Any])?["id64"] as? Int }
        return numbers.isEmpty || numbers.contains(nil) ? nil : numbers.compactMap { $0 }
    }
    static func isElsewhere(_ windows: [[Int]?], current: [Int]?) -> Bool {
        windows.contains { spaces in
            guard let spaces else { return true }
            guard !spaces.isEmpty else { return false }
            return current.map { Set($0).isDisjoint(with: spaces) } ?? true
        }
    }

    /// nil if one of them does not say it.
    static func types(_ displays: [[String: Any]]) -> [Int]? {
        let types = displays.map { ($0["Current Space"] as? [String: Any])?["type"] as? Int }
        return types.isEmpty || types.contains(nil) ? nil : types.compactMap { $0 }
    }

    /// Without the types the shape has to do: full screen beside a camera housing begins below it. A maximised
    /// window looks the same if the Dock is hidden, and then counts as well.
    static func isFullScreen(types: [Int]?, windows: [CGRect], displays: [CGRect]) -> Bool {
        if let types { return types.contains(fullScreenType) }
        return displays.contains { display in
            windows.contains {
                $0.minX <= display.minX && $0.maxX >= display.maxX && $0.maxY >= display.maxY && $0.minY - display.minY <= 60
                    && $0.intersects(display)
            }
        }
    }

    /// On any display.
    public static func isAnyFullScreen() -> Bool {
        let types = currentTypes()
        guard types == nil else { return isFullScreen(types: types, windows: [], displays: []) }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return isFullScreen(
            types: nil, windows: WindowServer.windows().filter { $0.layer == 0 }.map(\.bounds),
            displays: ids.prefix(Int(count)).map(CGDisplayBounds))
    }
}

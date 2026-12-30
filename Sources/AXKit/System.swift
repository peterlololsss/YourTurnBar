import AppKit
import CoreAudio
import Darwin

// MARK: - Processes

public enum Processes {
    /// Running applications with this bundle id. More than one is ambiguous: do not guess.
    public static func running(_ bundleID: String) -> [pid_t] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { !$0.isTerminated }.map(\.processIdentifier)
            // AppKit's list is refreshed by the main run loop, so it can still hold a process that is gone.
            .filter { $0 > 0 && isAlive($0) }
    }

    /// Remembers the process, because the system's list was empty for a moment while Muse was running.
    /// A call was not ended because of that. An empty list counts only once that process is gone.
    public struct Held {
        private var held: (pid: pid_t, path: String)?
        public init() {}
        public mutating func running(
            _ bundleID: String, list: (String) -> [pid_t] = Processes.running,
            path: (pid_t) -> String? = { Processes.path(of: $0) }
        ) -> [pid_t] {
            let found = list(bundleID)
            if !found.isEmpty {
                if found.count == 1, held?.pid != found[0] { held = path(found[0]).map { (found[0], $0) } }
                return found
            }
            // The number may belong to another program by now.
            if let held, path(held.pid) == held.path { return [held.pid] }
            held = nil
            return []
        }
    }

    /// Path of the executable. nil if the process is gone.
    public static func path(of pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? String(cString: path) : nil
    }

    public static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// WebKit page processes that belong to `host`. nil if the private function is missing.
    public static func webContent(of host: pid_t) -> [pid_t]? {
        guard let responsible = PrivateAPI.responsiblePID else { return nil }
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(max(0, Int(count))).filter { pid in
            guard pid > 0 else { return false }
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
            return String(cString: path).contains("com.apple.WebKit.WebContent") && responsible(pid) == host
        }
    }

    /// The standard "reopen application" event. Opens the Dot's panel and Muse's main window.
    /// Both take keyboard focus. Returns false if the event could not be sent.
    public static func sendReopen(to pid: pid_t) -> Bool {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        return (try? event.sendEvent(options: [.noReply, .neverInteract], timeout: 2)) != nil
    }
}

// MARK: - Windows

public struct WindowInfo: Hashable, Sendable {
    public var number: CGWindowID
    public var owner: pid_t
    public var layer: Int
    public var bounds: CGRect
    public var isOnScreen: Bool
}

/// Reads the window server. No permission needed, no titles read.
public enum WindowServer {
    public static func windows(onScreenOnly: Bool = true) -> [WindowInfo] {
        let options: CGWindowListOption = onScreenOnly ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionAll]
        return (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []).compactMap(info)
    }

    /// One window, cheap enough for a tight loop.
    public static func window(_ number: CGWindowID) -> WindowInfo? { windows([number]).first }
    /// These windows, in one request. The ones that are gone are missing.
    public static func windows(_ numbers: [CGWindowID]) -> [WindowInfo] {
        var ids = numbers.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard !ids.isEmpty, let list = CFArrayCreate(nil, &ids, ids.count, nil) else { return [] }
        return (CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]] ?? []).compactMap(info)
    }

    /// Owner of the top normal window. NSWorkspace can lag behind, so use this to give focus back.
    public static func frontOwner() -> pid_t? {
        windows().first { $0.layer == 0 && $0.bounds.height > 60 }?.owner
    }

    public static func isOnADisplay(_ window: WindowInfo) -> Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return window.isOnScreen && ids.prefix(Int(count)).contains { CGDisplayBounds($0).intersects(window.bounds) }
    }

    private static func info(_ entry: [String: Any]) -> WindowInfo? {
        guard let number = entry[kCGWindowNumber as String] as? CGWindowID,
            let owner = entry[kCGWindowOwnerPID as String] as? pid_t,
            let box = entry[kCGWindowBounds as String] as? NSDictionary,
            let bounds = CGRect(dictionaryRepresentation: box)
        else { return nil }
        return WindowInfo(
            number: number, owner: owner, layer: entry[kCGWindowLayer as String] as? Int ?? 0,
            bounds: bounds, isOnScreen: entry[kCGWindowIsOnscreen as String] as? Bool ?? false)
    }
}

// MARK: - Keyboard

public struct KeyCombo: Hashable, Sendable {
    public var keyCode: CGKeyCode
    public var modifiers: Set<Modifier>
    public enum Modifier: CaseIterable, Hashable, Sendable {
        case control, option, shift, command
        var keyCodes: [CGKeyCode] {
            switch self {
            case .control: return [59, 62]
            case .option: return [58, 61]
            case .shift: return [56, 60]
            case .command: return [55, 54]
            }
        }
        var flag: CGEventFlags {
            switch self {
            case .control: return .maskControl
            case .option: return .maskAlternate
            case .shift: return .maskShift
            case .command: return .maskCommand
            }
        }
    }
    public init(_ keyCode: CGKeyCode, _ modifiers: Set<Modifier>) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

public enum Keyboard {
    public enum PostResult: Hashable, Sendable {
        case posted
        /// The user is holding a modifier key. Nothing was posted.
        case modifiersHeld
        /// Posted, but a modifier still reads as pressed. Tell the user.
        case modifierStuck
        case failed
    }

    /// Escape to one process. Closes the Dot's panel. No modifiers involved.
    public static func postEscape(to pid: pid_t) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down)?.postToPid(pid)
            usleep(30_000)
        }
    }

    /// A system-wide shortcut (Muse's own ones). If nobody catches it, it goes to the front app.
    /// Always releases the modifiers and reads them back: a stuck Command key was measured for 17 minutes.
    public static func postGlobal(_ combo: KeyCombo) -> PostResult {
        guard heldModifiers().isEmpty else { return .modifiersHeld }
        let source = CGEventSource(stateID: .hidSystemState)
        let flags = combo.modifiers.reduce(into: CGEventFlags()) { $0.insert($1.flag) }
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: combo.keyCode, keyDown: false)
        else { return .failed }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(30_000)
        up.post(tap: .cghidEventTap)
        usleep(30_000)
        for attempt in 0..<3 {
            release(combo.modifiers)
            usleep(30_000)
            if heldModifiers().isDisjoint(with: combo.modifiers) { return .posted }
            if attempt < 2 { usleep(50_000) }
        }
        return .modifierStuck
    }

    private static func release(_ modifiers: Set<KeyCombo.Modifier>) {
        let source = CGEventSource(stateID: .hidSystemState)
        for code in modifiers.flatMap(\.keyCodes) {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { continue }
            event.type = .flagsChanged
            event.flags = []
            event.post(tap: .cghidEventTap)
            usleep(8_000)
        }
    }

    public static func heldModifiers() -> Set<KeyCombo.Modifier> {
        let states: [CGEventSourceStateID] = [.hidSystemState, .combinedSessionState]
        return Set(
            KeyCombo.Modifier.allCases.filter { modifier in
                states.contains { CGEventSource.flagsState($0).contains(modifier.flag) }
            })
    }

    /// Everything a user does with keyboard, mouse, trackpad or pen.
    static let userInput: [CGEventType] = [
        .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        .scrollWheel, .tabletPointer,
    ]

    /// Seconds since the last input of the user, of any kind. Reads counters, never the keys. `nudge` does not count.
    public static func idleSeconds() -> TimeInterval {
        userInput.map { type in
            let seconds = since(type)
            guard type == .mouseMoved else { return seconds }
            // The count is read after the seconds: a movement in between then counts as the user's.
            let count = moves()
            return lock.withLock { own.idle(seconds, count: count, now: ProcessInfo.processInfo.systemUptime) }
        }.min() ?? 0
    }

    /// One mouse-moved where the pointer already is. Input for the system, but nothing moves.
    public static func nudge() {
        guard let place = CGEvent(source: nil)?.location,
            let event = CGEvent(
                mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .mouseMoved,
                mouseCursorPosition: place, mouseButton: .left)
        else { return }
        let seconds = since(.mouseMoved), count = moves()
        lock.withLock { own.willPost(idle: seconds, count: count, now: ProcessInfo.processInfo.systemUptime) }
        event.post(tap: .cghidEventTap)
    }

    private static func since(_ type: CGEventType) -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
    }
    private static func moves() -> UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: .mouseMoved) }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var own = OwnMoves()
}

/// Tells our own mouse-moved events from the user's by their number. The system's counters change up to 0.5 s
/// late, so no time is compared. More events than ours: the user moved the pointer.
struct OwnMoves {
    /// The system's count before our first one since the user's last movement.
    private var base: UInt32 = 0
    private var posted: UInt32 = 0
    /// When the user last moved the pointer.
    private var last: TimeInterval = 0

    private func isOnlyOurs(_ count: UInt32) -> Bool { posted > 0 && count &- base <= posted }

    mutating func willPost(idle: TimeInterval, count: UInt32, now: TimeInterval) {
        if !isOnlyOurs(count) { (base, posted, last) = (count, 0, now - idle) }
        posted += 1
    }
    /// `seconds`: what the system says about the last mouse-moved.
    func idle(_ seconds: TimeInterval, count: UInt32, now: TimeInterval) -> TimeInterval {
        isOnlyOurs(count) ? max(seconds, now - last) : seconds
    }
}

// MARK: - Audio

/// Which processes use the microphone or the speakers. State only, no sound, no permission needed.
public enum AudioUse {
    public struct User: Hashable, Sendable {
        public var process: pid_t
        public var recordsInput: Bool
        public var playsOutput: Bool
    }

    public static func users() -> [User] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard let pid: pid_t = value(id, kAudioProcessPropertyPID, 0) else { return nil }
            let input: UInt32 = value(id, kAudioProcessPropertyIsRunningInput, 0) ?? 0
            let output: UInt32 = value(id, kAudioProcessPropertyIsRunningOutput, 0) ?? 0
            return input == 0 && output == 0 ? nil : User(process: pid, recordsInput: input != 0, playsOutput: output != 0)
        }
    }

    public static func isRecording(_ pid: pid_t) -> Bool { users().contains { $0.process == pid && $0.recordsInput } }

    private static func value<T: FixedWidthInteger>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var result = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &result) == noErr ? result : nil
    }
}

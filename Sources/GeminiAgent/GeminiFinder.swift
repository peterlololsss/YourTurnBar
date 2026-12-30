import AgentCore
import AppKit
import AXKit

/// What Gemini's windows show. Pure, so that it can be tested.
enum GeminiSight {
    /// Text of the user in the input of the page that is shown. Unknown is not "none".
    enum Draft: Equatable { case none, some, unknown }
    struct OtherView {
        /// The sidebar's "Agent".
        var sidebar: AXNode?
        var draft = Draft.unknown
        var size = CGSize.zero
    }
    enum Result {
        /// The spark. Its parent is the page.
        case agent(spark: AXNode)
        case other(OtherView)
        /// No main window, or only in the Dock.
        case none
    }
    struct Window {
        var isMinimized = false
        /// nil if it could not be copied.
        var tree: AXNode?
        var isComplete = true
    }

    /// Gemini shows some finished messages as text areas, inside a row of the list. Only a clear "cannot be changed" counts:
    /// a message that is being edited there is text of the user.
    static func isFinished(_ box: AXNode) -> Bool {
        guard let (code, isSettable) = box.element?.readSettable("AXValue") else { return false }
        return code.isSuccess && !isSettable
    }

    static func judge(_ windows: [Window], isFinished: (AXNode) -> Bool = Self.isFinished) -> Result {
        // The settings are a window as well, as wide and split like the main one. Only they have this field.
        let open = windows.filter { window in
            !window.isMinimized && window.tree?.first { $0.identifier == "settings_search_field" } == nil
                && !(window.isComplete && window.tree != nil && window.tree?.first { $0.role == "AXSplitGroup" } == nil)
        }
        for window in open {
            if let spark = window.tree?.first(where: { $0.identifier == GeminiRecognizer.spark }) { return .agent(spark: spark) }
        }
        guard !open.isEmpty else { return .none }
        let views = open.map { otherView($0, isFinished) }
        return .other(views.first { $0.sidebar != nil } ?? OtherView(draft: views.contains { $0.draft == .some } ? .some : .unknown))
    }

    /// The page that is shown is another chat, with something of the user's that was not sent.
    static func holdsDraftElsewhere(_ windows: [Window]) -> Bool {
        if case .other(let view) = judge(windows) { return view.draft == .some }
        return false
    }

    private static func inputs(_ node: AXNode, inRow: Bool = false, _ isFinished: (AXNode) -> Bool) -> [AXNode] {
        let isInRow = inRow || node.role == "AXRow"
        let own = node.role == "AXTextArea" && !(isInRow && isFinished(node)) ? [node] : []
        return own + node.children.flatMap { inputs($0, inRow: isInRow, isFinished) }
    }

    private static func otherView(_ window: Window, _ isFinished: (AXNode) -> Bool) -> OtherView {
        guard let tree = window.tree else { return OtherView() }
        let rows =
            tree.first { $0.role == "AXSplitGroup" }?.children.first?.all.filter {
                $0.role == "AXButton" && $0.label == "Agent" && $0.identifier.isEmpty
            } ?? []
        let boxes = inputs(tree, isFinished)
        // Here it is `send_button`, labelled "Submit". Without text, Send means a file that waits. While it is switched off, the file may still be loading.
        let sends = tree.all.filter { $0.role == "AXButton" && ($0.label == "Send" || $0.identifier.hasSuffix("send_button")) }
        let draft: Draft =
            boxes.contains { !$0.text.isEmpty } || sends.contains(where: \.isEnabled)
            ? .some
            : window.isComplete && !boxes.isEmpty && sends.isEmpty ? .none : .unknown
        // A chat may have the same name.
        return OtherView(sidebar: rows.count == 1 ? rows[0] : nil, draft: draft, size: tree.size)
    }

    /// Whether the sidebar may be pressed. Nobody sees Gemini then, and nothing that was written is left behind.
    static func maySwitch(_ view: OtherView, isHidden: Bool, sinceLast: TimeInterval) -> Bool {
        isHidden && view.sidebar != nil && view.draft == .none && sinceLast >= 30
    }
}

/// Finds the Agent page and keeps it. It goes on working while its window is closed. An element can only be found
/// by its number after somebody has read down to it from a window once, so the windows come first.
/// Used only on GeminiAgent's queue.
final class GeminiFinder {
    enum Result {
        case found(AXElement)
        case otherView(GeminiSight.OtherView)
        /// No window, or one in the Dock, and nothing is known from before.
        case closed
        /// Not searched to the end, no answer, or Gemini was started a moment ago.
        case notYet
    }

    private static let ids: Range<UInt64> = 0..<200_000
    private var process: pid_t = 0
    private var firstLook = Date()
    private var spark: AXElement?
    /// Where the search goes on. At the end: nothing there until a window has been read.
    private var nextID = ids.lowerBound

    var isStarting: Bool { Date().timeIntervalSince(firstLook) < 20 }

    func forget() {
        spark = nil
        nextID = Self.ids.lowerBound
    }

    func find(_ host: GeminiHost, limit: TimeInterval = 3) -> Result {
        if host.pid != process {
            forget()
            process = host.pid
            firstLook = Date()
        }
        if let area = spark.flatMap(Self.area) { return .found(area) }
        spark = nil

        guard let windows = host.mainWindows() else { return .notYet }
        switch GeminiSight.judge(windows) {
        case .agent(let node):
            nextID = Self.ids.lowerBound
            spark = node.element.map { AXElement(raw: $0.raw, timeout: 1.5) }
            return spark.flatMap(Self.area).map(Result.found) ?? .notYet
        case .other(let view):
            nextID = Self.ids.lowerBound
            // Copied only in part: the page may be there all the same.
            return windows.contains { !$0.isMinimized && !$0.isComplete } ? .notYet : .otherView(view)
        case .none: break
        }
        // The page of a window in the Dock has no elements at all.
        guard !windows.contains(where: \.isMinimized) else { return .closed }
        return search(until: limit)
    }

    /// YourTurnBar was started while Gemini's window was closed already.
    private func search(until limit: TimeInterval) -> Result {
        guard nextID < Self.ids.upperBound else { return isStarting ? .notYet : .closed }
        var hit: AXElement?
        let end = TokenScan.run(process: process, presenter: 0, ids: nextID..<Self.ids.upperBound, elementTimeout: 0.3, limit: limit) {
            guard $0.role == "AXButton", $0.element.identifier == GeminiRecognizer.spark else { return true }
            hit = $0.element
            return false
        }
        if let hit, let area = Self.area(hit) {
            spark = AXElement(raw: hit.raw, timeout: 1.5)
            return .found(AXElement(raw: area.raw, timeout: 1.5))
        }
        if case .interrupted(let next) = end {
            nextID = next
            return .notYet
        }
        nextID = Self.ids.upperBound
        return isStarting ? .notYet : .closed
    }

    private static func area(_ spark: AXElement) -> AXElement? {
        spark.identifier == GeminiRecognizer.spark ? spark.parent : nil
    }
}

/// Gemini's own process: windows, main menu, front. No conversation here.
struct GeminiHost {
    let pid: pid_t
    /// Just after its start one call can take long.
    var timeout: Float = 1.5
    var app: AXElement { .application(pid, timeout: timeout) }

    // MARK: State

    /// Every window of Gemini that is on the screen: the main one, the mini chat, the settings, a message.
    var windowsOnScreen: [WindowInfo] { WindowServer.windows().filter { $0.owner == pid } }
    /// The settings are as wide, so this is only for right after it was asked for.
    var showsMainWindow: Bool { windowsOnScreen.contains { $0.layer == 0 && $0.bounds.width >= 600 } }
    /// Whether the window of this page is on the screen, not just the settings.
    func shows(_ view: GeminiSight.OtherView) -> Bool {
        windowsOnScreen.contains {
            $0.layer == 0 && abs($0.bounds.width - view.size.width) <= 1 && abs($0.bounds.height - view.size.height) <= 1
        }
    }
    /// Only if it says so.
    var isHidden: Bool { app.bool("AXHidden") == true }
    var isInFront: Bool { app.holdsKeyboard == true }

    /// nil if Gemini did not answer. Conversations are left out: they may be somebody else's business.
    func mainWindows() -> [GeminiSight.Window]? {
        let (code, windows) = app.readElements("AXWindows")
        guard code.isSuccess || !code.isUnanswered else { return nil }
        var result: [GeminiSight.Window] = []
        for window in windows {
            let kind = window.read("AXSubrole")
            if kind.code.isUnanswered { return nil }
            guard kind.value as? String == "AXStandardWindow" else { continue }
            guard let size = window.size else { return nil }
            guard size.width >= 600 else { continue }
            let minimized = window.read("AXMinimized")
            if minimized.code.isUnanswered { return nil }
            if minimized.value as? Bool == true {
                result.append(GeminiSight.Window(isMinimized: true))
                continue
            }
            let copy = AXNode.capture(window, limit: 4, prune: { $0.subrole == GeminiRecognizer.listSubrole })
            result.append(GeminiSight.Window(tree: copy?.root, isComplete: copy?.isComplete ?? false))
        }
        return result
    }

    /// A window that is open, but on a desktop that no display shows. `isHidden` was ruled out by the caller.
    var isOnOtherDesktop: Bool {
        guard !isHidden, windowsOnScreen.isEmpty else { return false }
        return app.windows.contains { $0.subrole == "AXStandardWindow" && $0.bool("AXMinimized") != true }
    }

    /// A sheet on the page's window. No answer, as from a closed window, counts as none.
    static func hasSheet(over area: AXElement) -> Bool {
        area.window?.children.contains { $0.role == "AXSheet" } ?? false
    }

    // MARK: Main menu

    enum Row {
        case agent, miniChat, settings, updates, quit
        var menu: String {
            switch self {
            case .agent, .miniChat: return "File"
            default: return "Gemini"
            }
        }
        var title: String {
            switch self {
            case .agent: return "Agent"
            case .miniChat: return "Open Mini Chat"
            case .settings: return "Settings\u{2026}"
            case .updates: return "Check for Updates\u{2026}"
            case .quit: return "Quit Gemini"
            }
        }
        /// Tells it from another row with the same title.
        var key: String? { self == .agent ? "X" : nil }
    }

    /// One row of the main menu, found without opening it. Other menus are not read: one lists the chats.
    func menuRow(_ row: Row) -> Result<AXElement, AgentFailure> {
        /// Exactly one.
        func child(of parent: AXElement, where matches: (AXElement) -> Bool?) -> Result<AXElement, AgentFailure> {
            let (code, children) = parent.readElements("AXChildren")
            if code.isUnanswered { return .failure(AgentFailure(.cannotRead)) }
            var hits: [AXElement] = []
            for child in children {
                guard let isMatch = matches(child) else { return .failure(AgentFailure(.cannotRead)) }
                if isMatch { hits.append(child) }
            }
            guard let hit = hits.first else { return .failure(AgentFailure(.controlNotFound)) }
            return hits.count == 1 ? .success(hit) : .failure(AgentFailure(.ambiguousControl))
        }
        func says(_ element: AXElement, _ attribute: String, _ text: String) -> Bool? {
            let (code, value) = element.read(attribute)
            return code.isUnanswered ? nil : value as? String == text
        }
        let (code, bar) = app.readElement("AXMenuBar")
        guard let bar else { return .failure(AgentFailure(code.isUnanswered ? .cannotRead : .controlNotFound)) }
        return child(of: bar) { says($0, "AXTitle", row.menu) }
            .flatMap { child(of: $0) { says($0, "AXRole", "AXMenu") } }
            .flatMap {
                child(of: $0) { item in
                    guard let isTitle = says(item, "AXTitle", row.title) else { return nil }
                    guard isTitle, let key = row.key else { return isTitle }
                    return says(item, "AXMenuItemCmdChar", key)
                }
            }
            .flatMap { $0.isEnabled == false ? .failure(AgentFailure(.controlDisabled)) : .success($0) }
    }

    // MARK: Hiding

    /// The user has clicked into the window that we brought up: it is theirs. Asked every few milliseconds, because only the
    /// time of the last click is known, and the pointer is taken to be where it was then.
    func isTakenOver(_ clicks: inout GeminiClicks, shown: TimeInterval?) -> Bool {
        let click =
            ProcessInfo.processInfo.systemUptime
            - CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        clicks.note(click, shown: shown) {
            guard let pointer = CGEvent(source: nil)?.location else { return false }
            return GeminiRule.landsInGemini(pointer, WindowServer.windows(), gemini: pid, ours: getpid())
        }
        return clicks.isTakenOver
    }

    /// Takes the whole app off the screen. Gemini goes on running, and macOS brings the app before it back.
    /// `isStopped`: asked before every try.
    func hide(limit: TimeInterval, isStopped: () -> Bool) -> Bool {
        let app = AXElement.application(pid, timeout: 2)
        return wait(limit, step: 20_000) {
            if isStopped() { return true }
            // Asked for in any case: a window that is not on the screen yet would come after us.
            app.set("AXHidden", kCFBooleanTrue)
            return windowsOnScreen.isEmpty && app.bool("AXHidden") == true
        }
    }

    // MARK: Waiting

    @discardableResult
    func wait(_ seconds: TimeInterval, step: useconds_t = 50_000, _ condition: () -> Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while true {
            if condition() { return true }
            if ProcessInfo.processInfo.systemUptime >= end { return false }
            usleep(step)
        }
    }
}

/// A number that any thread may read and raise.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() { lock.withLock { count += 1 } }
}

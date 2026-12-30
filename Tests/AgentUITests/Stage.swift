import AgentCore
import AppKit
import SwiftUI
import XCTest
@testable import AgentUI

/// A panel model on scripted agents and a temporary store. No vendor app, no real folder.
@MainActor
final class Stage {
    let model: PanelModel
    let sessions: [AgentSession]
    let fakes: [AgentID: FakeAgent]
    private let folder: URL
    private(set) var opened: [AgentID] = []
    private(set) var closed = 0
    private(set) var quits = 0
    private var skipped: TimeInterval = 0

    convenience init(_ scenarios: [(AgentIdentity, FakeScenario)], speed: Double = 0, dictation: (any DictationSource)? = nil) async {
        await self.init(backends: scenarios.map { FakeAgent($0.0, scenario: $0.1, speed: speed) }, dictation: dictation)
    }

    /// `prepare` gets the store's folder before anything is read. The folder does not exist yet.
    init(backends: [any AgentBackend], dictation: (any DictationSource)? = nil, prepare: (URL) throws -> Void = { _ in }) async {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AgentUITests-\(UUID().uuidString)")
        do { try prepare(folder) } catch { XCTFail("\(error)") }
        let store = LocalStore(folder: folder)
        fakes = Dictionary(uniqueKeysWithValues: backends.compactMap { $0 as? FakeAgent }.map { ($0.identity.id, $0) })
        sessions = backends.map { AgentSession(backend: $0, store: store) }
        model = PanelModel(sessions: sessions)
        model.host = PanelHost(
            closePanel: { [weak self] in self?.closed += 1 },
            openVendorApp: { [weak self] in self?.opened.append($0) },
            quit: { [weak self] in self?.quits += 1 }, dictation: dictation)
        model.now = { [weak self] in Date().addingTimeInterval(self?.skipped ?? 0) }
        model.start()
        await settle()
        model.panelDidOpen()
    }

    convenience init(_ scenario: FakeScenario, on agent: AgentIdentity = .muse, speed: Double = 0) async {
        await self.init([(agent, scenario)], speed: speed)
    }

    func end() async {
        await model.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Lets the streams run dry.
    func settle(_ seconds: Double = 0.25) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    func wait(_ what: String = "", file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) async {
        for _ in 0..<250 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("not reached: \(what)", file: file, line: line)
    }

    /// Past the moment in which clicks are ignored.
    func skipClickDelay() { skipped += 1 }

    func state(_ id: AgentID = .muse) -> AgentState { model.agents.first { $0.id == id }! }
    var card: CardModel? { model.route == .home ? model.home.cards.first : model.conversation?.cards.first }

    var buttons: [PanelButton] {
        guard let conversation = model.conversation else {
            let home = model.home
            return home.banners.flatMap(\.buttons) + home.cards.flatMap(\.buttons) + home.footer
        }
        return [conversation.back, conversation.more] + conversation.top.flatMap(\.buttons) + conversation.cards.flatMap(\.buttons)
            + conversation.bottom.flatMap(\.buttons)
            + conversation.functions.flatMap(\.rows).flatMap { [$0.button].compactMap { $0 } + $0.choices }
            + [conversation.input?.dictation, conversation.input?.send].compactMap { $0 }
    }

    func button(_ title: String) -> PanelButton? { buttons.first { $0.title == title } }

    /// By what it is, where several buttons share a title ("Dismiss", "Open Muse"). `id` is the last part of the button's id.
    func button(id: String, _ agent: AgentID? = nil) -> PanelButton? {
        buttons.first { ($0.id == id || $0.id.hasSuffix("/" + id)) && (agent == nil || $0.action.agent == agent) }
    }

    func click(id: String, _ agent: AgentID? = nil, file: StaticString = #filePath, line: UInt = #line) {
        guard let button = button(id: id, agent) else {
            return XCTFail("no button \(id) in \(buttons.map(\.id))", file: file, line: line)
        }
        XCTAssertTrue(button.isEnabled, "\(id) is disabled", file: file, line: line)
        model.press(button, gesture: UserGesture())
    }

    func click(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let button = button(title) else {
            return XCTFail("no button \(title) in \(buttons.map(\.title))", file: file, line: line)
        }
        // Two decisions under one title: the test would press the first one, whichever that is.
        XCTAssertEqual(Set(buttons.filter { $0.title == title }.map(\.action)).count, 1, "\(title) is ambiguous", file: file, line: line)
        XCTAssertTrue(button.isEnabled, "\(title) is disabled", file: file, line: line)
        model.press(button, gesture: UserGesture())
    }
}

extension BannerModel {
    /// Everything it says in the order on the screen, without what is empty.
    var said: [String] { [title, quote, text].filter { !$0.isEmpty } }
}

extension CardModel {
    var said: [String] { [kind, title, body, note, buttonNote].filter { !$0.isEmpty } }
}

/// Requests with options in the vendor's own words. None of them says no.
enum VendorChoices {
    static let long = [
        "Move all four sections into the new document and leave a link behind in the old one",
        "Leave everything where it is and only correct the two dates in the summary at the top",
    ]
    /// Name, question, labels.
    static let all: [(name: String, question: String, labels: [String])] = [
        ("1", "The draft is ready to be sent.", ["Send it"]),
        ("2", "Both drafts are ready. Which one should be sent?", ["Formal", "Short"]),
        ("3", "When should the review take place?", ["Thursday, 3 PM", "Friday, 10 AM", "Next week"]),
        ("6", "Which section should be written first?", ["Introduction", "Method", "Results", "Discussion", "Summary", "Appendix"]),
        ("8", "Which day?", ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "No fixed day"]),
        ("long", "How should the old document be handled?", long + ["Decide later"]),
        // Vendors name their buttons in the system's language. Chinese labels also test wide characters.
        ("vendor-words", "Shall I continue with the second part?", ["可以"]),
        ("vendor-words-3", "Shall I continue with the second part?", ["可以", "先等一下，我想再看一遍第一部分再决定", "继续"]),
    ]

    static func card(_ question: String, _ labels: [String], id: String = "1") -> ActionCard {
        ActionCard(
            id: id, kind: .choice, title: "", body: question,
            options: labels.enumerated().map { CardOption(id: "\($0)", label: $1, role: .choice) })
    }
}

/// The panel in a window that is never shown.
@MainActor
final class OffscreenPanel {
    let window: NSWindow
    let host: NSView
    private let dropSizeLimits: () -> Void

    init<Content: View>(_ view: Content, dark: Bool = false, highContrast: Bool = false) {
        let name: NSAppearance.Name =
            highContrast
            ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
            : (dark ? .darkAqua : .aqua)
        let hosting = NSHostingView(
            rootView: view.environment(\.drawsPanelMaterial, false).environment(\.controlActiveState, .key)
                .environment(\._colorSchemeContrast, highContrast ? .increased : .standard))
        host = hosting
        dropSizeLimits = { hosting.sizingOptions = [] }
        window = KeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: name)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = hosting
        resize()
    }

    /// Fixed height, as in the real window, which never grows beyond the limit.
    func fix(height: CGFloat) {
        dropSizeLimits()
        let box = NSView(frame: NSRect(x: 0, y: 0, width: PanelView.width, height: height))
        window.contentView = box
        window.setContentSize(NSSize(width: PanelView.width, height: height))
        box.addSubview(host)
        host.translatesAutoresizingMaskIntoConstraints = true
        host.frame = box.bounds
        host.layoutSubtreeIfNeeded()
        isFixed = true
    }
    private var isFixed = false

    func resize() {
        if isFixed { return host.layoutSubtreeIfNeeded() }
        host.layoutSubtreeIfNeeded()
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
    }

    func find<T: NSView>(_ type: T.Type) -> T? { Self.find(type, in: host) }
    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let view = view as? T { return view }
        for child in view.subviews { if let found = find(type, in: child) { return found } }
        return nil
    }

    /// Behind-window materials have nothing to sample off screen, so a flat colour of the same family stands in.
    func png(dark: Bool) -> Data? {
        resize()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let margin: CGFloat = 16
        let size = NSSize(width: host.bounds.width + 2 * margin, height: host.bounds.height + 2 * margin)
        let image = NSImage(size: size, flipped: false) { rect in
            (dark ? NSColor(white: 0.10, alpha: 1) : NSColor(red: 0.75, green: 0.78, blue: 0.80, alpha: 1)).setFill()
            rect.fill()
            let panel = rect.insetBy(dx: margin, dy: margin)
            (dark ? NSColor(white: 0.165, alpha: 1) : NSColor(white: 0.955, alpha: 1)).setFill()
            NSBezierPath(roundedRect: panel, xRadius: PanelView.cornerRadius, yRadius: PanelView.cornerRadius).fill()
            bitmap.draw(in: panel, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        guard
            let out = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        out.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return out.representation(using: .png, properties: [:])
    }
}

/// Counts as key without being on screen, so controls are drawn in their active state.
private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

/// A backend that shows exactly the readings a test gives it.
final class ScriptedBackend: AgentBackend, @unchecked Sendable {
    let identity: AgentIdentity
    let hub = Broadcast<AgentReading>(keepAll: true)
    var sendOutcome = SendOutcome.sent
    var answerOutcome = ActionOutcome.done
    var prepareOutcome = PrepareOutcome.deferred(retryAfter: 60)
    private(set) var prepareCauses: [PrepareCause] = []
    private(set) var answers: [CardAnswer] = []
    private(set) var sent: [String] = []
    private(set) var permissions: [SideEffectPermission] = []
    private(set) var performed: [FunctionRequest] = []
    /// How long a function or a send takes.
    var delay: TimeInterval = 0
    /// How long an answer takes.
    var answerDelay: TimeInterval = 0
    /// The same for one function.
    var delays: [VendorFunctionID: TimeInterval] = [:]
    var performOutcome = ActionOutcome.done
    /// What the vendor does then, just before the answer.
    var onPerform: ((FunctionRequest) -> Void)?

    init(_ identity: AgentIdentity) { self.identity = identity }

    func show(
        _ messages: [String] = [], cards: [ActionCard] = [], gate: SendGate = .open, unread: VendorUnread = .none,
        link: AgentLink = .readable, functions: [VendorFunction] = [], mine: String? = nil,
        delivery: VendorDelivery = .unknown, activity: AgentActivity = .idle, blockers: [Blocker] = []
    ) {
        hub.publish(
            AgentReading(
                agent: identity.id, capturedAt: Date(), nextReadingBy: Date().addingTimeInterval(3600), link: link,
                capabilities: .all, activity: activity, vendorUnread: unread,
                messages: MessageWindow(
                    messages.map { ObservedMessage(text: $0, author: .agent) }
                        + (mine.map { [ObservedMessage(text: $0, author: .user)] } ?? [])),
                cards: cards, sendGate: gate, blockers: blockers, functions: functions, delivery: delivery))
    }

    func readings() -> AsyncStream<AgentReading> { hub.stream() }
    func start() async {}
    func stop() async {}
    func setPace(_ pace: PollingPace) async {}
    func refresh() async {}
    func send(_ message: OutgoingMessage, permission: SideEffectPermission) async -> SendOutcome {
        sent.append(message.text)
        permissions.append(permission)
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        return sendOutcome
    }
    func expandDetails(cardID: String) async -> ActionOutcome { .notDone(AgentFailure(.controlNotFound)) }
    func answer(_ answer: CardAnswer) async -> ActionOutcome {
        answers.append(answer)
        try? await Task.sleep(nanoseconds: UInt64(answerDelay * 1_000_000_000))
        return answerOutcome
    }
    func perform(_ request: FunctionRequest) async -> ActionOutcome {
        performed.append(request)
        try? await Task.sleep(nanoseconds: UInt64((delays[request.id] ?? delay) * 1_000_000_000))
        onPerform?(request)
        return performOutcome
    }
    func prepare(_ cause: PrepareCause) async -> PrepareOutcome {
        prepareCauses.append(cause)
        return prepareOutcome
    }
}

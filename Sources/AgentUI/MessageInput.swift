import AppKit
import SwiftUI

/// The message field. An ordinary `NSTextView`, so input methods, dictation tools, paste and undo work
/// as anywhere else. SwiftUI's own field cannot tell a Return that belongs to an input method.
struct MessageInput: NSViewRepresentable {
    let text: String
    let placeholder: String
    let isEditable: Bool
    /// Take the keyboard when this grows and `wantsFocus` is true.
    let focusRequest: Int
    let wantsFocus: Bool
    let onChange: (String) -> Void
    let onSubmit: () -> Void
    let onKey: (PanelKey) -> Void
    let onFocus: () -> Void

    static let minHeight: CGFloat = 26
    static let maxHeight: CGFloat = 110

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> InputScrollView {
        let scroll = InputScrollView()
        scroll.textView.delegate = context.coordinator
        scroll.textView.onSubmit = { [weak coordinator = context.coordinator] in coordinator?.parent.onSubmit() }
        scroll.textView.onKey = { [weak coordinator = context.coordinator] in coordinator?.parent.onKey($0) }
        scroll.textView.onFocus = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocus() }
        scroll.textView.onEdit = { [weak coordinator = context.coordinator] in coordinator?.parent.onChange($0) }
        return scroll
    }

    func updateNSView(_ scroll: InputScrollView, context: Context) {
        context.coordinator.parent = self
        let view = scroll.textView
        // AppKit ends a composition while we change the view, and would report the older text as an edit.
        view.isUpdating = true
        defer { view.isUpdating = false }
        view.placeholder = placeholder
        view.setAccessibilityLabel(placeholder)
        view.setAccessibilityPlaceholderValue(placeholder)
        if view.isEditable != isEditable {
            view.isEditable = isEditable
            view.textColor = isEditable ? .labelColor : .secondaryLabelColor
        }
        view.replace(with: text)
        if wantsFocus, isEditable { view.takeFocus(request: focusRequest) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: InputScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.textView.height(forWidth: width))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MessageInput
        init(_ parent: MessageInput) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? MessageTextView, !view.isUpdating else { return }
            parent.onChange(view.string)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            (textView as? MessageTextView)?.handleCommand(selector) ?? false
        }
    }
}

final class InputScrollView: NSScrollView {
    let textView = MessageTextView.make()

    override init(frame: NSRect) {
        super.init(frame: frame)
        documentView = textView
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        verticalScrollElasticity = .none
        focusRingType = .none
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The text is exactly as wide as what can be seen of it. Autoresizing would add the width it had at the start.
    override func tile() {
        super.tile()
        let width = contentSize.width
        guard width > 0 else { return }
        if textView.frame.width != width { textView.setFrameSize(NSSize(width: width, height: textView.frame.height)) }
        let inner = max(20, width - textView.textContainerInset.width * 2)
        if let container = textView.textContainer, container.size.width != inner { container.size.width = inner }
    }
}

class MessageTextView: NSTextView {
    var onSubmit: () -> Void = {}
    var onKey: (PanelKey) -> Void = { _ in }
    var onFocus: () -> Void = {}
    var onEdit: (String) -> Void = { _ in }
    var placeholder = "" { didSet { if placeholder != oldValue { needsDisplay = true } } }

    /// An input method was composing when the current key went down. Whatever command follows from that key is not for us.
    private(set) var keyBelongsToInputMethod = false
    private var modifiers: NSEvent.ModifierFlags = []
    private var handledRequest = -1
    private var wantedRequest: Int?

    override required init(frame: NSRect, textContainer: NSTextContainer?) { super.init(frame: frame, textContainer: textContainer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    class func make() -> MessageTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = Self.init(frame: NSRect(x: 0, y: 0, width: 100, height: MessageInput.minHeight), textContainer: container)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .preferredFont(forTextStyle: .body)
        view.textColor = .labelColor
        view.textContainerInset = NSSize(width: 3, height: 5)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = []
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        // The text goes to an agent exactly as written.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        return view
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        keyBelongsToInputMethod = hasMarkedText()
        modifiers = event.modifierFlags
        interpret(event)
        keyBelongsToInputMethod = false
        modifiers = []
    }

    /// The input method acts in here, before this returns.
    func interpret(_ event: NSEvent) { super.keyDown(with: event) }

    /// Returns true if the command is done here and the text view must not act on it.
    func handleCommand(_ selector: Selector) -> Bool {
        let isComposing = keyBelongsToInputMethod || hasMarkedText()
        switch selector {
        case #selector(insertNewline(_:)):
            // The Return that ends a composition sends nothing and leaves no line break behind.
            if isComposing { return true }
            if modifiers.contains(.shift) || modifiers.contains(.option) {
                insertText("\n", replacementRange: selectedRange())
            } else {
                onSubmit()
            }
        case #selector(cancelOperation(_:)): if !isComposing { onKey(.escape) }
        case #selector(insertTab(_:)): if !isComposing { onKey(.tab(backwards: false)) }
        case #selector(insertBacktab(_:)): if !isComposing { onKey(.tab(backwards: true)) }
        case #selector(pageUp(_:)), #selector(scrollPageUp(_:)): onKey(.pageUp)
        case #selector(pageDown(_:)), #selector(scrollPageDown(_:)): onKey(.pageDown)
        default: return false
        }
        return true
    }

    // MARK: Text

    /// AppKit does not announce composed text as a change. Unreported, the next redraw would put the older
    /// draft back and so end the composition.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if !isUpdating { onEdit(self.string) }
    }

    /// Set while we change the view ourselves. Nothing is an edit of the user then.
    var isUpdating = false

    /// Text from outside: returned after a failed send, or from our own dictation.
    func replace(with text: String) {
        guard string != text else { return }
        // Already part of `text`, because every change is reported at once.
        if hasMarkedText() {
            unmarkText()
            inputContext?.discardMarkedText()
        }
        string = text
        undoManager?.removeAllActions(withTarget: self)
        if let textStorage { undoManager?.removeAllActions(withTarget: textStorage) }
        setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        scrollRangeToVisible(selectedRange())
        needsDisplay = true
    }

    /// Some dictation tools set the value through Accessibility instead of typing.
    override func setAccessibilityValue(_ value: Any?) {
        super.setAccessibilityValue(value)
        onEdit(string)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer, let font else { return MessageInput.minHeight }
        let inner = max(20, width - textContainerInset.width * 2)
        if textContainer.size.width != inner { textContainer.size = NSSize(width: inner, height: .greatestFiniteMagnitude) }
        layoutManager.ensureLayout(for: textContainer)
        let line = layoutManager.defaultLineHeight(for: font)
        let used = max(line, layoutManager.usedRect(for: textContainer).height)
        return min(MessageInput.maxHeight, max(MessageInput.minHeight, (used + textContainerInset.height * 2).rounded(.up)))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let font else { return }
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 5), y: textContainerInset.height)
        placeholder.draw(at: origin, withAttributes: [.font: font, .foregroundColor: Self.placeholderColor])
    }

    /// `Style.ink2`. The system's own is too pale to be read.
    private static let placeholderColor = NSColor(name: nil) { appearance in
        let dark = [NSAppearance.Name.darkAqua, .accessibilityHighContrastDarkAqua],
            high = [NSAppearance.Name.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
        let name =
            appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) ?? .aqua
        let colour = Style.ink2
        return NSColor(
            dark.contains(name)
                ? (high.contains(name) ? colour.darkHigh : colour.dark) : (high.contains(name) ? colour.lightHigh : colour.light))
    }

    // MARK: Focus

    func takeFocus(request: Int) {
        guard request != handledRequest else { return }
        wantedRequest = request
        applyFocus()
    }

    private func applyFocus() {
        guard let request = wantedRequest, let window else { return }
        wantedRequest = nil
        handledRequest = request
        if window.firstResponder !== self { window.makeFirstResponder(self) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyFocus()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocus() }
        return accepted
    }
}

/// Receives the keys whenever no text is being edited, and the ⌘ keys always. A menu bar app has no
/// Edit menu, so ⌘V and its relatives would do nothing without this.
struct KeyCatcher: NSViewRepresentable {
    let focusRequest: Int
    let wantsFocus: Bool
    let onWindowKey: (Bool) -> Void
    let onKey: (PanelKey, Bool) -> Bool

    func makeNSView(context: Context) -> KeyCatcherView { KeyCatcherView() }
    func updateNSView(_ view: KeyCatcherView, context: Context) {
        view.onKey = onKey
        view.onWindowKey = onWindowKey
        if wantsFocus { view.takeFocus(request: focusRequest) }
    }
}

final class KeyCatcherView: NSView {
    var onKey: (PanelKey, Bool) -> Bool = { _, _ in false }
    private var handledRequest = -1
    private var wantedRequest: Int?
    var onWindowKey: (Bool) -> Void = { _ in }
    private var observers: [NSObjectProtocol] = []

    override var acceptsFirstResponder: Bool { true }

    static func key(for event: NSEvent) -> PanelKey? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == .command, let digit = event.charactersIgnoringModifiers.flatMap({ Int($0) }), (1...9).contains(digit) {
            return .agent(digit)
        }
        guard modifiers.subtracting(.shift).isEmpty else { return nil }
        switch event.keyCode {
        case 36, 76: return .enter
        case 48: return .tab(backwards: modifiers.contains(.shift))
        case 49: return .space
        case 53: return .escape
        case 116: return .pageUp
        case 121: return .pageDown
        case 125: return .down
        case 126: return .up
        default: return nil
        }
    }

    override func keyDown(with event: NSEvent) {
        if let key = Self.key(for: event), onKey(key, event.isARepeat) { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let key = Self.key(for: event), case .agent = key { return onKey(key, event.isARepeat) }
        if let action = Self.editAction(for: event), let responder = window?.firstResponder, responder !== self,
            responder.tryToPerform(action, with: self)
        {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private static func editAction(for event: NSEvent) -> Selector? {
        guard event.type == .keyDown else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if modifiers == [.command, .shift], key == "z" { return Selector(("redo:")) }
        guard modifiers == .command else { return nil }
        switch key {
        case "x": return #selector(NSText.cut(_:))
        case "c": return #selector(NSText.copy(_:))
        case "v": return #selector(NSText.paste(_:))
        case "a": return #selector(NSText.selectAll(_:))
        case "z": return Selector(("undo:"))
        default: return nil
        }
    }

    func takeFocus(request: Int) {
        guard request != handledRequest else { return }
        wantedRequest = request
        applyFocus()
    }

    private func applyFocus() {
        guard let request = wantedRequest, let window else { return }
        wantedRequest = nil
        handledRequest = request
        window.makeFirstResponder(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        applyFocus()
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.onWindowKey(true)
                    // A fresh window gives the keys to nobody in particular.
                    guard let window = self.window, !(window.firstResponder is NSText) else { return }
                    window.makeFirstResponder(self)
                }
            })
        observers.append(
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onWindowKey(false) }
            })
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}

/// Lets the keyboard scroll the conversation that SwiftUI lays out.
struct TranscriptScroller: NSViewRepresentable {
    let connect: (@escaping (Int) -> Void) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        connect { [weak view] lines in
            guard let scroll = view?.enclosingScrollView, let document = scroll.documentView else { return }
            let clip = scroll.contentView
            let step = abs(lines) >= 10 ? clip.bounds.height - 30 : CGFloat(abs(lines)) * 30
            let limit = max(0, document.frame.height - clip.bounds.height)
            let y = clip.bounds.origin.y + (lines < 0 ? -step : step)
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(limit, max(0, y))))
            scroll.reflectScrolledClipView(clip)
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

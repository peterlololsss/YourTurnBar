import AgentCore
import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Shown by the shell in an ordinary window. Problems of the shell appear next to the setting they belong to.
public struct SettingsView: View {
    @Binding private var settings: AppSettings
    private let clearHistory: (AgentID?) -> Void
    private let shortcutProblem: String?
    private let loginProblem: String?
    private let dictationProblem: String?
    /// The version of each app that was found. nil: not looked for, so every agent counts as installed.
    private let installed: [AgentID: String]?
    /// Agents with text that was not sent.
    private let unsent: Set<AgentID>
    @State private var asksToClear = false
    @State private var clearing: AgentIdentity?

    private static let agents: [AgentIdentity] = AgentIdentity.all

    /// The problems are complete sentences, for example "This shortcut can’t be used."
    public init(
        settings: Binding<AppSettings>, installed: [AgentID: String]? = nil, unsent: Set<AgentID> = [],
        clearHistory: @escaping (AgentID?) -> Void,
        shortcutProblem: String? = nil, loginProblem: String? = nil, dictationProblem: String? = nil
    ) {
        _settings = settings
        self.installed = installed
        self.unsent = unsent
        self.clearHistory = clearHistory
        self.shortcutProblem = shortcutProblem
        self.loginProblem = loginProblem
        self.dictationProblem = dictationProblem
    }

    public var body: some View {
        Form {
            Section {
                agentTable
            } header: {
                Text("Agents")
            } footer: {
                note(
                    "Agents that are off do not appear in the panel, are not read, and send no notifications. Drag to change the order.\n"
                        + "Dot and Duet send their own notifications, so Notify is off by default.\n"
                        + "The menu bar icons of Dot, Muse, and Gemini can be hidden. Duet’s icon must stay visible.")
            }
            Section("General") {
                LabeledContent("Open panel") { ShortcutField(code: $settings.hotKeyCode, modifiers: $settings.hotKeyModifiers) }
                problem(shortcutProblem)
                Toggle("Open at login", isOn: $settings.opensAtLogin)
                problem(loginProblem)
            }
            if [AgentID.dot, .muse, .gemini].contains(where: isUsed) { preparation }
            Section("Dictation") {
                Toggle(isOn: $settings.usesOwnDictation) {
                    Text("Use YourTurnBar dictation")
                    Text(
                        "Speech is recognized on this Mac only. Requires microphone and speech recognition access. Other dictation tools work without this setting."
                    ).foregroundStyle(Style.ink2)
                }
                if settings.usesOwnDictation {
                    Picker("Language", selection: $settings.dictationLocale) {
                        ForEach(locales, id: \.self) { Text(Self.languageName($0)).tag($0) }
                    }
                }
                problem(dictationProblem)
            }
            Section {
                Picker("Keep messages for", selection: $settings.retention.days) {
                    ForEach(days, id: \.self) { Text($0 == 1 ? "1 day" : "\($0) days").tag($0) }
                }
                LabeledContent("Clear history") {
                    Menu("Clear…") {
                        ForEach(Self.agents, id: \.id) { agent in Button("Clear \(agent.name) Only") { ask(agent) } }
                        Divider()
                        Button("Clear All") { ask(nil) }
                    }
                    .fixedSize()
                }
            } header: {
                Text("History")
            } footer: {
                note("Stored only on this Mac, up to \(settings.retention.itemsPerAgent) messages per agent.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .confirmationDialog(clearing.map { "Clear history for \($0.name)?" } ?? "Clear all history?", isPresented: $asksToClear) {
            Button("Clear", role: .destructive) { clearHistory(clearing?.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Deletes only the text YourTurnBar stored on this Mac. This can’t be undone. Conversations in the agents’ apps are not changed."
            )
        }
    }

    /// Only for agents that are used.
    private var preparation: some View {
        Section {
            if isUsed(.dot) {
                Toggle(isOn: $settings.warmsUpAutomatically) {
                    Text("Prepare Dot")
                    Text(
                        "Opens Dot’s panel once after each start so that messages can be sent. Appears for up to 0.6 s, takes keyboard focus for 1–2 s, clears Dot’s unread mark."
                    ).foregroundStyle(Style.ink2)
                }
                .help(Self.warmUpText)
            }
            if isUsed(.muse) {
                Toggle(isOn: $settings.wakesMuseAutomatically) {
                    Text("Reconnect Muse")
                    Text(
                        "Restores the connection when a message is waiting. Appears for about 0.5 s (1 s if minimized), takes keyboard focus for about 0.5 s."
                    ).foregroundStyle(Style.ink2)
                }
                .help(Self.wakeText)
            }
            if isUsed(.gemini) {
                Toggle(isOn: $settings.preparesGeminiAutomatically) {
                    Text("Prepare Gemini")
                    Text("Opens the Agent page so that Gemini can be read. Appears for about 0.4 s (1 s if minimized).").foregroundStyle(
                        Style.ink2)
                }
                .help(Self.geminiText)
            }
        } header: {
            Text("Automatic preparation")
        } footer: {
            note("Starts automatically after about 20 s without input while YourTurnBar’s panel is closed.")
        }
    }

    /// One line per agent: who it is and whether its app is there, then the two switches.
    private var agentTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer()
                Text("Show").frame(width: Self.switchWidth)
                Text("Notify").frame(width: Self.switchWidth)
            }
            .font(Style.label)
            .foregroundStyle(Style.ink2)
            .accessibilityHidden(true)
            .padding(.bottom, 4)
            ForEach(listed, id: \.id) { agent in
                Divider()
                agentRow(agent)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
    }

    private func agentRow(_ agent: AgentIdentity) -> some View {
        let isThere = isInstalled(agent.id)
        return HStack(spacing: 0) {
            HStack(spacing: Style.gap) {
                Image(systemName: "line.3.horizontal").font(Style.label).foregroundStyle(Style.ink2).opacity(isThere ? 1 : 0)
                AgentMark(agent: agent, isOff: !isThere)
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name).font(.body.weight(.medium))
                    Text(appLine(agent)).font(Style.label).foregroundStyle(Style.ink2)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .modifier(Movable(id: isThere ? agent.id.rawValue : nil))
            .contextMenu {
                if isThere {
                    Button("Move Up") { move(agent.id, by: -1) }.disabled(!canMove(agent.id, by: -1))
                    Button("Move Down") { move(agent.id, by: 1) }.disabled(!canMove(agent.id, by: 1))
                }
            }
            .help(isThere ? "Drag to change the order." : "Install \(agent.vendorAppName) to use \(agent.name) here.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(agent.name), \(appLine(agent))")
            .accessibilityActions {
                if canMove(agent.id, by: -1) { Button("Move Up") { move(agent.id, by: -1) } }
                if canMove(agent.id, by: 1) { Button("Move Down") { move(agent.id, by: 1) } }
            }
            columnSwitch("Show \(agent.name)", isShown(agent.id), isEnabled: isThere)
            columnSwitch("Notify for \(agent.name)", notifies(agent.id), isEnabled: isUsed(agent.id))
        }
        .padding(.vertical, 7)
        .dropDestination(for: String.self) { ids, _ in
            guard isThere, let id = ids.first else { return false }
            return move(id, to: agent.id)
        }
    }

    /// A switch without visible words has no press action for VoiceOver, so it gets its own.
    private func columnSwitch(_ title: String, _ isOn: Binding<Bool>, isEnabled: Bool) -> some View {
        Toggle(title, isOn: isOn).labelsHidden()
            .accessibilityAction { if isEnabled { isOn.wrappedValue.toggle() } }
            .disabled(!isEnabled)
            .frame(width: Self.switchWidth)
    }

    private static let switchWidth: CGFloat = 52

    private func isInstalled(_ id: AgentID) -> Bool { installed.map { $0[id] != nil } ?? true }
    private func isUsed(_ id: AgentID) -> Bool { isInstalled(id) && !settings.hiddenAgents.contains(id.rawValue) }

    /// In the user's order, agents without an app last.
    private var listed: [AgentIdentity] {
        let all = settings.ordered(Self.agents, id: \.id)
        return all.filter { isInstalled($0.id) } + all.filter { !isInstalled($0.id) }
    }

    private func appLine(_ agent: AgentIdentity) -> String {
        let app =
            !isInstalled(agent.id)
            ? "\(agent.vendorAppName) not installed"
            : [agent.vendorAppName, installed?[agent.id] ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        // Of an agent that is off nothing else shows it.
        return !isUsed(agent.id) && unsent.contains(agent.id) ? app + " · Unsent text kept" : app
    }

    private func canMove(_ id: AgentID, by step: Int) -> Bool {
        let there = listed.filter { isInstalled($0.id) }
        return there.firstIndex { $0.id == id }.map { there.indices.contains($0 + step) } ?? false
    }

    private func move(_ id: AgentID, by step: Int) {
        guard canMove(id, by: step), let index = listed.firstIndex(where: { $0.id == id }) else { return }
        move(id.rawValue, to: listed[index + step].id)
    }

    /// Takes the place of `target`. Anything can be dropped here, so an unknown text does nothing.
    @discardableResult private func move(_ id: String, to target: AgentID) -> Bool {
        guard let order = Self.order(listed.map(\.id.rawValue), moving: id, to: target.rawValue) else { return false }
        settings.agentOrder = order
        return true
    }

    static func order(_ order: [String], moving id: String, to target: String) -> [String]? {
        guard id != target, let from = order.firstIndex(of: id), let to = order.firstIndex(of: target) else { return nil }
        var order = order
        order.insert(order.remove(at: from), at: to)
        return order
    }

    /// The times are measured.
    static let warmUpText =
        "After each start, Dot’s panel must be opened once before messages can be sent. Some messages can only be read that way. "
        + "After about 20 s without input while YourTurnBar’s panel is closed, YourTurnBar opens it briefly off screen: visible for up to 0.6 s, "
        + "keyboard focus taken for 1–2 s, up to about 7 s in total right after a start. This also clears Dot’s unread mark."

    /// The times are measured.
    static let wakeText =
        "Muse disconnects after a few minutes without activity, and messages are then not delivered. If a message is waiting, "
        + "YourTurnBar reconnects Muse after about 20 s without input while YourTurnBar’s panel is closed: Muse is shown for about 0.5 s (1 s if minimized) "
        + "and takes keyboard focus for about 0.5 s. Without a waiting message, Muse is not reconnected."

    /// The times are measured.
    static let geminiText =
        "Gemini can only be read on its Agent page. YourTurnBar switches to that page without showing Gemini when possible. "
        + "Otherwise it opens the window after about 20 s without input while YourTurnBar’s panel is closed, for about 0.4 s (1 s if minimized), and closes it again."

    private func ask(_ agent: AgentIdentity?) {
        clearing = agent
        asksToClear = true
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Style.label).foregroundStyle(Style.ink2).multilineTextAlignment(.leading).frame(
            maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func problem(_ text: String?) -> some View {
        if let text { Label(text, systemImage: "exclamationmark.triangle").font(Style.label).foregroundStyle(Style.failure) }
    }

    private func isShown(_ id: AgentID) -> Binding<Bool> {
        Binding(
            get: { isUsed(id) },
            set: { if $0 { settings.hiddenAgents.remove(id.rawValue) } else { settings.hiddenAgents.insert(id.rawValue) } })
    }

    private func notifies(_ id: AgentID) -> Binding<Bool> {
        Binding(get: { isInstalled(id) && settings.notifies(id) }, set: { settings.notifies[id.rawValue] = $0 })
    }

    /// A stored value that is not on the list stays selectable.
    private var days: [Int] { Set([1, 7, 14, 30]).union([settings.retention.days]).sorted() }
    private var locales: [String] {
        let known = AppSettings.dictationLocales
        return known.contains(settings.dictationLocale) ? known : known + [settings.dictationLocale]
    }

    private static func languageName(_ id: String) -> String {
        Wording.locale.localizedString(forIdentifier: id) ?? id
    }
}

/// Lets a row be dragged if it has an id.
private struct Movable: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id { content.draggable(id) } else { content }
    }
}

/// Click, then press the new shortcut. Esc cancels, ⌫ goes back to ⌃⌥A.
struct ShortcutField: View {
    @Binding var code: UInt32
    @Binding var modifiers: UInt32
    @State private var isRecording = false

    var body: some View {
        Button(isRecording ? "Type New Shortcut…" : Shortcut.name(code: code, modifiers: modifiers)) { isRecording.toggle() }
            .background {
                if isRecording {
                    ShortcutRecorder { result in
                        if let result { (code, modifiers) = result }
                        isRecording = false
                    }
                }
            }
            .help("Click, then type a new shortcut. Esc cancels, Delete restores ⌃⌥A.")
            .accessibilityLabel("Shortcut to open the panel")
            .accessibilityValue(isRecording ? "Recording" : Shortcut.name(code: code, modifiers: modifiers))
    }
}

enum Shortcut {
    /// nil if a shortcut has no ⌘, ⌥ or ⌃: it would take a plain letter away from every app.
    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32? {
        var result = 0
        if flags.contains(.command) { result |= cmdKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.control) { result |= controlKey }
        guard result != 0 else { return nil }
        if flags.contains(.shift) { result |= shiftKey }
        return UInt32(result)
    }

    static func name(code: UInt32, modifiers: UInt32) -> String {
        let flags = Int(modifiers)
        return (flags & controlKey != 0 ? "⌃" : "") + (flags & optionKey != 0 ? "⌥" : "")
            + (flags & shiftKey != 0 ? "⇧" : "") + (flags & cmdKey != 0 ? "⌘" : "") + key(code)
    }

    private static let special: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "esc",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]

    private static func key(_ code: UInt32) -> String {
        if let name = special[Int(code)] { return name }
        // The letter depends on the keyboard layout, the stored code does not.
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return "Key \(code)" }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { bytes in
            UCKeyTranslate(
                bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &characters)
        }
        guard status == noErr, length > 0 else { return "Key \(code)" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let done: ((UInt32, UInt32)?) -> Void

    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        view.done = done
        return view
    }
    func updateNSView(_ view: RecorderView, context: Context) { view.done = done }

    final class RecorderView: NSView {
        var done: ((UInt32, UInt32)?) -> Void = { _ in }
        override var acceptsFirstResponder: Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
        override func resignFirstResponder() -> Bool {
            DispatchQueue.main.async { [done] in done(nil) }
            return super.resignFirstResponder()
        }
        override func keyDown(with event: NSEvent) { take(event) }
        // ⌘ combinations arrive here first.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.type == .keyDown, window?.firstResponder === self else { return false }
            take(event)
            return true
        }
        private func take(_ event: NSEvent) {
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            switch (Int(event.keyCode), flags.isEmpty) {
            case (kVK_Escape, true): done(nil)
            case (kVK_Delete, true): done((AppSettings().hotKeyCode, AppSettings().hotKeyModifiers))
            default:
                guard let modifiers = Shortcut.carbonModifiers(flags) else { return NSSound.beep() }
                done((UInt32(event.keyCode), modifiers))
            }
        }
    }
}

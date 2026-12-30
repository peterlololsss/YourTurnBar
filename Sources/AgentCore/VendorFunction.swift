import Foundation

/// Every other function of a vendor's menu bar item, plus the few steps of our own that touch the vendor.
public struct VendorFunctionID: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    private init(_ value: String) { rawValue = value }

    // Shared
    public static let openVendor = VendorFunctionID("open")
    public static let startCall = VendorFunctionID("call.start")
    public static let endCall = VendorFunctionID("call.end")
    public static let startVendorDictation = VendorFunctionID("dictation.start")
    public static let stopVendorDictation = VendorFunctionID("dictation.stop")
    /// Close the dialog that covers the vendor's input.
    public static let closeVendorDialog = VendorFunctionID("dialog.close")

    // Dot
    public static let toggleMute = VendorFunctionID("call.mute")
    public static let toggleCallTranscript = VendorFunctionID("call.transcript")
    public static let attachFile = VendorFunctionID("attach")
    /// Choice: "compact" or "expanded".
    public static let appearance = VendorFunctionID("appearance")
    public static let shortcutSettings = VendorFunctionID("shortcut.settings")
    public static let toggleLiveTranscription = VendorFunctionID("dictation.live")
    public static let dismissShortcutTip = VendorFunctionID("tip.dismiss")
    public static let removeVendorIcon = VendorFunctionID("icon.remove")
    public static let restoreVendorIcon = VendorFunctionID("icon.restore")

    // Muse
    public static let toggleSpeaker = VendorFunctionID("call.speaker")
    public static let toggleCaptions = VendorFunctionID("call.captions")
    public static let quickChat = VendorFunctionID("quickchat")
    public static let checkForUpdates = VendorFunctionID("updates")
    public static let quitVendor = VendorFunctionID("quit")

    // Gemini
    public static let vendorSettings = VendorFunctionID("settings")

    /// Duet: a row of the native menu, by position. Use with `VendorFunction.token`.
    public static func menuRow(_ path: [Int]) -> VendorFunctionID {
        VendorFunctionID("menu." + path.map(String.init).joined(separator: "."))
    }
}

public enum FunctionGroup: String, CaseIterable, Hashable, Sendable {
    case call, dictation, conversation, settings, app
}

public enum FunctionAvailability: Hashable, Sendable {
    case available
    /// Works, but the last step is the user's inside the vendor app.
    case userFinishes
    case unavailable(CapabilityGap)
}

/// What the user sees outside our panel when the function runs. Shown before the click.
public struct SideEffect: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case none
        /// A vendor window shows for a moment and goes away.
        case flash
        /// A vendor window opens and stays, because that is the function.
        case opensWindow
        case quitsVendor
    }
    public var kind: Kind
    public var visibleSeconds: TimeInterval?
    public var keyboardFocusSeconds: TimeInterval?
    public init(_ kind: Kind, visibleSeconds: TimeInterval? = nil, keyboardFocusSeconds: TimeInterval? = nil) {
        self.kind = kind
        self.visibleSeconds = visibleSeconds
        self.keyboardFocusSeconds = keyboardFocusSeconds
    }
    public static let none = SideEffect(.none)
    public static let opensWindow = SideEffect(.opensWindow)
}

public enum FunctionControl: Hashable, Sendable {
    case button
    case toggle(isOn: Bool?)
    case choice(current: String?, values: [String])
    /// A line without an action, for example a status row of Duet's menu.
    case label
}

public struct VendorFunction: Hashable, Sendable, Identifiable {
    public var id: VendorFunctionID
    /// Our own words, except for mirrored menu rows, which keep the vendor's title.
    public var title: String
    public var group: FunctionGroup
    public var control: FunctionControl
    public var availability: FunctionAvailability
    public var sideEffect: SideEffect
    /// Destructive or far-reaching (quit, stop sharing, remove icon).
    public var needsSecondClick: Bool
    /// False until the function was tried in the real app. The UI then says that its effect is unknown.
    public var isVerified: Bool
    /// What the backend compares before it acts, for example a digest of the menu that was shown.
    public var token: String?

    public init(
        id: VendorFunctionID, title: String, group: FunctionGroup, control: FunctionControl = .button,
        availability: FunctionAvailability = .available, sideEffect: SideEffect = .none,
        needsSecondClick: Bool = false, isVerified: Bool, token: String? = nil
    ) {
        self.id = id
        self.title = title
        self.group = group
        self.control = control
        self.availability = availability
        self.sideEffect = sideEffect
        self.needsSecondClick = needsSecondClick
        self.isVerified = isVerified
        self.token = token
    }
}

public struct FunctionRequest: Hashable, Sendable {
    public var id: VendorFunctionID
    /// For `.choice` and `.toggle`: the wanted value ("true" / "false" for a toggle).
    public var value: String?
    public var gesture: UserGesture
    public var confirmedTwice: Bool
    public var token: String?

    public init(_ function: VendorFunction, value: String? = nil, gesture: UserGesture, confirmedTwice: Bool = false) {
        id = function.id
        self.value = value
        self.gesture = gesture
        self.confirmedTwice = confirmedTwice
        token = function.token
    }
}

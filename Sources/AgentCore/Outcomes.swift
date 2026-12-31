import Foundation

public struct AgentFailure: Error, Hashable, Sendable {
    public enum Code: String, Hashable, Sendable {
        case notRunning, noPermission, cannotRead, notSupported, userMustFinish
        case needsWarmUp, vendorWindowOnScreen, dialogOpen, foreignDraft, audioInUse
        case stagedDraftUnverified
        case controlNotFound, controlDisabled, ambiguousControl, textRejected
        case cardGone, cardChanged, cardAnswered, detailsHidden, needsSecondClick, gestureExpired
        /// The app in front cannot be brought back afterwards, so nothing was shown. Or it was tried, and the
        /// vendor's app still has the keyboard. Then the vendor may have woken all the same.
        case cannotGiveBack
        /// The user is using keyboard or mouse. What they type must not land in the vendor's app.
        case userIsActive
        case timedOut, vendorError, busy, storage
    }
    public var code: Code
    /// For diagnosis, for example "ax -25204". Never message text, names, paths or account data.
    public var detail: String?
    public init(_ code: Code, detail: String? = nil) {
        self.code = code
        self.detail = detail
    }
}

public struct OutgoingMessage: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var text: String
    /// Binds an explicit queued Duet send to the reply the user reviewed.
    public var queuedSendToken: UUID?
    public init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text
    }
}

/// What the user has allowed for this one action.
public enum SideEffectPermission: Hashable, Sendable {
    /// Nothing visible, no keyboard focus. If that is impossible the backend answers `.notSent`.
    case invisibleOnly
    /// The user was told about the flash and asked for it now.
    case briefFlash(UserGesture)
    /// Nothing visible. The user knows that the vendor is asleep, so that it may hang until it wakes up.
    case evenIfAsleep
}

public enum SendOutcome: Hashable, Sendable {
    /// The vendor's input accepted the text and emptied itself. It left our side. Whether it was
    /// delivered is another question: see `VendorDelivery`.
    case sent
    /// It certainly did not go out. The text returns to the input field.
    case notSent(AgentFailure)
    /// Nobody can tell. Never sent again by itself.
    case uncertain(AgentFailure)
}

public enum ActionOutcome: Hashable, Sendable {
    case done
    case notDone(AgentFailure)
    case uncertain(AgentFailure)
}

public enum PrepareCause: Hashable, Sendable {
    /// Started by the app. The backend must wait for an idle keyboard and mouse, or answer `.deferred`.
    case automatic
    case user(UserGesture)
}

public enum PrepareOutcome: Hashable, Sendable {
    case ready(PrepareReport)
    case notNeeded
    /// Not a good moment (user is typing, a vendor window is open, the microphone is in use).
    case deferred(retryAfter: TimeInterval)
    /// The same, for a reason that can last and that the user can end.
    case waiting(PrepareWait, retryAfter: TimeInterval)
    case failed(AgentFailure)
}

public enum PrepareWait: Hashable, Sendable {
    /// Taking the front would slide the whole screen to another Space.
    case fullScreen
    /// The agent's window is open on a desktop that is not shown. The same would happen.
    case otherDesktop
    /// The app in front could not be brought back to the front afterwards.
    case frontApp
    /// Another page would be left, and nobody can tell whether the user has written something there.
    case unknownDraft
}

public struct PrepareReport: Hashable, Sendable {
    public var visibleSeconds: TimeInterval
    public var keyboardFocusSeconds: TimeInterval
    public init(visibleSeconds: TimeInterval, keyboardFocusSeconds: TimeInterval) {
        self.visibleSeconds = visibleSeconds
        self.keyboardFocusSeconds = keyboardFocusSeconds
    }
}

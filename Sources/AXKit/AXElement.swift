import ApplicationServices
import Foundation

/// Result code of an Accessibility call.
///
/// Presses and writes on the vendors' elements often return an error although they worked
/// (measured: -25200 on the Dot's Send and status item, -25204 on Muse's status item). So a code
/// other than success is not proof of failure. Check the effect. If the effect cannot be seen
/// either, the action is uncertain and must not be repeated.
public struct AXCode: Hashable, Sendable {
    public let rawValue: Int32
    public init(rawValue: Int32) { self.rawValue = rawValue }
    init(_ error: AXError) { rawValue = error.rawValue }

    public static let success = AXCode(rawValue: 0)
    public var isSuccess: Bool { rawValue == 0 }

    /// The call never reached the control: dead element, unsupported action or attribute,
    /// illegal argument, Accessibility switched off. Only then is it certain that nothing happened.
    public var meansNothingHappened: Bool { [-25201, -25202, -25205, -25206, -25211].contains(rawValue) }
    /// The press certainly did not go out. Stricter than `meansNothingHappened`: a control that is
    /// taken away by its own press answers -25202 as well, although the press worked.
    public var wasNeverPressed: Bool { meansNothingHappened && rawValue != -25202 }
    /// A read that left the question open: no answer in time, or the element died. Any other code is
    /// an answer, for example "has no such attribute".
    public var isUnanswered: Bool { isTimeout || rawValue == -25202 }
    /// No answer in time.
    public var isTimeout: Bool { rawValue == -25204 }
    /// Safe for logs.
    public var text: String { "ax \(rawValue)" }
}

/// An Accessibility element of another process. Every call can block up to `timeout`, so use it
/// only on a driver's own queue, never on the main thread.
public struct AXElement: Equatable, @unchecked Sendable {
    public let raw: AXUIElement
    /// Seconds per call. Children and parents inherit it.
    public let timeout: Float

    public init(raw: AXUIElement, timeout: Float) {
        self.raw = raw
        self.timeout = timeout
        AXUIElementSetMessagingTimeout(raw, timeout)
    }

    public static func application(_ pid: pid_t, timeout: Float = 1) -> AXElement {
        AXElement(raw: AXUIElementCreateApplication(pid), timeout: timeout)
    }

    public static var isTrusted: Bool { AXIsProcessTrusted() }

    public static func == (a: AXElement, b: AXElement) -> Bool { CFEqual(a.raw, b.raw) }

    // MARK: Read

    public func read(_ attribute: String) -> (code: AXCode, value: AnyObject?) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(raw, attribute as CFString, &value)
        return (AXCode(error), error == .success ? value : nil)
    }

    public func string(_ attribute: String) -> String? { read(attribute).value as? String }
    public func bool(_ attribute: String) -> Bool? { read(attribute).value as? Bool }

    public func element(_ attribute: String) -> AXElement? {
        readElement(attribute).element
    }

    /// Empty also if the element did not answer. Use `readElements` where that makes a difference.
    public func elements(_ attribute: String) -> [AXElement] { readElements(attribute).elements }
    public func readElements(_ attribute: String) -> (code: AXCode, elements: [AXElement]) {
        let (code, value) = read(attribute)
        return (code, (value as? [AXUIElement] ?? []).map { AXElement(raw: $0, timeout: timeout) })
    }
    public func readElement(_ attribute: String) -> (code: AXCode, element: AXElement?) {
        let (code, value) = read(attribute)
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return (code, nil) }
        return (code, AXElement(raw: value as! AXUIElement, timeout: timeout))
    }

    public var role: String? { string(kAXRoleAttribute) }
    public var subrole: String? { string(kAXSubroleAttribute) }
    public var identifier: String? { string(kAXIdentifierAttribute) }
    /// Description, or the title if there is no description.
    public var label: String {
        if let text = string(kAXDescriptionAttribute), !text.isEmpty { return text }
        return string(kAXTitleAttribute) ?? ""
    }
    public var text: String? { string(kAXValueAttribute) }
    public var isEnabled: Bool? { bool(kAXEnabledAttribute) }
    public var children: [AXElement] { elements(kAXChildrenAttribute) }
    public var parent: AXElement? { element(kAXParentAttribute) }
    public var window: AXElement? { element(kAXWindowAttribute) }
    public var windows: [AXElement] { elements(kAXWindowsAttribute) }
    /// On an application element: true while that process holds the keyboard. Unlike the front app
    /// it also reports panels of background apps (the Dot's panel).
    public var holdsKeyboard: Bool? { bool(kAXFrontmostAttribute) }

    public var position: CGPoint? { readPosition().position }
    public func readPosition() -> (code: AXCode, position: CGPoint?) {
        let (code, value) = read(kAXPositionAttribute)
        var point = CGPoint.zero
        guard let value, CFGetTypeID(value) == AXValueGetTypeID(),
            AXValueGetValue(value as! AXValue, .cgPoint, &point)
        else { return (code, nil) }
        return (code, point)
    }
    public var size: CGSize? {
        var size = CGSize.zero
        guard let value = axValue(kAXSizeAttribute), AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }
    private func axValue(_ attribute: String) -> AXValue? {
        guard let value = read(attribute).value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    public var actions: [String] {
        var names: CFArray?
        AXUIElementCopyActionNames(raw, &names)
        return names as? [String] ?? []
    }

    /// False also if the element did not answer. Use `readSettable` where that makes a difference.
    public func isSettable(_ attribute: String) -> Bool { readSettable(attribute).isSettable }
    public func readSettable(_ attribute: String) -> (code: AXCode, isSettable: Bool) {
        var settable: DarwinBoolean = false
        let error = AXUIElementIsAttributeSettable(raw, attribute as CFString, &settable)
        return (AXCode(error), error == .success && settable.boolValue)
    }

    public var processID: pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(raw, &pid)
        return pid
    }

    // MARK: Write

    @discardableResult
    public func set(_ attribute: String, _ value: CFTypeRef) -> AXCode {
        AXCode(AXUIElementSetAttributeValue(raw, attribute as CFString, value))
    }
    @discardableResult
    public func setText(_ text: String) -> AXCode { set(kAXValueAttribute, text as CFString) }
    @discardableResult
    public func setFocused() -> AXCode { set(kAXFocusedAttribute, kCFBooleanTrue) }
    @discardableResult
    public func setPosition(_ point: CGPoint) -> AXCode {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return AXCode(rawValue: -25201) }
        return set(kAXPositionAttribute, value)
    }

    /// Brings a window to the top of its app's windows.
    @discardableResult public func raise() -> AXCode { AXCode(AXUIElementPerformAction(raw, kAXRaiseAction as CFString)) }
    /// One press. See `AXCode` for what the result does and does not say.
    /// False if the element does not offer it now. Its answer proves nothing.
    public func cancel() -> Bool {
        guard actions.contains(kAXCancelAction) else { return false }
        AXUIElementPerformAction(raw, kAXCancelAction as CFString)
        return true
    }
    public func press() -> AXCode { AXCode(AXUIElementPerformAction(raw, kAXPressAction as CFString)) }
}

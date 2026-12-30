import ApplicationServices
import Foundation

/// Private functions of macOS, looked up at run time. If Apple removes one, the app still starts and
/// the drivers report "cannot read".
enum PrivateAPI {
    typealias CreateElement = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    typealias CreateToken = @convention(c) (AXUIElement) -> Unmanaged<CFData>?
    typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t

    typealias MainConnection = @convention(c) () -> Int32
    typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias CopyWindowSpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private static func find<T>(_ name: String, _ type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }
    static let createElement = find("_AXUIElementCreateWithRemoteToken", CreateElement.self)
    static let createToken = find("_AXUIElementRemoteTokenCreate", CreateToken.self)
    static let getWindow = find("_AXUIElementGetWindow", GetWindow.self)
    static let responsiblePID = find("responsibility_get_pid_responsible_for_pid", ResponsiblePID.self)
    /// Only used by `Spaces`, which has another way without them.
    static let mainConnection = find("CGSMainConnectionID", MainConnection.self) ?? find("SLSMainConnectionID", MainConnection.self)
    static let copyDisplaySpaces =
        find("CGSCopyManagedDisplaySpaces", CopyDisplaySpaces.self)
        ?? find("SLSCopyManagedDisplaySpaces", CopyDisplaySpaces.self)
    static let copyWindowSpaces =
        find("CGSCopySpacesForWindows", CopyWindowSpaces.self)
        ?? find("SLSCopySpacesForWindows", CopyWindowSpaces.self)
}

public enum PrivateAPIStatus {
    /// Names of missing private functions. Empty = everything the drivers need is there.
    public static var missing: [String] {
        [
            ("_AXUIElementCreateWithRemoteToken", PrivateAPI.createElement == nil),
            ("_AXUIElementRemoteTokenCreate", PrivateAPI.createToken == nil),
            ("_AXUIElementGetWindow", PrivateAPI.getWindow == nil),
            ("responsibility_get_pid_responsible_for_pid", PrivateAPI.responsiblePID == nil),
        ]
        .filter(\.1).map(\.0)
    }
}

/// The 20 bytes that name an element in another process, also while its window is closed:
/// Int32 process, Int32 presenter, Int32 'coco', UInt64 element id.
/// Dot: process = helper, presenter = 0. Muse page: process = web content process, presenter = Muse.
/// Muse wake-up: both = Muse.
public struct RemoteToken: Hashable, Sendable {
    public var process: pid_t
    public var presenter: pid_t
    public var element: UInt64
    private static let mark: Int32 = 0x636f_636f

    public init(process: pid_t, presenter: pid_t, element: UInt64) {
        self.process = process
        self.presenter = presenter
        self.element = element
    }

    public init?(data: Data) {
        guard data.count == 20 else { return nil }
        let bytes = Data(data)
        let mark = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: Int32.self) }
        guard mark == Self.mark else { return nil }
        process = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: Int32.self) }
        presenter = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int32.self) }
        element = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt64.self) }
    }

    public var data: Data {
        var data = Data(count: 20)
        data.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: process, toByteOffset: 0, as: Int32.self)
            bytes.storeBytes(of: presenter, toByteOffset: 4, as: Int32.self)
            bytes.storeBytes(of: Self.mark, toByteOffset: 8, as: Int32.self)
            bytes.storeBytes(of: element, toByteOffset: 12, as: UInt64.self)
        }
        return data
    }

    /// Does not check whether the element exists. Read its role to find out.
    public func makeElement(timeout: Float) -> AXElement? {
        PrivateAPI.createElement?(data as CFData).map { AXElement(raw: $0.takeRetainedValue(), timeout: timeout) }
    }
}

extension AXElement {
    /// Stable while the vendor keeps the element. A good basis for `ActionCard.id`.
    public var token: RemoteToken? {
        PrivateAPI.createToken?(raw).flatMap { RemoteToken(data: $0.takeRetainedValue() as Data) }
    }
    /// Window server number of the element's window, also while the window is closed.
    /// nil also if the element did not answer. Use `readWindowNumber` where that makes a difference.
    public var windowNumber: CGWindowID? { readWindowNumber().number }
    public func readWindowNumber() -> (code: AXCode, number: CGWindowID?) {
        var number: CGWindowID = 0
        guard let get = PrivateAPI.getWindow else { return (AXCode(rawValue: -25208), nil) }
        let error = get(raw, &number)
        return (AXCode(error), error == .success && number != 0 ? number : nil)
    }
}

/// Finds elements by trying ids one after the other.
public enum TokenScan {
    public enum End: Hashable, Sendable {
        case finished
        /// `visit` returned false.
        case stopped
        /// Out of time or cancelled. The result is incomplete: it proves nothing about what is missing.
        case interrupted(nextID: UInt64)
        case unavailable
    }

    public struct Hit {
        public let id: UInt64
        public let element: AXElement
        public let role: String
    }

    /// Calls `visit` for every id that answers. Measured: about 0.3 to 0.5 s for 8000 ids, sometimes
    /// 6.6 s, once 83 s. So always pass a real `limit`, and never call it on the main thread.
    /// `onTimeout` gets every id that did not answer in time. It may exist, so `.finished` after a
    /// timeout still proves nothing about what is missing.
    @discardableResult
    public static func run(
        process: pid_t, presenter: pid_t, ids: Range<UInt64>, elementTimeout: Float,
        limit: TimeInterval, isCancelled: () -> Bool = { false },
        onTimeout: (UInt64) -> Void = { _ in },
        visit: (Hit) -> Bool
    ) -> End {
        guard PrivateAPI.createElement != nil else { return .unavailable }
        let end = ProcessInfo.processInfo.systemUptime + limit
        var token = RemoteToken(process: process, presenter: presenter, element: 0)
        for id in ids {
            if ProcessInfo.processInfo.systemUptime >= end || isCancelled() { return .interrupted(nextID: id) }
            token.element = id
            guard let element = token.makeElement(timeout: elementTimeout) else { continue }
            let answer = element.read(kAXRoleAttribute)
            guard let role = answer.value as? String else {
                if answer.code.isTimeout { onTimeout(id) }
                continue
            }
            if !visit(Hit(id: id, element: element, role: role)) { return .stopped }
        }
        return .finished
    }
}

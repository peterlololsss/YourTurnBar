import AppKit
import Carbon.HIToolbox

/// One global shortcut. Needs no permission.
@MainActor
final class HotKey {
    var onPress: () -> Void = {}
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Replaces the earlier shortcut. False if macOS refuses the new one.
    func register(code: UInt32, modifiers: UInt32) -> Bool {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, _, context in
                    guard let context else { return OSStatus(eventNotHandledErr) }
                    let owner = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
                    MainActor.assumeIsolated { owner.onPress() }
                    return noErr
                }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { return false }
        }
        let id = EventHotKeyID(signature: OSType(0x41424152), id: 1)  // "ABAR"
        return RegisterEventHotKey(code, modifiers, id, GetApplicationEventTarget(), 0, &hotKey) == noErr && hotKey != nil
    }
}

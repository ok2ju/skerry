import AppKit
import Carbon.HIToolbox
import SkerryCore

/// Two system-wide key combinations: Control-Option-Command-Return allows, Control-Option-Command-Escape denies.
/// `RegisterEventHotKey` hands a registered combination to this app whatever app has keyboard focus, so the panel
/// never has to take focus. The combinations are registered only while a card can be answered, which leaves them
/// to other apps the rest of the time. Return and Escape are far apart and do not depend on the keyboard layout.
@MainActor
final class Hotkeys {
    static let allowLabel = "⌃⌥⌘↩"
    static let denyLabel = "⌃⌥⌘⎋"

    var onPress: ((Decision.Kind) -> Void)?
    /// Called once, with the reason, when the combinations cannot be registered.
    var onFailure: ((String) -> Void)?

    private var registered: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var unavailable = false
    private static let allowID: UInt32 = 1
    private static let denyID: UInt32 = 2

    /// Registers or releases both combinations. Returns whether they are registered afterwards.
    func setActive(_ active: Bool) -> Bool {
        guard active, !unavailable else {
            release()
            return false
        }
        if !registered.isEmpty { return true }
        var status = installHandler()
        for (id, key) in [(Self.allowID, kVK_Return), (Self.denyID, kVK_Escape)] where status == noErr {
            var reference: EventHotKeyRef?
            status = RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey | cmdKey),
                                         EventHotKeyID(signature: 0x534B_5259 /* SKRY */, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
            if let reference, status == noErr { registered.append(reference) }
        }
        guard status == noErr else {
            // One without the other would be a control that half works. Not tried again until the next launch.
            release()
            unavailable = true
            onFailure?("macOS refused to register the key combinations (status \(status)). Restart Skerry to try again.")
            return false
        }
        return true
    }

    private func release() {
        registered.forEach { UnregisterEventHotKey($0) }
        registered = []
    }

    /// One handler for the app's lifetime. It only reads which combination was pressed and passes that on.
    private func installHandler() -> OSStatus {
        guard handler == nil else { return noErr }
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var pressed = EventHotKeyID()
            guard let context,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &pressed) == noErr,
                  pressed.id == Hotkeys.allowID || pressed.id == Hotkeys.denyID else { return OSStatus(eventNotHandledErr) }
            let hotkeys = Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue()
            let decision: Decision.Kind = pressed.id == Hotkeys.allowID ? .allow : .deny
            // Carbon delivers hot keys on the main thread, through the app's event loop.
            MainActor.assumeIsolated { hotkeys.onPress?(decision) }
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}

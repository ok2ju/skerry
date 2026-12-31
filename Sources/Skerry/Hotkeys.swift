import AppKit
import Carbon.HIToolbox
import SkerryCore

/// Six system-wide key combinations: Control-Option-Command-Return allows, Control-Option-Command-Escape denies,
/// and Control-Option-Command-1 to 4 choose an option of a question.
/// `RegisterEventHotKey` hands a registered combination to this app whatever app has keyboard focus, so the panel
/// never has to take focus. The combinations are registered only while a card can be answered, which leaves them
/// to other apps the rest of the time. Return and Escape are far apart and do not depend on the keyboard layout;
/// the number keys are named by their place on the keyboard.
@MainActor
final class Hotkeys {
    static let allowLabel = "⌃⌥⌘↩"
    static let denyLabel = "⌃⌥⌘⎋"
    /// The combination that chooses option `index` (from zero), or nil for an option that has none.
    static func optionLabel(_ index: Int) -> String? {
        keys.contains { $0.key == .option(index) } ? "⌃⌥⌘\(index + 1)" : nil
    }

    var onPress: ((ShortcutKey) -> Void)?
    /// Called once, with the reason, when the combinations cannot be registered.
    var onFailure: ((String) -> Void)?

    private var registered: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var unavailable = false
    private static let signature: OSType = 0x534B_5259   // SKRY
    /// A hot key's id is its place in this list, counted from one.
    private static let keys: [(code: Int, key: ShortcutKey)] = [
        (kVK_Return, .allow), (kVK_Escape, .deny),
        (kVK_ANSI_1, .option(0)), (kVK_ANSI_2, .option(1)), (kVK_ANSI_3, .option(2)), (kVK_ANSI_4, .option(3)),
    ]

    /// Registers or releases all combinations. Returns whether they are registered afterwards.
    func setActive(_ active: Bool) -> Bool {
        guard active, !unavailable else {
            release()
            return false
        }
        if !registered.isEmpty { return true }
        var status = installHandler()
        for (index, entry) in Self.keys.enumerated() where status == noErr {
            var reference: EventHotKeyRef?
            status = RegisterEventHotKey(UInt32(entry.code), UInt32(controlKey | optionKey | cmdKey),
                                         EventHotKeyID(signature: Self.signature, id: UInt32(index + 1)),
                                         GetApplicationEventTarget(), 0, &reference)
            if let reference, status == noErr { registered.append(reference) }
        }
        guard status == noErr else {
            // Some without the others would be a control that half works. Not tried again until the next launch.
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
                                    MemoryLayout<EventHotKeyID>.size, nil, &pressed) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            let hotkeys = Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue()
            let index = Int(pressed.id) - 1
            // Carbon delivers hot keys on the main thread, through the app's event loop.
            return MainActor.assumeIsolated {
                guard pressed.signature == Hotkeys.signature, Hotkeys.keys.indices.contains(index) else {
                    return OSStatus(eventNotHandledErr)
                }
                hotkeys.onPress?(Hotkeys.keys[index].key)
                return noErr
            }
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}

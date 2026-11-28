import AppKit
import Carbon

/// Global hotkey (`⌃⌥⇧⌘P` by default) via Carbon `RegisterEventHotKey` —
/// works while the app sits in the background and needs no accessibility
/// permission. Re-registering is immediate; settings persist in `Preferences`.
final class HotKeyManager {
    typealias Shortcut = PinboardKit.Shortcut

    static let shared = HotKeyManager()
    static let defaultShortcut = Shortcut.defaultShortcut

    private struct Binding {
        let shortcut: Shortcut
        let ref: EventHotKeyRef
    }

    var onTrigger: (() -> Void)?
    private var binding: Binding?
    var current: Shortcut? { binding?.shortcut }
    private var handlerRef: EventHandlerRef?
    private static let hotKeyID = EventHotKeyID(signature: OSType(0x50424B48 /* 'PBKH' */), id: 1)

    private init() {
        onTrigger = { URLCommandRouter.perform(.paste, manager: .shared) }
    }

    /// Re-reads `Preferences` and (re)registers. Call at launch and whenever
    /// the hotkey settings change.
    @discardableResult
    func applyFromPreferences() -> Bool {
        guard let shortcut = Preferences.shared.hotkeyShortcut else {
            if current != nil { unregister() }
            return true
        }
        guard shortcut != current else { return true }
        return register(shortcut)
    }

    /// Registers a global shortcut. Returns false when the system refuses it
    /// (already taken by another app or system-reserved) — callers must show
    /// that as a failure, not a success.
    @discardableResult
    func register(_ shortcut: Shortcut) -> Bool {
        guard shortcut != current else { return true }
        installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.carbonModifiers,
            HotKeyManager.hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return false }
        unregister()
        binding = Binding(shortcut: shortcut, ref: ref)
        return true
    }

    func unregister() {
        if let binding {
            UnregisterEventHotKey(binding.ref)
            self.binding = nil
        }
    }

    static func keyName(for keyCode: UInt32) -> String? {
        Shortcut.keyName(for: keyCode)
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, _ -> OSStatus in
                var hotKeyID = EventHotKeyID()
                GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if hotKeyID.signature == HotKeyManager.hotKeyID.signature,
                   hotKeyID.id == HotKeyManager.hotKeyID.id {
                    DispatchQueue.main.async { HotKeyManager.shared.onTrigger?() }
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &handlerRef
        )
    }
}

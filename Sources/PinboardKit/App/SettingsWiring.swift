import AppKit

/// Composition-root wiring connecting `Settings/` to live `App/` and `Windows/`
/// services without introducing reverse edges from `Settings/`.
extension SettingsActions {
    static var live: SettingsActions {
        SettingsActions(
            registerShortcut: { HotKeyManager.shared.register($0) },
            suspendHotKey: { HotKeyManager.shared.unregister() },
            resumeHotKey: { _ = HotKeyManager.shared.applyFromPreferences() },
            hasBackgroundGestureAccess: { PinWindowManager.shared.hasBackgroundGestureAccess },
            requestBackgroundGestureAccess: { PinWindowManager.shared.requestBackgroundGestureAccess() }
        )
    }
}

extension SettingsView {
    init(preferences: Preferences) {
        self.init(preferences: preferences, actions: .live)
    }
}

extension SettingsWindowController {
    convenience init() {
        self.init(preferences: .shared, actions: .live)
    }
}

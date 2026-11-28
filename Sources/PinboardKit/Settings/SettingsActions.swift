import Foundation

/// Injected system callbacks for `SettingsView` and `SettingsWindowController`
/// so the `Settings/` domain depends only on `Core/` and `UI/`.
struct SettingsActions {
    var registerShortcut: (Shortcut) -> Bool
    var suspendHotKey: () -> Void
    var resumeHotKey: () -> Void
    var hasBackgroundGestureAccess: () -> Bool
    var requestBackgroundGestureAccess: () -> Bool

    static let noop = SettingsActions(
        registerShortcut: { _ in true },
        suspendHotKey: {},
        resumeHotKey: {},
        hasBackgroundGestureAccess: { true },
        requestBackgroundGestureAccess: { false }
    )
}

import AppKit
import SwiftUI

final class SettingsWindowController {
    private let preferences: Preferences
    private let actions: SettingsActions
    private(set) var window: NSWindow?

    init(preferences: Preferences = .shared, actions: SettingsActions) {
        self.preferences = preferences
        self.actions = actions
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(preferences: preferences, actions: actions))
            let window = NSWindow(contentViewController: hosting)
            window.title = "Pinboard Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("PinboardSettingsWindow")
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
    }
}

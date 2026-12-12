import AppKit

public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let manager: PinWindowManager
    private var menuBarController: MenuBarController?
    private lazy var settingsWindowController = SettingsWindowController()
    var onTerminateSaveFailure: (([(controller: PinWindowController, error: Error)]) -> PinWindowManager.SaveFailureResolution)?

    private var lastRetention: (mode: Preferences.HistoryRetention, days: Double)
    private var wakeObserver: NSObjectProtocol?

    public override convenience init() {
        self.init(manager: .shared)
    }

    init(manager: PinWindowManager) {
        self.manager = manager
        lastRetention = (
            mode: Preferences.shared.historyRetention,
            days: Preferences.shared.historyCustomDays
        )
        super.init()
    }

    deinit {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppMenu.install()
        manager.onHistoryError = { error in
            NSLog("Pinboard history update failed: %@", error.localizedDescription)
            Toast.show("Couldn't update pin history", duration: 3)
        }
        manager.onCloseSaveFailure = { [weak self] pin, error in
            self?.presentCloseSaveFailureAlert(for: pin, error: error) ?? .keepOpen
        }
        manager.historyStore = .shared
        manager.startBackgroundGestureMonitoring()
        lastRetention = (
            mode: Preferences.shared.historyRetention,
            days: Preferences.shared.historyCustomDays
        )
        manager.pruneHistoryIfDue(force: true)
        manager.startHistoryRetentionTimer()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.manager.handleSystemWake()
        }
        HotKeyManager.shared.applyFromPreferences()
        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged),
            name: Preferences.didChange, object: nil
        )
        menuBarController = MenuBarController(manager: manager) { [weak self] in
            self?.showSettings()
        }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        while true {
            let failures = manager.flushAllHistorySyncs()
            guard !failures.isEmpty else { return .terminateNow }
            let resolution = onTerminateSaveFailure?(failures) ?? presentTerminateSaveFailureAlert(failures)
            switch resolution {
            case .retry:
                continue
            case .discard:
                for failure in failures {
                    manager.discardPendingHistoryWrites(for: failure.controller)
                }
                return .terminateNow
            case .keepOpen:
                return .terminateCancel
            }
        }
    }

    public func applicationWillTerminate(_ notification: Notification) {
        _ = manager.flushAllHistorySyncs()
        manager.stopHistoryRetentionTimer()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        manager.stopBackgroundGestureMonitoring()
        HotKeyManager.shared.unregister()
    }

    private func presentCloseSaveFailureAlert(
        for pin: PinWindowController,
        error: Error
    ) -> PinWindowManager.SaveFailureResolution {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn't Save Pin to History"
        alert.informativeText = "\(error.localizedDescription)\n\nClosing now will discard unsaved edits to “\(pin.contentView.previewTitle)”."
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Discard and Close")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .retry
        case .alertThirdButtonReturn: return .discard
        default: return .keepOpen
        }
    }

    private func presentTerminateSaveFailureAlert(
        _ failures: [(controller: PinWindowController, error: Error)]
    ) -> PinWindowManager.SaveFailureResolution {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn't Save \(failures.count) \(failures.count == 1 ? "Pin" : "Pins") to History"
        alert.informativeText = "\(failures.first?.error.localizedDescription ?? "History could not be written.")\n\nQuitting now will discard unsaved edits."
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Cancel Quit")
        alert.addButton(withTitle: "Discard and Quit")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .retry
        case .alertThirdButtonReturn: return .discard
        default: return .keepOpen
        }
    }

    @objc func preferencesChanged() {
        HotKeyManager.shared.applyFromPreferences()
        // Retention changes take effect on existing records immediately;
        // other preference edits must not trigger a directory scan.
        let retention = (mode: Preferences.shared.historyRetention, days: Preferences.shared.historyCustomDays)
        if retention != lastRetention {
            lastRetention = retention
            manager.pruneHistoryIfDue(force: true)
        }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach { URLCommandRouter.handle($0, manager: manager) }
    }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func showSettings() {
        NSApp.activate(ignoringOtherApps: true)
        settingsWindowController.show()
    }

    // MARK: - Menu actions

    @objc func openSettings(_ sender: Any?) {
        menuBarController?.panel.close()
        showSettings()
    }

    @objc func hideAllPins(_ sender: Any?) {
        manager.hideAll()
    }

    @objc func closeFocusedPin(_ sender: Any?) {
        if let pin = focusedPin() {
            pin.closePin()
        } else {
            NSApp.keyWindow?.performClose(sender)
        }
    }

    @objc func hideFocusedPin(_ sender: Any?) {
        focusedPin()?.hidePin()
    }

    func focusedPin(for window: NSWindow? = NSApp.keyWindow) -> PinWindowController? {
        manager.pinController(for: window)
    }
}

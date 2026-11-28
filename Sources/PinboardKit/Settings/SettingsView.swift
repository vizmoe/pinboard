import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var preferences: Preferences
    let actions: SettingsActions
    @State private var hotkeyError: String?
    @State private var hasBackgroundGestureAccess: Bool

    init(preferences: Preferences, actions: SettingsActions) {
        self.preferences = preferences
        self.actions = actions
        _hasBackgroundGestureAccess = State(initialValue: actions.hasBackgroundGestureAccess())
    }

    var body: some View {
        Form {
            Section("Keyboard Shortcuts") {
                HStack {
                    Text("Pin clipboard")
                    Spacer()
                    ShortcutRecorder(
                        shortcut: preferences.hotkeyShortcut,
                        onRecordingChange: { recording in
                            if recording { actions.suspendHotKey() } else { actions.resumeHotKey() }
                        },
                        onRecord: { apply($0) }
                    )
                    .frame(width: 150, height: 24)
                    Button("Reset to Default") { apply(Shortcut.defaultShortcut) }
                        .controlSize(.small)
                }
                if let hotkeyError {
                    Text(hotkeyError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Toggle("Place new pins at the pointer", isOn: $preferences.placeNewWindowAtMouse)
                if !hasBackgroundGestureAccess {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Background trackpad pinch-to-zoom")
                            Text("Requires Input Monitoring to zoom hovered image pins while other apps stay focused.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Allow…") {
                            requestBackgroundGestureAccess()
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("Pins")
            } footer: {
                Text("Double-click an idle pin to copy and close it. Use the pencil or context menu to edit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Text mode", selection: $preferences.textMode) {
                    ForEach(TextContentMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Picker("Markdown theme", selection: $preferences.markdownTheme) {
                    ForEach(MarkdownTheme.allCases) { theme in
                        Text(theme.title).tag(theme)
                    }
                }
                MarkdownThemePreview(theme: preferences.markdownTheme)
            } header: {
                Text("Text")
            } footer: {
                Text("A text mode chosen from a pin's context menu overrides this default for that pin.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("History") {
                Picker("Keep history for", selection: $preferences.historyRetention) {
                    ForEach(Preferences.HistoryRetention.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                if preferences.historyRetention == .custom {
                    Stepper(value: $preferences.historyCustomDays, in: 1...365, step: 1) {
                        Text("\(Int(preferences.historyCustomDays)) days")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            hasBackgroundGestureAccess = actions.hasBackgroundGestureAccess()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasBackgroundGestureAccess = actions.hasBackgroundGestureAccess()
        }
    }

    private func requestBackgroundGestureAccess() {
        let granted = actions.requestBackgroundGestureAccess()
        hasBackgroundGestureAccess = granted
        if !granted,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    private func apply(_ shortcut: Shortcut?) {
        hotkeyError = Self.applyShortcut(shortcut, preferences: preferences, actions: actions)
    }

    /// Registers the shortcut first; updates preferences atomically only on
    /// success so conflicts never leave Settings claiming a binding is active.
    static func applyShortcut(
        _ shortcut: Shortcut?,
        preferences: Preferences,
        actions: SettingsActions
    ) -> String? {
        guard let shortcut else {
            preferences.setHotkey(nil)
            return nil
        }
        if actions.registerShortcut(shortcut) {
            preferences.setHotkey(shortcut)
            return nil
        }
        actions.resumeHotKey()
        return "\"\(shortcut.displayString)\" is already in use. Pick another combination."
    }
}

private struct MarkdownThemePreview: View {
    let theme: MarkdownTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Heading")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(nsColor: theme.text))
            HStack(spacing: 0) {
                Text("Body text with a ")
                Text("link").foregroundColor(Color(nsColor: theme.link))
                Text(" and ")
                Text("code")
                    .font(.system(size: 11, design: .monospaced))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: theme.codeBackground)))
            }
            .font(.system(size: 12))
            .foregroundColor(Color(nsColor: theme.text))
            Text("Muted text")
                .font(.system(size: 12))
                .foregroundColor(Color(nsColor: theme.secondaryText))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(nsColor: theme.background ?? .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6))
        )
    }
}

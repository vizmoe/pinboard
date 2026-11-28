import AppKit
import UniformTypeIdentifiers

/// Shared `NSSavePanel` export flow used by text and image pins.
enum PinFileExporter {
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    static func defaultFilename(extension ext: String, date: Date = Date()) -> String {
        "pinboard-\(timestampFormatter.string(from: date)).\(ext)"
    }

    static func save(
        data: Data,
        fileExtension: String,
        allowedContentTypes: [UTType],
        failureTitle: String
    ) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = allowedContentTypes
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = defaultFilename(extension: fileExtension)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            let alert = NSAlert()
            alert.messageText = failureTitle
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

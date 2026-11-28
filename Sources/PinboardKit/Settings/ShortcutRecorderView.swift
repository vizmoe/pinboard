import AppKit
import Carbon
import SwiftUI

/// Click-to-record shortcut field for Settings. Captures the next key press
/// (modifiers + key) and reports it; Esc cancels, Delete/Backspace clears.
final class ShortcutRecorderView: NSView {
    var shortcut: Shortcut? {
        didSet { needsDisplay = true }
    }
    /// nil means the user cleared the shortcut.
    var onRecord: ((Shortcut?) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?

    private(set) var isRecording = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 150, height: 24))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 24) }

    private func setRecording(_ recording: Bool) {
        guard isRecording != recording else { return }
        isRecording = recording
        onRecordingChange?(recording)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        setRecording(true)
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { return super.keyDown(with: event) }
        let code = Int(event.keyCode)
        if code == kVK_Escape {
            setRecording(false)
            return
        }
        if code == kVK_Delete || code == kVK_ForwardDelete {
            setRecording(false)
            onRecord?(nil)
            return
        }
        var carbon: UInt32 = 0
        if event.modifierFlags.contains(.command) { carbon |= UInt32(cmdKey) }
        if event.modifierFlags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if event.modifierFlags.contains(.option) { carbon |= UInt32(optionKey) }
        if event.modifierFlags.contains(.control) { carbon |= UInt32(controlKey) }
        let candidate = Shortcut(keyCode: UInt32(event.keyCode), carbonModifiers: carbon)
        guard candidate.hasRequiredModifier else {
            NSSound.beep()
            return
        }
        setRecording(false)
        onRecord?(candidate)
    }

    override func resignFirstResponder() -> Bool {
        setRecording(false)
        return super.resignFirstResponder()
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.lineWidth = isRecording ? 2 : 1
        path.stroke()

        let text = isRecording ? "Type shortcut…" : (shortcut?.displayString ?? "Not Set")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: shortcut == nil && !isRecording ? NSColor.secondaryLabelColor : NSColor.labelColor
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(
            at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
            withAttributes: attributes
        )
    }
}

/// SwiftUI shell for `ShortcutRecorderView`.
struct ShortcutRecorder: NSViewRepresentable {
    var shortcut: Shortcut?
    var onRecordingChange: (Bool) -> Void = { _ in }
    var onRecord: (Shortcut?) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderView {
        let view = ShortcutRecorderView()
        view.onRecord = onRecord
        view.onRecordingChange = onRecordingChange
        return view
    }

    func updateNSView(_ view: ShortcutRecorderView, context: Context) {
        view.shortcut = shortcut
        view.onRecord = onRecord
        view.onRecordingChange = onRecordingChange
    }
}

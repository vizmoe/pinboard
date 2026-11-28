import AppKit

/// Everything a pin window needs from the view that renders its payload.
/// Keeps window chrome, dragging, resizing, geometry, and preferences independent
/// from concrete text/image implementations.
protocol PinContentDisplaying: NSView {
    var pinController: PinWindowController? { get set }

    /// Whether pinch-to-zoom and the zoom percentage badge apply to this pin.
    var supportsZoom: Bool { get }
    /// Whether the content itself paints opaque pixels (e.g. an image) even when
    /// the pin paper background is off.
    var hasOpaqueIntrinsicContent: Bool { get }
    /// Optional themed paper colour (e.g. a Markdown theme's background).
    var preferredPaperColor: NSColor? { get }

    /// Non-nil locks window resizing to this ratio.
    var contentAspectRatio: CGSize? { get }
    var minimumPinSize: CGSize { get }

    /// Read-only menu presentation; must not commit edits or encode payloads.
    var previewTitle: String { get }
    /// Actual text only; semantic fallback names belong in accessibility/help.
    var menuPreviewText: String? { get }
    func menuPreview(fitting maxSize: CGSize) -> NSImage?

    func idealSize(fitting maxSize: CGSize) -> CGSize
    func currentContent() -> PinContent
    func captureState() -> PinContentState
    @discardableResult func copy(to pasteboard: NSPasteboard) -> Bool
    func endEditing()

    /// Called once the pin window is placed on screen so content can resolve
    /// deferred resources (e.g. pasted HTML or Markdown images) against real bounds.
    func didInstallInWindow(imageLoader: RemoteImageFetching)
    /// Applies updated global preferences to this content view; returns true if
    /// canonical content/mode changed and should be synced to history.
    func applyPreferences(_ preferences: Preferences) -> Bool

    /// Cursor for a point inside the content area. The window owns all cursor
    /// state (cursor rects are disabled) so feedback always matches behaviour.
    func cursor(at point: NSPoint) -> NSCursor

    /// Undo stack to expose to the Edit menu, if the content manages its own.
    var pinUndoManager: UndoManager? { get }

    /// Called when the panel stops being key; editing ends when another pin or
    /// another app takes focus, while surviving focus inside its own toolbar/popover.
    func handleResignKey()

    func editChromeItem() -> ChromeItem?
    func saveChromeItem() -> ChromeItem?
    func chromeItems() -> [ChromeItem]
    func contextMenuItems() -> [NSMenuItem]
    func saveContextMenuItem() -> NSMenuItem?
    func viewContextMenuItems() -> [NSMenuItem]
}

extension PinContentDisplaying {
    func copyToPasteboard() {
        if !copy(to: .general) { Toast.show("Couldn't copy pin", duration: 3) }
    }

    var supportsZoom: Bool { false }
    var hasOpaqueIntrinsicContent: Bool { false }
    var preferredPaperColor: NSColor? { nil }

    func captureState() -> PinContentState { PinContentState(content: currentContent()) }
    var contentAspectRatio: CGSize? { nil }
    var minimumPinSize: CGSize { CGSize(width: 120, height: 60) }
    var menuPreviewText: String? { nil }
    func endEditing() {}
    func didInstallInWindow(imageLoader: RemoteImageFetching) {}
    func applyPreferences(_ preferences: Preferences) -> Bool { false }
    func cursor(at point: NSPoint) -> NSCursor { .openHand }
    var pinUndoManager: UndoManager? { nil }
    func handleResignKey() { endEditing() }
    func editChromeItem() -> ChromeItem? { nil }
    func saveChromeItem() -> ChromeItem? { nil }
    func chromeItems() -> [ChromeItem] { [] }
    func contextMenuItems() -> [NSMenuItem] { [] }
    func saveContextMenuItem() -> NSMenuItem? { nil }
    func viewContextMenuItems() -> [NSMenuItem] { [] }
}

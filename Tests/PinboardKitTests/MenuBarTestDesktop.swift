import AppKit
@testable import PinboardKit

final class MenuBarTestDesktop {
    private(set) var mouseDown: ((NSPoint) -> Void)?
    private(set) var resignActive: (() -> Void)?

    func makePanel() -> MenuBarFloatingPanel {
        MenuBarFloatingPanel { mouseDown, resignActive in
            self.mouseDown = mouseDown
            self.resignActive = resignActive
            return {
                self.mouseDown = nil
                self.resignActive = nil
            }
        }
    }
}

import AppKit

/// Retains a closure for dynamically built menu items.
final class MenuActionTarget: NSObject, NSMenuItemValidation {
    private let handler: () -> Void
    private let isEnabled: Bool

    init(isEnabled: Bool = true, handler: @escaping () -> Void) {
        self.isEnabled = isEnabled
        self.handler = handler
    }

    @objc func run(_ sender: Any?) { handler() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { isEnabled }
}

extension NSMenuItem {
    static func pinAction(
        _ title: String,
        symbol: String? = nil,
        isEnabled: Bool = true,
        handler: @escaping () -> Void
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(MenuActionTarget.run(_:)), keyEquivalent: "")
        let target = MenuActionTarget(isEnabled: isEnabled, handler: handler)
        item.target = target
        item.representedObject = target
        item.isEnabled = isEnabled
        if let symbol {
            item.image = pinMenuSymbol(symbol)
        }
        return item
    }

    static func pinMenuSymbol(_ name: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }
}

import AppKit

/// Builds right-click context menus and the embedded live opacity slider for a pin.
enum PinContextMenuBuilder {
    static func makeMenu(for controller: PinWindowController) -> NSMenu {
        let menu = NSMenu()
        appendPinItems(to: menu, for: controller, includingContentItems: true)
        return menu
    }

    static func appendPinItems(
        to menu: NSMenu,
        for controller: PinWindowController,
        includingContentItems: Bool
    ) {
        if includingContentItems {
            let contentItems = controller.contentView.contextMenuItems()
            for item in contentItems { menu.addItem(item) }
            if !contentItems.isEmpty { menu.addItem(.separator()) }
            menu.addItem(.pinAction("Copy", symbol: "doc.on.doc") { [weak controller] in
                controller?.contentView.copyToPasteboard()
            })
            menu.addItem(.pinAction("Copy and Close", symbol: "doc.on.doc.fill") { [weak controller] in
                controller?.copyAndClose()
            })
            if let saveItem = controller.contentView.saveContextMenuItem() {
                menu.addItem(saveItem)
            }
            menu.addItem(.separator())
        }
        for item in controller.contentView.viewContextMenuItems() {
            menu.addItem(item)
        }
        if controller.contentView.contentAspectRatio != nil {
            menu.addItem(.pinAction(
                controller.isAspectLocked ? "Unlock Aspect Ratio" : "Lock Aspect Ratio",
                symbol: controller.isAspectLocked ? "lock.open" : "lock"
            ) { [weak controller] in
                controller?.isAspectLocked.toggle()
            })
        }
        menu.addItem(opacityItem(for: controller))
        menu.addItem(.separator())
        menu.addItem(.pinAction("Hide Pin", symbol: "eye.slash") { [weak controller] in
            controller?.hidePin()
        })
        menu.addItem(.pinAction("Close Pin", symbol: "xmark") { [weak controller] in
            controller?.closePin()
        })
    }

    private static func opacityItem(for controller: PinWindowController) -> NSMenuItem {
        let iconView = NSImageView()
        iconView.image = NSMenuItem.pinMenuSymbol("circle.lefthalf.filled")
        iconView.contentTintColor = .labelColor
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16)
        ])

        let label = NSTextField(labelWithString: "Opacity")
        label.font = .menuFont(ofSize: 0)
        label.textColor = .labelColor

        let percent = NSTextField(labelWithString: "\(Int((controller.opacity * 100).rounded()))%")
        percent.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        percent.textColor = .secondaryLabelColor
        percent.alignment = .right
        percent.translatesAutoresizingMaskIntoConstraints = false
        percent.widthAnchor.constraint(equalToConstant: 36).isActive = true

        let slider = NSSlider(value: controller.opacity, minValue: 0, maxValue: 1, target: nil, action: nil)
        slider.controlSize = .small
        slider.isContinuous = true
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 110).isActive = true

        let target = MenuActionTarget { [weak controller, weak slider, weak percent] in
            guard let controller, let slider else { return }
            controller.opacity = slider.doubleValue
            percent?.stringValue = "\(Int((slider.doubleValue * 100).rounded()))%"
        }
        slider.target = target
        slider.action = #selector(MenuActionTarget.run(_:))

        let row = NSStackView(views: [iconView, label, slider, percent])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 4, left: 14, bottom: 4, right: 14)
        row.frame = NSRect(x: 0, y: 0, width: 256, height: 26)

        let item = NSMenuItem()
        item.view = row
        item.representedObject = target
        return item
    }
}

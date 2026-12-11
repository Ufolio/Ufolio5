import AppKit

extension NSToolbarItem.Identifier {
    static let backForward = Self("backForward")
    static let address = Self("address")
    static let shield = Self("shield")
    static let newTab = Self("newTab")
    static let share = Self("share")
}

/// Safari's toolbar, from standard items only, so macOS 26 draws it in Liquid Glass.
extension BrowserWindowController: NSToolbarDelegate {
    func installToolbar() {
        let toolbar = NSToolbar(identifier: "BrowserToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.address]
        window?.toolbar = toolbar

        addressField.placeholderString = "Search or enter website name"
        addressField.bezelStyle = .roundedBezel
        addressField.lineBreakMode = .byTruncatingTail
        addressField.usesSingleLineMode = true
        addressField.cell?.isScrollable = true
        addressField.focusRingType = .default
        addressField.target = self
        addressField.action = #selector(addressEntered(_:))
        addressField.delegate = self
        addressField.alignment = .center
        suggestions.onPick = { [weak self] in self?.go(to: $0) }
        suggestions.onPreload = { [weak self] url in
            guard let self else { return }
            if let url { self.headStart.preload(url, size: self.container.bounds.size) } else { self.headStart.discard() }
        }
        addressField.setAccessibilityLabel("Address and search")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.backForward, .flexibleSpace, .address, .flexibleSpace, .shield, .share, .newTab]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.toggleSidebar, .sidebarTrackingSeparator]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .backForward:
            let back = symbolItem("backItem", "chevron.backward", "Back", #selector(goBack(_:)))
            let forward = symbolItem("forwardItem", "chevron.forward", "Forward", #selector(goForward(_:)))
            let group = NSToolbarItemGroup(itemIdentifier: id)
            group.subitems = [back, forward]
            group.label = "Back/Forward"
            group.isNavigational = true
            backForward = group
            return group
        case .address:
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = addressField
            item.label = "Address"
            item.visibilityPriority = .high
            addressField.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
            addressField.widthAnchor.constraint(lessThanOrEqualToConstant: 720).isActive = true
            let preferred = addressField.widthAnchor.constraint(equalToConstant: 560)
            preferred.priority = .defaultLow
            preferred.isActive = true
            return item
        case .shield:
            return symbolItem(id.rawValue, "shield.lefthalf.filled", "Force Field", #selector(showForceField(_:)))
        case .newTab:
            return symbolItem(id.rawValue, "plus", "New Tab", #selector(newTab(_:)))
        case .share:
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            item.delegate = self
            return item
        default:
            return nil
        }
    }

    private func symbolItem(_ id: String, _ symbol: String, _ label: String, _ action: Selector?) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .init(id))
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.toolTip = label
        item.target = self
        item.action = action
        item.isBordered = true
        return item
    }
}

extension BrowserWindowController: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) { suggestions.update(addressField.stringValue) }
    func controlTextDidEndEditing(_ obj: Notification) { suggestions.hide() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        suggestions.handle(commandSelector)
    }
}

extension BrowserWindowController: NSSharingServicePickerToolbarItemDelegate {
    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        selectedWebView?.url.map { [$0] } ?? []
    }
}

// MARK: Commands (menu and toolbar)

extension BrowserWindowController {
    @objc func goBack(_ sender: Any?) { selectedWebView?.goBack() }
    @objc func goForward(_ sender: Any?) { selectedWebView?.goForward() }
    @objc func reloadPage(_ sender: Any?) { selectedWebView?.reload() }
    @objc func newTab(_ sender: Any?) { openTab(nil, select: true) }
    @objc func closeCurrentTab(_ sender: Any?) { if let id = tabs.selectedID { closeTab(id) } else { window?.close() } }
    @objc func openLocation(_ sender: Any?) { focusAddressField() }
    @objc func nextTab(_ sender: Any?) { selectTab(offset: 1) }
    @objc func previousTab(_ sender: Any?) { selectTab(offset: -1) }
    @objc func selectTabByNumber(_ sender: NSMenuItem) { selectTab(number: sender.tag) }
}

import AppKit
import SwiftUI

/// Ufolio's Settings window (⌘,): standard toolbar panes, the window titled after the open pane.
@MainActor
enum SettingsWindow {
    private static var controller: NSWindowController?

    static func show() {
        if controller == nil {
            let tabs = NSTabViewController()
            tabs.tabStyle = .toolbar
            tabs.canPropagateSelectedChildViewControllerTitle = true
            tabs.addTabViewItem(pane("General", "gearshape", GeneralSettings()))
            tabs.addTabViewItem(pane("Force Field", "shield.lefthalf.filled", ForceFieldSettings()))
            let window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable]
            window.toolbarStyle = .preference
            window.isRestorable = false
            window.setFrameAutosaveName("Settings")
            controller = NSWindowController(window: window)
            window.center()
        }
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
    }

    private static func pane(_ title: String, _ symbol: String, _ view: some View) -> NSTabViewItem {
        let hosting = NSHostingController(rootView: view.frame(width: 520).fixedSize(horizontal: false, vertical: true))
        hosting.sizingOptions = [.preferredContentSize]
        hosting.title = title
        let item = NSTabViewItem(viewController: hosting)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        return item
    }
}

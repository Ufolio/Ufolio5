import AppKit
import SwiftUI

/// A question or a message from a SwiftUI window, in Ufolio's own box (`UfolioAlert`) rather than SwiftUI's `.alert` and
/// `.confirmationDialog`, whose buttons are the Mac's. Cancel is always added after the answers; a message with no answers
/// has OK alone.
struct Ask {
    struct Answer {
        let title: String
        var destructive = false
        let action: () -> Void
    }
    /// Something to type: the first answer waits until it's `valid`.
    struct Field {
        let placeholder: String
        let text: Binding<String>
        var valid: (String) -> Bool = { _ in true }
    }

    let title: String
    var message = ""
    var symbol: String?
    var warning = false
    var field: Field?
    var answers: [Answer] = []
    var cancelled: () -> Void = {}

    /// The usual one: delete it, or not.
    static func delete(_ title: String, _ message: String, button: String = "Delete", symbol: String = "trash.fill", action: @escaping () -> Void) -> Ask {
        Ask(title: title, message: message, symbol: symbol, answers: [Answer(title: button, destructive: true, action: action)])
    }
    /// Something that went wrong, and OK.
    static func problem(_ text: String) -> Ask { Ask(title: text, warning: true) }
}

extension View {
    /// Asks while `isPresented`, as `.alert` does. `make` is read once, as the box opens.
    func ask(_ isPresented: Binding<Bool>, _ make: @escaping () -> Ask?) -> some View {
        background { Asker(isPresented: isPresented, make: make).frame(width: 0, height: 0).accessibilityHidden(true) }
    }
    /// Asks while there's an `item` to ask about.
    func ask<Item>(about item: Binding<Item?>, _ make: @escaping (Item) -> Ask) -> some View {
        ask(Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })) { item.wrappedValue.map(make) }
    }
}

private struct Asker: NSViewRepresentable {
    @Binding var isPresented: Bool
    let make: () -> Ask?

    func makeNSView(context: Context) -> AskerView { AskerView() }
    func updateNSView(_ view: AskerView, context: Context) {
        view.wanted = isPresented
        view.make = make
        view.done = { isPresented = false }
        // After this update: the box may change the state being drawn from.
        DispatchQueue.main.async { [weak view] in view?.settle() }
    }
    static func dismantleNSView(_ view: AskerView, coordinator: ()) {
        // Gone with its question up: no longer asked, or it came back by itself the next time (Clear History…).
        if view.isAsking { let done = view.done; DispatchQueue.main.async { done() } }
        view.withdraw()
    }
}

/// Stands in the window to know which one to ask over, and takes the box down if what asked goes (The Vault locking).
private final class AskerView: NSView, NSTextFieldDelegate {
    var wanted = false
    var make: () -> Ask? = { nil }
    var done: () -> Void = {}
    private var box: UfolioAlert?
    var isAsking: Bool { box != nil }
    private var field: Ask.Field?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { withdraw() } else { settle() }   // asked before the window was up (History › Clear History…)
    }

    func withdraw() {
        let open = box
        box = nil   // first: its answer then does nothing
        open?.cancel()
    }

    func settle() {
        guard wanted else { return withdraw() }
        guard box == nil, let window, let ask = make() else { return }
        let alert = UfolioAlert()
        alert.messageText = ask.title
        alert.informativeText = ask.message
        alert.symbol = ask.symbol
        if ask.warning { alert.alertStyle = .warning }
        for answer in ask.answers {
            let button = alert.addButton(withTitle: answer.title)
            button.hasDestructiveAction = answer.destructive
            // Deleting takes a click: Return alone can't, nor pick a milder answer in the same box (Clear History's
            // The Last Hour).
            if ask.answers.contains(where: \.destructive) { button.keyEquivalent = "" }
        }
        if !ask.answers.isEmpty { alert.addButton(withTitle: "Cancel") }
        field = ask.field
        if let field {
            let typed = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            typed.stringValue = field.text.wrappedValue
            typed.placeholderString = field.placeholder
            typed.bezelStyle = .roundedBezel
            typed.delegate = self
            typed.setAccessibilityLabel(field.placeholder)
            alert.accessoryView = typed
            alert.window.initialFirstResponder = typed
            alert.buttons.first?.isEnabled = field.valid(typed.stringValue)
        }
        box = alert
        alert.beginSheetModal(for: window) { [weak self, weak alert] response in
            guard let self, let alert, self.box === alert else { return }
            self.box = nil
            self.wanted = false
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if ask.answers.indices.contains(index) { ask.answers[index].action() } else { ask.cancelled() }
            self.done()
        }
    }

    func controlTextDidChange(_ note: Notification) {
        guard let typed = note.object as? NSTextField, let field else { return }
        field.text.wrappedValue = typed.stringValue
        box?.buttons.first?.isEnabled = field.valid(typed.stringValue)
    }
}

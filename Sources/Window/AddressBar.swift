import AppKit
import SwiftUI
import WebKit

/// The address field: the site's name while you browse, the whole address while the pointer is
/// over it or once you click in to type.
final class AddressField: NSTextField {
    /// The page's full address (shown while editing).
    var fullAddress = "" { didSet { if !isTyping { showResting(); clickedIn = false } } }
    /// Whether you've clicked in since the field took focus or its page changed: the first
    /// click selects everything, so the address (or what's there) goes with one keystroke.
    private var clickedIn = false
    private(set) var isEditing = false { didSet { if isEditing != oldValue { onEditingChange(isEditing) } } }
    /// Typing starts or ends.
    var onEditingChange: (Bool) -> Void = { _ in }
    /// You clicked in, with nothing typed yet: the window shows your Favourites. Only a click, not focus: a new tab or
    /// window puts you in the field by itself, and the Favourites came out over the page each time.
    var onClickIn: () -> Void = {}

    /// In the toolbar's glass, which shows no focus outline at all. The system's box round the
    /// text was still drawn inside it at times (an empty field on the start page), whatever
    /// focusRingType said: with no outline to draw, there's nothing to draw.
    var capsuleDrawsFocus = false { didSet { noteFocusRingMaskChanged() } }
    override var focusRingMaskBounds: NSRect { capsuleDrawsFocus ? .zero : super.focusRingMaskBounds }
    override func drawFocusRingMask() { if !capsuleDrawsFocus { super.drawFocusRingMask() } }

    /// Really being typed in. Focus given to the field in a window that isn't key yet (one opened
    /// in the background) never starts an editing session, so it never ends one either: without
    /// this check the field stayed blank, with its focus ring, after a page had loaded.
    private var isTyping: Bool {
        if isEditing && currentEditor() == nil { isEditing = false }
        return isEditing
    }

    /// The right-click menu while typing: Paste and Go after Paste, as in Safari. The window carries it out.
    @objc(textView:menu:forEvent:atIndex:)
    func textView(_ textView: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        guard let paste = menu.items.firstIndex(where: { $0.action == #selector(NSText.paste(_:)) }) else { return menu }
        // Only whether there's text: reading it here copied the whole clipboard, and the Mac counts that as pasting.
        let item = NSMenuItem(title: "Paste and Go", action: #selector(BrowserWindowController.pasteAndGo(_:)), keyEquivalent: "")
        item.isEnabled = NSPasteboard.general.availableType(from: [.string]) != nil
        menu.insertItem(item, at: paste + 1)
        return menu
    }

    /// The first click only selects the whole address, as Safari's does; the next places the
    /// caret. Passed on, that first click dropped a caret where it landed, undoing the selection,
    /// which then had to be made again: the field flickered three times as you clicked in.
    override func mouseDown(with event: NSEvent) {
        // Control-click is a right-click on the Mac: the field's menu (it only selected the address, and Paste and Go
        // couldn't be reached that way).
        if event.modifierFlags.contains(.control) { clickedIn = true; super.mouseDown(with: event); return }
        defer {
            clickedIn = true
            if let editor = currentEditor(), editor.string.isEmpty || editor.string == fullAddress { onClickIn() }
        }
        if currentEditor() == nil, window?.makeFirstResponder(self) == true {
            currentEditor()?.selectAll(nil)
            return
        }
        // Focused already (a new tab, or after going to a page) but not clicked in yet: this
        // click selects it all too, rather than dropping a caret in the middle of the address.
        if !clickedIn, event.clickCount == 1, let editor = currentEditor(), !editor.string.isEmpty {
            editor.selectAll(nil)
            return
        }
        super.mouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        // The whole address goes in before typing starts: changing the text or its alignment
        // once the field is being edited ends the edit at once, so focus came and went and
        // what you typed fell through to the page.
        let resting = (stringValue, alignment)
        alignment = .natural
        keepEnd(false)
        stringValue = fullAddress
        let ok = super.becomeFirstResponder()
        clickedIn = false
        if !ok { (stringValue, alignment) = resting; showResting() }
        if ok {
            isEditing = true
            crossFade()
            selectWholeAddress()
            // Focus given in a window that isn't key never starts typing: show the name again.
            DispatchQueue.main.async { [weak self] in
                if let self, !self.isTyping { self.showResting() }
            }
        }
        return ok
    }

    /// The site's name gives way to the whole address (and back) with a quick fade, not a jump.
    private func crossFade() {
        guard !Motion.reduced else { return }
        wantsLayer = true
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.12
        layer?.add(fade, forKey: "text")
    }

    private func selectWholeAddress() {
        guard let editor = currentEditor() as? NSTextView else { return }
        editor.alignment = .natural
        editor.selectAll(nil)
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        isEditing = false
        crossFade()
        showResting()
    }

    func showResting() {
        alignment = .natural
        var name = hovering ? fullAddress : Self.resting(fullAddress)
        // A site's name too long for the field loses its start, never its end: the end is the
        // real site ("paypal.com.sign-in.…" can't push "evil.com" out of sight).
        var head = name != fullAddress
        // The whole address, cut at its end, lost the real site the same way when its name alone
        // was too long for the field: then only the name shows, cut at its start.
        if !head, let host = Self.longHost(name, fits: cell?.drawingRect(forBounds: bounds).width ?? bounds.width, font: font) {
            name = host
            head = true
        }
        keepEnd(head)
        // Only when it reads differently: the window sets the address again on every change of the page's title (a chat
        // site's unread count, every few seconds), and each set redrew the field and told VoiceOver it had changed.
        if stringValue != name { stringValue = name }
    }

    /// Wider or narrower: whether the whole address fits is asked again. Worked out only as the address was set, a window
    /// made narrower (or a field not yet laid out) cut it at its end, and the real site was out of sight.
    override func setFrameSize(_ newSize: NSSize) {
        let wider = newSize.width != frame.width
        super.setFrameSize(newSize)
        if wider, !isEditing, hovering || Prefs.bool(Prefs.showFullAddress) { showResting() }
    }

    /// The host of a web address whose start, up to the end of its host, is wider than `width`.
    private static func longHost(_ address: String, fits width: CGFloat, font: NSFont?) -> String? {
        guard let url = URL(string: address), let host = url.host, !host.isEmpty,
              url.scheme == "http" || url.scheme == "https", width > 0,
              let start = address.range(of: "://") else { return nil }
        let rest = address[start.upperBound...]
        let lead = address[..<(rest.firstIndex(where: { "/?#".contains($0) }) ?? address.endIndex)]
        let wide = (String(lead) as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)]).width
        return wide > width ? host : nil
    }

    /// Cut the text short at its start (a site's name) or its end (a whole address, as typed).
    private func keepEnd(_ on: Bool) {
        cell?.isScrollable = !on
        lineBreakMode = on ? .byTruncatingHead : .byTruncatingTail
    }

    /// The pointer over the field: the whole address shows, with the same quick fade.
    private var hovering = false
    private var pointerArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }   // `.inVisibleRect` follows the view by itself: made once, not at every step of a resize
        pointerArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(pointerArea!)
    }
    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }
    private func setHovering(_ on: Bool) {
        hovering = on
        guard !isTyping, Self.resting(fullAddress) != fullAddress else { return }
        crossFade()
        showResting()
    }

    /// The name shown while you browse: "apple.com", or the whole address if you asked for it.
    static func resting(_ address: String) -> String {
        guard !Prefs.bool(Prefs.showFullAddress), let url = URL(string: address), let host = url.host,
              url.scheme == "http" || url.scheme == "https" else { return address }
        return host.strippingWWW
    }
}

/// One line in the suggestions list.
struct Suggestion: Equatable {
    enum Kind { case website, search, history, bookmark, openTab, answer, vault, unlockVault }
    let kind: Kind
    /// What it opens (an address or a search).
    let text: String
    /// A page from your history or bookmarks, or an open tab: its title, shown instead of the address.
    var title: String = ""
    /// An open tab: the tab "Switch to tab" brings forward, instead of opening `text`.
    var tab: OpenTabRef? = nil
    /// Under the title: an answer's sum, a saved login's account.
    var detail: String = ""

    /// A page from this Mac (history, a bookmark, an open tab).
    init(page: LocalPage) {
        kind = switch page.source {
        case .history: .history
        case .bookmark: .bookmark
        case .openTab: .openTab
        }
        text = page.url.absoluteString
        title = page.title
        tab = page.tab
    }
    init(kind: Kind, text: String, title: String = "", detail: String = "") {
        self.kind = kind
        self.text = text
        self.title = title
        self.detail = detail
    }
    /// An answer worked out on this Mac: `text` is what Return copies.
    init(answer: InstantAnswer) {
        self.init(kind: .answer, text: answer.copy, title: answer.answer, detail: answer.detail)
    }
    /// A page rather than a search: shown as its title, then its site.
    var isPage: Bool { kind == .history || kind == .bookmark || kind == .openTab }
}

/// Live suggestions under the address field (the search engine's, plus "Go to" for an
/// address), with Head Start loading the likely pick ahead.
@MainActor
final class SuggestionsController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let panel: NSPanel
    private let table = SuggestionTable()
    private(set) var items: [Suggestion] = []
    /// The table's rows: `items` in their sections, with headings between them.
    private var rows: [SuggestionRow] = []
    /// The scope `rows` were laid out for.
    private var laidScope: String?
    /// What was typed when `rows` were laid out.
    private var laidQuery: String?
    /// One for every preview (a new one was made on every keystroke and arrow press).
    private static let relative = RelativeDateTimeFormatter()
    /// What `items` answer: the part of each that you typed is told apart.
    private var query = ""
    private var hoveredRow = -1
    private var typed = ""
    private var fetch: Task<Void, Never>?
    private weak var field: NSTextField?
    /// What the list lines up under (the field's capsule).
    weak var anchor: NSView?
    /// Opens what was picked (the controller resolves it like typed text).
    var onPick: (String) -> Void = { _ in }
    /// Head Start: load this page ahead, or nil to stop.
    var onPreload: (URL?) -> Void = { _ in }
    /// A private window's: on-device suggestions only (nothing typed goes to the search engine),
    /// and its searches use Private Browsing's engine.
    var isPrivate = false
    /// The window's profile's history, for Top Hits.
    var history: HistoryStore = .shared
    /// The page Head Start has loaded for an address, as a picture with its own description (nil while it isn't).
    var onPreviewPicture: (URL, @escaping @MainActor (PagePeek?) -> Void) -> Void = { _, _ in }

    /// The buttons along the top, the preview and the site searches under the list.
    let model = SuggestionPanelModel()
    private var scope: SuggestionScope { model.scope }
    private var previewWidth: NSLayoutConstraint!
    private weak var siteSearchView: NSView?
    private weak var previewView: NSView?
    private var siteSearchHeight: NSLayoutConstraint!
    private static let scopeBarHeight: CGFloat = 34
    private static let siteSearchBarHeight: CGFloat = 32
    private static let previewPaneWidth: CGFloat = 280
    /// The panel is this wide or more to show the preview beside the list.
    private static let widthWithPreview: CGFloat = 700
    private static let previewMinHeight: CGFloat = 280
    private func searchURL(_ q: String) -> URL {
        return isPrivate ? Prefs.privateSearchURL(for: q) : Prefs.searchURL(for: q)
    }

    init(field: NSTextField) {
        self.field = field
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let effect = SuggestionPanelView(frame: .zero)
        let column = NSTableColumn(identifier: .init("s"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain   // the rows draw their own highlight, inset by the panel
        table.selectionHighlightStyle = .none
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: SuggestionRow.spacing)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.refusesFirstResponder = true
        table.onHover = { [weak self] row in self?.hover(row) }
        // The list stands still from the press on: results landing before you let go moved the rows, and the click
        // opened whatever had taken that place.
        table.onPress = { [weak self] in self?.fetch?.cancel() }
        table.setAccessibilityLabel("Suggestions")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(scroll)
        // In a panel that never becomes key, as the Favourites dropdown's: a plain hosting view's buttons (the places to
        // look, the site searches, a result in the preview) only woke the panel at the first click.
        let scopeBar = FirstClickHostingView(rootView: SuggestionScopeBar(model: model))
        let preview = FirstClickHostingView(rootView: SuggestionPreviewPane(model: model))
        let siteSearch = FirstClickHostingView(rootView: SuggestionSiteSearchBar(model: model))
        // Sized by the panel, not by themselves: a hosting view's own height won over the list's, and the site searches
        // were drawn over the results.
        scopeBar.sizingOptions = []
        preview.sizingOptions = []
        siteSearch.sizingOptions = []
        siteSearchView = siteSearch
        previewView = preview
        for view in [scopeBar, preview, siteSearch] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(view)
        }
        let inset = SuggestionRow.inset
        previewWidth = preview.widthAnchor.constraint(equalToConstant: 0)
        siteSearchHeight = siteSearch.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            scopeBar.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: inset),
            scopeBar.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -inset),
            scopeBar.topAnchor.constraint(equalTo: effect.topAnchor, constant: inset),
            scopeBar.heightAnchor.constraint(equalToConstant: Self.scopeBarHeight),
            scroll.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: inset),
            scroll.trailingAnchor.constraint(equalTo: preview.leadingAnchor, constant: -inset),
            scroll.topAnchor.constraint(equalTo: scopeBar.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: siteSearch.topAnchor),
            preview.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -inset),
            preview.topAnchor.constraint(equalTo: scopeBar.bottomAnchor, constant: 2),
            preview.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -inset),
            previewWidth,
            siteSearch.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            siteSearch.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            siteSearch.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -inset),
            siteSearchHeight,
        ])
        panel.contentView = effect
        model.onScope = { [weak self] scope in self?.choose(scope) }
        model.onSiteSearch = { [weak self] url in
            self?.hide()
            self?.onPick(url.absoluteString)
        }
        model.onOpen = { [weak self] url in
            self?.hide()
            self?.onPick(url.absoluteString)
        }
    }

    /// Looks in one place only, or everywhere again; what's typed is looked up afresh there.
    private func choose(_ new: SuggestionScope) {
        guard new != model.scope else { return }
        model.scope = new
        table.deselectAll(nil)
        show(typed)   // a row arrowed to had put its words in the field, and Return then opened them
        if !typed.isEmpty { update(typed) }
    }

    var selected: Suggestion? { item(at: table.selectedRow).map { items[$0] } }

    /// The suggestion a row of the table shows (nil: a heading, or no row).
    private func item(at row: Int) -> Int? {
        guard rows.indices.contains(row) else { return nil }
        return rows[row].item
    }
    private func row(of item: Int) -> Int? {
        rows.firstIndex { $0.item == item }
    }

    // MARK: Typing

    func update(_ raw: String) {
        typed = raw
        // Typing ends a pick made with the arrows (as in Safari): left picked, Return switched to that row's tab
        // rather than opening what you'd typed since.
        if table.selectedRow >= 0 { table.deselectAll(nil) }
        let q = raw.trimmingCharacters(in: .whitespaces)
        fetch?.cancel()
        preloadWork?.cancel()   // a row rested on before you typed again
        // Nor for a whole document pasted in by mistake: it was sent to the search engine, and drawing it in the list
        // held everything up.
        guard !q.isEmpty, q.utf8.count <= 2000 else { hide(); onPreload(nil); return }
        query = q
        model.query = q
        guard scope == .all else { lookIn(scope, for: q, raw: raw); return }
        let looksLikeAddress = AddressInput.isAddress(q)
        var local = [Suggestion(kind: .search, text: q)]
        if looksLikeAddress { local.insert(Suggestion(kind: .website, text: q), at: 0) }
        // A sum, a conversion or the time somewhere: answered here first (worked out on this Mac).
        if !looksLikeAddress, let answer = InstantAnswers.answer(q) { local.insert(Suggestion(answer: answer), at: 0) }
        // Not the typed words again in other capitals ("apple" under "Apple"): the remote list leaves those out too.
        let earlier = items.filter { $0.kind == .search && $0.text.lowercased().hasPrefix(q.lowercased()) && $0.text.lowercased() != q.lowercased() }
        let pastBefore = items.filter { $0.isPage && ($0.title.lowercased().contains(q.lowercased()) || $0.text.lowercased().contains(q.lowercased())) }
        show(local + pastBefore + earlier.prefix(Self.searches(beside: pastBefore)))
        fetch = Task { [weak self] in
            // Pages you've been to first (on this Mac, nothing leaves it), as Safari's Top Hits:
            // open tabs, then bookmarks, then history, as Settings › Search chooses.
            let history = self?.history ?? .shared
            let visited = Prefs.bool(Prefs.suggestHistory) ? await history.search(q, limit: 3)
                .map { LocalPage(source: .history, url: $0.url, title: $0.title) } : []
            guard !Task.isCancelled, let self, self.typed == raw else { return }
            let past = self.localPages(q, history: visited)
            self.show(local + past + earlier.prefix(Self.searches(beside: past)))
            try? await Task.sleep(nanoseconds: 90_000_000)   // a pause in typing
            guard !Task.isCancelled, !self.isPrivate, Prefs.bool(Prefs.searchSuggestions), Live.isOn("suggestions"), !looksLikeAddress, !q.contains("://") else { return }
            let remote = await Self.fetchSuggestions(q)
            guard !Task.isCancelled, self.typed == raw else { return }
            let more = remote.filter { $0.lowercased() != q.lowercased() }.prefix(Self.searches(beside: past)).map { Suggestion(kind: .search, text: $0) }
            self.show(local + past + more)
            // Head Start: after a pause, the search you're typing is loaded ahead.
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled, self.typed == raw, self.table.selectedRow < 0 else { return }
            self.onPreload(self.searchURL(q))
        }
    }

    /// One place only (the buttons along the top): more of what's there, and nothing from the search engine.
    private func lookIn(_ scope: SuggestionScope, for q: String, raw: String) {
        fetch = Task { [weak self] in
            guard let self else { return }
            var found: [Suggestion] = []
            switch scope {
            case .all: return
            case .tabs:
                // Ten, not the two the whole list shows: "more of what's there" showed only two tabs or bookmarks.
                found = LocalSuggestions.openTabs(q, in: self.openTabs(besides: self.owner), limit: 10).map(Suggestion.init(page:))
            case .bookmarks:
                found = LocalSuggestions.bookmarks(q, in: (self.owner?.space.bookmarks ?? .shared).items, limit: 10).map(Suggestion.init(page:))
            case .history:
                found = await self.history.search(q, limit: 10).map { Suggestion(page: LocalPage(source: .history, url: $0.url, title: $0.title)) }
            case .vault:
                if TheVault.shared.isOpen {
                    let lower = q.lowercased()
                    let logins = await withCheckedContinuation { (done: CheckedContinuation<[Vault.Login], Never>) in
                        AutofillWork.run({ Vault.read().logins }) { done.resume(returning: $0) }
                    }
                    guard TheVault.shared.isOpen else { return }   // locked while they were read: none are listed
                    found = logins.filter { $0.host.lowercased().contains(lower) || $0.account.lowercased().contains(lower) }.prefix(10)
                        .map { Suggestion(kind: .vault, text: "https://" + $0.host, title: $0.host, detail: $0.account) }
                } else if Vault.isSetUp {
                    found = [Suggestion(kind: .unlockVault, text: q, title: "Unlock The Vault to Search It", detail: "Your saved logins, by site and username")]
                }
            }
            guard !Task.isCancelled, self.typed == raw, self.scope == scope else { return }
            if found.isEmpty { found = [Suggestion(kind: .search, text: q)] }   // nothing there: the search is still one Return away
            self.show(found)
        }
    }

    /// How many of the search engine's suggestions to show: fewer under your own pages, so the list stays short.
    private static func searches(beside pages: [Suggestion]) -> Int { pages.isEmpty ? 7 : 5 }

    /// Up and down move through the list (the field shows the pick); Escape closes it.
    func handle(_ command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
            // "Switch to tab": the tab comes forward instead of the page opening again. A search row searches: it was
            // opened as an address, so "readme.md" chosen as a search went to https://readme.md. With nothing picked,
            // an answer at the top is copied, and in one place only (a scope) the first row opens.
            guard isShown else { return false }
            // Only rows laid out for what's typed now: a single-place search still under way showed the last one's, and
            // Return opened the first of those.
            // And for the place chosen now: just switched (Tab to History), the old "all" rows were still up, and Return opened one.
            let first = laidQuery == query && laidScope == (scope == .all ? nil : scope.title) ? items.first.flatMap { $0.kind == .answer || scope != .all ? $0 : nil } : nil
            guard let pick = selected ?? first,
                  pick.tab != nil || [.search, .answer, .vault, .unlockVault].contains(pick.kind) || selected == nil else { return false }
            open(pick)
        // Tab moves on to the next place to look (Shift-Tab back), as the buttons along the top do.
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            guard isShown else { return false }
            let all = SuggestionScope.allCases
            let step = command == #selector(NSResponder.insertTab(_:)) ? 1 : all.count - 1
            choose(all[((all.firstIndex(of: scope) ?? 0) + step) % all.count])
        // With no list up, the keys are the field's own (to the start or end of the address).
        case #selector(NSResponder.moveDown(_:)): guard isShown, !items.isEmpty else { return false }; move(1)
        case #selector(NSResponder.moveUp(_:)): guard isShown, !items.isEmpty else { return false }; move(-1)
        case #selector(NSResponder.cancelOperation(_:)):
            guard isShown else { return false }
            show(typed)
            hide()
        default: return false
        }
        return true
    }

    /// Text put in the field while you type goes through its editor: set any other way, it
    /// would end the edit.
    private func show(_ text: String) {
        if let editor = field?.currentEditor() as? NSTextView { editor.string = text } else { field?.stringValue = text }
    }

    private func move(_ delta: Int) {
        guard isShown, !items.isEmpty else { return }
        // With nothing picked, Return does what the first row says (it's lit): Down goes on to the second, and Up from
        // there comes back to what you typed.
        var next = (item(at: table.selectedRow) ?? 0) + delta
        if next < 0 { next = items.count - 1 }
        if next > 0, let row = row(of: next) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else { table.deselectAll(nil) }
        // Results still on their way stay out of a list you're choosing from: they took the highlight off your pick.
        if selected != nil { fetch?.cancel() }
        show(selected?.text ?? typed)
        (field?.currentEditor() as? NSTextView)?.moveToEndOfDocument(nil)
        // The keyboard stays in the field, so VoiceOver is told which row it's on.
        if NSWorkspace.shared.isVoiceOverEnabled, selected != nil,
           let name = table.view(atColumn: 0, row: table.selectedRow, makeIfNecessary: true)?.accessibilityLabel() ?? selected?.text {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: name, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        // Loaded ahead once you rest on a row: holding an arrow down the list doesn't build a
        // page for every row it passes.
        preloadWork?.cancel()
        let url = selected.flatMap { pick -> URL? in
            switch pick.kind {
            case .openTab: nil   // already open
            // Nothing to open: an answer's figure (it was sent to the search engine as a search, loaded ahead, from an
            // answer worked out on this Mac) or The Vault's unlock row.
            case .answer, .unlockVault: nil
            case .search: searchURL(pick.text)
            default: AddressInput.resolve(pick.text, search: searchURL)
            }
        }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.onPreload(url) } }
        preloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
    private var preloadWork: DispatchWorkItem?

    @objc private func clicked() {
        // The row clicked, not the one picked: a click on a heading opened whatever the arrows had picked.
        guard let i = item(at: table.clickedRow) else { return }
        open(items[i])
    }

    /// A row chosen: its tab comes forward (or, gone since, its page opens), a search is searched, anything else
    /// opens as typed.
    private func open(_ pick: Suggestion) {
        if let ref = pick.tab, switchTo(ref) { return }
        switch pick.kind {
        case .answer:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(pick.text, forType: .string)
            hide()
            onPreload(nil)
            owner?.notices.show(.feature("answerCopied", symbol: "doc.on.doc", title: "Copied \(pick.title)", detail: "Paste it anywhere."))
            return
        case .unlockVault:
            hide()
            let raw = typed
            TheVault.shared.whenOpen(reason: "search The Vault") { [weak self] in
                guard let self, let field = self.field, field.currentEditor() != nil else { return }
                self.model.scope = .vault
                self.update(raw)
            }
            return
        default: break
        }
        hide()
        onPick(pick.kind == .search ? searchURL(pick.text).absoluteString : pick.text)
    }

    // MARK: Open tabs and bookmarks

    /// The window this field is in.
    /// Found by its suggestions, not the field's window: in full screen the toolbar sits in a window of its own, so there
    /// was no owner (no open tabs suggested, and Personal's bookmarks in another profile's window).
    private var owner: BrowserWindowController? {
        AppDelegate.shared?.allWindows.first { $0.window != nil && $0.suggestions === self }
    }

    /// Open tabs, bookmarks and the history found, merged and ranked (see LocalSuggestions).
    private func localPages(_ q: String, history: [LocalPage]) -> [Suggestion] {
        let owner = owner
        let tabs = Prefs.bool(Prefs.suggestOpenTabs) ? LocalSuggestions.openTabs(q, in: openTabs(besides: owner)) : []
        let marks = Prefs.bool(Prefs.suggestBookmarks) ? LocalSuggestions.bookmarks(q, in: (owner?.space.bookmarks ?? .shared).items) : []
        return LocalSuggestions.merge(openTabs: tabs, bookmarks: marks, history: history).map(Suggestion.init(page:))
    }

    /// Every tab open in this profile's windows, but the one you're typing in. Private windows'
    /// tabs only from a private window, and never a private window's from a normal one.
    private func openTabs(besides owner: BrowserWindowController?) -> [LocalSuggestions.Tab] {
        guard let owner else { return [] }
        let windows = AppDelegate.shared?.allWindows.filter { $0.isPrivate == owner.isPrivate && $0.space.id == owner.space.id } ?? []
        return windows.flatMap { window -> [LocalSuggestions.Tab] in
            guard let number = window.window?.windowNumber else { return [] }
            return window.tabs.tabs.compactMap { tab in
                if window === owner && tab.id == owner.tabs.selectedID { return nil }
                let view = window.webView(for: tab.id)
                // The page it shows, not one it's on its way to: a page sending itself to your bank was offered as the bank's tab.
                guard let url = window.shownURL(view) ?? tab.url else { return nil }
                return LocalSuggestions.Tab(ref: OpenTabRef(window: number, tab: tab.id), url: url,
                                            title: view?.title.flatMap { $0.isEmpty ? nil : $0 } ?? tab.title, lastSelected: tab.lastSelected)
            }
        }
    }

    /// "Switch to tab": that window comes forward with the tab selected; the typing here ends and
    /// the field shows its page's address again.
    /// False when that tab has gone since the list was made (Return did nothing at all).
    @discardableResult
    private func switchTo(_ ref: OpenTabRef) -> Bool {
        hide()
        onPreload(nil)
        guard let target = AppDelegate.shared?.allWindows.first(where: { $0.window?.windowNumber == ref.window }),
              target.tabs.index(of: ref.tab) != nil else { return false }
        field?.window?.makeFirstResponder(nil)
        target.select(ref.tab)
        if target.window?.isMiniaturized == true { target.window?.deminiaturize(nil) }   // it could stay in the Dock
        target.window?.makeKeyAndOrderFront(nil)
        if let page = target.webView(for: ref.tab) { target.window?.makeFirstResponder(page) }
        return true
    }

    // MARK: Panel

    private func show(_ list: [Suggestion]) {
        guard let shape = anchor ?? field, let window = shape.window else { return }
        let rect = window.convertToScreen(shape.convert(shape.bounds, to: nil))
        // Only as many as fit between the field and the foot of the screen: the last ones go first.
        let room = rect.minY - 6 - ((window.screen ?? NSScreen.main)?.visibleFrame.minY ?? 0) - 8
        var list = list
        let scopeName = scope == .all ? nil : scope.title
        let chrome = Self.scopeBarHeight + (showsSiteSearch ? Self.siteSearchBarHeight : 0)
        var laid = SuggestionRow.rows(for: list, query: query, engine: engineName, scope: scopeName)
        while list.count > 1, laid.reduce(SuggestionRow.inset * 2 + chrome, { $0 + $1.height + SuggestionRow.spacing }) > room {
            list.removeLast()
            laid = SuggestionRow.rows(for: list, query: query, engine: engineName, scope: scopeName)
        }
        // The same list again (typing often gives one): the rows stay as they are.
        // Or the same list under another scope: its heading and the size of its first row differ.
        // Or for other words: the bold part of each row follows what's typed.
        if list != items || scopeName != laidScope || query != laidQuery || !isShown {
            let picked = selected
            laidScope = scopeName
            laidQuery = query
            items = list
            rows = laid
            hoveredRow = -1
            table.reloadData()
            if let picked, let i = items.firstIndex(of: picked), let row = row(of: i) { table.selectRowIndexes([row], byExtendingSelection: false) }
        }
        guard !items.isEmpty else { hide(); return }
        // The Vault's logins: kept out of screenshots and screen sharing, as The Vault's own window is.
        panel.sharingType = scope == .vault ? .none : .readOnly
        // At least wide enough to read (the field in the sidebar is narrow).
        // Wide enough for the preview beside the list where the window allows (answers show there as you type).
        let roomy = min(Self.widthWithPreview, max(window.frame.width - 24, 520))
        var frame = NSRect(x: rect.midX - max(rect.width, roomy) / 2, y: 0, width: max(rect.width, roomy), height: 0)
        // Kept on the screen: widened past a field near the screen's right edge (a narrow window there), the end of
        // every suggestion was off the screen.
        if let screen = (window.screen ?? NSScreen.main)?.visibleFrame {
            frame.size.width = min(frame.width, screen.width - 8)
            frame.origin.x = max(screen.minX + 4, min(frame.minX, screen.maxX - frame.width - 4))
        }
        // The preview beside the list, when the panel is wide enough for both (as under the toolbar's field).
        let previewing = frame.width >= Self.widthWithPreview
        previewWidth.constant = previewing ? Self.previewPaneWidth : 0
        siteSearchHeight.constant = showsSiteSearch ? Self.siteSearchBarHeight : 0
        siteSearchView?.isHidden = !showsSiteSearch
        previewView?.isHidden = !previewing
        // Measured from the table itself, so the last suggestion is never cut off.
        let listHeight = ceil(table.rect(ofRow: rows.count - 1).maxY)
        var height = Self.scopeBarHeight + listHeight + siteSearchHeight.constant + SuggestionRow.inset * 2
        if previewing { height = min(max(height, Self.previewMinHeight), max(room, height)) }
        frame.size.height = height
        frame.origin.y = rect.minY - height - 6
        if panel.frame != frame {
            panel.setFrame(frame, display: false)
            panel.contentView?.layoutSubtreeIfNeeded()
            table.sizeLastColumnToFit()
        }
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        // The window's look, not the app's: a child panel doesn't inherit it (a light list under a private window, or
        // under a toolbar a site's colour had turned dark).
        if panel.appearance?.name != window.effectiveAppearance.name { panel.appearance = window.effectiveAppearance }
        watchMoves(of: shape)
        let appearing = !isShown
        isShown = true
        refreshHighlights()
        updatePreview()
        closing += 1   // a fade-out still running mustn't put it away now
        if appearing { panel.contentView?.layoutSubtreeIfNeeded(); panel.displayIfNeeded() }   // drawn before it moves, not during
        panel.orderFront(nil)
        if appearing { Motion.glideIn(panel) } else { panel.alphaValue = 1 }
    }

    /// The field moved or changed size (the sidebar, the window, full screen): the list goes with it.
    /// What the rows were laid out for is kept: moved while a one-place search was still under way, the older rows counted
    /// as the newer words' results, and Return opened the first of them.
    func follow() {
        guard isShown else { return }
        let laidFor = (query: laidQuery, scope: laidScope)
        show(items)
        (laidQuery, laidScope) = (laidFor.query, laidFor.scope)
    }
    /// Let go with the list, as the Favourites dropdown's is: a closed window's watcher stayed with the notification
    /// centre for the rest of the session.
    nonisolated(unsafe) private var anchorWatch: NSObjectProtocol?
    deinit { if let anchorWatch { NotificationCenter.default.removeObserver(anchorWatch) } }
    private weak var watchedAnchor: NSView?
    private func watchMoves(of view: NSView) {
        guard watchedAnchor !== view else { return }
        if let anchorWatch { NotificationCenter.default.removeObserver(anchorWatch) }
        watchedAnchor = view
        view.postsFrameChangedNotifications = true
        anchorWatch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
    }

    /// Open as far as typing is concerned (it may still be fading out after closing).
    private var isShown = false
    private var closing = 0

    func hide() {
        fetch?.cancel()
        preloadWork?.cancel()
        previewWork.forEach { $0.cancel() }
        previewWork = []
        if model.scope != .all { model.scope = .all }   // the next time you type, everywhere again
        let wasShown = isShown
        isShown = false   // first: the highlight stays on the row you picked as the list fades
        table.deselectAll(nil)
        guard wasShown else { return }
        closing += 1
        let this = closing
        Motion.glideOut(panel) { [weak self] in
            guard let self, self.closing == this else { return }
            self.panel.parent?.removeChildWindow(self.panel)
            self.panel.orderOut(nil)
            // The preview's picture of the page (a snapshot of a page loaded ahead) went on being held, list put away,
            // until the next time you typed.
            if self.model.preview != SuggestionPreview() { self.model.preview = SuggestionPreview() }
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].height }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { item(at: row) != nil }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard isShown else { return }   // putting the list away clears its choice: the preview jumped to the first row as it faded
        refreshHighlights(); updatePreview()
    }

    /// Searching Wikipedia or YouTube straight away, under everything (not for an address, nor in one place only).
    private var showsSiteSearch: Bool { scope == .all && !AddressInput.isAddress(query) && !query.contains("://") }

    // MARK: Preview

    private var previewWork: [DispatchWorkItem] = []

    /// The preview shows the row Return would open; its picture comes once Head Start has the page loaded.
    private func updatePreview() {
        previewWork.forEach { $0.cancel() }
        previewWork = []
        guard previewWidth.constant > 0, let i = item(at: litRow), items.indices.contains(i) else {
            if model.preview != SuggestionPreview() { model.preview = SuggestionPreview() }
            return
        }
        let pick = items[i]
        var preview = SuggestionPreview()
        switch pick.kind {
        case .answer:
            preview.answer = pick.title
            preview.line = pick.detail
        case .search:
            preview.title = pick.text
            preview.site = engineName
            preview.line = "Return shows every result"
            preview.favicon = Favicons.shared.icon(for: searchURL(pick.text))
            preview.url = searchURL(pick.text)
        case .unlockVault:
            preview.title = pick.title
            preview.line = pick.detail
        case .vault:
            preview.title = pick.title
            preview.site = pick.detail
            preview.line = "Saved in The Vault"
            preview.url = URL(string: pick.text)
            preview.favicon = Favicons.shared.icon(for: preview.url)
        default:
            let url = pick.kind == .website ? AddressInput.resolve(pick.text, search: searchURL) : URL(string: pick.text)
            let title = BrowserWindowController.plainTitle(pick.title)
            preview.url = url
            preview.site = url?.host?.strippingWWW ?? pick.text
            preview.title = title.isEmpty ? preview.site : title
            preview.favicon = Favicons.shared.icon(for: url) ?? Favicons.placeholder
            if pick.kind == .openTab { preview.line = "Open in another tab · Return switches to it" }
            else if let url, let seen = history.entries[url.absoluteString], seen.visits > 0 {
                let when = Self.relative.localizedString(for: seen.lastVisit, relativeTo: Date())
                preview.line = seen.visits == 1 ? "Visited once, \(when)" : "Visited \(seen.visits) times, last \(when)"
            } else if pick.kind == .website { preview.line = "Return goes to this address" }
        }
        // The same page as before (the list was drawn again): what was read from it stays.
        let old = model.preview
        if old.url == preview.url, old.title == preview.title {
            preview.picture = old.picture
            preview.summary = old.summary
            preview.webAnswer = old.webAnswer
            preview.results = old.results
        }
        // A search's results are read from the page Head Start loads, which a private window never does (nor with Head
        // Start off): there it shows as a plain row, not "Looking…" for good.
        preview.isSearch = pick.kind == .search && HeadStart.enabled && !isPrivate
        if model.preview != preview { model.preview = preview }
        // What's on the page: asked again as Head Start gets further (it loads a search after a pause in typing, and a row
        // 0.3 seconds after you rest on it). A search's answer shows without clicking through.
        guard let url = preview.url, pick.kind != .vault, Self.wantsPeek(preview) else { return }
        let delays = [0.45, 1.0, 1.8, 3.0, 4.5]
        for delay in delays {
            let last = delay == delays.last
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isShown, self.model.preview.url == url, Self.wantsPeek(self.model.preview) else { return }
                    self.onPreviewPicture(url) { [weak self] peek in
                        guard let self, self.model.preview.url == url else { return }
                        var shown = self.model.preview
                        if let peek {
                            shown.picture = peek.picture
                            if !peek.summary.isEmpty { shown.summary = peek.summary }
                            shown.webAnswer = peek.answer.isEmpty ? nil : peek.answer
                            shown.results = peek.results
                        }
                        // Still nothing by the last try (the search was never loaded ahead): a plain row, not "Looking…".
                        if last, shown.isSearch, shown.results.isEmpty, shown.webAnswer == nil { shown.isSearch = false }
                        if shown != self.model.preview { self.model.preview = shown }
                    }
                }
            }
            previewWork.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// Whether the page is worth reading again: no picture yet, or a search whose results haven't come (the first read,
    /// with the page still loading, found none, and with a picture taken it was never read again).
    private static func wantsPeek(_ preview: SuggestionPreview) -> Bool {
        preview.picture == nil || (preview.isSearch && preview.results.isEmpty && preview.webAnswer == nil)
    }

    private static func symbol(_ name: String) -> NSImage { NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage() }
    private static let searchIcon = symbol("magnifyingglass")
    private static let bookmarkMark = symbol("star")
    private static let historyMark = symbol("clock")
    private static let answerIcon = symbol("equal.circle")
    private static let vaultIcon = symbol("lock")
    private static let vaultMark = symbol("key")

    /// The row Return opens: the one picked, or else the first suggestion (under a heading, when looking in one place).
    private var litRow: Int { table.selectedRow >= 0 ? table.selectedRow : rows.firstIndex { $0.item != nil } ?? 0 }

    private func hover(_ row: Int) {
        let row = item(at: row) == nil ? -1 : row
        guard row != hoveredRow else { return }
        hoveredRow = row
        refreshHighlights()
    }

    private func refreshHighlights() {
        guard isShown else { return }
        let lit = litRow
        table.enumerateAvailableRowViews { view, row in
            guard let view = view as? SuggestionRowView else { return }
            view.lit = row == lit
            view.hovering = row == hoveredRow
            // Not view(atColumn:): it asserts while the table is still building the row.
            view.subviews.lazy.compactMap { $0 as? SuggestionTopCell }.first?.takesReturn = row == lit
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = tableView.makeView(withIdentifier: SuggestionRowView.id, owner: nil) as? SuggestionRowView ?? SuggestionRowView(frame: .zero)
        view.lit = row == litRow
        view.hovering = row == hoveredRow
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        // Rows are reused as you type, not built afresh for every keystroke.
        switch rows[row] {
        case .heading(let name):
            let cell = tableView.makeView(withIdentifier: SuggestionHeadingCell.id, owner: nil) as? SuggestionHeadingCell ?? SuggestionHeadingCell()
            cell.show(name)
            return cell
        case .top(let i):
            let cell = tableView.makeView(withIdentifier: SuggestionTopCell.id, owner: nil) as? SuggestionTopCell ?? SuggestionTopCell()
            fill(cell, with: items[i])
            cell.takesReturn = row == litRow
            return cell
        case .pick(let i):
            let cell = tableView.makeView(withIdentifier: SuggestionCell.id, owner: nil) as? SuggestionCell ?? SuggestionCell()
            fill(cell, with: items[i])
            return cell
        }
    }

    private var engineName: String { (isPrivate ? SearchEngine.currentPrivate : SearchEngine.current).name }

    /// The first row: the address or the search Return opens.
    private func fill(_ cell: SuggestionTopCell, with item: Suggestion) {
        if item.kind == .answer {
            cell.show(item.title, detail: item.detail + "  ·  Return copies it", image: Self.answerIcon)
            cell.setAccessibilityLabel("\(item.detail) \(item.title). Return copies it.")
        } else if item.kind == .unlockVault {
            cell.show(item.title, detail: item.detail, image: Self.vaultIcon)
            cell.setAccessibilityLabel(item.title)
        } else if item.kind == .website {
            let site = AddressInput.resolve(item.text, search: searchURL)
            cell.show(item.text, detail: "Go to this address", image: Favicons.shared.icon(for: site) ?? Favicons.placeholder)
            cell.setAccessibilityLabel("Go to \(item.text)")
        } else {
            cell.show(item.text, detail: "Search \(engineName)", image: Self.searchIcon)
            cell.setAccessibilityLabel("Search \(engineName) for \(item.text)")
        }
    }

    private func fill(_ cell: SuggestionCell, with item: Suggestion) {
        if item.kind == .vault || item.kind == .unlockVault {
            let url = URL(string: item.text)
            let name = item.title
            cell.show(name, strong: name.range(of: query, options: .caseInsensitive).map { NSRange($0, in: name) },
                      image: item.kind == .vault ? Favicons.shared.icon(for: url) ?? Favicons.placeholder : Self.vaultIcon,
                      detail: item.detail, mark: Self.vaultMark)
            cell.setAccessibilityLabel(item.kind == .vault ? "Saved login: \(item.title), \(item.detail)" : item.title)
            return
        }
        guard item.isPage else {
            // What you've typed in grey, so what each suggestion adds stands out.
            let typed = item.text.range(of: query, options: [.caseInsensitive, .anchored])
            let added = typed.flatMap { $0.upperBound < item.text.endIndex ? NSRange($0.upperBound..., in: item.text) : nil }
            // The typed words themselves, under an address: searched for instead.
            let instead = item.text == query
            cell.show(item.text, strong: added, quietRest: true, image: Self.searchIcon, detail: instead ? "Search \(engineName)" : "")
            cell.setAccessibilityLabel(instead ? "Search \(engineName) for \(item.text)" : item.text)
            return
        }
        let url = URL(string: item.text)
        let host = url?.host?.strippingWWW ?? item.text
        // The title made plain: a page's marks that turn text round ran on into the site after it, so "\u{202E}moc.knab"
        // from evil.com read "moc.live — bank.com" (and VoiceOver read it so too).
        let title = BrowserWindowController.plainTitle(item.title)
        let name = title.isEmpty ? host : title
        let switches = item.kind == .openTab
        cell.show(name, strong: name.range(of: query, options: .caseInsensitive).map { NSRange($0, in: name) },
                  image: Favicons.shared.icon(for: url) ?? Favicons.placeholder,
                  detail: switches || title.isEmpty ? "" : host,
                  mark: switches ? nil : item.kind == .bookmark ? Self.bookmarkMark : Self.historyMark, switches: switches)
        let place = title.isEmpty ? host : "\(title), \(host)"
        cell.setAccessibilityLabel(switches ? "Switch to tab: \(place)" : item.kind == .bookmark ? "Bookmark: \(place)" : "History: \(place)")
    }

    /// Suggestions go without cookies or a cache, so the search engine can't tie your typing to you.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private static func fetchSuggestions(_ q: String) async -> [String] {
        guard let url = SearchEngine.current.suggestionURL(q) else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        guard let (data, _) = try? await session.data(for: request) else { return [] }
        return SearchEngine.parseSuggestions(data)
    }
}

/// Head Start: the page you're about to open loads in the background, so it's there the moment
/// you press Return. One page at a time, muted, with no pop-ups, downloads or dialogs, and let
/// go after 30 seconds if you don't open it.
@MainActor
final class HeadStart: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var view: WKWebView?
    private var url: URL?
    private var expiry: DispatchWorkItem?
    /// Loads seen for the page at `url`, and those of the earlier page in a reused view, whose
    /// late callbacks (a cancelled load failing, say) mustn't count for the new address.
    private var seen: [WKNavigation] = []
    private var stale: [WKNavigation] = []
    /// The view was reused, and whether the page at `url` has since replaced the earlier one,
    /// with the earlier one gone from its history.
    private var reused = false
    private var historyClean = false
    /// The website data the view was made with: a view is only reused for the same.
    private var viewStore: WKWebsiteDataStore?
    /// Kept a while on the start page (minutes), not just for a hover (seconds).
    private(set) var isLongLived = false
    /// The page has finished loading ahead (not just started).
    private(set) var isFinished = false
    /// A page has arrived in the view for `url`, and whether it's now on its way to another one: its address is
    /// already the next page's then, while the one drawn is still the last.
    private var committed = false, movingOn = false
    /// The tab whose history the page was given, and the page that tab was showing then: it can only take that tab's
    /// place while the tab is still there.
    private var seededFor: (tab: TabID, item: ObjectIdentifier)?

    static var enabled: Bool { Prefs.bool(Prefs.preloadPages) && PerformanceMode.current.headStart && Live.isOn("headStart") }

    /// Off in private windows: a page loaded ahead would use the normal website data.
    var isOff = false
    /// A profile window's own website data: pages it loads ahead are signed in as that profile.
    var store: WKWebsiteDataStore?

    /// `from`: the tab it would open in, when that tab shows a page. The page loads behind that tab's own history, so
    /// it can take the tab's place the moment it's opened, with Back still going where it went.
    func preload(_ target: URL?, size: NSSize, lifetime: TimeInterval = 30, from tab: (id: TabID, view: WKWebView)? = nil) {
        guard Self.enabled, !isOff, let target, Live.isOn("headStart", host: target.host), ["http", "https"].contains(target.scheme?.lowercased() ?? ""),
              !PageRules.hasSideEffects(target),
              // Never ahead of a warning you'd be shown: look-alike sites and plain HTTP.
              target.scheme?.lowercased() == "https", Lookalike.check(host: target.host ?? "") == nil else { discard(); return }
        let seed = tab.flatMap { tab in tab.view.backForwardList.currentItem.map { (tab: tab.id, item: ObjectIdentifier($0)) } }
        if let url, PageRules.same(url, target), seededFor?.tab == seed?.tab, seededFor?.item == seed?.item {
            // Asked again for longer (the start page's pick, after a rest on its tile had loaded it): kept that long, as the
            // start page's. It kept the hover's 30 seconds, and leaving the next tile let it go.
            if lifetime > 30, !isLongLived {
                isLongLived = true
                expiry?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.discard() }
                expiry = work
                DispatchQueue.main.asyncAfter(deadline: .now() + lifetime, execute: work)
            }
            return
        }
        let frame = NSRect(origin: .zero, size: size.width > 100 ? size : NSSize(width: 1280, height: 800))
        let webView: WKWebView
        if let old = view, viewStore === store, old.backForwardList.responds(to: Self.clearHistory) {
            // The view already made for this window's website data loads the new page instead:
            // closing it and making another (with a new page process) after every typing pause,
            // resting row and Favourites hover was most of Head Start's cost.
            expiry?.cancel()
            old.stopLoading()
            WebViewFactory.apply(old.configuration.preferences)   // Settings may have changed since
            old.isInspectable = Prefs.bool(Prefs.developerFeatures)
            let zoom = Prefs.double(Prefs.defaultZoom)
            old.pageZoom = zoom > 0 ? zoom : 1
            old.frame = frame
            webView = old
            // Every earlier page's, not only the last one's: reused twice in quick succession (arrows down the list),
            // the first page's late "cancelled" counted as the newest page failing, and it was let go.
            stale = Array((stale + seen).suffix(16)); reused = true
        } else {
            discard()
            webView = WebViewFactory.make(store: store)
            webView.frame = frame
            webView.navigationDelegate = self
            webView.uiDelegate = self
            viewStore = store
            stale = []; reused = false
        }
        WebKitExtras.setMuted(true, webView)
        webView.setAllMediaPlaybackSuspended(true)
        ContentBlocker.shared.update(webView.configuration.userContentController, forHost: target.host)
        // The tab's history first, so the page loads after it as if opened there. (Loading at once replaces the
        // history's own reload of the tab's page before it fetches anything.)
        seededFor = nil
        if let tab, let seed, let state = tab.view.interactionState {
            webView.interactionState = state
            seededFor = seed
        }
        // Only this load's own callbacks count: the earlier page's (cancelled) load mustn't
        // report ready or failed for the new address.
        seen = webView.load(URLRequest(url: target)).map { [$0] } ?? []
        historyClean = seededFor != nil   // its history is the tab's now, not the earlier page's: nothing to clear
        isFinished = false; committed = false; movingOn = false
        view = webView; url = target; isLongLived = lifetime > 30
        let work = DispatchWorkItem { [weak self] in self?.discard() }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime, execute: work)
    }

    /// Head Start has this address loaded (or loading) ahead.
    func holds(_ target: URL) -> Bool {
        guard let view, let url else { return false }
        return PageRules.same(url, target) || !movingOn && view.url.map { PageRules.same($0, target) } == true
    }

    /// The page loaded ahead for this address, for the preview beside the live search results: a small picture of it,
    /// its own description of itself and, for a search, the answer at the top and the first few results. Read from the
    /// page Head Start already has (nothing more is fetched), in a world of Ufolio's own so the page's scripts can't
    /// answer in its place. Nil until it has drawn, or for another page.
    func peek(at target: URL, then done: @escaping @MainActor (PagePeek?) -> Void) {
        guard let view, holds(target), isFinished || view.estimatedProgress > 0.6 else { done(nil); return }
        let shot = WKSnapshotConfiguration()
        shot.snapshotWidth = 480
        shot.afterScreenUpdates = false
        view.takeSnapshot(with: shot) { [weak self, weak view] image, _ in
            MainActor.assumeIsolated {
                // Read without a picture too: a search's answer and results are words, and a page not yet drawn gave
                // neither.
                guard let self, let view else { done(nil); return }
                view.evaluateJavaScript(PagePeek.script, in: nil, in: .defaultClient) { result in
                    MainActor.assumeIsolated {
                        var peek = PagePeek.read(((try? result.get()) as? String) ?? "")
                        // Moved on to another site since (a "!bang" or "I'm feeling lucky" search, a redirect): that site's
                        // page could dress its own links up as the engine's answer and results, shown under the engine's name.
                        if self.movingOn || view.url?.host?.lowercased() != target.host?.lowercased() { peek.answer = ""; peek.results = [] }
                        peek.picture = image
                        done(peek)
                    }
                }
            }
        }
    }

    /// The page loaded ahead for this address, handed over to take `tab`'s place (it's no longer Head Start's): loaded
    /// behind that tab's history, or the tab is empty. Nil if it was loaded for another tab, or the tab has moved on.
    func take(_ target: URL, tab id: TabID?, showing current: WKWebView?) -> WKWebView? {
        // Not one on its way to another page: the tab took that page's address as the one on screen, so a page that sent
        // itself to "bank.com:81" (a port that never answers) stood there as bank.com, padlock and all. Nor a reused
        // view still showing the page before.
        guard let view, let url, !movingOn, committed || !reused,
              PageRules.same(url, target) || view.url.map({ PageRules.same($0, target) }) == true else { return nil }
        if let seededFor {
            guard seededFor.tab == id, current?.backForwardList.currentItem.map(ObjectIdentifier.init) == seededFor.item else { return nil }
        } else {
            guard current?.url == nil || current?.backForwardList.currentItem == nil else { return nil }
            // A reused view must not bring the earlier page into the tab's Back list: until the new
            // page has replaced it (and it's gone from the history), the tab loads the page itself.
            guard !reused || historyClean else { return nil }
        }
        self.view = nil; self.url = nil; seen = []; stale = []; seededFor = nil; expiry?.cancel()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        WebKitExtras.setMuted(false, view)
        view.setAllMediaPlaybackSuspended(false)
        return view
    }

    func discard() {
        expiry?.cancel()
        guard let view else { return }
        self.view = nil; url = nil; seen = []; stale = []; seededFor = nil
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
        WebKitExtras.close(view)
    }

    /// Lets go of a page loaded for a hover, but not one kept for the start page.
    func discardShortLived() { if !isLongLived { discard() } }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A page that moves on once loaded (a script or meta redirect) isn't ready until its last page is.
        guard webView === view, !isStale(navigation), url != nil, !webView.isLoading else { return }
        isFinished = true
    }

    // Once the new page is in, the earlier one (in a reused view) goes from its history and
    // back-forward cache, so it neither holds memory nor turns up behind Back if opened. Only
    // the first time: later entries are the new page's own, as in a fresh view.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === view, !isStale(navigation) else { return }
        committed = true; movingOn = false
        guard reused, !historyClean else { return }
        let list = webView.backForwardList
        if list.backItem != nil || list.forwardItem != nil { list.perform(Self.clearHistory) }
        historyClean = list.backItem == nil && list.forwardItem == nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if webView === view, !isStale(navigation) { movingOn = committed }
        if webView === view, let navigation, !isStale(navigation), !seen.contains(where: { $0 === navigation }) {
            seen.append(navigation)
            isFinished = false   // moving on to another page: not ready until that one has loaded
        }
    }

    private func isStale(_ navigation: WKNavigation?) -> Bool {
        guard let navigation else { return false }
        return stale.contains { $0 === navigation }
    }

    /// WebKit's own: clears a history but for the current page. A view is only reused if it has it.
    private static let clearHistory = NSSelectorFromString("_clear")

    // A page loading ahead stays in its place: no other schemes, downloads, pop-ups or dialogs.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        // A link its script clicks for a new tab: it never opens, and isn't this page going anywhere (the page took the
        // other site's Force Field rules, or was thrown away for it).
        guard action.targetFrame != nil else { return decisionHandler(.cancel, preferences) }
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        // Nor on to plain http or a look-alike site (a redirect, a script): only the tab itself asks about those, and
        // such a page took the tab's place unwarned. (Not its history's own pages, which the tab has been to.)
        let unasked = mainFrame && action.navigationType != .backForward
            && (scheme == "http" || Lookalike.check(host: action.request.url?.host ?? "") != nil)
        // Nor a download (an <a download> its script clicks): WebKit turns an allowed one into a download, started by a
        // page you'd only rested on.
        let ok = ["http", "https", "about", "blob", "data"].contains(scheme) && !unasked && !action.shouldPerformDownload
        if !ok, mainFrame { discard() }
        // Each page it moves on to has its own site's Force Field rules, as a tab's does: a redirect kept the first
        // site's (one with Force Field off sent you on to another, loaded unprotected, and the tab took it over so).
        if ok, mainFrame { ContentBlocker.shared.update(webView.configuration.userContentController, forHost: action.request.url?.host) }
        // The site's Force Field "Block all" scripts too, as the tab itself would: a page loaded ahead and handed over
        // had run its scripts on a site set to block them.
        let host = (action.targetFrame?.isMainFrame ?? true) ? action.request.url?.host : webView.url?.host
        let blocked = host.map { !ContentBlocker.shared.isShieldsDown($0, privately: false)
            && ShieldSettings.shared.effective(for: $0, privately: false).scripts == .blockAll } ?? false
        preferences.allowsContentJavaScript = Prefs.bool(Prefs.javaScript) && !blocked
        decisionHandler(ok ? .allow : .cancel, preferences)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        // A file the server sends as an attachment too, as the tab itself treats it: loaded ahead it was shown as a page,
        // and opening it put the file's text in the tab instead of downloading it.
        let attachment = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") ?? false
        if response.isForMainFrame, !response.canShowMIMEType || attachment { discard(); decisionHandler(.cancel); return }
        if response.isForMainFrame { LinkWarmupHandler.shared.pageAnswered(response.response, in: webView) }   // its links, once a tab takes it
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // The earlier page's load, cancelled when a reused view moved on, isn't this one failing.
        guard webView === view, !isStale(navigation) else { return }
        discard()
    }
    /// A site that asks for a name and password: only the tab itself can ask you. Loaded ahead it was turned away, and
    /// opening it showed the site's "unauthorised" page with no sign-in. (One you've signed in to has its answer ready.)
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let asks = [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM]
            .contains(challenge.protectionSpace.authenticationMethod)
        guard asks, challenge.proposedCredential == nil || challenge.previousFailureCount > 0 else {
            return completionHandler(.performDefaultHandling, nil)
        }
        completionHandler(.cancelAuthenticationChallenge, nil)
        if webView === view { discard() }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { discard() }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) { completionHandler() }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) { completionHandler(false) }
    /// The camera and microphone: never for a page only loaded ahead. Left to WebKit, it asks in its own prompt, past
    /// Settings › Websites, for a page you'd only rested on or were still typing.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
}

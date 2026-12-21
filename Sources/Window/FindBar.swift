import AppKit
import WebKit

/// Edit › Find (⌘F): a slim bar under the toolbar, as in Safari: a search field, how many
/// matches the page has, Previous and Next, and Done. Return finds the next match, ⇧Return the
/// previous; Esc or Done puts it away. WebKit highlights each match and scrolls to it.
@MainActor
final class FindBar: NSView, NSSearchFieldDelegate {
    let field = NSSearchField()
    private let count = NSTextField(labelWithString: "")
    private let arrows = NSSegmentedControl()
    /// The page to search (the window's selected tab).
    var webView: () -> WKWebView? = { nil }
    /// Done or Esc.
    var onClose: () -> Void = {}
    private var countWork: DispatchWorkItem?
    /// What WebKit's own search said for the text last looked for. It searches every frame, the
    /// count only the page's own text: a match inside an embedded frame read "Not found".
    private var webKitFound: (text: String, found: Bool)?
    /// A match Find selected is still the page's selection: emptying the field clears only that,
    /// never text you'd selected yourself.
    private var findSelected = false
    /// What the count shown was counted for.
    private var counted: (text: String, page: ObjectIdentifier, url: URL?)?
    /// The page searched going somewhere else: the count was the last page's, and stayed up over the new one.
    private var pageWatch: NSKeyValueObservation?
    /// Counts each time what was found is let go of: an answer still on its way from the page before is dropped (it put
    /// that page's count back in the bar).
    private var round = 0
    /// The words last looked for.
    private var searched = ""

    /// What the bar says it found, which VoiceOver says too (the keyboard stays in the field, so it never came to it).
    private func tell(_ text: String) {
        guard count.stringValue != text else { return }
        count.stringValue = text
        guard NSWorkspace.shared.isVoiceOverEnabled, window?.isKeyWindow == true else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 36))
        field.placeholderString = "Find on Page"
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(search)
        field.controlSize = .regular
        count.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        count.textColor = .secondaryLabelColor
        count.alignment = .right
        arrows.segmentCount = 2
        arrows.trackingMode = .momentary
        arrows.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous Match"), forSegment: 0)
        arrows.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next Match"), forSegment: 1)
        arrows.setToolTip("Previous Match", forSegment: 0)
        arrows.setToolTip("Next Match", forSegment: 1)
        arrows.target = self
        arrows.action = #selector(arrowClicked)
        let done = UfolioButton(title: "Done", target: self, action: #selector(close))
        let row = NSStackView(views: [count, arrows, field, done])
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.widthAnchor.constraint(equalToConstant: 260),
            count.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find on Page")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Next (`backwards: false`) or previous match of what's typed.
    func find(backwards: Bool = false) {
        let text = field.stringValue
        guard !text.isEmpty, let webView = webView() else {
            count.stringValue = ""
            webKitFound = nil
            counted = nil
            // Emptied: the last match is no longer highlighted (it stayed selected, as if still found).
            if findSelected {
                findSelected = false
                webView()?.evaluateJavaScript("window.getSelection && window.getSelection().removeAllRanges()", in: nil, in: .defaultClient) { _ in }
            }
            return
        }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true
        let searchedPage = webView.url.map(Self.withoutFragment)
        pageWatch = webView.observe(\.url) { [weak self] page, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Another page: Find's match went with the last one, and closing Find then cleared what you'd selected since.
                if page.url.map(Self.withoutFragment) != searchedPage { self.findSelected = false }
                if let counted = self.counted, page.url != counted.url { self.forgetCount() }
            }
        }
        // Other words than last time: looked for from the match it stands on, not after it. Typing "apple" found the first
        // "a", then "ap" after that, and went past the first apple on the page.
        if findSelected, searched != text {
            webView.evaluateJavaScript("(function(){var s=window.getSelection&&window.getSelection();if(s&&s.rangeCount)s.collapseToStart()})()", in: nil, in: .defaultClient) { _ in }
        }
        searched = text
        let this = round
        webView.find(text, configuration: config) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, self.round == this, self.field.stringValue == text else { return }
                self.webKitFound = (text, result.matchFound)
                if result.matchFound { self.findSelected = true }
                if !result.matchFound { self.tell("Not found") }
                else if self.count.stringValue == "Not found" { self.tell("Found") }
            }
        }
        countMatches(text, in: webView)
    }

    /// "12 matches": counted in the page's text a moment after you stop typing.
    private func countMatches(_ text: String, in webView: WKWebView) {
        // Next and Previous (Return, ⌘G) on the same words, same page: the count stands. Each press read the whole
        // page's text again, laying out a long page every time.
        if let counted, counted.text == text, counted.page == ObjectIdentifier(webView), counted.url == webView.url,
           !count.stringValue.isEmpty { return }
        countWork?.cancel()
        let this = round
        let work = DispatchWorkItem { [weak self, weak webView] in
            let script = "(function(q){var t=(document.body&&document.body.innerText||'').toLowerCase();var n=0,i=0;q=q.toLowerCase();while((i=t.indexOf(q,i))!==-1){n++;i+=q.length;if(n>9999)break}return n})(q)"
            // In Ufolio's own script world: in the page's, a page could patch its string functions
            // and read every word you look for.
            webView?.callAsyncJavaScript("return " + script, arguments: ["q": text], in: nil, in: .defaultClient) { result in
                MainActor.assumeIsolated {
                    guard let self, self.round == this, self.field.stringValue == text, let n = try? result.get() as? Int else { return }
                    if let webView { self.counted = (text, ObjectIdentifier(webView), webView.url) }
                    // Only a count that agrees with WebKit's search is shown: otherwise just whether it found it.
                    let webKit = self.webKitFound.flatMap { $0.text == text ? $0.found : nil }
                    if webKit == false { self.tell("Not found"); return }
                    if n == 0 { self.tell(webKit == true ? "Found" : "Not found"); return }
                    // The count stops at 10,000: it said exactly "10,000 matches" for a page with far more.
                    self.tell(n == 1 ? "1 match" : n > 9999 ? "Over 9,999 matches" : "\(n.formatted()) matches")
                }
            }
        }
        countWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Edit › Use Selection for Find (⌘E).
    func useSelection() {
        // Only its start comes back: a whole long page selected (⌘A, then ⌘E) came across in full, megabytes of text split
        // into words on the main thread, to keep 200 characters of it.
        webView()?.evaluateJavaScript("String(window.getSelection()).slice(0, 2000)", in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                // On one line: a selection across lines carried its line breaks into the field, and was never found.
                guard let self, let raw = try? result.get() as? String else { return }
                let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard !text.isEmpty else { NSSound.beep(); return }
                self.field.stringValue = String(text.prefix(200))
                self.find()
            }
        }
    }

    @objc private func search() {
        // Not mid-way through a word being composed (Japanese, Chinese): each half-made word was searched for.
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
        find()
    }
    @objc private func arrowClicked() { find(backwards: arrows.selectedSegment == 0) }
    @objc func close() {
        forgetCount()
        // Only the match Find selected goes, from the page Find searched (Reader's, when it's up): closing it cleared
        // whatever you'd selected yourself, and with Reader up the hidden page's instead of the highlight you saw.
        if findSelected {
            webView()?.evaluateJavaScript("window.getSelection && window.getSelection().removeAllRanges()", in: nil, in: .defaultClient) { _ in }
        }
        findSelected = false
        onClose()
    }

    /// Another tab came to the front: what was found was that tab's (its selection stays there).
    func forgetFound() {
        forgetCount()
        findSelected = false
    }

    private static func withoutFragment(_ url: URL) -> String {
        url.absoluteString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? url.absoluteString
    }

    private func forgetCount() {
        round += 1
        pageWatch = nil
        countWork?.cancel()
        count.stringValue = ""
        webKitFound = nil
        counted = nil
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            find(backwards: NSEvent.modifierFlags.contains(.shift)); return true
        case #selector(NSResponder.cancelOperation(_:)):
            close(); return true
        default: return false
        }
    }
}

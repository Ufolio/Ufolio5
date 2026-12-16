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
        arrows.setToolTip("Previous Match (⇧⌘G)", forSegment: 0)
        arrows.setToolTip("Next Match (⌘G)", forSegment: 1)
        arrows.target = self
        arrows.action = #selector(arrowClicked)
        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.bezelStyle = .push
        done.controlSize = .regular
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
            // Emptied: the last match is no longer highlighted (it stayed selected, as if still found).
            webView()?.evaluateJavaScript("window.getSelection && window.getSelection().removeAllRanges()", in: nil, in: .defaultClient) { _ in }
            return
        }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true
        webView.find(text, configuration: config) { [weak self] result in
            MainActor.assumeIsolated { if !result.matchFound { self?.count.stringValue = "Not found" } }
        }
        countMatches(text, in: webView)
    }

    /// "12 matches": counted in the page's text a moment after you stop typing.
    private func countMatches(_ text: String, in webView: WKWebView) {
        countWork?.cancel()
        let work = DispatchWorkItem { [weak self, weak webView] in
            let script = "(function(q){var t=(document.body&&document.body.innerText||'').toLowerCase();var n=0,i=0;q=q.toLowerCase();while((i=t.indexOf(q,i))!==-1){n++;i+=q.length;if(n>9999)break}return n})(q)"
            // In Ufolio's own script world: in the page's, a page could patch its string functions
            // and read every word you look for.
            webView?.callAsyncJavaScript("return " + script, arguments: ["q": text], in: nil, in: .defaultClient) { result in
                MainActor.assumeIsolated {
                    guard let self, self.field.stringValue == text, let n = try? result.get() as? Int else { return }
                    self.count.stringValue = n == 0 ? "Not found" : n == 1 ? "1 match" : "\(n.formatted()) matches"
                }
            }
        }
        countWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Edit › Use Selection for Find (⌘E).
    func useSelection() {
        webView()?.evaluateJavaScript("window.getSelection().toString()", in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, let text = try? result.get() as? String, !text.isEmpty else { return }
                self.field.stringValue = String(text.prefix(200))
                self.find()
            }
        }
    }

    @objc private func search() { find() }
    @objc private func arrowClicked() { find(backwards: arrows.selectedSegment == 0) }
    @objc func close() { countWork?.cancel(); count.stringValue = ""; onClose() }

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

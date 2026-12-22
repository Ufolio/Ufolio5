import AppKit
import Combine
import SwiftUI
import WebKit

/// Reader (View › Show Reader, ⇧⌘R): the article on the page, on its own, as Safari's Reader shows it. Its words,
/// headings, pictures and links are copied out (nothing else: no scripts, ads, menus or pop-ups), into a quiet page of
/// Ufolio's own with your choice of size, typeface and colours. It shows over the tab until you leave the page,
/// press Escape or ⇧⌘R, and comes back with the tab while you're still on that page.
enum ReaderExtract {
    /// Run in Ufolio's own script world: finds the block with the most paragraph text and rebuilds it from a short list
    /// of plain elements, every word and address escaped (the reader page also refuses any script, frame or font).
    static let script = #"""
    return (function () {
      function esc(t) { return String(t).replace(/[&<>"]/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]; }); }
      function meta(sel) { var m = document.querySelector(sel); return m ? (m.getAttribute('content') || m.textContent || '').trim() : ''; }
      var SKIP = 'script,style,noscript,iframe,form,nav,footer,aside,button,input,select,textarea,svg,canvas,video,audio,object,embed,dialog,[role=navigation],[role=banner],[role=complementary],[role=dialog],[aria-hidden=true],[hidden],.ad,.ads,.advert,.advertisement,.share,.social,.related,.comments,.newsletter,.promo,.subscribe,.cookie,.paywall';
      function paragraphScore(el) {
        var s = 0;
        var ps = el.querySelectorAll(':scope > p, :scope > div > p, :scope > section > p, :scope > div > div > p');
        for (var i = 0; i < ps.length; i++) { var n = ps[i].textContent.trim().length; if (n > 40) s += n + (n > 120 ? 120 : 0); }
        return s;
      }
      var best = null, bestScore = 0;
      var candidates = document.querySelectorAll('article, main, [role=main], [itemprop=articleBody], section, div');
      for (var i = 0; i < candidates.length && i < 4000; i++) {
        var c = candidates[i];
        if (c.closest('nav, footer, aside')) continue;
        var s = paragraphScore(c) * (c.tagName === 'ARTICLE' || c.getAttribute('itemprop') === 'articleBody' ? 1.35 : 1);
        if (s > bestScore) { best = c; bestScore = s; }
      }
      if (!best || bestScore < 600) return null;
      var KEEP = { P: 1, H2: 1, H3: 1, H4: 1, H5: 1, H6: 1, UL: 1, OL: 1, LI: 1, BLOCKQUOTE: 1, PRE: 1, CODE: 1, EM: 1, I: 1, STRONG: 1, B: 1,
                   FIGURE: 1, FIGCAPTION: 1, TABLE: 1, THEAD: 1, TBODY: 1, TR: 1, TD: 1, TH: 1, SUP: 1, SUB: 1, DL: 1, DT: 1, DD: 1 };
      // A page of tens of megabytes of text came across whole, was read on the main thread and set out again: what
      // fits a very long article is kept, and the rest left (as Reader leaves out a page's menus).
      var words = 0, room = 1500000;
      // Footnotes and contents: links to a place inside the article go there, in Reader. They loaded the page instead,
      // and threw you out of Reader. One to somewhere Reader leaves out is plain text.
      var here = location.href.split('#')[0], places = Object.create(null);
      function place(a) {
        if (!(a instanceof HTMLAnchorElement)) return null;   // an SVG link's href isn't a string, and Reader threw
        if ((a.href || '').indexOf('#') < 0 || a.href.split('#')[0] !== here) return null;
        var id = a.hash.slice(1); try { id = decodeURIComponent(id); } catch (e) {}
        return id;
      }
      best.querySelectorAll('a[href*="#"]').forEach(function (a) {
        var id = place(a), to = id && (document.getElementById(id) || document.getElementsByName(id)[0]);
        if (to && best.contains(to)) places[id] = 1;
      });
      function walk(n) {
        var s = part(n), id = n.nodeType === 1 && (n.id || n.getAttribute('name'));
        return id && places[id] ? '<a id="' + esc(id) + '"></a>' + s : s;
      }
      function part(n) {
        if (room <= 0) return '';
        if (n.nodeType === 3) {
          var text = n.nodeValue.length > room ? n.nodeValue.slice(0, room) : n.nodeValue;
          room -= text.length;
          // Chinese and Japanese have no spaces between words: each sentence counted as one, so a long article was a
          // "1 min read". About two characters to a word there.
          var cjk = (text.match(/[\u3040-\u30ff\u3400-\u9fff]/g) || []).length;
          words += cjk / 2 + (text.replace(/[\u3040-\u30ff\u3400-\u9fff]/g, ' ').match(/\S+/g) || []).length;
          return esc(text);
        }
        if (n.nodeType !== 1 || n.matches(SKIP)) return '';
        var st = getComputedStyle(n);
        if (st.display === 'none' || st.visibility === 'hidden' || st.position === 'fixed') return '';
        var tag = n.tagName;
        if (tag === 'IMG') {
          var src = n.currentSrc || n.src || '';
          if (!/^https?:/i.test(src) || (n.naturalWidth && n.naturalWidth < 100) || (n.width && n.width < 60)) return '';
          return '<img src="' + esc(src) + '" alt="' + esc(n.alt || '') + '">';
        }
        if (tag === 'BR') return '<br>';
        if (tag === 'HR') return '<hr>';
        var inner = '';
        for (var k = 0; k < n.childNodes.length; k++) inner += walk(n.childNodes[k]);
        if (tag === 'A') {
          var h = n.href || '', to = place(n);
          if (to !== null) return to && places[to] && inner.trim() ? '<a href="#' + esc(encodeURIComponent(to)) + '">' + inner + '</a>' : inner;
          return /^https?:/i.test(h) && inner.trim() ? '<a href="' + esc(h) + '">' + inner + '</a>' : inner; }
        if (tag === 'H1') return '<h2>' + inner + '</h2>';
        if (KEEP[tag]) { if (!inner.trim() && tag !== 'TD' && tag !== 'TH') return ''; var t = tag.toLowerCase(); return '<' + t + '>' + inner + '</' + t + '>'; }
        if (/^(DIV|SECTION|ARTICLE|MAIN|HEADER)$/.test(tag)) return inner + '\n';
        return inner;
      }
      var html = walk(best);
      var title = meta('meta[property="og:title"]') || (document.querySelector('h1') || {}).textContent || document.title || '';
      title = title.trim().slice(0, 1000);
      // The article's own heading, when it opens the text, isn't shown twice.
      var first = html.match(/^\s*<h2>([\s\S]*?)<\/h2>/);
      // Every escape esc() makes is undone (only &amp; was: a title with a quote or < in it was shown twice).
      if (first && first[1].replace(/<[^>]+>/g, '').replace(/&quot;/g, '"').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&').trim() === title) html = html.slice(first[0].length);
      var byline = meta('meta[name="author"]') || meta('[rel=author]') || meta('[itemprop=author] [itemprop=name]') || meta('[itemprop=author]') || meta('.byline');
      return JSON.stringify({
        title: title, byline: byline.slice(0, 120), site: (meta('meta[property="og:site_name"]') || location.hostname.replace(/^www\./, '')).slice(0, 200),
        html: html, words: Math.round(words), lang: (document.documentElement.lang || '').slice(0, 40),
        rtl: getComputedStyle(best).direction === 'rtl'
      });
    })();
    """#
}

struct ReaderArticle: Decodable {
    let title: String
    let byline: String
    let site: String
    let html: String
    let words: Int
    let lang: String
    /// Read from right to left (Arabic, Hebrew): it was set out from the left.
    let rtl: Bool
}

/// Your Reader choices, kept for every article.
@MainActor
final class ReaderStyle: ObservableObject {
    enum Theme: String, CaseIterable { case auto, light, sepia, dark }
    static let shared = ReaderStyle()
    static let sizes: [Int] = [15, 17, 19, 21, 24, 28, 32]

    @Published var size: Int { didSet { UserDefaults.standard.set(size, forKey: "readerSize") } }
    @Published var theme: Theme { didSet { UserDefaults.standard.set(theme.rawValue, forKey: "readerTheme") } }
    @Published var serif: Bool { didSet { UserDefaults.standard.set(serif, forKey: "readerSerif") } }

    private init() {
        let d = UserDefaults.standard
        size = Self.sizes.contains(d.integer(forKey: "readerSize")) ? d.integer(forKey: "readerSize") : 19
        theme = Theme(rawValue: d.string(forKey: "readerTheme") ?? "") ?? .auto
        serif = d.object(forKey: "readerSerif") as? Bool ?? true
    }

    func bigger() { if let i = Self.sizes.firstIndex(of: size), i + 1 < Self.sizes.count { size = Self.sizes[i + 1] } }
    func smaller() { if let i = Self.sizes.firstIndex(of: size), i > 0 { size = Self.sizes[i - 1] } }
}

/// The article on a page of Ufolio's own, with its controls floating at the top.
@MainActor
final class ReaderView: NSView, WKNavigationDelegate {
    let pageURL: URL
    /// The article's page (Find searches it while Reader shows).
    let web: WKWebView
    private var styleWatch: Any?
    private let article: ReaderArticle
    private var setOutAgain = false
    var onOpenLink: (URL, _ newTab: Bool) -> Void = { _, _ in }
    var onClose: () -> Void = {}

    init(article: ReaderArticle, pageURL: URL) {
        self.pageURL = pageURL
        self.article = article
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()   // pictures load without cookies, and leave nothing behind
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.isElementFullscreenEnabled = false
        web = WKWebView(frame: .zero, configuration: config)
        super.init(frame: .zero)
        wantsLayer = true
        web.navigationDelegate = self
        web.allowsMagnification = true
        web.setValue(false, forKey: "drawsBackground")
        web.translatesAutoresizingMaskIntoConstraints = false
        addSubview(web)
        let controls = NSHostingView(rootView: ReaderControls(style: .shared, close: { [weak self] in self?.onClose() }).brandTint())
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: leadingAnchor), web.trailingAnchor.constraint(equalTo: trailingAnchor),
            web.topAnchor.constraint(equalTo: topAnchor), web.bottomAnchor.constraint(equalTo: bottomAnchor),
            controls.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        ])
        web.loadHTMLString(Self.page(article, url: pageURL, style: .shared), baseURL: nil)
        styleWatch = ReaderStyle.shared.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.applyStyle() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { window?.makeFirstResponder(web) }
    }

    override func cancelOperation(_ sender: Any?) { onClose() }

    /// macOS ended its page process (short of memory, say): the article is set out again, once (it was left blank). Ended
    /// again, it's the article's doing: Reader closes, back to the page.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !setOutAgain else { onClose(); return }
        setOutAgain = true
        webView.loadHTMLString(Self.page(article, url: pageURL, style: .shared), baseURL: nil)
    }

    /// Size, typeface and colours changed: set on the page as it is (it keeps your place).
    private func applyStyle() {
        let s = ReaderStyle.shared
        web.evaluateJavaScript("""
        document.documentElement.dataset.theme='\(s.theme.rawValue)';document.documentElement.dataset.font='\(s.serif ? "serif" : "sans")';\
        document.documentElement.style.setProperty('--fs','\(s.size)px');
        """)
    }

    // Links open in the tab (⌘-click: a new tab), leaving Reader; nothing else navigates.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // To a footnote or back, within the article. (WebKit asks about "about:blank%23note", which has no fragment.)
        if action.navigationType == .linkActivated, action.request.url?.scheme == "about" {
            decisionHandler(.allow)
            return
        }
        guard action.navigationType == .other, action.request.url?.scheme == "about" || action.request.url == nil else {
            decisionHandler(.cancel)
            if let url = action.request.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                onOpenLink(url, action.modifierFlags.contains(.command) || action.buttonNumber == 2 || action.buttonNumber == 4)   // 4: the middle button, as WebKit numbers them
            }
            return
        }
        decisionHandler(.allow)
    }

    private static func escape(_ s: String) -> String { PageError.escaped(s) }

    private static func page(_ a: ReaderArticle, url: URL, style: ReaderStyle) -> String {
        let minutes = max(1, Int((Double(a.words) / 230).rounded()))
        let meta = [a.byline.isEmpty ? nil : escape(a.byline), "\(minutes) min read"].compactMap { $0 }.joined(separator: " · ")
        let lang = a.lang.range(of: "^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*$", options: .regularExpression) != nil ? a.lang : "en"
        return """
        <!doctype html><html lang="\(lang)" dir="\(a.rtl ? "rtl" : "ltr")" data-theme="\(style.theme.rawValue)" data-font="\(style.serif ? "serif" : "sans")" style="--fs:\(style.size)px">
        <head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: http:; style-src 'unsafe-inline'">
        <title>\(escape(a.title))</title>
        <style>
        :root{--bg:#ffffff;--fg:#1d1d1f;--muted:#6e6e73;--link:#0062cc;--rule:rgba(0,0,0,.1);--code:rgba(0,0,0,.05);color-scheme:light}
        html[data-theme=sepia]{--bg:#f8f1e3;--fg:#4a3826;--muted:#7a6650;--link:#995510;--rule:rgba(74,56,38,.16);--code:rgba(74,56,38,.07)}
        html[data-theme=dark]{--bg:#1c1c1e;--fg:#e6e6e9;--muted:#a1a1a6;--link:#6cb4ff;--rule:rgba(255,255,255,.12);--code:rgba(255,255,255,.07);color-scheme:dark}
        @media (prefers-color-scheme:dark){html[data-theme=auto]{--bg:#1c1c1e;--fg:#e6e6e9;--muted:#a1a1a6;--link:#6cb4ff;--rule:rgba(255,255,255,.12);--code:rgba(255,255,255,.07);color-scheme:dark}}
        html[data-font=serif]{--ff:ui-serif,"New York",serif}
        html[data-font=sans]{--ff:-apple-system,system-ui,sans-serif}
        html,body{background:var(--bg)} html{scroll-padding-top:84px}
        body{margin:0;color:var(--fg);font:var(--fs)/1.62 var(--ff);-webkit-font-smoothing:antialiased;text-rendering:optimizeLegibility;hanging-punctuation:first}
        article{max-width:34em;margin:0 auto;padding:84px 36px 140px}
        .site{font:600 12.5px/1.2 -apple-system,system-ui;letter-spacing:.08em;text-transform:uppercase;color:var(--muted)}
        h1{font:700 calc(var(--fs)*1.72)/1.16 var(--ff);letter-spacing:-.012em;margin:.45em 0 .45em;text-wrap:balance}
        .meta{font:14px/1.4 -apple-system,system-ui;color:var(--muted);padding-bottom:26px;margin-bottom:34px;border-bottom:1px solid var(--rule)}
        p{margin:0 0 1.05em} h2,h3,h4,h5,h6{line-height:1.28;margin:1.7em 0 .5em;text-wrap:balance}
        h2{font-size:1.32em} h3{font-size:1.14em} h4,h5,h6{font-size:1em}
        img{display:block;max-width:100%;height:auto;margin:1.6em auto;border-radius:10px}
        figure{margin:1.8em 0} figure img{margin:0 auto .6em} figcaption{font:13.5px/1.45 -apple-system,system-ui;color:var(--muted);text-align:center}
        a{color:var(--link);text-decoration:none} a:hover{text-decoration:underline}
        blockquote{margin:1.5em 0;padding-block:.1em;padding-inline:1.1em 0;border-inline-start:3px solid var(--rule);color:var(--muted);font-style:italic}
        pre{overflow:auto;font:13.5px/1.5 ui-monospace,"SF Mono",Menlo,monospace;background:var(--code);padding:14px 16px;border-radius:10px}
        code{font-family:ui-monospace,"SF Mono",Menlo,monospace;font-size:.86em;background:var(--code);padding:.1em .3em;border-radius:4px} pre code{background:none;padding:0}
        ul,ol{padding-left:0;padding-inline-start:1.4em} li{margin:.3em 0}
        table{border-collapse:collapse;width:100%;font-size:.84em;margin:1.4em 0} td,th{border:1px solid var(--rule);padding:6px 9px;text-align:start}
        hr{border:0;border-top:1px solid var(--rule);margin:2em 0}
        ::selection{background:rgba(48,209,88,.28)}
        </style></head>
        <body><article>
        <div class="site">\(escape(a.site))</div>
        <h1>\(escape(a.title))</h1>
        <div class="meta">\(meta)</div>
        \(a.html)
        </article></body></html>
        """
    }
}

/// Reader's floating controls: smaller and larger text, serif or sans, four colours, and Close.
private struct ReaderControls: View {
    @ObservedObject var style: ReaderStyle
    let close: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            control("textformat.size.smaller", "Smaller Text", disabled: style.size == ReaderStyle.sizes.first) { style.smaller() }
            control("textformat.size.larger", "Larger Text", disabled: style.size == ReaderStyle.sizes.last) { style.bigger() }
            divider
            Button { style.serif.toggle() } label: {
                Text("Aa").font(.system(size: 14, weight: .semibold, design: style.serif ? .serif : .default))
                    .frame(width: 30, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.press)
            .help(style.serif ? "Use a Sans-Serif Typeface" : "Use a Serif Typeface")
            .accessibilityLabel(style.serif ? "Use a sans-serif typeface" : "Use a serif typeface")
            divider
            ForEach(ReaderStyle.Theme.allCases, id: \.self) { theme in swatch(theme) }
            divider
            control("xmark", "Close Reader", disabled: false, action: close)
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
        .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: 19, style: .continuous)))   // a capsule: glass on 26
        .frostShadow(0.14, radius: 10, y: 3)
    }

    private var divider: some View { Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 18).padding(.horizontal, 3) }

    private func control(_ symbol: String, _ help: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.press)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .help(help)
        .accessibilityLabel(help)
    }

    private func swatch(_ theme: ReaderStyle.Theme) -> some View {
        let (fill, name): (AnyShapeStyle, String) = switch theme {
        case .auto: (AnyShapeStyle(LinearGradient(colors: [.white, Color(white: 0.11)], startPoint: .topLeading, endPoint: .bottomTrailing)), "Match the Mac")
        case .light: (AnyShapeStyle(Color.white), "Light")
        case .sepia: (AnyShapeStyle(Color(red: 0.97, green: 0.945, blue: 0.89)), "Sepia")
        case .dark: (AnyShapeStyle(Color(red: 0.11, green: 0.11, blue: 0.118)), "Dark")
        }
        let chosen = style.theme == theme
        // Only a change: the colour already chosen, picked again, saved it again and restyled every open Reader.
        return Button { if !chosen { style.theme = theme } } label: {
            Circle().fill(fill)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                .frame(width: 18, height: 18)
                .padding(3)
                .overlay(Circle().strokeBorder(chosen ? Brand.ink.opacity(0.9) : .clear, lineWidth: 2))
                .frame(width: 28, height: 28)
                .animation(Motion.contentHover, value: chosen)
                .contentShape(Circle())
        }
        .buttonStyle(.press)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// MARK: - The window's side

extension BrowserWindowController {
    /// View › Show Reader / Hide Reader (⇧⌘R).
    @objc func toggleReader(_ sender: Any?) {
        guard let id = tabs.selectedID else { return }
        if shownGlance != nil { closeGlance() }   // Reader is the tab's: it opened unseen behind the Glance
        if readers[id] != nil { closeReader(id); return }
        // The page on screen, not one it's on its way to: its words stood under the next site's address and padlock.
        guard let page = selectedWebView, let url = committedURL(page), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            notices.show(.feature("readerUnavailable", symbol: "doc.plaintext", title: "Reader isn’t available here",
                                  detail: "Reader works on articles: open a story or blog post and try again."))
            return
        }
        page.callAsyncJavaScript(ReaderExtract.script, arguments: [:], in: nil, in: .defaultClient) { [weak self, weak page] result in
            // Pressed twice while the article was being read: one Reader (the second was laid over the first, which stayed).
            guard let self, let page, self.committedURL(page) == url, self.tabs.selectedID == id, self.readers[id] == nil else { return }
            guard case .success(let value) = result, let json = value as? String,
                  let article = try? JSONDecoder().decode(ReaderArticle.self, from: Data(json.utf8)), !article.html.isEmpty else {
                self.notices.show(.feature("readerUnavailable", symbol: "doc.plaintext", title: "Reader isn’t available here",
                                           detail: "Ufolio couldn’t find an article on this page."))
                return
            }
            self.openReader(article, for: id, url: url)
        }
    }

    private func openReader(_ article: ReaderArticle, for id: TabID, url: URL) {
        let reader = ReaderView(article: article, pageURL: url)
        reader.onClose = { [weak self] in self?.closeReader(id) }
        reader.onOpenLink = { [weak self] link, newTab in
            guard let self else { return }
            // In front if Settings › Tabs makes new tabs active, as a ⌘-clicked link in a page (it always opened behind).
            if newTab { self.openTab(link, select: Prefs.bool(Prefs.newTabsActive)); return }
            self.closeReader(id)
            if let page = self.webView(for: id) { self.userLoad(page, link) }
        }
        readers[id] = reader
        if isFinding { findBar?.forgetFound() }   // the page's matches aren't the article's
        reader.alphaValue = 0
        container.setOverlay(reader, forTab: id)
        Motion.animate(Motion.quick) { reader.animator().alphaValue = 1 }
    }

    func closeReader(_ id: TabID) {
        guard let reader = readers.removeValue(forKey: id) else { return }
        if isFinding, tabs.selectedID == id { findBar?.forgetFound() }   // the article's matches aren't the page's
        let page = webView(for: id)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Motion.reduced ? 0 : Motion.quick
            reader.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Only from Reader (gone already, its window has the keys): an address or a search you'd begun typing as it
                // faded lost the keyboard to the page.
                let keys = self.window?.firstResponder
                let hadKeys = keys === self.window || (keys as? NSView)?.isDescendant(of: reader) == true
                if self.container.overlay(forTab: id) === reader { self.container.setOverlay(nil, forTab: id) }
                if hadKeys, self.tabs.selectedID == id, let page { self.window?.makeFirstResponder(page) }
            }
        })
    }

    /// The tab's Reader, while it's still on the page it was made from (going elsewhere ends it).
    func reader(for id: TabID?, at url: URL?) -> ReaderView? {
        guard let id, let reader = readers[id] else { return nil }
        guard let url, url == reader.pageURL else {
            readers[id] = nil
            if tabs.selectedID == id {
                if isFinding { findBar?.forgetFound() }   // the article's matches aren't the next page's
                // The keys go to the page as Reader leaves it (Back, say): with nothing to take them, Space and the arrows
                // did nothing until you clicked.
                if let keys = window?.firstResponder as? NSView, keys.isDescendant(of: reader), let page = webView(for: id) {
                    window?.makeFirstResponder(page)
                }
            }
            return nil
        }
        return reader
    }
}

// MARK: - Save4Later

extension BrowserWindowController {
    /// Bookmarks › Add to Save4Later (⇧⌘D): this page, with a line of what it's about. Not from a private window.
    @objc func addToSave4Later(_ sender: Any?) {
        guard !isPrivate, let page = selectedWebView, let url = shownURL(page), let scheme = url.scheme, scheme == "http" || scheme == "https" else { return }
        // Never blank, nor the title of Ufolio's "can't open this page": the list showed an empty or misleading row.
        let title = page.title.flatMap { $0.isEmpty || PageError.isShowing(page) ? nil : $0 } ?? (url.host ?? url.absoluteString)
        // Only a line's worth comes across: a page's description of megabytes was sent whole, then trimmed on the main thread.
        let about = "((document.querySelector('meta[name=description]')||document.querySelector('meta[property=\"og:description\"]')||{}).content||'').slice(0, 2000)"
        // Saved once: with the page's summary, or without it if the page is too busy to answer (⇧⌘D did nothing at all).
        var saved = false
        let save: (String?) -> Void = { [weak self] summary in
            guard !saved else { return }
            saved = true
            let again = Save4Later.shared.contains(url)
            Save4Later.shared.add(url, title: title, summary: summary)
            self?.notices.show(.feature("save4later", symbol: "tray.and.arrow.down.fill",
                                        title: again ? "Already in Save4Later" : "Saved to Save4Later",
                                        detail: again ? "Moved back to the top, unread. Find it in Bookmarks › Show Save4Later."
                                                      : "Find it in Bookmarks › Show Save4Later whenever you’re ready to read it."))
        }
        page.evaluateJavaScript(about, in: nil, in: .defaultClient) { [weak self, weak page] result in
            // Moved on meanwhile (a link clicked at once): not the next page's summary with this one's address.
            save(page.flatMap { self?.shownURL($0) } == url ? (try? result.get()) as? String : nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { MainActor.assumeIsolated { save(nil) } }
    }

    /// The page's right-click menu, from WebKit with what's under the pointer: Add Link to Save4Later and Add Image to
    /// Save4Later, just after Copy Link and Copy Image (not in a private window). WebKit says what was clicked, so no
    /// script runs in the page.
    @objc(_webView:contextMenu:forElement:)
    func _webView(_ webView: WKWebView, contextMenu menu: NSMenu, forElement element: NSObject) -> NSMenu {
        guard !isPrivate, element.responds(to: NSSelectorFromString("hitTestResult")),
              let hit = element.value(forKey: "hitTestResult") as? NSObject else { return menu }
        func read(_ key: String) -> Any? { hit.responds(to: NSSelectorFromString(key)) ? hit.value(forKey: key) : nil }
        let web = ["http", "https"]
        if let link = read("absoluteLinkURL") as? URL, web.contains(link.scheme?.lowercased() ?? "") {
            let label = (read("linkLabel") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            insert(Save4LaterMenuItem("Add Link to Save4Later", link, title: label, photo: false),
                   after: "WKMenuItemIdentifierCopyLink", in: menu)
        }
        if let image = read("absoluteImageURL") as? URL, web.contains(image.scheme?.lowercased() ?? "") {
            insert(Save4LaterMenuItem("Add Image to Save4Later", image, title: "", photo: true),
                   after: "WKMenuItemIdentifierCopyImage", in: menu)
        }
        return menu
    }

    private func insert(_ item: NSMenuItem, after identifier: String, in menu: NSMenu) {
        let at = menu.items.firstIndex { $0.identifier?.rawValue == identifier }.map { $0 + 1 } ?? menu.items.count
        menu.insertItem(item, at: at)
    }

    /// Bookmarks › Show Save4Later: the Library card, open at Save4Later.
    @objc func showSave4Later(_ sender: Any?) {
        UserDefaults.standard.set(SidebarPlace.save4Later.rawValue, forKey: SidebarPlace.key)
        if container.libraryCard?.isOpen != true { toggleSidebarLibrary(sender) }
    }
}

/// A right-click menu item that keeps a link or an image in Save4Later, with a word to say it's done.
@MainActor
private final class Save4LaterMenuItem: NSMenuItem {
    private let url: URL, pageTitle: String, photo: Bool

    init(_ title: String, _ url: URL, title pageTitle: String, photo: Bool) {
        self.url = url
        self.pageTitle = pageTitle
        self.photo = photo
        super.init(title: title, action: #selector(keep), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }

    @objc private func keep() {
        let again = Save4Later.shared.contains(url)
        Save4Later.shared.add(url, title: pageTitle, photo: photo)
        let window = NSApp.keyWindow?.windowController as? BrowserWindowController
        window?.notices.show(.feature("save4later", symbol: "tray.and.arrow.down.fill",
                                      title: again ? "Already in Save4Later" : "Saved to Save4Later",
                                      detail: again ? "Moved back to the top, unread." :
                                        "Find it in Bookmarks › Show Save4Later whenever you’re ready."))
    }
}


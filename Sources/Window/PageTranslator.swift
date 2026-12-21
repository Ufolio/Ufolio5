import AppKit
import NaturalLanguage
import SwiftUI
import Translation
import WebKit

/// Translate Page (View › Translate Page): the page's words in your Mac's language, translated on this Mac by Apple's
/// own translation (nothing is sent to a website or to Ufolio). The words change in place, a batch at a time from the
/// top, so the page stays as it was laid out; Show Original puts every word back. The first time for a language, macOS
/// asks to download it.
@MainActor
enum PageTranslator {
    /// Pages translated now (until they go to another page).
    private static var translated = Set<ObjectIdentifier>()
    /// The translator at work in each window, kept until it's done.
    private static var working: [ObjectIdentifier: NSView] = [:]
    /// Windows whose translation has been asked for but hasn't started yet (it reads the page and checks the
    /// languages first): a second Translate in that time was let through, and the two fought over the page.
    private static var starting = Set<ObjectIdentifier>()
    /// Pages put back with Show Original while their translation was still going: its later batches are dropped.
    private static var stopped = Set<ObjectIdentifier>()
    /// Each window's watch for closing while its translator works.
    private static var closeWatches: [ObjectIdentifier: NSObjectProtocol] = [:]

    static func isTranslated(_ page: WKWebView) -> Bool { translated.contains(ObjectIdentifier(page)) }
    static func forget(_ page: WKWebView) { translated.remove(ObjectIdentifier(page)) }

    /// Your Mac's own language: the one pages are translated into.
    static var target: Locale.Language { Locale.preferredLanguages.first.map { Locale.Language(identifier: $0) } ?? Locale.current.language }

    static func languageName(_ language: Locale.Language) -> String {
        language.languageCode.flatMap { Locale.current.localizedString(forLanguageCode: $0.identifier) } ?? "your language"
    }

    /// Collects the page's words (in Ufolio's own script world, so the page can't see or change the list).
    private static let collect = #"""
    return (function () {
      var SKIP = { SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, CODE: 1, PRE: 1, TEXTAREA: 1, INPUT: 1, SELECT: 1, SVG: 1, MATH: 1, KBD: 1, SAMP: 1, TEMPLATE: 1 };
      var nodes = [], texts = [], originals = [], total = 0;
      // Translated before (a site that moves on without loading a page keeps its menus): those words' own originals are
      // kept, or Show Original put the translation back as the original.
      var old = window.__ufolioTranslate, was = new Map();
      if (old) old.nodes.forEach(function (n, i) { if (n.nodeValue === old.now[i]) was.set(n, old.originals[i]); });
      var walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_TEXT, {
        acceptNode: function (n) {
          var t = n.nodeValue;
          // Not one text of tens of megabytes: the limit below is checked between texts, so a page’s single huge one
          // came across whole and was sent to be translated.
          if (!t || t.length > 50000 || t.trim().length < 2 || !/\p{L}/u.test(t)) return NodeFilter.FILTER_REJECT;
          for (var e = n.parentElement; e; e = e.parentElement) {
            if (SKIP[e.tagName.toUpperCase()] || e.isContentEditable || e.getAttribute('translate') === 'no' || e.classList.contains('notranslate')) return NodeFilter.FILTER_REJECT;
          }
          return NodeFilter.FILTER_ACCEPT;
        }
      });
      for (var n = walker.nextNode(); n && nodes.length < 3000 && total < 120000; n = walker.nextNode()) {
        var t = was.has(n) ? was.get(n) : n.nodeValue;
        nodes.push(n); originals.push(t); texts.push(t.trim()); total += t.length;
      }
      // `now`: what each text was last seen or set to. One the page has changed since is the page's own.
      window.__ufolioTranslate = { nodes: nodes, originals: originals, now: nodes.map(function (x) { return x.nodeValue; }),
                                   title: document.title, titleNow: document.title, any: false };
      return { texts: texts, lang: (document.documentElement.lang || '').slice(0, 40) };
    })();
    """#

    /// Puts translations in, keeping each text's own leading and trailing spaces. A text the page has changed meanwhile (a
    /// score, a clock, a count of new messages) is left: the old one's translation was put over it.
    /// 1 once any has gone in; 0 for a page that has none (it was reloaded).
    private static let apply = #"""
    var s = window.__ufolioTranslate; if (!s) return 0;
    for (var k in pairs) {
      var n = s.nodes[+k]; if (!n || !n.isConnected || n.nodeValue !== s.now[+k]) continue;
      var o = s.originals[+k], lead = o.match(/^\s*/)[0], trail = o.match(/\s*$/)[0];
      n.nodeValue = lead + pairs[k] + trail; s.now[+k] = n.nodeValue; s.any = true;
    }
    if (title && document.title === s.titleNow) { document.title = title; s.titleNow = document.title; }
    return s.any ? 1 : 0;
    """#

    private static let restore = #"""
    var s = window.__ufolioTranslate; if (!s) return 0;
    s.nodes.forEach(function (n, i) { if (n.isConnected && n.nodeValue === s.now[i]) { n.nodeValue = s.originals[i]; s.now[i] = n.nodeValue; } });
    if (document.title === s.titleNow) { document.title = s.title; s.titleNow = document.title; }
    return 1;
    """#

    /// View › Show Original Page.
    static func showOriginal(_ page: WKWebView) {
        if let window = page.window, working[ObjectIdentifier(window)] != nil { stopped.insert(ObjectIdentifier(page)) }
        page.callAsyncJavaScript(restore, arguments: [:], in: nil, in: .defaultClient) { _ in }
        forget(page)
    }

    /// Translates `page` into your language, telling `notify` how it went.
    static func translate(_ page: WKWebView, notify: @escaping (Notice) -> Void) {
        guard let window = page.window else { return }
        let key = ObjectIdentifier(window)
        guard working[key] == nil, !starting.contains(key) else {
            notify(.feature("translate", symbol: "translate", title: "Already translating",
                            detail: "Ufolio is translating a page in this window. Try again once it’s done."))
            return
        }
        starting.insert(key)
        stopped.remove(ObjectIdentifier(page))
        page.callAsyncJavaScript(collect, arguments: [:], in: nil, in: .defaultClient) { result in
            guard case .success(let value) = result, let found = value as? [String: Any],
                  let texts = found["texts"] as? [String], !texts.isEmpty else {
                starting.remove(key)
                notify(.feature("translate", symbol: "translate", title: "Nothing to translate", detail: "This page has no words Ufolio can translate."))
                return
            }
            let sample = texts.prefix(400).joined(separator: " ")
            let recogniser = NLLanguageRecognizer()
            recogniser.processString(String(sample.prefix(6000)))
            let declared = (found["lang"] as? String).flatMap { $0.isEmpty ? nil : Locale.Language(identifier: $0) }
            guard let source = recogniser.dominantLanguage.map({ Locale.Language(identifier: $0.rawValue) }) ?? declared else {
                starting.remove(key)
                notify(.feature("translate", symbol: "translate", title: "Couldn’t tell the page’s language", detail: "Ufolio can’t translate this page."))
                return
            }
            let target = Self.target
            if source.languageCode == target.languageCode {
                starting.remove(key)
                notify(.feature("translate", symbol: "translate", title: "Already in \(languageName(target))",
                                detail: "This page is in your language, so there’s nothing to translate."))
                return
            }
            Task { @MainActor in
                let status = await LanguageAvailability().status(from: source, to: target)
                starting.remove(key)
                // The tab or window closed while macOS was asked: nothing to translate into, and the helper left in a
                // closed window was never taken away (a new window at the same address then said "Already translating").
                guard window.isVisible, page.window === window else { return }
                guard status != .unsupported else {
                    notify(.feature("translate", symbol: "translate", title: "Can’t translate \(languageName(source))",
                                    detail: "macOS can’t translate \(languageName(source)) into \(languageName(target)) yet."))
                    return
                }
                run(texts, title: page.title, from: source, to: target, page: page, window: window, notify: notify)
            }
        }
    }

    private static func run(_ texts: [String], title: String?, from source: Locale.Language, to target: Locale.Language,
                            page: WKWebView, window: NSWindow, notify: @escaping (Notice) -> Void) {
        let key = ObjectIdentifier(window)
        weak let weakPage = page
        // Without its #part: a click on the page's own contents list stopped the translation halfway, without a word.
        let address = { (url: URL?) in url.map { String($0.absoluteString.prefix { $0 != "#" }) } }
        let started = address(page.url)
        /// You went to another page (or closed the tab) partway: it doesn't then say the page was translated.
        final class Left { var yes = false; var windowClosed = false }
        let left = Left()
        let pageID = ObjectIdentifier(page)
        let host = NSHostingView(rootView: TranslatorHost(configuration: .init(source: source, target: target), texts: texts, title: title,
            batch: { pairs, title in
                // Gone to another page meanwhile: the rest isn't for it (it was marked translated, and offered Show Original),
                // and the rest isn't translated at all (it ran on, a minute or more, and Translate said "Already translating").
                guard let page = weakPage, address(page.url) == started, !stopped.contains(pageID) else { left.yes = true; return false }
                // Marked only once the page took it: reloaded meanwhile (the same address), the new page has nothing to
                // put translations into, and was said to be translated.
                page.callAsyncJavaScript(apply, arguments: ["pairs": pairs, "title": title ?? ""], in: nil, in: .defaultClient) { result in
                    // Not if Show Original was pressed while this was on its way: the page was marked translated again.
                    if case .success(let n as Int) = result, n > 0, !stopped.contains(pageID) { translated.insert(pageID) } else { left.yes = true }
                }
                return true
            },
            finished: { error in
                // Its window closed meanwhile: already let go of (another window may now have the same key).
                guard !left.windowClosed else { return }
                working[key]?.removeFromSuperview()
                working[key] = nil
                if let watch = closeWatches.removeValue(forKey: key) { NotificationCenter.default.removeObserver(watch) }
                if stopped.remove(pageID) != nil { return }   // put back meanwhile: nothing to report
                if let error {
                    notify(.feature("translate", symbol: "translate", title: "Translation stopped",
                                    detail: (error as? LocalizedError)?.errorDescription ?? "macOS couldn’t translate this page."))
                } else if !left.yes, let page = weakPage, address(page.url) == started {
                    notify(.feature("translate", symbol: "translate", title: "Translated into \(languageName(target))",
                                    detail: "From \(languageName(source)), on this Mac. View › Show Original Page puts it back."))
                }
            }))
        // On screen but out of sight: the translation needs a place in the window (it asks there to download a language).
        host.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        host.alphaValue = 0.01
        window.contentView?.addSubview(host)
        working[key] = host
        // The window closed partway: its translator goes with it. Left, one still waiting (macOS asking to download a
        // language, in a window that's gone) kept the page's words for the rest of the session.
        closeWatches[key] = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                left.windowClosed = true
                if let watch = closeWatches.removeValue(forKey: key) { NotificationCenter.default.removeObserver(watch) }
                working.removeValue(forKey: key)?.removeFromSuperview()
                stopped.remove(pageID)
            }
        }
    }
}

/// Holds Apple's translation session while a page is translated, top first, in batches.
private struct TranslatorHost: View {
    let configuration: TranslationSession.Configuration
    let texts: [String]
    let title: String?
    let batch: @MainActor ([String: String], String?) -> Bool
    let finished: @MainActor ((any Error)?) -> Void

    var body: some View {
        Color.clear.translationTask(configuration) { session in
            do {
                try await session.prepareTranslation()
                var titleDone = false
                for start in stride(from: 0, to: texts.count, by: 60) {
                    let slice = texts[start..<min(start + 60, texts.count)]
                    var requests = slice.enumerated().map { i, text in
                        TranslationSession.Request(sourceText: text, clientIdentifier: String(start + i))
                    }
                    if !titleDone, let title, !title.isEmpty { requests.append(.init(sourceText: title, clientIdentifier: "title")) }
                    let responses = try await session.translations(from: requests)
                    var pairs: [String: String] = [:]
                    var newTitle: String?
                    for r in responses {
                        guard let id = r.clientIdentifier else { continue }
                        if id == "title" { newTitle = r.targetText } else { pairs[id] = r.targetText }
                    }
                    titleDone = true
                    let sendPairs = pairs, sendTitle = newTitle
                    guard await MainActor.run(body: { batch(sendPairs, sendTitle) }) else { break }
                }
                await MainActor.run { finished(nil) }
            } catch {
                await MainActor.run { finished(error) }
            }
        }
    }
}

extension BrowserWindowController {
    /// View › Translate Page, or Show Original Page once it's translated.
    @objc func translatePage(_ sender: Any?) {
        guard let page = frontWebView, page.url?.scheme?.hasPrefix("http") == true else { return }
        if PageTranslator.isTranslated(page) { PageTranslator.showOriginal(page); return }
        PageTranslator.translate(page) { [weak self] notice in self?.notices.show(notice) }
    }
}

import WebKit

/// The ads Facebook and X put in your feed as posts of their own ("Sponsored", "Ad", "Promoted"). They come from the
/// sites' own servers with the rest of the feed, so no rule list can stop them loading (and uBlock's lists don't hide
/// them either): this script hides each one as it's added, and tells Ufolio, which counts it as an ad blocked.
///
/// Only on facebook.com, x.com and twitter.com, only where Force Field and ad blocking are on (ContentBlocker adds it),
/// and switchable remotely (`feedAds` in PushQuick) if either site changes and the script ever hides the wrong thing.
/// Runs in Ufolio's own script world: the page can't see it or its message handler.
enum FeedAds {
    static let handlerName = "ufolioFeedAd"

    static func applies(to host: String?) -> Bool {
        // Its final dot off too ("x.com." is x.com), as YouTube's and the other site checks read it.
        guard let host = host.map(ContentBlocker.normalize) else { return false }
        return ["facebook.com", "x.com", "twitter.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Made once: every tab on these sites is given the same script, so WebKit shares it.
    static let script = WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)

    static let source = """
    (() => {
      if (window.__ufolioFeedAds) return;
      window.__ufolioFeedAds = true;
      const host = location.hostname.replace(/\\.+$/, "");   // "x.com." too: the feed's ads stayed there
      const onX = /(^|\\.)(x|twitter)\\.com$/.test(host);
      const onFacebook = /(^|\\.)facebook\\.com$/.test(host);
      if (!onX && !onFacebook) return;

      const report = (n) => { try { window.webkit.messageHandlers.\(handlerName).postMessage(n); } catch (e) {} };
      // Each hidden entry, with the post that made it an ad. The sites reuse entries as you scroll: one given an
      // ordinary post shows again.
      const hidden = new WeakMap();
      const hide = (el, post) => {
        if (!el || hidden.get(el) === post) return 0;
        const counted = !hidden.has(el);
        hidden.set(el, post);
        el.style.setProperty("display", "none", "important");
        return counted ? 1 : 0;
      };
      const isHidden = (el, post) => {
        if (!hidden.has(el)) return false;
        if (hidden.get(el) === post) return true;
        hidden.delete(el);
        el.style.removeProperty("display");
        return false;
      };
      // The invisible characters go altogether: made into spaces, "Spon\\u200Bsored" read "Spon sored" and the ad stayed.
      const bare = (s) => (s.textContent || "").replace(/[\\u200B-\\u200D\\u2060\\uFEFF]+/g, "").replace(/\\s+/g, " ").trim();

      // X: each post is an <article>, in a list entry of the timeline (December 2026: ul > li > div[role=article] >
      // article; before, a div[data-testid=cellInnerDiv]). An ad is marked for its tracking, or carries "Ad" or
      // "Promoted" on its own as a link or label in its header (never in the post's own words, which are left alone).
      const X_LABEL = /^(Ad|Promoted)$/;
      const xEntry = (article) => article.closest('[data-testid="cellInnerDiv"]') || article.closest("li") || article.closest('[role="article"]') || article;
      function scanX() {
        let n = 0;
        for (const article of changed("article", '[data-testid="cellInnerDiv"], li, article')) {
          const entry = xEntry(article);
          // The entry's first post stands for it: an entry holding two (a thread) was hidden for one and shown again
          // straight away for the other, which wasn't the post it was hidden with.
          const post = (entry !== article && entry.querySelector("article")) || article;
          if (isHidden(entry, post)) continue;
          // X wraps its video players in the same tracking box, ads or not: one holding a video is left to its label,
          // or every post with a video in it went as an ad.
          const tracking = entry.querySelector('[data-testid="placementTracking"]');
          if (tracking && !tracking.querySelector('[data-testid="videoPlayer"], video')) { n += hide(entry, post); continue; }
          for (const label of article.querySelectorAll("a, span")) {
            if (label.childElementCount || label.closest('[data-testid="tweetText"], div[lang]')) continue;
            if (X_LABEL.test(bare(label))) { n += hide(entry, post); break; }
          }
        }
        return n;
      }

      // Facebook: each feed entry is a child of the feed; an ad links to its "about ads" page or is labelled
      // "Sponsored" (by an aria-label, or by text Facebook breaks up with invisible characters).
      const FB_UNIT = 'div[role="feed"] > div, [data-pagelet^="FeedUnit"]';
      function scanFacebook() {
        let n = 0;
        for (const unit of changed(FB_UNIT, FB_UNIT)) {
          // A FeedUnit inside a feed entry is that entry: both were hidden, and the one ad counted twice.
          if (unit.parentElement && unit.parentElement.closest('div[role="feed"] > div')) continue;
          const post = unit.firstElementChild;
          if (isHidden(unit, post)) continue;
          if (unit.querySelector('a[href*="/ads/about"], [aria-label="Sponsored"], a[href*="/ads/preferences"]')) { n += hide(unit, post); continue; }
          for (const label of unit.querySelectorAll('a[role="link"] span, a[aria-labelledby] span')) {
            if (label.childElementCount > 3) continue;
            if (bare(label) === "Sponsored") { n += hide(unit, post); break; }
          }
        }
        return n;
      }

      // Only what changed since the last look: every post on the page was looked through again a few times a second
      // as you scrolled, and on a long Facebook feed that grew without end. `added`: new elements (and what they hold);
      // `touched`: elements whose children changed (a post filling in, an entry given another post). Past a few
      // hundred, or at the first look, the whole page.
      let added = new Set(), touched = new Set(), whole = true;
      const note = (records) => {
        if (!whole) {
          for (const r of records) {
            if (added.size + touched.size > 400) { whole = true; added.clear(); touched.clear(); break; }
            if (r.target.nodeType === 1) touched.add(r.target);
            for (const node of r.addedNodes) if (node.nodeType === 1) added.add(node);
          }
        }
        soon();
      };
      // The elements matching `sel` to look at: each changed element's own (and the ones round it, up to the
      // feed: a FeedUnit inside an entry is that entry), and every one inside an added element.
      function changed(sel, box) {
        if (whole) { whole = false; added.clear(); touched.clear(); return document.querySelectorAll(sel); }
        const found = new Set();
        const up = (node) => {
          for (let b = node.closest(box); b; b = b.parentElement && b.parentElement.closest(box)) {
            if (b.matches(sel)) found.add(b);
            else for (const el of b.querySelectorAll(sel)) found.add(el);
          }
        };
        for (const node of touched) if (node.isConnected) up(node);
        for (const node of added) {
          if (!node.isConnected) continue;
          up(node);
          for (const el of node.querySelectorAll(sel)) found.add(el);
        }
        added.clear(); touched.clear();
        return found;
      }

      let queued = false, missed = false;
      const sweep = () => {
        queued = false;
        const n = onX ? scanX() : scanFacebook();
        if (n > 0) report(Math.min(n, 50));   // Ufolio takes up to 50 at a time (a bigger number was dropped whole)
      };
      // At most a few times a second, however fast the feed changes. Not while the tab is in the background (the
      // feed's videos and timestamps change on and on, and every post was looked through again): once, on its return.
      const soon = () => {
        if (queued) return;
        if (document.hidden) { missed = true; return; }
        queued = true;
        setTimeout(sweep, 250);
      };
      document.addEventListener("visibilitychange", () => { if (!document.hidden && missed) { missed = false; soon(); } });
      const start = () => {
        sweep();
        new MutationObserver(note).observe(document.documentElement, { childList: true, subtree: true });
      };
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start, { once: true });
      else start();
    })();
    """
}

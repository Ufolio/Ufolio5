import WebKit

/// Two tidy-ups Force Field does on the page itself, where content rules can't reach:
///
/// - **Ad walls.** “Please turn off your ad blocker” overlays: the wall and the dimmed backdrop
///   behind it are hidden, and the page scrolls again.
/// - **“Open in app” banners.** App-install bars and bottom sheets (“Get the app”, “Continue in
///   app”): known ones are hidden by a style sheet before they paint; others only when a fixed bar
///   says little more than that and links to an app store or opens an app.
///
/// Both are deliberately timid: a page is only ever changed when what's found is clearly one of
/// these, and never on a site you turned Force Field off for (ContentBlocker adds the script only
/// where it's on). Each can be switched off remotely (`adWall`, `appBanners` in PushQuick).
enum PageCleanups {
    /// The page script for what's wanted on this site, or nil when neither is.
    static func script(adWall: Bool, appBanners: Bool) -> WKUserScript? {
        switch (adWall, appBanners) {
        case (true, true): both
        case (true, false): wallsOnly
        case (false, true): bannersOnly
        case (false, false): nil
        }
    }

    /// Whether a PushQuick site fix turns either off on one of these sites and not the other, so
    /// a tab moving between them needs its scripts set up again.
    static func siteFixDiffers(_ a: String?, _ b: String?) -> Bool {
        ["adWall", "appBanners"].contains { Live.isOn($0, host: a) != Live.isOn($0, host: b) }
    }

    /// Made once each: a WKUserScript is the same object every tab is given, so WebKit shares it.
    private static let both = make(adWall: true, appBanners: true)
    private static let wallsOnly = make(adWall: true, appBanners: false)
    private static let bannersOnly = make(adWall: false, appBanners: true)

    private static func make(adWall: Bool, appBanners: Bool) -> WKUserScript {
        WKUserScript(source: source(adWall: adWall, appBanners: appBanners),
                     injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }

    /// App-install banners known by name. Hidden by a style sheet, so they never flash up.
    /// (Safari's own Smart App Banner, from `<meta name="apple-itunes-app">`, is never shown by a
    /// web view, so there's nothing to do for it.)
    static let appBannerSelectors = [
        ".smartbanner", "#smartbanner", ".smart-banner", "#smart-banner", ".smart-app-banner", "#smart-app-banner",
        "[class*=\"app-banner\" i]", "[id*=\"app-banner\" i]", "[class*=\"appBanner\"]", "[id*=\"appBanner\"]",
        "[class*=\"open-in-app\" i]", "[class*=\"openInApp\"]", "[class*=\"get-the-app\" i]", "[class*=\"app-download-banner\" i]",
        "#branch-banner-iframe", ".branch-banner", "#branch-banner", ".adjust-smart-banner",
        // Reddit's “cross-promotion” sheets and bars.
        "[class*=\"xpromo\" i]", "[id*=\"xpromo\" i]",
    ]

    /// The page script. Plain ES5 inside a try, so an odd page can never break it or the page.
    static func source(adWall: Bool, appBanners: Bool) -> String {
        """
        (function () {
          'use strict';
          try {
            if (window.__ufolioCleanups) return; window.__ufolioCleanups = true;
            var WALLS = \(adWall), BANNERS = \(appBanners);
            // Never the page itself or its main parts, whatever class names they carry
            // (a site may mark <body> "has-app-banner" while one shows), nor a wrapper holding the
            // page's content ("page has-app-banner" around everything blanked the page). Nor a shop's "whatsapp-banner",
            // its way to reach it.
            var KNOWN = \(String(reflecting: appBannerSelectors.map { $0 + ":not(html):not(body):not(main):not(header):not(nav):not(#root):not(#app):not(#__next):not(:has(main, article, [role=main], h1)):not([class*='whatsapp' i]):not([id*='whatsapp' i])" }.joined(separator: ", ")));
            if (BANNERS) {
              var addSheet = function () {
                var root = document.head || document.documentElement; if (!root) return false;
                var s = document.createElement('style'); s.id = 'ufolio-app-banners';
                // Branch's banner pushes the page down with a margin while it shows.
                s.textContent = KNOWN + '{display:none!important}html.branch-banner-is-active{margin-top:0!important}';
                root.appendChild(s);
                // As the cookie banners' (ContentBlocker): a site that allows no styles written in a page.
                if (!s.sheet) try {
                  var made = new CSSStyleSheet(); made.replaceSync(s.textContent);
                  document.adoptedStyleSheets = Array.from(document.adoptedStyleSheets).concat(made);
                } catch (e) {}
                return true;
              };
              if (!addSheet()) document.addEventListener('readystatechange', addSheet, { once: true });
            }
          \(scriptBody)
          } catch (e) {}
        })();
        """
    }

    private static let scriptBody = #"""
        var MARK = 'data-ufolio-cleaned';
        // What a wall says. “Whitelist”/“allowlist” only count next to ads, as plenty of other
        // pop-ups talk about whitelisting an email address.
        var WALL_WORDS = /\bad[\s-]?block|werbe-?blocker|bloqueur(?:s)? de pub|bloqueur(?:s)? d['’]annonces|bloqueador(?:es)? de (?:anuncios|publicidad)/i;
        var LIST_WORDS = /\b(?:white|allow)[\s-]?list/i;
        var AD_WORDS = /\bads?\b|advert|werbung|publicit|anuncios/i;
        // Elements named after ad blockers: looked at first, but they still have to pass every test.
        var WALL_HINTS = '.fc-ab-root, [class*="adblock" i], [id*="adblock" i], [class*="ad-block" i], [id*="ad-block" i], ' +
          '[class*="blocker-overlay" i], [id*="blocker-overlay" i]';
        var APP_WORDS = /\b(?:open|continue|view|read|watch|shop|listen)(?: it)? in (?:the |our )?(?:[\w-]+ )?app\b|\b(?:get|download|install|use|try) (?:the|our) (?:free )?(?:[\w-]+ )?app\b|\bswitch to (?:the )?app\b|\bopen (?:the )?app\b/i;
        // Links to an app store, app-install link services, and links that open an app (reddit://).
        var APP_LINKS = 'a[href*="apps.apple.com"], a[href*="itunes.apple.com"], a[href*="play.google.com/store"], ' +
          'a[href*="app.link"], a[href*="onelink.me"], a[href*="page.link"], a[href*="adj.st"], a[href^="intent:"], ' +
          'a[href*="://"]:not([href^="http:"]):not([href^="https:"]):not([href^="ftp:"])';
        var KEEP = /^(HTML|BODY|HEAD|MAIN|ARTICLE|HEADER|NAV)$/;

        function vw() { return window.innerWidth || document.documentElement.clientWidth || 1; }
        function vh() { return window.innerHeight || document.documentElement.clientHeight || 1; }
        // How much of the window a box covers, 0 to 1.
        function coverage(el) {
          var r = el.getBoundingClientRect(), w = vw(), h = vh();
          var x = Math.max(0, Math.min(r.right, w) - Math.max(r.left, 0));
          var y = Math.max(0, Math.min(r.bottom, h) - Math.max(r.top, 0));
          return (x * y) / (w * h);
        }
        // textContent, not innerText: innerText makes the page lay itself out again.
        function words(el) { return (el.textContent || '').replace(/\s+/g, ' ').trim(); }
        function zOf(cs) { var z = parseInt(cs.zIndex, 10); return isNaN(z) ? 0 : z; }
        function hide(el) {
          if (!el || KEEP.test(el.tagName) || el.hasAttribute(MARK)) return false;
          el.setAttribute(MARK, '1');
          el.style.setProperty('display', 'none', 'important');
          return true;
        }
        function hasMedia(el) { return !!el.querySelector('img, video, canvas, iframe, picture, svg image'); }

        // The page scrolls again: overflow hidden on <html> or <body> undone, and a body pinned in
        // place with position: fixed (the usual way to lock scrolling on phones) put back, at the
        // place it was pinned.
        function unlockScrolling() {
          [document.documentElement, document.body].forEach(function (el) {
            if (!el) return;
            var cs = getComputedStyle(el);
            if (cs.overflowY === 'hidden' || cs.overflow === 'hidden') el.style.setProperty('overflow-y', 'visible', 'important');
            if (el === document.body && cs.position === 'fixed') {
              var top = parseFloat(el.style.top) || 0;
              el.style.setProperty('position', 'static', 'important');
              el.style.setProperty('top', 'auto', 'important');
              if (top < 0) window.scrollTo(0, -top);
            }
          });
        }

        // The outermost fixed or absolute box with a high z-index that holds `el` (or el itself),
        // up to 12 levels up: the layer a pop-up lives in.
        function layerOf(el) {
          var found = null;
          for (var depth = 0; el && depth < 12 && !KEEP.test(el.tagName); depth++, el = el.parentElement) {
            var cs = getComputedStyle(el);
            if ((cs.position === 'fixed' || cs.position === 'absolute') && zOf(cs) >= 10 && cs.display !== 'none') found = el;
          }
          return found;
        }
        function saysWall(text) {
          // A long text is a page, not a pop-up: an article about ad blockers mustn't vanish.
          if (!text || text.length > 1500) return false;
          return WALL_WORDS.test(text) || (LIST_WORDS.test(text) && AD_WORDS.test(text));
        }

        var unlockedForKnown = false;
        function removeAdWall() {
          var w = vw(), h = vh(), seen = [], layers = [], central = [];
          var points = [[w / 2, h / 2], [w / 2, h / 3], [w / 2, h * 2 / 3], [w / 3, h / 2], [w * 2 / 3, h / 2]];
          function consider(el, middle) {
            var layer = layerOf(el);
            if (layer && middle && central.indexOf(layer) < 0) central.push(layer);
            if (layer && seen.indexOf(layer) < 0) { seen.push(layer); layers.push(layer); }
          }
          // What lies across the middle of the window (a wall covers it), top few of each stack…
          points.forEach(function (p) {
            var stack = document.elementsFromPoint(p[0], p[1]);
            for (var i = 0; i < stack.length && i < 6; i++) consider(stack[i], true);
          });
          // …and anything named after ad blockers.
          var hinted = document.querySelectorAll(WALL_HINTS);
          for (var i = 0; i < hinted.length && i < 20; i++) consider(hinted[i], false);
          var walls = [], backdrops = [];
          layers.forEach(function (layer) {
            if (layer.hasAttribute(MARK)) return;
            var text = words(layer), covers = coverage(layer);
            if (saysWall(text)) walls.push({ el: layer, covers: covers, central: central.indexOf(layer) >= 0 });
            else if (covers >= 0.4 && text.length < 20 && !hasMedia(layer)) backdrops.push(layer);
          });
          // Only an overlay of at least 40% of the window counts: the wall itself, or a wall box
          // in the middle of the window over a backdrop that size. A small “please allow us” bar
          // in a corner doesn't stop you reading, so it's left alone.
          var big = walls.filter(function (x) { return x.covers >= 0.4; });
          var boxed = backdrops.length ? walls.filter(function (x) { return x.central; }) : [];
          if (!big.length && !boxed.length) return false;
          big.concat(boxed).forEach(function (x) { hide(x.el); });
          backdrops.forEach(hide);
          unlockScrolling();
          return true;
        }

        function removeAppBanners() {
          var hidden = false, h = vh();
          var links = document.querySelectorAll(APP_LINKS);
          for (var i = 0; i < links.length && i < 30; i++) {
            // The fixed (or stuck) bar or sheet the link sits in, a few levels up.
            var el = links[i], bar = null;
            for (var depth = 0; el && depth < 10 && !KEEP.test(el.tagName); depth++, el = el.parentElement) {
              var pos = getComputedStyle(el).position;
              if (pos === 'fixed' || pos === 'sticky') { bar = el; break; }
            }
            if (!bar || bar.hasAttribute(MARK)) continue;
            // A site's own sticky menu or footer with a "Get the app" link is not a banner.
            var role = bar.getAttribute('role');
            if (role === 'navigation' || role === 'banner' || role === 'contentinfo' || bar.querySelectorAll('a').length > 3) continue;
            var text = words(bar), r = bar.getBoundingClientRect();
            // Mainly the phrase: a short text, in a bar or sheet that isn't the whole page.
            if (text.length > 160 || !APP_WORDS.test(text) || r.height > h * 0.7 || coverage(bar) > 0.9) continue;
            hidden = hide(bar) || hidden;
          }
          // A known banner hidden by the style sheet may have locked scrolling as it opened.
          var known = document.querySelector(KNOWN);
          if (!hidden && !known) return false;
          // A known banner only: undone only if the page is longer than the window (it was locked
          // to stop it scrolling). An app that scrolls inside its own panel locks the page itself,
          // and undoing that broke its layout on every look.
          if (!hidden && document.documentElement.scrollHeight <= h + 1) return true;
          // A known banner's lock is undone once: later, a lock is the page's own (its photo viewer or dialog), and
          // undoing it on every look let the page scroll away behind it.
          if (!hidden) { if (unlockedForKnown) return true; unlockedForKnown = true; }
          if (hidden) {
            // The dimmed backdrop behind a sheet: a near-empty layer over most of the window.
            var stack = document.elementsFromPoint(vw() / 2, h / 2);
            for (var j = 0; j < stack.length && j < 6; j++) {
              var layer = layerOf(stack[j]);
              if (layer && coverage(layer) >= 0.8 && words(layer).length < 20 && !hasMedia(layer)) hide(layer);
            }
          }
          unlockScrolling();
          return true;
        }

        function check() {
          try {
            if (!document.body) return;
            if (WALLS) removeAdWall();
            if (BANNERS) removeAppBanners();
          } catch (e) {}
        }

        // At most one look every half second, in idle time, never while you're scrolling (it
        // waits for a 400 ms pause, so it can't cost a frame), never in a background tab, and
        // only for the page's first 20 seconds on screen or 15 looks, whichever comes first.
        var started = 0, checks = 0, timer = null, lastRun = 0, lastScroll = 0, observer = null, stopped = false;
        var idle = window.requestIdleCallback
          ? function (f) { window.requestIdleCallback(f, { timeout: 1000 }); }
          : function (f) { setTimeout(f, 50); };
        function finished() { return checks >= 15 || (started && Date.now() - started > 20000); }
        function stop() {
          stopped = true;
          // Nothing more to hear: every scroll of the page was still noted, for as long as it stayed open.
          window.removeEventListener('scroll', scrolled, { capture: true });
          if (observer) observer.disconnect();
          if (timer) clearTimeout(timer);
          timer = null;
        }
        function schedule() {
          if (stopped || timer) return;
          if (finished()) { stop(); return; }
          if (document.hidden) return;
          if (!started) started = Date.now();
          timer = setTimeout(function run() {
            if (Date.now() - lastScroll < 400) { timer = setTimeout(run, 400); return; }
            idle(function () {
              timer = null;
              if (finished()) { stop(); return; }
              lastRun = Date.now(); checks++;
              check();
            });
          }, Math.max(0, 500 - (Date.now() - lastRun)));
        }
        function begin() {
          if (!document.body || stopped) return;
          // Walls are often already in the page and only shown later, by a class or style.
          observer = new MutationObserver(schedule);
          watch();
          schedule();
        }
        function watch() {
          // Nor in a tab opened in the background, until it's first looked at.
          if (observer && !stopped && !document.hidden && document.body) observer.observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'style'] });
        }
        function scrolled() { lastScroll = Date.now(); }
        window.addEventListener('scroll', scrolled, { passive: true, capture: true });
        // In a background tab it doesn't watch the page at all (it heard every change there, for
        // nothing, as long as the tab stayed hidden); back in front, it watches again.
        document.addEventListener('visibilitychange', function () {
          if (!observer || stopped) return;
          if (document.hidden) observer.disconnect(); else { watch(); schedule(); }
        });
        window.addEventListener('load', schedule);
        if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', begin); else begin();
    """#
}

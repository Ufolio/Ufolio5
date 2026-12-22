import WebKit

/// Head Start for links in pages: the moment your pointer settles on a link to another site (60 ms), or presses it,
/// the connection to that site is opened (its name looked up and the secure handshake done) through the tab's own
/// network session. The click then starts loading straight away: a fresh connection costs 100–300 ms, often more on
/// Wi-Fi. Only the connection, never the page: nothing is fetched and no cookies are sent until you click. Each site
/// once per page, at most 40.
///
/// A link to another page of the site you're on (it's already connected) has the page itself fetched once the pointer
/// has rested on it (100 ms), where the site lets copies be kept (LinkAhead): it knows you're there already. The click
/// then opens it as ever, so Back, its history and what the tab has stored are untouched. At most 20 a page.
/// The names of other sites linked from what's on screen are looked up ahead too (no connection, nothing sent to them).
/// Part of Head Start: off with it (Settings, the performance mode, or PushQuick's `headStart`).
enum LinkWarmup {
    static let handlerName = "ufolioWarm"

    static var isOn: Bool {
        Prefs.bool(Prefs.preloadPages) && PerformanceMode.current.headStart && Live.isOn("headStart")
    }

    /// Main frame only, in Ufolio's own script world: the page can't see it or call the handler.
    static let script = WKUserScript(source: #"""
    (function () {
      var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ufolioWarm;
      if (!handler) return;
      var warmed = new Set(), fetched = new Set(), timer = null, pageTimer = null;
      function linkOf(target) {
        var link = target && target.closest ? target.closest('a[href]') : null;
        // A link in a drawing (SVG) has an object for its address, not text: read as one, resting on it fetched
        // "/[object SVGAnimatedString]" from the site.
        if (!link || typeof link.href !== 'string' || link.hasAttribute('download')) return null;
        try { var url = new URL(link.href, location.href); } catch (e) { return null; }
        return url.protocol === 'https:' ? url : null;
      }
      function originOf(target) {
        var url = linkOf(target);
        return url && url.origin !== location.origin ? url.origin : null;
      }
      function pageOf(target) {
        var url = linkOf(target);
        if (!url || url.origin !== location.origin) return null;
        if (url.pathname === location.pathname && url.search === location.search) return null;
        url.hash = '';
        return url.href.length <= 2000 ? url.href : null;
      }
      function fetchPage(page) {
        if (fetched.has(page) || fetched.size >= 20) return;
        fetched.add(page);
        handler.postMessage({ page: page });
      }
      function warm(origin) {
        if (!origin || warmed.has(origin) || warmed.size >= 40) return;
        warmed.add(origin);
        handler.postMessage(origin);
      }
      document.addEventListener('pointerover', function (e) {
        if (!e.isTrusted) return;
        clearTimeout(timer); clearTimeout(pageTimer);
        var origin = originOf(e.target);
        if (origin && !warmed.has(origin)) timer = setTimeout(function () { warm(origin); }, 60);
        var page = pageOf(e.target);
        if (page && !fetched.has(page)) pageTimer = setTimeout(function () { fetchPage(page); }, 100);
      }, { capture: true, passive: true });
      document.addEventListener('pointerdown', function (e) {
        if (e.isTrusted && e.button === 0) warm(originOf(e.target));
      }, { capture: true, passive: true });

      // Other sites' names, looked up ahead: those of the links on screen (and just below), once the page has settled
      // and again after each scroll. Only the name is looked up, the cheapest step: no connection is opened and nothing
      // is sent to the site. WebKit leaves this off on secure pages unless a page asks, which is now nearly all of them.
      var looked = new Set(), lookTimer = null;
      function lookAhead() {
        if (looked.size >= 30 || document.hidden) return;
        var links = document.links, reach = innerHeight * 2, fresh = [];
        for (var i = 0; i < links.length && i < 600 && fresh.length < 10; i++) {
          var a = links[i];
          if (a.protocol !== 'https:' || !a.hostname || a.hostname === location.hostname || looked.has(a.hostname)) continue;
          var box = a.getBoundingClientRect();
          if (box.bottom < 0 || box.top > reach || box.width === 0) continue;
          looked.add(a.hostname); fresh.push(a.hostname);
        }
        var head = document.head || document.documentElement;
        fresh.forEach(function (name) {
          var hint = document.createElement('link');
          hint.rel = 'dns-prefetch'; hint.href = 'https://' + name;
          head.appendChild(hint);
          setTimeout(function () { hint.remove(); }, 2000);
        });
      }
      function lookSoon(wait) {
        clearTimeout(lookTimer);
        lookTimer = setTimeout(function () {
          (window.requestIdleCallback || setTimeout)(lookAhead, { timeout: 1000 });
        }, wait);
      }
      if (document.readyState === 'complete') lookSoon(300);
      else addEventListener('load', function () { lookSoon(300); }, { once: true });
      // A tab opened behind (⌘-click) loads hidden, when nothing is looked up: done as it comes to the front instead
      // (it waited for a scroll).
      document.addEventListener('visibilitychange', function () {
        if (!document.hidden && looked.size === 0 && document.readyState === 'complete') lookSoon(300);
      });
      addEventListener('scroll', function () { if (looked.size < 30) lookSoon(400); }, { passive: true });
    })();
    """#, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
}

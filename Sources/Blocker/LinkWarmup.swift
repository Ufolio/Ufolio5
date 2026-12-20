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
      function originOf(target) {
        var link = target && target.closest ? target.closest('a[href]') : null;
        if (!link || link.hasAttribute('download')) return null;
        var url;
        try { url = new URL(link.href, location.href); } catch (e) { return null; }
        if (url.protocol !== 'https:' || url.origin === location.origin) return null;
        return url.origin;
      }
      function pageOf(target) {
        var link = target && target.closest ? target.closest('a[href]') : null;
        if (!link || link.hasAttribute('download')) return null;
        var url;
        try { url = new URL(link.href, location.href); } catch (e) { return null; }
        if (url.protocol !== 'https:' || url.origin !== location.origin) return null;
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
    })();
    """#, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
}

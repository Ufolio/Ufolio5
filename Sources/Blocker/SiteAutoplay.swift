import WebKit

/// "Videos wait for a click" on one site. Settings' own switch is built into each new tab when
/// it's made (WebKit only reads it then), so a site's own choice is kept by this page script
/// instead: until you click, press a key or tap on the page, any video or sound that starts by
/// itself is paused again, and autoplay is taken off the page's media as it arrives.
/// In Ufolio's own world, so the page can't see it or switch it off.
enum SiteAutoplay {
    static let script = WKUserScript(source: #"""
    (function () {
      if (window.__ufolioAutoplayWaits) return; window.__ufolioAutoplayWaits = true;
      var ua = navigator.userActivation, touched = false;
      // Older WebKit has no userActivation: a real click or key press counts instead.
      ['pointerdown', 'keydown', 'touchstart'].forEach(function (type) {
        window.addEventListener(type, function (e) { if (e.isTrusted) touched = true; }, { capture: true, passive: true });
      });
      function clicked() { return ua ? ua.hasBeenActive : touched; }
      function quiet(el) { el.autoplay = false; el.removeAttribute('autoplay'); }
      // 'play' doesn't bubble, so it's caught on the way down.
      document.addEventListener('play', function (e) {
        var el = e.target;
        if (!(el instanceof HTMLMediaElement) || clicked()) return;
        quiet(el);
        el.pause();
      }, true);
      function sweep(node) {
        if (node.nodeType !== 1) return;
        if (node instanceof HTMLMediaElement) { if (node.autoplay) quiet(node); return; }
        if (!node.querySelectorAll) return;
        var media = node.querySelectorAll('video[autoplay], audio[autoplay]');
        for (var i = 0; i < media.length; i++) quiet(media[i]);
      }
      // Once you've clicked, the page is left alone: nothing more to watch.
      var watcher = new MutationObserver(function (records) {
        if (clicked()) { watcher.disconnect(); return; }
        for (var r = 0; r < records.length; r++) {
          var added = records[r].addedNodes;
          for (var i = 0; i < added.length; i++) sweep(added[i]);
        }
      });
      watcher.observe(document, { childList: true, subtree: true });
    })();
    """#, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
}

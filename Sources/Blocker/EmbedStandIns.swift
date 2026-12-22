import WebKit

/// Lighter pages, without blocking anything:
///
/// - **Video stand-ins.** A YouTube or Vimeo player embedded in a page is swapped for a still picture of the video with a
///   play button (about 3 KB instead of about 540 KB of the player's scripts). A click on it loads the real player,
///   playing. Players a page steers with its own code (`enablejsapi=1`, `api=1`) are left alone, as are YouTube's and
///   Vimeo's own sites.
/// - **Frames far down the page wait.** Another site's frame (a map, a form, a widget) that's clearly something to look
///   at, at least 120 × 120, loads as you scroll near it rather than with the page. Sign-in, payment and "are you
///   human?" frames are never held back, and nor is anything hidden or tiny: a page may need those loaded at once.
///
/// Main frame only, in Ufolio's own script world. With Force Field on for the site, and Head Start on (it's a speed
/// feature, off in the performance mode that saves the most); remotely switchable (`embedStandIns`).
enum EmbedStandIns {
    static func isOn(host: String?) -> Bool {
        PerformanceMode.current.headStart && Live.isOn("embedStandIns", host: host)
    }

    static let script = WKUserScript(source: #"""
    (function () {
      if (window.top !== window) return;
      var here = location.hostname.replace(/^www\./, '');
      var videoSite = /(^|\.)(youtube\.com|youtube-nocookie\.com|vimeo\.com)$/.test(here);
      var keepNow = /(^|\.)(google\.com\/recaptcha|recaptcha\.net|hcaptcha\.com|challenges\.cloudflare\.com|stripe\.com|stripe\.network|paypal\.com|braintreegateway\.com|adyen\.com|appleid\.apple\.com|accounts\.google\.com|login\.microsoftonline\.com|facebook\.com\/plugins\/login)/;
      var done = new WeakSet(), standing = new WeakMap();

      function esc(s) {
        return String(s).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
      }
      function video(url) {
        var host = url.hostname.replace(/^www\./, ''), m;
        if ((host === 'youtube.com' || host === 'youtube-nocookie.com') && (m = url.pathname.match(/^\/embed\/([\w-]{6,20})$/))) {
          // A playlist or a live stream isn't a video's id: its picture was YouTube's grey "no picture".
          if (url.searchParams.get('enablejsapi') === '1' || m[1] === 'videoseries' || m[1] === 'live_stream') return null;
          return { kind: 'youtube', id: m[1] };
        }
        if (host === 'player.vimeo.com' && (m = url.pathname.match(/^\/video\/(\d{3,12})$/))) {
          if (url.searchParams.get('api') === '1') return null;
          return { kind: 'vimeo', id: m[1] };
        }
        return null;
      }
      function standIn(frame, url, v) {
        url.searchParams.set('autoplay', '1');
        var picture = v.kind === 'youtube' ? '<img src="https://i.ytimg.com/vi/' + v.id + '/hqdefault.jpg" alt="">' : '';
        var label = esc(frame.getAttribute('title') || (v.kind === 'youtube' ? 'YouTube video' : 'Vimeo video'));
        // Before the stand-in: the player it opens may then play straight away, and go full screen. A page's own list
        // without autoplay in it gets it added: the click opened a player that then had to be clicked again.
        var allow = frame.getAttribute('allow');
        if (allow === null) frame.setAttribute('allow', 'autoplay; fullscreen; picture-in-picture; encrypted-media');
        else if (!/(^|;)\s*autoplay\b/.test(allow)) frame.setAttribute('allow', (allow.trim() ? allow.replace(/;?\s*$/, '; ') : '') + 'autoplay');
        standing.set(frame, frame.getAttribute('src'));
        // A site that allows no styles written in a page (its rules are the stand-in's too) left it a blank box with
        // nothing to click: the real player loads after all.
        frame.addEventListener('load', function () {
          if (!standing.has(frame)) return;
          var unstyled = false;
          try {
            var link = frame.contentDocument && frame.contentDocument.querySelector('a');
            unstyled = !!link && frame.contentWindow.getComputedStyle(link).position === 'static';
          } catch (e) {}
          if (unstyled) { standing.delete(frame); frame.removeAttribute('srcdoc'); }
        });
        frame.setAttribute('srcdoc',
          '<!doctype html><meta charset="utf-8"><style>' +
          'html,body{margin:0;height:100%;overflow:hidden;background:#111}' +
          'a{position:absolute;inset:0;display:block;cursor:pointer}' +
          'img{width:100%;height:100%;object-fit:cover}' +
          'span{position:absolute;left:50%;top:50%;width:68px;height:48px;margin:-24px 0 0 -34px;border-radius:12px;' +
          'background:rgba(20,20,20,.82);transition:background .15s}' +
          'span::after{content:"";position:absolute;left:28px;top:14px;border-style:solid;border-width:10px 0 10px 17px;' +
          'border-color:transparent transparent transparent #fff}' +
          'a:hover span{background:' + (v.kind === 'youtube' ? '#f00' : '#00adef') + '}' +
          '</style><a href="' + esc(url.href) + '" aria-label="Play: ' + label + '">' + picture + '<span></span></a>');
      }
      function big(frame) {
        var w = parseInt(frame.getAttribute('width') || frame.style.width, 10);
        var h = parseInt(frame.getAttribute('height') || frame.style.height, 10);
        return w >= 120 && h >= 120;
      }
      function look(frame) {
        if (done.has(frame) || frame.hasAttribute('srcdoc')) return;
        var src = frame.getAttribute('src');
        // Not yet given its address (a page that loads its frames itself, from data-src): looked at once it is.
        if (!src) return;
        done.add(frame);
        var url;
        try { url = new URL(src, location.href); } catch (e) { return; }
        if (url.protocol !== 'https:' || url.origin === location.origin) return;
        // A player the page already loads lazily is still a stand-in (most sites' are, WordPress's for one): only the
        // waiting below is the page's own choice to make.
        var v = videoSite ? null : video(url);
        // A player put in by your own click on the page's picture of the video, to play at once: left alone. The
        // stand-in took its place, and the video had to be clicked a second time.
        if (v && url.searchParams.get('autoplay') === '1' && navigator.userActivation && navigator.userActivation.isActive) return;
        if (v) { standIn(frame, url, v); return; }
        if (frame.hasAttribute('loading') || keepNow.test(url.hostname + url.pathname) || !big(frame)) return;
        // Not one that isn't shown yet (a form in a closed pop-up): held back it never loads, and a page that waits for
        // it before opening the pop-up never did.
        if (frame.checkVisibility && !frame.checkVisibility()) return;
        frame.setAttribute('loading', 'lazy');
        frame.removeAttribute('src');
        frame.setAttribute('src', url.href);
      }
      function scan(node) {
        if (node.nodeType !== 1) return;
        if (node.tagName === 'IFRAME') { look(node); return; }
        if (node.firstElementChild) {
          var frames = node.getElementsByTagName('iframe');
          for (var i = 0; i < frames.length; i++) look(frames[i]);
        }
      }
      new MutationObserver(function (changes) {
        for (var i = 0; i < changes.length; i++) {
          var change = changes[i];
          if (change.type === 'attributes') {
            var frame = change.target;
            if (frame.tagName !== 'IFRAME') continue;
            // The page sends a stand-in's frame somewhere else (another video picked): the stand-in gives way, as the
            // address it was given is otherwise ignored while one is there.
            if (standing.has(frame)) {
              if (frame.getAttribute('src') !== standing.get(frame)) { standing.delete(frame); frame.removeAttribute('srcdoc'); }
            } else look(frame);
            continue;
          }
          var added = change.addedNodes;
          for (var j = 0; j < added.length; j++) scan(added[j]);
        }
      }).observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['src'] });
    })();
    """#, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
}

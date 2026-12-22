import AppKit
import WebKit

/// Hide an Element (View menu, and the Force Field popup): point at something on the page, such
/// as a banner, a sticky video or a "recommended" box, click, and it's gone, on that page and every
/// page of the site from then on. Esc stops picking. What you've hidden is listed in Settings ›
/// Force Field, and the popup can show a site's again.
@MainActor
enum ElementHider {
    /// The site's hidden things, styled away as the page arrives (in Ufolio's own script world,
    /// out of the page's reach; the style itself is part of the page, as any style is).
    static func apply(in webView: WKWebView, from store: HiddenElements) {
        guard let host = webView.url?.host, ["http", "https"].contains(webView.url?.scheme ?? "") else { return }
        let css = store.css(for: Domains.site(host))
        // Nothing hidden on this site: no script at all (a page that showed them again reloads).
        guard !css.isEmpty else { return }
        let js = """
        (function (css) {
          var id = 'ufolio-hidden-elements';
          function put() {
            var root = document.head || document.documentElement;
            if (!root) return false;
            var el = document.getElementById(id);
            if (!el) { el = document.createElement('style'); el.id = id; root.appendChild(el); }
            if (el.textContent !== css) el.textContent = css;
            // A site that allows no styles written in a page leaves it without a sheet: one made by script does instead.
            if (!el.sheet) try {
              var made = window.__ufolioHiddenSheet;
              if (!made) {
                made = window.__ufolioHiddenSheet = new CSSStyleSheet();
                document.adoptedStyleSheets = Array.from(document.adoptedStyleSheets).concat(made);
              }
              made.replaceSync(css);
            } catch (e) {}
            return true;
          }
          if (!put()) document.addEventListener('DOMContentLoaded', put, { once: true });
        })(\(jsonString(css)));
        """
        // Asked as the page arrives, a slow page can have no document element yet: the style then waits for it (it
        // threw, and what you'd hidden showed on that load).
        webView.evaluateJavaScript(js, in: nil, in: .defaultClient) { _ in }
    }

    /// You left the tab: a picker still waiting there stops, hiding nothing. (Left armed, the first ordinary click on
    /// that page, maybe hours later, hid what you clicked for good, and a new picker couldn't start there.)
    static func stopPicking(in webView: WKWebView) {
        // Only a page a picker was started in: every tab switch ran a script in the page left behind, waking its page
        // process (asleep in the background, or freed by Light Sleep) for nothing.
        guard picking.contains(webView) else { return }
        picking.remove(webView)
        webView.evaluateJavaScript("window.__ufolioCancelPick && window.__ufolioCancelPick()", in: nil, in: .defaultClient) { _ in }
    }
    /// Pages with a picker started that hasn't answered yet.
    private static let picking = NSHashTable<WKWebView>.weakObjects()

    /// Starts picking on the page; what you click is hidden and remembered for its site.
    static func pick(in webView: WKWebView, into store: HiddenElements) {
        // Not on Ufolio's own error page, shown at the site's address: what was hidden there stayed hidden on the site.
        guard let page = DialogGuard.address(of: webView), let host = page.host, ["http", "https"].contains(page.scheme ?? ""), !PageError.isShowingOrArriving(webView)
        else { NSSound.beep(); return }
        let site = Domains.site(host)
        webView.window?.makeFirstResponder(webView)
        picking.add(webView)
        webView.callAsyncJavaScript(selectorScript + pickerScript, arguments: [:], in: nil, in: .defaultClient) { [weak webView] result in
            // A second start, turned away while a picker already waits there (" busy": no selector starts with a space),
            // leaves that one known about, so leaving the tab still stops it.
            let busy = (try? result.get()) as? String == " busy"
            if let webView, !busy { picking.remove(webView) }
            guard let webView, !busy, case .success(let value) = result, let selector = value as? String, !selector.isEmpty else { return }
            remember(selector, site: site, in: webView, store: store)
        }
    }

    /// The page's right-click menu: Hide This Element hides what was under the pointer at once (the whole box it
    /// sits in, as the picker would), kept for the site with the rest of Force Field's hidden elements. `point` is
    /// in the web view's own coordinates.
    static func hide(at point: NSPoint, in webView: WKWebView, into store: HiddenElements) {
        guard let page = DialogGuard.address(of: webView), let host = page.host, ["http", "https"].contains(page.scheme ?? ""), !PageError.isShowingOrArriving(webView)
        else { NSSound.beep(); return }
        let site = Domains.site(host)
        // The page's own CSS pixels: its zoom and any pinch scale the view's points.
        let scale = max(webView.pageZoom * webView.magnification, 0.01)
        // Measured up from the page's foot, which nothing covers: its top is under the toolbar in a normal window and at
        // the very top in Compact Mode, and measuring from there hid the box above or below what was clicked.
        let fromBottom = webView.isFlipped ? webView.bounds.height - point.y : point.y
        let script = selectorScript + "var el = document.elementFromPoint(x, window.innerHeight - fromBottom); el = usable(el) ? boxOf(el) : null; return el ? selector(el) : '';"
        webView.callAsyncJavaScript(script, arguments: ["x": point.x / scale, "fromBottom": fromBottom / scale], in: nil, in: .defaultClient) { [weak webView] result in
            guard case .success(let value) = result, let selector = value as? String, !selector.isEmpty else { return NSSound.beep() }
            // Still the same site: a page that moved on meanwhile had its box kept for the site you'd clicked on.
            guard let webView, webView.url?.host.map(Domains.site) == site else { return NSSound.beep() }
            remember(selector, site: site, in: webView, store: store)
        }
    }

    /// Keeps `selector` hidden on `site` and hides it now, here and on the site's other open pages (they kept
    /// showing it until reloaded): every window using this store.
    private static func remember(_ selector: String, site: String, in webView: WKWebView, store: HiddenElements) {
        store.add(selector, site: site)
        apply(in: webView, from: store)
        for window in AppDelegate.shared?.allWindows ?? [] where window.hiddenElements === store {
            for other in window.container.webViews.values where other !== webView
                && other.url?.host.map(Domains.site) == site { apply(in: other, from: store) }
        }
    }

    private static func jsonString(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [text])
        let array = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }

    /// How an element is named so it can be found again (an id where it has a steady one, else a short path of tags,
    /// classes and positions), and the box a line of text or link sits in: shared by the picker and the menu item.
    private static let selectorScript = """
function steady(id) { return id && !/\\d{3,}|[:\\s]/.test(id) && id.length < 60; }
function part(el, plain) {
  if (steady(el.id) && !(plain && /[{}<]/.test(el.id))) return '#' + CSS.escape(el.id);
  var s = CSS.escape(el.tagName.toLowerCase());   // "o:p", from a page made in Word, isn't a selector as it is
  var classes = plain ? [] : Array.from(el.classList).filter(function (c) { return c.length < 40 && !/\\d{3,}/.test(c); }).slice(0, 2);
  if (classes.length) s += '.' + classes.map(CSS.escape).join('.');
  var parent = el.parentElement;
  if (parent) {
    var same = Array.from(parent.children).filter(function (c) { return c.tagName === el.tagName; });
    if (same.length > 1) s += ':nth-of-type(' + (same.indexOf(el) + 1) + ')';
  }
  return s;
}
// Five steps up, or more while other things on the page answer to it too: what you clicked in one card of a grid went
// from every card.
function path(el, plain) {
  var parts = [], node = el;
  while (node && node.nodeType === 1 && node !== document.body && node !== document.documentElement && parts.length < 14) {
    if (parts.length >= 5 && document.querySelectorAll(parts.join(' > ')).length < 2) break;
    var p = part(node, plain);
    parts.unshift(p);
    if (p.charAt(0) === '#') break;
    node = node.parentElement;
  }
  return parts.join(' > ');
}
// Without its classes where they make it too long to be kept, or hold a character that can't be (HiddenElements.isSafe):
// the click did nothing.
function selector(el) {
  var s = path(el, false);
  return s.length < 480 && !/[{}<]/.test(s) ? s : path(el, true);
}
function usable(el) { return el && !(el.dataset && el.dataset.ufolioPicker) && el !== document.body && el !== document.documentElement; }
// A line of text or a link is part of something: start from the whole box it sits in.
function boxOf(el) {
  while (usable(el) && el.parentElement && usable(el.parentElement)) {
    var display = getComputedStyle(el).display;
    if (display !== 'inline' && display !== 'contents') break;
    el = el.parentElement;
  }
  return el;
}
"""

    /// Highlights what's under the pointer with a soft accent box and its name; a click resolves
    /// with a selector for it (an id where it has a steady one, else a short path of tags,
    /// classes and positions), Esc with nothing.
    private static let pickerScript = """
    // Once at a time: asked twice, two pickers ran, and the second took your next ordinary click (hiding what you
    // clicked, for good).
    if (window.__ufolioPicking) return ' busy';
    window.__ufolioPicking = true;
    return await new Promise(function (resolve) {
      var box = document.createElement('div'), tip = document.createElement('div'), hint = document.createElement('div');
      var z = '2147483647';
      box.style.cssText = 'position:fixed;pointer-events:none;z-index:' + z + ';border:2px solid #0a84ff;background:rgba(10,132,255,.14);border-radius:6px;box-sizing:border-box';
      tip.style.cssText = 'position:fixed;pointer-events:none;z-index:' + z + ';font:600 11px -apple-system,system-ui;-webkit-font-smoothing:antialiased;color:#fff;background:#0a84ff;padding:3px 7px;border-radius:5px;white-space:nowrap';
      hint.style.cssText = 'position:fixed;top:14px;left:50%;transform:translateX(-50%);z-index:' + z + ';font:500 13px -apple-system,system-ui;-webkit-font-smoothing:antialiased;color:#fff;background:rgba(30,30,32,.86);-webkit-backdrop-filter:blur(20px);padding:9px 16px;border-radius:12px;box-shadow:0 6px 24px rgba(0,0,0,.25);pointer-events:none';
      hint.textContent = 'Click something to hide it · ↑ ↓ for more or less · Esc to stop';
      box.dataset.ufolioPicker = tip.dataset.ufolioPicker = hint.dataset.ufolioPicker = '1';
      // Frames let the pointer through while picking: over an ad's frame the page heard nothing, so it couldn't be
      // picked, and the click opened the ad.
      var through = document.createElement('style');
      through.textContent = 'iframe, object, embed { pointer-events: none !important }';
      through.dataset.ufolioPicker = '1';
      document.documentElement.append(box, tip, hint, through);
      var current = null;
      var stack = [];   // ↑ climbs to the parent, ↓ steps back down
      function target(e) {
        var el = document.elementFromPoint(e.clientX, e.clientY);
        // The frame there, if it's in what was found (one under something else isn't what you see).
        var frames = el ? el.querySelectorAll('iframe, object, embed') : [];
        for (var i = frames.length - 1; i >= 0; i--) {
          var r = frames[i].getBoundingClientRect();
          if (e.clientX >= r.left && e.clientX < r.right && e.clientY >= r.top && e.clientY < r.bottom
              && getComputedStyle(frames[i]).visibility !== 'hidden') { el = frames[i]; break; }
        }
        return usable(el) ? boxOf(el) : null;
      }
      function show(el) {
        current = el;
        if (!el) { box.style.opacity = '0'; tip.style.opacity = '0'; return; }
        var r = el.getBoundingClientRect();
        box.style.opacity = '1'; tip.style.opacity = '1';
        box.style.left = r.left + 'px'; box.style.top = r.top + 'px'; box.style.width = r.width + 'px'; box.style.height = r.height + 'px';
        tip.textContent = part(el);
        tip.style.left = Math.max(4, r.left) + 'px'; tip.style.top = Math.max(4, r.top - 24) + 'px';
      }
      // Only your own pointer and keys: a page's made-up events (isTrusted false) could pick for you.
      function move(e) { if (!e.isTrusted) return; stack = []; show(target(e)); }
      function swallow(e) { e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); }
      function done(value) {
        removeEventListener('mousemove', move, true); removeEventListener('click', click, true);
        removeEventListener('mousedown', swallow, true); removeEventListener('mouseup', swallow, true);
        removeEventListener('pointerdown', swallow, true); removeEventListener('pointerup', swallow, true);
        removeEventListener('keydown', key, true);
        box.remove(); tip.remove(); hint.remove(); through.remove();
        window.__ufolioPicking = false;
        delete window.__ufolioCancelPick;
        resolve(value);
      }
      function click(e) { if (!e.isTrusted) return; swallow(e); var el = current || target(e); done(el ? selector(el) : ''); }
      function key(e) {
        if (!e.isTrusted) return;
        if (e.key === 'Escape') { swallow(e); done(''); }
        else if (e.key === 'ArrowUp' && current && usable(current.parentElement)) { swallow(e); stack.push(current); show(current.parentElement); }
        else if (e.key === 'ArrowDown' && stack.length) { swallow(e); show(stack.pop()); }
      }
      window.__ufolioCancelPick = function () { done(''); };
      addEventListener('mousemove', move, true); addEventListener('click', click, true);
      addEventListener('mousedown', swallow, true); addEventListener('mouseup', swallow, true);
      // Pointer events too: a page that opens its menus or links on pointerdown acted on the click that picked.
      addEventListener('pointerdown', swallow, true); addEventListener('pointerup', swallow, true);
      addEventListener('keydown', key, true);
    });
    """
}

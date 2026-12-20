import Foundation

/// Show on Page: what it runs in the page. It only adds its own marks beside what Force Field hid, and takes them off;
/// nothing hidden is shown again, and nothing is loaded.
enum BlockedMarks {
    static func script(show: Bool) -> String {
        let selectors = (try? JSONEncoder().encode(BuiltInRules.adSelectors)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return "(\(source))(\(show), \(selectors));"
    }

    /// The company is named only where the hidden box says whose it was.
    private static let source = #"""
    function (show, selectors) {
      var old = document.querySelectorAll('[data-ufolio-mark]');
      for (var i = 0; i < old.length; i++) old[i].remove();
      if (!show || !document.body) return 0;
      var gone = new Set(document.querySelectorAll('[data-hush-collapsed]'));
      selectors.forEach(function (s) {
        try { document.querySelectorAll(s).forEach(function (el) { if (getComputedStyle(el).display === 'none') gone.add(el); }); } catch (e) {}
      });
      function whose(el) {
        var text = ((el.id || '') + ' ' + (el.getAttribute('class') || '') + ' ' + el.innerHTML.slice(0, 4000)).toLowerCase();
        if (text.indexOf('taboola') >= 0) return 'Taboola';
        if (text.indexOf('outbrain') >= 0) return 'Outbrain';
        if (text.indexOf('amazon-adsystem') >= 0) return 'Amazon';
        if (/adsbygoogle|google_ads|gpt-ad|data-google-query-id|doubleclick|googlesyndication/.test(text)) return 'Google';
        return null;
      }
      var marks = [];
      gone.forEach(function (el) {
        var parent = el.parentElement;
        if (marks.length >= 40 || !parent || /^(TABLE|THEAD|TBODY|TFOOT|TR|SELECT|HEAD|HTML)$/.test(parent.tagName)) return;
        for (var up = parent; up; up = up.parentElement) if (gone.has(up)) return;   // the box round it is marked instead
        if (!parent.getClientRects().length) return;   // somewhere you couldn't see anyway (a closed menu)
        var name = whose(el), mark = document.createElement('div');
        mark.setAttribute('data-ufolio-mark', '');
        mark.style.cssText = 'all:initial;display:flex;align-items:center;justify-content:center;box-sizing:border-box;' +
          'min-width:120px;max-width:100%;min-height:44px;margin:8px 0;padding:8px 12px;border:1.5px dashed #2f9e5b;border-radius:10px;' +
          'background:#e9f7ee;color:#14532d;font:500 13px -apple-system,system-ui,sans-serif;text-align:center';
        mark.textContent = name ? name + ' advert removed' : 'Advert removed';
        marks.push([el, mark]);
      });
      marks.forEach(function (m) { m[0].parentElement.insertBefore(m[1], m[0]); });
      var shown = marks.map(function (m) { return m[1]; }).filter(function (m) {
        if (m.getClientRects().length) return true;
        m.remove(); return false;
      });
      var inView = shown.some(function (m) { var r = m.getBoundingClientRect(); return r.bottom > 0 && r.top < innerHeight; });
      if (shown.length && !inView) {
        shown[0].scrollIntoView({ block: 'center', behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
      }
      return shown.length;
    }
    """#
}

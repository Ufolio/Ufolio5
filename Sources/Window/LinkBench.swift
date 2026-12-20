import AppKit
import WebKit

/// Testing only: does resting on a link (LinkWarmup) make its page open sooner, with Back still working?
///
///     UFOLIO_LINK_BENCH=<file of pages, one a line> UFOLIO_BENCH_OUT=<csv> [UFOLIO_BENCH_ROUNDS=4]
///
/// On each page, links to other pages of its site are followed in turn: one clicked straight away, the next after the
/// pointer (a real pointer event, so the page script counts it) has rested on it for a second and a half. Never the same
/// link twice. Writes `page,mode,link,hovered,answer_ms,paint_ms,bytes,back` and quits.
@MainActor
enum LinkBench {
    private static var started = false

    static func startIfAsked(in window: BrowserWindowController) {
        guard !started, let list = TestHooks.value("UFOLIO_LINK_BENCH"), let out = TestHooks.value("UFOLIO_BENCH_OUT"),
              let text = try? String(contentsOfFile: list, encoding: .utf8) else { return }
        started = true
        let pages = text.split(whereSeparator: \.isNewline).compactMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
        let rounds = TestHooks.value("UFOLIO_BENCH_ROUNDS").flatMap(Int.init) ?? 4
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            var lines = ["page,mode,link,hovered,answer_ms,paint_ms,bytes,back"]
            for page in pages {
                var used = Set<String>()
                for round in 0..<rounds {
                    for mode in round.isMultiple(of: 2) ? ["plain", "rested"] : ["rested", "plain"] {
                        lines.append(await follow(from: page, rest: mode == "rested", used: &used, in: window).map { "\(page.absoluteString),\(mode),\($0)" }
                            ?? "\(page.absoluteString),\(mode),no link,,,,,")
                        try? (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
                    }
                }
            }
            exit(0)
        }
    }

    private static func follow(from page: URL, rest: Bool, used: inout Set<String>, in window: BrowserWindowController) async -> String? {
        window.go(to: page.absoluteString)
        await until(25) { window.selectedWebView.map { !$0.isLoading && $0.url?.host == page.host } ?? false }
        try? await Task.sleep(for: .seconds(1))
        guard let web = window.selectedWebView, let from = web.url else { return nil }
        let find = """
        const seen = new Set();
        return [...document.querySelectorAll('a[href]')].filter(a => {
          const u = new URL(a.href, location.href), r = a.getBoundingClientRect();
          if (u.origin !== location.origin || u.search || u.hash || u.pathname === location.pathname || a.target || seen.has(u.href)) return false;
          if (r.width < 30 || r.height < 10) return false;
          seen.add(u.href); return true;
        }).map(a => a.href).slice(0, 150);
        """
        let links = (try? await web.callAsyncJavaScript(find, contentWorld: .defaultClient)) as? [String] ?? []
        for link in links where !used.contains(link) && URL(string: link).map(LinkAhead.mayFetch) == true {
            used.insert(link)
            let place = """
            const a = [...document.querySelectorAll('a[href]')].find(a => a.href === link && a.getBoundingClientRect().width >= 30);
            if (!a) return null;
            a.scrollIntoView({ block: 'center', behavior: 'instant' });
            await new Promise(r => setTimeout(r, 300));
            const r = a.getClientRects()[0]; if (!r) return null;
            const x = r.x + r.width / 2, y = r.y + r.height / 2, top = document.elementFromPoint(x, y);
            return top && top.closest('a[href]') === a ? [x, y] : null;
            """
            guard let at = (try? await web.callAsyncJavaScript(place, arguments: ["link": link], contentWorld: .defaultClient)) as? [Double], at.count == 2 else { continue }
            var hovered = false
            if rest {
                let inset = web.safeAreaInsets.top
                for step in [-3.0, 0] {   // a pointer moves on to a link
                    let point = web.convert(NSPoint(x: at[0] + step, y: (web.isFlipped ? at[1] + inset : web.bounds.height - at[1] - inset)), to: nil)
                    if let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: web.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) { web.mouseMoved(with: event) }
                    try? await Task.sleep(for: .milliseconds(30))
                }
                try? await Task.sleep(for: .milliseconds(1500))
                hovered = (try? await web.callAsyncJavaScript("return [...document.querySelectorAll('a[href]')].some(a => a.href === link && a.matches(':hover'))",
                                                              arguments: ["link": link], contentWorld: .defaultClient)) as? Bool ?? false
            }
            let start = Date().timeIntervalSince1970 * 1000
            _ = try? await web.callAsyncJavaScript("const a = [...document.querySelectorAll('a[href]')].find(a => a.href === link); setTimeout(() => a.click(), 0);",
                                                   arguments: ["link": link], contentWorld: .page)
            await until(15) { !web.isLoading && web.url != from }
            try? await Task.sleep(for: .milliseconds(300))
            let read = """
            const n = performance.getEntriesByType('navigation')[0], p = performance.getEntriesByType('paint').find(e => e.name === 'first-contentful-paint');
            return [n && performance.timeOrigin + n.responseStart, p && performance.timeOrigin + p.startTime, n && n.transferSize].map(x => x || 0);
            """
            let times = (try? await web.callAsyncJavaScript(read, contentWorld: .defaultClient)) as? [Double] ?? [0, 0, 0]
            guard times.count == 3, times[0] > start else { return "\(link),\(hovered),page's own,,," }   // its script swapped the page in itself
            web.goBack()
            await until(10) { !web.isLoading && web.url == from }
            return "\(link),\(hovered),\(Int(times[0] - start)),\(times[1] > 0 ? Int(times[1] - start) : -1),\(Int(times[2])),\(web.url == from)"
        }
        return nil
    }

    private static func until(_ seconds: Double, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

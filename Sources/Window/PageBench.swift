import AppKit
import WebKit

/// Testing only: a page-load benchmark, for scripts/speed-guard.sh.
///
///     UFOLIO_BENCH=<file of addresses, one a line> UFOLIO_BENCH_OUT=<csv> [UFOLIO_BENCH_ROUNDS=3]
///
/// In the first window's tab, which always shows a page first (as when you go from one site to the next), each
/// address is visited plainly and through Head Start (loaded ahead, as when you rest on a suggestion, then opened),
/// the two turn about so the network treats both alike. Each visit is timed from Return to the page's first paint
/// and to its end of loading; the first round only warms up. Writes `mode,url,round,paint_ms,loaded_ms` and quits.
@MainActor
enum PageBench {
    private static var started = false

    static func startIfAsked(in window: BrowserWindowController) {
        guard !started, let list = TestHooks.value("UFOLIO_BENCH"), let out = TestHooks.value("UFOLIO_BENCH_OUT"),
              let text = try? String(contentsOfFile: list, encoding: .utf8) else { return }
        started = true
        let urls = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }.compactMap(URL.init(string:))
        let rounds = TestHooks.value("UFOLIO_BENCH_ROUNDS").flatMap(Int.init) ?? 3
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))   // the window settled, the rules compiled
            var lines = ["mode,url,round,paint_ms,loaded_ms"]
            for round in 0...rounds {
                for (i, url) in urls.enumerated() {
                    let modes = (i + round).isMultiple(of: 2) ? ["plain", "headstart"] : ["headstart", "plain"]
                    for mode in modes {
                        let (paint, loaded) = await visit(url, headStart: mode == "headstart", in: window)
                        if round > 0 { lines.append("\(mode),\(url.absoluteString),\(round),\(Int(paint)),\(Int(loaded))") }
                    }
                }
            }
            try? (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// From a tab showing a page, to `url`: milliseconds to its first paint and to the end of its loading.
    private static func visit(_ url: URL, headStart: Bool, in window: BrowserWindowController) async -> (Double, Double) {
        // A page to go from (a small one, the same each time).
        window.selectedWebView?.loadHTMLString("<title>start</title><p>start</p>", baseURL: URL(string: "about:blank"))
        await until(5) { window.selectedWebView?.isLoading == false }
        if headStart {
            window.preloadAhead(url)
            await until(20) { window.headStart.isFinished && window.headStart.holds(url) }
        }
        let start = Date()
        window.go(to: url.absoluteString)
        await until(30) {
            guard let web = window.selectedWebView else { return false }
            return !web.isLoading && web.url?.host == url.host
        }
        let loaded = Date().timeIntervalSince(start) * 1000
        // Its first paint by the page's own clock (a page loaded ahead painted before Return: it's on screen as the
        // tab takes it, so it counts as the next frame).
        let probe = "const p = performance.getEntriesByType('paint').find(e => e.name === 'first-contentful-paint'); " +
                    "return p ? performance.timeOrigin + p.startTime : 0;"
        let painted = (try? await window.selectedWebView?.callAsyncJavaScript(probe, contentWorld: .defaultClient)) as? Double ?? 0
        let paint = painted > 0 ? max(16, painted - start.timeIntervalSince1970 * 1000) : loaded
        return (paint, loaded)
    }

    private static func until(_ seconds: Double, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

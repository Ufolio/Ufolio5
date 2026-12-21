import AppKit

/// What the live search results' preview shows of a page Head Start has loaded: its picture and description and, for a
/// search, the answer the engine puts at the top and its first few results, so you can read them without clicking through.
struct PagePeek: Equatable {
    struct Result: Equatable, Identifiable {
        let title: String
        let url: URL
        let snippet: String
        var id: URL { url }
        var site: String { url.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "" }
    }
    var picture: NSImage?
    var summary = ""
    var answer = ""
    var results: [Result] = []

    static func == (a: Self, b: Self) -> Bool {
        a.picture === b.picture && a.summary == b.summary && a.answer == b.answer && a.results == b.results
    }

    /// Read from the page in Ufolio's own world. The engines' answer boxes (Google, Bing, DuckDuckGo, Ecosia, Brave),
    /// then the first three results with their snippets. Plain text only, kept short.
    static let script = #"""
    (() => {
      const t = s => (s || '').replace(/\s+/g, ' ').trim();
      const first = sels => { for (const s of sels) { for (const e of document.querySelectorAll(s)) { const v = t(e.innerText); if (v) return v; } } return ''; };
      const answer = first(['.Z0LcW', '.IZ6rdc', '[data-attrid="wa:/description"] span', '.hgKElc', '.kno-rdesc > span',
        '.b_focusTextLarge', '.b_focusTextMedium', '.b_focusTextSmall', '#b_results .b_ans .b_paractl',
        '[data-testid="about"] [data-testid="about-text"]', '.module__text', '.snippet[data-type="infobox"] .description',
        '.answer-card__text', '.entity-card__description']);
      const results = [];
      const heads = document.querySelectorAll('#search a > h3, #rso a h3, #b_results li.b_algo h2 a, article[data-testid="result"] h2 a, .result__title a, .result-title a, #results .snippet a.heading-serpresult, .web-result a.result__a');
      for (const h of heads) {
        const a = h.closest('a') || h;
        const url = a.href || '';
        // Not the engine's own searches ("Images for …", "Videos"): they took a result's place.
        if (!/^https?:/.test(url) || results.some(r => r.url === url)) continue;
        try { const u = new URL(url); if (u.hostname === location.hostname && /search/.test(u.pathname)) continue; } catch (e) { continue; }
        const box = a.closest('[data-hveid], .g, .MjjYud, li.b_algo, article, .result, .snippet, .web-result');
        const s = box && box.querySelector('.VwiC3b, [data-sncf], .b_caption p, .b_lineclamp2, [data-result="snippet"], .result__snippet, .snippet-description, .result-snippet, .generic-snippet .content');
        results.push({ title: t(h.innerText).slice(0, 140), url, snippet: (s ? t(s.innerText) : '').slice(0, 220) });
        if (results.length >= 3) break;
      }
      const d = document.querySelector('meta[name=description], meta[property="og:description"]');
      return JSON.stringify({ answer: answer.slice(0, 320), results, summary: d ? t(d.content).slice(0, 240) : '' });
    })()
    """#

    /// What the script returned: anything odd is left out (only web addresses, no empty titles).
    static func read(_ json: String) -> PagePeek {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return PagePeek() }
        var peek = PagePeek()
        peek.answer = (object["answer"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        peek.summary = (object["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        peek.results = (object["results"] as? [[String: Any]] ?? []).compactMap { row in
            guard let title = (row["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  let text = row["url"] as? String, let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            else { return nil }
            return Result(title: String(title.prefix(140)), url: url, snippet: String((row["snippet"] as? String ?? "").prefix(220)))
        }.prefix(3).map { $0 }
        return peek
    }
}

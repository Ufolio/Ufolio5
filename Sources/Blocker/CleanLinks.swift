import Foundation
import WebKit

/// Removes tracking tags from web addresses: the bits companies add to links so they can
/// follow you from one site to the next (utm_source, fbclid, gclid…). The page is the same
/// without them.
enum CleanLinks {
    /// Tracking parameters removed everywhere.
    private static let everywhere: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid",
        "li_fat_id", "igshid", "igsh", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp",
        "hsctatracking", "mkt_tok", "vero_id", "vero_conv", "oly_anon_id", "oly_enc_id", "rb_clickid",
        "s_cid", "sc_cid", "wickedid", "_openstat", "epik", "ref_src", "ref_url", "srsltid", "_kx",
        "gad_source", "gad_campaignid", "irclickid", "cmpid", "zanpid", "spm", "scm",
        // Google's cross-site linker, Branch, Eloqua, Vero and Facebook's older share tags (they slipped through).
        "_gl", "_ga", "_branch_match_id", "elqtrackid", "elqtrack", "vgo_ee", "fb_action_ids", "fb_action_types", "fb_source",
    ]
    /// Prefixes removed everywhere (utm_source, utm_medium, …; pk_campaign…).
    private static let prefixes = ["utm_", "pk_", "piwik_", "mtm_", "hsa_", "ga_"]
    /// Parameters that only mean tracking on particular sites.
    private static let perSite: [String: Set<String>] = [
        "youtube.com": ["si", "pp", "feature"], "youtu.be": ["si", "feature"],
        "open.spotify.com": ["si", "context"], "x.com": ["s", "t"], "twitter.com": ["s", "t"],
        "instagram.com": ["igshid", "igsh"], "amazon.co.uk": ["ref", "ref_", "pf_rd_r", "pf_rd_p", "pd_rd_r", "pd_rd_w", "pd_rd_wg", "content-id"],
        "amazon.com": ["ref", "ref_", "pf_rd_r", "pf_rd_p", "pd_rd_r", "pd_rd_w", "pd_rd_wg", "content-id"],
        "linkedin.com": ["trk", "trkinfo", "lipi", "trackingid"],
    ]

    static var isEnabled: Bool { Prefs.bool(Prefs.cleanLinks) && Live.isOn("cleanLinks") }

    /// The address without tracking tags, or nil if there was nothing to remove.
    static func cleaned(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = components.percentEncodedQuery, !query.isEmpty else { return nil }
        // Its final dot off too ("youtube.com." is youtube.com): a site's own tags were kept there.
        let host = ContentBlocker.normalize(url.host ?? "")
        guard Live.isOn("cleanLinks", host: host) else { return nil }
        // Amazon's tags on every Amazon store (amazon.de, .co.jp, .com.au…), not only .com and .co.uk.
        let siteRules = perSite.first { host == $0.key || host.hasSuffix("." + $0.key) }?.value
            ?? (Domains.site(host).hasPrefix("amazon.") ? perSite["amazon.com"] : nil) ?? []
        let pushed = LivePack.shared.trackingTags   // more tags from PushQuick
        // Work on the raw, still-encoded pieces, so everything kept stays exactly as it was.
        let pieces = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = pieces.filter { piece in
            let rawName = piece.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
            let name = (rawName.removingPercentEncoding ?? rawName).lowercased()
            if everywhere.contains(name) || siteRules.contains(name) || pushed.contains(name) { return false }
            if prefixes.contains(where: name.hasPrefix) { return false }
            return true
        }
        guard kept.count != pieces.count else { return nil }
        components.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        return components.url
    }

    // MARK: Debouncing and De-AMP

    /// Tracking redirects: the real address is in a parameter, so go straight there. Not a site's
    /// own "you're leaving" safety page (LinkedIn's /safety/go, Steam's /linkfilter, YouTube's
    /// /redirect): those warn you about risky links, so you still see them.
    private static let redirectors: [(host: String, path: String, params: [String])] = [
        ("google.com", "/url", ["q", "url"]),
        ("l.facebook.com", "/l.php", ["u"]), ("lm.facebook.com", "/l.php", ["u"]),
        ("l.instagram.com", "/", ["u"]), ("l.threads.net", "/", ["u"]),
        ("out.reddit.com", "/", ["url"]),
        ("t.umblr.com", "/redirect", ["z"]),
        ("slack-redir.net", "/link", ["url"]), ("away.vk.com", "/away.php", ["to"]),
        ("disq.us", "/url", ["url"]),
        ("exit.sc", "/", ["url"]), ("href.li", "/", []), ("deref-gmx.net", "/mail/client", ["redirectUrl"]),
        ("deref-web.de", "/mail/client", ["redirectUrl"]), ("click.linksynergy.com", "/", ["murl"]),
    ]

    static var debounceEnabled: Bool { Prefs.bool(Prefs.debounceLinks) }
    static var deAMPEnabled: Bool { Prefs.bool(Prefs.deAMP) }

    /// Where a tracking redirect or AMP link really points, or nil.
    static func skipRedirect(_ url: URL) -> URL? {
        guard let host = url.host.map(ContentBlocker.normalize) else { return nil }   // "l.facebook.com." too
        if deAMPEnabled, let real = unAMP(url, host: host) { return real }
        guard debounceEnabled, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        for rule in redirectors where host == rule.host || host.hasSuffix("." + rule.host)
            || (rule.host == "google.com" && isGoogle(host)) {
            guard url.path.hasPrefix(rule.path) else { continue }
            var target: String?
            if rule.params.isEmpty {
                // href.li/?https://…: as it is, decoded only when it's encoded as a whole ("https%3A…"). Decoding it all
                // turned its own %26 and %3D into real separators (?q=a%26b opened ?q=a&b).
                let query = components.percentEncodedQuery
                target = query?.lowercased().hasPrefix("http%3a") == true ? query?.removingPercentEncoding : query
                // Its "#section" too, read as href.li's own: the page opened at the top.
                if let section = components.percentEncodedFragment, let whole = target, !whole.contains("#") { target = whole + "#" + section }
            } else {
                target = rule.params.lazy.compactMap { name in components.queryItems?.first { $0.name == name }?.value }.first
            }
            // Disqus puts a signature after the address ("https://example.com/page:oI3vQ…"): the page wasn't found.
            if rule.host == "disq.us", let signature = target?.range(of: #":[A-Za-z0-9_-]{10,}$"#, options: .regularExpression) {
                target?.removeSubrange(signature)
            }
            if let target, let real = validTarget(target, from: host) { return real }
        }
        return nil
    }

    /// Google's AMP copies of articles → the publisher's own page.
    private static func unAMP(_ url: URL, host: String) -> URL? {
        // As written (a trailing slash kept: "/news/" isn't always "/news"), with the query carried over.
        let path = url.path(percentEncoded: true)
        let query = url.query(percentEncoded: true).map { "?" + $0 } ?? ""
        if isGoogle(host), path.hasPrefix("/amp/") {
            var rest = String(path.dropFirst("/amp/".count))
            let secure = rest.hasPrefix("s/")
            if secure { rest = String(rest.dropFirst(2)) }
            return validTarget((secure ? "https://" : "http://") + rest + query, from: host)
        }
        if host.hasSuffix(".cdn.ampproject.org") {
            let parts = path.split(separator: "/", maxSplits: 3).map(String.init)   // ["c" or "v", "s"?, host, path]
            guard parts.count >= 3, ["c", "v"].contains(parts[0]) else { return nil }
            let secure = parts[1] == "s"
            let tail = secure ? parts.dropFirst(2) : parts.dropFirst(1)
            // The query too: "…/article.php?id=123" lost its "?id=123" and opened the wrong page.
            return validTarget((secure ? "https://" : "http://") + tail.joined(separator: "/") + query, from: host)
        }
        return nil
    }

    /// Google in any country: google.com, google.co.uk, google.de, google.com.au… (Only
    /// google.com was recognised, so UK users' Google redirects and AMP links weren't skipped.)
    static func isGoogle(_ host: String) -> Bool {
        let site = Domains.site(host)
        guard site.hasPrefix("google.") else { return false }
        return site.dropFirst("google.".count).range(of: #"^[a-z]{2,3}(\.[a-z]{2})?$"#, options: .regularExpression) != nil
    }

    private static func validTarget(_ text: String, from host: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let target = url.host?.lowercased(), !target.isEmpty, target.strippingWWW != host else { return nil }
        return url
    }

    /// AMP pages reached directly: hop to the publisher's normal page (runs in Hush's own world).
    static let deAMPScript = WKUserScript(source: """
    (function () {
      var html = document.documentElement;
      if (!html || !(html.hasAttribute('amp') || html.hasAttribute('⚡'))) return;
      var link = document.querySelector('link[rel="canonical"]');
      if (!link || !/^https?:/.test(link.href)) return;
      // Only to another page: a canonical naming this one (give or take http, www, a trailing slash, the query or a
      // #section) used to reload it forever, or drop the #section.
      var to = new URL(link.href), here = new URL(location.href);
      function same(u) { return u.hostname.replace(/^www\\./, '') + u.pathname.replace(/\\/+$/, ''); }
      if (same(to) === same(here)) return;
      try { if (sessionStorage.getItem('__ufolioDeAMP') === link.href) return; sessionStorage.setItem('__ufolioDeAMP', link.href); } catch (e) {}
      location.replace(link.href);
    })();
    """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)

    /// For copying: the clean address, or the original if it was already clean.
    static func clean(_ url: URL) -> URL { cleaned(url) ?? url }
}

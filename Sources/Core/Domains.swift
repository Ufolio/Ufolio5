import Foundation

/// A host's site ("news.bbc.co.uk" → "bbc.co.uk"), as Ufolio2 groups them.
enum Domains {
    static let twoPartSuffixes: Set<String> = Set([
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "ltd.uk", "plc.uk", "net.uk", "sch.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "co.nz", "org.nz", "co.jp", "ne.jp", "or.jp",
        "co.in", "co.za", "com.br", "com.mx", "com.ar", "com.tr", "com.cn", "com.hk", "com.sg", "com.tw",
        "co.kr", "co.id", "com.my", "com.ph", "co.il", "com.ua", "com.pl", "co.at", "com.es", "com.co",
        "com.vn", "co.th", "com.pk", "com.ng", "ac.jp", "org.in",
        // Sold as if they were a country's own endings. Missing, every shop on uk.com was one "site": a one-time code kept
        // for one was offered on the others, and forgetting one signed you out of them all.
        "uk.com", "gb.com", "us.com", "eu.com", "de.com", "co.com", "br.com", "cn.com", "jpn.com", "sa.com", "za.com",
        "ru.com", "gb.net", "uk.net", "se.net", "in.net", "eu.org",
    ]).union(sharedHosts)
    /// Hosts where everyone gets a subdomain: each one is its own site (Lookalike uses this list too).
    static let sharedHosts: Set<String> = [
        "github.io", "gitlab.io", "vercel.app", "netlify.app", "pages.dev", "herokuapp.com", "blogspot.com", "web.app",
        "appspot.com", "azurewebsites.net", "cloudfront.net", "firebaseapp.com", "workers.dev", "myshopify.com",
        "onrender.com", "fly.dev", "glitch.me", "wordpress.com", "tumblr.com", "substack.com",
        // Missing, everyone on them was one "site": kept, lowered or shredded together, and a fake
        // "paypa1.wixsite.com" never stood out from wixsite.com.
        "sharepoint.com", "wixsite.com", "ngrok-free.app", "ngrok.io", "ngrok.app", "neocities.org", "r2.dev",
        "nip.io", "sslip.io", "repl.co", "replit.app", "github.dev", "surge.sh", "carrd.co", "webflow.io",
        "framer.app", "framer.website", "weebly.com", "square.site", "godaddysites.com", "translate.goog",
        "googleusercontent.com", "azurestaticapps.net", "amplifyapp.com", "deno.dev", "railway.app", "up.railway.app",
        // Switching Force Field off on one Read the Docs project switched it off on all of them.
        "readthedocs.io", "notion.site", "itch.io", "gitbook.io",
        "trycloudflare.com", "duckdns.org", "bitbucket.io", "codeberg.page", "hf.space", "streamlit.app", "lovable.app",
        "canva.site", "mystrikingly.com", "bubbleapps.io",
        // Shared hosts a Vault attacker named (each customer's its own): missing, a passkey made on one was offered to
        // every other customer's page beneath it.
        "ondigitalocean.app", "cloudfunctions.net", "pythonanywhere.com", "run.app",
    ]
    /// Shared hosts three (or four) labels long ("x.s3.amazonaws.com", "x.blogspot.co.uk", "x.web.core.windows.net").
    static let threePartSuffixes: Set<String> = [
        "s3.amazonaws.com", "blogspot.co.uk", "blogspot.com.au", "elasticbeanstalk.com", "up.railway.app",
        "web.core.windows.net", "blob.core.windows.net",
    ]
    /// Second-level names countries use as suffixes ("souq.com.sa" is souq's, not com.sa's): a country's
    /// missing from the list above made every site under it one "site", shredded and protected together.
    static let genericSecondLevel: Set<String> = ["com", "co", "org", "net", "gov", "edu", "ac", "or", "ne", "go", "gob", "nic", "mil"]

    static func site(_ host: String) -> String {
        // IP addresses are whole sites, so local devices ending in .1.1 aren't lumped together.
        let lower = host.lowercased()
        if lower.contains(":") || (!lower.isEmpty && lower.allSatisfy { $0.isNumber || $0 == "." }) { return lower }
        // "www." comes off, unless what's left is a shared host itself: "www.netlify.app" is one customer's site, not
        // netlify.app's (a passkey made there was for the whole shared host).
        let bare = lower.strippingWWW
        let shared = twoPartSuffixes.contains(bare) || threePartSuffixes.contains(bare)
        let parts = (shared ? lower : bare).split(separator: ".").map(String.init)
        guard parts.count > 2 else { return parts.joined(separator: ".") }
        // Four labels too ("x.web.core.windows.net"): checked only three at a time, every Azure site was one "windows.net".
        for n in [4, 3] where parts.count > n && threePartSuffixes.contains(parts.suffix(n).joined(separator: ".")) {
            return parts.suffix(n + 1).joined(separator: ".")
        }
        // Amazon S3 in a region ("x.s3.eu-west-2.amazonaws.com", "x.s3-website.eu-west-2.amazonaws.com"): each bucket.
        if parts.count > 3, parts.last == "com", parts[parts.count - 2] == "amazonaws",
           let s3 = parts.lastIndex(where: { $0 == "s3" || $0.hasPrefix("s3-") || $0.hasPrefix("s3.") }), s3 > 0 {
            return parts[(s3 - 1)...].joined(separator: ".")
        }
        let lastTwo = parts.suffix(2).joined(separator: ".")
        if twoPartSuffixes.contains(lastTwo) { return parts.suffix(3).joined(separator: ".") }
        if parts[parts.count - 1].count == 2, genericSecondLevel.contains(parts[parts.count - 2]) { return parts.suffix(3).joined(separator: ".") }
        return lastTwo
    }
}

extension String {
    var strippingWWW: String { hasPrefix("www.") ? String(dropFirst(4)) : self }
}

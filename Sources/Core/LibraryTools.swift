import Foundation

// MARK: Bringing bookmarks in, and taking them out

/// A bookmark read from another browser, before it's added (only if it's new).
struct ImportedBookmark: Equatable {
    var title: String
    var url: URL
    /// The folder it was in (nil: the browser's own bar, or no folder: Favourites here).
    var folder: String?
}

enum BookmarkImport {
    /// The bookmarks file every browser exports (Safari: File › Export › Bookmarks; Firefox,
    /// Chrome, Edge, Arc alike). Ufolio's folders don't nest, so each bookmark keeps the folder
    /// it was directly in; the browser's bar becomes Favourites. Only web pages: bookmarklets
    /// and the like are left out.
    static func html(_ text: String) -> [ImportedBookmark] {
        var marks: [ImportedBookmark] = []
        var folders: [String?] = []      // one per open <DL>
        var pendingFolder: String?? = nil   // the <H3> just read, for the <DL> that follows
        // A name or title never runs past the next "<" (browsers write it as &lt;): read to the end of the file
        // instead, a file of unclosed <A> tags took minutes for each, and held Ufolio up.
        let pattern = #"<H3([^<>]*)>([^<]*)</H3>|<DL>|</DL>|<A\s+([^<>]*)>([^<]*)</A>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let ns = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let whole = ns.substring(with: match.range).uppercased()
            func group(_ i: Int) -> String { match.range(at: i).location == NSNotFound ? "" : ns.substring(with: match.range(at: i)) }
            if whole.hasPrefix("<H3") {
                let isBar = group(1).uppercased().contains("PERSONAL_TOOLBAR_FOLDER")
                let name = decode(group(2)).trimmingCharacters(in: .whitespacesAndNewlines)
                // A folder with no name (Chrome and Firefox allow one): its bookmarks go in the folder it's in, rather than
                // in one listed as a blank row.
                pendingFolder = .some(isBar || BookmarkStore.isFavouritesFolder(name) ? nil : name.isEmpty ? (folders.last ?? nil) : name)
            } else if whole == "<DL>" {
                let folder: String? = if let pending = pendingFolder { pending } else { folders.last ?? nil }
                folders.append(folder)
                pendingFolder = nil
            } else if whole == "</DL>" {
                if !folders.isEmpty { folders.removeLast() }
            } else if let href = attribute("HREF", in: group(3)), let url = URL(string: decode(href)),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                let title = decode(group(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                marks.append(ImportedBookmark(title: title.isEmpty ? (url.host ?? url.absoluteString) : title,
                                              url: url, folder: folders.last ?? nil))
            }
        }
        return marks
    }

    /// Chrome's own bookmarks file (also Edge's, Brave's, Arc's), read straight from its profile.
    static func chrome(_ data: Data) -> [ImportedBookmark] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = json["roots"] as? [String: Any] else { return [] }
        var marks: [ImportedBookmark] = []
        func walk(_ node: [String: Any], folder: String?) {
            let name = (node["name"] as? String) ?? ""
            if node["type"] as? String == "url" {
                if let s = node["url"] as? String, let url = URL(string: s), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    marks.append(ImportedBookmark(title: name.isEmpty ? (url.host ?? s) : name, url: url, folder: folder))
                }
            } else {
                for child in (node["children"] as? [[String: Any]]) ?? [] {
                    // A folder named Favorites (Edge's bar, or yours) is Ufolio's Favourites.
                    // One with no name: its bookmarks go in the folder it's in (it was listed as a blank row).
                    let name = ((child["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let inside = name.isEmpty ? folder : BookmarkStore.isFavouritesFolder(name) ? nil : name
                    walk(child, folder: child["type"] as? String == "folder" ? inside : folder)
                }
            }
        }
        for key in ["bookmark_bar", "other", "synced"] {
            guard let root = roots[key] as? [String: Any] else { continue }
            walk(root, folder: key == "bookmark_bar" ? nil : root["name"] as? String)
        }
        return marks
    }

    /// Where Chrome-like browsers keep their bookmarks on this Mac, with their names.
    static var chromeLikeFiles: [(browser: String, file: URL)] {
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        // Arc has its own import (ArcSidebar): its bookmarks file holds almost nothing.
        return [("Google Chrome", "Google/Chrome"), ("Microsoft Edge", "Microsoft Edge"), ("Brave", "BraveSoftware/Brave-Browser")]
            .map { ($0.0, support.appendingPathComponent($0.1).appendingPathComponent("Default/Bookmarks")) }
            .filter { FileManager.default.isReadableFile(atPath: $0.1.path) }
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        // HREF's made once: made afresh for every link, a file of thousands of bookmarks compiled thousands.
        let made: NSRegularExpression? = name == "HREF" ? hrefPattern
            : (try? NSRegularExpression(pattern: name + #"\s*=\s*"([^"]*)""#, options: .caseInsensitive))
        guard let regex = made,
              let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length)) else { return nil }
        return (tag as NSString).substring(with: match.range(at: 1))
    }
    private static let hrefPattern = try? NSRegularExpression(pattern: #"HREF\s*=\s*"([^"]*)""#, options: .caseInsensitive)

    /// HTML's character codes in a title or address, named (&amp;) or numbered (&#8217; &#x2019;),
    /// read in one pass so an escaped "&amp;#39;" stays as written.
    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let named = ["lt": "<", "gt": ">", "quot": "\"", "apos": "'", "amp": "&", "nbsp": " "]
        let ns = s as NSString
        var out = "", last = 0
        for match in entity.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let code = ns.substring(with: match.range(at: 1))
            let number: UInt32? = code.hasPrefix("#x") || code.hasPrefix("#X") ? UInt32(code.dropFirst(2), radix: 16)
                : code.hasPrefix("#") ? UInt32(code.dropFirst()) : nil
            // Never "&#0;" as a hidden null character in an imported title: left as written, as browsers show it.
            guard number != 0, let char = number.flatMap(Unicode.Scalar.init).map(String.init) ?? named[code.lowercased()] else { continue }
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last)) + char
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }
    private static let entity = try! NSRegularExpression(pattern: "&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});")
}

enum BookmarkExport {
    /// Every bookmark in the standard bookmarks file, which every browser can import: Favourites
    /// in the bar, then each folder.
    /// `folders`: every folder in order, empty ones too (nil: the bookmarks' own).
    static func html(_ items: [Bookmark], folders: [String]? = nil) -> String {
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        func links(_ marks: [Bookmark], indent: String) -> String {
            marks.map { "\(indent)<DT><A HREF=\"\(escape($0.url.absoluteString))\">\(escape($0.title))</A>\n" }.joined()
        }
        var out = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
        <TITLE>Bookmarks</TITLE>
        <H1>Bookmarks</H1>
        <DL><p>
            <DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Favourites</H3>
            <DL><p>

        """
        out += links(items.filter { BookmarkStore.isFavouritesFolder($0.folder) }, indent: "        ")
        out += "    </DL><p>\n"
        var seen = Set<String>()
        for folder in (folders ?? items.compactMap(\.folder)) where !BookmarkStore.isFavouritesFolder(folder) && seen.insert(folder).inserted {
            out += "    <DT><H3>\(escape(folder))</H3>\n    <DL><p>\n"
            out += links(items.filter { $0.folder == folder }, indent: "        ")
            out += "    </DL><p>\n"
        }
        return out + "</DL><p>\n"
    }
}

// MARK: History, a site at a time

/// History's pages from one site (bbc.co.uk: its news, sport, www…), shown as one row you open.
struct HistoryGroup: Identifiable {
    let site: String
    let entries: [HistoryEntry]
    var id: String { site }

    /// Most recent site first, each site's pages in the order given.
    static func bySite(_ entries: [HistoryEntry]) -> [HistoryGroup] {
        var order: [String] = [], pages: [String: [HistoryEntry]] = [:]
        for entry in entries {
            let site = Domains.site(entry.url.host ?? entry.url.absoluteString)
            if pages[site] == nil { order.append(site) }
            pages[site, default: []].append(entry)
        }
        return order.map { HistoryGroup(site: $0, entries: pages[$0] ?? []) }
    }
}

// MARK: Tidy Up

/// Whether a bookmark's page is gone for good: its site no longer exists, or the page says it's
/// gone. A page that's slow, turns robots away or wants you signed in is still alive.
enum LinkHealth {
    /// Only public web pages are checked. A site on your home or work network (a NAS, a printer,
    /// an intranet) can't be reached from elsewhere, so away from it every one looked closed.
    /// Only https: Ufolio's own requests may not use plain http (App Transport Security covers web pages only), so an
    /// http bookmark's check was refused before the site was asked, and it counted as fine. Not asked: can't tell.
    static func canCheck(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", var host = url.host?.lowercased() else { return false }
        // With its final dot ("192.168.1.1.", "router.local.") it's the same machine, and a redirect there got past every check.
        while host.hasSuffix(".") { host.removeLast() }
        guard host.contains("."), !AddressInput.isLocal(host), !host.contains(":") else { return false }
        // Numbers written another way ("127.1", "0x7f.0.0.1", "0177.0.0.1") reach the same machine as the usual form, which
        // the check above can't see: an address of numbers is asked only as the usual four.
        if let last = host.split(separator: ".").last, last.hasPrefix("0x") || last.allSatisfy({ $0.isASCII && $0.isNumber }) {
            let parts = host.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4, parts.allSatisfy({ part in
                part.count <= 3 && part.allSatisfy({ $0.isASCII && $0.isNumber }) && (part == "0" || !part.hasPrefix("0"))
                    && (Int(part).map { $0 <= 255 } ?? false)
            }) else { return false }
            // The shared range (100.64.0.0/10: Tailscale, a carrier's own network) is devices of yours too: a bookmark,
            // or a redirect, sent the check to them.
            if parts[0] == "100", let second = Int(parts[1]), (64...127).contains(second) { return false }
        }
        return ![".home", ".lan", ".corp", ".internal", ".intranet", ".localdomain", ".home.arpa"].contains { host.hasSuffix($0) }
    }

    static func isDead(status: Int?, errorCode: Int?) -> Bool {
        if let status { return status == 404 || status == 410 }
        // Refused by App Transport Security (an https page sent on to http): the site wasn't asked, so can't tell.
        guard let errorCode, errorCode != NSURLErrorAppTransportSecurityRequiresSecureConnection else { return false }
        return [NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed].contains(errorCode)
    }
}

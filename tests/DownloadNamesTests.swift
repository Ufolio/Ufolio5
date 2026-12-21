import Foundation

func registerDownloadNamesTests() {
    test("Download names: a run of spaces can't hide the real ending") {
        let padded = DownloadNames.safe("invoice.pdf" + String(repeating: " ", count: 80) + ".command")
        expect(padded == "invoice.pdf .command", "spaces squeezed to one: \(padded)")
        expect(DownloadNames.safe("a\u{3000}\u{3000}\u{00A0}b.txt") == "a b.txt", "other kinds of space too")
    }
    test("download names: unsafe names stay in the Downloads folder") {
        expect(DownloadNames.safe("../../etc/passwd") == "passwd", "path parts dropped")
        expect(DownloadNames.safe(".hidden.sh") == "hidden.sh", "no hidden files")
        expect(DownloadNames.safe("a:b.txt") == "a-b.txt", "no colons")
        expect(DownloadNames.safe("   ") == "Download", "never empty")
        expect(DownloadNames.safe("invoice\u{202E}fdp.exe") == "invoicefdp.exe", "no right-to-left override hiding the real extension")
        expect(DownloadNames.safe("photo.jpg\u{2028}.command") == "photo.jpg .command", "no line separator hiding the real extension")
        let family = "👨\u{200D}👩\u{200D}👧.png"
        expect(DownloadNames.safe(family) == family, "joiners kept, so an emoji family stays whole")
        expect(DownloadNames.safe("می\u{200C}خواهم.txt") == "می\u{200C}خواهم.txt", "the non-joiner kept, so Persian reads right")
        expect(DownloadNames.safe("a\u{2060}b\u{FEFF}.txt") == "ab.txt", "other invisible characters still go")
        expect(DownloadNames.safe(". report.pdf") == "report.pdf", "no leading space left after the dot")
        expect(DownloadNames.safe(". . .x") == "x", "dots and spaces both go")
        let safe = DownloadNames.safe(String(repeating: "x", count: 300) + ".zip")
        expect(safe.hasSuffix(".zip") && safe.utf8.count <= 200, "long names keep their extension")
        let cjk = DownloadNames.safe(String(repeating: "報告", count: 100) + ".pdf")
        expect(cjk.hasSuffix(".pdf") && cjk.utf8.count <= 200, "Chinese names within the byte limit (\(cjk.utf8.count))")
        let longExt = DownloadNames.safe("a." + String(repeating: "x", count: 300))
        expect(longExt.utf8.count <= 200, "a long extension is cut too (\(longExt.utf8.count))")
    }
    test("download names: copies numbered as the Finder does") {
        let folder = URL(fileURLWithPath: "/D")
        let taken: Set<String> = ["/D/report.pdf", "/D/report 2.pdf", "/D/notes"]
        let exists = { (u: URL) in taken.contains(u.path) }
        expect(DownloadNames.free("report.pdf", in: folder, exists: exists).lastPathComponent == "report 3.pdf", "next free number")
        expect(DownloadNames.free("notes", in: folder, exists: exists).lastPathComponent == "notes 2", "no extension")
        expect(DownloadNames.free("new.txt", in: folder, exists: exists).lastPathComponent == "new.txt", "free name kept")
    }
}

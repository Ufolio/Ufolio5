import Foundation

func registerDownloadNamesTests() {
    test("download names: unsafe names stay in the Downloads folder") {
        expect(DownloadNames.safe("../../etc/passwd") == "passwd", "path parts dropped")
        expect(DownloadNames.safe(".hidden.sh") == "hidden.sh", "no hidden files")
        expect(DownloadNames.safe("a:b.txt") == "a-b.txt", "no colons")
        expect(DownloadNames.safe("   ") == "Download", "never empty")
        let safe = DownloadNames.safe(String(repeating: "x", count: 300) + ".zip")
        expect(safe.hasSuffix(".zip") && safe.utf8.count <= 200, "long names keep their extension")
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

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit
import os

// MARK: Downloads

/// Every download in this run of Ufolio, newest first. Files go straight into the Downloads folder
/// under the name the site suggests (made safe, and never over an existing file); macOS marks them
/// as downloaded from the web (LSFileQuarantineEnabled), so Gatekeeper checks them before they open.
@MainActor
final class DownloadCenter: NSObject, ObservableObject, WKDownloadDelegate {
    static let shared = DownloadCenter()

    @Published private(set) var items: [DownloadItem] = []
    /// How far the downloads under way have got together (nil when none is), for the toolbar's ring.
    @Published private(set) var progress: Double?
    /// True while some download's size is unknown, so the ring spins instead of filling.
    @Published private(set) var indeterminate = false
    /// Changes when a download finishes, so the button can give a little bounce.
    @Published private(set) var finished = 0
    /// The download that finished last: only windows it belongs to bounce.
    private(set) weak var lastFinished: DownloadItem?

    private var byDownload: [ObjectIdentifier: DownloadItem] = [:]

    func adopt(_ download: WKDownload) {
        // From the first download, however it's saved: started only when a folder was chosen for one, a download
        // that waited in the background to ask, or was saved straight to Downloads, never left the list after a day
        // (Settings' Remove download items), and its part-file stayed in Downloads if Ufolio quit while it ran.
        DownloadAutoRemover.start()
        download.delegate = self
        let item = DownloadItem(download: download, center: self)
        // Where its page is now: a tab opened only for a download has gone by the time it asks where to save.
        item.startedIn = download.webView?.window
        item.startedShown = download.webView.map(Self.isShown) ?? false
        byDownload[ObjectIdentifier(download)] = item
        items.insert(item, at: 0)
        refresh()
    }

    private static func isShown(_ page: WKWebView) -> Bool {
        page.window?.isVisible == true && !page.isHiddenOrHasHiddenAncestor && page.visibleRect.width > 0
    }

    func remove(_ item: DownloadItem) {
        item.cancel()
        Self.trashPartial(item)
        items.removeAll { $0 === item }
        refresh()
    }

    /// Clears a window's finished, failed and stopped downloads from its list (finished files stay).
    /// `keepingPaused`: those you can carry on with stay, with what has arrived (Clear sent a paused file's to the Bin).
    func clear(in data: WKWebsiteDataStore, keepingPaused: Bool = false) {
        let going = items.filter { $0.state != .running && $0.belongs(to: data) && !(keepingPaused && $0.isPaused) }
        going.forEach(Self.trashPartial)
        items.removeAll { item in going.contains { $0 === item } }
        refresh()
    }

    /// Ufolio quitting: the list isn't kept, so nothing can resume after it. Downloads still under way stop, and every
    /// part-file goes to the Bin (each stayed in Downloads under its real name, a cut-short file that looked whole).
    func quitting() {
        for item in items where item.state == .running { item.cancel() }
        items.forEach(Self.trashPartial)
    }

    /// A stopped or failed download's part-file, once it can no longer be resumed from the list: to the Trash. Left
    /// under its real name, it looked like a whole file in Downloads ("installer.dmg", cut short).
    private static func trashPartial(_ item: DownloadItem) {
        guard item.state == .stopped || item.state == .failed, let file = item.file,
              FileManager.default.fileExists(atPath: file.path) else { return }
        try? FileManager.default.trashItem(at: file, resultingItemURL: nil)
    }

    /// A private window closed: its list goes with it. One still downloading finishes and saves
    /// its file first, then goes too, so nothing keeps the window's private website data alive.
    func closing(private data: WKWebsiteDataStore) {
        for item in items where item.state == .running && item.belongs(to: data) { item.dropWhenDone = true }
        clear(in: data)
    }

    /// A download that has ended, if its private window has closed: out of the list. One that failed takes its
    /// part-file to the Bin, as Clear does: nothing could resume it now, and it stayed in Downloads under its real name.
    private func dropIfLeft(_ item: DownloadItem) {
        guard item.dropWhenDone else { return }
        Self.trashPartial(item)
        items.removeAll { $0 === item }
    }

    /// Recomputed at most every tenth of a second by the items, never for every packet.
    func refresh() {
        // Only what changed is published: each set, even to the same value, redrew every window's button and list.
        // (A download ending still redraws the list, for its Clear button, when the ring reads the same.)
        let now = Self.progress(of: items)
        let running = items.reduce(0) { $0 + ($1.state == .running ? 1 : 0) }
        if running != lastRunning { lastRunning = running; objectWillChange.send() }
        if progress != now.progress { progress = now.progress }
        if indeterminate != now.indeterminate { indeterminate = now.indeterminate }
    }
    private var lastRunning = 0

    /// How far a window's own downloads have got (its profile's, or its private window's): a
    /// private window's download never fills the ring in a normal window, nor one profile's in
    /// another's, as the list never shows them there. Read when `progress` changes, so no
    /// oftener than the items catch up.
    func progress(in data: WKWebsiteDataStore) -> (progress: Double?, indeterminate: Bool) {
        Self.progress(of: items.filter { $0.belongs(to: data) })
    }

    private static func progress(of items: [DownloadItem]) -> (progress: Double?, indeterminate: Bool) {
        let running = items.filter { $0.state == .running }
        if running.isEmpty { return (nil, false) }
        let known = running.filter { $0.total > 0 }
        // Added up as decimals: a server says how big its file is, and two absurd sizes together were past the largest
        // whole number, which stopped Ufolio.
        let total = known.reduce(0.0) { $0 + Double($1.total) }
        let received = known.reduce(0.0) { $0 + Double(min($1.received, $1.total)) }
        return (total > 0 ? received / total : 0, known.count < running.count)
    }

    fileprivate func didFinish(_ item: DownloadItem) {
        dropIfLeft(item)
        lastFinished = item
        finished += 1
        refresh()
        // Bounces the Downloads stack in the Dock, as Safari's do.
        if let file = item.file {
            DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: file.path)
        }
    }

    // MARK: WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let item = byDownload[ObjectIdentifier(download)] else { return nil }
        // Settings › General › Save downloads to (DownloadsFolder.swift): a folder, or a save panel (nil: cancelled).
        let page = download.webView
        // Resume in Downloads is you asking: its save box comes over the window in front, whichever tab it came from.
        // A minimised window’s page isn’t on screen either: its save box came up over the window you were using.
        let gone = page?.window == nil
        let shown = item.resumedByYou || (gone ? item.startedShown && item.startedIn?.isVisible == true : page.map(Self.isShown) ?? false)
        // The main window, not the key one: that's the Downloads pop-up's, and the save box came down from it.
        let window = item.resumedByYou ? (NSApp.mainWindow ?? page?.window) : page?.window ?? item.startedIn
        // A save box already up (the last download's, or any other): this one waits in Downloads too. Each came up over
        // the last as one more box for the whole app, so a page starting downloads in a loop locked Ufolio behind them.
        let busy = !item.resumedByYou && (NSApp.modalWindow != nil || window?.attachedSheet != nil)
        item.resumedByYou = false
        if !shown || busy, DownloadsFolder.location == .ask {
            // A tab in the background asks nothing over the page you're on: it waits in Downloads, stopped, and Resume
            // asks where to save it. (It was dropped from the list, as if you'd cancelled: gone without a trace.)
            if ["http", "https"].contains(item.source?.scheme?.lowercased() ?? "") {
                item.waitingToAsk()
                refresh()
                return nil
            }
            // A file the page made itself (blob:, data:) can't be fetched again for Resume: it's saved to Downloads
            // (it waited with no way to resume it, and was lost).
            // Names compared as the disk does, accents either way included (as DownloadsFolder's): "Café.pdf" written
            // two ways was two names here, and both downloads wrote to one file.
            let taken = Set(items.filter { $0.state != .done }.compactMap { $0.file.map(DownloadsFolder.key) })
            let destination = DownloadNames.free(DownloadNames.safe(suggestedFilename), in: DownloadsFolder.systemDownloads) {
                FileManager.default.fileExists(atPath: $0.path) || taken.contains(DownloadsFolder.key($0))
            }
            item.started(file: destination, expected: response.expectedContentLength)
            return destination
        }
        guard let destination = await DownloadsFolder.destination(for: DownloadNames.safe(suggestedFilename), window: window, shown: shown) else {
            // You cancelled the save panel: it leaves the list (it stayed, marked "Failed", as if something went wrong).
            byDownload.removeValue(forKey: ObjectIdentifier(download))
            items.removeAll { $0 === item }
            refresh()
            return nil
        }
        item.started(file: destination, expected: response.expectedContentLength)
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        byDownload.removeValue(forKey: ObjectIdentifier(download))?.finished()
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        if let item = byDownload.removeValue(forKey: ObjectIdentifier(download)) {
            item.failed(error, resumeData: resumeData)
            dropIfLeft(item)
        }
        refresh()
    }

}

/// One download: its file, how far it's got and how fast.
@MainActor
final class DownloadItem: ObservableObject, Identifiable {
    enum State { case running, done, failed, stopped }

    let id = UUID()
    /// When it was asked for: the list is by day.
    let began = Date()
    let source: URL?
    @Published private(set) var name: String
    @Published private(set) var file: URL?
    @Published private(set) var state: State = .running
    @Published private(set) var received: Int64 = 0
    @Published private(set) var total: Int64 = 0
    @Published private(set) var bytesPerSecond: Double = 0

    private weak var download: WKDownload?
    private weak var origin: WKWebView?
    /// The website data it was fetched with (its profile's, or a private window's).
    let store: WKWebsiteDataStore?
    /// Its private window has closed: it leaves the list once it ends.
    var dropWhenDone = false
    /// The window its page was in, and whether you could see it, as it began.
    weak var startedIn: NSWindow?
    var startedShown = false

    /// Shown only in windows with the same website data: a private window's downloads never
    /// appear in a normal window, nor one profile's in another's.
    func belongs(to data: WKWebsiteDataStore) -> Bool {
        guard let store else { return data.isPersistent && data.identifier == nil }   // Personal
        return store === data || (store.isPersistent && data.isPersistent && store.identifier == data.identifier)
    }
    /// The page it came from, or once that tab has closed, another page with the same website
    /// data (same profile, private or not), so a stopped or failed download can still carry on.
    private var webView: WKWebView? {
        if let origin { return origin }
        guard let store else { return nil }
        return NSApp.windows.lazy.compactMap { ($0.windowController as? BrowserWindowController)?.selectedWebView }
            .first { $0.configuration.websiteDataStore === store }
    }
    private weak var center: DownloadCenter?
    private var resumeData: Data?
    /// Stopping or starting again, until WebKit has answered: no Resume meanwhile. Stop and Resume share a place in the
    /// row, so a double-click on either pressed Resume before what it carries on from was there: the part-file went to
    /// the Bin and the download started again from nothing.
    @Published private var changing = false
    private var watch: NSKeyValueObservation?
    /// The Mac's running time at the last speed reading: by the clock, set back mid-download, no speed (or time left)
    /// was worked out again until it caught up, and set forward, one huge gap sank it to nearly nothing.
    private var lastTick = ProcessInfo.processInfo.systemUptime
    private var lastBytes: Int64 = 0
    private let latest = OSAllocatedUnfairLock(initialState: (done: Int64(0), all: Int64(0), queued: false))

    init(download: WKDownload, center: DownloadCenter) {
        self.download = download
        origin = download.webView
        store = download.webView?.configuration.websiteDataStore
        self.center = center
        source = download.originalRequest?.url
        // Only a web address's last part: a data: address's is its whole contents (megabytes of base64 as the name),
        // and a blob:'s a random identifier, until the file has its real name.
        let web = source.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        // Made safe as a saved name is: an address can carry a right-to-left mark ("invoice\u{202E}fdp.command"
        // read "invoicedmmoc.pdf" in the list until the file had its real name).
        name = web?.lastPathComponent.removingPercentEncoding.flatMap { $0.isEmpty || $0 == "/" ? nil : DownloadNames.safe($0) } ?? "Download"
        watch(download)
    }

    var fraction: Double? { total > 0 ? min(1, Double(received) / Double(total)) : nil }
    /// A file a page made itself (blob:, data:) can't be fetched again, so only web addresses restart.
    var canResume: Bool {
        guard state == .failed || state == .stopped, !changing, webView != nil else { return false }
        return resumeData != nil || ["http", "https"].contains(source?.scheme?.lowercased() ?? "")
    }

    /// Can be stopped and carried on with later.
    var canPause: Bool { ["http", "https"].contains(source?.scheme?.lowercased() ?? "") }
    var isPaused: Bool { state == .stopped && canPause && webView != nil }
    /// Stopped with what has arrived kept, to carry on from. A server that can't pick up where it left off keeps
    /// nothing: Carry On starts again from the beginning, so it isn't called paused at what had arrived.
    var keepsWhatArrived: Bool { changing || resumeData != nil }

    private func watch(_ download: WKDownload) {
        // Bytes arrive with every network chunk, thousands of times a second on a fast link: the
        // newest count is kept off the main thread, which picks it up ten times a second at most.
        let latest = latest
        watch = download.progress.observe(\.completedUnitCount) { [weak self] progress, _ in
            let done = progress.completedUnitCount, all = progress.totalUnitCount
            let first = latest.withLock { counts in
                counts.done = done; counts.all = all
                defer { counts.queued = true }
                return !counts.queued
            }
            guard first else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { self?.catchUp() } }
        }
    }

    /// The list and the toolbar take the newest count, and the speed is worked out from it.
    private func catchUp() {
        let counts = latest.withLock { counts in
            counts.queued = false
            return counts
        }
        guard state == .running else { return }
        // Marked as from the web as soon as it's on disk, not only once it's whole: a "report.pdf.command" still coming
        // in (or cut short, or left by a crash) opened from Finder without the Mac checking it.
        if !marked, let file, FileManager.default.fileExists(atPath: file.path) { marked = true; markAsDownloaded() }
        if received != counts.done { received = counts.done }
        if counts.all > 0, total != counts.all { total = counts.all }
        let now = ProcessInfo.processInfo.systemUptime, gap = now - lastTick
        if gap >= 0.5 {
            let speed = Double(received - lastBytes) / gap
            // Smoothed, so "time left" doesn't jump about.
            bytesPerSecond = bytesPerSecond == 0 ? speed : bytesPerSecond * 0.7 + speed * 0.3
            lastTick = now; lastBytes = received
        }
        center?.refresh()
    }

    func started(file: URL, expected: Int64) {
        self.file = file
        marked = false
        name = file.lastPathComponent
        if expected > 0 { total = expected }
    }

    /// The file has been marked as downloaded from the web since it last started.
    private var marked = false

    private func markAsDownloaded() {
        // A private window's address isn't given: the Mac keeps it in its record of downloads, long after the window.
        if let file, FileManager.default.fileExists(atPath: file.path) { Self.quarantine(file, from: store?.isPersistent == false ? nil : source) }
    }

    func finished() {
        state = .done
        markAsDownloaded()
        // The last count WebKit gave, and the file itself: the shown size was only sampled every 0.1 s, so a quick
        // download showed "Zero KB" and a bigger one its size a moment before it ended.
        let counts = latest.withLock { $0 }
        received = max(received, counts.done)
        if counts.all > 0 { total = counts.all }
        if let file, let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize { received = max(received, Int64(size)) }
        if total == 0 || received < total { total = max(received, total); received = total }
        watch = nil
        center?.didFinish(self)
    }

    /// WebKit writes the file from its own process, which may not mark it as downloaded: marked
    /// here if not, so the Mac checks an app or installer from the web before it first opens.
    private static func quarantine(_ file: URL, from source: URL?) {
        var url = file
        guard (try? url.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties == nil else { return }
        var properties: [String: Any] = [
            kLSQuarantineAgentNameKey as String: "Ufolio",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
        ]
        if let source, source.scheme == "http" || source.scheme == "https" {
            properties[kLSQuarantineDataURLKey as String] = source
        }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        do { try url.setResourceValues(values) }
        // The code only: the description names the file, and this may be a private window's.
        catch { NSLog("Ufolio: a download couldn't be marked as from the web (error %ld)", (error as NSError).code) }
    }

    func failed(_ error: any Error, resumeData: Data?) {
        watch = nil
        // What arrived stays in Downloads under its real name until it's cleared: marked too, as a whole file is.
        markAsDownloaded()
        // Kept if this comes with none: after a Stop, WebKit's "cancelled" can arrive after the
        // data the Stop saved, and wiped it (Resume then started again from nothing).
        if let resumeData { self.resumeData = resumeData }
        if state == .running { state = (error as NSError).code == NSURLErrorCancelled ? .stopped : .failed }
    }

    /// Resume pressed: the next save box is yours to answer, wherever the download came from.
    var resumedByYou = false

    /// Stopped before it began, to ask where to save it when you choose Resume.
    func waitingToAsk() {
        watch = nil
        state = .stopped
    }

    func cancel() {
        guard state == .running, let download else { return }
        state = .stopped
        changing = true
        // Let go of once it has stopped: kept, a private window's website data stayed in memory until Ufolio quit.
        let key = ObjectIdentifier(download)
        download.cancel { [weak self, weak center] data in
            // Nothing to carry on from: what the failure had saved stays (set to nil, Resume started again from nothing).
            Task { @MainActor in
                if let data { self?.resumeData = data }
                self?.changing = false
                center?.forget(key)
            }
        }
        center?.refresh()
    }

    /// Carries on from where it stopped when the server allows it, otherwise starts again.
    func resume() {
        guard canResume, let webView, let center else { return }
        resumedByYou = true
        changing = true
        let adopt: @MainActor (WKDownload) -> Void = { [weak self] download in
            self?.changing = false
            // Removed from the list meanwhile: it carried on out of sight, with no way to stop it.
            guard let self, center.items.contains(where: { $0 === self }) else { download.cancel { _ in }; return }
            self.download = download
            download.delegate = center
            center.reattach(download, to: self)
            // Speed worked out afresh: the old counts made it hugely negative after a restart from zero.
            self.bytesPerSecond = 0; self.lastBytes = self.received; self.lastTick = ProcessInfo.processInfo.systemUptime
            self.state = .running
            self.watch(download)
            center.refresh()
        }
        if let resumeData {
            self.resumeData = nil
            // Carried on into its own file, with no save box to answer: Resume's mark goes now (it stayed, and a later
            // save box for it came over whichever window was in front).
            webView.resumeDownload(fromResumeData: resumeData) { [weak self] download in self?.resumedByYou = false; adopt(download) }
        } else if let source, ["http", "https"].contains(source.scheme?.lowercased() ?? "") {
            // Starting again from nothing: the broken first copy goes (it was left beside the new "name 2"), and lets go
            // of its name, or the new copy, finding it still held by this download, was saved as "name 2" all the same.
            if let file, FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.trashItem(at: file, resultingItemURL: nil) }
            file = nil
            received = 0; total = 0; lastBytes = 0
            // The first try's last count goes too: a small file that finished before WebKit counted any of it showed the
            // first try's size.
            latest.withLock { $0.done = 0; $0.all = 0 }
            webView.startDownload(using: URLRequest(url: source)) { download in adopt(download) }
        }
    }

    func open() {
        guard state == .done, let file else { return }
        NSWorkspace.shared.open(file)
    }

    func reveal() {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}

extension DownloadCenter {
    /// A resumed or restarted download carries on as the same item in the list.
    fileprivate func forget(_ key: ObjectIdentifier) { byDownload[key] = nil }

    fileprivate func reattach(_ download: WKDownload, to item: DownloadItem) {
        byDownload[ObjectIdentifier(download)] = item
    }
}

// MARK: Toolbar button

/// The toolbar's downloads button: an arrow, and while files come in, a little saucer lowering the
/// file in its beam, a green line under it filling as they download. When they're done the saucer
/// lifts away, a tick dips as if dropping the file into the folder, and the arrow comes back. It only appears once
/// something has been downloaded. All Core Animation: smooth while the page loads.
@MainActor
final class DownloadsButton: NSButton {
    private let art = CALayer()
    private let beam = CALayer(), file = CALayer(), saucer = CALayer()
    private let track = CALayer(), bar = CALayer()
    private var showingSaucer = false
    private var progress: CGFloat = 0
    private var watches: Set<AnyCancellable> = []
    private var lastFinished = DownloadCenter.shared.finished
    private var still: Bool { Motion.contentStill }
    private static let tick = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Downloaded")
    /// How many have finished with the tick still up: the arrow is back when the last one's moment is over.
    private var ticks = 0
    private static let arrow = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: "Downloads")

    /// The window's website data: only its own downloads show here.
    private let data: WKWebsiteDataStore

    init(data: WKWebsiteDataStore) {
        self.data = data
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 28))
        image = Self.arrow
        symbolConfiguration = .init(pointSize: 13, weight: .medium)
        bezelStyle = .toolbar
        imagePosition = .imageOnly
        setAccessibilityLabel("Downloads")
        toolTip = "Downloads"
        wantsLayer = true
        art.opacity = 0
        for part in [beam, file, saucer] { part.contentsGravity = .resizeAspect; art.addSublayer(part) }
        for line in [track, bar] { line.cornerRadius = 1; art.addSublayer(line) }
        bar.anchorPoint = CGPoint(x: 0, y: 0.5)
        bar.backgroundColor = NSColor(red: 0.45, green: 0.86, blue: 0.36, alpha: 1).cgColor
        layer?.addSublayer(art)
        let center = DownloadCenter.shared
        center.$progress.combineLatest(center.$indeterminate)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in
                guard let self else { return }
                let own = DownloadCenter.shared.progress(in: self.data)
                self.show(own.progress, spinning: own.indeterminate)
            }
            .store(in: &watches)
        center.$finished.receive(on: DispatchQueue.main)
            .sink { [weak self] count in
                guard let self, count != self.lastFinished else { return }
                self.lastFinished = count
                if DownloadCenter.shared.lastFinished?.belongs(to: self.data) ?? false { self.drop() }
            }
            .store(in: &watches)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The saucer and its beam fill the button; the line runs along its foot.
        let size = DownloadSaucerArt.canvas
        let height = bounds.height - 5, width = height * size.width / size.height
        art.frame = NSRect(x: bounds.midX - width / 2, y: 4, width: width, height: height)
        for part in [beam, file, saucer] { part.frame = art.bounds }
        track.frame = NSRect(x: art.bounds.midX - 8, y: -2.5, width: 16, height: 2)
        bar.bounds = NSRect(x: 0, y: 0, width: 16 * progress, height: 2)
        bar.position = CGPoint(x: track.frame.minX, y: track.frame.midY)
        placeFile()
        CATransaction.commit()
        updateLook()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateLook()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateLook()
    }

    private func updateLook() {
        let scale = window?.backingScaleFactor ?? 2
        // Drawn the first time the saucer comes, not as every window opens: three pictures drawn through SwiftUI for each
        // new window's button, which shows its arrow until something downloads.
        if showingSaucer, saucer.contentsScale != scale || saucer.contents == nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (part, which) in [(beam, DownloadSaucerArt.Parts.beam), (file, .file), (saucer, .saucer)] {
                part.contentsScale = scale
                part.contents = DownloadSaucerArt.image(which, scale: scale)
            }
            CATransaction.commit()
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.backgroundColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
        }
    }

    /// The file's place in the beam (the layer's own coordinates run upward).
    private func placeFile() {
        let drop = progress * DownloadSaucerArt.fileTravel * art.bounds.height / DownloadSaucerArt.canvas.height
        file.position = CGPoint(x: art.bounds.midX, y: art.bounds.midY - drop)
    }

    private func show(_ fraction: Double?, spinning: Bool) {
        guard let fraction else { liftAway(); return }
        if !showingSaucer { arrive() }
        CATransaction.begin()
        // No easing with Reduce Motion: the bar and file slid for a third of a second on every update.
        if still { CATransaction.setDisableActions(true) } else { CATransaction.setAnimationDuration(0.3) }
        progress = spinning ? 0 : CGFloat(min(1, max(0.02, fraction)))
        track.opacity = spinning ? 0 : 1
        bar.opacity = spinning ? 0 : 1
        bar.bounds.size.width = 16 * progress
        placeFile()
        CATransaction.commit()
        // Size unknown: the file floats in the beam rather than coming down.
        if spinning, !still, file.animation(forKey: "float") == nil {
            let float = CABasicAnimation(keyPath: "transform.translation.y")
            float.fromValue = 0; float.toValue = -2.5
            float.duration = 0.9; float.autoreverses = true; float.repeatCount = .infinity
            float.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            file.add(float, forKey: "float")
        } else if !spinning {
            file.removeAnimation(forKey: "float")
        }
        setAccessibilityValue(spinning ? "Downloading" : "\(Int(fraction * 100)) percent")
    }

    /// The saucer settles in where the arrow was, then bobs gently while it works.
    private func arrive() {
        showingSaucer = true
        updateLook()   // its pictures, the first time
        image = nil
        art.removeAllAnimations()
        art.opacity = 1
        guard !still else { return }
        let drop = CASpringAnimation(keyPath: "transform.translation.y")
        drop.fromValue = 8; drop.toValue = 0; drop.isAdditive = true
        drop.stiffness = 260; drop.damping = 20
        drop.duration = drop.settlingDuration
        art.add(drop, forKey: "arrive")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.2
        art.add(fade, forKey: "fadeIn")
        let bob = CABasicAnimation(keyPath: "transform.translation.y")
        bob.fromValue = 0; bob.toValue = 1.5; bob.isAdditive = true
        bob.duration = 1.2; bob.autoreverses = true; bob.repeatCount = .infinity
        bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        saucer.add(bob, forKey: "bob")
    }

    /// All done: the saucer lifts up and away, and the arrow comes back.
    private func liftAway() {
        setAccessibilityValue(nil)
        guard showingSaucer else { return }
        showingSaucer = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.showingSaucer else { return }
                self.art.removeAllAnimations()
                self.saucer.removeAllAnimations()
                self.file.removeAllAnimations()
                self.progress = 0
                self.needsLayout = true
            }
        }
        art.opacity = 0
        if !still {
            let lift = CABasicAnimation(keyPath: "transform.translation.y")
            lift.fromValue = 0; lift.toValue = 10; lift.isAdditive = true
            lift.duration = 0.35; lift.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.9, 0.5)
            lift.fillMode = .forwards; lift.isRemovedOnCompletion = false
            art.add(lift, forKey: "lift")
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0; fade.duration = 0.3
            art.add(fade, forKey: "fadeOut")
        }
        CATransaction.commit()
        showSymbol()
    }

    /// The tick for a moment after a download, else the arrow (neither while the saucer is there).
    private func showSymbol() {
        let wanted = ticks > 0 ? Self.tick : Self.arrow
        guard !showingSaucer, image !== wanted else { return }
        if !still, let layer {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            layer.add(fade, forKey: "changeOver")
        }
        image = wanted
    }

    /// A file has arrived: a tick for a moment, dipping as if it dropped the file into the folder.
    private func drop() {
        ticks += 1
        showSymbol()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self else { return }
            self.ticks -= 1
            self.showSymbol()
        }
        guard !still, let layer else { return }
        let dip = CAKeyframeAnimation(keyPath: "sublayerTransform.translation.y")
        dip.values = [0, -3, 1, 0]
        dip.keyTimes = [0, 0.4, 0.75, 1]
        dip.duration = 0.45
        dip.timingFunctions = [.init(name: .easeIn), .init(name: .easeOut), .init(name: .easeInEaseOut)]
        layer.add(dip, forKey: "drop")
    }
}

// MARK: List

/// The downloads slide-out, down the page's right as Force Field's is: what's coming in, with its progress and a Pause,
/// then what has arrived, by day. A finished file opens with a double-click and can be dragged onto the page.
struct DownloadsPanel: View {
    /// The window's website data: only its own downloads are listed.
    let data: WKWebsiteDataStore
    @ObservedObject var center = DownloadCenter.shared

    var body: some View {
        let shown = center.items.filter { $0.belongs(to: data) }
        let coming = shown.filter { $0.state == .running }, paused = shown.filter(\.isPaused)
        let rest = shown.filter { $0.state != .running && !$0.isPaused }
        let today = rest.filter { Calendar.current.isDateInToday($0.began) }, earlier = rest.filter { !Calendar.current.isDateInToday($0.began) }
        VStack(alignment: .leading, spacing: 12) {
            header(coming, paused: paused.count, rest: rest)
            // A paused one keeps its card and its place, to carry on from.
            ForEach(shown.filter { $0.state == .running || $0.isPaused }) { ComingCard(item: $0) }
            if !today.isEmpty { section("Today", today, clears: true) }
            if !earlier.isEmpty { section("Earlier", earlier, clears: today.isEmpty) }
            Spacer(minLength: 0)
            if rest.contains(where: { $0.state == .done }) {
                Text("Drag a file onto the page to attach it.").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
        .padding(14)
        .frame(width: SlideOut.width)
    }

    /// The title and how it's going, with Ufolio's saucer in the corner lowering the file as it comes.
    private func header(_ coming: [DownloadItem], paused: Int, rest: [DownloadItem]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Downloads").font(.system(size: 22, weight: .bold)).tracking(-0.4).accessibilityAddTraits(.isHeader)
            Text(summary(coming, paused: paused, rest: rest)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .padding(.trailing, 112)
        .background(alignment: .topTrailing) {
            // The halo apart from the saucer: its blur was drawn again at every step of a download.
            DownloadsHalo().equatable()
        }
        .overlay(alignment: .topTrailing) {
            let progress = coming.isEmpty ? 0 : CGFloat(center.progress(in: data).progress ?? 0)
            DownloadSaucerArt(progress: progress)
                // It's Animatable so the file glides: without an animation it stepped down, and snapped back at the end.
                .animation(Motion.reduced ? nil : .smooth(duration: 0.3), value: progress)
                .frame(width: 94, height: 80)
                .opacity(coming.isEmpty ? 0.75 : 1)
                .offset(x: -4, y: 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func summary(_ coming: [DownloadItem], paused: Int, rest: [DownloadItem]) -> String {
        guard !coming.isEmpty else {
            if rest.isEmpty, paused == 0 { return "Files you download show here." }
            let unfinished = rest.filter { $0.state != .done }.count
            let said = [paused > 0 ? "\(paused) paused" : nil, unfinished > 0 ? "\(unfinished) didn’t finish" : nil].compactMap { $0 }
            return said.isEmpty ? "All done" : said.joined(separator: ", ")
        }
        let count = "\(coming.count) on \(coming.count == 1 ? "its" : "their") way" + (paused > 0 ? ", \(paused) paused" : "")
        // All together, and only when every one of them says how big it is.
        let speed = coming.reduce(0) { $0 + $1.bytesPerSecond }
        guard speed > 0, coming.allSatisfy({ $0.total > 0 }) else { return count }
        let left = coming.reduce(0.0) { $0 + max(0, Double($1.total) - Double($1.received)) }   // decimals: see progress(of:)
        return count + ", " + DownloadRow.timeLeft(left / speed)
    }

    private func section(_ title: String, _ items: [DownloadItem], clears: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if clears {
                    // Clears the whole list, Earlier too: so it says so.
                    Button("Clear List") { withAnimation(Motion.contentSmooth) { center.clear(in: data, keepingPaused: true) } }
                        .buttonStyle(.link).font(.callout)
                        .help("Takes everything that isn’t paused off the list. Finished files stay where they are; what arrived of unfinished ones goes to the Bin.")
                }
            }
            .padding(.horizontal, 4)
            LazyVStack(spacing: 2) { ForEach(items) { DownloadRow(item: $0) } }
                .padding(.horizontal, -4)
        }
    }
}

private struct DownloadsHalo: View, Equatable {
    var body: some View { CornerStamp(fadesBefore: SlideOut.rightStampEdges) { Color.clear.frame(width: 1, height: 1) } }
}

/// A file on its way: its name, how far it has got, and Pause.
private struct ComingCard: View {
    @ObservedObject var item: DownloadItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .help(item.name)
            // A download that never says how big it is has no "how far": the moving bar, rather than one stuck at nothing.
            if let fraction = item.fraction { ProgressView(value: fraction) } else if item.state == .running { ProgressView().progressViewStyle(.linear) }
            HStack {
                Text(DownloadRow.detail(of: item)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                Spacer(minLength: 8)
                let action = item.state != .running ? (item.keepsWhatArrived ? "Carry On" : "Start Again") : item.canPause ? "Pause" : "Stop"
                Button(action) { if item.state == .running { item.cancel() } else { item.resume() } }
                    .buttonStyle(UfolioButtonStyle()).fixedSize()
                    .disabled(item.state != .running && !item.canResume)   // a moment, while what has arrived is put by
                    .accessibilityLabel("\(action) \(item.name)")
            }
        }
        .tint(.blue)
        .padding(12)
        .guardCard()
        .contextMenu { Button("Stop and Remove from List") { DownloadCenter.shared.remove(item) } }
    }
}

private struct DownloadRow: View {
    @ObservedObject var item: DownloadItem
    @State private var hovering = false
    /// Worked out when the row appears and when the download's state or file changes, not on every redraw: a
    /// running download redraws the list ten times a second, and each redraw asked Finder for every row's icon and
    /// checked every finished file was still there.
    @State private var icon: NSImage?
    @State private var fileGone = false
    private static let genericIcon = NSWorkspace.shared.icon(for: .data)

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon ?? Self.genericIcon).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.system(size: 11)).foregroundStyle(item.state == .failed ? .red : .secondary)
                    .lineLimit(1).monospacedDigit()
            }
            Spacer(minLength: 4)
            actions
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous).fill(.primary.opacity(hovering ? 0.06 : 0)).animation(Motion.contentHover, value: hovering))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onAppear(perform: refresh)   // each time the panel opens, so a file moved since is noticed
        .onChange(of: item.state) { refresh() }
        .onChange(of: item.file) { refresh() }
        .onTapGesture(count: 2) { item.open() }
        .modifier(DragsFile(file: item.state == .done && !fileGone ? item.file : nil))
        .contextMenu {
            if item.state == .done, !fileGone { Button("Open") { item.open() } }
            if item.file != nil, !fileGone { Button("Show in Finder") { item.reveal() } }
            // A web address only: a data: download's address is its whole file (megabytes of text on the clipboard), and
            // a blob:'s leads nowhere once its page has gone.
            if let source = item.source, ["http", "https"].contains(source.scheme?.lowercased() ?? "") {
                Button("Copy Address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source.absoluteString, forType: .string)
                }
            }
            Divider()
            Button("Remove from List") { withAnimation(Motion.contentSmooth) { DownloadCenter.shared.remove(item) } }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name), \(detail)")
        // Only once there's a file to open: it was offered (and did nothing) on one still coming, failed or moved.
        .accessibilityActions { if item.state == .done, !fileGone { Button("Open") { item.open() } } }
    }

    @ViewBuilder private var actions: some View {
        switch item.state {
        case .running: EmptyView()   // it has a card of its own
        case .failed, .stopped:
            if item.canResume { RowButton(symbol: "arrow.clockwise.circle.fill", label: "Carry On") { item.resume() } }
        case .done:
            if !fileGone { RowButton(symbol: "magnifyingglass.circle.fill", label: "Show in Finder") { item.reveal() } }
        }
    }

    /// A finished download that has since been moved or put in the Bin says so, rather than offering to show a file
    /// that isn't there (Show in Finder did nothing). The icon is the file's own once it's there, else its type's.
    private func refresh() {
        let gone = item.state == .done && (item.file.map { !FileManager.default.fileExists(atPath: $0.path) } ?? true)
        fileGone = gone
        if item.state == .done, let file = item.file, !gone {
            icon = NSWorkspace.shared.icon(forFile: file.path)
        } else {
            let ext = (item.name as NSString).pathExtension
            icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        }
    }

    private var detail: String { fileGone ? "Moved or deleted" : Self.detail(of: item) }

    static func detail(of item: DownloadItem) -> String {
        let bytes = { (n: Int64) in ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
        switch item.state {
        // The size it came to (a site that never said how big it was showed "Zero KB").
        case .done: return bytes(item.total > 0 ? item.total : item.received)
        case .failed: return "Failed"
        case .stopped:
            let word = item.isPaused && item.keepsWhatArrived ? "Paused" : "Stopped"
            return item.received > 0 ? "\(word) at \(bytes(item.received))" : word
        case .running:
            guard item.total > 0 else { return item.received > 0 ? bytes(item.received) : "Starting…" }
            var text = "\(bytes(item.received)) of \(bytes(item.total))"
            if item.bytesPerSecond > 0 {
                let left = Double(item.total - item.received) / item.bytesPerSecond
                text += " · " + timeLeft(left)
            }
            return text
        }
    }

    /// One formatter, not one a row ten times a second (making one is slow); main thread only.
    private static let timeLeftFormatter: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.maximumUnitCount = 1
        return f
    }()

    static func timeLeft(_ seconds: Double) -> String {
        if seconds < 5 { return "almost done" }
        let f = timeLeftFormatter
        f.allowedUnits = seconds < 60 ? [.second] : seconds < 3600 ? [.minute] : [.hour, .minute]
        return (f.string(from: seconds.rounded()) ?? "") + " left"
    }
}

/// A finished file can be dragged out of the list: onto a page to attach it, or to Finder.
private struct DragsFile: ViewModifier {
    let file: URL?
    func body(content: Content) -> some View {
        if let file { content.onDrag { NSItemProvider(contentsOf: file) ?? NSItemProvider() } } else { content }
    }
}

private struct RowButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17))
                .foregroundStyle(.secondary.opacity(hovering ? 1 : 0.7))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pop)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

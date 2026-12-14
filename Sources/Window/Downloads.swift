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

    private var byDownload: [ObjectIdentifier: DownloadItem] = [:]

    func adopt(_ download: WKDownload) {
        download.delegate = self
        let item = DownloadItem(download: download, center: self)
        byDownload[ObjectIdentifier(download)] = item
        items.insert(item, at: 0)
        refresh()
    }

    func remove(_ item: DownloadItem) {
        item.cancel()
        items.removeAll { $0 === item }
        refresh()
    }

    /// Clears a window's finished, failed and stopped downloads from its list (the files stay).
    func clear(in data: WKWebsiteDataStore) {
        items.removeAll { $0.state != .running && $0.belongs(to: data) }
        refresh()
    }

    /// A private window closed: its list goes with it. One still downloading finishes and saves
    /// its file first, then goes too, so nothing keeps the window's private website data alive.
    func closing(private data: WKWebsiteDataStore) {
        for item in items where item.state == .running && item.belongs(to: data) { item.dropWhenDone = true }
        clear(in: data)
    }

    /// A download that has ended, if its private window has closed: out of the list.
    private func dropIfLeft(_ item: DownloadItem) {
        guard item.dropWhenDone else { return }
        items.removeAll { $0 === item }
    }

    /// Recomputed at most every tenth of a second by the items, never for every packet.
    func refresh() {
        let running = items.filter { $0.state == .running }
        if running.isEmpty { progress = nil; indeterminate = false; return }
        let known = running.filter { $0.total > 0 }
        indeterminate = known.count < running.count
        let total = known.reduce(Int64(0)) { $0 + $1.total }
        let received = known.reduce(Int64(0)) { $0 + min($1.received, $1.total) }
        progress = total > 0 ? Double(received) / Double(total) : 0
    }

    fileprivate func didFinish(_ item: DownloadItem) {
        dropIfLeft(item)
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
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads")
        let destination = DownloadNames.free(DownloadNames.safe(suggestedFilename), in: folder)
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
    private var watch: NSKeyValueObservation?
    private var lastTick = Date()
    private var lastBytes: Int64 = 0
    private let latest = OSAllocatedUnfairLock(initialState: (done: Int64(0), all: Int64(0), queued: false))

    init(download: WKDownload, center: DownloadCenter) {
        self.download = download
        origin = download.webView
        store = download.webView?.configuration.websiteDataStore
        self.center = center
        source = download.originalRequest?.url
        name = source?.lastPathComponent.removingPercentEncoding.flatMap { $0.isEmpty || $0 == "/" ? nil : $0 } ?? "Download"
        watch(download)
    }

    var fraction: Double? { total > 0 ? min(1, Double(received) / Double(total)) : nil }
    /// A file a page made itself (blob:, data:) can't be fetched again, so only web addresses restart.
    var canResume: Bool {
        guard state == .failed || state == .stopped, webView != nil else { return false }
        return resumeData != nil || ["http", "https"].contains(source?.scheme?.lowercased() ?? "")
    }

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
        if received != counts.done { received = counts.done }
        if counts.all > 0, total != counts.all { total = counts.all }
        let now = Date(), gap = now.timeIntervalSince(lastTick)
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
        name = file.lastPathComponent
        if expected > 0 { total = expected }
    }

    func finished() {
        state = .done
        if let file { Self.quarantine(file, from: source) }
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
        catch { NSLog("Ufolio: a download couldn't be marked as from the web: \(error.localizedDescription)") }
    }

    func failed(_ error: any Error, resumeData: Data?) {
        watch = nil
        self.resumeData = resumeData
        if state == .running { state = (error as NSError).code == NSURLErrorCancelled ? .stopped : .failed }
    }

    func cancel() {
        guard state == .running, let download else { return }
        state = .stopped
        download.cancel { [weak self] data in
            Task { @MainActor in self?.resumeData = data }
        }
        center?.refresh()
    }

    /// Carries on from where it stopped when the server allows it, otherwise starts again.
    func resume() {
        guard canResume, let webView, let center else { return }
        let adopt: @MainActor (WKDownload) -> Void = { [weak self] download in
            guard let self else { return }
            self.download = download
            download.delegate = center
            center.reattach(download, to: self)
            self.state = .running
            self.watch(download)
            center.refresh()
        }
        if let resumeData {
            self.resumeData = nil
            webView.resumeDownload(fromResumeData: resumeData) { download in adopt(download) }
        } else if let source, ["http", "https"].contains(source.scheme?.lowercased() ?? "") {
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
    fileprivate func reattach(_ download: WKDownload, to item: DownloadItem) {
        byDownload[ObjectIdentifier(download)] = item
    }
}

// MARK: Toolbar button

/// The toolbar's downloads button: an arrow in a circle, with a blue ring that fills round it as
/// files download (spinning while a size is unknown), and a little drop of the arrow when one is done.
/// It only appears once something has been downloaded.
@MainActor
final class DownloadsButton: NSButton {
    private let track = CAShapeLayer()
    private let ring = CAShapeLayer()
    private var watches: Set<AnyCancellable> = []
    private var lastFinished = DownloadCenter.shared.finished
    private var still: Bool { Motion.reduced }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 28))
        image = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: "Downloads")
        symbolConfiguration = .init(pointSize: 13, weight: .medium)
        bezelStyle = .toolbar
        imagePosition = .imageOnly
        setAccessibilityLabel("Downloads")
        toolTip = "Downloads"
        wantsLayer = true
        for shape in [track, ring] {
            shape.fillColor = nil
            shape.lineWidth = 2
            shape.lineCap = .round
            shape.opacity = 0
            layer?.addSublayer(shape)
        }
        ring.strokeEnd = 0
        let center = DownloadCenter.shared
        center.$progress.combineLatest(center.$indeterminate)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] progress, spinning in self?.show(progress, spinning: spinning) }
            .store(in: &watches)
        center.$finished.receive(on: DispatchQueue.main)
            .sink { [weak self] count in
                guard let self, count != self.lastFinished else { return }
                self.lastFinished = count
                self.drop()
            }
            .store(in: &watches)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height) - 4
        let rect = NSRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side).insetBy(dx: 1, dy: 1)
        // Starting at twelve o'clock and going clockwise, as a clock's hand.
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,
                    startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for shape in [track, ring] { shape.frame = bounds; shape.path = path }
        updateColours()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColours()
    }

    private func updateColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.strokeColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
            ring.strokeColor = NSColor.systemBlue.cgColor
        }
    }

    private func show(_ progress: Double?, spinning: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        if let progress {
            track.opacity = 1; ring.opacity = 1
            if spinning {
                ring.strokeStart = 0; ring.strokeEnd = 0.25
                if ring.animation(forKey: "spin") == nil, !still {
                    let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                    spin.fromValue = 0; spin.toValue = -2 * Double.pi
                    spin.duration = 1; spin.repeatCount = .infinity
                    ring.setAffineTransform(.identity)
                    ring.add(spin, forKey: "spin")
                }
            } else {
                ring.removeAnimation(forKey: "spin")
                ring.strokeStart = 0
                ring.strokeEnd = max(0.02, progress)   // a dot of blue from the first byte
            }
            setAccessibilityValue(spinning ? "Downloading" : "\(Int(progress * 100)) percent")
        } else {
            // Full as it fades away, then back to empty out of sight, so the next download
            // fills from nothing rather than sweeping back from full.
            ring.strokeEnd = 1
            track.opacity = 0; ring.opacity = 0
            ring.removeAnimation(forKey: "spin")
            setAccessibilityValue(nil)
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, DownloadCenter.shared.progress == nil else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.ring.strokeEnd = 0
                CATransaction.commit()
            }
        }
        CATransaction.commit()
    }

    /// The arrow dips, as if dropping the file into the folder.
    private func drop() {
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

/// The downloads pop-up: each file with its progress, speed and time left; double-click opens one.
struct DownloadsList: View {
    /// The window's website data: only its own downloads are listed.
    let data: WKWebsiteDataStore
    @ObservedObject var center = DownloadCenter.shared
    private var shown: [DownloadItem] { center.items.filter { $0.belongs(to: data) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Downloads").font(.headline)
                Spacer()
                if shown.contains(where: { $0.state != .running }) {
                    Button("Clear") { withAnimation(Motion.smooth) { center.clear(in: data) } }
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)

            if shown.isEmpty {
                Text("No downloads")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 64)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(shown) { DownloadRow(item: $0) }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 8)
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: shown.count < 6)
            }
        }
        .frame(width: 340)
    }
}

private struct DownloadRow: View {
    @ObservedObject var item: DownloadItem
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon).resizable().frame(width: 32, height: 32)
                .opacity(item.state == .running ? 0.6 : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if item.state == .running {
                    ProgressView(value: item.fraction ?? 0)
                        .progressViewStyle(.linear)
                        .tint(.blue)
                        .controlSize(.small)
                }
                Text(detail).font(.system(size: 11)).foregroundStyle(item.state == .failed ? .red : .secondary)
                    .lineLimit(1).monospacedDigit()
            }
            Spacer(minLength: 4)
            actions
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(hovering ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { item.open() }
        .contextMenu {
            if item.state == .done { Button("Open") { item.open() } }
            if item.file != nil { Button("Show in Finder") { item.reveal() } }
            if let source = item.source {
                Button("Copy Address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source.absoluteString, forType: .string)
                }
            }
            Divider()
            Button("Remove from List") { withAnimation(Motion.smooth) { DownloadCenter.shared.remove(item) } }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name), \(detail)")
        .accessibilityAction(named: "Open") { item.open() }
    }

    @ViewBuilder private var actions: some View {
        switch item.state {
        case .running:
            RowButton(symbol: "xmark.circle.fill", label: "Stop") { item.cancel() }
        case .failed, .stopped:
            if item.canResume { RowButton(symbol: "arrow.clockwise.circle.fill", label: "Resume") { item.resume() } }
        case .done:
            RowButton(symbol: "magnifyingglass.circle.fill", label: "Show in Finder") { item.reveal() }
        }
    }

    private var icon: NSImage {
        if item.state == .done, let file = item.file, FileManager.default.fileExists(atPath: file.path) {
            return NSWorkspace.shared.icon(forFile: file.path)
        }
        let ext = (item.name as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }

    private var detail: String {
        let bytes = { (n: Int64) in ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
        switch item.state {
        case .done: return bytes(item.total)
        case .failed: return "Failed"
        case .stopped: return item.received > 0 ? "Stopped at \(bytes(item.received))" : "Stopped"
        case .running:
            guard item.total > 0 else { return item.received > 0 ? bytes(item.received) : "Starting…" }
            var text = "\(bytes(item.received)) of \(bytes(item.total))"
            if item.bytesPerSecond > 0 {
                let left = Double(item.total - item.received) / item.bytesPerSecond
                text += " · " + Self.timeLeft(left)
            }
            return text
        }
    }

    static func timeLeft(_ seconds: Double) -> String {
        if seconds < 5 { return "almost done" }
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.maximumUnitCount = 1
        f.allowedUnits = seconds < 60 ? [.second] : seconds < 3600 ? [.minute] : [.hour, .minute]
        return (f.string(from: seconds.rounded()) ?? "") + " left"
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

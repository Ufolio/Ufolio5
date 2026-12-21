import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

/// A picture of each tab as you last saw it, shown in its place while a sleeping tab wakes: the card shows the page
/// at once and the live page fades in over it once it has drawn, instead of a blank card for as long as it loads
/// (Project Butter). Kept in memory only, as JPEG (a few hundred KB each), for the last few tabs you left; gone when
/// the tab closes or the window does. Pictures are made and read off the main thread.
@MainActor
final class TabStandIns {
    private var pictures: [TabID: Data] = [:]
    /// Most recent first.
    private var order: [TabID] = []
    private static let limit = 24
    private static let work = DispatchQueue(label: "Ufolio.TabStandIns", qos: .utility)

    /// The tab you're leaving: a picture of it as it is now. Nothing for a page still loading or not drawn yet (the
    /// picture would be a blank or half-drawn page), nor in Glide, which saves the work.
    func capture(_ id: TabID, from webView: WKWebView) {
        guard webView.window != nil, !webView.isHidden, webView.bounds.width > 50, webView.bounds.height > 50,
              !webView.isLoading, webView.url != nil, PerformanceMode.current != .glide else { return }
        let shot = WKSnapshotConfiguration()
        shot.afterScreenUpdates = false   // what's on screen now; nothing waits for another frame
        webView.takeSnapshot(with: shot) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self, let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                let picture = SendableImage(cg)
                Self.work.async {
                    guard let data = Self.jpeg(picture.image) else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.keep(data, for: id) } }
                }
            }
        }
    }

    /// Whether there's a picture for this tab.
    func has(_ id: TabID) -> Bool { pictures[id] != nil }

    /// The pointer resting on a sleeping tab: its picture is decoded now, so it's there the moment the tab is chosen.
    func prepare(_ id: TabID) {
        guard prepared?.id != id, pictures[id] != nil else { return }
        picture(for: id) { [weak self] image in
            if let image, self?.pictures[id] != nil { self?.prepared = (id, image) }
        }
    }
    private var prepared: (id: TabID, image: NSImage)?

    /// The tab's picture, decoded off the main thread, then `done` on the main thread (nil: none). At once if it was
    /// prepared.
    func picture(for id: TabID, then done: @escaping @MainActor (NSImage?) -> Void) {
        if let prepared, prepared.id == id { done(prepared.image); return }
        guard let data = pictures[id] else { done(nil); return }
        Self.work.async {
            let image = Self.decoded(data)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(image?.image) } }
        }
    }

    func forget(_ id: TabID) {
        if prepared?.id == id { prepared = nil }
        pictures[id] = nil
        order.removeAll { $0 == id }
    }

    /// The Mac is short of memory: every picture goes.
    func forgetAll() {
        prepared = nil
        pictures = [:]
        order = []
    }

    private func keep(_ data: Data, for id: TabID) {
        if prepared?.id == id { prepared = nil }   // an older picture
        pictures[id] = data
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        while order.count > Self.limit, let last = order.popLast() { pictures[last] = nil }
    }

    nonisolated private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Decoded now, here, so drawing it on the main thread costs nothing.
    nonisolated private static func decoded(_ data: Data) -> SendableNSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return SendableNSImage(NSImage(cgImage: cg, size: .zero))
    }
}

/// Carried between threads: an image is never changed after it's made.
private struct SendableImage: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

private struct SendableNSImage: @unchecked Sendable {
    let image: NSImage
    init(_ image: NSImage) { self.image = image }
}

/// The picture over a waking tab's page: it takes no clicks or scrolls (they go to the page beneath), and isn't
/// there for VoiceOver.
final class StandInView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}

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
    /// Each picture with the address of the page it shows: a tab that has gone elsewhere since shows no picture.
    private var pictures: [TabID: (data: Data, url: URL, size: CGSize)] = [:]
    /// Pictures being made: one at a time per tab (holding ⌃Tab queued dozens).
    private var making: Set<TabID> = []
    /// Most recent first.
    private var order: [TabID] = []
    private static let limit = 24
    /// Whether a tab is still open: a picture that finishes after its tab closed isn't kept.
    var isOpen: (TabID) -> Bool = { _ in false }
    private static let work = DispatchQueue(label: "Ufolio.TabStandIns", qos: .utility)
    /// Reading one back, for a tab you've chosen: not queued behind pictures being made (it arrived after the page).
    private static let reading = DispatchQueue(label: "Ufolio.TabStandIns.read", qos: .userInitiated, attributes: .concurrent)

    /// The tab you're leaving: a picture of it as it is now. Nothing for a page still loading or not drawn yet (the
    /// picture would be a blank or half-drawn page), nor in Glide, which saves the work.
    func capture(_ id: TabID, from webView: WKWebView) {
        guard let url = webView.url, webView.window != nil, !webView.isHidden, webView.bounds.width > 50, webView.bounds.height > 50,
              !webView.isLoading, PerformanceMode.current != .glide else {
            forget(id)   // an older picture would show a page the tab has since left
            return
        }
        guard making.insert(id).inserted else { return }
        let shot = WKSnapshotConfiguration()
        shot.afterScreenUpdates = false   // what's on screen now; nothing waits for another frame
        webView.takeSnapshot(with: shot) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // None taken: the older picture would show the page as it was before.
                guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { self.making.remove(id); self.forget(id); return }
                let picture = SendableImage(cg)
                let size = webView.bounds.size
                Self.work.async {
                    let data = Self.jpeg(picture.image)
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self.making.remove(id)
                            if let data { self.keep(data, url: url, size: size, for: id) }
                        }
                    }
                }
            }
        }
    }

    /// Whether there's a picture of this tab showing `url` (the page it's about to load).
    func has(_ id: TabID, showing url: URL?) -> Bool {
        guard let kept = pictures[id], let url else { return false }
        return kept.url.absoluteString.prefix(while: { $0 != "#" }) == url.absoluteString.prefix(while: { $0 != "#" })
    }

    /// The pointer resting on a sleeping tab: its picture is decoded now, so it's there the moment the tab is chosen.
    func prepare(_ id: TabID) {
        guard prepared?.id != id, pictures[id] != nil else { return }
        preparing = id
        picture(for: id) { [weak self] image in
            // Only the latest asked for: an older decode arriving later doesn't push it out.
            guard let self, let image, self.preparing == id, self.pictures[id] != nil else { return }
            self.prepared = (id, image)
            // Not chosen in a while: let go (a full-size picture was held for good after resting on a tab once).
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                MainActor.assumeIsolated { if let self, self.prepared?.image === image { self.prepared = nil } }
            }
        }
    }
    private var prepared: (id: TabID, image: NSImage)?
    private var preparing: TabID?

    /// The tab's picture, decoded off the main thread, then `done` on the main thread (nil: none). At once if it was
    /// prepared.
    func picture(for id: TabID, then done: @escaping @MainActor (NSImage?) -> Void) {
        if let prepared, prepared.id == id {
            self.prepared = nil   // used: a decoded full-size picture isn't held any longer than that
            done(prepared.image)
            return
        }
        guard let kept = pictures[id] else { done(nil); return }
        let data = kept.data, size = kept.size
        Self.reading.async {
            let image = Self.decoded(data, size: size)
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

    private func keep(_ data: Data, url: URL, size: CGSize, for id: TabID) {
        guard isOpen(id) else { return }   // closed while its picture was being made: nothing kept for it
        if prepared?.id == id { prepared = nil }   // an older picture
        pictures[id] = (data, url, size)
        order.removeAll { $0 == id }
        order.insert(id, at: 0)
        while order.count > Self.limit, let last = order.popLast() {
            pictures[last] = nil
            if prepared?.id == last { prepared = nil }
        }
    }

    nonisolated private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Decoded now, here, so drawing it on the main thread costs nothing.
    /// `size`: the page's in points, as it was taken.
    nonisolated private static func decoded(_ data: Data, size: CGSize) -> SendableNSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return SendableNSImage(NSImage(cgImage: cg, size: size))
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

/// The picture over a waking tab's page. A click or scroll on it goes nowhere it can't be seen: the picture goes at
/// once, showing the live page as it is, and the next click is the page's (a click passed through landed on whatever
/// the page, still drawing or at its top, had there). Not there for VoiceOver.
final class StandInView: NSImageView {
    var onTouch: () -> Void = {}
    /// Fading away: the page beneath has drawn and takes clicks again.
    var isLeaving = false
    override func hitTest(_ point: NSPoint) -> NSView? { !isLeaving && frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) { onTouch() }
    override func rightMouseDown(with event: NSEvent) { onTouch() }
    override func otherMouseDown(with event: NSEvent) { onTouch() }
    override func scrollWheel(with event: NSEvent) { onTouch() }
    override func isAccessibilityElement() -> Bool { false }
}

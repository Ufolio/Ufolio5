import AppKit
import Combine
import Network
import SwiftUI
import WebKit

// MARK: What the bar can say

/// A notice at the top of the start page: an update that's ready, or a page Head Start has
/// loaded ahead. One at a time, an update first.
struct StartNotice: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Downloading (0...1), then ready to install.
        case update(version: String, progress: Double)
        /// A page loaded ahead and ready to open.
        case headStart(URL)
        /// Force Field passed 1,000 (10,000…) ads and trackers blocked.
        case milestone(Int)
    }
    let id: String
    var kind: Kind
    var title: String
    var detail: String
    var action: String?

    var isReady: Bool {
        if case .update(_, let progress) = kind { return progress >= 1 }
        return true
    }
}

/// Notices for every window's start page that aren't about one window: today, a software update.
/// The updater sets `update` as it downloads and once it's ready, and `install` to restart into it.
@MainActor
final class NoticeBoard: ObservableObject {
    static let shared = NoticeBoard()

    struct Update: Equatable {
        var version: String
        var progress: Double   // 1 = downloaded, checked and ready
    }

    @Published var update: Update?
    /// Restarts into the new version (set by the updater).
    var install: () -> Void = { NSSound.beep() }
    /// Dismissed until the next launch (it comes back then, as macOS's own update notices do).
    @Published private(set) var updateDismissed = false

    func dismissUpdate() { updateDismissed = true }

    /// Testing only (UFOLIO_NOTICE_TEST=update): a pretend update downloads, then is ready.
    func showSampleIfAsked() {
        guard ProcessInfo.processInfo.environment["UFOLIO_NOTICE_TEST"] == "update", update == nil else { return }
        update = Update(version: "5.1", progress: 0)
        var step = 0
        Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { timer in
            MainActor.assumeIsolated {
                step += 1
                self.update?.progress = min(1, Double(step) / 50)
                if step >= 50 { timer.invalidate() }
            }
        }
    }
}

// MARK: Head Start's picks

/// The sites Head Start loads ahead on the start page, best first: your Favourites, ranked by how
/// much you visit them (recent visits count most), then other sites you visit a lot.
enum HeadStartPicks {
    struct Pick: Equatable {
        let url: URL
        let title: String
        /// You visit it a lot (rather than it simply being first in Favourites).
        let frequent: Bool
    }

    /// The sites CacheWarmer fetches when Ufolio opens (see HeadStartPlan).
    @MainActor static func warmList(space: ProfileSpace) -> [URL] {
        let frequent = space.history.entries.values
            .filter { $0.url.scheme?.lowercased() == "https" }
            .map { ($0.url, $0.score) }
        return HeadStartPlan.warmList(favourites: space.bookmarks.favourites.map(\.url), frequent: frequent)
    }

    @MainActor static func likely(limit: Int = 6, space given: ProfileSpace? = nil) -> [Pick] {
        let space = given ?? .personal
        var visits: [String: Double] = [:]
        for entry in space.history.entries.values where ["http", "https"].contains(entry.url.scheme ?? "") {
            visits[TileIcons.host(entry.url), default: 0] += entry.score
        }
        let marks = space.bookmarks.favourites
        var scored: [(Pick, Double)] = []
        var seen = Set<String>()
        for (i, mark) in marks.prefix(12).enumerated() {
            let host = TileIcons.host(mark.url)
            guard seen.insert(host).inserted else { continue }
            let used = visits[host] ?? 0
            // A favourite you never open still ranks by its place in the bar, behind ones you do.
            scored.append((Pick(url: mark.url, title: mark.title, frequent: used >= 3), used + 1.5 / Double(i + 1)))
        }
        let frequent = space.history.entries.values
            .filter { ["http", "https"].contains($0.url.scheme ?? "") }
            .sorted { $0.score > $1.score }
        for entry in frequent.prefix(20) {
            let host = TileIcons.host(entry.url)
            guard seen.insert(host).inserted, let used = visits[host], used >= 3 else { continue }
            scored.append((Pick(url: entry.url, title: entry.title.isEmpty ? host : entry.title, frequent: true), used * 0.8))
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Runs `work` on the main thread if the connection is fast and unmetered, and the Mac isn't
    /// in Low Power Mode: Head Start never spends your data or battery.
    static func onFastConnection(_ work: @escaping @MainActor () -> Void) {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            monitor.cancel()
            guard path.status == .satisfied, !path.isExpensive, !path.isConstrained else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated(work) }
        }
        monitor.start(queue: .global(qos: .utility))
    }
}

/// Loads pages out of sight, one at a time, only so their files land in the cache: each is let go
/// as soon as it has loaded (or after 8 seconds), so at most one extra page is ever in memory.
/// Muted, with no pop-ups, downloads or dialogs, and your blocking rules applied. Steps aside
/// while you open a page (the network is yours) and carries on once it has loaded.
@MainActor
final class CacheWarmer: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static let shared = CacheWarmer()
    /// When each site was last fetched ahead: not again within half an hour.
    private static var warmed: [String: Date] = [:]
    private var queue: [URL] = []
    private var view: WKWebView?
    private var timeout: DispatchWorkItem?
    private var paused = false
    private var resumeWork: DispatchWorkItem?

    /// Adds `urls` to the list (sites already listed, or fetched in the last half hour, are skipped).
    static func warm(_ urls: [URL]) {
        let w = shared
        for url in urls {
            let site = Domains.site(url.host ?? "")
            guard !site.isEmpty, Date().timeIntervalSince(warmed[site] ?? .distantPast) > 1800,
                  !w.queue.contains(where: { Domains.site($0.host ?? "") == site }) else { continue }
            w.queue.append(url)
        }
        if w.view == nil, !w.paused { w.next() }
    }

    /// When Ufolio opens: Favourites and most-visited sites (HeadStartPlan), shortly after the
    /// first window is up, on a fast unmetered connection only.
    static func warmAtLaunch() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard HeadStart.enabled else { return }
            HeadStartPicks.onFastConnection { warm(HeadStartPicks.warmList(space: .personal)) }
        }
    }

    /// You're opening a page: the one being fetched is let go, the rest wait (for resume(), or
    /// 15 seconds if your page never finishes).
    static func pause() {
        let w = shared
        guard !w.queue.isEmpty || w.view != nil else { return }   // nothing to wait
        if let current = w.view?.url { w.queue.insert(current, at: 0) }
        w.paused = true
        w.close()
        w.carryOn(after: 15)
    }

    /// Your page has loaded: carry on a moment later (unless you open another first).
    static func resume() {
        guard shared.paused else { return }
        shared.carryOn(after: 2)
    }

    private func carryOn(after delay: TimeInterval) {
        resumeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.paused = false
            if self.view == nil { self.next() }
        }
        resumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Shred Site Data: nothing more is fetched.
    static func stop() {
        shared.resumeWork?.cancel()
        shared.paused = false
        shared.finish()
    }

    private func next() {
        close()
        guard !paused else { return }   // the list waits for resume()
        guard HeadStart.enabled, !ProcessInfo.processInfo.isLowPowerModeEnabled, !queue.isEmpty else { queue.removeAll(); return }
        let url = queue.removeFirst()
        Self.warmed[Domains.site(url.host ?? "")] = Date()
        let webView = WebViewFactory.make()
        webView.frame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        WebKitExtras.setMuted(true, webView)
        webView.setAllMediaPlaybackSuspended(true)
        ContentBlocker.shared.update(webView.configuration.userContentController, forHost: url.host)
        webView.load(URLRequest(url: url))
        view = webView
        let work = DispatchWorkItem { [weak self] in self?.next() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    private func close() {
        timeout?.cancel()
        guard let view else { return }
        self.view = nil
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
        WebKitExtras.close(view)
    }

    private func finish() { queue.removeAll(); close() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A moment for the files it asks for once loaded, then the next.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.view === webView else { return }
            self.next()
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { next() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { next() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { next() }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let ok = ["http", "https", "about", "blob", "data"].contains(action.request.url?.scheme?.lowercased() ?? "")
        preferences.allowsContentJavaScript = Prefs.bool(Prefs.javaScript)
        decisionHandler(ok ? .allow : .cancel, preferences)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.isForMainFrame && !response.canShowMIMEType ? .cancel : .allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) { completionHandler() }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) { completionHandler(false) }
}

// MARK: The bar

/// The notice bar: a frosted, rounded bar across the top of the start page with an icon, a line
/// of news, and a button. It drops in on a spring, its words coming into focus, and a band of
/// light runs round its edge once; an update shows its download filling a ring round the icon,
/// which turns into a tick when it's ready.
struct StartNoticeBar: View {
    let notice: StartNotice
    var onAction: () -> Void
    var onDismiss: () -> Void

    @State private var arrived = false
    /// When the light's lap round the rim begins (nil: no lap running, nothing drawn or ticking).
    @State private var lapStart: Date?
    private static let lap: TimeInterval = 1.6
    @State private var hoveringClose = false
    @Environment(\.colorScheme) private var scheme
    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion) }

    var body: some View {
        HStack(spacing: 14) {
            NoticeIcon(notice: notice)
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .contentTransition(.opacity)
                Text(notice.detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            .blur(radius: arrived || still ? 0 : 6)
            Spacer(minLength: 12)
            if let action = notice.action, notice.isReady {
                Button(action: onAction) {
                    Text(action)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 32)
                }
                .buttonStyle(NoticeButtonStyle(prominent: { if case .update = notice.kind { true } else { false } }()))
                .transition(.scale(scale: 0.8).combined(with: .opacity))
                // No Return shortcut: Return on the start page mustn't restart Ufolio.
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(hoveringClose ? .primary : .secondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(hoveringClose ? 0.14 : 0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringClose = $0 }
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .padding(.vertical, 11)
        .background {
            // Frosted: the start page's own glass, lifted a shade and edged with a hairline.
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.regularMaterial)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.06 : 0.35), .clear], startPoint: .top, endPoint: .bottom)))
                .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.1), radius: 14, y: 6)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08), lineWidth: 0.5)
        }
        .overlay {
            // A band of light shooting round the edge, once, as it arrives (and again when an
            // update becomes ready). Drawn from the frame clock only while the lap runs.
            if let lapStart {
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSince(lapStart) / Self.lap
                    let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2   // ease in and out
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(AngularGradient(stops: [
                            .init(color: .clear, location: 0), .init(color: .clear, location: 0.62),
                            .init(color: tint.opacity(0.9), location: 0.8), .init(color: .white.opacity(0.9), location: 0.86),
                            .init(color: .clear, location: 1),
                        ], center: .center, angle: .degrees(eased * 360)), lineWidth: 1.5)
                        .opacity(t > 0 && t < 1 ? 1 : 0)
                }
                .allowsHitTesting(false)
            }
        }
        .scaleEffect(arrived || still ? 1 : 0.97, anchor: .top)
        .onAppear {
            guard !still else { arrived = true; return }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.78)) { arrived = true }
            runGlow()
        }
        .onChange(of: notice.isReady) { _, ready in if ready && !still { runGlow() } }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: notice.isReady)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(notice.title). \(notice.detail)")
    }

    /// The light running round the rim: Ufolio's colour.
    private var tint: Color { Color(nsColor: Brand.accent) }

    /// The light sets off once the bar has settled (it slides in over about half a second), so
    /// the whole lap is seen, on the start page and over a page alike.
    private func runGlow() {
        let start = Date().addingTimeInterval(0.45)
        lapStart = start
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45 + Self.lap + 0.1) {
            if lapStart == start { lapStart = nil }   // the clock stops with the lap
        }
    }
}

/// The bar's icon: Ufolio's own tile with the download ring for an update; the site's icon with a
/// little lightning badge for Head Start.
private struct NoticeIcon: View {
    let notice: StartNotice
    @State private var bounce = 0

    var body: some View {
        switch notice.kind {
        case .update(_, let progress):
            ZStack {
                HushLogoTile(size: 40)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(Color(nsColor: Brand.accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 50, height: 50)
                    .opacity(progress < 1 ? 1 : 0)
                    .animation(.linear(duration: 0.12), value: progress)
            }
            .frame(width: 50, height: 50)
            .overlay(alignment: .bottomTrailing) {
                if progress >= 1 {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.green)
                        .background(Circle().fill(.background).padding(1))
                        .transition(.scale(scale: 0.2).combined(with: .opacity))
                        .offset(x: 1, y: 1)
                }
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.55), value: progress >= 1)
        case .headStart(let url):
            Group {
                if let image = TileIcons.shared.icon(for: url) {
                    Image(nsImage: image).resizable().interpolation(.high).background(Color.white)
                } else {
                    Image(systemName: "globe").font(.system(size: 20)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .symbolEffect(.bounce, value: bounce)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(LinearGradient(colors: [Color(red: 0.35, green: 0.68, blue: 1), Color(red: 0.1, green: 0.42, blue: 0.95)],
                                                             startPoint: .top, endPoint: .bottom)))
                    .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                    .offset(x: 5, y: 5)
            }
            .frame(width: 50, height: 50)
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { bounce += 1 } }
        case .milestone:
            HushLogoTile(size: 40)
                .frame(width: 50, height: 50)
        }
    }
}

private struct NoticeButtonStyle: ButtonStyle {
    let prominent: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .background(
                Capsule().fill(prominent ? AnyShapeStyle(Color(nsColor: Brand.accent).gradient) : AnyShapeStyle(Color.primary.opacity(hovering ? 0.14 : 0.09)))
            )
            .overlay(Capsule().fill(Color.white.opacity(prominent && hovering ? 0.12 : 0)))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

// MARK: Over the page

/// A notice dropped in over the top of the page (Head Start's, once you've opened its page): the
/// same frosted bar as the start page's, gone by itself after a few seconds or with its ×. Its view
/// is only as big as the bar, so the page stays clickable all round it, and exists only while shown.
@MainActor
final class PageNotice {
    private weak var container: NSView?
    private var host: NSView?
    private var hide: DispatchWorkItem?
    private let model = Model()
    private var onAction: (() -> Void)?

    final class Model: ObservableObject { @Published var notice: StartNotice? }

    init(in container: NSView) { self.container = container }

    /// Shows `notice`; its button (if it has one) runs `onAction` and puts the notice away.
    func show(_ notice: StartNotice, onAction: (() -> Void)? = nil) {
        guard let container else { return }
        self.onAction = onAction
        if host == nil {
            let view = NSHostingView(rootView: PageNoticeView(model: model,
                                                              onAction: { [weak self] in self?.onAction?(); self?.dismiss() },
                                                              onDismiss: { [weak self] in self?.dismiss() }).brandTint())
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            let wide = view.widthAnchor.constraint(equalTo: container.widthAnchor, constant: -48)
            wide.priority = .defaultHigh
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 12),
                view.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                view.widthAnchor.constraint(lessThanOrEqualToConstant: 640), wide,
            ])
            host = view
        } else if let host {
            container.addSubview(host, positioned: .above, relativeTo: nil)   // above a page added since
        }
        model.notice = notice
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    func dismiss() {
        hide?.cancel()
        model.notice = nil
        // Gone once it has faded out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.model.notice == nil else { return }
            self.host?.removeFromSuperview()
            self.host = nil
        }
    }
}

private struct PageNoticeView: View {
    @ObservedObject var model: PageNotice.Model
    let onAction: () -> Void
    let onDismiss: () -> Void
    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Prefs.bool(Prefs.reduceMotion) }

    var body: some View {
        ZStack {
            if let notice = model.notice {
                StartNoticeBar(notice: notice, onAction: onAction, onDismiss: onDismiss)
                    .id(notice.id)
                    .transition(still ? .opacity : .asymmetric(
                        insertion: .move(edge: .top).combined(with: .opacity),
                        removal: .scale(scale: 0.97, anchor: .top).combined(with: .opacity)))
            }
        }
        .padding(.bottom, 24)   // room for its shadow
        .animation(still ? .easeInOut(duration: 0.2) : .spring(response: 0.55, dampingFraction: 0.82), value: model.notice?.id)
    }
}

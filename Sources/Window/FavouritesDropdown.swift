import AppKit
import Combine
import SwiftUI

/// Your Favourites and Frequently Visited under the address field as you click in, as Safari shows them (either alone
/// when the other is empty: with no Favourites it used to show nothing at all): the same tiles as the start page's,
/// on Liquid Glass (frosted glass before macOS 26). Pick one to go there (⌘-click: a new tab). It goes once you type,
/// press Escape or leave the field, and isn't shown over the start page, which has them already.
@MainActor
final class FavouritesDropdown {
    private let panel: NSPanel
    private let model: StartPageModel
    private weak var field: AddressField?
    private(set) var isShown = false
    private var closing = 0
    /// Asked for (the field is being edited): shown once there's something to show. Frequently Visited is worked
    /// out in the background, so with no Favourites the panel waits for it rather than not coming at all.
    private var wanted = false
    private var watch: AnyCancellable?
    /// History or Favourites changed while it was away: read again next time it's shown (it scored all of history
    /// on every click into the address field).
    private var stale = true
    private var changes: AnyCancellable?
    /// The sheet's heights as measured (see place()), by what was in it and its width.
    private var heights: [String: CGFloat] = [:]
    /// The field it's lined up under, watched for moving (the sidebar shown or hidden) as well as the window resizing.
    /// Let go with the dropdown: a closed window's watcher stayed with the notification centre for the rest of the session.
    nonisolated(unsafe) private var anchorWatch: NSObjectProtocol?
    deinit { if let anchorWatch { NotificationCenter.default.removeObserver(anchorWatch) } }
    private weak var watchedAnchor: NSView?
    /// What it lines up under: the field's capsule (taller than the field itself, whose edge it overlapped).
    var anchor: () -> NSView? = { nil }
    /// The pointer rests on a tile (nil: it left), for Head Start to load it ahead.
    var onRest: (URL?) -> Void {
        get { model.onRest }
        set { model.onRest = newValue }
    }

    /// `privately`: a Private window's, which shows your Favourites but not the sites you visit most.
    init(field: AddressField, space: ProfileSpace, privately: Bool = false, open: @escaping (URL, _ newTab: Bool) -> Void) {
        self.field = field
        model = StartPageModel(space: space, carriesOn: false, suggests: !privately)
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false   // the glass draws its own
        panel.isReleasedWhenClosed = false
        let host = FirstClickHostingView(rootView: FavouritesDropdownView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        model.onOpen = { [weak self] url, newTab in
            self?.hide()
            open(url, newTab)
        }
        watch = model.$favourites.combineLatest(model.$frequent)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { if self?.wanted == true { self?.place() } } }
        changes = space.history.entriesChanged.merge(with: space.bookmarks.itemsChanged)
            .sink { [weak self] _ in MainActor.assumeIsolated { if self?.isShown != true { self?.stale = true } } }
    }

    /// Under the field, about as wide as the window's middle (Safari's is), and as tall as the tiles need.
    func show() {
        guard let field, let window = field.window, window.isKeyWindow else { return }
        wanted = true
        // While it's up, the model follows changes itself.
        model.isShown = true
        if stale || !model.space.history.isLoaded { stale = false; model.reload() }
        place()
    }

    /// Sized and placed for what it holds now; put away if that's nothing.
    private func place() {
        guard wanted, let field, let window = field.window, window.isKeyWindow else { return }
        guard !model.favourites.isEmpty || !model.frequent.isEmpty else { fadeAway(); return }
        guard let host = panel.contentView as? FirstClickHostingView<FavouritesDropdownView> else { return }
        let shape = anchor().flatMap { $0.window === window ? $0 : nil } ?? field
        let fieldRect = window.convertToScreen(shape.convert(shape.bounds, to: nil))
        let screen = window.screen?.visibleFrame ?? window.frame
        let width = min(screen.width - 32, max(fieldRect.width + 40,
                                               FavouritesDropdownView.width(for: max(model.favourites.count, model.frequent.count))))
        // Measured at its width: the panel's own view has no size of its own to give (sizingOptions are off, so it
        // never resizes the panel by itself), and asking it opened the panel 0 points tall: there, but invisible.
        // Measured afresh each time: a kept measurement came out short, and the sheet cut off its top and bottom.
        var view = FavouritesDropdownView(model: model)
        // Each answer kept for exactly what was measured (the sites, their names, the width): it was measured afresh,
        // up to four times, every time it came out.
        func measured() -> CGFloat {
            let key = "\(width)|\(view.rows)|\(view.showsFrequent)|" + (model.favourites + model.frequent).map { $0.url.absoluteString + $0.title }.joined(separator: "|")
            if let known = heights[key] { return known }
            // A new view each time it's measured: a kept one came out short, and the sheet was cut off top and bottom.
            let height = ceil(NSHostingController(rootView: view).sizeThatFits(in: NSSize(width: width, height: screen.height)).height)
            if heights.count > 20 { heights.removeAll() }
            heights[key] = height
            return height
        }
        var fits = measured()
        // Too tall for a small screen, or for a window low on it: fewer rows of Favourites, then Favourites alone. It
        // was cut off at its top and bottom, or ran off the screen.
        let room = min(screen.height * 0.7, fieldRect.minY - 6 - screen.minY - 8)
        view.rows = min(view.rows, (model.favourites.count + FavouritesDropdownView.across - 1) / FavouritesDropdownView.across)
        while fits > room, view.rows > 1 { view.rows -= 1; fits = measured() }
        if fits > room, !model.favourites.isEmpty, !model.frequent.isEmpty { view.showsFrequent = false; fits = measured() }
        host.rootView = view
        let height = min(screen.height * 0.7, fits)
        guard height > 1 else { fadeAway(); return }
        var x = fieldRect.midX - width / 2
        x = min(max(x, screen.minX + 16), screen.maxX - 16 - width)
        let frame = NSRect(x: x, y: fieldRect.minY - height - 6, width: width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        // The window's look, not the app's: a child panel doesn't inherit it (a light sheet under a private window).
        if panel.appearance?.name != window.effectiveAppearance.name { panel.appearance = window.effectiveAppearance }
        watchMoves(of: shape)
        let appearing = !isShown
        isShown = true
        closing += 1
        panel.orderFront(nil)
        if appearing { Motion.glideIn(panel) } else { panel.alphaValue = 1 }
    }

    /// The window was resized while it's open: it stays under the field, at the field's width.
    func follow() { if isShown { place() } }

    func hide() {
        wanted = false
        model.isShown = false
        fadeAway()
    }

    private func watchMoves(of view: NSView) {
        guard watchedAnchor !== view else { return }
        if let anchorWatch { NotificationCenter.default.removeObserver(anchorWatch) }
        watchedAnchor = view
        view.postsFrameChangedNotifications = true
        anchorWatch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
    }

    private func fadeAway() {
        guard isShown else { return }
        isShown = false
        closing += 1
        let this = closing
        Motion.glideOut(panel) { [weak self] in
            guard let self, self.closing == this else { return }
            self.panel.parent?.removeChildWindow(self.panel)
            self.panel.orderOut(nil)
        }
    }
}

/// Buttons in a panel that never becomes key: the first click presses them (rather than only waking the panel). The live
/// search results' panel uses it too.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct FavouritesDropdownView: View {
    @ObservedObject var model: StartPageModel
    static let shape = RoundedRectangle(cornerRadius: Design.Radius.panel, style: .continuous)
    static let tile: CGFloat = 92, gap: CGFloat = 14, padding: CGFloat = 34, across = 8
    /// Rows of Favourites, and whether Frequently Visited comes under them: less where there isn't the height.
    var rows = 3
    var showsFrequent = true

    static func width(for count: Int) -> CGFloat {
        let n = CGFloat(min(across, max(1, count)))
        return n * tile + (n - 1) * gap + padding * 2
    }

    var body: some View {
        let shape = Self.shape
        VStack(alignment: .leading, spacing: 26) {
            if !model.favourites.isEmpty { section("Favourites", Array(model.favourites.prefix(Self.across * rows))) }
            if showsFrequent, !model.frequent.isEmpty { section("Frequently Visited", Array(model.frequent.prefix(Self.across))) }
        }
        .padding(Self.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(DropdownGlass(shape: shape))
        .overlay(AuroraGlow.rim(shape))
    }

    private func section(_ title: String, _ sites: [StartPageModel.Site]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.system(size: 20, weight: .bold)).tracking(-0.4).accessibilityAddTraits(.isHeader)   // as Settings' headings
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.tile), spacing: Self.gap, alignment: .top),
                                     count: min(Self.across, max(1, sites.count))),
                      alignment: .leading, spacing: 16) {
                ForEach(sites) { site in SiteTile(site: site, model: model) }
            }
        }
    }
}

/// Liquid Glass on macOS 26, as the owner asked for this panel; frosted glass before it.
private struct DropdownGlass: ViewModifier {
    let shape: RoundedRectangle
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
    }
}

/// The sheet's edge: a fine lit rim in reds, violets and blues, as the website's download box has. (Its glow round
/// the outside, in a window of its own, went: slow to draw as the sheet came out, and at times not there at all.)
enum AuroraGlow {
    /// The colours, round a circle (kept in SlideOut, so the slide-out cards' halos glow with the same ones).
    private static var aurora: AngularGradient { SlideOut.aurora }

    /// The lit rim, laid on the sheet's own edge.
    static func rim(_ shape: RoundedRectangle) -> some View {
        shape.strokeBorder(aurora, lineWidth: 1).opacity(0.75).allowsHitTesting(false)
    }
}

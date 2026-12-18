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
    /// The glow round the sheet's edge, in a window of its own that clicks go straight through (it overlaps the
    /// address field above the sheet).
    private let glow: NSPanel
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
    /// What measures the sheet's height for a width (see place()), and the heights it has given.
    private lazy var measurer = NSHostingController(rootView: FavouritesDropdownView(model: model))
    private var heights: [String: CGFloat] = [:]
    /// The field it's lined up under, watched for moving (the sidebar shown or hidden) as well as the window resizing.
    private var anchorWatch: NSObjectProtocol?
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
        model = StartPageModel(space: space, showsReport: false, suggests: !privately)
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false   // the glass draws its own
        panel.isReleasedWhenClosed = false
        let host = FirstClickHostingView(rootView: FavouritesDropdownView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        glow = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        glow.isOpaque = false
        glow.backgroundColor = .clear
        glow.hasShadow = false
        glow.ignoresMouseEvents = true
        glow.isReleasedWhenClosed = false
        let glowHost = NSHostingView(rootView: AuroraGlow(shape: FavouritesDropdownView.shape))
        glowHost.sizingOptions = []   // the panel's size is the glow's, not the other way round (it could show cut off)
        glow.contentView = glowHost
        model.onOpen = { [weak self] url, newTab in
            self?.hide()
            open(url, newTab)
        }
        watch = model.$favourites.combineLatest(model.$frequent)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { if self?.wanted == true { self?.place() } } }
        changes = space.history.$entries.map { _ in () }.merge(with: space.bookmarks.$items.map { _ in () })
            .dropFirst()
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
        // One measuring view, kept (a new one was built for every try, up to four each time it came out: the lag
        // as it appeared), and each answer kept for exactly what was measured: the sites, their names, the width.
        func measured() -> CGFloat {
            let key = "\(width)|\(view.rows)|\(view.showsFrequent)|" + (model.favourites + model.frequent).map { $0.url.absoluteString + $0.title }.joined(separator: "|")
            if let known = heights[key] { return known }
            measurer.rootView = view
            let height = ceil(measurer.sizeThatFits(in: NSSize(width: width, height: screen.height)).height)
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
        // The glow first, so the sheet is above it.
        let glowFrame = frame.insetBy(dx: -AuroraGlow.reach, dy: -AuroraGlow.reach)
        if glow.frame != glowFrame { glow.setFrame(glowFrame, display: false) }
        if glow.parent == nil { window.addChildWindow(glow, ordered: .above) }
        glow.orderFront(nil)
        glow.contentView?.displayIfNeeded()   // drawn now, with the sheet, not a moment after it (or not at all)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        watchMoves(of: shape)
        let appearing = !isShown
        isShown = true
        closing += 1
        panel.orderFront(nil)
        if appearing { Motion.popIn(panel) } else { panel.alphaValue = 1 }
        glow.alphaValue = 1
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
        Motion.fadeOut(panel) { [weak self] in
            guard let self, self.closing == this else { return }
            self.panel.parent?.removeChildWindow(self.panel)
            self.panel.orderOut(nil)
            self.glow.parent?.removeChildWindow(self.glow)
            self.glow.orderOut(nil)
        }
    }
}

/// Buttons in a panel that never becomes key: the first click presses them (rather than only waking the panel).
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct FavouritesDropdownView: View {
    @ObservedObject var model: StartPageModel
    static let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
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
            Text(title).font(.system(size: 20, weight: .bold)).tracking(-0.4)   // as Settings' headings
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
                .overlay(shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
        }
    }
}

/// The website's download box's edge (ufoliobrowser.com): a fine lit rim in reds, violets and blues on the sheet, and a
/// soft glow of the same colours round it, reaching less far than the website's and still (Ufolio doesn't animate).
/// The glow is only outside the sheet, so the glass isn't tinted; it's drawn `reach` beyond the sheet on every side.
struct AuroraGlow: View {
    let shape: RoundedRectangle
    static let reach: CGFloat = 42
    /// The colours, round a circle (kept in SlideOut, so the slide-out cards' halos glow with the same ones).
    private static var aurora: AngularGradient { SlideOut.aurora }

    /// The lit rim, laid on the sheet's own edge.
    static func rim(_ shape: RoundedRectangle) -> some View {
        shape.strokeBorder(aurora, lineWidth: 1).opacity(0.75).allowsHitTesting(false)
    }

    /// One wide ring of the colours just outside the edge, blurred into a glow and drawn once into a single picture
    /// (`drawingGroup`). It was 17 rings, each blurred and masked: slow to draw as the sheet came out (a stutter), and
    /// at times not drawn by the time the sheet showed, so the glow came and went. A blurred ring, unlike a blurred
    /// sheet, lights the rounded corners as brightly as the straight edges.
    var body: some View {
        shape.inset(by: -7).stroke(Self.aurora, lineWidth: 14)
            .blur(radius: 14)
            .saturation(1.3)
            .opacity(0.5)
            .mask {
                Rectangle().padding(-Self.reach)
                    .overlay(shape.blendMode(.destinationOut))
                    .compositingGroup()
            }
            .padding(Self.reach)
            .drawingGroup()
    }
}

import AppKit
import SwiftUI

// MARK: The window

/// The Setup Guide: shown the first time Ufolio opens (people coming from Ufolio2 have seen its
/// own and don't get it again), and from Settings › General › Show Setup Guide. One question a
/// screen, each answer saved as it's picked, so Back shows what you chose and quitting halfway
/// keeps the answers given so far.
@MainActor
enum SetupGuide {
    private static var window: NSWindow?
    /// The frost over each browser window while the guide is open: Ufolio waits behind it.
    private static var covers: [GuideCover] = []
    private static var keyWatch: NSObjectProtocol?
    /// The browser window's resizes (full screen included): the guide stays at its centre.
    private static var resizeWatch: NSObjectProtocol?
    private static var closeWatch: NSObjectProtocol?
    private static let closing = GuideClosing()

    /// What opens Ufolio's windows once the guide is done, the first time: until then the guide is all there is
    /// (it was shown over an empty browser window, frosted).
    private static var whenDone: (() -> Void)?
    static var isOpen: Bool { window != nil }

    /// Ufolio hasn't been set up on this Mac yet (or UFOLIO_SETUP_TEST=1).
    static var isNeeded: Bool { TestHooks.value("UFOLIO_SETUP_TEST") == "1" || !Prefs.bool(Prefs.hasOnboarded) }

    /// The first time Ufolio opens: the guide alone, in the middle of the screen, and `then` (the windows) once
    /// it's done. Closing it quits, as before.
    static func showAlone(then open: @escaping () -> Void) {
        whenDone = open
        show()
    }

    static func show() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let made = GuideWindow(contentRect: NSRect(origin: .zero, size: SetupGuideView.size),
                            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        made.titlebarAppearsTransparent = true
        // Its content runs under the title bar, so the whole window is the guide's size.
        made.setFrame(NSRect(origin: .zero, size: SetupGuideView.size), display: false)
        made.titleVisibility = .hidden
        made.title = "Set Up Ufolio"
        // Fixed in the middle of Ufolio's window: it can't be dragged away, only answered.
        made.isMovable = false
        // Only its close button: it isn't minimised or made full screen, it's answered.
        made.standardWindowButton(.miniaturizeButton)?.isHidden = true
        made.standardWindowButton(.zoomButton)?.isHidden = true
        made.isReleasedWhenClosed = false
        made.delegate = closing
        made.appearance = NSAppearance(named: .darkAqua)   // the same dark glass in Day and Night alike
        let host = NSHostingView(rootView: SetupGuideView(onDone: { close() }).brandTint())
        host.sizingOptions = []   // the window's size is set above; the title bar isn't added to it
        made.contentView = host
        let browsers = NSApp.windows.filter { $0.windowController is BrowserWindowController && $0.isVisible }
        window = made
        browsers.forEach(cover)
        // Over the browser window, kept above it and centred on it: it moves with it, and comes
        // back to the middle when it's resized.
        if let parent = browsers.first(where: \.isMainWindow) ?? browsers.first {
            centre(made, on: parent)
            parent.addChildWindow(made, ordered: .above)
            // Either window changing size (the guide settles its own once its first step is laid out).
            resizeWatch = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    guard let window, let changed = note.object as? NSWindow, changed === window || changed === parent else { return }
                    centre(window, on: parent)
                }
            }
        } else {
            made.center()
        }
        made.makeKeyAndOrderFront(nil)
        // A browser window brought forward (or a new one) while the guide is open is frosted too,
        // and the guide stays the window you type into.
        keyWatch = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let guide = window, let browser = note.object as? NSWindow,
                      browser.windowController is BrowserWindowController else { return }
                cover(browser)
                guide.makeKeyAndOrderFront(nil)
            }
        }
        if !Prefs.bool(Prefs.hasOnboarded) { made.standardWindowButton(.closeButton)?.toolTip = "Quit Ufolio" }
        // Finished: Ufolio is yours.
        closeWatch = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: made, queue: .main) { [unowned made] _ in
            MainActor.assumeIsolated {
                made.parent?.removeChildWindow(made)
                // Every watch goes with the guide, this one too (it held the window otherwise).
                for watch in [keyWatch, resizeWatch, closeWatch].compactMap({ $0 }) { NotificationCenter.default.removeObserver(watch) }
                keyWatch = nil
                resizeWatch = nil
                closeWatch = nil
                window = nil
                uncoverAll()
            }
        }
    }

    private static func centre(_ guide: NSWindow, on parent: NSWindow) {
        var origin = NSPoint(x: (parent.frame.midX - guide.frame.width / 2).rounded(),
                             y: (parent.frame.midY - guide.frame.height / 2).rounded())
        // Kept on the screen, its top first: it can't be dragged, so centred on a small window in a corner (or one
        // half off the screen) its title and buttons were out of reach.
        if let screen = (parent.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = max(min(origin.x, screen.maxX - guide.frame.width), screen.minX)
            origin.y = min(max(origin.y, screen.minY), screen.maxY - guide.frame.height)
        }
        guide.setFrameOrigin(origin)
    }

    /// Frosts a browser window over everything in it, toolbar included.
    private static func cover(_ browser: NSWindow) {
        covers.removeAll { $0.window == nil }
        guard !covers.contains(where: { $0.window === browser }),
              let frame = browser.contentView?.superview ?? browser.contentView else { return }
        let frost = GuideCover(frame: frame.bounds)
        frost.autoresizingMask = [.width, .height]
        frost.onClick = { window?.makeKeyAndOrderFront(nil) }
        frost.alphaValue = 0
        frame.addSubview(frost, positioned: .above, relativeTo: nil)
        covers.append(frost)
        Motion.animate(Motion.standard, guide: true) { frost.animator().alphaValue = 1 }
    }

    /// The guide is done: the frost fades and Ufolio is yours.
    private static func uncoverAll() {
        let leaving = covers
        covers = []
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Motion.guideStill ? 0 : Motion.standard
            leaving.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: {
            MainActor.assumeIsolated { leaving.forEach { $0.removeFromSuperview() } }
        })
    }

    fileprivate static func close() {
        UserDefaults.standard.set(true, forKey: Prefs.hasOnboarded)
        // Done: a window coming forward now (the first time's, opening below) isn't frosted, nor the fading guide
        // brought back in front of it.
        if let watch = keyWatch { NotificationCenter.default.removeObserver(watch); keyWatch = nil }
        // The first time: Ufolio's window opens now, as the guide fades.
        if let open = whenDone { whenDone = nil; open() }
        guard let window else { return }
        Motion.fadeOut(window, guide: true) { window.close() }
    }
}

/// The guide takes your typing but never becomes the main window: the browser behind stays
/// active, its glass clear and in colour rather than greyed as a window in the background's is.
private final class GuideWindow: NSWindow {
    override var canBecomeMain: Bool { false }
}

/// The first time, closing the guide (its close button, ⌘W, File › Close) quits Ufolio: the
/// window behind isn't yours until the guide is done. The answers so far are kept, and it carries
/// on next time Ufolio opens. Finished, or opened again from Settings, it just closes.
@MainActor
private final class GuideClosing: NSObject, NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard Prefs.bool(Prefs.hasOnboarded) else {
            NSApp.terminate(nil)
            return false
        }
        return true
    }
}

// MARK: The steps

/// The night sky edge to edge, over Ufolio's window frosted evenly behind it (GuideCover).
private struct SetupGuideView: View {
    enum Step: Int, CaseIterable { case welcome, bookmarks, search, forceField, look, updates, defaultBrowser, done }

    static let size = NSSize(width: 680, height: 700)
    /// Room at the top for the close button.
    private static let titleBand: CGFloat = 32

    let onDone: () -> Void
    @State private var step: Step = .welcome
    @State private var forward = true

    @AppStorage(Prefs.searchEngine) private var engine = SearchEngine.google.rawValue
    @AppStorage(Prefs.blockingMode) private var blocking = BlockingMode.strict.rawValue
    @AppStorage(Prefs.tabLayout) private var layout = TabLayout.top.rawValue
    /// Compact is Settings' third layout: picking either here leaves it, as there (Original stayed Compact).
    @AppStorage(Prefs.compactMode) private var compact = false
    @AppStorage(Prefs.autoInstallUpdates) private var autoInstall = true
    @State private var isDefault = DefaultBrowser.isDefault
    @State private var imported: [String: Int] = [:]
    @State private var importMessage: String?
    /// The other browsers' bookmark files, looked for once when the page shows (they were looked for on the disk at every redraw).
    @State private var bookmarkSources: [(browser: String, file: URL)]?
    /// The browser being read now, so a second click can't import it twice.
    @State private var importing: String?

    private var still: Bool { Motion.guideStill }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                page(step)
                    .id(step)
                    .transition(still ? .opacity : .asymmetric(
                        insertion: .offset(x: forward ? 60 : -60).combined(with: .opacity),
                        removal: .offset(x: forward ? -60 : 60).combined(with: .opacity)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .padding(.top, Self.titleBand)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .ignoresSafeArea()
        .background(WebsiteSky().ignoresSafeArea())   // the website's own wallpaper, on black, as the start page

        .foregroundStyle(.white)
    }

    // MARK: Pages

    @ViewBuilder private func page(_ step: Step) -> some View {
        switch step {
        case .welcome:
            StepPage(title: [("Meet ", false), ("Ufolio", true), (",\nthe coolest browser yet.", false)],
                     detail: "Let’s get you set up: it only takes a minute.", pictureHeight: 250, titleSize: 44) {
                SetupMothership()
            } extra: {
                EmptyView()
            }
        case .bookmarks:
            StepPage(title: [("Bring your ", false), ("bookmarks", true)], detail: "Ufolio can beam up your bookmarks from another browser. Nothing else is taken, and nothing leaves your Mac.") {
                BeamUp(symbol: "star.fill")
            } extra: {
                bookmarkChoices
            }
        case .search:
            StepPage(title: [("Choose your ", false), ("search engine", true)], detail: "Used when you type something that isn’t an address. You can change it in Settings at any time.", pictureHeight: 150) {
                SetupMothership()
            } extra: {
                Choices(selection: $engine, options: SearchEngine.allCases.map { ($0.rawValue, $0.name, nil) })
            }
        case .forceField:
            StepPage(title: [("Switch on ", false), ("Force Field", true)], detail: "Ufolio’s beam blocks ads and trackers before they load, so pages are faster and nobody follows you about.", pictureHeight: 160) {
                GuardIllustration(on: blocking != BlockingMode.off.rawValue)
            } extra: {
                Choices(selection: $blocking, options: [BlockingMode.standard, .strict].map { ($0.rawValue, $0.label, $0.detail) })
            }
        case .look:
            StepPage(title: [("Make it ", false), ("yours", true)], detail: "Tabs along the top, as in Safari, or down the side, with room for many.", pictureHeight: 160) {
                HStack(spacing: Design.Space.l) {
                    LayoutPicture(side: false, chosen: layout == TabLayout.top.rawValue && !compact) {
                        layout = TabLayout.top.rawValue; compact = false
                    }
                    LayoutPicture(side: true, chosen: layout == TabLayout.side.rawValue) { layout = TabLayout.side.rawValue; compact = false }
                }
            } extra: {
                EmptyView()
            }
        case .updates:
            StepPage(title: [("Keep Ufolio ", false), ("up to date", true)], detail: "New versions download quietly in the background, checked against Ufolio’s signature. Important security fixes always install straight away.", pictureHeight: 160) {
                BeamUp(symbol: "arrow.down")
            } extra: {
                Choices(selection: Binding(get: { autoInstall ? "auto" : "choose" }, set: { autoInstall = $0 == "auto" }),
                        options: [("auto", "Install updates automatically", "Each one installs within 7 days, or when you quit."),
                                  ("choose", "Let me choose when", "Ufolio tells you when one is ready.")])
            }
        case .defaultBrowser:
            StepPage(title: [("Make Ufolio ", false), ("your browser", true)], detail: "Links from Mail, Messages and other apps then open here.") {
                BeamUp(symbol: "link")
            } extra: {
                if isDefault {
                    Label("Ufolio is your default browser", systemImage: "checkmark.circle.fill")
                        .font(.headline).foregroundStyle(GuideHeadline.green)
                } else {
                    Button("Use Ufolio as Default Browser") { DefaultBrowser.set { isDefault = DefaultBrowser.isDefault } }
                        .buttonStyle(GuideButtonStyle(prominent: false))
                        .frame(width: 280)
                }
            }
        case .done:
            StepPage(title: [("Ready for ", false), ("lift-off", true)], detail: "Everything here can be changed in Settings, and this guide is in Settings › General if you’d like it again.", pictureHeight: 300) {
                SetupMothership()
            } extra: {
                EmptyView()
            }
        }
    }

    private var bookmarkChoices: some View {
        let sources = bookmarkSources ?? []
        return VStack(spacing: Design.Space.s) {
            if bookmarkSources != nil, sources.isEmpty {
                Text("No other browser’s bookmarks were found. You can import a bookmarks file from the Library later.")
                    .font(.callout).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
            }
            ForEach(sources, id: \.browser) { source in
                Button {
                    importBookmarks(from: source)
                } label: {
                    HStack {
                        Text("Import from \(source.browser)")
                        Spacer()
                        if let count = imported[source.browser] {
                            Label(count == 0 ? "Up to date" : "\(count) added", systemImage: "checkmark")
                                .font(.callout).foregroundStyle(GuideHeadline.green)
                        } else if importing == source.browser {
                            // Being read: a big file takes a moment, and nothing showed it had started.
                            ProgressView().controlSize(.small).accessibilityLabel("Importing")
                        }
                    }
                }
                .buttonStyle(GuideButtonStyle(prominent: false))
                .disabled(imported[source.browser] != nil || importing != nil)
            }
            if let importMessage {
                Text(importMessage).font(.callout).foregroundStyle(.orange)
            }
        }
        .frame(width: 340)
        .task {
            guard bookmarkSources == nil else { return }
            bookmarkSources = await Task.detached(priority: .userInitiated) { BookmarkImport.chromeLikeFiles }.value
        }
    }

    private func importBookmarks(from source: (browser: String, file: URL)) {
        guard importing == nil else { return }
        importing = source.browser
        importMessage = nil
        let file = source.file
        Task {
            // Read off the main thread, as the Library does: a big Chrome file held the guide up.
            let marks = await Task.detached(priority: .userInitiated) { () -> [ImportedBookmark]? in
                guard let data = try? Data(contentsOf: file) else { return nil }
                return BookmarkImport.chrome(data)
            }.value
            importing = nil
            guard let marks else {
                importMessage = "Ufolio couldn’t read \(source.browser)’s bookmarks."
                return
            }
            // Nothing read at all (a damaged or empty file): said so, as the Library does. It said "Up to date",
            // ticked, and the button was greyed, though nothing had come over.
            guard !marks.isEmpty else {
                importMessage = "Ufolio didn’t find any bookmarks to import from \(source.browser)."
                return
            }
            // Into the profile you're using (it always went to Personal's).
            let added = (MenuFiller.front?.space.bookmarks ?? .shared).importing(marks)
            withAnimation(Motion.guideSpring) { imported[source.browser] = added }
        }
    }

    // MARK: Back, the dots and Continue

    private var footer: some View {
        HStack {
            ZStack {
                if step != .welcome {
                    Button("Back") { go(by: -1) }
                        .buttonStyle(GuideButtonStyle(prominent: false))
                }
            }
            .frame(width: 110)
            Spacer()
            HStack(spacing: 7) {
                ForEach(Step.allCases, id: \.self) { s in
                    Capsule()
                        .fill(s == step ? AnyShapeStyle(GuideHeadline.green) : AnyShapeStyle(.white.opacity(0.25)))
                        .frame(width: s == step ? 18 : 7, height: 7)
                }
            }
            .animation(Motion.guideSpring, value: step)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")
            Spacer()
            Button(step == .done ? "Start Browsing" : step == .welcome ? "Get Started" : "Continue") {
                step == .done ? onDone() : go(by: 1)
            }
            .buttonStyle(GuideButtonStyle(prominent: true))
            .frame(width: 150)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .frame(height: 64)
    }

    private func go(by delta: Int) {
        guard let next = Step(rawValue: step.rawValue + delta) else { return }
        forward = delta > 0
        withAnimation(still ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.82)) { step = next }
    }
}

// MARK: Pieces

/// One page: its picture, title and line, then what to choose.
private struct StepPage<Picture: View, Extra: View>: View {
    /// The headline in pieces; the `true` ones in the website's green.
    let title: [(String, Bool)]
    let detail: String
    /// Smaller on pages with a list to choose from, so it all fits.
    var pictureHeight: CGFloat = 220
    var titleSize: CGFloat = 34
    @ViewBuilder let picture: Picture
    @ViewBuilder let extra: Extra

    var body: some View {
        VStack(spacing: Design.Space.l) {
            Spacer(minLength: 16)
            picture.frame(height: pictureHeight)
            VStack(spacing: 10) {
                GuideHeadline(pieces: title, size: titleSize)
                Text(detail)
                    .font(.system(size: 16))
                    .tracking(-0.2)
                    .lineSpacing(2)
                    .foregroundStyle(.white.opacity(0.62))   // the website's second white
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                    .fixedSize(horizontal: false, vertical: true)
            }
            extra
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 40)
    }
}

/// A short list to pick one from, each a frosted row with a tick on the chosen one.
private struct Choices: View {
    private static let row = RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous)
    @Binding var selection: String
    let options: [(id: String, title: String, detail: String?)]

    var body: some View {
        VStack(spacing: 6) {
            ForEach(options, id: \.id) { option in
                Button { withAnimation(Motion.guideSpring) { selection = option.id } } label: {
                    HStack(spacing: Design.Space.m) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.title).font(.body.weight(.medium))
                            if let detail = option.detail {
                                Text(detail).font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
                            }
                        }
                        Spacer()
                        Image(systemName: selection == option.id ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(selection == option.id ? AnyShapeStyle(GuideHeadline.green) : AnyShapeStyle(.white.opacity(0.3)))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, option.detail == nil ? 8 : 10)
                    .modifier(GuideGlass(shape: Self.row, lit: selection == option.id))
                    .contentShape(Self.row)
                }
                .buttonStyle(.pop)
                .accessibilityAddTraits(selection == option.id ? .isSelected : [])
            }
        }
        .frame(width: 380)
    }
}

/// The saucer beaming up a symbol (a bookmark's star, a link).
private struct BeamUp: View {
    let symbol: String
    /// Up the beam, held still: Ufolio's art doesn't move.
    private let lifted = true

    var body: some View {
        ZStack {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.yellow)
                .shadow(color: .yellow.opacity(0.6), radius: 8)
                .offset(y: lifted ? 40 : 64)
            StillArt("setup.saucer") { SaucerArt() }.frame(width: 190, height: 190).offset(y: -30)
        }
        .frame(height: 200)
        .accessibilityHidden(true)
    }
}

/// A tiny browser window with its tabs along the top or down the side, to pick.
private struct LayoutPicture: View {
    let side: Bool
    let chosen: Bool
    let pick: () -> Void

    /// The page: an inset card, as in the window itself.
    private var pageCard: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.06)], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
    }

    var body: some View {
        Button(action: pick) {
            VStack(spacing: Design.Space.s) {
                Group {
                    if side {
                        HStack(alignment: .top, spacing: 5) {
                            VStack(alignment: .leading, spacing: 5) {
                                Capsule().fill(.white.opacity(0.3)).frame(width: 40, height: 9)   // the address
                                ForEach(0..<4, id: \.self) { i in
                                    Capsule().fill(.white.opacity(i == 1 ? 0.5 : 0.18)).frame(width: 40, height: 6)
                                }
                            }
                            .padding(.top, 14)
                            pageCard
                        }
                    } else {
                        VStack(spacing: 5) {
                            Capsule().fill(.white.opacity(0.3)).frame(width: 82, height: 9)   // the address
                            HStack(spacing: 4) {
                                ForEach(0..<4, id: \.self) { i in
                                    Capsule().fill(.white.opacity(i == 1 ? 0.5 : 0.18)).frame(width: 30, height: 6)
                                }
                            }
                            pageCard
                        }
                    }
                }
                .padding(5)
                .frame(width: 180, height: 120)
                .modifier(GuideGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous), lit: chosen))
                Text(side ? "Vertical" : "Original").font(.callout.weight(.medium))
            }
        }
        .buttonStyle(.pop)
        .animation(Motion.guideHover, value: chosen)
        .accessibilityLabel(side ? "Tabs down the side" : "Tabs along the top")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The guide's buttons: frosted glass, softly rounded as macOS's own; the one to go on a little
/// brighter frost.
private struct GuideButtonStyle: ButtonStyle {
    let prominent: Bool

    // The hover is kept in a view of its own: a button style's own @State is never set up, so it never lit up.
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration, prominent: prominent) }

    private struct Styled: View {
        let configuration: Configuration
        let prominent: Bool
        @State private var hovering = false
        /// Greyed when it can't be pressed (another browser's bookmarks being read): it looked ready, and did nothing.
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.body.weight(prominent ? .semibold : .regular))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .opacity(enabled ? 1 : 0.55)
                .modifier(GuideGlass(shape: ControlShape(height: 36), lit: prominent || (hovering && enabled)))
                .contentShape(ControlShape(height: 36))
                .scaleEffect(configuration.isPressed && !Motion.guideStill ? 0.96 : 1)
                .animation(Motion.guideHover, value: configuration.isPressed)
                .animation(Motion.guideHover, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}

/// The guide's glass: Liquid Glass on macOS 26 (flat frost before it), the wallpaper showing through. `lit`: the
/// chosen row or the button to go on, tinted the website's green.
private struct GuideGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let lit: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(lit ? Glass.regular.tint(GuideHeadline.glow.opacity(0.42)).interactive() : Glass.regular.interactive(), in: shape)
                .overlay(shape.strokeBorder(lit ? GuideHeadline.glow.opacity(0.5) : .clear, lineWidth: 1))
                .animation(Motion.guideHover, value: lit)
        } else {
            content
                .background(shape.fill(lit ? AnyShapeStyle(GuideHeadline.glow.opacity(0.22)) : AnyShapeStyle(.white.opacity(0.08))))
                .overlay(shape.strokeBorder(lit ? GuideHeadline.glow.opacity(0.5) : .white.opacity(0.12), lineWidth: 0.5))
                .animation(Motion.guideHover, value: lit)
        }
    }
}

/// A page's headline, as the website's: heavy white fading a little towards its foot, tracked in, with its green
/// words in the frosted green "Ufolio" has on the site and the same soft glow behind them.
private struct GuideHeadline: View {
    let pieces: [(String, Bool)]
    let size: CGFloat

    static let green = LinearGradient(colors: [Color(red: 0.725, green: 1, blue: 0.69), Color(red: 0.435, green: 0.89, blue: 0.416),
                                               Color(red: 0.247, green: 0.749, blue: 0.333)],
                                      startPoint: .top, endPoint: .bottom)
    static let glow = Color(red: 0.373, green: 0.851, blue: 0.373)
    private static let white = LinearGradient(stops: [.init(color: .white, location: 0.3), .init(color: .white.opacity(0.72), location: 1)],
                                              startPoint: .top, endPoint: .bottom)

    /// The pieces joined, each in its colour (`glowOnly`: the green words alone, for the glow under them).
    private func text(glowOnly: Bool) -> Text {
        pieces.reduce(Text("")) { line, piece in
            let part = Text(piece.0)
            if glowOnly { return line + part.foregroundStyle(piece.1 ? Self.glow : .clear) }
            return line + (piece.1 ? part.foregroundStyle(Self.green) : part.foregroundStyle(Self.white))
        }
    }

    var body: some View {
        text(glowOnly: false)
            .font(.system(size: size, weight: .bold))
            .tracking(-0.045 * size)
            .lineSpacing(-size * 0.1)
            .multilineTextAlignment(.center)
            .background {
                text(glowOnly: true)
                    .font(.system(size: size, weight: .bold))
                    .tracking(-0.045 * size)
                    .lineSpacing(-size * 0.1)
                    .multilineTextAlignment(.center)
                    .blur(radius: 18)
                    .opacity(0.5)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(pieces.map(\.0).joined().replacingOccurrences(of: "\n", with: " "))
            .accessibilityAddTraits(.isHeader)
    }
}

/// The frost over a browser window while the Setup Guide is open: the window's own glass
/// (WindowFrost's) over all of it, page included, so the whole window is one even frost and the
/// guide sits on it. Every click and scroll is stopped (a click brings the guide forward). Solid
/// with Reduce Transparency, as the system makes any frosted view.
@MainActor
private final class GuideCover: NSVisualEffectView {
    var onClick: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .sidebar
        blendingMode = .behindWindow
        // Frosted even while another app is in front: following the window's state turned it flat grey.
        state = .active
        // Dark glass in Light and Dark alike, as the guide's sky is (light frost turned it white).
        appearance = NSAppearance(named: .darkAqua)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func rightMouseDown(with event: NSEvent) { onClick() }
    override func scrollWheel(with event: NSEvent) {}
}

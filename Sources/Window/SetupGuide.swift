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
    /// Ufolio's other windows, put away while the guide is open (it stands alone) and brought back when it closes.
    private static var hidden: [NSWindow] = []
    private static var keyWatch: NSObjectProtocol?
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
        // Fixed in the middle of the screen: it can't be dragged away, only answered.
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
        window = made
        // The guide alone on the screen: Ufolio's other windows (browser windows, Settings, the Library) wait out
        // of sight until it's done. Frosting them behind it showed an empty window around the guide.
        // The one in front last, so they come back stacked as they were (another window came back on top, with the keyboard).
        NSApp.windows.filter { $0 !== made && $0.isVisible && $0.styleMask.contains(.titled) && $0.parent == nil }
            .sorted { $0.orderedIndex > $1.orderedIndex }.forEach(hide)
        made.center()
        made.makeKeyAndOrderFront(nil)
        // A window brought forward (or a new one) while the guide is open waits too, and the guide stays the
        // window you type into.
        keyWatch = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard let guide = window, let other = note.object as? NSWindow, other !== guide,
                      other.styleMask.contains(.titled), other.parent == nil else { return }
                hide(other)
                guide.makeKeyAndOrderFront(nil)
            }
        }
        if !Prefs.bool(Prefs.hasOnboarded) { made.standardWindowButton(.closeButton)?.toolTip = "Quit Ufolio" }
        // Finished: Ufolio is yours.
        closeWatch = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: made, queue: .main) { _ in
            MainActor.assumeIsolated {
                // Every watch goes with the guide, this one too (it held the window otherwise).
                for watch in [keyWatch, closeWatch].compactMap({ $0 }) { NotificationCenter.default.removeObserver(watch) }
                keyWatch = nil
                closeWatch = nil
                window = nil
                showHidden()
            }
        }
    }

    private static func hide(_ other: NSWindow) {
        guard !hidden.contains(where: { $0 === other }) else { return }
        hidden.append(other)
        other.orderOut(nil)
    }

    /// The guide is done: Ufolio's windows come back as they were.
    private static func showHidden() {
        let back = hidden
        hidden = []
        back.forEach { $0.orderFront(nil) }
        back.last?.makeKey()
    }

    fileprivate static func close() {
        UserDefaults.standard.set(true, forKey: Prefs.hasOnboarded)
        // Done: a window coming forward now (the first time's, opening below) isn't frosted, nor the fading guide
        // brought back in front of it.
        if let watch = keyWatch { NotificationCenter.default.removeObserver(watch); keyWatch = nil }
        // The first time: Ufolio's window opens now, as the guide fades.
        if let open = whenDone { whenDone = nil; open() }
        // From Settings: the windows put away come back as the guide fades.
        showHidden()
        guard let window else { return }
        Motion.glideOut(window, guide: true) { window.close() }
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

/// Black, with the saucer embossed in it, edge to edge in a window of its own.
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
                        insertion: .offset(x: forward ? 36 : -36).combined(with: .opacity),
                        removal: .offset(x: forward ? -36 : 36).combined(with: .opacity)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .padding(.top, Self.titleBand)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .ignoresSafeArea()
        .background(UfolioWallpaper(middle: false).ignoresSafeArea())   // the start page's
        .foregroundStyle(.white)
    }

    // MARK: Pages

    @ViewBuilder private func page(_ step: Step) -> some View {
        switch step {
        case .welcome:
            StepPage(title: [("Meet ", false), ("Ufolio", true), (",\nthe coolest browser yet.", false)],
                     detail: "Let’s get you set up: it only takes a minute.", pictureHeight: 150, titleSize: 44) {
                UfolioLogoTile(size: 124)
            } extra: {
                EmptyView()
            }
        case .bookmarks:
            StepPage(title: [("Bring your ", false), ("bookmarks", true)], detail: "Already have bookmarks in another browser? Ufolio can beam them up.", pictureHeight: 110) {
                GuideBadge(symbol: "star.fill")
            } extra: {
                bookmarkChoices
            }
        case .search:
            StepPage(title: [("Choose your ", false), ("search engine", true)], detail: "Pick who Ufolio asks when you go searching. You can switch any time in Settings.", pictureHeight: 110) {
                GuideBadge(symbol: "magnifyingglass")
            } extra: {
                Choices(selection: $engine, options: SearchEngine.allCases.map { ($0.rawValue, $0.name, nil) })
            }
        case .forceField:
            StepPage(title: [("Switch on ", false), ("Force Field", true)], detail: "Ufolio’s beam blocks ads and trackers before they load, so pages are faster and nobody follows you about.", pictureHeight: 110) {
                GuideBadge(symbol: "shield.lefthalf.filled")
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
            StepPage(title: [("Keep Ufolio ", false), ("up to date", true)], detail: "Updates download in the background. Important security fixes always install right away, whichever option you choose.", pictureHeight: 110) {
                GuideBadge(symbol: "arrow.down")
            } extra: {
                Choices(selection: Binding(get: { autoInstall ? "auto" : "choose" }, set: { autoInstall = $0 == "auto" }),
                        options: [("auto", "Install updates automatically", "Each one installs within 7 days, or when you quit."),
                                  ("choose", "Let me choose when", "Ufolio tells you when one is ready.")])
            }
        case .defaultBrowser:
            StepPage(title: [("Make Ufolio ", false), ("your browser", true)], detail: "Links you click in Mail, Messages and other apps will open in Ufolio.", pictureHeight: 110) {
                GuideBadge(symbol: "link")
            } extra: {
                // The button itself says it worked, and then has nothing left to do.
                Button {
                    if !isDefault { DefaultBrowser.set { checkDefault() } }
                } label: {
                    if isDefault {
                        Label("Ufolio is your default browser", systemImage: "checkmark.circle.fill").foregroundStyle(GuideHeadline.green)
                    } else {
                        Text("Use Ufolio as Default Browser")
                    }
                }
                .buttonStyle(UfolioButtonStyle(fills: true, size: .large, dark: true))
                .frame(width: 300)
                .allowsHitTesting(!isDefault)
                .accessibilityRemoveTraits(isDefault ? .isButton : [])
                .onAppear { checkDefault() }
                // Back from macOS's question, or from System Settings.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in checkDefault() }
            }
        case .done:
            StepPage(title: [("Ready for ", false), ("lift-off", true)], detail: "Everything here can be changed in Settings, and this guide is in Settings › General if you’d like it again.", pictureHeight: 150) {
                UfolioLogoTile(size: 124)
            } extra: {
                EmptyView()
            }
        }
    }

    private func checkDefault() {
        let now = DefaultBrowser.isDefault
        if isDefault != now { withAnimation(Motion.guideSpring) { isDefault = now } }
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
                .buttonStyle(UfolioButtonStyle(fills: true, size: .large, dark: true))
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
                        .buttonStyle(UfolioButtonStyle(fills: true, size: .large, dark: true))
                }
            }
            .frame(width: 110)
            Spacer()
            HStack(spacing: 7) {
                ForEach(Step.allCases, id: \.self) { s in
                    Capsule()
                        .fill(s == step ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.25)))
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
            .buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true))
            .frame(width: 150)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .frame(height: 64)
    }

    private func go(by delta: Int) {
        guard let next = Step(rawValue: step.rawValue + delta) else { return }
        forward = delta > 0
        withAnimation(still ? .easeInOut(duration: 0.2) : .smooth(duration: 0.38)) { step = next }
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
                            .foregroundStyle(selection == option.id ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.3)))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, option.detail == nil ? 8 : 10)
                    .modifier(GuideGlass(shape: Self.row, lit: selection == option.id))
                    .contentShape(Self.row)
                }
                .buttonStyle(.press)
                .accessibilityAddTraits(selection == option.id ? .isSelected : [])
            }
        }
        .frame(width: 380)
    }
}

/// A page's picture: its symbol on a tile of glass, the app icon's shape.
private struct GuideBadge: View {
    let symbol: String
    private static let side: CGFloat = 92

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 38, weight: .medium))
            .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.72)], startPoint: .top, endPoint: .bottom))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: Self.side, height: Self.side)
            .modifier(StartGlass(radius: Self.side * 0.225))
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
        .buttonStyle(.press)
        .animation(Motion.guideHover, value: chosen)
        .accessibilityLabel(side ? "Tabs down the side" : "Tabs along the top")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The guide's glass: Liquid Glass on macOS 26 (flat frost before it), the wallpaper showing through. `lit`: the
/// chosen row or the button to go on, a brighter, whiter glass.
private struct GuideGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let lit: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .background(shape.fill(.white.opacity(lit ? 0.16 : 0.06)))
                .glassEffect(Glass.clear.interactive(), in: shape)
                .overlay(shape.strokeBorder(.white.opacity(lit ? 0.42 : 0.10), lineWidth: lit ? 1 : 0.5))
                .animation(Motion.guideHover, value: lit)
        } else {
            content
                .background(shape.fill(lit ? AnyShapeStyle(.white.opacity(0.22)) : AnyShapeStyle(.white.opacity(0.08))))
                .overlay(shape.strokeBorder(.white.opacity(lit ? 0.42 : 0.12), lineWidth: 0.5))
                .animation(Motion.guideHover, value: lit)
        }
    }
}

/// A page's headline, as the website's: heavy white fading a little towards its foot, tracked in, with its green
/// words in the frosted green "Ufolio" has on the site.
private struct GuideHeadline: View {
    let pieces: [(String, Bool)]
    let size: CGFloat

    static let green = LinearGradient(colors: [Color(red: 0.725, green: 1, blue: 0.69), Color(red: 0.435, green: 0.89, blue: 0.416),
                                               Color(red: 0.247, green: 0.749, blue: 0.333)],
                                      startPoint: .top, endPoint: .bottom)
    private static let white = LinearGradient(stops: [.init(color: .white, location: 0.3), .init(color: .white.opacity(0.72), location: 1)],
                                              startPoint: .top, endPoint: .bottom)

    /// The pieces joined, each in its colour.
    private var text: Text {
        pieces.reduce(Text("")) { line, piece in
            let part = Text(piece.0)
            return line + (piece.1 ? part.foregroundStyle(Self.green) : part.foregroundStyle(Self.white))
        }
    }

    var body: some View {
        text
            .font(.system(size: size, weight: .bold))
            .tracking(-0.03 * size)
            .lineSpacing(-size * 0.1)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(pieces.map(\.0).joined().replacingOccurrences(of: "\n", with: " "))
            .accessibilityAddTraits(.isHeader)
    }
}

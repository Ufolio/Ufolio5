import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: The window

/// The Setup Guide: shown the first time Ufolio opens (people coming from Ufolio2 have seen its
/// own and don't get it again), and from Settings › General › Show Setup Guide. One button does it
/// all, or you choose; each answer saved as it's picked, so Back shows what you chose and quitting halfway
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
                      other.styleMask.contains(.titled), other.parent == nil, other.sheetParent == nil, !(other is NSSavePanel) else { return }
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

    /// Asks for a bookmarks file, on the guide itself.
    fileprivate static func chooseBookmarksFile(_ chosen: @escaping @MainActor (URL) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.message = "Choose a bookmarks file exported from Safari, Firefox or another browser."
        panel.beginSheetModal(for: window) { answer in
            MainActor.assumeIsolated { if answer == .OK, let url = panel.url { chosen(url) } }
        }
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

/// Four screens on the start page's wallpaper, made of Ufolio's own parts: the start page's glass and headline, Force
/// Field's choice bar, the Downloads saucer and Ufolio's buttons.
private struct SetupGuideView: View {
    enum Step: Int, CaseIterable { case welcome, bookmarks, yours, ready }

    static let size = NSSize(width: 680, height: 660)
    /// Room at the top for the close button.
    private static let titleBand: CGFloat = 32
    /// As wide as the choices and the rows get.
    private static let column: CGFloat = 520

    let onDone: () -> Void
    @State private var step: Step = .welcome
    @State private var forward = true
    @StateObject private var beam = BookmarkBeam()

    @AppStorage(Prefs.searchEngine) private var engine = SearchEngine.google.rawValue
    @AppStorage(Prefs.blockingMode) private var blocking = BlockingMode.strict.rawValue
    @AppStorage(Prefs.tabLayout) private var layout = TabLayout.top.rawValue
    /// Compact is Settings' third layout: picking either here leaves it, as there (Original stayed Compact).
    @AppStorage(Prefs.compactMode) private var compact = false
    @AppStorage(Prefs.autoInstallUpdates) private var autoInstall = true
    @State private var isDefault = DefaultBrowser.isDefault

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
        .task { await beam.look() }
    }

    @ViewBuilder private func page(_ step: Step) -> some View {
        switch step {
        case .welcome: welcome
        case .bookmarks: bookmarks
        case .yours: yours
        case .ready: ready
        }
    }

    // MARK: 1. Welcome

    private var welcome: some View {
        GuidePage(title: [("Meet ", false), ("Ufolio", true)],
                  // Opened again from Settings, your own settings stay as they are.
                  detail: "Let Ufolio set itself up: it brings over any bookmarks it finds and \(Prefs.bool(Prefs.hasOnboarded) ? "keeps the settings you have" : "uses the settings we recommend"). Or choose for yourself.") {
            GuideSaucer(lit: true)
        } content: {
            VStack(spacing: Design.Space.s) {
                Button("Set It Up for Me") {
                    beam.beamUp()
                    go(to: .ready)
                }
                .buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true))
                .keyboardShortcut(.defaultAction)
                Button("Let Me Choose") { go(to: .bookmarks) }
                    .buttonStyle(UfolioButtonStyle(fills: true, size: .large, dark: true))
            }
            .frame(width: 240)
        }
    }

    // MARK: 2. Beam it up

    private var bookmarks: some View {
        GuidePage(title: beam.allAboard ? [("All ", false), ("aboard", true)] : [("Beam up your ", false), ("bookmarks", true)],
                  detail: beam.summary) {
            BeamPicture(icons: beam.icons, beaming: beam.isBeaming, done: beam.allAboard)
        } content: {
            VStack(spacing: Design.Space.s) {
                if beam.canBeam || (beam.isBeaming && !beam.isDone) {
                    Button { beam.beamUp() } label: { Text(beam.isBeaming ? "Beaming Up…" : "Beam Them All Up") }
                        .buttonStyle(UfolioButtonStyle(prominent: true, fills: true, size: .large, dark: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(beam.isBeaming)
                }
                Button("From Safari or Firefox…") { beam.chooseFile() }
                    .buttonStyle(UfolioButtonStyle(fills: true, size: .large, dark: true))
                    .disabled(beam.isBeaming)
                    .help("Choose a bookmarks file exported from Safari, Firefox or another browser")
                if let problem = beam.problem {
                    Text(problem).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 240)
        }
    }

    // MARK: 3. Make it yours

    private var yours: some View {
        GuidePage(title: [("Make it ", false), ("yours", true)], detail: "Try each one: the window below shows what it does.") {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: Design.Space.l) {
                GuidePreview(side: layout == TabLayout.side.rawValue, level: BlockingMode(rawValue: blocking) ?? .strict,
                             engine: SearchEngine(rawValue: engine)?.name ?? SearchEngine.google.name)
                question("Tabs") {
                    ChoiceBar(label: "Tabs", options: [.init(id: TabLayout.top.rawValue, title: "Along the Top"), .init(id: TabLayout.side.rawValue, title: "Down the Side")],
                              chosen: compact && layout == TabLayout.top.rawValue ? "" : layout) { pick in
                        withAnimation(Motion.guideSpring) { layout = pick; compact = false }
                    }
                }
                question("Force Field", detail: BlockingMode(rawValue: blocking)?.detail) {
                    ChoiceBar(label: "Force Field", options: ChoiceBar.levels, chosen: blocking) { pick in
                        withAnimation(Motion.guideSpring) { blocking = pick }
                    }
                }
                question("Search with") {
                    ChoiceBar(label: "Search with", options: SearchEngine.allCases.map { .init(id: $0.rawValue, title: $0.name) }, chosen: engine) { engine = $0 }
                }
            }
            .frame(width: Self.column)
        }
    }

    private func question<Bar: View>(_ title: String, detail: String? = nil, @ViewBuilder bar: () -> Bar) -> some View {
        VStack(alignment: .leading, spacing: Design.Space.xs) {
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.horizontal, 4)
            bar()
            if let detail {
                // One line each, so what's below doesn't move as you try them.
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85).padding(.horizontal, 4)
            }
        }
    }

    // MARK: 4. Ready

    private var ready: some View {
        GuidePage(title: [("Ready for ", false), ("lift-off", true)],
                  detail: "You can change all of this in Settings, and find this guide again in Settings › General.") {
            GuideSaucer(lit: true, tilt: -10, ticked: true)
        } content: {
            VStack(spacing: Design.Space.s) {
                if beam.isBusy || beam.isDone || (beam.problem != nil) {
                    GuideRow(symbol: "star.fill", title: "Bookmarks", detail: beam.problem ?? (beam.isBusy ? "On their way…" : beam.summary)) {
                        if beam.isBusy { ProgressView().controlSize(.small).accessibilityLabel("Importing") }
                        else if beam.isDone { tick }
                    }
                }
                GuideRow(symbol: "link", title: isDefault ? "Ufolio is your default browser" : "Open links in Ufolio",
                         detail: "From Mail, Messages and other apps") {
                    if isDefault { tick } else {
                        Button("Make Default…") { DefaultBrowser.set { checkDefault() } }
                            .buttonStyle(UfolioButtonStyle(size: .large, dark: true)).fixedSize()
                    }
                }
                GuideRow(symbol: "arrow.down", title: "Install updates automatically",
                         detail: autoInstall ? "Within 7 days, or when you quit." : "Ufolio tells you when one is ready. Important security fixes still install right away.") {
                    Toggle("Install updates automatically", isOn: $autoInstall).labelsHidden().toggleStyle(.switch).switchTint()
                }
            }
            .frame(width: Self.column)
            .onAppear { checkDefault() }
            // Back from macOS's question, or from System Settings.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in checkDefault() }
        }
    }

    private var tick: some View {
        Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(GuideHeadline.green).accessibilityLabel("Done")
    }

    private func checkDefault() {
        let now = DefaultBrowser.isDefault
        if isDefault != now { withAnimation(Motion.guideSpring) { isDefault = now } }
    }

    // MARK: Back, the dots and Continue

    private var footer: some View {
        // With bookmarks still to bring, theirs is the bright button: this one only passes them by.
        let passing = step == .bookmarks && beam.canBeam
        return HStack {
            ZStack {
                if step != .welcome {
                    Button("Back") { go(to: Step(rawValue: step.rawValue - 1) ?? .welcome) }
                        .buttonStyle(UfolioButtonStyle(fills: true, size: .large, dark: true))
                }
            }
            .frame(width: 150, alignment: .leading)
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
            ZStack {
                // Welcome has its own two.
                if step != .welcome {
                    Button(step == .ready ? "Start Browsing" : passing ? "Skip" : "Continue") {
                        if let next = Step(rawValue: step.rawValue + 1) { go(to: next) } else { onDone() }
                    }
                    .buttonStyle(UfolioButtonStyle(prominent: !passing, fills: true, size: .large, dark: true))
                    .keyboardShortcut(passing ? nil : .defaultAction)
                    // Not while bookmarks are on their way: they'd land after the guide had gone, unseen.
                    .disabled(beam.isBusy)
                }
            }
            .frame(width: 150)
        }
        .padding(.horizontal, 20)
        .frame(height: 64)
    }

    private func go(to next: Step) {
        forward = next.rawValue > step.rawValue
        withAnimation(still ? .easeInOut(duration: 0.2) : .smooth(duration: 0.38)) { step = next }
    }
}

// MARK: Bringing bookmarks over

/// The bookmarks other browsers keep on this Mac: looked for as the guide opens, and brought over all at once.
@MainActor
private final class BookmarkBeam: ObservableObject {
    private struct Source: Sendable {
        let browser: String
        let marks: [ImportedBookmark]
    }

    @Published private var sources: [Source]?
    @Published private(set) var isBeaming = false
    /// How many were new, once they're in.
    @Published private var added: Int?
    @Published private(set) var problem: String?
    /// Those browsers' own icons.
    @Published private(set) var icons: [NSImage] = []
    /// Asked to bring them before they'd been found ("Set It Up for Me", pressed at once).
    @Published private var wanted = false
    /// Those found have been brought over.
    @Published private var beamed = false

    var isDone: Bool { added != nil }
    /// Under way, or asked for and waiting until they've been found: "Start Browsing" waits for them either way, or
    /// they'd land unseen after the guide had gone.
    var isBusy: Bool { isBeaming || wanted }
    /// In, with none found still to bring (a file chosen first doesn't count as everything).
    var allAboard: Bool { isDone && !canBeam }
    /// Still some to bring: a file chosen first doesn't take the place of those found.
    var canBeam: Bool { !beamed && sources?.isEmpty == false }

    var summary: String {
        if let added, !canBeam {
            return added == 0 ? "You have them all already." : added == 1 ? "1 bookmark is in Ufolio now." : "\(added.formatted()) bookmarks are in Ufolio now."
        }
        guard let sources else { return "Looking for your other browsers…" }
        guard !sources.isEmpty else {
            return "Export them to a file from your other browser (in Safari: File › Export › Bookmarks), then choose it here."
        }
        let count = Set(sources.flatMap { $0.marks.map(\.url) }).count
        if let added, added > 0 { return "\(added.formatted()) from your file are in. \(count.formatted()) more found in \(sources.map(\.browser).formatted(.list(type: .and)))." }
        return "\(count.formatted()) found in \(sources.map(\.browser).formatted(.list(type: .and))). Any you have already are left out."
    }

    /// Read off the main thread, as the Library does: a big Chrome file held the guide up.
    func look() async {
        guard sources == nil else { return }
        let found = await Task.detached(priority: .userInitiated) {
            BookmarkImport.chromeLikeFiles.compactMap { source -> Source? in
                guard let data = try? Data(contentsOf: source.file) else { return nil }
                let marks = BookmarkImport.chrome(data)
                return marks.isEmpty ? nil : Source(browser: source.browser, marks: marks)
            }
        }.value
        let apps = ["Google Chrome": "com.google.Chrome", "Microsoft Edge": "com.microsoft.edgemac", "Brave": "com.brave.Browser"]
        icons = found.compactMap { apps[$0.browser] }.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        sources = found
        if wanted { wanted = false; beamUp() }
    }

    func beamUp() {
        guard !beamed, !isBeaming else { return }
        guard let sources else { wanted = true; return }
        guard !sources.isEmpty else { return }
        beamed = true
        bring(sources.flatMap(\.marks))
    }

    /// A moment for the beam, then they're in. (None with Reduce Motion.)
    private func bring(_ marks: [ImportedBookmark]) {
        isBeaming = true
        problem = nil
        Task {
            if !Motion.guideStill { try? await Task.sleep(for: .seconds(0.9)) }
            // Into the profile you're using (it always went to Personal's).
            let new = (MenuFiller.front?.space.bookmarks ?? .shared).importing(marks)
            withAnimation(Motion.guideSpring) {
                added = (added ?? 0) + new
                isBeaming = false
            }
        }
    }

    /// The bookmarks file any browser exports.
    func chooseFile() {
        SetupGuide.chooseBookmarksFile { [weak self] url in
            guard let self, !self.isBeaming else { return }
            self.isBeaming = true
            self.problem = nil
            Task {
                let marks = await Task.detached(priority: .userInitiated) { () -> [ImportedBookmark]? in
                    guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { return nil }
                    return BookmarkImport.html(text)
                }.value
                self.isBeaming = false
                if let marks, !marks.isEmpty { self.bring(marks) } else {
                    self.problem = marks == nil ? "Ufolio couldn’t read that file." : "Ufolio didn’t find any bookmarks in that file."
                }
            }
        }
    }
}

// MARK: Pieces

/// One page: its picture, headline and line, then what to choose.
private struct GuidePage<Picture: View, Content: View>: View {
    /// The headline in pieces; the `true` ones in the website's green.
    let title: [(String, Bool)]
    let detail: String
    @ViewBuilder let picture: Picture
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: Design.Space.l) {
            picture
            VStack(spacing: Design.Space.s) {
                GuideHeadline(pieces: title)
                Text(detail)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content.padding(.top, Design.Space.xxs)
        }
        .padding(.horizontal, 40)
        .environment(\.colorScheme, .dark)
    }
}

/// The app icon's saucer, embossed as on the start page's wallpaper and at the head of Force Field's slide-out
/// (EmbossedSaucer), over the same soft halo. Lit: bright silver, as Force Field's is when it's on.
private struct GuideSaucer: View {
    let lit: Bool
    var tilt: Double = 0
    var ticked = false

    static let side: CGFloat = 150

    var body: some View {
        ZStack {
            Circle()
                .fill(SlideOut.aurora)
                .frame(width: 150, height: 150)
                .blur(radius: 38)
                .opacity(lit ? 0.5 : 0.22)
            if let picture = lit ? EmbossedSaucer.darkLit : EmbossedSaucer.dark {
                Image(decorative: picture, scale: 1).resizable().interpolation(.high)
                    .frame(width: Self.side, height: Self.side)
                    .shadow(color: .black.opacity(0.5), radius: 5, y: 3)
                    .rotationEffect(.degrees(tilt))
            }
            if ticked {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, GuideHeadline.green)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .offset(x: 58, y: -50)
            }
        }
        // Not drawn into one picture: that cut the halo's glow off square at the frame's edges.
        .frame(width: 200, height: Self.side)
        .accessibilityHidden(true)
    }
}

/// The embossed saucer, lifting a bookmark up its beam, over the browsers it comes from.
private struct BeamPicture: View {
    let icons: [NSImage]
    let beaming: Bool
    let done: Bool

    /// The beam's foot, and the saucer's disc, below the picture's middle (the icon's own 256 square: IconSaucer).
    private static let foot = GuideSaucer.side * (202 - 128) / 256
    private static let disc = GuideSaucer.side * (122 - 128) / 256

    var body: some View {
        VStack(spacing: Design.Space.s) {
            ZStack {
                // Lit once they're aboard.
                GuideSaucer(lit: done)
                // Waiting at the beam's foot, then taken up into the saucer. Outside the saucer's drawing group, so it can move.
                Image(systemName: "star.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                    .scaleEffect(beaming ? 0.5 : 1)
                    .offset(y: beaming ? Self.disc : Self.foot)
                    .opacity(beaming || done ? 0 : 1)
                    .animation(Motion.guideStill ? nil : .easeIn(duration: 0.85), value: beaming)
            }
            .animation(Motion.guideSpring, value: done)
            if !icons.isEmpty {
                HStack(spacing: Design.Space.m) {
                    ForEach(Array(icons.enumerated()), id: \.offset) { _, icon in
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 40, height: 40)
                    }
                }
                .opacity(done ? 0.45 : 1)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A line on the last page: what it is, and its button, switch or tick, on the start page's glass.
private struct GuideRow<Control: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: Design.Space.m) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Design.Space.s)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 58)
        .modifier(GuideGlass())
    }
}

/// A small Ufolio window that follows your choices: where its tabs are, whether an advert is there, who it searches with.
private struct GuidePreview: View {
    let side: Bool
    let level: BlockingMode
    let engine: String

    private func tab(_ front: Bool) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white.opacity(front ? 0.26 : 0.1)).frame(height: 13)
    }
    private func line(_ width: CGFloat, _ height: CGFloat = 5, _ light: Double = 0.2) -> some View {
        Capsule().fill(.white.opacity(light)).frame(width: width, height: height)
    }

    var body: some View {
        VStack(spacing: 7) {
            Text("Search with \(engine)")
                .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 210, height: 20)
                .background(RoundedRectangle(cornerRadius: Design.Radius.control(20), style: .continuous).fill(.black.opacity(0.35)))
            if !side { HStack(spacing: 5) { ForEach(0..<4, id: \.self) { tab($0 == 0) } } }
            HStack(spacing: 7) {
                if side {
                    VStack(spacing: 5) { ForEach(0..<4, id: \.self) { tab($0 == 0) } }.frame(width: 92).frame(maxHeight: .infinity, alignment: .top)
                }
                page
            }
        }
        .padding(8)
        .frame(height: 178)
        .modifier(GuideGlass())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview: tabs \(side ? "down the side" : "along the top"), \(level == .off ? "adverts showing" : "adverts stopped"), searching with \(engine)")
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 8) {
            line(150, 9, 0.5)
            line(230)
            if level == .off {
                Text("Advert").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(0.14)))
                    .transition(.opacity)
            }
            line(260)
            line(190)
            // What Strict takes out besides.
            if level != .strict {
                HStack(spacing: 5) { ForEach(0..<3, id: \.self) { _ in Circle().fill(.white.opacity(0.28)).frame(width: 12, height: 12) } }
                    .transition(.opacity)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.black.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// A page's headline, as the website's: heavy white fading a little towards its foot, tracked in, with its green
/// words in the frosted green "Ufolio" has on the site.
/// Also the Vault door's headline.
struct GuideHeadline: View {
    let pieces: [(String, Bool)]
    init(pieces: [(String, Bool)]) { self.pieces = pieces }
    /// The start page's greeting's.
    private let size: CGFloat = 32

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
            .tracking(-0.8)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(pieces.map(\.0).joined().replacingOccurrences(of: "\n", with: " "))
            .accessibilityAddTraits(.isHeader)
    }
}

/// The setup guide's cards: clear Liquid Glass over its wallpaper on macOS 26 (the owner's choice for the guide), flat
/// frosted glass on 15. Seen once, and never over a page, so it costs browsing nothing.
private struct GuideGlass: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Design.Radius.tile, style: .continuous)
        if #available(macOS 26.0, *) {
            // Clear glass: the regular kind frosts over the saucers behind it.
            content.background(shape.fill(Color.white.opacity(0.06)))
                .glassEffect(.clear, in: shape).modifier(LitEdge(shape: shape))
        } else {
            content
                .background(shape.fill(Color.white.opacity(0.06)))
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
        }
    }
}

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

    /// Shows the guide if Ufolio hasn't been set up on this Mac yet (or UFOLIO_SETUP_TEST=1).
    static func showIfNeeded() {
        let asked = TestHooks.value("UFOLIO_SETUP_TEST") == "1"
        guard asked || !Prefs.bool(Prefs.hasOnboarded) else { return }
        show()
    }

    static func show() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let host = NSHostingView(rootView: SetupGuideView(onDone: { close() }).brandTint())
        let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 640),
                            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        made.titlebarAppearsTransparent = true
        made.titleVisibility = .hidden
        made.title = "Set Up Ufolio"
        made.isMovableByWindowBackground = true
        made.isReleasedWhenClosed = false
        made.appearance = NSAppearance(named: .darkAqua)   // the night sky, in Day and Night alike
        made.contentView = host
        let browsers = NSApp.windows.filter { $0.windowController is BrowserWindowController && $0.isVisible }
        window = made
        browsers.forEach(cover)
        // Over the browser window, and kept above it (it moves with it).
        if let parent = browsers.first(where: \.isMainWindow) ?? browsers.first {
            made.setFrameOrigin(NSPoint(x: parent.frame.midX - made.frame.width / 2,
                                        y: parent.frame.midY - made.frame.height / 2))
            parent.addChildWindow(made, ordered: .above)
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
        // Closed with its close button: count it as set up (the answers so far are kept).
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: made, queue: .main) { _ in
            MainActor.assumeIsolated {
                UserDefaults.standard.set(true, forKey: Prefs.hasOnboarded)
                made.parent?.removeChildWindow(made)
                if let keyWatch { NotificationCenter.default.removeObserver(keyWatch) }
                keyWatch = nil
                window = nil
                uncoverAll()
            }
        }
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
        Motion.animate(Motion.standard) { frost.animator().alphaValue = 1 }
    }

    /// The guide is done: the frost fades and Ufolio is yours.
    private static func uncoverAll() {
        let leaving = covers
        covers = []
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Motion.reduced ? 0 : Motion.standard
            leaving.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: {
            MainActor.assumeIsolated { leaving.forEach { $0.removeFromSuperview() } }
        })
    }

    fileprivate static func close() {
        UserDefaults.standard.set(true, forKey: Prefs.hasOnboarded)
        guard let window else { return }
        Motion.fadeOut(window) { window.close() }
    }
}

// MARK: The steps

private struct SetupGuideView: View {
    enum Step: Int, CaseIterable { case welcome, bookmarks, search, forceField, look, defaultBrowser, done }

    let onDone: () -> Void
    @State private var step: Step = .welcome
    @State private var forward = true

    @AppStorage(Prefs.searchEngine) private var engine = SearchEngine.google.rawValue
    @AppStorage(Prefs.blockingMode) private var blocking = BlockingMode.strict.rawValue
    @AppStorage(Prefs.tabLayout) private var layout = TabLayout.top.rawValue
    @AppStorage(Prefs.appearance) private var appearance = "automatic"
    @State private var isDefault = DefaultBrowser.isDefault
    @State private var imported: [String: Int] = [:]
    @State private var importMessage: String?

    private var still: Bool { Motion.reduced }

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
            footer
        }
        .frame(width: 680, height: 640)
        .background(SetupSky())
        .foregroundStyle(.white)
    }

    // MARK: Pages

    @ViewBuilder private func page(_ step: Step) -> some View {
        switch step {
        case .welcome:
            StepPage(title: nil, detail: "A fast, private browser from another planet. Let’s get you set up: it takes about a minute.", pictureHeight: 350) {
                VStack(spacing: 0) {
                    Mothership().frame(height: 290)
                    AlienTitle(text: "Ufolio", size: 54)
                }
            } extra: {
                EmptyView()
            }
        case .bookmarks:
            StepPage(title: "Bring your bookmarks", detail: "Ufolio can beam up your bookmarks from another browser. Nothing else is taken, and nothing leaves your Mac.") {
                BeamUp(symbol: "star.fill")
            } extra: {
                bookmarkChoices
            }
        case .search:
            StepPage(title: "Choose your search engine", detail: "Used when you type something that isn’t an address. You can change it in Settings at any time.", pictureHeight: 150) {
                Mothership()
            } extra: {
                Choices(selection: $engine, options: SearchEngine.allCases.map { ($0.rawValue, $0.name, nil) })
            }
        case .forceField:
            StepPage(title: "Switch on Force Field", detail: "Ufolio’s beam blocks ads and trackers before they load, so pages are faster and nobody follows you about.", pictureHeight: 160) {
                GuardIllustration(on: blocking != BlockingMode.off.rawValue, blocked: 0)
            } extra: {
                Choices(selection: $blocking, options: [BlockingMode.standard, .strict].map { ($0.rawValue, $0.label, $0.detail) })
            }
        case .look:
            StepPage(title: "Make it yours", detail: "Tabs along the top, as in Safari, or down the side, with room for many.", pictureHeight: 160) {
                HStack(spacing: Design.Space.l) {
                    LayoutPicture(side: false, chosen: layout == TabLayout.top.rawValue) { layout = TabLayout.top.rawValue }
                    LayoutPicture(side: true, chosen: layout == TabLayout.side.rawValue) { layout = TabLayout.side.rawValue }
                }
            } extra: {
                Picker("Appearance", selection: $appearance) {
                    Text("Automatic").tag("automatic")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
            }
        case .defaultBrowser:
            StepPage(title: "Make Ufolio your browser", detail: "Links from Mail, Messages and other apps then open here.") {
                BeamUp(symbol: "link")
            } extra: {
                if isDefault {
                    Label("Ufolio is your default browser", systemImage: "checkmark.circle.fill")
                        .font(.headline).foregroundStyle(.green)
                } else {
                    Button("Use Ufolio as Default Browser") { DefaultBrowser.set { isDefault = DefaultBrowser.isDefault } }
                        .buttonStyle(GuideButtonStyle(prominent: false))
                        .frame(width: 280)
                }
            }
        case .done:
            StepPage(title: "Ready for lift-off", detail: "Everything here can be changed in Settings, and this guide is in Settings › General if you’d like it again.", pictureHeight: 300) {
                Mothership()
            } extra: {
                EmptyView()
            }
        }
    }

    private var bookmarkChoices: some View {
        let sources = BookmarkImport.chromeLikeFiles
        return VStack(spacing: Design.Space.s) {
            if sources.isEmpty {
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
                                .font(.callout).foregroundStyle(.green)
                        }
                    }
                }
                .buttonStyle(GuideButtonStyle(prominent: false))
                .disabled(imported[source.browser] != nil)
            }
            if let importMessage {
                Text(importMessage).font(.callout).foregroundStyle(.orange)
            }
        }
        .frame(width: 340)
    }

    private func importBookmarks(from source: (browser: String, file: URL)) {
        guard let data = try? Data(contentsOf: source.file) else {
            importMessage = "Ufolio couldn’t read \(source.browser)’s bookmarks."
            return
        }
        let added = BookmarkStore.shared.importing(BookmarkImport.chrome(data))
        withAnimation(Motion.spring) { imported[source.browser] = added }
    }

    // MARK: Back, the dots and Continue

    private var footer: some View {
        HStack {
            Button("Back") { go(by: -1) }
                .buttonStyle(GuideButtonStyle(prominent: false))
                .frame(width: 110)
                .opacity(step == .welcome ? 0 : 1)
                .disabled(step == .welcome)
            Spacer()
            HStack(spacing: 7) {
                ForEach(Step.allCases, id: \.self) { s in
                    Capsule()
                        .fill(s == step ? Color.green : Color.white.opacity(0.25))
                        .frame(width: s == step ? 18 : 7, height: 7)
                }
            }
            .animation(Motion.spring, value: step)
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
        .padding(.horizontal, 28)
        .padding(.bottom, 24)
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
    let title: String?
    let detail: String
    /// Smaller on pages with a list to choose from, so it all fits.
    var pictureHeight: CGFloat = 220
    @ViewBuilder let picture: Picture
    @ViewBuilder let extra: Extra

    var body: some View {
        VStack(spacing: Design.Space.l) {
            Spacer(minLength: 16)
            picture.frame(height: pictureHeight)
            VStack(spacing: Design.Space.s) {
                if let title { Text(title).font(.system(size: 26, weight: .bold, design: .rounded)) }
                Text(detail)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.72))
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
    @Binding var selection: String
    let options: [(id: String, title: String, detail: String?)]

    var body: some View {
        VStack(spacing: 6) {
            ForEach(options, id: \.id) { option in
                Button { withAnimation(Motion.spring) { selection = option.id } } label: {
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
                            .foregroundStyle(selection == option.id ? Color.green : .white.opacity(0.3))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, option.detail == nil ? 7 : 9)
                    .background(RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous)
                        .fill(.white.opacity(selection == option.id ? 0.14 : 0.06)))
                    .contentShape(Rectangle())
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
    @State private var lifted = false

    var body: some View {
        ZStack {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.yellow)
                .shadow(color: .yellow.opacity(0.6), radius: 8)
                .offset(y: lifted ? 40 : 64)
            SaucerArt().frame(width: 190, height: 190).offset(y: -30)
        }
        .frame(height: 200)
        .onAppear {
            guard !Motion.reduced else { lifted = true; return }
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { lifted = true }
        }
        .accessibilityHidden(true)
    }
}

/// A tiny browser window with its tabs along the top or down the side, to pick.
private struct LayoutPicture: View {
    let side: Bool
    let chosen: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(spacing: Design.Space.s) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.1))
                    if side {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(0..<5, id: \.self) { i in
                                Capsule().fill(.white.opacity(i == 1 ? 0.55 : 0.25)).frame(width: 40, height: 7)
                            }
                        }
                        .padding(10).padding(.top, 8)
                    } else {
                        HStack(spacing: 5) {
                            ForEach(0..<4, id: \.self) { i in
                                Capsule().fill(.white.opacity(i == 1 ? 0.55 : 0.25)).frame(width: 34, height: 7)
                            }
                        }
                        .padding(10)
                    }
                }
                .frame(width: 180, height: 120)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(chosen ? Color.green : .white.opacity(0.15), lineWidth: chosen ? 2.5 : 1))
                Text(side ? "Vertical" : "Original").font(.callout.weight(.medium))
            }
        }
        .buttonStyle(.pop)
        .accessibilityLabel(side ? "Tabs down the side" : "Tabs along the top")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The guide's buttons: green capsules to go on, frosted ones for everything else.
private struct GuideButtonStyle: ButtonStyle {
    let prominent: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(prominent ? .semibold : .regular))
            .foregroundStyle(prominent ? Color(nsColor: Brand.onAccent) : .white)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(Capsule().fill(prominent ? AnyShapeStyle(Color(nsColor: Brand.accent).opacity(hovering ? 0.9 : 1))
                                                 : AnyShapeStyle(Color.white.opacity(hovering ? 0.18 : 0.1))))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.96 : 1)
            .animation(Motion.hover, value: configuration.isPressed)
            .animation(Motion.hover, value: hovering)
            .onHover { hovering = $0 }
    }
}

/// The guide's backdrop: deep space with a violet glow and a scatter of stars.
private struct SetupSky: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.16, green: 0.10, blue: 0.36), GuardPalette.night],
                           startPoint: .top, endPoint: .bottom)
            EllipticalGradient(colors: [GuardPalette.violet.opacity(0.3), .clear],
                               center: .init(x: 0.5, y: 0.3), startRadiusFraction: 0, endRadiusFraction: 0.6)
            Canvas { ctx, size in
                for i in 0..<60 {
                    let d = Double(i)
                    let x = (d * 0.618).truncatingRemainder(dividingBy: 1) * size.width
                    let y = (d * 0.377 + 0.05).truncatingRemainder(dividingBy: 1) * size.height
                    let r = 0.5 + (d * 0.29).truncatingRemainder(dividingBy: 1.1)
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)),
                             with: .color(.white.opacity(0.25 + (d * 0.13).truncatingRemainder(dividingBy: 0.5))))
                }
            }
        }
        .ignoresSafeArea()
    }
}


/// The frost over a browser window while the Setup Guide is open: Ufolio blurred behind it, and
/// every click and scroll stopped (a click brings the guide forward). Solid with Reduce
/// Transparency, as the system does for any frosted view.
@MainActor
private final class GuideCover: NSVisualEffectView {
    var onClick: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .fullScreenUI
        blendingMode = .withinWindow
        state = .active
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

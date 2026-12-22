import AVFoundation
import AppKit
import SwiftUI

/// The frosted bar that asks whether a site may use your camera, microphone or location: Liquid Glass
/// floating over the top of the page (the page never moves under it). It belongs to its tab: the
/// window shows it only while that tab is in front.
@MainActor
final class PermissionBarHost {
    struct Request: Equatable {
        let id = UUID()
        let requester: PermissionRequester
        let kinds: Set<PermissionKind>
        /// The kinds macOS won't let Ufolio use: the bar says so, and offers System Settings.
        let systemDenied: Set<PermissionKind>

        static func == (a: Request, b: Request) -> Bool { a.id == b.id }
    }

    final class Model: ObservableObject {
        @Published var shown: Request?
    }

    /// Allow or Don't Allow, and whether to remember it.
    var onAnswer: (_ allow: Bool, _ remember: Bool) -> Void = { _, _ in }

    private weak var container: NSView?
    private var host: NSView?
    private let model = Model()

    private var leading: NSLayoutConstraint?, trailing: NSLayoutConstraint?
    private var left: CGFloat = 0, right: CGFloat = 0

    init(in container: NSView) { self.container = container }

    /// How much of each side a panel has: the bar keeps to the page (it covered the panel's heading).
    func keepClear(left: CGFloat, right: CGFloat) {
        self.left = left
        self.right = right
        leading?.constant = left + Design.Space.s
        trailing?.constant = -(right + Design.Space.s)
    }

    func show(_ requester: PermissionRequester, kinds: Set<PermissionKind>) {
        // The same request again (the tab came back to the front): keep the bar, and its click guard.
        // Unless macOS's answer changed meanwhile: the bar would still say (or not say) it's blocked.
        let systemDenied = Self.macDenied(kinds)
        if let shown = model.shown, shown.requester == requester, shown.kinds == kinds, shown.systemDenied == systemDenied { return }
        let request = Request(requester: requester, kinds: kinds, systemDenied: systemDenied)
        attach()
        model.shown = request
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: PermissionWording.sentence(for: request).plain,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private var hides = 0
    func hide() {
        guard model.shown != nil else { return }
        model.shown = nil
        hides += 1
        let hide = hides
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in   // gone once it has slid away
            // The latest hide's own: an earlier one's took the bar away mid-slide.
            guard let self, self.model.shown == nil, self.hides == hide else { return }
            self.host?.removeFromSuperview()
            self.host = nil
        }
    }

    /// The kinds macOS won't let Ufolio use (System Settings › Privacy & Security).
    static func macDenied(_ kinds: Set<PermissionKind>) -> Set<PermissionKind> {
        kinds.filter { kind in
            if kind == .location { return LocationService.macDenied }
            let status = AVCaptureDevice.authorizationStatus(for: kind == .camera ? .video : .audio)
            return status == .denied || status == .restricted
        }
    }

    private func attach() {
        guard let container else { return }
        if let host {
            container.addSubview(host, positioned: .above, relativeTo: nil)   // above a page added since
            return
        }
        let view = NSHostingView(rootView: PermissionBarView(
            model: model,
            onAnswer: { [weak self] allow, remember in self?.onAnswer(allow, remember) },
            onOpenSettings: { [weak self] kinds in
                let pane = kinds.contains(.camera) ? "Privacy_Camera" : kinds.contains(.microphone) ? "Privacy_Microphone" : "Privacy_LocationServices"
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                    NSWorkspace.shared.open(url)
                }
                self?.onAnswer(false, false)
            }).brandTint())
        view.sizingOptions = [.intrinsicContentSize]
        view.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        let leading = view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: left + Design.Space.s)
        let trailing = view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -(right + Design.Space.s))
        self.leading = leading
        self.trailing = trailing
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: Design.Space.s),
            leading, trailing,
        ])
        host = view
    }
}

/// The bar's words, in one place: what the bar shows and what VoiceOver says.
enum PermissionWording {
    struct Sentence {
        let site: String
        let rest: String
        var plain: String { site + rest }
    }

    static func things(_ kinds: Set<PermissionKind>) -> String {
        switch (kinds.contains(.camera), kinds.contains(.microphone)) {
        case (true, true): "camera and microphone"
        case (true, false): "camera"
        case (false, true): "microphone"
        case (false, false): "location"
        }
    }

    static func sentence(for request: PermissionBarHost.Request) -> Sentence {
        if !request.systemDenied.isEmpty {
            return Sentence(site: "Ufolio",
                            rest: " isn’t allowed to use your \(things(request.systemDenied)). Turn it on in System Settings › Privacy & Security.")
        }
        let embedded = request.requester.topName.map { " (in \($0))" } ?? ""
        return Sentence(site: request.requester.frameName,
                        rest: "\(embedded) wants to use your \(things(request.kinds))")
    }

    static func symbols(_ kinds: Set<PermissionKind>) -> [String] {
        PermissionKind.allCases.filter(kinds.contains).map { $0 == .camera ? "video.fill" : $0 == .microphone ? "mic.fill" : "location.fill" }
    }
}

private struct PermissionBarView: View {
    @ObservedObject var model: PermissionBarHost.Model
    let onAnswer: (Bool, Bool) -> Void
    let onOpenSettings: (Set<PermissionKind>) -> Void

    var body: some View {
        // The bar drops in from the toolbar and lifts away again (only a fade with Reduce Motion).
        VStack(spacing: 0) {
            if let request = model.shown {
                // A card sliding away answers nothing: its buttons answered whatever request came next (checked as you
                // click, as a removed view keeps the last modifiers it had).
                PermissionBarCard(request: request,
                                  onAnswer: { allow, remember in if model.shown?.id == request.id { onAnswer(allow, remember) } },
                                  onOpenSettings: { kinds in if model.shown?.id == request.id { onOpenSettings(kinds) } })
                    .id(request.id)
                    .transition(Motion.reduced ? .opacity : .asymmetric(
                        insertion: .move(edge: .top).combined(with: .scale(scale: 0.97, anchor: .top)).combined(with: .opacity),
                        removal: .move(edge: .top).combined(with: .opacity)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .animation(Motion.reduced ? .easeOut(duration: 0.2) : .spring(response: 0.34, dampingFraction: 0.86),
                   value: model.shown?.id)
    }
}

private struct PermissionBarCard: View {
    let request: PermissionBarHost.Request
    let onAnswer: (Bool, Bool) -> Void
    let onOpenSettings: (Set<PermissionKind>) -> Void

    @State private var remember = true
    /// A page can't time the bar under your click: the buttons wait this long before they listen.
    @State private var shownAt = ProcessInfo.processInfo.systemUptime   // not the clock: set back, it left the buttons dead
    private static let clickGuard: TimeInterval = 0.4
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Design.Radius.panel, style: .continuous) }
    private var denied: Bool { !request.systemDenied.isEmpty }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Design.Space.m) {
                message
                Spacer(minLength: Design.Space.l)
                controls
            }
            VStack(alignment: .leading, spacing: Design.Space.s) {
                message
                HStack(spacing: Design.Space.m) {
                    Spacer(minLength: 0)
                    controls
                }
            }
        }
        .padding(.horizontal, Design.Space.l)
        .padding(.vertical, Design.Space.m)
        .frame(maxWidth: .infinity)
        .modifier(GlassSurface(shape: shape))
        .onAppear { shownAt = ProcessInfo.processInfo.systemUptime }
        .onExitCommand { answer(allow: false, remember: false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(PermissionWording.sentence(for: request).plain)
    }

    private var message: some View {
        HStack(spacing: Design.Space.m) {
            HStack(spacing: 3) {
                ForEach(PermissionWording.symbols(denied ? request.systemDenied : request.kinds), id: \.self) {
                    Image(systemName: $0)
                }
            }
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(denied ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .accessibilityHidden(true)
            let sentence = PermissionWording.sentence(for: request)
            Text("\(Text(sentence.site).fontWeight(.semibold))\(sentence.rest)")
                .font(.body)
                // Never cut short: the end of a host is the part that says which site is really asking.
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: Design.Space.s) {
            if !denied {
                Toggle("Remember for this site", isOn: $remember)
                    .toggleStyle(.checkbox)
                    .fixedSize()
                    .padding(.trailing, Design.Space.xs)
            }
            Button("Don’t Allow") { answer(allow: false, remember: remember && !denied) }
                .fixedSize()
            if denied {
                Button("Open System Settings") { guarded { onOpenSettings(request.systemDenied) } }
                    .buttonStyle(UfolioButtonStyle(prominent: true))
                    .fixedSize()
            } else {
                Button("Allow") { answer(allow: true, remember: remember) }
                    .buttonStyle(UfolioButtonStyle(prominent: true))
                    .fixedSize()
            }
        }
        .controlSize(.regular)
    }

    private func answer(allow: Bool, remember: Bool) {
        guarded { onAnswer(allow, remember) }
    }

    private func guarded(_ action: () -> Void) {
        guard ProcessInfo.processInfo.systemUptime - shownAt >= Self.clickGuard else { return }
        action()
    }
}

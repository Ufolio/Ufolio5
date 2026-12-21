import AppKit
import Combine
import SwiftUI

/// The minimum-version gate in a browser window: the three-day warning as a bar under the
/// toolbar, then a screen over the window's pages until Ufolio is updated.
@MainActor
final class UpdateGatePresenter {
    private weak var window: NSWindow?
    private var bar: NSTitlebarAccessoryViewController?
    private var cover: NSView?
    private var watch: AnyCancellable?

    init(window: NSWindow) {
        self.window = window
        watch = UpdateGate.shared.$state.combineLatest(UpdateGate.shared.$bannerClosed)
            .receive(on: RunLoop.main)
            .sink { [weak self] state, closed in self?.show(state, bannerClosed: closed) }
    }

    private func show(_ state: UpdateGate.State, bannerClosed: Bool) {
        guard let window else { return }
        var warning = false
        if case .warning = state { warning = !bannerClosed }
        if warning, bar == nil {
            let accessory = NSTitlebarAccessoryViewController()
            accessory.view = NSHostingView(rootView: UpdateGateBanner().brandTint())
            accessory.view.frame.size = NSSize(width: 800, height: 52)
            accessory.layoutAttribute = .bottom
            window.addTitlebarAccessoryViewController(accessory)
            bar = accessory
        } else if !warning, let accessory = bar,
                  let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
            window.removeTitlebarAccessoryViewController(at: index)
            bar = nil
        }
        if state == .blocked, cover == nil, let content = window.contentView {
            let screen = NSHostingView(rootView: UpdateGateScreen().brandTint())
            screen.frame = content.bounds
            screen.autoresizingMask = [.width, .height]
            content.addSubview(screen)   // on top of the pages: they can't be seen or used
            cover = screen
            // Nor typed into: the page under the screen kept the keyboard, so what you typed still reached it.
            if let responder = window.firstResponder as? NSView, responder.isDescendant(of: content), !responder.isDescendant(of: screen) {
                window.makeFirstResponder(nil)
            }
        } else if state != .blocked {
            cover?.removeFromSuperview()
            cover = nil
        }
    }
}

/// The three-day warning, under the toolbar.
private struct UpdateGateBanner: View {
    @ObservedObject private var gate = UpdateGate.shared

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 22))
                .foregroundStyle(Brand.ink)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("This version of Ufolio needs updating")
                    .font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(detail)   // a longer problem is cut short in the bar: all of it on hover
            }
            Spacer(minLength: 12)
            if gate.updating {
                // Said aloud: VoiceOver met an unnamed "progress indicator" where Update Now had been.
                ProgressView().controlSize(.small).accessibilityLabel("Updating Ufolio")
            } else {
                Button("Update Now") { Task { await gate.updateNow() } }.buttonStyle(UfolioButtonStyle(prominent: true))
            }
            Button { gate.bannerClosed = true } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.secondary)
            }
            .buttonStyle(.pop)
            .help("Close")   // an icon on its own: it said nothing on hover
            .accessibilityLabel("Close")
            .accessibilityHint("Reminds you next time Ufolio opens")
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var detail: String {
        if let problem = gate.updateProblem { return problem }
        guard case .warning(let until) = gate.state else { return "" }
        return "Update by \(UpdateGate.deadlineText(until)) to keep using Ufolio. It takes a moment, and your tabs come back."
    }
}

/// After the grace period: covers the pages until Ufolio is updated.
private struct UpdateGateScreen: View {
    @ObservedObject private var gate = UpdateGate.shared
    @ObservedObject private var updater = Updater.shared

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)   // takes every click and scroll meant for the pages
            VStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                Text("Time to update Ufolio")
                    .font(.system(size: 20, weight: .semibold))
                Text("This version is too old to keep using safely. Update to carry on: it only takes a moment, and your tabs come back.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem = gate.updateProblem {
                    Text(problem)
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case .downloading(_, let progress) = updater.state {
                    // Named, as the bar's spinner is: VoiceOver read an unnamed "progress indicator".
                    ProgressView(value: progress).frame(width: 220).accessibilityLabel("Downloading the update")
                }
                HStack(spacing: 10) {
                    Button("Quit") { NSApp.terminate(nil) }
                    if gate.updateProblem != nil {
                        // The updater can't do it here (not in Applications, say): the website can.
                        Button("Download from Website") { NSWorkspace.shared.open(UpdateGate.releasesPage) }
                    }
                    Button(gate.updateProblem == nil ? "Update Now" : "Try Again") { Task { await gate.updateNow() } }
                        .buttonStyle(UfolioButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
                        .disabled(gate.updating)
                }
                .controlSize(.large)
                .padding(.top, 4)
            }
            .padding(28)
            .frame(width: 400)
            .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: Design.Radius.panel, style: .continuous)))
            .frostShadow(0.18, radius: 24, y: 8)
        }
    }
}

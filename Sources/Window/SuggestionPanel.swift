import AppKit
import SwiftUI

/// What the live search results look for: everything, or one place only (chosen with the buttons along the top, or Tab).
enum SuggestionScope: String, CaseIterable, Identifiable {
    case all, tabs, history, bookmarks, vault
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .tabs: "Tabs"
        case .history: "History"
        case .bookmarks: "Bookmarks"
        case .vault: "The Vault"
        }
    }
    var symbol: String {
        switch self {
        case .all: "magnifyingglass"
        case .tabs: "square.on.square"
        case .history: "clock"
        case .bookmarks: "star"
        case .vault: "lock"
        }
    }
}

/// Searching one site straight from the list (its own search page, as if you'd searched there).
struct SiteSearch: Identifiable {
    let name: String
    let symbol: String
    let template: String
    var id: String { name }
    func url(_ q: String) -> URL? {
        guard let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) else { return nil }
        return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
    }
    static let all = [
        SiteSearch(name: "Wikipedia", symbol: "book", template: "https://en.wikipedia.org/w/index.php?search=%s"),
        SiteSearch(name: "YouTube", symbol: "play.rectangle", template: "https://www.youtube.com/results?search_query=%s"),
    ]
}

/// What the preview beside the list shows: the row you're on.
struct SuggestionPreview: Equatable {
    var title = ""
    var site = ""
    /// Visits, or what the row does.
    var line = ""
    var favicon: NSImage?
    /// The page as Head Start has it loaded, once it has.
    var picture: NSImage?
    /// The page's own description of itself.
    var summary = ""
    /// An answer worked out on this Mac: shown large instead.
    var answer: String?
    /// The address it's for: a picture that arrives late for another row is dropped.
    var url: URL?

    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.site == b.site && a.line == b.line && a.summary == b.summary && a.answer == b.answer
            && a.url == b.url && a.picture === b.picture && a.favicon === b.favicon
    }
}

@MainActor
final class SuggestionPanelModel: ObservableObject {
    @Published var scope: SuggestionScope = .all
    @Published var query = ""
    @Published var preview = SuggestionPreview()
    var onScope: (SuggestionScope) -> Void = { _ in }
    var onSiteSearch: (URL) -> Void = { _ in }
}

/// The buttons along the top of the list.
struct SuggestionScopeBar: View {
    @ObservedObject var model: SuggestionPanelModel
    var body: some View {
        // Whole names where they fit: the hint goes first, then the symbols (a narrow field cut "Bookmarks" short).
        ViewThatFits(in: .horizontal) {
            row(symbols: true, hint: true)
            row(symbols: true, hint: false)
            row(symbols: false, hint: false)
        }
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity)
    }

    private func row(symbols: Bool, hint: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(SuggestionScope.allCases) { scope in
                Button { model.onScope(scope) } label: {
                    if symbols { Label(scope.title, systemImage: scope.symbol).labelStyle(.titleAndIcon) } else { Text(scope.title) }
                }
                .buttonStyle(UfolioButtonStyle(prominent: model.scope == scope, size: .small))
                .fixedSize()
                .accessibilityAddTraits(model.scope == scope ? .isSelected : [])
            }
            if hint {
                Spacer(minLength: 8)
                Text("Tab ⇥ to change")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Under the list: searching Wikipedia or YouTube for what's typed, straight away.
struct SuggestionSiteSearchBar: View {
    @ObservedObject var model: SuggestionPanelModel
    var body: some View {
        HStack(spacing: 6) {
            ForEach(SiteSearch.all) { site in
                Button { if let url = site.url(model.query) { model.onSiteSearch(url) } } label: {
                    Label("Search \(site.name)", systemImage: site.symbol).labelStyle(.titleAndIcon)
                }
                .buttonStyle(UfolioButtonStyle(size: .small))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(maxHeight: .infinity)
    }
}

/// Beside the list: the row you're on, before you open it. Its picture comes from Head Start, which loads the likely
/// pick ahead anyway, so looking costs nothing more.
struct SuggestionPreviewPane: View {
    @ObservedObject var model: SuggestionPanelModel
    var body: some View {
        let preview = model.preview
        VStack(alignment: .leading, spacing: 8) {
            if let answer = preview.answer {
                Spacer(minLength: 0)
                Text(answer)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .minimumScaleFactor(0.5)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(preview.line).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                Spacer(minLength: 0)
            } else if !preview.title.isEmpty {
                picture(preview)
                HStack(spacing: 6) {
                    if let icon = preview.favicon {
                        Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                            .clipShape(RoundedRectangle(cornerRadius: Design.Radius.favicon, style: .continuous))
                    }
                    Text(preview.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                }
                Text([preview.site, preview.line].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                if !preview.summary.isEmpty {
                    Text(preview.summary).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(4)
                }
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous).fill(.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: Design.Radius.item, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .animation(Motion.contentStill ? nil : .easeOut(duration: 0.15), value: preview.picture != nil)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(preview.answer.map { "Answer: \($0)" } ?? "Preview: \(preview.title)")
    }

    @ViewBuilder private func picture(_ preview: SuggestionPreview) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        ZStack {
            shape.fill(.primary.opacity(0.05))
            if let picture = preview.picture {
                Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            } else if let icon = preview.favicon {
                Image(nsImage: icon).resizable().frame(width: 28, height: 28).opacity(0.5)
            }
        }
        .frame(height: 118)
        .frame(maxWidth: .infinity)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}

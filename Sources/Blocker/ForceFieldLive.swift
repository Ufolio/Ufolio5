import SwiftUI

/// The top of the Force Field card while Force Field isn't guarding this page (lowered for this visit, off for this
/// site, or off everywhere): what's happening and how to change it. While it's on, PageCounts shows instead.
/// (Its "on" layout, and the LIVE badge with it, never showed: the card shows PageCounts then.)
struct LiveCard: View {
    enum State: Equatable { case on, lowered, offHere, offEverywhere }

    /// Not observed: nothing here shows the counts, so it isn't redrawn each time a block is counted.
    let page: PageBlockCount
    let blocked: PageBlockedDomains
    let state: State
    /// Off here because Ufolio turned it off while it fixes a problem with the site (the switch can't turn it on).
    var fixing = false

    var body: some View {
        resting
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .guardCard(radius: 16)
    }

    // MARK: Off or lowered

    private var resting: some View {
        HStack(alignment: .top, spacing: 12) {
            SymbolTile(symbol: state == .lowered ? "shield.lefthalf.filled.slash" : "shield.slash.fill",
                       tint: state == .lowered ? .orange : .gray, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(restingTitle).font(.headline)
                Text(restingDetail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var restingTitle: String {
        switch state {
        case .lowered: "Lowered for this visit"
        case .offHere: "Off for this site"
        case .offEverywhere: "Blocking is off"
        case .on: ""
        }
    }

    private var restingDetail: String {
        switch state {
        case .lowered: "Ads and trackers load until you leave this site. Force Field comes back on by itself."
        case .offHere: fixing ? "Ufolio has turned Force Field off on this site while it fixes a problem here."
                              : "Ads and trackers load here. Turn the switch back on to block them."
        case .offEverywhere: "Ad and tracker blocking are off in Settings › Force Field."
        case .on: ""
        }
    }
}

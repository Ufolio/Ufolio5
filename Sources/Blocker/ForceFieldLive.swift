import SwiftUI

/// The top of the Force Field pop-up: what's being blocked on this page, as it happens. The count, ads against
/// trackers on one bar, and the companies stopped most, each with its share. The numbers roll as they change (at most
/// four times a second, as PageBlockCount gathers them); nothing else moves.
struct LiveCard: View {
    enum State: Equatable { case on, lowered, offHere, offEverywhere }

    @ObservedObject var page: PageBlockCount
    @ObservedObject var blocked: PageBlockedDomains
    let state: State

    static let adColour = Color.orange
    static let trackerColour = Color.indigo

    var body: some View {
        Group {
            if state == .on { live } else { resting }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .guardCard(radius: 16)
    }

    // MARK: On: the page's count, live

    private var live: some View {
        // Grouped by company once per redraw (up to four a second while a page loads): it was done twice.
        let rows = byCompany
        let companies = rows.count, top = Array(rows.prefix(3))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                LiveBadge()
                Text("This page").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                if companies > 0 {
                    Text(companies == 1 ? "1 company" : "\(companies.formatted()) companies")
                        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        .contentTransition(.numericText())
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(page.count.formatted())
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(page.count)))
                Text("blocked")
                    .font(.title3.weight(.medium)).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            // Counted for VoiceOver too: one block read out as "1 ads and trackers blocked".
            .accessibilityLabel(page.count == 1 ? "1 ad or tracker blocked on this page" : "\(page.count.formatted()) ads and trackers blocked on this page")
            if page.count > 0 {
                split
                if !top.isEmpty { topCompanies(top) }
            } else {
                Text("Nothing to block yet. Ads and trackers show up here the moment this page tries to load one.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var trackers: Int { max(0, page.count - page.ads) }
    /// By company, as Blocked on This Page lists them (Google's several addresses are one Google).
    private var byCompany: [BlockedCompany] {
        BlockedCompany.rows(blocked.entries, allowed: []).filter { $0.count > 0 }.sorted { $0.count > $1.count }
    }

    /// Ads against trackers: one bar, split at their shares, with a key under it.
    private var split: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let adShare = page.count > 0 ? CGFloat(page.ads) / CGFloat(page.count) : 0
                let gap: CGFloat = page.ads > 0 && trackers > 0 ? 2 : 0
                HStack(spacing: gap) {
                    if page.ads > 0 { Capsule().fill(Self.adColour.gradient).frame(width: max(6, (geo.size.width - gap) * adShare)) }
                    if trackers > 0 { Capsule().fill(Self.trackerColour.gradient) }
                }
            }
            .frame(height: 8)
            HStack(spacing: 14) {
                key(Self.adColour, page.ads, "ad", "ads")
                key(Self.trackerColour, trackers, "tracker", "trackers")
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(counted(page.ads, "ad")), \(counted(trackers, "tracker"))")   // "1 ads, 1 trackers" before
    }

    private func key(_ colour: Color, _ n: Int, _ one: String, _ many: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(colour).frame(width: 7, height: 7)
            Text("\(n.formatted()) \(n == 1 ? one : many)")
                .font(.subheadline).monospacedDigit()
                .contentTransition(.numericText())
        }
    }

    /// The three companies stopped most, each with a bar for its share of the page's blocking.
    private func topCompanies(_ top: [BlockedCompany]) -> some View {
        let peak = max(1, top.first?.count ?? 1)
        return VStack(spacing: 7) {
            ForEach(top) { entry in
                HStack(spacing: 8) {
                    Text(entry.name)
                        .font(.callout).lineLimit(1).truncationMode(.middle)
                        .frame(width: 150, alignment: .leading)
                    GeometryReader { geo in
                        Capsule().fill(Color.primary.opacity(0.08))
                            .overlay(alignment: .leading) {
                                // Ads when at least half are, as Blocked on This Page decides: with whole-number halves a
                                // company with one ad in two showed as ads there and as trackers here.
                                Capsule().fill((entry.ads * 2 >= entry.count ? Self.adColour : Self.trackerColour).opacity(0.75))
                                    .frame(width: max(5, geo.size.width * CGFloat(entry.count) / CGFloat(peak)))
                            }
                    }
                    .frame(height: 5)
                    Text(entry.count.formatted())
                        .font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
                        .frame(minWidth: 26, alignment: .trailing)
                        .contentTransition(.numericText())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(entry.name): \(entry.count) blocked")
            }
        }
        .padding(.top, 2)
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
        case .offHere: "Ads and trackers load here. Turn the switch back on to block them."
        case .offEverywhere: "Ad and tracker blocking are off in Settings › Force Field."
        case .on: ""
        }
    }
}

/// "Live", in green on a soft green capsule: the count above it is this page's, as it happens.
struct LiveBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(Color.green).frame(width: 6, height: 6)
            Text("LIVE").font(.system(size: 10, weight: .bold)).tracking(0.6)
        }
        .foregroundStyle(Color.green)
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(Capsule().fill(Color.green.opacity(0.14)))
        .accessibilityLabel("Live")
    }
}

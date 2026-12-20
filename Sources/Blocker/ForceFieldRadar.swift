import SwiftUI

/// Who's being stopped on this page, at the foot of Force Field's card: the count, how it splits between ads and
/// trackers, and the companies stopped most, each with a bar for its share. (It took the radar's place.)
struct RadarCard: View {
    @ObservedObject var page: PageBlockCount
    @ObservedObject var blocked: PageBlockedDomains

    /// Companies listed by name; the rest are counted under them.
    private static let listed = 5
    private static let adColour = Color.orange
    private static let trackerColour = Color.green

    private var companies: [BlockedCompany] {
        BlockedCompany.rows(blocked.entries, allowed: []).filter { $0.count > 0 }.sorted { $0.count > $1.count }
    }

    var body: some View {
        let all = companies
        let shown = Array(all.prefix(Self.listed))
        let ads = all.reduce(0) { $0 + $1.ads }
        let total = all.reduce(0) { $0 + $1.count }
        let most = max(shown.first?.count ?? 1, 1)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(page.count.formatted())
                    .font(.system(size: 30, weight: .bold)).tracking(-0.7)
                    .monospacedDigit()
                Text(page.count == 0 ? "Watching this page" : "stopped on this page")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if total > 0 {
                // Ads and trackers, side by side in one line.
                GeometryReader { box in
                    HStack(spacing: 0) {
                        Self.adColour.frame(width: box.size.width * CGFloat(ads) / CGFloat(total))
                        Self.trackerColour
                    }
                }
                .frame(height: 6)
                .clipShape(Capsule())
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(shown) { company in
                        // Ads when at least half are, as Blocked on This Page decides.
                        row(company, share: CGFloat(company.count) / CGFloat(most), ad: company.ads * 2 >= company.count)
                    }
                }
                HStack(spacing: 12) {
                    key(Self.adColour, "Ads")
                    key(Self.trackerColour, "Trackers")
                    Spacer()
                    if all.count > shown.count {
                        Text("+\((all.count - shown.count).formatted()) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .guardCard(radius: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(all, ads: ads, total: total))
    }

    private func row(_ company: BlockedCompany, share: CGFloat, ad: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(company.name).font(.caption).lineLimit(1)
                Spacer()
                Text(company.count.formatted()).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            GeometryReader { box in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(ad ? Self.adColour : Self.trackerColour).frame(width: max(4, box.size.width * share))
                }
            }
            .frame(height: 4)
        }
    }

    private func key(_ colour: Color, _ name: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(colour).frame(width: 8, height: 8)
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func accessibilityText(_ all: [BlockedCompany], ads: Int, total: Int) -> String {
        let names = all.prefix(Self.listed).map { "\($0.name), \($0.count)" }.joined(separator: "; ")
        let split = total > 0 ? ". \(counted(ads, "ad")), \(counted(total - ads, "tracker"))" : ""
        return "\(page.count) blocked on this page" + split + (names.isEmpty ? "" : ". \(names)")
    }
}

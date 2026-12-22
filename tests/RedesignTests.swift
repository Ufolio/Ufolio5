import Foundation

func registerRedesignTests() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    /// `ago` minutes before `start`.
    func page(_ url: String, _ title: String, ago: Double) -> HistoryEntry {
        HistoryEntry(url: URL(string: url)!, title: title, visits: 1, lastVisit: start.addingTimeInterval(-ago * 60))
    }
    let lisbon = [
        page("https://www.google.com/search?q=lisbon", "lisbon flights - Google Search", ago: 1),
        page("https://flights.example/lisbon", "Cheap flights to Lisbon", ago: 5),
        page("https://news.example.org/a", "Budget day", ago: 8),
        page("https://stay.example.net/alfama", "Where to stay in Lisbon | Stay", ago: 20),
        page("https://en.wikipedia.org/wiki/Lisbon", "Lisbon - Wikipedia", ago: 31),
    ]

    test("history trips: pages about one thing are gathered across sites and named for it") {
        let trips = HistoryTrip.trips(in: lisbon)
        expect(trips.count == 2, "a trip and the odd page out (\(trips.map(\.name)))")
        expect(trips.first?.name == "Lisbon" && trips.first?.entries.count == 4 && trips.first?.isTopic == true, "\(trips.first?.name ?? "")")
        expect(trips.first?.summary == "4 pages · 30 minutes", trips.first?.summary ?? "")
        expect(trips.last?.name == "Budget day" && trips.last?.entries.count == 1, "the other stands by itself")
    }

    test("history trips: no page is lost or shown twice") {
        let many = (0..<200).map { page("https://s\($0 % 7).example/\($0)", ["Desk lamps \($0)", "A lamp for the desk", "Oven", "Garden shed ideas", ""][$0 % 5], ago: Double($0) * 3) }
        let shown = HistoryTrip.trips(in: many).flatMap(\.entries).map(\.id)
        expect(shown.count == 200 && Set(shown) == Set(many.map(\.id)), "\(shown.count) shown of 200")
        expect(HistoryTrip.trips(in: [HistoryEntry]()).isEmpty, "none from nothing")
    }

    test("history trips: a long break starts another, and a site's own name isn't a subject") {
        let broken = lisbon.map { e in HistoryEntry(url: e.url, title: e.title, visits: 1, lastVisit: e.lastVisit.addingTimeInterval(e.id.contains("wikipedia") || e.id.contains("stay") ? -7_200 : 0)) }
        expect(!HistoryTrip.trips(in: broken).contains { $0.entries.count >= 3 }, "two pages each side of two hours aren't a trip")
        let paper = (1...4).map { page("https://paper.example/\($0)", "The Morning Gazette: \(["Rain", "Markets", "Rowing", "Chess"][$0 - 1])", ago: Double($0)) }
        let trips = HistoryTrip.trips(in: paper)
        expect(trips.count == 1 && trips[0].name == "paper.example" && !trips[0].isTopic, "\(trips.map(\.name))")
    }

    test("timeline: a day splits at a long break and as morning turns to afternoon, and says so") {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let midnight = utc.startOfDay(for: start)
        func at(_ hour: Double, _ url: String) -> HistoryEntry {
            HistoryEntry(url: URL(string: url)!, title: "", visits: 1, lastVisit: midnight.addingTimeInterval(hour * 3_600))
        }
        let day = [at(12.1, "https://a.example/1"), at(11.9, "https://a.example/2"), at(11.8, "https://b.example/"),
                   at(9, "https://c.example/"), at(2, "https://d.example/")]
        let cards = HistorySitting.sittings(in: day, today: true, calendar: utc)
        expect(cards.map(\.title) == ["This afternoon", "This morning", "Earlier", "Early hours"], "\(cards.map(\.title))")
        expect(cards.map(\.entries.count) == [1, 2, 1, 1] && cards[1].sites == 2, "\(cards.map(\.entries.count))")
        expect(HistorySitting.sittings(in: day, today: false, calendar: utc).first?.title == "Afternoon", "another day's isn't \"this\"")
        let rows = HistoryRow.rows(of: cards)
        expect(rows.count == day.count + cards.count * 2 && Set(rows.map(\.id)).count == rows.count, "each row once, each with its own id")
        expect(HistorySitting.sittings(in: [], today: true).isEmpty, "none from nothing")
    }

    test("history trips: two words most pages share name it together, plurals as one") {
        let lamps = [page("https://a.example/1", "Desk lamps for small rooms", ago: 1), page("https://b.example/2", "The desk lamp, reviewed", ago: 3),
                     page("https://c.example/3", "Desk Lamps | C", ago: 6)]
        expect(HistoryTrip.trips(in: lamps).first?.name.lowercased() == "desk lamps", HistoryTrip.trips(in: lamps).first?.name ?? "")
    }

    test("carry on: only subjects, from the last three days, each once, and none you've hidden") {
        let old = lisbon.map { HistoryEntry(url: URL(string: $0.id + "#")!.appendingPathComponent("old"), title: $0.title, visits: 1, lastVisit: $0.lastVisit.addingTimeInterval(-86_400)) }
        let found = HistoryTrip.unfinished(in: lisbon + old, limit: 3, now: start)
        expect(found.map(\.name) == ["Lisbon"], "\(found.map(\.name))")
        expect(HistoryTrip.unfinished(in: lisbon, limit: 3, now: start.addingTimeInterval(4 * 86_400)).isEmpty, "four days on, it has gone")
        expect(HistoryTrip.unfinished(in: lisbon, limit: 3, now: start, hidden: ["lisbon"]).isEmpty, "hidden")
    }

    test("the vault today: soonest first, only the week ahead, then the worst passwords") {
        let calendar = Calendar.current, now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 15))!
        func item(_ record: VaultItem.Record, _ title: String, _ key: String, in days: Int) -> VaultItem {
            var item = VaultItem(record: record, title: title)
            item.set(key, date: calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)))
            return item
        }
        var trial = item(.trial, "Shop Plus", VaultItem.Key.trialEnds, in: 3)
        trial.set(VaultItem.Key.trialPrice, "£9.99 a month")
        let items = [trial, item(.trial, "Over", VaultItem.Key.trialEnds, in: -1), item(.trial, "Far", VaultItem.Key.trialEnds, in: 20),
                     item(.receipt, "The Shop", VaultItem.Key.returnBy, in: 0), VaultItem(record: .trial, title: "No date")]
        func report(_ host: String, _ issues: [PasswordHealth.Issue]) -> PasswordHealth.Report {
            PasswordHealth.Report(host: host, account: "a", issues: issues, strength: .fair, sharedWith: [], timesBreached: 0)
        }
        let needs = VaultNeed.all(items: items, reports: [report("w.example", [.weak]), report("b.example", [.breached, .weak]), report("o.example", [.old])], now: now)
        expect(needs.map(\.title) == ["Today is the last day to return The Shop", "Shop Plus trial ends in 3 days",
                                      "1 password has been in a data breach", "1 password is easy to guess"], "\(needs.map(\.title))")
        expect(!VaultNeed.all(items: items, reports: [], done: [trial.id], now: now).contains { $0.id == trial.id.uuidString }, "said Done to: not mentioned again")
        expect(needs[1].detail == "Then £9.99 a month", needs[1].detail)
    }

    test("the vault's used lately: newest first, each once, only a few") {
        var list: [String] = []
        for i in 0..<12 { list = VaultLately.adding("\(i)", to: list) }
        list = VaultLately.adding("9", to: list)
        expect(list == ["9", "11", "10", "8", "7", "6", "5", "4"], "\(list)")
    }
}

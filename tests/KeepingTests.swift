import Foundation

/// Boomerang, Trial Alarm and Receipts.
func registerKeepingTests() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/London")!
    func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
    func scratch() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("ufolio-keep-\(UUID().uuidString).json") }
    let now = at(2026, 12, 21, 11)   // a Monday

    test("Boomerang: the times offered are all to come, and never the same twice") {
        // Every hour of a fortnight, so each weekday and the month's end are covered.
        for hour in 0..<(24 * 14) {
            let moment = at(2026, 12, 21).addingTimeInterval(Double(hour) * 3600)
            let choices = BoomerangTimes.choices(now: moment, calendar: calendar)
            expect(choices.allSatisfy { $0.date > moment }, "all to come (\(moment))")
            expect(Set(choices.map(\.date)).count == choices.count, "no two the same (\(moment))")
            for choice in choices where choice.title.hasPrefix("Monday") { expect(calendar.component(.weekday, from: choice.date) == 2, "Monday is a Monday") }
            for choice in choices where choice.title.hasPrefix("Saturday") { expect(calendar.component(.weekday, from: choice.date) == 7, "Saturday is a Saturday") }
        }
        let monday = BoomerangTimes.choices(now: now, calendar: calendar)
        expect(monday.contains { $0.date == at(2026, 12, 28, 9) }, "on a Monday, Monday is next week's")
        expect(monday.contains { $0.title.hasPrefix("This Evening") && $0.date == at(2026, 12, 21, 18) }, "this evening at 18:00")
        expect(!BoomerangTimes.choices(now: at(2026, 12, 21, 22), calendar: calendar).contains { $0.title.hasPrefix("This Evening") }, "not at 10 at night")
        let sunday = BoomerangTimes.choices(now: at(2026, 12, 27, 12), calendar: calendar)
        expect(sunday.contains { $0.title.hasPrefix("Tomorrow") } && !sunday.contains { $0.title.hasPrefix("Monday") }, "on a Sunday, Monday is tomorrow")
    }

    test("Boomerang: what's thrown is kept, in order, and comes due") {
        MainActor.assumeIsolated {
            let file = scratch(); defer { try? FileManager.default.removeItem(at: file) }
            let store = Boomerang(file: file), profile = UUID(), orbit = UUID()
            store.add(URL(string: "https://b.example/late")!, title: "", profile: profile, orbit: nil, due: at(2026, 12, 25, 9), now: now)
            store.add(URL(string: "https://a.example/soon")!, title: " Soon ", profile: profile, orbit: orbit, scrollY: 420, due: at(2026, 12, 22, 9), now: now)
            expect(store.add(URL(string: "file:///etc/hosts")!, title: "x", profile: profile, orbit: nil, due: now) == nil, "web pages only")
            store.flush()
            let again = Boomerang(file: file)
            expect(again.items.map(\.title) == ["Soon", "b.example"], "next back first; a blank title is its site")
            expect(again.items.first?.orbit == orbit && again.items.first?.scrollY == 420, "its Orbit and place")
            expect(again.due(by: at(2026, 12, 22, 8, 59)).isEmpty, "not early")
            expect(again.due(by: at(2026, 12, 24)).map(\.title) == ["Soon"], "late if Ufolio was closed, but back")
            let nowhere = Boomerang(file: URL(fileURLWithPath: "/dev/null/Boomerang.json"))
            expect(nowhere.add(URL(string: "https://a.example/")!, title: "", profile: profile, orbit: nil, due: at(2026, 12, 22), now: now) == nil
                   && nowhere.items.isEmpty, "can't be written down: not thrown")
            let other = UUID()
            again.add(URL(string: "https://work.example/")!, title: "Work", profile: other, orbit: nil, due: at(2026, 12, 23), now: now)
            again.forget(profile: other); again.flush()
            expect(Boomerang(file: file).items.map(\.title) == ["Soon", "b.example"], "a deleted profile's go, the others stay")
            again.remove(again.items[0].id); again.flush()
            expect(Boomerang(file: file).items.count == 1, "gone once it's back")
            try? Data("not json".utf8).write(to: file)
            expect(Boomerang(file: file).items.isEmpty, "a damaged file starts afresh")
            let folder = file.deletingLastPathComponent(), stem = file.deletingPathExtension().lastPathComponent
            let copies = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(stem + ".damaged-") }
            expect(copies.count == 1, "with a copy kept")
            copies.forEach { try? FileManager.default.removeItem(at: folder.appendingPathComponent($0)) }
        }
    }

    test("Dates are read off a page however they're written") {
        func read(_ text: String, dayFirst: Bool = true) -> Date? { RecordDate.read(text, now: now, dayFirst: dayFirst, calendar: calendar) }
        for text in ["12 January 2027", "12th January 2027", "12 Jan 2027", "January 12, 2027", "Jan 12th 2027", "2027-01-12", "Tue 12 January", "12/01/2027", "12-Jan-2027", "the 12th of January"] {
            expect(read(text) == at(2027, 1, 12), "\(text)")
        }
        expect(read("01/12/2027", dayFirst: false) == at(2027, 1, 12), "month first, as the Mac's region has it")
        expect(read("01/25/2027") == at(2027, 1, 25), "only one way makes sense")
        expect(read("31 February 2027") == nil && read("no date, 14 of them") == nil, "not a date")
        expect(read("24 December") == at(2026, 12, 24), "still to come this year")
        expect(read(RecordDate.text(at(2027, 1, 12), calendar: calendar)) == at(2027, 1, 12), "there and back")
    }

    func look(_ text: String, _ url: String = "https://www.shop.example/checkout/thank-you", site: String = "Shop", links: [String] = []) -> PurchaseSpotter.Finding? {
        PurchaseSpotter.look(at: .init(url: URL(string: url)!, siteName: site, text: text, cancelLinks: links.compactMap(URL.init(string:))), now: now, calendar: calendar, dayFirst: true)
    }
    func trial(_ text: String, links: [String] = []) -> PurchaseSpotter.Trial? { if case .trial(let t)? = look(text, links: links) { t } else { nil } }
    func receipt(_ text: String) -> PurchaseSpotter.Receipt? { if case .receipt(let r)? = look(text) { r } else { nil } }

    test("Trial Alarm: a trial that has started, its end, its price and where to cancel") {
        let one = trial("Welcome to Shop Plus!\nYour free trial has started.\nYou won’t be charged until 4 January 2027, then £9.99/month.\nCancel any time.",
                        links: ["https://evil.example/cancel", "https://account.shop.example/cancel"])
        expect(one?.name == "Shop" && one?.ends == at(2027, 1, 4) && one?.price == "£9.99 a month", "\(String(describing: one))")
        expect(one?.cancel?.host == "account.shop.example", "only a link on the same site")
        expect(trial("You're now on a 14-day free trial.")?.ends == at(2027, 1, 4), "counted from today")
        expect(trial("Enjoy your free trial! It's free for 3 months, then $12.50 per month")?.ends == at(2027, 3, 21), "months")
        expect(trial("Your trial ends on 28 December. First payment on 1 January 2027")?.ends == at(2026, 12, 28), "the first that's said")
        expect(trial("Your Premium trial is active") != nil, "no date known: offered, with none made up")
        expect(trial("Your Premium trial is active")?.ends == nil, "none made up")
        expect(trial("Your Disney+ free trial has started")  != nil, "a name with a + in it")
        expect(trial("Your free trial ends in 14 days")?.ends == at(2027, 1, 4), "in 14 days")
        expect(trial("Your trial ends tomorrow")?.ends == at(2026, 12, 22), "tomorrow")
        expect(trial("Your trial is active. You were charged £0.00 on 21 December 2026. You'll be charged £9.99 on 4 January 2027")?.ends == at(2027, 1, 4), "not the day it was taken out")
        expect(trial("Your trial is active. £12.99/month starting 20 January 2027")?.ends == at(2027, 1, 20), "starting")
        expect(trial("Your trial is active, then £7.99 monthly")?.price == "£7.99 a month", "monthly")
        for quiet in ["We'll remind you before your free trial ends", "If you're on a free trial, you can cancel in Settings", "After your trial ends on 4 January 2027 it's £5 a month",
                      "When your free trial has started, you'll get an email", "Start your free trial today. 30 days free, then £5 a month", "Try it: 14-day free trial, cancel any time", "Your trial ended on 1 December 2025", "How free trials work"] {
            expect(look(quiet) == nil, "nothing offered for: \(quiet)")
        }
    }

    test("Receipts: an order that has gone through, its total, number and last day to return it") {
        let one = receipt("Thank you for your order!\nOrder number: 204-5561-X\nSubtotal £35.00\nDelivery £4.99\nOrder total\n£39.99\nReturns accepted within 28 days")
        expect(one?.shop == "Shop" && one?.total == "£39.99" && one?.order == "204-5561-X", "\(String(describing: one))")
        expect(one?.returnDays == 28 && one?.returnBy == at(2027, 1, 18), "28 days from today")
        let two = receipt("Your order has been placed. Order #AB12345. Subtotal: $1,200.00 Total: $1,299.50. Return by 31 January 2027")
        expect(two?.total == "$1,299.50" && two?.order == "AB12345" && two?.returnBy == at(2027, 1, 31) && two?.returnDays == nil, "\(String(describing: two))")
        expect(receipt("Order confirmed\nOrder number 998877")?.returnBy == nil, "no last day made up")
        expect(receipt("Thank you for your order\nTotal (3 items)\n\n£39.99")?.total == "£39.99", "a count and an empty line between")
        expect(receipt("Thank you for your order\nTotal VAT £6.00\nTotal (incl. 20% VAT): £36.00")?.total == "£36.00", "not the VAT")
        expect(receipt("Your order is confirmed\nOrder #2045")?.order == "2045", "a small shop's number isn't a year")
        expect(receipt("Thanks for your order\nConfirmation\nOrder confirmation #W1234567")?.order == "W1234567", "confirmation number")
        expect(receipt("Thank you for your order #12345\nYou have 30 days to return it")?.returnDays == 30, "days to return")
        expect(receipt("Thank you for your order #12345\nRefunds are processed within 14 days")?.returnDays == nil, "how long a refund takes isn't how long you have")
        expect(receipt("Thank you for your order #12345\nReturn by post. Order placed 21 December 2026")?.returnBy == nil, "another sentence's date")
        expect(receipt("Order placed\n21 December 2026\nTotal\n£39.99") != nil, "placed today")
        let both = PurchaseSpotter.Page(url: URL(string: "https://www.shop.example/thanks")!, siteName: "Shop", text: "Thank you for your order #12345. Enjoy your free trial of Plus")
        if case .receipt? = PurchaseSpotter.look(at: both, trials: false, now: now, calendar: calendar, dayFirst: true) {} else { expect(false, "trials turned off: still a receipt") }
        for quiet in ["Order placed\n3 November 2026\nTotal\n£39.99\nOrder # 204-1234567-1234567", "You'll get an email once your order is confirmed. Total £40.00",
                      "Basket\nTotal £40.00\nThanks for shopping with us", "Thank you for your order of service", "Basket total £40.00. Place your order", "Thank you for visiting", "Order by 12 noon for delivery tomorrow. Total £10.00"] {
            expect(look(quiet) == nil, "nothing offered for: \(quiet)")
        }
    }

    test("Trial Alarm and Receipts: only pages that look the part are ever read") {
        func worth(_ url: String, _ title: String = "") -> Bool { PurchaseSpotter.worthReading(URL(string: url)!, title: title) }
        expect(worth("https://shop.example/order/confirmed") && worth("https://a.example/", "Thank you") && worth("https://a.example/trial"), "these are")
        expect(!worth("https://news.example/politics/story", "Today's news") && !worth("http://shop.example/checkout"), "an ordinary or insecure page isn't")
        expect(!worth("https://mail.google.com/mail/u/0/", "Your order confirmation") && !worth("https://outlook.live.com/mail", "Order"), "nor your email")
        // A page of 30,000 characters with nothing to find is gone through quickly.
        let long = String(repeating: "Order your trial today, total value 12 days of £5 returns and more. ", count: 450)
        let start = Date()
        _ = look(long)
        expect(Date().timeIntervalSince(start) < 1.5, "quick on a long page (\(Date().timeIntervalSince(start)) s)")
    }

    test("Reminders: two days before, sooner when it's close, and never after") {
        func time(_ day: Date, _ now: Date) -> Date? { Reminders.time(for: day, now: now, calendar: calendar) }
        expect(time(at(2027, 1, 4), now) == at(2027, 1, 2, 10), "two days before at 10:00")
        expect(time(at(2026, 12, 23), now) == at(2026, 12, 22, 10), "the day before")
        expect(time(at(2026, 12, 22), now) == now, "tomorrow: now")
        expect(time(at(2026, 12, 21), now) == now, "today: now")
        expect(time(at(2026, 12, 20), now) == nil, "over")
        let soon = Reminders.Item(id: UUID(), kind: .returns, name: "Shop", day: at(2026, 12, 22), remind: now)
        expect(Reminders.words(soon, now: now, calendar: calendar).title.hasSuffix("tomorrow"), "tomorrow")
        expect(!Reminders.words(soon, now: now, dated: true, calendar: calendar).title.contains("tomorrow"), "a notification gives the date")
        func sends(_ remind: Date) -> Bool {
            Reminders.sends(.init(id: UUID(), kind: .trial, name: "Shop", day: at(2026, 12, 22), remind: remind), now: now, calendar: calendar)
        }
        expect(sends(at(2026, 12, 22, 10)), "sent on its last day")
        expect(!sends(at(2026, 12, 23, 10)), "never once it's over")
    }

    test("Reminders follow their Vault item, and stay quiet once seen to") {
        MainActor.assumeIsolated {
            let file = scratch(); defer { try? FileManager.default.removeItem(at: file) }
            let store = Reminders(file: file)
            var item = VaultItem(record: .trial, title: "Shop Plus")
            item.set(VaultItem.Key.trialEnds, "4 January 2027")
            item.set(VaultItem.Key.trialCancel, "shop.example/cancel")
            let made = store.follow(item, now: now)
            expect(made?.kind == .trial && made?.link?.absoluteString == "https://shop.example/cancel", "made, with its page")
            store.flush()
            expect(store.landed(item.id) && !store.landed(UUID()), "known to be on disk")
            let nowhere = Reminders(file: URL(fileURLWithPath: "/dev/null/Reminders.json"))
            expect(nowhere.follow(item, now: now) != nil && !nowhere.landed(item.id), "couldn't be written: not said to be saved")
            let disk = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            item.set(VaultItem.Key.trialPrice, "£9.99 a month"); store.follow(item, now: now); store.flush()
            expect(disk.contains("Shop Plus") && !((try? String(contentsOf: file, encoding: .utf8)) ?? "9.99").contains("9.99"), "its price stays in The Vault")
            store.finish(item.id)
            expect(store.follow(item, now: now) == nil && store.next == nil, "seen to: quiet, even as The Vault opens again")
            item.set(VaultItem.Key.trialEnds, "9 January 2027")
            expect(store.follow(item, now: now) != nil, "a new date: reminded again")
            let remind = store.items[0].remind
            expect(store.due(by: remind).count == 1 && store.due(by: remind.addingTimeInterval(-60)).isEmpty, "due at its time")
            store.said(item.id, now: remind)
            expect(store.due(by: remind).isEmpty && store.items[0].remind > remind, "said: again the next day")
            store.tidy(now: at(2027, 1, 9, 12), calendar: calendar)
            expect(store.items.count == 1, "kept all its last day")
            store.tidy(now: at(2027, 1, 10, 12), calendar: calendar)
            expect(store.items.isEmpty, "gone once it's over, however long Ufolio has been open")
            store.follow(item, now: now)
            item.set(VaultItem.Key.trialEnds, ""); store.follow(item, now: now)
            expect(store.items.isEmpty, "no date, no reminder")
            item.set(VaultItem.Key.trialCancel, "javascript:alert(1)")
            expect(item.link == nil, "only a web address is ever opened")
            item.set(VaultItem.Key.trialEnds, "9 January 2027"); store.follow(item, now: now)
            item.fields = []; store.follow(item, now: now)
            expect(store.items.isEmpty, "no longer a trial, no reminder")
        }
    }

    test("Trials and receipts are kept as ordinary Vault items, so an older Ufolio still opens The Vault") {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ufolio-keep-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Vault.useFolder(folder)
        defer { Vault.useFolder(nil); try? FileManager.default.removeItem(at: folder) }
        var item = VaultItem(record: .receipt, title: "Shop")
        item.set(VaultItem.Key.total, "£39.99")
        item.set(VaultItem.Key.returnBy, "18 January 2027")
        expect(item.kind == .other && item.record == .receipt && item.kindTitle == "Receipt", "an ordinary item underneath")
        expect(VaultItem(kind: .other).record == nil && VaultItem(kind: .bank).record == nil, "others aren't mistaken for one")
        expect(VaultItems.save(item), "kept before The Vault is set up")
        _ = try? Vault.setUp(pin: "4827", password: "Correct-Horse-9-Battery")
        expect(Vault.isSetUp, "set up")
        let back = VaultItems.all().first { $0.id == item.id }
        expect(back?.record == .receipt && back?.summary == "£39.99 · Return by 18 January 2027", "moved in with everything else: \(back?.summary ?? "missing")")
        let json = (try? JSONEncoder().encode(item)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        expect(json.contains("\"kind\":\"other\""), "the kind an older Ufolio knows")
    }
}

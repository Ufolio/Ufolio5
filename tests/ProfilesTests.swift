import Foundation

func registerProfilesTests() {
    test("every profile icon has a name VoiceOver can read") {
        for symbol in Profiles.symbols {
            let name = Profiles.symbolName(symbol)
            expect(!name.contains(".") && name.first?.isUppercase == true, "\(symbol) reads as \(name)")
        }
        expect(Profiles.symbolName("graduationcap.fill") == "Graduation Cap", Profiles.symbolName("graduationcap.fill"))
    }
    func fresh() -> UserDefaults {
        let d = UserDefaults(suiteName: "profiles.tests")!
        d.removePersistentDomain(forName: "profiles.tests")
        return d
    }
    test("profiles: Personal is always there, first, and can't be removed") {
        let d = fresh()
        expect(Profiles.all(defaults: d).map(\.name) == ["Personal"], "only Personal at first")
        Profiles.remove(Profiles.personalID, defaults: d)
        expect(Profiles.all(defaults: d).first?.id == Profiles.personalID, "still there")
    }
    test("profiles: added ones keep their name, icon and colour, in order") {
        let d = fresh()
        let work = Profiles.add(name: "  Work  ", symbol: "briefcase.fill", color: .orange, defaults: d)
        _ = Profiles.add(name: "School", symbol: "graduationcap.fill", color: .green, defaults: d)
        expect(Profiles.all(defaults: d).map(\.name) == ["Personal", "Work", "School"], "order (\(Profiles.all(defaults: d).map(\.name)))")
        expect(Profiles.profile(work.id, defaults: d)?.symbol == "briefcase.fill", "icon kept")
        var renamed = work; renamed.name = "Office"
        Profiles.update(renamed, defaults: d)
        expect(Profiles.profile(work.id, defaults: d)?.name == "Office", "renamed")
        Profiles.remove(work.id, defaults: d)
        expect(Profiles.all(defaults: d).map(\.name) == ["Personal", "School"], "removed")
    }
    test("profiles: an empty name becomes a numbered one") {
        let d = fresh()
        let p = Profiles.add(name: "   ", symbol: "star.fill", color: .blue, defaults: d)
        expect(p.name == "Profile 2", "named (\(p.name))")
    }
    test("profiles: an unknown profile means Personal") {
        let d = fresh()
        expect(Profiles.resolve(UUID(), defaults: d).id == Profiles.personalID, "falls back")
    }
}

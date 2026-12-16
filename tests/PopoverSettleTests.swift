import Foundation

func registerPopoverSettleTests() {
    test("Pop-ups: content outside a pop-up is always open, so it animates as before") { MainActor.assumeIsolated {
        expect(PopoverSettle.always.settled, "always open")
        expect(PopoverSettle.always.settledAt == .distantPast, "since long ago: its own start time wins")
    } }

    test("Pop-ups: a pop-up's content holds while it opens, and moves on from the moment it's open") { MainActor.assumeIsolated {
        let settle = PopoverSettle(settled: false)
        expect(!settle.settled, "held while it opens")
        let before = Date()
        settle.set(true)
        expect(settle.settled, "open")
        expect(settle.settledAt >= before, "animations start from when it opened, not earlier (no jump)")
        let opened = settle.settledAt
        settle.set(true)
        expect(settle.settledAt == opened, "told again: the start doesn't move")
        settle.set(false)
        expect(!settle.settled, "closed: held again, nothing draws unseen")
    } }
}

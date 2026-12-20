import CoreGraphics
import Foundation

func registerMothershipTests() {
    test("Sticker eases and holds keys as the website does") {
        let ease = Sticker.Ease.easy
        expect(ease(0) == 0 && ease(1) == 1 && abs(ease(0.5) - 0.5) < 0.001, "easy ease is symmetric, with fixed ends")
        let track = Sticker.Track<Double>([.init(t: 10, v: 0), .init(t: 20, v: 100, curve: .hold), .init(t: 30, v: 50)])
        expect(track.at(0) == 0 && track.at(15) == 50, "held before the first key, straight between")
        expect(track.at(25) == 100 && track.at(99) == 50, "a hold waits for the next key, then the last stays")
        expect(track.shifted(5).at(20) == 50, "shifted later")
    }
    test("Sticker's slabs crease where the website's do") {
        let card = Sticker.rect(-30, -20, 60, 40, 12)
        expect(card.creases.count == 4, "a rounded card creases at each corner")
        let pill = Sticker.rect(0, 0, 60, 20, 10)
        expect(pill.creases.isEmpty, "a pill's round ends don't")
        expect(Sticker.svg("M0 0L10 0L10 10Z").path.boundingRect == CGRect(x: 0, y: 0, width: 10, height: 10), "SVG path data")
    }
    test("Ufolio's art is the website's saucer") {
        expect(UfolioArt.hex(.gold) == 0xffc23d && UfolioArt.hex(.ok) == 0x5fd95f && UfolioArt.hex(.ink) == 0x1c1c1e, "the app icon's colours")
        expect(UfolioArt.saucerBody.contains { $0.fill == .role(.ok) }, "the alien rides in the dome")
    }

}

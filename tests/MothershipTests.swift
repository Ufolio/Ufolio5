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
    test("the mothership is the website's") {
        expect(Mothership.frames == 180 && Mothership.still == 60, "its loop and still frame")
        let lifted = Mothership.on.layers.filter { $0.parent == "root" && $0.motions.contains { $0.custom != nil } }
        expect(lifted.count == 6, "six things up the beam")
        expect(Mothership.off.layers.allSatisfy { $0.id != "beam" } && Mothership.off.layers.count < Mothership.on.layers.count,
               "with Force Field off there's no beam and nothing in it")
        expect(abs(Mothership.wordWidth("ADS", 20) - (0.66 + 0.62 + 0.58 + 0.6) * 20) < 0.001, "words are as wide as the website's")
        let c0 = Sticker.origin(of: "craft", in: Mothership.on, frame: 0)
        let c90 = Sticker.origin(of: "craft", in: Mothership.on, frame: 90)
        expect(c0 == CGPoint(x: 250, y: 132) && abs(c90.y - 142) < 0.001, "the saucer floats 10 down and back")
    }
    test("Ufolio's art is the website's saucer") {
        expect(UfolioArt.hex(.main) == 0x6c3fd1 && UfolioArt.hex(.ok) == 0x6bdb5c && UfolioArt.hex(.ink) == 0x120d2b, "the website's colours")
        expect(UfolioArt.saucerBody.contains { $0.fill == .role(.ok) }, "the alien rides in the dome")
        let icon = UfolioArt.tile(.night), small = UfolioArt.tile(.night, compact: true)
        expect(icon.beam != nil && small.beam == nil, "the icon beams; at 32 pixels and under it's the saucer alone")
        expect(small.art.layers.count < icon.art.layers.count, "and without its sparkles")
        expect(UfolioArt.saucer(beam: false).beam == nil && UfolioArt.saucer(beam: true).beam != nil, "the still saucer beams when asked")
        let mark = UfolioArt.wordmark("Ufolio", size: 100, lettering: .upright)
        expect(mark.scene.layers.first?.shapes.count == 6, "a sticker shape for each letter")
        expect(mark.bounds.origin == .zero && mark.bounds.width > 250 && mark.bounds.width < 450 && mark.bounds.height > 80 && mark.bounds.height < 160,
               "the wordmark is laid out from 0, 0, about its letters' size")
    }

}

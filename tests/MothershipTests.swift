import Foundation

func registerMothershipTests() {
    test("an endless, slow procession of ADS, CRYPTO and SCAMS") {
        expect(AbductionLoop.flying(at: 0).map(\.ad) == [0], "the first sets off at once")
        for t in stride(from: 0.0, through: 120, by: 0.1) {
            let ads = AbductionLoop.flying(at: t)
            expect(!ads.isEmpty && ads.count <= 6, "always some in the beam, never a crowd, at \(t)")
            expect(ads.allSatisfy { $0.progress >= 0 && $0.progress < 1 }, "each part way up at \(t)")
        }
        expect(Set(AbductionLoop.flying(at: 30).map(\.ad)).count == AbductionLoop.flying(at: 30).count, "no tag twice")
        expect(AbductionLoop.words == ["ADS", "CRYPTO", "SCAMS"], "the words")
    }
    test("the website's curves") {
        expect(abs(CSSCurve.value(CSSCurve.abduct, 0.5) - 0.5) < 0.001, "symmetric")
        expect(CSSCurve.value(CSSCurve.easeInOut, 0) == 0 && abs(CSSCurve.value(CSSCurve.easeInOut, 1) - 1) < 0.001, "ends")
        expect(abs(CSSCurve.swing(3, period: 6) - 1) < 0.001 && CSSCurve.swing(0, period: 6) < 0.001, "there and back")
    }
}

import Foundation

func registerSiteZoomTests() {
    test("Zoom steps in and out through Safari's levels and stops at the ends") {
        expect(SiteZoom.step(1.0, by: 1) == 1.1 && SiteZoom.step(1.0, by: -1) == 0.9, "one step either way from 100%")
        expect(SiteZoom.step(3.0, by: 1) == 3.0 && SiteZoom.step(0.5, by: -1) == 0.5, "stops at 300% and 50%")
        expect(SiteZoom.step(1.05, by: 1) == 1.1, "from between two levels, to the next one up")
    }
    test("Zoom is remembered for each site, and 100% forgets it") {
        let store = UserDefaults(suiteName: "test.siteZoom.\(UUID())")!
        SiteZoom.set(1.25, for: "www.bbc.co.uk", store: store)
        expect(SiteZoom.zoom(for: "news.bbc.co.uk", store: store) == 1.25, "the whole site")
        expect(SiteZoom.zoom(for: "apple.com", store: store) == nil, "other sites untouched")
        SiteZoom.set(1.0, for: "bbc.co.uk", store: store)
        expect(SiteZoom.zoom(for: "bbc.co.uk", store: store) == nil, "back to normal")
        SiteZoom.set(1.0, for: "apple.com", normal: 1.25, store: store)
        expect(SiteZoom.zoom(for: "apple.com", store: store) == 1.0, "100% kept when your normal size is bigger")
        SiteZoom.set(1.25, for: "apple.com", normal: 1.25, store: store)
        expect(SiteZoom.zoom(for: "apple.com", store: store) == nil, "your normal size isn't stored")
    }
}

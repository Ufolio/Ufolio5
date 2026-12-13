import Foundation

func registerAppVersionTests() {
    test("a beta copy gets beta updates unless you chose otherwise") {
        expect(AppVersion.followsBeta("5.0.0-beta.2", chosen: nil), "a beta, no choice made: beta")
        expect(!AppVersion.followsBeta("5.0.0-beta.2", chosen: false), "chose Stable: stable")
        expect(!AppVersion.followsBeta("5.0.0", chosen: nil), "a finished release: stable")
        expect(AppVersion.followsBeta("5.0.0", chosen: true), "chose Beta: beta")
    }
    test("a finished version is newer than its test builds, and v5 is never offered the old app") {
        expect(AppVersion.isNewer("5.0.0", than: "5.0.0-dev"), "5.0.0 replaces the dev build")
        expect(!AppVersion.isNewer("5.0.0-dev", than: "5.0.0"), "a dev build never replaces the release")
        expect(!AppVersion.isNewer("0.66.1", than: "5.0.0-dev"), "v5 is never 'updated' back to 0.66")
        expect(AppVersion.isNewer("5.0.0", than: "0.66.1"), "0.66 users are offered v5")
        expect(AppVersion.isNewer("0.10.0", than: "0.9.2"), "numbers compare as numbers")
        expect(AppVersion.isNewer("5.0.1", than: "5.0"), "a missing part counts as 0")
        expect(!AppVersion.isNewer("5.0.0", than: "5.0.0"), "the same version isn't newer")
        expect(AppVersion.isNewer("0.50.0-beta.10", than: "0.50.0-beta.2"), "beta.10 comes after beta.2")
        expect(AppVersion.isNewer("0.50.0-beta.2", than: "0.49.9"), "a test build comes after the version before")
    }
}

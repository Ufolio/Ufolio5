import Foundation

/// The decisions behind “Shred a site when I close it” (ForgetOnClose), kept apart from windows
/// and timers so they can be tested: which sites may be cleared, when, and what's still owed at quit.
enum ForgetPolicy {
    /// Sites that sign you in to other sites (“Sign in with Google”, a company's Okta). Clearing
    /// one signs you out of every site you reached through it, including the ones you keep, so
    /// they're left alone while you keep any site, unless you chose to forget one of them itself.
    /// By site (Domains.site), so accounts.google.com is google.com and login.live.com is live.com.
    static let identitySites: Set<String> = [
        "google.com",                                                   // accounts.google.com
        "apple.com", "icloud.com",                                      // appleid.apple.com, Sign in with Apple
        "microsoftonline.com", "live.com", "microsoft.com", "office.com", "microsoft365.com",
        "facebook.com", "github.com", "gitlab.com", "linkedin.com", "x.com", "twitter.com",
        "okta.com", "oktapreview.com", "auth0.com", "onelogin.com", "duosecurity.com", "pingidentity.com",
    ]

    static func isIdentitySite(_ site: String) -> Bool { identitySites.contains(site.lowercased()) }

    /// Whether forgetting may clear `site` at all. Never a site you keep; never a sign-in site
    /// while you keep any site, unless `chosenForSite` (you turned forgetting on for that very site).
    static func mayClear(_ site: String, kept: Set<String>, chosenForSite: Bool) -> Bool {
        guard !site.isEmpty, !kept.contains(site) else { return false }
        // Nor a host you keep someone's address on: WebKit has one record for all of substack.com, so closing
        // substack.com itself signed you out of the "name.substack.com" you keep (see Shredder.isKept).
        if kept.contains(where: { $0.hasSuffix("." + site) }) { return false }
        if !kept.isEmpty, isIdentitySite(site), !chosenForSite { return false }
        return true
    }

    /// When a closed site is cleared.
    enum When: Equatable {
        case after(TimeInterval)
        /// Only as Ufolio quits (in practice at the next launch, as clearing takes a moment).
        case atQuit
    }

    /// The choices in Settings › Force Field, in seconds; -1 is when Ufolio quits.
    static let choices: [Double] = [60, 600, 3600, -1]
    static let defaultDelay: Double = 600

    /// `forgetAfter` as stored. Anything that isn't one of the choices (an old or hand-edited
    /// value) gets the default, so a site is never cleared the moment you look away.
    static func when(_ stored: Double) -> When {
        let seconds = choices.contains(stored) ? stored : defaultDelay
        return seconds < 0 ? .atQuit : .after(seconds)
    }

    /// What a look at the open sites changes. `wasOpen`: the sites open at the last look (and any
    /// opened since); `open`: the sites open now; `waiting`: the clears already planned.
    struct Changes: Equatable {
        /// Closed since the last look, and to be forgotten: plan their clear.
        var plan: Set<String> = []
        /// Opened again while their clear was waiting: it's called off.
        var callOff: Set<String> = []
    }

    static func changes(wasOpen: Set<String>, open: Set<String>, waiting: Set<String>,
                        forget: (String) -> Bool) -> Changes {
        Changes(plan: Set(wasOpen.subtracting(open).subtracting(waiting).filter(forget)),
                callOff: waiting.intersection(open))
    }

    /// What's still owed as Ufolio quits, to clear at the next launch: the clears waiting, and the
    /// sites still open that are to be forgotten (closing Ufolio closes them).
    static func owedAtQuit(open: Set<String>, waiting: Set<String>, forget: (String) -> Bool) -> [String] {
        waiting.union(open).filter(forget).sorted()
    }
}

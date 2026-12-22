import Darwin
import Foundation

/// Heavy-page guard: what keeps pages from quietly wearing out your Mac.
///
/// - Known crypto-miners are blocked by a content rule list (BuiltInRules.miners, Settings ›
///   Force Field › Block crypto-miners), so their scripts never load.
/// - A tab in the background whose page keeps its process busy is named in a notice, with a way
///   to put it to sleep (BusyPageWatch measures; the rules for when to speak up are here).
enum HeavyPageGuard {
    // MARK: Crypto-miners

    /// Well-known in-browser miners and their pools. A modest list on purpose: most died with
    /// Coinhive in 2019, and these names are what's still copied onto hacked and shady sites.
    static let minerDomains = [
        "coinhive.com", "coin-hive.com", "authedmine.com", "coinhave.com",
        "crypto-loot.com", "cryptoloot.pro", "cryptaloot.pro", "webminepool.com", "jsecoin.com",
        "minero.cc", "coinimp.com", "webmine.cz", "webmine.pro", "monerominer.rocks", "ppoi.org",
        "cryptonoter.com", "minemytraffic.com", "deepminer.org",
    ]

    /// Miner scripts and engines by file name, wherever they're served from (copies are often
    /// put on the site itself). Content rules have no “or”, so one pattern each.
    static let minerFiles = [
        #"coinhive(\.min)?\.js"#, #"authedmine(\.min)?\.js"#, #"deepminer(\.min)?\.js"#, #"webmr(\.min)?\.js"#,
        #"cryptonight[^/]*\.wasm"#, #"cryptonight[^/]*\.js"#, #"cryptoloot[^/]*\.js"#, #"coinimp[^/]*\.js"#,
    ]

    static var minerRules: [[String: Any]] {
        // A miner is always someone else's, loaded into the page you're on: blocked as a third
        // party, like the ad and tracker lists (you can still open one of the sites itself).
        // Files only as a page loads them: with no type, a page whose own address had the name in
        // it (an article about coinhive.js) was blocked outright.
        minerDomains.map(BuiltInRules.blockThirdParty) + minerFiles.map { file in
            ["trigger": ["url-filter": file, "resource-type": ["script", "raw"]] as [String: Any], "action": ["type": "block"]]
        }
    }

    // MARK: Busy background tabs

    /// One look at a page process: when, and the processor time it had used so far.
    struct Sample: Equatable {
        var at: TimeInterval
        var cpu: TimeInterval
    }

    /// A page busy for longer than this before it's mentioned.
    static let span: TimeInterval = 30
    /// The share of one processor core it keeps busy, on average over `span`: 60%.
    static let threshold = 0.6
    /// At most one notice per tab in this time.
    static let quietFor: TimeInterval = 3600

    /// `samples` with the newest added, and those no longer needed for an average over `span`
    /// dropped. A process that used less time than before isn't the same process (the page
    /// crashed and came back, say): its record starts again.
    static func adding(_ sample: Sample, to samples: [Sample]) -> [Sample] {
        guard let last = samples.last, sample.cpu >= last.cpu, sample.at > last.at else { return [sample] }
        var kept = samples + [sample]
        // The oldest goes while the next one is still at least `span` before the newest: enough is
        // left to average over the whole span.
        while kept.count > 2, sample.at - kept[1].at >= span { kept.removeFirst() }
        return kept
    }

    /// The average share of a core used across the samples, once they cover `span` (nil before).
    static func share(_ samples: [Sample]) -> Double? {
        guard let first = samples.first, let last = samples.last, last.at - first.at >= span else { return nil }
        return (last.cpu - first.cpu) / (last.at - first.at)
    }

    /// Whether to put up the notice for a tab: busy enough for long enough, not ignored, and
    /// not told within the hour.
    static func shouldWarn(_ samples: [Sample], ignored: Bool, lastWarned: Date?, now: Date) -> Bool {
        guard !ignored, let share = share(samples), share >= threshold else { return false }
        return lastWarned.map { abs(now.timeIntervalSince($0)) >= quietFor } ?? true   // (either way: the clock may be put back)
    }

    /// The processor time a process has used so far, in seconds (nil once it's gone). Cheap: one
    /// system call, no matter how big the page.
    static func cpuTime(_ pid: pid_t) -> TimeInterval? {
        guard pid > 0 else { return nil }
        var info = rusage_info_v2()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard ok == 0 else { return nil }
        // Counted in the Mac's own clock ticks, which on Apple silicon aren't nanoseconds.
        let ticks = Double(info.ri_user_time) + Double(info.ri_system_time)
        return ticks * timebase / 1_000_000_000
    }

    private static let timebase: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return base.denom == 0 ? 1 : Double(base.numer) / Double(base.denom)
    }()
}

extension Notice {
    /// A tab in the background keeps its page busy. `site` is how it's named (www. left off).
    static func busyPage(_ site: String) -> Notice {
        Notice(id: "busyPage:\(site)", kind: .busyPage(site),
               title: Live.text("notice.busyPage.title", "\(site) is keeping your Mac busy", ["site": site]),
               detail: Live.text("notice.busyPage.detail", "It’s working hard in the background."))
    }
}

extension NoticeWords {
    static var sleepTab: String { Live.text("notice.button.sleepTab", "Put Tab to Sleep") }
    static var ignore: String { Live.text("notice.button.ignore", "Ignore") }
    static var busyPageIgnoreHelp: String { Live.text("notice.busyPage.ignoreHelp", "No more of these notices for this tab") }
}

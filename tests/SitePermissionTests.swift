import Foundation

func registerSitePermissionTests() {
    test("permissions: only secure pages may ask for your location") {
        func asks(_ url: String) -> Bool { PermissionRequester.make(frame: URL(string: url)!, top: nil)?.isSecure ?? false }
        expect(asks("https://maps.example.com"), "https")
        expect(asks("http://localhost:8080") && asks("http://127.0.0.1"), "this Mac, over http")
        expect(!asks("http://maps.example.com"), "plain http elsewhere can't")
        expect(asks("http://[::1]:3000") && asks("http://[::1]/"), "this Mac's IPv6 address, over http")
        expect(PermissionRequester.origin(of: URL(string: "http://[::1]:8080/a")!) == "http://[::1]:8080", "IPv6 origin keeps its brackets")
    }

    let u = { (s: String) in URL(string: s)! }
    let meet = PermissionRequester.make(frame: u("https://meet.example.com/room"), top: nil)!
    let other = PermissionRequester.make(frame: u("https://other.com/"), top: nil)!

    test("permissions: requester keys") {
        let r = PermissionRequester.make(frame: u("https://Meet.Example.com:443/x"), top: nil)!
        expect(r.origin == "https://meet.example.com", "lowercased, default port dropped")
        expect(r.topSite == nil, "no top site when it is the page itself")
        let same = PermissionRequester.make(frame: u("https://meet.example.com/a"), top: u("https://meet.example.com/b"))!
        expect(same.topSite == nil, "no top site for the same origin")
        expect(PermissionRequester.make(frame: u("http://a.com:8080/"), top: nil)!.displayName == "http://a.com:8080", "scheme and port shown")
        let pair = PermissionRequester.make(frame: u("https://maps.example.com/"), top: u("https://news.example.org/"))!
        expect(pair.displayName == "maps.example.com in news.example.org", "an embedded pair names both")
        expect(pair.site == "example.com" && pair.topSiteKey == "example.org", "sites")
        expect(PermissionRequester.make(frame: u("file:///x"), top: nil) == nil, "only http(s)")
    }
    test("permissions: answers default to ask and remove on ask") {
        let store = SitePermissionStore(file: nil)
        expect(store.answer(.camera, for: meet) == .ask, "ask by default")
        store.set(.allow, .camera, for: meet)
        expect(store.answer(.camera, for: meet) == .allow, "allowed")
        store.set(.ask, .camera, for: meet)
        expect(store.answers[.camera, default: [:]].isEmpty, "ask removes the entry")
    }
    test("permissions: camera and microphone ask only for what isn't decided") {
        let store = SitePermissionStore(file: nil)
        store.set(.allow, .camera, for: meet)
        expect(store.decide([.camera, .microphone], for: meet) == .ask([.microphone]), "only the microphone is asked")
        store.set(.allow, .microphone, for: meet)
        expect(store.decide([.camera, .microphone], for: meet) == .allow, "both allowed")
        store.set(.deny, .camera, for: meet)
        expect(store.decide([.camera, .microphone], for: meet) == .deny, "any deny denies")
        let fresh = SitePermissionStore(file: nil)
        fresh.defaults[.microphone] = .deny
        expect(fresh.decide([.microphone], for: other) == .deny, "the default can deny")
        expect(fresh.decide([.camera], for: other) == .ask([.camera]), "the other default still asks")
    }
    test("permissions: an answer inside one site doesn't carry to another") {
        let store = SitePermissionStore(file: nil)
        let inNews = PermissionRequester.make(frame: u("https://maps.example.com/"), top: u("https://news.example.org/"))!
        let inBlog = PermissionRequester.make(frame: u("https://maps.example.com/"), top: u("https://blog.example.net/"))!
        store.set(.allow, .camera, for: inNews)
        expect(store.answer(.camera, for: inBlog) == .ask, "not carried")
        expect(store.answer(.camera, for: PermissionRequester.make(frame: u("https://maps.example.com/"), top: nil)!) == .ask, "nor to the site on its own")
    }
    test("permissions: saved and read back") {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("perm-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SitePermissionStore(file: file)
        store.set(.allow, .camera, for: meet)
        store.set(.deny, .microphone, for: other)
        store.defaults[.camera] = .deny
        let again = SitePermissionStore(file: file)
        expect(again.answer(.camera, for: meet) == .allow, "allow kept")
        expect(again.answer(.microphone, for: other) == .deny, "deny kept")
        expect(again.defaults[.camera] == .deny, "default kept")
    }
    test("permissions: private layer reads through and writes nothing") {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("perm-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let base = SitePermissionStore(file: file)
        base.set(.allow, .camera, for: meet)
        let before = try Data(contentsOf: file)
        let priv = SitePermissionStore(privateOver: base)
        expect(priv.answer(.camera, for: meet) == .allow, "reads the profile's answer")
        priv.set(.deny, .camera, for: meet)
        priv.set(.allow, .microphone, for: other)
        expect(priv.answer(.camera, for: meet) == .deny, "its own answer wins inside it")
        expect(base.answer(.camera, for: meet) == .allow, "the profile is untouched")
        expect(base.answer(.microphone, for: other) == .ask, "nothing leaks back")
        expect(try Data(contentsOf: file) == before, "the file is unchanged")
    }
    test("permissions: forgetting a site clears subdomains and pairs, and undo restores") {
        let store = SitePermissionStore(file: nil)
        let sub = PermissionRequester.make(frame: u("https://a.example.com/"), top: nil)!
        let root = PermissionRequester.make(frame: u("https://example.com/"), top: nil)!
        let embedded = PermissionRequester.make(frame: u("https://maps.other.org/"), top: u("https://example.com/"))!
        for r in [sub, root, embedded, other] { store.set(.allow, .camera, for: r) }
        let snapshot = store.forget(site: "example.com")
        expect(store.answers[.camera, default: [:]].keys.sorted { $0.origin < $1.origin } == [other], "only other.com is left")
        store.restore(snapshot)
        expect(store.answers[.camera, default: [:]].count == 4, "all four are back")
    }
    test("permissions: duplicate request joins the waiting one") {
        let queue = PermissionQueue<String>()
        let tab = UUID()
        expect(queue.enqueue(tab: tab, requester: meet, kinds: [.camera], token: "a"), "first shows")
        expect(!queue.enqueue(tab: tab, requester: meet, kinds: [.camera], token: "b"), "the repeat joins")
        expect(queue.current(tab: tab)?.0 == meet, "one request waiting")
        expect(queue.resolve(tab: tab).sorted() == ["a", "b"], "both answered together")
        expect(queue.current(tab: tab) == nil, "nothing left")
    }
    test("permissions: closing a tab denies what it was waiting on") {
        let queue = PermissionQueue<String>()
        let a = UUID(), b = UUID()
        _ = queue.enqueue(tab: a, requester: meet, kinds: [.camera], token: "a1")
        _ = queue.enqueue(tab: a, requester: other, kinds: [.microphone], token: "a2")
        _ = queue.enqueue(tab: b, requester: meet, kinds: [.camera], token: "b1")
        expect(queue.drain(tab: a).sorted() == ["a1", "a2"], "every request on A")
        expect(queue.current(tab: b)?.0 == meet, "B untouched")
    }
    test("permissions: any navigation denies the waiting request") {
        let queue = PermissionQueue<String>()
        let tab = UUID()
        _ = queue.enqueue(tab: tab, requester: meet, kinds: [.camera, .microphone], token: "t")
        expect(queue.current(tab: tab)?.1 == [.camera, .microphone], "asked for both")
        expect(queue.drain(tab: tab) == ["t"], "denied on navigation")
        expect(queue.current(tab: tab) == nil, "nothing waits")
        expect(queue.drain(tab: tab).isEmpty, "draining twice answers nothing twice")
    }
}

func registerTabCaptureTests() {
    test("tabs: a live camera or microphone outranks a waiting question") {
        expect(TabCapture.mark(cameraOn: false, microphoneOn: false, asking: []) == .none, "nothing")
        expect(TabCapture.mark(cameraOn: false, microphoneOn: false, asking: [.microphone]) == .asking(.microphone), "asking for the mic")
        expect(TabCapture.mark(cameraOn: false, microphoneOn: false, asking: [.camera, .microphone]) == .asking(.camera), "asking for both shows the camera")
        expect(TabCapture.mark(cameraOn: false, microphoneOn: false, asking: [.location]) == .asking(.location), "asking for your location")
        expect(TabCapture.asking(.location).symbol == "location" && TabCapture.asking(.location).label == "Asking to use your location", "location's mark and words")
        expect(TabCapture.mark(cameraOn: true, microphoneOn: false, asking: [.camera]) == .camera, "camera beats asking")
        expect(TabCapture.mark(cameraOn: false, microphoneOn: true, asking: []) == .microphone, "microphone")
        expect(TabCapture.mark(cameraOn: true, microphoneOn: true, asking: []) == .cameraAndMicrophone, "both")
    }
    test("tabs: only live capture keeps a tab awake") {
        expect(TabCapture.camera.isLive && TabCapture.microphone.isLive && TabCapture.cameraAndMicrophone.isLive, "live")
        expect(!TabCapture.asking(.camera).isLive && !TabCapture.none.isLive, "not live")
    }
}

func registerTabCaptureSavingTests() {
    test("tabs: capture isn't saved") {
        var tab = TabState(id: TabID(), url: URL(string: "https://meet.example.com"), title: "Call",
                           lastSelected: Date(), isSuspended: false)
        tab.capture = .camera
        let back = try? JSONDecoder().decode(TabState.self, from: JSONEncoder().encode(tab))
        expect(back?.capture == TabCapture.none, "a reopened tab isn't using the camera")
        expect(back?.title == "Call", "the rest is kept")
    }
}

func registerPermissionReviewTests() {
    test("permissions: closing the window answers everything still waiting") {
        let queue = PermissionQueue<Int>()
        let a = UUID(), b = UUID()
        let site = PermissionRequester.make(frame: URL(string: "https://meet.example.com")!, top: nil)!
        _ = queue.enqueue(tab: a, requester: site, kinds: [.camera], token: 1)
        _ = queue.enqueue(tab: a, requester: site, kinds: [.microphone], token: 2)
        _ = queue.enqueue(tab: b, requester: site, kinds: [.camera], token: 3)
        expect(queue.drainAll().sorted() == [1, 2, 3], "every token, from every tab")
        expect(queue.current(tab: a) == nil && queue.current(tab: b) == nil, "nothing left waiting")
    }
    test("permissions: Always Deny reaches the embedded frame that was let in") {
        var grants = TabGrants()
        let tab = UUID()
        let frame = PermissionRequester.make(frame: URL(string: "https://call.widget.com")!, top: URL(string: "https://news.example.org"))!
        grants.record(tab: tab, frame)
        grants.record(tab: tab, frame)
        expect(grants.requesters(tab: tab) == [frame], "the embedded pair, once")
        grants.forget(tab: tab)
        expect(grants.requesters(tab: tab).isEmpty, "a closed tab's grants go")
    }
    test("permissions: macOS saying no is explained, even for an allowed site") {
        expect(PermissionVerdict.allow.checked(kinds: [.camera], macDenied: [.camera]) == .ask([.camera]), "allowed, but macOS says no: the bar explains")
        expect(PermissionVerdict.allow.checked(kinds: [.camera], macDenied: [.microphone]) == .allow, "macOS only blocks what wasn't asked for")
        expect(PermissionVerdict.deny.checked(kinds: [.camera], macDenied: [.camera]) == .deny, "a site you denied stays quiet")
        expect(PermissionVerdict.ask([.microphone]).checked(kinds: [.camera, .microphone], macDenied: [.camera]) == .ask([.camera, .microphone]), "the bar hears about both")
    }
}

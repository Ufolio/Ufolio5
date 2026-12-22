import AppKit
import CoreLocation
import WebKit

/// Your location for websites that ask. WebKit on the Mac gives pages no location of its own (a
/// browser has to supply it), so Ufolio answers `navigator.geolocation` itself: the page's ask
/// comes here with the asking frame's real origin (from WebKit, not from the page), is checked
/// against your answers (Settings › Websites) or put to you in the permission bar, and only then
/// does Ufolio ask the Mac for a fix (macOS asks you once whether Ufolio may). Secure pages only.
@MainActor
final class LocationBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = LocationBridge()
    private static let name = "ufolioLocation"
    /// Each set of pages gets it once (a pop-up shares its opener's).
    private let attached = NSHashTable<WKUserContentController>.weakObjects()

    func attach(_ controller: WKUserContentController) {
        guard !attached.contains(controller) else { return }
        attached.add(controller)
        // In Ufolio's own script world, never the page's: a page that sees window.webkit.messageHandlers knows it's in
        // an app's web view, not a browser (Google's sign-in then refused: "This browser or app may not be secure").
        controller.addScriptMessageHandler(self, contentWorld: .defaultClient, name: Self.name)
        ContentBlocker.keep(Self.pageScript, in: controller)   // kept as Force Field sets the tab up again
        ContentBlocker.keep(Self.bridgeScript, in: controller)
    }
    private static let pageScript = WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    private static let bridgeScript = WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
    /// The page's half and Ufolio's half talk through DOM events with these names, new each launch.
    private static let ask = "ufolio-ask-" + UUID().uuidString.prefix(8).lowercased()
    private static let reply = "ufolio-reply-" + UUID().uuidString.prefix(8).lowercased()

    /// Ufolio's half: passes each ask to Ufolio, and the answer back. (A page can ask through it only what it could
    /// ask with navigator.geolocation itself: the asking frame comes from WebKit, and you're asked as before.)
    private static let bridge = """
    (() => {
      const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(name);
      if (!handler) return;
      const answer = (detail) => document.dispatchEvent(new CustomEvent("\(reply)", { detail: JSON.stringify(detail) }));
      document.addEventListener("\(ask)", (event) => {
        let m; try { m = JSON.parse(event.detail); } catch (e) { return; }
        if (!m || typeof m.id !== "string" || !m.body) return;
        handler.postMessage(m.body).then((value) => answer({ id: m.id, value }), () => answer({ id: m.id, failed: true }));
      }, true);
    })();
    """

    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                           replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        MainActor.assumeIsolated {
            let body = message.body as? [String: Any] ?? [:]
            let origin = message.frameInfo.securityOrigin
            guard let webView = message.webView,
                  let browser = BrowserWindowController.owning(webView),
                  let frame = origin.address,
                  // A frame in a page with no address (a pop-up a script wrote) isn't its site asking on its own.
                  message.frameInfo.isMainFrame || browser.committedURL(webView) != nil,
                  // The page really showing (as the camera's): mid-navigation webView.url is already the next one,
                  // so a request from the page going was shown as the arriving site's.
                  let requester = PermissionRequester.make(frame: frame, top: browser.committedURL(webView)), requester.isSecure,
                  // A secure frame inside a plain http page doesn't count: what it learned could be read by the page.
                  requester.topSite.map({ PermissionRequester(origin: $0, topSite: nil).isSecure }) ?? true else {
                return replyHandler(body["op"] as? String == "state" ? "denied" : ["error": 1], nil)
            }
            if body["op"] as? String == "state" {
                return replyHandler(browser.locationState(for: requester), nil)
            }
            browser.requestLocation(for: webView, requester: requester, precise: body["high"] as? Bool ?? false) { answer in
                switch answer {
                case .success(let fix):
                    let hasAltitude = fix.verticalAccuracy >= 0
                    let reply: [String: Any] = [
                        "lat": fix.coordinate.latitude, "lon": fix.coordinate.longitude,
                        "acc": max(fix.horizontalAccuracy, 0),
                        "alt": hasAltitude ? fix.altitude as Any : NSNull(),
                        "altAcc": hasAltitude ? fix.verticalAccuracy as Any : NSNull(),
                        "t": (fix.timestamp.timeIntervalSince1970 * 1000).rounded(),
                    ]
                    replyHandler(reply, nil)
                case .failure(let reason):
                    replyHandler(["error": reason.rawValue], nil)
                }
            }
        }
    }

    /// `navigator.geolocation`, answered by Ufolio: the same calls and errors as the standard, so
    /// maps and "near me" pages work as they do in Safari. `navigator.permissions` says what you've
    /// decided for this site (without asking).
    private static let script = """
    (() => {
      if (!window.Geolocation || !window.isSecureContext) return;   // only secure pages can ask
      // Its own copies, taken before any page script runs: a page can't listen in by replacing them.
      const listen = EventTarget.prototype.addEventListener, unlisten = EventTarget.prototype.removeEventListener;
      const dispatch = EventTarget.prototype.dispatchEvent, Custom = CustomEvent, parse = JSON.parse, text = JSON.stringify;
      const doc = document;
      let asked = 0;
      const post = (body) => new Promise((resolve, reject) => {
        const id = String(++asked) + "." + Math.random().toString(36).slice(2);
        const heard = (event) => {
          let d; try { d = parse(event.detail); } catch (e) { return; }
          if (!d || d.id !== id) return;
          unlisten.call(doc, "\(reply)", heard, true);
          d.failed ? reject() : resolve(d.value);
        };
        listen.call(doc, "\(reply)", heard, true);
        dispatch.call(doc, new Custom("\(ask)", { detail: text({ id, body }) }));
      });
      // The standard's own functions stay in place, wrapped: to a page they still read as built in, by name.
      // (Asked for its source, a wrapper answers with its original's, as Force Field's fingerprinting
      // protection does; either can wrap the other.)
      const natives = new WeakMap(), toText = Function.prototype.toString;
      const toTextProxy = new Proxy(toText, { apply: (target, self, args) => Reflect.apply(target, natives.get(self) || self, args) });
      natives.set(toTextProxy, toText);
      Function.prototype.toString = toTextProxy;
      const replace = (proto, key, body) => {
        const original = proto[key];
        if (typeof original !== "function") return;
        const wrapped = new Proxy(original, { apply: (target, self, args) => body.apply(self, args) });
        natives.set(wrapped, original);
        proto[key] = wrapped;
      };
      const failure = (code) => ({ code, message: code === 1 ? "User denied Geolocation" : code === 3 ? "Timeout expired" : "Position unavailable",
                                   PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3 });
      const position = (r) => {
        const coords = { latitude: r.lat, longitude: r.lon, accuracy: r.acc, altitude: r.alt, altitudeAccuracy: r.altAcc, heading: null, speed: null };
        coords.toJSON = () => ({ ...coords, toJSON: undefined });
        return { coords, timestamp: r.t, toJSON: () => ({ coords: coords.toJSON(), timestamp: r.t }) };
      };
      const locate = (ok, fail, options) => {
        let done = false;
        const finish = (f) => { if (!done) { done = true; f(); } };
        const timeout = options && Number.isFinite(options.timeout) ? Math.max(0, options.timeout) : null;
        post({ op: "get", high: !!(options && options.enableHighAccuracy) }).then(
          (r) => finish(() => r && r.error ? (fail && fail(failure(r.error))) : ok(position(r))),
          () => finish(() => fail && fail(failure(2))));
        // The page's time limit leaves out your deciding, as the standard says: counted from the ask, a page giving it 5
        // seconds had given up before you'd read the bar, and Allow did nothing.
        if (timeout !== null) post({ op: "state" }).then(
          (state) => { if (state !== "prompt" && !done) setTimeout(() => finish(() => fail && fail(failure(3))), timeout); }, () => {});
      };
      const watches = new Map();
      let nextWatch = 1;
      replace(Geolocation.prototype, "getCurrentPosition", function (ok, fail, options) {
        if (typeof ok !== "function") throw new TypeError("getCurrentPosition needs a callback");
        locate(ok, fail, options);
      });
      replace(Geolocation.prototype, "watchPosition", function (ok, fail, options) {
        if (typeof ok !== "function") throw new TypeError("watchPosition needs a callback");
        const id = nextWatch++;
        // Don't Allow ends the watch, as the standard does: it asked you again every 15 seconds.
        const stop = () => end(id);
        // Not while the page is out of sight (a tab behind, a window minimised): a map left in a background tab had the
        // Mac find its place every 15 seconds for as long as it stayed open. It's found again as the page comes back.
        const look = () => watches.has(id) && locate((p) => watches.has(id) && ok(p),
          (e) => { if (!watches.has(id)) return; if (e.code === 1) stop(); if (fail) fail(e); }, options);
        const tick = () => { if (!doc.hidden) look(); };
        const back = () => { if (!doc.hidden && watches.has(id)) look(); };
        watches.set(id, { timer: setInterval(tick, 15000), back });
        listen.call(doc, "visibilitychange", back);
        look();
        return id;
      });
      // Its listener goes with it: each watch ended left one on the document for good, holding the page's callbacks (a
      // map watching and clearing as you pan piled them up).
      const end = (id) => {
        const w = watches.get(id);
        if (!w) return;
        clearInterval(w.timer);
        unlisten.call(doc, "visibilitychange", w.back);
        watches.delete(id);
      };
      replace(Geolocation.prototype, "clearWatch", function (id) { end(id); });
      if (window.Permissions && Permissions.prototype.query) {
        const query = Permissions.prototype.query;
        replace(Permissions.prototype, "query", function (descriptor) {
          if (!descriptor || descriptor.name !== "geolocation") return query.call(this, descriptor);
          return post({ op: "state" }).then((state) => {
            const status = new EventTarget();
            status.name = "geolocation"; status.state = state; status.onchange = null;
            return status;
          });
        });
      }
    })();
    """
}

/// Why there's no location for a page (the standard's error codes).
enum LocationFailure: Int, Error {
    case denied = 1, unavailable = 2
}

/// The Mac's location, asked for only when a site you've allowed wants it. One fix serves every
/// page asking within half a minute; nothing runs in between.
@MainActor
final class LocationService: NSObject, CLLocationManagerDelegate {
    static let shared = LocationService()
    private let manager = CLLocationManager()
    private var waiting: [(Result<CLLocation, LocationFailure>) -> Void] = []
    private var timeout: DispatchWorkItem?

    override init() {
        super.init()
        manager.delegate = self
    }

    /// macOS won't let Ufolio use your location (System Settings › Privacy & Security, or
    /// Location Services turned off).
    static var macDenied: Bool {
        let status = shared.manager.authorizationStatus
        // (Location Services off for the whole Mac reads as .denied too. Asking locationServicesEnabled() here, on
        // the main thread, could hold up the window: it's asked on every page that checks the permission.)
        return status == .denied || status == .restricted
    }

    func locate(precise: Bool, _ done: @escaping (Result<CLLocation, LocationFailure>) -> Void) {
        // (Nor one "from the future", the clock having been set back: an old place was given out as where you are now.)
        if let fix = manager.location, (-5..<30).contains(-fix.timestamp.timeIntervalSinceNow),
           !precise || fix.horizontalAccuracy <= 100 {
            return done(.success(fix))
        }
        // A page asking in a loop while the fix (or macOS's own question, which has no time limit) is awaited piled up
        // answers without end: past a few dozen it's told there's no location yet.
        guard waiting.count < 64 else { return done(.failure(.unavailable)) }
        waiting.append(done)
        // Best only while a page waiting now asked for it: once any page had, every later request stayed at Best
        // (slower, and more power) until Ufolio quit.
        if precise { manager.desiredAccuracy = kCLLocationAccuracyBest }
        else if waiting.count == 1 { manager.desiredAccuracy = kCLLocationAccuracyHundredMeters }
        guard waiting.count == 1 else { return }
        proceed()
    }

    /// Asks the Mac first if it hasn't been asked (macOS shows its own question for Ufolio).
    private func proceed() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: answer(.failure(.denied))
        default:
            // Nothing back in 20 seconds (no Wi-Fi nearby, say): the page hears so rather than
            // waiting. Counted from here, not while macOS's own question is up: taking longer
            // than that to answer it gave up on a page you then said yes to.
            if timeout == nil {
                let giveUp = DispatchWorkItem { [weak self] in self?.answer(.failure(.unavailable)) }
                timeout = giveUp
                DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: giveUp)
            }
            manager.requestLocation()
        }
    }

    private func answer(_ result: Result<CLLocation, LocationFailure>) {
        timeout?.cancel()
        timeout = nil
        let done = waiting
        waiting = []
        done.forEach { $0(result) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard !waiting.isEmpty, manager.authorizationStatus != .notDetermined else { return }
            proceed()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            if let fix = locations.last { answer(.success(fix)) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            // Still working it out: another update follows.
            if (error as? CLError)?.code == .locationUnknown { return }
            answer(.failure((error as? CLError)?.code == .denied ? .denied : .unavailable))
        }
    }
}

extension BrowserWindowController {
    /// The window whose tab `webView` is (it may be a tab in the background, out of its window).
    static func owning(_ webView: WKWebView) -> BrowserWindowController? {
        NSApp.windows.lazy.compactMap { $0.windowController as? BrowserWindowController }
            .first { $0.tabID(of: webView) != nil }
    }

    /// What `navigator.permissions` says for location on this site: granted, denied or prompt.
    func locationState(for requester: PermissionRequester) -> String {
        switch permissionStore.decide([.location], for: requester) {
        case .allow: LocationService.macDenied ? "denied" : "granted"
        case .deny: "denied"
        case .ask: "prompt"
        }
    }

    /// A page asks for your location: answered from what you've decided, or asked in the bar.
    func requestLocation(for webView: WKWebView, requester: PermissionRequester, precise: Bool,
                         _ reply: @escaping (Result<CLLocation, LocationFailure>) -> Void) {
        guard let id = tabID(of: webView) else { return reply(.failure(.denied)) }
        let fetch = { LocationService.shared.locate(precise: precise, reply) }
        let kinds: Set<PermissionKind> = [.location]
        switch permissionStore.decide(kinds, for: requester).checked(kinds: kinds, macDenied: PermissionBarHost.macDenied(kinds)) {
        case .allow: fetch()
        case .deny: reply(.failure(.denied))
        case .ask(let undecided):
            if refusedOnPage(tab: id, requester) { return reply(.failure(.denied)) }   // turned down on this page already
            // Past the limit it's "unavailable", not Don't Allow: a watch asking every 15 seconds while the bar waits
            // would otherwise end itself before you'd answered.
            guard let isNew = enqueuePermission(tab: id, requester: requester, kinds: undecided,
                                                refused: { reply(.failure(.unavailable)) }, token: { decision in
                decision == .grant ? fetch() : reply(.failure(.denied))
            }) else { return }
            updateCapture(id)
            if isNew, frontID == id { showPermissionBar(for: id) }
        }
    }
}

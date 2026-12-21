import WebKit

/// Fingerprinting protection ("farbling"): sites that try to recognise you by how your Mac
/// draws graphics, plays audio or reports its hardware get answers with a tiny amount of
/// noise. The noise is the same on one site for this session (so sites keep working), but
/// different on every other site and every time Hush starts, so you can't be tracked across
/// them. Strict mode also hides more detail.
enum Fingerprinting {
    /// A fresh secret every launch.
    private static let sessionKey = UUID().uuidString

    static let standard = make(strict: false)
    static let strict = make(strict: true)

    private static func make(strict: Bool) -> WKUserScript {
        let source = """
        (function () {
          'use strict';
          var KEY = \(String(reflecting: sessionKey)), STRICT = \(strict ? "true" : "false");
          // The built-ins used while the page runs, taken now, before any of its code: they're the page's to replace, and
          // a page that swapped Reflect.apply, Math.imul or WeakMap's get was handed the real, unchanged functions (or made
          // the noise nothing, or the same on every pixel, so it could be taken back out).
          var RA = Reflect.apply, IMUL = Math.imul, ROUND = Math.round, desc = Object.getOwnPropertyDescriptor;
          var wmGet = WeakMap.prototype.get, wsHas = WeakSet.prototype.has, wsAdd = WeakSet.prototype.add;
          var TA = Object.getPrototypeOf(Uint8Array.prototype);
          var taTag = desc(TA, Symbol.toStringTag).get, taLen = desc(TA, 'length').get;
          function kind(a) { try { return RA(taTag, a, []); } catch (e) { return undefined; } }
          function len(a) { return RA(taLen, a, []); }
          var imageDataGet = window.ImageData && desc(ImageData.prototype, 'data') && desc(ImageData.prototype, 'data').get;
          function dataOf(image) { return imageDataGet ? RA(imageDataGet, image, []) : image.data; }
          function hash(s) { var h = 2166136261; for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = IMUL(h, 16777619); } return h >>> 0; }
          // Seeded by the site in the address bar, not this frame's: a tracker's frame embedded
          // on many sites would otherwise see the same noise everywhere and recognise you.
          var ancestors = location.ancestorOrigins;
          var topSite = (ancestors && ancestors.length) ? ancestors[ancestors.length - 1] : location.origin;
          var seed = hash(KEY + '|' + topSite);
          function rand(n, s) { var x = ((s === undefined ? seed : s) ^ IMUL((n | 0) + 1, 0x9E3779B1)) >>> 0; x ^= x << 13; x >>>= 0; x ^= x >>> 17; x ^= x << 5; return (x >>> 0) / 4294967296; }
          var rate = STRICT ? 0.08 : 0.015;
          // Fingerprinting uses small canvases; big ones (maps, editors, games, video) are left
          // alone so those pages stay fast. Tiny reads are left alone too: canvas apps find what
          // you clicked by reading the pixel under the pointer, and one changed the same way on
          // every read meant clicks never landed on some sites. A fingerprint reads the whole
          // drawing, never a few pixels.
          function noise(data) {
            // Bytes only: a WebGL read into floats (a page computing on the graphics chip) had every value it read
            // turned into 0 or 1 by the bit flip below.
            var type = kind(data);
            if (type !== 'Uint8Array' && type !== 'Uint8ClampedArray') return;
            var n = len(data);
            if (n > 4 * 160000 || n <= 4 * 256) return;
            // Seeded by what's drawn too: the same noise on every drawing let a page draw something
            // it knew, read the noise off it, and take it back out of its real fingerprint.
            var s = seed;
            for (var j = 0; j < n; j++) { s ^= data[j]; s = IMUL(s, 16777619); }
            s = s >>> 0;
            for (var i = 0; i < n; i += 4) { if (rand(i, s) < rate) { data[i] = data[i] ^ 1; data[i + 1] = data[i + 1] ^ (rand(i + 1, s) < 0.5 ? 1 : 0); } }
          }
          // Changed functions still describe themselves as the originals, so pages can't tell.
          var natives = new WeakMap();
          var originalToString = Function.prototype.toString;
          var toStringProxy = new Proxy(originalToString, {
            apply: function (target, self, args) { return RA(target, RA(wmGet, natives, [self]) || self, args); }
          });
          natives.set(toStringProxy, originalToString);
          Function.prototype.toString = toStringProxy;
          // Hands back the changed function (nil if there was nothing to change), for calling it later without
          // looking it up on the page's prototypes.
          function wrap(proto, name, handler) {
            try {
              var original = proto[name];
              if (typeof original !== 'function') return null;
              var proxy = new Proxy(original, { apply: function (target, self, args) { return handler(target, self, args); } });
              natives.set(proxy, original);
              proto[name] = proxy;
              return proxy;
            } catch (e) { return null; }
          }
          function getterOf(proto, name) { var d = proto && desc(proto, name); return d && d.get; }
          function setterOf(proto, name) { var d = proto && desc(proto, name); return d && d.set; }

          // Canvas: noise in anything read back from a canvas.
          var noisedGetImageData = null;
          if (window.CanvasRenderingContext2D) {
            noisedGetImageData = wrap(CanvasRenderingContext2D.prototype, 'getImageData', function (target, self, args) {
              var image = RA(target, self, args);
              try { noise(dataOf(image)); } catch (e) {}
              return image;
            });
          }
          // What the copy below is made with, taken now: a page that made a canvas's width read 0 had its real drawing
          // read back without noise.
          var CP = window.HTMLCanvasElement && HTMLCanvasElement.prototype, C2 = window.CanvasRenderingContext2D && CanvasRenderingContext2D.prototype;
          var canvasW = getterOf(CP, 'width'), canvasH = getterOf(CP, 'height'), setW = setterOf(CP, 'width'), setH = setterOf(CP, 'height');
          var createElement = Document.prototype.createElement, getContext = CP && CP.getContext;
          var drawImage = C2 && C2.drawImage, putImageData = C2 && C2.putImageData;
          function noisyCopy(canvas) {
            try {
              var w = RA(canvasW, canvas, []), h = RA(canvasH, canvas, []);
              if (!w || !h || w * h > 160000) return canvas;
              var copy = RA(createElement, document, ['canvas']); RA(setW, copy, [w]); RA(setH, copy, [h]);
              var ctx = RA(getContext, copy, ['2d']); RA(drawImage, ctx, [canvas, 0, 0]);
              var image = RA(noisedGetImageData, ctx, [0, 0, w, h]);   // noised by the wrapper above
              RA(putImageData, ctx, [image, 0, 0]);
              return copy;
            } catch (e) { return canvas; }
          }
          if (window.HTMLCanvasElement) {
            ['toDataURL', 'toBlob'].forEach(function (name) {
              wrap(HTMLCanvasElement.prototype, name, function (target, self, args) {
                return RA(target, noisyCopy(self), args);
              });
            });
          }
          // OffscreenCanvas too, read the same two ways: drawn off screen, a fingerprint came back
          // without any noise at all.
          var noisedOffscreenGetImageData = null;
          if (window.OffscreenCanvasRenderingContext2D) {
            noisedOffscreenGetImageData = wrap(OffscreenCanvasRenderingContext2D.prototype, 'getImageData', function (target, self, args) {
              var image = RA(target, self, args);
              try { noise(dataOf(image)); } catch (e) {}
              return image;
            });
          }
          if (window.OffscreenCanvas) {
            var OC = window.OffscreenCanvas, OP = OffscreenCanvas.prototype;
            var O2 = window.OffscreenCanvasRenderingContext2D && OffscreenCanvasRenderingContext2D.prototype;
            var offW = getterOf(OP, 'width'), offH = getterOf(OP, 'height'), offContext = OP.getContext;
            var offDraw = O2 && O2.drawImage, offPut = O2 && O2.putImageData;
            wrap(OP, 'convertToBlob', function (target, self, args) {
              var source = self;
              try {
                var w = RA(offW, self, []), h = RA(offH, self, []);
                if (w && h && w * h <= 160000) {
                  var copy = new OC(w, h), ctx = RA(offContext, copy, ['2d']);
                  RA(offDraw, ctx, [self, 0, 0]);
                  RA(offPut, ctx, [RA(noisedOffscreenGetImageData, ctx, [0, 0, w, h]), 0, 0]);   // noised by the wrapper above
                  source = copy;
                }
              } catch (e) { source = self; }
              return RA(target, source, args);
            });
          }

          // WebGL: noise in read-backs, and a generic graphics card name.
          [window.WebGLRenderingContext, window.WebGL2RenderingContext].forEach(function (GL) {
            if (!GL) return;
            wrap(GL.prototype, 'readPixels', function (target, self, args) {
              var result = RA(target, self, args);
              try { noise(args[6]); } catch (e) {}
              return result;
            });
            wrap(GL.prototype, 'getParameter', function (target, self, args) {
              if (args[0] === 0x9245) return 'Apple Inc.';      // UNMASKED_VENDOR_WEBGL
              if (args[0] === 0x9246) return 'Apple GPU';       // UNMASKED_RENDERER_WEBGL
              return RA(target, self, args);
            });
          });

          // Audio: tiny, inaudible noise in audio analysis.
          var touched = new WeakSet();
          if (window.AudioBuffer) {
            var noisedChannel = wrap(AudioBuffer.prototype, 'getChannelData', function (target, self, args) {
              var data = RA(target, self, args);
              try {
                if (kind(data) === 'Float32Array' && !RA(wsHas, touched, [data])) {
                  RA(wsAdd, touched, [data]);
                  for (var i = 0, n = len(data); i < n; i += 97) data[i] += (rand(i) - 0.5) * 1e-7;
                }
              } catch (e) {}
              return data;
            });
            // Read with copyFromChannel instead, the sound came back without its noise: the channel is noised first,
            // once, as above, so both ways read the same.
            wrap(AudioBuffer.prototype, 'copyFromChannel', function (target, self, args) {
              try { if (noisedChannel) RA(noisedChannel, self, [args[1]]); } catch (e) {}
              return RA(target, self, args);
            });
          }
          if (window.AnalyserNode) {
            wrap(AnalyserNode.prototype, 'getFloatFrequencyData', function (target, self, args) {
              var result = RA(target, self, args);
              try { var a = args[0]; if (kind(a) === 'Float32Array') for (var i = 0, n = len(a); i < n; i += 11) a[i] += (rand(i) - 0.5) * 0.1; } catch (e) {}
              return result;
            });
          }

          // Hardware: the same answers as most Macs.
          function getter(obj, name, value) {
            try {
              var old = Object.getOwnPropertyDescriptor(obj, name);
              var get = { get [name]() { return value; } }; // named like the original
              var fn = Object.getOwnPropertyDescriptor(get, name).get;
              if (old && old.get) natives.set(fn, old.get);
              Object.defineProperty(obj, name, { get: fn, configurable: true, enumerable: old ? old.enumerable : true });
            } catch (e) {}
          }
          // As getter, but worked out each time it's read (`read` is called on the object read from).
          function liveGetter(obj, name, read) {
            try {
              var old = Object.getOwnPropertyDescriptor(obj, name);
              var get = { get [name]() { return RA(read, this, []); } };
              var fn = Object.getOwnPropertyDescriptor(get, name).get;
              if (old && old.get) natives.set(fn, old.get);
              Object.defineProperty(obj, name, { get: fn, configurable: true, enumerable: old ? old.enumerable : true });
            } catch (e) {}
          }
          getter(Navigator.prototype, 'hardwareConcurrency', 8);
          // WebGPU: the graphics card's identity is reported as a plain "Apple" GPU, as WebGL's is
          // (sites read the vendor, architecture and model to tell Macs apart).
          if (window.GPUAdapter) {
            var plain = { vendor: 'apple', architecture: 'common-3', device: '', description: '' };
            try {
              var infoDesc = Object.getOwnPropertyDescriptor(GPUAdapter.prototype, 'info');
              if (infoDesc && infoDesc.get) getter(GPUAdapter.prototype, 'info', plain);
            } catch (e) {}
            if (GPUAdapter.prototype.requestAdapterInfo) {
              wrap(GPUAdapter.prototype, 'requestAdapterInfo', function () { return Promise.resolve(plain); });
            }
          }
          if (STRICT) {
            getter(Navigator.prototype, 'maxTouchPoints', 0);
            // The whole screen, read as asked: captured once, it was the display the page opened on, wrong after
            // the window moved to another (and a mismatch with screen.width is itself a tell).
            var sizeOf = function (name) {
              var d = Object.getOwnPropertyDescriptor(Screen.prototype, name);
              return d && d.get ? d.get : null;
            };
            var widthGet = sizeOf('width'), heightGet = sizeOf('height');
            if (widthGet && heightGet) {
              liveGetter(Screen.prototype, 'availWidth', widthGet);
              liveGetter(Screen.prototype, 'availHeight', heightGet);
            } else {
              getter(Screen.prototype, 'availWidth', screen.width);
              getter(Screen.prototype, 'availHeight', screen.height);
            }
            getter(Screen.prototype, 'colorDepth', 24);
            getter(Screen.prototype, 'pixelDepth', 24);
            // Font measuring: a hair of noise in text widths, which fingerprinters use to list your fonts.
            // Set once on TextMetrics itself, keyed on the width (the same text gets the same nudge on a site):
            // it used to make a new getter on every measureText call, and canvas apps that lay out text (sheets,
            // editors) measure thousands of times a frame.
            if (window.TextMetrics) {
              try {
                var widthDesc = Object.getOwnPropertyDescriptor(TextMetrics.prototype, 'width');
                if (widthDesc && widthDesc.get) {
                  var realWidth = widthDesc.get;
                  var nudged = { get width() { var w = RA(realWidth, this, []); return w + (rand(ROUND(w * 64) + 7) - 0.5) * 0.02; } };
                  var nudgedGet = Object.getOwnPropertyDescriptor(nudged, 'width').get;
                  natives.set(nudgedGet, realWidth);
                  Object.defineProperty(TextMetrics.prototype, 'width', { get: nudgedGet, configurable: true, enumerable: widthDesc.enumerable });
                }
              } catch (e) {}
            }
          }
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// Session tracking: a tab's window.name survives moving to another site, so trackers park an
    /// ID in it and read it back on the next site. It's emptied when the tab moves to a different
    /// site, and kept within one site (where sites use it for real). The name is tagged with its
    /// site as the page leaves, and checked as the next one starts.
    static let windowNameGuard = WKUserScript(source: """
        (function () {
          if (window.top !== window) return;
          // The same sites as Ufolio's own (Domains.site): with a simpler rule, alice.github.io and
          // bob.github.io were one site, and the name passed between them.
          var TWO = \(jsSet(Domains.twoPartSuffixes)), THREE = \(jsSet(Domains.threePartSuffixes)), GENERIC = \(jsSet(Domains.genericSecondLevel));
          function site(host) {
            host = String(host).toLowerCase();
            if (host.indexOf(':') >= 0 || /^[0-9.]+$/.test(host)) return host;
            if (host.indexOf('www.') === 0) host = host.slice(4);
            var p = host.split('.');
            if (p.length <= 2) return p.join('.');
            if (p.length > 4 && THREE.hasOwnProperty(p.slice(-4).join('.'))) return p.slice(-5).join('.');
            if (p.length > 3 && THREE.hasOwnProperty(p.slice(-3).join('.'))) return p.slice(-4).join('.');
            // Amazon S3 in a region, each bucket a site, as Domains.site has it: every bucket was one "amazonaws.com",
            // and the name passed from one bucket's site to another's.
            if (p.length > 3 && p[p.length - 1] === 'com' && p[p.length - 2] === 'amazonaws') {
              for (var k = p.length - 1; k > 0; k--) if (p[k] === 's3' || p[k].indexOf('s3-') === 0) return p.slice(k - 1).join('.');
            }
            if (TWO.hasOwnProperty(p.slice(-2).join('.'))) return p.slice(-3).join('.');
            if (p[p.length - 1].length === 2 && GENERIC.hasOwnProperty(p[p.length - 2])) return p.slice(-3).join('.');
            return p.slice(-2).join('.');
          }
          var here = site(location.hostname), mark = '\\u2063ufolio:';
          try {
            var name = window.name;
            if (name.indexOf(mark) === 0) {
              var end = name.indexOf('\\u2063', mark.length);
              var from = end > 0 ? name.slice(mark.length, end) : '';
              window.name = from === here && end > 0 ? name.slice(end + 1) : '';
            } else if (name && !(window.opener && history.length <= 1)) {
              // (A pop-up's first page keeps the name its opener gave it: sign-in and payment
              // pop-ups opened with window.open(url, 'name') rely on it.)
              // Untagged with no referrer is cleared too: a page that set its name as it left (after the tag
              // above) and sent no referrer (its own no-referrer policy, or a noreferrer link) passed the name
              // to the next site untouched.
              var from = '';
              try { from = document.referrer ? site(new URL(document.referrer).hostname) : ''; } catch (e) {}
              if (from !== here) window.name = '';
            }
          } catch (e) {}
          addEventListener('pagehide', function () {
            // Only a name there is to keep: tagged when empty, the next page (one with Force Field
            // off, which doesn't strip the tag) read the site you came from in window.name.
            try { if (window.name) window.name = mark + here + '\\u2063' + window.name; } catch (e) {}
          }, true);
          addEventListener('pageshow', function (event) {
            // Back from the cache: the name is the page's own again.
            try {
              var n = window.name;
              if (n.indexOf(mark) === 0) { var e = n.indexOf('\\u2063', mark.length); if (e > 0) window.name = n.slice(e + 1); }
            } catch (e) {}
          }, true);
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)

    /// A set of names as a JavaScript object to look them up in.
    private static func jsSet(_ names: Set<String>) -> String {
        "{" + names.sorted().map { "\(String(reflecting: $0)): 1" }.joined(separator: ", ") + "}"
    }
}

import SwiftUI

// A small Swift port of wobli 0.2.0 (MIT, https://wobli.space), the library ufoliobrowser.com draws its saucer
// scenes with, so the app's scenes and the website's are the same drawing, frame for frame. Only what Ufolio's scenes
// use: After Effects style keyframes, layers parented to layers, and outlined "sticker" slabs swept down and to the left.
// Scenes are written in the website's units (a 500 unit square, 60 frames a second) from the same numbers as its
// illustrations/*.js, and drawn into a GraphicsContext already scaled to fit.

enum Sticker {
    /// Frames a second, as the website plays them.
    static let fps = 60.0
    /// The outline (wobli's LINE).
    static let line: CGFloat = 5
    /// Which way and how far a slab of depth 1 reaches (wobli's house view).
    static let extrude = CGVector(dx: -4, dy: 18)

    // MARK: Easing

    /// A cubic-bezier ease, solved as wobli (and lottie-web) solve it: Newton steps, then halving.
    struct Ease: Equatable {
        let x1, y1, x2, y2: Double
        init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) { (self.x1, self.y1, self.x2, self.y2) = (x1, y1, x2, y2) }

        func callAsFunction(_ x: Double) -> Double {
            if x <= 0 { return 0 }
            if x >= 1 { return 1 }
            if x1 == y1 && x2 == y2 { return x }
            let (ax, bx, cx) = (1 + 3 * x1 - 3 * x2, 3 * x2 - 6 * x1, 3 * x1)
            let (ay, by, cy) = (1 + 3 * y1 - 3 * y2, 3 * y2 - 6 * y1, 3 * y1)
            func sx(_ s: Double) -> Double { ((ax * s + bx) * s + cx) * s }
            func sy(_ s: Double) -> Double { ((ay * s + by) * s + cy) * s }
            func dx(_ s: Double) -> Double { (3 * ax * s + 2 * bx) * s + cx }
            var s = x
            for _ in 0..<8 {
                let (e, d) = (sx(s) - x, dx(s))
                if abs(e) < 1e-7 { return sy(s) }
                if abs(d) < 1e-6 { break }
                s -= e / d
            }
            var (lo, hi) = (0.0, 1.0)
            s = x
            for _ in 0..<40 where abs(sx(s) - x) > 1e-7 {
                if sx(s) < x { lo = s } else { hi = s }
                s = (lo + hi) / 2
            }
            return sy(s)
        }

        /// After Effects' easy ease: floats, sways.
        static let easy = Ease(0.333, 0, 0.667, 1)
        /// Stars popping.
        static let pop = Ease(0.75, 0, 0.25, 1)
    }

    /// How a key moves on to the next: in a straight line, eased, or not at all until it's reached.
    enum Curve { case linear, hold, ease(Ease) }

    struct Key<V> {
        var t: Double
        var v: V
        var curve: Curve = .linear
    }

    /// A keyed value over frames: held before its first key and after its last, as wobli's `at`.
    struct Track<V: Tweenable> {
        var keys: [Key<V>]
        init(_ keys: [Key<V>]) { self.keys = keys }

        func at(_ f: Double) -> V {
            guard let first = keys.first else { fatalError("a track needs a key") }
            if f <= first.t { return first.v }
            for i in 0..<(keys.count - 1) {
                let (a, b) = (keys[i], keys[i + 1])
                if f >= b.t { continue }
                let x = (f - a.t) / (b.t - a.t)
                switch a.curve {
                case .hold: return a.v
                case .linear: return V.mix(a.v, b.v, x)
                case .ease(let e): return V.mix(a.v, b.v, e(x))
                }
            }
            return keys[keys.count - 1].v
        }

        /// The same track, `by` frames later.
        func shifted(_ by: Double) -> Track { Track(keys.map { Key(t: $0.t + by, v: $0.v, curve: $0.curve) }) }
    }

    // MARK: Layers

    /// What a motion adds to a layer's rest pose at one frame: a move, a turn, a scale and an opacity (percent).
    struct Delta {
        var p = CGPoint.zero
        var r = 0.0
        var s = CGPoint(x: 100, y: 100)
        var o = 100.0
    }

    /// A loop of keys (or a function of the frame) laid over a layer, `at` frames into its loop.
    struct Motion {
        var at = 0.0
        /// The loop's length; the scene's when nil.
        var loop: Double?
        var p: Track<CGPoint>?
        var r: Track<Double>?
        var s: Track<CGPoint>?
        var o: Track<Double>?
        /// For motion worked out rather than keyed (wobli samples these into keys; here they're exact).
        var custom: ((Double) -> Delta)?
    }

    /// A slab's corner crease: where it sits, and the outward normals of its two edges (wobli's poly marks).
    struct Crease {
        var at: CGPoint
        var na: CGVector
        var nb: CGVector
    }

    /// A drawn outline, with any creases its corners make once it's a slab.
    struct Outline {
        var path: Path { didSet { key = path.description } }
        var creases: [Crease] = []
        /// The path written out, once, for the slab cache: it was written out afresh for every slab on every frame
        /// (the cookie's alone is a hundred curves), 60 times a second while the scene played.
        private(set) var key: String

        init(path: Path, creases: [Crease] = []) {
            self.path = path
            self.creases = creases
            key = path.description
        }
    }

    /// Ufolio's colours, by the roles wobli's palette gives them.
    enum Role: CaseIterable { case main, gold, tint, ok, hot, deep, white, grey, paper, ink }

    enum Paint: Equatable {
        case role(Role)
        case hex(UInt32)
    }

    struct Shape {
        var outline: Outline
        var fill: Paint?
        /// Outline width; nil for the scene's, 0 for none.
        var line: CGFloat?
        var round = false
        /// How far it reaches as a slab, as a share of `Sticker.extrude`.
        var depth: CGFloat = 0
    }

    struct Layer {
        var id: String?
        var parent: String?
        var p = CGPoint.zero
        /// The anchor it turns and scales about.
        var a = CGPoint.zero
        var motions: [Motion] = []
        var shapes: [Shape] = []
    }

    struct Scene {
        /// The loop, in frames.
        var frames: Double
        var layers: [Layer]
    }

    /// Something laid over a layer from outside the scene (the Force Field saucer's report flight): a transform in the
    /// layer's own space before its pose, and an opacity that its children share.
    struct Override {
        var transform: CGAffineTransform = .identity
        var opacity: Double = 1
    }

    // MARK: Posing

    private struct Pose {
        var m: CGAffineTransform
        var o: Double
        /// Opacity from overrides, passed down to children.
        var carried: Double
    }

    private static func mod(_ a: Double, _ n: Double) -> Double { let r = a.truncatingRemainder(dividingBy: n); return r < 0 ? r + n : r }

    private static func pose(_ L: Layer, _ f: Double, _ frames: Double) -> (m: CGAffineTransform, o: Double) {
        var (p, r, s, o) = (L.p, 0.0, CGPoint(x: 100, y: 100), 100.0)
        for m in L.motions {
            let g = mod(f - m.at, m.loop ?? frames)
            if let t = m.r { r += t.at(g) }
            if let t = m.p { let d = t.at(g); p.x += d.x; p.y += d.y }
            if let t = m.s { let d = t.at(g); s = CGPoint(x: s.x * d.x / 100, y: s.y * d.y / 100) }
            if let t = m.o { o *= t.at(g) / 100 }
            if let c = m.custom {
                let d = c(g)
                p.x += d.p.x; p.y += d.p.y; r += d.r
                s = CGPoint(x: s.x * d.s.x / 100, y: s.y * d.s.y / 100)
                o *= d.o / 100
            }
        }
        // translate(p) rotate(r) scale(s) translate(-a): the order After Effects composes a layer in.
        let m = CGAffineTransform(translationX: -L.a.x, y: -L.a.y)
            .concatenating(CGAffineTransform(scaleX: s.x / 100, y: s.y / 100))
            .concatenating(CGAffineTransform(rotationAngle: r * .pi / 180))
            .concatenating(CGAffineTransform(translationX: p.x, y: p.y))
        return (m, o)
    }

    private static func poses(_ scene: Scene, _ frame: Double, _ overrides: [String: Override]) -> [Pose] {
        let f = mod(frame, scene.frames)
        var byId: [String: Int] = [:]
        for (i, L) in scene.layers.enumerated() { if let id = L.id { byId[id] = i } }
        var memo = [Pose?](repeating: nil, count: scene.layers.count)
        func world(_ i: Int) -> Pose {
            if let hit = memo[i] { return hit }
            let L = scene.layers[i]
            let own = pose(L, f, scene.frames)
            let over = L.id.flatMap { overrides[$0] }
            var m = own.m
            if let over { m = over.transform.concatenating(m) }
            var carried = over?.opacity ?? 1
            if let up = L.parent.flatMap({ byId[$0] }) {
                let parent = world(up)
                m = m.concatenating(parent.m)
                carried *= parent.carried
            }
            let hit = Pose(m: m, o: own.o, carried: carried)
            memo[i] = hit
            return hit
        }
        return scene.layers.indices.map(world)
    }

    /// Where a layer's own 0, 0 lands at `frame`, in scene units.
    static func origin(of id: String, in scene: Scene, frame: Double, overrides: [String: Override] = [:]) -> CGPoint {
        guard let i = scene.layers.firstIndex(where: { $0.id == id }) else { return .zero }
        return CGPoint.zero.applying(poses(scene, frame, overrides)[i].m)
    }

    // MARK: Drawing

    /// Draws `frame` of the scene into `ctx`, whose transform maps scene units to the view. `pixels`: device pixels per
    /// scene unit (kept for callers; slabs are now exact outlines at any size).
    static func draw(_ scene: Scene, frame: Double, in ctx: GraphicsContext, pixels: CGFloat,
                     colour: (Paint) -> Color, overrides: [String: Override] = [:]) {
        let ink = colour(.role(.ink))
        let all = poses(scene, frame, overrides)
        for (L, pose) in zip(scene.layers, all) where !L.shapes.isEmpty {
            let alpha = min(1, pose.o / 100) * pose.carried
            guard alpha > 0.001 else { continue }
            var c = ctx
            c.opacity *= alpha
            let m = pose.m
            let det = m.a * m.d - m.b * m.c
            let grow = sqrt(abs(det))
            for S in L.shapes {
                let path = S.outline.path.applying(m)
                let w = (S.line ?? line) * grow
                let cap: CGLineCap = S.round ? .round : .butt
                let join: CGLineJoin = S.round ? .round : .miter
                func stroke(_ p: Path, _ width: CGFloat) {
                    c.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: width, lineCap: cap, lineJoin: join, miterLimit: 4))
                }
                guard let fill = S.fill else {
                    if w > 0.001 { stroke(path, w) }
                    continue
                }
                let paint = GraphicsContext.Shading.color(colour(fill))
                if S.depth > 0 {
                    // The slab: the face swept along the extrusion, stroked at 2w then filled, leaving one w outline round it.
                    let v = CGVector(dx: extrude.dx * S.depth, dy: extrude.dy * S.depth)
                    let len = hypot(v.dx, v.dy)
                    let sweep = slab(S.outline.path, m: m, along: v, key: S.outline.key)
                    if w > 0.001 { stroke(sweep, w * 2) }
                    c.fill(sweep, with: paint)
                    // A crease down each corner where two side faces show: what makes a slab read solid.
                    if w > 0.001 && !S.outline.creases.isEmpty {
                        let sign: CGFloat = det < 0 ? -1 : 1
                        func faces(_ n: CGVector) -> Bool {
                            let (wx, wy) = ((m.d * n.dx - m.b * n.dy) * sign, (m.a * n.dy - m.c * n.dx) * sign)
                            let l = hypot(wx, wy) * len
                            return l > 0 && (wx * v.dx + wy * v.dy) / l > 0.05
                        }
                        var creases = Path()
                        for k in S.outline.creases where faces(k.na) && faces(k.nb) {
                            let p = k.at.applying(m)
                            creases.move(to: p)
                            creases.addLine(to: CGPoint(x: p.x + v.dx, y: p.y + v.dy))
                        }
                        if !creases.isEmpty { stroke(creases, w) }
                    }
                }
                if w > 0.001 { stroke(path, w * 2) }
                c.fill(path, with: paint)
            }
        }
    }

    /// A face swept along `v` (in the parent's space) as ONE outline. (Stroking each copy's outline on its own piled up
    /// their soft edges into a hard, stepped ink line that crawled as the art moved.) Worked out in the face's own space
    /// and kept, so a craft that only moves reuses it every frame.
    static func slab(_ face: Path, m: CGAffineTransform, along v: CGVector, key faceKey: String? = nil) -> Path {
        let linear = CGAffineTransform(a: m.a, b: m.b, c: m.c, d: m.d, tx: 0, ty: 0)
        let local = CGPoint(x: v.dx, y: v.dy).applying(linear.inverted())
        let key = "\(faceKey ?? face.description)|\((local.x * 100).rounded())|\((local.y * 100).rounded())" as NSString
        if let kept = slabs.object(forKey: key) { return Path(kept).applying(m) }
        let union = swept(face.cgPath, by: local)
        slabs.setObject(union, forKey: key)
        return Path(union).applying(m)
    }

    /// `face` swept along `d`, exactly, in three merges: the face, the face at the sweep's end, and the band its outline
    /// sweeps out (a quadrilateral for each straight piece of it). It used to merge up to 96 copies down the sweep,
    /// one at a time: art that tilts and turns (the pop-up's mothership, the things in its beam) needs a new slab
    /// almost every frame, and that held up the pop-up as it opened. The copies also left notches at sharp corners.
    static func swept(_ face: CGPath, by d: CGPoint) -> CGPath {
        guard d.x != 0 || d.y != 0 else { return face }
        let band = CGMutablePath()
        var start = CGPoint.zero, last = CGPoint.zero
        func edge(_ a: CGPoint, _ b: CGPoint) {
            let turn = (b.x - a.x) * d.y - (b.y - a.y) * d.x
            guard turn != 0 else { return }   // along the sweep: sweeps out no area
            let quad = [a, b, CGPoint(x: b.x + d.x, y: b.y + d.y), CGPoint(x: a.x + d.x, y: a.y + d.y)]
            // All wound one way, so the nonzero rule fills them all (opposite ones would cancel out where they overlap).
            band.addLines(between: turn > 0 ? quad : quad.reversed())
            band.closeSubpath()
        }
        face.flattened(threshold: 0.02).applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint: start = e.points[0]; last = start
            case .addLineToPoint: edge(last, e.points[0]); last = e.points[0]
            case .closeSubpath: edge(last, start); last = start
            default: break   // flattened: lines only
            }
        }
        var end = CGAffineTransform(translationX: d.x, y: d.y)
        guard let moved = face.copy(using: &end) else { return face }
        return face.union(moved).union(band)
    }
    nonisolated(unsafe) private static let slabs: NSCache<NSString, CGPath> = {
        let cache = NSCache<NSString, CGPath>()
        cache.countLimit = 500   // keyed by place as well as shape: moving art added one after another
        return cache
    }()

    // MARK: Outlines (wobli's builders)

    static func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat? = nil) -> Outline {
        let ry = ry ?? rx
        return Outline(path: Path(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2)))
    }

    static func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 0) -> Outline {
        poly([CGPoint(x: x, y: y), CGPoint(x: x + w, y: y), CGPoint(x: x + w, y: y + h), CGPoint(x: x, y: y + h)], r)
    }

    static func poly(_ points: [CGPoint], _ r: CGFloat) -> Outline { poly(points, radii: [r]) }

    /// A closed polygon with circular fillets (one radius for all, or one per corner), and the creases its convex
    /// corners make as a slab. wobli's poly, step for step.
    static func poly(_ points: [CGPoint], radii: [CGFloat]) -> Outline {
        let n = points.count
        var area: CGFloat = 0
        for i in 0..<n { area += points[i].x * points[(i + 1) % n].y - points[(i + 1) % n].x * points[i].y }
        var path = Path()
        var marks: [Crease] = []
        for i in 0..<n {
            let (P, A, B) = (points[i], points[(i + n - 1) % n], points[(i + 1) % n])
            let rad = radii.count == 1 ? radii[0] : (i < radii.count ? radii[i] : 0)
            let (ua, ub) = (CGVector(dx: A.x - P.x, dy: A.y - P.y), CGVector(dx: B.x - P.x, dy: B.y - P.y))
            let (la, lb) = (hypot(ua.dx, ua.dy), hypot(ub.dx, ub.dy))
            let cosine = (ua.dx * ub.dx + ua.dy * ub.dy) / (la * lb)
            let half = acos(max(-1, min(1, cosine))) / 2
            var t = rad > 0 && half > 1e-3 ? rad / tan(half) : 0
            t = min(t, la / 2, lb / 2)
            let rr = t * tan(half)
            let T1 = CGPoint(x: P.x + ua.dx / la * t, y: P.y + ua.dy / la * t)
            let T2 = CGPoint(x: P.x + ub.dx / lb * t, y: P.y + ub.dy / lb * t)
            if i == 0 { path.move(to: T1) }
            else if let now = path.currentPoint, hypot(now.x - T1.x, now.y - T1.y) > 1e-3 { path.addLine(to: T1) }
            // The fillet as one curve. (Core Graphics' tangent arc slips in a sliver of line first, and a thick mitred
            // outline throws a spike off every sliver: the cookie's 48 corners came out hairy.)
            if rr > 1e-3 {
                let handle = 4 / 3 * tan((.pi - 2 * half) / 4) * rr
                func toward(_ from: CGPoint) -> CGPoint {
                    let l = hypot(P.x - from.x, P.y - from.y)
                    return l > 0 ? CGPoint(x: from.x + (P.x - from.x) / l * handle, y: from.y + (P.y - from.y) / l * handle) : from
                }
                path.addCurve(to: T2, control1: toward(T1), control2: toward(T2))
            } else if hypot(T2.x - T1.x, T2.y - T1.y) > 1e-3 {
                path.addLine(to: T2)
            }
            let cross = ua.dx * ub.dy - ua.dy * ub.dx
            // A corner rounded into its neighbour (a pill's end) turns smoothly, with no crease.
            let round = rad > 0 && t >= min(la, lb) / 2 - 1e-6
            if cross != 0 && area != 0 && (cross > 0) != (area > 0) && !round {
                var (bx, by) = (ua.dx / la + ub.dx / lb, ua.dy / la + ub.dy / lb)
                let bl = hypot(bx, by) > 0 ? hypot(bx, by) : 1
                (bx, by) = (bx / bl, by / bl)
                let k = half > 1e-3 ? rr / sin(half) - rr : 0
                // Each edge's normal, turned away from the bisector, which points inside.
                func out(_ u: CGVector, _ l: CGFloat) -> CGVector {
                    let (nx, ny) = (-u.dy / l, u.dx / l)
                    return nx * bx + ny * by > 0 ? CGVector(dx: -nx, dy: -ny) : CGVector(dx: nx, dy: ny)
                }
                marks.append(Crease(at: CGPoint(x: P.x + bx * k, y: P.y + by * k), na: out(ua, la), nb: out(ub, lb)))
            }
        }
        path.closeSubpath()
        return Outline(path: path, creases: marks)
    }

    /// An open line through the points.
    static func line(_ points: CGPoint...) -> Outline {
        var path = Path()
        path.addLines(points)
        return Outline(path: path)
    }

    /// An open circular arc, in degrees clockwise from three o'clock.
    static func arc(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ from: Double, _ to: Double) -> Outline {
        var path = Path()
        path.addArc(center: CGPoint(x: cx, y: cy), radius: r, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: to < from)
        return Outline(path: path)
    }

    /// A four point sparkle with concave sides.
    static func spark(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, pinch: CGFloat = 0.28) -> Outline {
        let q = r * pinch
        var path = Path()
        path.move(to: CGPoint(x: cx, y: cy - r))
        path.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + q, y: cy - q))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx + q, y: cy + q))
        path.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - q, y: cy + q))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx - q, y: cy - q))
        path.closeSubpath()
        return Outline(path: path)
    }

    /// A path written as SVG path data, as the website's scenes write their odd shapes: absolute M, L, C, Q and Z only.
    static func svg(_ d: String, _ transform: CGAffineTransform = .identity) -> Outline {
        var tokens: [String] = []
        var number = ""
        func flush() { if !number.isEmpty { tokens.append(number); number = "" } }
        for ch in d {
            if "MLCQZ".contains(ch) { flush(); tokens.append(String(ch)) }
            else if ch == " " || ch == "," { flush() }
            else if ch == "-" && !number.isEmpty && number.last != "e" { flush(); number.append(ch) }
            else { number.append(ch) }
        }
        flush()
        var path = Path()
        var i = 0
        var command = "M"
        // A path cut short (a number missing at the end) reads 0, rather than indexing past the end and crashing.
        func next() -> CGFloat { defer { i += 1 }; return i < tokens.count ? CGFloat(Double(tokens[i]) ?? 0) : 0 }
        func point() -> CGPoint { let x = next(); return CGPoint(x: x, y: next()) }
        while i < tokens.count {
            if Double(tokens[i]) == nil { command = tokens[i]; i += 1 }
            switch command {
            case "M": path.move(to: point()); command = "L"
            case "L": path.addLine(to: point())
            case "C": let (c1, c2) = (point(), point()); path.addCurve(to: point(), control1: c1, control2: c2)
            case "Q": let c1 = point(); path.addQuadCurve(to: point(), control: c1)
            case "Z": path.closeSubpath(); command = "?"
            default: i += 1
            }
        }
        return Outline(path: path.applying(transform))
    }
}

/// Values a track can ease between.
protocol Tweenable { static func mix(_ a: Self, _ b: Self, _ y: Double) -> Self }
extension Double: Tweenable { static func mix(_ a: Double, _ b: Double, _ y: Double) -> Double { a + (b - a) * y } }
extension CGPoint: Tweenable {
    static func mix(_ a: CGPoint, _ b: CGPoint, _ y: Double) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * y, y: a.y + (b.y - a.y) * y) }
}

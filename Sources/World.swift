import Foundation
import simd

struct RoadPoint { var p: F3; var dir: F2; var curv: Float; var s: Float }
struct PaceNote { var s: Float; var left: Bool; var grade: Int; var text: String; var length: Float }
struct Instance { var posScale: F4; var rot: F4 }   // rot = cos, sin, teinte, variante
struct Collider { var p: F2; var r: Float; var y: Float; var kind: UInt8 } // 0 arbre, 1 rocher, 2 glissière
struct RailRun { var pts: [F3]; var side: Float }

/// Montagne, érosion, tracé de la spéciale et dispersion de la végétation.
final class World {
    static let N = 4096                 // 1 m par échantillon
    static let half: Float = 2048
    static let FN = 1024                // lointain : 16 m par échantillon, 16 km de côté
    static let farHalf: Float = 8192
    static let roadHalf: Float = 3.7
    static let snowLine: Float = 262
    static let fordPos = F2(-40, -897)

    let height = UnsafeMutablePointer<Float>.allocate(capacity: N * N)
    let roadDist = UnsafeMutablePointer<Float>.allocate(capacity: N * N)
    let farHeight = UnsafeMutablePointer<Float>.allocate(capacity: FN * FN)
    let forest = UnsafeMutablePointer<UInt8>.allocate(capacity: 1024 * 1024)
    var road: [RoadPoint] = []
    var notes: [PaceNote] = []
    var trees: [Instance] = []
    var rocks: [Instance] = []
    var rails: [RailRun] = []
    var colliders: [Collider] = []
    private var colliderGrid: [Int32: [Int32]] = [:]
    var startS: Float = 24
    var finishS: Float = 0
    var mips: [[F2]] = []               // min/max par nœud du quadtree

    init(progress: (String) -> Void = { _ in }) {
        progress("Tracé de la spéciale")
        buildRoadPlan()
        progress("Soulèvement et érosion de la montagne")
        buildTerrain()
        progress("Forêts et éboulis")
        scatter()
        buildRails()
        buildColliderGrid()
        buildNotes()
        buildMips()
    }

    // MARK: Tracé

    private func buildRoadPlan() {
        var c: [F2] = []
        func p(_ x: Float, _ z: Float) { c.append(F2(x, z)) }
        func hairpin(_ x: Float, _ z: Float, _ r: Float, _ a0: Float, _ a1: Float) {
            for i in 0...4 {
                let a = lerp(a0, a1, Float(i) / 4) * .pi / 180
                c.append(F2(x + cos(a) * r, z + sin(a) * r))
            }
        }
        p(-700, -835); p(-560, -868); p(-400, -905); p(-230, -878); p(-120, -888); p(-40, -897); p(50, -892)
        p(180, -850); p(330, -790); p(455, -705); p(520, -585); p(600, -490)
        hairpin(700, -420, 23, -80, 80)
        p(570, -388); p(410, -335); p(260, -345)
        hairpin(130, -290, 19, -100, -260)
        p(250, -252); p(390, -170); p(515, -160)
        hairpin(640, -100, 19, -80, 80)
        p(500, -72); p(330, -15); p(140, -75); p(-60, -15); p(-250, -70); p(-420, -45)
        hairpin(-560, 10, 21, -100, -260)
        p(-430, 42); p(-290, 118); p(-150, 128)
        hairpin(-20, 190, 17, -80, 80)
        p(-150, 238); p(-320, 208); p(-500, 262); p(-640, 350); p(-705, 480); p(-620, 600); p(-460, 645)
        p(-280, 605); p(-120, 690); p(30, 805); p(205, 818); p(370, 895); p(465, 1030); p(485, 1170); p(420, 1310); p(330, 1420)

        // Catmull-Rom centripète : pas de boucles parasites dans les épingles.
        var fine: [F2] = []
        for i in 0..<(c.count - 1) {
            let p0 = i > 0 ? c[i - 1] : c[0] * 2 - c[1]
            let p1 = c[i], p2 = c[i + 1]
            let p3 = i + 2 < c.count ? c[i + 2] : p2 * 2 - p1
            let t1 = sqrt(length(p1 - p0)), t2 = t1 + sqrt(length(p2 - p1)), t3 = t2 + sqrt(length(p3 - p2))
            for k in 0..<64 {
                let t = lerp(t1, t2, Float(k) / 64)
                let a1 = p0 * ((t1 - t) / t1) + p1 * (t / t1)
                let a2 = p1 * ((t2 - t) / (t2 - t1)) + p2 * ((t - t1) / (t2 - t1))
                let a3 = p2 * ((t3 - t) / (t3 - t2)) + p3 * ((t - t2) / (t3 - t2))
                let b1 = a1 * ((t2 - t) / t2) + a2 * (t / t2)
                let b2 = a2 * ((t3 - t) / (t3 - t1)) + a3 * ((t - t1) / (t3 - t1))
                fine.append(b1 * ((t2 - t) / (t2 - t1)) + b2 * ((t - t1) / (t2 - t1)))
            }
        }
        // Rééchantillonnage à pas constant de 2 m.
        func resample(_ f: [F2]) -> [F2] {
            var pts: [F2] = [f[0]]
            var acc: Float = 0
            for i in 1..<f.count {
                var a = f[i - 1]
                let b = f[i]
                var d = length(b - a)
                while acc + d >= 2 {
                    let q = a + (b - a) * ((2 - acc) / d)
                    pts.append(q); a = q; d = length(b - a); acc = 0
                }
                acc += d
            }
            return pts
        }
        // Virages intermédiaires, effacés près des épingles, du départ et du gué.
        let raw = resample(fine)
        var calm = [Float](repeating: 1, count: raw.count)
        for i in 6..<(raw.count - 6) {
            let a = normalize(raw[i] - raw[i - 5]), b = normalize(raw[i + 5] - raw[i])
            let k = abs(atan2(a.x * b.y - a.y * b.x, dot(a, b))) / 10
            if k > 1 / 45 { for j in max(0, i - 45)...min(raw.count - 1, i + 45) { calm[j] = min(calm[j], smooth(8, 45, abs(Float(j - i)))) } }
        }
        var pts = raw
        for i in 1..<(raw.count - 1) {
            let d = normalize(raw[i + 1] - raw[i - 1]), s = Float(i) * 2
            let m = calm[i] * smooth(90, 200, s) * smooth(60, 220, Float(raw.count) * 2 - s) * smooth(40, 130, length(raw[i] - World.fordPos))
            pts[i] = raw[i] + F2(-d.y, d.x) * (m * (Noise.perlin(s / 165, 8.4) * 40 + Noise.perlin(s / 85, 2.4) * 7))
        }
        pts = resample(pts)
        for _ in 0..<6 {
            var q = pts
            for i in 1..<(pts.count - 1) { q[i] = pts[i] * 0.5 + (pts[i - 1] + pts[i + 1]) * 0.25 }
            pts = q
        }
        road = pts.enumerated().map { RoadPoint(p: F3($1.x, 0, $1.y), dir: F2(1, 0), curv: 0, s: Float($0) * 2) }
        let n = road.count
        for i in 0..<n {
            let a = road[max(0, i - 1)].p, b = road[min(n - 1, i + 1)].p
            road[i].dir = normalize(F2(b.x - a.x, b.z - a.z))
        }
        var k = [Float](repeating: 0, count: n)
        for i in 2..<(n - 2) {
            let a = road[i - 2].dir, b = road[i + 2].dir
            k[i] = atan2(a.x * b.y - a.y * b.x, dot(a, b)) / 8
        }
        for i in 0..<n {
            var s: Float = 0, w: Float = 0
            for j in max(0, i - 3)...min(n - 1, i + 3) { s += k[j]; w += 1 }
            road[i].curv = s / w
        }
        finishS = road[n - 1].s - 90
    }

    // MARK: Relief

    private func macro(_ x: Float, _ z: Float, _ dRoad: Float) -> Float {
        let wx = x + Noise.fbm(x / 700, z / 700, 3) * 160
        let wz = z + Noise.fbm(x / 700 + 40, z / 700 + 11, 3) * 160
        let ramp = 9 + 352 * smooth(-960, 1230, z)
        let mid = Noise.fbm(wx / 380, wz / 380, 4) * 62 * smooth(12, 260, dRoad)
        let r = Noise.ridged(wx / 3300 + 3.7, wz / 3300 + 1.3, 9)
        let far = smooth(1500, 5200, length(F2(x, z)))
        let mtn = pow(max(r, 0), 1.45) * (980 + 700 * far) * smooth(110, 1150, dRoad)
        var h = max(ramp + mid + mtn, 5)
        let e = length(F2(x / 500, (z + 1235) / 300)) + Noise.fbm(x / 170, z / 170, 3) * 0.22
        h = lerp(-13, h, smooth(0.72, 1.22, e))
        return h
    }

    private func buildTerrain() {
        let coarse = stride(from: 0, to: road.count, by: 10).map { F2(road[$0].p.x, road[$0].p.z) }
        func dRoadCoarse(_ x: Float, _ z: Float) -> Float {
            var m: Float = 1e12
            for c in coarse { let dx = c.x - x, dz = c.y - z; m = min(m, dx * dx + dz * dz) }
            return m.squareRoot()
        }
        let FN = World.FN, N = World.N
        let far = farHeight
        parallel(FN) { j in
            for i in 0..<FN {
                let x = Float(i) * 16 - World.farHalf, z = Float(j) * 16 - World.farHalf
                far[j * FN + i] = self.macro(x, z, dRoadCoarse(x, z))
            }
        }
        // Base à 4 m, puis érosion hydraulique par gouttes.
        let M = 1025
        let base = UnsafeMutablePointer<Float>.allocate(capacity: M * M)
        let orig = UnsafeMutablePointer<Float>.allocate(capacity: M * M)
        defer { base.deallocate(); orig.deallocate() }
        parallel(M) { j in
            for i in 0..<M {
                let x = Float(i) * 4 - World.half, z = Float(j) * 4 - World.half
                let h = self.macro(x, z, dRoadCoarse(x, z))
                base[j * M + i] = h; orig[j * M + i] = h
            }
        }
        erode(base, M)
        parallel(M) { j in
            for i in 0..<M {
                let e = max(abs(Float(i) - 512), abs(Float(j) - 512)) * 4
                let k = smooth(1700, 1960, e)
                base[j * M + i] = lerp(base[j * M + i], orig[j * M + i], k)
            }
        }
        func baseAt(_ x: Float, _ z: Float) -> Float {
            let u = clampf((x + World.half) / 4, 1, Float(M) - 3), v = clampf((z + World.half) / 4, 1, Float(M) - 3)
            let i = Int(u), j = Int(v)
            let fx = u - Float(i), fz = v - Float(j)
            func cr(_ a: Float, _ b: Float, _ c: Float, _ d: Float, _ t: Float) -> Float {
                b + 0.5 * t * (c - a + t * (2 * a - 5 * b + 4 * c - d + t * (3 * (b - c) + d - a)))
            }
            func row(_ jj: Int) -> Float {
                let q = base + (jj * M + i - 1)
                return cr(q[0], q[1], q[2], q[3], fx)
            }
            return cr(row(j - 1), row(j), row(j + 1), row(j + 2), fz)
        }

        // Profil en long : terrain lissé, pente bornée, gué au niveau du lac.
        let n = road.count
        var h = road.map { baseAt($0.p.x, $0.p.z) }
        for _ in 0..<260 {
            var q = h
            for i in 1..<(n - 1) { q[i] = h[i] * 0.4 + (h[i - 1] + h[i + 1]) * 0.3 }
            h = q
        }
        let maxStep: Float = 0.115 * 2
        for _ in 0..<60 {
            for i in 1..<n { h[i] = clampf(h[i], h[i - 1] - maxStep, h[i - 1] + maxStep) }
            for i in stride(from: n - 2, through: 0, by: -1) { h[i] = clampf(h[i], h[i + 1] - maxStep, h[i + 1] + maxStep) }
        }
        for i in 0..<n {
            h[i] = max(h[i], 1.9)
            // Petites bosses pour faire décoller la voiture par endroits.
            h[i] += 0.55 * sin(road[i].s / 31) * smooth(0.2, 0.7, Noise.perlin(road[i].s / 210, 3.3) + 0.3)
            let d = length(F2(road[i].p.x, road[i].p.z) - World.fordPos)
            h[i] = lerp(-0.20, h[i], smooth(8, 58, d))
        }
        for _ in 0..<8 {
            var q = h
            for i in 1..<(n - 1) { q[i] = h[i] * 0.5 + (h[i - 1] + h[i + 1]) * 0.25 }
            h = q
        }
        for i in 0..<n { road[i].p.y = h[i] }

        // Terrain fin : agrandissement bicubique, détail rocheux, puis emprise de la route.
        let hp = height, rd = roadDist
        let pts = road
        let R: Float = 46
        parallel(128) { band in
            let j0 = band * N / 128, j1 = (band + 1) * N / 128, rows = j1 - j0
            var sw = [Float](repeating: 0, count: rows * N)
            var sh = [Float](repeating: 0, count: rows * N)
            for j in j0..<j1 { for i in 0..<N { rd[j * N + i] = 60 } }
            let z0 = Float(j0) - World.half - R, z1 = Float(j1) - World.half + R
            for k in 0..<(n - 1) {
                let a = pts[k].p, b = pts[k + 1].p
                if a.z < z0 || a.z > z1 { continue }
                let ab = F2(b.x - a.x, b.z - a.z), l2 = dot(ab, ab)
                let i0 = max(0, Int(a.x + World.half - R)), i1 = min(N - 1, Int(a.x + World.half + R))
                let jj0 = max(j0, Int(a.z + World.half - R)), jj1 = min(j1 - 1, Int(a.z + World.half + R))
                if jj0 > jj1 { continue }
                for j in jj0...jj1 {
                    for i in i0...i1 {
                        let px = Float(i) - World.half - a.x, pz = Float(j) - World.half - a.z
                        let t = clampf((px * ab.x + pz * ab.y) / l2, 0, 1)
                        let dx = px - ab.x * t, dz = pz - ab.y * t
                        let d2 = dx * dx + dz * dz
                        if d2 > R * R { continue }
                        let w = 1 / ((d2 + 0.6) * (d2 + 0.6) * (d2 + 0.6))
                        let q = (j - j0) * N + i
                        sw[q] += w; sh[q] += w * lerp(a.y, b.y, t)
                        let d = d2.squareRoot()
                        if d < abs(rd[j * N + i]) { rd[j * N + i] = (ab.x * pz - ab.y * px) > 0 ? d : -d }
                    }
                }
            }
            for j in j0..<j1 {
                for i in 0..<N {
                    let x = Float(i) - World.half, z = Float(j) - World.half
                    var y = baseAt(x, z)
                    let gx = baseAt(x + 3, z) - baseAt(x - 3, z), gz = baseAt(x, z + 3) - baseAt(x, z - 3)
                    let slope = (gx * gx + gz * gz).squareRoot() / 6
                    let d = abs(rd[j * N + i])
                    let edge = 1 - smooth(1850, 2000, max(abs(x), abs(z)))
                    let rough = smooth(0.35, 0.95, slope)
                    let detail = (Noise.ridged(x / 23, z / 23, 4) - 0.45) * 5.5 * rough + Noise.fbm(x / 11, z / 11, 3) * 0.8
                    y += detail * smooth(5, 20, d) * edge
                    // Ruisseau qui relie le gué au lac.
                    let f = World.fordPos
                    let sx = clampf((z - (f.y - 130)) / 152, 0, 1)
                    let cx = f.x + sin((z - f.y) / 26) * 5
                    let ds = length(F2(x - cx, z - lerp(f.y - 130, f.y + 22, sx)))
                    y = lerp(min(y, -0.75), y, smooth(6, 24, ds))
                    let q = (j - j0) * N + i
                    if sw[q] > 0 {
                        let hr = sh[q] / sw[q]
                        let nearFord = 1 - smooth(20, 60, length(F2(x, z) - f))
                        // Talus : court en déblai, plus long en remblai.
                        let reach = lerp(22, 32, smooth(-4, 4, hr - y))
                        var t = smooth(5.2, reach, d)
                        t = lerp(t, smooth(4.4, 9, d), nearFord)
                        y = lerp(hr, y, t)
                        let ditch = smooth(4.2, 5.1, d) * (1 - smooth(5.3, 6.8, d))
                        let snow = smooth(World.snowLine - 25, World.snowLine + 25, hr)
                        y += ditch * lerp(-0.28, 0.0, snow) * (1 - nearFord)
                        y += smooth(4.3, 5.4, d) * (1 - smooth(6.6, 9.5, d)) * snow * (0.75 + 0.5 * Noise.perlin(x / 5, z / 5))
                    }
                    hp[j * N + i] = y
                }
            }
        }
    }

    private func erode(_ map: UnsafeMutablePointer<Float>, _ M: Int) {
        let scale: Float = 1 / 2000
        for i in 0..<(M * M) { map[i] *= scale }
        var brush: [(Int, Int, Float)] = []
        var sum: Float = 0
        for y in -3...3 { for x in -3...3 {
            let d = Float(x * x + y * y).squareRoot()
            if d < 3 { brush.append((x, y, 3 - d)); sum += 3 - d }
        } }
        brush = brush.map { ($0.0, $0.1, $0.2 / sum) }
        var rng = RNG(4242)
        for _ in 0..<420_000 {
            var x = rng.range(5, Float(M - 7)), y = rng.range(5, Float(M - 7))
            var dx: Float = 0, dy: Float = 0, speed: Float = 1, water: Float = 1, sed: Float = 0
            for _ in 0..<34 {
                let ix = Int(x), iy = Int(y), idx = iy * M + ix
                let u = x - Float(ix), v = y - Float(iy)
                let nw = map[idx], ne = map[idx + 1], sw = map[idx + M], se = map[idx + M + 1]
                let gx = (ne - nw) * (1 - v) + (se - sw) * v
                let gy = (sw - nw) * (1 - u) + (se - ne) * u
                let h = nw * (1 - u) * (1 - v) + ne * u * (1 - v) + sw * (1 - u) * v + se * u * v
                dx = dx * 0.06 - gx * 0.94; dy = dy * 0.06 - gy * 0.94
                let l = (dx * dx + dy * dy).squareRoot()
                if l < 1e-9 { break }
                dx /= l; dy /= l
                x += dx; y += dy
                if x < 5 || y < 5 || x > Float(M - 7) || y > Float(M - 7) { break }
                let jx = Int(x), jy = Int(y), jd = jy * M + jx
                let u2 = x - Float(jx), v2 = y - Float(jy)
                let nh = map[jd] * (1 - u2) * (1 - v2) + map[jd + 1] * u2 * (1 - v2) + map[jd + M] * (1 - u2) * v2 + map[jd + M + 1] * u2 * v2
                let dh = nh - h
                let cap = max(-dh * speed * water * 4, 0.00004)
                if sed > cap || dh > 0 {
                    let dep = dh > 0 ? min(dh, sed) : (sed - cap) * 0.3
                    sed -= dep
                    map[idx] += dep * (1 - u) * (1 - v); map[idx + 1] += dep * u * (1 - v)
                    map[idx + M] += dep * (1 - u) * v; map[idx + M + 1] += dep * u * v
                } else {
                    let e = min((cap - sed) * 0.32, -dh)
                    for b in brush { map[(iy + b.1) * M + ix + b.0] -= e * b.2 }
                    sed += e
                }
                speed = max(speed * speed - dh * 4, 0).squareRoot()
                water *= 0.985
            }
        }
        for i in 0..<(M * M) { map[i] /= scale }
    }

    // MARK: Requêtes

    @inline(__always) func h(_ x: Float, _ z: Float) -> Float {
        let u = clampf(x + World.half, 0, Float(World.N) - 1.01), v = clampf(z + World.half, 0, Float(World.N) - 1.01)
        let i = Int(u), j = Int(v), N = World.N
        let fx = u - Float(i), fz = v - Float(j)
        let q = height + (j * N + i)
        return lerp(lerp(q[0], q[1], fx), lerp(q[N], q[N + 1], fx), fz)
    }
    func normal(_ x: Float, _ z: Float, _ e: Float = 0.8) -> F3 {
        normalize(F3(h(x - e, z) - h(x + e, z), 2 * e, h(x, z - e) - h(x, z + e)))
    }
    func lateral(_ x: Float, _ z: Float) -> Float {
        let i = Int(clampf(x + World.half, 0, Float(World.N) - 1)), j = Int(clampf(z + World.half, 0, Float(World.N) - 1))
        return roadDist[j * World.N + i]
    }
    func roadAt(_ s: Float) -> RoadPoint {
        let u = clampf(s / 2, 0, Float(road.count) - 1.01)
        let i = Int(u), f = u - Float(i)
        let a = road[i], b = road[i + 1]
        return RoadPoint(p: lerp(a.p, b.p, f), dir: normalize(a.dir + (b.dir - a.dir) * f), curv: lerp(a.curv, b.curv, f), s: s)
    }
    /// Recherche locale autour du dernier index connu : évite de sauter d'un lacet à l'autre.
    func nearest(_ p: F3, hint: Int, window: Int = 40) -> Int {
        var best = hint, bd: Float = 1e12
        for i in max(0, hint - window)...min(road.count - 1, hint + window) {
            let d = length_squared(F2(road[i].p.x - p.x, road[i].p.z - p.z))
            if d < bd { bd = d; best = i }
        }
        return best
    }

    // MARK: Végétation et rochers

    private func scatter() {
        let fp = forest
        parallel(1024) { j in
            for i in 0..<1024 {
                let x = Float(i) * 4 - World.half, z = Float(j) * 4 - World.half
                let y = self.h(x, z), n = self.normal(x, z, 4)
                var d = smooth(-0.12, 0.22, Noise.fbm(x / 190 + 7, z / 190 + 3, 4) + 0.10)
                d *= 1 - smooth(215, 285, y + Noise.perlin(x / 60, z / 60) * 32)
                d *= smooth(0.70, 0.84, n.y) * smooth(1.6, 4, y)
                fp[j * 1024 + i] = UInt8(clampf(d, 0, 1) * 255)
            }
        }
        var rng = RNG(99)
        func forestAt(_ x: Float, _ z: Float) -> Float {
            let i = Int(clampf((x + World.half) / 4, 0, 1023)), j = Int(clampf((z + World.half) / 4, 0, 1023))
            return Float(fp[j * 1024 + i]) / 255
        }
        var gz: Float = -1990
        while gz < 1990 {
            var gx: Float = -1990
            while gx < 1990 {
                let x = gx + rng.range(-3.1, 3.1), z = gz + rng.range(-3.1, 3.1)
                let f = forestAt(x, z), r = rng.next(), t = rng.next(), sc = rng.next(), a = rng.range(0, 6.283)
                gx += 6.4
                let d = abs(lateral(x, z))
                if d < 7.5 { continue }
                let y = h(x, z)
                let lone: Float = (y > 2 && y < 235 && d > 9) ? 0.012 : 0
                if r > f * 0.74 + lone { continue }
                // Mélèzes dorés par bosquets, sapins ailleurs.
                let larch = Noise.fbm(x / 130 + 90, z / 130, 2) + (t - 0.5) * 0.35 > 0.06
                let size = (larch ? lerp(9, 17, sc) : lerp(8, 21, sc)) * lerp(1, 0.62, smooth(150, 270, y))
                let variant: Float = larch ? 2 : (t > 0.5 ? 1 : 0)
                trees.append(Instance(posScale: F4(x, y - 0.25, z, size), rot: F4(cos(a), sin(a), sc * 0.6 + t * 0.4, variant)))
                if d < 34 { colliders.append(Collider(p: F2(x, z), r: size * 0.018 + 0.12, y: y, kind: 0)) }
            }
            gz += 6.4
        }
        var tries = 0
        while rocks.count < 9000 && tries < 400_000 {
            tries += 1
            let nearRoad = rng.next() < 0.45
            var x = rng.range(-1700, 1700), z = rng.range(-1500, 1700)
            if nearRoad {
                let q = road[Int(rng.next() * Float(road.count - 1))]
                let l = rng.range(6.2, 40) * (rng.next() < 0.5 ? -1 : 1)
                x = q.p.x - q.dir.y * l; z = q.p.z + q.dir.x * l
            }
            let d = abs(lateral(x, z)), y = h(x, z), n = normal(x, z, 2)
            if y < -2 || d < 6 { continue }
            let want = 0.10 + 0.9 * smooth(0.12, 0.45, 1 - n.y) + (y < 1.5 ? 0.35 : 0)
            if rng.next() > want { continue }
            var s = 0.18 + pow(rng.next(), 5) * 3.4
            if d < 9 { s = min(s, 0.55) }
            if length(F2(x, z) - World.fordPos) < 14 { s = min(s, 0.4) }
            let a = rng.range(0, 6.283)
            rocks.append(Instance(posScale: F4(x, y - s * 0.22, z, s), rot: F4(cos(a), sin(a), rng.next(), Float(Int(rng.next() * 3.99)))))
            if d < 34 && s > 0.42 { colliders.append(Collider(p: F2(x, z), r: s * 0.8, y: y, kind: 1)) }
        }
    }

    private func buildRails() {
        for side in [Float(-1), 1] {
            var want = [Bool](repeating: false, count: road.count)
            for i in 8..<(road.count - 60) {
                let r = road[i]
                let q = F2(r.p.x - r.dir.y * side * 30, r.p.z + r.dir.x * side * 30)
                let outside = r.curv * side < 0.001
                let clear = abs(lateral(r.p.x - r.dir.y * side * 5, r.p.z + r.dir.x * side * 5)) > 4.6
                want[i] = r.p.y - h(q.x, q.y) > 3.2 && outside && clear && length(F2(r.p.x, r.p.z) - World.fordPos) > 60
            }
            var i = 0
            while i < want.count {
                if !want[i] { i += 1; continue }
                var j = i, gap = 0
                while j + 1 < want.count && gap < 8 { j += 1; gap = want[j] ? 0 : gap + 1 }
                j -= gap
                if j - i > 7 {
                    let a = max(4, i - 5), b = min(road.count - 5, j + 5)
                    var run: [F3] = []
                    for k in a...b {
                        let r = road[k]
                        let x = r.p.x - r.dir.y * side * 4.75, z = r.p.z + r.dir.x * side * 4.75
                        run.append(F3(x, r.p.y, z))
                        for t in 0..<3 where k < b {
                            let r2 = road[k + 1], f = Float(t) / 3
                            let e = F2(r2.p.x - r2.dir.y * side * 4.75, r2.p.z + r2.dir.x * side * 4.75)
                            colliders.append(Collider(p: F2(x, z) * (1 - f) + e * f, r: 0.16, y: r.p.y, kind: 2))
                        }
                    }
                    rails.append(RailRun(pts: run, side: side))
                }
                i = j + 1
            }
        }
    }

    private func buildColliderGrid() {
        for (i, c) in colliders.enumerated() {
            let k = Int32(Int(c.p.x + 2048) / 8) << 12 | Int32(Int(c.p.y + 2048) / 8)
            colliderGrid[k, default: []].append(Int32(i))
        }
    }
    func forColliders(near p: F2, _ f: (Collider) -> Void) {
        let cx = Int(p.x + 2048) / 8, cz = Int(p.y + 2048) / 8
        for i in (cx - 1)...(cx + 1) { for j in (cz - 1)...(cz + 1) {
            if let l = colliderGrid[Int32(i) << 12 | Int32(j)] { for c in l { f(colliders[Int(c)]) } }
        } }
    }

    // MARK: Notes du copilote

    private func buildNotes() {
        var i = Int(startS / 2)
        while i < road.count {
            if abs(road[i].curv) < 1 / 135 { i += 1; continue }
            let sgn = road[i].curv
            var j = i, peak: Float = 0, turn: Float = 0
            while j < road.count && road[j].curv * sgn > 0 && abs(road[j].curv) > 1 / 170 {
                peak = max(peak, abs(road[j].curv)); turn += abs(road[j].curv) * 2; j += 1
            }
            if turn > 0.22 {
                let r = 1 / peak
                let left = sgn < 0
                let g = r < 27 ? 0 : r < 38 ? 2 : r < 52 ? 3 : r < 75 ? 4 : r < 105 ? 5 : 6
                let dirT = left ? "gauche" : "droite"
                var t = g == 0 ? "Épingle \(dirT)" : "\(dirT.capitalized) \(g)"
                if Float(j - i) * 2 > 95 && g > 0 { t += " long" }
                notes.append(PaceNote(s: Float(i) * 2, left: left, grade: g, text: t, length: Float(j - i) * 2))
            }
            i = j + 1
        }
        let f = (0..<road.count).min { length(F2(road[$0].p.x, road[$0].p.z) - World.fordPos) < length(F2(road[$1].p.x, road[$1].p.z) - World.fordPos) }!
        notes.append(PaceNote(s: Float(f) * 2 - 12, left: false, grade: 9, text: "Attention, gué", length: 20))
        notes.sort { $0.s < $1.s }
    }

    private func buildMips() {
        var l0 = [F2](repeating: F2(1e9, -1e9), count: 512 * 512)
        l0.withUnsafeMutableBufferPointer { buf in
            let b = buf.baseAddress!
            parallel(512) { j in
                for i in 0..<512 {
                    let x0 = Float(i) * 32 - World.farHalf, z0 = Float(j) * 32 - World.farHalf
                    var lo: Float = 1e9, hi: Float = -1e9
                    if x0 >= -World.half && x0 < World.half && z0 >= -World.half && z0 < World.half {
                        for zz in stride(from: 0, through: 32, by: 2) { for xx in stride(from: 0, through: 32, by: 2) {
                            let y = self.h(x0 + Float(xx), z0 + Float(zz)); lo = min(lo, y); hi = max(hi, y)
                        } }
                    }
                    for zz in 0...2 { for xx in 0...2 {
                        let y = self.farHeight[min(j * 2 + zz, 1023) * 1024 + min(i * 2 + xx, 1023)]; lo = min(lo, y); hi = max(hi, y)
                    } }
                    b[j * 512 + i] = F2(lo - 4, hi + 4)
                }
            }
        }
        mips = [l0]
        var n = 256
        while n >= 1 {
            let p = mips.last!
            var q = [F2](repeating: .zero, count: n * n)
            for j in 0..<n { for i in 0..<n {
                let a = p[(j * 2) * n * 2 + i * 2], b = p[(j * 2) * n * 2 + i * 2 + 1]
                let c = p[(j * 2 + 1) * n * 2 + i * 2], d = p[(j * 2 + 1) * n * 2 + i * 2 + 1]
                q[j * n + i] = F2(min(min(a.x, b.x), min(c.x, d.x)), max(max(a.y, b.y), max(c.y, d.y)))
            } }
            mips.append(q); n /= 2
        }
    }
}

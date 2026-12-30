import Foundation
import simd

/// 40 octets, identique à `struct V` côté Metal.
struct Vtx {
    var px, py, pz, nx, ny, nz, u, v: Float
    var col: SIMD4<UInt8>     // rgb linéaire, a = 0 -> texture de panneau
    var mat: SIMD4<UInt8>     // rugosité, métal, émission, diffusion sous la surface
}

struct Mesh {
    var v: [Vtx] = []
    var i: [UInt32] = []

    static func c8(_ c: F3, _ a: Float = 1) -> SIMD4<UInt8> {
        let q = simd_clamp(F4(c, a), F4(repeating: 0), F4(repeating: 1)) * 255
        return SIMD4(UInt8(q.x), UInt8(q.y), UInt8(q.z), UInt8(q.w))
    }
    static func mat(_ rough: Float, _ metal: Float = 0, _ emis: Float = 0, _ sss: Float = 0) -> SIMD4<UInt8> {
        c8(F3(rough, metal, emis), sss)
    }
    @discardableResult
    mutating func add(_ p: F3, _ n: F3, _ uv: F2, _ c: SIMD4<UInt8>, _ m: SIMD4<UInt8>) -> UInt32 {
        v.append(Vtx(px: p.x, py: p.y, pz: p.z, nx: n.x, ny: n.y, nz: n.z, u: uv.x, v: uv.y, col: c, mat: m))
        return UInt32(v.count - 1)
    }
    mutating func quad(_ a: F3, _ b: F3, _ c: F3, _ d: F3, _ col: SIMD4<UInt8>, _ m: SIMD4<UInt8>,
                       uv: (F2, F2, F2, F2) = (F2(0, 1), F2(1, 1), F2(1, 0), F2(0, 0)), n nn: F3? = nil) {
        let n = nn ?? normalize(cross(b - a, c - a))
        let k = add(a, n, uv.0, col, m)
        add(b, n, uv.1, col, m); add(c, n, uv.2, col, m); add(d, n, uv.3, col, m)
        i += [k, k + 1, k + 2, k, k + 2, k + 3]
    }
    mutating func box(_ c: F3, _ h: F3, _ q: simd_quatf, _ col: SIMD4<UInt8>, _ m: SIMD4<UInt8>) {
        for ax in 0..<3 { for s in [Float(-1), 1] {
            var n = F3.zero, u = F3.zero, w = F3.zero
            n[ax] = s; u[(ax + 1) % 3] = 1; w[(ax + 2) % 3] = s
            let e = { (x: Float, y: Float) -> F3 in c + q.act((n + u * x + w * y) * h) }
            quad(e(-1, -1), e(1, -1), e(1, 1), e(-1, 1), col, m, n: q.act(n))
        } }
    }
    mutating func box(_ c: F3, _ h: F3, _ col: SIMD4<UInt8>, _ m: SIMD4<UInt8>) {
        box(c, h, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), col, m)
    }
    /// Solide de révolution : profil (rayon, position sur l'axe z).
    mutating func lathe(_ prof: [F2], _ seg: Int, _ col: SIMD4<UInt8>, _ m: SIMD4<UInt8>, center: F3 = .zero,
                        q: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), mod: ((Int, Int) -> Float)? = nil) {
        for k in 0..<(prof.count - 1) {
            let a = prof[k], b = prof[k + 1]
            let t = b - a
            let nrm = normalize(F2(t.y, -t.x))
            let base = UInt32(v.count)
            for s in 0...seg {
                let an = Float(s) / Float(seg) * 2 * .pi
                let d = F3(cos(an), sin(an), 0)
                let ma = mod?(k, s) ?? 0, mb = mod?(k + 1, s) ?? 0
                let n = q.act(d * nrm.x + F3(0, 0, nrm.y))
                add(center + q.act(d * (a.x + ma) + F3(0, 0, a.y)), n, F2(Float(s) / Float(seg), Float(k)), col, m)
                add(center + q.act(d * (b.x + mb) + F3(0, 0, b.y)), n, F2(Float(s) / Float(seg), Float(k + 1)), col, m)
            }
            for s in 0..<seg {
                let o = base + UInt32(s) * 2
                i += [o, o + 1, o + 3, o, o + 3, o + 2]
            }
        }
    }
    mutating func tube(_ pts: [F3], _ r: Float, _ seg: Int, _ m: SIMD4<UInt8>, _ col: (Int) -> SIMD4<UInt8>) {
        let base = UInt32(v.count)
        for k in 0..<pts.count {
            let t = normalize(pts[min(k + 1, pts.count - 1)] - pts[max(0, k - 1)])
            let ref: F3 = abs(t.y) > 0.95 ? F3(1, 0, 0) : F3(0, 1, 0)
            let a = normalize(cross(t, ref)), b = cross(a, t)
            for s in 0...seg {
                let an = Float(s) / Float(seg) * 2 * .pi
                let d = a * cos(an) + b * sin(an)
                add(pts[k] + d * r, d, F2(Float(s) / Float(seg), Float(k)), col(k), m)
            }
        }
        let w = UInt32(seg + 1)
        for k in 0..<UInt32(pts.count - 1) { for s in 0..<UInt32(seg) {
            let o = base + k * w + s
            i += [o, o + 1, o + w + 1, o, o + w + 1, o + w]
        } }
    }
}

// MARK: - Carrosserie : champ de distance signé + « surface nets »

enum CarBody {
    static let axleF: Float = 1.27, axleR: Float = -1.27, wheelR: Float = 0.335, track: Float = 0.80
    static let lower: [F2] = [F2(2.00, 0.21), F2(2.07, 0.36), F2(2.06, 0.55), F2(1.97, 0.70), F2(1.55, 0.83), F2(1.02, 0.93),
                              F2(0.1, 0.96), F2(-1.2, 1.00), F2(-1.86, 1.00), F2(-1.97, 0.84), F2(-2.01, 0.52), F2(-1.93, 0.26), F2(-1.7, 0.20)]
    static let cabin: [F2] = [F2(1.14, 0.86), F2(0.40, 1.315), F2(0.05, 1.395), F2(-0.45, 1.415), F2(-1.05, 1.385), F2(-1.36, 1.32), F2(-1.80, 0.98), F2(-1.8, 0.8)]

    static func poly(_ p: F2, _ v: [F2]) -> Float {
        v.withUnsafeBufferPointer { v in
            var d = length_squared(p - v[0]), s: Float = 1
            var j = v.count - 1
            for i in 0..<v.count {
                let e = v[j] - v[i], w = p - v[i]
                let b = w - e * clampf(dot(w, e) / dot(e, e), 0, 1)
                d = min(d, length_squared(b))
                let c1 = p.y >= v[i].y, c2 = p.y < v[j].y, c3 = e.x * w.y > e.y * w.x
                if (c1 && c2 && c3) || (!c1 && !c2 && !c3) { s = -s }
                j = i
            }
            return s * d.squareRoot()
        }
    }
    @inline(__always) static func smin(_ a: Float, _ b: Float, _ k: Float) -> Float {
        let h = max(k - abs(a - b), 0) / k
        return min(a, b) - h * h * k * 0.25
    }
    @inline(__always) static func smax(_ a: Float, _ b: Float, _ k: Float) -> Float { -smin(-a, -b, k) }
    @inline(__always) static func rbox(_ p: F3, _ h: F3, _ r: Float) -> Float {
        let q = abs(p) - h + r
        return length(max(q, F3(repeating: 0))) + min(max(q.x, max(q.y, q.z)), 0) - r
    }

    static func sdf(_ p: F3) -> Float {
        let x = p.x, y = p.y, z = abs(p.z), xy = F2(x, y)
        var w: Float = 0.845
        let fr = smooth(0.9, 2.25, x), re = smooth(-1.2, -2.2, x)
        w -= 0.24 * fr * fr + 0.10 * re
        w -= 0.10 * pow(abs(y - 0.56) / 0.45, 2)
        w -= 0.018 * smooth(0.035, 0, abs(y - 0.70 - x * 0.02))      // pli de caisse
        var d = smax(poly(xy, lower), z - w, 0.13)
        let cw = 0.755 - (y - 0.95) * 0.40 - 0.05 * smooth(0.2, 1.2, x) - 0.06 * smooth(-0.8, -1.8, x)
        d = smin(d, smax(poly(xy, cabin), z - cw, 0.12), 0.06)
        // Nervures de capot
        d += 0.012 * smooth(0.05, 0, abs(z - 0.33 + (x - 1.0) * 0.08)) * smooth(0.98, 1.15, x) * smooth(1.95, 1.7, x) * smooth(0.75, 0.80, y) * -1
        // Ailes élargies de voiture de rallye
        for ax in [axleF, axleR] {
            let c = length(F2(x - ax, (y - 0.36) * 1.04)) - 0.50
            let fl = smax(smax(c, z - 0.925, 0.05), 0.5 - z, 0.05)
            d = smin(d, smax(fl, y - 0.87, 0.10), 0.07)
        }
        d = smin(d, rbox(F3(x, y - 0.235, z - 0.80), F3(0.86, 0.045, 0.07), 0.03), 0.04)     // bas de caisse
        d = smin(d, rbox(F3(x - 2.03, y - 0.215, z), F3(0.13, 0.022, 0.74), 0.018), 0.03)    // lame avant
        d = smin(d, rbox(F3(x - 0.02, y - 1.425, z), F3(0.21, 0.052, 0.15), 0.035), 0.05)    // prise d'air de toit
        // Creux
        for ax in [axleF, axleR] {
            let c = length(F2(x - ax, y - 0.355)) - 0.405
            d = smax(d, -max(c, 0.50 - z), 0.018)
        }
        d = smax(d, -rbox(F3(x - 2.08, y - 0.41, z), F3(0.10, 0.085, 0.50), 0.03), 0.02)     // calandre basse
        d = smax(d, -rbox(F3(x - 2.05, y - 0.40, z - 0.665), F3(0.10, 0.075, 0.085), 0.03), 0.02)
        d = smax(d, -rbox(F3(x - 0.25, y - 1.435, z), F3(0.08, 0.026, 0.115), 0.01), 0.01)
        d = smax(d, -rbox(F3(x + 2.03, y - 0.30, z), F3(0.10, 0.07, 0.42), 0.02), 0.02)      // diffuseur
        return d
    }

    static func build() -> Mesh {
        let cell: Float = 0.0145
        let lo = F3(-2.16, 0.10, -1.02), hi = F3(2.22, 1.56, 1.02)
        let nx = Int((hi.x - lo.x) / cell), ny = Int((hi.y - lo.y) / cell), nz = Int((hi.z - lo.z) / cell)
        var g = [Float](repeating: 0, count: nx * ny * nz)
        g.withUnsafeMutableBufferPointer { b in
            let gp = b.baseAddress!
            parallel(nx) { i in
                for j in 0..<ny { for k in 0..<nz {
                    // Symétrie : on calcule un seul côté.
                    let z = lo.z + Float(k) * cell
                    gp[(i * ny + j) * nz + k] = sdf(lo + F3(Float(i) * cell, Float(j) * cell, z - lo.z))
                } }
            }
        }
        var m = Mesh()
        var idx = [Int32](repeating: -1, count: nx * ny * nz)
        let col = Mesh.c8(F3(1, 1, 1)), mt = Mesh.mat(0.3)
        func at(_ i: Int, _ j: Int, _ k: Int) -> Float { g[(i * ny + j) * nz + k] }
        for i in 0..<(nx - 1) { for j in 0..<(ny - 1) { for k in 0..<(nz - 1) {
            var s = F3.zero, c: Float = 0
            var cor = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
            cor = (at(i, j, k), at(i + 1, j, k), at(i, j + 1, k), at(i + 1, j + 1, k), at(i, j, k + 1), at(i + 1, j, k + 1), at(i, j + 1, k + 1), at(i + 1, j + 1, k + 1))
            let neg = (cor.0 < 0 ? 1 : 0) + (cor.1 < 0 ? 1 : 0) + (cor.2 < 0 ? 1 : 0) + (cor.3 < 0 ? 1 : 0) + (cor.4 < 0 ? 1 : 0) + (cor.5 < 0 ? 1 : 0) + (cor.6 < 0 ? 1 : 0) + (cor.7 < 0 ? 1 : 0)
            if neg == 0 || neg == 8 { continue }
            func e(_ a: Float, _ b: Float, _ pa: F3, _ pb: F3) {
                if (a < 0) != (b < 0) { s += pa + (pb - pa) * (a / (a - b)); c += 1 }
            }
            e(cor.0, cor.1, F3(0, 0, 0), F3(1, 0, 0)); e(cor.2, cor.3, F3(0, 1, 0), F3(1, 1, 0)); e(cor.4, cor.5, F3(0, 0, 1), F3(1, 0, 1)); e(cor.6, cor.7, F3(0, 1, 1), F3(1, 1, 1))
            e(cor.0, cor.2, F3(0, 0, 0), F3(0, 1, 0)); e(cor.1, cor.3, F3(1, 0, 0), F3(1, 1, 0)); e(cor.4, cor.6, F3(0, 0, 1), F3(0, 1, 1)); e(cor.5, cor.7, F3(1, 0, 1), F3(1, 1, 1))
            e(cor.0, cor.4, F3(0, 0, 0), F3(0, 0, 1)); e(cor.1, cor.5, F3(1, 0, 0), F3(1, 0, 1)); e(cor.2, cor.6, F3(0, 1, 0), F3(0, 1, 1)); e(cor.3, cor.7, F3(1, 1, 0), F3(1, 1, 1))
            var p = lo + (F3(Float(i), Float(j), Float(k)) + s / c) * cell
            let h: Float = 0.006
            func gr(_ p: F3) -> F3 {
                F3(sdf(p + F3(h, 0, 0)) - sdf(p - F3(h, 0, 0)), sdf(p + F3(0, h, 0)) - sdf(p - F3(0, h, 0)), sdf(p + F3(0, 0, h)) - sdf(p - F3(0, 0, h)))
            }
            var n = gr(p)
            p -= normalize(n) * sdf(p)
            n = gr(p)
            idx[(i * ny + j) * nz + k] = Int32(m.add(p, normalize(n), .zero, col, mt))
        } } }
        func vi(_ i: Int, _ j: Int, _ k: Int) -> UInt32 { UInt32(bitPattern: idx[(i * ny + j) * nz + k]) }
        for i in 1..<(nx - 1) { for j in 1..<(ny - 1) { for k in 1..<(nz - 1) {
            let a = at(i, j, k) < 0
            func face(_ q: (UInt32, UInt32, UInt32, UInt32)) {
                if q.0 == .max || q.1 == .max || q.2 == .max || q.3 == .max { return }
                m.i += a ? [q.0, q.1, q.2, q.0, q.2, q.3] : [q.0, q.2, q.1, q.0, q.3, q.2]
            }
            if a != (at(i + 1, j, k) < 0) { face((vi(i, j - 1, k - 1), vi(i, j, k - 1), vi(i, j, k), vi(i, j - 1, k))) }
            if a != (at(i, j + 1, k) < 0) { face((vi(i - 1, j, k - 1), vi(i - 1, j, k), vi(i, j, k), vi(i, j, k - 1))) }
            if a != (at(i, j, k + 1) < 0) { face((vi(i - 1, j - 1, k), vi(i, j - 1, k), vi(i, j, k), vi(i - 1, j, k))) }
        } } }
        return m
    }

    /// Aileron, rétroviseurs, rampe de phares, bavettes : pièces à arêtes nettes.
    static func parts() -> Mesh {
        var m = Mesh()
        let black = Mesh.c8(F3(0.018, 0.018, 0.02)), carbon = Mesh.mat(0.42), white = Mesh.c8(F3(0.80, 0.80, 0.78)), paint = Mesh.mat(0.28)
        let red = Mesh.c8(F3(0.78, 0.075, 0.02))
        func rz(_ a: Float) -> simd_quatf { simd_quatf(angle: a, axis: F3(0, 0, 1)) }
        m.box(F3(-1.80, 1.50, 0), F3(0.17, 0.013, 0.72), rz(-0.14), red, paint)
        m.box(F3(-1.66, 1.425, 0), F3(0.10, 0.010, 0.66), rz(-0.05), black, carbon)
        for s in [Float(-1), 1] {
            m.box(F3(-1.80, 1.455, 0.725 * s), F3(0.19, 0.085, 0.009), rz(-0.08), white, paint)
            m.box(F3(-1.60, 1.40, 0.34 * s), F3(0.13, 0.075, 0.012), rz(-0.35), black, carbon)
            m.lathe([F2(0, 0.055), F2(0.05, 0.05), F2(0.078, 0.02), F2(0.082, -0.03), F2(0, -0.035)], 14, red, paint,
                    center: F3(0.86, 1.04, 0.90 * s), q: simd_quatf(angle: .pi / 2, axis: F3(0, 1, 0)))
            m.box(F3(0.86, 1.00, 0.80 * s), F3(0.03, 0.013, 0.07), black, carbon)
            m.box(F3(axleR - 0.44, 0.25, 0.80 * s), F3(0.008, 0.11, 0.115), rz(0.10), black, Mesh.mat(0.7))
            m.box(F3(axleF - 0.46, 0.21, 0.79 * s), F3(0.008, 0.10, 0.115), rz(0.10), black, Mesh.mat(0.7))
            m.lathe([F2(0.036, -0.05), F2(0.042, 0.06), F2(0.034, 0.06), F2(0.030, -0.02), F2(0, -0.02)], 16, Mesh.c8(F3(0.35, 0.33, 0.30)), Mesh.mat(0.35, 1),
                    center: F3(-2.03, 0.27, 0.0 + 0.16 * s), q: simd_quatf(angle: -.pi / 2, axis: F3(0, 1, 0)))
        }
        // Rampe de quatre phares longue portée
        let fwd = simd_quatf(angle: .pi / 2, axis: F3(0, 1, 0))
        m.box(F3(1.99, 0.66, 0), F3(0.02, 0.012, 0.50), black, carbon)
        for z in [Float(-0.42), -0.15, 0.15, 0.42] {
            let c = F3(2.06, 0.745, z)
            m.lathe([F2(0, -0.075), F2(0.06, -0.06), F2(0.097, 0.0), F2(0.100, 0.03), F2(0.090, 0.032)], 26, black, carbon, center: c, q: fwd)
            m.lathe([F2(0.090, 0.024), F2(0.055, 0.032), F2(0, 0.035)], 26, Mesh.c8(F3(1, 0.93, 0.78)), Mesh.mat(0.12, 0, 0.55), center: c, q: fwd)
        }
        m.tube([F3(-0.75, 1.41, 0.25), F3(-0.98, 1.72, 0.25)], 0.004, 5, carbon) { _ in black }
        return m
    }

    static func wheel() -> Mesh {
        var m = Mesh()
        let R = wheelR, tire = Mesh.c8(F3(0.022, 0.021, 0.020)), tm = Mesh.mat(0.92)
        let prof = [F2(0.215, -0.095), F2(0.235, -0.112), F2(0.285, -0.118), F2(R - 0.016, -0.104), F2(R, -0.082), F2(R, -0.045), F2(R, -0.012),
                    F2(R, 0.012), F2(R, 0.045), F2(R, 0.082), F2(R - 0.016, 0.104), F2(0.285, 0.118), F2(0.235, 0.112), F2(0.215, 0.095)]
        // Pavés du pneu terre : creux alternés sur la bande de roulement.
        m.lathe(prof, 144, tire, tm, mod: { k, s in
            if k < 3 || k > 10 { return 0 }
            let ph = (s + (k % 2) * 2) % 4
            return ph < 2 ? 0 : -0.013
        })
        let rim = Mesh.c8(F3(0.70, 0.69, 0.66)), rm = Mesh.mat(0.33, 0.15), dark = Mesh.c8(F3(0.03, 0.03, 0.032))
        for s in [Float(1), -1] {
            var ring = [F2(0.222, 0.098), F2(0.222, 0.106), F2(0.205, 0.106), F2(0.196, 0.085), F2(0.190, 0.0)]
            if s < 0 { ring = ring.map { F2($0.x, -$0.y) }.reversed() }
            m.lathe(ring, 48, rim, rm)
        }
        m.lathe([F2(0.190, 0.02), F2(0.0, 0.02)], 40, dark, Mesh.mat(0.8))
        m.lathe([F2(0.150, 0.042), F2(0.150, 0.056), F2(0.06, 0.056)].reversed(), 40, Mesh.c8(F3(0.42, 0.40, 0.38)), Mesh.mat(0.35, 1))
        for k in 0..<7 {
            let a = Float(k) / 7 * 2 * .pi
            for o in [Float(-0.11), 0.11] {
                let q = simd_quatf(angle: a + o * 0.55, axis: F3(0, 0, 1))
                let t = simd_quatf(angle: 0.13, axis: F3(0, 1, 0))
                m.box(q.act(F3(0.118, o * 0.12, 0.082)), F3(0.090, 0.0125, 0.013), q * t, rim, rm)
            }
            let q = simd_quatf(angle: a, axis: F3(0, 0, 1))
            m.box(q.act(F3(0.031, 0, 0.088)), F3(0.007, 0.007, 0.008), q, Mesh.c8(F3(0.5, 0.5, 0.5)), Mesh.mat(0.3, 1))
        }
        m.lathe([F2(0.052, 0.05), F2(0.050, 0.084), F2(0.022, 0.092), F2(0.0, 0.092)].reversed(), 24, Mesh.c8(F3(0.70, 0.07, 0.02)), Mesh.mat(0.35))
        return m
    }
}

// MARK: - Végétation, rochers, décors

enum Scenery {
    /// Conifère unitaire (hauteur 1). `kind` 2 = mélèze, plus clairsemé.
    static func tree(_ kind: Int, lod: Int) -> Mesh {
        var m = Mesh()
        var rng = RNG(UInt64(kind * 17 + 5))
        let bark = Mesh.mat(0.9, 0, 0, 0), leaf = Mesh.mat(0.72, 0, 0, 0.8)
        let bc = Mesh.c8(F3(0.5, 0.5, 0.5), 1)
        let seg = lod == 0 ? 7 : 4
        let rows: [F2] = [F2(0.0, 0.021), F2(0.05, 0.014), F2(0.5, 0.008), F2(0.97, 0.001)]
        for r in 0..<(rows.count - 1) {
            let base = UInt32(m.v.count)
            for s in 0...seg {
                let a = Float(s) / Float(seg) * 2 * .pi, d = F3(cos(a), 0, sin(a))
                m.add(d * rows[r].y + F3(0, rows[r].x, 0), d, F2(Float(s) / Float(seg), rows[r].x * 7), bc, bark)
                m.add(d * rows[r + 1].y + F3(0, rows[r + 1].x, 0), d, F2(Float(s) / Float(seg), rows[r + 1].x * 7), bc, bark)
            }
            for s in 0..<UInt32(seg) { let o = base + s * 2; m.i += [o, o + 1, o + 3, o, o + 3, o + 2] }
        }
        let larch = kind == 2
        let levels = lod == 0 ? (larch ? 30 : 38) : 17
        let base: Float = larch ? 0.17 : 0.07
        for l in 0..<levels {
            let t = Float(l) / Float(levels - 1)
            let y = lerp(base, 0.975, pow(t, 0.92))
            let prof = larch ? pow(1 - t, 0.75) * 0.19 + 0.012 : pow(1 - t, 0.88) * (kind == 1 ? 0.175 : 0.215) + 0.014
            let n = lod == 0 ? (larch ? 6 : 8) : 6
            let phase = rng.range(0, 6.28)
            for b in 0..<n {
                let a = phase + (Float(b) + rng.range(-0.25, 0.25)) / Float(n) * 2 * .pi
                let len = prof * rng.range(0.62, 1.22) * (lod == 0 ? 1 : 1.08), lc = Mesh.c8(F3(repeating: rng.range(0.42, 0.80)), 0)
                let droop = lerp(larch ? 0.05 : -0.38, 0.55, t) + rng.range(-0.1, 0.1)
                let d = F3(cos(a), 0, sin(a)), sd = F3(-sin(a), 0, cos(a))
                let wid = len * (larch ? 0.42 : 0.44) * (lod == 0 ? 1 : 1.2)
                let p0 = F3(0, y, 0), p1 = p0 + d * (len * 0.55) + F3(0, len * 0.55 * droop, 0)
                let p2 = p0 + d * len + F3(0, len * (droop * 0.8 - (larch ? 0.12 : 0.05)), 0)
                for c in 0..<(lod == 0 ? 2 : 1) {
                    let tilt: Float = c == 0 ? 0.35 : -1.0
                    let up = F3(0, 1, 0) * sin(tilt), w = (sd * cos(tilt) + up) * wid
                    // Normales gonflées vers l'extérieur : le feuillage prend la lumière comme un volume.
                    func nr(_ p: F3) -> F3 { normalize(F3(p.x, 0, p.z) * 3.2 + F3(0, 0.10 + 0.05 * t, 0) + F3(0, 0.05, 0)) }
                    let k = UInt32(m.v.count)
                    let sag = F3(0, -wid * 0.25, 0)
                    m.add(p0 - w * 0.5, nr(p1), F2(0, 1), lc, leaf); m.add(p0 + w * 0.5, nr(p1), F2(1, 1), lc, leaf)
                    m.add(p1 - w + sag, nr(p1 - w), F2(0, 0.45), lc, leaf); m.add(p1 + w + sag, nr(p1 + w), F2(1, 0.45), lc, leaf)
                    m.add(p2 - w * 0.8 + sag, nr(p2), F2(0, 0), lc, leaf); m.add(p2 + w * 0.8 + sag, nr(p2), F2(1, 0), lc, leaf)
                    m.i += [k, k + 1, k + 3, k, k + 3, k + 2, k + 2, k + 3, k + 5, k + 2, k + 5, k + 4]
                }
            }
        }
        return m
    }

    static func rock(_ seed: Int, sub: Int) -> Mesh {
        let t = (1 + Float(5).squareRoot()) / 2
        var vs = [F3(-1, t, 0), F3(1, t, 0), F3(-1, -t, 0), F3(1, -t, 0), F3(0, -1, t), F3(0, 1, t), F3(0, -1, -t), F3(0, 1, -t),
                  F3(t, 0, -1), F3(t, 0, 1), F3(-t, 0, -1), F3(-t, 0, 1)].map { normalize($0) }
        var f: [UInt32] = [0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11, 1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
                           3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9, 4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
        for _ in 0..<sub {
            var g: [UInt32] = [], cache: [UInt64: UInt32] = [:]
            func mid(_ a: UInt32, _ b: UInt32) -> UInt32 {
                let k = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                if let c = cache[k] { return c }
                vs.append(normalize(vs[Int(a)] + vs[Int(b)])); cache[k] = UInt32(vs.count - 1); return UInt32(vs.count - 1)
            }
            for k in stride(from: 0, to: f.count, by: 3) {
                let a = f[k], b = f[k + 1], c = f[k + 2], ab = mid(a, b), bc = mid(b, c), ca = mid(c, a)
                g += [a, ab, ca, b, bc, ab, c, ca, bc, ab, bc, ca]
            }
            f = g
        }
        var rng = RNG(UInt64(seed) + 300)
        let planes = (0..<11).map { _ -> F4 in
            let n = normalize(F3(rng.range(-1, 1), rng.range(-0.8, 1), rng.range(-1, 1)))
            return F4(n, rng.range(0.62, 0.92))
        }
        let sc = F3(rng.range(0.85, 1.25), rng.range(0.6, 0.95), rng.range(0.8, 1.15)), o = Float(seed) * 13.7
        vs = vs.map { d in
            var r: Float = 1
            for p in planes { let c = dot(d, F3(p.x, p.y, p.z)); if c > 0.01 { r = CarBody.smin(r, p.w / c, 0.07) } }
            r += 0.07 * Noise.perlin(d.x * 2.6 + o, d.y * 2.6 + d.z * 1.9) + 0.03 * Noise.perlin(d.x * 7 + o, d.z * 7 - d.y * 6)
            return d * r * sc
        }
        var ns = [F3](repeating: .zero, count: vs.count)
        for k in stride(from: 0, to: f.count, by: 3) {
            let a = Int(f[k]), b = Int(f[k + 1]), c = Int(f[k + 2]), n = cross(vs[b] - vs[a], vs[c] - vs[a])
            ns[a] += n; ns[b] += n; ns[c] += n
        }
        var m = Mesh()
        for k in 0..<vs.count { m.add(vs[k], normalize(ns[k]), .zero, Mesh.c8(F3(1, 1, 1)), Mesh.mat(0.85)) }
        m.i = f
        return m
    }

    /// Glissières, piquets, arches gonflables, panneaux. Coordonnées monde.
    static func props(_ w: World) -> Mesh {
        var m = Mesh()
        let wood = Mesh.c8(F3(0.17, 0.115, 0.07)), wm = Mesh.mat(0.85), steel = Mesh.c8(F3(0.46, 0.46, 0.45)), sm = Mesh.mat(0.42, 0.85)
        for r in w.rails {
            let n = r.pts.count
            for k in stride(from: 0, to: n, by: 2) {
                let p = r.pts[k], g = w.h(p.x, p.z)
                let d = normalize(r.pts[min(k + 1, n - 1)] - r.pts[max(0, k - 1)])
                let q = simd_quatf(angle: -atan2(d.z, d.x), axis: F3(0, 1, 0))
                let out = F3(-d.z, 0, d.x) * r.side
                m.box(F3(p.x, g + 0.28, p.z) + out * 0.12, F3(0.065, 0.55, 0.055), q, wood, wm)
            }
            // Profil en W
            let prof = [F2(0, 0.36), F2(0.055, 0.42), F2(0.055, 0.48), F2(0, 0.53), F2(0, 0.57), F2(0.055, 0.62), F2(0.055, 0.68), F2(0, 0.74)]
            for q in 0..<(prof.count - 1) {
                let base = UInt32(m.v.count)
                for k in 0..<n {
                    let p = r.pts[k], g = w.h(p.x, p.z)
                    let d = normalize(r.pts[min(k + 1, n - 1)] - r.pts[max(0, k - 1)])
                    let inn = F3(d.z, 0, -d.x) * r.side
                    let a = F3(p.x, g + prof[q].y, p.z) + inn * prof[q].x, b = F3(p.x, g + prof[q + 1].y, p.z) + inn * prof[q + 1].x
                    let nn = normalize(inn * (prof[q + 1].y - prof[q].y) - F3(0, 1, 0) * (prof[q + 1].x - prof[q].x))
                    m.add(a, nn, .zero, steel, sm); m.add(b, nn, .zero, steel, sm)
                }
                for k in 0..<UInt32(n - 1) { let o = base + k * 2; m.i += [o, o + 1, o + 3, o, o + 3, o + 2] }
            }
        }
        // Piquets à neige rouge et jaune
        for i in stride(from: 10, to: w.road.count - 8, by: 16) {
            let r = w.road[i]
            for s in [Float(-1), 1] {
                let x = r.p.x - r.dir.y * s * 5.2, z = r.p.z + r.dir.x * s * 5.2
                if abs(w.lateral(x, z)) < 4.8 || w.h(x, z) < 0.3 { continue }
                let g = w.h(x, z), tall: Float = r.p.y > 190 ? 1.9 : 0.95
                let n = Int(tall / 0.24)
                for k in 0..<n {
                    let c = r.p.y > 190 ? (k % 2 == 0 ? F3(0.62, 0.04, 0.02) : F3(0.75, 0.55, 0.05)) : (k == n - 1 ? F3(0.65, 0.05, 0.02) : F3(0.72, 0.72, 0.68))
                    m.box(F3(x, g + (Float(k) + 0.5) * 0.24, z), F3(0.028, 0.12, 0.028), Mesh.c8(c), Mesh.mat(0.7))
                }
            }
        }
        func arch(_ s: Float, _ row: Float, _ c1: F3, _ c2: F3) {
            let r = w.roadAt(s), f = F3(r.dir.x, 0, r.dir.y), sd = F3(-f.z, 0, f.x), up = F3(0, 1, 0)
            var pts: [F3] = []
            let W: Float = 6.4, H: Float = 5.4
            pts += (0...6).map { r.p - sd * W + up * (Float($0) / 6 * (H - 1.4) - 0.5) }
            pts += (1...6).map { let a = Float($0) / 6 * .pi / 2; return r.p - sd * (W - 1.4 + 1.4 * cos(a)) + up * (H - 1.9 + 1.4 * sin(a)) }
            pts += (1...9).map { r.p + sd * lerp(-(W - 1.4), W - 1.4, Float($0) / 10) + up * (H - 0.5) }
            pts += (0...6).map { let a = (1 - Float($0) / 6) * .pi / 2; return r.p + sd * (W - 1.4 + 1.4 * cos(a)) + up * (H - 1.9 + 1.4 * sin(a)) }
            pts += (1...6).map { r.p + sd * W + up * ((1 - Float($0) / 6) * (H - 1.4) - 0.5) }
            m.tube(pts, 0.52, 22, Mesh.mat(0.45, 0, 0, 0.0)) { k in Mesh.c8(k % 6 < 3 ? c1 : c2) }
            for dir in [Float(-1), 1] {
                let o = r.p + up * (H - 0.5) + f * (0.56 * dir)
                let e = sd * 3.7 * -dir
                m.quad(o - e - up * 0.62, o + e - up * 0.62, o + e + up * 0.62, o - e + up * 0.62, Mesh.c8(F3(1, 1, 1), 0), Mesh.mat(0.5),
                       uv: (F2(0, row + 0.25), F2(1, row + 0.25), F2(1, row), F2(0, row)), n: f * dir)
            }
        }
        arch(w.startS + 4, 0, F3(0.72, 0.07, 0.02), F3(0.78, 0.78, 0.75))
        arch(w.finishS, 0.25, F3(0.02, 0.05, 0.22), F3(0.78, 0.78, 0.75))
        // Chevrons dans les épingles et virages serrés
        for n in w.notes where n.grade <= 3 {
            for k in 0..<4 {
                let r = w.roadAt(n.s + n.length * (0.32 + 0.16 * Float(k)))
                let side: Float = n.left ? 1 : -1
                let x = r.p.x - r.dir.y * side * 6.1, z = r.p.z + r.dir.x * side * 6.1
                if abs(w.lateral(x, z)) < 5 { continue }
                let g = w.h(x, z), face = -normalize(F3(r.dir.x, 0, r.dir.y) * 0.75 + F3(-r.dir.y, 0, r.dir.x) * side * 0.65)
                let e = normalize(cross(F3(0, 1, 0), face)) * 0.48, c = F3(x, g + 1.15, z), up = F3(0, 0.42, 0)
                let uv = n.left ? (F2(0.25, 0.75), F2(0, 0.75), F2(0, 0.5), F2(0.25, 0.5)) : (F2(0, 0.75), F2(0.25, 0.75), F2(0.25, 0.5), F2(0, 0.5))
                m.quad(c - e - up, c + e - up, c + e + up, c - e + up, Mesh.c8(F3(1, 1, 1), 0), Mesh.mat(0.5), uv: uv, n: face)
                for t in [Float(-0.75), 0.75] { m.box(c + e * t - face * 0.05 - F3(0, 0.45, 0), F3(0.03, 0.95, 0.03), wood, wm) }
            }
        }
        // Tables de chronométrage : bottes de paille au départ et à l'arrivée
        for (s, count) in [(w.startS + 4, 5), (w.finishS, 7)] {
            for k in 0..<count { for side in [Float(-1), 1] {
                let r = w.roadAt(s + Float(k) * 1.9 - 3), x = r.p.x - r.dir.y * side * 5.4, z = r.p.z + r.dir.x * side * 5.4
                let q = simd_quatf(angle: -atan2(r.dir.y, r.dir.x) + 0.08 * Float(k % 3 - 1), axis: F3(0, 1, 0))
                m.box(F3(x, w.h(x, z) + 0.28, z), F3(0.72, 0.34, 0.36), q, Mesh.c8(F3(0.50, 0.36, 0.12)), Mesh.mat(0.95))
            } }
        }
        return m
    }
}

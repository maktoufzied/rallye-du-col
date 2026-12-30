import Foundation
import simd

typealias F2 = SIMD2<Float>
typealias F3 = SIMD3<Float>
typealias F4 = SIMD4<Float>
typealias M4 = simd_float4x4

@inline(__always) func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
@inline(__always) func lerp(_ a: F3, _ b: F3, _ t: Float) -> F3 { a + (b - a) * t }
@inline(__always) func clampf(_ x: Float, _ a: Float, _ b: Float) -> Float { min(max(x, a), b) }
@inline(__always) func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = clampf((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)
}
@inline(__always) func approach(_ x: Float, _ target: Float, _ step: Float) -> Float {
    x < target ? min(x + step, target) : max(x - step, target)
}

/// Projection à profondeur inversée et plan lointain infini : z/w = near / distance.
/// Sans l'inversion, les montagnes à 8 km scintilleraient faute de précision.
func perspective(fovY: Float, aspect: Float, near: Float) -> M4 {
    let f = 1 / tan(fovY / 2)
    return M4(F4(f / aspect, 0, 0, 0), F4(0, f, 0, 0), F4(0, 0, 0, -1), F4(0, 0, near, 0))
}

func viewMatrix(right r: F3, up u: F3, fwd f: F3, eye e: F3) -> M4 {
    M4(F4(r.x, u.x, -f.x, 0), F4(r.y, u.y, -f.y, 0), F4(r.z, u.z, -f.z, 0),
       F4(-dot(r, e), -dot(u, e), dot(f, e), 1))
}

func translation(_ t: F3) -> M4 { M4(F4(1, 0, 0, 0), F4(0, 1, 0, 0), F4(0, 0, 1, 0), F4(t, 1)) }
func rotation(_ q: simd_quatf) -> M4 { M4(q) }
func scaling(_ s: F3) -> M4 { M4(diagonal: F4(s, 1)) }

struct RNG {
    var s: UInt64
    init(_ seed: UInt64) { s = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> Float {
        s ^= s << 13; s ^= s >> 7; s ^= s << 17
        return Float(s >> 40) / Float(1 << 24)
    }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * next() }
}

struct Camera {
    var pos = F3(0, 0, 0)
    var fwd = F3(1, 0, 0)
    var up = F3(0, 1, 0)
    var fov: Float = 1.05
    var right: F3 { normalize(cross(fwd, up)) }
    static func look(from p: F3, at t: F3, fov: Float, roll: Float = 0) -> Camera {
        var c = Camera()
        c.pos = p; c.fwd = normalize(t - p); c.fov = fov
        let r = normalize(cross(c.fwd, F3(0, 1, 0)))
        let u = cross(r, c.fwd)
        c.up = u * cos(roll) + r * sin(roll)
        return c
    }
}

// MARK: - Bruit de gradient 2D

enum Noise {
    static let perm: UnsafeMutablePointer<UInt8> = {
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: 512)
        var rng = RNG(1977)
        var a = (0..<256).map { UInt8($0) }
        for i in stride(from: 255, to: 0, by: -1) { a.swapAt(i, Int(rng.next() * Float(i + 1))) }
        for i in 0..<512 { p[i] = a[i & 255] }
        return p
    }()
    static let grad: UnsafeMutablePointer<F2> = {
        let g = UnsafeMutablePointer<F2>.allocate(capacity: 256)
        for i in 0..<256 { let a = Float(i) / 256 * 2 * .pi; g[i] = F2(cos(a), sin(a)) }
        return g
    }()

    @inline(__always) static func perlin(_ x: Float, _ y: Float) -> Float {
        let p = perm, g = grad
        let fx = x.rounded(.down), fy = y.rounded(.down)
        let xi = Int(fx) & 255, yi = Int(fy) & 255
        let u = x - fx, v = y - fy
        let a = Int(p[xi]) + yi, b = Int(p[xi + 1]) + yi
        let g00 = g[Int(p[a])], g10 = g[Int(p[b])], g01 = g[Int(p[a + 1])], g11 = g[Int(p[b + 1])]
        let n00 = g00.x * u + g00.y * v
        let n10 = g10.x * (u - 1) + g10.y * v
        let n01 = g01.x * u + g01.y * (v - 1)
        let n11 = g11.x * (u - 1) + g11.y * (v - 1)
        let su = u * u * u * (u * (u * 6 - 15) + 10), sv = v * v * v * (v * (v * 6 - 15) + 10)
        return (lerp(lerp(n00, n10, su), lerp(n01, n11, su), sv)) * 1.5
    }
    static func fbm(_ x: Float, _ y: Float, _ oct: Int, gain: Float = 0.5) -> Float {
        var s: Float = 0, a: Float = 0.5, px = x, py = y
        for _ in 0..<oct {
            s += a * perlin(px, py)
            let nx = px * 1.62 + py * 1.18 + 17.3
            py = -px * 1.18 + py * 1.62 + 9.1
            px = nx; a *= gain
        }
        return s
    }
    /// Multifractale à crêtes : donne des arêtes vives plutôt que des collines.
    static func ridged(_ x: Float, _ y: Float, _ oct: Int) -> Float {
        var s: Float = 0, a: Float = 0.5, w: Float = 1, px = x, py = y
        for _ in 0..<oct {
            var n = 1 - abs(perlin(px, py))
            n *= n * w
            w = clampf(n * 1.9, 0, 1)
            s += a * n
            let nx = px * 1.62 + py * 1.18 + 31.7
            py = -px * 1.18 + py * 1.62 + 5.9
            px = nx; a *= 0.5
        }
        return s
    }
}

func parallel(_ n: Int, _ body: @escaping (Int) -> Void) {
    DispatchQueue.concurrentPerform(iterations: n, execute: body)
}

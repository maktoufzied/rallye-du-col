import simd

struct PartGPU { var posSize: F4; var col: F4; var misc: F4 }

/// Poussière, neige, éclaboussures, gravillons et flocons.
final class Particles {
    enum Kind: Int { case dust = 0, snow = 1, splash = 2, stone = 3, flake = 4 }
    struct P { var p: F3; var v: F3; var age: Float; var life: Float; var s0: Float; var s1: Float; var col: F3; var a: Float; var rot: Float; var spin: Float; var kind: Kind; var seed: Float }
    private var items: [P] = []
    private var rng = RNG(5)
    private var acc = [Float](repeating: 0, count: 16)
    static let maxCount = 6000

    func reset() { items.removeAll(keepingCapacity: true) }

    func emit(_ p: P) { if items.count < Particles.maxCount { items.append(p) } }

    /// Poussière, neige ou eau soulevée par une voiture (`k` : 0 pour la sienne, 1 à 3 pour les autres).
    func spray(dt: Float, car: CarSim, _ k: Int) {
        for i in 0..<4 where car.wheels[i].contact {
            let w = car.wheels[i], slip = min(abs(w.slipSpeed), 22), sp = length(car.vel)
            let surf = w.surface
            let rate: Float
            switch surf {
            case .water: rate = min(sp * 16, 320)
            case .grass: rate = slip * 2.2 + sp * 0.35
            case .snow: rate = slip * 11 + sp * 3.0
            case .gravel: rate = slip * 9 + sp * 2.7
            }
            acc[k * 4 + i] += rate * dt
            let behind = -car.fwd * 0.28 + F3(0, 0.05, 0)
            while acc[k * 4 + i] >= 1 {
                acc[k * 4 + i] -= 1
                let j = F3(rng.range(-1, 1), rng.range(0, 1), rng.range(-1, 1))
                let base = w.contactPoint + behind + j * 0.12
                let kick = car.vel * rng.range(0.05, 0.36) - w.slipVec * rng.range(0.1, 0.42)
                switch surf {
                case .water:
                    let c = F3(0.62, 0.70, 0.75), side = car.right * (i % 2 == 0 ? -1 : 1)
                    emit(P(p: base, v: car.vel * rng.range(0.25, 0.75) + side * rng.range(0.6, 4.4) + F3(0, rng.range(1.2, 5.2), 0) + j, age: 0, life: rng.range(0.45, 0.95), s0: rng.range(0.03, 0.10), s1: rng.range(0.12, 0.38), col: c, a: 0.55, rot: rng.range(0, 6), spin: rng.range(-3, 3), kind: .splash, seed: rng.next()))
                case .snow:
                    emit(P(p: base, v: kick + F3(0, rng.range(0.5, 2.0), 0) + j * 0.8, age: 0, life: rng.range(0.7, 1.7), s0: 0.14, s1: rng.range(0.7, 1.5), col: F3(0.86, 0.89, 0.93), a: 0.42, rot: rng.range(0, 6), spin: rng.range(-1, 1), kind: .snow, seed: rng.next()))
                case .grass:
                    emit(P(p: base, v: kick + F3(0, rng.range(0.4, 1.4), 0) + j * 0.6, age: 0, life: rng.range(0.5, 1.0), s0: 0.10, s1: 0.6, col: F3(0.24, 0.20, 0.12), a: 0.26, rot: rng.range(0, 6), spin: rng.range(-1, 1), kind: .dust, seed: rng.next()))
                case .gravel:
                    emit(P(p: base, v: kick * 0.8 + F3(0, rng.range(0.35, 1.5), 0) + j * 0.7, age: 0, life: rng.range(1.0, 2.9), s0: 0.16, s1: rng.range(1.1, 2.6), col: F3(0.47, 0.37, 0.26), a: 0.30, rot: rng.range(0, 6), spin: rng.range(-0.7, 0.7), kind: .dust, seed: rng.next()))
                    if rng.next() < 0.16 && slip > 1.5 {
                        emit(P(p: base, v: kick * 1.1 + F3(0, rng.range(1.2, 4.5), 0) + j * 1.6, age: 0, life: 1.1, s0: rng.range(0.010, 0.028), s1: 0.015, col: F3(0.17, 0.145, 0.12), a: 1, rot: 0, spin: 5, kind: .stone, seed: rng.next()))
                    }
                }
            }
        }
    }

    func update(dt: Float, car: CarSim, others: [CarSim] = [], world: World, cam: F3) {
        let wind = F3(0.9, 0.05, 0.55)
        spray(dt: dt, car: car, 0); for (k, o) in others.prefix(3).enumerated() where length(o.pos - cam) < 220 { spray(dt: dt, car: o, k + 1) }
        // Flocons en altitude, aiguilles de mélèze plus bas.
        let high = smooth(225, 320, cam.y)
        let want = high * 900 + (1 - smooth(150, 230, cam.y)) * 70
        let have = Float(items.lazy.filter { $0.kind == .flake }.count)
        if have < want {
            for _ in 0..<Int(min(want - have, 40)) {
                let snow = high > 0.02
                let p = cam + car.vel * 0.5 + F3(rng.range(-17, 17), rng.range(-3, 9), rng.range(-17, 17))
                emit(P(p: p, v: wind * (snow ? 1.6 : 0.8) + F3(0, snow ? -1.1 : -0.55, 0), age: 0, life: rng.range(3, 6), s0: snow ? 0.013 : 0.016, s1: snow ? 0.013 : 0.016, col: snow ? F3(0.9, 0.93, 0.97) : F3(0.62, 0.33, 0.05), a: 0.85, rot: rng.range(0, 6), spin: 2, kind: .flake, seed: rng.next()))
            }
        }
        var k = 0
        while k < items.count {
            var q = items[k]
            q.age += dt
            if q.age >= q.life || (q.kind == .flake && length_squared(q.p - cam) > 900) { items[k] = items[items.count - 1]; items.removeLast(); continue }
            switch q.kind {
            case .dust, .snow: q.v += (wind - q.v) * min(1, dt * 2.4); q.v.y += (q.kind == .dust ? 0.12 : -0.9) * dt
            case .splash, .stone:
                q.v.y -= 9.8 * dt; q.v *= 1 - dt * 0.4
                if q.kind == .stone { let g = world.h(q.p.x, q.p.z); if q.p.y < g + 0.01 { q.p.y = g + 0.01; q.v = F3(q.v.x * 0.5, abs(q.v.y) * 0.3, q.v.z * 0.5) } }
            case .flake: q.v += F3(sin(q.seed * 40 + q.age * 2), 0, cos(q.seed * 31 + q.age * 1.7)) * dt * 1.2
            }
            q.p += q.v * dt; q.rot += q.spin * dt
            items[k] = q; k += 1
        }
    }

    /// Tri du plus loin au plus proche : le mélange alpha en dépend.
    func write(to out: UnsafeMutablePointer<PartGPU>, cam: F3, fwd: F3) -> Int {
        let order = items.indices.map { ($0, dot(items[$0].p - cam, fwd)) }.filter { $0.1 > 0.2 }.sorted { $0.1 > $1.1 }
        for (n, o) in order.enumerated() {
            let q = items[o.0], t = q.age / q.life
            let grow = lerp(q.s0, q.s1, 1 - (1 - t) * (1 - t))
            let fade: Float = q.kind == .stone ? 1 : (q.kind == .flake ? smooth(0, 0.1, t) * smooth(1, 0.8, t) : smooth(0, 0.05, t) * pow(1 - t, 1.3))
            out[n] = PartGPU(posSize: F4(q.p, grow), col: F4(q.col, q.a * fade), misc: F4(q.rot, Float(q.kind.rawValue), t, q.seed))
        }
        return order.count
    }
    var count: Int { items.count }
}

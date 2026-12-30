import Foundation
import simd

/// Conducteurs « humains » simulés : touches tout ou rien, temps de réaction, visée imprécise, vitesse souvent trop optimiste.
/// Rallye --drivetest
enum DriveTest {
    struct Result { var off = 0, resets = 0, slide: Float = 0, spins = 0, time: Float = 0, lock: Float = 0, brakeT: Float = 0, done = false }
    static func drive(_ w: World, _ tune: Handling, seed: UInt64, nerve: Float) -> Result {
        let car = CarSim(world: w); car.tune = tune; car.place(at: w.startS); var r = Result(), rng = RNG(seed), keys = KeyPedals(), hold: Float = 0, st: Float = 0, up = true, down = false, aim: Float = 0, was = false, spun = false, stuck: Float = 0
        let dt: Float = 1 / 60, delay = 13; var seen: [(ang: Float, v: Float, vmax: Float)] = []
        while r.time < 900 {
            r.time += dt; let s = w.road[car.roadIndex].s, v = length(car.vel); if s >= w.finishS { r.done = true; break }
            // Ce que l'œil voit : un point devant, et la vitesse qui semble raisonnable pour les virages à venir.
            let g = w.roadAt(s + clampf(5 + v * 0.62, 7, 26)), t = g.p + F3(-g.dir.y, 0, g.dir.x) * aim - car.pos; var vmax: Float = 46
            for d in stride(from: Float(0), through: 110, by: 5) { let q = w.roadAt(s + d), mu: Float = q.p.y > World.snowLine + 20 ? 0.62 : 0.88, vc = sqrt(mu * nerve * nerve * 9.8 / max(abs(q.curv), 0.004)); vmax = min(vmax, sqrt(vc * vc + 2 * 5.4 * nerve * max(0, d - 3))) }
            seen.append((atan2(dot(t, car.right), dot(t, car.fwd)), v, vmax)); let o = seen[max(0, seen.count - 1 - delay)]; if seen.count > 60 { seen.removeFirst(20) }
            hold -= dt
            if hold <= 0 {      // une décision dure au moins un dixième de seconde
                hold = 0.09 + 0.05 * rng.next(); aim += (rng.range(-1.1, 1.1) - aim) * 0.12
                let need = o.ang * 1.35 / lerp(0.60, 0.17, smooth(3, 40, o.v)); st = need > keys.steer * 0.5 + 0.16 ? 1 : (need < keys.steer * 0.5 - 0.16 ? -1 : 0)
                up = o.v < o.vmax; down = o.v > o.vmax * 1.07
            }
            keys.update(dt, steer: st, up: up, speed: v); car.update(dt, Controls(throttle: keys.throttle, brake: down ? 1 : 0, steer: keys.steer))
            let q = w.road[car.roadIndex], lat = length(F2(car.pos.x - q.p.x, car.pos.z - q.p.z)), beta = v > 5 ? abs(atan2(dot(car.vel, car.right), abs(car.speed))) : 0
            if down && v > 6 { r.brakeT += dt; if car.wheels[0].contact && abs(car.wheels[0].omega) * CarSim.radius < v * 0.5 { r.lock += dt } }
            if beta > 0.21 { r.slide += dt }; if beta > 0.8 && !spun { r.spins += 1; spun = true }; if beta < 0.2 { spun = false }
            if lat > 5.2 && !was { r.off += 1; was = true }; if lat < 4 { was = false }
            stuck = lat > 14 || car.up.y < 0.3 || (v < 1.2 && r.time > 4) ? stuck + dt : 0
            if stuck > 2.5 { r.resets += 1; r.time += 5; car.place(at: clampf(s - 4, w.startS, w.finishS - 20)); stuck = 0; keys = KeyPedals(); seen = []; was = false }
        }
        return r
    }
    static func table(_ w: World, _ list: [(String, Handling)]) {
        print("nerve : 0.75 prudent, 0.9 normal, 1.05 trop rapide. Moyennes par course, 8 conducteurs par case.")
        for (name, t) in list { for nerve in [Float(0.75), 0.9, 1.05] {
            var all = [Result](repeating: Result(), count: 8); all.withUnsafeMutableBufferPointer { p in let b = p; parallel(8) { i in b[i] = drive(w, t, seed: UInt64(i * 7 + 3), nerve: nerve) } }
            func avg(_ f: (Result) -> Float) -> Float { all.reduce(0) { $0 + f($1) } / 8 }
            print(name.padding(toLength: 26, withPad: " ", startingAt: 0) + String(format: " %.2f | sorties %5.1f | remises %4.1f | tête-à-queue %4.1f | dérive %5.1f s | roues bloquées %3.0f %% | temps %@ (%d/8)", nerve, avg { Float($0.off) }, avg { Float($0.resets) }, avg { Float($0.spins) }, avg(\.slide), 100 * avg(\.lock) / max(0.01, avg(\.brakeT)), formatTime(avg(\.time)), all.filter(\.done).count))
        } }
    }
    /// Le frein à main doit encore faire pivoter la voiture : angle de dérive atteint à 70 km/h, volant braqué.
    static func handbrake(_ w: World, _ t: Handling) -> Float {
        let c = CarSim(world: w); c.tune = t; c.place(at: w.startS + 60); c.vel = c.fwd * 19.5; for i in c.wheels.indices { c.wheels[i].omega = 19.5 / CarSim.radius }
        var best: Float = 0; for _ in 0..<72 { c.update(1 / 60, Controls(steer: 1, handbrake: true)); best = max(best, abs(atan2(dot(c.vel, c.right), dot(c.vel, c.fwd)))) }; return best * 57.3
    }
    static func run() {
        let w = World()
        func t(_ g: Float, _ r: Float, _ e: Float) -> Handling { Handling(grip: g, rear: r, abs: 1, tcs: 0.8, esc: e, steerCap: 1) }
        let list = CommandLine.arguments.contains("--sweep")
            ? [("adh 12 arr 15 stab 1", t(0.12, 0.15, 1)), ("adh 12 arr 15 stab 1.6", t(0.12, 0.15, 1.6)), ("adh 20 arr 15 stab 1", t(0.20, 0.15, 1)), ("adh 20 arr 25 stab 1.4", t(0.20, 0.25, 1.4)), ("adh 28 arr 20 stab 1.2", t(0.28, 0.20, 1.2)), ("adh 35 arr 20 stab 1.2", t(0.35, 0.20, 1.2))]
            : [("avant", Handling.raw), ("jeu", Handling.game)]
        for (n, h) in list { print(n, String(format: ": frein à main, dérive maximale %.0f°", handbrake(w, h))) }
        table(w, list); exit(0)
    }
}

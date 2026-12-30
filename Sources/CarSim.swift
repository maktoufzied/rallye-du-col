import Foundation
import simd

enum SurfaceKind { case gravel, grass, snow, water }

struct Wheel {
    var mount: F3            // point d'ancrage, repère caisse
    var front: Bool
    var omega: Float = 0
    var spin: Float = 0
    var comp: Float = 0      // enfoncement de suspension (m)
    var steer: Float = 0
    var contact = false
    var contactPoint = F3(0, 0, 0)
    var slipSpeed: Float = 0
    var slipVec = F3(0, 0, 0)
    var surface = SurfaceKind.gravel
    var load: Float = 0
}
struct Controls { var throttle: Float = 0; var brake: Float = 0; var steer: Float = 0; var handbrake = false }

/// Réglages de conduite. `raw` est la voiture sans aucune aide.
struct Handling {
    var grip: Float = 0         // adhérence ajoutée
    var rear: Float = 0         // adhérence latérale ajoutée à l'arrière : la voiture tire droit plutôt que de pivoter
    var abs: Float = 0          // antiblocage : garder des roues qui tournent, donc qui dirigent
    var tcs: Float = 0          // antipatinage
    var esc: Float = 0          // stabilité : freine la mise en travers non voulue
    var steerCap: Float = 0     // braquage limité à ce que les pneus avant acceptent
    static let raw = Handling()
    static let game = Handling(grip: 0.35, rear: 0.20, abs: 1, tcs: 0.8, esc: 1.2, steerCap: 1)
}

/// Clavier : l'appui est tout ou rien, on l'adoucit pour pouvoir doser.
struct KeyPedals {
    var steer: Float = 0, throttle: Float = 0
    mutating func update(_ dt: Float, steer st: Float, up: Bool, speed v: Float) {
        let back = st == 0 || st * steer < 0
        steer = approach(steer, st, dt * (back ? 7.5 : lerp(4.2, 2.7, smooth(8, 38, v)))); throttle = approach(throttle, up ? 1 : 0, dt * 6)
    }
}

/// Corps rigide, quatre suspensions, pneus à glissement combiné, transmission intégrale.
final class CarSim {
    let world: World
    static let mass: Float = 1250, comY: Float = 0.46, radius: Float = 0.335
    static let inertia = F3(480, 1950, 1800)
    static let rest: Float = 0.30, travel: Float = 0.26
    var pos = F3(0, 0, 0), vel = F3(0, 0, 0), ang = F3(0, 0, 0)
    var q = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var wheels: [Wheel] = []
    var steer: Float = 0, rpm: Float = 1100, gear = 1, shift: Float = 0, input = Controls()
    var dirt: Float = 0.12, impact: Float = 0, airTime: Float = 0
    var roadIndex = 0
    var frozen = false
    var tune = Handling.game
    var rivals: [Rival] = [], bumps = 0
    static let ratios: [Float] = [0, 13.2, 9.0, 6.6, 5.1, 4.1, 3.4]

    var fwd: F3 { q.act(F3(1, 0, 0)) }
    var up: F3 { q.act(F3(0, 1, 0)) }
    var right: F3 { q.act(F3(0, 0, 1)) }
    var speed: Float { dot(vel, fwd) }
    var kmh: Float { length(vel) * 3.6 }

    init(world: World) {
        self.world = world
        for f in [true, false] { for s in [Float(-1), 1] {
            wheels.append(Wheel(mount: F3(f ? CarBody.axleF : CarBody.axleR, 0.107, CarBody.track * s), front: f))
        } }
        place(at: world.startS)
    }

    func place(at s: Float, side: Float = 0) {
        var r = world.roadAt(s)
        if side != 0 { r.p.x -= r.dir.y * side; r.p.z += r.dir.x * side; r.p.y = world.h(r.p.x, r.p.z) }
        roadIndex = Int(s / 2)
        let r2 = world.roadAt(s + 2)
        let f = normalize(F3(r.dir.x, (r2.p.y - world.roadAt(s).p.y) / 2, r.dir.y))
        let z = normalize(cross(f, F3(0, 1, 0))), y = cross(z, f)
        q = simd_quatf(simd_float3x3(f, y, z))
        pos = r.p + y * (CarSim.comY + 0.10)
        vel = F3(0, 0, 0); ang = F3(0, 0, 0); gear = 1; rpm = 1100; steer = 0; shift = 0
        for i in 0..<4 { wheels[i].omega = 0; wheels[i].comp = 0.1 }
        for _ in 0..<240 { step(1 / 480, Controls(brake: 1), settle: true) }
    }

    func surface(at p: F3) -> (SurfaceKind, Float, Float) {   // type, adhérence, résistance au roulement
        let l = abs(world.lateral(p.x, p.z))
        if p.y < -0.03 { return (.water, 0.62, 0.055) }
        let snowy = smooth(World.snowLine - 10, World.snowLine + 55, p.y)
        if l > 4.4 { return snowy > 0.4 ? (.snow, 0.50, 0.11) : (.grass, 0.72, 0.062) }
        return snowy > 0.45 ? (.snow, lerp(0.95, 0.70, snowy), 0.018) : (.gravel, 0.98, 0.016)
    }

    static func torque(_ rpm: Float) -> Float {
        let x = rpm / 1000
        return 440 * smooth(0.4, 3.6, x) * (1 - 0.42 * smooth(5.6, 7.8, x)) * (rpm > 7600 ? 0 : 1)
    }

    func update(_ dt: Float, _ c: Controls) {
        let n = max(1, Int((dt * 480).rounded()))
        impact *= exp(-dt * 5)
        for k in 0..<n { step(dt / Float(n), c); if !rivals.isEmpty { collideRivals(Float(k) * dt / Float(n), dt / Float(n)) } }
        roadIndex = world.nearest(pos, hint: roadIndex)
        let sp = min(length(vel) / 25, 1)
        dirt = min(1, dirt + dt * sp * 0.0042)
        if wheels.contains(where: { $0.contact && $0.surface == .water }) { dirt = max(0.15, dirt - dt * 0.2) }
        airTime = wheels.contains { $0.contact } ? 0 : airTime + dt
    }

    private func step(_ dt: Float, _ cIn: Controls, settle: Bool = false) {
        var c = cIn
        let v = length(vel), vf = speed
        // Marche arrière : le frein devient l'accélérateur une fois la voiture arrêtée.
        if !settle {
            if gear == -1 { if c.throttle > 0.05 && vf > -1.2 { gear = 1 } } else if c.brake > 0.1 && c.throttle < 0.05 && vf < 0.8 && !frozen { gear = -1 }
        }
        let reverse = gear == -1
        var thr = reverse ? c.brake : c.throttle
        let brk = frozen ? 1 : (reverse ? c.throttle : c.brake)
        if frozen { c.handbrake = true }
        // Braquage dégressif avec la vitesse, plus aide au contre-braquage.
        let free = lerp(0.60, 0.17, smooth(3, 40, v)), useful = atan(2.54 * 9.5 / max(v * v, 1)) + 0.15
        let maxS = lerp(free, min(free, useful), tune.steerCap)
        var target = c.steer * maxS
        if v > 5 && vf > 0 {
            let slipA = atan2(dot(vel, right), max(vf, 1))
            target += clampf(slipA, -0.5, 0.5) * 0.62
        }
        target = clampf(target, -0.62, 0.62)
        steer = approach(steer, target, dt * lerp(3.8, 2.2, smooth(5, 35, v)))
        input = Controls(throttle: thr, brake: brk, steer: c.steer, handbrake: c.handbrake)

        // Moteur et boîte
        let ratio = reverse ? -12.5 : CarSim.ratios[gear]
        let avg = (wheels[0].omega + wheels[1].omega + wheels[2].omega + wheels[3].omega) / 4
        let wr = abs(avg * ratio) * 60 / (2 * .pi)
        let trpm = max(wr, 1100 + (frozen || v < 6 ? thr * 3600 : 0))
        rpm += (min(trpm, 7900) - rpm) * min(1, dt * 22)
        shift = max(0, shift - dt)
        if !reverse && shift <= 0 && !settle {
            let gv = max(vf, 0) / CarSim.radius * 60 / (2 * .pi)
            if wr > 6900 && gear < 6 && gv * ratio > 5200 { gear += 1; shift = 0.09 }
            else if gear > 1 && gv * CarSim.ratios[gear - 1] < 5300 { gear -= 1; shift = 0.07 }
        }
        if shift > 0 { thr *= 0.1 }
        var drive = frozen ? 0 : CarSim.torque(max(rpm, 1800)) * thr * ratio * 0.90
        if wr > 7700 { drive = 0 }
        let engineBrake: Float = thr < 0.05 ? 34 * abs(ratio) * clampf(avg * 0.2, -1, 1) : 0

        var force = F3(0, -9.81 * CarSim.mass, 0)
        var torque = F3(0, 0, 0)
        let U = up, F = fwd, invQ = q.inverse
        let aF = (wheels[0].omega + wheels[1].omega) / 2, aR = (wheels[2].omega + wheels[3].omega) / 2
        var comps = [Float](repeating: 0, count: 4)
        for i in 0..<4 {
            var w = wheels[i]
            w.steer = w.front ? steer : 0
            let a = pos + q.act(w.mount)
            var t = CarSim.rest
            for _ in 0..<3 {
                let e = a - U * t
                t += (e.y - (world.h(e.x, e.z) + bump(e.x, e.z)) - CarSim.radius) / max(U.y, 0.35) * 0.95
            }
            let comp = CarSim.rest - t
            comps[i] = clampf(comp, 0, CarSim.travel)
            if comp <= 0 || U.y < 0.2 {
                w.contact = false; w.load = 0; w.comp = max(0, w.comp - dt * 2); w.slipSpeed = 0
                w.omega += (drive / 4 - engineBrake / 4) / 2.4 * dt
                w.omega *= 1 - dt * (0.2 + brk * 20)
                w.omega = clampf(w.omega, -230, 230)
                w.spin += w.omega * dt; wheels[i] = w; continue
            }
            let hub = a - U * t
            let n = world.normal(hub.x, hub.z, 0.6)
            let cp = hub - n * CarSim.radius
            let r = cp - pos
            let vc = vel + cross(ang, r)
            let cv = clampf((comp - w.comp) / dt, -6, 6)
            w.comp = comp
            var N = 46000 * comp + (cv > 0 ? 4300 : 5200) * cv
            if comp > CarSim.travel { N += 210000 * (comp - CarSim.travel) + 6000 * max(cv, 0) }
            N = clampf(N, 0, 46000)
            let (kind, mu0, roll) = surface(at: cp), mu = mu0 * (1 + tune.grip)
            w.surface = kind; w.contact = true; w.contactPoint = cp; w.load = N

            let hd = simd_quatf(angle: -w.steer, axis: U).act(F)
            let lng = normalize(hd - n * dot(hd, n)), lat = cross(lng, n)
            let vl = dot(vc, lng), vt = dot(vc, lat)
            let den = max(abs(vl), 3.5)
            // Intégration implicite de la rotation : stable même à très basse vitesse.
            let hb = c.handbrake && !w.front
            let slipNow = (w.omega * CarSim.radius - vl) / den * (vl < 0 ? -1 : 1)
            let Tb = brk * (w.front ? 2700 : 1750) * (hb || v < 2 ? 1 : 1 - tune.abs * smooth(0.07, 0.14, -slipNow)) + (hb ? 4200 : 0)
            var Td = drive / 4 * (1 - tune.tcs * smooth(0.08, 0.20, abs(slipNow)) * smooth(2, 6, v)) - engineBrake / 4
            let axle = w.front ? aF : aR
            Td += (axle - w.omega) * 95 + ((aF + aR) / 2 - axle) * 80
            let kp: Float = 0.115, ap: Float = kind == .gravel ? 0.17 : 0.19
            let side: Float = w.front || c.handbrake ? 1 : 1 + tune.rear
            func tire(_ om: Float) -> (Float, Float, Float) {
                let kx = (om * CarSim.radius - vl) / den / kp, ky = -vt / max(abs(vl), 3.0) / ap * side
                let s = (kx * kx + ky * ky).squareRoot()
                if s < 1e-5 { return (0, 0, s) }
                let g = s < 1 ? s * (2 - s) : 1 - 0.17 * smooth(1, 5, s)     // la terre reste progressive au-delà du pic
                let m = mu * N * (1 - 0.000008 * max(0, N - 3500)) * g / s
                return (m * kx, m * ky, s)
            }
            let I: Float = 1.9 + 0.10 * abs(ratio) * 0.25
            let (fx0, _, _) = tire(w.omega), (fx1, _, _) = tire(w.omega + 0.5)
            let slope = max(0, (fx1 - fx0) / 0.5) * CarSim.radius
            w.omega += dt * (Td - fx0 * CarSim.radius) / (I + dt * slope)
            let bd = Tb * dt / (I + dt * slope)
            w.omega = abs(w.omega) <= bd ? 0 : w.omega - (w.omega > 0 ? bd : -bd)
            let (fx, fy, _) = tire(w.omega)
            w.spin += w.omega * dt
            w.slipVec = lng * (w.omega * CarSim.radius - vl) + lat * -vt
            w.slipSpeed = length(w.slipVec)
            var f = n * N + lng * fx + lat * fy - lng * (roll * N * clampf(vl * 0.6, -1, 1))
            if kind == .water { f -= vc * 95 }
            force += f
            torque += cross(r + U * (0.16 * min(1, v / 6)), lng * fx + lat * fy) + cross(r, n * N)
            wheels[i] = w
        }
        // Barres antiroulis
        for (a, b, k) in [(0, 1, Float(9500)), (2, 3, Float(8500))] {
            let d = (comps[a] - comps[b]) * k
            if wheels[a].contact { let m = q.act(wheels[a].mount); force += U * d; torque += cross(m, U * d) }
            if wheels[b].contact { let m = q.act(wheels[b].mount); force -= U * d; torque -= cross(m, U * d) }
        }
        force -= vel * (0.62 * v)
        if v > 5 { force -= U * (0.55 * v * v) }
        // Stabilité : on compare la rotation à celle que demande le volant, et on ne retient que l'excès. Le frein à main la coupe.
        if tune.esc > 0 && !c.handbrake && v > 5 && vf > 0 && wheels.contains(where: { $0.contact }) {
            let want = clampf(-vf * tan(c.steer * maxS) / 2.54, -9.5 / v, 9.5 / v), have = dot(ang, U), beta = atan2(dot(vel, right), vf)
            let e = have - want, excess = have * e > 0 ? e : 0
            // Dérive au-delà de 6 degrés : on ramène le nez vers la trajectoire.
            let drift = abs(beta) > 0.10 ? beta - (beta > 0 ? 0.10 : -0.10) : 0
            torque -= U * (tune.esc * smooth(5, 10, v) * CarSim.inertia.y * (excess * 5 + drift * 9))
        }
        // En l'air, on garde l'assiette alignée sur la trajectoire.
        if !wheels.contains(where: { $0.contact }) && U.y > 0 {
            torque += cross(U, F3(0, 1, 0)) * 2600 - ang * 700
        }
        collideBody(&force, &torque)
        collideObstacles()

        vel += force / CarSim.mass * dt
        let lt = invQ.act(torque), lw = invQ.act(ang)
        let acc = (lt - cross(lw, CarSim.inertia * lw)) / CarSim.inertia
        ang += q.act(acc) * dt
        ang *= 1 - dt * 0.55
        if length(ang) > 9 { ang = normalize(ang) * 9 }
        pos += vel * dt
        let dq = simd_quatf(ix: ang.x * dt / 2, iy: ang.y * dt / 2, iz: ang.z * dt / 2, r: 0) * q
        q = simd_normalize(simd_quatf(vector: q.vector + dq.vector))
        let e: Float = 1990
        pos.x = clampf(pos.x, -e, e); pos.z = clampf(pos.z, -e, e)
    }

    /// Irrégularités fines de la piste, ressenties dans la suspension.
    private func bump(_ x: Float, _ z: Float) -> Float {
        Noise.perlin(x * 0.85, z * 0.85) * 0.020 + Noise.perlin(x * 0.23 + 9, z * 0.23) * 0.030
    }

    private static let hull: [F3] = [F3(2.0, -0.18, 0.7), F3(2.0, -0.18, -0.7), F3(-1.95, -0.18, 0.7), F3(-1.95, -0.18, -0.7), F3(0, -0.24, 0.6), F3(0, -0.24, -0.6),
                                     F3(2.0, 0.22, 0.65), F3(2.0, 0.22, -0.65), F3(-1.9, 0.5, 0.7), F3(-1.9, 0.5, -0.7), F3(0.35, 0.88, 0.52), F3(0.35, 0.88, -0.52), F3(-1.2, 0.90, 0.5), F3(-1.2, 0.90, -0.5), F3(0, 0.2, 0.9), F3(0, 0.2, -0.9)]
    private func collideBody(_ force: inout F3, _ torque: inout F3) {
        for h in CarSim.hull {
            let r = q.act(h), p = pos + r, g = world.h(p.x, p.z)
            let d = g - p.y
            if d <= 0 { continue }
            let n = world.normal(p.x, p.z), vc = vel + cross(ang, r), vn = dot(vc, n)
            let N = clampf(d * 90000 - vn * 5200, 0, 60000)
            let vt = vc - n * vn, l = length(vt)
            let f = n * N - (l > 0.05 ? vt / l * min(N * 0.55, l * 2500) : F3(0, 0, 0))
            force += f; torque += cross(r, f)
            if vn < -2 { impact = max(impact, min(1, -vn / 9)) }
        }
    }

    private func collideObstacles() {
        let f = normalize(F2(fwd.x, fwd.z)), s = F2(-f.y, f.x), c = F2(pos.x, pos.z)
        world.forColliders(near: c) { o in
            if abs(pos.y - o.y) > (o.kind == 0 ? 6 : 1.3) { return }
            let d = o.p - c
            let lx = clampf(dot(d, f), -1.98, 2.05), lz = clampf(dot(d, s), -0.88, 0.88)
            let near = c + f * lx + s * lz
            var n = near - o.p
            let l = length(n)
            if l >= o.r { return }
            if l < 0.02 { n = normalize(c - o.p) } else { n /= l }
            let n3 = F3(n.x, 0, n.y)
            pos += n3 * (o.r - l) * 0.6
            let r = F3(near.x - c.x, 0, near.y - c.y)
            let vc = vel + cross(ang, r), vn = dot(vc, n3)
            if vn >= 0 { return }
            let rn = cross(r, n3), iy = CarSim.inertia.y
            let j = -(1 + (o.kind == 2 ? 0.05 : 0.22)) * vn / (1 / CarSim.mass + rn.y * rn.y / iy)
            let vt = vc - n3 * vn, tl = length(F3(vt.x, 0, vt.z))
            var J = n3 * j
            if tl > 0.1 { J -= F3(vt.x, 0, vt.z) / tl * j * (o.kind == 2 ? 0.10 : 0.25) }
            vel += J / CarSim.mass
            ang.y += cross(r, J).y / iy
            impact = max(impact, min(1, -vn / 12))
        }
    }

    // MARK: Rendu

    /// Repère du modèle : origine au sol, sous le centre de gravité.
    var bodyMatrix: M4 { translation(pos) * rotation(q) * translation(F3(0, -CarSim.comY, 0)) }
    func wheelMatrix(_ i: Int) -> M4 {
        let w = wheels[i]
        let y = w.mount.y - (CarSim.rest - clampf(w.comp, 0, CarSim.travel + 0.03))
        let local = translation(F3(w.mount.x, y, w.mount.z)) * M4(simd_quatf(angle: -w.steer, axis: F3(0, 1, 0)))
        let flip = w.mount.z < 0 ? M4(simd_quatf(angle: .pi, axis: F3(0, 1, 0))) : matrix_identity_float4x4
        let spin = M4(simd_quatf(angle: w.mount.z < 0 ? w.spin : -w.spin, axis: F3(0, 0, 1)))
        return translation(pos) * rotation(q) * local * flip * spin
    }
}

/// Pilote automatique : sert à la démonstration du menu et aux essais.
struct AutoPilot {
    var skill: Float = 0.86
    var lane: Float = 0
    func drive(_ car: CarSim) -> Controls {
        let w = car.world, s = w.road[car.roadIndex].s, v = length(car.vel)
        let look = clampf(4.5 + v * 0.62, 6, 26)
        let g = w.roadAt(s + look), t = g.p + F3(-g.dir.y, 0, g.dir.x) * lane - car.pos
        let ang = atan2(dot(t, car.right), dot(t, car.fwd))
        var c = Controls()
        let maxS = lerp(0.60, 0.17, smooth(3, 40, v))
        c.steer = clampf(ang * 1.35 / maxS, -1, 1)
        // Vitesse admissible devant, compte tenu du freinage disponible.
        var vmax: Float = 46
        for d in stride(from: Float(0), through: 130, by: 4) {
            let r = w.roadAt(s + d)
            let mu: Float = r.p.y > World.snowLine + 20 ? 0.62 : 0.88
            let vc = sqrt(mu * skill * skill * 9.8 / max(abs(r.curv), 0.004))
            vmax = min(vmax, sqrt(vc * vc + 2 * 5.4 * skill * max(0, d - 3)))
        }
        if length(F2(car.pos.x, car.pos.z) - World.fordPos) < 35 { vmax = min(vmax, 21) }
        let e = vmax - v
        c.throttle = clampf(e * 0.45 + 0.15, 0, 1) * (abs(ang) > 0.6 ? 0.6 : 1)
        c.brake = clampf(-e * 0.28 - 0.1, 0, 1)
        return c
    }
}

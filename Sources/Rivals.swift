import Foundation
import simd

/// Position d'une autre voiture au début de l'image, pour les contacts.
struct Rival { var pos: F3; var fwd: F3; var vel: F3 }

extension CarSim {
    /// Voiture d'un autre joueur : on prolonge son dernier état reçu, puis on rattrape l'écart en douceur.
    func follow(_ st: CarState, now: Double, dt: Float, snap: Bool) {
        let age = clampf(Float(now - st.stamp), 0, 0.7), lost = now - st.stamp > 1
        let v = lost ? F3(0, 0, 0) : st.vel, w = lost ? F3(0, 0, 0) : st.ang, a = length(w)
        let tp = st.pos + st.vel * age, tq = a > 0.01 ? simd_normalize(simd_quatf(angle: length(st.ang) * age, axis: w / a) * st.q) : st.q
        pos += v * dt
        if snap || length(tp - pos) > 14 { pos = tp; q = tq } else { pos += (tp - pos) * (1 - exp(-dt * 10)); q = simd_slerp(q, tq, 1 - exp(-dt * 13)) }
        vel = v; ang = w; steer = st.steer; rpm = st.rpm; dirt = st.dirt; input = Controls(throttle: st.throttle, brake: st.brake, steer: 0, handbrake: false)
        roadIndex = world.nearest(pos, hint: snap ? Int(st.s / 2) : roadIndex)
        // Roues : posées sur le sol local, elles tournent à la vitesse de la voiture.
        let U = up, sp = speed
        for i in 0..<4 {
            var h = wheels[i]; let m = pos + q.act(h.mount), e = m - U * CarSim.rest, g = world.h(e.x, e.z)
            let comp = (g + CarSim.radius - e.y) / max(U.y, 0.35)
            h.steer = h.front ? steer : 0; h.contact = comp > 0 && U.y > 0.2; h.comp = h.contact ? clampf(comp, 0, CarSim.travel) : max(0, h.comp - dt * 2)
            h.contactPoint = F3(e.x, g, e.z); h.surface = h.contact ? surface(at: h.contactPoint).0 : .gravel
            h.omega = sp / CarSim.radius; h.spin += h.omega * dt; h.slipSpeed = st.slip; h.slipVec = fwd * st.slip; wheels[i] = h
        }
    }

    /// Contact entre voitures : trois disques par voiture. Chaque Mac calcule la moitié du choc qui revient à sa voiture.
    func collideRivals(_ t: Float, _ dt: Float) {
        let f = normalize(F2(fwd.x, fwd.z)), c = F2(pos.x, pos.z)
        for r in rivals {
            let rp = r.pos + r.vel * t; if abs(rp.y - pos.y) > 1.3 { continue }
            let rc = F2(rp.x, rp.z); if length_squared(rc - c) > 24 { continue }
            let rf = normalize(F2(r.fwd.x, r.fwd.z)); var best: Float = 0, n = F2(0, 0), at = F2(0, 0)
            for a in [Float(-1.2), 0, 1.2] { for b in [Float(-1.2), 0, 1.2] {
                let p = c + f * a, d = p - (rc + rf * b), l = length(d); if 1.8 - l > best { best = 1.8 - l; n = l > 0.01 ? d / l : F2(-f.y, f.x); at = p - n * 0.9 }
            } }
            if best <= 0 { continue }
            let n3 = F3(n.x, 0, n.y); pos += n3 * min(best * 0.2, 3 * dt)
            let arm = F3(at.x - c.x, 0, at.y - c.y), vc = vel + cross(ang, arm) - r.vel, vn = dot(vc, n3); if vn >= 0 { continue }
            let rn = cross(arm, n3).y, iy = CarSim.inertia.y, j = -1.15 * vn / (2 / CarSim.mass + 2 * rn * rn / iy)
            let vt = F3(vc.x, 0, vc.z) - n3 * vn, tl = length(vt); var J = n3 * j; if tl > 0.1 { J -= vt / tl * j * 0.2 }
            vel += J / CarSim.mass; ang.y += cross(arm, J).y / iy; impact = max(impact, min(1, -vn / 10)); bumps += 1
        }
    }

    func netState(stamp: Double, round: UInt32, s: Float, finish: Float, solid: Bool) -> CarState {
        var slip: Float = 0; for w in wheels where w.contact { slip = max(slip, min(w.slipSpeed, 40)) }
        return CarState(pos: pos, vel: vel, ang: ang, q: q, steer: steer, rpm: rpm, throttle: input.throttle, brake: input.brake, slip: slip, dirt: dirt, s: s, finish: finish, solid: solid, round: round, stamp: stamp)
    }
}

/// Classement : les arrivés par temps, puis les autres par avancement ; les absents en dernier.
func ranking(_ p: [NetPlayer]) -> [NetPlayer] {
    p.sorted { a, b in
        let fa = a.car.finish >= 0, fb = b.car.finish >= 0
        if fa != fb { return fa }; if fa { return a.car.finish == b.car.finish ? a.slot < b.slot : a.car.finish < b.car.finish }
        if a.online != b.online { return a.online }; return a.car.s == b.car.s ? a.slot < b.slot : a.car.s > b.car.s
    }
}

/// Place sur la grille : deux de front, huit mètres entre les lignes.
func gridPlace(_ slot: Int, _ w: World) -> (s: Float, side: Float) { (w.startS - Float(slot / 2) * 8, slot % 2 == 0 ? -1.7 : 1.7) }

/// Les voitures des autres joueurs, tenues à jour à chaque image.
final class Field {
    final class Entry { let car: CarSim, slot: Int; var prev: CarPose, fresh = true, seen: UInt32 = 0; init(_ w: World, _ s: Int) { car = CarSim(world: w); slot = s; prev = car.pose } }
    private let world: World
    private(set) var entries: [Entry] = []
    init(_ w: World) { world = w }
    func clear() { entries.removeAll() }

    /// Renvoie les voitures que la nôtre peut toucher.
    func update(_ net: NetSession, dt: Float, solid: Bool) -> [Rival] {
        let live = net.players.filter { $0.racing && $0.online && $0.slot != net.slot }
        entries.removeAll { e in !live.contains { $0.slot == e.slot } }
        var hit: [Rival] = []
        for p in live {
            let e = entries.first { $0.slot == p.slot } ?? { let n = Entry(world, p.slot); entries.append(n); return n }()
            e.prev = e.car.pose
            if p.car.stamp == 0 {       // rien reçu encore pour cette course : on l'affiche sur la grille
                if e.seen != net.round { e.seen = net.round; let g = gridPlace(p.slot, world); e.car.place(at: g.s, side: g.side); e.prev = e.car.pose; e.fresh = true }
                continue
            }
            e.car.follow(p.car, now: net.time, dt: dt, snap: e.fresh); if e.fresh { e.prev = e.car.pose; e.fresh = false }; e.seen = net.round
            if solid && p.car.solid && p.car.finish < 0 && net.time - p.car.stamp < 0.6 { hit.append(Rival(pos: e.car.pos, fwd: e.car.fwd, vel: e.car.vel)) }
        }
        entries.sort { $0.slot < $1.slot }
        return hit
    }
}

import simd

extension CarSim { var pose: CarPose { CarPose(body: bodyMatrix, wheels: (0..<4).map(wheelMatrix)) } }

final class CameraRig {
    enum Mode: Int, CaseIterable { case chase, far, hood, bumper, orbit, trackside, front, side
        var label: String { ["Poursuite", "Poursuite large", "Capot", "Pare-chocs", "Orbite", "Bord de piste", "Avant", "Profil"][rawValue] } }
    static func named(_ s: String) -> Mode { ["chase": .chase, "far": .far, "hood": .hood, "bumper": .bumper, "orbit": .orbit, "track": .trackside, "front": .front, "side": .side][s.replacingOccurrences(of: "0", with: "")] ?? .chase }
    var mode = Mode.chase { didSet { if mode != oldValue { fresh = true } } }
    var camera = Camera()
    let world: World
    private var dir = F3(1, 0, 0), h: Float = 0, fresh = true, trackPos = F3(0, 0, 0), trackS: Float = -1e9, shake: Float = 0
    private(set) var cut = true
    init(world: World) { self.world = world }
    func reset() { fresh = true }

    func update(_ dt: Float, _ car: CarSim, _ time: Float) {
        cut = fresh
        let v = length(car.vel), fw = car.fwd, flat = normalize(F3(fw.x, 0, fw.z)), k = smooth(3, 40, v)
        shake += (min(1, v / 40) * 0.35 + car.impact * 2.2 - shake) * min(1, dt * 9)
        func sh(_ a: Float, _ s: Float) -> Float { Noise.perlin(time * 11 + s, s * 7.1) * shake * a }
        switch mode {
        case .chase, .far:
            // La caméra suit à moitié la trajectoire et à moitié le nez de la voiture : on voit la dérive.
            var t = flat
            if v > 4 && car.speed > 0 { let vd = normalize(F3(car.vel.x, 0, car.vel.z)); t = normalize(flat * 0.45 + vd * 0.55) }
            if fresh { dir = flat; h = car.pos.y }
            dir = normalize(dir + (t - dir) * min(1, dt * 5.2)); h += (car.pos.y - h) * min(1, dt * 11)
            let far = mode == .far, D: Float = (far ? 7.6 : 5.3) + k * 0.7, H: Float = far ? 2.75 : 1.72
            var p = F3(car.pos.x, h, car.pos.z) - dir * D + F3(0, H, 0)
            let g = max(world.h(p.x, p.z), 0) + 0.65; if p.y < g { p.y = g }
            let look = F3(car.pos.x, h, car.pos.z) + dir * 3.4 + F3(0, 0.62, 0) + F3(sh(0.10, 1), sh(0.10, 2), sh(0.10, 3))
            camera = .look(from: p, at: look, fov: lerp(0.90, 1.14, k), roll: clampf(car.ang.y * -0.012, -0.02, 0.02))
        case .hood, .bumper:
            let hood = mode == .hood, o = hood ? F3(0.55, 1.02, 0) : F3(2.12, 0.30, 0); let p = car.pos + car.q.act(o - F3(0, hood ? 0.0 : 0.1, 0)); var c = Camera()
            c.pos = p + F3(0, sh(0.015, 4), 0); c.fwd = normalize(car.fwd + F3(0, -0.02 + sh(0.006, 5), 0)); c.up = car.up; c.fov = lerp(1.0, 1.2, k); let r = normalize(cross(c.fwd, c.up)); c.up = cross(r, c.fwd); camera = c
        case .orbit:
            let a = time * 0.22 + 0.6, p0 = car.pos + F3(cos(a) * 5.4, 1.15 + 0.5 * sin(time * 0.17), sin(a) * 5.4); var p = p0; p.y = max(p.y, max(world.h(p.x, p.z), 0) + 0.5); camera = .look(from: p, at: car.pos + F3(0, 0.10, 0), fov: 0.72)
        case .front: let p0 = car.pos + flat * 5.2 + car.right * 2.4 + F3(0, 0.75, 0); var p = p0; p.y = max(p.y, max(world.h(p.x, p.z), 0) + 0.45); camera = .look(from: p, at: car.pos + F3(0, 0.05, 0), fov: 0.72)
        case .side: var p = car.pos + car.right * 5.6 - flat * 0.6 + F3(0, 0.7, 0); p.y = max(p.y, max(world.h(p.x, p.z), 0) + 0.45); camera = .look(from: p, at: car.pos + F3(0, 0.05, 0), fov: 0.72)
        case .trackside:
            let s = world.road[car.roadIndex].s
            if fresh || s > trackS + 26 || s < trackS - 130 {
                cut = true; trackS = s + 52; let r = world.roadAt(trackS), side: Float = r.curv > 0 ? -1 : 1, l: Float = 6.6; var p = r.p + F3(-r.dir.y, 0, r.dir.x) * side * l; p.y = max(world.h(p.x, p.z), 0.2) + 1.15 + 1.5 * abs(sin(trackS)); trackPos = p
            }
            let d = length(car.pos - trackPos); camera = .look(from: trackPos, at: car.pos + F3(0, 0.25, 0), fov: clampf(5.4 / max(d, 4), 0.16, 0.85))
        }
        fresh = false
    }
}

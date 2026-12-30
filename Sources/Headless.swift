import AppKit
import ImageIO
import Metal
import simd
import SwiftUI

/// Rendu hors écran pour vérifier les effets un par un sans ouvrir de fenêtre.
/// Exemple : Rallye --shot sortie.png --s 700 --warm 2 --off ao,sss --size 1600x900 --view chase
enum Headless {
    static func arg(_ n: String) -> String? { let a = CommandLine.arguments; guard let i = a.firstIndex(of: n), i + 1 < a.count else { return nil }; return a[i + 1] }
    static func save(_ t: MTLTexture, _ path: String) {
        let w = t.width, h = t.height; var px = [UInt8](repeating: 0, count: w * h * 4); t.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let type = path.hasSuffix(".jpg") ? "public.jpeg" : "public.png"
        let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type as CFString, 1, nil)!; CGImageDestinationAddImage(d, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary); CGImageDestinationFinalize(d)
    }
    /// Superpose l'interface à une image rendue, pour relire la mise en page.
    @MainActor static func hud(_ image: String, _ world: World, _ phase: Phase, lab: Bool, _ out: String) {
        let m = HUDModel(); m.phase = phase; m.showLab = lab; m.profile = stride(from: 0, to: world.road.count, by: 24).map { world.road[$0].p.y }; m.time = 143.27; m.best = 301.52; m.kmh = 87; m.gear = 3; m.rpm = 6400; m.progress = 0.38; m.altitude = 1362; m.note = world.notes.first { $0.grade == 0 }; m.next = world.notes.first { $0.grade == 4 }; m.noteDist = 60; m.splitText = "Secteur 1   −1.24 s"; m.splits = [72.1, 143.2, 221.4, 298.9]; m.newRecord = true; m.count = 3; m.fps = 120; m.gpu = 5.1; m.penalty = 5
        if CommandLine.arguments.contains("--rivals") {
            let nm = ["Zoé", "Karim", "Léa", "Tom"]; m.netHost = true; m.roomCode = "K7PX4M"; m.addresses = ["192.168.1.20"]; m.netName = "Zoé"; m.netCode = "K7PX4M"; m.found = [FoundGame(name: "Salon de Karim", domain: "local.", iface: 0)]
            if phase == .lobby { m.rows = (0..<3).map { PlayerRow(slot: $0, name: nm[$0], detail: ["hôte", "12 ms", "31 ms"][$0], me: $0 == 0) } }
            if phase == .race || phase == .finished { m.rows = [1, 0, 3, 2].enumerated().map { i, s in PlayerRow(slot: s, place: i + 1, name: nm[s], detail: phase == .race ? ["", "+14 m", "+52 m", "+88 m"][i] : ["5:01,77", "+4,31 s", "+12,90 s", "en course"][i], me: s == 0, finished: phase == .finished && i < 3, progress: [0.40, 0.38, 0.36, 0.33][i]) }; m.tags.tags = phase == .race ? [NameTag(slot: 1, name: "Karim", x: 0.62, y: 0.40, dist: 14)] : [] }
        }
        let bg = NSImage(contentsOfFile: image)!, r = ImageRenderer(content: ZStack { Image(nsImage: bg).resizable(); HUDView(m: m) }.frame(width: 1600, height: 900)); let c = r.cgImage!
        let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil)!; CGImageDestinationAddImage(d, c, nil); CGImageDestinationFinalize(d)
    }
    static func run() {
        let t0 = Date(); let dev = MTLCreateSystemDefaultDevice()!; let world = World()
        let r: Renderer
        do { r = try Renderer(device: dev, world: world) { print($0, String(format: "%.2f", Date().timeIntervalSince(t0))) } } catch { print("ERREUR", error); exit(1) }
        print("prêt en", String(format: "%.2f s", Date().timeIntervalSince(t0)))
        let sz = (arg("--size") ?? "1600x900").split(separator: "x").map { Int($0)! }
        if let v = arg("--scale") { r.renderScale = Float(v)! }; if let v = arg("--look") { r.look = UInt32(v)! }; if let v = arg("--debug") { r.debugView = UInt32(v)! }; if let v = arg("--jsign") { r.jitterSign = Float(v)! }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.outFormat, width: sz[0], height: sz[1], mipmapped: false); td.usage = [.renderTarget, .shaderRead]; td.storageMode = .shared; let target = dev.makeTexture(descriptor: td)!
        let names = ["tex", "nrm", "rough", "ao", "hdri", "soft", "planar", "sss", "part", "vol", "mblur", "grade"]
        func mask(_ s: String) -> UInt32 { var m: UInt32 = 0xFFF; for o in s.split(separator: ",") { if let i = names.firstIndex(of: String(o)) { m &= ~(1 << UInt32(i)) } }; return m }
        // Liste de plans : « s:vue:désactivés:fichier », séparés par des points-virgules.
        let shots = (arg("--shot") ?? "").split(separator: ";").map { $0.split(separator: ":", omittingEmptySubsequences: false).map(String.init) }
        let dt: Float = 1 / 60
        func frames(_ s0: Float, _ view: String, _ n: Int, wait: Bool) -> Double {
            let car = CarSim(world: world); car.place(at: s0); car.dirt = Float(arg("--dirt") ?? "0.35")!; let still = view.hasSuffix("0"); let ap = AutoPilot(skill: 0.9); r.particles.reset(); let cr = CameraRig(world: world); cr.mode = CameraRig.named(view); var prev = car.pose, time: Float = 10, ms = 0.0; let rv = (0..<3).map { _ in CarSim(world: world) }; var rvPrev = rv.map(\.pose)
            if !still { let rp = world.roadAt(s0); car.vel = F3(rp.dir.x, 0, rp.dir.y) * 17; for i in 0..<4 { car.wheels[i].omega = 17 / CarSim.radius } }
            for f in 0..<n {
                if !still { car.update(dt, ap.drive(car)) }; time += dt; r.particles.update(dt: dt, car: car, world: world, cam: cr.camera.pos); cr.update(dt, car, time); let p = car.pose
                let near = CommandLine.arguments.contains("--rivals") ? (1...3).map { k -> OtherCar in let o = rv[k - 1]; if still || f == 0 { let s = world.road[car.roadIndex].s + [0, 7, -1, 14][k]; o.place(at: s, side: [0, 1.6, -2.7, -1.5][k]); o.vel = car.vel } else { o.update(dt, AutoPilot(skill: 0.9, lane: [0, 1.6, -2.4, -1.5][k]).drive(o)) }; let q = o.pose; defer { rvPrev[k - 1] = q }; return OtherCar(pose: q, prev: f == 0 ? q : rvPrev[k - 1], pos: o.pos, dirt: 0.2, brake: 0, slot: k) } : []
                r.render(SceneInput(cam: cr.camera, car: p, prevCar: prev, carPos: car.pos, carFwd: car.fwd, dirt: car.dirt, brake: car.input.brake, dt: dt, time: time, others: near, cut: f == 0), width: sz[0], height: sz[1], to: target, wait: wait); prev = p
                if f > n / 2 { ms = r.gpuMs }
            }
            return ms
        }
        for s in shots { r.effects = mask(s[2]); _ = frames(Float(s[0])!, s[1], Int(arg("--frames") ?? "50")!, wait: true); save(target, s[3]); print(s[3], r.stats, "exposition", r.exposure) }
        if let h = arg("--hud"), let img = shots.first?[3] { MainActor.assumeIsolated { for (i, p) in (CommandLine.arguments.contains("--rivals") ? [Phase.race, .title, .finished, .multi, .lobby] : [Phase.race, .title, .finished, .paused]).enumerated() { hud(img, world, p, lab: i == 0 && CommandLine.arguments.contains("--lab"), h + "\(i).png") } } }
        if CommandLine.arguments.contains("--bench") {
            let ss = CommandLine.arguments.contains("--prof") ? [Float(3000)] : [Float(60), 640, 1500, 3000, 5000, 6800]
            if ss.count == 1 { for s in [Float(640), 3000] { r.profiling = true; r.passMs = [:]; _ = frames(s, "chase", 60, wait: true); r.profiling = false; print("s =", s, r.passMs.sorted { $0.value > $1.value }.map { String(format: "%@ %.2f", $0.key, $0.value / 60) }.joined(separator: " | ")) } }
            for s in ss { let a = Date(); _ = frames(s, "chase", 120, wait: false); RunLoop.main.run(until: Date().addingTimeInterval(0.1)); print("s =", s, String(format: "GPU %.2f ms, image complète %.2f ms", r.gpuMs, Date().timeIntervalSince(a) / 120 * 1000 - 0.8), r.stats) }
        }
    }
}

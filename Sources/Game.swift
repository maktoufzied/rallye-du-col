import AppKit
import Combine
import GameController
import simd

enum Phase { case loading, title, multi, lobby, countdown, race, paused, finished }

/// Tout ce que l'interface affiche.
final class HUDModel: ObservableObject {
    @Published var phase = Phase.loading
    @Published var loading = "Préparation"
    @Published var time: Float = 0
    @Published var kmh = 0
    @Published var gear = 1
    @Published var rpm: Float = 0
    @Published var progress: Float = 0
    @Published var altitude = 0
    @Published var note: PaceNote?
    @Published var noteDist = 0
    @Published var next: PaceNote?
    @Published var splitText = ""
    @Published var splitGood = true
    @Published var message = ""
    @Published var count = 0
    @Published var best: Float?
    @Published var newRecord = false
    @Published var penalty: Float = 0
    @Published var splits: [Float] = []
    @Published var showLab = false
    @Published var effects: UInt32 = 0xFFF
    @Published var look = 0
    @Published var debug = 0
    @Published var quality = 0
    @Published var camera = ""
    @Published var gpu: Double = 0
    @Published var fps = 0
    @Published var muted = false
    // Partie en réseau
    @Published var netName = "Pilote"
    @Published var netCode = ""
    @Published var netAddr = ""
    @Published var netMsg = ""
    @Published var netBusy = false
    @Published var netHost = false
    @Published var found: [FoundGame] = []
    @Published var rows: [PlayerRow] = []
    @Published var roomCode = ""
    @Published var addresses: [String] = []
    @Published var internetOn = false
    @Published var internet = ""
    @Published var internetGood = false
    @Published var raceOn = false
    @Published var askLeave = false
    let tags = TagsModel()
    var profile: [Float] = []
    static let looks = ["Alpin", "Pellicule 1985", "Froid d'altitude"]
    static let debugs = ["Image finale", "Couleur seule", "Normales", "Rugosité", "Occlusion", "Ombres", "Diffusion"]
    static let qualities: [(String, Float)] = [("Équilibrée", 0.5), ("Haute", 0.67), ("Maximale", 1.0)]
}

func formatTime(_ t: Float) -> String { let c = Int((max(0, t) * 100).rounded(.down)); return String(format: "%d:%02d,%02d", c / 6000, c / 100 % 60, c % 100) }

final class Game {
    let world: World, renderer: Renderer, hud: HUDModel, car: CarSim, rig: CameraRig, audio: Audio
    private var keys = Set<UInt16>(), prevPose: CarPose, clock: Float = 0, countdown: Float = 0, time: Float = 0, penalty: Float = 0
    private var noteIndex = 0, splits: [Float] = [], bestSplits: [Float] = [], msgT: Float = 0, splitT: Float = 0, offT: Float = 0, demoCamT: Float = 0, hudT: Float = 0, stuckT: Float = 0
    private var userCam = CameraRig.Mode.chase, padPrev = (a: false, b: false, y: false, menu: false), fpsAcc: Float = 0, fpsN = 0, steerKey: Float = 0, thrKey: Float = 0
    // Partie en réseau, voir Multi.swift
    var net: NetSession?, lan: Lan?, router: RouterPort?, netTimer: Timer?, activity: NSObjectProtocol?, raceRound: UInt32 = 0, netFinish: Float = -1, ghost: Float = 0
    let field: Field
    var tStage = 0, tT: Float = 0, tFail = 0
    static let splitPoints: [Float] = [0.25, 0.5, 0.75]

    init(world: World, renderer: Renderer, hud: HUDModel, audio: Audio) {
        self.world = world; self.renderer = renderer; self.hud = hud; self.audio = audio
        car = CarSim(world: world); rig = CameraRig(world: world); field = Field(world); prevPose = car.pose
        let d = UserDefaults.standard
        if let b = d.object(forKey: "best") as? Float { hud.best = b }; bestSplits = (d.array(forKey: "splits") as? [Float]) ?? []
        hud.netName = NetSession.cleanName(d.string(forKey: "netName") ?? "Pilote"); hud.netAddr = d.string(forKey: "netAddr") ?? ""
        hud.profile = stride(from: 0, to: world.road.count, by: 24).map { world.road[$0].p.y }
        hud.quality = min(2, max(0, d.integer(forKey: "quality"))); renderer.renderScale = HUDModel.qualities[hud.quality].1
        toTitle()
    }

    // MARK: États

    func toTitle() { audio.hush(); car.frozen = false; car.place(at: 500); renderer.particles.reset(); hud.phase = .title; hud.note = nil; hud.message = ""; rig.mode = .trackside; rig.reset(); demoCamT = 0 }
    func start(at s: Float? = nil, side: Float = 0) {
        car.place(at: s ?? world.startS, side: side); car.dirt = 0.12; car.frozen = true; renderer.particles.reset()
        time = 0; penalty = 0; splits = []; noteIndex = 0; countdown = 3.99; offT = 0; stuckT = 0; steerKey = 0; thrKey = 0
        hud.penalty = 0; hud.splits = []; hud.splitText = ""; hud.message = ""; hud.newRecord = false; hud.phase = .countdown; hud.time = 0
        rig.mode = userCam; rig.reset(); prevPose = car.pose
    }
    private func finish() {
        hud.phase = .finished; hud.note = nil; splits.append(time); hud.splits = splits
        let total = time
        if net != nil {
            // Les contacts faussent le chrono : une course en réseau ne compte pas pour le record.
            netFinish = time; netTick(); publishNet(); let p = hud.rows.first { $0.me }?.place ?? 1; audio.say("Arrivée. " + ["Première", "Deuxième", "Troisième", "Quatrième"][min(3, max(0, p - 1))] + " place."); rig.mode = .trackside; rig.reset(); return
        }
        if hud.best == nil || total < hud.best! { hud.newRecord = true; hud.best = total; bestSplits = splits; if !Game.selfTest { UserDefaults.standard.set(total, forKey: "best"); UserDefaults.standard.set(splits, forKey: "splits") } }
        audio.say(hud.newRecord ? "Arrivée. Nouveau record !" : "Arrivée."); rig.mode = .trackside; rig.reset()
    }
    private func respawn() {
        let s = clampf(world.road[car.roadIndex].s - 4, world.startS, world.finishS - 20)
        car.place(at: s); rig.reset(); prevPose = car.pose; penalty += 5; time += 5; hud.penalty = penalty; say("Remise en piste : +5 s"); offT = 0; stuckT = 0; ghost = 3
    }
    private func say(_ s: String) { hud.message = s; msgT = 2.4 }

    // MARK: Entrées. Les codes de touche sont positionnels : WASD et ZQSD tombent au même endroit.

    func key(_ e: NSEvent) -> Bool {
        if e.modifierFlags.contains(.command) { return false }
        let k = e.keyCode
        if e.type == .keyUp { keys.remove(k); return true }
        // Menu en réseau : on laisse le clavier aux champs de texte.
        if hud.phase == .multi { if k == 53 { closeMulti(); return true }; return false }
        if e.isARepeat { return true }
        if hud.phase == .lobby || net != nil {
            switch (k, hud.phase) {
            case (53, .lobby): leaveNet(); return true
            case (36, .lobby), (76, .lobby): lobbyStart(); return true
            case (53, _): if hud.askLeave { leaveNet() } else { hud.askLeave = true }; return true
            case (36, _), (76, _): if hud.askLeave { hud.askLeave = false } else if hud.phase == .finished { allToLobby() }; return true
            case (51, _): if hud.askLeave { allToLobby() }; return true
            case (15, .lobby), (8, .lobby): return true
            default: break
            }
        }
        keys.insert(k)
        switch k {
        case 38 where hud.phase == .title: openMulti()
        case 36, 76, 49:
            if hud.phase == .title || (hud.phase == .finished && net == nil) { start() }
            else if hud.phase == .paused && k != 49 { hud.phase = .race }
        case 53: escape()
        case 15: if hud.phase == .race { respawn() }
        case 51: if hud.phase == .race || hud.phase == .paused { start() }
        case 8: nextCamera()
        case 48: hud.showLab.toggle()
        case 46, 41: audio.muted.toggle(); hud.muted = audio.muted; if audio.muted { audio.hush() }
        case 9: debug((hud.debug + 1) % HUDModel.debugs.count)
        case 5: look((hud.look + 1) % HUDModel.looks.count)
        case 12 where hud.showLab: quality((hud.quality + 1) % 3)
        case 3: NSApp.keyWindow?.toggleFullScreen(nil)
        default:
            let row: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24]
            if let i = row.firstIndex(of: k) { toggle(i) }
        }
        return true
    }
    func releaseKeys() { keys.removeAll() }
    private func escape() { switch hud.phase { case .race: hud.phase = .paused; audio.hush(); case .paused, .finished, .countdown: toTitle(); default: break } }
    private func nextCamera() { guard hud.phase == .race || hud.phase == .countdown else { return }; let o: [CameraRig.Mode] = [.chase, .far, .hood, .bumper]; userCam = o[((o.firstIndex(of: userCam) ?? 0) + 1) % o.count]; rig.mode = userCam; say("Caméra : " + userCam.label) }
    func toggle(_ i: Int) { hud.effects ^= 1 << UInt32(i); renderer.effects = hud.effects; if !hud.showLab, let e = Effect(rawValue: i) { say(e.name + (renderer.isOn(e) ? " : activé" : " : désactivé")) } }
    func look(_ i: Int) { hud.look = i; renderer.look = UInt32(i); if !hud.showLab { say("Étalonnage : " + HUDModel.looks[i]) } }
    func debug(_ i: Int) { hud.debug = i; renderer.debugView = UInt32(i); if !hud.showLab { say("Vue : " + HUDModel.debugs[i]) } }
    func quality(_ i: Int) { hud.quality = i; renderer.renderScale = HUDModel.qualities[i].1; UserDefaults.standard.set(i, forKey: "quality") }

    /// Autotest : l'application réelle, pilotée automatiquement, du compte à rebours à l'arrivée.
    static let selfTest = CommandLine.arguments.contains("--selftest")
    private var testT: Float = 0, testLog: Float = 0, testStage = 0, testMark: Float = 0, testLow = 999, testSum = 0, testFrames = 0
    func press(_ k: UInt16, _ up: Bool = false) {
        guard let w = NSApp.windows.first(where: { $0.isVisible }) else { return }
        if let e = NSEvent.keyEvent(with: up ? .keyUp : .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: k) { NSApp.postEvent(e, atStart: false) }
    }
    private func check(_ ok: Bool, _ what: String) { print(ok ? "OK    " : "ÉCHEC ", what) }
    private func selfTestTick(_ dt: Float) {
        testT += dt; testLog += dt
        func next(_ n: Int) { testStage = n; testT = 0 }
        switch testStage {
        case 0: if testT > 2 { check(hud.phase == .title, "écran titre"); press(36); next(1) }
        case 1: if hud.phase == .race { check(true, "Entrée lance la course, compte à rebours terminé"); press(126); next(2) }
        case 2: if testT > 4 { check(hud.kmh > 60, "flèche haut accélère : \(hud.kmh) km/h"); testMark = time; press(36); next(3) }
        case 3: if testT > 0.4 { check(hud.phase == .race && time > testMark, "Entrée ne relance pas la course en roulant"); press(126, true); press(53); next(4) }
        case 4: if testT > 0.4 { check(hud.phase == .paused, "Échap met en pause"); testMark = time; press(36); next(5) }
        case 5: if testT > 0.5 { check(hud.phase == .race && time > testMark, "Entrée reprend"); press(8); press(48); press(29); next(6) }
        case 6: if testT > 0.5 { check(rig.mode == .far && hud.showLab, "C change de caméra, Tab ouvre le panneau"); check(renderer.effects != HUDModel().effects, "touche 0 coupe un effet"); press(29); press(48); press(8); press(8); press(8); next(7) }
        case 7: if testT > 8 { car.place(at: 2700); rig.reset(); next(8) }
        case 8: if testT > 8 { car.place(at: world.finishS - 330); rig.reset(); next(9) }
        case 9: if hud.phase == .finished { check(true, "arrivée franchie en \(formatTime(time)), pénalité \(penalty) s"); next(10) } else if testT > 40 { check(false, "arrivée jamais franchie"); exit(1) }
        default: if testT > 3 { toTitle(); check(hud.phase == .title, "retour au menu"); print("images/s : moyenne \(testSum / max(1, testFrames)), minimum \(testLow)"); exit(0) }
        }
        if testStage >= 7 && testStage < 10 && testT > 1.5 && hud.fps > 0 { testLow = min(testLow, hud.fps); testSum += hud.fps; testFrames += 1 }
        if testLog > 2 { testLog = 0; print(String(format: "       s=%.0f m, %d km/h, %d img/s, GPU %.1f ms, %d particules, note %@", world.road[car.roadIndex].s, hud.kmh, hud.fps, renderer.gpuMs, renderer.particles.count, hud.note?.text ?? "-")) }
    }
    private func controls(_ dt: Float) -> Controls {
        if Game.netTest != nil { return AutoPilot(skill: net?.slot == 0 ? 0.80 : 0.84, lane: gridPlace(net?.slot ?? 0, world).side).drive(car) }
        if Game.selfTest && testStage >= 7 { return AutoPilot(skill: 0.8).drive(car) }
        func d(_ a: UInt16...) -> Bool { a.contains { keys.contains($0) } }
        // Clavier : on adoucit l'appui pour pouvoir doser le volant.
        let st: Float = (d(124, 2) ? 1 : 0) - (d(123, 0) ? 1 : 0); let v = length(car.vel), back = st == 0 || st * steerKey < 0
        steerKey = approach(steerKey, st, dt * (back ? 7.5 : lerp(4.2, 2.7, smooth(8, 38, v)))); let up = d(126, 13); thrKey = approach(thrKey, up ? 1 : 0, dt * 6)
        var c = Controls(throttle: thrKey, brake: d(125, 1) ? 1 : 0, steer: steerKey, handbrake: d(49))
        if let g = GCController.current?.extendedGamepad {
            let x = g.leftThumbstick.xAxis.value + g.dpad.xAxis.value; if abs(x) > 0.06 { c.steer = clampf(x * (0.55 + 0.45 * abs(x)), -1, 1) }
            c.throttle = max(c.throttle, g.rightTrigger.value); c.brake = max(c.brake, g.leftTrigger.value); if g.buttonA.isPressed || g.rightShoulder.isPressed { c.handbrake = true }
        }
        return c
    }
    private func pollPad() {
        guard let g = GCController.current?.extendedGamepad else { return }
        let n = (a: g.buttonA.isPressed, b: g.buttonB.isPressed, y: g.buttonY.isPressed, menu: g.buttonMenu.isPressed)
        if n.a && !padPrev.a && (hud.phase == .title || (hud.phase == .finished && net == nil)) { start() }; if n.b && !padPrev.b && hud.phase == .race { respawn() }; if n.y && !padPrev.y { nextCamera() }
        if n.menu && !padPrev.menu && net != nil { hud.askLeave.toggle() } else if n.menu && !padPrev.menu { if hud.phase == .paused { hud.phase = .race } else { escape() } }; padPrev = n
    }

    // MARK: Boucle

    func frame(_ rawDt: Float, width: Int, height: Int, target: MTLTexture, drawable: MTLDrawable) {
        pollPad(); if Game.selfTest { selfTestTick(rawDt) }; if Game.netTest != nil { netTestTick(rawDt) }; netTick()
        let dt = clampf(rawDt, 1 / 240, 1 / 24), paused = hud.phase == .paused
        fpsAcc += rawDt; fpsN += 1
        if !paused {
            clock += dt; ghost = max(0, ghost - dt)
            if online, let n = net { car.rivals = field.update(n, dt: dt, solid: ghost <= 0 && hud.phase != .finished) }
            switch hud.phase {
            case .title, .multi, .lobby:
                car.update(dt, AutoPilot(skill: 0.84).drive(car))
                if world.road[car.roadIndex].s > world.finishS - 30 || car.up.y < 0.3 { car.place(at: 60); rig.reset() }
                demoCamT += dt; let cyc: [CameraRig.Mode] = [.trackside, .orbit, .chase, .front]; rig.mode = cyc[Int(demoCamT / 11) % cyc.count]
            case .countdown:
                countdown = net == nil ? countdown - dt : 1 - raceClock; hud.count = max(0, Int(countdown)); car.update(dt, controls(dt))
                if countdown < 1 { car.frozen = false; hud.phase = .race; say("Partez !"); audio.say("Partez !") }
            case .race: race(dt)
            case .finished: var c = AutoPilot(skill: 0.5).drive(car); if world.road[car.roadIndex].s > world.finishS + 45 - Float(net?.slot ?? 0) * 11 { c = Controls(brake: 1) }; car.update(dt, c)
            default: break
            }
            renderer.particles.update(dt: dt, car: car, others: online ? field.entries.map(\.car) : [], world: world, cam: rig.camera.pos)
        }
        msgT -= dt; splitT -= dt; if msgT <= 0 && !hud.message.isEmpty { hud.message = "" }; if splitT <= 0 && !hud.splitText.isEmpty { hud.splitText = "" }
        audio.update(car, active: hud.phase == .race || hud.phase == .countdown ? 1 : (hud.phase == .finished ? 0.5 : (hud.phase == .title || hud.phase == .multi || hud.phase == .lobby ? 0.22 : 0)))
        audio.update(others: online ? field.entries.map(\.car) : [], cam: rig.camera, active: online)
        if !paused { rig.update(dt, car, clock) }
        let pose = car.pose
        renderer.render(SceneInput(cam: rig.camera, car: pose, prevCar: paused ? pose : prevPose, carPos: car.pos, carFwd: car.fwd, dirt: car.dirt, brake: car.input.brake, dt: dt, time: clock, slot: online ? net!.slot : 0, others: online ? field.entries.map { OtherCar(pose: $0.car.pose, prev: $0.prev, pos: $0.car.pos, dirt: $0.car.dirt, brake: $0.car.input.brake, slot: $0.slot) } : [], cut: rig.cut && !paused), width: width, height: height, to: target, present: drawable)
        prevPose = pose; publishTags(rig.camera, aspect: Float(width) / Float(max(1, height)))
        hudT += rawDt; if hudT > 1 / 31 { hudT = 0; publish() }
    }

    private func race(_ dt: Float) {
        car.update(dt, hud.askLeave && Game.netTest == nil ? Controls(brake: car.speed > 1 ? 0.3 : 0) : controls(dt)); time = net == nil ? time + dt : raceClock + penalty
        let r = world.road[car.roadIndex], s = r.s, total = world.finishS - world.startS, prog = (s - world.startS) / total
        let v = length(car.vel)
        // Le copilote annonce environ trois secondes avant le virage.
        while noteIndex < world.notes.count && world.notes[noteIndex].s < s + max(28, v * 3.3) {
            let n = world.notes[noteIndex]; if n.s > s - 5 { var t = n.text; if noteIndex + 1 < world.notes.count, world.notes[noteIndex + 1].s - n.s - n.length < 28 { t += ", sur " + world.notes[noteIndex + 1].text.lowercased() }; audio.say(t) }; noteIndex += 1
        }
        if splits.count < 3 && prog >= Game.splitPoints[splits.count] {
            splits.append(time); hud.splits = splits; let i = splits.count - 1
            if bestSplits.count == 4 && net == nil { let d = time - bestSplits[i]; hud.splitGood = d <= 0; hud.splitText = String(format: "Secteur %d   %@%.2f s", i + 1, d <= 0 ? "−" : "+", abs(d)).replacingOccurrences(of: ".", with: ",") } else { hud.splitGood = true; hud.splitText = "Secteur \(i + 1)   " + formatTime(time) }; splitT = 4
        }
        let off = length(F2(car.pos.x - r.p.x, car.pos.z - r.p.z)); offT = off > 26 || car.pos.y < -2.2 ? offT + dt : 0; stuckT = (car.up.y < 0.25 && v < 3) ? stuckT + dt : 0
        if offT > 2.5 || stuckT > 1.6 { respawn() } else if off > 14 && msgT <= 0 { say("Hors piste — R pour revenir") }
        if s >= world.finishS { finish() }
    }

    private func publish() {
        publishNet()
        let s = world.road[car.roadIndex].s
        hud.kmh = Int(car.kmh.rounded()); hud.gear = car.gear; hud.rpm = car.rpm; hud.progress = clampf(s / world.road.last!.s, 0, 1); hud.altitude = 1240 + Int(car.pos.y); hud.time = time; hud.camera = rig.mode.label; hud.gpu = renderer.gpuMs
        if fpsAcc > 0.5 { hud.fps = Int((Float(fpsN) / fpsAcc).rounded()); fpsAcc = 0; fpsN = 0 }
        if hud.phase == .race || hud.phase == .countdown {
            let i = world.notes.firstIndex { $0.s + $0.length * 0.6 > s }; let n = i.map { world.notes[$0] }
            if let n, n.s - s < 190 { hud.note = n; hud.noteDist = max(0, Int((n.s - s) / 10) * 10); hud.next = i! + 1 < world.notes.count && world.notes[i! + 1].s - n.s < 150 ? world.notes[i! + 1] : nil } else { hud.note = nil; hud.next = nil }
        }
    }
}

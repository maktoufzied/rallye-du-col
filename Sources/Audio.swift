import AVFoundation

/// Synthèse sonore en temps réel : moteur, turbo, pétarades, gravier, vent, chocs. Aucun fichier audio.
final class Audio {
    struct Params { var rpm: Float = 1000; var load: Float = 0; var slip: Float = 0; var speed: Float = 0; var surface: Float = 0; var impact: Float = 0; var gain: Float = 0; var pop: Float = 0 }
    struct Far { var rpm: Float = 1000; var load: Float = 0; var gain: Float = 0; var pan: Float = 0 }
    private let engine = AVAudioEngine()
    private let far = UnsafeMutablePointer<Far>.allocate(capacity: 3)
    private let p = UnsafeMutablePointer<Params>.allocate(capacity: 1)
    private let voice = AVSpeechSynthesizer()
    private let frVoice = AVSpeechSynthesisVoice(language: "fr-FR")
    var muted = false
    private var lastThrottle: Float = 0

    init() {
        p.initialize(to: Params())
        let sr = Float(engine.outputNode.outputFormat(forBus: 0).sampleRate), rate = sr > 8000 ? sr : 48000
        let fmt = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
        let q = p
        var s = Params(), ph: Float = 0, turbo: Float = 0, tph: Float = 0, seed: UInt32 = 12345
        var lp1: Float = 0, lp2: Float = 0, lpW: Float = 0, lpE: Float = 0, pop: Float = 0, thump: Float = 0, thPh: Float = 0, lastImp: Float = 0, bpL: Float = 0, bpB: Float = 0
        let node = AVAudioSourceNode(format: fmt) { _, _, n, abl -> OSStatus in
            let t = q.pointee, bufs = UnsafeMutableAudioBufferListPointer(abl)
            let L = bufs[0].mData!.assumingMemoryBound(to: Float.self), R = bufs.count > 1 ? bufs[1].mData!.assumingMemoryBound(to: Float.self) : L
            let k: Float = 1 - exp(-1 / (rate * 0.03))
            func noise() -> Float { seed = seed &* 1664525 &+ 1013904223; return Float(Int32(bitPattern: seed)) / 2147483648 }
            if t.pop > 0 { pop = max(pop, t.pop); q.pointee.pop = 0 }
            if t.impact > lastImp + 0.08 { thump = max(thump, t.impact) }; lastImp = t.impact
            for i in 0..<Int(n) {
                s.rpm += (t.rpm - s.rpm) * k; s.load += (t.load - s.load) * k; s.slip += (t.slip - s.slip) * k; s.speed += (t.speed - s.speed) * k; s.surface += (t.surface - s.surface) * k; s.gain += (t.gain - s.gain) * k * 0.2
                // Quatre cylindres : deux explosions par tour, avec un léger déséquilibre entre cylindres.
                ph += s.rpm / 60 / rate; if ph > 1000 { ph -= 1000 }
                let a = ph * 2 * .pi
                var e = sin(a * 2) * 0.55 + sin(a * 4 + 0.6) * 0.42 + sin(a * 6 + 1.1) * 0.25 + sin(a) * 0.30 + sin(a * 3 + 0.3) * 0.22 + sin(a * 8) * 0.13 + sin(a * 0.5) * 0.16
                let n0 = noise(); lpE += (n0 - lpE) * 0.18
                e += lpE * (0.35 + 0.5 * s.load) * (0.5 + 0.5 * sin(a * 2))
                let drive = 1.3 + 2.8 * s.load; e = tanh(e * drive) * (0.20 + 0.36 * s.load + 0.10 * min(s.rpm / 7000, 1))
                let cut = 0.10 + 0.32 * s.load + 0.16 * min(s.rpm / 7000, 1); bpL += (e - bpL) * cut; bpB += (bpL - bpB) * min(1, cut * 1.7)
                let eng = bpB * 0.85
                turbo += ((s.load * min(s.rpm / 5200, 1)) - turbo) / (rate * 0.35); tph += (2600 + 6800 * turbo) / rate; if tph > 1 { tph -= 1 }
                let tb = sin(tph * 2 * .pi) * turbo * turbo * 0.020 + lpE * turbo * 0.03
                // Gravier : bruit filtré plus claquements épars des cailloux sous la caisse.
                let w = noise(); lp1 += (w - lp1) * 0.30; lp2 += (w - lp2) * 0.045; let hp = lp1 - lp2
                let sp = min(s.speed / 32, 1), roll = hp * (0.20 * sp + 0.34 * min(s.slip / 14, 1)) * (s.surface > 0.5 ? 0.55 : 1) + lp2 * 0.5 * sp
                let click: Float = abs(w) > 0.9994 - 0.0010 * sp ? w * 0.45 * sp * (s.surface > 0.5 ? 0.15 : 1) : 0
                lpW += (noise() - lpW) * (0.02 + 0.05 * sp); let wind = lpW * sp * sp * 0.55
                pop *= 1 - 1 / (rate * 0.028); let pp = tanh((n0 * 1.6 + sin(a * 1.5)) * 2) * pop * 0.5
                thump *= 1 - 1 / (rate * 0.10); thPh += 62 / rate; let th = (sin(thPh * 2 * .pi) * 0.8 + lp1 * 0.9) * thump
                let g = s.gain * 0.62, m = eng + tb + pp + th
                L[i] = tanh((m + roll + click + wind) * g); R[i] = tanh((m + roll * 0.92 - click * 0.6 + wind * 0.9) * g)
            }
            return noErr
        }
        engine.attach(node); engine.connect(node, to: engine.mainMixerNode, format: fmt)
        // Moteurs des autres joueurs : même recette allégée, placés à gauche ou à droite selon leur position.
        far.initialize(repeating: Far(), count: 3); let fq = far; var fs = [Far](repeating: Far(), count: 3), fph = [Float](repeating: 0, count: 3), flp = [Float](repeating: 0, count: 3)
        let others = AVAudioSourceNode(format: fmt) { _, _, n, abl -> OSStatus in
            let bufs = UnsafeMutableAudioBufferListPointer(abl), L = bufs[0].mData!.assumingMemoryBound(to: Float.self), R = bufs.count > 1 ? bufs[1].mData!.assumingMemoryBound(to: Float.self) : L
            for i in 0..<Int(n) { L[i] = 0; if bufs.count > 1 { R[i] = 0 } }
            let k: Float = 1 - exp(-1 / (rate * 0.05))
            for c in 0..<3 {
                let t = fq[c]; if t.gain < 0.001 && fs[c].gain < 0.001 { continue }
                for i in 0..<Int(n) {
                    fs[c].rpm += (t.rpm - fs[c].rpm) * k; fs[c].load += (t.load - fs[c].load) * k; fs[c].gain += (t.gain - fs[c].gain) * k; fs[c].pan += (t.pan - fs[c].pan) * k
                    fph[c] += fs[c].rpm / 60 / rate; if fph[c] > 1000 { fph[c] -= 1000 }; let a = fph[c] * 2 * .pi
                    let e = tanh((sin(a * 2) * 0.6 + sin(a * 4 + 0.6) * 0.4 + sin(a) * 0.3 + sin(a * 3 + 0.3) * 0.2) * (1.2 + 2.2 * fs[c].load)) * (0.16 + 0.30 * fs[c].load)
                    flp[c] += (e - flp[c]) * (0.08 + 0.25 * min(fs[c].gain * 2, 1)); let v = flp[c] * fs[c].gain
                    L[i] += v * (1 - max(0, fs[c].pan) * 0.7); if bufs.count > 1 { R[i] += v * (1 + min(0, fs[c].pan) * 0.7) }
                }
            }
            return noErr
        }
        engine.attach(others); engine.connect(others, to: engine.mainMixerNode, format: fmt)
        engine.mainMixerNode.outputVolume = 0.75
        do { try engine.start() } catch { print("Audio indisponible :", error.localizedDescription) }
    }

    func update(_ car: CarSim, active: Float) {
        var slip: Float = 0; for w in car.wheels where w.contact { slip = max(slip, w.slipSpeed) }
        let soft = car.wheels.contains { $0.contact && ($0.surface == .snow || $0.surface == .grass) }
        let th = car.input.throttle
        if lastThrottle > 0.7 && th < 0.2 && car.rpm > 4800 { p.pointee.pop = 1 } else if th < 0.1 && car.rpm > 4300 && Float.random(in: 0...1) < 0.07 { p.pointee.pop = Float.random(in: 0.3...0.9) }
        lastThrottle = th
        p.pointee.rpm = car.rpm; p.pointee.load = th; p.pointee.slip = slip; p.pointee.speed = length(car.vel); p.pointee.surface = soft ? 1 : 0; p.pointee.impact = car.impact; p.pointee.gain = muted ? 0 : active
    }
    func update(others: [CarSim], cam: Camera, active: Bool) {
        for k in 0..<3 {
            guard k < others.count, active, !muted else { far[k].gain = 0; continue }
            let c = others[k], d = c.pos - cam.pos, l = max(length(d), 1)
            far[k] = Far(rpm: c.rpm, load: c.input.throttle, gain: 0.55 * min(1, 7 / l) * smooth(160, 90, l), pan: dot(d / l, cam.right))
        }
    }
    func say(_ text: String) {
        if muted { return }
        let u = AVSpeechUtterance(string: text); u.voice = frVoice; u.rate = 0.56; u.pitchMultiplier = 1.05; u.volume = 1
        if voice.isSpeaking { voice.stopSpeaking(at: .word) }
        voice.speak(u)
    }
    func hush() { voice.stopSpeaking(at: .immediate) }
}

import Foundation
import QuartzCore
import simd

/// Essais du multijoueur sans fenêtre : quatre sessions, de vraies prises UDP sur la boucle locale, un temps virtuel accéléré.
/// Rallye --nettest [--loss 0.1] [--delay 0.05] [--jitter 0.03]
enum NetTest {
    static var failed = 0
    static func check(_ ok: Bool, _ s: String) { print(ok ? "OK    " : "ÉCHEC ", s); if !ok { failed += 1 } }
    final class Peer {
        let net: NetSession, car: CarSim, field: Field, skew: Double, skill: Float; var round: UInt32 = 0, finish: Float = -1, asleep = false, off: Float = 0, ghost: Float = 0, resets = 0
        init(_ n: NetSession, _ w: World, _ skew: Double, _ skill: Float) { net = n; car = CarSim(world: w); field = Field(w); self.skew = skew; self.skill = skill }
        func step(_ t: Double, _ dt: Float) {
            if asleep { return }
            net.tick(t + skew)
            if net.phase == .race && net.round != round && net.me?.racing == true { round = net.round; finish = -1; field.clear(); let g = gridPlace(net.slot, car.world); car.place(at: g.s, side: g.side); car.frozen = true }
            if net.phase == .race && round == net.round {
                car.rivals = field.update(net, dt: dt, solid: finish < 0 && ghost <= 0); ghost -= dt; let time = Float(net.time - net.t0); if time >= 0 { car.frozen = false }
                var c = AutoPilot(skill: skill, lane: net.slot % 2 == 0 ? -1 : 1).drive(car); let s = car.world.road[car.roadIndex].s
                if finish >= 0 && s > car.world.finishS + 40 { c = Controls(brake: 1) }; car.update(dt, c)
                let r = car.world.road[car.roadIndex]; off = length(F2(car.pos.x - r.p.x, car.pos.z - r.p.z)) > 14 || car.up.y < 0.3 || (length(car.vel) < 1 && time > 5 && finish < 0) ? off + dt : 0
                if off > 2.5 { car.place(at: max(car.world.startS, s - 4)); off = 0; ghost = 3; resets += 1 }
                if finish < 0 && s >= car.world.finishS { finish = time }
                net.mine = car.netState(stamp: net.time, round: round, s: s, finish: finish, solid: ghost <= 0)
            }
        }
    }
    /// Même chemin que de vrais amis : port ouvert normalement, adresse Wi-Fi ou Ethernet de ce Mac.
    static func lan() {
        guard let ip = Lan.addresses().first, let h = NetSession.host(name: "Hôte"), let g = NetSession.join(name: "Ami", code: h.code, targets: NetAddr.resolve(ip, defaultPort: h.port)) else { print("ÉCHEC  pas de réseau local"); exit(1) }
        var t = CACurrentMediaTime(); let e = t + 3; while t < e && !(g.joined && h.players.count == 2) { t = CACurrentMediaTime(); h.tick(t); g.tick(t); usleep(8000) }
        check(g.joined && h.players.count == 2, "connexion par l'adresse locale, port UDP \(h.port)" + (g.blocked ? " (envoi bloqué par macOS)" : "")); h.leave(); usleep(20000); g.tick(t); check(g.ended == .hostLeft, "fermeture reçue"); exit(failed == 0 ? 0 : 1)
    }
    static func run() {
        let w = World(), dt: Float = 1 / 60; var t = 100.0
        func f(_ n: String, _ d: Double) -> Double { Headless.arg(n).flatMap(Double.init) ?? d }
        let loss = f("--loss", 0.10), delay = f("--delay", 0.05), jitter = f("--jitter", 0.03); func bad(_ n: NetSession) { n.loss = loss; n.delay = delay; n.jitter = jitter }
        print("réseau simulé : \(Int(loss * 100)) % de pertes, \(Int(delay * 1000)) ms + 0 à \(Int(jitter * 1000)) ms par trajet")
        let host = NetSession.host(name: "Hôte", port: 0, loopback: true)!; bad(host)
        func guest(_ n: String, _ code: String) -> NetSession { let g = NetSession.join(name: n, code: code, targets: NetAddr.resolve("127.0.0.1", defaultPort: host.port), loopback: true)!; bad(g); return g }
        var peers = [Peer(host, w, 0, 0.80)]
        func go(_ s: Double, _ extra: [NetSession] = [], _ each: () -> Void = {}) { let e = t + s; while t < e { t += Double(dt); for p in peers { p.step(t, dt) }; for x in extra { x.tick(t) }; each() } }

        // Salon
        for (i, n) in ["Ana", "Bob\u{7}\n", "Chloé 🏁 au nom beaucoup trop long"].enumerated() { peers.append(Peer(guest(n, host.code.lowercased()), w, Double(i + 1) * 5000, [0.84, 0.78, 0.88][i])); go(0.4) }
        go(1.5)
        check(host.players.count == 4 && peers.allSatisfy { $0.net.joined && $0.net.players.count == 4 }, "quatre joueurs dans le salon : \(host.players.map(\.name))")
        check(Set(peers.map { $0.net.slot }).count == 4, "chacun a sa place : \(peers.map { $0.net.slot })")
        let fifth = guest("Cinquième", host.code), wrong = guest("Intrus", host.code == "AAAAAA" ? "BBBBBB" : "AAAAAA"); go(21, [fifth, wrong])
        check(fifth.ended == .full, "un cinquième joueur est refusé"); check(wrong.ended == .noAnswer && host.players.count == 4, "un mauvais code n'obtient aucune réponse")
        let s = UDPSocket(port: 0, loopback: true)!, to = NetAddr.resolve("127.0.0.1", defaultPort: host.port)[0]; var rng = SystemRandomNumberGenerator()
        for k in 0..<3000 { var d = Data((0..<Int.random(in: 0...600)).map { _ in UInt8.random(in: 0...255, using: &rng) }); if k % 2 == 0 { d = Data("RCOL".utf8) + d }; s.send(d, to: to); if k % 100 == 0 { go(0.017) } }
        for n in 0..<400 { var r = WireIn(Data((0..<n).map { _ in UInt8.random(in: 0...255) })); _ = r.text(); let c = r.car(); if r.ok && !(c.pos.x.isFinite && abs(c.pos.x) <= 2100 && c.q.vector.x.isFinite) { check(false, "valeur absurde acceptée") } }
        check(host.players.count == 4, "3 000 paquets aléatoires ignorés")

        // Course complète
        host.startRace(); go(1.5)
        check(peers.allSatisfy { $0.round == 1 }, "la course part chez tout le monde")
        let truth = peers.map { $0.net.time - $0.skew * 0 }, spread = truth.max()! - truth.min()!; check(spread < 0.04, String(format: "horloges communes à %.0f ms près", spread * 1000))
        var err: [Float] = [], worst: Float = 0, deep: Float = 0, jump: Float = 0, last: [String: F3] = [:]
        let a0 = Date(), t1 = t; var nan = false
        while t - t1 < 480 && !peers.allSatisfy({ $0.finish >= 0 }) {
            go(Double(dt))
            for p in peers {
                if !p.car.pos.x.isFinite || !p.car.vel.x.isFinite { nan = true }
                for e in p.field.entries {
                    let o = peers.first { $0.net.slot == e.slot }!; if o.ghost > 2 || o.finish >= 0 { last["\(p.net.slot)\(e.slot)"] = nil; continue }
                    let d = length(e.car.pos - o.car.pos); err.append(d); worst = max(worst, d)
                    let k = "\(p.net.slot)\(e.slot)"; if let l = last[k] { jump = max(jump, length(e.car.pos - l - e.car.vel * dt)) }; last[k] = e.car.pos
                }
            }
            for i in 0..<4 { for j in (i + 1)..<4 where peers[i].ghost <= 0 && peers[j].ghost <= 0 && peers[i].finish < 0 && peers[j].finish < 0 { let a = peers[i].car, b = peers[j].car; if abs(a.pos.y - b.pos.y) < 1 { deep = max(deep, 1.8 - length(a.pos - b.pos)) } } }
        }
        go(1.5); err.sort()
        print(String(format: "       course simulée en %.1f s ; contacts %d, remises en piste %d", Date().timeIntervalSince(a0), peers.reduce(0) { $0 + $1.car.bumps }, peers.reduce(0) { $0 + $1.resets }))
        check(!nan, "aucune valeur non finie"); check(peers.allSatisfy { $0.finish > 0 }, "quatre arrivées : " + peers.map { formatTime($0.finish) }.joined(separator: "  "))
        check(peers.contains { $0.car.bumps > 0 }, "des contacts ont bien eu lieu"); check(deep < 1.2, String(format: "les voitures ne se traversent pas : centres au plus près à %.2f m", 1.8 - deep))
        let bad = Float(1 + delay * 12); check(err[err.count / 2] < 0.3 * bad && err[err.count * 95 / 100] < 0.7 * bad, String(format: "écart entre voiture vue et voiture réelle : médiane %.2f m, 95 %% sous %.2f m, pire %.2f m", err[err.count / 2], err[err.count * 95 / 100], worst))
        check(jump < 0.9 * bad, String(format: "plus gros à-coup à l'image : %.2f m", jump))
        let order = peers.map { ranking($0.net.racers).map(\.slot) }; check(Set(order).count == 1, "même classement chez tous : \(order[0])")

        // Départs, retours, fin de partie
        host.backToLobby(); go(1); check(peers.allSatisfy { $0.net.phase == .lobby }, "retour au salon pour tous")
        host.startRace(); go(7); peers[2].asleep = true; go(6)
        check(host.players.first { $0.slot == peers[2].net.slot }?.online == false && peers[1].field.entries.count == 2, "un joueur coupé disparaît, la course continue")
        peers[3].net.leave(); peers[3].asleep = true; go(0.5); check(host.players.first { $0.slot == peers[3].net.slot }?.online == false, "un départ volontaire se voit tout de suite")
        host.backToLobby(); go(0.5); check(host.players.count == 2, "leurs places sont libérées au salon"); let late = guest("Retardataire", host.code); go(1, [late]); check(late.joined && host.players.count == 3, "un nouveau joueur prend la place")
        host.leave(); peers[0].asleep = true; go(0.3); check(peers[1].net.ended == .hostLeft, "l'hôte part : les invités sont prévenus")
        // Box : lecture des réponses, sans toucher à la vraie box.
        func ip(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> UInt32 { [a, b, c, d].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }
        check(RouterPort.read(0, ip(203, 0, 113, 7), 47624, 47624) == .open("203.0.113.7") && RouterPort.read(0, ip(203, 0, 113, 7), 50000, 47624) == .open("203.0.113.7:50000"), "adresse Internet bien lue")
        if case .failed = RouterPort.read(0, ip(100, 80, 1, 1), 47624, 47624) { check(true, "adresse partagée par l'opérateur détectée") } else { check(false, "adresse partagée") }
        // Découverte, limitée à ce Mac : rien n'est annoncé sur le réseau.
        let ad = Lan(localOnly: true), sc = Lan(localOnly: true); ad.advertise("Essai", port: 47999); sc.browse(); let e = Date().addingTimeInterval(3); while Date() < e && sc.found.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        var got: [NetAddr] = []; if let g = sc.found.first { Lan.resolve(g) { got = $0 }; let e2 = Date().addingTimeInterval(4); while Date() < e2 && got.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        check(sc.found.first?.name == "Essai" && !got.isEmpty && got.allSatisfy { UInt16(bigEndian: $0.a.sin6_port) == 47999 }, "partie trouvée automatiquement (Bonjour), adresse et port résolus")
        print(failed == 0 ? "TOUT PASSE" : "\(failed) ÉCHEC(S)"); exit(failed == 0 ? 0 : 1)
    }
}

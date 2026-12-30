import AppKit
import simd

struct PlayerRow: Identifiable, Equatable { var slot: Int; var place = 0; var name: String; var detail = ""; var me = false; var online = true; var finished = false; var progress: Float = 0; var id: Int { slot } }
struct NameTag: Identifiable, Equatable { var slot: Int; var name: String; var x: Float; var y: Float; var dist: Float; var id: Int { slot } }
/// À part du reste de l'interface : les étiquettes bougent à chaque image.
final class TagsModel: ObservableObject { @Published var tags: [NameTag] = [] }

/// Partie en réseau : salon, départ commun, classement.
extension Game {
    var online: Bool { net != nil && (hud.phase == .countdown || hud.phase == .race || hud.phase == .finished) }

    // MARK: Menu

    func openMulti() {
        guard hud.phase == .title else { return }
        releaseKeys(); hud.phase = .multi; hud.netMsg = ""; hud.netBusy = false; let l = Lan(localOnly: Game.netTest != nil); lan = l
        l.changed = { [weak self, weak l] in self?.hud.found = l?.found ?? [] }; l.browse()
    }
    func closeMulti() { dropNet(); toTitle() }
    private func remember() { hud.netName = NetSession.cleanName(hud.netName); hud.netCode = NetSession.cleanCode(hud.netCode); if Game.netTest == nil { UserDefaults.standard.set(hud.netName, forKey: "netName"); UserDefaults.standard.set(hud.netAddr, forKey: "netAddr") } }

    func hostGame() {
        guard net == nil, !hud.netBusy else { return }; remember()
        guard let n = Game.netTest != nil ? NetSession.host(name: hud.netName, code: "TESTES", port: 47990, loopback: true) : NetSession.host(name: hud.netName) else { hud.netMsg = "Impossible d'ouvrir un port réseau sur ce Mac."; return }
        hud.roomCode = n.code; hud.netHost = true; hud.internet = ""; hud.internetOn = false
        hud.addresses = Lan.addresses().map { n.port == NetSession.defaultPort ? $0 : "\($0):\(n.port)" }
        hud.netMsg = "Si macOS parle de connexions entrantes, cliquez sur Autoriser."
        lan?.stop(); lan = Lan(localOnly: Game.netTest != nil); lan?.advertise("Salon de " + n.name, port: n.port); begin(n)
    }
    func joinGame(_ g: FoundGame?) {
        guard net == nil, !hud.netBusy else { return }; remember()
        guard hud.netCode.count == 6 else { hud.netMsg = "Entrez le code à 6 caractères donné par l'hôte."; return }
        if g == nil && hud.netAddr.trimmingCharacters(in: .whitespaces).isEmpty { hud.netMsg = "Entrez l'adresse donnée par l'hôte, ou choisissez une partie trouvée."; return }
        hud.netBusy = true; hud.netMsg = "Connexion… L'hôte doit peut-être cliquer sur Autoriser."; hud.netHost = false; let code = hud.netCode, name = hud.netName, text = hud.netAddr
        let go: ([NetAddr]) -> Void = { [weak self] a in
            guard let self, self.hud.phase == .multi, self.net == nil else { return }
            guard let n = NetSession.join(name: name, code: code, targets: a, loopback: Game.netTest != nil) else { self.hud.netBusy = false; self.hud.netMsg = "Adresse introuvable."; return }
            self.begin(n)
        }
        if let g { Lan.resolve(g, go) } else { DispatchQueue.global(qos: .userInitiated).async { let a = NetAddr.resolve(text, defaultPort: NetSession.defaultPort); DispatchQueue.main.async { go(a) } } }
    }
    private func begin(_ n: NetSession) {
        n.live = { CACurrentMediaTime() }; net = n; field.clear(); raceRound = 0; hud.askLeave = false
        // Le réseau continue même fenêtre masquée ou réduite : sinon l'hôte couperait la partie des autres.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Partie en réseau")
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.netTick() }; RunLoop.main.add(t, forMode: .common); netTimer = t
        if n.isHost { hud.phase = .lobby }; netTick()
    }
    func dropNet() {
        net?.leave(); net = nil; netTimer?.invalidate(); netTimer = nil; lan?.stop(); lan = nil; router = nil; field.clear(); car.rivals = []; hud.tags.tags = []
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        hud.found = []; hud.rows = []; hud.askLeave = false; hud.netBusy = false; hud.internet = ""; hud.internetOn = false
    }
    func leaveNet() { let was = net != nil; dropNet(); toTitle(); if was { openMulti() } }
    func lobbyStart() {
        guard let n = net, n.isHost, hud.phase == .lobby else { return }
        if n.players.count < 2 { hud.netMsg = "Il faut au moins un ami dans le salon."; return }
        n.startRace(); netTick()
    }
    func allToLobby() { guard let n = net, n.isHost else { return }; n.backToLobby(); netTick() }
    func copyInvite() {
        let ip = hud.internetOn && !hud.internet.isEmpty && hud.internetGood ? hud.internet : (hud.addresses.first ?? "")
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString("Rallye du Col, multijoueur (touche J)\nAdresse : \(ip)\nCode : \(hud.roomCode)", forType: .string); hud.netMsg = "Invitation copiée."
    }
    /// Ouvre ou referme un port sur la box, uniquement quand le joueur le demande.
    func toggleInternet() {
        guard let n = net, n.isHost else { return }
        if router != nil { router = nil; hud.internetOn = false; hud.internet = ""; return }
        let r = RouterPort(port: n.port); router = r; hud.internetOn = true
        let show = { [weak self, weak r] in
            guard let self, let r, self.router === r else { return }
            switch r.status { case .asking: self.hud.internetGood = false; self.hud.internet = "La box répond…"; case .open(let a): self.hud.internetGood = true; self.hud.internet = a; case .failed(let s): self.hud.internetGood = false; self.hud.internet = s }
        }
        r.changed = show; show()
    }

    // MARK: Boucle réseau

    func netTick() {
        guard let n = net else { return }
        if online { n.mine = car.netState(stamp: n.time, round: raceRound, s: world.road[car.roadIndex].s, finish: netFinish, solid: ghost <= 0) }
        n.tick(CACurrentMediaTime())
        if let e = n.ended {
            let msg: String
            switch e {
            case .hostLeft: msg = "L'hôte a fermé la partie."
            case .lost: msg = "Connexion perdue avec l'hôte."
            case .full: msg = "Cette partie est complète (4 joueurs)."
            case .version: msg = "Vous n'avez pas la même version du jeu que l'hôte."
            case .noAnswer: msg = n.blocked ? "macOS bloque l'accès au réseau local. Autorisez Rallye du Col dans Réglages Système, Confidentialité et sécurité, Réseau local." : "Pas de réponse. Vérifiez l'adresse et le code, et que l'hôte accepte les connexions entrantes."
            }
            dropNet(); toTitle(); openMulti(); hud.netMsg = msg; return
        }
        if n.joined && hud.phase == .multi { hud.netBusy = false; hud.netMsg = ""; hud.roomCode = n.code; lan?.stop(); hud.phase = .lobby }
        if n.phase == .race && n.round != raceRound && n.me?.racing == true { startOnline() }
        if n.phase == .lobby && online { audio.hush(); toTitle(); field.clear(); car.rivals = []; hud.askLeave = false; hud.netMsg = ""; hud.phase = .lobby }
    }
    private func startOnline() {
        guard let n = net else { return }
        raceRound = n.round; netFinish = -1; ghost = 0; field.clear(); hud.askLeave = false; hud.netMsg = ""; let g = gridPlace(n.slot, world); start(at: g.s, side: g.side)
    }
    /// Temps de course commun : négatif avant le départ.
    var raceClock: Float { net.map { Float($0.time - $0.t0) } ?? 0 }

    // MARK: Affichage

    func publishNet() {
        guard let n = net else { return }
        var rows: [PlayerRow] = []
        if hud.phase == .lobby {
            rows = n.players.map { PlayerRow(slot: $0.slot, name: $0.name, detail: $0.slot == 0 ? "hôte" : "\(Int($0.ping.rounded())) ms", me: $0.slot == n.slot, online: $0.online) }
            let late = n.phase == .race && n.me?.racing != true; if hud.raceOn != late { hud.raceOn = late }
        } else if online {
            let r = ranking(n.racers.map { var p = $0; if p.slot == n.slot { p.car = n.mine }; return p }), lead = r.first
            for (i, p) in r.enumerated() {
                var d = ""
                if p.car.finish >= 0 { d = i == 0 ? formatTime(p.car.finish) : String(format: "+%.2f s", p.car.finish - lead!.car.finish).replacingOccurrences(of: ".", with: ",") }
                else if !p.online { d = "parti" } else if i > 0 && lead!.car.finish < 0 { d = "+\(max(0, Int(lead!.car.s - p.car.s))) m" } else if i > 0 { d = "en course" }
                rows.append(PlayerRow(slot: p.slot, place: i + 1, name: p.name, detail: d, me: p.slot == n.slot, online: p.online, finished: p.car.finish >= 0, progress: (clampf(p.car.s / world.road.last!.s, 0, 1) * 500).rounded() / 500))
            }
        }
        if rows != hud.rows { hud.rows = rows }
    }
    /// Noms au-dessus des voitures, cachés quand le relief les masque.
    func publishTags(_ cam: Camera, aspect: Float) {
        guard let n = net, online else { if !hud.tags.tags.isEmpty { hud.tags.tags = [] }; return }
        var out: [NameTag] = []; let th = tan(cam.fov / 2)
        for e in field.entries {
            let p = e.car.pos + F3(0, 1.45, 0), d = p - cam.pos, z = dot(d, cam.fwd), l = length(d); if z < 1 || l > 220 { continue }
            let x = 0.5 + 0.5 * dot(d, cam.right) / (z * th * aspect), y = 0.5 - 0.5 * dot(d, cam.up) / (z * th); if x < 0 || x > 1 || y < 0 || y > 1 { continue }
            if (1..<14).contains(where: { let q = cam.pos + d * (Float($0) / 14); return world.h(q.x, q.z) > q.y + 0.3 }) { continue }
            out.append(NameTag(slot: e.slot, name: n.players.first { $0.slot == e.slot }?.name ?? "", x: x, y: y, dist: l))
        }
        hud.tags.tags = out
    }

    // MARK: Essai de la vraie application : Rallye --net-test host|join [--players 2]

    static let netTest = Headless.arg("--net-test")
    func netTestTick(_ dt: Float) {
        guard let role = Game.netTest else { return }
        let who = role + " ", want = Int(Headless.arg("--players") ?? "2")!; tT += dt
        func ok(_ c: Bool, _ s: String) { print(c ? "OK    " : "ÉCHEC ", who + s); if !c { tFail += 1 } }
        func next() { tStage += 1; tT = 0 }
        if tT > 45 { print("ÉCHEC ", who + "bloqué à l'étape \(tStage), phase \(hud.phase), message « \(hud.netMsg) »"); exit(1) }
        let win = NSApp.windows.first { $0.isVisible }
        func fields(_ v: NSView) -> [NSTextField] { v.subviews.flatMap { fields($0) } + ((v as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) }
        switch tStage {
        case 0: if tT > 1 { press(38); next() }
        case 1: if tT > 0.5 { ok(hud.phase == .multi, "touche J : menu multijoueur"); hud.netName = role == "host" ? "Hôte" : "Ami"; if role == "host" { hostGame(); ok(hud.phase == .lobby, "salon ouvert, code \(hud.roomCode)"); tStage = 5 } else { next() } }
        case 2: // un vrai clic dans le champ, puis de vraies frappes
            if tT > 0.4, let w = win, let v = w.contentView {
                let f = fields(v).sorted { $0.convert(NSPoint.zero, to: nil).x < $1.convert(NSPoint.zero, to: nil).x }.last { $0.placeholderString?.contains("code") == true || $0.placeholderAttributedString?.string.contains("code") == true } ?? fields(v).last
                guard let f else { ok(false, "champ du code introuvable"); exit(1) }
                let c = f.convert(NSPoint(x: f.bounds.midX, y: f.bounds.midY), to: nil)
                for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { if let e = NSEvent.mouseEvent(with: t, location: c, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) } }; next()
            }
        case 3: if tT > 0.4, let w = win { for ch in "tes tes" { if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: String(ch), charactersIgnoringModifiers: String(ch), isARepeat: false, keyCode: 0) { NSApp.postEvent(e, atStart: false) } }; next() }
        case 4: if tT > 0.5 { ok(NetSession.cleanCode(hud.netCode) == "TESTES", "clic et frappe dans le champ : « \(hud.netCode) »"); hud.netCode = "TESTES"; hud.netAddr = "127.0.0.1:47990"; joinGame(nil); next() }
        case 5: if hud.phase == .lobby && net?.players.count == want { ok(true, "\(want) joueurs dans le salon : \(net!.players.map(\.name))"); next() }
        case 6: if role == "host" { if tT > 1.5 { press(36); next() } } else { next() }
        case 7: if hud.phase == .race { ok(abs(raceClock) < 0.1, String(format: "départ à %+.0f ms du top commun", raceClock * 1000)); next() }
        case 8: if tT > 12 { ok(field.entries.count == want - 1 && hud.rows.count == want, "voit \(field.entries.count) autre(s) voiture(s), \(hud.kmh) km/h, classement \(hud.rows.map { "\($0.place). \($0.name) \($0.detail)" })"); ok(!hud.showLab, "panneau fermé"); print("      ", who + "\(hud.fps) img/s, GPU " + String(format: "%.1f ms", renderer.gpuMs)); let g = gridPlace(net!.slot, world); car.place(at: world.finishS - 260 - Float(net!.slot) * 12, side: g.side); ghost = 3; rig.reset(); next() }
        case 9: if hud.phase == .finished && hud.rows.allSatisfy({ $0.finished }) { ok(true, "arrivée : \(hud.rows.map { "\($0.place). \($0.name) \($0.detail)" })"); next() }
        case 10: if role == "host" { if tT > 3 { press(36); next() } } else { next() }
        case 11: if hud.phase == .lobby { ok(true, "retour au salon"); next() }
        case 12: if role == "host" { if tT > 2 { press(53); next() } } else if hud.phase == .multi { ok(hud.netMsg.contains("L'hôte a fermé"), "message : \(hud.netMsg)"); next() }
        default: if tT > 0.5 { ok(net == nil && hud.phase == .multi, "session refermée"); exit(tFail == 0 ? 0 : 1) }
        }
    }
}

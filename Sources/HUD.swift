import SwiftUI

private let paper = Color(red: 0.95, green: 0.945, blue: 0.92), orange = Color(red: 0.93, green: 0.27, blue: 0.08), ink = Color(red: 0.035, green: 0.055, blue: 0.10), gold = Color(red: 0.96, green: 0.76, blue: 0.22)
private func face(_ s: CGFloat, _ w: Font.Weight = .heavy) -> Font { .custom(w == .medium ? "AvenirNextCondensed-DemiBold" : "AvenirNextCondensed-Heavy", size: s) }

/// Flèche de note : l'angle dessiné correspond à la sévérité du virage.
struct NoteArrow: Shape {
    var note: PaceNote
    func path(in r: CGRect) -> Path {
        var p = Path(); let m: CGFloat = note.left ? -1 : 1, cx = r.midX, w = r.width
        if note.grade == 9 {
            for k in 0..<3 { let y = r.minY + r.height * (0.30 + 0.22 * CGFloat(k)); p.move(to: CGPoint(x: r.minX + w * 0.1, y: y)); for i in 0..<4 { let x = r.minX + w * (0.1 + 0.2 * CGFloat(i)); p.addQuadCurve(to: CGPoint(x: x + w * 0.2, y: y), control: CGPoint(x: x + w * 0.1, y: y + (i % 2 == 0 ? -1 : 1) * r.height * 0.13)) } }
            return p
        }
        let deg: CGFloat = note.grade == 0 ? 172 : [0, 120, 104, 84, 62, 42, 26][note.grade], a = deg * .pi / 180
        let start = CGPoint(x: cx - m * w * 0.18, y: r.maxY - r.height * 0.06), rad = w * (note.grade == 0 ? 0.20 : 0.34), bend = CGPoint(x: start.x, y: r.midY + r.height * 0.02)
        p.move(to: start); p.addLine(to: bend)
        let c = CGPoint(x: bend.x + m * rad, y: bend.y); var last = bend
        for i in 1...24 { let t = a * CGFloat(i) / 24; last = CGPoint(x: c.x - m * rad * cos(t), y: c.y - rad * sin(t)); p.addLine(to: last) }
        let d = CGPoint(x: m * sin(a), y: -cos(a)), tail = w * 0.20; let tip = CGPoint(x: last.x + d.x * tail, y: last.y + d.y * tail); p.addLine(to: tip)
        for s in [CGFloat(-1), 1] { let b = 2.5 * s, q = CGPoint(x: d.x * cos(b) - d.y * sin(b), y: d.x * sin(b) + d.y * cos(b)); p.move(to: tip); p.addLine(to: CGPoint(x: tip.x + q.x * w * 0.20, y: tip.y + q.y * w * 0.20)) }
        return p
    }
}

/// Profil altimétrique de la spéciale : sert de barre de progression.
struct StageProfile: View {
    @ObservedObject var m: HUDModel
    var body: some View {
        GeometryReader { g in
            let hs = m.profile, hi = CGFloat(hs.max() ?? 1), n = max(hs.count - 1, 1)
            let pt: (Int) -> CGPoint = { i in CGPoint(x: g.size.width * CGFloat(i) / CGFloat(n), y: g.size.height * (1 - 0.9 * CGFloat(hs[i]) / hi)) }
            let area = Path { p in p.move(to: CGPoint(x: 0, y: g.size.height)); for i in hs.indices { p.addLine(to: pt(i)) }; p.addLine(to: CGPoint(x: g.size.width, y: g.size.height)); p.closeSubpath() }
            let x = g.size.width * CGFloat(m.progress), y = hs.isEmpty ? 0 : pt(min(n, Int(CGFloat(m.progress) * CGFloat(n)))).y
            ZStack(alignment: .topLeading) {
                area.fill(ink.opacity(0.55)); area.fill(orange).mask(alignment: .leading) { Rectangle().frame(width: x) }
                ForEach(0..<3, id: \.self) { i in Rectangle().fill(paper.opacity(0.5)).frame(width: 1.5, height: g.size.height).offset(x: g.size.width * CGFloat(i + 1) / 4) }
                ForEach(m.rows.filter { !$0.me && $0.online }) { r in let i = min(n, Int(CGFloat(r.progress) * CGFloat(n))); if !hs.isEmpty { Circle().fill(team[r.slot % 4]).frame(width: 9, height: 9).offset(x: g.size.width * CGFloat(r.progress) - 4.5, y: pt(i).y - 4.5) } }
                Circle().fill(paper).frame(width: 11, height: 11).offset(x: x - 5.5, y: y - 5.5)
            }
        }
    }
}

struct NetActions { var open: () -> Void = {}, close: () -> Void = {}, host: () -> Void = {}, join: (FoundGame?) -> Void = { _ in }, start: () -> Void = {}, leave: () -> Void = {}, lobby: () -> Void = {}, copy: () -> Void = {}, internet: () -> Void = {} }
private let team: [Color] = [orange, Color(red: 0.24, green: 0.52, blue: 0.96), Color(red: 0.16, green: 0.72, blue: 0.40), gold]

/// Noms au-dessus des voitures des autres joueurs.
struct TagsView: View {
    @ObservedObject var m: TagsModel
    var body: some View {
        GeometryReader { g in ForEach(m.tags) { t in
            HStack(spacing: 6) { Rectangle().fill(team[t.slot % 4]).frame(width: 5, height: 18); Text(t.name).font(face(18)); if t.dist > 25 { Text("\(Int(t.dist)) m").font(face(15, .medium)).monospacedDigit().opacity(0.8) } }
                .padding(.trailing, 7).background(ink.opacity(0.6)).fixedSize().scaleEffect(CGFloat(max(0.7, min(1, 26 / t.dist)))).position(x: g.size.width * CGFloat(t.x), y: g.size.height * CGFloat(t.y) - 12)
        } }.allowsHitTesting(false)
    }
}

struct HUDView: View {
    @ObservedObject var m: HUDModel
    var toggle: (Int) -> Void = { _ in }, look: (Int) -> Void = { _ in }, debug: (Int) -> Void = { _ in }, quality: (Int) -> Void = { _ in }, net = NetActions()
    var body: some View {
        ZStack {
            switch m.phase {
            case .loading: loading
            case .title: title
            case .multi: multi
            case .lobby: lobby
            case .countdown, .race: driving
            case .paused: driving.opacity(0.35); pause
            case .finished: if m.rows.isEmpty { finished } else { TagsView(m: m.tags); results }
            }
            if m.askLeave { leaveBox }
            if m.showLab && m.phase != .loading { HStack { lab; Spacer() }.padding(26) }
        }.foregroundColor(paper).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var loading: some View {
        ZStack { ink; VStack(alignment: .leading, spacing: 10) { Text("Rallye du Col").font(face(64)); Text(m.loading + "…").font(face(22, .medium)).foregroundColor(gold) } }.ignoresSafeArea()
    }
    private var title: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
            Text("Rallye du Col").font(face(104)).shadow(color: ink.opacity(0.6), radius: 14, y: 3)
            Text("Spéciale 1, du lac au sommet : 7,5 km, 350 m de dénivelé").font(face(24, .medium)).padding(.top, -10).shadow(color: ink, radius: 6)
            HStack(spacing: 18) {
                Text("Entrée pour partir").font(face(26)).padding(.horizontal, 22).padding(.vertical, 9).background(orange)
                Button { net.open() } label: { HStack(spacing: 10) { Text("J").font(face(20)).foregroundColor(gold); Text("Multijoueur").font(face(26)) }.padding(.horizontal, 20).padding(.vertical, 9).background(ink.opacity(0.78)) }.buttonStyle(.plain)
                if let b = m.best { Text("Record  " + formatTime(b)).font(face(24, .medium)).monospacedDigit().shadow(color: ink, radius: 6) }
            }.padding(.top, 22)
            keysRow.padding(.top, 26)
        }.padding(48).frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .bottom) { LinearGradient(colors: [.clear, ink.opacity(0.72)], startPoint: .top, endPoint: .bottom).frame(height: 440) }
    }
    private var keysRow: some View {
        HStack(spacing: 22) { ForEach([("Flèches ou ZQSD", "conduire"), ("Espace", "frein à main"), ("C", "caméra"), ("R", "remise en piste"), ("Tab", "effets graphiques"), ("F", "plein écran")], id: \.0) { k in HStack(spacing: 7) { Text(k.0).font(face(16)).foregroundColor(gold); Text(k.1).font(face(16, .medium)) } } }.shadow(color: ink, radius: 5)
    }
    private var driving: some View {
        ZStack {
            TagsView(m: m.tags)
            VStack {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(formatTime(m.time)).font(face(46)).monospacedDigit()
                        if let b = m.best, m.rows.isEmpty { Text("Record " + formatTime(b)).font(face(18, .medium)).monospacedDigit().opacity(0.85) }
                        if m.penalty > 0 { Text("dont \(Int(m.penalty)) s de pénalité").font(face(18, .medium)).foregroundColor(gold) }
                    }.shadow(color: ink.opacity(0.8), radius: 5, y: 1).opacity(m.showLab ? 0 : 1)
                    Spacer(); if !m.rows.isEmpty { standings }
                }
                Spacer()
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 5) { Text(verbatim: "\(m.altitude / 1000) \(String(format: "%03d", m.altitude % 1000)) m").font(face(20)).monospacedDigit().shadow(color: ink, radius: 4); StageProfile(m: m).frame(width: 330, height: 58) }
                    Spacer(); speed
                }
            }.padding(34)
            VStack(spacing: 12) {
                if let n = m.note { noteCard(n) }
                if !m.splitText.isEmpty { Text(m.splitText).font(face(26)).monospacedDigit().padding(.horizontal, 18).padding(.vertical, 5).background(m.splitGood ? Color(red: 0.09, green: 0.46, blue: 0.25) : Color(red: 0.72, green: 0.13, blue: 0.08)) }
                if !m.message.isEmpty { Text(m.message).font(face(26)).shadow(color: ink, radius: 6) }
                Spacer()
            }.padding(.top, 30)
            if m.phase == .countdown { Text("\(max(1, m.count))").font(face(230)).shadow(color: ink.opacity(0.7), radius: 24) }
        }
    }
    private func noteCard(_ n: PaceNote) -> some View {
        let tight = n.grade <= 2 || n.grade == 9
        return HStack(spacing: 16) {
            NoteArrow(note: n).stroke(tight ? ink : paper, style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round)).frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: -3) { Text(n.text).font(face(30)); Text(m.noteDist > 0 ? "\(m.noteDist) m" : "maintenant").font(face(20, .medium)).monospacedDigit().opacity(0.85) }.foregroundColor(tight ? ink : paper)
            if let x = m.next { Rectangle().fill((tight ? ink : paper).opacity(0.3)).frame(width: 1.5, height: 46); NoteArrow(note: x).stroke((tight ? ink : paper).opacity(0.7), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round)).frame(width: 38, height: 38) }
        }.padding(.horizontal, 18).padding(.vertical, 9).background(tight ? gold : ink.opacity(0.72)).clipShape(RoundedRectangle(cornerRadius: 5))
    }
    private var speed: some View {
        VStack(alignment: .trailing, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) { Text("\(m.kmh)").font(face(92)).monospacedDigit(); VStack(alignment: .leading, spacing: -6) { Text(m.gear < 0 ? "R" : "\(m.gear)").font(face(42)).foregroundColor(gold); Text("km/h").font(face(18, .medium)) } }
            HStack(spacing: 3) { ForEach(0..<24, id: \.self) { i in let on = m.rpm / 7900 * 24 > Float(i); Rectangle().fill(on ? (i > 20 ? orange : i > 16 ? gold : paper) : ink.opacity(0.5)).frame(width: 8, height: 10 + CGFloat(i) * 0.55) } }.frame(height: 24, alignment: .bottom)
        }.shadow(color: ink.opacity(0.75), radius: 6, y: 1)
    }
    private var pause: some View {
        VStack(alignment: .leading, spacing: 12) { Text("Pause").font(face(80)); Text("Entrée pour reprendre\nRetour arrière pour recommencer\nÉchap pour revenir au menu").font(face(24, .medium)); keysRow.padding(.top, 14) }.padding(40).background(ink.opacity(0.82))
    }
    private var finished: some View {
        HStack { VStack(alignment: .leading, spacing: 6) {
            Text(m.newRecord ? "Nouveau record" : "Arrivée").font(face(34)).foregroundColor(gold); Text(formatTime(m.time)).font(face(110)).monospacedDigit().padding(.vertical, -14)
            if m.penalty > 0 { Text("dont \(Int(m.penalty)) s de pénalité").font(face(22, .medium)) }
            ForEach(Array(m.splits.enumerated()), id: \.offset) { i, t in HStack { Text(i < 3 ? "Secteur \(i + 1)" : "Arrivée").font(face(22, .medium)).frame(width: 130, alignment: .leading); Text(formatTime(i == 0 ? t : t - m.splits[i - 1])).font(face(22)).monospacedDigit() } }
            Text("Entrée pour rejouer").font(face(24)).padding(.horizontal, 20).padding(.vertical, 8).background(orange).padding(.top, 16); Text("Échap pour le menu").font(face(18, .medium))
        }.padding(40).background(ink.opacity(0.80)); Spacer() }.padding(40)
    }

    // MARK: Partie en réseau

    private func button(_ t: String, _ c: Color = orange, _ s: CGFloat = 24, _ f: @escaping () -> Void) -> some View { Button(action: f) { Text(t).font(face(s)).lineLimit(1).fixedSize().padding(.horizontal, 18).padding(.vertical, 7).background(c).contentShape(Rectangle()) }.buttonStyle(.plain) }
    private func field(_ label: String, _ hint: String, _ v: Binding<String>, _ w: CGFloat, _ done: @escaping () -> Void = {}) -> some View {
        VStack(alignment: .leading, spacing: 3) { Text(label).font(face(18, .medium)).opacity(0.85); TextField(hint, text: v).textFieldStyle(.plain).font(face(24)).foregroundColor(paper).padding(.horizontal, 11).padding(.vertical, 6).frame(width: w).background(paper.opacity(0.14)).onSubmit(done) }
    }
    private var multi: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) { Text("Multijoueur").font(face(54)); Spacer(); Text("4 joueurs au plus, sans serveur extérieur").font(face(20, .medium)).opacity(0.85) }
            field("Votre nom", "Pilote", $m.netName, 280)
            HStack(alignment: .top, spacing: 34) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Créer").font(face(32)).foregroundColor(gold); Text("Ce Mac héberge la course. Vos amis s'y connectent directement.").font(face(19, .medium)).fixedSize(horizontal: false, vertical: true); button("Créer une partie") { net.host() }
                }.frame(width: 250, alignment: .leading)
                Rectangle().fill(paper.opacity(0.25)).frame(width: 1.5, height: 225)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Rejoindre").font(face(32)).foregroundColor(gold)
                    HStack(alignment: .bottom, spacing: 14) { field("Code", "code de l'hôte", $m.netCode, 150) { if !m.netAddr.isEmpty { net.join(nil) } }; field("Adresse", "192.168.1.20", $m.netAddr, 205) { net.join(nil) }; button("Rejoindre") { net.join(nil) } }
                    Text(m.found.isEmpty ? "Aucune partie trouvée sur ce réseau pour l'instant." : "Parties trouvées sur ce réseau : entrez le code, puis choisissez.").font(face(18, .medium)).opacity(0.85).padding(.top, 4)
                    ForEach(m.found.prefix(3)) { g in button(g.name, paper.opacity(0.16), 21) { net.join(g) } }
                }.frame(width: 525, alignment: .leading)
            }
            Text(m.netMsg.isEmpty ? " " : m.netMsg).font(face(21)).foregroundColor(gold).fixedSize(horizontal: false, vertical: true)
            button("Échap  Menu", paper.opacity(0.16), 19) { net.close() }
        }.padding(30).frame(width: 910).background(ink.opacity(0.88))
    }
    private var lobby: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) { Text("Salon").font(face(54)); Spacer(); Text("Code").font(face(22, .medium)); Text(m.roomCode).font(face(52)).tracking(5).foregroundColor(gold).textSelection(.enabled) }
            VStack(spacing: 6) { ForEach(0..<NetSession.maxPlayers, id: \.self) { i in
                let r = m.rows.first { $0.slot == i }
                HStack(spacing: 14) { Rectangle().fill(team[i].opacity(r == nil ? 0.25 : 1)).frame(width: 9, height: 38); Text(r?.name ?? "Place libre").font(face(26, r == nil ? .medium : .heavy)).opacity(r == nil ? 0.45 : 1); if r?.me == true { Text("vous").font(face(18, .medium)).opacity(0.7) }; Spacer(); Text(r?.detail ?? "").font(face(20, .medium)).monospacedDigit().opacity(0.8) }.padding(.trailing, 14).background(paper.opacity(0.08))
            } }
            if m.netHost {
                HStack(alignment: .firstTextBaseline, spacing: 10) { Text("Même réseau :").font(face(20, .medium)); Text(m.addresses.isEmpty ? "pas de réseau" : m.addresses.prefix(2).joined(separator: "  ou  ")).font(face(22)).textSelection(.enabled) }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 14) { button(m.internetOn ? "Fermer l'accès Internet" : "Ouvrir à Internet", paper.opacity(0.16), 19) { net.internet() }; Text(m.internet).font(face(m.internetGood ? 22 : 18, m.internetGood ? .heavy : .medium)).foregroundColor(m.internetGood ? paper : gold).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    if !m.internetOn { Text("Pour un ami ailleurs : votre box laissera passer le jeu vers ce Mac jusqu'à la fin de la partie.").font(face(17, .medium)).opacity(0.75) }
                }
                HStack(spacing: 14) { button("Entrée  Partir") { net.start() }; button("Copier l'invitation", paper.opacity(0.16), 21) { net.copy() }; Spacer(); button("Échap  Quitter", paper.opacity(0.16), 19) { net.leave() } }.padding(.top, 6)
            } else {
                Text(m.raceOn ? "Une course est en cours. Vous partirez à la prochaine." : "L'hôte va lancer la course.").font(face(22, .medium)); HStack { Spacer(); button("Échap  Quitter", paper.opacity(0.16), 19) { net.leave() } }
            }
            if !m.netMsg.isEmpty { Text(m.netMsg).font(face(20)).foregroundColor(gold) }
        }.padding(32).frame(width: 760).background(ink.opacity(0.88))
    }
    private func line(_ r: PlayerRow, _ s: CGFloat) -> some View {
        HStack(spacing: 10) { Text("\(r.place)").font(face(s)).monospacedDigit().frame(width: s, alignment: .trailing); Rectangle().fill(team[r.slot % 4]).frame(width: 6, height: s * 1.05); Text(r.name).font(face(s, r.me ? .heavy : .medium)).lineLimit(1); Spacer(minLength: 14); Text(r.detail).font(face(s * 0.86, .medium)).monospacedDigit() }.opacity(r.online ? 1 : 0.5).padding(.horizontal, 10).padding(.vertical, 3).background(r.me ? paper.opacity(0.18) : .clear)
    }
    private var standings: some View { VStack(spacing: 1) { ForEach(m.rows) { line($0, 21) } }.padding(.vertical, 6).frame(width: 292).background(ink.opacity(0.66)) }
    private var results: some View {
        let done = m.rows.allSatisfy { $0.finished || !$0.online }, mine = m.rows.first { $0.me }?.place ?? 1
        return HStack { VStack(alignment: .leading, spacing: 10) {
            Text(mine == 1 ? "Première place" : "\(mine)e place").font(face(58)).foregroundColor(gold); Text(formatTime(m.time) + (m.penalty > 0 ? "  dont \(Int(m.penalty)) s de pénalité" : "")).font(face(24, .medium)).monospacedDigit()
            VStack(spacing: 3) { ForEach(m.rows) { line($0, 27) } }.padding(.vertical, 8)
            if !done { Text("Les autres terminent la spéciale.").font(face(20, .medium)) }
            if m.netHost { button("Entrée  Retour au salon") { net.lobby() } } else { Text("L'hôte ramènera tout le monde au salon.").font(face(20, .medium)) }
            Text("Échap pour quitter la partie").font(face(17, .medium)).opacity(0.8)
        }.padding(36).frame(width: 520, alignment: .leading).background(ink.opacity(0.82)); Spacer() }.padding(40)
    }
    private var leaveBox: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Quitter la partie ?").font(face(46)); Text(m.netHost ? "Vous hébergez la course : elle s'arrêtera pour tout le monde." : "La course continue pendant ce temps.").font(face(22, .medium))
            HStack(spacing: 12) { button("Entrée  Continuer") { m.askLeave = false }; if m.netHost { button("Retour arrière  Tous au salon", paper.opacity(0.16), 21) { net.lobby() } }; button("Échap  Quitter", paper.opacity(0.16), 21) { net.leave() } }
        }.padding(36).background(ink.opacity(0.93))
    }

    // MARK: Panneau des effets

    private static let keyNames = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "°", "+"]
    private var lab: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Effets graphiques").font(face(28)); Text("Cliquez ou tapez la touche pour comparer.").font(face(16, .medium)).opacity(0.8).padding(.bottom, 6)
            ForEach(Effect.allCases, id: \.rawValue) { e in
                let on = m.effects >> UInt32(e.rawValue) & 1 == 1
                Button { toggle(e.rawValue) } label: { HStack(spacing: 10) { Text(HUDView.keyNames[e.rawValue]).font(face(16)).frame(width: 22, height: 22).background(on ? orange : paper.opacity(0.16)); Text(e.name).font(face(19, .medium)).opacity(on ? 1 : 0.5); Spacer() }.contentShape(Rectangle()) }.buttonStyle(.plain)
            }
            Divider().overlay(paper.opacity(0.3)).padding(.vertical, 7)
            row("Étalonnage", "G", HUDModel.looks[m.look]) { look((m.look + 1) % HUDModel.looks.count) }
            row("Vue", "V", HUDModel.debugs[m.debug]) { debug((m.debug + 1) % HUDModel.debugs.count) }
            row("Résolution", "A", HUDModel.qualities[m.quality].0) { quality((m.quality + 1) % 3) }
            Text(verbatim: String(format: "%d images/s, GPU %.1f ms", m.fps, m.gpu).replacingOccurrences(of: ".", with: ",")).font(face(16, .medium)).monospacedDigit().opacity(0.8).padding(.top, 6)
        }.padding(20).frame(width: 312).background(ink.opacity(0.86))
    }
    private func row(_ a: String, _ k: String, _ b: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { HStack(spacing: 10) { Text(k).font(face(16)).frame(width: 22, height: 22).background(paper.opacity(0.16)); Text(a).font(face(18, .medium)); Spacer(); Text(b).font(face(18)).foregroundColor(gold) }.contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}

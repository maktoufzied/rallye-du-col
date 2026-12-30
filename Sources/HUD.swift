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
                Circle().fill(paper).frame(width: 11, height: 11).offset(x: x - 5.5, y: y - 5.5)
            }
        }
    }
}

struct HUDView: View {
    @ObservedObject var m: HUDModel
    var toggle: (Int) -> Void = { _ in }, look: (Int) -> Void = { _ in }, debug: (Int) -> Void = { _ in }, quality: (Int) -> Void = { _ in }
    var body: some View {
        ZStack {
            switch m.phase {
            case .loading: loading
            case .title: title
            case .countdown, .race: driving
            case .paused: driving.opacity(0.35); pause
            case .finished: finished
            }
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
            VStack {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(formatTime(m.time)).font(face(46)).monospacedDigit()
                        if let b = m.best { Text("Record " + formatTime(b)).font(face(18, .medium)).monospacedDigit().opacity(0.85) }
                        if m.penalty > 0 { Text("dont \(Int(m.penalty)) s de pénalité").font(face(18, .medium)).foregroundColor(gold) }
                    }.shadow(color: ink.opacity(0.8), radius: 5, y: 1).opacity(m.showLab ? 0 : 1)
                    Spacer()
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

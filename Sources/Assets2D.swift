import AppKit
import CoreText
import Metal
import simd

/// Images vectorielles dessinées au démarrage : livrée, panneaux, rameau de conifère.
enum Assets2D {
    static func canvas(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { b in
            let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setAllowsAntialiasing(true)
            draw(c)
        }
        return px
    }
    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

    static func text(_ c: CGContext, _ s: String, _ at: CGPoint, _ size: CGFloat, _ col: CGColor, font: String = "AvenirNextCondensed-HeavyItalic",
                     sx: CGFloat = 1, sy: CGFloat = 1, center: Bool = true) {
        let f = CTFontCreateWithName(font as CFString, size, nil)
        let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: NSColor(cgColor: col)!])
        let l = CTLineCreateWithAttributedString(a)
        let b = CTLineGetBoundsWithOptions(l, .useGlyphPathBounds)
        c.saveGState()
        c.translateBy(x: at.x, y: at.y); c.scaleBy(x: sx, y: sy)
        c.textMatrix = .identity
        c.textPosition = center ? CGPoint(x: -b.midX, y: -b.midY) : .zero
        CTLineDraw(l, c)
        c.restoreGState()
    }

    static let white = rgb(0.93, 0.93, 0.915), red = rgb(0.90, 0.21, 0.055), navy = rgb(0.045, 0.075, 0.17), black = rgb(0.07, 0.07, 0.075)
    static let W = 2048, H = 1024

    /// Renvoie (couleur, masque) pour les cinq vues : droite, gauche, dessus, avant, arrière.
    /// Masque : R vitre, V rugosité, B métal.
    static func livery() -> [(color: [UInt8], mask: [UInt8])] {
        let w = CGFloat(W), h = CGFloat(H)
        func poly(_ c: CGContext, _ p: [CGPoint], _ col: CGColor) { c.setFillColor(col); c.addLines(between: p); c.closePath(); c.fillPath() }
        func line(_ c: CGContext, _ p: [CGPoint], _ lw: CGFloat, _ col: CGColor) {
            c.setStrokeColor(col); c.setLineWidth(lw); c.setLineJoin(.round); c.addLines(between: p); c.strokePath()
        }
        let maskPaint = rgb(0, 0.24, 0.0), maskGlass = rgb(1, 0.05, 0), maskTrim = rgb(0, 0.55, 0)
        // --- Profil ---
        func sx(_ x: CGFloat) -> CGFloat { (x + 2.16) / 4.38 * w }
        func sy(_ y: CGFloat) -> CGFloat { (y - 0.10) / 1.46 * h }
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: sx(x), y: sy(y)) }
        let win1 = [P(0.90, 1.000), P(0.375, 1.285), P(-0.02, 1.335), P(-0.10, 1.335), P(-0.10, 1.010)]
        let win2 = [P(-0.16, 1.010), P(-0.16, 1.335), P(-0.75, 1.335), P(-1.06, 1.295), P(-1.38, 1.055), P(-1.30, 1.030)]
        func side(_ c: CGContext, flip: Bool) {
            c.setFillColor(white); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            poly(c, [P(-2.2, 0.0), P(2.3, 0.0), P(2.3, 0.33), P(0.9, 0.36), P(0.25, 0.50), P(-0.9, 0.52), P(-1.5, 0.74), P(-2.2, 0.80)], navy)
            poly(c, [P(-2.2, 0.80), P(-1.5, 0.74), P(-0.9, 0.52), P(0.25, 0.50), P(0.9, 0.36), P(2.3, 0.33), P(2.3, 0.44), P(1.1, 0.50), P(0.45, 0.66), P(-0.7, 0.72), P(-1.35, 1.02), P(-2.2, 1.10)], red)
            poly(c, [P(-1.35, 1.02), P(-0.95, 0.84), P(-1.45, 1.40), P(-1.95, 1.40), P(-1.95, 1.05)], red)
            poly(c, [P(-0.86, 0.80), P(-0.78, 0.763), P(-1.36, 1.42), P(-1.43, 1.42)], navy)
            // Lignes de caisse
            let g = rgb(0.10, 0.10, 0.11, 0.75)
            line(c, [P(0.86, 0.99), P(0.80, 0.52), P(0.70, 0.33), P(-0.42, 0.33), P(-0.66, 0.60), P(-0.74, 0.86), P(-0.62, 1.01)], 4, g)
            line(c, [P(-1.55, 0.99), P(-1.83, 0.72), P(-1.93, 0.55)], 4, g)
            line(c, [P(1.60, 0.80), P(1.80, 0.60), P(1.86, 0.42)], 4, g)
            c.setFillColor(black); c.fill(CGRect(x: sx(-0.52), y: sy(0.835), width: sx(-0.33) - sx(-0.52), height: 20))
            poly(c, win1.map { CGPoint(x: $0.x, y: $0.y) }, black); line(c, win1 + [win1[0]], 26, black)
            poly(c, win2, black); line(c, win2 + [win2[0]], 26, black)
            func t(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ col: CGColor, _ f: String = "AvenirNextCondensed-HeavyItalic") {
                // L'échelle corrige l'anisotropie de la projection (4,38 m x 1,46 m).
                text(c, s, P(x, y), size, col, font: f, sx: (flip ? -1 : 1) * 0.667, sy: 1)
            }
            c.setFillColor(rgb(0.97, 0.97, 0.96)); c.fill(CGRect(x: sx(-0.20), y: sy(0.60), width: sx(0.40) - sx(-0.20), height: sy(0.95) - sy(0.60)))
            line(c, [P(-0.20, 0.60), P(0.40, 0.60), P(0.40, 0.95), P(-0.20, 0.95), P(-0.20, 0.60)], 5, black)
            t("27", 0.10, 0.795, 215, black); t("RALLYE DU COL", 0.10, 0.632, 34, red)
            t("ALTITUDE", 0.02, 0.425, 92, white); t("GRANIT", 1.27, 0.905, 40, navy)
        }
        func sideMask(_ c: CGContext) {
            c.setFillColor(maskPaint); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            for q in [win1, win2] { line(c, q + [q[0]], 26, maskTrim); poly(c, q, maskGlass) }
        }
        // --- Dessus (z vers le bas de l'image) ---
        func T(_ x: CGFloat, _ z: CGFloat) -> CGPoint { CGPoint(x: sx(x), y: h * (1 - (z + 1.02) / 2.04)) }
        let ws = [T(1.02, -0.66), T(1.05, 0), T(1.02, 0.66), T(0.44, 0.53), T(0.42, 0), T(0.44, -0.53)]
        let rw = [T(-1.40, -0.50), T(-1.40, 0.50), T(-1.72, 0.60), T(-1.72, -0.60)]
        func top(_ c: CGContext) {
            c.setFillColor(white); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            for s in [CGFloat(-1), 1] {
                poly(c, [T(2.3, 0.10 * s), T(2.3, 0.34 * s), T(0.9, 0.62 * s), T(-2.2, 0.58 * s), T(-2.2, 0.20 * s), T(0.4, 0.20 * s)], red)
                poly(c, [T(2.3, 0.36 * s), T(2.3, 0.41 * s), T(0.9, 0.69 * s), T(0.9, 0.64 * s)], navy)
                poly(c, [T(1.62, 0.17 * s), T(1.62, 0.34 * s), T(1.44, 0.36 * s), T(1.44, 0.17 * s)], black)      // ouïes de capot
                line(c, [T(1.10, 0.76 * s), T(1.92, 0.70 * s)], 4, rgb(0.1, 0.1, 0.11, 0.7))
            }
            line(c, [T(1.95, -0.70), T(1.97, 0), T(1.95, 0.70)], 4, rgb(0.1, 0.1, 0.11, 0.7))
            for q in [ws, rw] { poly(c, q, black); line(c, q + [q[0]], 24, black) }
            poly(c, [T(-0.92, -0.36), T(-0.92, 0.36), T(-0.12, 0.36), T(-0.12, -0.36)], white)
            c.saveGState(); c.translateBy(x: T(-0.50, 0).x, y: T(-0.50, 0).y); c.rotate(by: -.pi / 2); text(c, "27", .zero, 230, navy, sx: 1, sy: 0.93); c.restoreGState()
            c.saveGState(); c.translateBy(x: T(0.965, 0).x, y: T(0.965, 0).y); c.rotate(by: -.pi / 2); c.setFillColor(red); c.fill(CGRect(x: -300, y: -24, width: 600, height: 48)); text(c, "RALLYE DU COL", .zero, 46, white, font: "AvenirNext-Heavy", sx: 1, sy: 0.9); c.restoreGState()
        }
        func topMask(_ c: CGContext) {
            c.setFillColor(maskPaint); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            for q in [ws, rw] { line(c, q + [q[0]], 24, maskTrim); poly(c, q, maskGlass) }
            for s in [CGFloat(-1), 1] { poly(c, [T(1.62, 0.17 * s), T(1.62, 0.34 * s), T(1.44, 0.36 * s), T(1.44, 0.17 * s)], maskTrim) }
        }
        // --- Avant et arrière ---
        func FP(_ z: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (z + 1.02) / 2.04 * w, y: sy(y)) }
        func front(_ c: CGContext) {
            c.setFillColor(white); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            poly(c, [FP(-1.1, 0), FP(1.1, 0), FP(1.1, 0.36), FP(0.62, 0.30), FP(-0.62, 0.30), FP(-1.1, 0.36)], navy)
            for s in [CGFloat(-1), 1] { poly(c, [FP(0.10 * s, 0.52), FP(0.34 * s, 0.74), FP(0.10 * s, 0.74)], red); poly(c, [FP(1.1 * s, 0.36), FP(0.62 * s, 0.30), FP(0.62 * s, 0.36), FP(1.1 * s, 0.45)], red) }
            poly(c, [FP(-0.37, 0.60), FP(0.37, 0.60), FP(0.33, 0.70), FP(-0.33, 0.70)], black)
            text(c, "GRANIT", FP(0, 0.545), 60, navy, sx: -1.4, sy: 1)
        }
        func rear(_ c: CGContext) {
            c.setFillColor(red); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            poly(c, [FP(-1.1, 0), FP(1.1, 0), FP(1.1, 0.44), FP(-1.1, 0.44)], navy)
            poly(c, [FP(-0.48, 0.74), FP(0.48, 0.74), FP(0.48, 0.93), FP(-0.48, 0.93)], white)
            text(c, "ALTITUDE", FP(0, 0.835), 130, navy, sx: 1.4, sy: 1)
            text(c, "RALLYE DU COL", FP(0, 0.62), 80, white, sx: 1.4, sy: 1)
            line(c, [FP(-0.80, 0.97), FP(-0.74, 0.56), FP(0.74, 0.56), FP(0.80, 0.97)], 5, rgb(0.1, 0.1, 0.11, 0.8))
        }
        func plain(_ c: CGContext) { c.setFillColor(maskPaint); c.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
        return [(canvas(W, H) { side($0, flip: false) }, canvas(W, H, sideMask)), (canvas(W, H) { side($0, flip: true) }, canvas(W, H, sideMask)),
                (canvas(W, H, top), canvas(W, H, topMask)), (canvas(W, H, front), canvas(W, H, plain)), (canvas(W, H, rear), canvas(W, H, plain))]
    }

    /// Atlas 1024x1024 : ligne 0 DÉPART, ligne 1 ARRIVÉE, ligne 2 chevrons.
    static func signs() -> [UInt8] {
        canvas(1024, 1024) { c in
            c.setFillColor(white); c.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
            func band(_ row: Int, _ s: String, _ bg: CGColor, _ fg: CGColor) {
                let y = CGFloat(1024 - 256 * (row + 1))
                c.setFillColor(bg); c.fill(CGRect(x: 0, y: y, width: 1024, height: 256))
                text(c, s, CGPoint(x: 512, y: y + 128), 205, fg, font: "AvenirNext-HeavyItalic", sx: 0.80, sy: 1)
            }
            band(0, "DÉPART", red, white)
            band(1, "ARRIVÉE", navy, white)
            c.setFillColor(rgb(0.95, 0.74, 0.05)); c.fill(CGRect(x: 0, y: 256, width: 256, height: 256))
            c.setFillColor(black)
            for k in 0..<2 {
                let x = CGFloat(30 + k * 100)
                c.addLines(between: [CGPoint(x: x, y: 276), CGPoint(x: x + 50, y: 276), CGPoint(x: x + 108, y: 384), CGPoint(x: x + 50, y: 492), CGPoint(x: x, y: 492), CGPoint(x: x + 58, y: 384)])
                c.closePath(); c.fillPath()
            }
        }
    }

    /// Rameau : R luminance, V et B légère perturbation de normale, A découpe.
    static func branch(_ n: Int) -> [UInt8] {
        let s = CGFloat(n)
        var rng = RNG(12)
        func r(_ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat(rng.range(Float(a), Float(b))) }
        var px = canvas(n, n) { c in
            c.setLineCap(.round)
            func twig(_ a: CGPoint, _ ang: CGFloat, _ len: CGFloat, _ dens: Int, _ depth: CGFloat) {
                let d = CGPoint(x: cos(ang), y: sin(ang))
                c.setLineWidth(s * 0.0045); c.setStrokeColor(red: 0.28, green: 0.5, blue: 0.5, alpha: 1)
                c.move(to: a); c.addLine(to: CGPoint(x: a.x + d.x * len, y: a.y + d.y * len)); c.strokePath()
                for k in 0..<dens {
                    let t = CGFloat(k) / CGFloat(dens), side: CGFloat = k % 2 == 0 ? 1 : -1
                    let o = CGPoint(x: a.x + d.x * len * t, y: a.y + d.y * len * t)
                    let na = ang + side * r(0.40, 0.95), nl = s * r(0.017, 0.031) * (1 - 0.35 * t)
                    let lumi = 0.20 + 0.50 * t + r(-0.14, 0.20)
                    c.setLineWidth(s * r(0.0020, 0.0034))
                    c.setStrokeColor(red: max(0.04, lumi * depth), green: 0.5 + side * 0.22 * sin(ang), blue: 0.5 + side * 0.25, alpha: 1)
                    c.move(to: o); c.addLine(to: CGPoint(x: o.x + cos(na) * nl, y: o.y + sin(na) * nl)); c.strokePath()
                }
            }
            // v = 1 à la base du rameau, donc bas de l'image. Rameaux secondaires espacés : le ciel passe entre eux.
            for k in 0..<12 {
                let t = CGFloat(k) / 12, y = s * (0.05 + 0.80 * t)
                for side in [CGFloat(-1), 1] {
                    let env = s * 0.44 * pow(sin(.pi * min(1, 0.26 + t * 0.78)), 0.8) * r(0.62, 1.08)
                    let a = CGFloat.pi / 2 - side * (r(0.80, 1.05) - 0.35 * t), o = CGPoint(x: s * 0.5, y: y + r(-0.018, 0.018) * s)
                    twig(o, a, env, 58, r(0.7, 1.05))
                    for q in 1..<4 { let f = CGFloat(q) / 4 * r(0.85, 1.1); twig(CGPoint(x: o.x + cos(a) * env * f, y: o.y + sin(a) * env * f), a + (q % 2 == 0 ? 0.62 : -0.62), env * 0.34 * (1.15 - f), 22, r(0.75, 1.15)) }
                }
            }
            twig(CGPoint(x: s * 0.5, y: 0), .pi / 2, s * 0.95, 150, 1)
        }
        for i in stride(from: 0, to: px.count, by: 4) {
            let a = Int(px[i + 3])
            if a == 0 { px[i] = 128; px[i + 1] = 128; px[i + 2] = 128 } else { for k in 0..<3 { px[i + k] = UInt8(min(255, Int(px[i + k]) * 255 / a)) } }
        }
        return px
    }
}

import AppKit
import MetalKit
import SwiftUI

/// Laisse passer les clics vers le jeu, sauf quand le panneau d'effets est ouvert.
final class Overlay: NSHostingView<HUDView> {
    weak var model: HUDModel?
    override func hitTest(_ p: NSPoint) -> NSView? { model.map { $0.showLab || $0.askLeave || [.title, .multi, .lobby].contains($0.phase) || ($0.phase == .finished && !$0.rows.isEmpty) } == true ? super.hitTest(p) : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, MTKViewDelegate, NSWindowDelegate {
    private var window: NSWindow!, view: MTKView!, game: Game?, last = CACurrentMediaTime(), overlay: Overlay!
    private let hud = HUDModel()

    func applicationDidFinishLaunching(_ n: Notification) {
        guard let dev = MTLCreateSystemDefaultDevice(), dev.supportsFamily(.apple7) else { return fail("Ce jeu demande un Mac avec une puce Apple (M1 ou plus récente).") }
        buildMenu()
        let scr = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900), w = Game.netTest != nil ? 960 : min(1600, scr.width * 0.92), h = min(w * 0.60, scr.height * 0.92)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Rallye du Col"; window.center(); if Game.netTest == "join" { window.setFrameOrigin(NSPoint(x: scr.minX, y: scr.minY)) }; window.collectionBehavior = [.fullScreenPrimary]; window.minSize = NSSize(width: 960, height: 600); window.delegate = self; window.isReleasedWhenClosed = false; window.backgroundColor = .black; window.appearance = NSAppearance(named: .darkAqua)
        view = MTKView(frame: NSRect(x: 0, y: 0, width: w, height: h), device: dev); view.colorPixelFormat = Renderer.outFormat; view.colorspace = CGColorSpace(name: CGColorSpace.sRGB); view.framebufferOnly = true; view.preferredFramesPerSecond = min(120, NSScreen.main?.maximumFramesPerSecond ?? 60); view.isPaused = true; view.delegate = self; view.autoresizingMask = [.width, .height]
        overlay = Overlay(rootView: HUDView(m: hud, toggle: { [weak self] in self?.game?.toggle($0) }, look: { [weak self] in self?.game?.look($0) }, debug: { [weak self] in self?.game?.debug($0) }, quality: { [weak self] in self?.game?.quality($0) }, net: NetActions(open: { [weak self] in self?.game?.openMulti() }, close: { [weak self] in self?.game?.closeMulti() }, host: { [weak self] in self?.game?.hostGame() }, join: { [weak self] in self?.game?.joinGame($0) }, start: { [weak self] in self?.game?.lobbyStart() }, leave: { [weak self] in self?.game?.leaveNet() }, lobby: { [weak self] in self?.game?.allToLobby() }, copy: { [weak self] in self?.game?.copyInvite() }, internet: { [weak self] in self?.game?.toggleInternet() })))
        overlay.model = hud; overlay.sizingOptions = []; overlay.frame = view.bounds; overlay.autoresizingMask = [.width, .height]; view.addSubview(overlay)
        window.contentView = view; window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in self?.game?.key(e) == true ? nil : e }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let say: (String) -> Void = { s in DispatchQueue.main.async { self.hud.loading = s } }
            let world = World(progress: say)
            do {
                let r = try Renderer(device: dev, world: world, progress: say)
                DispatchQueue.main.async { self.game = Game(world: world, renderer: r, hud: self.hud, audio: Audio()); self.last = CACurrentMediaTime(); self.view.isPaused = false }
            } catch { DispatchQueue.main.async { self.fail("Le moteur graphique n'a pas pu démarrer.\n\(error.localizedDescription)") } }
        }
    }
    private func fail(_ s: String) { let a = NSAlert(); a.messageText = "Rallye du Col"; a.informativeText = s; a.runModal(); NSApp.terminate(nil) }
    private func buildMenu() {
        let main = NSMenu(), a = NSMenuItem(), m = NSMenu(); m.addItem(withTitle: "Plein écran", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f"); m.addItem(.separator()); m.addItem(withTitle: "Quitter Rallye du Col", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); a.submenu = m; main.addItem(a)
        let b = NSMenuItem(), ed = NSMenu(title: "Édition"); ed.addItem(withTitle: "Couper", action: #selector(NSText.cut(_:)), keyEquivalent: "x"); ed.addItem(withTitle: "Copier", action: #selector(NSText.copy(_:)), keyEquivalent: "c"); ed.addItem(withTitle: "Coller", action: #selector(NSText.paste(_:)), keyEquivalent: "v"); ed.addItem(withTitle: "Tout sélectionner", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"); b.submenu = ed; main.addItem(b); NSApp.mainMenu = main
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) { game?.dropNet() }
    func applicationDidResignActive(_ n: Notification) { game?.releaseKeys() }
    func mtkView(_ v: MTKView, drawableSizeWillChange s: CGSize) {}
    func draw(in v: MTKView) {
        let now = CACurrentMediaTime(), dt = Float(now - last); last = now
        guard let game, let d = v.currentDrawable, d.texture.width > 64, d.texture.height > 64 else { return }
        game.frame(dt, width: d.texture.width, height: d.texture.height, target: d.texture, drawable: d)
    }
}

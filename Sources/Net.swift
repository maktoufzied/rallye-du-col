import CryptoKit
import Darwin
import dnssd
import Foundation
import simd

/// État d'une voiture tel qu'il circule sur le réseau. Chaque message contient un état complet :
/// un paquet perdu est simplement remplacé par le suivant.
struct CarState {
    var pos = F3(0, 0, 0), vel = F3(0, 0, 0), ang = F3(0, 0, 0), q = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var steer: Float = 0, rpm: Float = 1100, throttle: Float = 0, brake: Float = 0, slip: Float = 0, dirt: Float = 0.12
    var s: Float = 0                // avancement sur la route (m)
    var finish: Float = -1          // temps d'arrivée, négatif tant que la voiture roule
    var solid = true                // faux juste après une remise en piste
    var round: UInt32 = 0           // course à laquelle cet état appartient
    var stamp: Double = 0           // instant de la mesure, à l'horloge de l'hôte
}

// MARK: Lecture et écriture des paquets

struct WireOut {
    var d = Data()
    mutating func raw<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
    mutating func v3(_ v: F3) { raw(v.x); raw(v.y); raw(v.z) }
    mutating func text(_ s: String) { let u = Array(s.utf8.prefix(64)); raw(UInt8(u.count)); d.append(contentsOf: u) }
    mutating func car(_ c: CarState) {
        v3(c.pos); v3(c.vel); v3(c.ang); let q = c.q.vector; raw(q.x); raw(q.y); raw(q.z); raw(q.w)
        raw(c.steer); raw(c.rpm); raw(c.throttle); raw(c.brake); raw(c.slip); raw(c.dirt); raw(c.s); raw(c.finish)
        raw(UInt8(c.solid ? 1 : 0)); raw(c.round); raw(c.stamp)
    }
}

/// Lecture bornée : un paquet tronqué ou absurde rend `ok` faux, il ne fait jamais planter le jeu.
struct WireIn {
    private let b: [UInt8]; private var i = 0; private(set) var ok = true
    init(_ d: Data) { b = [UInt8](d) }
    private mutating func take<T>(_ zero: T) -> T {
        let n = MemoryLayout<T>.size
        guard ok, i + n <= b.count else { ok = false; return zero }
        defer { i += n }
        return b.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i, as: T.self) }
    }
    mutating func u8() -> UInt8 { take(0) }
    mutating func u16() -> UInt16 { take(0) }
    mutating func u32() -> UInt32 { take(0) }
    mutating func u64() -> UInt64 { take(0) }
    mutating func f64() -> Double { let v: Double = take(0); if !v.isFinite || abs(v) > 1e12 { ok = false; return 0 }; return v }
    mutating func f32(_ lim: Float) -> Float { let v: Float = take(0); if !v.isFinite { ok = false; return 0 }; return min(max(v, -lim), lim) }
    mutating func v3(_ lim: Float) -> F3 { F3(f32(lim), f32(lim), f32(lim)) }
    mutating func text() -> String {
        let n = Int(u8()); guard ok, n <= 64, i + n <= b.count else { ok = false; return "" }
        defer { i += n }
        return NetSession.cleanName(String(decoding: b[i..<(i + n)], as: UTF8.self))
    }
    mutating func car() -> CarState {
        var c = CarState(); c.pos = v3(2100); c.vel = v3(120); c.ang = v3(12)
        let q = F4(f32(2), f32(2), f32(2), f32(2)); if length(q) < 0.1 { ok = false } else { c.q = simd_quatf(vector: normalize(q)) }
        c.steer = f32(1); c.rpm = f32(9000); c.throttle = f32(1); c.brake = f32(1); c.slip = f32(40); c.dirt = f32(1); c.s = f32(20000); c.finish = f32(36000)
        c.solid = u8() == 1; c.round = u32(); c.stamp = f64(); return c
    }
}

// MARK: Prise UDP

struct NetAddr: Equatable {
    var a = sockaddr_in6()
    static func == (l: NetAddr, r: NetAddr) -> Bool {
        withUnsafeBytes(of: l.a.sin6_addr) { x in withUnsafeBytes(of: r.a.sin6_addr) { y in x.elementsEqual(y) } } && l.a.sin6_port == r.a.sin6_port && l.a.sin6_scope_id == r.a.sin6_scope_id
    }
    /// « 192.168.1.20 », « mac.local », « 1.2.3.4:47625 » ou « [2a01::1]:47624 ». Bloquant : à appeler hors du fil principal.
    static func resolve(_ text: String, defaultPort: UInt16) -> [NetAddr] {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines), port = defaultPort
        if host.hasPrefix("["), let e = host.firstIndex(of: "]") {
            let rest = host[host.index(after: e)...]; if rest.hasPrefix(":"), let p = UInt16(rest.dropFirst()) { port = p }
            host = String(host[host.index(after: host.startIndex)..<e])
        } else if host.filter({ $0 == ":" }).count == 1, let c = host.firstIndex(of: ":"), let p = UInt16(host[host.index(after: c)...]) { port = p; host = String(host[..<c]) }
        if host.isEmpty { return [] }
        var h = addrinfo(); h.ai_family = AF_INET6; h.ai_socktype = SOCK_DGRAM; h.ai_flags = AI_V4MAPPED | AI_ALL
        var res: UnsafeMutablePointer<addrinfo>?; guard getaddrinfo(host, String(port), &h, &res) == 0 else { return [] }
        defer { freeaddrinfo(res) }
        var out: [NetAddr] = [], p = res
        while let r = p { if r.pointee.ai_family == AF_INET6, let sa = r.pointee.ai_addr { let n = NetAddr(a: UnsafeRawPointer(sa).loadUnaligned(as: sockaddr_in6.self)); if !out.contains(n) { out.append(n) } }; p = r.pointee.ai_next }
        return Array(out.prefix(8))
    }
}

/// Une seule prise non bloquante, IPv6 et IPv4 à la fois.
final class UDPSocket {
    private let fd: Int32
    private(set) var port: UInt16 = 0
    private(set) var blocked = false        // macOS refuse l'envoi : accès au réseau local non accordé, ou pas de route
    init?(port want: UInt16, loopback: Bool) {
        fd = socket(AF_INET6, SOCK_DGRAM, 0); if fd < 0 { return nil }
        var off: Int32 = 0; setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, 4)
        var big: Int32 = 1 << 18; setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &big, 4); setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &big, 4)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var a = sockaddr_in6(); a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); a.sin6_family = sa_family_t(AF_INET6); a.sin6_port = want.bigEndian
        // En essai, on n'écoute que sur la boucle locale (::ffff:127.0.0.1).
        if loopback { withUnsafeMutableBytes(of: &a.sin6_addr) { $0[10] = 0xff; $0[11] = 0xff; $0[12] = 127; $0[15] = 1 } }
        let size = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
        if r != 0 { close(fd); return nil }
        var n = size; withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &n) } }
        port = UInt16(bigEndian: a.sin6_port)
    }
    deinit { close(fd) }
    func send(_ d: Data, to: NetAddr) {
        var a = to.a
        let r = d.withUnsafeBytes { p in withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, p.baseAddress, p.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } } }
        blocked = r < 0 && (errno == EHOSTUNREACH || errno == ENETUNREACH || errno == EPERM)
    }
    func receive() -> (Data, NetAddr)? {
        var buf = [UInt8](repeating: 0, count: 2048), a = sockaddr_in6(), n = socklen_t(MemoryLayout<sockaddr_in6>.size)
        let r = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &n) } }
        if r < 0 { return nil }
        // macOS rend parfois l'expéditeur en IPv4 pur : on le remet sous la forme ::ffff:a.b.c.d, seule acceptée pour répondre.
        if a.sin6_family == sa_family_t(AF_INET) {
            let ip = withUnsafeBytes(of: a) { Array($0[4..<8]) }; var m = sockaddr_in6(); m.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); m.sin6_family = sa_family_t(AF_INET6); m.sin6_port = a.sin6_port
            withUnsafeMutableBytes(of: &m.sin6_addr) { $0[10] = 0xff; $0[11] = 0xff; for k in 0..<4 { $0[12 + k] = ip[k] } }; a = m
        }
        return (Data(buf[0..<r]), NetAddr(a: a))
    }
}

// MARK: Session

struct NetPlayer {
    var slot = 0, id: UInt64 = 0, name = "", online = true, racing = false, ping: Float = 0
    var car = CarState()
    // Côté hôte seulement
    var addr = NetAddr(), seen: Double = 0, seq: UInt32 = 0, echo: Double = 0, echoAt: Double = 0
}

/// Une partie à quatre au plus. L'hôte joue et relaie ; les invités ne parlent qu'à lui.
final class NetSession {
    static let maxPlayers = 4, defaultPort: UInt16 = 47624, version: UInt16 = 1, timeout = 5.0, patience = 20.0, rate = 30.0
    enum Phase: UInt8 { case lobby = 0, race = 1 }
    enum End { case hostLeft, lost, full, version, noAnswer }

    let isHost: Bool, code: String, name: String, id = UInt64.random(in: 1...UInt64.max)
    private(set) var players: [NetPlayer] = [], phase = Phase.lobby, round: UInt32 = 0, t0: Double = 0, slot = 0, joined = false, ended: End?
    var mine = CarState()
    private let sock: UDPSocket, key: SymmetricKey
    private var targets: [NetAddr] = [], hostAddr: NetAddr?, seqOut: UInt32 = 0, seqIn: UInt32 = 0, lastSend = -1.0, lastHeard = 0.0, began = -1.0
    private var offset = 0.0, bestRTT = 9.0, synced = false, now = 0.0
    var port: UInt16 { sock.port }
    var blocked: Bool { sock.blocked }

    // Mauvais réseau simulé, pour les essais.
    var loss = 0.0, delay = 0.0, jitter = 0.0
    private var late: [(at: Double, d: Data, to: NetAddr)] = []

    private static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    static func newCode() -> String { String((0..<6).map { _ in alphabet.randomElement()! }) }
    static func cleanCode(_ s: String) -> String { String(s.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(6)) }
    static func cleanName(_ s: String) -> String {
        let ok = s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) && $0.properties.generalCategory != .format }
        let t = String(String.UnicodeScalarView(ok)).trimmingCharacters(in: .whitespaces); return t.isEmpty ? "Pilote" : String(t.prefix(14))
    }

    private init(host: Bool, code: String, name: String, sock: UDPSocket) {
        isHost = host; self.code = NetSession.cleanCode(code); self.name = NetSession.cleanName(name); self.sock = sock
        // Le code de la partie sert de clé : sans lui, un paquet est illisible et ignoré.
        key = SymmetricKey(data: SHA256.hash(data: Data(("rallye-du-col|" + NetSession.cleanCode(code)).utf8)))
    }
    static func host(name: String, code: String = newCode(), port: UInt16 = defaultPort, loopback: Bool = false) -> NetSession? {
        for k in 0..<8 { if let s = UDPSocket(port: port == 0 ? 0 : port + UInt16(k), loopback: loopback) {
            let n = NetSession(host: true, code: code, name: name, sock: s); n.joined = true; n.players = [NetPlayer(slot: 0, id: n.id, name: n.name)]; return n
        } }
        return nil
    }
    static func join(name: String, code: String, targets: [NetAddr], loopback: Bool = false) -> NetSession? {
        guard !targets.isEmpty, let s = UDPSocket(port: 0, loopback: loopback) else { return nil }
        let n = NetSession(host: false, code: code, name: name, sock: s); n.targets = targets; return n
    }

    /// Heure commune à tous les joueurs : celle de l'hôte.
    var time: Double { (live?() ?? now) + offset }
    var live: (() -> Double)?       // horloge en direct ; en essai, le temps est celui du dernier `tick`
    var me: NetPlayer? { players.first { $0.slot == slot } }
    var racers: [NetPlayer] { players.filter { $0.racing } }

    func startRace() {
        guard isHost else { return }
        round += 1; phase = .race; t0 = time + 5
        players.removeAll { !$0.online }
        for i in players.indices { players[i].racing = true; players[i].car = CarState() }
    }
    func backToLobby() { guard isHost else { return }; phase = .lobby; players.removeAll { !$0.online }; for i in players.indices { players[i].racing = false } }
    func leave() {
        var w = WireOut(); w.raw(UInt8(4)); let to = isHost ? players.filter { $0.slot != 0 && $0.online }.map(\.addr) : (hostAddr.map { [$0] } ?? [])
        for _ in 0..<3 { for a in to { if let p = seal(w.d) { sock.send(p, to: a) } } }
    }

    /// À appeler environ 60 fois par seconde, même fenêtre masquée.
    func tick(_ t: Double) {
        now = t; if began < 0 { began = t; lastHeard = t }
        if ended != nil { return }
        var guardN = 0
        while guardN < 400, let (d, from) = sock.receive() { guardN += 1; if let m = open(d) { isHost ? hostRead(m, from) : guestRead(m, from) } }
        if isHost {
            for i in players.indices where players[i].slot != 0 && players[i].online && t - players[i].seen > NetSession.timeout { players[i].online = false }
            if phase == .lobby { players.removeAll { !$0.online } }
        } else if ended == nil {
            if !joined && t - began > NetSession.patience { ended = .noAnswer } else if joined && t - lastHeard > NetSession.timeout { ended = .lost }
        }
        if t - lastSend >= 1 / (isHost ? NetSession.rate : NetSession.rate * 2) - 0.002 { lastSend = t; isHost ? hostSend() : guestSend() }
        if !late.isEmpty { for p in late where p.at <= t { sock.send(p.d, to: p.to) }; late.removeAll { $0.at <= t } }
    }

    // MARK: Chiffrement

    private static let magic = Data("RCOL".utf8)
    private func seal(_ d: Data) -> Data? { let dir = Data([isHost ? 1 : 0]); return (try? ChaChaPoly.seal(d, using: key, authenticating: NetSession.magic + dir)).map { NetSession.magic + $0.combined } }
    private func open(_ d: Data) -> Data? {
        guard d.count > 32, d.prefix(4) == NetSession.magic, let b = try? ChaChaPoly.SealedBox(combined: d.dropFirst(4)) else { return nil }
        return try? ChaChaPoly.open(b, using: key, authenticating: NetSession.magic + Data([isHost ? 0 : 1]))
    }
    private func post(_ d: Data, _ to: NetAddr) {
        guard let p = seal(d) else { return }
        if loss > 0 || delay > 0 { if Double.random(in: 0..<1) >= loss { late.append((now + delay + Double.random(in: 0...1) * jitter, p, to)) } } else { sock.send(p, to: to) }
    }

    // MARK: Hôte

    private func hostRead(_ d: Data, _ from: NetAddr) {
        var r = WireIn(d); let kind = r.u8()
        if kind == 4 { if let i = players.firstIndex(where: { $0.slot != 0 && $0.addr == from }) { players[i].online = false }; return }
        guard kind == 1 else { return }
        let v = r.u16(); if r.ok && v != NetSession.version { reject(1, from); return }
        let pid = r.u64(), seq = r.u32(), sent = r.f64(), ping = r.f32(9999), nm = r.text(), car = r.car(); guard r.ok, pid != 0, pid != id else { return }
        var i = players.firstIndex { $0.id == pid }
        if i == nil {
            guard let free = (1..<NetSession.maxPlayers).first(where: { s in !players.contains { $0.slot == s } }) else { reject(0, from); return }
            players.append(NetPlayer(slot: free, id: pid)); players.sort { $0.slot < $1.slot }; i = players.firstIndex { $0.id == pid }
        }
        let k = i!; if players[k].online && players[k].seq != 0 && seq <= players[k].seq { return }      // paquet en retard ou en double
        players[k].online = true; players[k].addr = from; players[k].seen = now; players[k].seq = seq; players[k].echo = sent; players[k].echoAt = now; players[k].ping = ping; players[k].name = nm
        if car.round == round && players[k].racing { players[k].car = car }
    }
    private func reject(_ why: UInt8, _ to: NetAddr) { var w = WireOut(); w.raw(UInt8(3)); w.raw(why); post(w.d, to) }
    private func hostSend() {
        if let k = players.firstIndex(where: { $0.slot == 0 }), mine.round == round { players[k].car = mine }
        seqOut += 1
        for p in players where p.slot != 0 && p.online {
            var w = WireOut(); w.raw(UInt8(2)); w.raw(NetSession.version); w.raw(seqOut); w.raw(now); w.raw(UInt8(p.slot)); w.raw(p.echo); w.raw(Float(now - p.echoAt)); w.raw(phase.rawValue); w.raw(round); w.raw(t0); w.raw(UInt8(players.count))
            for o in players { w.raw(UInt8(o.slot)); w.raw(UInt8((o.online ? 1 : 0) | (o.racing ? 2 : 0))); w.raw(o.ping); w.text(o.name); w.car(o.car) }
            post(w.d, p.addr)
        }
    }

    // MARK: Invité

    private func guestSend() {
        seqOut += 1; var w = WireOut(); w.raw(UInt8(1)); w.raw(NetSession.version); w.raw(id); w.raw(seqOut); w.raw(now); w.raw(Float(synced ? bestRTT * 1000 : 0)); w.text(name); w.car(mine)
        if let h = hostAddr { post(w.d, h) } else { for a in targets { post(w.d, a) } }
    }
    private func guestRead(_ d: Data, _ from: NetAddr) {
        if let h = hostAddr, h != from { return }
        var r = WireIn(d); let kind = r.u8()
        if kind == 4 { if joined { ended = .hostLeft }; return }
        if kind == 3 { let why = r.u8(); if !joined { ended = why == 1 ? .version : .full }; return }
        guard kind == 2 else { return }
        let v = r.u16(); if r.ok && v != NetSession.version { ended = .version; return }
        let seq = r.u32(), clock = r.f64(), sl = Int(r.u8()), echo = r.f64(), hold = Double(r.f32(60)), ph = Phase(rawValue: r.u8()), rd = r.u32(), start = r.f64(), n = Int(r.u8())
        guard r.ok, seq > seqIn, let ph, sl < NetSession.maxPlayers, n <= NetSession.maxPlayers else { return }
        var list: [NetPlayer] = []
        for _ in 0..<n { var p = NetPlayer(); p.slot = Int(r.u8()); let f = r.u8(); p.online = f & 1 != 0; p.racing = f & 2 != 0; p.ping = r.f32(9999); p.name = r.text(); p.car = r.car(); if !r.ok || p.slot >= NetSession.maxPlayers || list.contains(where: { $0.slot == p.slot }) { return }; list.append(p) }
        hostAddr = from; seqIn = seq; lastHeard = now; joined = true; slot = sl; phase = ph; round = rd; t0 = start; players = list
        // Horloge commune : on se fie aux échanges les plus rapides, les moins faussés par le réseau.
        let rtt = now - echo - hold
        if echo > 0, rtt >= 0, rtt < 3 {
            bestRTT += 0.0002
            if rtt <= bestRTT + 0.001 { let o = clock + rtt / 2 - now; offset = synced && abs(o - offset) < 0.25 ? offset + (o - offset) * 0.25 : o; bestRTT = min(bestRTT, rtt); synced = true }
        }
    }
}

// MARK: Découverte sur le réseau local, et ouverture de la box

struct FoundGame: Identifiable, Equatable { var name: String; var domain: String; var iface: UInt32; var id: String { name + domain } }

/// Bonjour : les parties du même réseau apparaissent toutes seules.
final class Lan {
    static let type = "_rallyecol._udp"
    private var ads: DNSServiceRef?, scan: DNSServiceRef?
    private(set) var found: [FoundGame] = []
    var changed: () -> Void = {}
    let iface: UInt32
    init(localOnly: Bool = false) { iface = localOnly ? UInt32(bitPattern: Int32(-1)) : 0 }
    deinit { stop() }
    func stop() { if let a = ads { DNSServiceRefDeallocate(a) }; if let s = scan { DNSServiceRefDeallocate(s) }; ads = nil; scan = nil; found = [] }
    func advertise(_ name: String, port: UInt16) {
        guard DNSServiceRegister(&ads, 0, iface, name, Lan.type, nil, nil, port.bigEndian, 0, nil, { _, _, _, _, _, _, _ in }, nil) == 0, let a = ads else { return }
        DNSServiceSetDispatchQueue(a, .main)
    }
    func browse() {
        let me = Unmanaged.passUnretained(self).toOpaque()
        let e = DNSServiceBrowse(&scan, 0, iface, Lan.type, nil, { _, flags, ifc, err, name, _, dom, ctx in
            guard err == 0, let name, let dom, let ctx else { return }
            let l = Unmanaged<Lan>.fromOpaque(ctx).takeUnretainedValue(), g = FoundGame(name: String(cString: name), domain: String(cString: dom), iface: ifc)
            l.found.removeAll { $0.id == g.id }; if flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0 && l.found.count < 8 { l.found.append(g) }; l.changed()
        }, me)
        if e == 0, let s = scan { DNSServiceSetDispatchQueue(s, .main) }
    }
    /// Nom annoncé → adresses. La réponse arrive sur le fil principal.
    static func resolve(_ g: FoundGame, _ done: @escaping ([NetAddr]) -> Void) {
        final class Box { var ref: DNSServiceRef?; var done: (([NetAddr]) -> Void)?; init(_ d: @escaping ([NetAddr]) -> Void) { done = d } }
        let box = Box(done), ctx = Unmanaged.passRetained(box).toOpaque()
        let e = DNSServiceResolve(&box.ref, 0, g.iface, g.name, Lan.type, g.domain, { _, _, _, err, _, host, port, _, _, ctx in
            guard let ctx else { return }; let b = Unmanaged<Box>.fromOpaque(ctx).takeUnretainedValue()
            guard err == 0, let host, let d = b.done else { return }; b.done = nil
            let h = String(cString: host), p = UInt16(bigEndian: port)
            DispatchQueue.global(qos: .userInitiated).async { let a = NetAddr.resolve(h, defaultPort: p); DispatchQueue.main.async { d(a) } }
        }, ctx)
        if e == 0, let r = box.ref { DNSServiceSetDispatchQueue(r, .main) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if let r = box.ref { DNSServiceRefDeallocate(r) }; if let d = box.done { box.done = nil; d([]) }; Unmanaged<Box>.fromOpaque(ctx).release() }
    }
    /// Adresses IPv4 de ce Mac, pour les dicter à un ami du même réseau.
    static func addresses() -> [String] {
        var p: UnsafeMutablePointer<ifaddrs>?, out: [String] = []; guard getifaddrs(&p) == 0 else { return [] }; defer { freeifaddrs(p) }
        var c = p
        while let i = c {
            c = i.pointee.ifa_next
            guard let sa = i.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET), i.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0, i.pointee.ifa_flags & UInt32(IFF_UP) != 0, String(cString: i.pointee.ifa_name).hasPrefix("en") else { continue }
            var b = [CChar](repeating: 0, count: Int(NI_MAXHOST)); if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &b, socklen_t(b.count), nil, 0, NI_NUMERICHOST) == 0 { out.append(String(cString: b)) }
        }
        return out
    }
}

/// Demande à la box d'ouvrir un port vers ce Mac (NAT-PMP, PCP ou UPnP). Aucun service extérieur : on ne parle qu'à la box.
/// Seulement à la demande du joueur ; le port est refermé en quittant la partie.
final class RouterPort {
    enum Status: Equatable { case asking, open(String), failed(String) }
    private var ref: DNSServiceRef?, port: UInt16 = 0
    private(set) var status = Status.asking
    var changed: () -> Void = {}
    init(port: UInt16) {
        self.port = port; let me = Unmanaged.passUnretained(self).toOpaque()
        let e = DNSServiceNATPortMappingCreate(&ref, 0, 0, DNSServiceProtocol(kDNSServiceProtocol_UDP), port.bigEndian, port.bigEndian, 0, { _, _, _, err, ext, _, _, extPort, _, ctx in
            guard let ctx else { return }; Unmanaged<RouterPort>.fromOpaque(ctx).takeUnretainedValue().answer(err, ext, UInt16(bigEndian: extPort))
        }, me)
        if e == 0, let r = ref { DNSServiceSetDispatchQueue(r, .main) } else { status = .failed("Votre Mac n'a pas pu interroger la box.") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in if let s = self, s.status == .asking { s.status = .failed("La box ne répond pas. Ouvrez le port UDP \(s.port) à la main."); s.changed() } }
    }
    deinit { if let r = ref { DNSServiceRefDeallocate(r) } }
    private func answer(_ err: DNSServiceErrorType, _ ext: UInt32, _ extPort: UInt16) { status = RouterPort.read(err, ext, extPort, port); changed() }
    static func read(_ err: DNSServiceErrorType, _ ext: UInt32, _ extPort: UInt16, _ port: UInt16) -> Status {
        let b = withUnsafeBytes(of: ext) { Array($0) }, ip = b.map(String.init).joined(separator: ".")
        // Adresse encore privée : la box est elle-même derrière un autre routeur ou un partage d'adresse de l'opérateur.
        let shared = b[0] == 10 || (b[0] == 172 && 16...31 ~= b[1]) || (b[0] == 192 && b[1] == 168) || (b[0] == 100 && 64...127 ~= b[1])
        if err == DNSServiceErrorType(kDNSServiceErr_DoubleNAT) || (err == 0 && ext != 0 && shared) { return .failed("Votre connexion partage son adresse avec d'autres : on ne peut pas vous joindre par Internet.") }
        if err != 0 || ext == 0 || extPort == 0 { return .failed("La box a refusé. Ouvrez le port UDP \(port) à la main.") }
        return .open(extPort == NetSession.defaultPort ? ip : "\(ip):\(extPort)")
    }
}

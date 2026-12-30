import Foundation
import Metal
import MetalFX
import QuartzCore
import simd

/// Doit rester identique à `struct Frame` dans 00_Common.metal.
struct FrameU {
    var viewProj = M4(), viewProjNoJ = M4(), prevViewProj = M4()
    var cascade = (M4(), M4(), M4(), M4())
    var cascadeInfo = (F4(), F4(), F4(), F4())
    var camPos = F4(), camRight = F4(), camUp = F4(), camFwd = F4()
    var sunDir = F4(), sunColor = F4(), res = F4(), proj = F4(), misc = F4()
    var sh = (F4(), F4(), F4(), F4(), F4(), F4(), F4(), F4(), F4())
    var carPos = F4(), carFwd = F4()
    var flags = SIMD4<UInt32>()
}
struct ObjU { var model: M4; var prev: M4; var params: F4 }

enum Effect: Int, CaseIterable {
    case textures, normals, roughness, ao, hdri, softShadows, planar, sss, particles, volumetric, motionBlur, grading
    var name: String {
        ["Textures procédurales", "Cartes de normales", "Cartes de rugosité", "Occlusion ambiante", "Ciel HDRI", "Ombres douces",
         "Réflexions planaires", "Diffusion sous la surface", "Particules", "Éclairage volumétrique", "Flou de mouvement", "Étalonnage des couleurs"][rawValue]
    }
}

struct CarPose { var body: M4; var wheels: [M4] }
struct OtherCar { var pose: CarPose; var prev: CarPose; var pos: F3; var dirt: Float; var brake: Float; var slot: Int }
struct SceneInput {
    var cam: Camera
    var car: CarPose
    var prevCar: CarPose
    var carPos: F3
    var carFwd: F3
    var dirt: Float
    var brake: Float
    var dt: Float
    var time: Float
    var slot = 0             // couleur de sa propre voiture
    var others: [OtherCar] = []
    var cut: Bool            // changement de plan : on oublie l'historique
}

final class GPUMesh {
    let vb: MTLBuffer, ib: MTLBuffer, count: Int
    init(_ d: MTLDevice, _ m: Mesh) {
        vb = d.makeBuffer(bytes: m.v, length: m.v.count * MemoryLayout<Vtx>.stride, options: .storageModeShared)!
        ib = d.makeBuffer(bytes: m.i, length: m.i.count * 4, options: .storageModeShared)!
        count = m.i.count
    }
}

final class Renderer {
    let device: MTLDevice, queue: MTLCommandQueue, world: World
    private var lib: MTLLibrary!
    private var rp: [String: MTLRenderPipelineState] = [:]
    private var cp: [String: MTLComputePipelineState] = [:]
    private var dsWrite: MTLDepthStencilState!, dsRead: MTLDepthStencilState!, dsShadow: MTLDepthStencilState!, dsNone: MTLDepthStencilState!
    private var texArgs: MTLBuffer!
    private var statics: [MTLTexture] = []
    private var residency: MTLResidencySet!
    private var lut: [MTLTexture] = []
    private var sh = [F4](repeating: .zero, count: 9)

    // Géométrie
    private var gridIB: MTLBuffer!, gridCount = 0
    private var treeM: [[GPUMesh]] = [], rockM: [[GPUMesh]] = []
    private var body: GPUMesh!, parts: GPUMesh!, wheel: GPUMesh!, props: GPUMesh!
    private var treeCells: [(lo: F3, hi: F3, r: Range<Int>)] = [], rockCells: [(lo: F3, hi: F3, r: Range<Int>)] = []
    private var trees: [Instance] = [], rocks: [Instance] = []

    // Tampons par image
    private static let inflight = 3
    private var frameBuf: [MTLBuffer] = [], instBuf: [MTLBuffer] = [], nodeBuf: [MTLBuffer] = [], partBuf: [MTLBuffer] = []
    private let sem = DispatchSemaphore(value: Renderer.inflight)
    private var slot = 0, frameIndex = 0
    private var expBuf: MTLBuffer!

    // Cibles
    private(set) var outW = 0, outH = 0, rw = 0, rh = 0
    private var gAlb, gNrm, gMat, vel, depth, depthCopy, ao0, ao1, dif, spc, hdr, hdrCopy, vol0, vol1, react, up, mb, mbT, mbN, refl, reflD, shadow: MTLTexture!
    private var shadowViews: [MTLTexture] = []
    private var bloomD: [MTLTexture] = [], bloomU: [MTLTexture] = []
    private var scaler: MTLFXTemporalScaler?
    private var prevVP: M4?

    // Réglages
    var effects: UInt32 = 0xFFF
    var debugView: UInt32 = 0
    var look: UInt32 = 0
    var renderScale: Float = 0.5
    var jitterSign: Float = 1
    let particles = Particles()
    private(set) var gpuMs: Double = 0
    private(set) var cpuMs: Double = 0
    static let shadowRes = 2048
    static let outFormat = MTLPixelFormat.bgra8Unorm
    static let sun = normalize(F3(-0.80, 0.44, -0.27))
    static let sunE: Float = 20
    static let sunColor = F3(0.80, 0.63, 0.46) * 20

    func isOn(_ e: Effect) -> Bool { effects >> UInt32(e.rawValue) & 1 == 1 }

    init(device: MTLDevice, world: World, progress: @escaping (String) -> Void) throws {
        self.device = device; self.world = world
        queue = device.makeCommandQueue()!
        progress("Compilation des shaders")
        try loadLibrary()
        try buildPipelines()
        progress("Modélisation de la voiture et des arbres")
        buildMeshes()
        progress("Peinture des textures procédurales")
        buildStatics()
        progress("Ciel HDR et éclairage")
        bake()
        for _ in 0..<Renderer.inflight {
            frameBuf.append(device.makeBuffer(length: 65536, options: .storageModeShared)!)
            instBuf.append(device.makeBuffer(length: 32 * 420_000, options: .storageModeShared)!)
            nodeBuf.append(device.makeBuffer(length: 16 * 12_000, options: .storageModeShared)!)
            partBuf.append(device.makeBuffer(length: MemoryLayout<PartGPU>.stride * Particles.maxCount, options: .storageModeShared)!)
        }
        expBuf = device.makeBuffer(length: 16, options: .storageModeShared)!
        let sd = MTLTextureDescriptor()
        sd.textureType = .type2DArray; sd.pixelFormat = .depth32Float; sd.width = Renderer.shadowRes; sd.height = Renderer.shadowRes
        sd.arrayLength = 4; sd.usage = [.renderTarget, .shaderRead]; sd.storageMode = .private
        shadow = device.makeTexture(descriptor: sd)!
    }

    // MARK: Bibliothèque et pipelines

    static func shaderDir() -> URL {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("Shaders"), FileManager.default.fileExists(atPath: r.path) { return r }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Shaders")
    }
    private func loadLibrary() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Renderer.shaderDir(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "metal" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let src = try files.map { "#line 1 \"\($0.lastPathComponent)\"\n" + (try String(contentsOf: $0, encoding: .utf8)) }.joined(separator: "\n")
        let o = MTLCompileOptions()
        o.mathMode = .relaxed
        o.languageVersion = .version3_2
        lib = try device.makeLibrary(source: src, options: o)
    }

    private func buildPipelines() throws {
        struct Job { let name: String; let make: () throws -> MTLRenderPipelineState }
        var jobs: [Job] = []
        let G: [MTLPixelFormat] = [.rgba8Unorm_srgb, .rg16Snorm, .rgba8Unorm, .rg16Float]
        func r(_ name: String, _ vs: String, _ fs: String?, _ cols: [MTLPixelFormat], _ depth: MTLPixelFormat = .invalid, _ cfg: ((MTLRenderPipelineDescriptor) -> Void)? = nil) {
            jobs.append(Job(name: name) { [device, lib] in
                let d = MTLRenderPipelineDescriptor()
                d.label = name
                guard let v = lib!.makeFunction(name: vs) else { throw NSError(domain: "shader \(vs)", code: 1) }
                d.vertexFunction = v
                if let fs { guard let f = lib!.makeFunction(name: fs) else { throw NSError(domain: "shader \(fs)", code: 1) }; d.fragmentFunction = f }
                for (i, c) in cols.enumerated() { d.colorAttachments[i].pixelFormat = c }
                d.depthAttachmentPixelFormat = depth
                cfg?(d)
                return try device.makeRenderPipelineState(descriptor: d)
            })
        }
        for (n, v, f) in [("terrain", "terrainV", "terrain"), ("tree", "treeV", "tree"), ("imp", "impV", "imp"), ("rock", "rockV", "rock"), ("mesh", "meshV", "mesh")] {
            r(n + "G", v, f + "G", G, .depth32Float)
            r(n + "F", v, f + "F", [.rgba16Float], .depth32Float)
        }
        r("grassG", "grassV", "grassG", G, .depth32Float)
        r("skyG", "skyV", "skyG", G, .depth32Float)
        r("skyF", "skyV", "skyF", [.rgba16Float], .depth32Float)
        r("terrainS", "terrainS", nil, [], .depth32Float); r("treeS", "treeS", "treeSF", [], .depth32Float); r("impS", "impS", "impSF", [], .depth32Float)
        r("rockS", "rockS", nil, [], .depth32Float); r("meshS", "meshS", nil, [], .depth32Float)
        r("impCap", "impCapV", "impCapF", [.rgba8Unorm, .rgba8Unorm], .depth32Float)
        r("light", "fullscreenV", "lightF", [.rgba16Float, .rgba16Float])
        r("water", "waterV", "waterF", [.rgba16Float, .rg16Float], .depth32Float)
        r("volApply", "fullscreenV", "volApply", [.rgba16Float, .r8Unorm]) { d in
            let a = d.colorAttachments[0]!
            a.isBlendingEnabled = true; a.sourceRGBBlendFactor = .one; a.destinationRGBBlendFactor = .sourceAlpha; a.sourceAlphaBlendFactor = .zero; a.destinationAlphaBlendFactor = .one
            d.colorAttachments[1].writeMask = []
        }
        r("part", "partV", "partF", [.rgba16Float, .r8Unorm]) { d in
            let a = d.colorAttachments[0]!
            a.isBlendingEnabled = true; a.sourceRGBBlendFactor = .one; a.destinationRGBBlendFactor = .oneMinusSourceAlpha; a.sourceAlphaBlendFactor = .zero; a.destinationAlphaBlendFactor = .one
            let b = d.colorAttachments[1]!
            b.isBlendingEnabled = true; b.sourceRGBBlendFactor = .one; b.destinationRGBBlendFactor = .oneMinusSourceColor
        }
        r("final", "fullscreenV", "finalF", [Renderer.outFormat])
        let comps = ["genMaterials", "genNoise", "genSky", "prefilter", "genTerrainSun", "genLUT", "gtao", "aoBlur", "sssCombine", "volumetric", "volBlur", "mbTile", "mbNeighbor", "mbGather", "bloomDown", "bloomUp", "exposure"]
        // Compilation en parallèle : divise le temps de chargement par quatre environ.
        let lock = NSLock()
        var err: Error?
        parallel(jobs.count + comps.count) { [self] i in
            do {
                if i < jobs.count { let p = try jobs[i].make(); lock.withLock { rp[jobs[i].name] = p } }
                else {
                    let n = comps[i - jobs.count]
                    guard let f = lib.makeFunction(name: n) else { throw NSError(domain: "shader \(n)", code: 1) }
                    let p = try device.makeComputePipelineState(function: f); lock.withLock { cp[n] = p }
                }
            } catch let e { lock.withLock { err = e } }
        }
        if let err { throw err }
        func ds(_ f: MTLCompareFunction, _ w: Bool) -> MTLDepthStencilState { let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = f; d.isDepthWriteEnabled = w; return device.makeDepthStencilState(descriptor: d)! }
        dsWrite = ds(.greater, true); dsRead = ds(.greaterEqual, false); dsShadow = ds(.lessEqual, true); dsNone = ds(.always, false)
    }

    // MARK: Géométrie statique

    private func buildMeshes() {
        var idx: [UInt32] = []
        for j in 0..<UInt32(32) { for i in 0..<UInt32(32) {
            let a = j * 33 + i
            // Diagonales alternées : évite les arêtes en escalier sur les pentes.
            if (i + j) % 2 == 0 { idx += [a, a + 33, a + 34, a, a + 34, a + 1] } else { idx += [a, a + 33, a + 1, a + 1, a + 33, a + 34] }
        } }
        gridCount = idx.count
        gridIB = device.makeBuffer(bytes: idx, length: idx.count * 4, options: .storageModeShared)!
        var ms = [Mesh?](repeating: nil, count: 4)
        ms.withUnsafeMutableBufferPointer { b in
            let p = b.baseAddress!
            parallel(4) { i in p[i] = i == 0 ? CarBody.build() : i == 1 ? CarBody.parts() : i == 2 ? CarBody.wheel() : Scenery.props(self.world) }
        }
        body = GPUMesh(device, ms[0]!); parts = GPUMesh(device, ms[1]!); wheel = GPUMesh(device, ms[2]!); props = GPUMesh(device, ms[3]!)
        treeM = (0..<3).map { k in [GPUMesh(device, Scenery.tree(k, lod: 0)), GPUMesh(device, Scenery.tree(k, lod: 1))] }
        rockM = (0..<4).map { k in [GPUMesh(device, Scenery.rock(k, sub: 3)), GPUMesh(device, Scenery.rock(k, sub: 1))] }
        (trees, treeCells) = Renderer.cells(world.trees, 64, pad: 0.27, top: 1)
        (rocks, rockCells) = Renderer.cells(world.rocks, 64, pad: 1.3, top: 1.2)
    }
    private static func cells(_ a: [Instance], _ size: Float, pad: Float, top: Float) -> ([Instance], [(lo: F3, hi: F3, r: Range<Int>)]) {
        var g: [Int: [Instance]] = [:]
        for t in a { g[Int((t.posScale.x + 2048) / size) * 1000 + Int((t.posScale.z + 2048) / size), default: []].append(t) }
        var out: [Instance] = [], cs: [(lo: F3, hi: F3, r: Range<Int>)] = []
        for k in g.keys.sorted() {
            let l = g[k]!, s = out.count
            var lo = F3(repeating: 1e9), hi = F3(repeating: -1e9)
            for t in l { let p = F3(t.posScale.x, t.posScale.y, t.posScale.z), r = t.posScale.w; lo = min(lo, p - F3(pad, 0.6, pad) * r); hi = max(hi, p + F3(pad, top, pad) * r) }
            out += l; cs.append((lo, hi, s..<out.count))
        }
        return (out, cs)
    }

    // MARK: Textures statiques

    private func tex(_ f: MTLPixelFormat, _ w: Int, _ h: Int, mips: Bool = false, layers: Int = 0, usage: MTLTextureUsage = [.shaderRead, .shaderWrite], shared: Bool = false) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: max(1, w), height: max(1, h), mipmapped: mips)
        if layers > 0 { d.textureType = .type2DArray; d.arrayLength = layers }
        d.usage = usage; d.storageMode = shared ? .shared : .private
        return device.makeTexture(descriptor: d)!
    }
    private func upload(_ t: MTLTexture, _ p: UnsafeRawPointer, _ row: Int, layer: Int = 0) {
        t.replace(region: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0, slice: layer, withBytes: p, bytesPerRow: row, bytesPerImage: row * t.height)
    }

    private func buildStatics() {
        let N = World.N, FN = World.FN, w = world
        let height = tex(.r32Float, N, N, usage: .shaderRead, shared: true); upload(height, w.height, N * 4)
        let farH = tex(.r32Float, FN, FN, usage: .shaderRead, shared: true); upload(farH, w.farHeight, FN * 4)
        func normals(_ h: UnsafeMutablePointer<Float>, _ n: Int, _ cell: Float) -> MTLTexture {
            let t = tex(.rg16Snorm, n, n, mips: false, usage: .shaderRead, shared: true)
            let b = UnsafeMutablePointer<SIMD2<Int16>>.allocate(capacity: n * n); defer { b.deallocate() }
            parallel(n) { j in for i in 0..<n {
                let a = h[j * n + max(0, i - 1)], c = h[j * n + min(n - 1, i + 1)], d = h[max(0, j - 1) * n + i], e = h[min(n - 1, j + 1) * n + i]
                let v = normalize(F3(a - c, 2 * cell, d - e)); b[j * n + i] = SIMD2(Int16(v.x * 32767), Int16(v.z * 32767))
            } }
            upload(t, b, n * 4); return t
        }
        let nrm = normals(w.height, N, 1), farN = normals(w.farHeight, FN, 16)
        let road = tex(.r16Float, N, N, usage: .shaderRead, shared: true)
        do {
            let b = UnsafeMutablePointer<Float16>.allocate(capacity: N * N); defer { b.deallocate() }
            parallel(N) { j in for i in 0..<N { b[j * N + i] = Float16(w.roadDist[j * N + i]) } }
            upload(road, b, N * 2)
        }
        let forest = tex(.r8Unorm, 1024, 1024, usage: .shaderRead, shared: true); upload(forest, w.forest, 1024)
        let mu: MTLTextureUsage = [.shaderRead, .shaderWrite, .pixelFormatView]
        let alb = tex(.rgba8Unorm, 1024, 1024, mips: true, layers: 7, usage: mu), nra = tex(.rgba8Unorm, 1024, 1024, mips: true, layers: 7)
        let albS = alb.makeTextureView(pixelFormat: .rgba8Unorm_srgb)!
        let noise = tex(.rgba8Unorm, 512, 512, mips: true)
        let sunN = tex(.rg32Float, 1024, 1024), sunF = tex(.rg32Float, 1024, 1024)
        func cube(_ n: Int, _ mips: Bool) -> MTLTexture {
            let d = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba16Float, size: n, mipmapped: mips); d.usage = [.shaderRead, .shaderWrite, .pixelFormatView]; d.storageMode = .private; return device.makeTexture(descriptor: d)!
        }
        let sky = cube(1024, true), spec = cube(256, true)
        let br = tex(.rgba8Unorm, 1024, 1024, mips: true, usage: .shaderRead, shared: true); upload(br, Assets2D.branch(1024), 4096)
        let impA = tex(.rgba8Unorm, 512, 1024, mips: true, layers: 3, usage: [.shaderRead, .renderTarget]), impN = tex(.rgba8Unorm, 512, 1024, mips: true, layers: 3, usage: [.shaderRead, .renderTarget])
        let liv = tex(.rgba8Unorm_srgb, Assets2D.W, Assets2D.H, mips: true, layers: 5, usage: .shaderRead, shared: true), livM = tex(.rgba8Unorm, Assets2D.W, Assets2D.H, mips: true, layers: 5, usage: .shaderRead, shared: true)
        for (i, l) in Assets2D.livery().enumerated() { upload(liv, l.color, Assets2D.W * 4, layer: i); upload(livM, l.mask, Assets2D.W * 4, layer: i) }
        let signs = tex(.rgba8Unorm_srgb, 1024, 1024, mips: true, usage: .shaderRead, shared: true); upload(signs, Assets2D.signs(), 4096)

        // Même ordre que `struct Tex`.
        statics = [height, farH, nrm, farN, road, albS, nra, noise, forest, sunN, sunF, sky, spec, br, impA, impN, liv, livM, signs]
        texArgs = device.makeBuffer(length: statics.count * 8, options: .storageModeShared)!
        let ids = texArgs.contents().bindMemory(to: MTLResourceID.self, capacity: statics.count)
        for (i, t) in statics.enumerated() { ids[i] = t.gpuResourceID }
        let rd = MTLResidencySetDescriptor(); rd.initialCapacity = statics.count
        residency = try! device.makeResidencySet(descriptor: rd)
        residency.addAllocations(statics + [alb]); residency.commit(); residency.requestResidency()
        queue.addResidencySet(residency)

        run { cb in
            let e = cb.makeComputeCommandEncoder()!
            e.setComputePipelineState(self.cp["genMaterials"]!); e.setTexture(alb, index: 0); e.setTexture(nra, index: 1)
            e.dispatchThreads(MTLSize(width: 1024, height: 1024, depth: 7), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            e.setComputePipelineState(self.cp["genNoise"]!); e.setTexture(noise, index: 0)
            e.dispatchThreads(MTLSize(width: 512, height: 512, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)); e.endEncoding()
            let b = cb.makeBlitCommandEncoder()!
            for t in [alb, nra, noise, br, liv, livM, signs] { b.generateMipmaps(for: t) }
            b.endEncoding()
        }
        // Capture des imposteurs d'arbres
        run { cb in
            let dt = self.tex(.depth32Float, 512, 1024, usage: .renderTarget)
            for k in 0..<3 {
                let p = MTLRenderPassDescriptor()
                for (i, t) in [impA, impN].enumerated() { p.colorAttachments[i].texture = t; p.colorAttachments[i].slice = k; p.colorAttachments[i].loadAction = .clear; p.colorAttachments[i].storeAction = .store; p.colorAttachments[i].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0) }
                p.depthAttachment.texture = dt; p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 0; p.depthAttachment.storeAction = .dontCare
                let e = cb.makeRenderCommandEncoder(descriptor: p)!
                e.setRenderPipelineState(self.rp["impCap"]!); e.setDepthStencilState(self.dsWrite); e.setFragmentBuffer(self.texArgs, offset: 0, index: 1)
                let m = self.treeM[k][0]; e.setVertexBuffer(m.vb, offset: 0, index: 2); e.drawIndexedPrimitives(type: .triangle, indexCount: m.count, indexType: .uint32, indexBuffer: m.ib, indexBufferOffset: 0); e.endEncoding()
            }
            let b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: impA); b.generateMipmaps(for: impN); b.endEncoding()
        }
    }
    private func run(_ f: (MTLCommandBuffer) -> Void) { let cb = queue.makeCommandBuffer()!; f(cb); cb.commit(); cb.waitUntilCompleted(); if let e = cb.error { print("GPU:", e) } }

    private func bake() {
        let sky = statics[11], spec = statics[12]
        struct SkyU { var sun: F4; var face: F4 }
        for f in 0..<6 { run { cb in
            var u = SkyU(sun: F4(Renderer.sun, Renderer.sunE), face: F4(Float(f), 0, 0, 0)); let e = cb.makeComputeCommandEncoder()!; e.setComputePipelineState(self.cp["genSky"]!); e.setTexture(sky, index: 0); e.setBytes(&u, length: 32, index: 0)
            e.dispatchThreads(MTLSize(width: 1024, height: 1024, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)); e.endEncoding()
        } }
        run { cb in
            let b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: sky); b.endEncoding(); let e = cb.makeComputeCommandEncoder()!; e.setComputePipelineState(self.cp["prefilter"]!); e.setTexture(sky, index: 1)
            for m in 0..<7 { let v = spec.makeTextureView(pixelFormat: .rgba16Float, textureType: .typeCube, levels: m..<(m + 1), slices: 0..<6)!; e.setTexture(v, index: 0)
                for f in 0..<6 { var u = SkyU(sun: .zero, face: F4(Float(f), Float(m) / 6, 0, 0)); e.setBytes(&u, length: 32, index: 0); e.dispatchThreads(MTLSize(width: 256 >> m, height: 256 >> m, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)) } }
            e.endEncoding()
        }
        // Irradiance : projection sur neuf harmoniques sphériques à partir du mip 32x32.
        let n = 32, rb = device.makeBuffer(length: n * n * 8 * 6, options: .storageModeShared)!
        run { cb in let b = cb.makeBlitCommandEncoder()!; for f in 0..<6 { b.copy(from: sky, sourceSlice: f, sourceLevel: 5, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: n, height: n, depth: 1), to: rb, destinationOffset: f * n * n * 8, destinationBytesPerRow: n * 8, destinationBytesPerImage: n * n * 8) }; b.endEncoding() }
        let px = rb.contents().bindMemory(to: SIMD4<Float16>.self, capacity: n * n * 6)
        var c = [F3](repeating: .zero, count: 9)
        for f in 0..<6 { for j in 0..<n { for i in 0..<n {
            let x = (Float(i) + 0.5) / Float(n) * 2 - 1, y = (Float(j) + 0.5) / Float(n) * 2 - 1; let d0: F3 = [F3(1, -y, -x), F3(-1, -y, x), F3(x, 1, y), F3(x, -1, -y), F3(x, -y, 1), F3(-x, -y, -1)][f]; let l = length(d0), d = d0 / l, w = 4 / (Float(n * n) * l * l * l)
            let p = px[(f * n + j) * n + i], r = F3(Float(p.x), Float(p.y), Float(p.z)) * w
            let b: [Float] = [1, d.y, d.z, d.x, d.x * d.y, d.y * d.z, 3 * d.z * d.z - 1, d.x * d.z, d.x * d.x - d.y * d.y]; for k in 0..<9 { c[k] += r * b[k] }
        } } }
        let K: [Float] = [0.282095, 0.488603, 0.488603, 0.488603, 1.092548, 1.092548, 0.315392, 1.092548, 0.546274], A: [Float] = [1, 2 / 3, 2 / 3, 2 / 3, 0.25, 0.25, 0.25, 0.25, 0.25]
        for k in 0..<9 { sh[k] = F4(c[k] * K[k] * K[k] * A[k], 0) }
        run { cb in let e = cb.makeComputeCommandEncoder()!; e.setComputePipelineState(self.cp["genTerrainSun"]!); e.setBuffer(self.texArgs, offset: 0, index: 1)
            for (t, h) in [(self.statics[9], World.half), (self.statics[10], World.farHalf)] { var u = F4(Renderer.sun, h); e.setBytes(&u, length: 16, index: 0); e.setTexture(t, index: 0); e.dispatchThreads(MTLSize(width: 1024, height: 1024, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)) }; e.endEncoding() }
        for k in 0..<3 { let d = MTLTextureDescriptor(); d.textureType = .type3D; d.pixelFormat = .rgba16Float; d.width = 33; d.height = 33; d.depth = 33; d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private; let t = device.makeTexture(descriptor: d)!
            run { cb in var l = UInt32(k); let e = cb.makeComputeCommandEncoder()!; e.setComputePipelineState(self.cp["genLUT"]!); e.setTexture(t, index: 0); e.setBytes(&l, length: 4, index: 0); e.dispatchThreads(MTLSize(width: 33, height: 33, depth: 33), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4)); e.endEncoding() }; lut.append(t) }
    }

    // MARK: Cibles dépendantes de la taille

    private func resize(_ w: Int, _ h: Int) {
        let r = Float(w) * renderScale, nrw = max(64, Int(r) & ~1), nrh = max(64, Int(Float(h) * renderScale) & ~1)
        if w == outW && h == outH && nrw == rw && nrh == rh { return }
        for _ in 0..<Renderer.inflight { sem.wait() }; for _ in 0..<Renderer.inflight { sem.signal() }
        outW = w; outH = h; rw = nrw; rh = nrh; prevVP = nil
        let rt: MTLTextureUsage = [.shaderRead, .renderTarget], rtw: MTLTextureUsage = [.shaderRead, .renderTarget, .shaderWrite]
        gAlb = tex(.rgba8Unorm_srgb, rw, rh, usage: rt); gNrm = tex(.rg16Snorm, rw, rh, usage: rt); gMat = tex(.rgba8Unorm, rw, rh, usage: rt); vel = tex(.rg16Float, rw, rh, usage: rt)
        depth = tex(.depth32Float, rw, rh, usage: rt); depthCopy = tex(.depth32Float, rw, rh, usage: rt); ao0 = tex(.r8Unorm, rw, rh); ao1 = tex(.r8Unorm, rw, rh)
        dif = tex(.rgba16Float, rw, rh, usage: rt); spc = tex(.rgba16Float, rw, rh, usage: rt); hdr = tex(.rgba16Float, rw, rh, usage: rtw); hdrCopy = tex(.rgba16Float, rw, rh, usage: rt); react = tex(.r8Unorm, rw, rh, usage: rt)
        vol0 = tex(.rgba16Float, rw / 2, rh / 2); vol1 = tex(.rgba16Float, rw / 2, rh / 2); refl = tex(.rgba16Float, rw / 2, rh / 2, usage: rt); reflD = tex(.depth32Float, rw / 2, rh / 2, usage: .renderTarget)
        up = tex(.rgba16Float, w, h, usage: rtw); mb = tex(.rg11b10Float, w, h); mbT = tex(.rg16Float, w / 32, h / 32); mbN = tex(.rg16Float, w / 32, h / 32)
        bloomD = []; bloomU = []; var bw = w / 4, bh = h / 4
        for _ in 0..<6 { bloomD.append(tex(.rgba16Float, bw, bh)); bloomU.append(tex(.rgba16Float, bw, bh)); bw = max(2, bw / 2); bh = max(2, bh / 2) }
        scaler = nil
        if MTLFXTemporalScalerDescriptor.supportsDevice(device) {
            let d = MTLFXTemporalScalerDescriptor()
            d.inputWidth = rw; d.inputHeight = rh; d.outputWidth = w; d.outputHeight = h; d.colorTextureFormat = .rgba16Float; d.depthTextureFormat = .depth32Float; d.motionTextureFormat = .rg16Float; d.outputTextureFormat = .rgba16Float
            d.isAutoExposureEnabled = true; d.isReactiveMaskTextureEnabled = true; d.reactiveMaskTextureFormat = .r8Unorm
            scaler = d.makeTemporalScaler(device: device)
        }
        shadowViews = (0..<4).map { shadow.makeTextureView(pixelFormat: .depth32Float, textureType: .type2D, levels: 0..<1, slices: $0..<($0 + 1))! }
    }

    // MARK: Visibilité

    private struct Frustum {
        var p: [F4]
        init(_ m: M4, ortho: Bool) {
            let t = m.transpose; let r0 = t.columns.0, r1 = t.columns.1, r2 = t.columns.2, r3 = t.columns.3
            p = [r3 + r0, r3 - r0, r3 + r1, r3 - r1]; p.append(r3 - r2); if ortho { p.removeLast() }
        }
        @inline(__always) func sees(_ lo: F3, _ hi: F3) -> Bool {
            for q in p { let v = F3(q.x > 0 ? hi.x : lo.x, q.y > 0 ? hi.y : lo.y, q.z > 0 ? hi.z : lo.z); if q.x * v.x + q.y * v.y + q.z * v.z + q.w < 0 { return false } }
            return true
        }
    }
    private struct Node { var x: Float; var z: Float; var s: Float; var lo: Float; var hi: Float }
    private func selectNodes(_ c: F2) -> [Node] {
        var out: [Node] = []
        func go(_ l: Int, _ i: Int, _ j: Int) {
            let s = Float(32 << l), x = Float(i) * s - World.farHalf, z = Float(j) * s - World.farHalf
            let dx = max(max(x - c.x, c.x - x - s), 0), dz = max(max(z - c.y, c.y - z - s), 0)
            if l > 0 && (dx * dx + dz * dz).squareRoot() < 3 * s { for a in 0..<2 { for b in 0..<2 { go(l - 1, i * 2 + a, j * 2 + b) } }; return }
            let m = world.mips[l][j * (512 >> l) + i]; out.append(Node(x: x, z: z, s: s, lo: m.x, hi: m.y))
        }
        go(9, 0, 0); return out
    }
    private struct ViewList { var nodes = 0..<0; var tree = [[Range<Int>]](repeating: [0..<0, 0..<0], count: 3); var imp = 0..<0; var rock = [[Range<Int>]](repeating: [0..<0, 0..<0], count: 4) }
    private var nodeN = 0, instN = 0

    /// mode 0 : vue principale, 1 : cascade proche, 2 : cascade lointaine, 3 : miroir
    private func gather(_ f: Frustum, _ nodes: [Node], _ cam: F3, mode: Int, maxDist: Float) -> ViewList {
        var v = ViewList()
        let nb = nodeBuf[slot].contents().bindMemory(to: F4.self, capacity: 12_000), ib = instBuf[slot].contents().bindMemory(to: Instance.self, capacity: 420_000)
        let n0 = nodeN
        for n in nodes where f.sees(F3(n.x, n.lo, n.z), F3(n.x + n.s, n.hi, n.z + n.s)) { if nodeN < 12_000 { nb[nodeN] = F4(n.x, n.z, n.s, 0); nodeN += 1 } }
        v.nodes = n0..<nodeN
        var tl = [[[Instance]]](repeating: [[], []], count: 3), im: [Instance] = [], rl = [[[Instance]]](repeating: [[], []], count: 4)
        let d0: Float = mode == 0 ? 62 : 0, d1: Float = mode == 0 ? 170 : mode == 1 ? 130 : mode == 3 ? 60 : 0
        for c in treeCells {
            let q = F3(max(max(c.lo.x - cam.x, cam.x - c.hi.x), 0), 0, max(max(c.lo.z - cam.z, cam.z - c.hi.z), 0)); if length(q) > maxDist || !f.sees(c.lo, c.hi) { continue }
            for k in c.r { let t = trees[k], dx = t.posScale.x - cam.x, dz = t.posScale.z - cam.z, d = (dx * dx + dz * dz).squareRoot(); if d < d0 { tl[Int(t.rot.w)][0].append(t) } else if d < d1 { tl[Int(t.rot.w)][1].append(t) } else { im.append(t) } }
        }
        if mode != 2 || maxDist < 700 { for c in rockCells {
            let q = F3(max(max(c.lo.x - cam.x, cam.x - c.hi.x), 0), 0, max(max(c.lo.z - cam.z, cam.z - c.hi.z), 0)); if length(q) > 700 || !f.sees(c.lo, c.hi) { continue }
            for k in c.r { let t = rocks[k], dx = t.posScale.x - cam.x, dz = t.posScale.z - cam.z, d = (dx * dx + dz * dz).squareRoot(); if d > t.posScale.w * 300 + 25 { continue }; rl[Int(t.rot.w)][d < 40 * max(1, t.posScale.w) && mode != 2 ? 0 : 1].append(t) }
        } }
        func put(_ a: [Instance]) -> Range<Int> { let s = instN, n = min(a.count, 420_000 - instN); a.withUnsafeBufferPointer { if n > 0 { (ib + s).update(from: $0.baseAddress!, count: n) } }; instN += n; return s..<instN }
        for i in 0..<3 { for l in 0..<2 { v.tree[i][l] = put(tl[i][l]) } }; v.imp = put(im); for i in 0..<4 { for l in 0..<2 { v.rock[i][l] = put(rl[i][l]) } }
        return v
    }

    private func drawScene(_ e: MTLRenderCommandEncoder, _ v: ViewList, _ sfx: String, _ lodCam: F2, objs: Int, cars: [Int]) {
        let ib = instBuf[slot]
        if !v.nodes.isEmpty {
            e.setRenderPipelineState(rp["terrain" + sfx]!); e.setVertexBuffer(nodeBuf[slot], offset: v.nodes.lowerBound * 16, index: 2); var lc = F4(lodCam.x, lodCam.y, 0, 0); e.setVertexBytes(&lc, length: 16, index: 3)
            e.drawIndexedPrimitives(type: .triangle, indexCount: gridCount, indexType: .uint32, indexBuffer: gridIB, indexBufferOffset: 0, instanceCount: v.nodes.count)
        }
        func inst(_ m: GPUMesh, _ r: Range<Int>) { if r.isEmpty { return }; e.setVertexBuffer(m.vb, offset: 0, index: 2); e.setVertexBuffer(ib, offset: r.lowerBound * 32, index: 3); e.drawIndexedPrimitives(type: .triangle, indexCount: m.count, indexType: .uint32, indexBuffer: m.ib, indexBufferOffset: 0, instanceCount: r.count) }
        e.setRenderPipelineState(rp["rock" + sfx]!); for i in 0..<4 { for l in 0..<2 { inst(rockM[i][l], v.rock[i][l]) } }
        e.setRenderPipelineState(rp["mesh" + sfx]!); let fb = frameBuf[slot]
        func obj(_ m: GPUMesh, _ k: Int) { let o = objs + k * 256; e.setVertexBuffer(m.vb, offset: 0, index: 2); e.setVertexBuffer(fb, offset: o, index: 3); if sfx != "S" { e.setFragmentBuffer(fb, offset: o, index: 3) }; e.drawIndexedPrimitives(type: .triangle, indexCount: m.count, indexType: .uint32, indexBuffer: m.ib, indexBufferOffset: 0) }
        for c in cars { let k = c * 6; obj(body, k); obj(parts, k + 1); for i in 0..<4 { obj(wheel, k + 2 + i) } }; obj(props, 24)
        e.setRenderPipelineState(rp["tree" + sfx]!); for i in 0..<3 { for l in 0..<2 { inst(treeM[i][l], v.tree[i][l]) } }
        if !v.imp.isEmpty { e.setRenderPipelineState(rp["imp" + sfx]!); e.setVertexBuffer(ib, offset: v.imp.lowerBound * 32, index: 3); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: v.imp.count) }
    }

    // MARK: Image

    private static func halton(_ i: Int, _ b: Int) -> Float { var f: Float = 1, r: Float = 0, i = i; while i > 0 { f /= Float(b); r += f * Float(i % b); i /= b }; return r }
    var showCar = true
    var profiling = false, passMs: [String: Double] = [:]

    func render(_ s: SceneInput, width: Int, height: Int, to target: MTLTexture?, present: MTLDrawable? = nil, wait: Bool = false) {
        resize(width, height)
        sem.wait()
        let cpu0 = CACurrentMediaTime()
        slot = (slot + 1) % Renderer.inflight; frameIndex += 1; nodeN = 0; instN = 0
        if s.cut { prevVP = nil }
        var cb = queue.makeCommandBuffer()!
        // Mode mesure : chaque passe part dans son propre tampon de commandes pour être chronométrée seule.
        func mark(_ name: String) { guard profiling else { return }; cb.commit(); cb.waitUntilCompleted(); passMs[name, default: 0] += (cb.gpuEndTime - cb.gpuStartTime) * 1000; cb = queue.makeCommandBuffer()! }
        let fb = frameBuf[slot], cam = s.cam, near: Float = 0.12
        let P = perspective(fovY: cam.fov, aspect: Float(width) / Float(height), near: near), V = viewMatrix(right: cam.right, up: cam.up, fwd: cam.fwd, eye: cam.pos)
        let ph = frameIndex % 64 + 1, jx = Renderer.halton(ph, 2) - 0.5, jy = Renderer.halton(ph, 3) - 0.5, useJ = scaler != nil
        let jn = useJ ? F2(2 * jx / Float(rw), -2 * jy / Float(rh)) : F2(0, 0); var PJ = P; PJ.columns.2.x = -jn.x; PJ.columns.2.y = -jn.y
        var u = FrameU()
        u.viewProj = PJ * V; u.viewProjNoJ = P * V; let hist = prevVP != nil; u.prevViewProj = prevVP ?? u.viewProjNoJ; prevVP = u.viewProjNoJ
        u.camPos = F4(cam.pos, s.time); u.camRight = F4(cam.right, jn.x); u.camUp = F4(cam.up, jn.y); u.camFwd = F4(cam.fwd, near); u.sunDir = F4(Renderer.sun, s.dt); u.sunColor = F4(Renderer.sunColor, 1)
        u.res = F4(Float(rw), Float(rh), 1 / Float(rw), 1 / Float(rh)); u.proj = F4(P.columns.0.x, P.columns.1.y, log2(renderScale) - 0.6, 0); u.misc = F4(Float(frameIndex % 4096), 0, 1, 0)
        withUnsafeMutableBytes(of: &u.sh) { b in let p = b.bindMemory(to: F4.self); for i in 0..<9 { p[i] = sh[i] } }
        u.carPos = F4(s.carPos, s.dirt); u.carFwd = F4(s.carFwd, s.brake); u.flags = SIMD4(effects, debugView, look, 0)

        // Cascades d'ombre : sphères englobantes, alignées au texel pour rester stables.
        let splits: [Float] = [near, 13, 46, 160, 540]; var casc = [M4](), zero = F3(0, 1, 0); if abs(Renderer.sun.y) > 0.99 { zero = F3(1, 0, 0) }
        let L = Renderer.sun, lr = normalize(cross(-L, zero)), lu = cross(lr, -L), th = tan(cam.fov / 2), tw = th * Float(width) / Float(height), k2 = th * th + tw * tw
        for i in 0..<4 {
            let n = splits[i], f = splits[i + 1]; var cz = (f + n) / 2 * (1 + k2); if cz > f { cz = f }; let rad = ceil(max(sqrt((f - cz) * (f - cz) + f * f * k2), sqrt((cz - n) * (cz - n) + n * n * k2)) * 8) / 8 * 1.03
            let c = cam.pos + cam.fwd * cz, tx = 2 * rad / Float(Renderer.shadowRes); let x = (dot(c, lr) / tx).rounded() * tx, y = (dot(c, lu) / tx).rounded() * tx, z = dot(c, L), D: Float = 260 + rad * 2.4
            // z = 0 côté soleil, 1 au plus loin
            let m = M4(F4(lr.x / rad, lu.x / rad, -L.x / D, 0), F4(lr.y / rad, lu.y / rad, -L.y / D, 0), F4(lr.z / rad, lu.z / rad, -L.z / D, 0), F4(-x / rad, -y / rad, (z + D * 0.6) / D, 1))
            casc.append(m); let info = F4(2 * rad, D, 1 / Float(Renderer.shadowRes), 0)
            withUnsafeMutableBytes(of: &u.cascade) { $0.bindMemory(to: M4.self)[i] = m }; withUnsafeMutableBytes(of: &u.cascadeInfo) { $0.bindMemory(to: F4.self)[i] = info }
        }
        // Repère miroir du lac
        var ru = u; let flip = F3(1, -1, 1); let Rm = M4(diagonal: F4(1, -1, 1, 1)); ru.viewProj = P * V * Rm; ru.viewProjNoJ = ru.viewProj; ru.prevViewProj = ru.viewProj
        ru.camPos = F4(cam.pos * flip, s.time); ru.camRight = F4(cam.right * flip, 0); ru.camUp = F4(cam.up * flip, 0); ru.camFwd = F4(cam.fwd * flip, near); ru.misc.w = 1; ru.res = F4(Float(refl.width), Float(refl.height), 1 / Float(refl.width), 1 / Float(refl.height)); ru.proj.z = 0.5
        let frameOff = 0, reflOff = 4096, objOff = 8192, cascOff = 16384
        fb.contents().storeBytes(of: u, as: FrameU.self); (fb.contents() + reflOff).storeBytes(of: ru, as: FrameU.self)
        for i in 0..<4 { (fb.contents() + cascOff + i * 256).storeBytes(of: casc[i], as: M4.self) }
        func putObj(_ k: Int, _ m: M4, _ p: M4, _ id: Float, _ c: F3 = F3(0, 0, 0)) { (fb.contents() + objOff + k * 256).storeBytes(of: ObjU(model: m, prev: hist ? p : m, params: F4(id, c.x, c.y, c.z)), as: ObjU.self) }
        // Chaque voiture : caisse, accessoires, quatre roues ; puis sa couleur, sa saleté et ses feux stop.
        func putCar(_ c: Int, _ a: CarPose, _ b: CarPose, _ look: F3) { let k = c * 6; putObj(k, a.body, b.body, 1, look); putObj(k + 1, a.body, b.body, 2, look); for i in 0..<4 { putObj(k + 2 + i, a.wheels[i], b.wheels[i], 3, look) } }
        putCar(0, s.car, s.prevCar, F3(Float(s.slot), s.dirt, s.brake)); putObj(24, matrix_identity_float4x4, matrix_identity_float4x4, 0)
        for (i, o) in s.others.prefix(3).enumerated() { putCar(i + 1, o.pose, o.prev, F3(Float(o.slot), o.dirt, o.brake)) }
        func cars(_ far: Float) -> [Int] { (showCar ? [0] : []) + s.others.prefix(3).indices.filter { length(s.others[$0].pos - cam.pos) < far }.map { $0 + 1 } }

        let cam2 = F2(cam.pos.x, cam.pos.z), nodes = selectNodes(cam2), mainF = Frustum(u.viewProjNoJ, ortho: false)
        let mainV = gather(mainF, nodes, cam.pos, mode: 0, maxDist: 3600)
        let cv = (0..<4).map { gather(Frustum(casc[$0], ortho: true), nodes, cam.pos, mode: $0 < 2 ? 1 : 2, maxDist: [90, 220, 460, 1100][$0]) }
        let lakeD = length(F2(max(abs(cam.pos.x) - 560, 0), max(abs(cam.pos.z + 1200) - 360, 0))), lake = lakeD < 1300 && mainF.sees(F3(-560, -0.5, -1560), F3(560, 0.5, -865)), planar = lake && isOn(.planar)
        let rv = planar ? gather(Frustum(ru.viewProj, ortho: false), nodes, cam.pos, mode: 3, maxDist: 1500) : ViewList()

        func bindCommon(_ e: MTLRenderCommandEncoder, _ off: Int) { e.setVertexBuffer(fb, offset: off, index: 0); e.setFragmentBuffer(fb, offset: off, index: 0); e.setVertexBuffer(texArgs, offset: 0, index: 1); e.setFragmentBuffer(texArgs, offset: 0, index: 1) }
        // 1. Ombres
        for i in 0..<4 {
            let p = MTLRenderPassDescriptor(); p.depthAttachment.texture = shadow; p.depthAttachment.slice = i; p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 1; p.depthAttachment.storeAction = .store
            let e = cb.makeRenderCommandEncoder(descriptor: p)!; bindCommon(e, frameOff); e.setVertexBuffer(fb, offset: cascOff + i * 256, index: 4); e.setDepthStencilState(dsShadow); e.setDepthClipMode(.clamp); e.setDepthBias(0, slopeScale: 1.6, clamp: 0.01)
            drawScene(e, cv[i], "S", cam2, objs: objOff, cars: i < 3 ? cars([40, 90, 220][i]) : []); e.endEncoding()
        }
        mark("ombres")
        // 2. Miroir du lac
        if planar {
            let p = MTLRenderPassDescriptor(); p.colorAttachments[0].texture = refl; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store; p.depthAttachment.texture = reflD; p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 0; p.depthAttachment.storeAction = .dontCare
            let e = cb.makeRenderCommandEncoder(descriptor: p)!; bindCommon(e, reflOff); e.setDepthStencilState(dsWrite); drawScene(e, rv, "F", cam2, objs: objOff, cars: cars(400)); e.setDepthStencilState(dsRead); e.setRenderPipelineState(rp["skyF"]!); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
        }
        mark("miroir")
        // 3. Tampon géométrique
        do {
            let p = MTLRenderPassDescriptor(); for (i, t) in [gAlb!, gNrm!, gMat!, vel!].enumerated() { p.colorAttachments[i].texture = t; p.colorAttachments[i].loadAction = .clear; p.colorAttachments[i].storeAction = .store }
            p.depthAttachment.texture = depth; p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 0; p.depthAttachment.storeAction = .store
            let e = cb.makeRenderCommandEncoder(descriptor: p)!; bindCommon(e, frameOff); e.setDepthStencilState(dsWrite); drawScene(e, mainV, "G", cam2, objs: objOff, cars: cars(900))
            e.setRenderPipelineState(rp["grassG"]!); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 45, instanceCount: 230 * 230)
            e.setDepthStencilState(dsRead); e.setRenderPipelineState(rp["skyG"]!); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
        }
        func comp(_ e: MTLComputeCommandEncoder, _ n: String, _ t: [MTLTexture?], _ size: MTLTexture) { e.setComputePipelineState(cp[n]!); for (i, x) in t.enumerated() { e.setTexture(x, index: i) }; e.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)) }
        mark("g-buffer")
        // 4. Occlusion ambiante
        if isOn(.ao) { let e = cb.makeComputeCommandEncoder()!; e.setBuffer(fb, offset: 0, index: 0); comp(e, "gtao", [ao0, depth, gNrm], ao0); comp(e, "aoBlur", [ao1, ao0, depth], ao1); e.endEncoding() }
        func pass(_ cols: [(MTLTexture, MTLLoadAction)], depth: (MTLTexture, MTLLoadAction)? = nil) -> MTLRenderCommandEncoder {
            let p = MTLRenderPassDescriptor(); for (i, c) in cols.enumerated() { p.colorAttachments[i].texture = c.0; p.colorAttachments[i].loadAction = c.1; p.colorAttachments[i].storeAction = .store }
            if let d = depth { p.depthAttachment.texture = d.0; p.depthAttachment.loadAction = d.1; p.depthAttachment.storeAction = .store }; let e = cb.makeRenderCommandEncoder(descriptor: p)!; bindCommon(e, frameOff); return e
        }
        mark("AO")
        // 5. Éclairage
        do { let e = pass([(dif, .dontCare), (spc, .dontCare)]); e.setRenderPipelineState(rp["light"]!); for (i, t) in [depth!, gAlb!, gNrm!, gMat!, ao1!, shadow!].enumerated() { e.setFragmentTexture(t, index: i) }; e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding() }
        do { let e = cb.makeComputeCommandEncoder()!; e.setBuffer(fb, offset: 0, index: 0); comp(e, "sssCombine", [hdr, dif, spc, depth, gAlb], hdr); e.endEncoding() }
        mark("éclairage")
        // 6. Eau
        if lake {
            let b = cb.makeBlitCommandEncoder()!; b.copy(from: hdr, to: hdrCopy); b.copy(from: depth, to: depthCopy); b.endEncoding()
            let e = pass([(hdr, .load), (vel, .load)], depth: (depth, .load)); e.setDepthStencilState(dsWrite); e.setRenderPipelineState(rp["water"]!); for (i, t) in [hdrCopy!, depthCopy!, refl!, shadow!].enumerated() { e.setFragmentTexture(t, index: i) }; e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6); e.endEncoding()
        }
        mark("eau")
        // 7. Volumes et particules
        let volOn = isOn(.volumetric) && debugView == 0
        if volOn { let e = cb.makeComputeCommandEncoder()!; e.setBuffer(fb, offset: 0, index: 0); e.setBuffer(texArgs, offset: 0, index: 1); comp(e, "volumetric", [vol0, depth, shadow], vol0); comp(e, "volBlur", [vol1, vol0, depth], vol1); e.endEncoding() }
        do {
            let e = pass([(hdr, .load), (react, .clear)])
            if volOn { e.setRenderPipelineState(rp["volApply"]!); e.setFragmentTexture(vol1, index: 0); e.setFragmentTexture(depth, index: 1); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
            if isOn(.particles) && debugView == 0 { let n = particles.write(to: partBuf[slot].contents().bindMemory(to: PartGPU.self, capacity: Particles.maxCount), cam: cam.pos, fwd: cam.fwd)
                if n > 0 { e.setRenderPipelineState(rp["part"]!); e.setVertexBuffer(partBuf[slot], offset: 0, index: 2); e.setVertexTexture(shadow, index: 0); e.setFragmentTexture(depth, index: 0); e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n) } }
            e.endEncoding()
        }
        mark("volumes+particules")
        // 8. Reconstruction temporelle MetalFX
        var color: MTLTexture = hdr
        if let sc = scaler {
            sc.colorTexture = hdr; sc.depthTexture = depth; sc.motionTexture = vel; sc.outputTexture = up; sc.reactiveMaskTexture = react; sc.isDepthReversed = true; sc.motionVectorScaleX = Float(rw); sc.motionVectorScaleY = Float(rh)
            sc.jitterOffsetX = jitterSign * jx; sc.jitterOffsetY = jitterSign * jy; sc.reset = !hist; sc.encode(commandBuffer: cb); color = up
        }
        mark("MetalFX")
        // 9. Flou de mouvement, halo, exposition
        do {
            let e = cb.makeComputeCommandEncoder()!
            if isOn(.motionBlur) && hist && debugView == 0 {
                var m = F4(0.44 * min(1.4, (1 / 60) / max(s.dt, 0.002)), Float(width), Float(height), 36 * Float(height) / 1080); e.setBytes(&m, length: 16, index: 0); e.setBuffer(fb, offset: 0, index: 1)
                comp(e, "mbTile", [mbT, vel], mbT); comp(e, "mbNeighbor", [mbN, mbT], mbN); comp(e, "mbGather", [mb, color, vel, depth, mbN], mb); color = mb
            }
            var src = color
            for i in 0..<6 { var f: Float = i == 0 ? 1 : 0; e.setBytes(&f, length: 4, index: 0); comp(e, "bloomDown", [bloomD[i], src], bloomD[i]); src = bloomD[i] }
            var lo = bloomD[5]; for i in stride(from: 4, through: 0, by: -1) { comp(e, "bloomUp", [bloomU[i], lo, bloomD[i]], bloomU[i]); lo = bloomU[i] }
            var ex = F2(s.dt, hist ? 0 : 1); e.setBuffer(expBuf, offset: 0, index: 0); e.setBytes(&ex, length: 8, index: 1); e.setComputePipelineState(cp["exposure"]!); e.setTexture(bloomD[2], index: 0); e.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1)); e.endEncoding()
        }
        mark("flou+halo")
        // 10. Étalonnage et affichage
        if let target {
            let e = pass([(target, .dontCare)]); e.setRenderPipelineState(rp["final"]!); e.setFragmentTexture(color, index: 0); e.setFragmentTexture(bloomU[0], index: 1); e.setFragmentTexture(lut[Int(look)], index: 2); e.setFragmentBuffer(expBuf, offset: 0, index: 0); e.setFragmentBuffer(fb, offset: 0, index: 1); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3); e.endEncoding()
        }
        if let present { cb.present(present) }
        cb.addCompletedHandler { [weak self] c in
            if let e = c.error { print("GPU:", e.localizedDescription) }
            let ms = (c.gpuEndTime - c.gpuStartTime) * 1000
            DispatchQueue.main.async { if let self { self.gpuMs += (ms - self.gpuMs) * 0.08 } }
            self?.sem.signal()
        }
        cpuMs += ((CACurrentMediaTime() - cpu0) * 1000 - cpuMs) * 0.08
        cb.commit(); if wait { cb.waitUntilCompleted() }
    }
    var exposure: Float { expBuf.contents().load(as: Float.self) }
    var stats: String { "nœuds \(nodeN), instances \(instN), rendu \(rw)x\(rh) -> \(outW)x\(outH)" }
}

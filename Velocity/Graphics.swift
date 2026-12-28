// Graphics.swift — Metal renderer: pipelines, chunk streaming schedule,
// camera, contrails/tracers/flares, dynamic resolution, frame counters.
// Shaders in Shaders.swift; world generation in Streaming.swift.
import Foundation
import Metal
import MetalKit
import simd
import UIKit

struct Uniforms {
    var viewProj: float4x4
    var camPos: SIMD4<Float>
    var sunDir: SIMD4<Float>
    var sunColor: SIMD4<Float>
    var fogColor: SIMD4<Float>
    var params: SIMD4<Float>
    var paletteA: SIMD4<Float>
    var paletteB: SIMD4<Float>
    var worldOrigin: SIMD4<Float> // xy camera world xz (material space)
}
struct JetUniforms {
    var model: float4x4
    var damageA: SIMD4<Float>
    var damageB: SIMD4<Float>
}

private struct GPUChunk {
    var vertexBuffer: MTLBuffer
    var indexBuffer: MTLBuffer
    var indexCount: Int
    var treeBuffer: MTLBuffer?
    var treeCount: Int
    var originX: Double
    var originZ: Double
    var far: Bool
}

public final class Renderer: NSObject, MTKViewDelegate {
    public let game: Game
    public let touch: TouchInput
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private var skyPipeline: MTLRenderPipelineState!
    private var terrainPipeline: MTLRenderPipelineState!
    private var waterPipeline: MTLRenderPipelineState!
    private var jetPipeline: MTLRenderPipelineState!
    private var treePipeline: MTLRenderPipelineState!
    private var ribbonPipeline: MTLRenderPipelineState!
    private var quadPipeline: MTLRenderPipelineState!
    private var depthState: MTLDepthStencilState!
    private var depthNoWrite: MTLDepthStencilState!

    private var chunks: [ChunkKey: GPUChunk] = [:]
    private var pendingKeys: Set<ChunkKey> = []
    private var completed: [ChunkData] = []
    private let completedLock = NSLock()
    private let genQueue = DispatchQueue(label: "velocity.chunkgen",
                                         qos: .userInitiated,
                                         attributes: .concurrent)
    private var lastSeed: UInt64 = 0
    private var lastTheme: TerrainTheme = .alpine
    private var lastPaint: Int = -1

    private var jetVertexBuffer: MTLBuffer?
    private var jetIndexBuffer: MTLBuffer?
    private var jetIndexCount: Int = 0
    private var hostileVertexBuffer: MTLBuffer?
    private var hostileIndexBuffer: MTLBuffer?
    private var treeVertexBuffer: MTLBuffer?
    private var treeIndexBuffer: MTLBuffer?
    private var treeIndexCount: Int = 0

    private var waterVertexBuffer: MTLBuffer?
    private var waterIndexBuffer: MTLBuffer?
    private var waterIndexCount: Int = 0
    private var waterOriginX: Double = 1e18
    private var waterOriginZ: Double = 1e18

    // Contrail history per jet (player + hostiles), wingtip world points.
    private var trails: [Int: [(left: Vec3, right: Vec3, time: Double)]] = [:]

    private let padPoller = PadPoller()
    private var fakePadStep: Int = 0
    private var fakePadTimer: Double = 0
    private var fakePadPrev = RawPad()
    public let fakePadScript: Bool
    public private(set) var padName: String? = nil
    public private(set) var padActive: Bool = false
    public private(set) var lastInput = InputState()
    public var uiEvents = InputEvents()
    private var grassAlbedo: MTLTexture?; private var grassNormal: MTLTexture?
    private var rockAlbedo: MTLTexture?; private var rockNormal: MTLTexture?

    private var lastFrameTime: CFTimeInterval = 0
    private var cameraPos: Vec3 = Vec3(0, 340, 60)
    private var cameraInit: Bool = false
    private var lookYaw: Double = 0
    private var lookPitch: Double = 0

    // Profiling counters (debug overlay).
    public private(set) var frameMs: Double = 0
    public private(set) var frameP95Ms: Double = 0
    private var frameSamples: [Double] = []
    public private(set) var drawCalls: Int = 0
    public private(set) var shaderError: String? = nil
    public private(set) var chunkCount: Int = 0
    public private(set) var renderScale: Double = 1

    public init?(game: Game, touch: TouchInput) {
        self.game = game
        self.touch = touch
        fakePadScript = ProcessInfo.processInfo.arguments.contains("-FakePadScript")
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue() else { return nil }
        device = dev
        queue = q
        super.init()
        buildPipelines()
        loadTextures()
        buildTreeMesh()
        rebuildJetMeshes()
    }

    // MARK: pipelines
    private func buildPipelines() {
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: Shaders.source, options: nil)
        } catch {
            NSLog("Velocity shader compile failed: \(error)")
            shaderError = "Shader compile failed: \(error.localizedDescription)"
            return
        }
        func descriptor(vertex: String, fragment: String,
                        vertexDesc: MTLVertexDescriptor?,
                        blend: Bool, additive: Bool = false)
            -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.vertexDescriptor = vertexDesc
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            d.depthAttachmentPixelFormat = .depth32Float
            if blend {
                let a = d.colorAttachments[0]!
                a.isBlendingEnabled = true
                a.rgbBlendOperation = .add
                a.alphaBlendOperation = .add
                if additive {
                    a.sourceRGBBlendFactor = .one
                    a.destinationRGBBlendFactor = .one
                    a.sourceAlphaBlendFactor = .one
                    a.destinationAlphaBlendFactor = .one
                } else {
                    a.sourceRGBBlendFactor = .sourceAlpha
                    a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    a.sourceAlphaBlendFactor = .one
                    a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        func attr(_ desc: MTLVertexDescriptor, _ i: Int,
                  _ format: MTLVertexFormat, _ offset: Int, _ buffer: Int) {
            desc.attributes[i].format = format
            desc.attributes[i].offset = offset
            desc.attributes[i].bufferIndex = buffer
        }
        // Terrain: pos3 normal3 bake2, stride 32.
        let terrainDesc = MTLVertexDescriptor()
        attr(terrainDesc, 0, .float3, 0, 0)
        attr(terrainDesc, 1, .float3, 12, 0)
        attr(terrainDesc, 2, .float2, 24, 0)
        terrainDesc.layouts[0].stride = 32
        // Water: pos3 alpha, stride 16.
        let waterDesc = MTLVertexDescriptor()
        attr(waterDesc, 0, .float3, 0, 0)
        attr(waterDesc, 1, .float, 12, 0)
        waterDesc.layouts[0].stride = 16
        // Jet: pos3 normal3 color3 matPart2, stride 44.
        let jetDesc = MTLVertexDescriptor()
        attr(jetDesc, 0, .float3, 0, 0)
        attr(jetDesc, 1, .float3, 12, 0)
        attr(jetDesc, 2, .float3, 24, 0)
        attr(jetDesc, 3, .float2, 36, 0)
        jetDesc.layouts[0].stride = 44
        // Tree: mesh pos3 normal3 shade (28) + instance posScale4 rotShade4 (32).
        let treeDesc = MTLVertexDescriptor()
        attr(treeDesc, 0, .float3, 0, 0)
        attr(treeDesc, 1, .float3, 12, 0)
        attr(treeDesc, 2, .float, 24, 0)
        treeDesc.layouts[0].stride = 28
        attr(treeDesc, 3, .float4, 0, 3)
        attr(treeDesc, 4, .float4, 16, 3)
        treeDesc.layouts[3].stride = 32
        treeDesc.layouts[3].stepFunction = .perInstance
        // Ribbon: pos3 alpha, stride 16.
        let ribbonDesc = MTLVertexDescriptor()
        attr(ribbonDesc, 0, .float3, 0, 0)
        attr(ribbonDesc, 1, .float, 12, 0)
        ribbonDesc.layouts[0].stride = 16
        // Quad: pos3 color4 uv2, stride 36.
        let quadDesc = MTLVertexDescriptor()
        attr(quadDesc, 0, .float3, 0, 0)
        attr(quadDesc, 1, .float4, 12, 0)
        attr(quadDesc, 2, .float2, 28, 0)
        quadDesc.layouts[0].stride = 36

        skyPipeline = descriptor(vertex: "skyVertex", fragment: "skyFragment",
                                 vertexDesc: nil, blend: false)
        terrainPipeline = descriptor(vertex: "terrainVertex",
                                     fragment: "terrainFragment",
                                     vertexDesc: terrainDesc, blend: false)
        waterPipeline = descriptor(vertex: "waterVertex",
                                   fragment: "waterFragment",
                                   vertexDesc: waterDesc, blend: true)
        jetPipeline = descriptor(vertex: "jetVertex", fragment: "jetFragment",
                                 vertexDesc: jetDesc, blend: false)
        treePipeline = descriptor(vertex: "treeVertex", fragment: "treeFragment",
                                  vertexDesc: treeDesc, blend: false)
        ribbonPipeline = descriptor(vertex: "ribbonVertex",
                                    fragment: "ribbonFragment",
                                    vertexDesc: ribbonDesc, blend: true)
        quadPipeline = descriptor(vertex: "quadVertex", fragment: "quadFragment",
                                  vertexDesc: quadDesc, blend: true, additive: true)

        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .less
        ds.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: ds)
        ds.isDepthWriteEnabled = false
        depthNoWrite = device.makeDepthStencilState(descriptor: ds)
    }

    /// CC0 textures (ambientCG Grass001 / Rock030, see
    /// Velocity/Textures/LICENSE.txt). Albedo alpha = height,
    /// normal alpha = roughness. Missing files degrade to procedural.
    private func loadTextures() {
        let loader = MTKTextureLoader(device: device)
        func tex(_ name: String, srgb: Bool) -> MTLTexture? {
            guard let url = Bundle.main.url(forResource: name,
                                            withExtension: "png") else {
                NSLog("Velocity texture missing: \(name)"); return nil
            }
            return try? loader.newTexture(
                URL: url, options: [.SRGB: srgb,
                                    .generateMipmaps: true,
                                    .textureUsage: MTLTextureUsage.shaderRead.rawValue])
        }
        grassAlbedo = tex("grass-albedo", srgb: true)
        grassNormal = tex("grass-normal", srgb: false)
        rockAlbedo = tex("rock-albedo", srgb: true)
        rockNormal = tex("rock-normal", srgb: false)
    }
    private func makeBuffer<T>(_ array: [T]) -> MTLBuffer? {
        if array.isEmpty { return nil }
        return array.withUnsafeBytes { raw in
            device.makeBuffer(bytes: raw.baseAddress!,
                              length: raw.count, options: .storageModeShared)
        }
    }

    private func rebuildJetMeshes() {
        let paint = PaintScheme.all[min(max(game.profile.selectedPaint, 0),
                                        PaintScheme.all.count - 1)]
        let mesh = AircraftMesh.build(paint: paint)
        // Flatten JetVertex structs (11 floats each, stride 44).
        var flat: [Float] = []
        flat.reserveCapacity(mesh.vertices.count * 11)
        for v in mesh.vertices {
            flat += [v.px, v.py, v.pz, v.nx, v.ny, v.nz,
                     v.r, v.g, v.b, v.material, v.part]
        }
        jetVertexBuffer = makeBuffer(flat)
        jetIndexBuffer = makeBuffer(mesh.indices)
        jetIndexCount = mesh.indices.count
        // Hostiles: dark scheme.
        let hostilePaint = PaintScheme(
            id: 99, name: "Hostile", body: (0.22, 0.23, 0.26),
            accent: (0.8, 0.12, 0.12), unlockLevel: 0)
        let hm = AircraftMesh.build(paint: hostilePaint)
        var hflat: [Float] = []
        for v in hm.vertices {
            hflat += [v.px, v.py, v.pz, v.nx, v.ny, v.nz,
                      v.r, v.g, v.b, v.material, v.part]
        }
        hostileVertexBuffer = makeBuffer(hflat)
        hostileIndexBuffer = makeBuffer(hm.indices)
        lastPaint = game.profile.selectedPaint
    }

    private func buildTreeMesh() {
        // Pine: trunk + two cones, 7 sides. pos3 normal3 shade.
        var verts: [Float] = []
        var idx: [UInt32] = []
        func tri(_ a: Vec3f, _ b: Vec3f, _ c: Vec3f, _ shade: Float) {
            let n = simd_normalize(simd_cross(b - a, c - a))
            let base = UInt32(verts.count / 7)
            for p in [a, b, c] {
                verts += [p.x, p.y, p.z, n.x, n.y, n.z, shade]
            }
            idx += [base, base + 1, base + 2]
        }
        let sides = 7
        // Trunk (dark, shade 0).
        for i in 0..<sides {
            let a0 = Float(i) / Float(sides) * 2 * Float.pi
            let a1 = Float(i + 1) / Float(sides) * 2 * Float.pi
            let r: Float = 0.32
            tri(Vec3f(cos(a0) * r, 0, sin(a0) * r),
                Vec3f(cos(a1) * r, 0, sin(a1) * r),
                Vec3f(cos(a1) * r, 3.2, sin(a1) * r), 0.05)
            tri(Vec3f(cos(a0) * r, 0, sin(a0) * r),
                Vec3f(cos(a1) * r, 3.2, sin(a1) * r),
                Vec3f(cos(a0) * r, 3.2, sin(a0) * r), 0.05)
        }
        // Two foliage cones.
        let cones: [(Float, Float, Float, Float)] = [
            (2.4, 2.6, 8.6, 0.35),   // baseY, radius, topY, shade
            (6.2, 1.8, 12.4, 0.75),
        ]
        for cone in cones {
            for i in 0..<sides {
                let a0 = Float(i) / Float(sides) * 2 * Float.pi
                let a1 = Float(i + 1) / Float(sides) * 2 * Float.pi
                tri(Vec3f(cos(a0) * cone.1, cone.0, sin(a0) * cone.1),
                    Vec3f(cos(a1) * cone.1, cone.0, sin(a1) * cone.1),
                    Vec3f(0, cone.2, 0), cone.3)
            }
        }
        treeVertexBuffer = makeBuffer(verts)
        treeIndexBuffer = makeBuffer(idx)
        treeIndexCount = idx.count
    }

    // MARK: MTKViewDelegate
    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        var dt = lastFrameTime == 0 ? 1.0 / 60 : now - lastFrameTime
        lastFrameTime = now
        dt = min(max(dt, 0.001), 0.1)
        frameMs = frameMs * 0.92 + dt * 1000 * 0.08
        frameSamples.append(dt * 1000)
        if frameSamples.count > 240 { frameSamples.removeFirst() }
        if frameSamples.count >= 60 {
            let sorted = frameSamples.sorted()
            frameP95Ms = sorted[Int(Double(sorted.count) * 0.95) - 1]
        }
        updateRenderScale(view: view)

        // Input: pad (or fake-pad script) + touch, strongest wins.
        var input = touch.state
        if fakePadScript {
            fakePadTimer += dt
            if fakePadTimer > 0.7 {
                fakePadTimer = 0
                fakePadStep += 1
                NSLog("FAKEPAD step \(fakePadStep % FakePadScript.stepNames.count) " +
                      FakePadScript.stepNames[fakePadStep % FakePadScript.stepNames.count])
            }
            let raw = FakePadScript.rawPad(step: fakePadStep)
            let mapped = ControlMapping.mapPad(raw, previous: fakePadPrev,
                                               settings: game.settings.controls)
            fakePadPrev = raw
            input = ControlMapping.combine(mapped, input)
            padActive = true
            padName = "FakePad"
        } else if let pad = padPoller.poll(settings: game.settings.controls) {
            input = ControlMapping.combine(pad, input)
            padName = padPoller.connectedName
            padActive = pad.anyActivity || padActive && touch.stickActive == false
            if touch.stickActive { padActive = false }
        } else {
            padName = nil
            padActive = false
        }
        // Edge inputs from touch buttons are consumed once.
        touch.state.flarePressed = false
        touch.state.cameraPressed = false
        touch.state.pausePressed = false
        touch.state.confirmPressed = false
        touch.state.backPressed = false

        lastInput = input
        uiEvents.latch(input)
        game.update(dt: dt, input: input)
        if game.profile.selectedPaint != lastPaint { rebuildJetMeshes() }

        // Camera.
        let cam = computeCamera(dt: dt, input: input)
        scheduleStreaming(center: game.flight.position)
        uploadCompletedChunks()
        maybeRebuildWater(center: game.flight.position)
        updateTrails()

        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        drawCalls = 0
        render(enc: enc, view: view, cam: cam)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }

    private func updateRenderScale(view: MTKView) {
        let quality = game.settings.quality
        let target: Double
        switch quality {
        case 1: target = 1.0
        case 2: target = 0.85
        case 3: target = 0.65
        default:
            // Auto: silent dynamic resolution from frame time.
            if frameP95Ms > 15.5 && renderScale > 0.55 {
                renderScale = max(0.55, renderScale - 0.02)
            } else if frameP95Ms < 9.5 && frameP95Ms > 0 && renderScale < 1 {
                renderScale = min(1, renderScale + 0.01)
            }
            target = renderScale
        }
        if quality != 0 { renderScale = target }
        let native = UIScreen.main.nativeScale
        let desired = native * CGFloat(target)
        if abs(view.contentScaleFactor - desired) > 0.02 {
            view.contentScaleFactor = desired
        }
    }

    // MARK: camera
    private struct Camera {
        var position: Vec3
        var right: Vec3
        var up: Vec3
        var back: Vec3
        var fovY: Double
    }
    private func computeCamera(dt: Double, input: InputState) -> Camera {
        let jet = game.flight
        // Right-stick look offsets ease back to centre.
        lookYaw += (input.lookX * 1.9 - lookYaw) * min(1, dt * 5)
        lookPitch += (-input.lookY * 0.85 - lookPitch) * min(1, dt * 5)
        var pos: Vec3
        var lookTarget: Vec3
        var upHint = Vec3(0, 1, 0)
        switch game.phase {
        case .menu:
            pos = jet.position - jet.forward * 42 + Vec3(14, 11, 0)
            lookTarget = jet.position + jet.forward * 240
        case .flying, .paused, .roundEnd:
            if game.cameraMode == .cockpit && game.phase == .flying {
                let eyeLocal = Vec3f(0, 1.12, -2.7)
                pos = jet.position + vec3d(jet.orientation.act(eyeLocal))
                lookTarget = pos + jet.forward * 300 +
                    jet.right * lookYaw * 160 + jet.up * lookPitch * 120
                upHint = jet.up
                cameraPos = pos
                cameraInit = true
            } else {
                let dist = 27.0 + jet.speed * 0.012
                let desired = jet.position - jet.forward * dist +
                    jet.up * 7.5 + jet.right * lookYaw * -14
                if !cameraInit {
                    cameraPos = desired
                    cameraInit = true
                } else {
                    let k = 1 - exp(-dt * 4.6)
                    cameraPos += (desired - cameraPos) * k
                }
                pos = cameraPos
                // Never clip into terrain.
                let ground = Terrain.height(game.terrainParams, pos.x, pos.z)
                if pos.y < ground + 3 { pos.y = ground + 3 }
                lookTarget = jet.position + jet.forward * 85 +
                    jet.right * lookYaw * 60 + Vec3(0, lookPitch * 40, 0)
                upHint = Vec3(0, 1, 0)
            }
        }
        // Shake (damage/stall), reduced-motion aware.
        if game.shake > 0.01 && !game.settings.reduceMotion {
            let t = game.time * 47
            pos += Vec3(sin(t) * 0.35, cos(t * 1.31) * 0.3, sin(t * 0.77) * 0.2) *
                game.shake
        }
        if game.flight.stalling && game.phase == .flying &&
           !game.settings.reduceMotion {
            let t = game.time * 31
            pos += Vec3(sin(t) * 0.16, cos(t * 1.7) * 0.14, 0)
        }
        let back = normalizedd(pos - lookTarget)
        var right = crossd(upHint, back)
        if lengthd(right) < 0.001 { right = Vec3(1, 0, 0) }
        right = normalizedd(right)
        let up = crossd(back, right)
        let speedFrac = jet.speed / game.spec.baselineMaxSpeed
        var fov = game.settings.fov + clampd((speedFrac - 0.8) * 14, 0, 16)
        if game.cameraMode == .cockpit { fov = game.settings.fov + 4 }
        return Camera(position: pos, right: right, up: up, back: back, fovY: fov)
    }

    private func viewMatrix(_ cam: Camera) -> float4x4 {
        // Eye at (0, camY, 0): world xz are camera-relative, y absolute.
        let eye = Vec3(0, cam.position.y, 0)
        return float4x4(columns: (
            SIMD4<Float>(Float(cam.right.x), Float(cam.up.x), Float(cam.back.x), 0),
            SIMD4<Float>(Float(cam.right.y), Float(cam.up.y), Float(cam.back.y), 0),
            SIMD4<Float>(Float(cam.right.z), Float(cam.up.z), Float(cam.back.z), 0),
            SIMD4<Float>(Float(-dotd(cam.right, eye)),
                         Float(-dotd(cam.up, eye)),
                         Float(-dotd(cam.back, eye)), 1)))
    }
    private func projectionMatrix(fovYDegrees: Double, aspect: Double) -> float4x4 {
        let f = 1.0 / tan(fovYDegrees * Double.pi / 360)
        let near = 1.2, far = 30000.0
        let a = Float(f / aspect)
        let b = Float(f)
        let c = Float(far / (near - far))
        let d = Float(near * far / (near - far))
        return float4x4(columns: (
            SIMD4<Float>(a, 0, 0, 0),
            SIMD4<Float>(0, b, 0, 0),
            SIMD4<Float>(0, 0, c, -1),
            SIMD4<Float>(0, 0, d, 0)))
    }
    private func modelMatrix(position: Vec3, cam: Camera,
                             orientation: simd_quatf) -> float4x4 {
        let rot = float3x3(orientation)
        let t = SIMD3<Float>(Float(position.x - cam.position.x),
                             Float(position.y),
                             Float(position.z - cam.position.z))
        return float4x4(columns: (
            SIMD4<Float>(rot.columns.0, 0),
            SIMD4<Float>(rot.columns.1, 0),
            SIMD4<Float>(rot.columns.2, 0),
            SIMD4<Float>(t, 1)))
    }
    private func translationMatrix(x: Double, z: Double, cam: Camera) -> float4x4 {
        return float4x4(columns: (
            SIMD4<Float>(1, 0, 0, 0), SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(Float(x - cam.position.x), 0,
                         Float(z - cam.position.z), 1)))
    }

    // MARK: streaming schedule
    private func scheduleStreaming(center: Vec3) {
        if game.seed != lastSeed || game.terrainParams.theme != lastTheme {
            chunks.removeAll()
            pendingKeys.removeAll()
            trails.removeAll()
            waterOriginX = 1e18
            lastSeed = game.seed
            lastTheme = game.terrainParams.theme
            cameraInit = false
        }
        let params = game.terrainParams
        let fwd = game.flight.forward
        var wanted: [(key: ChunkKey, priority: Double)] = []
        // Near ring.
        let nearR = Int(Streaming.nearRadius / Streaming.nearSize)
        let ck = Streaming.key(forX: center.x, z: center.z, far: false)
        for dz in -nearR...nearR {
            for dx in -nearR...nearR {
                let key = ChunkKey(ix: ck.ix + Int64(dx), iz: ck.iz + Int64(dz),
                                   far: false)
                let cx = (Double(key.ix) + 0.5) * Streaming.nearSize
                let cz = (Double(key.iz) + 0.5) * Streaming.nearSize
                let d = hypot(cx - center.x, cz - center.z)
                if d > Streaming.nearRadius + Streaming.nearSize { continue }
                // Ahead-of-heading priority (fast turns must not pop in).
                let ahead = d > 1 ? ((cx - center.x) * fwd.x +
                                     (cz - center.z) * fwd.z) / d : 0
                let priority = d * (ahead > 0.3 ? 0.42 : (ahead < -0.3 ? 1.9 : 1))
                wanted.append((key, priority))
            }
        }
        // Far ring.
        let farR = Int(Streaming.farRadius / Streaming.farSize)
        let fk = Streaming.key(forX: center.x, z: center.z, far: true)
        for dz in -farR...farR {
            for dx in -farR...farR {
                let key = ChunkKey(ix: fk.ix + Int64(dx), iz: fk.iz + Int64(dz),
                                   far: true)
                let cx = (Double(key.ix) + 0.5) * Streaming.farSize
                let cz = (Double(key.iz) + 0.5) * Streaming.farSize
                let d = hypot(cx - center.x, cz - center.z)
                if d > Streaming.farRadius { continue }
                wanted.append((key, d * 0.55 + 900))
            }
        }
        // Evict far-away chunks with hysteresis.
        let wantedSet = Set(wanted.map { $0.key })
        chunks = chunks.filter { entry in
            if wantedSet.contains(entry.key) { return true }
            let d = hypot(entry.value.originX - center.x,
                          entry.value.originZ - center.z)
            return d < (entry.key.far ? Streaming.farRadius * 1.25
                                      : Streaming.nearRadius * 1.45)
        }
        chunkCount = chunks.count
        // Queue missing, most urgent first, bounded in-flight.
        let missing = wanted.filter {
            chunks[$0.key] == nil && !pendingKeys.contains($0.key)
        }.sorted { $0.priority < $1.priority }
        let treeDensity = params.theme.forestDensity *
            (game.settings.quality == 3 ? 0.55 : 1.0)
        for item in missing.prefix(max(0, 6 - pendingKeys.count)) {
            pendingKeys.insert(item.key)
            let key = item.key
            genQueue.async { [weak self] in
                let data = Streaming.generate(params: params, key: key,
                                              treeDensity: treeDensity)
                guard let self = self else { return }
                self.completedLock.lock()
                self.completed.append(data)
                self.completedLock.unlock()
            }
        }
    }

    private func uploadCompletedChunks() {
        completedLock.lock()
        let ready = completed
        completed.removeAll()
        completedLock.unlock()
        // Budget uploads per frame to protect frame time.
        var uploaded = 0
        for data in ready {
            pendingKeys.remove(data.key)
            if data.key.far == false || true {
                guard let vb = makeBuffer(data.vertices),
                      let ib = makeBuffer(data.indices) else { continue }
                var treeBuffer: MTLBuffer? = nil
                if data.treeCount > 0 {
                    // Expand to instance format posScale4 + rotShade4.
                    var inst: [Float] = []
                    inst.reserveCapacity(data.treeCount * 8)
                    for i in 0..<data.treeCount {
                        let b = i * 6
                        inst += [data.trees[b], data.trees[b + 1],
                                 data.trees[b + 2], data.trees[b + 3],
                                 data.trees[b + 4], data.trees[b + 5], 0, 0]
                    }
                    treeBuffer = makeBuffer(inst)
                }
                chunks[data.key] = GPUChunk(
                    vertexBuffer: vb, indexBuffer: ib,
                    indexCount: data.indices.count,
                    treeBuffer: treeBuffer, treeCount: data.treeCount,
                    originX: data.originX, originZ: data.originZ,
                    far: data.key.far)
                uploaded += 1
                if uploaded >= 4 {
                    // Re-queue the rest for next frame.
                    completedLock.lock()
                    completed.append(contentsOf: ready.dropFirst(
                        ready.firstIndex(where: { $0.key == data.key })! + 1))
                    completedLock.unlock()
                    break
                }
            }
        }
    }

    private func maybeRebuildWater(center: Vec3) {
        let snap = 200.0
        let ox = floor(center.x / snap) * snap - 1900
        let oz = floor(center.z / snap) * snap - 1900
        if abs(ox - waterOriginX) < 1 && abs(oz - waterOriginZ) < 1 &&
           waterVertexBuffer != nil { return }
        waterOriginX = ox; waterOriginZ = oz
        let n = 49
        let size = 3800.0
        let step = size / Double(n - 1)
        let waterY = Float(game.terrainParams.theme.waterLevel)
        var verts: [Float] = []
        for j in 0..<n {
            for i in 0..<n {
                let wx = ox + Double(i) * step
                let wz = oz + Double(j) * step
                let h = Terrain.height(game.terrainParams, wx, wz)
                let depth = game.terrainParams.theme.waterLevel - h
                let alpha = Float(clampd(depth / 16, 0, 1))
                verts += [Float(Double(i) * step), waterY,
                          Float(Double(j) * step), alpha]
            }
        }
        var idx: [UInt32] = []
        for j in 0..<(n - 1) {
            for i in 0..<(n - 1) {
                let a = UInt32(j * n + i)
                idx += [a, a + UInt32(n), a + 1, a + 1, a + UInt32(n),
                        a + UInt32(n) + 1]
            }
        }
        waterVertexBuffer = makeBuffer(verts)
        waterIndexBuffer = makeBuffer(idx)
        waterIndexCount = idx.count
    }

    private func updateTrails() {
        func record(id: Int, pos: Vec3, orientation: simd_quatf, active: Bool) {
            if !active { trails[id] = nil; return }
            let left = pos + vec3d(orientation.act(AircraftMesh.leftWingtip))
            let right = pos + vec3d(orientation.act(AircraftMesh.rightWingtip))
            var list = trails[id] ?? []
            if let last = list.last,
               lengthd(left - last.left) < 7 {
                // still append at lower rate via time check below
                if game.time - last.time < 0.05 { trails[id] = list; return }
            }
            list.append((left, right, game.time))
            list.removeAll { game.time - $0.time > 2.6 }
            if list.count > 110 { list.removeFirst(list.count - 110) }
            trails[id] = list
        }
        let flying = game.phase == .flying || game.phase == .menu
        record(id: 0, pos: game.flight.position,
               orientation: game.flight.orientation,
               active: flying && game.flight.speed > 150)
        for h in game.hostiles.hostiles {
            record(id: h.id, pos: h.position, orientation: h.orientation,
                   active: true)
        }
    }

    // MARK: render
    private func render(enc: MTLRenderCommandEncoder, view: MTKView, cam: Camera) {
        let size = view.drawableSize
        let aspect = Double(size.width) / max(1, Double(size.height))
        let proj = projectionMatrix(fovYDegrees: cam.fovY, aspect: aspect)
        let viewM = viewMatrix(cam)
        let viewProj = proj * viewM
        let theme = game.terrainParams.theme
        var uniforms = Uniforms(
            viewProj: viewProj,
            camPos: SIMD4<Float>(0, Float(cam.position.y), 0, Float(game.time)),
            sunDir: SIMD4<Float>(vec3f(Streaming.sunDirection), 0),
            sunColor: SIMD4<Float>(1.0, 0.88, 0.72, 1.55),
            fogColor: SIMD4<Float>(0.62, 0.72, 0.85, 0.000105),
            params: SIMD4<Float>(Float(theme.snowline), Float(theme.rawValue),
                                 Float(theme.waterLevel), 1.12),
            paletteA: paletteA(theme),
            paletteB: paletteB(theme),
            worldOrigin: SIMD4<Float>(Float(cam.position.x),
                                      Float(cam.position.z), 0, 0))

        // Sky.
        if let sky = skyPipeline {
            enc.setRenderPipelineState(sky)
            enc.setDepthStencilState(depthNoWrite)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride,
                               index: 1)
            var invVP = simd_inverse(proj * viewRotationOnly(cam))
            enc.setVertexBytes(&invVP, length: MemoryLayout<float4x4>.stride,
                               index: 2)
            enc.setFragmentBytes(&uniforms,
                                 length: MemoryLayout<Uniforms>.stride,
                                 index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            drawCalls += 1
        }
        enc.setDepthStencilState(depthState)

        // Terrain far then near.
        if let pipe = terrainPipeline {
            enc.setRenderPipelineState(pipe)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride,
                               index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride,
                                 index: 1)
            if let t = grassAlbedo { enc.setFragmentTexture(t, index: 0) }
            if let t = grassNormal { enc.setFragmentTexture(t, index: 1) }
            if let t = rockAlbedo { enc.setFragmentTexture(t, index: 2) }
            if let t = rockNormal { enc.setFragmentTexture(t, index: 3) }
            let sorted = chunks.values.sorted { a, b in
                if a.far != b.far { return a.far }
                return hypot(a.originX - cam.position.x, a.originZ - cam.position.z) >
                       hypot(b.originX - cam.position.x, b.originZ - cam.position.z)
            }
            for chunk in sorted {
                var model = translationMatrix(x: chunk.originX, z: chunk.originZ,
                                              cam: cam)
                enc.setVertexBuffer(chunk.vertexBuffer, offset: 0, index: 0)
                enc.setVertexBytes(&model, length: MemoryLayout<float4x4>.stride,
                                   index: 2)
                enc.drawIndexedPrimitives(
                    type: .triangle, indexCount: chunk.indexCount,
                    indexType: .uint32, indexBuffer: chunk.indexBuffer,
                    indexBufferOffset: 0)
                drawCalls += 1
            }
            // Trees.
            if let treePipe = treePipeline,
               let tvb = treeVertexBuffer, let tib = treeIndexBuffer {
                enc.setRenderPipelineState(treePipe)
                enc.setVertexBytes(&uniforms,
                                   length: MemoryLayout<Uniforms>.stride, index: 1)
                enc.setFragmentBytes(&uniforms,
                                     length: MemoryLayout<Uniforms>.stride, index: 1)
                enc.setVertexBuffer(tvb, offset: 0, index: 0)
                var offset = SIMD4<Float>(Float(-cam.position.x), 0,
                                          Float(-cam.position.z), 0)
                enc.setVertexBytes(&offset, length: MemoryLayout<SIMD4<Float>>.stride,
                                   index: 2)
                for chunk in sorted where !chunk.far {
                    guard let tb = chunk.treeBuffer, chunk.treeCount > 0 else {
                        continue
                    }
                    let d = hypot(chunk.originX + 320 - cam.position.x,
                                  chunk.originZ + 320 - cam.position.z)
                    if d > Streaming.treeRadius + 500 { continue }
                    enc.setVertexBuffer(tb, offset: 0, index: 3)
                    enc.drawIndexedPrimitives(
                        type: .triangle, indexCount: treeIndexCount,
                        indexType: .uint32, indexBuffer: tib,
                        indexBufferOffset: 0, instanceCount: chunk.treeCount)
                    drawCalls += 1
                }
            }
        }

        // Water (transparent, depth test, no write).
        if let pipe = waterPipeline, let vb = waterVertexBuffer,
           let ib = waterIndexBuffer {
            enc.setRenderPipelineState(pipe)
            enc.setDepthStencilState(depthNoWrite)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride,
                               index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride,
                                 index: 1)
            var model = translationMatrix(x: waterOriginX, z: waterOriginZ, cam: cam)
            enc.setVertexBuffer(vb, offset: 0, index: 0)
            enc.setVertexBytes(&model, length: MemoryLayout<float4x4>.stride,
                               index: 2)
            enc.drawIndexedPrimitives(type: .triangle,
                                      indexCount: waterIndexCount,
                                      indexType: .uint32, indexBuffer: ib,
                                      indexBufferOffset: 0)
            drawCalls += 1
            enc.setDepthStencilState(depthState)
        }

        // Jets.
        if let pipe = jetPipeline {
            enc.setRenderPipelineState(pipe)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride,
                               index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride,
                                 index: 1)
            // Player (hidden only if round ended in crash? keep visible).
            if let vb = jetVertexBuffer, let ib = jetIndexBuffer {
                var ju = JetUniforms(
                    model: modelMatrix(position: game.flight.position, cam: cam,
                                       orientation: game.flight.orientation),
                    damageA: damageVecA(game.flight.damage),
                    damageB: damageVecB(game.flight.damage,
                                        glow: Float(game.flight.engineSpool)))
                enc.setVertexBuffer(vb, offset: 0, index: 0)
                enc.setVertexBytes(&ju, length: MemoryLayout<JetUniforms>.stride,
                                   index: 2)
                enc.setFragmentBytes(&ju, length: MemoryLayout<JetUniforms>.stride,
                                     index: 2)
                enc.drawIndexedPrimitives(type: .triangle,
                                          indexCount: jetIndexCount,
                                          indexType: .uint32, indexBuffer: ib,
                                          indexBufferOffset: 0)
                drawCalls += 1
            }
            if let vb = hostileVertexBuffer, let ib = hostileIndexBuffer {
                enc.setVertexBuffer(vb, offset: 0, index: 0)
                for h in game.hostiles.hostiles {
                    var ju = JetUniforms(
                        model: modelMatrix(position: h.position, cam: cam,
                                           orientation: h.orientation),
                        damageA: SIMD4<Float>(1, 1, 1, 1),
                        damageB: SIMD4<Float>(1, 1, 1, 0.8))
                    enc.setVertexBytes(&ju,
                                       length: MemoryLayout<JetUniforms>.stride,
                                       index: 2)
                    enc.setFragmentBytes(&ju,
                                         length: MemoryLayout<JetUniforms>.stride,
                                         index: 2)
                    enc.drawIndexedPrimitives(type: .triangle,
                                              indexCount: jetIndexCount,
                                              indexType: .uint32, indexBuffer: ib,
                                              indexBufferOffset: 0)
                    drawCalls += 1
                }
            }
        }

        // Contrails.
        drawRibbons(enc: enc, uniforms: &uniforms, cam: cam)
        // Tracers + flares + exhaust glow.
        drawQuads(enc: enc, uniforms: &uniforms, cam: cam)
    }

    private func viewRotationOnly(_ cam: Camera) -> float4x4 {
        return float4x4(columns: (
            SIMD4<Float>(Float(cam.right.x), Float(cam.up.x), Float(cam.back.x), 0),
            SIMD4<Float>(Float(cam.right.y), Float(cam.up.y), Float(cam.back.y), 0),
            SIMD4<Float>(Float(cam.right.z), Float(cam.up.z), Float(cam.back.z), 0),
            SIMD4<Float>(0, 0, 0, 1)))
    }
    private func paletteA(_ theme: TerrainTheme) -> SIMD4<Float> {
        switch theme {
        case .alpine: return SIMD4<Float>(0.16, 0.30, 0.10, 0.85)
        case .forested: return SIMD4<Float>(0.11, 0.26, 0.08, 1.0)
        case .coastal: return SIMD4<Float>(0.24, 0.34, 0.13, 0.6)
        case .arid: return SIMD4<Float>(0.48, 0.34, 0.18, 0.08)
        }
    }
    private func paletteB(_ theme: TerrainTheme) -> SIMD4<Float> {
        switch theme {
        case .alpine: return SIMD4<Float>(0.36, 0.34, 0.33, 1)
        case .forested: return SIMD4<Float>(0.30, 0.29, 0.27, 1)
        case .coastal: return SIMD4<Float>(0.42, 0.38, 0.33, 1)
        case .arid: return SIMD4<Float>(0.55, 0.36, 0.22, 1)
        }
    }
    private func damageVecA(_ d: DamageState) -> SIMD4<Float> {
        return SIMD4<Float>(Float(d.part(.leftWing)), Float(d.part(.rightWing)),
                            Float(d.part(.leftStabilizer)),
                            Float(d.part(.rightStabilizer)))
    }
    private func damageVecB(_ d: DamageState, glow: Float) -> SIMD4<Float> {
        return SIMD4<Float>(Float(d.part(.verticalStabilizer)),
                            Float(d.part(.engine)), Float(d.part(.fuselage)),
                            glow)
    }

    private func drawRibbons(enc: MTLRenderCommandEncoder,
                             uniforms: inout Uniforms, cam: Camera) {
        guard let pipe = ribbonPipeline else { return }
        var verts: [Float] = []
        var idx: [UInt32] = []
        for (_, list) in trails {
            if list.count < 2 { continue }
            for side in 0..<2 {
                let baseStart = UInt32(verts.count / 4)
                for (i, pt) in list.enumerated() {
                    let p = side == 0 ? pt.left : pt.right
                    let age = game.time - pt.time
                    let alpha = Float(clampd(0.34 * (1 - age / 2.6), 0, 0.34))
                    let width = 0.55 + age * 2.6
                    // Camera-facing ribbon width.
                    let toCam = normalizedd(cam.position - p)
                    let tangent: Vec3
                    if i + 1 < list.count {
                        let np = side == 0 ? list[i + 1].left : list[i + 1].right
                        tangent = normalizedd(p - np)
                    } else {
                        tangent = game.flight.forward
                    }
                    var sideVec = crossd(tangent, toCam)
                    if lengthd(sideVec) < 0.01 { sideVec = Vec3(1, 0, 0) }
                    sideVec = normalizedd(sideVec) * width
                    let a = p + sideVec
                    let b = p - sideVec
                    verts += [Float(a.x - cam.position.x), Float(a.y),
                              Float(a.z - cam.position.z), alpha]
                    verts += [Float(b.x - cam.position.x), Float(b.y),
                              Float(b.z - cam.position.z), alpha]
                    if i > 0 {
                        let base = baseStart + UInt32((i - 1) * 2)
                        idx += [base, base + 1, base + 2,
                                base + 1, base + 3, base + 2]
                    }
                }
            }
        }
        if verts.isEmpty { return }
        guard let vb = makeBuffer(verts), let ib = makeBuffer(idx) else { return }
        enc.setRenderPipelineState(pipe)
        enc.setDepthStencilState(depthNoWrite)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride,
                           index: 1)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride,
                             index: 1)
        enc.setVertexBuffer(vb, offset: 0, index: 0)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: idx.count,
                                  indexType: .uint32, indexBuffer: ib,
                                  indexBufferOffset: 0)
        drawCalls += 1
        enc.setDepthStencilState(depthState)
    }

    private func drawQuads(enc: MTLRenderCommandEncoder,
                           uniforms: inout Uniforms, cam: Camera) {
        guard let pipe = quadPipeline else { return }
        var verts: [Float] = []
        var idx: [UInt32] = []
        func quad(center: Vec3, size: Double,
                  color: (Float, Float, Float, Float)) {
            let base = UInt32(verts.count / 9)
            let corners: [(Double, Double)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
            for c in corners {
                let p = center + cam.right * (c.0 * size) + cam.up * (c.1 * size)
                verts += [Float(p.x - cam.position.x), Float(p.y),
                          Float(p.z - cam.position.z),
                          color.0, color.1, color.2, color.3,
                          Float(c.0), Float(c.1)]
            }
            idx += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        // Tracers: elongated glow along velocity (two quads).
        for pr in game.hostiles.projectiles {
            quad(center: pr.position, size: 1.5,
                 color: (1.0, 0.55, 0.15, 0.95))
            quad(center: pr.position - normalizedd(pr.velocity) * 9, size: 1.0,
                 color: (1.0, 0.35, 0.08, 0.5))
        }
        // Flares.
        for f in game.hostiles.flares {
            let flicker = 0.75 + 0.25 * sin(game.time * 61 + f.position.x)
            quad(center: f.position, size: 2.4 * flicker,
                 color: (1.0, 0.62, 0.18, 0.95))
        }
        // Player exhaust glow.
        if game.phase == .flying || game.phase == .menu {
            let tail = game.flight.position +
                vec3d(game.flight.orientation.act(Vec3f(0, 0.14, 8.1)))
            quad(center: tail, size: 1.1 + game.flight.engineSpool * 1.5,
                 color: (1.0, 0.45, 0.12,
                         Float(0.35 + game.flight.engineSpool * 0.5)))
        }
        if verts.isEmpty { return }
        guard let vb = makeBuffer(verts), let ib = makeBuffer(idx) else { return }
        enc.setRenderPipelineState(pipe)
        enc.setDepthStencilState(depthNoWrite)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride,
                           index: 1)
        enc.setVertexBuffer(vb, offset: 0, index: 0)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: idx.count,
                                  indexType: .uint32, indexBuffer: ib,
                                  indexBufferOffset: 0)
        drawCalls += 1
        enc.setDepthStencilState(depthState)
    }
}

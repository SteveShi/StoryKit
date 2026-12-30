import CoreGraphics
import Foundation
import Metal
import ZeroKitCore
import simd

/// Native Metal 3D World Aerial Sandbox renderer (`aerial` mode) injected into `ZeroKitCanvasView.renderHooks.preGlass`.
/// Renders GPU-displaced world topography directly from `WorldFieldData` with:
/// - Zero-VRAM 16-step heightfield raymarched soft mountain self-shadows
/// - Animated cloud shadow projection, Fresnel oceans & surf shoreline, and biome micro-detail
/// - Geological rock-strata & translucent sea cross-section diorama plinth (`stage` toggle)
/// - Instanced 3D miniature cities with warm golden night-time city lights (`miniatures` toggle)
/// - Full 24h daylight cycle & all 8 Cartographer film grading looks (`looks.ts`)
@MainActor
public final class AerialMetalRenderer {
    public let device: MTLDevice
    private let library: MTLLibrary
    private let depthStateWrite: MTLDepthStencilState
    private let depthStateNone: MTLDepthStencilState

    private var skyPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var terrainPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var plinthPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var miniPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    private var depthTexture: MTLTexture?
    private var depthSize: SIMD2<Int> = .zero

    // Uploaded world field buffers
    public private(set) var gridW: Int = 0
    public private(set) var gridH: Int = 0
    public private(set) var sceneSizeX: Float = 100.0
    public private(set) var sceneSizeZ: Float = 62.5
    public private(set) var maxPeakKm: Float = 4.0
    public private(set) var cityCount: Int = 0
    public private(set) var miniInstanceCount: Int = 0

    private var elevBuf: MTLBuffer?
    private var waterBuf: MTLBuffer?
    private var biomeBuf: MTLBuffer?
    private var coastBuf: MTLBuffer?
    private var flowBuf: MTLBuffer?
    private var tempBuf: MTLBuffer?
    private var rainBuf: MTLBuffer?

    private var terrainVertBuf: MTLBuffer?
    private var terrainIdxBuf: MTLBuffer?
    private var terrainIdxCount: Int = 0

    private var plinthVertBuf: MTLBuffer?
    private var plinthVertCount: Int = 0

    // Miniature 3D town building prototype + instanced clusters
    private var miniMeshVertBuf: MTLBuffer?
    private var miniMeshIdxBuf: MTLBuffer?
    private var miniMeshIdxCount: Int = 0
    private var miniInstBuf: MTLBuffer?

    private struct PlinthVertGPU {
        var uv: SIMD2<Float>        // grid uv on border
        var sideNrm: SIMD3<Float>   // outward horizontal normal
        var isBottom: Float         // 0 = top surface, 1 = plinth bottom
    }

    private struct MiniVertGPU {
        var pos: SIMD3<Float>
        var nrm: SIMD3<Float>
        var isRoof: Float
        var ao: Float
    }

    private struct MiniInstGPU {
        var gridUV: SIMD2<Float>    // world grid UV [0..1]
        var offsetXZ: SIMD2<Float>  // local offset in scene units
        var scaleXZ: Float
        var scaleY: Float
        var yaw: Float
        var isCapital: Float
        var wallRGB: SIMD4<Float>
        var roofRGB: SIMD4<Float>
    }

    private struct AerialUniforms {
        var viewProj: simd_float4x4
        var cameraPos: SIMD4<Float>
        var gridSize: SIMD2<UInt32>
        var sceneSize: SIMD2<Float>
        var reliefScale: Float
        var time: Float
        var cloudsOn: Float
        var hazeOn: Float
        var stageOn: Float
        var shadowSoft: Float
        var _pad0: SIMD2<Float> = .zero

        // Daylight lighting
        var keyDir: SIMD4<Float>        // xyz, w = keyIntensity
        var keyColor: SIMD4<Float>      // rgb, w = night (0..1)
        var hemiSky: SIMD4<Float>       // rgb, w = hemiIntensity
        var hemiGround: SIMD4<Float>    // rgb, w = cityLights (0..1)
        var skyTop: SIMD4<Float>        // rgb, w = exposure
        var skyHorizon: SIMD4<Float>    // rgb, w = twilight (0..1)

        // Film Look grading (from render/aerial/looks.ts)
        var lookParams: SIMD4<Float>    // x=evMul, y=saturation, z=contrast, w=fade
        var lookWB: SIMD4<Float>        // rgb=whiteBalance, w=mono
        var lookShadowTint: SIMD4<Float>// rgb, w=vignette
        var lookHighTint: SIMD4<Float>  // rgb, w=grain
        var lookMonoMix: SIMD4<Float>   // rgb=monoMix, w=0
    }

    public init(device: MTLDevice) throws {
        self.device = device
        self.library = try device.makeLibrary(source: Self.mslSource, options: nil)

        let dsWrite = MTLDepthStencilDescriptor()
        dsWrite.depthCompareFunction = .lessEqual
        dsWrite.isDepthWriteEnabled = true
        guard let dsw = device.makeDepthStencilState(descriptor: dsWrite) else {
            throw ComputeError.allocationFailed("Failed to create Aerial depth state")
        }
        self.depthStateWrite = dsw

        let dsNone = MTLDepthStencilDescriptor()
        dsNone.depthCompareFunction = .always
        dsNone.isDepthWriteEnabled = false
        guard let dsn = device.makeDepthStencilState(descriptor: dsNone) else {
            throw ComputeError.allocationFailed("Failed to create Aerial sky depth state")
        }
        self.depthStateNone = dsn

        buildMiniaturePrototype()
    }

    public var hasData: Bool { elevBuf != nil && terrainIdxCount > 0 }

    /// Immediately frees depth buffer & world 3D buffers when exiting Aerial mode.
    public func releaseTransientGPUResources() {
        depthTexture?.setPurgeableState(.empty)
        depthTexture = nil
        depthSize = .zero
        elevBuf = nil
        waterBuf = nil
        biomeBuf = nil
        coastBuf = nil
        flowBuf = nil
        tempBuf = nil
        rainBuf = nil
        terrainVertBuf = nil
        terrainIdxBuf = nil
        terrainIdxCount = 0
        plinthVertBuf = nil
        plinthVertCount = 0
        miniInstBuf = nil
        miniInstanceCount = 0
        cityCount = 0
    }

    public func upload(fields: WorldFieldData, summary: WorldSummary?) {
        gridW = max(2, fields.width)
        gridH = max(2, fields.height)
        sceneSizeX = 100.0
        sceneSizeZ = 100.0 * Float(gridH) / Float(gridW)
        maxPeakKm = Float(max(1.0, summary?.maxElevationKm ?? 4.0))

        elevBuf = makeSharedBuffer(fields.elevation)
        waterBuf = makeSharedBuffer(fields.water)
        biomeBuf = makeSharedBuffer(fields.biome)
        coastBuf = makeSharedBuffer(fields.coastDist)
        flowBuf = makeSharedBuffer(fields.flow)
        tempBuf = makeSharedBuffer(fields.temperature)
        rainBuf = makeSharedBuffer(fields.precipitation)

        buildTerrainGridAndPlinth()
        buildCityMiniatures(summary: summary)
    }

    private func makeSharedBuffer(_ data: Data) -> MTLBuffer? {
        guard !data.isEmpty else { return nil }
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: data.count, options: .storageModeShared)
        }
    }

    private func buildTerrainGridAndPlinth() {
        let sx = min(gridW - 1, 384)
        let sz = min(gridH - 1, max(64, Int(round(Float(sx) * Float(gridH) / Float(gridW)))))
        let nx = sx + 1
        let nz = sz + 1

        var verts = [SIMD2<Float>]()
        verts.reserveCapacity(nx * nz)
        for j in 0..<nz {
            let v = Float(j) / Float(sz)
            for i in 0..<nx {
                let u = Float(i) / Float(sx)
                verts.append(SIMD2<Float>(u, v))
            }
        }

        var indices = [UInt32]()
        indices.reserveCapacity(sx * sz * 6)
        for j in 0..<sz {
            let r0 = UInt32(j * nx)
            let r1 = UInt32((j + 1) * nx)
            for i in 0..<sx {
                let ui = UInt32(i)
                let a = r0 + ui, b = a + 1, c = r1 + ui, d = c + 1
                indices.append(a); indices.append(c); indices.append(b)
                indices.append(b); indices.append(c); indices.append(d)
            }
        }

        terrainVertBuf = verts.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        terrainIdxBuf = indices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        terrainIdxCount = indices.count

        // Geological cross-section plinth along all 4 perimeter edges
        var plinth: [PlinthVertGPU] = []
        plinth.reserveCapacity((sx + sz) * 12)
        func emitEdge(_ u0: Float, _ v0: Float, _ u1: Float, _ v1: Float, _ n: SIMD3<Float>) {
            let aTop = PlinthVertGPU(uv: SIMD2(u0, v0), sideNrm: n, isBottom: 0)
            let bTop = PlinthVertGPU(uv: SIMD2(u1, v1), sideNrm: n, isBottom: 0)
            let aBot = PlinthVertGPU(uv: SIMD2(u0, v0), sideNrm: n, isBottom: 1)
            let bBot = PlinthVertGPU(uv: SIMD2(u1, v1), sideNrm: n, isBottom: 1)
            plinth.append(aTop); plinth.append(aBot); plinth.append(bTop)
            plinth.append(bTop); plinth.append(aBot); plinth.append(bBot)
        }
        for i in 0..<sx {
            let u0 = Float(i) / Float(sx), u1 = Float(i + 1) / Float(sx)
            emitEdge(u0, 0, u1, 0, SIMD3(0, 0, -1))
            emitEdge(u1, 1, u0, 1, SIMD3(0, 0,  1))
        }
        for j in 0..<sz {
            let v0 = Float(j) / Float(sz), v1 = Float(j + 1) / Float(sz)
            emitEdge(0, v1, 0, v0, SIMD3(-1, 0, 0))
            emitEdge(1, v0, 1, v1, SIMD3( 1, 0, 0))
        }
        plinthVertBuf = plinth.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        plinthVertCount = plinth.count
    }

    private func buildMiniaturePrototype() {
        // Crisp 3D gabled house prototype (1x1 footprint, height 1.0, ridge along X)
        var v: [MiniVertGPU] = []
        var idx: [UInt16] = []
        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, roof: Float, aoBot: Float, aoTop: Float) {
            let n = simd_normalize(simd_cross(b - a, c - a))
            let base = UInt16(v.count)
            v.append(MiniVertGPU(pos: a, nrm: n, isRoof: roof, ao: aoBot))
            v.append(MiniVertGPU(pos: b, nrm: n, isRoof: roof, ao: aoBot))
            v.append(MiniVertGPU(pos: c, nrm: n, isRoof: roof, ao: aoTop))
            v.append(MiniVertGPU(pos: d, nrm: n, isRoof: roof, ao: aoTop))
            idx.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }
        let hw: Float = 0.5, hd: Float = 0.42, wallH: Float = 0.58, topH: Float = 1.0
        // 4 walls
        quad(SIMD3(-hw, 0,  hd), SIMD3( hw, 0,  hd), SIMD3( hw, wallH,  hd), SIMD3(-hw, wallH,  hd), roof: 0, aoBot: 0.72, aoTop: 1.0)
        quad(SIMD3( hw, 0, -hd), SIMD3(-hw, 0, -hd), SIMD3(-hw, wallH, -hd), SIMD3( hw, wallH, -hd), roof: 0, aoBot: 0.72, aoTop: 1.0)
        quad(SIMD3(-hw, 0, -hd), SIMD3(-hw, 0,  hd), SIMD3(-hw, wallH,  hd), SIMD3(-hw, wallH, -hd), roof: 0, aoBot: 0.72, aoTop: 1.0)
        quad(SIMD3( hw, 0,  hd), SIMD3( hw, 0, -hd), SIMD3( hw, wallH, -hd), SIMD3( hw, wallH,  hd), roof: 0, aoBot: 0.72, aoTop: 1.0)
        // 2 pitched roof slopes
        let eave: Float = 0.06
        quad(SIMD3(-hw - eave, wallH,  hd + eave), SIMD3( hw + eave, wallH,  hd + eave), SIMD3( hw + eave, topH, 0), SIMD3(-hw - eave, topH, 0), roof: 1, aoBot: 0.88, aoTop: 1.05)
        quad(SIMD3( hw + eave, wallH, -hd - eave), SIMD3(-hw - eave, wallH, -hd - eave), SIMD3(-hw - eave, topH, 0), SIMD3( hw + eave, topH, 0), roof: 1, aoBot: 0.88, aoTop: 1.05)

        miniMeshVertBuf = v.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        miniMeshIdxBuf = idx.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        miniMeshIdxCount = idx.count
    }

    private func buildCityMiniatures(summary: WorldSummary?) {
        guard let cities = summary?.cities, !cities.isEmpty, gridW > 1, gridH > 1 else {
            miniInstBuf = nil
            miniInstanceCount = 0
            cityCount = 0
            return
        }
        cityCount = cities.count
        var instances: [MiniInstGPU] = []
        instances.reserveCapacity(cities.count * 12)

        func detHash(_ a: Int, _ b: Int) -> Float {
            var h = UInt32(bitPattern: Int32(truncatingIfNeeded: a &* 374761393 &+ b &* 668265263))
            h = (h ^ (h >> 13)) &* 1274126177
            return Float(h ^ (h >> 16)) / Float(UInt32.max)
        }

        let roofPalettes: [SIMD3<Float>] = [
            SIMD3(0.58, 0.25, 0.16), // terracotta
            SIMD3(0.24, 0.28, 0.34), // slate
            SIMD3(0.46, 0.22, 0.18), // clay red
            SIMD3(0.32, 0.36, 0.30), // moss tile
        ]

        for (ci, city) in cities.prefix(180).enumerated() {
            let u = Float(city.x) / Float(gridW - 1)
            let v = Float(city.y) / Float(gridH - 1)
            let isCap = (city.kind == "capital")
            let count = isCap ? 14 : 7
            let roofBase = roofPalettes[ci % roofPalettes.count]
            let wallBase = SIMD3<Float>(0.84, 0.80, 0.72)

            for k in 0..<count {
                let r1 = detHash(ci * 31 + k, 11)
                let r2 = detHash(ci * 31 + k, 29)
                let r3 = detHash(ci * 31 + k, 53)
                let isCenter = (k == 0)
                let radius: Float = isCenter ? 0.0 : (0.35 + (isCap ? 1.15 : 0.70) * sqrt(r1))
                let ang = r2 * Float.pi * 2.0
                let ox = cos(ang) * radius
                let oz = sin(ang) * radius
                let sXZ: Float = isCenter ? (isCap ? 0.68 : 0.48) : (0.24 + 0.22 * r3)
                let sY: Float = isCenter ? (isCap ? 1.35 : 0.85) : (0.32 + 0.42 * detHash(ci * 17 + k, 71))
                let shade = 0.85 + 0.30 * r3
                instances.append(MiniInstGPU(
                    gridUV: SIMD2<Float>(u, v),
                    offsetXZ: SIMD2<Float>(ox, oz),
                    scaleXZ: sXZ,
                    scaleY: sY,
                    yaw: ang + r3 * 1.5,
                    isCapital: isCap ? 1.0 : 0.0,
                    wallRGB: SIMD4<Float>(wallBase * shade, 1.0),
                    roofRGB: SIMD4<Float>(roofBase * (0.85 + 0.28 * r1), 1.0)
                ))
            }
        }
        miniInstanceCount = instances.count
        miniInstBuf = instances.isEmpty ? nil : instances.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
    }

    public func reliefScale(exaggeration: Double) -> Float {
        let base = 6.2 / max(1.2, maxPeakKm)
        return Float(max(0.35, min(3.5, exaggeration))) * base
    }

    public func worldPositionForGrid(gx: Double, gy: Double, elevKm: Double, exaggeration: Double) -> SIMD3<Float> {
        let u = Float(gx) / Float(max(1, gridW - 1))
        let v = Float(gy) / Float(max(1, gridH - 1))
        let x = (u - 0.5) * sceneSizeX
        let z = (v - 0.5) * sceneSizeZ
        let y = max(0.0, Float(elevKm)) * reliefScale(exaggeration: exaggeration)
        return SIMD3<Float>(x, y, z)
    }

    // MARK: - Daylight & Film Look Math (ported from daylight.ts & looks.ts)

    private static func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = max(0.0, min(1.0, (x - e0) / (e1 - e0)))
        return t * t * (3.0 - 2.0 * t)
    }

    private struct LookGPU {
        var params: SIMD4<Float>
        var wb: SIMD4<Float>
        var shadowTint: SIMD4<Float>
        var highTint: SIMD4<Float>
        var monoMix: SIMD4<Float>
    }

    private static func lookParams(for id: AerialLookID) -> LookGPU {
        func wb(_ temp: Float) -> SIMD3<Float> {
            let r = 1.0 + 0.18 * temp
            let g = 1.0 + 0.02 * temp
            let b = 1.0 - 0.26 * temp
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            return SIMD3<Float>(r / l, g / l, b / l)
        }
        switch id {
        case .natural:
            return LookGPU(params: SIMD4(1.0, 1.12, 1.08, 0.0), wb: SIMD4(wb(0), 0), shadowTint: SIMD4(0.97, 0.99, 1.04, 0.18), highTint: SIMD4(1.03, 1.0, 0.96, 0.02), monoMix: SIMD4(0.2126, 0.7152, 0.0722, 0))
        case .neutral:
            return LookGPU(params: SIMD4(1.0, 1.0, 1.0, 0.0), wb: SIMD4(wb(0), 0), shadowTint: SIMD4(1, 1, 1, 0), highTint: SIMD4(1, 1, 1, 0), monoMix: SIMD4(0.2126, 0.7152, 0.0722, 0))
        case .negative:
            return LookGPU(params: SIMD4(1.11, 0.95, 1.04, 0.025), wb: SIMD4(wb(0.25), 0), shadowTint: SIMD4(0.98, 1.0, 1.02, 0.18), highTint: SIMD4(1.05, 1.0, 0.92, 0.035), monoMix: SIMD4(0.2126, 0.7152, 0.0722, 0))
        case .slide:
            return LookGPU(params: SIMD4(0.93, 1.42, 1.32, 0.0), wb: SIMD4(wb(0), 0), shadowTint: SIMD4(1.0, 0.96, 1.06, 0.34), highTint: SIMD4(1.02, 1.0, 0.97, 0.015), monoMix: SIMD4(0.2126, 0.7152, 0.0722, 0))
        case .tungsten:
            return LookGPU(params: SIMD4(1.0, 1.06, 1.15, 0.0), wb: SIMD4(wb(-0.45), 0), shadowTint: SIMD4(0.94, 1.0, 1.06, 0.24), highTint: SIMD4(1.04, 0.99, 0.95, 0.045), monoMix: SIMD4(0.2126, 0.7152, 0.0722, 0))
        case .faded:
            return LookGPU(params: SIMD4(1.15, 0.78, 0.92, 0.08), wb: SIMD4(wb(0.15), 0), shadowTint: SIMD4(0.95, 1.03, 0.98, 0.42), highTint: SIMD4(1.06, 1.0, 0.90, 0.05), monoMix: SIMD4(0.2126, 0.7152, 0.0722, 0))
        case .mono:
            return LookGPU(params: SIMD4(1.02, 1.0, 1.32, 0.0), wb: SIMD4(wb(0), 1.0), shadowTint: SIMD4(1, 1, 1, 0.36), highTint: SIMD4(1, 1, 1, 0.06), monoMix: SIMD4(0.50, 0.42, 0.08, 0))
        case .sepia:
            return LookGPU(params: SIMD4(1.02, 1.0, 1.15, 0.04), wb: SIMD4(wb(0), 1.0), shadowTint: SIMD4(0.92, 0.86, 0.78, 0.40), highTint: SIMD4(1.08, 1.0, 0.86, 0.045), monoMix: SIMD4(0.35, 0.55, 0.10, 0))
        }
    }

    // MARK: - PreGlass Metal Pass

    public func encodePreGlass(
        pass: CompositorPassContext,
        camera: OrbitCamera3D,
        viewportPt: CGSize,
        options: AerialOptionsModel,
        time: Float
    ) -> Int {
        guard let eb = elevBuf, let wb = waterBuf, let bb = biomeBuf,
              let cb = coastBuf, let fb = flowBuf, let tb = tempBuf, let rb = rainBuf,
              let tVerts = terrainVertBuf, let tIdx = terrainIdxBuf, terrainIdxCount > 0 else { return 0 }

        let target = pass.activeTargetTexture
        ensureDepthTexture(width: target.width, height: target.height)
        guard let depthTex = depthTexture,
              let psos = pipelines(for: target.pixelFormat) else { return 0 }

        // Daylight orbit math
        let hours = Float(options.timeOfDay)
        let azRad = Float(options.sunAzimuth) * .pi / 180.0
        let noonRad = Float(options.sunElevation) * .pi / 180.0
        let H = ((hours - 12.0) / 24.0) * Float.pi * 2.0
        let nx = cos(azRad), nz = sin(azRad)
        let ex = -nz, ez = nx
        let s = -sin(H), c = cos(H)
        let sunDir = simd_normalize(SIMD3<Float>(s * ex + c * cos(noonRad) * nx, c * sin(noonRad), s * ez + c * cos(noonRad) * nz))
        let moonDir = -sunDir
        let el = asin(max(-1.0, min(1.0, sunDir.y))) * 180.0 / .pi
        let moonEl = -el

        let warm = 1.0 - max(0.0, min(1.0, (el - 4.0) / 40.0))
        var sunCol = SIMD3<Float>(1.0, 0.95 - 0.20 * warm, 0.86 - 0.36 * warm)
        sunCol = simd_mix(sunCol, SIMD3<Float>(1.0, 0.48, 0.24), SIMD3<Float>(repeating: max(1.0 - Self.smoothstep(-2, 3, el), 0.38 * Self.smoothstep(14, 2, el))))
        let k = max(0.32, min(1.0, sin(max(el, 0.0) * .pi / 180.0) * 2.2))
        let sunFade = Self.smoothstep(-3, 2, el)
        let day = Self.smoothstep(-12, 2, el)
        let night = 1.0 - day
        let moonUp = Self.smoothstep(3, 14, moonEl)
        let golden = Self.smoothstep(14, 2, el) * Self.smoothstep(-3, 1, el)
        let twilight = Self.smoothstep(7, 0, el) * Self.smoothstep(-12, -3, el)

        let moonKey = el <= -3.0
        let keyDir = moonKey ? moonDir : sunDir
        let keyColor = moonKey ? SIMD3<Float>(0.34, 0.50, 0.88) : sunCol
        let keyIntensity: Float = moonKey ? (0.24 * moonUp) : (2.45 * k * sunFade * (1.0 + 0.35 * golden))

        var skyTop = SIMD3<Float>(0.16, 0.34, 0.62) * (0.35 + 0.65 * k)
        var skyHorizon = simd_mix(SIMD3<Float>(0.58, 0.72, 0.88), SIMD3<Float>(0.96, 0.70, 0.48), SIMD3<Float>(repeating: warm * 0.58)) * (0.45 + 0.55 * k)
        if el < 0 {
            let f = Self.smoothstep(0, -12, el)
            skyTop = simd_mix(skyTop, SIMD3<Float>(0.004, 0.008, 0.026), SIMD3<Float>(repeating: f))
            skyHorizon = simd_mix(skyHorizon, SIMD3<Float>(0.014, 0.022, 0.052), SIMD3<Float>(repeating: f))
            skyHorizon += SIMD3<Float>(0.30, 0.12, 0.10) * twilight
        }

        var hemiSky = simd_mix(SIMD3<Float>(0.70, 0.80, 0.94), SIMD3<Float>(0.94, 0.76, 0.58), SIMD3<Float>(repeating: golden * 0.65))
        hemiSky = simd_mix(hemiSky, SIMD3<Float>(0.09, 0.15, 0.32), SIMD3<Float>(repeating: night))
        let hemiGround = simd_mix(SIMD3<Float>(0.30, 0.25, 0.20), SIMD3<Float>(0.025, 0.035, 0.065), SIMD3<Float>(repeating: night))
        let hemiIntensity: Float = 0.58 * day + 0.15 * night
        let cityLights = Self.smoothstep(4.0, -4.0, el)
        let exposure: Float = 1.0 + 0.24 * night
        let look = Self.lookParams(for: options.look)

        var uniforms = AerialUniforms(
            viewProj: camera.viewProjectionMatrix(viewportPt: viewportPt),
            cameraPos: SIMD4<Float>(camera.eyePosition, 1.0),
            gridSize: SIMD2<UInt32>(UInt32(gridW), UInt32(gridH)),
            sceneSize: SIMD2<Float>(sceneSizeX, sceneSizeZ),
            reliefScale: reliefScale(exaggeration: options.exaggeration),
            time: time,
            cloudsOn: options.clouds ? 1.0 : 0.0,
            hazeOn: options.haze ? 1.0 : 0.0,
            stageOn: options.stage ? 1.0 : 0.0,
            shadowSoft: 2.5,
            keyDir: SIMD4<Float>(keyDir, keyIntensity),
            keyColor: SIMD4<Float>(keyColor, night),
            hemiSky: SIMD4<Float>(hemiSky, hemiIntensity),
            hemiGround: SIMD4<Float>(hemiGround, cityLights),
            skyTop: SIMD4<Float>(skyTop, exposure),
            skyHorizon: SIMD4<Float>(skyHorizon, twilight),
            lookParams: look.params,
            lookWB: look.wb,
            lookShadowTint: look.shadowTint,
            lookHighTint: look.highTint,
            lookMonoMix: look.monoMix
        )

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 1.0)
        rpd.depthAttachment.texture = depthTex
        rpd.depthAttachment.loadAction = .clear
        rpd.depthAttachment.storeAction = .dontCare
        rpd.depthAttachment.clearDepth = 1.0

        guard let enc = pass.commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else { return 0 }
        enc.setViewport(MTLViewport(
            originX: 0, originY: 0,
            width: Double(target.width), height: Double(target.height),
            znear: 0.0, zfar: 1.0
        ))

        var draws = 0

        // 1. Sky / Gallery Cove Backdrop
        enc.setRenderPipelineState(psos.sky)
        enc.setDepthStencilState(depthStateNone)
        enc.setCullMode(.none)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        draws += 1

        // 2. Displaced World Terrain with Raymarched Soft Shadows, Biomes, Rivers, Ocean & Clouds
        enc.setRenderPipelineState(psos.terrain)
        enc.setDepthStencilState(depthStateWrite)
        enc.setCullMode(.none)
        enc.setVertexBuffer(tVerts, offset: 0, index: 0)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 1)
        enc.setVertexBuffer(eb, offset: 0, index: 2)
        enc.setVertexBuffer(wb, offset: 0, index: 3)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
        enc.setFragmentBuffer(eb, offset: 0, index: 1)
        enc.setFragmentBuffer(wb, offset: 0, index: 2)
        enc.setFragmentBuffer(bb, offset: 0, index: 3)
        enc.setFragmentBuffer(cb, offset: 0, index: 4)
        enc.setFragmentBuffer(fb, offset: 0, index: 5)
        enc.setFragmentBuffer(tb, offset: 0, index: 6)
        enc.setFragmentBuffer(rb, offset: 0, index: 7)
        enc.drawIndexedPrimitives(
            type: .triangle,
            indexCount: terrainIdxCount,
            indexType: .uint32,
            indexBuffer: tIdx,
            indexBufferOffset: 0
        )
        draws += 1

        // 3. Geological Rock-Strata & Ocean Cross-Section Diorama Plinth (`stage` toggle)
        if options.stage, let pVerts = plinthVertBuf, plinthVertCount > 0 {
            enc.setRenderPipelineState(psos.plinth)
            enc.setDepthStencilState(depthStateWrite)
            enc.setCullMode(.none)
            enc.setVertexBuffer(pVerts, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 1)
            enc.setVertexBuffer(eb, offset: 0, index: 2)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: plinthVertCount)
            draws += 1
        }

        // 4. Instanced Miniature Towns + Night City Lights (`miniatures` toggle)
        if options.miniatures,
           let mv = miniMeshVertBuf,
           let mi = miniMeshIdxBuf,
           let inst = miniInstBuf,
           miniInstanceCount > 0 {
            enc.setRenderPipelineState(psos.mini)
            enc.setDepthStencilState(depthStateWrite)
            enc.setCullMode(.none)
            enc.setVertexBuffer(mv, offset: 0, index: 0)
            enc.setVertexBuffer(inst, offset: 0, index: 1)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 2)
            enc.setVertexBuffer(eb, offset: 0, index: 3)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
            enc.drawIndexedPrimitives(
                type: .triangle,
                indexCount: miniMeshIdxCount,
                indexType: .uint16,
                indexBuffer: mi,
                indexBufferOffset: 0,
                instanceCount: miniInstanceCount
            )
            draws += 1
        }

        enc.endEncoding()
        return draws
    }

    private func ensureDepthTexture(width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        if depthTexture != nil && depthSize.x == width && depthSize.y == height { return }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.renderTarget]
        desc.storageMode = .private
        depthTexture = device.makeTexture(descriptor: desc)
        depthSize = SIMD2<Int>(width, height)
    }

    private struct PipelineSet {
        let sky: MTLRenderPipelineState
        let terrain: MTLRenderPipelineState
        let plinth: MTLRenderPipelineState
        let mini: MTLRenderPipelineState
    }

    private func pipelines(for format: MTLPixelFormat) -> PipelineSet? {
        if let s = skyPipelines[format], let t = terrainPipelines[format], let p = plinthPipelines[format], let m = miniPipelines[format] {
            return PipelineSet(sky: s, terrain: t, plinth: p, mini: m)
        }
        func makePSO(_ vf: String, _ ff: String) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vf)
            d.fragmentFunction = library.makeFunction(name: ff)
            d.colorAttachments[0].pixelFormat = format
            d.depthAttachmentPixelFormat = .depth32Float
            return try device.makeRenderPipelineState(descriptor: d)
        }
        do {
            let set = PipelineSet(
                sky: try makePSO("aerialSkyVert", "aerialSkyFrag"),
                terrain: try makePSO("aerialTerrainVert", "aerialTerrainFrag"),
                plinth: try makePSO("aerialPlinthVert", "aerialPlinthFrag"),
                mini: try makePSO("aerialMiniVert", "aerialMiniFrag")
            )
            skyPipelines[format] = set.sky
            terrainPipelines[format] = set.terrain
            plinthPipelines[format] = set.plinth
            miniPipelines[format] = set.mini
            return set
        } catch {
            return nil
        }
    }

    // MARK: - MSL Shaders

    private static let mslSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct AerialUniforms {
        float4x4 viewProj;
        float4 cameraPos;
        uint2 gridSize;
        float2 sceneSize;
        float reliefScale;
        float time;
        float cloudsOn;
        float hazeOn;
        float stageOn;
        float shadowSoft;
        float2 _pad0;

        float4 keyDir;
        float4 keyColor;
        float4 hemiSky;
        float4 hemiGround;
        float4 skyTop;
        float4 skyHorizon;

        float4 lookParams;      // evMul, saturation, contrast, fade
        float4 lookWB;          // rgb, mono
        float4 lookShadowTint;  // rgb, vignette
        float4 lookHighTint;    // rgb, grain
        float4 lookMonoMix;     // rgb, 0
    };

    struct PlinthVertGPU {
        float2 uv;
        float3 sideNrm;
        float isBottom;
    };

    struct MiniVertGPU {
        float3 pos;
        float3 nrm;
        float isRoof;
        float ao;
    };

    struct MiniInstGPU {
        float2 gridUV;
        float2 offsetXZ;
        float scaleXZ;
        float scaleY;
        float yaw;
        float isCapital;
        float4 wallRGB;
        float4 roofRGB;
    };

    static inline float hash12(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }

    static inline float vnoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(
            mix(hash12(i), hash12(i + float2(1.0, 0.0)), f.x),
            mix(hash12(i + float2(0.0, 1.0)), hash12(i + float2(1.0, 1.0)), f.x),
            f.y
        );
    }

    static inline float fbm(float2 p) {
        float s = 0.0;
        float a = 0.5;
        for (int i = 0; i < 4; i++) {
            s += a * vnoise(p);
            p = p * 2.03 + float2(13.7, 9.2);
            a *= 0.5;
        }
        return s;
    }

    static inline float sampleFloat(device const float* buf, uint2 g, float2 uv) {
        float2 f = clamp(uv, float2(0.0), float2(1.0)) * float2(float(g.x - 1), float(g.y - 1));
        uint x0 = min(g.x - 1, uint(floor(f.x)));
        uint y0 = min(g.y - 1, uint(floor(f.y)));
        uint x1 = min(g.x - 1, x0 + 1);
        uint y1 = min(g.y - 1, y0 + 1);
        float2 t = f - float2(float(x0), float(y0));
        return mix(
            mix(buf[y0 * g.x + x0], buf[y0 * g.x + x1], t.x),
            mix(buf[y1 * g.x + x0], buf[y1 * g.x + x1], t.x),
            t.y
        );
    }

    static inline uint sampleByte(device const uchar* buf, uint2 g, float2 uv) {
        float2 f = clamp(uv, float2(0.0), float2(1.0)) * float2(float(g.x - 1), float(g.y - 1));
        uint x = min(g.x - 1, uint(round(f.x)));
        uint y = min(g.y - 1, uint(round(f.y)));
        return uint(buf[y * g.x + x]);
    }

    static inline float3 acesTonemap(float3 x) {
        float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
        return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
    }

    static inline float3 applyFilmLook(float3 linCol, float2 screenUV, constant AerialUniforms& u) {
        float3 c = linCol * u.skyTop.w * u.lookParams.x * u.lookWB.rgb;
        float3 srgb = pow(acesTonemap(max(c, float3(0.0))), float3(1.0 / 2.2));
        // Saturation & Mono
        float lum = dot(srgb, u.lookMonoMix.rgb);
        srgb = mix(float3(lum), srgb, mix(u.lookParams.y, 0.0, u.lookWB.w));
        // Contrast & Fade lift
        srgb = clamp((srgb - 0.5) * u.lookParams.z + 0.5, 0.0, 1.0);
        srgb = mix(srgb, float3(1.0), 0.0) * (1.0 - u.lookParams.w) + u.lookParams.w;
        // Shadow / Highlight Tint
        float l = dot(srgb, float3(0.299, 0.587, 0.114));
        srgb *= mix(u.lookShadowTint.rgb, u.lookHighTint.rgb, smoothstep(0.15, 0.85, l));
        // Subtle vignette & film grain
        float2 dv = screenUV - 0.5;
        float vig = 1.0 - dot(dv, dv) * 1.45 * u.lookShadowTint.w;
        srgb *= clamp(vig, 0.35, 1.0);
        float gr = (hash12(screenUV * 900.0 + u.time) - 0.5) * u.lookHighTint.w;
        return clamp(srgb + gr, 0.0, 1.0);
    }

    static inline float3 biomeBaseColor(uint b, float elevKm, float rain) {
        // Cartographer natural physical biome colors (linear space)
        switch (b) {
            case 0: return float3(0.04, 0.11, 0.22); // Ocean
            case 1: return float3(0.76, 0.82, 0.88); // Ice / Glacier
            case 2: return float3(0.32, 0.36, 0.28); // Tundra
            case 3: return float3(0.12, 0.22, 0.13); // Taiga / Boreal
            case 4: return float3(0.14, 0.26, 0.12); // Temperate forest
            case 5: return float3(0.26, 0.36, 0.15); // Grassland
            case 6: return float3(0.46, 0.42, 0.21); // Savanna / Steppe
            case 7: return float3(0.62, 0.50, 0.30); // Desert
            case 8: return float3(0.08, 0.24, 0.10); // Tropical rainforest
            case 9: return float3(0.17, 0.27, 0.16); // Wetland / Swamp
            case 10: return float3(0.38, 0.35, 0.31); // Alpine rock
            default: {
                float lush = clamp(rain / 1600.0, 0.0, 1.0);
                return mix(float3(0.44, 0.39, 0.24), float3(0.15, 0.29, 0.13), lush);
            }
        }
    }

    // ---- 1. Sky / Exhibition Backdrop ----
    struct SkyOut {
        float4 pos [[position]];
        float2 uv;
    };

    vertex SkyOut aerialSkyVert(uint vid [[vertex_id]]) {
        float2 pts[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
        SkyOut o;
        o.pos = float4(pts[vid], 0.9999, 1.0);
        o.uv = pts[vid] * 0.5 + 0.5;
        return o;
    }

    fragment float4 aerialSkyFrag(SkyOut in [[stage_in]], constant AerialUniforms& u [[buffer(0)]]) {
        float t = clamp(in.uv.y, 0.0, 1.0);
        float3 sky = mix(u.skyHorizon.rgb, u.skyTop.rgb, pow(t, 0.68));

        // When stage exhibition table is enabled, lower half blends into subtle dark gallery cove
        if (u.stageOn > 0.5) {
            float3 floorCol = mix(float3(0.032, 0.030, 0.028), float3(0.006, 0.008, 0.016), u.keyColor.w);
            float3 coveCol = mix(sky * 0.36 + float3(0.04, 0.042, 0.048), sky * 0.45, u.keyColor.w);
            float below = smoothstep(0.44, 0.18, t);
            sky = mix(coveCol, floorCol, below);
        }

        // Sub-pixel antialiased circular stars with soft glow at night
        if (u.keyColor.w > 0.20 && t > 0.34) {
            float2 grid = in.uv * float2(190.0, 118.0);
            float2 cell = floor(grid);
            float2 f = fract(grid) - 0.5;
            float h = hash12(cell);
            if (h > 0.968) {
                float2 jitter = float2(hash12(cell + 17.3) - 0.5, hash12(cell + 43.1) - 0.5) * 0.62;
                float d = length(f - jitter);
                float core = exp(-d * d * 95.0);
                float halo = exp(-d * d * 18.0) * 0.28;
                float tw = 0.68 + 0.32 * sin(u.time * 2.2 + h * 180.0);
                float3 starTint = mix(float3(0.80, 0.88, 1.0), float3(1.0, 0.92, 0.80), hash12(cell + 91.7));
                sky += starTint * (core + halo) * tw * u.keyColor.w * smoothstep(0.34, 0.68, t) * 1.15;
            }
        }
        return float4(applyFilmLook(sky, in.uv, u), 1.0);
    }

    // ---- 2. Displaced World Terrain + Raymarched Soft Shadows ----
    struct TerrainOut {
        float4 pos [[position]];
        float2 uv;
        float3 wp;
        float elevKm;
    };

    vertex TerrainOut aerialTerrainVert(
        uint vid [[vertex_id]],
        device const float2* uvs [[buffer(0)]],
        constant AerialUniforms& u [[buffer(1)]],
        device const float* elev [[buffer(2)]],
        device const float* water [[buffer(3)]]
    ) {
        float2 uv = uvs[vid];
        float e = sampleFloat(elev, u.gridSize, uv);
        float w = sampleFloat(water, u.gridSize, uv);
        bool isLake = (e > 0.0 && !isnan(w));
        float h = isLake ? (max(0.0, w) * u.reliefScale) : (max(0.0, e) * u.reliefScale);
        float3 p = float3((uv.x - 0.5) * u.sceneSize.x, h, (uv.y - 0.5) * u.sceneSize.y);
        TerrainOut o;
        o.pos = u.viewProj * float4(p, 1.0);
        o.uv = uv;
        o.wp = p;
        o.elevKm = e;
        return o;
    }

    fragment float4 aerialTerrainFrag(
        TerrainOut in [[stage_in]],
        constant AerialUniforms& u [[buffer(0)]],
        device const float* elev [[buffer(1)]],
        device const float* water [[buffer(2)]],
        device const uchar* biome [[buffer(3)]],
        device const float* coast [[buffer(4)]],
        device const float* flow [[buffer(5)]],
        device const float* temp [[buffer(6)]],
        device const float* rain [[buffer(7)]]
    ) {
        float2 tx = 1.0 / float2(float(u.gridSize.x), float(u.gridSize.y));
        float e = sampleFloat(elev, u.gridSize, in.uv);
        float w = sampleFloat(water, u.gridSize, in.uv);
        float fl = sampleFloat(flow, u.gridSize, in.uv);
        float tC = sampleFloat(temp, u.gridSize, in.uv);
        float rMm = sampleFloat(rain, u.gridSize, in.uv);
        uint bIdx = sampleByte(biome, u.gridSize, in.uv);

        bool isSea = (e <= 0.0);
        bool isLake = (!isSea && !isnan(w));
        bool isRiver = (!isSea && !isLake && fl > 42.0);
        float3 V = normalize(u.cameraPos.xyz - in.wp);

        // 16-step zero-VRAM heightfield raymarched soft mountain self-shadow
        float shadow = 1.0;
        float3 L = normalize(u.keyDir.xyz);
        if (L.y > 0.03) {
            float stepScene = 0.72;
            float2 stepUV = float2(L.x / u.sceneSize.x, L.z / u.sceneSize.y) * stepScene;
            float rayY = in.wp.y + 0.04;
            float dy = L.y * stepScene;
            float minVis = 1.0;
            float2 pUV = in.uv;
            for (int s = 1; s <= 16; s++) {
                pUV += stepUV;
                rayY += dy;
                if (pUV.x < 0.0 || pUV.x > 1.0 || pUV.y < 0.0 || pUV.y > 1.0) break;
                float se = max(0.0, sampleFloat(elev, u.gridSize, pUV)) * u.reliefScale;
                float diff = se - rayY;
                if (diff > 0.0) {
                    minVis = min(minVis, clamp(1.0 - diff * 2.2 / (0.35 + float(s) * 0.14), 0.18, 1.0));
                }
            }
            shadow = minVis;
        }

        // Animated cloud shadow projection
        float cloudShadow = 1.0;
        float cloudWisp = 0.0;
        if (u.cloudsOn > 0.5) {
            float2 cPos = in.wp.xz * 0.048 + float2(u.time * 0.06, -u.time * 0.025);
            float cn = fbm(cPos);
            float cMask = smoothstep(0.52, 0.76, cn);
            cloudShadow = 1.0 - cMask * 0.48 * (1.0 - u.keyColor.w * 0.7);
            cloudWisp = smoothstep(0.60, 0.85, fbm(cPos + float2(3.1, 1.7))) * 0.24;
        }
        float totalVis = shadow * cloudShadow;

        float3 lit;
        if (isSea || isLake) {
            // Animated Fresnel ocean / lake water
            float2 wp = in.wp.xz * 1.4;
            float w1 = vnoise(wp + float2(u.time * 0.25, -u.time * 0.18));
            float w2 = vnoise(wp * 2.3 - float2(u.time * 0.20, u.time * 0.24));
            float3 N = normalize(float3((w1 - 0.5) * 0.10, 1.0, (w2 - 0.5) * 0.10));
            float fresnel = pow(1.0 - max(0.0, dot(N, V)), 3.4);
            float3 H = normalize(L + V);
            float spec = pow(max(0.0, dot(N, H)), 120.0) * 1.45 * u.keyDir.w * totalVis;

            float depth = isLake ? 0.35 : clamp(-e / 3.5, 0.0, 1.0);
            float3 shallow = float3(0.06, 0.24, 0.29);
            float3 deep = float3(0.015, 0.055, 0.14);
            float3 waterCol = mix(shallow, deep, pow(depth, 0.55));
            float3 body = waterCol * (u.hemiSky.rgb * u.hemiSky.w * 0.85 + u.keyColor.rgb * max(0.0, L.y) * u.keyDir.w * 0.35 * totalVis);
            float3 refl = mix(u.skyHorizon.rgb, u.skyTop.rgb, 0.45);
            lit = mix(body, refl, clamp(0.14 + 0.68 * fresnel, 0.0, 0.86)) + u.keyColor.rgb * spec;

            // Delicate coastal surf foam right along shoreline
            if (isSea && e > -0.14) {
                float surf = smoothstep(-0.14, -0.005, e) * (0.55 + 0.45 * w2);
                lit += float3(0.70, 0.78, 0.82) * surf * 0.28 * (1.0 - u.keyColor.w * 0.75);
            }
        } else {
            // Land surface normal from elevation gradient
            float cs = u.sceneSize.x / float(u.gridSize.x);
            float ex = max(0.0, sampleFloat(elev, u.gridSize, in.uv + float2(tx.x, 0.0))) -
                       max(0.0, sampleFloat(elev, u.gridSize, in.uv - float2(tx.x, 0.0)));
            float ez = max(0.0, sampleFloat(elev, u.gridSize, in.uv + float2(0.0, tx.y))) -
                       max(0.0, sampleFloat(elev, u.gridSize, in.uv - float2(0.0, tx.y)));
            float3 N = normalize(float3(-ex * u.reliefScale / (2.0 * cs), 1.0, -ez * u.reliefScale / (2.0 * cs)));
            float slope = 1.0 - N.y;

            float3 col = biomeBaseColor(bIdx, e, rMm);
            // Multi-scale forest canopy / terrain micro-detail
            float micro = fbm(in.wp.xz * 1.15);
            col *= (0.84 + 0.34 * micro);

            // Steep mountain cliff rock exposure
            float3 rockCol = float3(0.28, 0.26, 0.24) * (0.85 + 0.30 * micro);
            col = mix(col, rockCol, smoothstep(0.18, 0.52, slope));

            // Snowline based on elevation + temperature
            float snowLine = clamp(2.1 + tC * 0.075, 0.55, 3.6);
            float snow = smoothstep(snowLine - 0.35, snowLine + 0.45, e) * (1.0 - smoothstep(0.38, 0.65, slope));
            col = mix(col, float3(0.86, 0.90, 0.95), snow);

            // Sandy coast beach rim
            if (e < 0.06) {
                col = mix(float3(0.56, 0.50, 0.36), col, smoothstep(0.0, 0.06, e));
            }

            // Rivers: carved glossy channel + fertile green banks
            float specAmt = 0.0;
            if (isRiver) {
                float rMask = smoothstep(42.0, 120.0, fl);
                col = mix(col, float3(0.05, 0.16, 0.24), rMask * 0.78);
                specAmt = rMask * 0.55;
            }

            float ndl = max(0.0, dot(N, L));
            float3 H = normalize(L + V);
            float spec = pow(max(0.0, dot(N, H)), 48.0) * specAmt * u.keyDir.w * totalVis;
            float3 direct = u.keyColor.rgb * (ndl * u.keyDir.w * totalVis);
            float3 ambient = mix(u.hemiGround.rgb, u.hemiSky.rgb, N.y * 0.5 + 0.5) * u.hemiSky.w;
            lit = col * (direct + ambient) + u.keyColor.rgb * spec;
        }

        // Translucent high-altitude cloud wisps
        if (cloudWisp > 0.005) {
            float3 cloudCol = mix(u.skyHorizon.rgb * 0.9 + u.keyColor.rgb * u.keyDir.w * 0.35, u.hemiSky.rgb * 0.35, u.keyColor.w);
            lit = mix(lit, cloudCol, cloudWisp);
        }

        // Atmospheric aerial perspective haze
        if (u.hazeOn > 0.5) {
            float dist = length(u.cameraPos.xyz - in.wp);
            float fog = 1.0 - exp(-pow(max(0.0, dist - 55.0) * 0.0040, 1.55));
            lit = mix(lit, u.skyHorizon.rgb, clamp(fog * 0.62, 0.0, 0.72));
        }

        float2 scrUV = in.pos.xy / max(float2(1.0), float2(2560.0, 1600.0));
        return float4(applyFilmLook(lit, scrUV, u), 1.0);
    }

    // ---- 3. Geological Rock-Strata & Ocean Cross-Section Plinth ----
    struct PlinthOut {
        float4 pos [[position]];
        float3 wp;
        float3 nrm;
        float elevKm;
        float fracY;
    };

    vertex PlinthOut aerialPlinthVert(
        uint vid [[vertex_id]],
        device const PlinthVertGPU* verts [[buffer(0)]],
        constant AerialUniforms& u [[buffer(1)]],
        device const float* elev [[buffer(2)]]
    ) {
        PlinthVertGPU v = verts[vid];
        float e = sampleFloat(elev, u.gridSize, v.uv);
        float topY = max(0.0, e) * u.reliefScale;
        float botY = -3.8;
        float y = mix(topY, botY, v.isBottom);
        float3 p = float3((v.uv.x - 0.5) * u.sceneSize.x, y, (v.uv.y - 0.5) * u.sceneSize.y);
        PlinthOut o;
        o.pos = u.viewProj * float4(p, 1.0);
        o.wp = p;
        o.nrm = v.sideNrm;
        o.elevKm = e;
        o.fracY = v.isBottom;
        return o;
    }

    fragment float4 aerialPlinthFrag(PlinthOut in [[stage_in]], constant AerialUniforms& u [[buffer(0)]]) {
        float3 N = normalize(in.nrm);
        float ndl = max(0.0, dot(N, normalize(u.keyDir.xyz)));
        float3 baseCol;
        if (in.fracY > 0.74) {
            // Mitered dark walnut exhibition frame trim at bottom
            float grain = 0.90 + 0.20 * vnoise(float2(in.wp.x + in.wp.z, in.wp.y * 8.0));
            baseCol = float3(0.085, 0.058, 0.040) * grain;
        } else {
            // Smooth transition between deep ocean cross-section slab and sedimentary rock strata (zero vertical stripes!)
            float depthFade = smoothstep(0.0, 0.74, in.fracY);
            float3 seaSlab = mix(float3(0.032, 0.125, 0.210), float3(0.012, 0.040, 0.088), depthFade);
            float strata = sin(in.wp.y * 6.5 + vnoise(in.wp.xz * 0.18) * 2.2) * 0.5 + 0.5;
            float3 rockSlab = mix(float3(0.15, 0.125, 0.105), float3(0.24, 0.20, 0.16), strata) * mix(1.0, 0.72, depthFade);
            float seaMix = smoothstep(0.12, -0.06, in.elevKm);
            baseCol = mix(rockSlab, seaSlab, seaMix);
        }
        float3 lit = baseCol * (u.keyColor.rgb * ndl * u.keyDir.w * 0.55 + u.hemiSky.rgb * u.hemiSky.w * 0.75);
        return float4(applyFilmLook(lit, float2(0.5, 0.5), u), 1.0);
    }

    // ---- 4. Instanced 3D Miniature Cities & Night City Lights ----
    struct MiniOut {
        float4 pos [[position]];
        float3 wp;
        float3 nrm;
        float3 col;
        float isRoof;
        float isCap;
        float seed;
    };

    vertex MiniOut aerialMiniVert(
        uint vid [[vertex_id]],
        uint iid [[instance_id]],
        device const MiniVertGPU* mesh [[buffer(0)]],
        device const MiniInstGPU* insts [[buffer(1)]],
        constant AerialUniforms& u [[buffer(2)]],
        device const float* elev [[buffer(3)]]
    ) {
        MiniVertGPU mv = mesh[vid];
        MiniInstGPU ins = insts[iid];
        float2 uv = ins.gridUV + float2(ins.offsetXZ.x / u.sceneSize.x, ins.offsetXZ.y / u.sceneSize.y);
        float e = sampleFloat(elev, u.gridSize, uv);
        bool onLand = (e > 0.02);
        float baseY = max(0.0, e) * u.reliefScale;

        float cY = cos(ins.yaw), sY = sin(ins.yaw);
        float3 lp = float3(mv.pos.x * ins.scaleXZ, mv.pos.y * ins.scaleY, mv.pos.z * ins.scaleXZ);
        float3 rp = float3(lp.x * cY - lp.z * sY, lp.y, lp.x * sY + lp.z * cY);
        float3 rn = float3(mv.nrm.x * cY - mv.nrm.z * sY, mv.nrm.y, mv.nrm.x * sY + mv.nrm.z * cY);
        float3 wp = float3((uv.x - 0.5) * u.sceneSize.x, baseY, (uv.y - 0.5) * u.sceneSize.y) + rp;

        MiniOut o;
        o.pos = onLand ? (u.viewProj * float4(wp, 1.0)) : float4(2.0, 2.0, 2.0, 1.0);
        o.wp = wp;
        o.nrm = normalize(rn);
        o.col = mix(ins.wallRGB.rgb, ins.roofRGB.rgb, mv.isRoof) * mv.ao;
        o.isRoof = mv.isRoof;
        o.isCap = ins.isCapital;
        o.seed = fract(ins.yaw * 13.7 + ins.scaleY * 7.1);
        return o;
    }

    fragment float4 aerialMiniFrag(MiniOut in [[stage_in]], constant AerialUniforms& u [[buffer(0)]]) {
        float3 N = normalize(in.nrm);
        float ndl = max(0.0, dot(N, normalize(u.keyDir.xyz)));
        float3 lit = in.col * (u.keyColor.rgb * ndl * u.keyDir.w + u.hemiSky.rgb * u.hemiSky.w);

        // Warm golden night city lights on miniature walls!
        if (u.hemiGround.w > 0.05 && in.isRoof < 0.5) {
            float glow = u.hemiGround.w * (1.8 + 1.4 * in.isCap) * (0.55 + 0.45 * in.seed);
            lit += float3(1.0, 0.68, 0.24) * glow;
        }
        return float4(applyFilmLook(lit, float2(0.5, 0.5), u), 1.0);
    }
    """
}

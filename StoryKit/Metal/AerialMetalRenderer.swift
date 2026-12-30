import CoreGraphics
import Foundation
import Metal
import ZeroKitCore
import simd

/// Cinema-grade native Metal 3D World Aerial Sandbox renderer (`aerial` mode) injected into
/// `ZeroKitCanvasView.renderHooks.preGlass`, bringing full Cartographer `render/aerial/` parity:
/// - Metal Compute terrain baker: 9-tap Uniform Cubic B-Spline height + 4–7 octave slope-aligned Clay John
///   eroded terrain noise (`heightGLSL.ts` / `bake.ts`) + river valley carving + dynamic camera-centered
///   high-resolution patch (`uPatch`) with downward skirt
/// - PBR terrain fragment shader (`terrainMaterial.ts`): domain-warped `physicalTexturePixels` albedo,
///   `organic()` noise-shaped biome edges, per-pixel erosion micro-normals, triplanar stratified bedrock,
///   multi-scale honeycomb forest canopies, dunes, salt flats, roads with night glow, horizon AO, and
///   20-step baked-heightfield soft mountain self-shadows
/// - Dedicated Beer-Lambert optical water pass (`water.ts`): sub-pixel smooth coastlines, turquoise shoals,
///   coral/seagrass seabed, animated shallow-water sun caustics, 4-octave wave normals, Fresnel sky reflection,
///   shoreline surf & foam, and polar sea ice
/// - Cultural 3D miniature towns & instanced 3D forests (`miniatures.ts`): gable/hip/flat/spire/dome
///   architecture + capital ramparts + 30k–45k instanced conifer & broadleaf 3D trees snapped to baked terrain
/// - Depth-aware 3D volumetric cumulus cloud raymarching (`volumetric.ts`): 64³ 3D Worley-Perlin texture,
///   dual-lobe Henyey-Greenstein scattering, 4-step sun self-shadowing, and matching ground cloud shadows
@MainActor
public final class AerialMetalRenderer {
    public let device: MTLDevice
    private let library: MTLLibrary
    private let bakePipeline: MTLComputePipelineState
    private let depthStateWrite: MTLDepthStencilState
    private let depthStateReadOnly: MTLDepthStencilState
    private let depthStateNone: MTLDepthStencilState

    private var skyPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var terrainPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var plinthPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var miniPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var waterPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var cloudPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    private var depthTexture: MTLTexture?
    private var depthSize: SIMD2<Int> = .zero

    // Static cloud procedural textures (512 KB 3D + 64 KB 2D)
    private var cloudNoise3DTex: MTLTexture?
    private var cloudCovTex: MTLTexture?

    // World dimensions & telemetry
    public private(set) var gridW: Int = 0
    public private(set) var gridH: Int = 0
    private var reliefElevKm: [Float] = []
    public private(set) var sceneSizeX: Float = 100.0
    public private(set) var sceneSizeZ: Float = 62.5
    public private(set) var maxPeakKm: Float = 4.0
    public private(set) var cityCount: Int = 0
    public private(set) var miniInstanceCount: Int = 0
    public private(set) var treeInstanceCount: Int = 0

    // Uploaded world GPU textures
    private var heightTex: MTLTexture?
    private var colorTex: MTLTexture?
    private var maskTex: MTLTexture?
    private var mask2Tex: MTLTexture?
    private var roadRiverTex: MTLTexture?
    private var tempTex: MTLTexture?
    private var waterLevelTex: MTLTexture?
    private var cityLightTex: MTLTexture?
    private var fallbackWhiteTex: MTLTexture
    private var fallbackZeroTex: MTLTexture

    // GPU Compute baked terrain textures (global + dynamic camera-centered high-res patch)
    private var bakedGlobalTex: MTLTexture?
    private var bakedPatchTex: MTLTexture?
    private let globalBakeW = 513
    private let globalBakeH = 321
    private let patchBakeN = 385
    private var globalBakedReliefScale: Float = -1.0
    private var patchBakedCenter: SIMD2<Float> = SIMD2<Float>(1e6, 1e6)
    private var patchBakedSize: Float = -1.0
    private var patchBakedReliefScale: Float = -1.0
    private var patchActive: Bool = false

    // Geometry buffers
    private var coarseVertBuf: MTLBuffer?
    private var coarseIdxBuf: MTLBuffer?
    private var coarseIdxCount: Int = 0

    private var patchVertBuf: MTLBuffer?
    private var patchIdxBuf: MTLBuffer?
    private var patchIdxCount: Int = 0

    private var waterVertBuf: MTLBuffer?
    private var waterIdxBuf: MTLBuffer?
    private var waterIdxCount: Int = 0

    private var plinthVertBuf: MTLBuffer?
    private var plinthVertCount: Int = 0

    // 7 procedural miniature meshes: 0=gable, 1=hip, 2=flat, 3=spire, 4=dome, 5=conifer, 6=broadleaf
    private struct ProtoMesh {
        let vertBuf: MTLBuffer
        let idxBuf: MTLBuffer
        let idxCount: Int
    }
    private var protoMeshes: [ProtoMesh] = []
    private var instBuffers: [MTLBuffer?] = Array(repeating: nil, count: 7)
    private var instCounts: [Int] = Array(repeating: 0, count: 7)

    // MARK: - GPU Structs

    private struct PatchVertGPU {
        var xz: SIMD2<Float>   // [0..1]^2
        var skirt: Float       // 0 = surface, 1 = downward skirt
        var _pad: Float = 0
    }

    private struct WaterVertGPU {
        var xz: SIMD2<Float>   // world XZ
        var levelKm: Float     // 0 for ocean, >0 for lakes, -40 for dry land
        var cover: Float       // lake cover weight
    }

    private struct PlinthVertGPU {
        var uv: SIMD2<Float>
        var sideNrm: SIMD3<Float>
        var isBottom: Float
    }

    private struct MiniVertGPU {
        var pos: SIMD3<Float>
        var nrm: SIMD3<Float>
        var part: Float        // 0 = wall/trunk, 1 = roof/canopy
        var ao: Float
    }

    private struct MiniInstGPU {
        var posXZ: SIMD2<Float>
        var yaw: Float
        var yLift: Float
        var scaleXYZ: SIMD3<Float>
        var kindFlags: Float   // bit0(>=0.5): isBuilding (lit windows at night); bit1(>=1.5): isTree
        var colorA: SIMD4<Float> // wall / trunk RGB, a = shade
        var colorB: SIMD4<Float> // roof / foliage RGB, a = windowless(0) / lit(1)
    }

    private struct BakeUniforms: BitwiseCopyable {
        var hSize: SIMD2<Float>
        var mapSize: SIMD2<Float>
        var gSize: SIMD2<Float>
        var region: SIMD4<Float> // cx, cz, sx, sz
        var vScale: Float
        var detailKm: Float
        var octaves: Int32
        var hasCarve: Int32
    }

    private struct AerialUniforms: BitwiseCopyable {
        var viewProj: simd_float4x4
        var invViewProj: simd_float4x4
        var cameraPos: SIMD4<Float>    // xyz, w = camDistToTarget
        var sceneSize: SIMD2<Float>
        var hSize: SIMD2<Float>
        var colorSize: SIMD2<Float>
        var globalBakeSize: SIMD2<Float>
        var patchParams: SIMD4<Float>  // cx, cz, size, active(0|1)
        var reliefScale: Float
        var time: Float
        var cloudsOn: Float
        var hazeOn: Float
        var stageOn: Float
        var shadowSoft: Float
        var isPatchDraw: Float
        var viewportW: Float
        var viewportH: Float
        var _pad0: Float = 0
        var _pad1: SIMD2<Float> = .zero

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
        guard let bakeFn = library.makeFunction(name: "aerialTerrainBakeKernel") else {
            throw ComputeError.allocationFailed("Missing aerialTerrainBakeKernel")
        }
        self.bakePipeline = try device.makeComputePipelineState(function: bakeFn)

        let dsWrite = MTLDepthStencilDescriptor()
        dsWrite.depthCompareFunction = .lessEqual
        dsWrite.isDepthWriteEnabled = true
        guard let dsw = device.makeDepthStencilState(descriptor: dsWrite) else {
            throw ComputeError.allocationFailed("Failed to create Aerial depth state")
        }
        self.depthStateWrite = dsw

        let dsRead = MTLDepthStencilDescriptor()
        dsRead.depthCompareFunction = .lessEqual
        dsRead.isDepthWriteEnabled = false
        guard let dsr = device.makeDepthStencilState(descriptor: dsRead) else {
            throw ComputeError.allocationFailed("Failed to create Aerial read-only depth state")
        }
        self.depthStateReadOnly = dsr

        let dsNone = MTLDepthStencilDescriptor()
        dsNone.depthCompareFunction = .always
        dsNone.isDepthWriteEnabled = false
        guard let dsn = device.makeDepthStencilState(descriptor: dsNone) else {
            throw ComputeError.allocationFailed("Failed to create Aerial sky depth state")
        }
        self.depthStateNone = dsn

        self.fallbackWhiteTex = try Self.makeSolidTexture(device: device, pixelFormat: .rgba8Unorm, bytes: [255, 255, 255, 255])
        self.fallbackZeroTex = try Self.makeSolidTexture(device: device, pixelFormat: .rgba8Unorm, bytes: [0, 0, 0, 0])

        buildPrototypeMeshes()
        buildPatchMesh()
        buildVolumetricCloudTextures()
    }

    public var hasData: Bool { heightTex != nil && coarseIdxCount > 0 }

    /// Immediately frees depth buffer, baked render targets & world 3D buffers when exiting Aerial mode.
    public func releaseTransientGPUResources() {
        depthTexture?.setPurgeableState(.empty)
        depthTexture = nil
        depthSize = .zero
        bakedGlobalTex?.setPurgeableState(.empty)
        bakedGlobalTex = nil
        bakedPatchTex?.setPurgeableState(.empty)
        bakedPatchTex = nil
        globalBakedReliefScale = -1
        patchBakedSize = -1
        patchActive = false
        heightTex = nil
        colorTex = nil
        maskTex = nil
        mask2Tex = nil
        roadRiverTex = nil
        tempTex = nil
        waterLevelTex = nil
        cityLightTex = nil
        coarseVertBuf = nil
        coarseIdxBuf = nil
        coarseIdxCount = 0
        waterVertBuf = nil
        waterIdxBuf = nil
        waterIdxCount = 0
        plinthVertBuf = nil
        plinthVertCount = 0
        for i in 0..<instBuffers.count {
            instBuffers[i] = nil
            instCounts[i] = 0
        }
        miniInstanceCount = 0
        treeInstanceCount = 0
        cityCount = 0
    }

    public func upload(fields: WorldFieldData, summary: WorldSummary?, bundle: AerialBundleData? = nil) {
        gridW = max(2, fields.width)
        gridH = max(2, fields.height)
        sceneSizeX = 100.0
        sceneSizeZ = 100.0 * Float(gridH) / Float(gridW)
        maxPeakKm = Float(max(1.0, summary?.maxElevationKm ?? 4.0))

        let reliefData = (bundle != nil && bundle!.relief.count == gridW * gridH * 4) ? bundle!.relief : fields.elevation
        reliefElevKm = reliefData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        heightTex = makeFloatTexture(width: gridW, height: gridH, data: reliefData)
        tempTex = makeFloatTexture(width: gridW, height: gridH, data: fields.temperature)

        // Convert water buffer (replace NaN with -10.0 for clean GPU sampling)
        let waterClean = fields.water.withUnsafeBytes { raw -> [Float] in
            let src = raw.bindMemory(to: Float.self)
            var out = [Float](repeating: -10.0, count: src.count)
            for i in 0..<src.count {
                let v = src[i]
                if v.isFinite { out[i] = v }
            }
            return out
        }
        waterLevelTex = waterClean.withUnsafeBytes { raw in
            makeFloatTexture(width: gridW, height: gridH, data: Data(raw))
        }

        if let b = bundle {
            colorTex = makeRGBA8Texture(width: b.meta.colorW, height: b.meta.colorH, data: b.colorRGBA, srgb: true)
            maskTex = makeRGBA8Texture(width: b.meta.W, height: b.meta.H, data: b.maskRGBA, srgb: false)
            mask2Tex = makeRGBA8Texture(width: b.meta.W, height: b.meta.H, data: b.mask2RGBA, srgb: false)
            roadRiverTex = makeRGBA8Texture(width: b.meta.colorW, height: b.meta.colorH, data: b.roadRiverRGBA, srgb: false)
        } else {
            colorTex = makeFallbackAlbedoTexture(fields: fields)
            maskTex = fallbackZeroTex
            mask2Tex = fallbackZeroTex
            roadRiverTex = fallbackZeroTex
        }

        ensureBakeTextures()
        globalBakedReliefScale = -1.0
        patchBakedSize = -1.0
        patchActive = false

        buildCoarseTerrainAndPlinth()
        buildWaterMesh(waterClean: waterClean)
        buildCulturalMiniaturesAndForests(fields: fields, summary: summary, bundle: bundle, reliefData: reliefData)
    }

    // MARK: - Texture Helpers

    private static func makeSolidTexture(device: MTLDevice, pixelFormat: MTLPixelFormat, bytes: [UInt8]) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: 1, height: 1, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw ComputeError.allocationFailed("Failed creating solid fallback texture")
        }
        bytes.withUnsafeBytes { raw in
            tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: bytes.count)
        }
        return tex
    }

    private func makeFloatTexture(width: Int, height: Int, data: Data) -> MTLTexture? {
        guard data.count >= width * height * 4 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4)
        }
        return tex
    }

    private func makeRGBA8Texture(width: Int, height: Int, data: Data, srgb: Bool) -> MTLTexture? {
        guard data.count >= width * height * 4 else { return nil }
        let fmt: MTLPixelFormat = srgb ? .rgba8Unorm_srgb : .rgba8Unorm
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: width, height: height, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4)
        }
        return tex
    }

    private func makeFallbackAlbedoTexture(fields: WorldFieldData) -> MTLTexture? {
        let count = gridW * gridH
        var rgba = [UInt8](repeating: 255, count: count * 4)
        fields.biome.withUnsafeBytes { bRaw in
            let bPtr = bRaw.bindMemory(to: UInt8.self)
            for i in 0..<min(count, bPtr.count) {
                let c: (UInt8, UInt8, UInt8) = {
                    switch bPtr[i] {
                    case 0, 1: return (76, 128, 152)
                    case 2: return (232, 238, 244)
                    case 4, 5, 6, 12, 13: return (78, 108, 62)
                    case 9, 10: return (196, 174, 130)
                    default: return (136, 152, 102)
                    }
                }()
                rgba[i * 4] = c.0
                rgba[i * 4 + 1] = c.1
                rgba[i * 4 + 2] = c.2
            }
        }
        return makeRGBA8Texture(width: gridW, height: gridH, data: Data(rgba), srgb: true)
    }

    private func ensureBakeTextures() {
        if bakedGlobalTex == nil {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: globalBakeW, height: globalBakeH, mipmapped: false)
            desc.usage = [.shaderWrite, .shaderRead]
            desc.storageMode = .private
            bakedGlobalTex = device.makeTexture(descriptor: desc)
        }
        if bakedPatchTex == nil {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: patchBakeN, height: patchBakeN, mipmapped: false)
            desc.usage = [.shaderWrite, .shaderRead]
            desc.storageMode = .private
            bakedPatchTex = device.makeTexture(descriptor: desc)
        }
    }

    // MARK: - Procedural 3D Volumetric Cloud Textures (volumetric.ts port)

    private func buildVolumetricCloudTextures() {
        // 1. Tileable 64x64x64 3D Worley-Perlin cloud noise (RG8Unorm = 512 KB)
        let n = 64
        func hash3(_ x: Int, _ y: Int, _ z: Int, _ seed: UInt32) -> Float {
            var h = (UInt32(truncatingIfNeeded: x) &* 374761393 &+ UInt32(truncatingIfNeeded: y) &* 668265263 &+ UInt32(truncatingIfNeeded: z) &* 2147483647) ^ seed
            h = (h ^ (h >> 13)) &* 1274126177
            return Float(h ^ (h >> 16)) / Float(UInt32.max)
        }
        func worley3D(_ u: Float, _ v: Float, _ w: Float, period: Int, seed: UInt32) -> Float {
            let px = u * Float(period)
            let py = v * Float(period)
            let pz = w * Float(period)
            let ix = Int(floor(px))
            let iy = Int(floor(py))
            let iz = Int(floor(pz))
            let fx = px - Float(ix)
            let fy = py - Float(iy)
            let fz = pz - Float(iz)
            var minD2: Float = 9.0
            for dz in -1...1 {
                let cz = ((iz + dz) % period + period) % period
                for dy in -1...1 {
                    let cy = ((iy + dy) % period + period) % period
                    for dx in -1...1 {
                        let cx = ((ix + dx) % period + period) % period
                        let ox = Float(dx) + hash3(cx, cy, cz, seed) - fx
                        let oy = Float(dy) + hash3(cx, cy, cz, seed &+ 101) - fy
                        let oz = Float(dz) + hash3(cx, cy, cz, seed &+ 211) - fz
                        let d2 = ox * ox + oy * oy + oz * oz
                        if d2 < minD2 { minD2 = d2 }
                    }
                }
            }
            return max(0, min(1, 1.0 - sqrt(minD2)))
        }
        func valNoise3D(_ u: Float, _ v: Float, _ w: Float, period: Int, seed: UInt32) -> Float {
            let px = u * Float(period), py = v * Float(period), pz = w * Float(period)
            let ix = Int(floor(px)), iy = Int(floor(py)), iz = Int(floor(pz))
            let fx = px - Float(ix), fy = py - Float(iy), fz = pz - Float(iz)
            let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy), sz = fz * fz * (3 - 2 * fz)
            func g(_ dx: Int, _ dy: Int, _ dz: Int) -> Float {
                hash3(((ix + dx) % period + period) % period, ((iy + dy) % period + period) % period, ((iz + dz) % period + period) % period, seed)
            }
            let c00 = g(0,0,0) * (1 - sx) + g(1,0,0) * sx
            let c10 = g(0,1,0) * (1 - sx) + g(1,1,0) * sx
            let c01 = g(0,0,1) * (1 - sx) + g(1,0,1) * sx
            let c11 = g(0,1,1) * (1 - sx) + g(1,1,1) * sx
            return (c00 * (1 - sy) + c10 * sy) * (1 - sz) + (c01 * (1 - sy) + c11 * sy) * sz
        }

        var volBytes = [UInt8](repeating: 0, count: n * n * n * 2)
        for z in 0..<n {
            let wf = Float(z) / Float(n)
            for y in 0..<n {
                let vf = Float(y) / Float(n)
                for x in 0..<n {
                    let uf = Float(x) / Float(n)
                    let p4 = valNoise3D(uf, vf, wf, period: 4, seed: 13)
                    let p8 = valNoise3D(uf, vf, wf, period: 8, seed: 37)
                    let w4 = worley3D(uf, vf, wf, period: 4, seed: 71)
                    let w8 = worley3D(uf, vf, wf, period: 8, seed: 113)
                    let base = max(0, min(1, (p4 * 0.48 + p8 * 0.22 + w4 * 0.30) * 0.72 + w8 * 0.28))
                    let det = max(0, min(1, w8 * 0.65 + worley3D(uf, vf, wf, period: 16, seed: 197) * 0.35))
                    let idx = ((z * n + y) * n + x) * 2
                    volBytes[idx] = UInt8(base * 255.0)
                    volBytes[idx + 1] = UInt8(det * 255.0)
                }
            }
        }
        let desc3D = MTLTextureDescriptor()
        desc3D.textureType = .type3D
        desc3D.pixelFormat = .rg8Unorm
        desc3D.width = n
        desc3D.height = n
        desc3D.depth = n
        desc3D.usage = [.shaderRead]
        desc3D.storageMode = .shared
        if let t3 = device.makeTexture(descriptor: desc3D) {
            volBytes.withUnsafeBytes { raw in
                t3.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0, withBytes: raw.baseAddress!, bytesPerRow: n * 2, bytesPerImage: n * n * 2)
            }
            cloudNoise3DTex = t3
        }

        // 2. Tileable 256x256 cloud coverage field (R8Unorm = 64 KB)
        let cn = 256
        func valNoise2D(_ u: Float, _ v: Float, period: Int, seed: UInt32) -> Float {
            let px = u * Float(period), py = v * Float(period)
            let ix = Int(floor(px)), iy = Int(floor(py))
            let fx = px - Float(ix), fy = py - Float(iy)
            let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
            func g(_ dx: Int, _ dy: Int) -> Float {
                hash3(((ix + dx) % period + period) % period, ((iy + dy) % period + period) % period, 0, seed)
            }
            let a = g(0, 0) * (1 - sx) + g(1, 0) * sx
            let b = g(0, 1) * (1 - sx) + g(1, 1) * sx
            return a * (1 - sy) + b * sy
        }
        var covBytes = [UInt8](repeating: 0, count: cn * cn)
        for y in 0..<cn {
            let vf = Float(y) / Float(cn)
            for x in 0..<cn {
                let uf = Float(x) / Float(cn)
                let wx = (valNoise2D(uf, vf, period: 4, seed: 301) - 0.5) * 0.16
                let wy = (valNoise2D(uf, vf, period: 4, seed: 409) - 0.5) * 0.16
                let f = valNoise2D(uf + wx, vf + wy, period: 4, seed: 521) * 0.52
                    + valNoise2D(uf + wx, vf + wy, period: 8, seed: 613) * 0.30
                    + valNoise2D(uf, vf, period: 16, seed: 733) * 0.18
                let cov = Self.smoothstep(0.54, 0.80, f)
                covBytes[y * cn + x] = UInt8(cov * 255.0)
            }
        }
        let desc2D = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: cn, height: cn, mipmapped: false)
        desc2D.usage = [.shaderRead]
        desc2D.storageMode = .shared
        if let t2 = device.makeTexture(descriptor: desc2D) {
            covBytes.withUnsafeBytes { raw in
                t2.replace(region: MTLRegionMake2D(0, 0, cn, cn), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: cn)
            }
            cloudCovTex = t2
        }
    }

    // MARK: - Geometry Builders (Coarse Terrain, Dynamic Patch with Skirt, Water, Plinth)

    private func buildCoarseTerrainAndPlinth() {
        let sx = 384
        let sz = max(128, Int(round(Float(sx) * Float(gridH) / Float(gridW))))
        let nx = sx + 1
        let nz = sz + 1

        var verts = [PatchVertGPU]()
        verts.reserveCapacity(nx * nz)
        for j in 0..<nz {
            let v = Float(j) / Float(sz)
            for i in 0..<nx {
                let u = Float(i) / Float(sx)
                verts.append(PatchVertGPU(xz: SIMD2(u, v), skirt: 0))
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
                indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }

        coarseVertBuf = verts.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        coarseIdxBuf = indices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        coarseIdxCount = indices.count

        // Geological cross-section plinth along all 4 perimeter edges
        var plinth: [PlinthVertGPU] = []
        plinth.reserveCapacity((sx + sz) * 12)
        func emitEdge(_ u0: Float, _ v0: Float, _ u1: Float, _ v1: Float, _ n: SIMD3<Float>) {
            let aTop = PlinthVertGPU(uv: SIMD2(u0, v0), sideNrm: n, isBottom: 0)
            let bTop = PlinthVertGPU(uv: SIMD2(u1, v1), sideNrm: n, isBottom: 0)
            let aBot = PlinthVertGPU(uv: SIMD2(u0, v0), sideNrm: n, isBottom: 1)
            let bBot = PlinthVertGPU(uv: SIMD2(u1, v1), sideNrm: n, isBottom: 1)
            plinth.append(contentsOf: [aTop, aBot, bTop, bTop, aBot, bBot])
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
        // Watertight bottom cap at botY (-2.8) so diorama is a solid museum slab from any angle
        let botN = SIMD3<Float>(0, -1, 0)
        let b00 = PlinthVertGPU(uv: SIMD2(0, 0), sideNrm: botN, isBottom: 1)
        let b10 = PlinthVertGPU(uv: SIMD2(1, 0), sideNrm: botN, isBottom: 1)
        let b01 = PlinthVertGPU(uv: SIMD2(0, 1), sideNrm: botN, isBottom: 1)
        let b11 = PlinthVertGPU(uv: SIMD2(1, 1), sideNrm: botN, isBottom: 1)
        plinth.append(contentsOf: [b00, b10, b01, b10, b11, b01])
        plinthVertBuf = plinth.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        plinthVertCount = plinth.count
    }

    private func buildPatchMesh() {
        let N = patchBakeN
        let R = 4 * (N - 1)
        var ring = [UInt32]()
        ring.reserveCapacity(R)
        for x in 0..<N { ring.append(UInt32(x)) }
        for y in 1..<N { ring.append(UInt32(y * N + N - 1)) }
        for x in stride(from: N - 2, through: 0, by: -1) { ring.append(UInt32((N - 1) * N + x)) }
        for y in stride(from: N - 2, through: 1, by: -1) { ring.append(UInt32(y * N)) }

        var verts = [PatchVertGPU]()
        verts.reserveCapacity(N * N + R)
        let inv = 1.0 / Float(N - 1)
        for j in 0..<N {
            let v = Float(j) * inv
            for i in 0..<N {
                verts.append(PatchVertGPU(xz: SIMD2(Float(i) * inv, v), skirt: 0))
            }
        }
        for rIdx in ring {
            let p = verts[Int(rIdx)].xz
            verts.append(PatchVertGPU(xz: p, skirt: 1))
        }

        var indices = [UInt32]()
        indices.reserveCapacity((N - 1) * (N - 1) * 6 + R * 6)
        for j in 0..<(N - 1) {
            let r0 = UInt32(j * N)
            let r1 = UInt32((j + 1) * N)
            for i in 0..<(N - 1) {
                let ui = UInt32(i)
                let a = r0 + ui, b = a + 1, c = r1 + ui, d = c + 1
                indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }
        let baseSkirt = UInt32(N * N)
        for k in 0..<R {
            let k1 = (k + 1) % R
            let a = ring[k], b = ring[k1]
            let sa = baseSkirt + UInt32(k), sb = baseSkirt + UInt32(k1)
            indices.append(contentsOf: [a, b, sa, b, sb, sa])
        }

        patchVertBuf = verts.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        patchIdxBuf = indices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        patchIdxCount = indices.count
    }

    /// Independent optical water surface mesh (ocean at y=0, lakes at water surface elevation, dry land buried at -40).
    private func buildWaterMesh(waterClean: [Float]) {
        let step = max(1, gridW / 256)
        let gw = (gridW - 1 + step - 1) / step + 1
        let gh = (gridH - 1 + step - 1) / step + 1
        let dx = sceneSizeX / Float(max(1, gridW - 1))
        let dz = sceneSizeZ / Float(max(1, gridH - 1))

        var verts = [WaterVertGPU]()
        verts.reserveCapacity(gw * gh)
        for gy in 0..<gh {
            let cy = min(gridH - 1, gy * step)
            for gx in 0..<gw {
                let cx = min(gridW - 1, gx * step)
                var lv: Float = -Float.greatestFiniteMagnitude
                var near: Float = 0
                for oy in -2...2 {
                    let y = cy + oy
                    if y < 0 || y >= gridH { continue }
                    for ox in -2...2 {
                        let x = cx + ox
                        if x < 0 || x >= gridW { continue }
                        let v = waterClean[y * gridW + x]
                        if v < -5.0 { continue }
                        if v > lv { lv = v }
                        if v > 0.002 {
                            near = max(near, 1.0 - hypot(Float(ox), Float(oy)) / 2.5)
                        }
                    }
                }
                let finalLv: Float = (lv < -5.0) ? -40.0 : lv
                verts.append(WaterVertGPU(
                    xz: SIMD2(Float(cx) * dx - sceneSizeX * 0.5, Float(cy) * dz - sceneSizeZ * 0.5),
                    levelKm: finalLv,
                    cover: near
                ))
            }
        }

        var indices = [UInt32]()
        indices.reserveCapacity((gw - 1) * (gh - 1) * 6)
        for j in 0..<(gh - 1) {
            let r0 = UInt32(j * gw)
            let r1 = UInt32((j + 1) * gw)
            for i in 0..<(gw - 1) {
                let ui = UInt32(i)
                let a = r0 + ui, b = a + 1, c = r1 + ui, d = c + 1
                // Skip quads completely buried under dry land
                if verts[Int(a)].levelKm < -10 && verts[Int(b)].levelKm < -10 && verts[Int(c)].levelKm < -10 && verts[Int(d)].levelKm < -10 {
                    continue
                }
                indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }

        waterVertBuf = verts.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        waterIdxBuf = indices.isEmpty ? nil : indices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        waterIdxCount = indices.count
    }

    // MARK: - 7 Procedural Miniature & Tree Prototypes (miniatures.ts exact geometry)

    private final class MiniMeshBuilder {
        var verts: [MiniVertGPU] = []
        var idx: [UInt16] = []

        func tri(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, part: Float, ao: (Float, Float, Float) = (1, 1, 1), nrms: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)? = nil) {
            let rawN = simd_cross(b - a, c - a)
            let len = simd_length(rawN)
            let faceN = len > 1e-6 ? (rawN / len) : SIMD3<Float>(0, 1, 0)
            let base = UInt16(verts.count)
            verts.append(MiniVertGPU(pos: a, nrm: nrms?.0 ?? faceN, part: part, ao: ao.0))
            verts.append(MiniVertGPU(pos: b, nrm: nrms?.1 ?? faceN, part: part, ao: ao.1))
            verts.append(MiniVertGPU(pos: c, nrm: nrms?.2 ?? faceN, part: part, ao: ao.2))
            idx.append(contentsOf: [base, base + 1, base + 2])
        }

        func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, part: Float, ao: (Float, Float) = (1, 1)) {
            tri(a, b, c, part: part, ao: (ao.0, ao.0, ao.1))
            tri(a, c, d, part: part, ao: (ao.0, ao.1, ao.1))
        }

        func walls(x: Float, z: Float, y0: Float, y1: Float) {
            let pts: [SIMD2<Float>] = [SIMD2(-x, z), SIMD2(x, z), SIMD2(x, -z), SIMD2(-x, -z)]
            for i in 0..<4 {
                let a = pts[i], b = pts[(i + 1) % 4]
                quad(SIMD3(a.x, y0, a.y), SIMD3(b.x, y0, b.y), SIMD3(b.x, y1, b.y), SIMD3(a.x, y1, a.y), part: 0, ao: (0.62, 1.0))
            }
        }

        func ring(n: Int, r0: Float, y0: Float, r1: Float, y1: Float, part: Float, ao: (Float, Float), turn: Float = 0) {
            let s = atan2(r0 - r1, y1 - y0)
            func at(_ k: Int, _ r: Float, _ y: Float) -> SIMD3<Float> {
                let a = (Float(k) / Float(n)) * Float.pi * 2.0 + turn
                return SIMD3(cos(a) * r, y, sin(a) * r)
            }
            func nm(_ k: Int) -> SIMD3<Float> {
                let a = (Float(k) / Float(n)) * Float.pi * 2.0 + turn
                return SIMD3(cos(a) * cos(s), sin(s), sin(a) * cos(s))
            }
            for k in 0..<n {
                let a = at(k, r0, y0), b = at(k + 1, r0, y0)
                let c = at(k + 1, r1, y1), d = at(k, r1, y1)
                let nk = nm(k), nk1 = nm(k + 1)
                tri(b, a, d, part: part, ao: (ao.0, ao.0, ao.1), nrms: (nk1, nk, nk))
                if r1 > 0.0001 {
                    tri(b, d, c, part: part, ao: (ao.0, ao.1, ao.1), nrms: (nk1, nk, nk1))
                }
            }
        }

        func build(device: MTLDevice) -> ProtoMesh {
            let vb = verts.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
            let ib = idx.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)! }
            return ProtoMesh(vertBuf: vb, idxBuf: ib, idxCount: idx.count)
        }
    }

    private func buildPrototypeMeshes() {
        // 0: Gable house
        let gable = MiniMeshBuilder()
        do {
            let x: Float = 0.5, z: Float = 0.5, h: Float = 0.52
            gable.walls(x: x, z: z, y0: -0.6, y1: h)
            let ex = x + 0.08, ez = z + 0.1, y = h - 0.05
            gable.quad(SIMD3(-ex, y, ez), SIMD3(ex, y, ez), SIMD3(ex, 1, 0), SIMD3(-ex, 1, 0), part: 1, ao: (0.9, 1.05))
            gable.quad(SIMD3(ex, y, -ez), SIMD3(-ex, y, -ez), SIMD3(-ex, 1, 0), SIMD3(ex, 1, 0), part: 1, ao: (0.9, 1.05))
            gable.tri(SIMD3(x, h, z), SIMD3(x, h, -z), SIMD3(x, 0.96, 0), part: 0)
            gable.tri(SIMD3(-x, h, -z), SIMD3(-x, h, z), SIMD3(-x, 0.96, 0), part: 0)
        }

        // 1: Hip (East Asian flared 4-slope roof)
        let hip = MiniMeshBuilder()
        do {
            let x: Float = 0.5, z: Float = 0.5, h: Float = 0.52
            hip.walls(x: x, z: z, y0: -0.6, y1: h)
            let ex = x + 0.08, ez = z + 0.1, y = h - 0.05
            let rx: Float = 0.24, k: Float = 0.74
            let mx = ex * 0.62 + rx * 0.38, mz = ez * 0.5
            let tiers: [SIMD3<Float>] = [SIMD3(ex, y, ez), SIMD3(mx, y + (1 - y) * (1 - k) * 1.5, mz), SIMD3(rx, 1, 0)]
            for i in 0..<2 {
                let a = tiers[i], b = tiers[i + 1]
                let ao: (Float, Float) = i == 1 ? (1.0, 1.08) : (0.85, 1.0)
                hip.quad(SIMD3(-a.x, a.y, a.z), SIMD3(a.x, a.y, a.z), SIMD3(b.x, b.y, b.z), SIMD3(-b.x, b.y, b.z), part: 1, ao: ao)
                hip.quad(SIMD3(a.x, a.y, -a.z), SIMD3(-a.x, a.y, -a.z), SIMD3(-b.x, b.y, -b.z), SIMD3(b.x, b.y, -b.z), part: 1, ao: ao)
                hip.quad(SIMD3(a.x, a.y, a.z), SIMD3(a.x, a.y, -a.z), SIMD3(b.x, b.y, -b.z), SIMD3(b.x, b.y, b.z), part: 1, ao: ao)
                hip.quad(SIMD3(-a.x, a.y, -a.z), SIMD3(-a.x, a.y, a.z), SIMD3(-b.x, b.y, b.z), SIMD3(-b.x, b.y, -b.z), part: 1, ao: ao)
            }
        }

        // 2: Flat courtyard house / rampart wall segment
        let flat = MiniMeshBuilder()
        do {
            let x: Float = 0.5, z: Float = 0.5
            flat.walls(x: x, z: z, y0: -0.6, y1: 1.0)
            flat.quad(SIMD3(-x, 0.92, z), SIMD3(x, 0.92, z), SIMD3(x, 0.92, -z), SIMD3(-x, 0.92, -z), part: 1, ao: (0.9, 0.9))
        }

        // 3: Spire tower
        let spire = MiniMeshBuilder()
        spire.walls(x: 0.5, z: 0.5, y0: -0.3, y1: 0.6)
        spire.ring(n: 4, r0: 0.82, y0: 0.58, r1: 0, y1: 1.0, part: 1, ao: (0.9, 1.1), turn: Float.pi / 4)

        // 4: Dome
        let dome = MiniMeshBuilder()
        dome.ring(n: 10, r0: 0.5, y0: -0.2, r1: 0.5, y1: 0.25, part: 0, ao: (0.8, 1.0))
        for i in 0..<4 {
            let a = (Float(i) / 4.0) * (Float.pi * 0.5)
            let b = (Float(i + 1) / 4.0) * (Float.pi * 0.5)
            dome.ring(n: 10, r0: 0.52 * cos(a), y0: 0.25 + 0.6 * sin(a), r1: i == 3 ? 0 : 0.52 * cos(b), y1: 0.25 + 0.6 * sin(b), part: 1, ao: (0.9 + 0.04 * Float(i), 0.95 + 0.04 * Float(i)))
        }

        // 5: Conifer (3-tier layered evergreen + trunk)
        let conifer = MiniMeshBuilder()
        conifer.ring(n: 5, r0: 0.09, y0: -0.18, r1: 0.07, y1: 0.20, part: 0, ao: (0.7, 0.8))
        conifer.ring(n: 7, r0: 0.50, y0: 0.14, r1: 0.12, y1: 0.54, part: 1, ao: (0.52, 1.0))
        conifer.ring(n: 7, r0: 0.39, y0: 0.38, r1: 0.09, y1: 0.76, part: 1, ao: (0.62, 1.05), turn: 0.3)
        conifer.ring(n: 7, r0: 0.26, y0: 0.62, r1: 0.0, y1: 1.0, part: 1, ao: (0.72, 1.15), turn: 0.6)

        // 6: Broadleaf (clustered multi-lobe crown + trunk)
        let broadleaf = MiniMeshBuilder()
        broadleaf.ring(n: 5, r0: 0.08, y0: -0.18, r1: 0.06, y1: 0.42, part: 0, ao: (0.7, 0.8))
        func addOctaBlob(_ cx: Float, _ cy: Float, _ cz: Float, _ r: Float) {
            let dirs: [SIMD3<Float>] = [
                SIMD3(0, 1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1), SIMD3(-1, 0, 0), SIMD3(0, 0, -1), SIMD3(0, -1, 0)
            ]
            let faces: [(Int, Int, Int)] = [
                (0, 2, 1), (0, 3, 2), (0, 4, 3), (0, 1, 4),
                (5, 1, 2), (5, 2, 3), (5, 3, 4), (5, 4, 1)
            ]
            for (ia, ib, ic) in faces {
                let na = dirs[ia], nb = dirs[ib], nc = dirs[ic]
                let pa = SIMD3(cx + na.x * r, cy + na.y * r * 0.86, cz + na.z * r)
                let pb = SIMD3(cx + nb.x * r, cy + nb.y * r * 0.86, cz + nb.z * r)
                let pc = SIMD3(cx + nc.x * r, cy + nc.y * r * 0.86, cz + nc.z * r)
                let aoA = 0.55 + 0.55 * max(0, min(1, (pa.y - 0.2) / 0.75))
                let aoB = 0.55 + 0.55 * max(0, min(1, (pb.y - 0.2) / 0.75))
                let aoC = 0.55 + 0.55 * max(0, min(1, (pc.y - 0.2) / 0.75))
                broadleaf.tri(pa, pb, pc, part: 1, ao: (aoA, aoB, aoC), nrms: (na, nb, nc))
            }
        }
        addOctaBlob(0, 0.62, 0, 0.42)
        addOctaBlob(0.24, 0.52, 0.12, 0.29)
        addOctaBlob(-0.22, 0.54, 0.16, 0.28)
        addOctaBlob(-0.04, 0.55, -0.24, 0.28)

        protoMeshes = [gable, hip, flat, spire, dome, conifer, broadleaf].map { $0.build(device: device) }
    }

    // MARK: - Cultural Towns + 35k Instanced 3D Forests (miniatures.ts port)

    private static func parseHexLinear(_ hex: String, fallback: SIMD3<Float>) -> SIMD3<Float> {
        let s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("#"), s.count == 7, let v = UInt32(s.dropFirst(), radix: 16) else { return fallback }
        let r = pow(Float((v >> 16) & 0xff) / 255.0, 2.2)
        let g = pow(Float((v >> 8) & 0xff) / 255.0, 2.2)
        let b = pow(Float(v & 0xff) / 255.0, 2.2)
        return SIMD3(r, g, b)
    }

    private func buildCulturalMiniaturesAndForests(
        fields: WorldFieldData,
        summary: WorldSummary?,
        bundle: AerialBundleData?,
        reliefData: Data
    ) {
        var batches: [[MiniInstGPU]] = Array(repeating: [], count: 7)
        let W = gridW
        let H = gridH
        let SX = sceneSizeX
        let SZ = sceneSizeZ

        var rngState: UInt64 = 0x9E3779B97F4A7C15
        if let seedStr = bundle?.meta.seed {
            for b in seedStr.utf8 { rngState = (rngState &* 1315423911) ^ UInt64(b) }
        }
        @inline(__always) func rand() -> Float {
            rngState ^= rngState >> 12
            rngState ^= rngState << 25
            rngState ^= rngState >> 27
            let v = rngState &* 2685821657736338717
            return Float(v >> 40) / Float(1 << 24)
        }

        let elev = reliefData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let water = fields.water.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let biome = fields.biome.withUnsafeBytes { Array($0.bindMemory(to: UInt8.self)) }
        let temp = fields.temperature.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let maskRGBA = bundle?.maskRGBA.withUnsafeBytes { Array($0.bindMemory(to: UInt8.self)) } ?? []
        let rrRGBA = bundle?.roadRiverRGBA.withUnsafeBytes { Array($0.bindMemory(to: UInt8.self)) } ?? []
        let rrW = bundle?.meta.colorW ?? W
        let rrH = bundle?.meta.colorH ?? H

        // Simple spatial occupancy bitset (cells = 0.08 world units -> ~1250x780 = 120 KB)
        let cellSz: Float = 0.08
        let occW = max(1, Int(ceil(SX / cellSz)))
        let occH = max(1, Int(ceil(SZ / cellSz)))
        var occ = [UInt8](repeating: 0, count: occW * occH)
        @inline(__always) func isTaken(_ x: Float, _ z: Float) -> Bool {
            let ix = Int((x + SX * 0.5) / cellSz)
            let iz = Int((z + SZ * 0.5) / cellSz)
            guard ix >= 0, iz >= 0, ix < occW, iz < occH else { return true }
            return occ[iz * occW + ix] != 0
        }
        func markDisc(_ cx: Float, _ cz: Float, _ r: Float) {
            let x0 = max(0, Int((cx - r + SX * 0.5) / cellSz))
            let x1 = min(occW - 1, Int((cx + r + SX * 0.5) / cellSz))
            let z0 = max(0, Int((cz - r + SZ * 0.5) / cellSz))
            let z1 = min(occH - 1, Int((cz + r + SZ * 0.5) / cellSz))
            let r2 = r * r
            for iz in z0...z1 {
                let wz = (Float(iz) + 0.5) * cellSz - SZ * 0.5
                let dz = wz - cz
                for ix in x0...x1 {
                    let wx = (Float(ix) + 0.5) * cellSz - SX * 0.5
                    let dx = wx - cx
                    if dx * dx + dz * dz <= r2 { occ[iz * occW + ix] = 1 }
                }
            }
        }

        @inline(__always) func gridIdx(_ x: Float, _ z: Float) -> (Int, Int, Int) {
            let gx = max(1, min(W - 2, Int(((x / SX + 0.5) * Float(W - 1)).rounded())))
            let gy = max(1, min(H - 2, Int(((z / SZ + 0.5) * Float(H - 1)).rounded())))
            return (gx, gy, gy * W + gx)
        }
        @inline(__always) func isWet(_ x: Float, _ z: Float) -> Bool {
            let (_, _, idx) = gridIdx(x, z)
            guard idx < elev.count else { return true }
            if elev[idx] <= 0.004 { return true }
            if idx < water.count && water[idx].isFinite && water[idx] > 0.001 { return true }
            if !rrRGBA.isEmpty {
                let rx = max(0, min(rrW - 1, Int((x / SX + 0.5) * Float(rrW - 1))))
                let ry = max(0, min(rrH - 1, Int((z / SZ + 0.5) * Float(rrH - 1))))
                if rrRGBA[(ry * rrW + rx) * 4 + 2] > 95 { return true } // river channel
            }
            return false
        }
        let vsApprox = reliefScale(exaggeration: 1.4)
        let slopeScale = Float(W - 1) * 0.5 / SX * vsApprox
        @inline(__always) func slopeAt(_ x: Float, _ z: Float) -> Float {
            let (_, _, c) = gridIdx(x, z)
            guard c > W && c + W < elev.count else { return 0 }
            let dx = elev[c + 1] - elev[c - 1]
            let dz = elev[c + W] - elev[c - W]
            return hypot(dx, dz) * slopeScale
        }

        // 1. Cultural miniature towns + orbital city-light glow map (512x320 R8Unorm = 160 KB)
        let clW = 512
        let clH = max(128, Int(round(512.0 * Float(H) / Float(W))))
        var clBytes = [UInt8](repeating: 0, count: clW * clH)
        func stampCityGlow(_ wx: Float, _ wz: Float, _ radiusWorld: Float, _ peak: Float) {
            let u = wx / SX + 0.5
            let v = wz / SZ + 0.5
            let cx = u * Float(clW - 1)
            let cy = v * Float(clH - 1)
            let rx = max(2.0, radiusWorld / SX * Float(clW))
            let ry = max(2.0, radiusWorld / SZ * Float(clH))
            let x0 = max(0, Int(floor(cx - rx * 2.2)))
            let x1 = min(clW - 1, Int(ceil(cx + rx * 2.2)))
            let y0 = max(0, Int(floor(cy - ry * 2.2)))
            let y1 = min(clH - 1, Int(ceil(cy + ry * 2.2)))
            for py in y0...y1 {
                let dy = (Float(py) - cy) / ry
                for px in x0...x1 {
                    let dx = (Float(px) - cx) / rx
                    let d2 = dx * dx + dy * dy
                    if d2 > 4.5 { continue }
                    let g = exp(-d2 * 1.15) * peak
                    let val = UInt8(min(255.0, max(0.0, g * 255.0)))
                    let idx = py * clW + px
                    if val > clBytes[idx] { clBytes[idx] = val }
                }
            }
        }

        let cities = bundle?.meta.cities ?? []
        cityCount = cities.count
        let roofKindIndex: (String) -> Int = { r in
            switch r {
            case "hip": return 1
            case "flat": return 2
            default: return 0
            }
        }
        func addBuilding(_ kind: Int, _ x: Float, _ z: Float, _ yaw: Float, _ yLift: Float, _ sx: Float, _ sy: Float, _ sz: Float, _ wall: SIMD3<Float>, _ roof: SIMD3<Float>, shade: Float = 1.0, lit: Float = 1.0) {
            batches[kind].append(MiniInstGPU(
                posXZ: SIMD2(x, z),
                yaw: yaw,
                yLift: yLift,
                scaleXYZ: SIMD3(sx, sy, sz),
                kindFlags: 1.0,
                colorA: SIMD4(wall, shade),
                colorB: SIMD4(roof, lit)
            ))
        }

        for city in cities.prefix(180) {
            let cx = (Float(city.x) / Float(max(1, W - 1)) - 0.5) * SX
            let cz = (Float(city.y) / Float(max(1, H - 1)) - 0.5) * SZ
            if isWet(cx, cz) { continue }

            let wallPal = city.walls.map { Self.parseHexLinear($0, fallback: SIMD3(0.68, 0.60, 0.44)) }
            let roofPal = city.roofs.map { Self.parseHexLinear($0, fallback: SIMD3(0.38, 0.12, 0.06)) }
            let specialRoof = city.landmarkRoof.isEmpty ? (roofPal.first ?? SIMD3(0.38, 0.12, 0.06)) : Self.parseHexLinear(city.landmarkRoof, fallback: SIMD3(0.38, 0.12, 0.06))
            let stoneCol = Self.parseHexLinear(city.rampart, fallback: SIMD3(0.34, 0.31, 0.28))

            func pickWall() -> SIMD3<Float> { wallPal.isEmpty ? SIMD3(0.68, 0.60, 0.44) : wallPal[Int(rand() * Float(wallPal.count)) % wallPal.count] }
            func pickRoof() -> SIMD3<Float> { roofPal.isEmpty ? SIMD3(0.38, 0.12, 0.06) : roofPal[Int(rand() * Float(roofPal.count)) % roofPal.count] }

            let isCap = (city.kind == "capital")
            let R: Float = isCap ? 0.58 : (0.30 + min(0.14, max(0, Float(city.weight) - 3000) / 3500.0))
            let hw = Float(city.size.count > 0 ? city.size[0] : 0.062)
            let hd = Float(city.size.count > 1 ? city.size[1] : 0.050)
            let hh = Float(city.size.count > 2 ? city.size[2] : 0.060)
            let isGrid = (city.plan == "grid")
            let face: Float = isGrid ? 0 : rand() * Float.pi
            let core: Float = isCap ? 0.14 : 0.085
            let rIdx = roofKindIndex(city.roof)

            // Central landmark (spire cathedral / dome mosque / pagoda / keep)
            if slopeAt(cx, cz) < 0.55 {
                let k: Float = isCap ? 1.45 : 0.95
                let cf = cos(face), sf = sin(face)
                func at(_ u: Float, _ v: Float) -> (Float, Float) {
                    (cx + (cf * u + sf * v) * k, cz + (cf * v - sf * u) * k)
                }
                let lw = pickWall()
                switch city.landmark {
                case "spire":
                    let p1 = at(0.02, 0), p2 = at(0.045, 0), p3 = at(-0.075, 0)
                    addBuilding(0, p1.0, p1.1, face, 0, 0.15 * k, 0.12 * k, 0.07 * k, lw, specialRoof)
                    addBuilding(0, p2.0, p2.1, face + Float.pi * 0.5, 0, 0.13 * k, 0.11 * k, 0.05 * k, lw, specialRoof)
                    addBuilding(3, p3.0, p3.1, face, 0, 0.05 * k, 0.29 * k, 0.05 * k, lw, specialRoof)
                case "dome":
                    let p1 = at(0, 0), p2 = at(-0.085, -0.085)
                    addBuilding(2, p1.0, p1.1, face, 0, 0.15 * k, 0.07 * k, 0.15 * k, lw, lw)
                    addBuilding(4, p1.0, p1.1, face, 0.065 * k, 0.11 * k, 0.10 * k, 0.11 * k, lw, specialRoof)
                    addBuilding(3, p2.0, p2.1, face, 0, 0.026 * k, 0.26 * k, 0.026 * k, lw, specialRoof)
                default:
                    let keep = (city.landmark == "keep")
                    let lift: Float = keep ? 0.045 * k : 0
                    if keep {
                        addBuilding(2, cx, cz, face, 0, 0.17 * k, lift, 0.15 * k, stoneCol, stoneCol, lit: 0)
                    }
                    let tiers = keep ? 3 : 5
                    let th: Float = keep ? 0.066 * k : 0.052 * k
                    for ti in 0..<tiers {
                        let tw = (keep ? (0.13 - 0.028 * Float(ti)) : (0.092 - 0.011 * Float(ti))) * k
                        addBuilding(1, cx, cz, face, lift + Float(ti) * th * 0.78, tw, th * (ti == tiers - 1 ? 1.25 : 1.0), tw * (keep ? 0.86 : 1.0), lw, specialRoof)
                    }
                }
            }

            func putHouse(_ x: Float, _ z: Float, _ turn: Float) {
                let d = hypot(x - cx, z - cz)
                if isWet(x, z) || isTaken(x, z) || slopeAt(x, z) > 0.65 { return }
                let e = d / R
                if rand() < e * e * (isCap ? 0.35 : 0.58) { return }
                let s = 0.85 + rand() * 0.35
                let tall = (1.25 - 0.4 * e) * (0.85 + rand() * 0.4)
                addBuilding(rIdx, x, z, turn, 0, hw * s, hh * tall, hd * s, pickWall(), pickRoof(), shade: 0.90 + rand() * 0.20)
            }

            let step = isGrid ? hw * 1.45 : hw * 1.22
            if isGrid {
                let reach = Int(ceil(R / step))
                for j in -reach...reach {
                    for i in -reach...reach {
                        let ox = Float(i) * step
                        let oz = Float(j) * step * 0.92
                        if max(abs(ox), abs(oz)) > R * 0.92 || (abs(ox) < core && abs(oz) < core) || i == 0 { continue }
                        putHouse(cx + ox, cz + oz, 0)
                    }
                }
            } else {
                var r = core + hd
                while r < R {
                    let n = max(4, Int((Float.pi * 2.0 * r) / (hw * 1.32)))
                    let a0 = rand() * Float.pi * 2.0
                    for k in 0..<n {
                        let a = a0 + (Float(k) / Float(n)) * Float.pi * 2.0 + (rand() - 0.5) * 0.12
                        let rr = r + (rand() - 0.5) * hd * 0.5
                        putHouse(cx + cos(a) * rr, cz + sin(a) * rr, Float.pi * 0.5 - a + (rand() - 0.5) * 0.25)
                    }
                    r += hd * 1.75
                }
            }

            // Capital stone ramparts & corner towers
            if isCap {
                let rampR = R * (isGrid ? 1.02 : 1.08)
                var rpts: [SIMD2<Float>] = []
                if isGrid {
                    let n = 6
                    for side in 0..<4 {
                        for i in 0..<n {
                            let t = (Float(i) / Float(n)) * 2.0 - 1.0
                            rpts.append(side == 0 ? SIMD2(t, -1) : side == 1 ? SIMD2(1, t) : side == 2 ? SIMD2(-t, 1) : SIMD2(-1, -t))
                        }
                    }
                } else {
                    for i in 0..<20 {
                        let a = (Float(i) / 20.0) * Float.pi * 2.0
                        rpts.append(SIMD2(cos(a), sin(a)))
                    }
                }
                let towers = isGrid ? 3 : 4
                let towerKind = (rIdx == 2) ? 2 : (isGrid ? 1 : 3)
                for i in 0..<rpts.count {
                    let a = SIMD2(cx, cz) + rpts[i] * rampR
                    let b = SIMD2(cx, cz) + rpts[(i + 1) % rpts.count] * rampR
                    let badA = isWet(a.x, a.y) || slopeAt(a.x, a.y) > 0.72
                    let badB = isWet(b.x, b.y) || slopeAt(b.x, b.y) > 0.72
                    let ang = atan2(-(b.y - a.y), b.x - a.x)
                    if !badA && i % towers == 0 {
                        addBuilding(towerKind, a.x, a.y, ang, 0, 0.042, rIdx == 2 ? 0.075 : 0.105, 0.042, stoneCol, rIdx == 2 ? stoneCol : specialRoof, lit: 0)
                    }
                    if badA || badB { continue }
                    let segLen = hypot(b.x - a.x, b.y - a.y)
                    let m = max(1, Int(round(segLen / 0.06)))
                    for k in 0..<m {
                        let t = (Float(k) + 0.5) / Float(m)
                        let px = a.x + (b.x - a.x) * t
                        let pz = a.y + (b.y - a.y) * t
                        addBuilding(2, px, pz, ang, 0, segLen / Float(m) + 0.004, 0.05, 0.02, stoneCol, stoneCol, lit: 0)
                    }
                }
            }
            markDisc(cx, cz, R * (isCap ? 1.25 : 1.12))
            stampCityGlow(cx, cz, R * (isCap ? 2.4 : 1.8), isCap ? 1.0 : 0.78)
        }

        let clDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: clW, height: clH, mipmapped: false)
        clDesc.usage = [.shaderRead]
        clDesc.storageMode = .shared
        if let tCL = device.makeTexture(descriptor: clDesc) {
            clBytes.withUnsafeBytes { raw in
                tCL.replace(region: MTLRegionMake2D(0, 0, clW, clH), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: clW)
            }
            cityLightTex = tCL
        }

        // 2. Instanced 3D Forests (30k-45k conifers & broadleaf trees, miniatures.ts STANDS palettes)
        if !maskRGBA.isEmpty {
            let maxTrees: Float = 42000.0
            var forestArea: Float = 0
            for i in 0..<(W * H) {
                if elev[i] > 0.004 {
                    forestArea += pow(Float(maskRGBA[i * 4]) / 255.0, 1.4)
                }
            }
            forestArea *= (SX * SZ) / Float(W * H)
            let gap = max(0.115, sqrt(max(1.0, forestArea) / maxTrees))
            let grow = min(1.45, max(1.0, gap / 0.105))
            let cols = Int(SX / gap)
            let rows = Int(SZ / gap)

            let trunkCol = Self.parseHexLinear("#5d4632", fallback: SIMD3(0.11, 0.06, 0.03))
            let needleCols = ["#3d5c3a", "#34533a", "#486542"].map { Self.parseHexLinear($0, fallback: SIMD3(0.05, 0.11, 0.05)) }
            let leafTemp = ["#6a8a3e", "#5c7d3a", "#7f9446", "#87853f"].map { Self.parseHexLinear($0, fallback: SIMD3(0.14, 0.24, 0.06)) }
            let leafTrop = ["#3f7035", "#4c7d38", "#5f8a3c"].map { Self.parseHexLinear($0, fallback: SIMD3(0.06, 0.16, 0.04)) }
            let leafSav = ["#8a9148", "#7d8a42"].map { Self.parseHexLinear($0, fallback: SIMD3(0.24, 0.26, 0.07)) }

            for j in 0..<rows {
                for i in 0..<cols {
                    let x = (Float(i) + 0.15 + rand() * 0.7) * gap - SX * 0.5
                    let z = (Float(j) + 0.15 + rand() * 0.7) * gap - SZ * 0.5
                    if max(abs(x) - SX * 0.5, abs(z) - SZ * 0.5) > -0.15 { continue }
                    let r0 = rand()
                    let (_, _, c) = gridIdx(x, z)
                    let f = Float(maskRGBA[c * 4]) / 255.0
                    if f < 0.06 || elev[c] < 0.008 || (c < water.count && water[c].isFinite && water[c] > 0.001) { continue }
                    let b = biome[c]
                    let (conifRatio, dens, baseSz, leaves): (Float, Float, Float, [SIMD3<Float>]) = {
                        switch b {
                        case 4:  return (0.93, 1.0,  0.155, leafTemp) // Taiga
                        case 5:  return (0.20, 1.0,  0.148, leafTemp) // TemperateForest
                        case 6:  return (0.55, 1.0,  0.175, leafTrop) // TemperateRainforest
                        case 13: return (0.00, 1.0,  0.168, leafTrop) // TropicalRainforest
                        case 12: return (0.00, 0.85, 0.148, leafTemp) // TropicalSeasonalForest
                        case 11: return (0.00, 0.50, 0.125, leafSav)  // Savanna
                        case 8:  return (0.15, 0.35, 0.090, leafSav)  // Shrubland
                        case 16: return (0.10, 0.70, 0.118, leafTrop) // Wetland
                        case 3, 14: return (1.0, 0.25, 0.088, needleCols) // Tundra/Alpine
                        default: return (0.10, 0.65, 0.118, leafTemp)
                        }
                    }()
                    let clump = 0.5 + 0.5 * sin(x * 2.1 + sin(z * 1.7) * 2.0) * sin(z * 2.3 + sin(x * 1.3) * 2.0)
                    if r0 > pow(f, 1.4) * dens * (f > 0.6 ? (0.85 + 0.3 * clump) : (2.0 * clump)) { continue }
                    let sl = slopeAt(x, z)
                    if sl > 0.92 || (sl > 0.55 && rand() < (sl - 0.55) * 2.2) { continue }
                    if elev[c - 1] <= 0 || elev[c + 1] <= 0 || elev[c - W] <= 0 || elev[c + W] <= 0 {
                        if rand() < 0.72 { continue }
                    }
                    if isTaken(x, z) { continue }
                    if !rrRGBA.isEmpty {
                        let rx = max(0, min(rrW - 1, Int((x / SX + 0.5) * Float(rrW - 1))))
                        let ry = max(0, min(rrH - 1, Int((z / SZ + 0.5) * Float(rrH - 1))))
                        let rrIdx = (ry * rrW + rx) * 4
                        if rrRGBA[rrIdx] > 80 || rrRGBA[rrIdx + 2] > 80 { continue } // keep roads & rivers clear
                    }
                    let tC = c < temp.count ? temp[c] : 12.0
                    let isPine = rand() < min(1.0, conifRatio + (sl > 0.4 ? 0.25 : 0.0) + (tC < 4.0 ? 0.30 : 0.0))
                    let s = baseSz * grow * (0.72 + rand() * 0.50)
                    let shade = 0.82 + rand() * 0.34
                    if isPine {
                        let nc = needleCols[Int(rand() * Float(needleCols.count)) % needleCols.count]
                        batches[5].append(MiniInstGPU(
                            posXZ: SIMD2(x, z), yaw: rand() * 6.28, yLift: 0,
                            scaleXYZ: SIMD3(s * 0.62, s * 1.22, s * 0.62),
                            kindFlags: 2.0,
                            colorA: SIMD4(trunkCol, shade),
                            colorB: SIMD4(nc, 0.0)
                        ))
                    } else {
                        let flatK: Float = (b == 11) ? 0.62 : 1.0
                        let kXZ = 0.85 + rand() * 0.30
                        let lc = leaves[Int(rand() * Float(leaves.count)) % leaves.count]
                        batches[6].append(MiniInstGPU(
                            posXZ: SIMD2(x, z), yaw: rand() * 6.28, yLift: 0,
                            scaleXYZ: SIMD3(s * kXZ, s * flatK, s * kXZ),
                            kindFlags: 2.0,
                            colorA: SIMD4(trunkCol, shade),
                            colorB: SIMD4(lc, 0.0)
                        ))
                    }
                }
            }
        }

        var bldgTotal = 0
        var treeTotal = 0
        for i in 0..<7 {
            let arr = batches[i]
            instCounts[i] = arr.count
            if i < 5 { bldgTotal += arr.count } else { treeTotal += arr.count }
            instBuffers[i] = arr.isEmpty ? nil : arr.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            }
        }
        miniInstanceCount = bldgTotal
        treeInstanceCount = treeTotal
    }

    public func reliefScale(exaggeration: Double) -> Float {
        let base = 6.0 / max(1.2, maxPeakKm)
        return Float(max(0.35, min(3.5, exaggeration))) * base
    }

    /// Bilinearly samples the exact baked terrain elevation (km) at world grid coordinates `(gx, gy)`
    /// so 3D city label pins land dead-center on miniature towns at any camera pitch or zoom.
    public func sampleElevationKm(gx: Double, gy: Double) -> Double {
        guard gridW > 1, gridH > 1, reliefElevKm.count >= gridW * gridH else { return 0.0 }
        let fx = max(0.0, min(Double(gridW - 1), gx))
        let fy = max(0.0, min(Double(gridH - 1), gy))
        let x0 = Int(floor(fx))
        let y0 = Int(floor(fy))
        let x1 = min(gridW - 1, x0 + 1)
        let y1 = min(gridH - 1, y0 + 1)
        let tx = Float(fx - Double(x0))
        let ty = Float(fy - Double(y0))
        let h00 = reliefElevKm[y0 * gridW + x0]
        let h10 = reliefElevKm[y0 * gridW + x1]
        let h01 = reliefElevKm[y1 * gridW + x0]
        let h11 = reliefElevKm[y1 * gridW + x1]
        let h = (h00 * (1 - tx) + h10 * tx) * (1 - ty) + (h01 * (1 - tx) + h11 * tx) * ty
        return Double(max(0.0, h))
    }

    public func worldPositionForGrid(gx: Double, gy: Double, elevKm: Double, exaggeration: Double) -> SIMD3<Float> {
        let u = Float(gx) / Float(max(1, gridW - 1))
        let v = Float(gy) / Float(max(1, gridH - 1))
        let x = (u - 0.5) * sceneSizeX
        let z = (v - 0.5) * sceneSizeZ
        let y = max(0.0, Float(elevKm)) * reliefScale(exaggeration: exaggeration)
        return SIMD3<Float>(x, y, z)
    }

    // MARK: - Daylight & Film Look Math (daylight.ts & looks.ts)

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

    private static func lookParams(for look: AerialLookID) -> LookGPU {
        switch look {
        case .natural:
            return LookGPU(params: SIMD4(1.02, 1.06, 1.04, 0.0), wb: SIMD4(1.0, 1.0, 1.0, 0), shadowTint: SIMD4(0.0, 0.0, 0.0, 0.14), highTint: SIMD4(0.0, 0.0, 0.0, 0.0), monoMix: SIMD4(0.3, 0.59, 0.11, 0))
        case .neutral:
            return LookGPU(params: SIMD4(1.0, 1.0, 1.0, 0.0), wb: SIMD4(1.0, 1.0, 1.0, 0), shadowTint: SIMD4(0, 0, 0, 0.0), highTint: SIMD4(0, 0, 0, 0.0), monoMix: SIMD4(0.3, 0.59, 0.11, 0))
        case .negative:
            return LookGPU(params: SIMD4(1.06, 0.94, 0.97, 0.025), wb: SIMD4(1.05, 1.01, 0.92, 0), shadowTint: SIMD4(0.015, 0.03, 0.055, 0.18), highTint: SIMD4(0.05, 0.02, -0.02, 0.018), monoMix: SIMD4(0.3, 0.59, 0.11, 0))
        case .slide:
            return LookGPU(params: SIMD4(0.98, 1.24, 1.15, 0.0), wb: SIMD4(1.01, 1.0, 0.98, 0), shadowTint: SIMD4(-0.01, 0.01, 0.04, 0.22), highTint: SIMD4(0.03, 0.01, -0.02, 0.010), monoMix: SIMD4(0.3, 0.59, 0.11, 0))
        case .tungsten:
            return LookGPU(params: SIMD4(1.0, 0.95, 1.12, 0.022), wb: SIMD4(1.02, 0.99, 0.96, 0), shadowTint: SIMD4(-0.02, 0.035, 0.06, 0.26), highTint: SIMD4(0.06, 0.025, -0.03, 0.022), monoMix: SIMD4(0.3, 0.59, 0.11, 0))
        case .faded:
            return LookGPU(params: SIMD4(1.08, 0.72, 0.88, 0.055), wb: SIMD4(1.04, 1.02, 0.95, 0), shadowTint: SIMD4(0.03, 0.035, 0.05, 0.16), highTint: SIMD4(0.04, 0.02, 0.0, 0.028), monoMix: SIMD4(0.3, 0.59, 0.11, 0))
        case .mono:
            return LookGPU(params: SIMD4(1.04, 0.0, 1.22, 0.018), wb: SIMD4(1.0, 1.0, 1.0, 1.0), shadowTint: SIMD4(0, 0, 0, 0.28), highTint: SIMD4(0, 0, 0, 0.035), monoMix: SIMD4(0.45, 0.43, 0.12, 0))
        case .sepia:
            return LookGPU(params: SIMD4(1.04, 0.0, 1.06, 0.035), wb: SIMD4(1.16, 0.98, 0.76, 1.0), shadowTint: SIMD4(0.05, 0.02, -0.02, 0.30), highTint: SIMD4(0.06, 0.03, -0.02, 0.028), monoMix: SIMD4(0.42, 0.46, 0.12, 0))
        }
    }

    // MARK: - Compute Bake Helper

    private func dispatchBake(
        commandBuffer: MTLCommandBuffer,
        destTex: MTLTexture,
        region: SIMD4<Float>,
        vScale: Float,
        octaves: Int32
    ) {
        guard let hTex = heightTex,
              let enc = commandBuffer.makeComputeCommandEncoder() else { return }
        var u = BakeUniforms(
            hSize: SIMD2(Float(gridW), Float(gridH)),
            mapSize: SIMD2(sceneSizeX, sceneSizeZ),
            gSize: SIMD2(Float(destTex.width), Float(destTex.height)),
            region: region,
            vScale: vScale,
            detailKm: 1.45,
            octaves: octaves,
            hasCarve: (roadRiverTex != nil) ? 1 : 0
        )
        enc.setComputePipelineState(bakePipeline)
        enc.setTexture(hTex, index: 0)
        enc.setTexture(roadRiverTex ?? fallbackZeroTex, index: 1)
        enc.setTexture(destTex, index: 2)
        enc.setBytes(&u, length: MemoryLayout<BakeUniforms>.stride, index: 0)
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        let grid = MTLSize(width: (destTex.width + 15) / 16, height: (destTex.height + 15) / 16, depth: 1)
        enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
        enc.endEncoding()
    }

    // MARK: - PreGlass Metal 3D Pass

    public func encodePreGlass(
        pass: CompositorPassContext,
        camera: OrbitCamera3D,
        viewportPt: CGSize,
        options: AerialOptionsModel,
        time: Float
    ) -> Int {
        guard hasData,
              let heightTex,
              let bakedGlobal = bakedGlobalTex,
              let bakedPatch = bakedPatchTex,
              let coarseV = coarseVertBuf,
              let coarseI = coarseIdxBuf else { return 0 }

        let targetTex = pass.activeTargetTexture
        let texW = max(1, targetTex.width)
        let texH = max(1, targetTex.height)
        let pxW = max(1, min(texW, pass.viewportPx.x))
        let pxH = max(1, min(texH, pass.viewportPx.y))
        guard let depthTex = ensureDepthTexture(width: texW, height: texH) else { return 0 }

        let aspect = Float(max(0.2, viewportPt.width / max(1.0, viewportPt.height)))
        let view = camera.viewMatrix()
        let proj = camera.projectionMatrix(aspect: aspect)
        let vp = proj * view
        let invVP = simd_inverse(vp)
        let camPos = camera.eyePosition
        let vScale = reliefScale(exaggeration: options.exaggeration)

        // 1. GPU Compute terrain bake (global once per exaggeration; dynamic high-res patch when zoomed in!)
        if abs(globalBakedReliefScale - vScale) > 0.001 {
            dispatchBake(
                commandBuffer: pass.commandBuffer,
                destTex: bakedGlobal,
                region: SIMD4(0, 0, sceneSizeX, sceneSizeZ),
                vScale: vScale,
                octaves: 4
            )
            globalBakedReliefScale = vScale
            patchBakedSize = -1.0
        }

        let camDist = simd_length(camPos - camera.target)
        var patchParams = SIMD4<Float>(0, 0, 1, 0)
        if camDist < 42.0 {
            let cx = max(-sceneSizeX * 0.48, min(sceneSizeX * 0.48, camera.target.x + (camPos.x - camera.target.x) * 0.30))
            let cz = max(-sceneSizeZ * 0.48, min(sceneSizeZ * 0.48, camera.target.z + (camPos.z - camera.target.z) * 0.30))
            let S = min(34.0, max(3.2, camDist * 1.45))
            let movedFar = simd_length(SIMD2(cx, cz) - patchBakedCenter) > max(0.3, patchBakedSize * 0.14)
            let zoomShift = patchBakedSize <= 0 || abs(log(S / max(0.1, patchBakedSize))) > 0.22
            if !patchActive || abs(patchBakedReliefScale - vScale) > 0.001 || movedFar || zoomShift {
                let oct: Int32 = (S < 6.0) ? 7 : ((S < 14.0) ? 6 : 5)
                dispatchBake(
                    commandBuffer: pass.commandBuffer,
                    destTex: bakedPatch,
                    region: SIMD4(cx, cz, S, S),
                    vScale: vScale,
                    octaves: oct
                )
                patchBakedCenter = SIMD2(cx, cz)
                patchBakedSize = S
                patchBakedReliefScale = vScale
                patchActive = true
            }
            patchParams = SIMD4(patchBakedCenter.x, patchBakedCenter.y, patchBakedSize, 1.0)
        } else {
            patchActive = false
        }

        // 2. Daylight math (Cartographer daylight.ts)
        let hr = Float(options.timeOfDay).truncatingRemainder(dividingBy: 24.0)
        let az = Float(options.sunAzimuth) * Float.pi / 180.0
        let elNoon = Float(options.sunElevation) * Float.pi / 180.0
        let noonCos = cos(elNoon)
        let noonSin = sin(elNoon)
        let noonX = sin(az) * noonCos
        let noonZ = cos(az) * noonCos
        let eastX = cos(az)
        let eastZ = -sin(az)

        let ha = (hr - 12.0) / 12.0 * Float.pi
        let cosH = cos(ha), sinH = sin(ha)
        let sunRaw = SIMD3<Float>(
            noonX * cosH + eastX * sinH,
            noonSin * cosH,
            noonZ * cosH + eastZ * sinH
        )
        let sunDir = simd_normalize(sunRaw)
        let sunElev = sunDir.y

        let moonDir = simd_normalize(SIMD3<Float>(-sunDir.x, max(0.28, -sunDir.y * 0.85 + 0.30), -sunDir.z))
        let isNight = sunElev < -0.04
        let keyDir = isNight ? moonDir : sunDir

        let day = Self.smoothstep(-0.08, 0.24, sunElev)
        let twilight = Self.smoothstep(-0.18, 0.04, sunElev) * (1.0 - Self.smoothstep(0.06, 0.30, sunElev))
        let nightAmt = 1.0 - Self.smoothstep(-0.16, 0.04, sunElev)
        let golden = Self.smoothstep(-0.04, 0.08, sunElev) * (1.0 - Self.smoothstep(0.18, 0.44, sunElev))

        let sunColNoon = SIMD3<Float>(1.00, 0.96, 0.89)
        let sunColGold = SIMD3<Float>(1.00, 0.56, 0.22)
        let sunColDusk = SIMD3<Float>(0.98, 0.36, 0.16)
        let moonCol    = SIMD3<Float>(0.44, 0.58, 0.88)

        @inline(__always) func mix3(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
            a + (b - a) * t
        }
        var keyCol = mix3(sunColNoon, sunColGold, golden)
        keyCol = mix3(keyCol, sunColDusk, twilight * 0.65)
        keyCol = mix3(keyCol, moonCol, nightAmt)

        let keyIntensity: Float = isNight ? (0.58 * nightAmt + 0.18) : (0.72 + 1.55 * day + 1.15 * golden)
        let hemiIntensity: Float = 0.16 + 0.44 * day + 0.10 * twilight
        let exposure: Float = 1.12 + 0.10 * twilight + 0.08 * nightAmt
        let cityLights: Float = Self.smoothstep(0.18, -0.02, sunElev)

        let skyTopDay  = SIMD3<Float>(0.16, 0.36, 0.64)
        let skyTopDusk = SIMD3<Float>(0.10, 0.14, 0.34)
        let skyTopNgt  = SIMD3<Float>(0.010, 0.018, 0.048)
        let skyHorDay  = SIMD3<Float>(0.64, 0.77, 0.89)
        let skyHorDusk = SIMD3<Float>(0.88, 0.42, 0.22)
        let skyHorNgt  = SIMD3<Float>(0.028, 0.046, 0.092)

        var skyTop = mix3(skyTopNgt, skyTopDay, day)
        skyTop = mix3(skyTop, skyTopDusk, twilight * 0.75)
        var skyHor = mix3(skyHorNgt, skyHorDay, day)
        skyHor = mix3(skyHor, skyHorDusk, twilight * 0.78)

        let hemiGround = mix3(SIMD3<Float>(0.04, 0.05, 0.09), SIMD3<Float>(0.22, 0.20, 0.16), day)
        let look = Self.lookParams(for: options.look)
        let shadowSoftVal = Float(UserDefaults.standard.object(forKey: "shadowSoftness") != nil ? UserDefaults.standard.double(forKey: "shadowSoftness") : 3.0)

        var uniforms = AerialUniforms(
            viewProj: vp,
            invViewProj: invVP,
            cameraPos: SIMD4<Float>(camPos.x, camPos.y, camPos.z, camDist),
            sceneSize: SIMD2<Float>(sceneSizeX, sceneSizeZ),
            hSize: SIMD2<Float>(Float(gridW), Float(gridH)),
            colorSize: SIMD2<Float>(Float(colorTex?.width ?? gridW), Float(colorTex?.height ?? gridH)),
            globalBakeSize: SIMD2<Float>(Float(globalBakeW), Float(globalBakeH)),
            patchParams: patchParams,
            reliefScale: vScale,
            time: time,
            cloudsOn: options.clouds ? 1.0 : 0.0,
            hazeOn: options.haze ? 1.0 : 0.0,
            stageOn: options.stage ? 1.0 : 0.0,
            shadowSoft: max(0.2, min(6.0, shadowSoftVal)),
            isPatchDraw: 0.0,
            viewportW: Float(pxW),
            viewportH: Float(pxH),
            keyDir: SIMD4<Float>(keyDir.x, keyDir.y, keyDir.z, keyIntensity),
            keyColor: SIMD4<Float>(keyCol.x, keyCol.y, keyCol.z, nightAmt),
            hemiSky: SIMD4<Float>(skyTop.x, skyTop.y, skyTop.z, hemiIntensity),
            hemiGround: SIMD4<Float>(hemiGround.x, hemiGround.y, hemiGround.z, cityLights),
            skyTop: SIMD4<Float>(skyTop.x, skyTop.y, skyTop.z, exposure),
            skyHorizon: SIMD4<Float>(skyHor.x, skyHor.y, skyHor.z, twilight),
            lookParams: look.params,
            lookWB: look.wb,
            lookShadowTint: look.shadowTint,
            lookHighTint: look.highTint,
            lookMonoMix: look.monoMix
        )

        guard let p = pipelines(for: targetTex.pixelFormat) else { return 0 }

        // Pass A: Sky + Coarse/Patch PBR Terrain + Plinth + Miniatures/Forests + Optical Water
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = targetTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: Double(skyHor.x), green: Double(skyHor.y), blue: Double(skyHor.z), alpha: 1.0)
        rpd.depthAttachment.texture = depthTex
        rpd.depthAttachment.loadAction = .clear
        rpd.depthAttachment.storeAction = options.clouds ? .store : .dontCare
        rpd.depthAttachment.clearDepth = 1.0

        guard let enc = pass.commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else { return 0 }
        enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(pxW), height: Double(pxH), znear: 0.0, zfar: 1.0))
        enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: pxW, height: pxH))

        var draws = 0
        let cTex = colorTex ?? fallbackWhiteTex
        let mTex = maskTex ?? fallbackZeroTex
        let m2Tex = mask2Tex ?? fallbackZeroTex
        let rrTex = roadRiverTex ?? fallbackZeroTex
        let tTex = tempTex ?? heightTex
        let covTex = cloudCovTex ?? fallbackZeroTex

        // 1. Atmospheric Sky + Stars
        enc.setRenderPipelineState(p.sky)
        enc.setDepthStencilState(depthStateNone)
        enc.setCullMode(.none)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        draws += 1

        // 2. Opaque Terrain (Coarse + Dynamic High-Res Patch)
        enc.setRenderPipelineState(p.terrain)
        enc.setDepthStencilState(depthStateWrite)
        enc.setCullMode(.none)
        enc.setVertexTexture(bakedGlobal, index: 0)
        enc.setVertexTexture(bakedPatch, index: 1)
        enc.setFragmentTexture(bakedGlobal, index: 0)
        enc.setFragmentTexture(bakedPatch, index: 1)
        enc.setFragmentTexture(cTex, index: 2)
        enc.setFragmentTexture(mTex, index: 3)
        enc.setFragmentTexture(m2Tex, index: 4)
        enc.setFragmentTexture(rrTex, index: 5)
        enc.setFragmentTexture(covTex, index: 6)
        enc.setFragmentTexture(cityLightTex ?? fallbackZeroTex, index: 7)

        uniforms.isPatchDraw = 0.0
        enc.setVertexBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
        enc.setVertexBuffer(coarseV, offset: 0, index: 1)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: coarseIdxCount, indexType: .uint32, indexBuffer: coarseI, indexBufferOffset: 0)
        draws += 1

        if patchActive, let pv = patchVertBuf, let pi = patchIdxBuf, patchIdxCount > 0 {
            uniforms.isPatchDraw = 1.0
            enc.setVertexBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
            enc.setVertexBuffer(pv, offset: 0, index: 1)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: patchIdxCount, indexType: .uint32, indexBuffer: pi, indexBufferOffset: 0)
            draws += 1
        }
        uniforms.isPatchDraw = 0.0

        // 3. Geological Rock-Strata & Ocean Cross-Section Plinth
        if options.stage, let pv = plinthVertBuf, plinthVertCount > 0 {
            enc.setRenderPipelineState(p.plinth)
            enc.setDepthStencilState(depthStateWrite)
            enc.setCullMode(.none)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
            enc.setVertexBuffer(pv, offset: 0, index: 1)
            enc.setVertexTexture(bakedGlobal, index: 0)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: plinthVertCount)
            draws += 1
        }

        // 4. Cultural 3D Miniatures & 35k Instanced 3D Trees
        if options.miniatures {
            enc.setRenderPipelineState(p.mini)
            enc.setDepthStencilState(depthStateWrite)
            enc.setCullMode(.none)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
            enc.setVertexTexture(bakedGlobal, index: 0)
            enc.setVertexTexture(bakedPatch, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
            enc.setFragmentTexture(bakedGlobal, index: 0)
            enc.setFragmentTexture(covTex, index: 1)
            for k in 0..<protoMeshes.count {
                guard let ib = instBuffers[k], instCounts[k] > 0 else { continue }
                let pm = protoMeshes[k]
                enc.setVertexBuffer(pm.vertBuf, offset: 0, index: 1)
                enc.setVertexBuffer(ib, offset: 0, index: 2)
                enc.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: pm.idxCount,
                    indexType: .uint16,
                    indexBuffer: pm.idxBuf,
                    indexBufferOffset: 0,
                    instanceCount: instCounts[k]
                )
                draws += 1
            }
        }

        // 5. Dedicated Beer-Lambert Optical Water Surface Pass (ocean + lakes)
        if let wv = waterVertBuf, let wi = waterIdxBuf, waterIdxCount > 0 {
            enc.setRenderPipelineState(p.water)
            enc.setDepthStencilState(depthStateReadOnly)
            enc.setCullMode(.none)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
            enc.setVertexBuffer(wv, offset: 0, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
            enc.setFragmentTexture(bakedGlobal, index: 0)
            enc.setFragmentTexture(bakedPatch, index: 1)
            enc.setFragmentTexture(cTex, index: 2)
            enc.setFragmentTexture(tTex, index: 3)
            enc.setFragmentTexture(covTex, index: 4)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: waterIdxCount, indexType: .uint32, indexBuffer: wi, indexBufferOffset: 0)
            draws += 1
        }

        enc.endEncoding()

        // Pass B: Depth-Aware 3D Volumetric Cumulus Cloud Raymarching (volumetric.ts port)
        if options.clouds, let vol3D = cloudNoise3DTex {
            let cpd = MTLRenderPassDescriptor()
            cpd.colorAttachments[0].texture = targetTex
            cpd.colorAttachments[0].loadAction = .load
            cpd.colorAttachments[0].storeAction = .store
            if let cEnc = pass.commandBuffer.makeRenderCommandEncoder(descriptor: cpd) {
                cEnc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(pxW), height: Double(pxH), znear: 0.0, zfar: 1.0))
                cEnc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: pxW, height: pxH))
                cEnc.setRenderPipelineState(p.cloud)
                cEnc.setCullMode(.none)
                cEnc.setFragmentBytes(&uniforms, length: MemoryLayout<AerialUniforms>.stride, index: 0)
                cEnc.setFragmentTexture(depthTex, index: 0)
                cEnc.setFragmentTexture(covTex, index: 1)
                cEnc.setFragmentTexture(vol3D, index: 2)
                cEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                cEnc.endEncoding()
                draws += 1
            }
        }

        return draws
    }

    private func ensureDepthTexture(width: Int, height: Int) -> MTLTexture? {
        if let tex = depthTexture, depthSize.x == width, depthSize.y == height { return tex }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        depthTexture = tex
        depthSize = SIMD2<Int>(width, height)
        return tex
    }

    private struct PipelineSet {
        let sky: MTLRenderPipelineState
        let terrain: MTLRenderPipelineState
        let plinth: MTLRenderPipelineState
        let mini: MTLRenderPipelineState
        let water: MTLRenderPipelineState
        let cloud: MTLRenderPipelineState
    }

    private func pipelines(for fmt: MTLPixelFormat) -> PipelineSet? {
        if let s = skyPipelines[fmt], let t = terrainPipelines[fmt], let pl = plinthPipelines[fmt], let mn = miniPipelines[fmt], let wt = waterPipelines[fmt], let cl = cloudPipelines[fmt] {
            return PipelineSet(sky: s, terrain: t, plinth: pl, mini: mn, water: wt, cloud: cl)
        }
        func makePipe(vert: String, frag: String, hasDepth: Bool, alphaBlend: Bool, premul: Bool = false) -> MTLRenderPipelineState? {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: vert)
            desc.fragmentFunction = library.makeFunction(name: frag)
            desc.colorAttachments[0].pixelFormat = fmt
            if alphaBlend {
                desc.colorAttachments[0].isBlendingEnabled = true
                desc.colorAttachments[0].sourceRGBBlendFactor = premul ? .one : .sourceAlpha
                desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                desc.colorAttachments[0].sourceAlphaBlendFactor = .one
                desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            if hasDepth { desc.depthAttachmentPixelFormat = .depth32Float }
            return try? device.makeRenderPipelineState(descriptor: desc)
        }
        guard let s = makePipe(vert: "aerialSkyVert", frag: "aerialSkyFrag", hasDepth: true, alphaBlend: false),
              let t = makePipe(vert: "aerialTerrainVert", frag: "aerialTerrainFrag", hasDepth: true, alphaBlend: false),
              let pl = makePipe(vert: "aerialPlinthVert", frag: "aerialPlinthFrag", hasDepth: true, alphaBlend: false),
              let mn = makePipe(vert: "aerialMiniVert", frag: "aerialMiniFrag", hasDepth: true, alphaBlend: false),
              let wt = makePipe(vert: "aerialWaterVert", frag: "aerialWaterFrag", hasDepth: true, alphaBlend: true),
              let cl = makePipe(vert: "aerialSkyVert", frag: "aerialCloudFrag", hasDepth: false, alphaBlend: true, premul: false) else {
            return nil
        }
        skyPipelines[fmt] = s
        terrainPipelines[fmt] = t
        plinthPipelines[fmt] = pl
        miniPipelines[fmt] = mn
        waterPipelines[fmt] = wt
        cloudPipelines[fmt] = cl
        return PipelineSet(sky: s, terrain: t, plinth: pl, mini: mn, water: wt, cloud: cl)
    }

    // MARK: - MSL Shaders (Direct Metal port of heightGLSL.ts, bake.ts, terrainMaterial.ts, water.ts, volumetric.ts)

    private static let mslSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct PatchVertGPU {
        float2 xz;
        float skirt;
        float _pad;
    };

    struct WaterVertGPU {
        float2 xz;
        float levelKm;
        float cover;
    };

    struct PlinthVertGPU {
        float2 uv;
        float3 sideNrm;
        float isBottom;
    };

    struct MiniVertGPU {
        float3 pos;
        float3 nrm;
        float part;
        float ao;
    };

    struct MiniInstGPU {
        float2 posXZ;
        float yaw;
        float yLift;
        float3 scaleXYZ;
        float kindFlags;
        float4 colorA;
        float4 colorB;
    };

    struct BakeUniforms {
        float2 hSize;
        float2 mapSize;
        float2 gSize;
        float4 region;
        float vScale;
        float detailKm;
        int octaves;
        int hasCarve;
    };

    struct AerialUniforms {
        float4x4 viewProj;
        float4x4 invViewProj;
        float4 cameraPos;
        float2 sceneSize;
        float2 hSize;
        float2 colorSize;
        float2 globalBakeSize;
        float4 patchParams;
        float reliefScale;
        float time;
        float cloudsOn;
        float hazeOn;
        float stageOn;
        float shadowSoft;
        float isPatchDraw;
        float viewportW;
        float viewportH;
        float _pad0;
        float2 _pad1;

        float4 keyDir;
        float4 keyColor;
        float4 hemiSky;
        float4 hemiGround;
        float4 skyTop;
        float4 skyHorizon;

        float4 lookParams;
        float4 lookWB;
        float4 lookShadowTint;
        float4 lookHighTint;
        float4 lookMonoMix;
    };

    // ---- Shared Noise & Erosion (heightGLSL.ts + glsl.ts) ----

    inline float hash12(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }

    inline float2 hash22(float2 p) {
        return float2(hash12(p), hash12(p + 17.31));
    }

    inline float ign(float2 px) {
        return fract(52.9829189 * fract(dot(px, float2(0.06711056, 0.00583715))));
    }

    inline float vnoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(
            mix(hash12(i), hash12(i + float2(1.0, 0.0)), f.x),
            mix(hash12(i + float2(0.0, 1.0)), hash12(i + float2(1.0, 1.0)), f.x),
            f.y
        );
    }

    inline float fbm3(float2 p) {
        float v = 0.0;
        v += vnoise(p) * 0.55;
        v += vnoise(p * 2.03 + 7.1) * 0.30;
        v += vnoise(p * 4.07 + 19.3) * 0.15;
        return v;
    }

    inline float fbm5(float2 p) {
        float v = 0.0, a = 0.5;
        for (int i = 0; i < 5; i++) {
            v += a * vnoise(p);
            p = p * 2.04 + float2(13.1, 7.7);
            a *= 0.5;
        }
        return v;
    }

    inline float bicubicHeight(texture2d<float, access::sample> hTex, float2 xz, float2 mapSize, float2 hSize) {
        constexpr sampler linSamp(filter::linear, address::clamp_to_edge);
        float2 samplePos = (xz / mapSize + 0.5) * (hSize - 1.0) + 0.5;
        float2 tp1 = floor(samplePos - 0.5) + 0.5;
        float2 f = samplePos - tp1;
        float2 f2 = f * f;
        float2 f3 = f2 * f;
        float2 w0 = (1.0 - 3.0 * f + 3.0 * f2 - f3) / 6.0;
        float2 w1 = (4.0 - 6.0 * f2 + 3.0 * f3) / 6.0;
        float2 w2 = (1.0 + 3.0 * f + 3.0 * f2 - 3.0 * f3) / 6.0;
        float2 w3 = f3 / 6.0;
        float2 g0 = w0 + w1;
        float2 g1 = w2 + w3;
        float2 h0 = (tp1 - 1.0 + w1 / g0) / hSize;
        float2 h1 = (tp1 + 1.0 + w3 / g1) / hSize;
        return (hTex.sample(linSamp, float2(h0.x, h0.y)).r * g0.x + hTex.sample(linSamp, float2(h1.x, h0.y)).r * g1.x) * g0.y
             + (hTex.sample(linSamp, float2(h0.x, h1.y)).r * g0.x + hTex.sample(linSamp, float2(h1.x, h1.y)).r * g1.x) * g1.y;
    }

    inline float3 erosionOct(float2 p, float2 dir) {
        float2 ip = floor(p);
        float2 fp = fract(p);
        constexpr float F = 6.2831853;
        float3 va = float3(0.0);
        float wt = 0.0;
        for (int i = -2; i <= 1; i++) {
            for (int j = -2; j <= 1; j++) {
                float2 o = float2(float(i), float(j));
                float2 h = hash22(ip - o) * 0.5;
                float2 pp = fp + o - h;
                float d = dot(pp, pp);
                float w = exp(-d * 2.0);
                wt += w;
                float mag = dot(pp, dir);
                va += float3(cos(mag * F), -sin(mag * F) * dir) * w;
            }
        }
        return va / max(wt, 1e-5);
    }

    inline float3 erosionNoise(float2 p, float2 grad, int octaves, float freq) {
        float3 h = float3(0.0);
        float a = 0.5;
        float f = freq;
        for (int i = 0; i < 8; i++) {
            if (i >= octaves) break;
            float2 dir = float2(grad.y, -grad.x) + h.zy * float2(1.0, -1.0) * 0.35;
            float3 e = erosionOct(p * f, dir);
            h += float3(e.x, e.yz * f) * a;
            a *= 0.45;
            f *= 2.1;
        }
        return h;
    }

    inline float detailAmp(float h, float slope, float detailKm) {
        if (h <= 0.0) return 0.0;
        return smoothstep(0.02, 0.30, h) * (0.02 + 0.34 * smoothstep(0.25, 3.0, h)) * (0.08 + 0.92 * smoothstep(0.08, 0.60, slope)) * detailKm;
    }

    // ---- Compute Kernel: Terrain Bake (bake.ts) ----

    kernel void aerialTerrainBakeKernel(
        texture2d<float, access::sample> hTex [[texture(0)]],
        texture2d<float, access::sample> rrTex [[texture(1)]],
        texture2d<float, access::write> outBaked [[texture(2)]],
        constant BakeUniforms& u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= uint(u.gSize.x) || gid.y >= uint(u.gSize.y)) return;
        constexpr sampler linSamp(filter::linear, address::clamp_to_edge);

        float2 f = float2(gid) / max(float2(1.0), u.gSize - 1.0);
        float2 xz = u.region.xy + (f - 0.5) * u.region.zw;
        float eN = u.mapSize.x / max(1.0, u.hSize.x - 1.0) * 0.5;
        float b0 = bicubicHeight(hTex, xz, u.mapSize, u.hSize);
        float2 gB = float2(
            bicubicHeight(hTex, xz + float2(eN, 0.0), u.mapSize, u.hSize) - b0,
            bicubicHeight(hTex, xz + float2(0.0, eN), u.mapSize, u.hSize) - b0
        ) / eN;
        float amp = detailAmp(b0, length(gB) * u.vScale, u.detailKm);
        float3 er = amp > 0.0 ? erosionNoise(xz, gB * u.vScale, 4, 2.3) : float3(0.0);
        if (u.octaves > 4 && amp > 0.0) {
            float2 ff = min(f, 1.0 - f);
            float w = smoothstep(0.04, 0.15, min(ff.x, ff.y));
            er += (erosionNoise(xz, gB * u.vScale, u.octaves, 2.3) - er) * w * 2.2;
        }
        float hh = b0 + amp * (er.x - 0.15);
        float2 gg = gB + amp * er.yz;

        if (u.hasCarve != 0 && b0 > 0.005) {
            float2 cuv = xz / u.mapSize + 0.5;
            float2 stepUV = float2(1.0 / max(1.0, u.hSize.x * 2.0), 1.0 / max(1.0, u.hSize.y * 2.0));
            float c  = rrTex.sample(linSamp, cuv).a * 0.12;
            float cx = rrTex.sample(linSamp, cuv + float2(stepUV.x, 0.0)).a * 0.12 - rrTex.sample(linSamp, cuv - float2(stepUV.x, 0.0)).a * 0.12;
            float cz = rrTex.sample(linSamp, cuv + float2(0.0, stepUV.y)).a * 0.12 - rrTex.sample(linSamp, cuv - float2(0.0, stepUV.y)).a * 0.12;
            float2 wt = stepUV * u.mapSize * 2.0;
            hh -= c;
            gg -= float2(cx / wt.x, cz / wt.y);
        }

        outBaked.write(float4(hh, gg.x, gg.y, er.x), gid);
    }

    // ---- Shared Baked Sampling, Shadows, Clouds & Grading ----

    inline float4 sampleBakedAt(
        texture2d<float, access::sample> globalTex,
        texture2d<float, access::sample> patchTex,
        float2 xz,
        constant AerialUniforms& u,
        bool preferPatch
    ) {
        constexpr sampler linSamp(filter::linear, address::clamp_to_edge);
        if (preferPatch && u.patchParams.w > 0.5) {
            float2 pUV = (xz - u.patchParams.xy) / u.patchParams.z + 0.5;
            if (pUV.x >= 0.01 && pUV.x <= 0.99 && pUV.y >= 0.01 && pUV.y <= 0.99) {
                return patchTex.sample(linSamp, pUV);
            }
        }
        float2 gUV = xz / u.sceneSize + 0.5;
        return globalTex.sample(linSamp, clamp(gUV, float2(0.001), float2(0.999)));
    }

    inline float sampleCloudShadow(texture2d<float, access::sample> covTex, float3 worldPos, float3 sunDir, constant AerialUniforms& u) {
        if (u.cloudsOn < 0.5 || sunDir.y <= 0.04) return 1.0;
        constexpr sampler repSamp(filter::linear, address::repeat);
        float cloudY = 9.5;
        float tHit = (cloudY - worldPos.y) / max(0.08, sunDir.y);
        float2 hitXZ = worldPos.xz + sunDir.xz * tHit;
        float2 cuv = (hitXZ / 120.0) + float2(u.time * 0.004, u.time * 0.0018);
        float cov = covTex.sample(repSamp, cuv).r;
        return 1.0 - cov * 0.62 * smoothstep(0.04, 0.20, sunDir.y);
    }

    inline float traceBakedSoftShadow(
        texture2d<float, access::sample> globalTex,
        float3 worldPos,
        float3 sunDir,
        constant AerialUniforms& u
    ) {
        if (sunDir.y <= 0.025) return 0.16;
        constexpr sampler linSamp(filter::linear, address::clamp_to_edge);
        float2 horiz = sunDir.xz;
        float hLen = max(0.001, length(horiz));
        float2 stepDir = horiz / hLen;
        float slopeTan = sunDir.y / hLen;
        float softK = max(0.8, 3.6 / max(0.4, u.shadowSoft));
        float shadow = 1.0;
        float dist = 0.22;
        for (int i = 0; i < 20; i++) {
            float2 pXZ = worldPos.xz + stepDir * dist;
            float2 gUV = pXZ / u.sceneSize + 0.5;
            if (gUV.x < 0.0 || gUV.x > 1.0 || gUV.y < 0.0 || gUV.y > 1.0) break;
            float hKm = globalTex.sample(linSamp, gUV).x;
            float hSample = max(0.0, hKm) * u.reliefScale;
            float rayY = worldPos.y + dist * slopeTan;
            float penumbra = (rayY - hSample) / (dist * 0.095 + 0.08);
            shadow = min(shadow, clamp(0.5 + 0.5 * penumbra * softK, 0.0, 1.0));
            if (shadow < 0.03) break;
            dist *= 1.24;
        }
        return mix(0.24, 1.0, shadow);
    }

    inline float3 acesTonemap(float3 x) {
        return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
    }

    inline float3 applyFilmLook(float3 col, float2 screenUV, constant AerialUniforms& u) {
        col *= u.lookParams.x;
        col *= u.lookWB.rgb;
        float luma = dot(col, u.lookMonoMix.rgb);
        col = mix(float3(luma), col, u.lookParams.y);
        if (u.lookWB.w > 0.5) col = float3(luma) * u.lookWB.rgb;
        col = mix(float3(0.5), col, u.lookParams.z);
        col += u.lookShadowTint.rgb * (1.0 - smoothstep(0.0, 0.55, luma));
        col += u.lookHighTint.rgb * smoothstep(0.45, 1.0, luma);
        col = mix(col, float3(0.08, 0.08, 0.09), u.lookParams.w * (1.0 - luma));
        float2 d = screenUV - 0.5;
        float vig = 1.0 - dot(d, d) * u.lookShadowTint.w * 2.2;
        col *= clamp(vig, 0.35, 1.05);
        if (u.lookHighTint.w > 0.001) {
            float gn = (hash12(screenUV * 980.0 + u.time * 3.1) - 0.5) * u.lookHighTint.w;
            col += gn;
        }
        return pow(clamp(col, 0.0, 1.0), float3(1.0 / 2.2));
    }

    // ---- Pass 1: Atmospheric Sky + Stars ----

    struct SkyOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex SkyOut aerialSkyVert(uint vid [[vertex_id]]) {
        constexpr float2 pos[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
        SkyOut o;
        o.position = float4(pos[vid], 0.9999, 1.0);
        o.uv = pos[vid] * 0.5 + 0.5;
        o.uv.y = 1.0 - o.uv.y;
        return o;
    }

    inline float hash13(float3 p) {
        p = fract(p * 0.1031);
        p += dot(p, p.zyx + 31.32);
        return fract((p.x + p.y) * p.z);
    }

    inline float3 starLayer3D(float3 d, float scale, float density, float time) {
        float3 p = d * scale;
        float3 cell = floor(p);
        float h = hash13(cell);
        if (h > density) return float3(0.0);
        float3 c = cell + 0.2 + 0.6 * float3(hash13(cell + 7.1), hash13(cell + 13.7), hash13(cell + 19.3));
        float r = length(p - c);
        float w = max(length(fwidth(p)), 1e-4) * 1.15;
        float b = pow(hash13(cell + 3.3), 4.0) * 4.5 + 0.55;
        float tw = 0.76 + 0.24 * sin(time * (1.4 + 2.8 * hash13(cell + 5.5)) + h * 60.0);
        float3 tint = mix(float3(0.75, 0.86, 1.0), float3(1.0, 0.90, 0.74), hash13(cell + 11.1));
        return tint * b * tw * exp(-r * r / max(w * w, 1e-6));
    }

    fragment float4 aerialSkyFrag(SkyOut in [[stage_in]], constant AerialUniforms& u [[buffer(0)]]) {
        float2 ndc = float2(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0);
        float4 pNear = u.invViewProj * float4(ndc, 0.0, 1.0);
        float4 pFar  = u.invViewProj * float4(ndc, 1.0, 1.0);
        float3 dir = normalize(pFar.xyz / pFar.w - pNear.xyz / pNear.w);

        float up = clamp(dir.y * 1.45 + 0.14, 0.0, 1.0);
        float3 sky = mix(u.skyHorizon.rgb, u.skyTop.rgb, pow(up, 0.62));
        float3 sunDir = normalize(u.keyDir.xyz);
        float sunCos = max(0.0, dot(dir, sunDir));
        sky += u.keyColor.rgb * pow(sunCos, 10.0) * (0.28 + 0.45 * u.skyHorizon.w);
        sky += u.keyColor.rgb * pow(sunCos, 160.0) * 1.4;

        // Crisp 3D starfield + subtle Milky Way band (Cartographer sky.ts port; visible behind elevated diorama pitch)
        if (u.keyColor.w > 0.10) {
            float starMask = smoothstep(-0.78, -0.08, dir.y);
            float3 st = starLayer3D(dir, 185.0, 0.24, u.time) * 0.42
                      + starLayer3D(dir, 82.0,  0.14, u.time) * 0.78;
            float band = exp(-pow(dot(dir, normalize(float3(0.35, 0.55, 0.76))) / 0.22, 2.0));
            st += starLayer3D(dir, 310.0, 0.42, u.time) * 0.22 * band;
            st += float3(0.008, 0.011, 0.018) * band * (0.6 + 0.4 * hash13(floor(dir * 80.0)));
            sky += st * u.keyColor.w * starMask;
        }

        sky = acesTonemap(sky * u.skyTop.w);
        return float4(applyFilmLook(sky, in.uv, u), 1.0);
    }

    // ---- Pass 2: PBR Eroded Terrain (terrainMaterial.ts port) ----

    struct TerrainOut {
        float4 position [[position]];
        float3 worldPos;
        float2 mapUV;
        float erosion;
        float skirt;
    };

    inline float organic(float cover, float n, float lod) {
        float th = 0.06 + 0.88 * n;
        return mix(cover, smoothstep(th - 0.12, th + 0.12, cover), lod);
    }

    inline float4 crownCell2(float2 p) {
        float2 i = floor(p), f = fract(p);
        float d = 9.0;
        float2 off = float2(0.0);
        float hid = 0.0;
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                float2 g = float2(float(x), float(y));
                float2 o = float2(hash12(i + g), hash12(i + g + 19.19)) * 0.9 + 0.05;
                float2 v = f - (g + o);
                float dd = dot(v, v);
                if (dd < d) { d = dd; off = v; hid = hash12(i + g + 7.7); }
            }
        }
        return float4(off, sqrt(d), hid);
    }

    inline float crownShade2(float4 c, float3 L) {
        float r = 0.3 + 0.3 * c.w;
        float ang = atan2(c.y, c.x);
        float rr = r * (0.86 + 0.1 * sin(ang * 5.0 + c.w * 40.0) + 0.06 * sin(ang * 9.0 + c.w * 17.0));
        if (c.z > rr) return 0.45 + 0.1 * c.w;
        float2 q = c.xy / max(rr, 0.001);
        float3 n = normalize(float3(q.x, sqrt(max(0.0, 1.0 - dot(q, q))) * 1.1, q.y));
        float lobes = vnoise(c.xy * 9.0 + c.w * 31.0);
        return (0.5 + 0.75 * max(dot(n, L), 0.0)) * (0.82 + 0.3 * lobes);
    }

    vertex TerrainOut aerialTerrainVert(
        uint vid [[vertex_id]],
        constant AerialUniforms& u [[buffer(0)]],
        device const PatchVertGPU* verts [[buffer(1)]],
        texture2d<float, access::sample> globalTex [[texture(0)]],
        texture2d<float, access::sample> patchTex [[texture(1)]]
    ) {
        constexpr sampler linSamp(filter::linear, address::clamp_to_edge);
        PatchVertGPU pv = verts[vid];
        float2 pXZ;
        float4 B;
        if (u.isPatchDraw > 0.5) {
            pXZ = u.patchParams.xy + (pv.xz - 0.5) * u.patchParams.z;
            B = patchTex.sample(linSamp, pv.xz);
        } else {
            pXZ = (pv.xz - 0.5) * u.sceneSize;
            B = globalTex.sample(linSamp, pv.xz);
        }
        // Clamp underwater seabed strictly above plinth bottom (-2.8) so bathymetry never pokes below plinth
        float y = max(B.x * u.reliefScale, -2.25);
        if (u.isPatchDraw > 0.5 && pv.skirt > 0.5) {
            y = max(y - (0.04 + u.patchParams.z * 0.035), -2.45);
        }
        float3 wp = float3(pXZ.x, y, pXZ.y);
        TerrainOut o;
        o.position = u.viewProj * float4(wp, 1.0);
        o.worldPos = wp;
        o.mapUV = pXZ / u.sceneSize + 0.5;
        o.erosion = B.w;
        o.skirt = pv.skirt;
        return o;
    }

    fragment float4 aerialTerrainFrag(
        TerrainOut in [[stage_in]],
        constant AerialUniforms& u [[buffer(0)]],
        texture2d<float, access::sample> globalTex [[texture(0)]],
        texture2d<float, access::sample> patchTex [[texture(1)]],
        texture2d<float, access::sample> colorTex [[texture(2)]],
        texture2d<float, access::sample> maskTex [[texture(3)]],
        texture2d<float, access::sample> mask2Tex [[texture(4)]],
        texture2d<float, access::sample> rrTex [[texture(5)]],
        texture2d<float, access::sample> covTex [[texture(6)]],
        texture2d<float, access::sample> cityLightTex [[texture(7)]]
    ) {
        constexpr sampler linSamp(filter::linear, address::clamp_to_edge);

        // Seamless overlap between coarse mesh & dynamic high-res patch
        if (u.isPatchDraw > 0.5) {
            float rim = in.skirt > 0.5 ? (0.015 + length(fwidth(in.worldPos.xz))) : 0.0;
            if (abs(in.worldPos.x) > u.sceneSize.x * 0.5 - rim || abs(in.worldPos.z) > u.sceneSize.y * 0.5 - rim) {
                discard_fragment();
            }
        } else if (u.patchParams.w > 0.5) {
            float2 rel = abs(in.worldPos.xz - u.patchParams.xy);
            if (rel.x < u.patchParams.z * 0.46 && rel.y < u.patchParams.z * 0.46) {
                discard_fragment();
            }
        }

        float2 P = in.worldPos.xz;
        float fw = length(fwidth(P));
        float lod1 = 1.0 - smoothstep(0.02, 0.075, fw);
        float lod2 = 1.0 - smoothstep(0.006, 0.026, fw);
        float edgeLod = 1.0 - smoothstep(0.006, 0.045, fw);

        // Domain-warped smooth albedo & masks (zero pixel blocks at any zoom!)
        float2 wv = float2(fbm3(P * 7.0), fbm3(P * 7.0 + 31.7)) - 0.5;
        float2 colUV = clamp(in.mapUV + wv * 0.9 / max(float2(1.0), u.colorSize), float2(0.001), float2(0.999));
        float2 mskUV = clamp(in.mapUV + wv * 1.1 / max(float2(1.0), u.hSize), float2(0.001), float2(0.999));
        float3 base = colorTex.sample(linSamp, colUV).rgb;
        float4 gMask = maskTex.sample(linSamp, mskUV);
        float4 gMask2 = mask2Tex.sample(linSamp, mskUV);
        float gAO = gMask.a;

        if (edgeLod > 0.0) {
            float nEdge = fbm3(P * 14.0 + wv * 3.0);
            gMask.r = organic(gMask.r, nEdge, edgeLod);
            gMask.b = organic(gMask.b, fbm3(P * 11.0 + 9.1), edgeLod);
            gMask2.b = organic(gMask2.b, nEdge, edgeLod);
            gMask2.a = mix(gMask2.a, organic(gMask2.a, fbm3(P * 13.0 + 2.2), edgeLod), 0.45);
        }

        // Analytical pixel normal from baked terrain texture
        float4 gB = sampleBakedAt(globalTex, patchTex, P, u, u.isPatchDraw > 0.5);
        float hKm = gB.x;
        float3 wN0 = normalize(float3(-gB.y * u.reliefScale, 1.0, -gB.z * u.reliefScale));
        float slope = 1.0 - wN0.y;
        float3 L = normalize(u.keyDir.xyz);
        float3 V = normalize(u.cameraPos.xyz - in.worldPos);

        // Per-pixel high-frequency slope-aligned erosion gullies (er.x is zero-centered [-0.6,+0.6])
        float gErK = smoothstep(0.04, 0.26, slope) * smoothstep(0.10, 0.70, hKm) * lod1;
        float gPlainK = (1.0 - smoothstep(0.06, 0.20, slope)) * smoothstep(0.004, 0.03, hKm) * lod1;
        float2 gg = -wN0.xz / max(wN0.y, 0.25);
        float2 gdir = gg / max(length(gg), 1e-5);
        float2 gIn = mix(gdir * 0.6, gg, smoothstep(0.06, 0.28, slope));
        float3 gEr = (gErK > 0.001 || gPlainK > 0.001) ? erosionNoise(P, gIn, 3, 9.0) : float3(0.0);
        float er01 = clamp(in.erosion * 0.78 + 0.5, 0.0, 1.0);
        float gEr01 = clamp(gEr.x * 0.78 + 0.5, 0.0, 1.0);

        float3 col = base;
        float gDune = 0.0;
        float roughness = 0.88;

        if (hKm > 0.0) {
            float hue = fbm3(P * 0.9);
            col *= mix(float3(0.90, 0.95, 0.90), float3(1.06, 1.00, 0.90), hue);
            float lum = dot(col, float3(0.3, 0.59, 0.11));
            col = mix(float3(lum), col, 0.88);

            if (lod1 > 0.0) col *= 0.95 + 0.10 * mix(0.5, fbm3(P * 11.0), lod1);
            if (lod2 > 0.0) col *= 0.93 + 0.14 * mix(0.5, fbm3(P * 42.0 + 3.1), lod2);

            float nonF = (1.0 - gMask.r) * (1.0 - gMask.b * 0.6) * (1.0 - smoothstep(0.12, 0.30, slope));
            if (nonF > 0.01) {
                float dry = smoothstep(0.52, 0.78, fbm3(P * 2.3 + wv * 3.0 + 13.0));
                float lush = smoothstep(0.55, 0.80, fbm3(P * 3.7 - wv * 2.0 + 71.0));
                col = mix(col, col * float3(1.26, 1.10, 0.64), dry * nonF * (1.0 - gMask2.r) * 0.70);
                col = mix(col, col * float3(0.74, 0.90, 0.74), lush * nonF * 0.52);
            }

            // Riparian lush band
            col = mix(col, col * float3(0.72, 0.90, 0.70), gMask2.r * (1.0 - gMask.b * 0.5) * 0.65);

            // Wetland ponds
            if (gMask2.b > 0.45 && lod1 > 0.0) {
                float pn = vnoise(P * 55.0 + 5.0) * 0.7 + vnoise(P * 140.0) * 0.3;
                float pond = smoothstep(0.76, 0.79, pn) * smoothstep(0.5, 0.9, gMask2.b) * lod1;
                col = mix(col, float3(0.08, 0.13, 0.16), pond * 0.85);
            }

            // Plain rills
            float rill = 1.0 - smoothstep(0.12, 0.56, gEr01);
            col = mix(col, col * float3(0.72, 0.86, 0.70), rill * gPlainK * (1.0 - gMask.g) * 0.75);

            // Multi-scale honeycomb forest canopy
            float f = gMask.r;
            if (f > 0.01) {
                float s1 = lod1 > 0.0 ? crownShade2(crownCell2(P * 16.0), L) : 0.82;
                float s2 = lod2 > 0.0 ? crownShade2(crownCell2(P * 44.0 + 3.1), L) : 0.90;
                float crown = mix(0.82, s1, lod1 * 0.80) * mix(0.90, s2, lod2 * 0.65);
                float3 leaf = base * mix(float3(0.72, 0.78, 0.70), float3(1.14, 1.16, 1.02), clamp(crown * 0.95, 0.0, 1.0));
                leaf *= mix(float3(0.95, 1.0, 0.92), float3(1.05, 1.02, 0.85), fbm3(P * 3.1 + 7.0));
                leaf *= mix(float3(1.0), float3(1.14, 1.10, 0.84), smoothstep(0.52, 0.76, fbm3(P * 4.5 + wv * 2.0 + 11.0)));
                leaf *= mix(float3(1.0), float3(0.76, 0.86, 0.90), smoothstep(0.55, 0.80, fbm3(P * 3.7 - wv * 2.0 + 23.0)));
                float glade = 1.0 - smoothstep(0.20, 0.28, fbm3(P * 3.3 + wv * 2.5 + 50.0));
                col = mix(col, leaf, f * (1.0 - glade * 0.82));
                roughness = mix(roughness, 0.94, f);
            }

            // Arid soils & desert dunes
            float a = gMask.b;
            if (a > 0.01) {
                float dune = sin(P.x * 45.0 + fbm3(P * 3.0) * 9.0) * 0.5 + 0.5;
                float3 soil = base * mix(float3(1.02, 0.96, 0.90), float3(0.94, 0.90, 0.86), fbm3(P * 4.0)) * (0.95 + 0.08 * dune * lod1);
                col = mix(col, soil, a * 0.80);
                gDune = smoothstep(0.60, 0.90, a) * smoothstep(0.25, 0.55, gMask.g) * (1.0 - smoothstep(0.08, 0.20, slope)) * smoothstep(0.02, 0.10, hKm);
                col = mix(col, float3(0.71, 0.42, 0.16) * (0.92 + 0.12 * fbm3(P * 6.0)), gDune * 0.42);
            }

            // Salt flats
            float sf = gMask2.a;
            if (sf > 0.02) {
                float3 crust = float3(0.79, 0.75, 0.68) * (0.90 + 0.10 * fbm3(P * 20.0));
                col = mix(col, col * float3(0.80, 0.72, 0.62), smoothstep(0.05, 0.35, sf) * 0.55);
                col = mix(col, crust, smoothstep(0.32, 0.95, sf) * 0.90);
            }

            // Wet & dry sandy beach along exact smooth elevation contour
            float s = gMask.g;
            if (s > 0.40) {
                float3 sand = float3(0.67, 0.53, 0.31) * (0.93 + 0.12 * fbm3(P * 20.0));
                float3 wet = float3(0.32, 0.27, 0.18);
                sand = mix(wet, sand, smoothstep(0.002, 0.016, hKm));
                col = mix(col, sand, smoothstep(0.42, 0.88, s) * (1.0 - smoothstep(0.28, 0.48, slope)));
            }

            // Triplanar stratified bedrock on steep cliffs & mountain ridges (never on snow)
            float rk = slope > 0.04 ? smoothstep(0.10, 0.34, slope + (er01 - 0.5) * 0.28 + (fbm3(P * 8.0) - 0.5) * 0.09) * (1.0 - gMask.r * 0.42) : 0.0;
            float snowy = smoothstep(0.56, 0.80, min(base.r, min(base.g, base.b)));
            if (rk * (1.0 - snowy) > 0.005) {
                float3 bw = pow(abs(wN0), float3(4.0));
                bw /= max(0.0001, bw.x + bw.y + bw.z);
                float rn = fbm3(in.worldPos.zy * 9.0) * bw.x + fbm3(in.worldPos.xz * 9.0) * bw.y + fbm3(in.worldPos.xy * 9.0) * bw.z;
                float cr = lod1 > 0.0 ? (1.0 - smoothstep(0.0, 0.09, abs(vnoise(in.worldPos.xz * 14.0 + in.worldPos.y * 6.0) - 0.5))) * lod1 : 0.0;
                float strata = sin(in.worldPos.y * 46.0 + rn * 7.0) * 0.5 + 0.5;
                float3 rock = mix(float3(0.13, 0.11, 0.095), float3(0.44, 0.38, 0.32), rn) * (0.72 + 0.38 * strata) * (1.0 - cr * 0.42);
                rock *= mix(float3(1.08, 0.94, 0.82), float3(0.88, 0.95, 1.04), fbm3(P * 0.7 + 40.0));
                col = mix(col, rock, rk * (1.0 - snowy) * 0.92);
                roughness = mix(roughness, 0.92, rk);
            }

            // Ridge brightening & gully weathering (using properly normalized [0,1] erosion fields)
            float mnt = smoothstep(0.05, 0.28, slope) * smoothstep(0.10, 0.85, hKm);
            col *= mix(1.0, mix(0.68, 1.18, smoothstep(0.14, 0.86, er01)), mnt);
            col *= mix(1.0, 0.68 + 0.54 * smoothstep(0.14, 0.86, gEr01), gErK);
        }

        // Roads & Rivers from 2W x 2H roadRiverTex
        float4 rr = rrTex.sample(linSamp, clamp(in.mapUV, float2(0.001), float2(0.999)));
        float roadGlow = 0.0;
        if (hKm > 0.002 && rr.r > 0.04) {
            col = mix(col, col * float3(0.62, 0.60, 0.55), smoothstep(0.04, 0.32, rr.r) * 0.55);
            float3 dirt = mix(float3(0.24, 0.17, 0.09), float3(0.34, 0.26, 0.14), rr.g) * (0.92 + 0.12 * vnoise(P * 60.0));
            col = mix(col, dirt, smoothstep(0.30, 0.78, rr.r));
            roadGlow = smoothstep(0.25, 0.80, rr.r) * (0.35 + 0.65 * rr.g);
        }

        // Micro-normal perturbation (erosion gullies + crescent dunes)
        float3 dW = float3(0.0);
        if (hKm > 0.0) {
            if (gErK > 0.001) dW += float3(-gEr.y, 0.0, -gEr.z) * 0.032 * gErK;
            if (gPlainK > 0.001) dW += float3(-gEr.y, 0.0, -gEr.z) * 0.006 * gPlainK;
            if (gDune > 0.01 && fw < 0.015) {
                float2 wd = float2(0.85, 0.53);
                float2 wp = float2(-wd.y, wd.x);
                float along = dot(P, wp);
                float du = dot(P, wd) * 24.0 + (fbm3(P * 1.6) - 0.5) * 3.0 + sin(along * 38.0) * 0.18;
                float dc = fract(du);
                float dh = mix(1.0 / 0.72, -1.0 / 0.28, smoothstep(0.66, 0.78, dc)) * smoothstep(0.0, 0.08, dc);
                dW -= float3(wd.x, 0.0, wd.y) * 0.032 * dh * gDune * (1.0 - smoothstep(0.004, 0.015, fw));
            }
        }
        float3 N = normalize(wN0 + dW);

        // Soft baked-heightfield shadow + cloud shadow + horizon AO
        float sunShadow = traceBakedSoftShadow(globalTex, in.worldPos, L, u);
        float cloudSh = sampleCloudShadow(covTex, in.worldPos, L, u);
        float ndl = max(0.0, dot(N, L));
        float3 direct = col * u.keyColor.rgb * u.keyDir.w * ndl * sunShadow * cloudSh;
        float3 hemi = mix(u.hemiGround.rgb, u.hemiSky.rgb, N.y * 0.5 + 0.5) * u.hemiSky.w;
        float3 ambient = col * hemi * mix(1.0, gAO, 0.62);
        float3 lit = direct + ambient;

        // Subtle rocky/snowy specular
        float3 H = normalize(L + V);
        float spec = pow(max(0.0, dot(N, H)), mix(14.0, 48.0, 1.0 - roughness)) * (1.0 - roughness) * 0.35;
        lit += u.keyColor.rgb * spec * sunShadow * cloudSh * u.keyDir.w;

        // Flowing river ribbon shimmer on land
        if (hKm > 0.002 && rr.b > 0.12) {
            float riv = smoothstep(0.14, 0.68, rr.b);
            float fresR = 0.04 + 0.85 * pow(1.0 - max(0.0, dot(float3(0, 1, 0), V)), 4.0);
            float3 rSky = mix(u.skyHorizon.rgb, u.skyTop.rgb, 0.45);
            float3 rBody = float3(0.04, 0.11, 0.14) * (0.45 + 0.55 * max(0.0, L.y) * cloudSh);
            float rSpec = pow(max(0.0, dot(float3(0, 1, 0), H)), 96.0) * 0.9 * sunShadow * cloudSh;
            float3 rCol = mix(rBody, rSky, fresR * 0.65) + u.keyColor.rgb * rSpec;
            lit = mix(lit, rCol, riv);
        }

        // Warm golden night city-light clusters & illuminated highways (visible from both orbit & close-up)
        if (u.hemiGround.w > 0.04 && hKm > 0.002) {
            float cl = cityLightTex.sample(linSamp, clamp(in.mapUV, float2(0.001), float2(0.999))).r;
            if (cl > 0.02) {
                float spark = smoothstep(0.28, 0.82, vnoise(P * 32.0)) * 0.65 + smoothstep(0.35, 0.88, vnoise(P * 85.0 + 7.1)) * 0.55;
                float core = smoothstep(0.35, 0.92, cl);
                float3 warmGlow = mix(float3(1.0, 0.52, 0.14), float3(1.0, 0.82, 0.42), core);
                lit += warmGlow * (cl * (0.55 + 1.35 * spark) + core * 1.15) * u.hemiGround.w * 1.35;
            }
            if (roadGlow > 0.01) {
                lit += float3(1.0, 0.58, 0.22) * roadGlow * u.hemiGround.w * 0.22;
            }
        }

        // Subtle atmospheric perspective haze (preserves crisp foreground/midground diorama contrast)
        if (u.hazeOn > 0.5) {
            float dist = length(in.worldPos - u.cameraPos.xyz);
            float relD = max(0.0, dist - u.cameraPos.w * 0.65);
            float fog = (1.0 - exp(-pow(relD * 0.0028, 2.0))) * 0.42;
            float3 fogCol = mix(u.skyHorizon.rgb, u.skyTop.rgb, 0.24);
            lit = mix(lit, fogCol, clamp(fog, 0.0, 0.44));
        }

        float2 screenUV = in.position.xy / max(float2(1.0), float2(u.viewportW, u.viewportH));
        lit = acesTonemap(lit * u.skyTop.w);
        return float4(applyFilmLook(lit, screenUV, u), 1.0);
    }

    // ---- Pass 3: Geological Rock-Strata & Ocean Cross-Section Plinth ----

    struct PlinthOut {
        float4 position [[position]];
        float3 worldPos;
        float3 sideNrm;
        float surfaceY;
        float isBottom;
    };

    vertex PlinthOut aerialPlinthVert(
        uint vid [[vertex_id]],
        constant AerialUniforms& u [[buffer(0)]],
        device const PlinthVertGPU* verts [[buffer(1)]],
        texture2d<float, access::sample> globalTex [[texture(0)]]
    ) {
        constexpr sampler linSamp(filter::linear, address::clamp_to_edge);
        PlinthVertGPU pv = verts[vid];
        float hKm = globalTex.sample(linSamp, pv.uv).x;
        float surfY = max(0.0, hKm) * u.reliefScale;
        float botY = -2.8;
        float y = (pv.isBottom > 0.5) ? botY : surfY;
        float3 wp = float3((pv.uv.x - 0.5) * u.sceneSize.x, y, (pv.uv.y - 0.5) * u.sceneSize.y);
        PlinthOut o;
        o.position = u.viewProj * float4(wp, 1.0);
        o.worldPos = wp;
        o.sideNrm = pv.sideNrm;
        o.surfaceY = hKm * u.reliefScale;
        o.isBottom = pv.isBottom;
        return o;
    }

    fragment float4 aerialPlinthFrag(PlinthOut in [[stage_in]], constant AerialUniforms& u [[buffer(0)]]) {
        float3 N = normalize(in.sideNrm);
        float3 L = normalize(u.keyDir.xyz);
        bool isSeaWall = (in.surfaceY < -0.02 && in.worldPos.y > max(-1.6, in.surfaceY));
        float3 base;
        if (isSeaWall) {
            float d = clamp(-in.worldPos.y / 1.6, 0.0, 1.0);
            base = mix(float3(0.06, 0.22, 0.34), float3(0.015, 0.05, 0.11), d);
        } else {
            float band = sin(in.worldPos.y * 7.5 + vnoise(in.worldPos.xz * 0.4) * 3.0);
            float3 rockA = float3(0.16, 0.12, 0.09);
            float3 rockB = float3(0.10, 0.08, 0.065);
            base = mix(rockB, rockA, band * 0.5 + 0.5);
            base *= mix(0.65, 1.0, smoothstep(-2.8, -0.3, in.worldPos.y));
        }
        float ndl = max(0.0, dot(N, L));
        float3 lit = base * (u.keyColor.rgb * u.keyDir.w * ndl * 0.72 + mix(u.hemiGround.rgb, u.hemiSky.rgb, 0.42) * u.hemiSky.w);
        float2 screenUV = in.position.xy / max(float2(1.0), float2(u.viewportW, u.viewportH));
        lit = acesTonemap(lit * u.skyTop.w);
        return float4(applyFilmLook(lit, screenUV, u), 1.0);
    }

    // ---- Pass 4: Cultural 3D Miniatures & 35k Instanced 3D Trees ----

    struct MiniOut {
        float4 position [[position]];
        float3 worldPos;
        float3 worldNrm;
        float3 baseColor;
        float part;
        float isBuilding;
        float litAllowed;
        float localY;
        float ao;
    };

    vertex MiniOut aerialMiniVert(
        uint vid [[vertex_id]],
        uint iid [[instance_id]],
        constant AerialUniforms& u [[buffer(0)]],
        device const MiniVertGPU* mesh [[buffer(1)]],
        device const MiniInstGPU* insts [[buffer(2)]],
        texture2d<float, access::sample> globalTex [[texture(0)]],
        texture2d<float, access::sample> patchTex [[texture(1)]]
    ) {
        MiniVertGPU v = mesh[vid];
        MiniInstGPU inst = insts[iid];

        float4 B = sampleBakedAt(globalTex, patchTex, inst.posXZ, u, true);
        float groundY = max(0.0, B.x) * u.reliefScale + inst.yLift;

        float c = cos(inst.yaw), s = sin(inst.yaw);
        float3 sp = v.pos * inst.scaleXYZ;
        float3 rp = float3(sp.x * c - sp.z * s, sp.y, sp.x * s + sp.z * c);
        float3 wp = float3(inst.posXZ.x + rp.x, groundY + rp.y, inst.posXZ.y + rp.z);

        float3 rn = normalize(float3(v.nrm.x * c - v.nrm.z * s, v.nrm.y, v.nrm.x * s + v.nrm.z * c));
        float3 col = mix(inst.colorA.rgb, inst.colorB.rgb, v.part) * inst.colorA.a;

        MiniOut o;
        o.position = u.viewProj * float4(wp, 1.0);
        o.worldPos = wp;
        o.worldNrm = rn;
        o.baseColor = col;
        o.part = v.part;
        o.isBuilding = (inst.kindFlags < 1.5) ? 1.0 : 0.0;
        o.litAllowed = inst.colorB.a;
        o.localY = v.pos.y;
        o.ao = v.ao;
        return o;
    }

    fragment float4 aerialMiniFrag(
        MiniOut in [[stage_in]],
        constant AerialUniforms& u [[buffer(0)]],
        texture2d<float, access::sample> globalTex [[texture(0)]],
        texture2d<float, access::sample> covTex [[texture(1)]]
    ) {
        float3 N = normalize(in.worldNrm);
        float3 L = normalize(u.keyDir.xyz);
        float sunShadow = traceBakedSoftShadow(globalTex, in.worldPos, L, u);
        float cloudSh = sampleCloudShadow(covTex, in.worldPos, L, u);
        float ndl = max(0.0, dot(N, L));

        float3 col = in.baseColor * in.ao;
        // Subtle architectural / foliage texture
        float micro = vnoise(in.worldPos.xz * 85.0 + in.worldPos.y * 40.0);
        col *= 0.90 + 0.20 * micro;

        float3 direct = col * u.keyColor.rgb * u.keyDir.w * ndl * sunShadow * cloudSh;
        float3 hemi = mix(u.hemiGround.rgb, u.hemiSky.rgb, N.y * 0.5 + 0.5) * u.hemiSky.w;
        float3 lit = direct + col * hemi;

        // Warm golden dusk/night windows on miniature town walls
        if (in.isBuilding > 0.5 && in.part < 0.5 && in.litAllowed > 0.5 && u.hemiGround.w > 0.05 && in.localY > 0.08 && in.localY < 0.48) {
            float winPat = hash12(floor(in.worldPos.xz * 75.0) + floor(in.worldPos.y * 42.0));
            if (winPat > 0.52) {
                lit += float3(1.0, 0.72, 0.30) * u.hemiGround.w * 2.2;
            }
        }

        if (u.hazeOn > 0.5) {
            float dist = length(in.worldPos - u.cameraPos.xyz);
            float relD = max(0.0, dist - u.cameraPos.w * 0.65);
            float fog = (1.0 - exp(-pow(relD * 0.0028, 2.0))) * 0.42;
            lit = mix(lit, mix(u.skyHorizon.rgb, u.skyTop.rgb, 0.24), clamp(fog, 0.0, 0.44));
        }

        float2 screenUV = in.position.xy / max(float2(1.0), float2(u.viewportW, u.viewportH));
        lit = acesTonemap(lit * u.skyTop.w);
        return float4(applyFilmLook(lit, screenUV, u), 1.0);
    }

    // ---- Pass 5: Dedicated Beer-Lambert Optical Water (water.ts port) ----

    struct WaterOut {
        float4 position [[position]];
        float3 worldPos;
        float2 mapUV;
        float levelKm;
        float cover;
    };

    inline float oceanWaves(float2 p, float t, float lod) {
        float h = 0.0;
        h += vnoise(p * 1.3 + float2(t * 0.12, t * 0.07)) * 0.50;
        h += vnoise(p * 3.1 - float2(t * 0.20, -t * 0.13)) * 0.25;
        if (lod > 0.0) {
            h += vnoise(p * 7.7 + float2(-t * 0.33, t * 0.27)) * 0.14 * lod;
            h += vnoise(p * 17.0 + float2(t * 0.50, t * 0.41)) * 0.07 * lod;
        }
        return h;
    }

    vertex WaterOut aerialWaterVert(
        uint vid [[vertex_id]],
        constant AerialUniforms& u [[buffer(0)]],
        device const WaterVertGPU* verts [[buffer(1)]]
    ) {
        WaterVertGPU wv = verts[vid];
        float3 wp = float3(wv.xz.x, wv.levelKm * u.reliefScale, wv.xz.y);
        WaterOut o;
        o.position = u.viewProj * float4(wp, 1.0);
        o.worldPos = wp;
        o.mapUV = wv.xz / u.sceneSize + 0.5;
        o.levelKm = wv.levelKm;
        o.cover = wv.cover;
        return o;
    }

    fragment float4 aerialWaterFrag(
        WaterOut in [[stage_in]],
        constant AerialUniforms& u [[buffer(0)]],
        texture2d<float, access::sample> globalTex [[texture(0)]],
        texture2d<float, access::sample> patchTex [[texture(1)]],
        texture2d<float, access::sample> colorTex [[texture(2)]],
        texture2d<float, access::sample> tempTex [[texture(3)]],
        texture2d<float, access::sample> covTex [[texture(4)]]
    ) {
        constexpr sampler linSamp(filter::linear, address::clamp_to_edge);
        float4 B = sampleBakedAt(globalTex, patchTex, in.worldPos.xz, u, true);
        float depth = in.levelKm - B.x;
        bool isLake = (in.levelKm > 0.002);
        if (depth <= 0.0002) discard_fragment();
        if (isLake) {
            float cov = smoothstep(0.02, 0.38, in.cover + (vnoise(in.worldPos.xz * 9.0) - 0.5) * 0.25);
            if (cov < 0.02) discard_fragment();
        }

        float dm = depth * 1000.0 * (isLake ? 1.0 : 0.42);
        float2 P = in.worldPos.xz;
        float fw = length(fwidth(P));
        float lod = 1.0 - smoothstep(0.01, 0.055, fw);
        float fine = smoothstep(0.02, 0.12, fw);

        // 4-octave animated wave ripple normal
        float2 wp = P * 2.2;
        float eps = 0.03;
        float h0 = oceanWaves(wp, u.time, lod);
        float hx = oceanWaves(wp + float2(eps, 0.0), u.time, lod);
        float hz = oceanWaves(wp + float2(0.0, eps), u.time, lod);
        float wSlope = 0.055 * (1.0 - 0.88 * fine);
        float3 N = normalize(float3(-(hx - h0) / eps * wSlope, 1.0, -(hz - h0) / eps * wSlope));

        float3 V = normalize(u.cameraPos.xyz - in.worldPos);
        float3 L = normalize(u.keyDir.xyz);
        float cs = sampleCloudShadow(covTex, in.worldPos, L, u);
        float uLight = clamp(0.28 + 0.72 * (1.0 - u.keyColor.w), 0.18, 1.0);

        // Beer-Lambert optical absorption over seabed + coral/seagrass
        float3 bed = colorTex.sample(linSamp, clamp(in.mapUV, float2(0.001), float2(0.999))).rgb;
        if (dm < 60.0) {
            if (dm < 45.0 && dm > 1.5) {
                float reef = smoothstep(0.52, 0.62, fbm5(P * 2.4 + 3.0)) * (1.0 - smoothstep(4.0, 45.0, dm)) * smoothstep(1.5, 4.0, dm);
                bed = mix(bed, bed * float3(0.35, 0.42, 0.36), reef * 0.82);
            }
            if (dm > 6.0) {
                float grass = smoothstep(0.55, 0.70, fbm3(P * 6.0 - 9.0)) * smoothstep(6.0, 15.0, dm) * (1.0 - smoothstep(25.0, 60.0, dm));
                bed = mix(bed, bed * float3(0.45, 0.55, 0.42), grass * 0.48);
            }
            bed *= mix(0.72, 1.0, smoothstep(0.0, 2.5, dm));
        }

        float3 absorb = isLake ? float3(0.16, 0.07, 0.06) : float3(0.10, 0.030, 0.016);
        float3 scatter = isLake ? float3(0.028, 0.095, 0.110) : float3(0.007, 0.042, 0.076);
        float3 T = exp(-absorb * dm * 2.0);
        float diff = (max(L.y, 0.0) * 0.8 + 0.2) * cs;
        float3 body = bed * T * diff * 1.15 + scatter * (1.0 - T) * (0.58 + 0.42 * cs);

        // Shallow-water animated sun caustics
        if (dm < 8.0 && lod > 0.0) {
            float2 q = P * 40.0 + (float2(vnoise(P * 20.0), vnoise(P * 20.0 + 31.0)) - 0.5) * 1.6;
            float c1 = 1.0 - abs(vnoise(q + float2(u.time * 0.16, u.time * 0.09)) * 2.0 - 1.0);
            float c2 = 1.0 - abs(vnoise(q * 1.37 - float2(u.time * 0.12, u.time * 0.15) + 7.0) * 2.0 - 1.0);
            float caust = pow(max(c1, c2 * 0.92), 6.0) * (1.0 - smoothstep(1.0, 8.0, dm)) * smoothstep(0.2, 1.2, dm) * lod * 0.65;
            body += float3(0.90, 1.0, 0.95) * caust * 0.14 * cs;
        }
        body *= uLight;

        // Fresnel sky reflection + crisp sun glitter
        float3 R = reflect(-V, N);
        float3 sky = mix(u.skyHorizon.rgb, u.skyTop.rgb, smoothstep(0.0, 0.52, max(0.0, R.y)));
        float fres = 0.02 + 0.98 * pow(1.0 - max(dot(N, V), 0.0), 5.0);
        float3 col = mix(body, sky * uLight, fres * 0.82);

        float3 Hh = normalize(L + V);
        float nh = max(dot(N, Hh), 0.0);
        float specPow = mix(240.0, 48.0, fine);
        float glitter = pow(nh, specPow) * mix(1.4, 0.45, fine) * smoothstep(-0.04, 0.20, L.y) * cs;
        col += u.keyColor.rgb * glitter * u.keyDir.w * 0.65;

        // Shoreline surf & advancing foam along exact sub-pixel coastline
        if (!isLake && dm < 14.0) {
            float shoreFoam = (1.0 - smoothstep(0.0, 2.2, dm)) * (0.55 + 0.45 * vnoise(P * 26.0 + u.time * 0.35));
            float surfWave = smoothstep(0.62, 0.94, sin(dm * 1.15 - u.time * 1.4 + fbm3(P * 4.5) * 4.0)) * (1.0 - smoothstep(1.5, 11.0, dm)) * smoothstep(0.4, 1.6, dm);
            float foam = clamp(shoreFoam * 0.65 + surfWave * 0.42, 0.0, 0.85) * lod;
            col = mix(col, float3(0.84, 0.90, 0.92) * (0.45 + 0.55 * diff) * uLight, foam);
        }

        // Polar sea ice
        float tempC = tempTex.sample(linSamp, clamp(in.mapUV, float2(0.001), float2(0.999))).r;
        if (!isLake && tempC < -3.0) {
            float ice = smoothstep(-3.0, -10.0, tempC + (fbm3(P * 2.5) - 0.5) * 4.0);
            float3 iceCol = float3(0.76, 0.83, 0.88) * (0.45 + 0.55 * diff) * uLight;
            col = mix(col, iceCol, ice * 0.88);
        }

        // Smooth shore feathering so shoreline is 100% anti-aliased
        float shoreAlpha = smoothstep(0.0, 0.45, dm);

        if (u.hazeOn > 0.5) {
            float dist = length(in.worldPos - u.cameraPos.xyz);
            float relD = max(0.0, dist - u.cameraPos.w * 0.65);
            float fog = (1.0 - exp(-pow(relD * 0.0028, 2.0))) * 0.42;
            col = mix(col, mix(u.skyHorizon.rgb, u.skyTop.rgb, 0.24), clamp(fog, 0.0, 0.44));
        }

        float2 screenUV = in.position.xy / max(float2(1.0), float2(u.viewportW, u.viewportH));
        col = acesTonemap(col * u.skyTop.w);
        return float4(applyFilmLook(col, screenUV, u), shoreAlpha);
    }

    // ---- Pass 6: True 3D Volumetric Cumulus Cloud Raymarching (volumetric.ts port) ----

    inline float HG(float c, float g) {
        float g2 = g * g;
        return (1.0 - g2) / (12.56637 * pow(max(0.001, 1.0 + g2 - 2.0 * g * c), 1.5));
    }

    inline float cloudDensity(
        float3 p,
        bool cheap,
        float baseY,
        float topY,
        texture2d<float, access::sample> covTex,
        texture3d<float, access::sample> volTex,
        constant AerialUniforms& u
    ) {
        constexpr sampler repSamp(filter::linear, address::repeat);
        float2 mq = (p.xz / u.sceneSize) + 0.5;
        float edge = smoothstep(0.07, 0.20, min(min(mq.x, 1.0 - mq.x), min(mq.y, 1.0 - mq.y)));
        if (edge <= 0.0) return 0.0;
        float h = (p.y - baseY) / (topY - baseY);
        if (h < 0.0 || h > 1.0) return 0.0;

        float3 wq = p * 0.042 + float3(u.time * 0.002, 0.0, 0.0);
        float2 warp = (volTex.sample(repSamp, wq).rg - 0.5) * 0.024;
        float2 cuv = (p.xz / 120.0) + float2(u.time * 0.004, u.time * 0.0018) + warp;
        float cov = covTex.sample(repSamp, cuv).r;
        if (cov < 0.02) return 0.0;

        float topH = mix(0.32, 1.0, cov);
        float shape = smoothstep(0.0, 0.12, h) * (1.0 - smoothstep(topH * 0.45, topH, h));
        float3 q = p * 0.095 + float3(u.time * 0.005, 0.0, u.time * 0.0025);
        float n = volTex.sample(repSamp, q).r;
        float c = cov * shape * edge;
        float d = clamp((n - (1.0 - c)) / max(c, 0.001), 0.0, 1.0);
        if (!cheap && d > 0.0) {
            float dn = volTex.sample(repSamp, q * 3.4 + float3(0.0, u.time * 0.008, 0.0)).g;
            d = clamp(d - (dn - 0.30) * mix(0.38, 0.22, h) * (1.0 - d), 0.0, 1.0);
        }
        return d;
    }

    fragment float4 aerialCloudFrag(
        SkyOut in [[stage_in]],
        constant AerialUniforms& u [[buffer(0)]],
        texture2d<float, access::sample> depthTex [[texture(0)]],
        texture2d<float, access::sample> covTex [[texture(1)]],
        texture3d<float, access::sample> volTex [[texture(2)]]
    ) {
        constexpr sampler ptSamp(filter::nearest, address::clamp_to_edge);
        float2 depthUV = in.position.xy / float2(max(1u, depthTex.get_width()), max(1u, depthTex.get_height()));
        float depth = depthTex.sample(ptSamp, depthUV).r;
        float2 ndc = float2(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0);
        float4 pNear = u.invViewProj * float4(ndc, 0.0, 1.0);
        float4 pFar  = u.invViewProj * float4(ndc, 1.0, 1.0);
        float3 ro = u.cameraPos.xyz;
        float3 dir = normalize(pFar.xyz / pFar.w - pNear.xyz / pNear.w);

        float sceneDist = 1e6;
        if (depth < 0.9998) {
            float4 pScene = u.invViewProj * float4(ndc, depth, 1.0);
            sceneDist = length(pScene.xyz / pScene.w - ro);
        }

        float baseY = max(3.8, u.reliefScale * 0.72 + 1.8);
        float topY = baseY + 2.3;

        float t0, t1;
        if (abs(dir.y) < 1e-4) {
            if (ro.y < baseY || ro.y > topY) return float4(0.0);
            t0 = 0.0; t1 = 280.0;
        } else {
            float a = (baseY - ro.y) / dir.y;
            float b = (topY - ro.y) / dir.y;
            t0 = max(min(a, b), 0.0);
            t1 = max(a, b);
        }
        t1 = min(t1, min(sceneDist, 320.0));
        // Intersect strictly inside map XZ footprint so clouds never float off the diorama edge
        float2 halfM = u.sceneSize * 0.44;
        float2 invD = 1.0 / select(dir.xz, float2(1e-5), abs(dir.xz) < 1e-5);
        float2 ta = (-halfM - ro.xz) * invD;
        float2 tb = ( halfM - ro.xz) * invD;
        float2 tmin = min(ta, tb), tmax = max(ta, tb);
        t0 = max(t0, max(tmin.x, tmin.y));
        t1 = min(t1, min(tmax.x, tmax.y));
        if (t1 <= t0) return float4(0.0);

        int steps = int(clamp(ceil((t1 - t0) / 0.42), 18.0, 44.0));
        float dt = (t1 - t0) / float(steps);
        float t = t0 + dt * ign(in.position.xy);

        float3 L = normalize(u.keyDir.xyz);
        float cosT = dot(dir, L);
        float phase = mix(HG(cosT, 0.62), HG(cosT, -0.22), 0.35) * 12.56637;
        float sigma = 2.05;
        float lstep = (topY - baseY) * 0.14;
        float zoomed = 1.0 - smoothstep(24.0, 52.0, u.cameraPos.w);
        float uLight = clamp(0.14 + 0.86 * (1.0 - u.keyColor.w), 0.10, 1.0);

        float3 col = float3(0.0);
        float trans = 1.0;
        float firstHit = -1.0;
        for (int i = 0; i < 44; i++) {
            if (i >= steps) break;
            float3 p = ro + dir * t;
            float fadeNear = smoothstep(3.0, 10.0, t) * mix(1.0, smoothstep(u.cameraPos.w * 0.85, u.cameraPos.w * 1.45, t), zoomed);
            float d = cloudDensity(p, false, baseY, topY, covTex, volTex, u) * fadeNear;
            if (d > 0.004) {
                if (firstHit < 0.0) firstHit = t;
                float sumL = 0.0;
                float3 lp = p;
                for (int j = 0; j < 4; j++) {
                    float stepLen = lstep * (1.0 + float(j) * 0.55);
                    lp += L * stepLen;
                    sumL += cloudDensity(lp, true, baseY, topY, covTex, volTex, u) * stepLen;
                }
                float Tl = exp(-sumL * sigma * 1.35);
                float powder = 1.0 - exp(-d * 5.0);
                float h = clamp((p.y - baseY) / (topY - baseY), 0.0, 1.0);
                float3 amb = mix(u.skyHorizon.rgb * 0.48, u.skyTop.rgb * 1.15, h) * (0.52 + 0.48 * h) * uLight;
                float3 S = u.keyColor.rgb * u.keyDir.w * Tl * phase * mix(0.55, 1.0, powder) * 1.45 + amb;
                float st = exp(-d * sigma * dt);
                col += trans * S * (1.0 - st);
                trans *= st;
                if (trans < 0.02) break;
            }
            t += dt;
        }

        float alpha = 1.0 - trans;
        if (alpha < 0.005) return float4(0.0);
        float3 unpremul = col / alpha;
        if (u.hazeOn > 0.5 && firstHit > 0.0) {
            float fog = 1.0 - exp(-pow(firstHit * 0.0036, 2.0));
            unpremul = mix(unpremul, mix(u.skyHorizon.rgb, u.skyTop.rgb, 0.14), clamp(fog, 0.0, 0.8));
        }
        float3 graded = applyFilmLook(acesTonemap(unpremul * u.skyTop.w), in.uv, u);
        return float4(graded, alpha);
    }
    """
}

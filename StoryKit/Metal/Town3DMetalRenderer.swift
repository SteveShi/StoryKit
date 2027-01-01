import CoreGraphics
import Foundation
import Metal
import ZeroKitCore
import simd

/// Native Metal 3D Settlement Sandbox renderer (`town3d` mode) injected into `ZeroKitCanvasView.renderHooks.preGlass`.
/// Renders procedural buildings (with roof tiles, masonry, timber, glowing windows, growth timeline), carved terrain
/// with rasterized ground albedo + diorama plinth, animated water, and instanced 14-species trees across 3 styles
/// (Realistic / Painted / Line Art) and a full 24h daylight cycle.
@MainActor
public final class Town3DMetalRenderer {
    public let device: MTLDevice
    private let library: MTLLibrary
    private let depthStateWrite: MTLDepthStencilState
    private let depthStateWater: MTLDepthStencilState
    private let depthStateNone: MTLDepthStencilState

    private var skyPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var groundPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var rimPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var waterPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var buildingPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var treePipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    private var depthTexture: MTLTexture?
    private var depthSize: SIMD2<Int> = .zero
    private var fallbackGroundTex: MTLTexture

    // Uploaded settlement 3D scene
    public private(set) var meta: Town3DBuildMeta?
    public private(set) var worldScale: Float = 0.1
    public private(set) var halfSizeMeters: SIMD2<Float> = SIMD2<Float>(500, 500)

    private var buildingVertBuf: MTLBuffer?
    private var buildingVertCount: Int = 0

    private var terrainVertBuf: MTLBuffer?
    private var terrainIdxBuf: MTLBuffer?
    private var terrainIdxCount: Int = 0
    private var waterIdxBuf: MTLBuffer?
    private var waterIdxCount: Int = 0

    private var rimVertBuf: MTLBuffer?
    private var rimVertCount: Int = 0

    private var groundAlbedoTex: MTLTexture?
    private var groundSubRectNorm: SIMD4<Float> = SIMD4<Float>(0, 0, 1, 1)

    // Instanced trees grouped by species 0..13
    private struct SpeciesMesh {
        let vertBuf: MTLBuffer
        let idxBuf: MTLBuffer
        let idxCount: Int
    }
    private var speciesMeshes: [SpeciesMesh] = []
    private var treeInstanceBuf: MTLBuffer?
    private var speciesBatches: [(species: Int, offset: Int, count: Int)] = []

    // Packed GPU structures (matched 1:1 with MSL)
    private struct BuildingVertGPU {
        var pos: SIMD3<Float>
        var nrmSeed: SIMD4<Int8>
        var colFace: SIMD4<UInt8>
        var uv: SIMD3<Float>
        var life: SIMD3<Float>
    }

    private struct TerrainVertGPU {
        var pos: SIMD3<Float>
        var nrm: SIMD4<Int8>
        var nrm2: SIMD4<Int8>
        var carve: SIMD4<Float>
    }

    private struct RimVertGPU {
        var pos: SIMD3<Float>
        var nrm: SIMD3<Float>
    }

    private struct TreeMeshVertGPU {
        var pos: SIMD3<Float>
        var nrm: SIMD3<Float>
        var isBark: Float
        var tierShade: Float
    }

    private struct TreeInstanceGPU {
        var posR: SIMD4<Float>      // x, groundY, z, crownR
        var life: SIMD2<Float>      // born, died
        var attr0: SIMD4<UInt8>     // sp+accent*16, hs, crowd, seed
        var attr1: SIMD4<UInt8>     // r, g, b, seed2
        var _pad: SIMD2<UInt32> = .zero
    }

    private struct TownUniforms {
        var viewProj: simd_float4x4
        var invViewProj: simd_float4x4
        var cameraPos: SIMD4<Float>
        var keyDir: SIMD4<Float>        // xyz = normalized dir to light, w = keyIntensity
        var keyColor: SIMD4<Float>      // rgb = linear light color, w = night (0..1)
        var hemiSky: SIMD4<Float>       // rgb, w = hemiIntensity
        var hemiGround: SIMD4<Float>    // rgb, w = cityLights (0..1)
        var skyTop: SIMD4<Float>        // rgb, w = exposure
        var skyHorizon: SIMD4<Float>    // rgb, w = hazeOn (0/1)
        var mapSizeMeters: SIMD2<Float>
        var worldScale: Float
        var currentPop: Float
        var styleMode: Int32            // 0 = realistic, 1 = painted, 2 = line
        var time: Float
        var cultureIndex: Int32         // 0 = west, 1 = east, 2 = wa, 3 = islamic
        var wear: Float                 // global weathering amount (0..1)
        var groundSubRect: SIMD4<Float> // (u0, v0, uSpan, vSpan)
        var wallCore: SIMD4<Float>      // rgb = linear wall core color, w = storey height (m)
        var wallCourse: SIMD4<Float>    // xy = masonry course height & block length (m), zw = 0
    }

    public init(device: MTLDevice) throws {
        self.device = device
        self.library = try device.makeLibrary(source: Self.mslSource, options: nil)

        let dsWrite = MTLDepthStencilDescriptor()
        dsWrite.depthCompareFunction = .lessEqual
        dsWrite.isDepthWriteEnabled = true
        guard let dsw = device.makeDepthStencilState(descriptor: dsWrite) else {
            throw ComputeError.allocationFailed("Failed to create Town3D depth state")
        }
        self.depthStateWrite = dsw

        let dsWater = MTLDepthStencilDescriptor()
        dsWater.depthCompareFunction = .lessEqual
        dsWater.isDepthWriteEnabled = false
        guard let dswat = device.makeDepthStencilState(descriptor: dsWater) else {
            throw ComputeError.allocationFailed("Failed to create Town3D water depth state")
        }
        self.depthStateWater = dswat

        let dsNone = MTLDepthStencilDescriptor()
        dsNone.depthCompareFunction = .always
        dsNone.isDepthWriteEnabled = false
        guard let dsn = device.makeDepthStencilState(descriptor: dsNone) else {
            throw ComputeError.allocationFailed("Failed to create Town3D sky depth state")
        }
        self.depthStateNone = dsn

        // 2x2 warm parchment fallback ground texture
        let fbDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2, height: 2, mipmapped: false)
        fbDesc.usage = [.shaderRead]
        fbDesc.storageMode = .shared
        guard let fb = device.makeTexture(descriptor: fbDesc) else {
            throw ComputeError.allocationFailed("Failed to create Town3D fallback ground texture")
        }
        var px: [UInt32] = [0xFF8AA172, 0xFF8AA172, 0xFF8AA172, 0xFF8AA172]
        fb.replace(region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0, withBytes: &px, bytesPerRow: 8)
        self.fallbackGroundTex = fb

        buildProceduralTreeMeshes()
    }

    public var hasData: Bool { meta != nil && (terrainIdxCount > 0 || buildingVertCount > 0) }

    /// Releases 3D meshes, ground texture, and depth buffer immediately on exiting Town3D mode.
    public func releaseTransientGPUResources() {
        depthTexture?.setPurgeableState(.empty)
        depthTexture = nil
        depthSize = .zero
        buildingVertBuf = nil
        buildingVertCount = 0
        terrainVertBuf = nil
        terrainIdxBuf = nil
        terrainIdxCount = 0
        waterIdxBuf = nil
        waterIdxCount = 0
        rimVertBuf = nil
        rimVertCount = 0
        groundAlbedoTex = nil
        treeInstanceBuf = nil
        speciesBatches = []
        meta = nil
    }

    /// Maps settlement meters `(x, y, z)` into centered 100-unit diorama coordinates.
    public func metersToScene(_ p: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>((p.x - halfSizeMeters.x) * worldScale, p.y * worldScale, (p.z - halfSizeMeters.y) * worldScale)
    }

    public func upload(buffers: Town3DMeshBuffers) {
        meta = buffers.meta
        let w = Float(max(1.0, buffers.meta.width))
        let h = Float(max(1.0, buffers.meta.height))
        halfSizeMeters = SIMD2<Float>(w * 0.5, h * 0.5)
        worldScale = 100.0 / max(w, h)

        packBuildings(buffers)
        packTerrainAndRim(buffers)
        packTrees(buffers)
    }

    public func uploadGroundTexture(packet: RasterizedMapPacket) {
        let r = packet.raster
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: r.width,
            height: r.height,
            mipmapped: true
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return }
        r.bgraPixels.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                tex.replace(
                    region: MTLRegionMake2D(0, 0, r.width, r.height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: r.bytesPerRow
                )
            }
        }
        // Generate mipmaps on a quick blit command buffer for crisp distant filtering
        if let queue = device.makeCommandQueue(),
           let cmd = queue.makeCommandBuffer(),
           let blit = cmd.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cmd.commit()
        }
        groundAlbedoTex = tex
        let mw = max(1.0, Float(packet.meta.width))
        let mh = max(1.0, Float(packet.meta.height))
        groundSubRectNorm = SIMD4<Float>(
            Float(packet.meta.M) / mw,
            Float(packet.meta.M) / mh,
            Float(packet.meta.MW) / mw,
            Float(packet.meta.MH) / mh
        )
    }

    // MARK: - Buffer Packing

    private func packBuildings(_ b: Town3DMeshBuffers) {
        let n = b.meta.buildingVerts
        guard n > 0,
              b.bPos.count >= n * 12,
              b.bNrm.count >= n * 4,
              b.bCol.count >= n * 4,
              b.bUv.count >= n * 12,
              b.bLife.count >= n * 12 else {
            buildingVertBuf = nil
            buildingVertCount = 0
            return
        }
        let byteLen = n * MemoryLayout<BuildingVertGPU>.stride
        guard let mtlBuf = device.makeBuffer(length: byteLen, options: .storageModeShared) else { return }
        let dst = mtlBuf.contents().bindMemory(to: BuildingVertGPU.self, capacity: n)

        b.bPos.withUnsafeBytes { posRaw in
            b.bNrm.withUnsafeBytes { nrmRaw in
                b.bCol.withUnsafeBytes { colRaw in
                    b.bUv.withUnsafeBytes { uvRaw in
                        b.bLife.withUnsafeBytes { lifeRaw in
                            let pos = posRaw.bindMemory(to: Float.self)
                            let nrm = nrmRaw.bindMemory(to: Int8.self)
                            let col = colRaw.bindMemory(to: UInt8.self)
                            let uv = uvRaw.bindMemory(to: Float.self)
                            let life = lifeRaw.bindMemory(to: Float.self)
                            for i in 0..<n {
                                let i3 = i * 3
                                let i4 = i * 4
                                dst[i] = BuildingVertGPU(
                                    pos: SIMD3<Float>(pos[i3], pos[i3 + 1], pos[i3 + 2]),
                                    nrmSeed: SIMD4<Int8>(nrm[i4], nrm[i4 + 1], nrm[i4 + 2], nrm[i4 + 3]),
                                    colFace: SIMD4<UInt8>(col[i4], col[i4 + 1], col[i4 + 2], col[i4 + 3]),
                                    uv: SIMD3<Float>(uv[i3], uv[i3 + 1], uv[i3 + 2]),
                                    life: SIMD3<Float>(life[i3], life[i3 + 1], life[i3 + 2])
                                )
                            }
                        }
                    }
                }
            }
        }
        buildingVertBuf = mtlBuf
        buildingVertCount = n
    }

    private func packTerrainAndRim(_ b: Town3DMeshBuffers) {
        let nv = b.meta.terrainVerts
        if nv > 0,
           b.tPos.count >= nv * 12,
           b.tNrm.count >= nv * 3,
           b.tNrm2.count >= nv * 3,
           b.tCarve.count >= nv * 16,
           let vBuf = device.makeBuffer(length: nv * MemoryLayout<TerrainVertGPU>.stride, options: .storageModeShared) {
            let dst = vBuf.contents().bindMemory(to: TerrainVertGPU.self, capacity: nv)
            b.tPos.withUnsafeBytes { pRaw in
                b.tNrm.withUnsafeBytes { nRaw in
                    b.tNrm2.withUnsafeBytes { n2Raw in
                        b.tCarve.withUnsafeBytes { cRaw in
                            let p = pRaw.bindMemory(to: Float.self)
                            let n1 = nRaw.bindMemory(to: Int8.self)
                            let n2 = n2Raw.bindMemory(to: Int8.self)
                            let c = cRaw.bindMemory(to: Float.self)
                            for i in 0..<nv {
                                let i3 = i * 3
                                let i4 = i * 4
                                dst[i] = TerrainVertGPU(
                                    pos: SIMD3<Float>(p[i3], p[i3 + 1], p[i3 + 2]),
                                    nrm: SIMD4<Int8>(n1[i3], n1[i3 + 1], n1[i3 + 2], 0),
                                    nrm2: SIMD4<Int8>(n2[i3], n2[i3 + 1], n2[i3 + 2], 0),
                                    carve: SIMD4<Float>(c[i4], c[i4 + 1], c[i4 + 2], c[i4 + 3])
                                )
                            }
                        }
                    }
                }
            }
            terrainVertBuf = vBuf
        } else {
            terrainVertBuf = nil
        }

        terrainIdxCount = b.meta.terrainIndices
        terrainIdxBuf = terrainIdxCount > 0 ? b.tIdx.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) } : nil

        waterIdxCount = b.meta.waterIndices
        waterIdxBuf = waterIdxCount > 0 ? b.tWet.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) } : nil

        // Diorama plinth skirt extruded downward from terrain rim
        let nr = b.meta.rimVerts
        if nr >= 2, b.tRim.count >= nr * 12 {
            var rimVerts: [RimVertGPU] = []
            rimVerts.reserveCapacity((nr - 1) * 6)
            let baseBottomY: Float = -24.0
            b.tRim.withUnsafeBytes { raw in
                let r = raw.bindMemory(to: Float.self)
                for i in 0..<(nr - 1) {
                    let a = SIMD3<Float>(r[i * 3], r[i * 3 + 1], r[i * 3 + 2])
                    let c = SIMD3<Float>(r[(i + 1) * 3], r[(i + 1) * 3 + 1], r[(i + 1) * 3 + 2])
                    let aBot = SIMD3<Float>(a.x, baseBottomY, a.z)
                    let cBot = SIMD3<Float>(c.x, baseBottomY, c.z)
                    let edge = c - a
                    let outward = simd_normalize(SIMD3<Float>(edge.z, 0, -edge.x) + SIMD3<Float>(1e-5, 0, 0))
                    rimVerts.append(RimVertGPU(pos: a, nrm: outward))
                    rimVerts.append(RimVertGPU(pos: aBot, nrm: outward))
                    rimVerts.append(RimVertGPU(pos: c, nrm: outward))
                    rimVerts.append(RimVertGPU(pos: c, nrm: outward))
                    rimVerts.append(RimVertGPU(pos: aBot, nrm: outward))
                    rimVerts.append(RimVertGPU(pos: cBot, nrm: outward))
                }
            }
            rimVertCount = rimVerts.count
            rimVertBuf = rimVerts.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        } else {
            rimVertBuf = nil
            rimVertCount = 0
        }
    }

    private func packTrees(_ b: Town3DMeshBuffers) {
        let count = b.meta.treeCount
        guard count > 0, b.treeInst.count >= count * 24, b.treeAttr.count >= count * 12 else {
            treeInstanceBuf = nil
            speciesBatches = []
            return
        }
        var buckets = Array(repeating: [TreeInstanceGPU](), count: 14)
        b.treeInst.withUnsafeBytes { fRaw in
            b.treeAttr.withUnsafeBytes { bRaw in
                let f = fRaw.bindMemory(to: Float.self)
                let a = bRaw.bindMemory(to: UInt8.self)
                for i in 0..<count {
                    let fo = i * 6
                    let bo = i * 12
                    let sp = Int(a[bo] & 0x0F)
                    guard sp >= 0 && sp < 14 else { continue }
                    buckets[sp].append(TreeInstanceGPU(
                        posR: SIMD4<Float>(f[fo], f[fo + 1], f[fo + 2], f[fo + 3]),
                        life: SIMD2<Float>(f[fo + 4], f[fo + 5]),
                        attr0: SIMD4<UInt8>(a[bo], a[bo + 1], a[bo + 2], a[bo + 3]),
                        attr1: SIMD4<UInt8>(a[bo + 4], a[bo + 5], a[bo + 6], a[bo + 7])
                    ))
                }
            }
        }
        var flat: [TreeInstanceGPU] = []
        flat.reserveCapacity(count)
        var batches: [(species: Int, offset: Int, count: Int)] = []
        for sp in 0..<14 {
            if !buckets[sp].isEmpty {
                batches.append((species: sp, offset: flat.count, count: buckets[sp].count))
                flat.append(contentsOf: buckets[sp])
            }
        }
        speciesBatches = batches
        treeInstanceBuf = flat.isEmpty ? nil : flat.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
    }

    private func buildProceduralTreeMeshes() {
        // Exact 14 species profiles from web/cartographer/src/render/town3d/treeSpecies.ts
        let profiles: [([(Float, Float)], Float, Float)] = [
            // 0 oak
            ([(0.50, 0.74), (0.98, 1.05), (1.06, 1.45), (0.74, 2.02), (0.0, 2.40)], 0.115, 0.30),
            // 1 poplar
            ([(0.30, 0.72), (0.60, 1.25), (0.66, 1.95), (0.44, 2.80), (0.0, 3.38)], 0.085, 0.20),
            // 2 cypress
            ([(0.20, 0.20), (0.40, 0.85), (0.45, 1.70), (0.30, 2.95), (0.0, 4.00)], 0.070, 0.10),
            // 3 spruce
            ([(0.40, 0.42), (0.80, 0.62), (0.62, 1.55), (0.32, 2.85), (0.0, 4.15)], 0.075, 0.22),
            // 4 pine
            ([(0.35, 1.42), (0.98, 1.66), (1.08, 2.00), (0.62, 2.45), (0.0, 2.72)], 0.100, 0.28),
            // 5 willow
            ([(0.82, 0.22), (1.06, 0.85), (1.08, 1.45), (0.72, 2.05), (0.0, 2.38)], 0.140, 0.20),
            // 6 palm
            ([(0.14, 3.00), (1.00, 2.95), (1.20, 3.30), (0.62, 3.85), (0.0, 4.05)], 0.085, 0.35),
            // 7 fruit
            ([(0.42, 0.46), (0.88, 0.68), (0.96, 0.98), (0.62, 1.40), (0.0, 1.62)], 0.085, 0.22),
            // 8 ornamental
            ([(0.42, 0.62), (1.02, 0.95), (1.14, 1.30), (0.72, 1.74), (0.0, 1.98)], 0.090, 0.30),
            // 9 bamboo
            ([(0.22, 0.40), (0.45, 1.40), (0.55, 2.30), (0.35, 3.20), (0.0, 3.70)], 0.045, 0.16),
            // 10 shrub
            ([(0.55, 0.04), (0.95, 0.32), (0.98, 0.62), (0.65, 0.92), (0.0, 1.10)], 0.0, 0.24),
            // 11 reed
            ([(0.30, 0.00), (0.55, 0.45), (0.62, 0.95), (0.45, 1.35), (0.0, 1.60)], 0.0, 0.22),
            // 12 hedge
            ([(0.55, 0.00), (0.58, 0.35), (0.56, 0.72), (0.46, 0.96), (0.0, 1.05)], 0.0, 0.08),
            // 13 vine
            ([(0.30, 0.25), (0.36, 0.65), (0.35, 1.05), (0.28, 1.32), (0.0, 1.42)], 0.05, 0.12),
        ]

        speciesMeshes = profiles.enumerated().compactMap { spIdx, spec in
            let (rings, trunkR, lump) = spec
            var verts: [TreeMeshVertGPU] = []
            var indices: [UInt16] = []
            let segs = 8

            // Bark trunk cylinder
            if trunkR > 0.01 {
                let topY = rings.first?.1 ?? 0.6
                let baseStart = UInt16(verts.count)
                for s in 0..<segs {
                    let ang = Float(s) / Float(segs) * Float.pi * 2.0
                    let nx = cos(ang), nz = sin(ang)
                    verts.append(TreeMeshVertGPU(pos: SIMD3<Float>(nx * trunkR * 1.15, -0.05, nz * trunkR * 1.15), nrm: SIMD3<Float>(nx, 0.05, nz), isBark: 1.0, tierShade: 0.75))
                    verts.append(TreeMeshVertGPU(pos: SIMD3<Float>(nx * trunkR * 0.72, topY + 0.25, nz * trunkR * 0.72), nrm: SIMD3<Float>(nx, 0.1, nz), isBark: 1.0, tierShade: 0.95))
                }
                for s in 0..<segs {
                    let a = baseStart + UInt16(s * 2)
                    let b = baseStart + UInt16(((s + 1) % segs) * 2)
                    indices.append(a); indices.append(b); indices.append(a + 1)
                    indices.append(b); indices.append(b + 1); indices.append(a + 1)
                }
            }

            // Crown lathe with gentle organic lumpiness
            let crownBase = UInt16(verts.count)
            for (rIdx, ring) in rings.enumerated() {
                let (rad, y) = ring
                let tier = Float(rIdx) / Float(max(1, rings.count - 1))
                for s in 0..<segs {
                    let ang = Float(s) / Float(segs) * Float.pi * 2.0
                    let wob = 1.0 + lump * 0.35 * sin(ang * 3.0 + Float(rIdx * 2 + spIdx))
                    let rr = rad * wob
                    let ny = (rIdx == 0) ? -0.45 : (rIdx == rings.count - 1 ? 1.0 : (tier - 0.35) * 0.9)
                    let n = simd_normalize(SIMD3<Float>(cos(ang) * 0.85, ny, sin(ang) * 0.85))
                    let shade = 0.68 + 0.38 * tier
                    verts.append(TreeMeshVertGPU(pos: SIMD3<Float>(cos(ang) * rr, y, sin(ang) * rr), nrm: n, isBark: 0.0, tierShade: shade))
                }
            }
            for rIdx in 0..<(rings.count - 1) {
                let row0 = crownBase + UInt16(rIdx * segs)
                let row1 = crownBase + UInt16((rIdx + 1) * segs)
                for s in 0..<segs {
                    let sNext = (s + 1) % segs
                    let a = row0 + UInt16(s)
                    let b = row0 + UInt16(sNext)
                    let c = row1 + UInt16(s)
                    let d = row1 + UInt16(sNext)
                    indices.append(a); indices.append(b); indices.append(c)
                    indices.append(b); indices.append(d); indices.append(c)
                }
            }

            guard let vb = verts.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
                  let ib = indices.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else {
                return nil
            }
            return SpeciesMesh(vertBuf: vb, idxBuf: ib, idxCount: indices.count)
        }
    }

    // MARK: - Daylight Computation (ported from web/cartographer/src/render/aerial/daylight.ts)

    private struct DaylightParams {
        var keyDir: SIMD3<Float>
        var keyColor: SIMD3<Float>
        var keyIntensity: Float
        var hemiSky: SIMD3<Float>
        var hemiGround: SIMD3<Float>
        var hemiIntensity: Float
        var skyTop: SIMD3<Float>
        var skyHorizon: SIMD3<Float>
        var night: Float
        var cityLights: Float
        var exposure: Float
    }

    private static func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = max(0.0, min(1.0, (x - e0) / (e1 - e0)))
        return t * t * (3.0 - 2.0 * t)
    }

    private static func computeDaylight(options: Town3DOptionsModel) -> DaylightParams {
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
        let sunLow = SIMD3<Float>(1.0, 0.50, 0.26)
        sunCol = simd_mix(sunCol, sunLow, SIMD3<Float>(repeating: max(1.0 - smoothstep(-2, 3, el), 0.35 * smoothstep(14, 2, el))))

        let k = max(0.32, min(1.0, sin(max(el, 0.0) * .pi / 180.0) * 2.2))
        let sunFade = smoothstep(-3, 2, el)
        let day = smoothstep(-12, 2, el)
        let night = 1.0 - day
        let moonUp = smoothstep(3, 14, moonEl)
        let golden = smoothstep(14, 2, el) * smoothstep(-3, 1, el)
        let twilight = smoothstep(7, 0, el) * smoothstep(-12, -3, el)

        let moonKey = el <= -3.0
        let keyDir = moonKey ? moonDir : sunDir
        var keyColor = moonKey ? SIMD3<Float>(0.34, 0.50, 0.88) : sunCol
        var keyIntensity: Float = moonKey ? (0.24 * moonUp) : (2.35 * k * sunFade * (1.0 + 0.35 * golden))

        var skyTop = SIMD3<Float>(0.18, 0.36, 0.64) * (0.35 + 0.65 * k)
        var skyHorizon = simd_mix(SIMD3<Float>(0.62, 0.74, 0.88), SIMD3<Float>(0.94, 0.74, 0.55), SIMD3<Float>(repeating: warm * 0.48)) * (0.45 + 0.55 * k)
        if el < 0 {
            let f = smoothstep(0, -12, el)
            skyTop = simd_mix(skyTop, SIMD3<Float>(0.005, 0.010, 0.032), SIMD3<Float>(repeating: f))
            skyHorizon = simd_mix(skyHorizon, SIMD3<Float>(0.016, 0.024, 0.058), SIMD3<Float>(repeating: f))
            skyHorizon += SIMD3<Float>(0.24, 0.10, 0.09) * twilight
        }

        var hemiSky = simd_mix(SIMD3<Float>(0.72, 0.82, 0.94), SIMD3<Float>(0.92, 0.78, 0.64), SIMD3<Float>(repeating: golden * 0.6))
        hemiSky = simd_mix(hemiSky, SIMD3<Float>(0.10, 0.16, 0.34), SIMD3<Float>(repeating: night))
        let hemiGround = simd_mix(SIMD3<Float>(0.34, 0.28, 0.22), SIMD3<Float>(0.03, 0.04, 0.08), SIMD3<Float>(repeating: night))
        var hemiIntensity: Float = 0.62 * day + 0.16 * night

        // Style-specific lighting adjustments (from packs/cartography/town3d/styles.ts)
        if options.style == .painted {
            keyColor *= SIMD3<Float>(1.0, 1.0 - 0.04 * day, 1.0 - 0.12 * day)
            keyIntensity *= (1.0 - 0.18 * day)
            hemiSky = simd_mix(hemiSky, SIMD3<Float>(0.76, 0.74, 0.94), SIMD3<Float>(repeating: 0.75 * day))
            hemiIntensity *= (1.0 + 0.32 * day)
            skyTop = simd_mix(SIMD3<Float>(0.84, 0.77, 0.64), skyTop, SIMD3<Float>(repeating: night))
            skyHorizon = simd_mix(SIMD3<Float>(0.93, 0.88, 0.78), skyHorizon, SIMD3<Float>(repeating: night))
        } else if options.style == .line {
            skyTop = simd_mix(SIMD3<Float>(0.96, 0.95, 0.93), SIMD3<Float>(0.05, 0.09, 0.16), SIMD3<Float>(repeating: night))
            skyHorizon = simd_mix(SIMD3<Float>(0.98, 0.97, 0.95), SIMD3<Float>(0.08, 0.13, 0.22), SIMD3<Float>(repeating: night))
        }

        let cityLights = smoothstep(4.0, -4.0, el)
        let exposure: Float = 1.0 + 0.22 * night

        return DaylightParams(
            keyDir: keyDir, keyColor: keyColor, keyIntensity: keyIntensity,
            hemiSky: hemiSky, hemiGround: hemiGround, hemiIntensity: hemiIntensity,
            skyTop: skyTop, skyHorizon: skyHorizon,
            night: night, cityLights: cityLights, exposure: exposure
        )
    }

    // MARK: - PreGlass Metal Pass

    public func encodePreGlass(
        pass: CompositorPassContext,
        camera: OrbitCamera3D,
        viewportPt: CGSize,
        options: Town3DOptionsModel,
        currentPopulation: Int,
        time: Float
    ) -> Int {
        guard let meta else { return 0 }
        let target = pass.activeTargetTexture
        ensureDepthTexture(width: target.width, height: target.height)
        guard let depthTex = depthTexture,
              let psos = pipelines(for: target.pixelFormat) else { return 0 }

        let dl = Self.computeDaylight(options: options)
        let vp = camera.viewProjectionMatrix(viewportPt: viewportPt)
        let styleInt: Int32 = options.style == .realistic ? 0 : (options.style == .painted ? 1 : 2)
        let cultInt: Int32 = {
            switch meta.culture {
            case "east": return 1
            case "wa": return 2
            case "islamic": return 3
            default: return 0
            }
        }()

        let coreCol: SIMD3<Float> = {
            if let cc = meta.coreColor, cc.count == 3 {
                return SIMD3<Float>(Float(cc[0]), Float(cc[1]), Float(cc[2]))
            }
            return SIMD3<Float>(0.32, 0.25, 0.19)
        }()
        let storeyH: Float = Float(meta.storey ?? (cultInt == 2 ? 2.6 : 3.0))
        let course: SIMD2<Float> = {
            if let cs = meta.coreCourse, cs.count == 2 {
                return SIMD2<Float>(Float(cs[0]), Float(cs[1]))
            }
            return SIMD2<Float>(0, 0)
        }()

        var uniforms = TownUniforms(
            viewProj: vp,
            invViewProj: vp.inverse,
            cameraPos: SIMD4<Float>(camera.eyePosition, 1.0),
            keyDir: SIMD4<Float>(dl.keyDir, dl.keyIntensity),
            keyColor: SIMD4<Float>(dl.keyColor, dl.night),
            hemiSky: SIMD4<Float>(dl.hemiSky, dl.hemiIntensity),
            hemiGround: SIMD4<Float>(dl.hemiGround, dl.cityLights),
            skyTop: SIMD4<Float>(dl.skyTop, dl.exposure),
            skyHorizon: SIMD4<Float>(dl.skyHorizon, options.haze ? 1.0 : 0.0),
            mapSizeMeters: SIMD2<Float>(Float(meta.width), Float(meta.height)),
            worldScale: worldScale,
            currentPop: Float(max(1, currentPopulation)),
            styleMode: styleInt,
            time: time,
            cultureIndex: cultInt,
            wear: Float(max(0.0, min(1.0, options.wear))),
            groundSubRect: groundSubRectNorm,
            wallCore: SIMD4<Float>(coreCol, storeyH),
            wallCourse: SIMD4<Float>(course.x, course.y, 0, 0)
        )

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(dl.skyHorizon.x), green: Double(dl.skyHorizon.y), blue: Double(dl.skyHorizon.z), alpha: 1.0
        )
        rpd.depthAttachment.texture = depthTex
        rpd.depthAttachment.loadAction = .clear
        rpd.depthAttachment.storeAction = .dontCare
        rpd.depthAttachment.clearDepth = 1.0

        let vpW = max(1, min(target.width, pass.viewportPx.x))
        let vpH = max(1, min(target.height, pass.viewportPx.y))
        guard let enc = pass.commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else { return 0 }
        enc.setViewport(MTLViewport(
            originX: 0, originY: 0,
            width: Double(vpW), height: Double(vpH),
            znear: 0.0, zfar: 1.0
        ))
        enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: vpW, height: vpH))

        var draws = 0

        // 1. Sky Backdrop (fullscreen triangle)
        enc.setRenderPipelineState(psos.sky)
        enc.setDepthStencilState(depthStateNone)
        enc.setCullMode(.none)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        draws += 1

        // 2. Carved Terrain Surface with Ground Map Albedo
        if let tVerts = terrainVertBuf, let tIdx = terrainIdxBuf, terrainIdxCount > 0 {
            enc.setRenderPipelineState(psos.ground)
            enc.setDepthStencilState(depthStateWrite)
            enc.setCullMode(.none)
            enc.setVertexBuffer(tVerts, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 0)
            enc.setFragmentTexture(groundAlbedoTex ?? fallbackGroundTex, index: 0)
            enc.drawIndexedPrimitives(
                type: .triangle,
                indexCount: terrainIdxCount,
                indexType: .uint32,
                indexBuffer: tIdx,
                indexBufferOffset: 0
            )
            draws += 1
        }

        // 3. Diorama Wooden/Stone Plinth Skirt (`stage` toggle)
        if options.stage, let rVerts = rimVertBuf, rimVertCount > 0 {
            enc.setRenderPipelineState(psos.rim)
            enc.setDepthStencilState(depthStateWrite)
            enc.setCullMode(.none)
            enc.setVertexBuffer(rVerts, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: rimVertCount)
            draws += 1
        }

        // 4. Procedural Buildings, Walls, Gates, Bridges, Piers & Props
        if let bVerts = buildingVertBuf, buildingVertCount > 0 {
            enc.setRenderPipelineState(psos.building)
            enc.setDepthStencilState(depthStateWrite)
            enc.setCullMode(.back)
            enc.setFrontFacing(.counterClockwise)
            enc.setVertexBuffer(bVerts, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: buildingVertCount)
            draws += 1
        }

        // 5. Instanced 14-Species Procedural Trees & Shrubs
        if let instBuf = treeInstanceBuf, !speciesBatches.isEmpty {
            enc.setRenderPipelineState(psos.tree)
            enc.setDepthStencilState(depthStateWrite)
            enc.setCullMode(.none)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 2)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 0)
            for batch in speciesBatches {
                guard batch.species < speciesMeshes.count, batch.count > 0 else { continue }
                let sm = speciesMeshes[batch.species]
                enc.setVertexBuffer(sm.vertBuf, offset: 0, index: 0)
                enc.setVertexBuffer(instBuf, offset: batch.offset * MemoryLayout<TreeInstanceGPU>.stride, index: 1)
                enc.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: sm.idxCount,
                    indexType: .uint16,
                    indexBuffer: sm.idxBuf,
                    indexBufferOffset: 0,
                    instanceCount: batch.count
                )
                draws += 1
            }
        }

        // 6. Animated Translucent Water Surface (rivers, harbor, moats, ponds)
        if let tVerts = terrainVertBuf, let wIdx = waterIdxBuf, waterIdxCount > 0 {
            enc.setRenderPipelineState(psos.water)
            enc.setDepthStencilState(depthStateWater)
            enc.setCullMode(.none)
            enc.setVertexBuffer(tVerts, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<TownUniforms>.stride, index: 0)
            enc.drawIndexedPrimitives(
                type: .triangle,
                indexCount: waterIdxCount,
                indexType: .uint32,
                indexBuffer: wIdx,
                indexBufferOffset: 0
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
        let ground: MTLRenderPipelineState
        let rim: MTLRenderPipelineState
        let water: MTLRenderPipelineState
        let building: MTLRenderPipelineState
        let tree: MTLRenderPipelineState
    }

    private func pipelines(for format: MTLPixelFormat) -> PipelineSet? {
        if let sky = skyPipelines[format],
           let g = groundPipelines[format],
           let r = rimPipelines[format],
           let w = waterPipelines[format],
           let b = buildingPipelines[format],
           let t = treePipelines[format] {
            return PipelineSet(sky: sky, ground: g, rim: r, water: w, building: b, tree: t)
        }
        func makePSO(_ vf: String, _ ff: String, alphaBlend: Bool = false) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vf)
            d.fragmentFunction = library.makeFunction(name: ff)
            d.colorAttachments[0].pixelFormat = format
            d.depthAttachmentPixelFormat = .depth32Float
            if alphaBlend {
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].rgbBlendOperation = .add
                d.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                d.colorAttachments[0].alphaBlendOperation = .add
                d.colorAttachments[0].sourceAlphaBlendFactor = .one
                d.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        do {
            let set = PipelineSet(
                sky: try makePSO("townSkyVert", "townSkyFrag"),
                ground: try makePSO("townGroundVert", "townGroundFrag"),
                rim: try makePSO("townRimVert", "townRimFrag"),
                water: try makePSO("townWaterVert", "townWaterFrag", alphaBlend: true),
                building: try makePSO("townBuildingVert", "townBuildingFrag"),
                tree: try makePSO("townTreeVert", "townTreeFrag")
            )
            skyPipelines[format] = set.sky
            groundPipelines[format] = set.ground
            rimPipelines[format] = set.rim
            waterPipelines[format] = set.water
            buildingPipelines[format] = set.building
            treePipelines[format] = set.tree
            return set
        } catch {
            return nil
        }
    }

    // MARK: - MSL Shaders

    private static let mslSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct TownUniforms {
        float4x4 viewProj;
        float4x4 invViewProj;
        float4 cameraPos;
        float4 keyDir;          // xyz = dir, w = intensity
        float4 keyColor;        // rgb, w = night
        float4 hemiSky;         // rgb, w = intensity
        float4 hemiGround;      // rgb, w = cityLights
        float4 skyTop;          // rgb, w = exposure
        float4 skyHorizon;      // rgb, w = hazeOn
        float2 mapSizeMeters;
        float worldScale;
        float currentPop;
        int styleMode;          // 0 = realistic, 1 = painted, 2 = line
        float time;
        int cultureIndex;
        float wear;
        float4 groundSubRect;
        float4 wallCore;
        float4 wallCourse;
    };

    struct BuildingVertGPU {
        float3 pos;
        char4 nrmSeed;
        uchar4 colFace;
        float3 uv;
        float3 life;
    };

    struct TerrainVertGPU {
        float3 pos;
        char4 nrm;
        char4 nrm2;
        float4 carve;
    };

    struct RimVertGPU {
        float3 pos;
        float3 nrm;
    };

    struct TreeMeshVertGPU {
        float3 pos;
        float3 nrm;
        float isBark;
        float tierShade;
    };

    struct TreeInstanceGPU {
        float4 posR;
        float2 life;
        uchar4 attr0;
        uchar4 attr1;
        uint2 _pad;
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

    // ---- Weathering helpers (ported from Cartographer v0.8.0 wear.ts / buildingShader.ts) ----

    static inline float edgeMask(float d, float w, float aa) {
        return 1.0 - smoothstep(w - aa, w + aa, d);
    }

    static inline float fadeP(float p, float aa) {
        return 1.0 - smoothstep(0.15, 0.4, aa / p);
    }

    /** Masonry: course height ch, block length bl, joint width mw; returns (tone, joint, bevel). */
    static inline float3 masonryWear(float2 p, float ch, float bl, float mw, float aa) {
        float row = floor(p.y / ch);
        float xo = p.x / bl + row * 0.5 + hash12(float2(row, 3.1)) * 0.2;
        float2 cell = float2(floor(xo), row);
        float2 f = float2(fract(xo) * bl, fract(p.y / ch) * ch);
        float e = min(min(f.x, bl - f.x), min(f.y, ch - f.y));
        float joint = edgeMask(e, mw * 0.5, aa);
        float tone = 0.86 + 0.28 * hash12(cell + 0.37);
        float bevel = smoothstep(0.0, mw * 1.2 + aa, e);
        return float3(tone, joint, bevel);
    }

    /** Sun-bleached grey timber. */
    static inline float3 greyWood(float3 col, float k) {
        return mix(col, float3(1.08, 1.03, 0.95) * (dot(col, float3(0.3, 0.5, 0.2)) * 0.9 + 0.035), k);
    }

    /** Roof tile damage: x = 1 missing tile, y = 1 freshly patched tile. cell = (column, row). */
    static inline float2 roofScar(float2 cell, float seed, float w) {
        float zone = vnoise(cell * float2(0.17, 0.24) + seed * 41.0);
        float h = hash12(cell + seed * 17.3);
        float lost = step(h, w * (0.008 + 0.5 * w * smoothstep(0.76, 0.95, zone)));
        float patched = smoothstep(0.7, 0.74, vnoise(floor(cell / float2(5.0, 4.0)) * 1.7 + seed * 59.0)) * step(0.12, h);
        return float2(lost, patched * smoothstep(0.1, 0.4, w) * (1.0 - lost));
    }

    /** Moss: favours north-facing and old roofs. q in plan meters, north = northness of normal. */
    static inline float roofMoss(float2 q, float seed, float north, float w) {
        float n = vnoise(q * 0.9 + seed * 31.0) * 0.6 + vnoise(q * 3.7) * 0.4;
        float k = smoothstep(0.8, 1.02, n + 0.36 * w + 0.14 * north) * min(1.0, w * 1.6);
        return k > 0.0 ? k * (0.6 + 0.4 * vnoise(q * 9.0)) : 0.0;
    }

    /** Patched tiles: fresh is the unweathered color, rnd a per-tile random. */
    static inline float3 roofPatch(float3 col, float3 fresh, float rnd, float k) {
        return mix(col, fresh * (0.92 + 0.2 * rnd), k * 0.75);
    }

    /** Down-slope water stains: streak is slope-stretched noise. */
    static inline float roofRun(float streak, float w) {
        return 1.0 - 0.3 * w * smoothstep(0.35, 0.8, streak);
    }

    /** Moss plus the dark sheathing revealed by missing tiles (applied last). */
    static inline float3 roofCover(float3 col, float moss, float lost) {
        col = mix(col, float3(0.085, 0.1, 0.035) + col * 0.25, moss * 0.75);
        return mix(col, float3(0.05, 0.037, 0.028), lost);
    }

    /** Plaster peeling: eager at the foot, under eaves and at corners, revealing the wall core; fine cracks elsewhere. */
    static inline float3 wearPlaster(
        float3 col, float2 p, float H, float L, float seed, float w,
        float3 coreCol, float2 course, float aa, float coarse, float mid, float fine
    ) {
        if (coarse <= 0.0) return col;
        float f = vnoise(p * 0.5 + seed * 23.0) * 0.5 + vnoise(p * 1.6 + seed * 11.0) * 0.32 + vnoise(p * 6.3) * 0.18;
        f += 0.14 * (1.0 - smoothstep(0.2, 1.6, p.y)) + 0.07 * smoothstep(H - 1.2, H, p.y);
        if (L > 0.0) f += 0.08 * (1.0 - smoothstep(0.0, 0.7, min(p.x, L - p.x)));
        float th = mix(1.0, 0.6, w);
        float e = 0.008 + aa * 0.6;
        float off = smoothstep(th - e, th + e, f) * coarse;
        if (off > 0.0) {
            float3 ms = masonryWear(p, max(course.x, 0.01), max(course.y, 0.01), 0.016, aa);
            float k = course.x > 0.0 ? fadeP(course.x, aa) : 0.0;
            float3 back = coreCol * mix(0.95, mix(ms.x, 1.5, ms.y), k) * (0.85 + 0.3 * vnoise(p * 7.0));
            // Broken plaster edge casts a shadow on the exposed core
            back *= 1.0 - 0.45 * (1.0 - smoothstep(th, th + 0.045, f)) * mid;
            col = mix(col, back, off);
        }
        if (fine * w <= 0.0 || off >= 1.0) return col;
        float n = vnoise(p * float2(1.1, 0.8) + seed * 7.0 + 0.4 * vnoise(p * 4.0));
        float crack = 1.0 - smoothstep(0.003 + aa * 0.3, 0.009 + aa * 0.9, abs(n - 0.5));
        crack *= smoothstep(0.5, 0.72, vnoise(p * 0.4 + seed * 3.0)) * fine * w * (1.0 - off);
        return col * (1.0 - 0.6 * crack);
    }

    /** Shared wall wear: rising damp/moss below 1.95 m, rain streaks below the wall top; wood (1) greys out. */
    static inline float3 wearWall(float3 col, float2 p, float H, float seed, float wood, float w, float coarse) {
        if (w <= 0.0) return col;
        if (wood > 0.0) col = greyWood(col, wood * w * (0.35 + 0.5 * vnoise(float2(p.x * 0.8, p.y * 0.35) + seed * 19.0)));
        if (p.y < 1.95) {
            float top = 0.3 + 1.3 * vnoise(float2(p.x * 0.8, seed * 9.0)) + 0.35 * vnoise(p * 3.1);
            float damp = (1.0 - smoothstep(top * 0.35, top, p.y)) * w;
            col *= mix(float3(1.0), float3(0.5, 0.52, 0.4), damp * 0.85);
        }
        float high = smoothstep(H - 1.0 - 3.5 * w, H, p.y) * coarse;
        if (high > 0.0) {
            float run = vnoise(float2(p.x * 3.3 + seed * 13.0, p.y * 0.2)) * 0.6 + vnoise(float2(p.x * 10.0, p.y * 0.35)) * 0.4;
            col *= 1.0 - 0.6 * smoothstep(0.48, 0.8, run) * high * w;
        }
        return col;
    }

    static inline float3 toScene(float3 meters, constant TownUniforms& u) {
        return float3(
            (meters.x - u.mapSizeMeters.x * 0.5) * u.worldScale,
            meters.y * u.worldScale,
            (meters.z - u.mapSizeMeters.y * 0.5) * u.worldScale
        );
    }

    static inline float3 acesTonemap(float3 x) {
        float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
        return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
    }

    static inline float3 applyStyleAndFinish(
        float3 linCol,
        float3 normalW,
        float3 worldScenePos,
        float emissiveAmt,
        float isFoliage,
        constant TownUniforms& u
    ) {
        float dist = length(u.cameraPos.xyz - worldScenePos);
        // Atmospheric perspective haze
        if (u.skyHorizon.w > 0.5 && u.styleMode != 2) {
            float fog = 1.0 - exp(-pow(max(0.0, dist - 55.0) * 0.0042, 1.55));
            linCol = mix(linCol, u.skyHorizon.rgb, clamp(fog * 0.65, 0.0, 0.72));
        }

        if (u.styleMode == 1) {
            // Painted: unmistakable hand-painted watercolor pigment + crisp sepia ink outlines + paper grain
            float3 fn = normalize(cross(dfdx(worldScenePos), dfdy(worldScenePos)) + float3(0.0, 1e-5, 0.0));
            float crease = smoothstep(0.18, 0.72, length(fwidth(fn)));
            float ndv = abs(dot(normalize(normalW), normalize(u.cameraPos.xyz - worldScenePos)));
            float rimInk = 1.0 - smoothstep(0.08, 0.34, ndv);
            float ink = clamp(max(crease * 0.95, rimInk * 0.68) * mix(1.0, 0.25, isFoliage), 0.0, 0.88);
            float wash = (vnoise(worldScenePos.xz * 0.22) - 0.5) * 0.24 + (vnoise(worldScenePos.xz * 0.85 + 7.0) - 0.5) * 0.14;
            linCol *= (1.0 + wash);
            // Boost watercolor pigment saturation
            float lumW = dot(linCol, float3(0.2126, 0.7152, 0.0722));
            linCol = mix(float3(lumW), linCol, 1.38);
            float3 srgb = pow(acesTonemap(linCol * u.skyTop.w * 1.24), float3(1.0 / 2.2));
            // Warm paper highlight bleed + crisp sepia ink lines
            float l = dot(srgb, float3(0.299, 0.587, 0.114));
            srgb = mix(srgb, float3(0.95, 0.89, 0.76), (0.07 + 0.16 * smoothstep(0.32, 0.90, l)) * (1.0 - u.keyColor.w));
            srgb = mix(srgb, float3(0.14, 0.10, 0.08), ink * (1.0 - u.keyColor.w * 0.55));
            // Subtle paper texture grain
            float grain = (vnoise(worldScenePos.xz * 3.8 + worldScenePos.y * 2.5) - 0.5) * 0.055;
            return clamp(srgb * (1.0 + grain), 0.0, 1.0);
        }

        if (u.styleMode == 2) {
            // Line Art: pen-and-ink cross hatching on crisp paper (or inverted blueprint at night!)
            float lum = dot(acesTonemap(linCol * u.skyTop.w), float3(0.299, 0.587, 0.114));
            float3 fn = normalize(cross(dfdx(worldScenePos), dfdy(worldScenePos)) + float3(0.0, 1e-5, 0.0));
            float edge = smoothstep(0.16, 0.65, length(fwidth(fn))) * 0.95 + (1.0 - smoothstep(0.06, 0.22, abs(dot(normalize(normalW), normalize(u.cameraPos.xyz - worldScenePos))))) * 0.52;
            edge *= mix(1.0, 0.40, isFoliage);
            float hatchA = 1.0 - smoothstep(0.28, 0.72, abs(fract((worldScenePos.x + worldScenePos.z) * 1.45 + worldScenePos.y * 1.6) - 0.5) * 2.0);
            float hatchB = 1.0 - smoothstep(0.28, 0.72, abs(fract((worldScenePos.x - worldScenePos.z) * 1.45 - worldScenePos.y * 1.6) - 0.5) * 2.0);
            float shadeInk = (1.0 - smoothstep(0.22, 0.56, lum)) * hatchA * 0.46 + (1.0 - smoothstep(0.08, 0.28, lum)) * hatchB * 0.38;
            float ink = clamp(edge * 0.92 + shadeInk, 0.0, 0.94);
            float night = u.keyColor.w;
            float3 paperDay = float3(0.97, 0.96, 0.93);
            float3 inkDay = float3(0.13, 0.12, 0.11);
            float3 paperNight = float3(0.06, 0.10, 0.18);
            float3 inkNight = float3(0.76, 0.84, 0.96);
            float3 outC = mix(mix(paperDay, inkDay, ink), mix(paperNight, inkNight, ink), night);
            outC += float3(1.0, 0.74, 0.32) * emissiveAmt * 0.95;
            return clamp(outC, 0.0, 1.0);
        }

        // Realistic ACES filmic tone mapping
        return pow(acesTonemap(linCol * u.skyTop.w), float3(1.0 / 2.2));
    }

    // ---- 1. Sky Backdrop ----
    struct SkyOut {
        float4 pos [[position]];
        float2 uv;
    };

    vertex SkyOut townSkyVert(uint vid [[vertex_id]]) {
        float2 pts[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
        SkyOut o;
        o.pos = float4(pts[vid], 0.9999, 1.0);
        o.uv = pts[vid] * 0.5 + 0.5;
        return o;
    }

    fragment float4 townSkyFrag(SkyOut in [[stage_in]], constant TownUniforms& u [[buffer(0)]]) {
        float t = clamp(in.uv.y, 0.0, 1.0);
        float3 col = mix(u.skyHorizon.rgb, u.skyTop.rgb, pow(t, 0.72));
        if (u.styleMode == 2) {
            return float4(col, 1.0);
        }
        return float4(pow(acesTonemap(col * u.skyTop.w), float3(1.0 / 2.2)), 1.0);
    }

    // ---- 2. Ground Surface ----
    struct GroundOut {
        float4 pos [[position]];
        float3 worldScene;
        float3 normalW;
        float2 mapUV;
        float carveAmt;
    };

    vertex GroundOut townGroundVert(
        uint vid [[vertex_id]],
        device const TerrainVertGPU* verts [[buffer(0)]],
        constant TownUniforms& u [[buffer(1)]]
    ) {
        TerrainVertGPU v = verts[vid];
        float alive = (u.currentPop >= v.carve.y && u.currentPop <= v.carve.z) ? 1.0 : 0.0;
        float3 m = v.pos;
        m.y += v.carve.x * alive;
        float3 n1 = normalize(float3(v.nrm.xyz) / 127.0 + float3(0.0, 1e-5, 0.0));
        float3 n2 = normalize(float3(v.nrm2.xyz) / 127.0 + float3(0.0, 1e-5, 0.0));
        float3 n = normalize(mix(n1, n2, alive));
        float3 sc = toScene(m, u);

        GroundOut o;
        o.pos = u.viewProj * float4(sc, 1.0);
        o.worldScene = sc;
        o.normalW = n;
        o.mapUV = float2(m.x / max(1.0, u.mapSizeMeters.x), m.z / max(1.0, u.mapSizeMeters.y));
        o.carveAmt = -v.carve.x * alive;
        return o;
    }

    fragment float4 townGroundFrag(
        GroundOut in [[stage_in]],
        constant TownUniforms& u [[buffer(0)]],
        texture2d<float> groundTex [[texture(0)]]
    ) {
        constexpr sampler s(mag_filter::linear, min_filter::linear, mip_filter::linear, address::clamp_to_edge);
        float2 uv = u.groundSubRect.xy + clamp(in.mapUV, float2(0.0), float2(1.0)) * u.groundSubRect.zw;
        float3 texCol = pow(groundTex.sample(s, uv).rgb, float3(2.2));
        // Subtle procedural micro-grain so close-ups look crisp
        float micro = 0.94 + 0.12 * vnoise(in.worldScene.xz * 2.8);
        texCol *= micro;
        // Darken wet carved moat/river banks slightly
        texCol *= mix(1.0, 0.68, clamp(in.carveAmt * 0.45, 0.0, 1.0));

        float3 N = normalize(in.normalW);
        float ndl = max(0.0, dot(N, u.keyDir.xyz));
        float3 direct = u.keyColor.rgb * (ndl * u.keyDir.w);
        float3 ambient = mix(u.hemiGround.rgb, u.hemiSky.rgb, N.y * 0.5 + 0.5) * u.hemiSky.w;
        float3 lit = texCol * (direct + ambient);
        return float4(applyStyleAndFinish(lit, N, in.worldScene, 0.0, 0.0, u), 1.0);
    }

    // ---- 3. Diorama Plinth Skirt ----
    struct RimOut {
        float4 pos [[position]];
        float3 worldScene;
        float3 normalW;
    };

    vertex RimOut townRimVert(
        uint vid [[vertex_id]],
        device const RimVertGPU* verts [[buffer(0)]],
        constant TownUniforms& u [[buffer(1)]]
    ) {
        RimVertGPU v = verts[vid];
        float3 sc = toScene(v.pos, u);
        RimOut o;
        o.pos = u.viewProj * float4(sc, 1.0);
        o.worldScene = sc;
        o.normalW = v.nrm;
        return o;
    }

    fragment float4 townRimFrag(RimOut in [[stage_in]], constant TownUniforms& u [[buffer(0)]]) {
        float3 N = normalize(in.normalW);
        float ndl = max(0.0, dot(N, u.keyDir.xyz));
        if (u.styleMode == 2) {
            // Plinth stays clean solid architectural slab in Line Art (never cross-hatched!)
            float shade = 0.74 + 0.16 * ndl;
            float3 daySlab = float3(0.84, 0.82, 0.78) * shade;
            float3 nightSlab = float3(0.10, 0.14, 0.22) * shade;
            return float4(mix(daySlab, nightSlab, u.keyColor.w), 1.0);
        }
        float3 wood = (u.styleMode == 1) ? float3(0.24, 0.19, 0.14) : float3(0.08, 0.065, 0.055);
        float3 lit = wood * (u.keyColor.rgb * ndl * u.keyDir.w * 0.6 + u.hemiSky.rgb * u.hemiSky.w * 0.75);
        return float4(pow(acesTonemap(lit * u.skyTop.w), float3(1.0 / 2.2)), 1.0);
    }

    // ---- 4. Procedural Architectural Buildings ----
    struct BldgOut {
        float4 pos [[position]];
        float3 worldScene;
        float3 localMeters;
        float3 normalW;
        float3 albedo;
        float3 uv;
        float seed [[flat]];
        float wear [[flat]];
        uint faceByte;
    };

    vertex BldgOut townBuildingVert(
        uint vid [[vertex_id]],
        device const BuildingVertGPU* verts [[buffer(0)]],
        constant TownUniforms& u [[buffer(1)]]
    ) {
        BuildingVertGPU v = verts[vid];
        bool alive = (u.currentPop >= v.life.x && u.currentPop <= v.life.y);
        float3 m = v.pos;
        if (!alive) {
            // Collapse unborn/demolished geometry cleanly below view
            m.y = v.life.z - 200.0;
        }
        float3 sc = toScene(m, u);
        BldgOut o;
        o.pos = alive ? (u.viewProj * float4(sc, 1.0)) : float4(2.0, 2.0, 2.0, 1.0);
        o.worldScene = sc;
        o.localMeters = m - float3(0.0, v.life.z, 0.0);
        o.normalW = normalize(float3(v.nrmSeed.xyz) / 127.0 + float3(0.0, 1e-5, 0.0));
        o.albedo = pow(float3(v.colFace.rgb) / 255.0, float3(2.2));
        o.uv = v.uv;
        // Upstream v0.8.0 encodes ruined (derelict) meshes via negative nrmSeed.w
        int rawSeed = int(v.nrmSeed.w);
        bool ruined = (rawSeed < 0);
        float seed = float(abs(rawSeed)) / 127.0;
        float wear;
        if (ruined) {
            wear = min(u.wear * 1.6, 1.0);
        } else {
            float age = 1.0 - clamp(v.life.x / max(u.currentPop, 1.0), 0.0, 1.0);
            float upkeep = fract(seed * 37.3 + 0.17);
            wear = clamp(u.wear * (0.25 + 1.25 * age) * mix(0.3, 1.4, upkeep), 0.0, 1.0);
        }
        o.seed = seed;
        o.wear = wear;
        o.faceByte = uint(v.colFace.w);
        return o;
    }

    fragment float4 townBuildingFrag(BldgOut in [[stage_in]], constant TownUniforms& u [[buffer(0)]]) {
        uint mat = in.faceByte & 63u;
        bool hasWin = (in.faceByte & 128u) != 0u;
        bool hasDoor = (in.faceByte & 64u) != 0u;

        float3 N = normalize(in.normalW);
        float3 col = in.albedo;
        float rough = 0.78;
        float emissive = 0.0;
        float3 emissiveCol = float3(1.0, 0.76, 0.42);

        float n1 = vnoise(in.localMeters.xz * 0.35 + in.localMeters.y * 0.25 + in.seed * 17.0);
        float y = max(0.0, in.localMeters.y);

        // Pixel footprint in meters; each detail LOD fades out before it can alias
        float aa = max(length(fwidth(in.localMeters)), 1e-4);
        float coarse = 1.0 - smoothstep(0.6, 1.6, aa);
        float mid = 1.0 - smoothstep(0.18, 0.55, aa);
        float fine = 1.0 - smoothstep(0.05, 0.16, aa);
        float w = in.wear;
        bool vertical = abs(N.y) < 0.65;
        bool pitched = (mat == 1u || mat == 2u || mat == 9u || mat == 14u || mat == 25u);

        // Roof slope coordinates: along-slope (x) and down-slope (y) in meters, plus their footprint.
        // Slopes authored with ROOF_UV take them from the vertex; rotational roofs (cones, half-cones)
        // use the vertex azimuth x radius; small free-form slopes derive them from the normal.
        float2 rDh = N.xz;
        float rSl = length(rDh);
        float2 rD = rSl > 1e-3 ? rDh / rSl : float2(0.0, 1.0);
        bool rUv = in.uv.z < -4.5;
        bool rRot = !rUv && in.uv.y < -0.5;
        float rAlong = (rUv || rRot) ? in.uv.x : dot(in.localMeters.xz, float2(-rD.y, rD.x));
        float rDown = rUv ? in.uv.y : (rRot ? -in.localMeters.y / max(rSl, 0.3) : dot(in.localMeters.xz, rD) / max(abs(N.y), 0.3));
        float rAA = max(fwidth(rAlong), fwidth(rDown)) * 0.7;

        // Procedural surface materials (MAT_* from materials.ts)
        if (pitched) {
            // Pitched roofs: clay tile, East Asian barrel tile, slate, thatch, shingle
            float along = rAlong;
            float down = rDown;
            float aaR = max(aa, rAA);
            float age = vnoise(in.localMeters.xz * 0.45 + in.seed * 5.0);
            float streak = vnoise(float2(along * 1.7 + in.seed * 3.0, down * 0.22));
            float2 cell = float2(0.0);
            float3 fresh = col;
            if (mat == 1u) {
                // Clay barrel tiles: TILE_tile (0.24, 0.34)
                cell = float2(0.24, 0.34);
                float rh = cell.y, tw = cell.x;
                float kf = fadeP(tw, aaR);
                float fr = fract(down / rh);
                float row = floor(down / rh);
                float uu = along / tw + hash12(float2(row, 1.7)) * 0.15;
                float prof = sin(fract(uu) * 3.14159);
                float sh = smoothstep(0.0, 0.16, fr);
                float tone = 0.78 + 0.4 * hash12(float2(floor(uu), row) + in.seed);
                col *= mix(0.9, tone * (0.72 + 0.28 * sh) * (0.86 + 0.18 * prof), kf);
            } else if (mat == 2u) {
                // East Asian interlocking barrel tile: TILE_tileEast (0.30, 0.36)
                cell = float2(0.30, 0.36);
                float tw = cell.x, rh = cell.y;
                float kf = 1.0 - smoothstep(0.1, 0.25, aaR / tw);
                float c = fract(along / tw) - 0.5;
                float ew = max(0.02, aaR / tw);
                float cover = 1.0 - smoothstep(0.18 - ew, 0.18 + ew, abs(c));
                float prof = mix(-0.4 * cos(c * 3.14159), cos(clamp(c / 0.2, -1.0, 1.0) * 1.5708), cover);
                float joint = edgeMask(abs(fract(down / rh) - 0.5) * rh, 0.012, aaR) * cover * fine;
                float tone = 0.9 + 0.2 * hash12(float2(floor(along / tw), floor(down / rh)) + in.seed);
                col *= mix(0.93, mix(0.76, 1.08, cover) * (1.0 - 0.35 * joint) * tone, kf);
                float sat = max(col.r, max(col.g, col.b)) - min(col.r, min(col.g, col.b));
                rough = mix(0.8, 0.42, smoothstep(0.06, 0.2, sat));
            } else if (mat == 9u) {
                // Slate: TILE_slate (0.30, 0.20)
                cell = float2(0.30, 0.20);
                float rh = cell.y, tw = cell.x;
                float kf = fadeP(rh, aaR);
                float row = floor(down / rh);
                float fr = fract(down / rh);
                float uu = along / tw + row * 0.5;
                float e = min(fract(uu), 1.0 - fract(uu)) * tw;
                float j = edgeMask(e, 0.008, aaR) * fine;
                float sh = smoothstep(0.0, 0.12, fr);
                float tone = 0.82 + 0.34 * hash12(float2(floor(uu), row) + in.seed);
                col *= mix(0.93, tone * (0.75 + 0.25 * sh) * (1.0 - 0.4 * j), kf);
                rough = 0.62;
            } else if (mat == 14u) {
                // Thatch: down-slope straw and layered eaves ends; old thatch darkens and sinks into grooves
                float kf = fadeP(0.08, aaR);
                float st = vnoise(float2(along * 26.0, down * 2.2 + in.seed * 9.0));
                float lay = fract(down / 0.9);
                float k2 = fadeP(0.9, aaR);
                col *= mix(0.92, 0.78 + 0.34 * st, kf) * mix(1.0, 0.88 + 0.16 * smoothstep(0.0, 0.25, lay), k2);
                float sunk = smoothstep(0.42, 0.75, vnoise(float2(along * 0.9 + in.seed * 11.0, down * 0.3))) * w;
                col *= 1.0 - 0.5 * sunk;
                rough = 0.95;
            } else {
                // Shingles / cypress bark: TILE_shingle (0.12, 0.16)
                cell = float2(0.12, 0.16);
                float rh = cell.y, tw = cell.x;
                float kf = fadeP(tw, aaR);
                float row = floor(down / rh);
                float fr = fract(down / rh);
                float uu = along / tw + hash12(float2(row, 4.3));
                float tone = 0.8 + 0.36 * hash12(float2(floor(uu), row) + in.seed);
                float j = edgeMask(min(fract(uu), 1.0 - fract(uu)) * tw, 0.006, aaR) * fine;
                col *= mix(0.92, tone * (0.78 + 0.22 * smoothstep(0.0, 0.2, fr)) * (1.0 - 0.3 * j), kf);
                rough = 0.9;
            }
            // Weathering: missing tiles reveal dark sheathing, patched tiles are fresher, plus water runs and moss
            float2 scar = float2(0.0);
            float wear = w * coarse;
            float kw = (cell.x > 0.0 && !rRot) ? fadeP(cell.y, aaR) * coarse : 0.0;
            if (kw * w > 0.0) {
                float2 id = floor(float2(along, down) / cell);
                scar = roofScar(id, in.seed, w) * kw;
                col = roofPatch(col, fresh, hash12(id + 3.7), scar.y);
            }
            col *= roofRun(streak, wear);
            col *= mix(1.0, 0.8 + 0.3 * age, coarse) * mix(1.0, 0.9 + 0.2 * streak, mid);
            float moss = wear > 0.0 ? roofMoss(in.localMeters.xz, in.seed, max(-N.z, 0.0), w) * coarse : 0.0;
            col = roofCover(col, moss, scar.x);
            if (scar.x > 0.0) rough = 1.0;
        } else if (mat == 4u || mat == 5u || mat == 16u) {
            // Stone / brick masonry courses
            float ch = (mat == 5u) ? 0.22 : 0.48;
            float fy = fract(y / ch);
            float fx = fract(in.uv.x / (ch * 1.9) + floor(y / ch) * 0.5);
            float mortar = smoothstep(0.05, 0.12, fy) * smoothstep(0.04, 0.10, fx);
            col *= mix(0.76, 1.04, mortar) * (0.92 + 0.14 * n1);
        } else if (mat == 6u || mat == 7u || mat == 32u) {
            // Half-timber / Wa shinkabe / chuandou wooden framing
            float bay = fract(in.uv.x / 2.2);
            float fl = fract(y / 2.9);
            bool beam = (bay < 0.08 || bay > 0.92 || fl < 0.08);
            if (beam) col = mix(col, float3(0.09, 0.06, 0.04), 0.78);
            else col *= (0.93 + 0.12 * n1);
        } else if (mat == 8u) {
            // Flat roof: plaster mottling, puddle stains and fresh mud/plaster patches
            float cr = vnoise(in.localMeters.xz * 2.3 + in.seed * 7.0);
            col *= 0.86 + 0.24 * vnoise(in.localMeters.xz * 0.6 + in.seed * 3.0);
            col *= mix(1.0, 0.9 + 0.2 * cr, mid);
            col *= 1.0 - 0.35 * w * smoothstep(0.5, 0.75, vnoise(in.localMeters.xz * 0.45 + in.seed * 13.0)) * coarse;
            float mend = smoothstep(0.66, 0.69, vnoise(in.localMeters.xz * 0.7 + in.seed * 29.0)) * smoothstep(0.2, 0.5, w) * coarse;
            col = mix(col, in.albedo * 1.1, mend * 0.7);
            rough = 0.95;
        } else if (mat == 13u || mat == 28u) {
            // Copper / lead metal or gilded finial
            rough = 0.30;
            col *= (0.92 + 0.20 * n1);
        } else if (mat == 21u) {
            // Magic glow
            emissive = 1.6;
            emissiveCol = col * 2.0 + float3(0.25, 0.45, 0.95);
        } else if (mat == 22u) {
            // Lamps & lanterns
            emissive = 0.25 + 1.8 * u.hemiGround.w;
            emissiveCol = float3(1.0, 0.72, 0.30);
        } else {
            col *= (0.91 + 0.16 * n1);
        }

        // ---- Wall weathering (vertical surfaces only) ----
        if (vertical && !pitched && mat != 0u && mat != 8u && mat != 13u && mat != 21u && mat != 22u && mat != 24u && mat != 28u) {
            // Wall coordinates: x along the wall (m), y above the foot (m)
            float2 tg = float2(N.z, -N.x) / max(length(N.xz), 1e-4);
            float Lraw = in.uv.y;
            float L = Lraw - max(floor(Lraw / 1024.0 + 0.002), 0.0) * 1024.0;
            bool hasL = Lraw > 0.1;
            float xw = (hasL || Lraw < -0.5) ? in.uv.x : dot(in.localMeters.xz, tg);
            float H = max(in.uv.z - 0.6, 0.1);
            float2 p = float2(xw, y);
            float3 coreCol = u.wallCore.rgb;
            float2 course = u.wallCourse.xy;

            if (mat == 3u || mat == 6u || mat == 7u || mat == 32u) {
                // Plaster / half-timber / Wa / chuandou: peeling reveals the wall core plus fine cracks
                col = wearPlaster(col, p, H, hasL ? L : 0.0, in.seed, w, coreCol, course, aa, coarse, mid, fine);
            } else if (mat == 4u) {
                // Stone: some blocks eaten a layer deep and darkened, others replaced with paler new stone
                float3 ms = masonryWear(p, 0.42, 0.82, 0.035, aa);
                float kf = fadeP(0.42, aa);
                float pick1 = (ms.x - 0.86) / 0.28;
                float eaten = step(pick1, 0.12 * w) * (1.0 - ms.y) * kf;
                col *= 1.0 - 0.24 * eaten + 0.16 * step(1.0 - 0.07 * w, pick1) * (1.0 - ms.y) * kf;
            } else if (mat == 5u) {
                // Brick: salt efflorescence in pale patches
                col = mix(col, float3(0.42, 0.39, 0.35), 0.5 * w * smoothstep(0.55, 0.85, vnoise(p * 0.8 + in.seed * 15.0)));
            }

            // Shared: rising damp/moss at the foot, rain streaks under the wall top, greyed wood
            float wood = (mat == 10u || mat == 30u) ? 1.0 : 0.0;
            float kept = (mat == 26u || mat == 15u || mat == 12u) ? 0.35 : 1.0;
            col = wearWall(col, p, H, in.seed, wood, w * kept, coarse);
        }

        // Procedural facade windows & ground-floor doors
        if (hasWin && abs(N.y) < 0.45 && in.uv.y > 0.5) {
            float wallLen = fmod(in.uv.y, 1024.0);
            float wallTop = in.uv.z;
            float storeyH = max(u.wallCore.w, 1.8);
            float bayW = max(2.0, wallLen / max(1.0, round(wallLen / 2.6)));
            float bx = fract(in.uv.x / bayW);
            float by = fract(y / storeyH);
            float flIdx = floor(y / storeyH);
            bool belowTop = (y < wallTop - 0.35);

            // Ground-floor central door
            if (hasDoor && flIdx < 0.5 && abs(in.uv.x - wallLen * 0.5) < 0.65 && y < 2.15) {
                if (u.hemiGround.w > 0.15) {
                    emissive = max(emissive, u.hemiGround.w * 1.4);
                    col = float3(0.28, 0.18, 0.08);
                } else {
                    col = float3(0.06, 0.04, 0.03);
                }
            } else if (belowTop && bx > 0.25 && bx < 0.75 && by > 0.22 && by < 0.78) {
                float wHash = hash12(float2(floor(in.uv.x / bayW) + in.seed * 31.0, flIdx * 7.3 + wallLen));
                bool litWin = (u.hemiGround.w > 0.05) && (wHash > 0.30);
                if (litWin) {
                    emissive = max(emissive, u.hemiGround.w * (2.6 + 1.6 * wHash));
                    emissiveCol = float3(1.0, 0.68, 0.24);
                    col = float3(0.36, 0.24, 0.10);
                } else {
                    // Cool recessed dark glass
                    col = float3(0.03, 0.045, 0.065);
                    rough = 0.25;
                }
            }
        }
        // Subtle warm street-lantern glow on lower walls at dusk/night
        if (u.hemiGround.w > 0.15 && abs(N.y) < 0.45 && y < 3.6) {
            float lantern = (1.0 - y / 3.6) * smoothstep(0.55, 0.92, vnoise(in.localMeters.xz * 0.12 + in.seed * 5.0));
            emissive += lantern * u.hemiGround.w * 0.45;
        }

        // Soft ground-level ambient occlusion
        float ao = smoothstep(0.0, 2.2, y) * 0.24 + 0.76;

        float ndl = max(0.0, dot(N, u.keyDir.xyz));
        float3 V = normalize(u.cameraPos.xyz - in.worldScene);
        float3 H = normalize(u.keyDir.xyz + V);
        float spec = pow(max(0.0, dot(N, H)), mix(48.0, 8.0, rough)) * (1.0 - rough) * 0.35;

        float3 direct = u.keyColor.rgb * (ndl * u.keyDir.w);
        float3 ambient = mix(u.hemiGround.rgb, u.hemiSky.rgb, N.y * 0.5 + 0.5) * u.hemiSky.w * ao;
        float3 lit = col * (direct + ambient) + u.keyColor.rgb * spec * u.keyDir.w + emissiveCol * emissive;

        return float4(applyStyleAndFinish(lit, N, in.worldScene, emissive, 0.0, u), 1.0);
    }

    // ---- 5. Instanced Trees & Shrubs ----
    struct TreeOut {
        float4 pos [[position]];
        float3 worldScene;
        float3 normalW;
        float3 albedo;
        float isBark;
    };

    vertex TreeOut townTreeVert(
        uint vid [[vertex_id]],
        uint iid [[instance_id]],
        device const TreeMeshVertGPU* mesh [[buffer(0)]],
        device const TreeInstanceGPU* insts [[buffer(1)]],
        constant TownUniforms& u [[buffer(2)]]
    ) {
        TreeMeshVertGPU mv = mesh[vid];
        TreeInstanceGPU inst = insts[iid];
        bool alive = (u.currentPop >= inst.life.x && u.currentPop <= inst.life.y);

        float r = max(0.25, inst.posR.w);
        float hs = 0.75 + 0.50 * (float(inst.attr0.y) / 255.0);
        float yaw = (float(inst.attr0.w) / 255.0) * 6.2831853;
        float cY = cos(yaw), sY = sin(yaw);

        float3 lp = float3(mv.pos.x * r, mv.pos.y * r * hs, mv.pos.z * r);
        // Gentle wind sway on canopy top
        float sway = (1.0 - mv.isBark) * max(0.0, mv.pos.y) * 0.04 * sin(u.time * 1.4 + inst.posR.x * 0.15 + inst.posR.z * 0.12);
        lp.x += sway;

        float3 rp = float3(lp.x * cY - lp.z * sY, lp.y, lp.x * sY + lp.z * cY);
        float3 rn = float3(mv.nrm.x * cY - mv.nrm.z * sY, mv.nrm.y, mv.nrm.x * sY + mv.nrm.z * cY);

        float3 meters = float3(inst.posR.x, inst.posR.y, inst.posR.z) + rp;
        float3 sc = toScene(meters, u);

        float3 leafCol = pow(float3(inst.attr1.rgb) / 255.0, float3(2.2)) * mv.tierShade;
        float3 barkCol = float3(0.14, 0.10, 0.07) * mv.tierShade;

        TreeOut o;
        o.pos = alive ? (u.viewProj * float4(sc, 1.0)) : float4(2.0, 2.0, 2.0, 1.0);
        o.worldScene = sc;
        o.normalW = normalize(rn);
        o.albedo = mix(leafCol, barkCol, mv.isBark);
        o.isBark = mv.isBark;
        return o;
    }

    fragment float4 townTreeFrag(TreeOut in [[stage_in]], constant TownUniforms& u [[buffer(0)]]) {
        float3 N = normalize(in.normalW);
        // Soft wrap diffuse for lush foliage translucency
        float ndl = max(0.0, (dot(N, u.keyDir.xyz) + 0.25) / 1.25);
        float3 direct = u.keyColor.rgb * (ndl * u.keyDir.w);
        float3 ambient = mix(u.hemiGround.rgb, u.hemiSky.rgb, N.y * 0.5 + 0.5) * u.hemiSky.w * 1.15;
        float3 lit = in.albedo * (direct + ambient);
        return float4(applyStyleAndFinish(lit, N, in.worldScene, 0.0, 1.0 - in.isBark, u), 1.0);
    }

    // ---- 6. Animated Water Surface ----
    struct WaterOut {
        float4 pos [[position]];
        float3 worldScene;
        float depthMeters;
    };

    vertex WaterOut townWaterVert(
        uint vid [[vertex_id]],
        device const TerrainVertGPU* verts [[buffer(0)]],
        constant TownUniforms& u [[buffer(1)]]
    ) {
        TerrainVertGPU v = verts[vid];
        float alive = (u.currentPop >= v.carve.y && u.currentPop <= v.carve.z) ? 1.0 : 0.0;
        float groundY = v.pos.y + v.carve.x * alive;
        float waterY = v.carve.w;
        float3 m = float3(v.pos.x, waterY, v.pos.z);
        float3 sc = toScene(m, u);

        WaterOut o;
        o.pos = u.viewProj * float4(sc, 1.0);
        o.worldScene = sc;
        o.depthMeters = waterY - groundY;
        return o;
    }

    fragment float4 townWaterFrag(WaterOut in [[stage_in]], constant TownUniforms& u [[buffer(0)]]) {
        if (in.depthMeters <= -0.02) discard_fragment();

        // Subtle animated dual-wave normal perturbation
        float2 p = in.worldScene.xz * 2.6;
        float w1 = vnoise(p + float2(u.time * 0.35, -u.time * 0.22));
        float w2 = vnoise(p * 1.9 - float2(u.time * 0.28, u.time * 0.31));
        float3 N = normalize(float3((w1 - 0.5) * 0.14, 1.0, (w2 - 0.5) * 0.14));

        float3 V = normalize(u.cameraPos.xyz - in.worldScene);
        float fresnel = pow(1.0 - max(0.0, dot(N, V)), 3.2);
        float3 H = normalize(u.keyDir.xyz + V);
        float spec = pow(max(0.0, dot(N, H)), 96.0) * 1.2 * u.keyDir.w;

        float d = clamp(in.depthMeters * 0.45, 0.0, 1.0);
        float3 shallow = float3(0.11, 0.24, 0.25);
        float3 deep = float3(0.04, 0.10, 0.18);
        float3 waterBody = mix(shallow, deep, d) * (u.hemiSky.w * 0.75 + u.keyDir.w * 0.28);
        float3 skyRefl = mix(u.skyHorizon.rgb, u.skyTop.rgb, 0.45);
        float3 lit = mix(waterBody, skyRefl, clamp(0.18 + 0.65 * fresnel, 0.0, 0.88)) + u.keyColor.rgb * spec;

        // Soft foam line right at shoreline
        float foam = (1.0 - smoothstep(0.0, 0.22, in.depthMeters)) * 0.35;
        lit += float3(0.85, 0.90, 0.92) * foam * (1.0 - u.keyColor.w * 0.7);

        float alpha = clamp(smoothstep(-0.02, 0.16, in.depthMeters) * 0.90, 0.0, 0.92);
        return float4(applyStyleAndFinish(lit, N, in.worldScene, 0.0, 0.0, u), alpha);
    }
    """
}

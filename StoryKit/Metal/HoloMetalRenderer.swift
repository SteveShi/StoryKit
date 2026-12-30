import CoreGraphics
import Foundation
import Metal
import ZeroKitCore
import simd

/// Native Metal 3D Hologram Sandbox renderer (`holo` mode) injected into `ZeroKitCanvasView.renderHooks.preGlass`.
/// Reproduces Cartographer's holographic terrain projection table: displaced relief, pixel-block satellite shading,
/// iso-contours, sea dot-matrix, coastal glow, glowing cliff walls, notched projection grid, and landmass selection.
@MainActor
public final class HoloMetalRenderer {
    public let device: MTLDevice
    private let library: MTLLibrary
    private let depthStateWrite: MTLDepthStencilState
    private let depthStateReadOnly: MTLDepthStencilState

    private var floorPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var terrainPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var linePipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    private var depthTexture: MTLTexture?
    private var depthSize: SIMD2<Int> = .zero

    // Uploaded world hologram data
    public private(set) var meta: HoloBuildMeta?
    private var gridW: Int = 0
    private var gridH: Int = 0
    private var sceneSizeX: Float = 100.0
    private var sceneSizeZ: Float = 62.5
    private var maxPeakKm: Float = 4.0

    private var groundBuf: MTLBuffer?
    private var landBlurBuf: MTLBuffer?
    private var nearBuf: MTLBuffer?
    private var nearCPU: [Int32] = []

    // Terrain mesh grid + floor quad + wireframe box
    private var terrainVertBuf: MTLBuffer?
    private var terrainIdxBuf: MTLBuffer?
    private var terrainIdxCount: Int = 0

    private var floorVertBuf: MTLBuffer?
    private var frameVertBuf: MTLBuffer?
    private var frameVertCount: Int = 0

    // Interactive state
    public var selectedMassID: Int = -1
    public var hoveredMassID: Int = -1

    private struct HoloPaletteColors {
        var bg: SIMD3<Float>
        var grid: SIMD3<Float>
        var sea: SIMD3<Float>
        var land: SIMD3<Float>
        var accent: SIMD3<Float>
        var fill: SIMD2<Float>
        var glow: Float
    }

    private struct HoloUniforms {
        var viewProj: simd_float4x4
        var gridSize: SIMD2<UInt32>
        var sceneSize: SIMD2<Float>
        var relief: Float
        var lift: Float
        var selectedID: Int32
        var hoveredID: Int32
        var time: Float
        var glow: Float
        var fillLand: Float
        var fillAccent: Float
        var bgColor: SIMD4<Float>
        var gridColor: SIMD4<Float>
        var seaColor: SIMD4<Float>
        var landColor: SIMD4<Float>
        var accentColor: SIMD4<Float>
    }

    private struct FloorVert {
        var pos: SIMD3<Float>
        var uv: SIMD2<Float>
    }

    private struct LineVert {
        var pos: SIMD3<Float>
        var alpha: Float
    }

    public init(device: MTLDevice) throws {
        self.device = device
        self.library = try device.makeLibrary(source: Self.mslSource, options: nil)

        let dsWrite = MTLDepthStencilDescriptor()
        dsWrite.depthCompareFunction = .lessEqual
        dsWrite.isDepthWriteEnabled = true
        guard let dsw = device.makeDepthStencilState(descriptor: dsWrite) else {
            throw ComputeError.allocationFailed("Failed to create Holo depth state")
        }
        self.depthStateWrite = dsw

        let dsRead = MTLDepthStencilDescriptor()
        dsRead.depthCompareFunction = .lessEqual
        dsRead.isDepthWriteEnabled = false
        guard let dsr = device.makeDepthStencilState(descriptor: dsRead) else {
            throw ComputeError.allocationFailed("Failed to create Holo read-only depth state")
        }
        self.depthStateReadOnly = dsr
    }

    public var hasData: Bool { meta != nil && terrainIdxCount > 0 }

    /// Releases GPU buffers & depth attachment immediately when returning to 2D modes.
    public func releaseTransientGPUResources() {
        depthTexture?.setPurgeableState(.empty)
        depthTexture = nil
        depthSize = .zero
        groundBuf = nil
        landBlurBuf = nil
        nearBuf = nil
        nearCPU = []
        terrainVertBuf = nil
        terrainIdxBuf = nil
        terrainIdxCount = 0
        floorVertBuf = nil
        frameVertBuf = nil
        frameVertCount = 0
        meta = nil
        selectedMassID = -1
        hoveredMassID = -1
    }

    public func upload(fields: HoloFieldBuffers) {
        meta = fields.meta
        gridW = max(2, fields.meta.W)
        gridH = max(2, fields.meta.H)
        maxPeakKm = Float(max(0.5, fields.meta.peak))
        sceneSizeX = 100.0
        sceneSizeZ = 100.0 * Float(gridH) / Float(gridW)
        selectedMassID = -1
        hoveredMassID = -1

        groundBuf = makeSharedBuffer(fields.ground)
        landBlurBuf = makeSharedBuffer(fields.landBlur)
        nearBuf = makeSharedBuffer(fields.near)

        // Keep CPU copy of near[] for instant click/hover landmass picking
        let count = fields.near.count / MemoryLayout<Int32>.stride
        nearCPU = [Int32](repeating: -1, count: count)
        fields.near.withUnsafeBytes { raw in
            if let src = raw.bindMemory(to: Int32.self).baseAddress {
                for i in 0..<count { nearCPU[i] = src[i] }
            }
        }

        buildTerrainMesh()
        buildFloorAndFrame()
    }

    private func makeSharedBuffer(_ data: Data) -> MTLBuffer? {
        guard !data.isEmpty else { return nil }
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: data.count, options: .storageModeShared)
        }
    }

    private func buildTerrainMesh() {
        // High-detail displaced mesh capped cleanly at 384x240 (~184k tris, <0.4ms GPU on Apple Silicon)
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
            let row0 = UInt32(j * nx)
            let row1 = UInt32((j + 1) * nx)
            for i in 0..<sx {
                let ui = UInt32(i)
                let a = row0 + ui
                let b = a + 1
                let c = row1 + ui
                let d = c + 1
                indices.append(a); indices.append(c); indices.append(b)
                indices.append(b); indices.append(c); indices.append(d)
            }
        }

        terrainVertBuf = verts.withUnsafeBytes { raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
        }
        terrainIdxBuf = indices.withUnsafeBytes { raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
        }
        terrainIdxCount = indices.count
    }

    private func buildFloorAndFrame() {
        let halfW: Float = sceneSizeX * 1.45
        let halfD: Float = sceneSizeZ * 1.45
        let y: Float = -0.04
        let floorVerts: [FloorVert] = [
            FloorVert(pos: SIMD3<Float>(-halfW, y, -halfD), uv: SIMD2<Float>(0, 0)),
            FloorVert(pos: SIMD3<Float>(-halfW, y,  halfD), uv: SIMD2<Float>(0, 1)),
            FloorVert(pos: SIMD3<Float>( halfW, y, -halfD), uv: SIMD2<Float>(1, 0)),
            FloorVert(pos: SIMD3<Float>( halfW, y, -halfD), uv: SIMD2<Float>(1, 0)),
            FloorVert(pos: SIMD3<Float>(-halfW, y,  halfD), uv: SIMD2<Float>(0, 1)),
            FloorVert(pos: SIMD3<Float>( halfW, y,  halfD), uv: SIMD2<Float>(1, 1)),
        ]
        floorVertBuf = floorVerts.withUnsafeBytes { raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
        }

        // Glowing perimeter table frame + corner ticks + vertical elevation posts
        let m: Float = 2.2
        let hw = sceneSizeX * 0.5 + m
        let hd = sceneSizeZ * 0.5 + m
        let topY: Float = max(4.5, min(14.0, maxPeakKm * 1.4 + 2.5))
        var lines: [LineVert] = []
        func seg(_ a: SIMD3<Float>, _ b: SIMD3<Float>, alpha: Float = 0.72) {
            lines.append(LineVert(pos: a, alpha: alpha))
            lines.append(LineVert(pos: b, alpha: alpha))
        }
        // Base perimeter rectangle
        let c0 = SIMD3<Float>(-hw, 0.04, -hd)
        let c1 = SIMD3<Float>( hw, 0.04, -hd)
        let c2 = SIMD3<Float>( hw, 0.04,  hd)
        let c3 = SIMD3<Float>(-hw, 0.04,  hd)
        seg(c0, c1, alpha: 0.90); seg(c1, c2, alpha: 0.90); seg(c2, c3, alpha: 0.90); seg(c3, c0, alpha: 0.90)

        // Subtle upper holographic box perimeter + corner posts
        let t0 = SIMD3<Float>(-hw, topY, -hd)
        let t1 = SIMD3<Float>( hw, topY, -hd)
        let t2 = SIMD3<Float>( hw, topY,  hd)
        let t3 = SIMD3<Float>(-hw, topY,  hd)
        seg(c0, t0, alpha: 0.35); seg(c1, t1, alpha: 0.35); seg(c2, t2, alpha: 0.35); seg(c3, t3, alpha: 0.35)
        seg(t0, t1, alpha: 0.22); seg(t1, t2, alpha: 0.22); seg(t2, t3, alpha: 0.22); seg(t3, t0, alpha: 0.22)

        // Coordinate ruler ticks along perimeter
        let tickStep: Float = 10.0
        var x = -sceneSizeX * 0.5
        while x <= sceneSizeX * 0.5 + 0.01 {
            seg(SIMD3<Float>(x, 0.04, hd), SIMD3<Float>(x, 0.04, hd + 1.1), alpha: 0.55)
            seg(SIMD3<Float>(x, 0.04, -hd), SIMD3<Float>(x, 0.04, -hd - 1.1), alpha: 0.55)
            x += tickStep
        }
        var z = -sceneSizeZ * 0.5
        while z <= sceneSizeZ * 0.5 + 0.01 {
            seg(SIMD3<Float>(-hw, 0.04, z), SIMD3<Float>(-hw - 1.1, 0.04, z), alpha: 0.55)
            seg(SIMD3<Float>(hw, 0.04, z), SIMD3<Float>(hw + 1.1, 0.04, z), alpha: 0.55)
            z += tickStep
        }

        frameVertBuf = lines.withUnsafeBytes { raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
        }
        frameVertCount = lines.count
    }

    public func worldPositionForGrid(gx: Double, gy: Double, elevKm: Double, exaggeration: Double) -> SIMD3<Float> {
        let u = Float(gx) / Float(max(1, gridW - 1))
        let v = Float(gy) / Float(max(1, gridH - 1))
        let x = (u - 0.5) * sceneSizeX
        let z = (v - 0.5) * sceneSizeZ
        let relief = reliefScale(exaggeration: exaggeration)
        let y = (elevKm > 0 ? 0.35 : 0.0) + max(0.0, Float(elevKm)) * relief
        return SIMD3<Float>(x, y, z)
    }

    public func pickMassAt(worldPoint: SIMD3<Float>) -> Int {
        guard gridW > 1, gridH > 1, !nearCPU.isEmpty else { return -1 }
        let u = worldPoint.x / sceneSizeX + 0.5
        let v = worldPoint.z / sceneSizeZ + 0.5
        guard u >= 0, u <= 1, v >= 0, v <= 1 else { return -1 }
        let ix = max(0, min(gridW - 1, Int(u * Float(gridW - 1))))
        let iy = max(0, min(gridH - 1, Int(v * Float(gridH - 1))))
        let idx = iy * gridW + ix
        guard idx >= 0, idx < nearCPU.count else { return -1 }
        return Int(nearCPU[idx])
    }

    private func reliefScale(exaggeration: Double) -> Float {
        let base = 5.5 / max(1.0, maxPeakKm)
        return Float(max(0.25, min(3.0, exaggeration))) * base
    }

    // MARK: - Metal Pass Encoding

    public func encodePreGlass(
        pass: CompositorPassContext,
        camera: OrbitCamera3D,
        viewportPt: CGSize,
        options: HoloOptionsModel,
        time: Float
    ) -> Int {
        guard let gBuf = groundBuf,
              let lbBuf = landBlurBuf,
              let nBuf = nearBuf,
              let tVerts = terrainVertBuf,
              let tIdx = terrainIdxBuf,
              terrainIdxCount > 0 else { return 0 }

        let target = pass.activeTargetTexture
        ensureDepthTexture(width: target.width, height: target.height)
        guard let depthTex = depthTexture,
              let (floorPSO, terrainPSO, linePSO) = pipelines(for: target.pixelFormat) else { return 0 }

        let pal = Self.paletteColors(for: options.palette)
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(pal.bg.x), green: Double(pal.bg.y), blue: Double(pal.bg.z), alpha: 1.0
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

        var uniforms = HoloUniforms(
            viewProj: camera.viewProjectionMatrix(viewportPt: viewportPt),
            gridSize: SIMD2<UInt32>(UInt32(gridW), UInt32(gridH)),
            sceneSize: SIMD2<Float>(sceneSizeX, sceneSizeZ),
            relief: reliefScale(exaggeration: options.exaggeration),
            lift: 0.35,
            selectedID: Int32(selectedMassID >= 0 ? selectedMassID + 1 : 0),
            hoveredID: Int32(hoveredMassID >= 0 ? hoveredMassID + 1 : 0),
            time: time,
            glow: pal.glow,
            fillLand: pal.fill.x,
            fillAccent: pal.fill.y,
            bgColor: SIMD4<Float>(pal.bg, 1),
            gridColor: SIMD4<Float>(pal.grid, 1),
            seaColor: SIMD4<Float>(pal.sea, 1),
            landColor: SIMD4<Float>(pal.land, 1),
            accentColor: SIMD4<Float>(pal.accent, 1)
        )

        var draws = 0

        // 1. Projection Table Floor (notched grid + dot matrix)
        if let fVerts = floorVertBuf {
            enc.setRenderPipelineState(floorPSO)
            enc.setDepthStencilState(depthStateWrite)
            enc.setCullMode(.none)
            enc.setVertexBuffer(fVerts, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<HoloUniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<HoloUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            draws += 1
        }

        // 2. Displaced Holographic Terrain Mesh
        enc.setRenderPipelineState(terrainPSO)
        enc.setDepthStencilState(depthStateWrite)
        enc.setCullMode(.none)
        enc.setVertexBuffer(tVerts, offset: 0, index: 0)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<HoloUniforms>.stride, index: 1)
        enc.setVertexBuffer(gBuf, offset: 0, index: 2)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<HoloUniforms>.stride, index: 0)
        enc.setFragmentBuffer(gBuf, offset: 0, index: 1)
        enc.setFragmentBuffer(lbBuf, offset: 0, index: 2)
        enc.setFragmentBuffer(nBuf, offset: 0, index: 3)
        enc.drawIndexedPrimitives(
            type: .triangle,
            indexCount: terrainIdxCount,
            indexType: .uint32,
            indexBuffer: tIdx,
            indexBufferOffset: 0
        )
        draws += 1

        // 3. Holographic Wireframe Perimeter & Elevation Frame
        if let lVerts = frameVertBuf, frameVertCount > 0 {
            enc.setRenderPipelineState(linePSO)
            enc.setDepthStencilState(depthStateReadOnly)
            enc.setVertexBuffer(lVerts, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<HoloUniforms>.stride, index: 1)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<HoloUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: frameVertCount)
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

    private func pipelines(for format: MTLPixelFormat) -> (MTLRenderPipelineState, MTLRenderPipelineState, MTLRenderPipelineState)? {
        if let f = floorPipelines[format], let t = terrainPipelines[format], let l = linePipelines[format] {
            return (f, t, l)
        }
        do {
            let fDesc = MTLRenderPipelineDescriptor()
            fDesc.vertexFunction = library.makeFunction(name: "holoFloorVert")
            fDesc.fragmentFunction = library.makeFunction(name: "holoFloorFrag")
            fDesc.colorAttachments[0].pixelFormat = format
            fDesc.depthAttachmentPixelFormat = .depth32Float
            let fPSO = try device.makeRenderPipelineState(descriptor: fDesc)

            let tDesc = MTLRenderPipelineDescriptor()
            tDesc.vertexFunction = library.makeFunction(name: "holoTerrainVert")
            tDesc.fragmentFunction = library.makeFunction(name: "holoTerrainFrag")
            tDesc.colorAttachments[0].pixelFormat = format
            tDesc.depthAttachmentPixelFormat = .depth32Float
            let tPSO = try device.makeRenderPipelineState(descriptor: tDesc)

            let lDesc = MTLRenderPipelineDescriptor()
            lDesc.vertexFunction = library.makeFunction(name: "holoLineVert")
            lDesc.fragmentFunction = library.makeFunction(name: "holoLineFrag")
            lDesc.colorAttachments[0].pixelFormat = format
            lDesc.colorAttachments[0].isBlendingEnabled = true
            lDesc.colorAttachments[0].rgbBlendOperation = .add
            lDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            lDesc.colorAttachments[0].destinationRGBBlendFactor = .one
            lDesc.colorAttachments[0].alphaBlendOperation = .add
            lDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
            lDesc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            lDesc.depthAttachmentPixelFormat = .depth32Float
            let lPSO = try device.makeRenderPipelineState(descriptor: lDesc)

            floorPipelines[format] = fPSO
            terrainPipelines[format] = tPSO
            linePipelines[format] = lPSO
            return (fPSO, tPSO, lPSO)
        } catch {
            return nil
        }
    }

    private static func hexLinear(_ hex: UInt32) -> SIMD3<Float> {
        let r = Float((hex >> 16) & 0xFF) / 255.0
        let g = Float((hex >> 8) & 0xFF) / 255.0
        let b = Float(hex & 0xFF) / 255.0
        // Convert sRGB to linear
        return SIMD3<Float>(pow(r, 2.2), pow(g, 2.2), pow(b, 2.2))
    }

    private static func paletteColors(for id: HoloPaletteID) -> HoloPaletteColors {
        // Exact palettes from web/cartographer/src/render/holo/palettes.ts
        switch id {
        case .tactical:
            return HoloPaletteColors(
                bg: hexLinear(0x0b131d), grid: hexLinear(0x7f9dbf), sea: hexLinear(0x0e1925),
                land: hexLinear(0x6f9fd8), accent: hexLinear(0xff6a2a),
                fill: SIMD2<Float>(0.55, 0.85), glow: 1.0
            )
        case .crimson:
            return HoloPaletteColors(
                bg: hexLinear(0x0f0a0d), grid: hexLinear(0xb8645a), sea: hexLinear(0x0c121c),
                land: hexLinear(0xff4f2e), accent: hexLinear(0x4a9bff),
                fill: SIMD2<Float>(1.15, 0.70), glow: 0.9
            )
        case .phosphor:
            return HoloPaletteColors(
                bg: hexLinear(0x040c09), grid: hexLinear(0x3a8a62), sea: hexLinear(0x06130e),
                land: hexLinear(0x22c47f), accent: hexLinear(0xe4ff6a),
                fill: SIMD2<Float>(0.40, 0.60), glow: 0.7
            )
        case .arctic:
            return HoloPaletteColors(
                bg: hexLinear(0x0b1015), grid: hexLinear(0x94a9bd), sea: hexLinear(0x0f1820),
                land: hexLinear(0xa9c8e8), accent: hexLinear(0xff3a64),
                fill: SIMD2<Float>(0.36, 0.80), glow: 0.5
            )
        }
    }

    // MARK: - MSL Shaders

    private static let mslSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct HoloUniforms {
        float4x4 viewProj;
        uint2 gridSize;
        float2 sceneSize;
        float relief;
        float lift;
        int selectedID;
        int hoveredID;
        float time;
        float glow;
        float fillLand;
        float fillAccent;
        float4 bgColor;
        float4 gridColor;
        float4 seaColor;
        float4 landColor;
        float4 accentColor;
    };

    struct FloorVert {
        float3 pos;
        float2 uv;
    };

    struct LineVert {
        float3 pos;
        float alpha;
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
        float a = hash12(i);
        float b = hash12(i + float2(1.0, 0.0));
        float c = hash12(i + float2(0.0, 1.0));
        float d = hash12(i + float2(1.0, 1.0));
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }

    static inline float sampleBilinear(device const float* buf, uint2 g, float2 uv) {
        float2 f = clamp(uv, float2(0.0), float2(1.0)) * float2(float(g.x - 1), float(g.y - 1));
        uint x0 = min(g.x - 1, uint(floor(f.x)));
        uint y0 = min(g.y - 1, uint(floor(f.y)));
        uint x1 = min(g.x - 1, x0 + 1);
        uint y1 = min(g.y - 1, y0 + 1);
        float2 t = f - float2(float(x0), float(y0));
        float v00 = buf[y0 * g.x + x0];
        float v10 = buf[y0 * g.x + x1];
        float v01 = buf[y1 * g.x + x0];
        float v11 = buf[y1 * g.x + x1];
        return mix(mix(v00, v10, t.x), mix(v01, v11, t.x), t.y);
    }

    static inline float sampleIdMask(device const int* ids, uint2 g, float2 uv, int targetID) {
        if (targetID <= 0) return 0.0;
        int want = targetID - 1;
        float2 f = clamp(uv, float2(0.0), float2(1.0)) * float2(float(g.x - 1), float(g.y - 1));
        uint x0 = min(g.x - 1, uint(floor(f.x)));
        uint y0 = min(g.y - 1, uint(floor(f.y)));
        uint x1 = min(g.x - 1, x0 + 1);
        uint y1 = min(g.y - 1, y0 + 1);
        float2 t = f - float2(float(x0), float(y0));
        float q00 = ids[y0 * g.x + x0] == want ? 1.0 : 0.0;
        float q10 = ids[y0 * g.x + x1] == want ? 1.0 : 0.0;
        float q01 = ids[y1 * g.x + x0] == want ? 1.0 : 0.0;
        float q11 = ids[y1 * g.x + x1] == want ? 1.0 : 0.0;
        return mix(mix(q00, q10, t.x), mix(q01, q11, t.x), t.y);
    }

    static inline float isoLine(float v) {
        float w = fwidth(v) + 1e-5;
        return 1.0 - smoothstep(0.0, 1.25 * w, 0.5 - abs(fract(v) - 0.5));
    }

    static inline float2 notchedGrid(float2 p, float s, float gap, float arm, float k) {
        float2 g = p / s;
        float2 w = fwidth(g) + 1e-5;
        float2 d = 0.5 - abs(fract(g) - 0.5);
        float2 l = 1.0 - smoothstep(float2(0.0), w * k, d);
        float2 dw = d * s;
        float2 pw = fwidth(p) + 1e-5;
        float lines = max(l.x * smoothstep(gap - pw.y, gap + pw.y, dw.y),
                          l.y * smoothstep(gap - pw.x, gap + pw.x, dw.x));
        float cr = max(l.x * (1.0 - smoothstep(arm - pw.y, arm + pw.y, dw.y)),
                       l.y * (1.0 - smoothstep(arm - pw.x, arm + pw.x, dw.x)));
        float fade = 1.0 - smoothstep(0.15, 0.45, max(w.x, w.y));
        return float2(lines, cr) * fade;
    }

    static inline float dotMatrix(float2 p, float s) {
        float2 g = p / s;
        float2 fw = fwidth(g) + 1e-5;
        float px = max(fw.x, fw.y);
        float r = min(0.28, px * 0.72);
        float d = length(fract(g) - 0.5);
        float m = 1.0 - smoothstep(r * 0.5, r + px * 0.5, d);
        float avg = smoothstep(0.12, 0.30, px);
        m = mix(m, min(1.0, 3.1416 * r * r * 1.4), avg);
        float n = vnoise(p * 0.07) * 0.65 + vnoise(p * 0.33 + 7.0) * 0.35;
        return m * smoothstep(0.2, 0.85, n) * (0.55 + 0.45 * mix(hash12(floor(g)), 0.5, avg));
    }

    static inline float3 toSRGB(float3 lin) {
        float3 mapped = lin / (lin + 0.85) * 1.28;
        return pow(clamp(mapped, 0.0, 1.0), float3(1.0 / 2.2));
    }

    // ---- 1. Floor Shader ----
    struct FloorOut {
        float4 pos [[position]];
        float3 wp;
    };

    vertex FloorOut holoFloorVert(
        uint vid [[vertex_id]],
        device const FloorVert* verts [[buffer(0)]],
        constant HoloUniforms& u [[buffer(1)]]
    ) {
        FloorOut o;
        float3 p = verts[vid].pos;
        o.wp = p;
        o.pos = u.viewProj * float4(p, 1.0);
        return o;
    }

    fragment float4 holoFloorFrag(
        FloorOut in [[stage_in]],
        constant HoloUniforms& u [[buffer(0)]]
    ) {
        float2 halfS = u.sceneSize * 0.5 + 2.2;
        float2 q = abs(in.wp.xz) - halfS;
        float outside = max(q.x, q.y);
        float rad = length(in.wp.xz / (halfS * 2.1));
        float falloff = 1.0 - smoothstep(0.45, 1.12, rad);

        float2 gMajor = notchedGrid(in.wp.xz, 10.0, 1.1, 0.55, 1.2);
        float2 gMinor = notchedGrid(in.wp.xz, 2.5, 0.32, 0.14, 1.0);
        float dm = dotMatrix(in.wp.xz, 0.65);

        float3 col = u.bgColor.rgb;
        col += u.gridColor.rgb * (gMajor.x * 0.18 + gMajor.y * 0.42 + gMinor.x * 0.05 + dm * 0.08) * falloff;

        // Soft holographic halo around the map projection table border
        float borderGlow = exp(-abs(outside) * 0.65) * step(-1.0, outside);
        col += u.landColor.rgb * borderGlow * 0.16 * u.glow;

        return float4(toSRGB(col), 1.0);
    }

    // ---- 2. Displaced Holo Terrain Shader ----
    struct TerrainOut {
        float4 pos [[position]];
        float2 uv;
        float3 wp;
    };

    vertex TerrainOut holoTerrainVert(
        uint vid [[vertex_id]],
        device const float2* uvs [[buffer(0)]],
        constant HoloUniforms& u [[buffer(1)]],
        device const float* ground [[buffer(2)]]
    ) {
        TerrainOut o;
        float2 uv = uvs[vid];
        float e = sampleBilinear(ground, u.gridSize, uv);
        float h = smoothstep(-0.004, 0.004, e) * u.lift + max(e, 0.0) * u.relief;
        float3 p = float3((uv.x - 0.5) * u.sceneSize.x, h, (uv.y - 0.5) * u.sceneSize.y);
        o.uv = uv;
        o.wp = p;
        o.pos = u.viewProj * float4(p, 1.0);
        return o;
    }

    fragment float4 holoTerrainFrag(
        TerrainOut in [[stage_in]],
        constant HoloUniforms& u [[buffer(0)]],
        device const float* ground [[buffer(1)]],
        device const float* landBlur [[buffer(2)]],
        device const int* nearIds [[buffer(3)]]
    ) {
        float2 tx = 1.0 / float2(float(u.gridSize.x), float(u.gridSize.y));
        float e = sampleBilinear(ground, u.gridSize, in.uv);
        float coast = sampleBilinear(landBlur, u.gridSize, in.uv);
        float sel = sampleIdMask(nearIds, u.gridSize, in.uv, u.selectedID);
        float hov = (u.hoveredID == u.selectedID) ? 0.0 : sampleIdMask(nearIds, u.gridSize, in.uv, u.hoveredID);
        float land = smoothstep(-0.004, 0.004, e);

        float cs = u.sceneSize.x / float(u.gridSize.x);
        float ex = sampleBilinear(ground, u.gridSize, in.uv + float2(tx.x, 0.0)) -
                   sampleBilinear(ground, u.gridSize, in.uv - float2(tx.x, 0.0));
        float ez = sampleBilinear(ground, u.gridSize, in.uv + float2(0.0, tx.y)) -
                   sampleBilinear(ground, u.gridSize, in.uv - float2(0.0, tx.y));
        float3 n = normalize(float3(-ex * u.relief / (2.0 * cs), 1.0, -ez * u.relief / (2.0 * cs)));
        float shade = clamp(dot(n, normalize(float3(-0.55, 0.75, -0.4))), 0.0, 1.0);

        // Multi-scale satellite pixel-block brightness modulation
        float2 bc = floor(in.wp.xz / 0.8);
        float hb = hash12(bc);
        float blk = 0.82 + 0.45 * step(0.74, hb) * hash12(bc + 7.1) - 0.22 * step(hb, 0.12);
        float2 bc2 = floor(in.wp.xz / 2.4);
        blk *= 0.90 + 0.20 * hash12(bc2 + 3.7);

        float3 tint = mix(u.landColor.rgb * u.fillLand, u.accentColor.rgb * u.fillAccent, sel);
        if (hov > 0.01) tint = mix(tint, u.accentColor.rgb * 0.75, hov * 0.45);
        float tone = clamp(0.22 + 0.88 * pow(shade, 1.25), 0.0, 1.0);
        float3 landCol = tint * (0.14 + 0.56 * tone * blk);
        // Mountain ridge fine contours
        landCol += tint * isoLine(e / 0.25) * 0.42 * smoothstep(0.05, 0.30, e);

        float3 seaCol = u.seaColor.rgb * (0.90 + 0.25 * blk);
        // Sea dot-matrix + bathymetry contours
        seaCol += u.gridColor.rgb * dotMatrix(in.wp.xz, 0.22) * 0.30;
        seaCol += u.gridColor.rgb * isoLine(-e / 0.80) * 0.09 * smoothstep(0.05, 0.30, -e);

        float3 col = mix(seaCol, landCol, land);

        // Coastal inner/outer glow
        float rim = 1.0 - smoothstep(0.0, 0.44, abs(coast - 0.5));
        col += mix(u.landColor.rgb, tint, land) * rim * rim * mix(0.10, 0.28, land) * u.glow;

        // Bright horizontal coastline cliff wall (from geometric normal)
        float3 gn = normalize(cross(dfdx(in.wp), dfdy(in.wp)) + float3(0.0, 1e-6, 0.0));
        float wall = smoothstep(0.25, 0.85, 1.0 - abs(gn.y)) * land;
        col += mix(u.landColor.rgb, u.accentColor.rgb, sel) * wall * 0.75 * u.glow;

        // Subtle sweeping tactical scanline
        float scan = exp(-pow(fract(in.uv.y - u.time * 0.08) - 0.5, 2.0) * 260.0);
        col += u.gridColor.rgb * scan * 0.08 * u.glow;

        return float4(toSRGB(col), 1.0);
    }

    // ---- 3. Wireframe Frame Shader ----
    struct LineOut {
        float4 pos [[position]];
        float alpha;
    };

    vertex LineOut holoLineVert(
        uint vid [[vertex_id]],
        device const LineVert* verts [[buffer(0)]],
        constant HoloUniforms& u [[buffer(1)]]
    ) {
        LineOut o;
        o.pos = u.viewProj * float4(verts[vid].pos, 1.0);
        o.alpha = verts[vid].alpha;
        return o;
    }

    fragment float4 holoLineFrag(
        LineOut in [[stage_in]],
        constant HoloUniforms& u [[buffer(0)]]
    ) {
        float3 c = toSRGB(u.gridColor.rgb * 1.15);
        return float4(c, in.alpha);
    }
    """
}

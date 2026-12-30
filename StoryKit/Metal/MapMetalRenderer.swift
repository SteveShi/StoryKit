import CoreGraphics
import Foundation
import Metal
import ZeroKitCore
import simd

/// Native Metal 2D map, live GPU terrain sculpting, and vector compositor injected into
/// `ZeroKitCanvasView.renderHooks.preGlass`.
@MainActor
public final class MapMetalRenderer {
    public let device: MTLDevice
    private let computeKernel: ComputeKernel
    private let viewportEffect: ShaderEffect

    // Terrain field GPU buffers (Apple Silicon unified memory, zero copy)
    public private(set) var fieldW: Int = 0
    public private(set) var fieldH: Int = 0
    private var elevBuf: MTLBuffer?
    private var waterBuf: MTLBuffer?
    private var biomeBuf: MTLBuffer?
    private var coastBuf: MTLBuffer?
    private var realmBuf: MTLBuffer?
    private var editDeltaBuf: MTLBuffer?
    private var tempBuf: MTLBuffer?
    private var rainBuf: MTLBuffer?
    private var tempDeltaBuf: MTLBuffer?
    private var rainDeltaBuf: MTLBuffer?
    private var regionBuf: MTLBuffer?

    // Output textures
    public private(set) var terrainTexture: MTLTexture?
    public private(set) var vectorTexture: MTLTexture?
    public private(set) var detailOverlayTexture: MTLTexture?
    public private(set) var labelsOverlayTexture: MTLTexture?
    public private(set) var chromeOverlayTexture: MTLTexture?
    private var fallbackTransparentTex: MTLTexture

    // Map geometry in logical map coordinates
    public private(set) var sheetWidthPt: CGFloat = 1160
    public private(set) var sheetHeightPt: CGFloat = 776
    public private(set) var sheetMarginPt: CGFloat = 68
    public private(set) var mapWidthPt: CGFloat = 1024
    public private(set) var mapHeightPt: CGFloat = 640
    public private(set) var mapMarginNorm: SIMD4<Float> = SIMD4<Float>(0, 0, 1, 1)
    public private(set) var baseRasterScale: Double = 1.0
    public private(set) var baseChromeRimPt: CGFloat = 54.0

    // Dynamic viewport LOD & chrome state
    public private(set) var vectorEpoch: UInt64 = 0
    public private(set) var detailWorldRect: SIMD4<Float> = .zero
    public private(set) var detailBakedZoom: Float = 0
    public private(set) var labelsWorldRect: SIMD4<Float> = .zero
    public private(set) var chromeBakedRimPt: Float = 54.0
    public private(set) var activeFrameBoxPt: CGRect = .zero

    public var isTerrainDirty: Bool = false
    public var useHybridMetalTerrain: Bool = true
    public var activeStyleIndex: Int32 = 0
    /// 0 = normal paper atlas; 1 = editor relief; 2 = elevation ramp; 3 = temperature ramp; 4 = rain ramp; 5 = continents; 6 = sketch mask
    public var editorThematicMode: Int32 = 0 {
        didSet { if editorThematicMode != oldValue { isTerrainDirty = true } }
    }
    public var hideVectorOverlay: Bool = false
    public var showContours: Bool = true
    public var showPoliticalTint: Bool = false
    public var shadowSoftness: Float = 3.0
    public var sunAngleRad: Float = 0.785
    public var paperColorRGB: SIMD3<Float> = SIMD3<Float>(0.93, 0.91, 0.85)

    // Interactive terrain brush preview ring in screen points
    public var brushRingScreenPt: SIMD2<Float> = SIMD2<Float>(-1000, -1000)
    public var brushRadiusScreenPt: Float = 0

    // MARK: - GPU Uniform Structs

    private struct TerrainComputeUniforms: BitwiseCopyable {
        var gridW: UInt32
        var gridH: UInt32
        var outW: UInt32
        var outH: UInt32
        var styleIndex: Int32
        var showContours: Int32
        var showPolitical: Int32
        var hasEditDelta: Int32
        var shadowStrength: Float
        var sunDirX: Float
        var sunDirY: Float
        var paperR: Float
        var paperG: Float
        var paperB: Float
        var editorMode: Int32
        var hasTempDelta: Int32
        var hasRainDelta: Int32
        var hasRegionBuf: Int32
        var _pad0: Int32 = 0
    }

    private struct ViewportUniforms: BitwiseCopyable {
        var viewportPt: SIMD2<Float>
        var camOriginPt: SIMD2<Float>
        var sheetSizePt: SIMD2<Float>
        var brushCenterPt: SIMD2<Float>
        var camZoom: Float
        var isLightMode: Float
        var hasTerrainTex: Float
        var hasVectorTex: Float
        var useHybrid: Float
        var brushRadiusPt: Float
        var hasDetailTex: Float
        var hasLabelsTex: Float
        var hasChromeTex: Float
        var useDynamicFrame: Float
        var chromeRimPt: Float
        var _pad0: Float = 0
        var mapSubRectNorm: SIMD4<Float>
        var paperRGB: SIMD4<Float>
        var frameBoxPt: SIMD4<Float>
        var detailWorldRect: SIMD4<Float>
        var labelsWorldRect: SIMD4<Float>
    }

    public init(device: MTLDevice) throws {
        self.device = device
        self.computeKernel = try ComputeKernel(
            device: device,
            mslSource: Self.terrainComputeMSL,
            kernelFunction: "storykitTerrainReliefKernel"
        )
        self.viewportEffect = try ShaderEffect(
            device: device,
            mslSource: Self.viewportFragmentMSL,
            fragmentFunction: "storykitMapViewportFragment",
            blendMode: .opaque
        )

        let fbDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 2,
            height: 2,
            mipmapped: false
        )
        fbDesc.usage = [.shaderRead]
        fbDesc.storageMode = .shared
        guard let fb = device.makeTexture(descriptor: fbDesc) else {
            throw ComputeError.allocationFailed("Failed to create fallback texture")
        }
        var zeros: [UInt32] = [0, 0, 0, 0]
        fb.replace(region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0, withBytes: &zeros, bytesPerRow: 8)
        self.fallbackTransparentTex = fb
    }

    // MARK: - Data Upload & Live Brush Buffer

    public func uploadWorldFields(_ fields: WorldFieldData) {
        fieldW = fields.width
        fieldH = fields.height
        elevBuf = makeSharedBuffer(fields.elevation)
        waterBuf = makeSharedBuffer(fields.water)
        biomeBuf = makeSharedBuffer(fields.biome)
        coastBuf = makeSharedBuffer(fields.coastDist)
        realmBuf = makeSharedBuffer(fields.realm)
        tempBuf = makeSharedBuffer(fields.temperature)
        rainBuf = makeSharedBuffer(fields.precipitation)
        editDeltaBuf = nil
        tempDeltaBuf = nil
        rainDeltaBuf = nil

        let scale = (max(fieldW, fieldH) <= 512) ? 4 : ((max(fieldW, fieldH) <= 768) ? 3 : ((max(fieldW, fieldH) <= 1024) ? 2 : 1))
        let texW = max(1, fieldW * scale)
        let texH = max(1, fieldH * scale)
        if terrainTexture == nil || terrainTexture?.width != texW || terrainTexture?.height != texH {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm,
                width: texW,
                height: texH,
                mipmapped: false
            )
            desc.usage = [.shaderWrite, .shaderRead]
            desc.storageMode = .private
            terrainTexture = device.makeTexture(descriptor: desc)
        }
        isTerrainDirty = true
    }

    /// Streams live terrain brush delta into unified `.storageModeShared` buffer for <1 ms 120 Hz GPU sculpting preview.
    public func updateLiveTerrainEditDelta(_ delta: [Float]) {
        guard fieldW > 0, fieldH > 0, delta.count == fieldW * fieldH else { return }
        let byteLen = delta.count * MemoryLayout<Float>.stride
        if editDeltaBuf == nil || editDeltaBuf?.length != byteLen {
            editDeltaBuf = device.makeBuffer(length: byteLen, options: .storageModeShared)
        }
        guard let buf = editDeltaBuf else { return }
        delta.withUnsafeBytes { src in
            if let base = src.baseAddress {
                memcpy(buf.contents(), base, byteLen)
            }
        }
        isTerrainDirty = true
    }

    public func clearLiveTerrainEditDelta() {
        editDeltaBuf = nil
        tempDeltaBuf = nil
        rainDeltaBuf = nil
        isTerrainDirty = true
    }

    public func updateLiveClimateDelta(temp: [Float]?, rain: [Float]?) {
        let count = fieldW * fieldH
        if let temp, temp.count == count {
            let bytes = count * MemoryLayout<Float>.stride
            if tempDeltaBuf == nil || tempDeltaBuf?.length != bytes {
                tempDeltaBuf = device.makeBuffer(length: bytes, options: .storageModeShared)
            }
            if let buf = tempDeltaBuf {
                temp.withUnsafeBytes { if let p = $0.baseAddress { memcpy(buf.contents(), p, bytes) } }
            }
        } else {
            tempDeltaBuf = nil
        }
        if let rain, rain.count == count {
            let bytes = count * MemoryLayout<Float>.stride
            if rainDeltaBuf == nil || rainDeltaBuf?.length != bytes {
                rainDeltaBuf = device.makeBuffer(length: bytes, options: .storageModeShared)
            }
            if let buf = rainDeltaBuf {
                rain.withUnsafeBytes { if let p = $0.baseAddress { memcpy(buf.contents(), p, bytes) } }
            }
        } else {
            rainDeltaBuf = nil
        }
        isTerrainDirty = true
    }

    public func updateLiveRegions(_ regions: [Int16]?) {
        let count = fieldW * fieldH
        if let regions, regions.count == count {
            let bytes = count * MemoryLayout<Int16>.stride
            if regionBuf == nil || regionBuf?.length != bytes {
                regionBuf = device.makeBuffer(length: bytes, options: .storageModeShared)
            }
            if let buf = regionBuf {
                regions.withUnsafeBytes { if let p = $0.baseAddress { memcpy(buf.contents(), p, bytes) } }
            }
        } else {
            regionBuf = nil
        }
        isTerrainDirty = true
    }

    /// Reuses an existing `MTLTexture` in-place when dimensions match, eliminating per-pan/zoom allocation churn.
    private func uploadReusableTexture(existing: inout MTLTexture?, from raster: VectorDisplayListRasterizer.RasterResult) {
        if let tex = existing, tex.width == raster.width, tex.height == raster.height {
            raster.bgraPixels.withUnsafeBytes { buf in
                guard let base = buf.baseAddress else { return }
                tex.replace(
                    region: MTLRegionMake2D(0, 0, raster.width, raster.height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: raster.bytesPerRow
                )
            }
        } else {
            existing = VectorDisplayListRasterizer.makeTexture(device: device, from: raster)
        }
    }

    public func uploadVectorOverlay(packet: RasterizedMapPacket) {
        uploadReusableTexture(existing: &vectorTexture, from: packet.raster)
        vectorEpoch &+= 1
        detailOverlayTexture = nil
        detailWorldRect = .zero
        detailBakedZoom = 0
        labelsOverlayTexture = nil
        labelsWorldRect = .zero
        chromeOverlayTexture = nil
        sheetWidthPt = CGFloat(packet.meta.width)
        sheetHeightPt = CGFloat(packet.meta.height)
        sheetMarginPt = CGFloat(packet.meta.M)
        mapWidthPt = CGFloat(packet.meta.MW)
        mapHeightPt = CGFloat(packet.meta.MH)
        baseRasterScale = Double(packet.raster.width) / max(1.0, packet.meta.width)
        baseChromeRimPt = CGFloat(packet.meta.chromeRimPt ?? 30.0)
        chromeBakedRimPt = Float(baseChromeRimPt)
        paperColorRGB = packet.meta.paperRGB
        let w = max(1.0, Float(packet.meta.width))
        let h = max(1.0, Float(packet.meta.height))
        mapMarginNorm = SIMD4<Float>(
            Float(packet.meta.M) / w,
            Float(packet.meta.M) / h,
            Float(packet.meta.MW) / w,
            Float(packet.meta.MH) / h
        )
    }

    public func uploadDetailOverlay(
        packet: ViewportOverlayPacket,
        worldRect: CGRect,
        zoom: Float
    ) {
        uploadReusableTexture(existing: &detailOverlayTexture, from: packet.raster)
        detailWorldRect = SIMD4<Float>(
            Float(worldRect.origin.x),
            Float(worldRect.origin.y),
            Float(max(0.001, worldRect.size.width)),
            Float(max(0.001, worldRect.size.height))
        )
        detailBakedZoom = zoom
    }

    public func clearDetailOverlay() {
        detailOverlayTexture = nil
        detailWorldRect = .zero
        detailBakedZoom = 0
    }

    public func uploadChromeLabelsOverlay(
        packet: ViewportDualOverlayPacket,
        cameraOriginWorldPt: CGPoint,
        cameraZoom: Float
    ) {
        uploadReusableTexture(existing: &labelsOverlayTexture, from: packet.labelsRaster)
        uploadReusableTexture(existing: &chromeOverlayTexture, from: packet.chromeRaster)
        chromeBakedRimPt = Float(packet.meta.rimPt)
        let z = CGFloat(max(0.05, cameraZoom))
        let lr = packet.meta.labelsRectPt
        if lr.count == 4 {
            labelsWorldRect = SIMD4<Float>(
                Float(cameraOriginWorldPt.x + CGFloat(lr[0]) / z),
                Float(cameraOriginWorldPt.y + CGFloat(lr[1]) / z),
                Float(max(0.001, CGFloat(lr[2]) / z)),
                Float(max(0.001, CGFloat(lr[3]) / z))
            )
        }
    }

    public func clearDynamicOverlays() {
        detailOverlayTexture = nil
        detailWorldRect = .zero
        detailBakedZoom = 0
        labelsOverlayTexture = nil
        labelsWorldRect = .zero
        chromeOverlayTexture = nil
    }

    /// Computes Cartographer's `AtlasViewer.frameBox()`: intersection of the available stage inner rect
    /// and the map's screen rect `[M, M, MW, MH]`, so the frame hugs the map when zoomed out and fills
    /// the stage when zoomed in.
    public func computeFrameBox(camera: CanvasCamera, stageInnerRect: CGRect) -> CGRect {
        guard stageInnerRect.width > 40, stageInnerRect.height > 40, mapWidthPt > 1, mapHeightPt > 1 else {
            return stageInnerRect
        }
        let z = CGFloat(max(0.05, camera.zoom))
        let mx0 = (sheetMarginPt - camera.originWorldPt.x) * z
        let my0 = (sheetMarginPt - camera.originWorldPt.y) * z
        let mx1 = (sheetMarginPt + mapWidthPt - camera.originWorldPt.x) * z
        let my1 = (sheetMarginPt + mapHeightPt - camera.originWorldPt.y) * z
        let x0 = max(stageInnerRect.minX, mx0)
        let y0 = max(stageInnerRect.minY, my0)
        let x1 = min(stageInnerRect.maxX, mx1)
        let y1 = min(stageInnerRect.maxY, my1)
        if x1 - x0 < 120 || y1 - y0 < 120 {
            return stageInnerRect
        }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    public func clearTerrainForNonWorld() {
        elevBuf = nil
        waterBuf = nil
        biomeBuf = nil
        coastBuf = nil
        realmBuf = nil
        editDeltaBuf = nil
        terrainTexture = nil
        isTerrainDirty = false
    }

    public func setStyle(id: String, paperRGB: SIMD3<Float>) {
        activeStyleIndex = Self.styleIndex(for: id)
        paperColorRGB = paperRGB
        if terrainTexture != nil {
            isTerrainDirty = true
        }
    }

    /// Maps a screen point to `(gx, gy)` inside the `fieldW × fieldH` world grid (returns `nil` if outside map frame).
    public func screenPointToWorldGrid(_ screenPt: CGPoint, camera: CanvasCamera) -> (x: Float, y: Float)? {
        guard fieldW > 0, fieldH > 0, sheetWidthPt > 1, sheetHeightPt > 1 else { return nil }
        let worldPt = camera.screenToWorld(screenPt)
        let sheetU = Float(worldPt.x / sheetWidthPt)
        let sheetV = Float(worldPt.y / sheetHeightPt)
        let mapU = (sheetU - mapMarginNorm.x) / max(0.0001, mapMarginNorm.z)
        let mapV = (sheetV - mapMarginNorm.y) / max(0.0001, mapMarginNorm.w)
        guard mapU >= 0, mapU <= 1, mapV >= 0, mapV <= 1 else { return nil }
        return (mapU * Float(fieldW), mapV * Float(fieldH))
    }

    /// Projects a world grid point `(gx, gy)` back into screen coordinates.
    public func worldGridToScreen(gx: Double, gy: Double, camera: CanvasCamera) -> CGPoint {
        guard fieldW > 0, fieldH > 0, sheetWidthPt > 1, sheetHeightPt > 1 else { return .zero }
        let mapU = gx / Double(fieldW)
        let mapV = gy / Double(fieldH)
        let sheetU = Double(mapMarginNorm.x) + mapU * Double(mapMarginNorm.z)
        let sheetV = Double(mapMarginNorm.y) + mapV * Double(mapMarginNorm.w)
        return camera.worldToScreen(CGPoint(x: sheetU * Double(sheetWidthPt), y: sheetV * Double(sheetHeightPt)))
    }

    /// Maps a screen point to Settlement / Grow map meters `(wx, wy)` inside `[0, mapWidth] × [0, mapHeight]`.
    public func screenPointToMapMeters(_ screenPt: CGPoint, mapWidth: Double, mapHeight: Double, camera: CanvasCamera) -> (x: Double, y: Double)? {
        guard mapWidth > 1, mapHeight > 1, sheetWidthPt > 1, sheetHeightPt > 1 else { return nil }
        let worldPt = camera.screenToWorld(screenPt)
        let sheetU = Double(worldPt.x / sheetWidthPt)
        let sheetV = Double(worldPt.y / sheetHeightPt)
        let mapU = (sheetU - Double(mapMarginNorm.x)) / max(0.0001, Double(mapMarginNorm.z))
        let mapV = (sheetV - Double(mapMarginNorm.y)) / max(0.0001, Double(mapMarginNorm.w))
        guard mapU >= 0, mapU <= 1, mapV >= 0, mapV <= 1 else { return nil }
        return (mapU * mapWidth, mapV * mapHeight)
    }

    /// Projects Settlement / Grow map meters `(wx, wy)` into screen coordinates.
    public func mapMetersToScreen(wx: Double, wy: Double, mapWidth: Double, mapHeight: Double, camera: CanvasCamera) -> CGPoint {
        guard mapWidth > 1, mapHeight > 1, sheetWidthPt > 1, sheetHeightPt > 1 else { return .zero }
        let mapU = wx / mapWidth
        let mapV = wy / mapHeight
        let sheetU = Double(mapMarginNorm.x) + mapU * Double(mapMarginNorm.z)
        let sheetV = Double(mapMarginNorm.y) + mapV * Double(mapMarginNorm.w)
        return camera.worldToScreen(CGPoint(x: sheetU * Double(sheetWidthPt), y: sheetV * Double(sheetHeightPt)))
    }

    // MARK: - PreGlass Metal Pass Hook

    public func encodePreGlass(
        pass: CompositorPassContext,
        camera: CanvasCamera,
        viewportPt: CGSize,
        stageInnerRect: CGRect,
        isLightMode: Bool
    ) -> Int {
        if isTerrainDirty,
           (useHybridMetalTerrain || editorThematicMode > 0),
           let outTex = terrainTexture,
           let eb = elevBuf,
           let wb = waterBuf,
           let bb = biomeBuf,
           let cb = coastBuf,
           let rb = realmBuf,
           fieldW > 0,
           fieldH > 0 {
            let hasDelta: Int32 = (editDeltaBuf != nil) ? 1 : 0
            let deltaBinding = editDeltaBuf ?? eb
            let tempBinding = tempBuf ?? eb
            let rainBinding = rainBuf ?? eb
            let tempDeltaBinding = tempDeltaBuf ?? eb
            let rainDeltaBinding = rainDeltaBuf ?? eb
            let regionBinding = regionBuf ?? rb
            let uniforms = TerrainComputeUniforms(
                gridW: UInt32(fieldW),
                gridH: UInt32(fieldH),
                outW: UInt32(outTex.width),
                outH: UInt32(outTex.height),
                styleIndex: activeStyleIndex,
                showContours: showContours ? 1 : 0,
                showPolitical: showPoliticalTint ? 1 : 0,
                hasEditDelta: hasDelta,
                shadowStrength: max(0.0, min(2.0, shadowSoftness / 3.0)),
                sunDirX: -cos(sunAngleRad),
                sunDirY: -sin(sunAngleRad),
                paperR: paperColorRGB.x,
                paperG: paperColorRGB.y,
                paperB: paperColorRGB.z,
                editorMode: editorThematicMode,
                hasTempDelta: tempDeltaBuf != nil ? 1 : 0,
                hasRainDelta: rainDeltaBuf != nil ? 1 : 0,
                hasRegionBuf: regionBuf != nil ? 1 : 0
            )
            computeKernel.dispatch2D(
                commandBuffer: pass.commandBuffer,
                width: outTex.width,
                height: outTex.height,
                buffers: [eb, wb, bb, cb, rb, deltaBinding, tempBinding, rainBinding, tempDeltaBinding, rainDeltaBinding, regionBinding],
                uniforms: uniforms,
                textures: [outTex]
            )
            isTerrainDirty = false
        }

        let dynamicActive = (editorThematicMode == 0 && !hideVectorOverlay && chromeOverlayTexture != nil && stageInnerRect.width > 80 && stageInnerRect.height > 80)
        let frameBox = dynamicActive ? computeFrameBox(camera: camera, stageInnerRect: stageInnerRect) : .zero
        activeFrameBoxPt = frameBox

        let detailValid: Bool = {
            guard detailOverlayTexture != nil, !hideVectorOverlay, detailBakedZoom > 0.01 else { return false }
            let ratio = camera.zoom / detailBakedZoom
            return ratio > 0.35 && ratio < 3.0
        }()

        let vpUniforms = ViewportUniforms(
            viewportPt: SIMD2<Float>(Float(viewportPt.width), Float(viewportPt.height)),
            camOriginPt: SIMD2<Float>(Float(camera.originWorldPt.x), Float(camera.originWorldPt.y)),
            sheetSizePt: SIMD2<Float>(Float(sheetWidthPt), Float(sheetHeightPt)),
            brushCenterPt: brushRingScreenPt,
            camZoom: camera.zoom,
            isLightMode: isLightMode ? 1.0 : 0.0,
            hasTerrainTex: (terrainTexture != nil) ? 1.0 : 0.0,
            hasVectorTex: (vectorTexture != nil && !hideVectorOverlay) ? 1.0 : 0.0,
            useHybrid: ((useHybridMetalTerrain || editorThematicMode > 0) && terrainTexture != nil) ? 1.0 : 0.0,
            brushRadiusPt: brushRadiusScreenPt,
            hasDetailTex: detailValid ? 1.0 : 0.0,
            hasLabelsTex: (dynamicActive && labelsOverlayTexture != nil && labelsWorldRect.z > 0.001) ? 1.0 : 0.0,
            hasChromeTex: dynamicActive ? 1.0 : 0.0,
            useDynamicFrame: dynamicActive ? 1.0 : 0.0,
            chromeRimPt: chromeBakedRimPt,
            mapSubRectNorm: mapMarginNorm,
            paperRGB: SIMD4<Float>(paperColorRGB.x, paperColorRGB.y, paperColorRGB.z, 1.0),
            frameBoxPt: SIMD4<Float>(Float(frameBox.minX), Float(frameBox.minY), Float(frameBox.width), Float(frameBox.height)),
            detailWorldRect: detailWorldRect,
            labelsWorldRect: labelsWorldRect
        )

        return viewportEffect.encode(
            into: pass,
            rectPt: nil,
            uniforms: vpUniforms,
            textures: [
                terrainTexture ?? fallbackTransparentTex,
                vectorTexture ?? fallbackTransparentTex,
                detailOverlayTexture ?? fallbackTransparentTex,
                labelsOverlayTexture ?? fallbackTransparentTex,
                chromeOverlayTexture ?? fallbackTransparentTex,
            ]
        )
    }

    private func makeSharedBuffer(_ data: Data) -> MTLBuffer? {
        guard !data.isEmpty else { return nil }
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: data.count, options: .storageModeShared)
        }
    }

    public static func styleIndex(for id: String) -> Int32 {
        switch id {
        case "physical": return 0
        case "fantasy": return 1
        case "nautical": return 2
        case "teyvat": return 3
        case "ink": return 4
        case "yutu": return 5
        case "topo": return 6
        case "political": return 7
        case "strategy": return 8
        default: return 0
        }
    }

    // MARK: - MSL Shaders

    private static let terrainComputeMSL = """
    struct TerrainComputeUniforms {
        uint gridW;
        uint gridH;
        uint outW;
        uint outH;
        int styleIndex;
        int showContours;
        int showPolitical;
        int hasEditDelta;
        float shadowStrength;
        float sunDirX;
        float sunDirY;
        float paperR;
        float paperG;
        float paperB;
        int editorMode;
        int hasTempDelta;
        int hasRainDelta;
        int hasRegionBuf;
        int _pad0;
    };

    inline float zkHash21(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }

    inline float zkValueNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float a = zkHash21(i);
        float b = zkHash21(i + float2(1.0, 0.0));
        float c = zkHash21(i + float2(0.0, 1.0));
        float d = zkHash21(i + float2(1.0, 1.0));
        return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
    }

    inline float sampleElev(device const float* elev, device const float* delta, int hasDelta, float fx, float fy, uint W, uint H) {
        float cx = clamp(fx, 0.0, float(W - 1));
        float cy = clamp(fy, 0.0, float(H - 1));
        uint x0 = min(uint(floor(cx)), W - 1);
        uint y0 = min(uint(floor(cy)), H - 1);
        uint x1 = min(x0 + 1, W - 1);
        uint y1 = min(y0 + 1, H - 1);
        float tx = cx - float(x0);
        float ty = cy - float(y0);
        float v00 = elev[y0 * W + x0] + (hasDelta != 0 ? delta[y0 * W + x0] : 0.0);
        float v10 = elev[y0 * W + x1] + (hasDelta != 0 ? delta[y0 * W + x1] : 0.0);
        float v01 = elev[y1 * W + x0] + (hasDelta != 0 ? delta[y1 * W + x0] : 0.0);
        float v11 = elev[y1 * W + x1] + (hasDelta != 0 ? delta[y1 * W + x1] : 0.0);
        return mix(mix(v00, v10, tx), mix(v01, v11, tx), ty);
    }

    inline float sampleBilinear(device const float* arr, float fx, float fy, uint W, uint H) {
        float cx = clamp(fx, 0.0, float(W - 1));
        float cy = clamp(fy, 0.0, float(H - 1));
        uint x0 = min(uint(floor(cx)), W - 1);
        uint y0 = min(uint(floor(cy)), H - 1);
        uint x1 = min(x0 + 1, W - 1);
        uint y1 = min(y0 + 1, H - 1);
        float tx = cx - float(x0);
        float ty = cy - float(y0);
        return mix(mix(arr[y0 * W + x0], arr[y0 * W + x1], tx), mix(arr[y1 * W + x0], arr[y1 * W + x1], tx), ty);
    }

    inline float3 physicalBiomeColor(uint biome, float elev) {
        switch (biome) {
            case 2:  return float3(0.92, 0.94, 0.96);
            case 3:  return float3(0.76, 0.78, 0.72);
            case 4:  return float3(0.56, 0.67, 0.56);
            case 5:  return float3(0.64, 0.75, 0.57);
            case 6:  return float3(0.51, 0.68, 0.52);
            case 7:  return float3(0.78, 0.83, 0.64);
            case 8:  return float3(0.81, 0.78, 0.62);
            case 9:  return float3(0.84, 0.79, 0.67);
            case 10: return float3(0.90, 0.82, 0.63);
            case 11: return float3(0.83, 0.81, 0.58);
            case 12: return float3(0.61, 0.74, 0.50);
            case 13: return float3(0.46, 0.66, 0.46);
            case 14: return mix(float3(0.76, 0.71, 0.65), float3(0.94, 0.94, 0.95), clamp((elev - 2.4) / 2.2, 0.0, 1.0));
            case 15: return float3(0.89, 0.85, 0.71);
            case 16: return float3(0.62, 0.72, 0.64);
            case 17: return float3(0.90, 0.89, 0.85);
            default: return float3(0.76, 0.81, 0.64);
        }
    }

    inline float3 sampleSmoothBiomeColor(device const uchar* biome, float fx, float fy, uint W, uint H, float elev) {
        float cx = clamp(fx, 0.0, float(W - 1));
        float cy = clamp(fy, 0.0, float(H - 1));
        uint x0 = min(uint(floor(cx)), W - 1);
        uint y0 = min(uint(floor(cy)), H - 1);
        uint x1 = min(x0 + 1, W - 1);
        uint y1 = min(y0 + 1, H - 1);
        float tx = cx - float(x0);
        float ty = cy - float(y0);
        uint b00 = uint(biome[y0 * W + x0]);
        uint b10 = uint(biome[y0 * W + x1]);
        uint b01 = uint(biome[y1 * W + x0]);
        uint b11 = uint(biome[y1 * W + x1]);
        float w00 = (b00 > 1) ? (1.0 - tx) * (1.0 - ty) : 0.0;
        float w10 = (b10 > 1) ? tx * (1.0 - ty) : 0.0;
        float w01 = (b01 > 1) ? (1.0 - tx) * ty : 0.0;
        float w11 = (b11 > 1) ? tx * ty : 0.0;
        float wSum = w00 + w10 + w01 + w11;
        if (wSum < 0.001) return physicalBiomeColor(7, elev);
        return (physicalBiomeColor(b00, elev) * w00 +
                physicalBiomeColor(b10, elev) * w10 +
                physicalBiomeColor(b01, elev) * w01 +
                physicalBiomeColor(b11, elev) * w11) / wSum;
    }

    inline float3 realmColor(int r) {
        constexpr float3 kPal[8] = {
            float3(0.83, 0.56, 0.52), float3(0.56, 0.73, 0.82),
            float3(0.66, 0.79, 0.58), float3(0.86, 0.76, 0.52),
            float3(0.74, 0.61, 0.79), float3(0.85, 0.66, 0.50),
            float3(0.56, 0.78, 0.73), float3(0.82, 0.62, 0.70)
        };
        return kPal[uint(r) % 8];
    }

    inline float3 evalElevRamp(float v) {
        constexpr float stops[13] = { -5.0, -3.0, -1.0, -0.2, 0.0, 0.001, 0.25, 0.6, 1.2, 2.0, 3.0, 4.0, 5.5 };
        constexpr float3 cols[13] = {
            float3(8,28,58)/255.0, float3(16,50,90)/255.0, float3(34,88,130)/255.0, float3(70,130,170)/255.0,
            float3(110,165,195)/255.0, float3(92,140,82)/255.0, float3(132,166,94)/255.0, float3(196,190,116)/255.0,
            float3(206,160,96)/255.0, float3(170,118,78)/255.0, float3(142,110,96)/255.0, float3(214,208,200)/255.0,
            float3(250,250,252)/255.0
        };
        if (v <= stops[0]) return cols[0];
        for (int i = 1; i < 13; i++) {
            if (v <= stops[i]) return mix(cols[i-1], cols[i], (v - stops[i-1]) / max(0.0001, stops[i] - stops[i-1]));
        }
        return cols[12];
    }

    inline float3 evalTempRamp(float v) {
        constexpr float stops[9] = { -35, -20, -8, 0, 8, 15, 22, 30, 38 };
        constexpr float3 cols[9] = {
            float3(70,40,120)/255.0, float3(60,90,190)/255.0, float3(110,170,230)/255.0, float3(215,235,245)/255.0,
            float3(180,220,150)/255.0, float3(245,225,110)/255.0, float3(245,160,70)/255.0, float3(205,60,45)/255.0,
            float3(130,20,40)/255.0
        };
        if (v <= stops[0]) return cols[0];
        for (int i = 1; i < 9; i++) {
            if (v <= stops[i]) return mix(cols[i-1], cols[i], (v - stops[i-1]) / max(0.0001, stops[i] - stops[i-1]));
        }
        return cols[8];
    }

    inline float3 evalRainRamp(float v) {
        constexpr float stops[8] = { 0, 150, 400, 800, 1300, 2000, 3000, 4500 };
        constexpr float3 cols[8] = {
            float3(140,95,55)/255.0, float3(205,165,100)/255.0, float3(225,215,140)/255.0, float3(170,205,120)/255.0,
            float3(95,170,105)/255.0, float3(45,135,120)/255.0, float3(35,90,150)/255.0, float3(45,50,130)/255.0
        };
        if (v <= stops[0]) return cols[0];
        for (int i = 1; i < 8; i++) {
            if (v <= stops[i]) return mix(cols[i-1], cols[i], (v - stops[i-1]) / max(0.0001, stops[i] - stops[i-1]));
        }
        return cols[7];
    }

    inline float3 editorRegionColor(int r) {
        constexpr float3 kReg[8] = {
            float3(230,120,90)/255.0, float3(90,160,230)/255.0, float3(120,200,110)/255.0, float3(230,190,80)/255.0,
            float3(180,120,220)/255.0, float3(80,200,190)/255.0, float3(230,110,170)/255.0, float3(160,170,90)/255.0
        };
        return kReg[uint(r) % 8];
    }

    kernel void storykitTerrainReliefKernel(
        device const float* elevation [[buffer(0)]],
        device const float* water     [[buffer(1)]],
        device const uchar* biome     [[buffer(2)]],
        device const float* coastDist [[buffer(3)]],
        device const short* realm     [[buffer(4)]],
        device const float* editDelta [[buffer(5)]],
        device const float* tempArr   [[buffer(6)]],
        device const float* rainArr   [[buffer(7)]],
        device const float* tempDelta [[buffer(8)]],
        device const float* rainDelta [[buffer(9)]],
        device const short* regionArr [[buffer(10)]],
        constant TerrainComputeUniforms& u [[buffer(11)]],
        texture2d<float, access::write> outTex [[texture(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= u.outW || gid.y >= u.outH) return;

        float fx = (float(gid.x) + 0.5) * float(u.gridW) / float(u.outW) - 0.5;
        float fy = (float(gid.y) + 0.5) * float(u.gridH) / float(u.outH) - 0.5;

        float e  = sampleElev(elevation, editDelta, u.hasEditDelta, fx, fy, u.gridW, u.gridH);
        float eL = sampleElev(elevation, editDelta, u.hasEditDelta, fx - 0.85, fy, u.gridW, u.gridH);
        float eR = sampleElev(elevation, editDelta, u.hasEditDelta, fx + 0.85, fy, u.gridW, u.gridH);
        float eU = sampleElev(elevation, editDelta, u.hasEditDelta, fx, fy - 0.85, u.gridW, u.gridH);
        float eD = sampleElev(elevation, editDelta, u.hasEditDelta, fx, fy + 0.85, u.gridW, u.gridH);
        float cd = sampleBilinear(coastDist, fx, fy, u.gridW, u.gridH);

        uint ix = min(uint(max(0.0, round(fx))), u.gridW - 1);
        uint iy = min(uint(max(0.0, round(fy))), u.gridH - 1);
        uint idx = iy * u.gridW + ix;
        uint b = uint(biome[idx]);
        float wVal = water[idx];
        bool isLake = (u.hasEditDelta == 0) && ((b == 1) || (isfinite(wVal) && wVal > 0.0001 && e > 0.0));
        bool isOcean = (e <= 0.0);

        float dx = (eR - eL) * 10.5;
        float dy = (eD - eU) * 10.5;
        float3 nrm = normalize(float3(-dx, -dy, 1.0));
        float3 sun = normalize(float3(u.sunDirX, u.sunDirY, 0.72));
        float lambert = clamp(dot(nrm, sun), 0.0, 1.0);
        float slope = clamp(length(float2(dx, dy)) * 0.45, 0.0, 1.0);
        float shade = (lambert - 0.58) * u.shadowStrength;

        float3 paper = float3(u.paperR, u.paperG, u.paperB);
        float3 col = paper;

        // Cartographer Editor Thematic Base Layers (modes 2..6)
        if (u.editorMode == 2) {
            // Elevation + Contours
            col = evalElevRamp(e);
            col *= (1.0 + shade * 0.28);
            float stepKm = (e > 0.0) ? 0.5 : 1.0;
            float scaledE = e / stepKm;
            float distL = abs(fract(scaledE + 0.5) - 0.5);
            float grad = max(0.001, length(float2(eR - eL, eD - eU)) / stepKm);
            float isoA = 1.0 - smoothstep(0.0, grad * 0.9, distL);
            col = mix(col, (e > 0.0) ? float3(0.15, 0.12, 0.08) : float3(0.75, 0.88, 0.98), isoA * 0.34);
            float cEdge = 1.0 - smoothstep(0.0, 0.65, abs(e) * 18.0);
            col = mix(col, float3(0.05, 0.08, 0.12), cEdge * 0.72);
            outTex.write(float4(clamp(col, 0.0, 1.0), 1.0), gid);
            return;
        } else if (u.editorMode == 3) {
            // Temperature Ramp + 5°C Isotherms
            float tVal = sampleBilinear(tempArr, fx, fy, u.gridW, u.gridH) + (u.hasTempDelta != 0 ? sampleBilinear(tempDelta, fx, fy, u.gridW, u.gridH) : 0.0);
            float tR = sampleBilinear(tempArr, fx + 0.85, fy, u.gridW, u.gridH);
            float tD = sampleBilinear(tempArr, fx, fy + 0.85, u.gridW, u.gridH);
            col = evalTempRamp(tVal);
            if (isOcean) col = mix(col, float3(0.12, 0.18, 0.26), 0.35);
            else col *= (1.0 + shade * 0.18);
            float scaledT = tVal / 5.0;
            float distT = abs(fract(scaledT + 0.5) - 0.5);
            float gradT = max(0.002, length(float2(tR - tVal, tD - tVal)) / 5.0);
            float isoT = 1.0 - smoothstep(0.0, gradT * 1.1, distT);
            col = mix(col, float3(0.08, 0.08, 0.12), isoT * 0.26);
            float cEdge = 1.0 - smoothstep(0.0, 0.65, abs(e) * 18.0);
            col = mix(col, float3(0.08, 0.08, 0.10), cEdge * 0.65);
            outTex.write(float4(clamp(col, 0.0, 1.0), 1.0), gid);
            return;
        } else if (u.editorMode == 4) {
            // Precipitation Ramp + Isohyets
            float rBase = sampleBilinear(rainArr, fx, fy, u.gridW, u.gridH);
            float rMul = (u.hasRainDelta != 0) ? exp(sampleBilinear(rainDelta, fx, fy, u.gridW, u.gridH)) : 1.0;
            float rVal = rBase * rMul;
            col = evalRainRamp(rVal);
            if (isOcean) col = mix(col, float3(0.12, 0.20, 0.30), 0.45);
            else col *= (1.0 + shade * 0.18);
            float cEdge = 1.0 - smoothstep(0.0, 0.65, abs(e) * 18.0);
            col = mix(col, float3(0.08, 0.08, 0.10), cEdge * 0.65);
            outTex.write(float4(clamp(col, 0.0, 1.0), 1.0), gid);
            return;
        } else if (u.editorMode == 5) {
            // Continents Overlay (8-color REGION_COLORS on relief)
            col = isOcean ? mix(float3(0.18, 0.28, 0.38), float3(0.10, 0.18, 0.28), clamp(-e / 4.0, 0.0, 1.0))
                          : (physicalBiomeColor(b == 0 ? 7 : b, e) * (1.0 + shade * 0.25));
            if (!isOcean && u.hasRegionBuf != 0) {
                int rg = int(regionArr[idx]);
                if (rg >= 0) {
                    col = mix(col, editorRegionColor(rg), 0.52);
                }
            }
            float cEdge = 1.0 - smoothstep(0.0, 0.65, abs(e) * 18.0);
            col = mix(col, float3(0.05, 0.08, 0.12), cEdge * 0.68);
            outTex.write(float4(clamp(col, 0.0, 1.0), 1.0), gid);
            return;
        } else if (u.editorMode == 6) {
            // Sketch Mask
            col = isOcean ? float3(0.15, 0.29, 0.44) : float3(0.45, 0.63, 0.41);
            if (!isOcean && e > 1.2) col = mix(col, float3(0.76, 0.62, 0.44), clamp((e - 1.2) / 2.2, 0.0, 1.0));
            float cEdge = 1.0 - smoothstep(0.0, 0.65, abs(e) * 18.0);
            col = mix(col, float3(0.06, 0.10, 0.14), cEdge * 0.72);
            outTex.write(float4(clamp(col, 0.0, 1.0), 1.0), gid);
            return;
        }

        if (isOcean || isLake) {
            float depth = isLake ? 0.25 : clamp(-e / 3.8, 0.0, 1.0);
            float shore = exp(-abs(cd) * 0.14);
            if (u.styleIndex == 1) {
                col = mix(float3(0.84, 0.80, 0.71), float3(0.74, 0.70, 0.61), depth);
                col = mix(col, float3(0.91, 0.87, 0.78), shore * 0.35);
            } else if (u.styleIndex == 2) {
                col = mix(float3(0.87, 0.91, 0.91), float3(0.71, 0.81, 0.85), depth);
                col = mix(col, float3(0.95, 0.97, 0.96), shore * 0.45);
            } else if (u.styleIndex == 3) {
                col = mix(float3(0.24, 0.45, 0.56), float3(0.14, 0.29, 0.40), depth);
                col = mix(col, float3(0.41, 0.65, 0.72), shore * 0.42);
            } else if (u.styleIndex == 4) {
                col = mix(float3(0.92, 0.90, 0.85), float3(0.82, 0.80, 0.76), depth * 0.7);
                col = mix(col, paper, shore * 0.45);
            } else if (u.styleIndex == 5) {
                col = mix(float3(0.88, 0.83, 0.72), float3(0.80, 0.74, 0.62), depth * 0.65);
            } else if (u.styleIndex == 6) {
                col = mix(float3(0.82, 0.90, 0.94), float3(0.64, 0.79, 0.88), depth);
            } else if (u.styleIndex == 8) {
                col = mix(float3(0.21, 0.27, 0.34), float3(0.14, 0.19, 0.25), depth);
            } else {
                col = mix(float3(0.78, 0.87, 0.92), float3(0.49, 0.68, 0.80), pow(depth, 0.78));
                col = mix(col, float3(0.88, 0.94, 0.96), shore * 0.40);
            }
            if (!isLake && cd < 0.0 && cd > -18.0 && u.hasEditDelta == 0) {
                float ripple = smoothstep(0.92, 0.99, sin(-cd * 1.45));
                col = mix(col, col * 0.93, ripple * 0.45 * exp(cd * 0.11));
            }
        } else {
            float3 baseLand = sampleSmoothBiomeColor(biome, fx, fy, u.gridW, u.gridH, e);
            if (u.styleIndex == 1) {
                baseLand = mix(float3(0.91, 0.85, 0.73), float3(0.78, 0.69, 0.55), clamp(e / 3.2, 0.0, 1.0));
            } else if (u.styleIndex == 2) {
                baseLand = mix(float3(0.93, 0.90, 0.82), float3(0.82, 0.78, 0.68), clamp(e / 3.0, 0.0, 1.0));
            } else if (u.styleIndex == 3) {
                baseLand = mix(float3(0.42, 0.56, 0.38), float3(0.76, 0.69, 0.54), clamp(e / 2.6, 0.0, 1.0));
            } else if (u.styleIndex == 4) {
                float inkTone = clamp(0.93 - e * 0.14 - slope * 0.25, 0.32, 0.95);
                baseLand = float3(inkTone, inkTone * 0.98, inkTone * 0.94);
            } else if (u.styleIndex == 5) {
                baseLand = mix(float3(0.92, 0.87, 0.75), float3(0.72, 0.66, 0.52), clamp(e / 2.8, 0.0, 1.0));
            } else if (u.styleIndex == 6) {
                baseLand = mix(float3(0.95, 0.94, 0.89), float3(0.84, 0.77, 0.67), clamp(e / 3.4, 0.0, 1.0));
            } else if (u.styleIndex == 8) {
                baseLand = mix(float3(0.32, 0.37, 0.33), float3(0.46, 0.45, 0.40), clamp(e / 3.2, 0.0, 1.0));
            }

            if (u.showPolitical != 0 || u.styleIndex == 7) {
                int rId = int(realm[idx]);
                if (rId >= 0) {
                    float alpha = (u.styleIndex == 7) ? 0.58 : 0.36;
                    baseLand = mix(baseLand, realmColor(rId), alpha);
                }
            }

            float3 litTint = (shade > 0.0) ? float3(1.04, 1.02, 0.94) : float3(0.84, 0.88, 0.96);
            col = baseLand * mix(float3(1.0), litTint, clamp(abs(shade) * 1.15, 0.0, 0.65));
            col *= (1.0 + shade * 0.34);

            if (u.showContours != 0) {
                float stepKm = (u.styleIndex == 6) ? 0.28 : 0.55;
                float scaledE = e / stepKm;
                float distToLine = abs(fract(scaledE + 0.5) - 0.5);
                float grad = max(0.001, length(float2(eR - eL, eD - eU)) / stepKm);
                float lineAlpha = 1.0 - smoothstep(0.0, grad * 0.95, distToLine);
                float strength = (u.styleIndex == 6) ? 0.36 : 0.14;
                col = mix(col, col * 0.55, lineAlpha * strength);
            }
        }

        // Dynamic coastline highlight (uses live elevation when brush editing!)
        float coastDistVal = (u.hasEditDelta != 0) ? abs(e) * 18.0 : abs(cd);
        float coastEdge = 1.0 - smoothstep(0.0, 0.65, coastDistVal);
        if (coastEdge > 0.01) {
            float3 coastInk = (u.styleIndex == 3 || u.styleIndex == 8) ? float3(0.08, 0.13, 0.18) : float3(0.24, 0.26, 0.28);
            col = mix(col, coastInk, coastEdge * 0.42);
        }

        if (u.styleIndex != 3 && u.styleIndex != 8) {
            float2 uv = float2(gid);
            float fine = zkHash21(uv * 0.75) - 0.5;
            float blot = zkValueNoise(uv * 0.015) - 0.5;
            col += fine * 0.022 + blot * 0.030;
        }

        col = select(float3(0.5), clamp(col, 0.0, 1.0), isfinite(col));
        outTex.write(float4(col, 1.0), gid);
    }
    """

    private static let viewportFragmentMSL = """
    struct ViewportUniforms {
        float2 viewportPt;
        float2 camOriginPt;
        float2 sheetSizePt;
        float2 brushCenterPt;
        float camZoom;
        float isLightMode;
        float hasTerrainTex;
        float hasVectorTex;
        float useHybrid;
        float brushRadiusPt;
        float hasDetailTex;
        float hasLabelsTex;
        float hasChromeTex;
        float useDynamicFrame;
        float chromeRimPt;
        float _pad0;
        float4 mapSubRectNorm;
        float4 paperRGB;
        float4 frameBoxPt;
        float4 detailWorldRect;
        float4 labelsWorldRect;
    };

    inline float sdRoundedBox(float2 p, float2 b, float r) {
        float2 q = abs(p) - b + r;
        return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
    }

    fragment float4 storykitMapViewportFragment(
        ZeroKitEffectVertexOut in [[stage_in]],
        constant ViewportUniforms& u [[buffer(0)]],
        texture2d<float> terrainTex [[texture(0)]],
        texture2d<float> vectorTex  [[texture(1)]],
        texture2d<float> detailTex  [[texture(2)]],
        texture2d<float> labelsTex  [[texture(3)]],
        texture2d<float> chromeTex  [[texture(4)]]
    ) {
        constexpr sampler linearSamp(filter::linear, mag_filter::linear, min_filter::linear, address::clamp_to_edge);

        float2 screenPt = in.uv * u.viewportPt;
        float2 centeredUV = in.uv - 0.5;
        float vig = 1.0 - dot(centeredUV, centeredUV) * 0.42;
        float3 deskDark  = float3(0.075, 0.082, 0.098) * vig;
        float3 deskLight = float3(0.875, 0.872, 0.858) * (0.94 + 0.06 * vig);
        float3 col = mix(deskDark, deskLight, u.isLightMode);

        float2 gridCell = abs(fract(screenPt / 24.0) - 0.5);
        float dotMask = smoothstep(0.07, 0.02, length(gridCell));
        col += (u.isLightMode > 0.5 ? -0.025 : 0.022) * dotMask;

        float zoom = max(0.05, u.camZoom);
        float2 worldPt = u.camOriginPt + screenPt / zoom;
        float2 sheetUV = worldPt / max(float2(1.0), u.sheetSizePt);

        if (u.useDynamicFrame > 0.5) {
            float rim = max(0.0, u.chromeRimPt);
            float2 outerOrigin = u.frameBoxPt.xy - float2(rim);
            float2 outerSize = u.frameBoxPt.zw + float2(rim * 2.0);
            float2 outerHalf = outerSize * 0.5;
            float2 relOuter = screenPt - (outerOrigin + outerHalf);
            float shadowDist = sdRoundedBox(relOuter - float2(0.0, 10.0), outerHalf, 4.0);
            float shadowAlpha = exp(-max(0.0, shadowDist) * 0.042) * (u.isLightMode > 0.5 ? 0.22 : 0.52);
            col *= (1.0 - shadowAlpha);

            bool inFrame = (screenPt.x >= u.frameBoxPt.x && screenPt.x <= u.frameBoxPt.x + u.frameBoxPt.z &&
                            screenPt.y >= u.frameBoxPt.y && screenPt.y <= u.frameBoxPt.y + u.frameBoxPt.w);
            if (inFrame) {
                float3 sheetCol = u.paperRGB.rgb;
                float2 mapUV = (sheetUV - u.mapSubRectNorm.xy) / max(float2(0.0001), u.mapSubRectNorm.zw);
                bool inMap = (mapUV.x >= 0.0 && mapUV.x <= 1.0 && mapUV.y >= 0.0 && mapUV.y <= 1.0);
                if (inMap) {
                    if (u.useHybrid > 0.5 && u.hasTerrainTex > 0.5) {
                        sheetCol = terrainTex.sample(linearSamp, mapUV).rgb;
                    }
                    bool usedDetail = false;
                    if (u.hasDetailTex > 0.5) {
                        float2 detailUV = (worldPt - u.detailWorldRect.xy) / max(float2(0.0001), u.detailWorldRect.zw);
                        if (detailUV.x >= 0.0 && detailUV.x <= 1.0 && detailUV.y >= 0.0 && detailUV.y <= 1.0) {
                            float4 dSample = detailTex.sample(linearSamp, detailUV);
                            sheetCol = dSample.rgb + sheetCol * (1.0 - dSample.a);
                            usedDetail = true;
                        }
                    }
                    if (!usedDetail && u.hasVectorTex > 0.5) {
                        float4 vSample = vectorTex.sample(linearSamp, sheetUV);
                        sheetCol = vSample.rgb + sheetCol * (1.0 - vSample.a);
                    }
                    // World-locked 120Hz label reprojection: labels move/scale pixel-locked to coastlines on every frame!
                    if (u.hasLabelsTex > 0.5) {
                        float2 labelUV = (worldPt - u.labelsWorldRect.xy) / max(float2(0.0001), u.labelsWorldRect.zw);
                        if (labelUV.x >= 0.0 && labelUV.x <= 1.0 && labelUV.y >= 0.0 && labelUV.y <= 1.0) {
                            float4 lSample = labelsTex.sample(linearSamp, labelUV);
                            sheetCol = lSample.rgb + sheetCol * (1.0 - lSample.a);
                        }
                    }
                }
                col = sheetCol;
            }

            if (u.hasChromeTex > 0.5) {
                float cPad = max(0.0, u.chromeRimPt) + 2.0;
                float2 cOrigin = u.frameBoxPt.xy - float2(cPad);
                float2 cSize = max(float2(1.0), u.frameBoxPt.zw + float2(cPad * 2.0));
                float2 cUV = (screenPt - cOrigin) / cSize;
                if (cUV.x >= 0.0 && cUV.x <= 1.0 && cUV.y >= 0.0 && cUV.y <= 1.0) {
                    float4 cl = chromeTex.sample(linearSamp, cUV);
                    col = cl.rgb + col * (1.0 - cl.a);
                }
            }
        } else {
            float2 halfSize = u.sheetSizePt * 0.5;
            float2 relSheet = worldPt - halfSize;
            float shadowDist = sdRoundedBox(relSheet - float2(0.0, 10.0 / zoom), halfSize, 4.0 / zoom);
            float shadowAlpha = exp(-max(0.0, shadowDist) * zoom * 0.042) * (u.isLightMode > 0.5 ? 0.22 : 0.52);
            col *= (1.0 - shadowAlpha);

            if (sheetUV.x >= 0.0 && sheetUV.x <= 1.0 && sheetUV.y >= 0.0 && sheetUV.y <= 1.0) {
                float3 sheetCol = u.paperRGB.rgb;
                if (u.useHybrid > 0.5 && u.hasTerrainTex > 0.5) {
                    float2 mapUV = (sheetUV - u.mapSubRectNorm.xy) / max(float2(0.0001), u.mapSubRectNorm.zw);
                    if (mapUV.x >= 0.0 && mapUV.x <= 1.0 && mapUV.y >= 0.0 && mapUV.y <= 1.0) {
                        sheetCol = terrainTex.sample(linearSamp, mapUV).rgb;
                    }
                }
                if (u.hasVectorTex > 0.5) {
                    float4 vSample = vectorTex.sample(linearSamp, sheetUV);
                    sheetCol = vSample.rgb + sheetCol * (1.0 - vSample.a);
                }
                col = sheetCol;
            }
        }

        // Crisp Metal brush preview ring when terrain brush is active
        if (u.brushRadiusPt > 2.0) {
            float d = abs(length(screenPt - u.brushCenterPt) - u.brushRadiusPt);
            float ring = 1.0 - smoothstep(0.6, 2.0, d);
            col = mix(col, float3(0.24, 0.56, 1.0), ring * 0.85);
        }

        col = select(float3(0.08), clamp(col, 0.0, 1.0), isfinite(col));
        return float4(col, 1.0);
    }
    """
}

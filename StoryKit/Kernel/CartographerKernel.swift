import CoreGraphics
import CoreText
import Darwin
import Foundation
import JavaScriptCore
import QuartzCore
import zlib
import simd

public enum CartographerKernelError: Error, LocalizedError {
    case bundleNotFound
    case bootFailed(String)
    case jsException(String)
    case invalidPayload(String)

    public var errorDescription: String? {
        switch self {
        case .bundleNotFound: return "cartographer-kernel.js not found in app resources."
        case .bootFailed(let msg): return "Cartographer kernel failed to boot: \(msg)"
        case .jsException(let msg): return "JavaScriptCore exception: \(msg)"
        case .invalidPayload(let msg): return "Invalid kernel payload: \(msg)"
        }
    }
}

/// Thread-safe native Swift wrapper around the headless Cartographer engine running in a single
/// dedicated Apple `JavaScriptCore` virtual machine with zero-copy binary TypedArray transfer,
/// native gzip Earth asset loading, CoreText text measurement, and deterministic heap reclaim.
public final class CartographerKernel: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.steveshi.storykit.kernel", qos: .userInitiated)
    private var vm: JSVirtualMachine?
    private var context: JSContext?
    private var lastJSException: String?
    private var isInitialized = false
    private var disabledPluginIDs: [String] = []
    private let fontCacheLock = NSLock()
    private var ctFontCache: [String: CTFont] = [:]

    public init() {}

    // MARK: - Lifecycle

    public func boot(language: String = "zh") async throws -> KernelCatalog {
        try await runOnQueue {
            try self.ensureBootedLocked(language: language)
            return try self.readCatalogLocked()
        }
    }

    public func setLanguage(_ lang: String) async throws -> KernelCatalog {
        try await runOnQueue {
            try self.ensureBootedLocked(language: lang)
            _ = try self.callKernelLocked("setLang", args: [lang])
            return try self.readCatalogLocked()
        }
    }

    public func reconfigurePlugins(disabledIDs: [String], language: String) async throws -> KernelCatalog {
        try await runOnQueue {
            self.disabledPluginIDs = disabledIDs
            self.isInitialized = false
            self.context = nil
            self.vm = nil
            try self.ensureBootedLocked(language: language)
            return try self.readCatalogLocked()
        }
    }

    public func setFontPreset(_ id: String) async throws {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            _ = try self.callKernelLocked("setFontPreset", args: [id])
        }
    }

    public func getNamingChoices(settingId: String) async throws -> [NamedOption] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("getNamingChoicesJSON", args: [settingId])
            return try self.decodeJSON([NamedOption].self, from: str)
        }
    }

    // MARK: - World & Real Earth

    public func prepareEarth(res: String = "15m") async throws {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            _ = try self.callKernelPromiseVoidLocked("prepareEarth", args: [res])
            self.reclaimMemoryLocked()
        }
    }

    public func generateWorld(params: WorldParamsModel, terrainEdit: [Float]? = nil) async throws -> WorldSnapshot {
        let jsonData = try JSONEncoder().encode(params)
        let jsonStr = String(data: jsonData, encoding: .utf8) ?? "{}"
        return try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            var hasEdit = false
            if let edit = terrainEdit, !edit.isEmpty, let ctx = self.context {
                hasEdit = self.injectFloat32ArrayLocked(ctx: ctx, globalName: "__storykitTerrainEdit", values: edit)
            }
            let resultStr = try self.callKernelStringLocked("generateWorldJSON", args: [jsonStr, hasEdit])
            guard let data = resultStr.data(using: .utf8) else {
                throw CartographerKernelError.invalidPayload("World summary not UTF-8")
            }
            let summary = try JSONDecoder().decode(WorldSummary.self, from: data)
            let fields = try self.extractWorldFieldsLocked(width: summary.W, height: summary.H)
            self.reclaimMemoryLocked()
            return WorldSnapshot(summary: summary, fields: fields)
        }
    }

    public func rasterizeWorldVector(
        styleId: String,
        opts: AtlasOptsModel,
        scale: Int = 2,
        maxDimensionPx: Int = 2304,
        skipBaseMapFills: Bool,
        viewerMode: Bool = true
    ) async throws -> RasterizedMapPacket {
        let optsData = try JSONEncoder().encode(opts)
        let optsStr = String(data: optsData, encoding: .utf8) ?? "{}"
        return try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let packet: RasterizedMapPacket = try autoreleasepool {
                let metaStr = try self.callKernelPromiseStringLocked("buildWorldDisplayListBinary", args: [styleId, optsStr, scale, viewerMode])
                return try self.rasterizeCurrentBinaryLocked(
                    metaJSON: metaStr,
                    maxDimensionPx: maxDimensionPx,
                    skipBaseMapFills: skipBaseMapFills
                )
            }
            self.reclaimMemoryLocked()
            return packet
        }
    }

    public func exportWorldSVG(styleId: String, opts: AtlasOptsModel, scale: Int = 2) async throws -> String {
        let optsData = try JSONEncoder().encode(opts)
        let optsStr = String(data: optsData, encoding: .utf8) ?? "{}"
        return try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let svg = try self.callKernelPromiseStringLocked("exportWorldSVG", args: [styleId, optsStr, scale])
            self.reclaimMemoryLocked()
            return svg
        }
    }

    // MARK: - World P1.5 Edits, Climate, Continents, Areas, Places, Sketch & Probe

    public func applyClimateBrush(tool: String, gx: Double, gy: Double, radius: Double, strength: Double = 0.6) async throws {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            _ = try self.callKernelStringLocked("applyClimateBrushJSON", args: [tool, gx, gy, radius, strength])
        }
    }

    public func clearClimateEdits() async throws {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            _ = try self.callKernelLocked("clearClimateEdits", args: [])
        }
    }

    public func autoContinents(neck: Double = 10) async throws -> [WorldContinentInfo] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("autoContinentsJSON", args: [neck])
            return try self.decodeJSON([WorldContinentInfo].self, from: str)
        }
    }

    public func applyContinentBrush(tool: String, continentId: Int, gx: Double, gy: Double, radius: Double) async throws -> ContinentBrushResult {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("applyContinentBrushJSON", args: [tool, continentId, gx, gy, radius])
            return try self.decodeJSON(ContinentBrushResult.self, from: str)
        }
    }

    public func renameContinent(id: Int, name: String, zh: String, ja: String) async throws -> [WorldContinentInfo] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("renameContinentJSON", args: [id, name, zh, ja])
            return try self.decodeJSON([WorldContinentInfo].self, from: str)
        }
    }

    public func deleteContinent(id: Int) async throws -> [WorldContinentInfo] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("deleteContinentJSON", args: [id])
            return try self.decodeJSON([WorldContinentInfo].self, from: str)
        }
    }

    public func getWorldAreas() async throws -> [WorldAreaModel] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("getWorldAreasJSON", args: [])
            return try self.decodeJSON([WorldAreaModel].self, from: str)
        }
    }

    public func resetWorldAreas() async throws -> [WorldAreaModel] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("resetWorldAreasJSON", args: [])
            return try self.decodeJSON([WorldAreaModel].self, from: str)
        }
    }

    public func addWorldArea(kind: String, gx: Double, gy: Double) async throws -> [WorldAreaModel] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("addWorldAreaJSON", args: [kind, gx, gy])
            return try self.decodeJSON([WorldAreaModel].self, from: str)
        }
    }

    public func updateWorldArea(_ area: WorldAreaModel) async throws -> [WorldAreaModel] {
        let json = String(data: try JSONEncoder().encode(area), encoding: .utf8) ?? "{}"
        return try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("updateWorldAreaJSON", args: [json])
            return try self.decodeJSON([WorldAreaModel].self, from: str)
        }
    }

    public func deleteWorldArea(id: String) async throws -> [WorldAreaModel] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("deleteWorldAreaJSON", args: [id])
            return try self.decodeJSON([WorldAreaModel].self, from: str)
        }
    }

    public func addCustomPlace(name: String, kind: String, gx: Double, gy: Double) async throws -> WorldSummary {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("addCustomPlaceJSON", args: [name, kind, gx, gy])
            return try self.decodeJSON(WorldSummary.self, from: str)
        }
    }

    public func renamePlace(labelIndex: Int, name: String, zh: String, ja: String, kind: String) async throws -> WorldSummary {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("renamePlaceJSON", args: [labelIndex, name, zh, ja, kind])
            return try self.decodeJSON(WorldSummary.self, from: str)
        }
    }

    public func deletePlace(labelIndex: Int) async throws -> WorldSummary {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("deletePlaceJSON", args: [labelIndex])
            return try self.decodeJSON(WorldSummary.self, from: str)
        }
    }

    public func movePlace(labelIndex: Int, gx: Double, gy: Double) async throws -> WorldSummary {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("movePlaceJSON", args: [labelIndex, gx, gy])
            return try self.decodeJSON(WorldSummary.self, from: str)
        }
    }

    public func clearAllWorldEdits() async throws {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            _ = try self.callKernelStringLocked("clearAllWorldEditsJSON", args: [])
        }
    }

    public func extractWorldRegionsBuffer() async -> [Int16]? {
        (try? await runOnQueue {
            guard let ctx = self.context,
                  let buffers = ctx.objectForKeyedSubscript("__storykitWorldBuffers"),
                  !buffers.isUndefined,
                  let arr = buffers.objectForKeyedSubscript("regions"),
                  !arr.isUndefined, !arr.isNull else { return nil }
            var err: JSValueRef?
            let byteLen = JSObjectGetTypedArrayByteLength(ctx.jsGlobalContextRef, arr.jsValueRef, &err)
            guard err == nil, byteLen > 0,
                  let ptr = JSObjectGetTypedArrayBytesPtr(ctx.jsGlobalContextRef, arr.jsValueRef, &err),
                  err == nil else { return nil }
            let count = byteLen / MemoryLayout<Int16>.stride
            var out = [Int16](repeating: -1, count: count)
            out.withUnsafeMutableBytes { dst in
                if let base = dst.baseAddress { memcpy(base, ptr, byteLen) }
            }
            return out
        }) ?? nil
    }

    public func freezeWorldTerrain(_ freeze: Bool) async throws -> Bool {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("freezeWorldTerrainJSON", args: [freeze])
            struct FreezeResp: Codable { let frozen: Bool }
            return try self.decodeJSON(FreezeResp.self, from: str).frozen
        }
    }

    public func initWorldSketch(fromCurrent: Bool) async throws -> Bool {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("initWorldSketchJSON", args: [fromCurrent])
            struct SketchResp: Codable { let hasSketch: Bool }
            return try self.decodeJSON(SketchResp.self, from: str).hasSketch
        }
    }

    public func paintWorldSketch(tool: String, gx: Double, gy: Double, radius: Double, height: Double = 1.0, widthKm: Double = 140.0) async throws {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            _ = try self.callKernelStringLocked("paintWorldSketchJSON", args: [tool, gx, gy, radius, height, widthKm])
        }
    }

    public func clearWorldSketch() async throws {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            _ = try self.callKernelStringLocked("clearWorldSketchJSON", args: [])
        }
    }

    public func exportWorldEditsJSON() async throws -> String {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            return try self.callKernelStringLocked("exportWorldEditsJSON", args: [])
        }
    }

    public func importWorldEditsJSON(_ json: String) async throws {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            _ = try self.callKernelStringLocked("importWorldEditsJSON", args: [json])
        }
    }

    public func probeWorld(gx: Double, gy: Double) async throws -> ProbeCardModel {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("probeWorldJSON", args: [gx, gy])
            return try self.decodeJSON(ProbeCardModel.self, from: str)
        }
    }

    public func placeCard(labelIndex: Int) async throws -> PlaceCardModel {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("placeCardJSON", args: [labelIndex])
            return try self.decodeJSON(PlaceCardModel.self, from: str)
        }
    }

    // MARK: - Settlement

    public func generateSettlement(params: SettlementParamsModel) async throws -> SettlementSummary {
        let jsonData = try JSONEncoder().encode(params)
        let jsonStr = String(data: jsonData, encoding: .utf8) ?? "{}"
        return try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let resultStr = try self.callKernelStringLocked("generateSettlementJSON", args: [jsonStr])
            guard let data = resultStr.data(using: .utf8) else {
                throw CartographerKernelError.invalidPayload("Settlement summary not UTF-8")
            }
            let summary = try JSONDecoder().decode(SettlementSummary.self, from: data)
            self.reclaimMemoryLocked()
            return summary
        }
    }

    public func rasterizeSettlementVector(
        styleId: String,
        opts: SettlementOptsModel,
        maxDimensionPx: Int = 2304,
        viewerMode: Bool = true
    ) async throws -> RasterizedMapPacket {
        let optsData = try JSONEncoder().encode(opts)
        let optsStr = String(data: optsData, encoding: .utf8) ?? "{}"
        return try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let packet: RasterizedMapPacket = try autoreleasepool {
                let metaStr = try self.callKernelStringLocked("buildSettlementDisplayListBinary", args: [styleId, optsStr, viewerMode])
                return try self.rasterizeCurrentBinaryLocked(
                    metaJSON: metaStr,
                    maxDimensionPx: maxDimensionPx,
                    skipBaseMapFills: false
                )
            }
            self.reclaimMemoryLocked()
            return packet
        }
    }

    public func exportSettlementSVG(styleId: String, opts: SettlementOptsModel) async throws -> String {
        let optsData = try JSONEncoder().encode(opts)
        let optsStr = String(data: optsData, encoding: .utf8) ?? "{}"
        return try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let svg = try self.callKernelStringLocked("exportSettlementSVG", args: [styleId, optsStr])
            self.reclaimMemoryLocked()
            return svg
        }
    }

    // MARK: - Settlement P1.5 History, Probe & Regions

    public func initSettlementHistory() async throws -> SettlementHistoryInfo {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("initSettlementHistoryJSON", args: [])
            return try self.decodeJSON(SettlementHistoryInfo.self, from: str)
        }
    }

    public func seekSettlementHistory(pop: Int) async throws -> SettlementSummary {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("seekSettlementHistoryJSON", args: [pop])
            return try self.decodeJSON(SettlementSummary.self, from: str)
        }
    }

    public func probeSettlement(wx: Double, wy: Double) async throws -> ProbeCardModel {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("probeSettlementJSON", args: [wx, wy])
            return try self.decodeJSON(ProbeCardModel.self, from: str)
        }
    }

    public func resetSettlementRegions() async throws -> [SettlementRegionModel] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("resetSettlementRegionsJSON", args: [])
            return try self.decodeJSON([SettlementRegionModel].self, from: str)
        }
    }

    public func addSettlementRegion(wx: Double, wy: Double) async throws -> [SettlementRegionModel] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("addSettlementRegionJSON", args: [wx, wy])
            return try self.decodeJSON([SettlementRegionModel].self, from: str)
        }
    }

    public func updateSettlementRegion(_ region: SettlementRegionModel) async throws -> [SettlementRegionModel] {
        let json = String(data: try JSONEncoder().encode(region), encoding: .utf8) ?? "{}"
        return try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("updateSettlementRegionJSON", args: [json])
            return try self.decodeJSON([SettlementRegionModel].self, from: str)
        }
    }

    public func deleteSettlementRegion(id: String) async throws -> [SettlementRegionModel] {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("deleteSettlementRegionJSON", args: [id])
            return try self.decodeJSON([SettlementRegionModel].self, from: str)
        }
    }

    // MARK: - Village Growth Engine

    public func initGrow(params: GrowParamsModel) async throws -> GrowSummary {
        let jsonData = try JSONEncoder().encode(params)
        let jsonStr = String(data: jsonData, encoding: .utf8) ?? "{}"
        return try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let resultStr = try self.callKernelStringLocked("initGrowJSON", args: [jsonStr])
            guard let data = resultStr.data(using: .utf8) else {
                throw CartographerKernelError.invalidPayload("Grow summary not UTF-8")
            }
            let summary = try JSONDecoder().decode(GrowSummary.self, from: data)
            self.reclaimMemoryLocked()
            return summary
        }
    }

    public func stepGrow(steps: Int) async throws -> GrowSummary {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let resultStr = try self.callKernelStringLocked("stepGrowJSON", args: [steps])
            guard let data = resultStr.data(using: .utf8) else {
                throw CartographerKernelError.invalidPayload("Grow step summary not UTF-8")
            }
            return try JSONDecoder().decode(GrowSummary.self, from: data)
        }
    }

    public func rasterizeGrowVector(
        styleId: String,
        maxDimensionPx: Int = 2304,
        viewerMode: Bool = true
    ) async throws -> RasterizedMapPacket {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let packet: RasterizedMapPacket = try autoreleasepool {
                let metaStr = try self.callKernelStringLocked("buildGrowDisplayListBinary", args: [styleId, viewerMode])
                return try self.rasterizeCurrentBinaryLocked(
                    metaJSON: metaStr,
                    maxDimensionPx: maxDimensionPx,
                    skipBaseMapFills: false
                )
            }
            self.reclaimMemoryLocked()
            return packet
        }
    }

    // MARK: - Dynamic 2D Viewport LOD, Labels & Chrome

    private var viewportRenderTick: Int = 0

    public func renderViewportDetail(
        module: String,
        boxW: Double,
        boxH: Double,
        dpr: Double,
        ox: Double,
        oy: Double,
        k: Double,
        skipBaseFills: Bool
    ) async throws -> ViewportOverlayPacket {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let packet: ViewportOverlayPacket = try autoreleasepool {
                let metaStr = try self.callKernelStringLocked(
                    "renderViewportDetailBinary",
                    args: [module, boxW, boxH, dpr, ox, oy, k, skipBaseFills]
                )
                return try self.rasterizeCurrentViewportBinaryLocked(metaJSON: metaStr)
            }
            self.reclaimMemoryLocked()
            return packet
        }
    }

    public func renderViewportLabelsAndChrome(
        module: String,
        styleId: String,
        optsJSON: String,
        viewW: Double,
        viewH: Double,
        dpr: Double,
        ox: Double,
        oy: Double,
        k: Double,
        boxX: Double,
        boxY: Double,
        boxW: Double,
        boxH: Double,
        ornaments: Bool
    ) async throws -> ViewportDualOverlayPacket {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            return try autoreleasepool {
                let metaStr = try self.callKernelStringLocked(
                    "renderViewportLabelsAndChromeBinary",
                    args: [module, styleId, optsJSON, viewW, viewH, dpr, ox, oy, k, boxX, boxY, boxW, boxH, ornaments]
                )
                return try self.rasterizeCurrentDualViewportBinaryLocked(metaJSON: metaStr)
            }
        }
    }

    public func reclaimIdleMemory() async {
        try? await runOnQueue {
            self.reclaimMemoryLocked()
        }
    }

    public func exportGrowSVG(styleId: String) async throws -> String {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let svg = try self.callKernelStringLocked("exportGrowSVG", args: [styleId])
            self.reclaimMemoryLocked()
            return svg
        }
    }

    // MARK: - Grow P1.5 Manual Tools, Rush & Snapshots

    public func rushGrowToHorizon(maxSteps: Int = 400) async throws -> GrowSummary {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("rushGrowToHorizonJSON", args: [maxSteps])
            return try self.decodeJSON(GrowSummary.self, from: str)
        }
    }

    public func setGrowHorizon(_ horizon: Int) async throws -> GrowSummary {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("setGrowHorizonJSON", args: [horizon])
            return try self.decodeJSON(GrowSummary.self, from: str)
        }
    }

    public func growAddRoad(points: [[Double]], kind: String) async throws -> GrowActionResult {
        let ptsStr = String(data: try JSONEncoder().encode(points), encoding: .utf8) ?? "[]"
        return try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("growAddRoadJSON", args: [ptsStr, kind])
            return try self.decodeJSON(GrowActionResult.self, from: str)
        }
    }

    public func growPlaceAt(use: String, wx: Double, wy: Double) async throws -> GrowActionResult {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("growPlaceAtJSON", args: [use, wx, wy])
            return try self.decodeJSON(GrowActionResult.self, from: str)
        }
    }

    public func growPaintTerrain(brush: String, wx: Double, wy: Double, radius: Double) async throws -> GrowActionResult {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("growPaintTerrainJSON", args: [brush, wx, wy, radius])
            return try self.decodeJSON(GrowActionResult.self, from: str)
        }
    }

    public func growSelectAt(wx: Double, wy: Double) async throws -> GrowSelectionModel {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("growSelectAtJSON", args: [wx, wy])
            return try self.decodeJSON(GrowSelectionModel.self, from: str)
        }
    }

    public func growRemoveLot(id: Int) async throws -> GrowActionResult {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("growRemoveLotJSON", args: [id])
            return try self.decodeJSON(GrowActionResult.self, from: str)
        }
    }

    public func growRemoveRoad(id: Int) async throws -> GrowActionResult {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("growRemoveRoadJSON", args: [id])
            return try self.decodeJSON(GrowActionResult.self, from: str)
        }
    }

    public func growRemoveAt(wx: Double, wy: Double) async throws -> GrowActionResult {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("growRemoveAtJSON", args: [wx, wy])
            return try self.decodeJSON(GrowActionResult.self, from: str)
        }
    }

    public func growExportStateJSON() async throws -> String {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            return try self.callKernelStringLocked("growExportStateJSON", args: [])
        }
    }

    public func growImportStateJSON(_ json: String) async throws -> GrowActionResult {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let str = try self.callKernelStringLocked("growImportStateJSON", args: [json])
            return try self.decodeJSON(GrowActionResult.self, from: str)
        }
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from str: String) throws -> T {
        guard let data = str.data(using: .utf8) else {
            throw CartographerKernelError.invalidPayload("Kernel output not UTF-8")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    public func releaseCaches() async {
        _ = try? await runOnQueue {
            guard let ctx = self.context,
                  let kernel = ctx.objectForKeyedSubscript("StoryKitKernel") else { return }
            kernel.invokeMethod("releaseCaches", withArguments: [])
            self.reclaimMemoryLocked()
        }
    }

    // MARK: - Queue Execution & Memory Hygiene

    private func runOnQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    cont.resume(returning: try work())
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func reclaimMemoryLocked() {
        if let ctx = context {
            JSGarbageCollect(ctx.jsGlobalContextRef)
        }
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: - Zero-Copy Binary Rasterization

    private func rasterizeCurrentBinaryLocked(
        metaJSON: String,
        maxDimensionPx: Int,
        skipBaseMapFills: Bool
    ) throws -> RasterizedMapPacket {
        guard let ctx = context,
              let metaData = metaJSON.data(using: .utf8) else {
            throw CartographerKernelError.invalidPayload("Binary DisplayList metadata invalid")
        }
        let meta = try JSONDecoder().decode(MapSheetMeta.self, from: metaData)
        defer {
            ctx.objectForKeyedSubscript("StoryKitKernel")?.invokeMethod("releaseTransientBuffers", withArguments: [])
        }

        guard let opsVal = ctx.objectForKeyedSubscript("__storykitBinaryOps"), !opsVal.isUndefined, !opsVal.isNull else {
            throw CartographerKernelError.invalidPayload("Missing __storykitBinaryOps")
        }
        var err: JSValueRef?
        let byteLen = JSObjectGetTypedArrayByteLength(ctx.jsGlobalContextRef, opsVal.jsValueRef, &err)
        let ptr = JSObjectGetTypedArrayBytesPtr(ctx.jsGlobalContextRef, opsVal.jsValueRef, &err)
        guard err == nil, let ptr, byteLen > 0 else {
            throw CartographerKernelError.invalidPayload("Failed reading binary ops pointer")
        }

        // Pull string table cleanly into Swift [String]
        var strings: [String] = []
        if let strArrVal = ctx.objectForKeyedSubscript("__storykitBinaryStrings"),
           let rawArr = strArrVal.toArray() as? [String] {
            strings = rawArr
        }

        let opsBuf = UnsafeRawBufferPointer(start: ptr, count: byteLen)
        guard let raster = VectorDisplayListRasterizer.rasterizeBinary(
            meta: meta,
            opsBuffer: opsBuf,
            strings: strings,
            maxDimensionPx: maxDimensionPx,
            skipBaseMapFills: skipBaseMapFills
        ) else {
            throw CartographerKernelError.invalidPayload("Failed rasterizing binary DisplayList")
        }
        return RasterizedMapPacket(meta: meta, raster: raster)
    }

    private func rasterizeCurrentViewportBinaryLocked(metaJSON: String) throws -> ViewportOverlayPacket {
        guard let ctx = context,
              let metaData = metaJSON.data(using: .utf8) else {
            throw CartographerKernelError.invalidPayload("Viewport overlay metadata invalid")
        }
        let meta = try JSONDecoder().decode(ViewportOverlayMeta.self, from: metaData)
        defer {
            ctx.objectForKeyedSubscript("StoryKitKernel")?.invokeMethod("releaseTransientBuffers", withArguments: [])
        }

        guard let opsVal = ctx.objectForKeyedSubscript("__storykitBinaryOps"), !opsVal.isUndefined, !opsVal.isNull else {
            throw CartographerKernelError.invalidPayload("Missing __storykitBinaryOps for viewport overlay")
        }
        var err: JSValueRef?
        let byteLen = JSObjectGetTypedArrayByteLength(ctx.jsGlobalContextRef, opsVal.jsValueRef, &err)
        let ptr = JSObjectGetTypedArrayBytesPtr(ctx.jsGlobalContextRef, opsVal.jsValueRef, &err)
        guard err == nil else {
            throw CartographerKernelError.invalidPayload("Failed reading viewport binary ops pointer")
        }

        var strings: [String] = []
        if let strArrVal = ctx.objectForKeyedSubscript("__storykitBinaryStrings"),
           let rawArr = strArrVal.toArray() as? [String] {
            strings = rawArr
        }

        let opsBuf: UnsafeRawBufferPointer = (ptr != nil && byteLen > 0)
            ? UnsafeRawBufferPointer(start: ptr, count: byteLen)
            : UnsafeRawBufferPointer(start: nil, count: 0)
        guard let raster = VectorDisplayListRasterizer.rasterizeViewportBinary(
            widthPx: meta.widthPx,
            heightPx: meta.heightPx,
            opsBuffer: opsBuf,
            strings: strings
        ) else {
            throw CartographerKernelError.invalidPayload("Failed rasterizing viewport overlay")
        }
        return ViewportOverlayPacket(meta: meta, raster: raster)
    }

    private func rasterizeCurrentDualViewportBinaryLocked(metaJSON: String) throws -> ViewportDualOverlayPacket {
        guard let ctx = context,
              let metaData = metaJSON.data(using: .utf8) else {
            throw CartographerKernelError.invalidPayload("Dual viewport overlay metadata invalid")
        }
        let meta = try JSONDecoder().decode(ViewportDualOverlayMeta.self, from: metaData)
        defer {
            ctx.objectForKeyedSubscript("StoryKitKernel")?.invokeMethod("releaseTransientBuffers", withArguments: [])
        }

        func rasterStream(opsKey: String, stringsKey: String, w: Int, h: Int) throws -> VectorDisplayListRasterizer.RasterResult {
            var opsBuf = UnsafeRawBufferPointer(start: nil, count: 0)
            if let opsVal = ctx.objectForKeyedSubscript(opsKey), !opsVal.isUndefined, !opsVal.isNull {
                var err: JSValueRef?
                let byteLen = JSObjectGetTypedArrayByteLength(ctx.jsGlobalContextRef, opsVal.jsValueRef, &err)
                let ptr = JSObjectGetTypedArrayBytesPtr(ctx.jsGlobalContextRef, opsVal.jsValueRef, &err)
                if err == nil, let ptr, byteLen > 0 {
                    opsBuf = UnsafeRawBufferPointer(start: ptr, count: byteLen)
                }
            }
            var strings: [String] = []
            if let strArrVal = ctx.objectForKeyedSubscript(stringsKey),
               let rawArr = strArrVal.toArray() as? [String] {
                strings = rawArr
            }
            guard let raster = VectorDisplayListRasterizer.rasterizeViewportBinary(
                widthPx: w,
                heightPx: h,
                opsBuffer: opsBuf,
                strings: strings
            ) else {
                throw CartographerKernelError.invalidPayload("Failed rasterizing stream \(opsKey)")
            }
            return raster
        }

        let labelsRaster = try rasterStream(
            opsKey: "__storykitLabelsOps",
            stringsKey: "__storykitLabelsStrings",
            w: meta.labelsWidthPx,
            h: meta.labelsHeightPx
        )
        let chromeRaster = try rasterStream(
            opsKey: "__storykitChromeOps",
            stringsKey: "__storykitChromeStrings",
            w: meta.chromeWidthPx,
            h: meta.chromeHeightPx
        )
        return ViewportDualOverlayPacket(meta: meta, labelsRaster: labelsRaster, chromeRaster: chromeRaster)
    }

    // MARK: - JSC Internals & Native Bridges

    private func locateKernelURL() -> URL? {
        if let url = Bundle.main.url(forResource: "cartographer-kernel", withExtension: "js", subdirectory: "kernel") {
            return url
        }
        if let url = Bundle.main.url(forResource: "cartographer-kernel", withExtension: "js") {
            return url
        }
        let fm = FileManager.default
        let candidates = [
            URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("StoryKit/Resources/kernel/cartographer-kernel.js"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("kernel/cartographer-kernel.js"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    private func locatePublicResourceURL(relativePath: String) -> URL? {
        let fm = FileManager.default
        if let resURL = Bundle.main.resourceURL {
            let direct = resURL.appendingPathComponent(relativePath)
            if fm.fileExists(atPath: direct.path) { return direct }
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        let fallbacks = [
            cwd.appendingPathComponent("StoryKit/Resources").appendingPathComponent(relativePath),
            cwd.appendingPathComponent("StoryKit/Resources/web").appendingPathComponent(relativePath),
        ]
        return fallbacks.first { fm.fileExists(atPath: $0.path) }
    }

    private func ensureBootedLocked(language: String) throws {
        if isInitialized, context != nil { return }
        guard let url = locateKernelURL() else {
            throw CartographerKernelError.bundleNotFound
        }
        let source = try String(contentsOf: url, encoding: .utf8)
        let vm = JSVirtualMachine()!
        let ctx = JSContext(virtualMachine: vm)!
        ctx.exceptionHandler = { [weak self] _, exc in
            self?.lastJSException = exc?.toString() ?? "Unknown JS error"
        }

        // 1. High-precision timer
        let nowBlock: @convention(block) () -> Double = {
            CACurrentMediaTime() * 1000.0
        }
        ctx.setObject(nowBlock, forKeyedSubscript: "__storykitNowMs" as NSString)

        // 2. Native CoreText text width measurer
        let measureBlock: @convention(block) (String, String) -> Double = { [weak self] fontSpec, text in
            guard let self else { return Double(text.count) * 8.0 }
            return self.measureTextCoreText(fontSpec: fontSpec, text: text)
        }
        ctx.setObject(measureBlock, forKeyedSubscript: "__storykitMeasureText" as NSString)

        // 3. Native UTF-8 decoder for Earth features.bin
        let decodeUTF8Block: @convention(block) (JSValue) -> String = { val in
            guard let cur = JSContext.current() else { return "" }
            var err: JSValueRef?
            let len = JSObjectGetTypedArrayByteLength(cur.jsGlobalContextRef, val.jsValueRef, &err)
            guard err == nil, len > 0,
                  let ptr = JSObjectGetTypedArrayBytesPtr(cur.jsGlobalContextRef, val.jsValueRef, &err),
                  err == nil else { return "" }
            let buf = UnsafeRawBufferPointer(start: ptr, count: len)
            return String(decoding: buf, as: UTF8.self)
        }
        ctx.setObject(decodeUTF8Block, forKeyedSubscript: "__storykitDecodeUTF8" as NSString)

        // 4. Native gzipped Earth asset loader & raw gunzip helper (for ETOPO1 Blob.stream())
        let gunzipBlock: @convention(block) (JSValue) -> JSValue? = { val in
            guard let cur = JSContext.current() else { return nil }
            var err: JSValueRef?
            let len = JSObjectGetTypedArrayByteLength(cur.jsGlobalContextRef, val.jsValueRef, &err)
            guard err == nil, len > 0,
                  let ptr = JSObjectGetTypedArrayBytesPtr(cur.jsGlobalContextRef, val.jsValueRef, &err),
                  err == nil else { return nil }
            let compressed = Data(bytes: ptr, count: len)
            guard let raw = Self.gunzip(compressed),
                  let arrRef = JSObjectMakeTypedArray(cur.jsGlobalContextRef, kJSTypedArrayTypeUint8Array, raw.count, &err),
                  err == nil,
                  let dstPtr = JSObjectGetTypedArrayBytesPtr(cur.jsGlobalContextRef, arrRef, &err),
                  err == nil else { return nil }
            raw.withUnsafeBytes { src in
                if let base = src.baseAddress { memcpy(dstPtr, base, raw.count) }
            }
            return JSValue(jsValueRef: arrRef, in: cur)
        }
        ctx.setObject(gunzipBlock, forKeyedSubscript: "__storykitGunzip" as NSString)

        let loadGzBlock: @convention(block) (String) -> JSValue? = { [weak self] relPath in
            guard let self, let cur = JSContext.current(),
                  let fileURL = self.locatePublicResourceURL(relativePath: relPath),
                  let compressed = try? Data(contentsOf: fileURL),
                  let raw = Self.gunzip(compressed) else {
                return nil
            }
            var err: JSValueRef?
            guard let arrRef = JSObjectMakeTypedArray(cur.jsGlobalContextRef, kJSTypedArrayTypeUint8Array, raw.count, &err),
                  err == nil,
                  let dstPtr = JSObjectGetTypedArrayBytesPtr(cur.jsGlobalContextRef, arrRef, &err),
                  err == nil else {
                return nil
            }
            raw.withUnsafeBytes { src in
                if let base = src.baseAddress {
                    memcpy(dstPtr, base, raw.count)
                }
            }
            return JSValue(jsValueRef: arrRef, in: cur)
        }
        ctx.setObject(loadGzBlock, forKeyedSubscript: "__storykitLoadPublicGz" as NSString)
        if !disabledPluginIDs.isEmpty {
            ctx.setObject(disabledPluginIDs, forKeyedSubscript: "__storykitDisabledPlugins" as NSString)
        }

        self.lastJSException = nil
        ctx.evaluateScript(source, withSourceURL: url)
        if let err = lastJSException {
            throw CartographerKernelError.bootFailed(err)
        }

        guard let kernel = ctx.objectForKeyedSubscript("StoryKitKernel"), !kernel.isUndefined else {
            throw CartographerKernelError.bootFailed("StoryKitKernel global missing")
        }

        let booted = kernel.invokeMethod("isBooted", withArguments: [])?.toBool() ?? false
        if !booted {
            let sem = DispatchSemaphore(value: 0)
            var bootErr: String?
            let onOk: @convention(block) (JSValue) -> Void = { _ in sem.signal() }
            let onErr: @convention(block) (JSValue) -> Void = { v in bootErr = v.toString(); sem.signal() }
            kernel.invokeMethod("init", withArguments: [])?.invokeMethod("then", withArguments: [
                unsafeBitCast(onOk, to: AnyObject.self),
                unsafeBitCast(onErr, to: AnyObject.self),
            ])
            _ = sem.wait(timeout: .now() + 5.0)
            if let bootErr { throw CartographerKernelError.bootFailed(bootErr) }
        }

        kernel.invokeMethod("setLang", withArguments: [language])
        self.vm = vm
        self.context = ctx
        self.isInitialized = true
    }

    private func callKernelLocked(_ method: String, args: [Any]) throws -> JSValue {
        guard let ctx = context,
              let kernel = ctx.objectForKeyedSubscript("StoryKitKernel") else {
            throw CartographerKernelError.bootFailed("Kernel context unavailable")
        }
        lastJSException = nil
        guard let val = kernel.invokeMethod(method, withArguments: args) else {
            throw CartographerKernelError.jsException(lastJSException ?? "Nil return from \(method)")
        }
        if let err = lastJSException { throw CartographerKernelError.jsException(err) }
        return val
    }

    private func callKernelStringLocked(_ method: String, args: [Any]) throws -> String {
        let val = try callKernelLocked(method, args: args)
        guard !val.isUndefined, !val.isNull, let str = val.toString() else {
            throw CartographerKernelError.invalidPayload("Expected string from \(method)")
        }
        return str
    }

    private func callKernelPromiseStringLocked(_ method: String, args: [Any]) throws -> String {
        let promise = try callKernelLocked(method, args: args)
        var resolved: String?
        var rejected: String?
        let onOk: @convention(block) (JSValue) -> Void = { val in resolved = val.toString() }
        let onErr: @convention(block) (JSValue) -> Void = { err in rejected = err.toString() }
        promise.invokeMethod("then", withArguments: [
            unsafeBitCast(onOk, to: AnyObject.self),
            unsafeBitCast(onErr, to: AnyObject.self),
        ])
        if let rejected { throw CartographerKernelError.jsException(rejected) }
        guard let resolved else {
            throw CartographerKernelError.invalidPayload("Promise \(method) did not settle in JSC")
        }
        return resolved
    }

    private func callKernelPromiseVoidLocked(_ method: String, args: [Any]) throws -> Bool {
        let promise = try callKernelLocked(method, args: args)
        var ok = false
        var rejected: String?
        let onOk: @convention(block) (JSValue) -> Void = { _ in ok = true }
        let onErr: @convention(block) (JSValue) -> Void = { err in rejected = err.toString() }
        promise.invokeMethod("then", withArguments: [
            unsafeBitCast(onOk, to: AnyObject.self),
            unsafeBitCast(onErr, to: AnyObject.self),
        ])
        if let rejected { throw CartographerKernelError.jsException(rejected) }
        return ok
    }

    private func readCatalogLocked() throws -> KernelCatalog {
        let str = try callKernelStringLocked("getCatalogJSON", args: [])
        guard let data = str.data(using: .utf8) else {
            throw CartographerKernelError.invalidPayload("Catalog JSON not UTF-8")
        }
        return try JSONDecoder().decode(KernelCatalog.self, from: data)
    }

    // MARK: - P2/P3 3D Geometry & Aerial Texture Builders

    public func buildAerialBundle() async throws -> AerialBundleData {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let bundle: AerialBundleData = try autoreleasepool {
                let jsonStr = try self.callKernelStringLocked("buildAerialBundleJSON", args: [])
                let meta = try self.decodeJSON(AerialBundleMeta.self, from: jsonStr)
                guard let ctx = self.context,
                      let obj = ctx.objectForKeyedSubscript("__storykitAerial"),
                      !obj.isUndefined, !obj.isNull else {
                    throw CartographerKernelError.invalidPayload("Missing __storykitAerial buffers")
                }
                defer {
                    ctx.objectForKeyedSubscript("StoryKitKernel")?.invokeMethod("releaseTransientBuffers", withArguments: [])
                }
                let relief = try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "relief")
                let colorRGBA = try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "color")
                let maskRGBA = try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "mask")
                let mask2RGBA = try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "mask2")
                let roadRiverRGBA = try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "roadRiver")
                return AerialBundleData(
                    meta: meta,
                    relief: relief,
                    colorRGBA: colorRGBA,
                    maskRGBA: maskRGBA,
                    mask2RGBA: mask2RGBA,
                    roadRiverRGBA: roadRiverRGBA
                )
            }
            self.reclaimMemoryLocked()
            return bundle
        }
    }

    public func buildHoloFields() async throws -> HoloFieldBuffers {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let result: HoloFieldBuffers = try autoreleasepool {
                let metaStr = try self.callKernelStringLocked("buildHoloFieldsJSON", args: [])
                let meta = try self.decodeJSON(HoloBuildMeta.self, from: metaStr)
                guard let ctx = self.context,
                      let obj = ctx.objectForKeyedSubscript("__storykitHolo"),
                      !obj.isUndefined, !obj.isNull else {
                    throw CartographerKernelError.invalidPayload("Missing __storykitHolo buffers")
                }
                let ground = try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "ground")
                let landBlur = try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "landBlur")
                let near = try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "near")
                return HoloFieldBuffers(meta: meta, ground: ground, landBlur: landBlur, near: near)
            }
            self.reclaimMemoryLocked()
            return result
        }
    }

    public func buildTown3D(groundStyleId: String) async throws -> Town3DMeshBuffers {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let result: Town3DMeshBuffers = try autoreleasepool {
                let metaStr = try self.callKernelStringLocked("buildTown3DJSON", args: [groundStyleId])
                let meta = try self.decodeJSON(Town3DBuildMeta.self, from: metaStr)
                guard let ctx = self.context,
                      let obj = ctx.objectForKeyedSubscript("__storykitTown3D"),
                      !obj.isUndefined, !obj.isNull else {
                    throw CartographerKernelError.invalidPayload("Missing __storykitTown3D buffers")
                }
                return Town3DMeshBuffers(
                    meta: meta,
                    bPos: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "bPos", allowEmpty: true),
                    bNrm: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "bNrm", allowEmpty: true),
                    bCol: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "bCol", allowEmpty: true),
                    bUv: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "bUv", allowEmpty: true),
                    bLife: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "bLife", allowEmpty: true),
                    tPos: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "tPos", allowEmpty: true),
                    tNrm: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "tNrm", allowEmpty: true),
                    tNrm2: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "tNrm2", allowEmpty: true),
                    tCarve: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "tCarve", allowEmpty: true),
                    tIdx: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "tIdx", allowEmpty: true),
                    tWet: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "tWet", allowEmpty: true),
                    tRim: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "tRim", allowEmpty: true),
                    treeInst: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "treeInst", allowEmpty: true),
                    treeAttr: try self.copyTypedArrayFieldLocked(ctx: ctx, container: obj, key: "treeAttr", allowEmpty: true)
                )
            }
            self.reclaimMemoryLocked()
            return result
        }
    }

    public func buildTown3DGroundTexture(styleId: String, maxDimensionPx: Int = 2048) async throws -> RasterizedMapPacket {
        try await runOnQueue {
            try self.ensureBootedLocked(language: "zh")
            let packet: RasterizedMapPacket = try autoreleasepool {
                let metaStr = try self.callKernelStringLocked("buildTown3DGroundBinary", args: [styleId])
                return try self.rasterizeCurrentBinaryLocked(
                    metaJSON: metaStr,
                    maxDimensionPx: maxDimensionPx,
                    skipBaseMapFills: false
                )
            }
            self.reclaimMemoryLocked()
            return packet
        }
    }

    // MARK: - Zero-Copy TypedArray Transfer

    private func copyTypedArrayFieldLocked(ctx: JSContext, container: JSValue, key: String, allowEmpty: Bool = false) throws -> Data {
        guard let arr = container.objectForKeyedSubscript(key), !arr.isUndefined, !arr.isNull else {
            if allowEmpty { return Data() }
            throw CartographerKernelError.invalidPayload("Missing field buffer '\(key)'")
        }
        var err: JSValueRef?
        let byteLen = JSObjectGetTypedArrayByteLength(ctx.jsGlobalContextRef, arr.jsValueRef, &err)
        if byteLen == 0 && allowEmpty { return Data() }
        guard err == nil, byteLen > 0,
              let ptr = JSObjectGetTypedArrayBytesPtr(ctx.jsGlobalContextRef, arr.jsValueRef, &err),
              err == nil else {
            throw CartographerKernelError.invalidPayload("Failed reading TypedArray '\(key)'")
        }
        return Data(bytes: ptr, count: byteLen)
    }

    private func injectFloat32ArrayLocked(ctx: JSContext, globalName: String, values: [Float]) -> Bool {
        var err: JSValueRef?
        guard let arrRef = JSObjectMakeTypedArray(ctx.jsGlobalContextRef, kJSTypedArrayTypeFloat32Array, values.count, &err),
              err == nil,
              let dstPtr = JSObjectGetTypedArrayBytesPtr(ctx.jsGlobalContextRef, arrRef, &err),
              err == nil else { return false }
        values.withUnsafeBytes { src in
            if let base = src.baseAddress {
                memcpy(dstPtr, base, src.count)
            }
        }
        ctx.setObject(JSValue(jsValueRef: arrRef, in: ctx), forKeyedSubscript: globalName as NSString)
        return true
    }

    private func extractWorldFieldsLocked(width: Int, height: Int) throws -> WorldFieldData {
        guard let ctx = context,
              let buffers = ctx.objectForKeyedSubscript("__storykitWorldBuffers"),
              !buffers.isUndefined else {
            throw CartographerKernelError.invalidPayload("Missing __storykitWorldBuffers")
        }
        let globalRef = ctx.jsGlobalContextRef

        func copyTypedArray(_ key: String) throws -> Data {
            guard let arr = buffers.objectForKeyedSubscript(key), !arr.isUndefined else {
                throw CartographerKernelError.invalidPayload("Missing field buffer '\(key)'")
            }
            var err: JSValueRef?
            let byteLen = JSObjectGetTypedArrayByteLength(globalRef, arr.jsValueRef, &err)
            guard err == nil, byteLen > 0,
                  let ptr = JSObjectGetTypedArrayBytesPtr(globalRef, arr.jsValueRef, &err),
                  err == nil else {
                throw CartographerKernelError.invalidPayload("Failed reading TypedArray '\(key)'")
            }
            return Data(bytes: ptr, count: byteLen)
        }

        return WorldFieldData(
            width: width,
            height: height,
            elevation: try copyTypedArray("elevation"),
            water: try copyTypedArray("water"),
            biome: try copyTypedArray("biome"),
            coastDist: try copyTypedArray("coastDist"),
            flow: try copyTypedArray("flow"),
            realm: try copyTypedArray("realm"),
            temperature: try copyTypedArray("temperature"),
            precipitation: try copyTypedArray("precipitation")
        )
    }

    // MARK: - Native Gzip Decompression (libz)

    private static func gunzip(_ data: Data) -> Data? {
        guard data.count >= 2 else { return nil }
        // If not gzipped (0x1f 0x8b), return raw data directly
        if data[0] != 0x1f || data[1] != 0x8b { return data }

        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return nil
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(data.count * 4)
        let chunkSize = 65536
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        let ok = data.withUnsafeBytes { rawBuf -> Bool in
            guard let srcBase = rawBuf.baseAddress else { return false }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: srcBase.assumingMemoryBound(to: Bytef.self))
            stream.avail_in = uInt(data.count)

            var status: Int32 = Z_OK
            while status == Z_OK {
                chunk.withUnsafeMutableBytes { dstBuf in
                    stream.next_out = dstBuf.baseAddress!.assumingMemoryBound(to: Bytef.self)
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(contentsOf: chunk[0..<produced])
                }
            }
            return status == Z_STREAM_END
        }
        return ok ? output : nil
    }

    // MARK: - CoreText Text Measurement

    private func measureTextCoreText(fontSpec: String, text: String) -> Double {
        guard !text.isEmpty else { return 0 }
        let ctFont = Self.resolveCTFont(spec: fontSpec, cache: &ctFontCache, lock: fontCacheLock)
        let attrs: [CFString: Any] = [kCTFontAttributeName: ctFont]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    public static func resolveCTFont(spec: String, cache: inout [String: CTFont], lock: NSLock) -> CTFont {
        lock.lock()
        if let existing = cache[spec] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let size = parseFontSize(spec)
        let isItalic = spec.lowercased().contains("italic")
        let isBold = spec.contains("600") || spec.contains("700") || spec.lowercased().contains("bold")
        let lower = spec.lowercased()

        let fontName: String
        if lower.contains("ma shan zheng") || lower.contains("kaiti") || lower.contains("stkaiti") {
            fontName = "STKaiti"
        } else if lower.contains("noto serif sc") || lower.contains("songti") || lower.contains("simsun") {
            fontName = isBold ? "STSongti-SC-Bold" : "STSongti-SC-Regular"
        } else if lower.contains("noto sans") || lower.contains("source sans") || lower.contains("helvetica") || lower.contains("sans-serif") {
            fontName = isBold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
        } else if lower.contains("fell") || lower.contains("cormorant") || lower.contains("georgia") || lower.contains("serif") {
            if isItalic {
                fontName = isBold ? "Georgia-BoldItalic" : "Georgia-Italic"
            } else {
                fontName = isBold ? "Georgia-Bold" : "Georgia"
            }
        } else {
            fontName = isBold ? "HelveticaNeue-Medium" : "HelveticaNeue"
        }

        let font = CTFontCreateWithName(fontName as CFString, CGFloat(size), nil)
        lock.lock()
        if cache.count > 128 { cache.removeAll(keepingCapacity: true) }
        cache[spec] = font
        lock.unlock()
        return font
    }

    public static func parseFontSize(_ spec: String) -> Double {
        let parts = spec.split(separator: " ")
        for p in parts {
            if p.hasSuffix("px"), let v = Double(p.dropLast(2)) {
                return max(4.0, v)
            }
        }
        return 14.0
    }
}

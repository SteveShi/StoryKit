import AppKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers
import ZeroKitCore
import ZeroKitMac
import simd

/// Central native state store connecting the headless `CartographerKernel` (JavaScriptCore),
/// `MapMetalRenderer` (Metal Compute + live terrain sculpting + preGlass shader),
/// `NativeLibraryStore`, `StoryKitSceneController` (ZeroKit UI), macOS menus, and `SettingsView`.
@MainActor
public final class StoryKitStore: ObservableObject {
    public let kernel = CartographerKernel()
    public let library = NativeLibraryStore()
    public private(set) var metalRenderer: MapMetalRenderer?
    public private(set) var aerialRenderer: AerialMetalRenderer?
    public private(set) var holoRenderer: HoloMetalRenderer?
    public private(set) var town3DRenderer: Town3DMetalRenderer?
    public weak var canvasView: ZeroKitCanvasView?
    public var pendingReset3DCamera: Bool = false
    internal var threeDTask: Task<Void, Never>?

    // Module & Global State
    public var module: StoryKitModule = .world
    public var pipelineMode: WorldRenderPipelineMode = .pureVector
    public var worldSource: WorldSourceMode = .random
    public var activePresetID: String = "continent"
    public var language: String
    public var isLightMode: Bool = false
    @Published public var appearanceMode: String = "system"
    public var isLibraryOpen: Bool = false
    public var isPluginsOpen: Bool = false
    public var disabledPlugins: Set<String> = []

    public var catalog: KernelCatalog?

    // World State + Live Terrain Sculpting & P1.5 Interactive Tools
    public var worldTab: WorldInspectorTab = .terrain
    public var worldCanvasMode: WorldCanvasMode = .paper
    public var aerialOptions = AerialOptionsModel()
    public var holoOptions = HoloOptionsModel()
    public var worldBrushTool: WorldBrushTool = .pan
    public var editorBaseView: EditorBaseView = .auto
    public var showEditNames: Bool = true
    public var selectedEditLabelIndex: Int? = nil
    public var liveTempEditDelta: [Float] = []
    public var liveRainEditDelta: [Float] = []
    public var worldParams = WorldParamsModel()
    public var atlasStyle: String
    public var atlasOpts = AtlasOptsModel()
    public var worldSummary: WorldSummary?
    internal var lastWorldFields: WorldFieldData?

    public var brushTool: TerrainBrushTool = .pan
    public var brushRadiusCells: Float = 24.0
    public var brushStrengthKm: Float = 0.28
    public var climateBrushStrength: Double = 0.6
    public var continentNeck: Double = 10.0
    public var selectedContinentId: Int = -1
    public var worldContinents: [WorldContinentInfo] = []
    public var worldAreas: [WorldAreaModel] = []
    public var selectedAreaId: String? = nil
    public var newAreaKind: String = "continent"
    public var sketchHeight: Double = 1.0
    public var sketchWidthKm: Double = 140.0
    public var worldProbe: ProbeCardModel? = nil
    public var activePlaceCard: PlaceCardModel? = nil
    public var worldSearchQuery: String = ""
    public var namingChoices: [NamedOption] = []
    public var worldSeedTrail: [String] = []
    public var worldEditUndoStack: [String] = []
    public var worldEditRedoStack: [String] = []
    public var lastWorldEditsSnapshot: String? = nil
    public var pendingFocusWorldGrid: (x: Double, y: Double)? = nil
    public internal(set) var terrainEditDelta: [Float] = []
    public internal(set) var hasTerrainEdits: Bool = false

    // Settlement State & P1.5 Timeline / Regions / Probe + P2 Town3D
    public var settlementTab: SettlementInspectorTab = .generate
    public var settlementCanvasMode: SettlementCanvasMode = .map
    public var town3DOptions = Town3DOptionsModel()
    public var settlementParams = SettlementParamsModel()
    public var settleTheme: String = "parchment"
    public var settleOpts = SettlementOptsModel()
    public var settlementSummary: SettlementSummary?
    public var settlementSeedTrail: [String] = []
    public var enteredFromWorldPlace: PlaceCardModel? = nil
    public var settlementHistory: SettlementHistoryInfo? = nil
    public var timelinePop: Int = 4000
    public var isTimelinePlaying: Bool = false
    public var settlementRegionsMode: Bool = false
    public var settlementRegions: [SettlementRegionModel] = []
    public var selectedSettlementRegionId: String? = nil
    public var settlementProbe: ProbeCardModel? = nil
    public var expandedPeopleGroups: Set<String> = []
    internal var timelineTask: Task<Void, Never>?

    // Village Growth State & P1.5 Manual Drawing / Playback / Undo
    public var growTab: GrowInspectorTab = .inspector
    public var growParams = GrowParamsModel()
    public var growTheme: String = "color"
    public var growSummary: GrowSummary?
    public var growTool: GrowTool = .select
    public var growRoadKind: String = "street"
    public var growBuildUse: String = "home"
    public var growTerrainBrush: String = "raise"
    public var growBrushRadius: Float = 40.0
    public var growRoadDraftPts: [[Double]] = []
    public var growSelection: GrowSelectionModel? = nil
    public var growShowManualHighlight: Bool = false
    public var growUndoStack: [String] = []
    public var growRedoStack: [String] = []
    public var isGrowPlaying: Bool = false
    public var growPlaySpeed: Int = 8
    internal var growPlayTask: Task<Void, Never>?
    internal var probeTask: Task<Void, Never>?

    // UI Telemetry
    public var isBusy: Bool = false
    public var statusText: String = ""
    public var errorText: String?
    public var memoryMB: Double = 0
    public var lastRenderMs: Int = 0
    public var pendingFitToSheet: Bool = true

    private var activeTask: Task<Void, Never>?
    private var vectorTask: Task<Void, Never>?
    private var viewportChromeTask: Task<Void, Never>?
    private var viewportDetailTask: Task<Void, Never>?
    private var viewportIdleReclaimTask: Task<Void, Never>?
    private struct PendingViewportOverlayRequest {
        var vectorEpoch: UInt64
        var moduleName: String
        var styleId: String
        var optsJSON: String
        var viewW: Double
        var viewH: Double
        var dpr: Double
        var ox: Double
        var oy: Double
        var k: Double
        var camOriginWorldPt: CGPoint
        var camZoom: Float
        var boxX: Double
        var boxY: Double
        var boxW: Double
        var boxH: Double
        var ornaments: Bool
    }
    private var pendingOverlayReq: PendingViewportOverlayRequest?
    private var generationToken: UInt64 = 0
    internal var earthPrepared = false
    public var lastBackingScale: Double = 2.0

    private struct Dynamic2DViewportKey: Equatable {
        var vectorEpoch: UInt64
        var module: StoryKitModule
        var styleId: String
        var viewW: Int
        var viewH: Int
        var dprQ: Int
        var oxQ: Int
        var oyQ: Int
        var zoomQ: Int
        var boxX: Int
        var boxY: Int
        var boxW: Int
        var boxH: Int
        var ornaments: Bool
        var skipBaseFills: Bool
    }
    private var lastChromeKey: Dynamic2DViewportKey?
    private var lastDetailKey: Dynamic2DViewportKey?
    private var lastDetailZoom: Float = 0

    public init() {
        let defaults = UserDefaults.standard
        self.atlasStyle = defaults.string(forKey: "atlasStyle") ?? "physical"
        let locale = defaults.string(forKey: "locale") ?? "zh-CN"
        self.language = Self.mappedLang(from: locale)
        self.memoryMB = MemoryMetrics.physicalFootprintMB()
        applyUserDefaultsToParams()
    }

    public static func mappedLang(from locale: String) -> String {
        switch locale {
        case "zh-CN", "zh-Hans", "zh": return "zh"
        case "ja", "ja-JP": return "ja"
        default: return "en"
        }
    }

    public var isActive3DMode: Bool {
        (module == .world && (worldCanvasMode == .aerial || worldCanvasMode == .holo)) ||
        (module == .settlement && settlementCanvasMode == .town3d)
    }

    public func attachMetal(device: MTLDevice, canvas: ZeroKitCanvasView?, autoBoot: Bool = true) {
        self.canvasView = canvas
        if metalRenderer == nil {
            metalRenderer = try? MapMetalRenderer(device: device)
            applyPreferencesToRenderer()
        }
        if aerialRenderer == nil {
            aerialRenderer = try? AerialMetalRenderer(device: device)
        }
        if holoRenderer == nil {
            holoRenderer = try? HoloMetalRenderer(device: device)
        }
        if town3DRenderer == nil {
            town3DRenderer = try? Town3DMetalRenderer(device: device)
        }
        if autoBoot && canvas != nil {
            applyAppearanceMode()
        }
        if autoBoot && catalog == nil && activeTask == nil {
            startInitialBoot()
        }
    }

    public func encodePreGlass(pass: CompositorPassContext, sceneController: StoryKitSceneController, viewportPt: CGSize) -> Int {
        if module == .world && worldCanvasMode == .aerial, let ar = aerialRenderer, ar.hasData {
            return ar.encodePreGlass(
                pass: pass,
                camera: sceneController.orbitCamera,
                viewportPt: viewportPt,
                options: aerialOptions,
                time: sceneController.elapsed3DTime
            )
        }
        if module == .world && worldCanvasMode == .holo, let hr = holoRenderer, hr.hasData {
            return hr.encodePreGlass(
                pass: pass,
                camera: sceneController.orbitCamera,
                viewportPt: viewportPt,
                options: holoOptions,
                time: sceneController.elapsed3DTime
            )
        }
        if module == .settlement && settlementCanvasMode == .town3d, let tr = town3DRenderer, tr.hasData {
            let pop = settlementHistory != nil ? timelinePop : (settlementSummary?.population ?? settlementParams.population)
            return tr.encodePreGlass(
                pass: pass,
                camera: sceneController.orbitCamera,
                viewportPt: viewportPt,
                options: town3DOptions,
                currentPopulation: pop,
                time: sceneController.elapsed3DTime
            )
        }
        guard let renderer = metalRenderer else { return 0 }
        lastBackingScale = Double(max(1.0, min(2.0, pass.scale)))
        let innerRect = sceneController.stageInnerRect(viewportPt: viewportPt)
        return renderer.encodePreGlass(
            pass: pass,
            camera: sceneController.camera,
            viewportPt: viewportPt,
            stageInnerRect: innerRect,
            isLightMode: isLightMode
        )
    }

    /// Reactively updates Cartographer-parity dynamic 2D overlays (clamped progressive labels +
    /// live dynamic scalebar/graduation chrome + high-DPI viewport-culled vector detail LOD)
    /// whenever the 2D camera, viewport size, or active map epoch changes.
    public func scheduleDynamic2DRefreshIfNeeded(
        camera: CanvasCamera,
        viewportPt: CGSize,
        stageInnerRect: CGRect
    ) {
        guard !isActive3DMode,
              let renderer = metalRenderer,
              renderer.vectorTexture != nil,
              !renderer.hideVectorOverlay,
              renderer.editorThematicMode == 0,
              viewportPt.width > 120,
              viewportPt.height > 120,
              stageInnerRect.width > 80,
              stageInnerRect.height > 80 else {
            return
        }

        let frameBox = renderer.computeFrameBox(camera: camera, stageInnerRect: stageInnerRect)
        guard frameBox.width > 40, frameBox.height > 40 else { return }

        let dpr = max(1.0, min(2.0, lastBackingScale))
        let styleId: String
        let ornaments: Bool
        let optsJSON: String
        switch module {
        case .world:
            styleId = atlasStyle
            ornaments = atlasOpts.ornaments
            optsJSON = "{}"
        case .settlement:
            styleId = settleTheme
            ornaments = settleOpts.ornaments
            optsJSON = (try? String(data: JSONEncoder().encode(settleOpts), encoding: .utf8)) ?? "{}"
        case .grow:
            styleId = growTheme
            ornaments = true
            optsJSON = "{}"
        }
        let skipBaseFills = (module == .world && pipelineMode == .metalHybrid)
        let ox = -Double(camera.originWorldPt.x) * Double(camera.zoom)
        let oy = -Double(camera.originWorldPt.y) * Double(camera.zoom)
        let k = Double(camera.zoom)

        let key = Dynamic2DViewportKey(
            vectorEpoch: renderer.vectorEpoch,
            module: module,
            styleId: styleId,
            viewW: Int(viewportPt.width.rounded()),
            viewH: Int(viewportPt.height.rounded()),
            dprQ: Int((dpr * 100).rounded()),
            oxQ: Int((ox * 2).rounded()),
            oyQ: Int((oy * 2).rounded()),
            zoomQ: Int((k * 200).rounded()),
            boxX: Int(frameBox.minX.rounded()),
            boxY: Int(frameBox.minY.rounded()),
            boxW: Int(frameBox.width.rounded()),
            boxH: Int(frameBox.height.rounded()),
            ornaments: ornaments,
            skipBaseFills: skipBaseFills
        )

        // 1. Single-flight coalesced live labels + chrome (0 ms debounce, ZERO starvation during drag/zoom!)
        if lastChromeKey != key {
            lastChromeKey = key
            pendingOverlayReq = PendingViewportOverlayRequest(
                vectorEpoch: renderer.vectorEpoch,
                moduleName: module.rawValue,
                styleId: styleId,
                optsJSON: optsJSON,
                viewW: Double(viewportPt.width),
                viewH: Double(viewportPt.height),
                dpr: dpr,
                ox: ox,
                oy: oy,
                k: k,
                camOriginWorldPt: camera.originWorldPt,
                camZoom: camera.zoom,
                boxX: Double(frameBox.minX),
                boxY: Double(frameBox.minY),
                boxW: Double(frameBox.width),
                boxH: Double(frameBox.height),
                ornaments: ornaments
            )

            if viewportChromeTask == nil {
                viewportChromeTask = Task { [weak self] in
                    while let self, let req = self.pendingOverlayReq {
                        self.pendingOverlayReq = nil
                        do {
                            let packet = try await self.kernel.renderViewportLabelsAndChrome(
                                module: req.moduleName,
                                styleId: req.styleId,
                                optsJSON: req.optsJSON,
                                viewW: req.viewW,
                                viewH: req.viewH,
                                dpr: req.dpr,
                                ox: req.ox,
                                oy: req.oy,
                                k: req.k,
                                boxX: req.boxX,
                                boxY: req.boxY,
                                boxW: req.boxW,
                                boxH: req.boxH,
                                ornaments: req.ornaments
                            )
                            if self.metalRenderer?.vectorEpoch == req.vectorEpoch {
                                self.metalRenderer?.uploadChromeLabelsOverlay(
                                    packet: packet,
                                    cameraOriginWorldPt: req.camOriginWorldPt,
                                    cameraZoom: req.camZoom
                                )
                                self.requestRedraw()
                            }
                        } catch {
                            // Stale DisplayList during fast module switch — ignored safely
                        }
                    }
                    self?.viewportChromeTask = nil
                    self?.scheduleIdleMemoryReclaim()
                }
            }
        }

        // 2. High-DPI viewport-culled vector detail LOD (settles 140 ms after gesture like Cartographer SETTLE = 150 ms,
        // keeping the serial kernel queue 100% dedicated to live 60-120 Hz labels & scalebar during active drag/zoom!)
        let needDetail = (k * dpr) > (renderer.baseRasterScale * 1.05)
        if !needDetail {
            viewportDetailTask?.cancel()
            lastDetailKey = nil
            lastDetailZoom = 0
            if renderer.detailOverlayTexture != nil {
                renderer.clearDetailOverlay()
            }
            return
        }

        if lastDetailKey != key {
            lastDetailKey = key
            lastDetailZoom = camera.zoom
            viewportDetailTask?.cancel()

            let epoch = renderer.vectorEpoch
            let modName = module.rawValue
            let z = CGFloat(max(0.05, camera.zoom))
            let worldX0 = camera.originWorldPt.x + frameBox.minX / z
            let worldY0 = camera.originWorldPt.y + frameBox.minY / z
            let worldRect = CGRect(x: worldX0, y: worldY0, width: frameBox.width / z, height: frameBox.height / z)
            let detailOx = -Double(worldX0) * k
            let detailOy = -Double(worldY0) * k
            let bw = Double(frameBox.width)
            let bh = Double(frameBox.height)
            let bakedZoom = camera.zoom
            let delayNs: UInt64 = (renderer.detailOverlayTexture == nil) ? 20_000_000 : 140_000_000

            viewportDetailTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delayNs)
                guard let self, !Task.isCancelled else { return }
                do {
                    let packet = try await self.kernel.renderViewportDetail(
                        module: modName,
                        boxW: bw,
                        boxH: bh,
                        dpr: dpr,
                        ox: detailOx,
                        oy: detailOy,
                        k: k,
                        skipBaseFills: skipBaseFills
                    )
                    guard !Task.isCancelled, self.metalRenderer?.vectorEpoch == epoch else { return }
                    self.metalRenderer?.uploadDetailOverlay(packet: packet, worldRect: worldRect, zoom: bakedZoom)
                    self.requestRedraw()
                } catch {
                    // Ignored safely if map regenerated mid-render
                }
            }
        }
    }

    private func scheduleIdleMemoryReclaim() {
        viewportIdleReclaimTask?.cancel()
        viewportIdleReclaimTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, !Task.isCancelled, self.viewportChromeTask == nil else { return }
            await self.kernel.reclaimIdleMemory()
        }
    }

    public var appLocale: Locale {
        switch language {
        case "zh": return Locale(identifier: "zh-Hans")
        case "ja": return Locale(identifier: "ja")
        default: return Locale(identifier: "en")
        }
    }

    public func applyAppearanceMode() {
        switch appearanceMode {
        case "light":
            NSApp?.appearance = NSAppearance(named: .aqua)
            isLightMode = true
        case "dark":
            NSApp?.appearance = NSAppearance(named: .darkAqua)
            isLightMode = false
        default:
            NSApp?.appearance = nil
            let eff = (canvasView?.effectiveAppearance ?? NSApp?.effectiveAppearance)?.bestMatch(from: [.aqua, .darkAqua])
            isLightMode = (eff == .aqua)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.appearanceMode == "system", let canvas = self.canvasView else { return }
                let liveEff = (canvas.window?.effectiveAppearance ?? NSApp?.effectiveAppearance)?.bestMatch(from: [.aqua, .darkAqua])
                let light = (liveEff == .aqua)
                if self.isLightMode != light || canvas.isLightMode != light {
                    self.isLightMode = light
                    canvas.isLightMode = light
                    canvas.requestRender(immediateWake: true)
                }
            }
        }
        if let canvas = canvasView {
            canvas.isLightMode = isLightMode
            canvas.requestRender(immediateWake: true)
        }
    }

    public func applyUserDefaultsToParams() {
        let defaults = UserDefaults.standard
        appearanceMode = defaults.string(forKey: "appearanceMode") ?? "system"
        if let savedWidth = defaults.object(forKey: "defaultWorldWidth") as? Int,
           [512, 768, 1024, 1536].contains(savedWidth) {
            worldParams.width = savedWidth
        } else if let quality = defaults.string(forKey: "quality") {
            switch quality {
            case "low": worldParams.width = 512
            case "medium": worldParams.width = 768
            default: worldParams.width = 1024
            }
        }
        if let savedPipe = defaults.string(forKey: "defaultPipelineMode"),
           let mode = WorldRenderPipelineMode(rawValue: savedPipe) {
            pipelineMode = mode
        }
        if let savedSettle = defaults.string(forKey: "defaultSettleTheme"), !savedSettle.isEmpty {
            settleTheme = savedSettle
        }
        if let savedFont = defaults.string(forKey: "defaultFontPreset"), !savedFont.isEmpty {
            atlasOpts.fontPreset = savedFont
        }
        if defaults.object(forKey: "defaultOrnaments") != nil {
            let orn = defaults.bool(forKey: "defaultOrnaments")
            atlasOpts.ornaments = orn
            settleOpts.ornaments = orn
        }
        if defaults.object(forKey: "defaultContours") != nil {
            atlasOpts.contours = defaults.bool(forKey: "defaultContours")
        }
        if defaults.object(forKey: "defaultGraticule") != nil {
            atlasOpts.graticule = defaults.bool(forKey: "defaultGraticule")
        }
        if let lookRaw = defaults.string(forKey: "defaultAerialLook"),
           let look = AerialLookID(rawValue: lookRaw) {
            aerialOptions.look = look
        }
        if defaults.object(forKey: "aerialClouds") != nil {
            aerialOptions.clouds = defaults.bool(forKey: "aerialClouds")
        }
        if defaults.object(forKey: "aerialHaze") != nil {
            aerialOptions.haze = defaults.bool(forKey: "aerialHaze")
        }
        if defaults.object(forKey: "aerialMiniatures") != nil {
            aerialOptions.miniatures = defaults.bool(forKey: "aerialMiniatures")
        }
        aerialOptions.dayCycle = defaults.bool(forKey: "dayCycle")
        if let holoRaw = defaults.string(forKey: "defaultHoloPalette"),
           let pal = HoloPaletteID(rawValue: holoRaw) {
            holoOptions.palette = pal
        }
        if let townRaw = defaults.string(forKey: "defaultTown3DStyle"),
           let st = Town3DStyleMode(rawValue: townRaw) {
            town3DOptions.style = st
        }
        if defaults.object(forKey: "defaultTown3DWear") != nil {
            town3DOptions.wear = defaults.double(forKey: "defaultTown3DWear")
        }
        applyAppearanceMode()
        applyPreferencesToRenderer()
    }

    public func applyPreferencesToRenderer() {
        let defaults = UserDefaults.standard
        let softness = defaults.object(forKey: "shadowSoftness") != nil ? Float(defaults.double(forKey: "shadowSoftness")) : 3.0
        let dayCycle = defaults.bool(forKey: "dayCycle")
        aerialOptions.dayCycle = dayCycle
        metalRenderer?.shadowSoftness = softness
        metalRenderer?.sunAngleRad = dayCycle ? 1.15 : 0.785
        metalRenderer?.showContours = atlasOpts.contours
        metalRenderer?.showPoliticalTint = (atlasOpts.political != nil)
        metalRenderer?.useHybridMetalTerrain = (module == .world && pipelineMode == .metalHybrid)
        if let style = catalog?.atlasStyles.first(where: { $0.id == atlasStyle }) {
            metalRenderer?.setStyle(id: style.id, paperRGB: style.paperRGB)
        }
        requestRedraw()
    }

    public func syncFromSettings() {
        let defaults = UserDefaults.standard
        let newLang = Self.mappedLang(from: defaults.string(forKey: "locale") ?? "zh-CN")
        let newStyle = defaults.string(forKey: "atlasStyle") ?? "physical"
        let newSettleTheme = defaults.string(forKey: "defaultSettleTheme") ?? settleTheme
        let newFont = defaults.string(forKey: "defaultFontPreset") ?? atlasOpts.fontPreset
        let newPipe = defaults.string(forKey: "defaultPipelineMode").flatMap(WorldRenderPipelineMode.init(rawValue:)) ?? pipelineMode
        let oldWidth = worldParams.width
        let oldOrnaments = atlasOpts.ornaments
        let oldContours = atlasOpts.contours
        let oldGraticule = atlasOpts.graticule
        let oldFont = atlasOpts.fontPreset

        applyUserDefaultsToParams()

        if newLang != language {
            setLanguage(newLang)
            return
        }
        if newStyle != atlasStyle {
            selectAtlasStyle(newStyle)
        }
        if newSettleTheme != settleTheme {
            settleTheme = newSettleTheme
            if module == .settlement && settlementSummary != nil {
                rebuildSettlementVectorOverlay()
            }
        }
        if newPipe != pipelineMode {
            setPipelineMode(newPipe)
        }
        if newFont != oldFont {
            atlasOpts.fontPreset = oldFont
            selectFontPreset(newFont)
        }
        if oldWidth != worldParams.width && module == .world {
            clearTerrainEdits(regenerate: false)
            regenerateWorld()
            return
        }
        let ornamentsChanged = (oldOrnaments != atlasOpts.ornaments) || (oldContours != atlasOpts.contours) || (oldGraticule != atlasOpts.graticule)
        if ornamentsChanged {
            if module == .world && worldSummary != nil {
                rebuildWorldVectorOverlay()
            } else if module == .settlement && settlementSummary != nil {
                rebuildSettlementVectorOverlay()
            }
        } else {
            applyPreferencesToRenderer()
        }
    }

    public func reclaimEngineMemoryNow() {
        Task { [weak self] in
            guard let self else { return }
            await self.kernel.reclaimIdleMemory()
            self.memoryMB = MemoryMetrics.physicalFootprintMB()
            self.requestRedraw()
        }
    }

    public func resetAllPreferencesToDefaults() {
        let keys = [
            "appearanceMode", "atlasStyle", "locale", "quality", "defaultWorldWidth",
            "defaultSettleTheme", "defaultFontPreset", "defaultOrnaments",
            "defaultContours", "defaultGraticule", "defaultPipelineMode",
            "shadowSoftness", "dayCycle", "defaultAerialLook",
            "aerialClouds", "aerialHaze", "aerialMiniatures",
            "defaultHoloPalette", "defaultTown3DStyle", "defaultTown3DWear",
            "defaultExportFormat", "exportPNGMaxPx", "defaultExportDirectory"
        ]
        let defaults = UserDefaults.standard
        for k in keys { defaults.removeObject(forKey: k) }
        worldParams.width = 768
        pipelineMode = .pureVector
        atlasOpts.ornaments = true
        atlasOpts.contours = true
        atlasOpts.graticule = true
        atlasOpts.fontPreset = "default"
        settleOpts.ornaments = true
        settleTheme = "ink"
        aerialOptions.look = .natural
        aerialOptions.clouds = true
        aerialOptions.haze = true
        aerialOptions.miniatures = true
        aerialOptions.dayCycle = false
        holoOptions.palette = .tactical
        town3DOptions.style = .realistic
        town3DOptions.wear = 0.5
        syncFromSettings()
    }

    public func requestRedraw() {
        memoryMB = MemoryMetrics.physicalFootprintMB()
        canvasView?.requestRender()
    }

    // MARK: - Boot & Module Switching

    public func startInitialBoot() {
        activeTask?.cancel()
        isBusy = true
        statusText = localized("正在启动 Cartographer 内核…", "Booting Cartographer kernel…", "カーネル起動中…")
        requestRedraw()

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let cat = try await kernel.boot(language: language)
                guard !Task.isCancelled else { return }
                self.catalog = cat
                self.namingChoices = cat.namingStyles
                self.disabledPlugins = Set(cat.pluginInfos.filter { !$0.enabled && !$0.dev }.map(\.id))
                self.errorText = nil
                self.regenerateWorld()
            } catch {
                self.isBusy = false
                self.errorText = error.localizedDescription
                self.statusText = ""
                self.requestRedraw()
            }
        }
    }

    public func switchModule(_ newModule: StoryKitModule) {
        guard module != newModule else { return }
        module = newModule
        brushTool = .pan
        metalRenderer?.brushRadiusScreenPt = 0
        pendingFitToSheet = true

        switch newModule {
        case .world:
            town3DRenderer?.releaseTransientGPUResources()
            metalRenderer?.useHybridMetalTerrain = (pipelineMode == .metalHybrid)
            if worldSummary == nil {
                regenerateWorld()
            } else {
                if let fields = lastWorldFields {
                    metalRenderer?.uploadWorldFields(fields)
                }
                rebuildWorldVectorOverlay()
                if worldCanvasMode == .aerial { rebuildAerial3D() }
                else if worldCanvasMode == .holo { rebuildHolo3D() }
            }
        case .settlement:
            aerialRenderer?.releaseTransientGPUResources()
            holoRenderer?.releaseTransientGPUResources()
            metalRenderer?.clearTerrainForNonWorld()
            metalRenderer?.useHybridMetalTerrain = false
            if settlementSummary == nil {
                regenerateSettlement()
            } else {
                rebuildSettlementVectorOverlay()
                if settlementCanvasMode == .town3d { rebuildTown3D() }
            }
        case .grow:
            aerialRenderer?.releaseTransientGPUResources()
            holoRenderer?.releaseTransientGPUResources()
            town3DRenderer?.releaseTransientGPUResources()
            metalRenderer?.clearTerrainForNonWorld()
            metalRenderer?.useHybridMetalTerrain = false
            if growSummary == nil {
                resetGrow()
            } else {
                rebuildGrowVectorOverlay()
            }
        }
        requestRedraw()
    }

    public func setPipelineMode(_ mode: WorldRenderPipelineMode) {
        guard pipelineMode != mode else { return }
        pipelineMode = mode
        metalRenderer?.useHybridMetalTerrain = (module == .world && mode == .metalHybrid)
        if module == .world {
            rebuildWorldVectorOverlay()
        }
        requestRedraw()
    }

    public func setLanguage(_ lang: String) {
        guard lang != language else { return }
        language = lang
        let localeVal = (lang == "zh") ? "zh-CN" : lang
        UserDefaults.standard.set(localeVal, forKey: "locale")

        Task { [weak self] in
            guard let self else { return }
            if let cat = try? await kernel.setLanguage(lang) {
                self.catalog = cat
                switch self.module {
                case .world where self.worldSummary != nil: self.rebuildWorldVectorOverlay()
                case .settlement where self.settlementSummary != nil: self.rebuildSettlementVectorOverlay()
                case .grow where self.growSummary != nil: self.rebuildGrowVectorOverlay()
                default: break
                }
                self.requestRedraw()
            }
        }
    }

    public func rollNewRandomSeed() {
        let randomSeed = Self.makeRandomSeed()
        switch module {
        case .world:
            worldSeedTrail.append(worldParams.seed)
            if worldSeedTrail.count > 20 { worldSeedTrail.removeFirst() }
            worldParams.seed = randomSeed
            activePlaceCard = nil
            clearTerrainEdits(regenerate: false)
            regenerateWorld()
        case .settlement:
            settlementSeedTrail.append(settlementParams.seed)
            if settlementSeedTrail.count > 20 { settlementSeedTrail.removeFirst() }
            settlementParams.seed = randomSeed
            regenerateSettlement()
        case .grow:
            growParams.seed = randomSeed
            resetGrow()
        }
    }

    public func undoLastRandomSeed() {
        switch module {
        case .world:
            guard let prev = worldSeedTrail.popLast() else { return }
            worldParams.seed = prev
            clearTerrainEdits(regenerate: false)
            regenerateWorld()
        case .settlement:
            guard let prev = settlementSeedTrail.popLast() else { return }
            settlementParams.seed = prev
            regenerateSettlement()
        case .grow:
            break
        }
    }

    // MARK: - World Source, Presets & Terrain Brush

    public func selectWorldSource(_ source: WorldSourceMode) {
        guard worldSource != source else { return }
        worldSource = source
        worldParams.apply(source: source)
        clearTerrainEdits(regenerate: false)
        regenerateWorld()
    }

    public func selectWorldPreset(_ preset: WorldPreset) {
        worldSource = .random
        activePresetID = preset.id
        worldParams.apply(preset: preset)
        clearTerrainEdits(regenerate: false)
        regenerateWorld()
    }

    public func selectAtlasStyle(_ id: String) {
        guard atlasStyle != id else { return }
        atlasStyle = id
        UserDefaults.standard.set(id, forKey: "atlasStyle")
        if let style = catalog?.atlasStyles.first(where: { $0.id == id }) {
            metalRenderer?.setStyle(id: id, paperRGB: style.paperRGB)
        }
        requestRedraw()
        rebuildWorldVectorOverlay()
    }

    public func toggleAtlasPolitical() {
        switch atlasOpts.political {
        case nil: atlasOpts.political = "realms"
        case "realms": atlasOpts.political = "cultures"
        default: atlasOpts.political = nil
        }
        metalRenderer?.showPoliticalTint = (atlasOpts.political != nil)
        metalRenderer?.isTerrainDirty = true
        requestRedraw()
        rebuildWorldVectorOverlay()
    }

    /// Applies one real-time terrain brush dab at grid coordinates `(gx, gy)` and updates GPU Compute immediately (<1 ms).
    public func applyTerrainBrushDab(gridX: Float, gridY: Float) {
        guard module == .world, brushTool != .pan,
              let fields = lastWorldFields else { return }
        let W = fields.width
        let H = fields.height
        let count = W * H
        if terrainEditDelta.count != count {
            terrainEditDelta = [Float](repeating: 0, count: count)
        }

        let r = max(4.0, brushRadiusCells)
        let r2 = r * r
        let x0 = max(0, Int(floor(gridX - r)))
        let x1 = min(W - 1, Int(ceil(gridX + r)))
        let y0 = max(0, Int(floor(gridY - r)))
        let y1 = min(H - 1, Int(ceil(gridY + r)))

        switch brushTool {
        case .pan:
            return
        case .raise, .lower:
            let sign: Float = (brushTool == .raise) ? 1.0 : -1.0
            let amp = brushStrengthKm * sign
            for y in y0...y1 {
                let dy = Float(y) - gridY
                let row = y * W
                for x in x0...x1 {
                    let dx = Float(x) - gridX
                    let d2 = dx * dx + dy * dy
                    if d2 >= r2 { continue }
                    let t = 1.0 - sqrt(d2) / r
                    let falloff = t * t * (3.0 - 2.0 * t)
                    let idx = row + x
                    terrainEditDelta[idx] = max(-5.0, min(5.0, terrainEditDelta[idx] + amp * falloff))
                }
            }
        case .flatten:
            for y in y0...y1 {
                let dy = Float(y) - gridY
                let row = y * W
                for x in x0...x1 {
                    let dx = Float(x) - gridX
                    let d2 = dx * dx + dy * dy
                    if d2 >= r2 { continue }
                    let t = 1.0 - sqrt(d2) / r
                    let falloff = t * t * (3.0 - 2.0 * t) * 0.35
                    let idx = row + x
                    terrainEditDelta[idx] *= (1.0 - falloff)
                }
            }
        }

        hasTerrainEdits = true
        metalRenderer?.useHybridMetalTerrain = true
        metalRenderer?.updateLiveTerrainEditDelta(terrainEditDelta)
        requestRedraw()
    }

    /// Commits sculpted terrain delta into the Cartographer kernel so erosion, rivers, biomes & cities adapt.
    public func commitTerrainBrushStroke() {
        guard hasTerrainEdits else { return }
        regenerateWorld(keepTerrainEdits: true)
    }

    public func clearTerrainEdits(regenerate: Bool = true) {
        terrainEditDelta.removeAll(keepingCapacity: false)
        hasTerrainEdits = false
        metalRenderer?.clearLiveTerrainEditDelta()
        if regenerate && module == .world {
            regenerateWorld(keepTerrainEdits: false)
        }
    }

    // MARK: - World Generation

    public func regenerateWorld(keepTerrainEdits: Bool = false) {
        activeTask?.cancel()
        vectorTask?.cancel()
        generationToken &+= 1
        let token = generationToken

        if !keepTerrainEdits {
            terrainEditDelta.removeAll(keepingCapacity: false)
            hasTerrainEdits = false
        }

        isBusy = true
        errorText = nil
        statusText = worldParams.earth
            ? localized("正在装载真实地球地形数据…", "Loading real Earth topography…", "実地球データを読み込み中…")
            : localized("正在生成世界地形与水文…", "Generating world terrain & hydrology…", "世界の地形・水系を生成中…")
        requestRedraw()

        let params = worldParams
        let style = atlasStyle
        let opts = atlasOpts
        let hybrid = (pipelineMode == .metalHybrid)
        let editsCopy = keepTerrainEdits && hasTerrainEdits ? terrainEditDelta : nil

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                if params.earth && !self.earthPrepared {
                    try await kernel.prepareEarth(res: params.earthRes)
                    guard !Task.isCancelled, self.generationToken == token else { return }
                    self.earthPrepared = true
                }
                let snapshot = try await kernel.generateWorld(params: params, terrainEdit: editsCopy)
                guard !Task.isCancelled, self.generationToken == token else { return }
                self.worldSummary = snapshot.summary
                self.lastWorldFields = snapshot.fields
                self.worldContinents = snapshot.summary.continents ?? []
                self.worldAreas = snapshot.summary.areas ?? []
                self.lastRenderMs = snapshot.summary.elapsedMs

                if let styleObj = self.catalog?.atlasStyles.first(where: { $0.id == style }) {
                    self.metalRenderer?.setStyle(id: style, paperRGB: styleObj.paperRGB)
                }
                self.metalRenderer?.showContours = opts.contours
                self.metalRenderer?.showPoliticalTint = (opts.political != nil)
                self.metalRenderer?.useHybridMetalTerrain = hybrid
                self.metalRenderer?.uploadWorldFields(snapshot.fields)
                self.liveTempEditDelta.removeAll(keepingCapacity: false)
                self.liveRainEditDelta.removeAll(keepingCapacity: false)
                if let regs = await self.kernel.extractWorldRegionsBuffer() {
                    self.metalRenderer?.updateLiveRegions(regs)
                }
                self.syncEditorRendererMode()
                if !keepTerrainEdits {
                    self.pendingFitToSheet = true
                }

                self.statusText = localized("正在渲染矢量图饰与标注…", "Rendering vector symbols & labels…", "ベクター記号と注記を描画中…")
                self.requestRedraw()

                try await self.runWorldVectorBuild(styleId: style, opts: opts, hybrid: hybrid, token: token)
            } catch {
                guard self.generationToken == token else { return }
                self.isBusy = false
                self.errorText = error.localizedDescription
                self.statusText = ""
                self.requestRedraw()
            }
        }
    }

    public func rebuildWorldVectorOverlay() {
        guard worldSummary != nil else { return }
        vectorTask?.cancel()
        generationToken &+= 1
        let token = generationToken
        let style = atlasStyle
        let opts = atlasOpts
        let hybrid = (pipelineMode == .metalHybrid)

        isBusy = true
        statusText = localized("正在更新矢量叠加层…", "Updating vector overlay…", "ベクターレイヤー更新中…")
        metalRenderer?.showContours = opts.contours
        metalRenderer?.showPoliticalTint = (opts.political != nil)
        metalRenderer?.isTerrainDirty = true
        requestRedraw()

        vectorTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.runWorldVectorBuild(styleId: style, opts: opts, hybrid: hybrid, token: token)
            } catch {
                guard self.generationToken == token else { return }
                self.isBusy = false
                self.errorText = error.localizedDescription
                self.statusText = ""
                self.requestRedraw()
            }
        }
    }

    private func runWorldVectorBuild(styleId: String, opts: AtlasOptsModel, hybrid: Bool, token: UInt64) async throws {
        let packet = try await kernel.rasterizeWorldVector(
            styleId: styleId,
            opts: opts,
            scale: 2,
            maxDimensionPx: 2304,
            skipBaseMapFills: hybrid
        )
        guard !Task.isCancelled, generationToken == token else { return }
        self.metalRenderer?.uploadVectorOverlay(packet: packet)
        self.isBusy = false
        self.statusText = ""
        self.errorText = nil
        if self.worldCanvasMode == .aerial {
            self.rebuildAerial3D()
        } else if self.worldCanvasMode == .holo {
            self.rebuildHolo3D()
        }
        self.requestRedraw()
    }

    // MARK: - Settlement

    public func selectSettleTheme(_ id: String) {
        if module == .grow {
            guard growTheme != id else { return }
            growTheme = id
            rebuildGrowVectorOverlay()
        } else {
            guard settleTheme != id else { return }
            settleTheme = id
            rebuildSettlementVectorOverlay()
        }
    }

    public func selectCulture(_ id: String) {
        if module == .grow {
            guard growParams.culture != id else { return }
            growParams.culture = id
            resetGrow()
        } else {
            guard settlementParams.culture != id else { return }
            settlementParams.culture = id
            regenerateSettlement()
        }
    }

    public func regenerateSettlement() {
        activeTask?.cancel()
        vectorTask?.cancel()
        generationToken &+= 1
        let token = generationToken

        isBusy = true
        errorText = nil
        statusText = localized("正在推演聚落街网与建筑…", "Generating settlement streets & buildings…", "集落の街区と建物を生成中…")
        requestRedraw()

        let params = settlementParams
        let theme = settleTheme
        let opts = settleOpts

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let summary = try await kernel.generateSettlement(params: params)
                guard !Task.isCancelled, self.generationToken == token else { return }
                self.settlementSummary = summary
                self.settlementRegions = summary.regions ?? []
                self.settlementHistory = nil
                self.timelinePop = summary.population
                self.isTimelinePlaying = false
                self.timelineTask?.cancel()
                self.lastRenderMs = summary.elapsedMs
                self.metalRenderer?.clearTerrainForNonWorld()
                self.metalRenderer?.useHybridMetalTerrain = false
                self.statusText = localized("正在渲染聚落矢量图…", "Rendering settlement map…", "集落図を描画中…")
                self.requestRedraw()

                let packet = try await kernel.rasterizeSettlementVector(styleId: theme, opts: opts, maxDimensionPx: 2304)
                guard !Task.isCancelled, self.generationToken == token else { return }
                self.metalRenderer?.uploadVectorOverlay(packet: packet)
                self.pendingFitToSheet = true
                self.isBusy = false
                self.statusText = ""
                self.errorText = nil
                if self.settlementCanvasMode == .town3d {
                    self.rebuildTown3D()
                }
                self.requestRedraw()
            } catch {
                guard self.generationToken == token else { return }
                self.isBusy = false
                self.errorText = error.localizedDescription
                self.statusText = ""
                self.requestRedraw()
            }
        }
    }

    public func rebuildSettlementVectorOverlay() {
        guard settlementSummary != nil else { return }
        vectorTask?.cancel()
        generationToken &+= 1
        let token = generationToken
        let theme = settleTheme
        let opts = settleOpts

        isBusy = true
        statusText = localized("正在切换聚落画风…", "Updating settlement theme…", "テーマ更新中…")
        requestRedraw()

        vectorTask = Task { [weak self] in
            guard let self else { return }
            do {
                let packet = try await kernel.rasterizeSettlementVector(styleId: theme, opts: opts, maxDimensionPx: 2304)
                guard !Task.isCancelled, self.generationToken == token else { return }
                self.metalRenderer?.uploadVectorOverlay(packet: packet)
                self.isBusy = false
                self.statusText = ""
                self.errorText = nil
                if self.settlementCanvasMode == .town3d {
                    self.rebuildTown3D(groundOnly: true)
                }
                self.requestRedraw()
            } catch {
                guard self.generationToken == token else { return }
                self.isBusy = false
                self.errorText = error.localizedDescription
                self.statusText = ""
                self.requestRedraw()
            }
        }
    }

    // MARK: - Village Growth Engine

    public func resetGrow() {
        activeTask?.cancel()
        vectorTask?.cancel()
        generationToken &+= 1
        let token = generationToken

        isBusy = true
        errorText = nil
        statusText = localized("正在规划村落成长史…", "Initializing village growth plan…", "集落成長計画を初期化中…")
        requestRedraw()

        let params = growParams
        let theme = growTheme

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let summary = try await kernel.initGrow(params: params)
                guard !Task.isCancelled, self.generationToken == token else { return }
                self.growSummary = summary
                self.growSelection = nil
                self.growRoadDraftPts.removeAll()
                self.growUndoStack.removeAll()
                self.growRedoStack.removeAll()
                self.isGrowPlaying = false
                self.growPlayTask?.cancel()
                self.lastRenderMs = summary.elapsedMs
                self.metalRenderer?.clearTerrainForNonWorld()
                self.metalRenderer?.useHybridMetalTerrain = false

                let packet = try await kernel.rasterizeGrowVector(styleId: theme, maxDimensionPx: 2304)
                guard !Task.isCancelled, self.generationToken == token else { return }
                self.metalRenderer?.uploadVectorOverlay(packet: packet)
                self.pendingFitToSheet = true
                self.isBusy = false
                self.statusText = ""
                self.errorText = nil
                self.requestRedraw()
            } catch {
                guard self.generationToken == token else { return }
                self.isBusy = false
                self.errorText = error.localizedDescription
                self.statusText = ""
                self.requestRedraw()
            }
        }
    }

    public func stepGrow(steps: Int) {
        guard !isBusy else { return }
        vectorTask?.cancel()
        generationToken &+= 1
        let token = generationToken
        let theme = growTheme

        isBusy = true
        statusText = localized("正在演化聚落 (+\(steps) 步)…", "Growing village (+\(steps) steps)…", "集落を成長中 (+\(steps))…")
        requestRedraw()

        vectorTask = Task { [weak self] in
            guard let self else { return }
            do {
                let summary = try await kernel.stepGrow(steps: steps)
                guard !Task.isCancelled, self.generationToken == token else { return }
                self.growSummary = summary
                self.growSelection = nil
                self.growRoadDraftPts.removeAll()
                self.growUndoStack.removeAll()
                self.growRedoStack.removeAll()
                self.isGrowPlaying = false
                self.growPlayTask?.cancel()
                self.lastRenderMs = summary.elapsedMs
                let packet = try await kernel.rasterizeGrowVector(styleId: theme, maxDimensionPx: 2304)
                guard !Task.isCancelled, self.generationToken == token else { return }
                self.metalRenderer?.uploadVectorOverlay(packet: packet)
                self.isBusy = false
                self.statusText = ""
                self.requestRedraw()
            } catch {
                guard self.generationToken == token else { return }
                self.isBusy = false
                self.errorText = error.localizedDescription
                self.statusText = ""
                self.requestRedraw()
            }
        }
    }

    public func rebuildGrowVectorOverlay() {
        guard growSummary != nil else { return }
        vectorTask?.cancel()
        generationToken &+= 1
        let token = generationToken
        let theme = growTheme

        isBusy = true
        statusText = localized("正在更新生长视图…", "Updating growth theme…", "テーマ更新中…")
        requestRedraw()

        vectorTask = Task { [weak self] in
            guard let self else { return }
            do {
                let packet = try await kernel.rasterizeGrowVector(styleId: theme, maxDimensionPx: 2304)
                guard !Task.isCancelled, self.generationToken == token else { return }
                self.metalRenderer?.uploadVectorOverlay(packet: packet)
                self.isBusy = false
                self.statusText = ""
                self.requestRedraw()
            } catch {
                guard self.generationToken == token else { return }
                self.isBusy = false
                self.errorText = error.localizedDescription
                self.statusText = ""
                self.requestRedraw()
            }
        }
    }

    // MARK: - Native Library Actions

    public func saveCurrentToLibrary() {
        let doc = currentProjectDocument()
        let title: String
        let seed: String
        let style: String
        switch module {
        case .world:
            title = worldSummary?.title ?? worldParams.seed
            seed = worldParams.seed
            style = atlasStyle
        case .settlement:
            title = settlementSummary?.title ?? settlementParams.seed
            seed = settlementParams.seed
            style = settleTheme
        case .grow:
            title = "\(growParams.seed) (\(growSummary?.population ?? 0))"
            seed = growParams.seed
            style = growTheme
        }
        library.saveEntry(title: title, seed: seed, module: module.rawValue, style: style, document: doc)
        requestRedraw()
    }

    public func loadLibraryEntry(_ entry: LibraryEntry) {
        applyProjectDocument(entry.document)
        isLibraryOpen = false
        requestRedraw()
    }

    public func deleteLibraryEntry(id: String) {
        library.delete(id: id)
        requestRedraw()
    }

    // MARK: - Synchronous Headless Driver (for --agent-inspect multi-mode verification)

    public func runHeadlessBootstrapSync(
        modeArg: String = "world",
        zoomMul: Double = 1.0,
        viewportPt: CGSize = CGSize(width: 1280, height: 800),
        scale: Double = 2.0,
        sceneController: StoryKitSceneController? = nil
    ) {
        self.lastBackingScale = max(1.0, min(2.0, scale))
        let sem = DispatchSemaphore(value: 0)
        Task {
            do {
                let cat = try await kernel.boot(language: language)
                self.catalog = cat
                switch modeArg {
                case "earth", "earth_etopo":
                    let isReal = (modeArg == "earth")
                    self.module = .world
                    self.worldSource = isReal ? .earthReal : .earth
                    self.worldParams.apply(source: self.worldSource)
                    self.worldParams.width = 768
                    try await kernel.prepareEarth(res: "15m")
                    self.earthPrepared = true
                    let snap = try await kernel.generateWorld(params: self.worldParams)
                    self.worldSummary = snap.summary
                    self.lastWorldFields = snap.fields
                    self.worldAreas = snap.summary.areas ?? []
                    if modeArg == "world_areas" {
                        self.selectedAreaId = self.worldAreas.first?.id
                        self.worldProbe = try? await kernel.probeWorld(gx: Double(snap.summary.W) * 0.52, gy: Double(snap.summary.H) * 0.48)
                    }
                    if let styleObj = cat.atlasStyles.first(where: { $0.id == self.atlasStyle }) {
                        self.metalRenderer?.setStyle(id: self.atlasStyle, paperRGB: styleObj.paperRGB)
                    }
                    self.metalRenderer?.useHybridMetalTerrain = true
                    self.metalRenderer?.uploadWorldFields(snap.fields)
                    let packet = try await kernel.rasterizeWorldVector(styleId: self.atlasStyle, opts: self.atlasOpts, scale: 2, maxDimensionPx: 2048, skipBaseMapFills: true)
                    self.metalRenderer?.uploadVectorOverlay(packet: packet)

                case "aerial", "aerial_dusk", "aerial_night", "aerial_mono", "aerial_closeup":
                    self.module = .world
                    self.worldCanvasMode = .aerial
                    if modeArg == "aerial_dusk" { self.aerialOptions.timeOfDay = 17.55 }
                    else if modeArg == "aerial_night" { self.aerialOptions.timeOfDay = 22.0 }
                    else if modeArg == "aerial_mono" { self.aerialOptions.look = .mono }
                    self.worldParams.width = 512
                    let snap = try await kernel.generateWorld(params: self.worldParams)
                    self.worldSummary = snap.summary
                    self.lastWorldFields = snap.fields
                    self.worldAreas = snap.summary.areas ?? []
                    let bundle = try await kernel.buildAerialBundle()
                    self.aerialRenderer?.upload(fields: snap.fields, summary: snap.summary, bundle: bundle)
                    if modeArg == "aerial_closeup" || zoomMul > 1.01, let sc = sceneController {
                        let z = max(1.5, zoomMul > 1.01 ? zoomMul : 4.2)
                        // Focus near the largest capital or center mountain/coast for dramatic close-up verification
                        let focusCity = bundle.meta.cities.first(where: { $0.kind == "capital" }) ?? bundle.meta.cities.first
                        let fx: Float = focusCity != nil ? ((Float(focusCity!.x) / Float(max(1, snap.summary.W - 1)) - 0.5) * 100.0) : 0.0
                        let fz: Float = focusCity != nil ? ((Float(focusCity!.y) / Float(max(1, snap.summary.H - 1)) - 0.5) * (100.0 * Float(snap.summary.H) / Float(snap.summary.W))) : 0.0
                        sc.orbitCamera.reset(
                            target: SIMD3<Float>(fx, 0.4, fz),
                            azimuth: 0.42,
                            elevation: 0.42,
                            distance: Float(78.0 / z),
                            minDist: 4.5,
                            maxDist: 260.0,
                            animated: false
                        )
                        self.pendingReset3DCamera = false
                    } else {
                        self.pendingReset3DCamera = true
                    }

                case "holo", "holo_crimson", "holo_phosphor", "holo_arctic":
                    self.module = .world
                    self.worldCanvasMode = .holo
                    if modeArg == "holo_crimson" { self.holoOptions.palette = .crimson }
                    else if modeArg == "holo_phosphor" { self.holoOptions.palette = .phosphor }
                    else if modeArg == "holo_arctic" { self.holoOptions.palette = .arctic }
                    self.worldParams.width = 512
                    let snap = try await kernel.generateWorld(params: self.worldParams)
                    self.worldSummary = snap.summary
                    self.lastWorldFields = snap.fields
                    self.worldAreas = snap.summary.areas ?? []
                    if modeArg == "world_areas" {
                        self.selectedAreaId = self.worldAreas.first?.id
                        self.worldProbe = try? await kernel.probeWorld(gx: Double(snap.summary.W) * 0.52, gy: Double(snap.summary.H) * 0.48)
                    }
                    let hf = try await kernel.buildHoloFields()
                    self.holoRenderer?.upload(fields: hf)
                    self.pendingReset3DCamera = true

                case "town3d", "town3d_painted", "town3d_line", "town3d_night", "town3d_weathered":
                    self.module = .settlement
                    self.settlementCanvasMode = .town3d
                    if modeArg == "town3d_painted" { self.town3DOptions.style = .painted }
                    else if modeArg == "town3d_line" { self.town3DOptions.style = .line }
                    else if modeArg == "town3d_night" { self.town3DOptions.style = .realistic; self.town3DOptions.timeOfDay = 22.0 }
                    else if modeArg == "town3d_weathered" { self.town3DOptions.style = .realistic; self.town3DOptions.wear = 1.0 }
                    self.metalRenderer?.clearTerrainForNonWorld()
                    self.metalRenderer?.useHybridMetalTerrain = false
                    let sum = try await kernel.generateSettlement(params: self.settlementParams)
                    self.settlementSummary = sum
                    self.timelinePop = sum.population
                    let buffers = try await kernel.buildTown3D(groundStyleId: self.settleTheme)
                    self.town3DRenderer?.upload(buffers: buffers)
                    let gPacket = try await kernel.buildTown3DGroundTexture(styleId: self.settleTheme, maxDimensionPx: 2048)
                    self.town3DRenderer?.uploadGroundTexture(packet: gPacket)
                    self.pendingReset3DCamera = true

                case "settlement":
                    self.module = .settlement
                    self.metalRenderer?.clearTerrainForNonWorld()
                    self.metalRenderer?.useHybridMetalTerrain = false
                    let sum = try await kernel.generateSettlement(params: self.settlementParams)
                    self.settlementSummary = sum
                    let packet = try await kernel.rasterizeSettlementVector(styleId: self.settleTheme, opts: self.settleOpts, maxDimensionPx: 2048)
                    self.metalRenderer?.uploadVectorOverlay(packet: packet)

                case "grow":
                    self.module = .grow
                    self.metalRenderer?.clearTerrainForNonWorld()
                    self.metalRenderer?.useHybridMetalTerrain = false
                    _ = try await kernel.initGrow(params: self.growParams)
                    let sum = try await kernel.stepGrow(steps: 45)
                    self.growSummary = sum
                    let packet = try await kernel.rasterizeGrowVector(styleId: self.growTheme, maxDimensionPx: 2048)
                    self.metalRenderer?.uploadVectorOverlay(packet: packet)

                default:
                    self.module = .world
                    if modeArg == "world_nature" { self.worldTab = .nature }
                    else if modeArg == "world_areas" {
                        self.worldTab = .nature
                        self.worldCanvasMode = .areas
                    }
                    else if modeArg == "world_human" { self.worldTab = .human }
                    else if modeArg == "world_appearance" { self.worldTab = .appearance }
                    else if modeArg == "world_vector" { self.pipelineMode = .pureVector }
                    self.worldParams.width = 512
                    let snap = try await kernel.generateWorld(params: self.worldParams)
                    self.worldSummary = snap.summary
                    self.lastWorldFields = snap.fields
                    self.worldAreas = snap.summary.areas ?? []
                    if modeArg == "world_areas" {
                        self.selectedAreaId = self.worldAreas.first?.id
                        self.worldProbe = try? await kernel.probeWorld(gx: Double(snap.summary.W) * 0.52, gy: Double(snap.summary.H) * 0.48)
                    }
                    if let styleObj = cat.atlasStyles.first(where: { $0.id == self.atlasStyle }) {
                        self.metalRenderer?.setStyle(id: self.atlasStyle, paperRGB: styleObj.paperRGB)
                    }
                    self.metalRenderer?.useHybridMetalTerrain = (self.pipelineMode == .metalHybrid)
                    self.metalRenderer?.uploadWorldFields(snap.fields)
                    let packet = try await kernel.rasterizeWorldVector(styleId: self.atlasStyle, opts: self.atlasOpts, scale: 2, maxDimensionPx: 2048, skipBaseMapFills: self.pipelineMode == .metalHybrid)
                    self.metalRenderer?.uploadVectorOverlay(packet: packet)
                }

                // Synchronously render dynamic 2D labels, chrome (live scalebar/ticks), and zoomed LOD detail for headless inspection
                if !self.isActive3DMode, let sc = sceneController, let renderer = self.metalRenderer {
                    sc.fitMapToViewport(viewportPt: viewportPt, animated: false)
                    let innerRect = sc.stageInnerRect(viewportPt: viewportPt)
                    if zoomMul > 1.01 {
                        sc.camera.zoom(by: Float(zoomMul), aroundScreenPt: CGPoint(x: innerRect.midX, y: innerRect.midY))
                    }
                    self.pendingFitToSheet = false
                    let frameBox = renderer.computeFrameBox(camera: sc.camera, stageInnerRect: innerRect)
                    let dpr = self.lastBackingScale
                    let k = Double(sc.camera.zoom)
                    let ox = -Double(sc.camera.originWorldPt.x) * k
                    let oy = -Double(sc.camera.originWorldPt.y) * k
                    let styleId: String
                    let ornaments: Bool
                    let optsJSON: String
                    switch self.module {
                    case .world:
                        styleId = self.atlasStyle
                        ornaments = self.atlasOpts.ornaments
                        optsJSON = "{}"
                    case .settlement:
                        styleId = self.settleTheme
                        ornaments = self.settleOpts.ornaments
                        optsJSON = (try? String(data: JSONEncoder().encode(self.settleOpts), encoding: .utf8)) ?? "{}"
                    case .grow:
                        styleId = self.growTheme
                        ornaments = true
                        optsJSON = "{}"
                    }
                    let chromePacket = try await kernel.renderViewportLabelsAndChrome(
                        module: self.module.rawValue,
                        styleId: styleId,
                        optsJSON: optsJSON,
                        viewW: Double(viewportPt.width),
                        viewH: Double(viewportPt.height),
                        dpr: dpr,
                        ox: ox,
                        oy: oy,
                        k: k,
                        boxX: Double(frameBox.minX),
                        boxY: Double(frameBox.minY),
                        boxW: Double(frameBox.width),
                        boxH: Double(frameBox.height),
                        ornaments: ornaments
                    )
                    renderer.uploadChromeLabelsOverlay(
                        packet: chromePacket,
                        cameraOriginWorldPt: sc.camera.originWorldPt,
                        cameraZoom: sc.camera.zoom
                    )

                    if (k * dpr) > (renderer.baseRasterScale * 1.05) {
                        let z = CGFloat(max(0.05, sc.camera.zoom))
                        let worldX0 = sc.camera.originWorldPt.x + frameBox.minX / z
                        let worldY0 = sc.camera.originWorldPt.y + frameBox.minY / z
                        let worldRect = CGRect(x: worldX0, y: worldY0, width: frameBox.width / z, height: frameBox.height / z)
                        let detailPacket = try await kernel.renderViewportDetail(
                            module: self.module.rawValue,
                            boxW: Double(frameBox.width),
                            boxH: Double(frameBox.height),
                            dpr: dpr,
                            ox: -Double(worldX0) * k,
                            oy: -Double(worldY0) * k,
                            k: k,
                            skipBaseFills: (self.module == .world && self.pipelineMode == .metalHybrid)
                        )
                        renderer.uploadDetailOverlay(packet: detailPacket, worldRect: worldRect, zoom: sc.camera.zoom)
                    }
                } else {
                    self.pendingFitToSheet = true
                }
                self.isBusy = false
                self.statusText = ""
            } catch {
                self.errorText = error.localizedDescription
            }
            sem.signal()
        }
        while sem.wait(timeout: .now()) == .timedOut {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        memoryMB = MemoryMetrics.physicalFootprintMB()
    }

    // MARK: - Native File Open / Save / Export

    private func currentProjectDocument() -> StoryKitProjectDocument {
        StoryKitProjectDocument(
            module: module.rawValue,
            worldParams: worldParams,
            atlasStyle: atlasStyle,
            atlasOpts: atlasOpts,
            settlementParams: settlementParams,
            settleTheme: settleTheme,
            settleOpts: settleOpts,
            growParams: growParams,
            growTheme: growTheme,
            worldEditsJSON: lastWorldEditsSnapshot,
            growStateJSON: nil,
            disabledPlugins: disabledPlugins.isEmpty ? nil : Array(disabledPlugins)
        )
    }

    private func applyProjectDocument(_ doc: StoryKitProjectDocument) {
        self.worldParams = doc.worldParams
        self.atlasStyle = doc.atlasStyle
        self.atlasOpts = doc.atlasOpts
        self.settlementParams = doc.settlementParams
        self.settleTheme = doc.settleTheme
        self.settleOpts = doc.settleOpts
        if let gp = doc.growParams { self.growParams = gp }
        if let gt = doc.growTheme { self.growTheme = gt }
        self.worldSource = doc.worldParams.earthReal ? .earthReal : (doc.worldParams.earth ? .earth : .random)
        self.module = StoryKitModule(rawValue: doc.module) ?? .world
        let savedEdits = doc.worldEditsJSON
        let savedGrow = doc.growStateJSON
        if let savedEdits, !savedEdits.isEmpty {
            self.lastWorldEditsSnapshot = savedEdits
            Task { [weak self] in
                guard let self else { return }
                try? await self.kernel.importWorldEditsJSON(savedEdits)
                if self.module == .world { self.regenerateWorld(keepTerrainEdits: false) }
            }
            if self.module == .world { return }
        }
        if let savedGrow, !savedGrow.isEmpty, self.module == .grow {
            Task { [weak self] in
                guard let self else { return }
                if let res = try? await self.kernel.growImportStateJSON(savedGrow), res.ok, let s = res.summary {
                    self.growSummary = s
                    self.rebuildGrowVectorOverlay()
                }
            }
            return
        }
        switch self.module {
        case .world: regenerateWorld()
        case .settlement: regenerateSettlement()
        case .grow: resetGrow()
        }
    }

    public func openProjectDialog() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "storykit") ?? .json,
            UTType(filenameExtension: "carto") ?? .json,
            .json,
        ]
        guard let window = NSApp.keyWindow ?? NSApp.windows.first else { return }
        panel.beginSheetModal(for: window) { [weak self] resp in
            if resp == .OK, let url = panel.url {
                Task { @MainActor in self?.openProjectFile(at: url) }
            }
        }
    }

    public func openProjectFile(at url: URL) {
        do {
            let data = try Data(contentsOf: url)
            let doc = try JSONDecoder().decode(StoryKitProjectDocument.self, from: data)
            applyProjectDocument(doc)
        } catch {
            errorText = "Failed to open project: \(error.localizedDescription)"
            requestRedraw()
        }
    }

    public func saveProjectDialog() {
        let doc = currentProjectDocument()
        guard let data = try? JSONEncoder().encode(doc) else { return }
        let baseName = (module == .world ? (worldSummary?.seed ?? worldParams.seed) : (module == .grow ? growParams.seed : settlementParams.seed))
        presentSavePanel(defaultName: "\(baseName).storykit", ext: "storykit", data: data)
    }

    public func exportDefaultMap() {
        let format = UserDefaults.standard.string(forKey: "defaultExportFormat") ?? "png"
        if format == "svg" { exportSVG() } else { exportPNG() }
    }

    public func exportSVG() {
        let currentMod = module
        let style = atlasStyle
        let aOpts = atlasOpts
        let sTheme = settleTheme
        let sOpts = settleOpts
        let gTheme = growTheme
        let baseName = (currentMod == .world ? (worldSummary?.seed ?? "world") : (currentMod == .grow ? growParams.seed : settlementParams.seed))
        Task { [weak self] in
            guard let self else { return }
            do {
                let svg: String
                switch currentMod {
                case .world: svg = try await kernel.exportWorldSVG(styleId: style, opts: aOpts, scale: 2)
                case .settlement: svg = try await kernel.exportSettlementSVG(styleId: sTheme, opts: sOpts)
                case .grow: svg = try await kernel.exportGrowSVG(styleId: gTheme)
                }
                if let data = svg.data(using: .utf8) {
                    self.presentSavePanel(defaultName: "\(baseName).svg", ext: "svg", data: data)
                }
            } catch {
                self.errorText = error.localizedDescription
                self.requestRedraw()
            }
        }
    }

    public func exportPNG() {
        let currentMod = module
        let style = atlasStyle
        let aOpts = atlasOpts
        let sTheme = settleTheme
        let sOpts = settleOpts
        let gTheme = growTheme
        let baseName = (currentMod == .world ? (worldSummary?.seed ?? "world") : (currentMod == .grow ? growParams.seed : settlementParams.seed))
        let maxPx: Int = {
            let v = UserDefaults.standard.integer(forKey: "exportPNGMaxPx")
            return [2048, 3200, 4096, 6144].contains(v) ? v : 3200
        }()
        Task { [weak self] in
            guard let self else { return }
            do {
                let packet: RasterizedMapPacket
                switch currentMod {
                case .world:
                    packet = try await kernel.rasterizeWorldVector(styleId: style, opts: aOpts, scale: 2, maxDimensionPx: maxPx, skipBaseMapFills: false, viewerMode: false)
                case .settlement:
                    packet = try await kernel.rasterizeSettlementVector(styleId: sTheme, opts: sOpts, maxDimensionPx: maxPx, viewerMode: false)
                case .grow:
                    packet = try await kernel.rasterizeGrowVector(styleId: gTheme, maxDimensionPx: maxPx, viewerMode: false)
                }
                let pngData: Data? = await Task.detached(priority: .userInitiated) {
                    guard let cgImage = VectorDisplayListRasterizer.makeCGImage(from: packet.raster) else { return nil }
                    let out = NSMutableData()
                    guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
                    CGImageDestinationAddImage(dest, cgImage, nil)
                    guard CGImageDestinationFinalize(dest) else { return nil }
                    return out as Data
                }.value
                if let pngData {
                    self.presentSavePanel(defaultName: "\(baseName).png", ext: "png", data: pngData)
                }
            } catch {
                self.errorText = error.localizedDescription
                self.requestRedraw()
            }
        }
    }

    private func presentSavePanel(defaultName: String, ext: String, data: Data) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = defaultName
        panel.isExtensionHidden = false
        if let utType = UTType(filenameExtension: ext) {
            panel.allowedContentTypes = [utType]
        }
        if let defaultDir = UserDefaults.standard.string(forKey: "defaultExportDirectory"), !defaultDir.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: defaultDir)
        }
        guard let window = NSApp.keyWindow ?? NSApp.windows.first else { return }
        panel.beginSheetModal(for: window) { resp in
            if resp == .OK, let url = panel.url {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    // MARK: - Utilities

    public func localized(_ zh: String, _ en: String, _ ja: String) -> String {
        switch language {
        case "zh": return zh
        case "ja": return ja
        default: return en
        }
    }

    private static func makeRandomSeed() -> String {
        let syllables = ["au", "rel", "val", "dor", "th", "kor", "mir", "sol", "ven", "kal", "nor", "eld", "ash", "rin", "mar", "bel"]
        let count = Int.random(in: 2...3)
        return (0..<count).map { _ in syllables.randomElement()! }.joined() + "-\(Int.random(in: 10...99))"
    }
}

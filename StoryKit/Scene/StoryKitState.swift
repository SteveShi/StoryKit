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
    public var pipelineMode: WorldRenderPipelineMode = .metalHybrid
    public var worldSource: WorldSourceMode = .random
    public var activePresetID: String = "continent"
    public var language: String
    public var isLightMode: Bool = false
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
    private var generationToken: UInt64 = 0
    internal var earthPrepared = false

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
        return renderer.encodePreGlass(
            pass: pass,
            camera: sceneController.camera,
            viewportPt: viewportPt,
            isLightMode: isLightMode
        )
    }

    public func applyUserDefaultsToParams() {
        let defaults = UserDefaults.standard
        let quality = defaults.string(forKey: "quality") ?? "high"
        switch quality {
        case "low": worldParams.width = 512
        case "medium": worldParams.width = 768
        default: worldParams.width = 768
        }
        applyPreferencesToRenderer()
    }

    public func applyPreferencesToRenderer() {
        let defaults = UserDefaults.standard
        let softness = defaults.object(forKey: "shadowSoftness") != nil ? Float(defaults.double(forKey: "shadowSoftness")) : 3.0
        let dayCycle = defaults.bool(forKey: "dayCycle")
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
        let oldWidth = worldParams.width
        applyUserDefaultsToParams()

        if newLang != language {
            setLanguage(newLang)
            return
        }
        if newStyle != atlasStyle {
            selectAtlasStyle(newStyle)
        }
        if oldWidth != worldParams.width && module == .world {
            clearTerrainEdits(regenerate: false)
            regenerateWorld()
        } else {
            applyPreferencesToRenderer()
        }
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

    public func runHeadlessBootstrapSync(modeArg: String = "world") {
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
                    if let styleObj = cat.atlasStyles.first(where: { $0.id == self.atlasStyle }) {
                        self.metalRenderer?.setStyle(id: self.atlasStyle, paperRGB: styleObj.paperRGB)
                    }
                    self.metalRenderer?.useHybridMetalTerrain = true
                    self.metalRenderer?.uploadWorldFields(snap.fields)
                    let packet = try await kernel.rasterizeWorldVector(styleId: self.atlasStyle, opts: self.atlasOpts, scale: 2, maxDimensionPx: 2048, skipBaseMapFills: true)
                    self.metalRenderer?.uploadVectorOverlay(packet: packet)

                case "aerial", "aerial_dusk", "aerial_night", "aerial_mono":
                    self.module = .world
                    self.worldCanvasMode = .aerial
                    if modeArg == "aerial_dusk" { self.aerialOptions.timeOfDay = 18.2 }
                    else if modeArg == "aerial_night" { self.aerialOptions.timeOfDay = 22.0 }
                    else if modeArg == "aerial_mono" { self.aerialOptions.look = .mono }
                    self.worldParams.width = 512
                    let snap = try await kernel.generateWorld(params: self.worldParams)
                    self.worldSummary = snap.summary
                    self.lastWorldFields = snap.fields
                    self.aerialRenderer?.upload(fields: snap.fields, summary: snap.summary)
                    self.pendingReset3DCamera = true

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
                    let hf = try await kernel.buildHoloFields()
                    self.holoRenderer?.upload(fields: hf)
                    self.pendingReset3DCamera = true

                case "town3d", "town3d_painted", "town3d_line", "town3d_night":
                    self.module = .settlement
                    self.settlementCanvasMode = .town3d
                    if modeArg == "town3d_painted" { self.town3DOptions.style = .painted }
                    else if modeArg == "town3d_line" { self.town3DOptions.style = .line }
                    else if modeArg == "town3d_night" { self.town3DOptions.style = .realistic; self.town3DOptions.timeOfDay = 22.0 }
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
                    else if modeArg == "world_human" { self.worldTab = .human }
                    else if modeArg == "world_appearance" { self.worldTab = .appearance }
                    self.worldParams.width = 512
                    let snap = try await kernel.generateWorld(params: self.worldParams)
                    self.worldSummary = snap.summary
                    self.lastWorldFields = snap.fields
                    if let styleObj = cat.atlasStyles.first(where: { $0.id == self.atlasStyle }) {
                        self.metalRenderer?.setStyle(id: self.atlasStyle, paperRGB: styleObj.paperRGB)
                    }
                    self.metalRenderer?.useHybridMetalTerrain = (self.pipelineMode == .metalHybrid)
                    self.metalRenderer?.uploadWorldFields(snap.fields)
                    let packet = try await kernel.rasterizeWorldVector(styleId: self.atlasStyle, opts: self.atlasOpts, scale: 2, maxDimensionPx: 2048, skipBaseMapFills: self.pipelineMode == .metalHybrid)
                    self.metalRenderer?.uploadVectorOverlay(packet: packet)
                }
                self.pendingFitToSheet = true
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
        Task { [weak self] in
            guard let self else { return }
            do {
                let packet: RasterizedMapPacket
                switch currentMod {
                case .world:
                    packet = try await kernel.rasterizeWorldVector(styleId: style, opts: aOpts, scale: 2, maxDimensionPx: 3200, skipBaseMapFills: false)
                case .settlement:
                    packet = try await kernel.rasterizeSettlementVector(styleId: sTheme, opts: sOpts, maxDimensionPx: 3200)
                case .grow:
                    packet = try await kernel.rasterizeGrowVector(styleId: gTheme, maxDimensionPx: 3200)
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

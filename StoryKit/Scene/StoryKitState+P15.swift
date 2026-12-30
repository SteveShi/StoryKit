import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - P1.5 Full 2D Interactive Actions (World, Settlement, Grow, Plugins, Undo/Redo, Probe)

extension StoryKitStore {

    // MARK: - World Tabs, Canvas Modes & Tools

    public func effectiveEditorBaseView() -> EditorBaseView {
        if editorBaseView != .auto { return editorBaseView }
        switch worldBrushTool {
        case .raise, .lower, .flatten: return .elevation
        case .warm, .cool: return .temperature
        case .wet, .dry: return .rain
        case .continentPick, .continentNew, .continentAdd, .continentRemove: return .regions
        case .sketchLand, .sketchSea, .sketchRidge: return .sketch
        case .pan, .placePick, .placeAdd: return .relief
        }
    }

    public func syncEditorRendererMode() {
        guard let renderer = metalRenderer else { return }
        if module == .world && worldCanvasMode == .edit {
            renderer.hideVectorOverlay = true
            switch effectiveEditorBaseView() {
            case .auto, .relief: renderer.editorThematicMode = 1
            case .elevation: renderer.editorThematicMode = 2
            case .temperature: renderer.editorThematicMode = 3
            case .rain: renderer.editorThematicMode = 4
            case .regions: renderer.editorThematicMode = 5
            case .sketch: renderer.editorThematicMode = 6
            }
        } else {
            renderer.hideVectorOverlay = false
            renderer.editorThematicMode = 0
        }
        renderer.isTerrainDirty = true
        requestRedraw()
    }

    public func setEditorBaseView(_ view: EditorBaseView) {
        editorBaseView = view
        syncEditorRendererMode()
    }

    public func setWorldBrushTool(_ tool: WorldBrushTool) {
        worldBrushTool = tool
        switch tool {
        case .raise: brushTool = .raise
        case .lower: brushTool = .lower
        case .flatten: brushTool = .flatten
        default: brushTool = .pan
        }
        if tool != .pan && module == .world {
            worldCanvasMode = .edit
        }
        if tool == .pan {
            metalRenderer?.brushRadiusScreenPt = 0
        }
        syncEditorRendererMode()
    }

    public func setWorldCanvasMode(_ mode: WorldCanvasMode) {
        guard worldCanvasMode != mode else { return }
        let wasHolo = (worldCanvasMode == .holo)
        let wasAerial = (worldCanvasMode == .aerial)
        worldCanvasMode = mode
        if wasHolo && mode != .holo {
            threeDTask?.cancel()
            holoRenderer?.releaseTransientGPUResources()
        }
        if wasAerial && mode != .aerial {
            aerialRenderer?.releaseTransientGPUResources()
        }
        if mode == .paper {
            worldBrushTool = .pan
            brushTool = .pan
            selectedEditLabelIndex = nil
            metalRenderer?.brushRadiusScreenPt = 0
        } else if mode == .aerial {
            worldBrushTool = .pan
            brushTool = .pan
            selectedEditLabelIndex = nil
            activePlaceCard = nil
            metalRenderer?.brushRadiusScreenPt = 0
            metalRenderer?.clearDynamicOverlays()
            pendingReset3DCamera = true
            rebuildAerial3D()
        } else if mode == .holo {
            worldBrushTool = .pan
            brushTool = .pan
            selectedEditLabelIndex = nil
            activePlaceCard = nil
            metalRenderer?.brushRadiusScreenPt = 0
            metalRenderer?.clearDynamicOverlays()
            pendingReset3DCamera = true
            rebuildHolo3D()
        } else if mode == .areas {
            worldBrushTool = .pan
            brushTool = .pan
            selectedEditLabelIndex = nil
            worldTab = .nature
            Task { [weak self] in
                guard let self else { return }
                if let areas = try? await self.kernel.getWorldAreas() {
                    self.worldAreas = areas
                    if self.selectedAreaId == nil { self.selectedAreaId = areas.first?.id }
                    self.requestRedraw()
                }
            }
        } else if mode == .edit {
            if worldBrushTool == .pan {
                worldBrushTool = .raise
                brushTool = .raise
            }
        }
        syncEditorRendererMode()
    }

    public func setSettlementCanvasMode(_ mode: SettlementCanvasMode) {
        guard settlementCanvasMode != mode else { return }
        let was3D = (settlementCanvasMode == .town3d)
        settlementCanvasMode = mode
        settlementRegionsMode = (mode == .regions)
        if was3D && mode != .town3d {
            threeDTask?.cancel()
            town3DRenderer?.releaseTransientGPUResources()
        }
        if mode == .regions {
            settlementTab = .regions
        } else if mode == .town3d {
            metalRenderer?.clearDynamicOverlays()
            pendingReset3DCamera = true
            rebuildTown3D()
        }
        requestRedraw()
    }

    public func rebuildAerial3D() {
        guard module == .world, let fields = lastWorldFields else { return }
        threeDTask?.cancel()
        isBusy = true
        statusText = localized("正在烘焙 3D 鸟瞰地貌与森林…", "Baking 3D aerial terrain & forests…", "3D 鳥瞰地形・森林を構築中…")
        requestRedraw()

        let sum = worldSummary
        threeDTask = Task { [weak self] in
            guard let self else { return }
            do {
                let bundle = try await self.kernel.buildAerialBundle()
                guard !Task.isCancelled else { return }
                self.aerialRenderer?.upload(fields: fields, summary: sum, bundle: bundle)
                self.isBusy = false
                self.statusText = ""
                self.errorText = nil
                self.requestRedraw()
            } catch {
                guard !Task.isCancelled else { return }
                self.aerialRenderer?.upload(fields: fields, summary: sum, bundle: nil)
                self.isBusy = false
                self.statusText = ""
                self.errorText = error.localizedDescription
                self.requestRedraw()
            }
        }
    }

    public func rebuildHolo3D() {
        guard module == .world, worldSummary != nil else { return }
        threeDTask?.cancel()
        isBusy = true
        statusText = localized("正在构建 3D 全息地形…", "Building 3D hologram…", "3D ホログラム構築中…")
        requestRedraw()

        threeDTask = Task { [weak self] in
            guard let self else { return }
            do {
                let fields = try await self.kernel.buildHoloFields()
                guard !Task.isCancelled else { return }
                self.holoRenderer?.upload(fields: fields)
                self.isBusy = false
                self.statusText = ""
                self.errorText = nil
                self.requestRedraw()
            } catch {
                self.isBusy = false
                self.statusText = ""
                self.errorText = error.localizedDescription
                self.requestRedraw()
            }
        }
    }

    public func rebuildTown3D(groundOnly: Bool = false) {
        guard module == .settlement, settlementSummary != nil else { return }
        threeDTask?.cancel()
        let theme = settleTheme
        isBusy = true
        statusText = localized(
            groundOnly ? "正在更新 3D 地表纹理…" : "正在构建 3D 聚落沙盘…",
            groundOnly ? "Updating 3D ground texture…" : "Building 3D town diorama…",
            groundOnly ? "3D 地表テクスチャ更新中…" : "3D 集落ジオラマ構築中…"
        )
        requestRedraw()

        threeDTask = Task { [weak self] in
            guard let self else { return }
            do {
                if !groundOnly || self.town3DRenderer?.hasData != true {
                    let buffers = try await self.kernel.buildTown3D(groundStyleId: theme)
                    guard !Task.isCancelled else { return }
                    self.town3DRenderer?.upload(buffers: buffers)
                }
                let gPacket = try await self.kernel.buildTown3DGroundTexture(styleId: theme, maxDimensionPx: 2048)
                guard !Task.isCancelled else { return }
                self.town3DRenderer?.uploadGroundTexture(packet: gPacket)
                self.isBusy = false
                self.statusText = ""
                self.errorText = nil
                self.requestRedraw()
            } catch {
                self.isBusy = false
                self.statusText = ""
                self.errorText = error.localizedDescription
                self.requestRedraw()
            }
        }
    }

    public func pushWorldEditUndoSnapshot() {
        Task { [weak self] in
            guard let self else { return }
            if let snap = try? await self.kernel.exportWorldEditsJSON() {
                self.lastWorldEditsSnapshot = snap
                self.worldEditUndoStack.append(snap)
                if self.worldEditUndoStack.count > 40 { self.worldEditUndoStack.removeFirst() }
                self.worldEditRedoStack.removeAll()
            }
        }
    }

    public func undoWorldEdit() {
        guard let prev = worldEditUndoStack.popLast() else { return }
        Task { [weak self] in
            guard let self else { return }
            if let cur = try? await self.kernel.exportWorldEditsJSON() {
                self.worldEditRedoStack.append(cur)
            }
            try? await self.kernel.importWorldEditsJSON(prev)
            self.lastWorldEditsSnapshot = prev
            self.regenerateWorld(keepTerrainEdits: false)
        }
    }

    public func redoWorldEdit() {
        guard let next = worldEditRedoStack.popLast() else { return }
        Task { [weak self] in
            guard let self else { return }
            if let cur = try? await self.kernel.exportWorldEditsJSON() {
                self.worldEditUndoStack.append(cur)
            }
            try? await self.kernel.importWorldEditsJSON(next)
            self.lastWorldEditsSnapshot = next
            self.regenerateWorld(keepTerrainEdits: false)
        }
    }

    // MARK: - Climate Brushes

    public func applyClimateBrushDab(gridX: Float, gridY: Float) {
        let toolName: String
        let isTemp: Bool
        let sign: Float
        switch worldBrushTool {
        case .warm: toolName = "warm"; isTemp = true; sign = 1
        case .cool: toolName = "cool"; isTemp = true; sign = -1
        case .wet: toolName = "wet"; isTemp = false; sign = 1
        case .dry: toolName = "dry"; isTemp = false; sign = -1
        default: return
        }
        // Instant 120 Hz Metal GPU thematic preview
        if let fields = lastWorldFields {
            let W = fields.width, H = fields.height, N = W * H
            let r = max(2.0, brushRadiusCells)
            let r2 = r * r
            let step = (isTemp ? Float(20.0) : Float(2.0)) * Float(max(0.05, min(1.0, climateBrushStrength))) * 0.1 * sign
            let x0 = max(0, Int(floor(gridX - r))), x1 = min(W - 1, Int(ceil(gridX + r)))
            let y0 = max(0, Int(floor(gridY - r))), y1 = min(H - 1, Int(ceil(gridY + r)))
            if isTemp {
                if liveTempEditDelta.count != N { liveTempEditDelta = [Float](repeating: 0, count: N) }
                for y in y0...y1 {
                    let dy = Float(y) - gridY
                    for x in x0...x1 {
                        let dx = Float(x) - gridX
                        let d2 = dx * dx + dy * dy
                        if d2 >= r2 { continue }
                        let f = (1.0 - d2 / r2); let ff = f * f
                        liveTempEditDelta[y * W + x] = max(-40, min(40, liveTempEditDelta[y * W + x] + step * ff))
                    }
                }
            } else {
                if liveRainEditDelta.count != N { liveRainEditDelta = [Float](repeating: 0, count: N) }
                for y in y0...y1 {
                    let dy = Float(y) - gridY
                    for x in x0...x1 {
                        let dx = Float(x) - gridX
                        let d2 = dx * dx + dy * dy
                        if d2 >= r2 { continue }
                        let f = (1.0 - d2 / r2); let ff = f * f
                        liveRainEditDelta[y * W + x] = max(-3, min(3, liveRainEditDelta[y * W + x] + step * ff))
                    }
                }
            }
            metalRenderer?.updateLiveClimateDelta(
                temp: liveTempEditDelta.isEmpty ? nil : liveTempEditDelta,
                rain: liveRainEditDelta.isEmpty ? nil : liveRainEditDelta
            )
            requestRedraw()
        }
        let rad = Double(brushRadiusCells)
        let str = climateBrushStrength
        Task { [weak self] in
            guard let self else { return }
            try? await self.kernel.applyClimateBrush(tool: toolName, gx: Double(gridX), gy: Double(gridY), radius: rad, strength: str)
        }
    }

    public func commitClimateBrushStroke() {
        pushWorldEditUndoSnapshot()
        regenerateWorld(keepTerrainEdits: hasTerrainEdits)
    }

    public func clearClimateEdits() {
        pushWorldEditUndoSnapshot()
        Task { [weak self] in
            guard let self else { return }
            try? await self.kernel.clearClimateEdits()
            self.regenerateWorld(keepTerrainEdits: self.hasTerrainEdits)
        }
    }

    // MARK: - Continents

    public func runAutoContinents() {
        pushWorldEditUndoSnapshot()
        let neck = continentNeck
        Task { [weak self] in
            guard let self else { return }
            if let list = try? await self.kernel.autoContinents(neck: neck) {
                self.worldContinents = list
                if self.selectedContinentId < 0, let first = list.first {
                    self.selectedContinentId = first.id
                }
                if let regs = await self.kernel.extractWorldRegionsBuffer() {
                    self.metalRenderer?.updateLiveRegions(regs)
                }
                self.regenerateWorld(keepTerrainEdits: self.hasTerrainEdits)
            }
        }
    }

    public func applyContinentBrushAt(gridX: Float, gridY: Float, commit: Bool) {
        let toolName: String
        switch worldBrushTool {
        case .continentPick: toolName = "pick"
        case .continentNew: toolName = "continent"
        case .continentAdd: toolName = "add"
        case .continentRemove: toolName = "remove"
        default: return
        }
        let curId = selectedContinentId
        let rad = Double(brushRadiusCells)
        Task { [weak self] in
            guard let self else { return }
            if let res = try? await self.kernel.applyContinentBrush(tool: toolName, continentId: curId, gx: Double(gridX), gy: Double(gridY), radius: rad) {
                self.selectedContinentId = res.selectedId
                self.worldContinents = res.continents
                if let regs = await self.kernel.extractWorldRegionsBuffer() {
                    self.metalRenderer?.updateLiveRegions(regs)
                }
                if commit {
                    self.pushWorldEditUndoSnapshot()
                    self.rebuildWorldVectorOverlay()
                } else {
                    self.requestRedraw()
                }
            }
        }
    }

    public func renameSelectedContinent(name: String, zh: String, ja: String) {
        guard selectedContinentId >= 0 else { return }
        let cid = selectedContinentId
        Task { [weak self] in
            guard let self else { return }
            if let list = try? await self.kernel.renameContinent(id: cid, name: name, zh: zh, ja: ja) {
                self.worldContinents = list
                self.rebuildWorldVectorOverlay()
            }
        }
    }

    public func deleteSelectedContinent() {
        guard selectedContinentId >= 0 else { return }
        let cid = selectedContinentId
        pushWorldEditUndoSnapshot()
        Task { [weak self] in
            guard let self else { return }
            if let list = try? await self.kernel.deleteContinent(id: cid) {
                self.worldContinents = list
                self.selectedContinentId = list.first?.id ?? -1
                self.rebuildWorldVectorOverlay()
            }
        }
    }

    // MARK: - Geographic Areas

    public func resetWorldAreas() {
        pushWorldEditUndoSnapshot()
        Task { [weak self] in
            guard let self else { return }
            if let areas = try? await self.kernel.resetWorldAreas() {
                self.worldAreas = areas
                self.selectedAreaId = areas.first?.id
                self.rebuildWorldVectorOverlay()
            }
        }
    }

    public func addWorldAreaAt(gx: Double, gy: Double) {
        pushWorldEditUndoSnapshot()
        let kind = newAreaKind
        Task { [weak self] in
            guard let self else { return }
            if let areas = try? await self.kernel.addWorldArea(kind: kind, gx: gx, gy: gy) {
                self.worldAreas = areas
                self.selectedAreaId = areas.last?.id
                self.rebuildWorldVectorOverlay()
            }
        }
    }

    public func updateWorldArea(_ area: WorldAreaModel) {
        if let idx = worldAreas.firstIndex(where: { $0.id == area.id }) {
            worldAreas[idx] = area
        }
        Task { [weak self] in
            guard let self else { return }
            if let areas = try? await self.kernel.updateWorldArea(area) {
                self.worldAreas = areas
                self.rebuildWorldVectorOverlay()
            }
        }
    }

    public func deleteSelectedWorldArea() {
        guard let sid = selectedAreaId else { return }
        pushWorldEditUndoSnapshot()
        Task { [weak self] in
            guard let self else { return }
            if let areas = try? await self.kernel.deleteWorldArea(id: sid) {
                self.worldAreas = areas
                self.selectedAreaId = areas.first?.id
                self.rebuildWorldVectorOverlay()
            }
        }
    }

    // MARK: - Custom Places, Freeze Terrain & Sketch

    public func addCustomPlaceAt(gx: Double, gy: Double, kind: String = "city") {
        pushWorldEditUndoSnapshot()
        let defaultName = localized("新城", "Newhaven", "新町")
        Task { [weak self] in
            guard let self else { return }
            if let sum = try? await self.kernel.addCustomPlace(name: defaultName, kind: kind, gx: gx, gy: gy) {
                self.worldSummary = sum
                self.rebuildWorldVectorOverlay()
            }
        }
    }

    public func deletePlace(labelIndex: Int) {
        pushWorldEditUndoSnapshot()
        Task { [weak self] in
            guard let self else { return }
            if let sum = try? await self.kernel.deletePlace(labelIndex: labelIndex) {
                self.worldSummary = sum
                self.activePlaceCard = nil
                self.selectedEditLabelIndex = nil
                self.rebuildWorldVectorOverlay()
            }
        }
    }

    public func moveEditLabel(index: Int, gx: Double, gy: Double) {
        Task { [weak self] in
            guard let self else { return }
            if let sum = try? await self.kernel.movePlace(labelIndex: index, gx: gx, gy: gy) {
                self.worldSummary = sum
                self.requestRedraw()
            }
        }
    }

    public func renameEditLabel(index: Int, name: String, zh: String, kind: String) {
        pushWorldEditUndoSnapshot()
        Task { [weak self] in
            guard let self else { return }
            if let sum = try? await self.kernel.renamePlace(labelIndex: index, name: name, zh: zh, ja: "", kind: kind) {
                self.worldSummary = sum
                self.rebuildWorldVectorOverlay()
            }
        }
    }

    public func clearAllWorldEdits() {
        pushWorldEditUndoSnapshot()
        terrainEditDelta.removeAll(keepingCapacity: false)
        liveTempEditDelta.removeAll(keepingCapacity: false)
        liveRainEditDelta.removeAll(keepingCapacity: false)
        hasTerrainEdits = false
        selectedEditLabelIndex = nil
        worldContinents = []
        selectedContinentId = -1
        metalRenderer?.clearLiveTerrainEditDelta()
        metalRenderer?.updateLiveRegions(nil)
        Task { [weak self] in
            guard let self else { return }
            try? await self.kernel.clearAllWorldEdits()
            self.regenerateWorld(keepTerrainEdits: false)
        }
    }

    public func toggleFreezeTerrain() {
        let next = !(worldSummary?.hasFrozenTerrain ?? false)
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.kernel.freezeWorldTerrain(next)
            self.regenerateWorld(keepTerrainEdits: self.hasTerrainEdits)
        }
    }

    public func initWorldSketch(fromCurrent: Bool) {
        pushWorldEditUndoSnapshot()
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.kernel.initWorldSketch(fromCurrent: fromCurrent)
            self.worldCanvasMode = .edit
            self.setWorldBrushTool(.sketchLand)
            self.regenerateWorld(keepTerrainEdits: false)
        }
    }

    public func paintWorldSketchAt(gridX: Float, gridY: Float, commit: Bool) {
        let toolName: String
        switch worldBrushTool {
        case .sketchLand: toolName = "land"
        case .sketchSea: toolName = "sea"
        case .sketchRidge: toolName = "ridge"
        default: return
        }
        let rad = Double(brushRadiusCells)
        let h = sketchHeight
        let w = sketchWidthKm
        Task { [weak self] in
            guard let self else { return }
            try? await self.kernel.paintWorldSketch(tool: toolName, gx: Double(gridX), gy: Double(gridY), radius: rad, height: h, widthKm: w)
            if commit {
                self.pushWorldEditUndoSnapshot()
                self.regenerateWorld(keepTerrainEdits: false)
            }
        }
    }

    public func clearWorldSketch() {
        pushWorldEditUndoSnapshot()
        Task { [weak self] in
            guard let self else { return }
            try? await self.kernel.clearWorldSketch()
            self.regenerateWorld(keepTerrainEdits: false)
        }
    }

    // MARK: - World Probe, PlaceCard, Enter Settlement, Setting/Naming/Font/Plugins

    public func probeWorldAt(gridX: Float, gridY: Float) {
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 28_000_000) // ~35 Hz throttle
            guard !Task.isCancelled else { return }
            if let card = try? await self.kernel.probeWorld(gx: Double(gridX), gy: Double(gridY)) {
                guard !Task.isCancelled else { return }
                self.worldProbe = card.title.isEmpty && card.rows.isEmpty ? nil : card
                self.requestRedraw()
            }
        }
    }

    public func openPlaceCard(labelIndex: Int) {
        Task { [weak self] in
            guard let self else { return }
            if let card = try? await self.kernel.placeCard(labelIndex: labelIndex) {
                self.activePlaceCard = card
                self.requestRedraw()
            }
        }
    }

    public func enterPlaceIntoSettlement(_ card: PlaceCardModel) {
        enteredFromWorldPlace = card
        activePlaceCard = nil
        if let sp = card.settlementParams {
            settlementParams = sp
        } else {
            settlementParams.seed = "\(worldParams.seed)-\(card.name.lowercased())"
            settlementParams.population = card.population
            settlementParams.culture = card.cultureId
            settlementParams.capital = (card.kind == "capital")
            settlementParams.name = card.name
            settlementParams.nameZh = card.zh
            settlementParams.nameJa = card.ja
        }
        module = .settlement
        brushTool = .pan
        worldBrushTool = .pan
        regenerateSettlement()
    }

    public func returnToWorldFromSettlement() {
        enteredFromWorldPlace = nil
        switchModule(.world)
    }

    public func selectFontPreset(_ id: String) {
        guard atlasOpts.fontPreset != id else { return }
        atlasOpts.fontPreset = id
        Task { [weak self] in
            guard let self else { return }
            try? await self.kernel.setFontPreset(id)
            self.rebuildWorldVectorOverlay()
        }
    }

    public func selectWorldSetting(_ id: String) {
        guard worldParams.setting != id else { return }
        worldParams.setting = id
        Task { [weak self] in
            guard let self else { return }
            if let choices = try? await self.kernel.getNamingChoices(settingId: id) {
                self.namingChoices = choices
            }
            self.regenerateWorld(keepTerrainEdits: self.hasTerrainEdits)
        }
    }

    public func selectWorldNaming(_ id: String) {
        guard worldParams.naming != id else { return }
        worldParams.naming = id
        regenerateWorld(keepTerrainEdits: hasTerrainEdits)
    }

    public func setAtlasPolitical(_ mode: String?) {
        atlasOpts.political = mode
        metalRenderer?.showPoliticalTint = (mode != nil)
        metalRenderer?.isTerrainDirty = true
        requestRedraw()
        rebuildWorldVectorOverlay()
    }

    public func togglePlugin(id: String) {
        guard let info = catalog?.pluginInfos.first(where: { $0.id == id }), !info.required else { return }
        if disabledPlugins.contains(id) {
            disabledPlugins.remove(id)
        } else {
            disabledPlugins.insert(id)
        }
        let disabledArr = Array(disabledPlugins)
        let lang = language
        isBusy = true
        statusText = localized("正在重载插件…", "Reloading plugins…", "プラグイン再読込中…")
        requestRedraw()
        Task { [weak self] in
            guard let self else { return }
            do {
                let cat = try await self.kernel.reconfigurePlugins(disabledIDs: disabledArr, language: lang)
                self.catalog = cat
                self.namingChoices = cat.namingStyles
                self.earthPrepared = false
                self.isBusy = false
                self.statusText = ""
                switch self.module {
                case .world: self.regenerateWorld()
                case .settlement: self.regenerateSettlement()
                case .grow: self.resetGrow()
                }
            } catch {
                self.isBusy = false
                self.errorText = error.localizedDescription
                self.requestRedraw()
            }
        }
    }

    // MARK: - Settlement P1.5 Actions (Features, Zoning Legend, Timeline, Regions, Probe)

    public func setSettlementFeatureCount(featureId: String, value: Int?) {
        if let value {
            settlementParams.counts[featureId] = max(0, value)
        } else {
            settlementParams.counts.removeValue(forKey: featureId)
        }
        regenerateSettlement()
    }

    public func resetSettlementFeatureCounts() {
        settlementParams.counts.removeAll()
        regenerateSettlement()
    }

    public func toggleSettlementLandUseHidden(_ id: String) {
        if let idx = settleOpts.hidden.firstIndex(of: id) {
            settleOpts.hidden.remove(at: idx)
        } else {
            settleOpts.hidden.append(id)
        }
        rebuildSettlementVectorOverlay()
    }

    public func seekSettlementTimeline(to pop: Int) {
        let clamped = max(30, pop)
        timelinePop = clamped
        if settlementCanvasMode == .town3d && settlementHistory != nil && town3DRenderer?.hasData == true {
            requestRedraw()
            return
        }
        let theme = settleTheme
        let opts = settleOpts
        Task { [weak self] in
            guard let self else { return }
            do {
                if self.settlementHistory == nil {
                    self.settlementHistory = try await self.kernel.initSettlementHistory()
                }
                let summary = try await self.kernel.seekSettlementHistory(pop: clamped)
                self.settlementSummary = summary
                let packet = try await self.kernel.rasterizeSettlementVector(styleId: theme, opts: opts, maxDimensionPx: 2048)
                self.metalRenderer?.uploadVectorOverlay(packet: packet)
                self.requestRedraw()
            } catch {
                self.errorText = error.localizedDescription
                self.requestRedraw()
            }
        }
    }

    public func toggleSettlementTimelinePlay() {
        if isTimelinePlaying {
            isTimelinePlaying = false
            timelineTask?.cancel()
            timelineTask = nil
            requestRedraw()
            return
        }
        isTimelinePlaying = true
        requestRedraw()
        timelineTask?.cancel()
        timelineTask = Task { [weak self] in
            guard let self else { return }
            do {
                if self.settlementHistory == nil {
                    self.settlementHistory = try await self.kernel.initSettlementHistory()
                }
                let info = self.settlementHistory ?? SettlementHistoryInfo(minPop: 30, maxPop: self.settlementParams.population, currentPop: 30)
                let minLog = log(Double(max(30, info.minPop)))
                let maxLog = log(Double(max(60, info.maxPop)))
                let steps = 28
                for step in 0...steps {
                    guard !Task.isCancelled, self.isTimelinePlaying else { break }
                    let frac = Double(step) / Double(steps)
                    let pop = Int(round(exp(minLog + (maxLog - minLog) * frac)))
                    self.timelinePop = pop
                    let sum = try await self.kernel.seekSettlementHistory(pop: pop)
                    self.settlementSummary = sum
                    let packet = try await self.kernel.rasterizeSettlementVector(styleId: self.settleTheme, opts: self.settleOpts, maxDimensionPx: 1600)
                    self.metalRenderer?.uploadVectorOverlay(packet: packet)
                    self.requestRedraw()
                    try? await Task.sleep(nanoseconds: 140_000_000)
                }
                self.isTimelinePlaying = false
                self.requestRedraw()
            } catch {
                self.isTimelinePlaying = false
                self.errorText = error.localizedDescription
                self.requestRedraw()
            }
        }
    }

    public func probeSettlementAt(wx: Double, wy: Double) {
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 35_000_000)
            guard !Task.isCancelled else { return }
            if let card = try? await self.kernel.probeSettlement(wx: wx, wy: wy) {
                guard !Task.isCancelled else { return }
                self.settlementProbe = card.title.isEmpty && card.rows.isEmpty ? nil : card
                self.requestRedraw()
            }
        }
    }

    public func resetSettlementRegions() {
        Task { [weak self] in
            guard let self else { return }
            if let regs = try? await self.kernel.resetSettlementRegions() {
                self.settlementRegions = regs
                self.selectedSettlementRegionId = regs.first?.id
                self.rebuildSettlementVectorOverlay()
            }
        }
    }

    public func addSettlementRegionAt(wx: Double, wy: Double) {
        Task { [weak self] in
            guard let self else { return }
            if let regs = try? await self.kernel.addSettlementRegion(wx: wx, wy: wy) {
                self.settlementRegions = regs
                self.selectedSettlementRegionId = regs.last?.id
                self.rebuildSettlementVectorOverlay()
            }
        }
    }

    public func updateSettlementRegion(_ reg: SettlementRegionModel) {
        if let idx = settlementRegions.firstIndex(where: { $0.id == reg.id }) {
            settlementRegions[idx] = reg
        }
        Task { [weak self] in
            guard let self else { return }
            if let regs = try? await self.kernel.updateSettlementRegion(reg) {
                self.settlementRegions = regs
                self.rebuildSettlementVectorOverlay()
            }
        }
    }

    public func deleteSelectedSettlementRegion() {
        guard let sid = selectedSettlementRegionId else { return }
        Task { [weak self] in
            guard let self else { return }
            if let regs = try? await self.kernel.deleteSettlementRegion(id: sid) {
                self.settlementRegions = regs
                self.selectedSettlementRegionId = regs.first?.id
                self.rebuildSettlementVectorOverlay()
            }
        }
    }

    // MARK: - Grow P1.5 Actions (Manual Tools, Playback, Rush, Undo/Redo, Export JSON)

    private func pushGrowUndoSnapshot() async {
        if let snap = try? await kernel.growExportStateJSON(), !snap.isEmpty, snap != "{}" {
            growUndoStack.append(snap)
            if growUndoStack.count > 60 { growUndoStack.removeFirst() }
            growRedoStack.removeAll()
        }
    }

    public func rushGrowToHorizon() {
        guard !isBusy else { return }
        isBusy = true
        statusText = localized("正在演进至目标规模…", "Growing to target horizon…", "目標規模まで成長中…")
        requestRedraw()
        Task { [weak self] in
            guard let self else { return }
            await self.pushGrowUndoSnapshot()
            do {
                let sum = try await self.kernel.rushGrowToHorizon(maxSteps: 500)
                self.growSummary = sum
                let packet = try await self.kernel.rasterizeGrowVector(styleId: self.growTheme, maxDimensionPx: 2304)
                self.metalRenderer?.uploadVectorOverlay(packet: packet)
                self.isBusy = false
                self.statusText = ""
                self.requestRedraw()
            } catch {
                self.isBusy = false
                self.errorText = error.localizedDescription
                self.requestRedraw()
            }
        }
    }

    public func updateGrowHorizonLive(_ horizon: Int) {
        growParams.horizon = horizon
        Task { [weak self] in
            guard let self else { return }
            if let sum = try? await self.kernel.setGrowHorizon(horizon) {
                self.growSummary = sum
                self.requestRedraw()
            }
        }
    }

    public func toggleGrowPlayback() {
        if isGrowPlaying {
            isGrowPlaying = false
            growPlayTask?.cancel()
            growPlayTask = nil
            requestRedraw()
            return
        }
        isGrowPlaying = true
        requestRedraw()
        growPlayTask?.cancel()
        growPlayTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.isGrowPlaying {
                let speed = max(2, self.growPlaySpeed)
                let batch = max(1, speed / 8)
                let sleepNs = UInt64(max(70_000_000, Int(1_000_000_000 / max(1, min(12, speed)))))
                do {
                    let sum = try await self.kernel.stepGrow(steps: batch)
                    self.growSummary = sum
                    let packet = try await self.kernel.rasterizeGrowVector(styleId: self.growTheme, maxDimensionPx: 1800)
                    self.metalRenderer?.uploadVectorOverlay(packet: packet)
                    self.requestRedraw()
                    if sum.completed {
                        self.isGrowPlaying = false
                        self.requestRedraw()
                        break
                    }
                } catch {
                    self.isGrowPlaying = false
                    self.errorText = error.localizedDescription
                    self.requestRedraw()
                    break
                }
                try? await Task.sleep(nanoseconds: sleepNs)
            }
        }
    }

    public func applyGrowClickAt(wx: Double, wy: Double) {
        switch growTool {
        case .select:
            Task { [weak self] in
                guard let self else { return }
                if let sel = try? await self.kernel.growSelectAt(wx: wx, wy: wy) {
                    self.growSelection = (sel.kind == "none") ? nil : sel
                    self.requestRedraw()
                }
            }
        case .road:
            growRoadDraftPts.append([wx, wy])
            requestRedraw()
        case .build:
            let use = growBuildUse
            Task { [weak self] in
                guard let self else { return }
                await self.pushGrowUndoSnapshot()
                if let res = try? await self.kernel.growPlaceAt(use: use, wx: wx, wy: wy) {
                    if let s = res.summary { self.growSummary = s }
                    self.errorText = res.ok ? nil : res.error
                    if res.ok { self.rebuildGrowVectorOverlay() } else { self.requestRedraw() }
                }
            }
        case .terrain:
            let brush = growTerrainBrush
            let rad = Double(growBrushRadius)
            Task { [weak self] in
                guard let self else { return }
                await self.pushGrowUndoSnapshot()
                if let res = try? await self.kernel.growPaintTerrain(brush: brush, wx: wx, wy: wy, radius: rad) {
                    if let s = res.summary { self.growSummary = s }
                    self.rebuildGrowVectorOverlay()
                }
            }
        case .demolish:
            Task { [weak self] in
                guard let self else { return }
                await self.pushGrowUndoSnapshot()
                if let res = try? await self.kernel.growRemoveAt(wx: wx, wy: wy) {
                    if let s = res.summary { self.growSummary = s }
                    self.errorText = res.ok ? nil : res.error
                    if res.ok { self.rebuildGrowVectorOverlay() } else { self.requestRedraw() }
                }
            }
        }
    }

    public func commitGrowRoadDraft() {
        guard growRoadDraftPts.count >= 2 else { return }
        let pts = growRoadDraftPts
        let kind = growRoadKind
        growRoadDraftPts.removeAll()
        Task { [weak self] in
            guard let self else { return }
            await self.pushGrowUndoSnapshot()
            if let res = try? await self.kernel.growAddRoad(points: pts, kind: kind) {
                if let s = res.summary { self.growSummary = s }
                self.errorText = res.ok ? nil : res.error
                if res.ok { self.rebuildGrowVectorOverlay() } else { self.requestRedraw() }
            }
        }
    }

    public func cancelGrowRoadDraft() {
        growRoadDraftPts.removeAll()
        requestRedraw()
    }

    public func deleteGrowSelection() {
        guard let sel = growSelection else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.pushGrowUndoSnapshot()
            let res: GrowActionResult?
            if sel.kind == "lot" {
                res = try? await self.kernel.growRemoveLot(id: sel.id)
            } else if sel.kind == "road" {
                res = try? await self.kernel.growRemoveRoad(id: sel.id)
            } else {
                res = nil
            }
            if let res {
                if let s = res.summary { self.growSummary = s }
                self.growSelection = nil
                self.errorText = res.ok ? nil : res.error
                self.rebuildGrowVectorOverlay()
            }
        }
    }

    public func undoGrow() {
        guard let prev = growUndoStack.popLast() else { return }
        Task { [weak self] in
            guard let self else { return }
            if let cur = try? await self.kernel.growExportStateJSON(), !cur.isEmpty {
                self.growRedoStack.append(cur)
            }
            if let res = try? await self.kernel.growImportStateJSON(prev), res.ok, let s = res.summary {
                self.growSummary = s
                self.growSelection = nil
                self.rebuildGrowVectorOverlay()
            }
        }
    }

    public func redoGrow() {
        guard let next = growRedoStack.popLast() else { return }
        Task { [weak self] in
            guard let self else { return }
            if let cur = try? await self.kernel.growExportStateJSON(), !cur.isEmpty {
                self.growUndoStack.append(cur)
            }
            if let res = try? await self.kernel.growImportStateJSON(next), res.ok, let s = res.summary {
                self.growSummary = s
                self.growSelection = nil
                self.rebuildGrowVectorOverlay()
            }
        }
    }

    public func exportGrowStateJSONFile() {
        Task { [weak self] in
            guard let self else { return }
            if let json = try? await self.kernel.growExportStateJSON(),
               let data = json.data(using: .utf8) {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "\(self.growParams.seed)-grow.json"
                panel.allowedContentTypes = [.json]
                if let win = NSApp.keyWindow ?? NSApp.windows.first {
                    panel.beginSheetModal(for: win) { resp in
                        if resp == .OK, let url = panel.url {
                            try? data.write(to: url, options: .atomic)
                        }
                    }
                }
            }
        }
    }
}

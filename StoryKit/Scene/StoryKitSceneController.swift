import CoreGraphics
import Foundation
import ZeroKitCore
import ZeroKitMac
import ZeroKitUI
import simd

/// Pure Direct-to-Metal `ZeroKitSceneController` powering StoryKit's native macOS UI (P1.5 Full 2D Parity):
/// - Full-bleed interactive Metal map viewport (`CanvasCamera` + live 120 Hz Metal terrain sculpting + 2D free trackpad pan)
/// - Floating Liquid Glass Inspector Sidebar with full Cartographer tabs:
///   - World: 5 Tabs (`地形` / `自然` / `人文` / `外观` / `统计`)
///   - Settlement: 5 Tabs (`生成` / `要素` / `绘图风格` / `区域` / `统计`)
///   - Grow: 2 Tabs (`属性` / `地图`)
/// - Floating Liquid Glass Top Toolbar Pill, Mode Switcher, Hover Probe HUD, PlaceCard, Area/Region Vertex Editor,
///   Settlement Growth Timeline, Grow Manual Toolbar, World Library Drawer & Plugins Drawer.
@MainActor
public final class StoryKitSceneController: ZeroKitSceneController {
    public let store: StoryKitStore
    public var camera = CanvasCamera(originWorldPt: .zero, zoom: 0.72, minZoom: 0.15, maxZoom: 12.0)
    public let orbitCamera = OrbitCamera3D()
    public var elapsed3DTime: Float = 0

    internal let controls = ControlStateStore()
    internal var sidebarWidthSpring = Spring1D.apple(response: 0.28, dampingFraction: 0.90, initial: 320, epsilon: 0.1)
    internal var libraryWidthSpring = Spring1D.apple(response: 0.26, dampingFraction: 0.90, initial: 0, epsilon: 0.1)
    internal var pluginsWidthSpring = Spring1D.apple(response: 0.26, dampingFraction: 0.90, initial: 0, epsilon: 0.1)

    public var isSidebarCollapsed: Bool = false {
        didSet { sidebarWidthSpring.target = isSidebarCollapsed ? 0 : 320 }
    }

    internal var sidebarScrollY: CGFloat = 0
    internal var sidebarMaxScrollY: CGFloat = 0
    internal var libraryScrollY: CGFloat = 0
    internal var libraryMaxScrollY: CGFloat = 0
    internal var lastSidebarRect: CGRect = .zero
    internal var lastLibraryRect: CGRect = .zero
    internal var lastPluginsRect: CGRect = .zero
    internal var lastModePillRect: CGRect = .zero
    internal var lastBottomBarRect: CGRect = .zero
    internal var lastPlaceCardRect: CGRect = .zero

    private var isPanningCanvas = false
    private var isOrbiting3D = false
    private var isPanning3D = false
    private var isSculptingTerrain = false
    private var isPaintingClimate = false
    private var isPaintingContinent = false
    private var isPaintingSketch = false
    private var isScrubbingTimeline = false
    internal var timelineTrackRect: CGRect = .zero

    // Polygon vertex/label drag state (shared by World Areas, Edit Labels & Settlement Regions)
    internal enum PolyDragTarget {
        case worldAreaVertex(areaId: String, index: Int)
        case worldAreaLabel(areaId: String)
        case worldEditLabel(index: Int)
        case settleRegionVertex(regionId: String, index: Int)
        case settleRegionLabel(regionId: String)
    }
    private var activePolyDrag: PolyDragTarget? = nil

    internal var lastPointerPt: CGPoint = .zero
    internal var lastViewportPt: CGSize = CGSize(width: 1280, height: 800)

    // MARK: - Interactive Sliders

    // World Terrain & Climate
    internal var landRatioSlider = SliderBehavior(id: "sl.landRatio", value: 0.36, range: 0.15...0.70, step: 0.02)
    internal var platesSlider = SliderBehavior(id: "sl.plates", value: 14, range: 4...32, step: 1)
    internal var mountainsSlider = SliderBehavior(id: "sl.mountains", value: 1.0, range: 0.3...2.0, step: 0.05)
    internal var coastRoughSlider = SliderBehavior(id: "sl.coastRough", value: 0.55, range: 0.1...1.0, step: 0.05)
    internal var erosionSlider = SliderBehavior(id: "sl.erosion", value: 1.0, range: 0.0...2.0, step: 0.05)
    internal var latNorthSlider = SliderBehavior(id: "sl.latNorth", value: 64, range: -40...88, step: 2)
    internal var latSouthSlider = SliderBehavior(id: "sl.latSouth", value: 14, range: -88...50, step: 2)
    internal var rainfallSlider = SliderBehavior(id: "sl.rainfall", value: 1.0, range: 0.3...2.0, step: 0.05)
    internal var tempSlider = SliderBehavior(id: "sl.temp", value: 0.0, range: -15...15, step: 1)
    internal var brushSizeSlider = SliderBehavior(id: "sl.brushSize", value: 24, range: 6...72, step: 2)
    internal var brushStrengthSlider = SliderBehavior(id: "sl.brushStrength", value: 0.28, range: 0.05...0.80, step: 0.05)
    internal var continentNeckSlider = SliderBehavior(id: "sl.neck", value: 10, range: 2...36, step: 1)
    internal var sketchHeightSlider = SliderBehavior(id: "sl.sketchH", value: 1.0, range: 0.2...2.0, step: 0.1)
    internal var sketchWidthSlider = SliderBehavior(id: "sl.sketchW", value: 140, range: 40...320, step: 10)

    // Settlement
    internal var popLogSlider = SliderBehavior(id: "sl.population", value: Float(log10(4000.0)), range: Float(log10(20.0))...Float(log10(100000.0)), step: 0.02)
    internal var regularitySlider = SliderBehavior(id: "sl.regularity", value: 0.2, range: 0.0...1.0, step: 0.05)
    internal var radialSlider = SliderBehavior(id: "sl.radial", value: 0.3, range: 0.0...1.0, step: 0.05)
    internal var planStrengthSlider = SliderBehavior(id: "sl.planStrength", value: 0.7, range: 0.1...1.0, step: 0.05)
    internal var spreadSlider = SliderBehavior(id: "sl.spread", value: 0.15, range: 0.0...1.0, step: 0.05)
    internal var wallBendSlider = SliderBehavior(id: "sl.wallBend", value: 0.35, range: 0.0...1.0, step: 0.05)
    internal var farmlandSlider = SliderBehavior(id: "sl.farmland", value: 0.4, range: 0.0...1.0, step: 0.05)
    internal var settleReliefSlider = SliderBehavior(id: "sl.settleRelief", value: 0.4, range: 0.0...1.0, step: 0.05)

    // Grow
    internal var growReliefSlider = SliderBehavior(id: "sl.growRelief", value: 0.3, range: 0.0...1.0, step: 0.05)
    internal var growBrushSlider = SliderBehavior(id: "sl.growBrush", value: 40, range: 10...150, step: 5)

    // P2/P3 3D Controls (Aerial + Holo + Town3D)
    internal var aerialExagSlider = SliderBehavior(id: "sl.aerialExag", value: 1.4, range: 0.4...3.5, step: 0.1)
    internal var aerialTimeSlider = SliderBehavior(id: "sl.aerialTime", value: 14.0, range: 0.0...24.0, step: 0.25)
    internal var aerialSunAzSlider = SliderBehavior(id: "sl.aerialSunAz", value: 225, range: 0...360, step: 5)
    internal var aerialSunElSlider = SliderBehavior(id: "sl.aerialSunEl", value: 36, range: 10...75, step: 2)
    internal var holoExagSlider = SliderBehavior(id: "sl.holoExag", value: 1.0, range: 0.3...2.5, step: 0.1)
    internal var townTimeSlider = SliderBehavior(id: "sl.townTime", value: 14.5, range: 0.0...24.0, step: 0.25)
    internal var townSunAzSlider = SliderBehavior(id: "sl.townSunAz", value: 225, range: 0...360, step: 5)
    internal var townSunElSlider = SliderBehavior(id: "sl.townSunEl", value: 42, range: 10...80, step: 2)
    internal var townWearSlider = SliderBehavior(id: "sl.townWear", value: 0.5, range: 0.0...1.0, step: 0.01)

    internal var activeSliderID: String?
    internal var sliderTracks: [String: CGRect] = [:]

    // MARK: - Native macOS IME Text Editors

    internal var seedEditor = TextEditorState(text: "aurelia")
    internal var townSearchEditor = TextEditorState(text: "")
    internal var renameEditor = TextEditorState(text: "")
    internal var focusedTextFieldID: String? = nil
    internal var textInputContexts: [String: ActiveTextInputContext] = [:]

    public var activeTextInputContext: ActiveTextInputContext? {
        guard let fid = focusedTextFieldID else { return nil }
        return textInputContexts[fid]
    }

    public func readActiveTextEditor() -> TextEditorState? {
        switch focusedTextFieldID {
        case "tf.seed": return seedEditor
        case "tf.townSearch": return townSearchEditor
        case "tf.rename": return renameEditor
        default: return nil
        }
    }

    public func mutateActiveTextEditor(_ mutate: (inout TextEditorState) -> Void) {
        switch focusedTextFieldID {
        case "tf.seed":
            mutate(&seedEditor)
        case "tf.townSearch":
            mutate(&townSearchEditor)
            store.worldSearchQuery = townSearchEditor.text
        case "tf.rename":
            mutate(&renameEditor)
        default:
            return
        }
        store.requestRedraw()
    }

    public func handleTextInputSubmit() {
        switch focusedTextFieldID {
        case "tf.seed":
            let cleaned = seedEditor.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            switch store.module {
            case .world:
                store.worldParams.seed = cleaned
                store.clearTerrainEdits(regenerate: false)
                store.regenerateWorld()
            case .settlement:
                store.settlementParams.seed = cleaned
                store.regenerateSettlement()
            case .grow:
                store.growParams.seed = cleaned
                store.resetGrow()
            }
        case "tf.townSearch":
            let q = townSearchEditor.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !q.isEmpty,
               let match = store.worldSummary?.cities.first(where: {
                   $0.name.lowercased().contains(q) || ($0.zh?.lowercased().contains(q) ?? false)
               }) {
                focusWorldGridPoint(gx: match.x, gy: match.y)
                if let idx = match.index { store.openPlaceCard(labelIndex: idx) }
            }
        case "tf.rename":
            commitRenameEditor()
        default:
            break
        }
    }

    private func commitRenameEditor() {
        let txt = renameEditor.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !txt.isEmpty else { return }
        if store.module == .world {
            if store.worldCanvasMode == .edit,
               let idx = store.selectedEditLabelIndex,
               let cur = store.worldSummary?.editableLabels?.first(where: { $0.index == idx }) {
                store.renameEditLabel(index: idx, name: txt, zh: txt, kind: cur.kind)
            } else if store.worldCanvasMode == .areas,
               let sid = store.selectedAreaId,
               let cur = store.worldAreas.first(where: { $0.id == sid }) {
                let updated = WorldAreaModel(id: cur.id, kind: cur.kind, name: txt, zh: txt, ja: cur.ja, at: cur.at, poly: cur.poly, cells: cur.cells)
                store.updateWorldArea(updated)
            } else if store.selectedContinentId >= 0 {
                store.renameSelectedContinent(name: txt, zh: txt, ja: txt)
            }
        } else if store.module == .settlement,
                  let sid = store.selectedSettlementRegionId,
                  let cur = store.settlementRegions.first(where: { $0.id == sid }) {
            let updated = SettlementRegionModel(id: cur.id, name: txt, zh: txt, ja: cur.ja, at: cur.at, poly: cur.poly, size: cur.size)
            store.updateSettlementRegion(updated)
        }
    }

    public init(store: StoryKitStore) {
        self.store = store
        syncSlidersFromStore()
        syncSeedEditorFromStore()
    }

    internal func syncSeedEditorFromStore() {
        guard focusedTextFieldID != "tf.seed" else { return }
        let cur: String
        switch store.module {
        case .world: cur = store.worldParams.seed
        case .settlement: cur = store.settlementParams.seed
        case .grow: cur = store.growParams.seed
        }
        if seedEditor.text != cur {
            seedEditor = TextEditorState(text: cur)
        }
    }

    internal func syncSlidersFromStore() {
        landRatioSlider.value = Float(store.worldParams.landRatio)
        platesSlider.value = Float(store.worldParams.plates)
        mountainsSlider.value = Float(store.worldParams.mountains)
        coastRoughSlider.value = Float(store.worldParams.coastRoughness)
        erosionSlider.value = Float(store.worldParams.erosion)
        latNorthSlider.value = Float(store.worldParams.latNorth)
        latSouthSlider.value = Float(store.worldParams.latSouth)
        rainfallSlider.value = Float(store.worldParams.rainfall)
        tempSlider.value = Float(store.worldParams.temperature)
        brushSizeSlider.value = store.brushRadiusCells
        brushStrengthSlider.value = store.brushStrengthKm
        continentNeckSlider.value = Float(store.continentNeck)
        sketchHeightSlider.value = Float(store.sketchHeight)
        sketchWidthSlider.value = Float(store.sketchWidthKm)

        let clampedPop = max(20.0, min(100000.0, Double(store.settlementParams.population)))
        popLogSlider.value = Float(log10(clampedPop))
        regularitySlider.value = Float(store.settlementParams.regularity)
        radialSlider.value = Float(store.settlementParams.radial)
        planStrengthSlider.value = Float(store.settlementParams.planStrength)
        spreadSlider.value = Float(store.settlementParams.spread)
        wallBendSlider.value = Float(store.settlementParams.wallBend)
        farmlandSlider.value = Float(store.settlementParams.farmland)
        settleReliefSlider.value = Float(store.settlementParams.relief)

        growReliefSlider.value = Float(store.growParams.relief)
        growBrushSlider.value = store.growBrushRadius
        aerialExagSlider.value = Float(store.aerialOptions.exaggeration)
        aerialTimeSlider.value = Float(store.aerialOptions.timeOfDay)
        aerialSunAzSlider.value = Float(store.aerialOptions.sunAzimuth)
        aerialSunElSlider.value = Float(store.aerialOptions.sunElevation)
        holoExagSlider.value = Float(store.holoOptions.exaggeration)
        townTimeSlider.value = Float(store.town3DOptions.timeOfDay)
        townSunAzSlider.value = Float(store.town3DOptions.sunAzimuth)
        townSunElSlider.value = Float(store.town3DOptions.sunElevation)
        townWearSlider.value = Float(store.town3DOptions.wear)
    }

    public func reset3DCamera(animated: Bool = true) {
        let shiftMul: Float = isSidebarCollapsed ? 0.0 : 0.155
        if store.module == .world && store.worldCanvasMode == .aerial {
            let az: Float = 0.54
            let dist: Float = 145.0
            let s = shiftMul * dist
            orbitCamera.reset(
                target: SIMD3<Float>(-cos(az) * s, -1.5, sin(az) * s),
                azimuth: az,
                elevation: 0.56,
                distance: dist,
                minDist: 4.5,
                maxDist: 300.0,
                panLimit: SIMD2<Float>(78, 60),
                animated: animated
            )
        } else if store.module == .world && store.worldCanvasMode == .holo {
            let az: Float = 0.56
            let dist: Float = 166.0
            let s = shiftMul * dist
            orbitCamera.reset(
                target: SIMD3<Float>(-cos(az) * s, 0.0, sin(az) * s),
                azimuth: az,
                elevation: 0.64,
                distance: dist,
                minDist: 22.0,
                maxDist: 300.0,
                panLimit: SIMD2<Float>(75, 58),
                animated: animated
            )
        } else if store.module == .settlement && store.settlementCanvasMode == .town3d {
            let az: Float = 0.68
            let dist: Float = 195.0
            let s = shiftMul * dist
            orbitCamera.reset(
                target: SIMD3<Float>(-cos(az) * s, -6.0, sin(az) * s),
                azimuth: az,
                elevation: 0.62,
                distance: dist,
                minDist: 10.0,
                maxDist: 320.0,
                panLimit: SIMD2<Float>(75, 75),
                animated: animated
            )
        }
        store.requestRedraw()
    }

    /// Maximum inner cartographic frame rect inside the visible stage, clearing floating chrome and paper rim.
    public func stageInnerRect(viewportPt: CGSize) -> CGRect {
        guard viewportPt.width > 120, viewportPt.height > 120 else { return .zero }
        let fit = min(1.0, max(0.35, (viewportPt.width - 200.0) / 600.0))
        let rimPt = (store.metalRenderer?.baseChromeRimPt ?? 30.0) * fit
        let sidebarW: CGFloat = isSidebarCollapsed ? 0.0 : CGFloat(sidebarWidthSpring.value)
        let rightDrawerW: CGFloat = max(CGFloat(libraryWidthSpring.value), CGFloat(pluginsWidthSpring.value))
        let left = (sidebarW > 1 ? sidebarW + 18.0 : 18.0) + rimPt
        let right = (rightDrawerW > 1 ? rightDrawerW + 18.0 : 18.0) + rimPt
        let topClear: CGFloat = (store.module == .world || store.module == .settlement) ? 106.0 : 64.0
        let bottomClear: CGFloat = (store.module == .grow || store.module == .settlement) ? 80.0 : 18.0
        let top = topClear + rimPt
        let bottom = bottomClear + rimPt
        let w = max(140.0, viewportPt.width - left - right)
        let h = max(120.0, viewportPt.height - top - bottom)
        return CGRect(x: left, y: top, width: w, height: h)
    }

    public func fitMapToViewport(viewportPt: CGSize, animated: Bool) {
        guard viewportPt.width > 100, viewportPt.height > 100 else { return }
        let renderer = store.metalRenderer
        let mw = renderer?.mapWidthPt ?? 1024
        let mh = renderer?.mapHeightPt ?? 640
        let margin = renderer?.sheetMarginPt ?? 68
        guard mw > 1, mh > 1 else { return }

        let inner = stageInnerRect(viewportPt: viewportPt)
        let targetZoom = Float(min(inner.width / mw, inner.height / mh))
        let clampedZoom = max(camera.minZoom, min(camera.maxZoom, targetZoom))

        let mapCenterX = margin + mw * 0.5
        let mapCenterY = margin + mh * 0.5
        let targetOrigin = CGPoint(
            x: mapCenterX - inner.midX / CGFloat(clampedZoom),
            y: mapCenterY - inner.midY / CGFloat(clampedZoom)
        )
        if animated {
            camera.animateTo(originWorldPt: targetOrigin, zoom: clampedZoom)
        } else {
            camera.originWorldPt = targetOrigin
            camera.zoom = clampedZoom
        }
    }

    public func focusWorldGridPoint(gx: Double, gy: Double) {
        guard let renderer = store.metalRenderer, renderer.fieldW > 0, renderer.fieldH > 0 else { return }
        let mapU = gx / Double(renderer.fieldW)
        let mapV = gy / Double(renderer.fieldH)
        let sheetU = Double(renderer.mapMarginNorm.x) + mapU * Double(renderer.mapMarginNorm.z)
        let sheetV = Double(renderer.mapMarginNorm.y) + mapV * Double(renderer.mapMarginNorm.w)
        let targetWorld = CGPoint(x: sheetU * Double(renderer.sheetWidthPt), y: sheetV * Double(renderer.sheetHeightPt))
        let targetZoom = max(camera.zoom, 2.2)
        let leftClearance = isSidebarCollapsed ? 24.0 : 346.0
        let centerX = leftClearance + (lastViewportPt.width - leftClearance) * 0.5
        let centerY = lastViewportPt.height * 0.5
        let origin = CGPoint(
            x: targetWorld.x - centerX / CGFloat(targetZoom),
            y: targetWorld.y - centerY / CGFloat(targetZoom)
        )
        camera.animateTo(originWorldPt: origin, zoom: targetZoom)
        store.requestRedraw()
    }

    // MARK: - ZeroKitSceneController

    public func step(dt: Float, viewportPt: CGSize, now: CFTimeInterval) -> Bool {
        lastViewportPt = viewportPt
        libraryWidthSpring.target = store.isLibraryOpen ? 280 : 0
        pluginsWidthSpring.target = store.isPluginsOpen ? 280 : 0
        if store.pendingFitToSheet {
            store.pendingFitToSheet = false
            fitMapToViewport(viewportPt: viewportPt, animated: false)
        }
        if store.pendingReset3DCamera {
            store.pendingReset3DCamera = false
            reset3DCamera(animated: false)
        }
        if let focus = store.pendingFocusWorldGrid {
            store.pendingFocusWorldGrid = nil
            focusWorldGridPoint(gx: focus.x, gy: focus.y)
        }
        let a = controls.step(dt: dt)
        let b = sidebarWidthSpring.step(dt: dt)
        let c = libraryWidthSpring.step(dt: dt)
        let p = pluginsWidthSpring.step(dt: dt)
        let d = camera.step(dt: dt)
        let e = orbitCamera.step(dt: dt)
        let aerialCycling = (store.module == .world && store.worldCanvasMode == .aerial && store.aerialOptions.dayCycle)
        if aerialCycling {
            store.aerialOptions.timeOfDay = (store.aerialOptions.timeOfDay + Double(dt) * 0.45).truncatingRemainder(dividingBy: 24.0)
            elapsed3DTime += dt
        } else if store.isActive3DMode && (e || isOrbiting3D || isPanning3D) {
            elapsed3DTime += dt
        }
        return a || b || c || p || d || e || aerialCycling
    }

    public func buildScene(ctx: RenderContext, input: ZeroKitFrameInput) {
        lastViewportPt = input.viewportPt
        ctx.backdrop.style = .solid
        ctx.drawsDefaultFocusRing = true
        sliderTracks.removeAll(keepingCapacity: true)
        textInputContexts.removeAll(keepingCapacity: true)
        lastModePillRect = .zero
        lastBottomBarRect = .zero
        lastPlaceCardRect = .zero
        timelineTrackRect = .zero

        libraryWidthSpring.target = store.isLibraryOpen ? 280 : 0
        pluginsWidthSpring.target = store.isPluginsOpen ? 280 : 0
        syncSeedEditorFromStore()
        if activeSliderID != aerialExagSlider.id { aerialExagSlider.value = Float(store.aerialOptions.exaggeration) }
        if activeSliderID != aerialTimeSlider.id { aerialTimeSlider.value = Float(store.aerialOptions.timeOfDay) }
        if activeSliderID != aerialSunAzSlider.id { aerialSunAzSlider.value = Float(store.aerialOptions.sunAzimuth) }
        if activeSliderID != aerialSunElSlider.id { aerialSunElSlider.value = Float(store.aerialOptions.sunElevation) }
        if activeSliderID != holoExagSlider.id { holoExagSlider.value = Float(store.holoOptions.exaggeration) }
        if activeSliderID != townTimeSlider.id { townTimeSlider.value = Float(store.town3DOptions.timeOfDay) }
        if activeSliderID != townSunAzSlider.id { townSunAzSlider.value = Float(store.town3DOptions.sunAzimuth) }
        if activeSliderID != townSunElSlider.id { townSunElSlider.value = Float(store.town3DOptions.sunElevation) }
        if activeSliderID != townWearSlider.id { townWearSlider.value = Float(store.town3DOptions.wear) }

        if store.pendingFitToSheet {
            store.pendingFitToSheet = false
            fitMapToViewport(viewportPt: input.viewportPt, animated: false)
        }
        if store.pendingReset3DCamera {
            store.pendingReset3DCamera = false
            reset3DCamera(animated: false)
        }

        if !store.isActive3DMode {
            let innerRect = stageInnerRect(viewportPt: input.viewportPt)
            store.scheduleDynamic2DRefreshIfNeeded(
                camera: camera,
                viewportPt: input.viewportPt,
                stageInnerRect: innerRect
            )
        }

        // Update live brush ring overlay when any brush tool is active
        let showBrushRing: Bool = {
            if store.module == .world {
                switch store.worldBrushTool {
                case .raise, .lower, .flatten, .warm, .cool, .wet, .dry, .continentNew, .continentAdd, .continentRemove, .sketchLand, .sketchSea, .sketchRidge:
                    return true
                default:
                    return false
                }
            }
            return false
        }()

        if showBrushRing,
           let ptr = input.pointerPt,
           !isPointInChrome(ptr),
           let renderer = store.metalRenderer,
           renderer.fieldW > 0 {
            let mapScreenW = Float(renderer.sheetWidthPt) * renderer.mapMarginNorm.z * camera.zoom
            let pxPerCell = mapScreenW / Float(renderer.fieldW)
            renderer.brushRingScreenPt = SIMD2<Float>(Float(ptr.x), Float(ptr.y))
            renderer.brushRadiusScreenPt = store.brushRadiusCells * pxPerCell
        } else {
            store.metalRenderer?.brushRadiusScreenPt = 0
        }

        drawCanvasOverlays(ctx: ctx, input: input)
        drawTopToolbar(ctx: ctx, input: input)
        drawFloatingSidebar(ctx: ctx, input: input)
        drawLibraryDrawer(ctx: ctx, input: input)
        drawPluginsDrawer(ctx: ctx, input: input)
        drawStatusToastIfNeeded(ctx: ctx, input: input)
    }

    internal func isPointInChrome(_ pt: CGPoint) -> Bool {
        if !lastSidebarRect.isEmpty && lastSidebarRect.contains(pt) { return true }
        if !lastLibraryRect.isEmpty && lastLibraryRect.contains(pt) { return true }
        if !lastPluginsRect.isEmpty && lastPluginsRect.contains(pt) { return true }
        if !lastModePillRect.isEmpty && lastModePillRect.contains(pt) { return true }
        if !lastBottomBarRect.isEmpty && lastBottomBarRect.contains(pt) { return true }
        if !lastPlaceCardRect.isEmpty && lastPlaceCardRect.contains(pt) { return true }
        if pt.y <= 64 { return true }
        return false
    }

    // MARK: - Top Floating Liquid Glass Toolbar

    private func drawTopToolbar(ctx: RenderContext, input: ZeroKitFrameInput) {
        let pal = ctx.palette
        let topY: CGFloat = 14
        let barH: CGFloat = 42
        let sidebarW = CGFloat(max(0, sidebarWidthSpring.value))
        let startX = max(84, (sidebarW > 12 ? (sidebarW + 26) : 84))
        let rightPad: CGFloat = 14
        let barW = max(360, input.viewportPt.width - startX - rightPad)
        let barRect = CGRect(x: startX, y: topY, width: barW, height: barH)

        let bright3DBackdrop = !ctx.palette.isLight && store.module == .settlement && store.settlementCanvasMode == .town3d && (store.town3DOptions.style == .line || store.town3DOptions.style == .painted)
        let barTint = bright3DBackdrop ? SIMD4<Float>(0.09, 0.10, 0.12, 0.78) : pal.glassTint
        ctx.addSoftShadow(barRect, radiusPt: 21, sigmaPt: 14, offsetYPt: 5, color: SIMD4(0, 0, 0, ctx.palette.isLight ? 0.12 : 0.34), layer: .glassChrome)
        ctx.addLiquidGlass(barRect, radiusPt: 21, tint: barTint, border: pal.glassBorder, borderWidthPt: 0.75, layer: .glassChrome)

        var x = barRect.minX + 8
        let btnY = barRect.midY - 14
        let btnH: CGFloat = 28

        ButtonAtom.draw(into: ctx, id: "tb.sidebar", title: "", symbol: "sidebar.left", variant: .ghost, rectPt: CGRect(x: x, y: btnY, width: 30, height: btnH), isHovered: input.hoveredID == "tb.sidebar", isPressed: input.pressedID == "tb.sidebar", isFocused: input.focusedID == "tb.sidebar", clipPt: barRect, layer: .glassChrome, zOrder: 310)
        x += 34

        let titleStr: String
        switch store.module {
        case .world: titleStr = store.worldSummary?.title ?? store.localized("世界地图", "World Atlas", "世界地図")
        case .settlement: titleStr = store.settlementSummary?.title ?? store.localized("聚落地图", "Settlement", "集落図")
        case .grow: titleStr = store.localized("村落生长", "Village Grow", "集落成長")
        }
        ctx.drawText(titleStr, xPt: Float(x), yPt: Float(barRect.midY - 8), role: .semibold, sizePt: 13, color: pal.textPrimary, maxWidthPt: 140, clipPt: barRect, layer: .glassChrome)
        x += min(140, ctx.measureWidth(titleStr, role: .semibold, sizePt: 13)) + 8

        // Live Seed TextInputAtom with explicit "种子" label + Undo-last-seed button
        let seedLbl = store.localized("种子", "Seed", "シード")
        ctx.drawText(seedLbl, xPt: Float(x), yPt: Float(barRect.midY - 6.5), role: .medium, sizePt: 11, color: pal.textSecondary, clipPt: barRect, layer: .glassChrome)
        x += ctx.measureWidth(seedLbl, role: .medium, sizePt: 11) + 5

        let seedFieldRect = CGRect(x: x, y: barRect.midY - 13, width: 100, height: 26)
        let seedLayout = TextInputAtom.draw(
            into: ctx,
            id: "tf.seed",
            editor: seedEditor,
            placeholder: "seed",
            rectPt: seedFieldRect,
            multiline: false,
            fontSizePt: 11.5,
            isFocused: focusedTextFieldID == "tf.seed",
            isHovered: input.hoveredID == "tf.seed",
            clipPt: barRect,
            layer: .glassChrome,
            zOrder: 315
        )
        textInputContexts["tf.seed"] = ActiveTextInputContext(id: "tf.seed", rectPt: seedFieldRect, layout: seedLayout, multiline: false)
        x += 104

        let hasTrail = (store.module == .world && !store.worldSeedTrail.isEmpty) || (store.module == .settlement && !store.settlementSeedTrail.isEmpty)
        if hasTrail {
            ButtonAtom.draw(into: ctx, id: "tb.seedUndo", title: "", symbol: "arrow.uturn.backward", variant: .ghost, rectPt: CGRect(x: x, y: btnY, width: 26, height: btnH), isHovered: input.hoveredID == "tb.seedUndo", isPressed: input.pressedID == "tb.seedUndo", clipPt: barRect, layer: .glassChrome, zOrder: 310)
            x += 28
        }

        // Undo / Redo for World & Grow
        let canUndo = (store.module == .world && !store.worldEditUndoStack.isEmpty) || (store.module == .grow && !store.growUndoStack.isEmpty)
        let canRedo = (store.module == .world && !store.worldEditRedoStack.isEmpty) || (store.module == .grow && !store.growRedoStack.isEmpty)
        if canUndo || canRedo {
            ButtonAtom.draw(into: ctx, id: "tb.undo", title: "", symbol: "arrow.uturn.left", variant: .ghost, rectPt: CGRect(x: x, y: btnY, width: 26, height: btnH), isHovered: input.hoveredID == "tb.undo", isPressed: input.pressedID == "tb.undo", isDisabled: !canUndo, clipPt: barRect, layer: .glassChrome, zOrder: 310)
            x += 26
            ButtonAtom.draw(into: ctx, id: "tb.redo", title: "", symbol: "arrow.uturn.right", variant: .ghost, rectPt: CGRect(x: x, y: btnY, width: 26, height: btnH), isHovered: input.hoveredID == "tb.redo", isPressed: input.pressedID == "tb.redo", isDisabled: !canRedo, clipPt: barRect, layer: .glassChrome, zOrder: 310)
            x += 30
        }

        // Right-aligned actions (sized generously so CJK labels never truncate)
        var rx = barRect.maxX - 8

        let langTitle = store.language == "zh" ? "中文" : (store.language == "ja" ? "日本語" : "EN")
        let langW: CGFloat = store.language == "ja" ? 56 : 50
        rx -= langW
        ButtonAtom.draw(into: ctx, id: "tb.lang", title: langTitle, variant: .ghost, rectPt: CGRect(x: rx, y: btnY, width: langW, height: btnH), isHovered: input.hoveredID == "tb.lang", isPressed: input.pressedID == "tb.lang", clipPt: barRect, layer: .glassChrome, zOrder: 310)
        rx -= 4

        rx -= 30
        ButtonAtom.draw(into: ctx, id: "tb.plugins", title: "", symbol: "puzzlepiece.extension", variant: store.isPluginsOpen ? .primary : .ghost, rectPt: CGRect(x: rx, y: btnY, width: 30, height: btnH), isHovered: input.hoveredID == "tb.plugins", isPressed: input.pressedID == "tb.plugins", clipPt: barRect, layer: .glassChrome, zOrder: 310)
        rx -= 4

        let libLabel = store.localized("世界库", "Library", "書庫")
        let libW: CGFloat = 84
        rx -= libW
        ButtonAtom.draw(into: ctx, id: "tb.library", title: libLabel, symbol: "books.vertical", variant: store.isLibraryOpen ? .primary : .secondary, rectPt: CGRect(x: rx, y: btnY, width: libW, height: btnH), isHovered: input.hoveredID == "tb.library", isPressed: input.pressedID == "tb.library", clipPt: barRect, layer: .glassChrome, zOrder: 310)
        rx -= 5

        rx -= 46
        ButtonAtom.draw(into: ctx, id: "tb.exportSVG", title: "SVG", variant: .secondary, rectPt: CGRect(x: rx, y: btnY, width: 46, height: btnH), isHovered: input.hoveredID == "tb.exportSVG", isPressed: input.pressedID == "tb.exportSVG", clipPt: barRect, layer: .glassChrome, zOrder: 310)
        rx -= 4

        rx -= 48
        ButtonAtom.draw(into: ctx, id: "tb.exportPNG", title: "PNG", variant: .secondary, rectPt: CGRect(x: rx, y: btnY, width: 48, height: btnH), isHovered: input.hoveredID == "tb.exportPNG", isPressed: input.pressedID == "tb.exportPNG", clipPt: barRect, layer: .glassChrome, zOrder: 310)
        rx -= 6

        let rollLabel = store.localized("随机", "Roll", "乱数")
        rx -= 72
        ButtonAtom.draw(into: ctx, id: "tb.roll", title: rollLabel, symbol: "dice.fill", variant: .primary, rectPt: CGRect(x: rx, y: btnY, width: 72, height: btnH), isHovered: input.hoveredID == "tb.roll", isPressed: input.pressedID == "tb.roll", isDisabled: store.isBusy, clipPt: barRect, layer: .glassChrome, zOrder: 310)
        rx -= 6

        let zoomStr = String(format: "%.0f%%", camera.zoom * 100)
        rx -= 64
        ButtonAtom.draw(into: ctx, id: "tb.fit", title: zoomStr, variant: .ghost, rectPt: CGRect(x: rx, y: btnY, width: 64, height: btnH), isHovered: input.hoveredID == "tb.fit", isPressed: input.pressedID == "tb.fit", clipPt: barRect, layer: .glassChrome, zOrder: 310)

        // Memory badge if room permits (high-contrast pill readable on both dark and light skies)
        let memText = String(format: "%.0f MB", store.memoryMB)
        let memW = ctx.measureWidth(memText, role: .mono, sizePt: 10.5) + 14
        if x + memW + 10 < rx {
            let memRect = CGRect(x: x + 4, y: barRect.midY - 10, width: memW, height: 20)
            let pillFill = ctx.palette.isLight ? SIMD4<Float>(0, 0, 0, 0.08) : SIMD4<Float>(1, 1, 1, 0.13)
            ctx.addRect(memRect, radiusPt: 10, fill: pillFill, border: pal.border, borderWidthPt: 0.6, clipPt: barRect, layer: .glassChrome)
            ctx.drawText(memText, xPt: Float(memRect.minX + 7), yPt: Float(memRect.midY - 5.5), role: .mono, sizePt: 10.5, color: pal.textPrimary, clipPt: memRect, layer: .glassChrome)
        }
    }

    // MARK: - Actions Dispatch

    public func handleAction(id: String, pointPt: CGPoint, modifiers: KeyModifiers, clickCount: Int) {
        if id.hasPrefix("tf.") {
            focusedTextFieldID = id
            if id == "tf.rename" { syncRenameEditorToCurrentSelection() }
            store.requestRedraw()
            return
        }
        focusedTextFieldID = nil

        switch id {
        // Top Toolbar
        case "tb.sidebar": isSidebarCollapsed.toggle(); store.requestRedraw()
        case "tb.library":
            store.isLibraryOpen.toggle()
            if store.isLibraryOpen { store.isPluginsOpen = false }
            store.requestRedraw()
        case "tb.plugins":
            store.isPluginsOpen.toggle()
            if store.isPluginsOpen { store.isLibraryOpen = false }
            store.requestRedraw()
        case "tb.fit":
            if store.isActive3DMode { reset3DCamera(animated: true) }
            else { fitMapToViewport(viewportPt: lastViewportPt, animated: true); store.requestRedraw() }
        case "tb.roll": store.rollNewRandomSeed(); syncSeedEditorFromStore()
        case "tb.seedUndo": store.undoLastRandomSeed(); syncSeedEditorFromStore()
        case "tb.undo":
            if store.module == .world { store.undoWorldEdit() }
            else if store.module == .grow { store.undoGrow() }
        case "tb.redo":
            if store.module == .world { store.redoWorldEdit() }
            else if store.module == .grow { store.redoGrow() }
        case "tb.exportPNG": store.exportPNG()
        case "tb.exportSVG": store.exportSVG()
        case "tb.lang":
            let next = store.language == "zh" ? "en" : (store.language == "en" ? "ja" : "zh")
            store.setLanguage(next)

        // Modules
        case "grp.module_world": store.switchModule(.world); syncSeedEditorFromStore(); sidebarScrollY = 0
        case "grp.module_settlement": store.switchModule(.settlement); syncSeedEditorFromStore(); sidebarScrollY = 0
        case "grp.module_grow": store.switchModule(.grow); syncSeedEditorFromStore(); sidebarScrollY = 0

        // World 5 Tabs & Top Modes
        case "grp.wtab_terrain": store.worldTab = .terrain; sidebarScrollY = 0; store.requestRedraw()
        case "grp.wtab_nature": store.worldTab = .nature; sidebarScrollY = 0; store.requestRedraw()
        case "grp.wtab_human": store.worldTab = .human; sidebarScrollY = 0; store.requestRedraw()
        case "grp.wtab_appearance": store.worldTab = .appearance; sidebarScrollY = 0; store.requestRedraw()
        case "grp.wtab_stats": store.worldTab = .stats; sidebarScrollY = 0; store.requestRedraw()

        case "grp.wmode_paper": store.setWorldCanvasMode(.paper); sidebarScrollY = 0
        case "grp.wmode_areas": store.setWorldCanvasMode(.areas); sidebarScrollY = 0
        case "grp.wmode_aerial": store.setWorldCanvasMode(.aerial); sidebarScrollY = 0
        case "grp.wmode_holo": store.setWorldCanvasMode(.holo); sidebarScrollY = 0
        case "grp.wmode_edit": store.setWorldCanvasMode(.edit); sidebarScrollY = 0

        // P3 Aerial World 3D Controls
        case "atime.dawn": store.aerialOptions.timeOfDay = 6.5; aerialTimeSlider.value = 6.5; store.requestRedraw()
        case "atime.noon": store.aerialOptions.timeOfDay = 13.5; aerialTimeSlider.value = 13.5; store.requestRedraw()
        case "atime.dusk": store.aerialOptions.timeOfDay = 18.2; aerialTimeSlider.value = 18.2; store.requestRedraw()
        case "atime.night": store.aerialOptions.timeOfDay = 22.0; aerialTimeSlider.value = 22.0; store.requestRedraw()
        case "atg.clouds": store.aerialOptions.clouds.toggle(); store.requestRedraw()
        case "atg.haze": store.aerialOptions.haze.toggle(); store.requestRedraw()
        case "atg.minis": store.aerialOptions.miniatures.toggle(); store.requestRedraw()
        case "atg.stage": store.aerialOptions.stage.toggle(); store.requestRedraw()
        case "atg.labels": store.aerialOptions.showLabels.toggle(); store.requestRedraw()
        case "atg.dayCycle": store.aerialOptions.dayCycle.toggle(); store.requestRedraw()

        // P2 Holo 3D Controls
        case "grp.hpal_tactical": store.holoOptions.palette = .tactical; store.requestRedraw()
        case "grp.hpal_crimson": store.holoOptions.palette = .crimson; store.requestRedraw()
        case "grp.hpal_phosphor": store.holoOptions.palette = .phosphor; store.requestRedraw()
        case "grp.hpal_arctic": store.holoOptions.palette = .arctic; store.requestRedraw()
        case "htg.labels": store.holoOptions.showLabels.toggle(); store.requestRedraw()
        case "htg.hud": store.holoOptions.showHUD.toggle(); store.requestRedraw()
        case "btn.reset3DCam": reset3DCamera(animated: true)

        // World Terrain Controls
        case "grp.source_random": store.selectWorldSource(.random); syncSlidersFromStore()
        case "grp.source_earth": store.selectWorldSource(.earth); syncSlidersFromStore()
        case "grp.source_earthReal": store.selectWorldSource(.earthReal); syncSlidersFromStore()
        case "grp.res_512": store.worldParams.width = 512; store.regenerateWorld()
        case "grp.res_768": store.worldParams.width = 768; store.regenerateWorld()
        case "grp.res_1024": store.worldParams.width = 1024; store.regenerateWorld()
        case "grp.res_1536": store.worldParams.width = 1536; store.regenerateWorld()
        case "tg.globe": store.worldParams.globe.toggle(); store.regenerateWorld()
        case "btn.tvarMinus": store.worldParams.terrainVariant = max(0, store.worldParams.terrainVariant - 1); store.regenerateWorld()
        case "btn.tvarPlus": store.worldParams.terrainVariant += 1; store.regenerateWorld()
        case "btn.freeze": store.toggleFreezeTerrain()
        case "btn.sketchBlank": store.initWorldSketch(fromCurrent: false)
        case "btn.sketchCurrent": store.initWorldSketch(fromCurrent: true)
        case "btn.sketchClear": store.clearWorldSketch()
        case "btn.resetBrush": store.clearTerrainEdits(regenerate: true)
        case "tg.editNames": store.showEditNames.toggle(); store.requestRedraw()
        case "btn.clearAllEdits": store.clearAllWorldEdits()
        case "btn.delEditLabel":
            if let idx = store.selectedEditLabelIndex { store.deletePlace(labelIndex: idx) }

        // World Brushes (Terrain / Climate / Continent / Place / Sketch)
        case "grp.brush_pan": store.setWorldBrushTool(.pan)
        case "grp.brush_raise": store.setWorldBrushTool(.raise)
        case "grp.brush_lower": store.setWorldBrushTool(.lower)
        case "grp.brush_flatten": store.setWorldBrushTool(.flatten)

        case "grp.cbrush_warm": store.setWorldBrushTool(store.worldBrushTool == .warm ? .pan : .warm)
        case "grp.cbrush_cool": store.setWorldBrushTool(store.worldBrushTool == .cool ? .pan : .cool)
        case "grp.cbrush_wet": store.setWorldBrushTool(store.worldBrushTool == .wet ? .pan : .wet)
        case "grp.cbrush_dry": store.setWorldBrushTool(store.worldBrushTool == .dry ? .pan : .dry)
        case "btn.clearClimate": store.clearClimateEdits()

        case "grp.cont_pick": store.setWorldBrushTool(.continentPick)
        case "grp.cont_new": store.setWorldBrushTool(.continentNew)
        case "grp.cont_add": store.setWorldBrushTool(.continentAdd)
        case "grp.cont_rem": store.setWorldBrushTool(.continentRemove)
        case "btn.autoCont": store.runAutoContinents()
        case "btn.delCont": store.deleteSelectedContinent()
        case "btn.renameApply": commitRenameEditor()

        case "grp.sketch_land": store.setWorldBrushTool(.sketchLand)
        case "grp.sketch_sea": store.setWorldBrushTool(.sketchSea)
        case "grp.sketch_ridge": store.setWorldBrushTool(.sketchRidge)

        // World Areas
        case "btn.editAreas": store.setWorldCanvasMode(store.worldCanvasMode == .areas ? .paper : .areas)
        case "btn.resetAreas": store.resetWorldAreas()
        case "btn.addArea":
            let cx = Double(store.worldSummary?.W ?? 512) * 0.5
            let cy = Double(store.worldSummary?.H ?? 320) * 0.5
            store.addWorldAreaAt(gx: cx, gy: cy)
        case "btn.delArea": store.deleteSelectedWorldArea()

        // World Human Tab
        case "tg.settlements": store.worldParams.settlements.toggle(); store.regenerateWorld(keepTerrainEdits: store.hasTerrainEdits)
        case "btn.pvarMinus": store.worldParams.placeVariant = max(0, store.worldParams.placeVariant - 1); store.regenerateWorld(keepTerrainEdits: store.hasTerrainEdits)
        case "btn.pvarPlus": store.worldParams.placeVariant += 1; store.regenerateWorld(keepTerrainEdits: store.hasTerrainEdits)
        case "btn.viewPolitical": store.setAtlasPolitical("realms"); store.worldCanvasMode = .paper
        case "grp.townTool_pick": store.setWorldBrushTool(.placePick)
        case "grp.townTool_add": store.setWorldBrushTool(.placeAdd)

        // PlaceCard Popover
        case "pc.enter":
            if let card = store.activePlaceCard {
                store.enterPlaceIntoSettlement(card)
                syncSlidersFromStore()
                syncSeedEditorFromStore()
            }
        case "pc.delete":
            if let card = store.activePlaceCard { store.deletePlace(labelIndex: card.labelIndex) }
        case "pc.close":
            store.activePlaceCard = nil; store.requestRedraw()

        // World Appearance Tab
        case "grp.pipeline_metalHybrid": store.setPipelineMode(.metalHybrid)
        case "grp.pipeline_pureVector": store.setPipelineMode(.pureVector)
        case "tg.labels": store.atlasOpts.labels.toggle(); store.rebuildWorldVectorOverlay()
        case "tg.contours": store.atlasOpts.contours.toggle(); store.rebuildWorldVectorOverlay()
        case "tg.graticule": store.atlasOpts.graticule.toggle(); store.rebuildWorldVectorOverlay()
        case "tg.hachures": store.atlasOpts.hachures.toggle(); store.rebuildWorldVectorOverlay()
        case "tg.ornaments": store.atlasOpts.ornaments.toggle(); store.rebuildWorldVectorOverlay()
        case "grp.pol_off": store.setAtlasPolitical(nil)
        case "grp.pol_realms": store.setAtlasPolitical("realms")
        case "grp.pol_cultures": store.setAtlasPolitical("cultures")

        // Settlement 5 Tabs & Modes
        case "grp.stab_generate": store.settlementTab = .generate; sidebarScrollY = 0; store.requestRedraw()
        case "grp.stab_features": store.settlementTab = .features; sidebarScrollY = 0; store.requestRedraw()
        case "grp.stab_style": store.settlementTab = .style; sidebarScrollY = 0; store.requestRedraw()
        case "grp.stab_regions": store.settlementTab = .regions; store.settlementRegionsMode = true; sidebarScrollY = 0; store.requestRedraw()
        case "grp.stab_stats": store.settlementTab = .stats; sidebarScrollY = 0; store.requestRedraw()
        case "grp.smode_map": store.setSettlementCanvasMode(.map); sidebarScrollY = 0
        case "grp.smode_regions": store.setSettlementCanvasMode(.regions); sidebarScrollY = 0
        case "grp.smode_town3d": store.setSettlementCanvasMode(.town3d); sidebarScrollY = 0
        case "btn.backWorld": store.returnToWorldFromSettlement(); syncSeedEditorFromStore()

        // P2 Town3D Controls
        case "grp.t3style_realistic": store.town3DOptions.style = .realistic; store.requestRedraw()
        case "grp.t3style_painted": store.town3DOptions.style = .painted; store.requestRedraw()
        case "grp.t3style_line": store.town3DOptions.style = .line; store.requestRedraw()
        case "t3tg.haze": store.town3DOptions.haze.toggle(); store.requestRedraw()
        case "t3tg.stage": store.town3DOptions.stage.toggle(); store.requestRedraw()
        case "t3tg.labels": store.town3DOptions.showLabels.toggle(); store.requestRedraw()
        case "t3time.dawn": store.town3DOptions.timeOfDay = 6.5; townTimeSlider.value = 6.5; store.requestRedraw()
        case "t3time.noon": store.town3DOptions.timeOfDay = 13.5; townTimeSlider.value = 13.5; store.requestRedraw()
        case "t3time.dusk": store.town3DOptions.timeOfDay = 18.25; townTimeSlider.value = 18.25; store.requestRedraw()
        case "t3time.night": store.town3DOptions.timeOfDay = 22.0; townTimeSlider.value = 22.0; store.requestRedraw()

        // Settlement Generation Options
        case "grp.smagic_0": store.settlementParams.magic = 0; store.regenerateSettlement()
        case "grp.smagic_1": store.settlementParams.magic = 1; store.regenerateSettlement()
        case "grp.smagic_2": store.settlementParams.magic = 2; store.regenerateSettlement()
        case "grp.swalls_auto": store.settlementParams.walls = "auto"; store.regenerateSettlement()
        case "grp.swalls_none": store.settlementParams.walls = "none"; store.regenerateSettlement()
        case "grp.swalls_palisade": store.settlementParams.walls = "palisade"; store.regenerateSettlement()
        case "grp.swalls_stone": store.settlementParams.walls = "stone"; store.regenerateSettlement()
        case "btn.resetLayout":
            store.settlementParams.regularity = 0.2
            store.settlementParams.radial = 0.3
            syncSlidersFromStore()
            store.regenerateSettlement()
        case "stg.river": store.settlementParams.river.toggle(); store.regenerateSettlement()
        case "stg.coast": store.settlementParams.coast.toggle(); store.regenerateSettlement()
        case "stg.hills": store.settlementParams.hills.toggle(); store.regenerateSettlement()
        case "stg.farms": store.settlementParams.farms.toggle(); store.regenerateSettlement()
        case "stg.capital": store.settlementParams.capital.toggle(); store.regenerateSettlement()
        case "btn.resetFeatures": store.resetSettlementFeatureCounts()

        // Settlement Style Tab
        case "grp.sview_map": store.settleOpts.view = "map"; store.rebuildSettlementVectorOverlay()
        case "grp.sview_zoning": store.settleOpts.view = "zoning"; store.rebuildSettlementVectorOverlay()
        case "stg.labels": store.settleOpts.labels.toggle(); store.rebuildSettlementVectorOverlay()
        case "stg.contours": store.settleOpts.contours.toggle(); store.rebuildSettlementVectorOverlay()
        case "stg.ornaments": store.settleOpts.ornaments.toggle(); store.rebuildSettlementVectorOverlay()

        // Settlement Regions & Timeline
        case "btn.sregAdd":
            let cx = (store.settlementSummary?.width ?? 600) * 0.5
            let cy = (store.settlementSummary?.height ?? 600) * 0.5
            store.addSettlementRegionAt(wx: cx, wy: cy)
        case "btn.sregReset": store.resetSettlementRegions()
        case "btn.sregDel": store.deleteSelectedSettlementRegion()
        case "tl.play": store.toggleSettlementTimelinePlay()

        // Grow Tabs, Tools & Playback
        case "grp.gtab_inspector": store.growTab = .inspector; sidebarScrollY = 0; store.requestRedraw()
        case "grp.gtab_map": store.growTab = .map; sidebarScrollY = 0; store.requestRedraw()
        case "grp.gterrain_seed": store.growParams.flat = false; store.resetGrow()
        case "grp.gterrain_flat": store.growParams.flat = true; store.resetGrow()
        case "grp.horizon_600": store.updateGrowHorizonLive(600)
        case "grp.horizon_3000": store.updateGrowHorizonLive(3000)
        case "grp.horizon_8000": store.updateGrowHorizonLive(8000)
        case "gtg.river": store.growParams.river.toggle(); store.resetGrow()
        case "gtg.coast": store.growParams.coast.toggle(); store.resetGrow()
        case "gtg.hills": store.growParams.hills.toggle(); store.resetGrow()
        case "grow.step1": store.stepGrow(steps: 1)
        case "grow.step15": store.stepGrow(steps: 15)
        case "grow.step50": store.stepGrow(steps: 50)
        case "grow.rush": store.rushGrowToHorizon()
        case "grow.play": store.toggleGrowPlayback()
        case "grow.speed":
            let speeds = [2, 8, 30, 120]
            let idx = speeds.firstIndex(of: store.growPlaySpeed) ?? 1
            store.growPlaySpeed = speeds[(idx + 1) % speeds.count]
            store.requestRedraw()
        case "grow.reset": store.resetGrow()
        case "grow.commitRoad": store.commitGrowRoadDraft()
        case "grow.cancelRoad": store.cancelGrowRoadDraft()
        case "grow.delSel": store.deleteGrowSelection()
        case "grow.exportJSON": store.exportGrowStateJSONFile()
        case "grp.gtool_select": store.growTool = .select; store.growRoadDraftPts.removeAll(); store.requestRedraw()
        case "grp.gtool_road": store.growTool = .road; store.requestRedraw()
        case "grp.gtool_build": store.growTool = .build; store.growRoadDraftPts.removeAll(); store.requestRedraw()
        case "grp.gtool_terrain": store.growTool = .terrain; store.growRoadDraftPts.removeAll(); store.requestRedraw()
        case "grp.gtool_demolish": store.growTool = .demolish; store.growRoadDraftPts.removeAll(); store.requestRedraw()
        case "grp.groad_main": store.growRoadKind = "main"; store.requestRedraw()
        case "grp.groad_street": store.growRoadKind = "street"; store.requestRedraw()
        case "grp.groad_lane": store.growRoadKind = "lane"; store.requestRedraw()
        case "grp.gbuild_home": store.growBuildUse = "home"; store.requestRedraw()
        case "grp.gbuild_field": store.growBuildUse = "field"; store.requestRedraw()
        case "grp.gbuild_shop": store.growBuildUse = "shop"; store.requestRedraw()
        case "grp.gbuild_yard": store.growBuildUse = "yard"; store.requestRedraw()
        case "grp.gbuild_hall": store.growBuildUse = "hall"; store.requestRedraw()
        case "grp.gbuild_center": store.growBuildUse = "center"; store.requestRedraw()
        case "grp.gtb_raise": store.growTerrainBrush = "raise"; store.requestRedraw()
        case "grp.gtb_lower": store.growTerrainBrush = "lower"; store.requestRedraw()
        case "grp.gtb_flatten": store.growTerrainBrush = "flatten"; store.requestRedraw()
        case "grp.gtb_water": store.growTerrainBrush = "water"; store.requestRedraw()
        case "grp.gtb_land": store.growTerrainBrush = "land"; store.requestRedraw()

        // Library
        case "lib.save": store.saveCurrentToLibrary()
        case "lib.import": store.openProjectDialog()

        default:
            handlePrefixedAction(id)
        }
    }

    private func handlePrefixedAction(_ id: String) {
        if id.hasPrefix("style.") {
            store.selectAtlasStyle(String(id.dropFirst("style.".count)))
        } else if id.hasPrefix("font.") {
            store.selectFontPreset(String(id.dropFirst("font.".count)))
        } else if id.hasPrefix("setting.") {
            store.selectWorldSetting(String(id.dropFirst("setting.".count)))
        } else if id.hasPrefix("naming.") {
            store.selectWorldNaming(String(id.dropFirst("naming.".count)))
        } else if id.hasPrefix("stheme.") {
            store.selectSettleTheme(String(id.dropFirst("stheme.".count)))
        } else if id.hasPrefix("culture.") {
            store.selectCulture(String(id.dropFirst("culture.".count)))
        } else if id.hasPrefix("alook.") {
            if let lk = AerialLookID(rawValue: String(id.dropFirst("alook.".count))) {
                store.aerialOptions.look = lk
                store.requestRedraw()
            }
        } else if id.hasPrefix("preset.") {
            let pid = String(id.dropFirst("preset.".count))
            if let p = WorldPreset.all.first(where: { $0.id == pid }) {
                store.selectWorldPreset(p)
                syncSlidersFromStore()
            }
        } else if id.hasPrefix("eview.") {
            if let v = EditorBaseView(rawValue: String(id.dropFirst("eview.".count))) {
                store.setEditorBaseView(v)
            }
        } else if id.hasPrefix("elkind.") {
            let kind = String(id.dropFirst("elkind.".count))
            if let idx = store.selectedEditLabelIndex,
               let cur = store.worldSummary?.editableLabels?.first(where: { $0.index == idx }) {
                store.renameEditLabel(index: idx, name: cur.name, zh: cur.zh, kind: kind)
            }
        } else if id.hasPrefix("akind.") {
            store.newAreaKind = String(id.dropFirst("akind.".count))
            store.requestRedraw()
        } else if id.hasPrefix("area.sel.") {
            let aid = String(id.dropFirst("area.sel.".count))
            store.selectedAreaId = aid
            if let area = store.worldAreas.first(where: { $0.id == aid }), area.at.count >= 2 {
                renameEditor = TextEditorState(text: store.language == "zh" ? area.zh : area.name)
                focusWorldGridPoint(gx: area.at[0], gy: area.at[1])
            }
            store.requestRedraw()
        } else if id.hasPrefix("cont.sel.") {
            if let cid = Int(id.dropFirst("cont.sel.".count)) {
                store.selectedContinentId = cid
                if let c = store.worldContinents.first(where: { $0.id == cid }) {
                    renameEditor = TextEditorState(text: store.language == "zh" ? c.zh : c.name)
                }
                store.requestRedraw()
            }
        } else if id.hasPrefix("realm.focus.") {
            if let idx = Int(id.dropFirst("realm.focus.".count)),
               let r = store.worldSummary?.human?.realms.first(where: { $0.i == idx }) {
                focusWorldGridPoint(gx: r.x, gy: r.y)
            }
        } else if id.hasPrefix("city.goto.") {
            if let idx = Int(id.dropFirst("city.goto.".count)),
               let c = store.worldSummary?.cities.first(where: { $0.index == idx }) {
                focusWorldGridPoint(gx: c.x, gy: c.y)
                store.openPlaceCard(labelIndex: idx)
            }
        } else if id.hasPrefix("sfunc.") {
            store.settlementParams.function = String(id.dropFirst("sfunc.".count))
            store.regenerateSettlement()
        } else if id.hasPrefix("smotif.") {
            store.settlementParams.motif = String(id.dropFirst("smotif.".count))
            store.regenerateSettlement()
        } else if id.hasPrefix("splan.") {
            store.settlementParams.plan = String(id.dropFirst("splan.".count))
            store.regenerateSettlement()
        } else if id.hasPrefix("sfeat.dec.") {
            let fid = String(id.dropFirst("sfeat.dec.".count))
            let cur = store.settlementParams.counts[fid] ?? store.settlementSummary?.resolvedCounts?[fid] ?? 0
            store.setSettlementFeatureCount(featureId: fid, value: max(0, cur - 1))
        } else if id.hasPrefix("sfeat.inc.") {
            let fid = String(id.dropFirst("sfeat.inc.".count))
            let cur = store.settlementParams.counts[fid] ?? store.settlementSummary?.resolvedCounts?[fid] ?? 0
            store.setSettlementFeatureCount(featureId: fid, value: cur + 1)
        } else if id.hasPrefix("sfeat.auto.") {
            store.setSettlementFeatureCount(featureId: String(id.dropFirst("sfeat.auto.".count)), value: nil)
        } else if id.hasPrefix("slu.") {
            store.toggleSettlementLandUseHidden(String(id.dropFirst("slu.".count)))
        } else if id.hasPrefix("speople.") {
            let name = String(id.dropFirst("speople.".count))
            if store.expandedPeopleGroups.contains(name) { store.expandedPeopleGroups.remove(name) }
            else { store.expandedPeopleGroups.insert(name) }
            store.requestRedraw()
        } else if id.hasPrefix("sreg.sel.") {
            let rid = String(id.dropFirst("sreg.sel.".count))
            store.selectedSettlementRegionId = rid
            if let reg = store.settlementRegions.first(where: { $0.id == rid }) {
                renameEditor = TextEditorState(text: store.language == "zh" ? reg.zh : reg.name)
            }
            store.requestRedraw()
        } else if id.hasPrefix("wcity.inherit.") {
            if let idx = Int(id.dropFirst("wcity.inherit.".count)) {
                Task { [weak self] in
                    guard let self else { return }
                    if let card = try? await self.store.kernel.placeCard(labelIndex: idx) {
                        self.store.enterPlaceIntoSettlement(card)
                        self.syncSlidersFromStore()
                        self.syncSeedEditorFromStore()
                    }
                }
            }
        } else if id.hasPrefix("plug.") {
            store.togglePlugin(id: String(id.dropFirst("plug.".count)))
        } else if id.hasPrefix("lib.load.") {
            let eid = String(id.dropFirst("lib.load.".count))
            if let entry = store.library.entries.first(where: { $0.id == eid }) {
                store.loadLibraryEntry(entry)
                syncSlidersFromStore()
                syncSeedEditorFromStore()
            }
        } else if id.hasPrefix("lib.del.") {
            store.deleteLibraryEntry(id: String(id.dropFirst("lib.del.".count)))
        }
    }

    private func syncRenameEditorToCurrentSelection() {
        if store.module == .world {
            if store.worldCanvasMode == .areas,
               let sid = store.selectedAreaId,
               let a = store.worldAreas.first(where: { $0.id == sid }) {
                renameEditor = TextEditorState(text: store.language == "zh" ? a.zh : a.name)
            } else if let c = store.worldContinents.first(where: { $0.id == store.selectedContinentId }) {
                renameEditor = TextEditorState(text: store.language == "zh" ? c.zh : c.name)
            }
        } else if store.module == .settlement,
                  let sid = store.selectedSettlementRegionId,
                  let r = store.settlementRegions.first(where: { $0.id == sid }) {
            renameEditor = TextEditorState(text: store.language == "zh" ? r.zh : r.name)
        }
    }

    // MARK: - Pointer / Drag / Scroll / Pinch / Keyboard

    private func allSliderPointers() -> [UnsafeMutablePointer<SliderBehavior>] {
        [
            withUnsafeMutablePointer(to: &landRatioSlider) { $0 },
            withUnsafeMutablePointer(to: &platesSlider) { $0 },
            withUnsafeMutablePointer(to: &mountainsSlider) { $0 },
            withUnsafeMutablePointer(to: &coastRoughSlider) { $0 },
            withUnsafeMutablePointer(to: &erosionSlider) { $0 },
            withUnsafeMutablePointer(to: &latNorthSlider) { $0 },
            withUnsafeMutablePointer(to: &latSouthSlider) { $0 },
            withUnsafeMutablePointer(to: &rainfallSlider) { $0 },
            withUnsafeMutablePointer(to: &tempSlider) { $0 },
            withUnsafeMutablePointer(to: &brushSizeSlider) { $0 },
            withUnsafeMutablePointer(to: &brushStrengthSlider) { $0 },
            withUnsafeMutablePointer(to: &continentNeckSlider) { $0 },
            withUnsafeMutablePointer(to: &sketchHeightSlider) { $0 },
            withUnsafeMutablePointer(to: &sketchWidthSlider) { $0 },
            withUnsafeMutablePointer(to: &popLogSlider) { $0 },
            withUnsafeMutablePointer(to: &regularitySlider) { $0 },
            withUnsafeMutablePointer(to: &radialSlider) { $0 },
            withUnsafeMutablePointer(to: &planStrengthSlider) { $0 },
            withUnsafeMutablePointer(to: &spreadSlider) { $0 },
            withUnsafeMutablePointer(to: &wallBendSlider) { $0 },
            withUnsafeMutablePointer(to: &farmlandSlider) { $0 },
            withUnsafeMutablePointer(to: &settleReliefSlider) { $0 },
            withUnsafeMutablePointer(to: &growReliefSlider) { $0 },
            withUnsafeMutablePointer(to: &growBrushSlider) { $0 },
            withUnsafeMutablePointer(to: &aerialExagSlider) { $0 },
            withUnsafeMutablePointer(to: &aerialTimeSlider) { $0 },
            withUnsafeMutablePointer(to: &aerialSunAzSlider) { $0 },
            withUnsafeMutablePointer(to: &aerialSunElSlider) { $0 },
            withUnsafeMutablePointer(to: &holoExagSlider) { $0 },
            withUnsafeMutablePointer(to: &townTimeSlider) { $0 },
            withUnsafeMutablePointer(to: &townSunAzSlider) { $0 },
            withUnsafeMutablePointer(to: &townSunElSlider) { $0 },
            withUnsafeMutablePointer(to: &townWearSlider) { $0 },
        ]
    }

    public func handlePointerDown(pointPt: CGPoint, clickCount: Int, modifiers: KeyModifiers) -> Bool {
        // 1. Settlement Timeline Scrubber
        if !timelineTrackRect.isEmpty && timelineTrackRect.insetBy(dx: -4, dy: -8).contains(pointPt) {
            isScrubbingTimeline = true
            scrubTimeline(at: pointPt)
            return true
        }

        // 2. Inspector Sliders
        let sidebarClip = lastSidebarRect.isEmpty ? nil : lastSidebarRect.insetBy(dx: 0, dy: 8)
        for ptr in allSliderPointers() {
            if let tr = sliderTracks[ptr.pointee.id],
               ptr.pointee.handlePointerDown(at: pointPt, trackRect: tr, viewportClip: sidebarClip, snapToStep: true) {
                activeSliderID = ptr.pointee.id
                return true
            }
        }

        if isPointInChrome(pointPt) {
            return false
        }

        // 2.5 Native Metal 3D Orbit / Pan / Fly-To / Landmass Picking
        if store.isActive3DMode {
            lastPointerPt = pointPt
            if clickCount >= 2 {
                if let hit = orbitCamera.intersectGroundPlane(screenPt: pointPt, viewportPt: lastViewportPt, planeY: 0.0) {
                    orbitCamera.flyTo(groundPoint: hit, zoomFactor: 0.72)
                    store.requestRedraw()
                }
                return true
            }
            if store.module == .world && store.worldCanvasMode == .holo,
               !modifiers.contains(.shift),
               let hr = store.holoRenderer,
               let hit = orbitCamera.intersectGroundPlane(screenPt: pointPt, viewportPt: lastViewportPt, planeY: 0.0) {
                let picked = hr.pickMassAt(worldPoint: hit)
                if picked >= 0 {
                    hr.selectedMassID = (hr.selectedMassID == picked) ? -1 : picked
                    store.requestRedraw()
                }
            }
            if modifiers.contains(.shift) {
                isPanning3D = true
            } else {
                isOrbiting3D = true
            }
            return true
        }

        // 3. Area / Region Polygon Vertex & Label Drag Hit-Test
        if let target = hitTestPolygonHandle(at: pointPt) {
            activePolyDrag = target
            return true
        }

        // 4. World Interactive Tools
        if store.module == .world, let gridPt = store.metalRenderer?.screenPointToWorldGrid(pointPt, camera: camera) {
            switch store.worldBrushTool {
            case .raise, .lower, .flatten:
                isSculptingTerrain = true
                store.applyTerrainBrushDab(gridX: gridPt.x, gridY: gridPt.y)
                return true
            case .warm, .cool, .wet, .dry:
                isPaintingClimate = true
                store.applyClimateBrushDab(gridX: gridPt.x, gridY: gridPt.y)
                return true
            case .continentPick, .continentNew, .continentAdd, .continentRemove:
                isPaintingContinent = true
                store.applyContinentBrushAt(gridX: gridPt.x, gridY: gridPt.y, commit: store.worldBrushTool == .continentPick)
                return true
            case .sketchLand, .sketchSea, .sketchRidge:
                isPaintingSketch = true
                store.paintWorldSketchAt(gridX: gridPt.x, gridY: gridPt.y, commit: false)
                return true
            case .placeAdd:
                store.addCustomPlaceAt(gx: Double(gridPt.x), gy: Double(gridPt.y))
                return true
            case .pan, .placePick:
                // Single click on a city opens PlaceCard
                if clickCount == 1, let cityIdx = nearestCityIndex(atGridX: Double(gridPt.x), y: Double(gridPt.y)) {
                    store.openPlaceCard(labelIndex: cityIdx)
                    return true
                }
            }
        }

        // 5. Grow Manual Tools
        if store.module == .grow,
           let s = store.growSummary,
           let mp = store.metalRenderer?.screenPointToMapMeters(pointPt, mapWidth: s.width ?? 600, mapHeight: s.height ?? 600, camera: camera) {
            if store.growTool != .select || clickCount == 1 {
                if store.growTool != .select {
                    store.applyGrowClickAt(wx: mp.x, wy: mp.y)
                    return true
                }
            }
        }

        if clickCount >= 2 {
            fitMapToViewport(viewportPt: lastViewportPt, animated: true)
            return true
        }

        // Click on Grow canvas in select mode checks hit while allowing drag pan
        if store.module == .grow && store.growTool == .select,
           let s = store.growSummary,
           let mp = store.metalRenderer?.screenPointToMapMeters(pointPt, mapWidth: s.width ?? 600, mapHeight: s.height ?? 600, camera: camera) {
            store.applyGrowClickAt(wx: mp.x, wy: mp.y)
        }

        isPanningCanvas = true
        lastPointerPt = pointPt
        camera.stopMotion()
        return true
    }

    public func handlePointerDrag(pointPt: CGPoint) {
        if isScrubbingTimeline {
            scrubTimeline(at: pointPt)
            return
        }
        if let sid = activeSliderID, let tr = sliderTracks[sid] {
            for ptr in allSliderPointers() where ptr.pointee.id == sid {
                _ = ptr.pointee.handlePointerDrag(to: pointPt, trackRect: tr, snapToStep: true)
                if sid == brushSizeSlider.id { store.brushRadiusCells = brushSizeSlider.value }
                if sid == brushStrengthSlider.id {
                    store.brushStrengthKm = brushStrengthSlider.value
                    store.climateBrushStrength = Double(brushStrengthSlider.value) / 0.8
                }
                if sid == growBrushSlider.id { store.growBrushRadius = growBrushSlider.value }
                if sid == aerialExagSlider.id { store.aerialOptions.exaggeration = Double(aerialExagSlider.value); store.requestRedraw() }
                if sid == aerialTimeSlider.id { store.aerialOptions.timeOfDay = Double(aerialTimeSlider.value); store.requestRedraw() }
                if sid == aerialSunAzSlider.id { store.aerialOptions.sunAzimuth = Double(aerialSunAzSlider.value); store.requestRedraw() }
                if sid == aerialSunElSlider.id { store.aerialOptions.sunElevation = Double(aerialSunElSlider.value); store.requestRedraw() }
                if sid == holoExagSlider.id { store.holoOptions.exaggeration = Double(holoExagSlider.value); store.requestRedraw() }
                if sid == townTimeSlider.id { store.town3DOptions.timeOfDay = Double(townTimeSlider.value); store.requestRedraw() }
                if sid == townSunAzSlider.id { store.town3DOptions.sunAzimuth = Double(townSunAzSlider.value); store.requestRedraw() }
                if sid == townSunElSlider.id { store.town3DOptions.sunElevation = Double(townSunElSlider.value); store.requestRedraw() }
                if sid == townWearSlider.id { store.town3DOptions.wear = Double(townWearSlider.value); store.requestRedraw() }
                break
            }
            return
        }
        if isOrbiting3D {
            let dx = Float(pointPt.x - lastPointerPt.x)
            let dy = Float(pointPt.y - lastPointerPt.y)
            lastPointerPt = pointPt
            orbitCamera.orbit(deltaScreenX: dx, deltaScreenY: dy)
            store.requestRedraw()
            return
        }
        if isPanning3D {
            let dx = Float(pointPt.x - lastPointerPt.x)
            let dy = Float(pointPt.y - lastPointerPt.y)
            lastPointerPt = pointPt
            orbitCamera.pan(deltaScreenX: dx, deltaScreenY: dy)
            store.requestRedraw()
            return
        }
        if let dragTarget = activePolyDrag {
            updatePolygonDrag(target: dragTarget, toScreenPt: pointPt)
            return
        }
        if isSculptingTerrain {
            if let gridPt = store.metalRenderer?.screenPointToWorldGrid(pointPt, camera: camera) {
                store.applyTerrainBrushDab(gridX: gridPt.x, gridY: gridPt.y)
            }
            return
        }
        if isPaintingClimate {
            if let gridPt = store.metalRenderer?.screenPointToWorldGrid(pointPt, camera: camera) {
                store.applyClimateBrushDab(gridX: gridPt.x, gridY: gridPt.y)
            }
            return
        }
        if isPaintingContinent {
            if let gridPt = store.metalRenderer?.screenPointToWorldGrid(pointPt, camera: camera) {
                store.applyContinentBrushAt(gridX: gridPt.x, gridY: gridPt.y, commit: false)
            }
            return
        }
        if isPaintingSketch {
            if let gridPt = store.metalRenderer?.screenPointToWorldGrid(pointPt, camera: camera) {
                store.paintWorldSketchAt(gridX: gridPt.x, gridY: gridPt.y, commit: false)
            }
            return
        }
        if isPanningCanvas {
            let delta = CGPoint(x: pointPt.x - lastPointerPt.x, y: pointPt.y - lastPointerPt.y)
            lastPointerPt = pointPt
            camera.pan(byScreenDelta: delta)
        }
    }

    public func handlePointerUp(pointPt: CGPoint, cancelled: Bool) {
        if isScrubbingTimeline {
            isScrubbingTimeline = false
            return
        }
        if let sid = activeSliderID {
            activeSliderID = nil
            commitSliderRelease(sid: sid, cancelled: cancelled)
            return
        }
        if let dragTarget = activePolyDrag {
            activePolyDrag = nil
            if !cancelled { commitPolygonDrag(target: dragTarget) }
            return
        }
        if isSculptingTerrain {
            isSculptingTerrain = false
            if !cancelled { store.commitTerrainBrushStroke() }
            return
        }
        if isPaintingClimate {
            isPaintingClimate = false
            if !cancelled { store.commitClimateBrushStroke() }
            return
        }
        if isPaintingContinent {
            isPaintingContinent = false
            if !cancelled && store.worldBrushTool != .continentPick {
                store.pushWorldEditUndoSnapshot()
                store.rebuildWorldVectorOverlay()
            }
            return
        }
        if isPaintingSketch {
            isPaintingSketch = false
            if !cancelled {
                store.pushWorldEditUndoSnapshot()
                store.regenerateWorld(keepTerrainEdits: false)
            }
            return
        }
        isPanningCanvas = false
        isOrbiting3D = false
        isPanning3D = false
    }

    private func commitSliderRelease(sid: String, cancelled: Bool) {
        for ptr in allSliderPointers() where ptr.pointee.id == sid {
            _ = ptr.pointee.handlePointerUp(cancelled: cancelled)
        }
        guard !cancelled else { return }
        switch sid {
        case landRatioSlider.id: store.worldParams.landRatio = Double(landRatioSlider.value); store.regenerateWorld()
        case platesSlider.id: store.worldParams.plates = Int(platesSlider.value); store.regenerateWorld()
        case mountainsSlider.id: store.worldParams.mountains = Double(mountainsSlider.value); store.regenerateWorld()
        case coastRoughSlider.id: store.worldParams.coastRoughness = Double(coastRoughSlider.value); store.regenerateWorld()
        case erosionSlider.id: store.worldParams.erosion = Double(erosionSlider.value); store.regenerateWorld()
        case latNorthSlider.id: store.worldParams.latNorth = Int(latNorthSlider.value); store.regenerateWorld()
        case latSouthSlider.id: store.worldParams.latSouth = Int(latSouthSlider.value); store.regenerateWorld()
        case rainfallSlider.id: store.worldParams.rainfall = Double(rainfallSlider.value); store.regenerateWorld(keepTerrainEdits: store.hasTerrainEdits)
        case tempSlider.id: store.worldParams.temperature = Double(tempSlider.value); store.regenerateWorld(keepTerrainEdits: store.hasTerrainEdits)
        case brushSizeSlider.id: store.brushRadiusCells = brushSizeSlider.value
        case brushStrengthSlider.id: store.brushStrengthKm = brushStrengthSlider.value
        case continentNeckSlider.id: store.continentNeck = Double(continentNeckSlider.value)
        case sketchHeightSlider.id: store.sketchHeight = Double(sketchHeightSlider.value)
        case sketchWidthSlider.id: store.sketchWidthKm = Double(sketchWidthSlider.value)
        case popLogSlider.id:
            let pop = Int(round(pow(10.0, Double(popLogSlider.value))))
            store.settlementParams.population = max(20, min(100000, pop))
            store.regenerateSettlement()
        case regularitySlider.id: store.settlementParams.regularity = Double(regularitySlider.value); store.regenerateSettlement()
        case radialSlider.id: store.settlementParams.radial = Double(radialSlider.value); store.regenerateSettlement()
        case planStrengthSlider.id: store.settlementParams.planStrength = Double(planStrengthSlider.value); store.regenerateSettlement()
        case spreadSlider.id: store.settlementParams.spread = Double(spreadSlider.value); store.regenerateSettlement()
        case wallBendSlider.id: store.settlementParams.wallBend = Double(wallBendSlider.value); store.regenerateSettlement()
        case farmlandSlider.id: store.settlementParams.farmland = Double(farmlandSlider.value); store.regenerateSettlement()
        case settleReliefSlider.id: store.settlementParams.relief = Double(settleReliefSlider.value); store.regenerateSettlement()
        case growReliefSlider.id: store.growParams.relief = Double(growReliefSlider.value); store.resetGrow()
        case growBrushSlider.id: store.growBrushRadius = growBrushSlider.value
        case aerialExagSlider.id: store.aerialOptions.exaggeration = Double(aerialExagSlider.value); store.requestRedraw()
        case aerialTimeSlider.id: store.aerialOptions.timeOfDay = Double(aerialTimeSlider.value); store.requestRedraw()
        case aerialSunAzSlider.id: store.aerialOptions.sunAzimuth = Double(aerialSunAzSlider.value); store.requestRedraw()
        case aerialSunElSlider.id: store.aerialOptions.sunElevation = Double(aerialSunElSlider.value); store.requestRedraw()
        case holoExagSlider.id: store.holoOptions.exaggeration = Double(holoExagSlider.value); store.requestRedraw()
        case townTimeSlider.id: store.town3DOptions.timeOfDay = Double(townTimeSlider.value); store.requestRedraw()
        case townSunAzSlider.id: store.town3DOptions.sunAzimuth = Double(townSunAzSlider.value); store.requestRedraw()
        case townSunElSlider.id: store.town3DOptions.sunElevation = Double(townSunElSlider.value); store.requestRedraw()
        case townWearSlider.id: store.town3DOptions.wear = Double(townWearSlider.value); store.requestRedraw()
        default: break
        }
    }

    private func scrubTimeline(at pt: CGPoint) {
        guard timelineTrackRect.width > 10 else { return }
        let frac = max(0.0, min(1.0, Double((pt.x - timelineTrackRect.minX) / timelineTrackRect.width)))
        let maxPop = max(60, store.settlementHistory?.maxPop ?? store.settlementParams.population)
        let minLog = log(30.0)
        let maxLog = log(Double(maxPop))
        let pop = Int(round(exp(minLog + (maxLog - minLog) * frac)))
        store.seekSettlementTimeline(to: pop)
    }

    private func nearestCityIndex(atGridX gx: Double, y gy: Double) -> Int? {
        guard let cities = store.worldSummary?.cities else { return nil }
        var bestIdx: Int? = nil
        var bestD2 = 169.0 // ~13 grid cells
        for c in cities {
            guard let idx = c.index else { continue }
            let d2 = (c.x - gx) * (c.x - gx) + (c.y - gy) * (c.y - gy)
            if d2 < bestD2 {
                bestD2 = d2
                bestIdx = idx
            }
        }
        return bestIdx
    }

    public func handleScroll(deltaX: Float, deltaY: Float, isGestureActive: Bool, isGestureEnded: Bool, isMomentum: Bool, isDiscrete: Bool, viewportPt: CGSize) {
        // ZeroKitCanvasView already negates NSEvent.scrollingDeltaX/Y into scroll-offset space (+deltaY = scroll down / content up).
        if !lastSidebarRect.isEmpty && lastSidebarRect.contains(lastPointerPt) {
            sidebarScrollY = max(0, min(sidebarMaxScrollY, sidebarScrollY + CGFloat(deltaY)))
            return
        }
        if !lastLibraryRect.isEmpty && lastLibraryRect.contains(lastPointerPt) {
            libraryScrollY = max(0, min(libraryMaxScrollY, libraryScrollY + CGFloat(deltaY)))
            return
        }
        if store.isActive3DMode {
            if isDiscrete {
                let factor: Float = deltaY < 0 ? 1.12 : (1.0 / 1.12)
                orbitCamera.zoom(factor: factor)
            } else {
                orbitCamera.pan(deltaScreenX: -deltaX, deltaScreenY: -deltaY)
            }
            store.requestRedraw()
            return
        }
        if isDiscrete {
            let factor: Float = deltaY < 0 ? 1.12 : (1.0 / 1.12)
            let pivot = lastPointerPt == .zero ? CGPoint(x: viewportPt.width * 0.5, y: viewportPt.height * 0.5) : lastPointerPt
            camera.zoom(by: factor, aroundScreenPt: pivot)
        } else {
            camera.pan(byScreenDelta: CGPoint(x: -CGFloat(deltaX), y: -CGFloat(deltaY)))
        }
    }

    public func handleHover(id: String?, pointerPt: CGPoint?) {
        guard let pt = pointerPt else {
            store.worldProbe = nil
            store.settlementProbe = nil
            return
        }
        lastPointerPt = pt
        if isPointInChrome(pt) {
            if store.worldProbe != nil || store.settlementProbe != nil {
                store.worldProbe = nil
                store.settlementProbe = nil
                store.requestRedraw()
            }
            return
        }
        if store.isActive3DMode {
            if store.module == .world && store.worldCanvasMode == .holo,
               let hr = store.holoRenderer,
               let hit = orbitCamera.intersectGroundPlane(screenPt: pt, viewportPt: lastViewportPt, planeY: 0.0) {
                let hovered = hr.pickMassAt(worldPoint: hit)
                if hr.hoveredMassID != hovered {
                    hr.hoveredMassID = hovered
                    store.requestRedraw()
                }
            }
            return
        }
        let frameBox = activeMapFrameBox(viewportPt: lastViewportPt)
        if !frameBox.isEmpty && !frameBox.contains(pt) {
            if store.worldProbe != nil || store.settlementProbe != nil {
                store.worldProbe = nil
                store.settlementProbe = nil
                store.requestRedraw()
            }
            return
        }
        if store.module == .world, let gp = store.metalRenderer?.screenPointToWorldGrid(pt, camera: camera) {
            store.probeWorldAt(gridX: gp.x, gridY: gp.y)
        } else if store.module == .settlement,
                  let s = store.settlementSummary,
                  let mp = store.metalRenderer?.screenPointToMapMeters(pt, mapWidth: s.width, mapHeight: s.height, camera: camera) {
            store.probeSettlementAt(wx: mp.x, wy: mp.y)
        }
    }

    public func handlePinch(magnificationDelta: Float, centerPt: CGPoint, began: Bool, ended: Bool) {
        let factor = max(0.5, min(2.0, 1.0 + magnificationDelta))
        if store.isActive3DMode {
            orbitCamera.zoom(factor: factor)
            store.requestRedraw()
        } else {
            camera.zoom(by: factor, aroundScreenPt: centerPt)
        }
    }

    public func handleKeyDown(_ event: KeyEvent) -> Bool {
        if focusedTextFieldID != nil {
            if event.keyCode == 53 || event.characters == "\u{1B}" {
                focusedTextFieldID = nil
                store.requestRedraw()
                return true
            }
            return false
        }
        if event.modifiers.contains(.command) {
            switch event.characters.lowercased() {
            case "0":
                if store.isActive3DMode { reset3DCamera(animated: true) }
                else { fitMapToViewport(viewportPt: lastViewportPt, animated: true) }
                return true
            case "=", "+":
                if store.isActive3DMode { orbitCamera.zoom(factor: 1.25); store.requestRedraw() }
                else { camera.zoom(by: 1.25, aroundScreenPt: CGPoint(x: lastViewportPt.width * 0.5, y: lastViewportPt.height * 0.5)) }
                return true
            case "-":
                if store.isActive3DMode { orbitCamera.zoom(factor: 0.8); store.requestRedraw() }
                else { camera.zoom(by: 0.8, aroundScreenPt: CGPoint(x: lastViewportPt.width * 0.5, y: lastViewportPt.height * 0.5)) }
                return true
            case "[": isSidebarCollapsed.toggle(); return true
            case "l": store.isLibraryOpen.toggle(); return true
            case "z":
                if event.modifiers.contains(.shift) {
                    if store.module == .world { store.redoWorldEdit() } else if store.module == .grow { store.redoGrow() }
                } else {
                    if store.module == .world { store.undoWorldEdit() } else if store.module == .grow { store.undoGrow() }
                }
                return true
            default: break
            }
        }
        if event.characters == " " {
            if store.module == .settlement { store.toggleSettlementTimelinePlay(); return true }
            if store.module == .grow { store.toggleGrowPlayback(); return true }
        }
        if event.characters.lowercased() == "r" && store.isActive3DMode {
            reset3DCamera(animated: true); return true
        }
        if event.characters.lowercased() == "g" && store.module == .grow {
            store.rushGrowToHorizon(); return true
        }
        return false
    }
}

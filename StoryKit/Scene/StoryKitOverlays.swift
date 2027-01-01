import CoreGraphics
import Foundation
import ZeroKitCore
import ZeroKitUI
import simd

// MARK: - Canvas Overlays: Mode Pills, Hover Probe HUD, PlaceCard, Area/Region Vertex Editor, Timeline & Grow Toolbar

extension StoryKitSceneController {

    internal func drawCanvasOverlays(ctx: RenderContext, input: ZeroKitFrameInput) {
        drawModeSwitcherPill(ctx: ctx, input: input)
        draw3DOverlaysIfNeeded(ctx: ctx, input: input)
        drawInteractivePolygonOverlay(ctx: ctx, input: input)
        drawWorldEditorOverlayIfNeeded(ctx: ctx, input: input)
        drawGrowDraftRoadOverlay(ctx: ctx)
        drawPlaceCardPopoverIfNeeded(ctx: ctx, input: input)
        drawHoverProbeHUD(ctx: ctx, input: input)
        drawSettlementTimelineIfNeeded(ctx: ctx, input: input)
        drawGrowBottomToolbarIfNeeded(ctx: ctx, input: input)
    }

    // MARK: - Top-Center Mode Pill (纸图 / 区域 / 编辑 | 地图 / 区域 + 返回世界)

    private func drawModeSwitcherPill(ctx: RenderContext, input: ZeroKitFrameInput) {
        let pal = ctx.palette
        let sidebarW = CGFloat(max(0, sidebarWidthSpring.value))
        let rightW = CGFloat(max(libraryWidthSpring.value, pluginsWidthSpring.value))
        let centerX = sidebarW + (input.viewportPt.width - sidebarW - rightW) * 0.5
        let pillY: CGFloat = 66

        if store.module == .world {
            let pillW: CGFloat = 336
            let pillR = CGRect(x: centerX - pillW * 0.5, y: pillY, width: pillW, height: 32)
            lastModePillRect = pillR
            ctx.addSoftShadow(pillR, radiusPt: 16, sigmaPt: 10, offsetYPt: 4, color: SIMD4(0, 0, 0, 0.22), layer: .glassChrome)
            ctx.addLiquidGlass(pillR, radiusPt: 16, tint: pal.glassTint, border: pal.glassBorder, borderWidthPt: 0.7, layer: .glassChrome)
            let modeBehavior = ChoiceGroupBehavior(
                groupID: "grp.wmode",
                items: [
                    .init(id: "paper", label: store.localized("纸图", "Paper", "紙図")),
                    .init(id: "areas", label: store.localized("区域", "Areas", "区域")),
                    .init(id: "aerial", label: store.localized("3D 沙盘", "3D World", "3D 沙盤")),
                    .init(id: "holo", label: store.localized("全息", "Holo", "全息")),
                    .init(id: "edit", label: store.localized("编辑", "Edit", "編集")),
                ],
                selectedID: store.worldCanvasMode.rawValue
            )
            ChoiceGroupAtom.draw(into: ctx, behavior: modeBehavior, rectPt: pillR.insetBy(dx: 3, dy: 3), style: .segmented, springIndex: controls.spring(id: "sp.wmode", target: Float(modeBehavior.selectedIndex), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: pillR, layer: .glassChrome, zOrder: 315)
        } else if store.module == .settlement {
            let hasBack = (store.enteredFromWorldPlace != nil)
            let pillW: CGFloat = hasBack ? 326 : 220
            let pillR = CGRect(x: centerX - pillW * 0.5, y: pillY, width: pillW, height: 32)
            lastModePillRect = pillR
            let bright3D = !ctx.palette.isLight && store.settlementCanvasMode == .town3d && (store.town3DOptions.style == .line || store.town3DOptions.style == .painted)
            let pillTint = bright3D ? SIMD4<Float>(0.09, 0.10, 0.12, 0.78) : pal.glassTint
            ctx.addSoftShadow(pillR, radiusPt: 16, sigmaPt: 10, offsetYPt: 4, color: SIMD4(0, 0, 0, 0.22), layer: .glassChrome)
            ctx.addLiquidGlass(pillR, radiusPt: 16, tint: pillTint, border: pal.glassBorder, borderWidthPt: 0.7, layer: .glassChrome)
            var sx = pillR.minX + 3
            if hasBack {
                ButtonAtom.draw(into: ctx, id: "btn.backWorld", title: store.localized("返回世界", "Back", "世界へ"), symbol: "chevron.left", variant: .ghost, rectPt: CGRect(x: sx, y: pillR.minY + 3, width: 102, height: 26), isHovered: input.hoveredID == "btn.backWorld", isPressed: input.pressedID == "btn.backWorld", clipPt: pillR, layer: .glassChrome, zOrder: 320)
                sx += 106
            }
            let smBehavior = ChoiceGroupBehavior(
                groupID: "grp.smode",
                items: [
                    .init(id: "map", label: store.localized("地图", "Map", "地図")),
                    .init(id: "regions", label: store.localized("区域", "Regions", "区域")),
                    .init(id: "town3d", label: store.localized("3D 沙盘", "3D Town", "3D 沙盤")),
                ],
                selectedID: store.settlementCanvasMode.rawValue
            )
            ChoiceGroupAtom.draw(into: ctx, behavior: smBehavior, rectPt: CGRect(x: sx, y: pillR.minY + 3, width: pillR.maxX - sx - 3, height: 26), style: .segmented, springIndex: controls.spring(id: "sp.smode", target: Float(smBehavior.selectedIndex), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: pillR, layer: .glassChrome, zOrder: 315)
        }
    }

    internal func activeMapFrameBox(viewportPt: CGSize) -> CGRect {
        guard let renderer = store.metalRenderer else {
            return CGRect(origin: .zero, size: viewportPt)
        }
        let inner = stageInnerRect(viewportPt: viewportPt)
        let box = renderer.computeFrameBox(camera: camera, stageInnerRect: inner)
        if box.width > 40 && box.height > 40 {
            return box
        }
        return inner
    }

    // MARK: - Interactive Area / Region Polygon & Vertex Drag Overlay

    private func drawInteractivePolygonOverlay(ctx: RenderContext, input: ZeroKitFrameInput) {
        let pal = ctx.palette
        guard let renderer = store.metalRenderer else { return }
        let frameClip = activeMapFrameBox(viewportPt: input.viewportPt)
        guard frameClip.width > 20, frameClip.height > 20 else { return }

        if store.module == .world && store.worldCanvasMode == .areas {
            for area in store.worldAreas {
                let isSel = (area.id == store.selectedAreaId)
                let pts = area.poly.compactMap { p -> CGPoint? in
                    guard p.count >= 2 else { return nil }
                    return renderer.worldGridToScreen(gx: p[0], gy: p[1], camera: camera)
                }
                let strokeCol = isSel ? pal.accent : SIMD4<Float>(0.25, 0.55, 0.75, 0.75)
                if pts.count >= 2 {
                    ctx.addPolyline(pts, widthPt: isSel ? 2.4 : 1.4, color: strokeCol, closed: true, clipPt: frameClip, layer: .overlay)
                }
                if isSel {
                    for pt in pts where frameClip.contains(pt) {
                        ctx.addRect(CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9), radiusPt: 4.5, fill: SIMD4<Float>(1, 1, 1, 1), border: pal.accent, borderWidthPt: 1.6, clipPt: frameClip, layer: .overlay)
                    }
                }
                if area.at.count >= 2 {
                    let cPt = renderer.worldGridToScreen(gx: area.at[0], gy: area.at[1], camera: camera)
                    let nm = store.language == "zh" ? area.zh : area.name
                    let tw = ctx.measureWidth(nm, role: .semibold, sizePt: 11) + 12
                    let pill = CGRect(x: cPt.x - tw * 0.5, y: cPt.y - 10, width: tw, height: 20)
                    if frameClip.insetBy(dx: 4, dy: 4).contains(cPt) {
                        ctx.addRect(pill, radiusPt: 10, fill: isSel ? pal.accent : pal.surfaceElevated, border: pal.glassBorder, borderWidthPt: 0.7, clipPt: frameClip, layer: .overlay)
                        ctx.drawText(nm, xPt: Float(pill.minX + 6), yPt: Float(pill.minY + 4), role: .semibold, sizePt: 11, color: isSel ? SIMD4(1, 1, 1, 1) : pal.textPrimary, clipPt: frameClip, layer: .overlay)
                    }
                }
            }
        } else if store.module == .settlement && store.settlementRegionsMode, let s = store.settlementSummary {
            for reg in store.settlementRegions {
                let isSel = (reg.id == store.selectedSettlementRegionId)
                let pts = reg.poly.compactMap { p -> CGPoint? in
                    guard p.count >= 2 else { return nil }
                    return renderer.mapMetersToScreen(wx: p[0], wy: p[1], mapWidth: s.width, mapHeight: s.height, camera: camera)
                }
                let strokeCol = isSel ? pal.accent : SIMD4<Float>(0.78, 0.45, 0.22, 0.80)
                if pts.count >= 2 {
                    ctx.addPolyline(pts, widthPt: isSel ? 2.4 : 1.5, color: strokeCol, closed: true, clipPt: frameClip, layer: .overlay)
                }
                if isSel {
                    for pt in pts where frameClip.contains(pt) {
                        ctx.addRect(CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9), radiusPt: 4.5, fill: SIMD4<Float>(1, 1, 1, 1), border: pal.accent, borderWidthPt: 1.6, clipPt: frameClip, layer: .overlay)
                    }
                }
                if reg.at.count >= 2 {
                    let cPt = renderer.mapMetersToScreen(wx: reg.at[0], wy: reg.at[1], mapWidth: s.width, mapHeight: s.height, camera: camera)
                    let nm = store.language == "zh" ? reg.zh : reg.name
                    let tw = ctx.measureWidth(nm, role: .semibold, sizePt: 11) + 12
                    let pill = CGRect(x: cPt.x - tw * 0.5, y: cPt.y - 10, width: tw, height: 20)
                    if frameClip.insetBy(dx: 4, dy: 4).contains(cPt) {
                        ctx.addRect(pill, radiusPt: 10, fill: isSel ? pal.accent : pal.surfaceElevated, border: pal.glassBorder, borderWidthPt: 0.7, clipPt: frameClip, layer: .overlay)
                        ctx.drawText(nm, xPt: Float(pill.minX + 6), yPt: Float(pill.minY + 4), role: .semibold, sizePt: 11, color: isSel ? SIMD4(1, 1, 1, 1) : pal.textPrimary, clipPt: frameClip, layer: .overlay)
                    }
                }
            }
        }
    }

    internal func hitTestPolygonHandle(at screenPt: CGPoint) -> PolyDragTarget? {
        guard let renderer = store.metalRenderer else { return nil }
        let frameClip = activeMapFrameBox(viewportPt: lastViewportPt)
        guard frameClip.isEmpty || frameClip.contains(screenPt) else { return nil }
        let hitR: CGFloat = 11.0

        if store.module == .world && store.worldCanvasMode == .areas {
            for area in store.worldAreas {
                if area.id == store.selectedAreaId {
                    for (i, p) in area.poly.enumerated() where p.count >= 2 {
                        let sp = renderer.worldGridToScreen(gx: p[0], gy: p[1], camera: camera)
                        if hypot(sp.x - screenPt.x, sp.y - screenPt.y) <= hitR {
                            return .worldAreaVertex(areaId: area.id, index: i)
                        }
                    }
                }
                if area.at.count >= 2 {
                    let lp = renderer.worldGridToScreen(gx: area.at[0], gy: area.at[1], camera: camera)
                    if abs(lp.x - screenPt.x) <= 44 && abs(lp.y - screenPt.y) <= 14 {
                        store.selectedAreaId = area.id
                        renameEditor = TextEditorState(text: store.language == "zh" ? area.zh : area.name)
                        return .worldAreaLabel(areaId: area.id)
                    }
                }
            }
        } else if store.module == .settlement && store.settlementRegionsMode, let s = store.settlementSummary {
            for reg in store.settlementRegions {
                if reg.id == store.selectedSettlementRegionId {
                    for (i, p) in reg.poly.enumerated() where p.count >= 2 {
                        let sp = renderer.mapMetersToScreen(wx: p[0], wy: p[1], mapWidth: s.width, mapHeight: s.height, camera: camera)
                        if hypot(sp.x - screenPt.x, sp.y - screenPt.y) <= hitR {
                            return .settleRegionVertex(regionId: reg.id, index: i)
                        }
                    }
                }
                if reg.at.count >= 2 {
                    let lp = renderer.mapMetersToScreen(wx: reg.at[0], wy: reg.at[1], mapWidth: s.width, mapHeight: s.height, camera: camera)
                    if abs(lp.x - screenPt.x) <= 44 && abs(lp.y - screenPt.y) <= 14 {
                        store.selectedSettlementRegionId = reg.id
                        renameEditor = TextEditorState(text: store.language == "zh" ? reg.zh : reg.name)
                        return .settleRegionLabel(regionId: reg.id)
                    }
                }
            }
        } else if store.module == .world && store.worldCanvasMode == .edit && store.showEditNames,
                  (store.worldBrushTool == .pan || store.worldBrushTool == .placePick),
                  let labels = store.worldSummary?.editableLabels {
            for lbl in labels {
                let sp = renderer.worldGridToScreen(gx: lbl.x, gy: lbl.y, camera: camera)
                if hypot(sp.x - screenPt.x, sp.y - screenPt.y) <= 16 {
                    store.selectedEditLabelIndex = lbl.index
                    renameEditor = TextEditorState(text: store.language == "zh" ? lbl.zh : lbl.name)
                    store.requestRedraw()
                    return .worldEditLabel(index: lbl.index)
                }
            }
        }
        return nil
    }

    internal func updatePolygonDrag(target: PolyDragTarget, toScreenPt pt: CGPoint) {
        guard let renderer = store.metalRenderer else { return }
        switch target {
        case .worldAreaVertex(let aid, let idx):
            guard let gp = renderer.screenPointToWorldGrid(pt, camera: camera),
                  let ai = store.worldAreas.firstIndex(where: { $0.id == aid }),
                  idx < store.worldAreas[ai].poly.count else { return }
            let cur = store.worldAreas[ai]
            var poly = cur.poly
            poly[idx] = [Double(gp.x), Double(gp.y)]
            store.worldAreas[ai] = WorldAreaModel(id: cur.id, kind: cur.kind, name: cur.name, zh: cur.zh, ja: cur.ja, at: cur.at, poly: poly, cells: cur.cells)
            store.requestRedraw()
        case .worldAreaLabel(let aid):
            guard let gp = renderer.screenPointToWorldGrid(pt, camera: camera),
                  let ai = store.worldAreas.firstIndex(where: { $0.id == aid }) else { return }
            let cur = store.worldAreas[ai]
            store.worldAreas[ai] = WorldAreaModel(id: cur.id, kind: cur.kind, name: cur.name, zh: cur.zh, ja: cur.ja, at: [Double(gp.x), Double(gp.y)], poly: cur.poly, cells: cur.cells)
            store.requestRedraw()
        case .worldEditLabel(let idx):
            guard let gp = renderer.screenPointToWorldGrid(pt, camera: camera) else { return }
            store.moveEditLabel(index: idx, gx: Double(gp.x), gy: Double(gp.y))
        case .settleRegionVertex(let rid, let idx):
            guard let s = store.settlementSummary,
                  let mp = renderer.screenPointToMapMeters(pt, mapWidth: s.width, mapHeight: s.height, camera: camera),
                  let ri = store.settlementRegions.firstIndex(where: { $0.id == rid }),
                  idx < store.settlementRegions[ri].poly.count else { return }
            let cur = store.settlementRegions[ri]
            var poly = cur.poly
            poly[idx] = [mp.x, mp.y]
            store.settlementRegions[ri] = SettlementRegionModel(id: cur.id, name: cur.name, zh: cur.zh, ja: cur.ja, at: cur.at, poly: poly, size: cur.size)
            store.requestRedraw()
        case .settleRegionLabel(let rid):
            guard let s = store.settlementSummary,
                  let mp = renderer.screenPointToMapMeters(pt, mapWidth: s.width, mapHeight: s.height, camera: camera),
                  let ri = store.settlementRegions.firstIndex(where: { $0.id == rid }) else { return }
            let cur = store.settlementRegions[ri]
            store.settlementRegions[ri] = SettlementRegionModel(id: cur.id, name: cur.name, zh: cur.zh, ja: cur.ja, at: [mp.x, mp.y], poly: cur.poly, size: cur.size)
            store.requestRedraw()
        }
    }

    internal func commitPolygonDrag(target: PolyDragTarget) {
        switch target {
        case .worldAreaVertex(let aid, _), .worldAreaLabel(let aid):
            if let area = store.worldAreas.first(where: { $0.id == aid }) {
                store.pushWorldEditUndoSnapshot()
                store.updateWorldArea(area)
            }
        case .worldEditLabel(let idx):
            store.pushWorldEditUndoSnapshot()
            if let lbl = store.worldSummary?.editableLabels?.first(where: { $0.index == idx }) {
                store.moveEditLabel(index: idx, gx: lbl.x, gy: lbl.y)
            }
            store.rebuildWorldVectorOverlay()
        case .settleRegionVertex(let rid, _), .settleRegionLabel(let rid):
            if let reg = store.settlementRegions.first(where: { $0.id == rid }) {
                store.updateSettlementRegion(reg)
            }
        }
    }

    // MARK: - Cartographer Editor View Overlay (Draggable Labels + Color-Ramp Legend)

    private func drawWorldEditorOverlayIfNeeded(ctx: RenderContext, input: ZeroKitFrameInput) {
        guard store.module == .world && store.worldCanvasMode == .edit, let renderer = store.metalRenderer else { return }
        let pal = ctx.palette

        // 1. Interactive Labels / Places overlay on the thematic raster (Cartographer namesThatFit priority + AABB collision avoidance)
        if store.showEditNames, let labels = store.worldSummary?.editableLabels {
            let mapTL = renderer.worldGridToScreen(gx: 0, gy: 0, camera: camera)
            let mapBR = renderer.worldGridToScreen(gx: Double(renderer.fieldW), gy: Double(renderer.fieldH), camera: camera)
            let mapFramePt = CGRect(x: mapTL.x, y: mapTL.y, width: max(1, mapBR.x - mapTL.x), height: max(1, mapBR.y - mapTL.y))
            func priority(of l: WorldLabelModel) -> Int {
                if store.selectedEditLabelIndex == l.index { return 0 }
                switch l.kind {
                case "continent", "ocean": return 1
                case "capital": return 2
                case "sea", "range", "desert", "forest", "basin": return 3
                case "city": return 4
                default: return 5
                }
            }
            let sorted = labels.sorted { priority(of: $0) < priority(of: $1) }
            var occupied: [CGRect] = []
            occupied.reserveCapacity(80)
            let maxCount = camera.zoom > 1.3 ? 120 : 64
            var drawn = 0
            for lbl in sorted {
                if drawn >= maxCount { break }
                let sp = renderer.worldGridToScreen(gx: lbl.x, gy: lbl.y, camera: camera)
                if sp.x < max(lastSidebarRect.maxX + 8, mapFramePt.minX + 12) || sp.x > min(input.viewportPt.width - 12, mapFramePt.maxX - 12) || sp.y < max(104, mapFramePt.minY + 12) || sp.y > min(input.viewportPt.height - 68, mapFramePt.maxY - 12) { continue }
                let isSel = (store.selectedEditLabelIndex == lbl.index)
                let isCity = (lbl.kind == "city" || lbl.kind == "capital")
                let nm = (lbl.kind == "capital" ? "★ " : "") + (store.language == "zh" ? lbl.zh : lbl.name)
                let tw = ctx.measureWidth(nm, role: isSel ? .semibold : .medium, sizePt: 10.5) + 10
                let pill = CGRect(x: sp.x - tw * 0.5, y: sp.y - (isCity ? 22 : 9), width: tw, height: 17)
                if pill.minX < mapFramePt.minX + 4 || pill.maxX > mapFramePt.maxX - 4 { continue }
                let padded = pill.insetBy(dx: -3, dy: -2)
                if !isSel && occupied.contains(where: { $0.intersects(padded) }) {
                    if isCity {
                        ctx.addRect(CGRect(x: sp.x - 2.5, y: sp.y - 2.5, width: 5, height: 5), radiusPt: 2.5, fill: SIMD4(1, 0.95, 0.85, 0.85), border: SIMD4(0.1, 0.1, 0.12, 0.8), borderWidthPt: 1.0, clipPt: mapFramePt, layer: .overlay)
                    }
                    continue
                }
                occupied.append(padded)
                drawn += 1
                if isCity {
                    ctx.addRect(CGRect(x: sp.x - 3.5, y: sp.y - 3.5, width: 7, height: 7), radiusPt: 3.5, fill: isSel ? pal.accent : SIMD4(1, 0.95, 0.85, 0.95), border: SIMD4(0.1, 0.1, 0.12, 0.9), borderWidthPt: 1.2, clipPt: mapFramePt, layer: .overlay)
                }
                ctx.addRect(pill, radiusPt: 8.5, fill: isSel ? pal.accent : SIMD4(0.08, 0.09, 0.12, 0.72), border: isSel ? SIMD4(1, 1, 1, 0.9) : SIMD4(1, 1, 1, 0.18), borderWidthPt: isSel ? 1.2 : 0.6, clipPt: mapFramePt, layer: .overlay)
                ctx.drawText(nm, xPt: Float(pill.minX + 5), yPt: Float(pill.minY + 2.5), role: isSel ? .semibold : .medium, sizePt: 10.5, color: SIMD4(1, 1, 1, 0.96), clipPt: mapFramePt, layer: .overlay)
            }
        }

        // 2. Thematic Color-Ramp Legend Bar (bottom-left of canvas)
        let view = store.effectiveEditorBaseView()
        let sidebarW = CGFloat(max(0, sidebarWidthSpring.value))
        let lx = sidebarW + 26
        let ly = input.viewportPt.height - 62
        let lw: CGFloat = 250
        let lh: CGFloat = 46
        let legR = CGRect(x: lx, y: ly, width: lw, height: lh)
        ctx.addSoftShadow(legR, radiusPt: 12, sigmaPt: 10, offsetYPt: 4, color: SIMD4(0, 0, 0, 0.25), layer: .overlay)
        ctx.addLiquidGlass(legR, radiusPt: 12, tint: SIMD4(pal.accent.x, pal.accent.y, pal.accent.z, ctx.palette.isLight ? 0.10 : 0.18), border: SIMD4(pal.accent.x, pal.accent.y, pal.accent.z, 0.65), borderWidthPt: 1.0, layer: .overlay)

        let title: String
        let stops: [SIMD3<Float>]
        let ticks: [String]
        switch view {
        case .elevation:
            title = store.localized("海拔 · 等高线", "Elevation", "標高")
            stops = [SIMD3(8,28,58)/255, SIMD3(70,130,170)/255, SIMD3(92,140,82)/255, SIMD3(196,190,116)/255, SIMD3(170,118,78)/255, SIMD3(245,245,250)/255]
            ticks = ["-5km", "0", "+2km", "+5.5km"]
        case .temperature:
            title = store.localized("年均气温", "Temperature", "気温")
            stops = [SIMD3(70,40,120)/255, SIMD3(110,170,230)/255, SIMD3(215,235,245)/255, SIMD3(245,225,110)/255, SIMD3(205,60,45)/255]
            ticks = ["-35°", "0°", "+15°", "+38°"]
        case .rain:
            title = store.localized("年降水量", "Rainfall", "降水量")
            stops = [SIMD3(140,95,55)/255, SIMD3(225,215,140)/255, SIMD3(95,170,105)/255, SIMD3(35,90,150)/255, SIMD3(45,50,130)/255]
            ticks = ["0", "800", "2000", "4500mm"]
        case .regions:
            title = store.localized("大洲分布（点选/划入）", "Continents", "大州")
            stops = [SIMD3(230,120,90)/255, SIMD3(90,160,230)/255, SIMD3(120,200,110)/255, SIMD3(230,190,80)/255, SIMD3(180,120,220)/255]
            ticks = ["1", "2", "3", "4", "5+"]
        case .sketch:
            title = store.localized("草图底图（陆地 / 海洋 / 山脉）", "Sketch Mask", "スケッチ")
            stops = [SIMD3(0.15,0.29,0.44), SIMD3(0.45,0.63,0.41), SIMD3(0.76,0.62,0.44)]
            ticks = [store.localized("海洋", "Sea", "海"), store.localized("陆地", "Land", "陸"), store.localized("山脉", "Ridge", "山")]
        case .auto, .relief:
            title = store.localized("编辑视图 · 地貌晕渲", "Editor · Relief", "編集・地貌")
            stops = [SIMD3(0.49,0.68,0.80), SIMD3(0.64,0.75,0.57), SIMD3(0.84,0.79,0.67), SIMD3(0.92,0.94,0.96)]
            ticks = [store.localized("海", "Sea", "海"), store.localized("平原", "Plain", "平地"), store.localized("高山", "Peak", "山")]
        }
        ctx.drawText(title, xPt: Float(legR.minX + 10), yPt: Float(legR.minY + 6), role: .semibold, sizePt: 10.5, color: pal.textPrimary, clipPt: legR, layer: .overlay)
        let barW = legR.width - 20
        let segW = barW / CGFloat(max(1, stops.count))
        for (i, c) in stops.enumerated() {
            ctx.addRect(CGRect(x: legR.minX + 10 + CGFloat(i) * segW, y: legR.minY + 22, width: segW + 0.5, height: 8), radiusPt: 2, fill: SIMD4(c.x, c.y, c.z, 0.95), clipPt: legR, layer: .overlay)
        }
        let stepX = barW / CGFloat(max(1, ticks.count - 1))
        for (i, tk) in ticks.enumerated() {
            let tw = ctx.measureWidth(tk, role: .mono, sizePt: 9.5)
            let tx = legR.minX + 10 + CGFloat(i) * stepX - (i == ticks.count - 1 ? tw : (i == 0 ? 0 : tw * 0.5))
            ctx.drawText(tk, xPt: Float(tx), yPt: Float(legR.minY + 32), role: .mono, sizePt: 9.5, color: pal.textSecondary, clipPt: legR, layer: .overlay)
        }
    }

    // MARK: - Grow Draft Road Polyline Preview

    private func drawGrowDraftRoadOverlay(ctx: RenderContext) {
        guard store.module == .grow, !store.growRoadDraftPts.isEmpty,
              let renderer = store.metalRenderer, let s = store.growSummary else { return }
        let pal = ctx.palette
        let frameClip = activeMapFrameBox(viewportPt: lastViewportPt)
        let pts = store.growRoadDraftPts.compactMap { p -> CGPoint? in
            guard p.count >= 2 else { return nil }
            return renderer.mapMetersToScreen(wx: p[0], wy: p[1], mapWidth: s.width ?? 600, mapHeight: s.height ?? 600, camera: camera)
        }
        if pts.count >= 2 {
            ctx.addPolyline(pts, widthPt: 3.0, color: pal.accent, closed: false, clipPt: frameClip, layer: .overlay)
        }
        for pt in pts where frameClip.contains(pt) {
            ctx.addRect(CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8), radiusPt: 4, fill: SIMD4(1, 1, 1, 1), border: pal.accent, borderWidthPt: 1.5, clipPt: frameClip, layer: .overlay)
        }
    }

    // MARK: - World PlaceCard Floating Popover

    private func drawPlaceCardPopoverIfNeeded(ctx: RenderContext, input: ZeroKitFrameInput) {
        guard store.module == .world, let card = store.activePlaceCard, let renderer = store.metalRenderer else { return }
        let pal = ctx.palette
        let frameClip = activeMapFrameBox(viewportPt: input.viewportPt)
        let anchor = renderer.worldGridToScreen(gx: card.x, gy: card.y, camera: camera)

        // City selection ring on map (strictly clipped inside frameBox)
        if frameClip.contains(anchor) {
            ctx.addRect(CGRect(x: anchor.x - 9, y: anchor.y - 9, width: 18, height: 18), radiusPt: 9, fill: SIMD4(pal.accent.x, pal.accent.y, pal.accent.z, 0.20), border: pal.accent, borderWidthPt: 2.0, clipPt: frameClip, layer: .overlay)
        }

        let cardW: CGFloat = 236
        let cardH: CGFloat = 136
        let px = max(340, min(input.viewportPt.width - cardW - 18, anchor.x + 14))
        let py = max(76, min(input.viewportPt.height - cardH - 18, anchor.y - cardH * 0.5))
        let rect = CGRect(x: px, y: py, width: cardW, height: cardH)
        lastPlaceCardRect = rect

        ctx.addSoftShadow(rect, radiusPt: 14, sigmaPt: 16, offsetYPt: 6, color: SIMD4(0, 0, 0, 0.30), layer: .overlay)
        ctx.addLiquidGlass(rect, radiusPt: 14, tint: pal.glassTint, border: pal.glassBorder, borderWidthPt: 0.8, layer: .overlay)

        let title = (card.kind == "capital" ? "★ " : "") + (store.language == "zh" ? card.zh : card.name)
        ctx.drawText(title, xPt: Float(rect.minX + 12), yPt: Float(rect.minY + 12), role: .semibold, sizePt: 13.5, color: pal.textPrimary, maxWidthPt: cardW - 44, clipPt: rect, layer: .overlay)
        ButtonAtom.draw(into: ctx, id: "pc.close", title: "", symbol: "xmark", variant: .ghost, rectPt: CGRect(x: rect.maxX - 30, y: rect.minY + 8, width: 24, height: 24), isHovered: input.hoveredID == "pc.close", isPressed: input.pressedID == "pc.close", clipPt: rect, layer: .overlay, zOrder: 360)

        let sub1 = "\(card.realmName.isEmpty ? store.localized("自由城", "Free City", "自由都市") : card.realmName) · \(card.cultureName)"
        ctx.drawText(sub1, xPt: Float(rect.minX + 12), yPt: Float(rect.minY + 34), role: .regular, sizePt: 11.5, color: pal.textSecondary, maxWidthPt: cardW - 24, clipPt: rect, layer: .overlay)
        let sub2 = store.localized("估算人口：\(card.population)", "Est. Pop: \(card.population)", "推定人口：\(card.population)")
        ctx.drawText(sub2, xPt: Float(rect.minX + 12), yPt: Float(rect.minY + 54), role: .mono, sizePt: 11.5, color: pal.textPrimary, clipPt: rect, layer: .overlay)

        ButtonAtom.draw(into: ctx, id: "pc.enter", title: store.localized("进入聚落视图", "Enter Settlement", "集落図へ入る"), symbol: "building.2.fill", variant: .primary, rectPt: CGRect(x: rect.minX + 12, y: rect.maxY - 40, width: cardW - 58, height: 28), isHovered: input.hoveredID == "pc.enter", isPressed: input.pressedID == "pc.enter", clipPt: rect, layer: .overlay, zOrder: 360)
        ButtonAtom.draw(into: ctx, id: "pc.delete", title: "", symbol: "trash", variant: .secondary, rectPt: CGRect(x: rect.maxX - 40, y: rect.maxY - 40, width: 28, height: 28), isHovered: input.hoveredID == "pc.delete", isPressed: input.pressedID == "pc.delete", clipPt: rect, layer: .overlay, zOrder: 360)
    }

    // MARK: - Top-Right Hover Probe HUD (Cartographer placement: clears bottom-right scalebar & compass)

    private func drawHoverProbeHUD(ctx: RenderContext, input: ZeroKitFrameInput) {
        guard !store.isActive3DMode else { return }
        let probe: ProbeCardModel? = (store.module == .world) ? store.worldProbe : ((store.module == .settlement) ? store.settlementProbe : nil)
        guard let probe, (!probe.title.isEmpty || !probe.rows.isEmpty) else { return }

        let pal = ctx.palette
        let frameBox = activeMapFrameBox(viewportPt: input.viewportPt)
        let rightW = CGFloat(max(libraryWidthSpring.value, pluginsWidthSpring.value))
        let rows = probe.rows.prefix(7)
        let cardW: CGFloat = 210
        let cardH: CGFloat = 34 + CGFloat(rows.count) * 18
        let anchorRight = frameBox.width > cardW + 40 ? (frameBox.maxX - 16) : (input.viewportPt.width - rightW - 16)
        let anchorTop: CGFloat = {
            if frameBox.height > cardH + 40 {
                // Settlement puts compass in top-right; tuck probe cleanly below it
                return frameBox.minY + (store.module == .settlement ? 104 : 16)
            }
            return 112
        }()
        let rect = CGRect(
            x: max(16, anchorRight - cardW),
            y: anchorTop,
            width: cardW,
            height: cardH
        )
        ctx.addSoftShadow(rect, radiusPt: 12, sigmaPt: 12, offsetYPt: 4, color: SIMD4(0, 0, 0, 0.24), layer: .overlay)
        ctx.addLiquidGlass(rect, radiusPt: 12, tint: pal.glassTint, border: pal.glassBorder, borderWidthPt: 0.7, layer: .overlay)

        ctx.drawText(probe.title, xPt: Float(rect.minX + 10), yPt: Float(rect.minY + 9), role: .semibold, sizePt: 12, color: pal.textPrimary, maxWidthPt: cardW - 20, clipPt: rect, layer: .overlay)
        var ry = rect.minY + 29
        for row in rows where row.count >= 2 {
            ctx.drawText(row[0], xPt: Float(rect.minX + 10), yPt: Float(ry), role: .regular, sizePt: 10.5, color: pal.textSecondary, clipPt: rect, layer: .overlay)
            let vw = ctx.measureWidth(row[1], role: .mono, sizePt: 10.5)
            ctx.drawText(row[1], xPt: Float(rect.maxX - 10 - vw), yPt: Float(ry), role: .mono, sizePt: 10.5, color: pal.textPrimary, clipPt: rect, layer: .overlay)
            ry += 18
        }
    }

    // MARK: - Bottom-Center Settlement Growth Timeline

    private func drawSettlementTimelineIfNeeded(ctx: RenderContext, input: ZeroKitFrameInput) {
        guard store.module == .settlement, store.settlementSummary != nil else { return }
        let pal = ctx.palette
        let sidebarW = CGFloat(max(0, sidebarWidthSpring.value))
        let rightW = CGFloat(max(libraryWidthSpring.value, pluginsWidthSpring.value))
        let availW = max(320, input.viewportPt.width - sidebarW - rightW - 36)
        let barW = min(500, availW)
        let barH: CGFloat = 44
        let centerX = sidebarW + (input.viewportPt.width - sidebarW - rightW) * 0.5
        let rect = CGRect(x: centerX - barW * 0.5, y: input.viewportPt.height - barH - 16, width: barW, height: barH)
        lastBottomBarRect = rect

        let bright3D = !ctx.palette.isLight && store.settlementCanvasMode == .town3d && (store.town3DOptions.style == .line || store.town3DOptions.style == .painted)
        let tlTint = bright3D ? SIMD4<Float>(0.09, 0.10, 0.12, 0.78) : pal.glassTint
        ctx.addSoftShadow(rect, radiusPt: 22, sigmaPt: 14, offsetYPt: 5, color: SIMD4(0, 0, 0, 0.28), layer: .glassChrome)
        ctx.addLiquidGlass(rect, radiusPt: 22, tint: tlTint, border: pal.glassBorder, borderWidthPt: 0.75, layer: .glassChrome)

        ButtonAtom.draw(into: ctx, id: "tl.play", title: "", symbol: store.isTimelinePlaying ? "pause.fill" : "play.fill", variant: .primary, rectPt: CGRect(x: rect.minX + 8, y: rect.midY - 14, width: 30, height: 28), isHovered: input.hoveredID == "tl.play", isPressed: input.pressedID == "tl.play", clipPt: rect, layer: .glassChrome, zOrder: 330)

        let maxPop = max(60, store.settlementHistory?.maxPop ?? store.settlementParams.population)
        let curPop = max(30, min(maxPop, store.timelinePop))
        let frac = Float((log(Double(curPop)) - log(30.0)) / max(0.01, log(Double(maxPop)) - log(30.0)))

        let trackX = rect.minX + 48
        let trackW = max(80, rect.width - 142)
        let trackR = CGRect(x: trackX, y: rect.midY - 3, width: trackW, height: 6)
        timelineTrackRect = trackR
        ctx.addRect(trackR, radiusPt: 3, fill: pal.border, clipPt: rect, layer: .glassChrome)
        ctx.addRect(CGRect(x: trackR.minX, y: trackR.minY, width: max(6, trackR.width * CGFloat(frac)), height: 6), radiusPt: 3, fill: pal.accent, clipPt: rect, layer: .glassChrome)
        let knobX = trackR.minX + trackR.width * CGFloat(frac)
        ctx.addRect(CGRect(x: knobX - 7, y: trackR.midY - 7, width: 14, height: 14), radiusPt: 7, fill: SIMD4(1, 1, 1, 1), border: pal.accent, borderWidthPt: 2.0, clipPt: rect, layer: .glassChrome)

        let popLabel = "\(curPop) " + store.localized("人", "pop", "人")
        let pw = ctx.measureWidth(popLabel, role: .mono, sizePt: 11.5)
        ctx.drawText(popLabel, xPt: Float(rect.maxX - 14 - pw), yPt: Float(rect.midY - 6.5), role: .mono, sizePt: 11.5, color: pal.textPrimary, clipPt: rect, layer: .glassChrome)
    }

    // MARK: - Bottom-Center Grow Manual Drawing & Playback Toolbar

    private func drawGrowBottomToolbarIfNeeded(ctx: RenderContext, input: ZeroKitFrameInput) {
        guard store.module == .grow else { return }
        let pal = ctx.palette
        let sidebarW = CGFloat(max(0, sidebarWidthSpring.value))
        let rightW = CGFloat(max(libraryWidthSpring.value, pluginsWidthSpring.value))
        let centerX = sidebarW + (input.viewportPt.width - sidebarW - rightW) * 0.5

        let hasSubRow = (store.growTool == .road || store.growTool == .build || store.growTool == .terrain)
        let barW = min(680, max(440, input.viewportPt.width - sidebarW - rightW - 28))
        let barH: CGFloat = hasSubRow ? 82 : 46
        let rect = CGRect(x: centerX - barW * 0.5, y: input.viewportPt.height - barH - 14, width: barW, height: barH)
        lastBottomBarRect = rect

        ctx.addSoftShadow(rect, radiusPt: 18, sigmaPt: 16, offsetYPt: 6, color: SIMD4(0, 0, 0, 0.30), layer: .glassChrome)
        ctx.addLiquidGlass(rect, radiusPt: 18, tint: pal.glassTint, border: pal.glassBorder, borderWidthPt: 0.75, layer: .glassChrome)

        // Row 1: Main Manual Tools + Playback / Rush
        let r1Y = rect.minY + 9
        let toolBehavior = ChoiceGroupBehavior(
            groupID: "grp.gtool",
            items: [
                .init(id: "select", label: store.localized("点选", "Pick", "選択")),
                .init(id: "road", label: store.localized("道路", "Road", "道路")),
                .init(id: "build", label: store.localized("建筑", "Build", "建築")),
                .init(id: "terrain", label: store.localized("地形", "Terr", "地形")),
                .init(id: "demolish", label: store.localized("拆除", "Del", "撤去")),
            ],
            selectedID: store.growTool.rawValue
        )
        let toolW = min(264, barW * 0.45)
        ChoiceGroupAtom.draw(into: ctx, behavior: toolBehavior, rectPt: CGRect(x: rect.minX + 8, y: r1Y, width: toolW, height: 28), style: .segmented, springIndex: controls.spring(id: "sp.gtool", target: Float(toolBehavior.selectedIndex), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: rect, layer: .glassChrome, zOrder: 330)

        var rx = rect.maxX - 8
        rx -= 80
        ButtonAtom.draw(into: ctx, id: "grow.rush", title: store.localized("长满", "Rush", "完了"), symbol: "bolt.fill", variant: .primary, rectPt: CGRect(x: rx, y: r1Y, width: 80, height: 28), isHovered: input.hoveredID == "grow.rush", isPressed: input.pressedID == "grow.rush", isDisabled: store.isBusy, clipPt: rect, layer: .glassChrome, zOrder: 330)
        rx -= 46
        ButtonAtom.draw(into: ctx, id: "grow.step15", title: "+15", variant: .secondary, rectPt: CGRect(x: rx, y: r1Y, width: 42, height: 28), isHovered: input.hoveredID == "grow.step15", isPressed: input.pressedID == "grow.step15", isDisabled: store.isBusy, clipPt: rect, layer: .glassChrome, zOrder: 330)
        rx -= 40
        ButtonAtom.draw(into: ctx, id: "grow.step1", title: "+1", variant: .secondary, rectPt: CGRect(x: rx, y: r1Y, width: 36, height: 28), isHovered: input.hoveredID == "grow.step1", isPressed: input.pressedID == "grow.step1", isDisabled: store.isBusy, clipPt: rect, layer: .glassChrome, zOrder: 330)
        rx -= 44
        ButtonAtom.draw(into: ctx, id: "grow.speed", title: "\(store.growPlaySpeed)×", variant: .ghost, rectPt: CGRect(x: rx, y: r1Y, width: 40, height: 28), isHovered: input.hoveredID == "grow.speed", isPressed: input.pressedID == "grow.speed", clipPt: rect, layer: .glassChrome, zOrder: 330)
        rx -= 34
        ButtonAtom.draw(into: ctx, id: "grow.play", title: "", symbol: store.isGrowPlaying ? "pause.fill" : "play.fill", variant: store.isGrowPlaying ? .primary : .secondary, rectPt: CGRect(x: rx, y: r1Y, width: 30, height: 28), isHovered: input.hoveredID == "grow.play", isPressed: input.pressedID == "grow.play", clipPt: rect, layer: .glassChrome, zOrder: 330)

        // Row 2: Tool Sub-options
        guard hasSubRow else { return }
        let r2Y = rect.minY + 45
        if store.growTool == .road {
            let rBehavior = ChoiceGroupBehavior(
                groupID: "grp.groad",
                items: [
                    .init(id: "main", label: store.localized("大路", "Main", "大通り")),
                    .init(id: "street", label: store.localized("街", "Street", "街路")),
                    .init(id: "lane", label: store.localized("巷", "Lane", "路地")),
                ],
                selectedID: store.growRoadKind
            )
            ChoiceGroupAtom.draw(into: ctx, behavior: rBehavior, rectPt: CGRect(x: rect.minX + 8, y: r2Y, width: 180, height: 26), style: .segmented, springIndex: controls.spring(id: "sp.groad", target: Float(max(0, rBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: rect, layer: .glassChrome, zOrder: 330)
            let ptsCount = store.growRoadDraftPts.count
            ctx.drawText(store.localized("已点 \(ptsCount) 个路点", "\(ptsCount) road pts", "\(ptsCount) 点"), xPt: Float(rect.minX + 198), yPt: Float(r2Y + 6), role: .mono, sizePt: 11, color: pal.textSecondary, clipPt: rect, layer: .glassChrome)
            ButtonAtom.draw(into: ctx, id: "grow.commitRoad", title: store.localized("铺好道路", "Commit Road", "舗装"), variant: .primary, rectPt: CGRect(x: rect.maxX - 150, y: r2Y, width: 78, height: 26), isHovered: input.hoveredID == "grow.commitRoad", isPressed: input.pressedID == "grow.commitRoad", isDisabled: ptsCount < 2, clipPt: rect, layer: .glassChrome, zOrder: 330)
            ButtonAtom.draw(into: ctx, id: "grow.cancelRoad", title: store.localized("取消", "Cancel", "取消"), variant: .ghost, rectPt: CGRect(x: rect.maxX - 66, y: r2Y, width: 58, height: 26), isHovered: input.hoveredID == "grow.cancelRoad", isPressed: input.pressedID == "grow.cancelRoad", isDisabled: ptsCount == 0, clipPt: rect, layer: .glassChrome, zOrder: 330)
        } else if store.growTool == .build {
            let bBehavior = ChoiceGroupBehavior(
                groupID: "grp.gbuild",
                items: [
                    .init(id: "home", label: store.localized("住处", "Home", "住居")),
                    .init(id: "field", label: store.localized("农田", "Field", "農地")),
                    .init(id: "shop", label: store.localized("铺子", "Shop", "商店")),
                    .init(id: "yard", label: store.localized("料场", "Yard", "資材")),
                    .init(id: "hall", label: store.localized("公所", "Hall", "公所")),
                    .init(id: "center", label: store.localized("村心", "Center", "中心")),
                ],
                selectedID: store.growBuildUse
            )
            ChoiceGroupAtom.draw(into: ctx, behavior: bBehavior, rectPt: CGRect(x: rect.minX + 8, y: r2Y, width: rect.width - 16, height: 26), style: .segmented, springIndex: controls.spring(id: "sp.gbuild", target: Float(max(0, bBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: rect, layer: .glassChrome, zOrder: 330)
        } else if store.growTool == .terrain {
            let tbBehavior = ChoiceGroupBehavior(
                groupID: "grp.gtb",
                items: [
                    .init(id: "raise", label: store.localized("抬高", "Raise", "隆起")),
                    .init(id: "lower", label: store.localized("压低", "Lower", "沈降")),
                    .init(id: "flatten", label: store.localized("平整", "Flat", "平坦")),
                    .init(id: "water", label: store.localized("挖水", "Water", "水域")),
                    .init(id: "land", label: store.localized("填陆", "Land", "陸地")),
                ],
                selectedID: store.growTerrainBrush
            )
            ChoiceGroupAtom.draw(into: ctx, behavior: tbBehavior, rectPt: CGRect(x: rect.minX + 8, y: r2Y, width: rect.width - 16, height: 26), style: .segmented, springIndex: controls.spring(id: "sp.gtb", target: Float(max(0, tbBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: rect, layer: .glassChrome, zOrder: 330)
        }
    }

    // MARK: - P2 3D Floating Labels & Tactical HUD (Holo + Town3D)

    private func draw3DOverlaysIfNeeded(ctx: RenderContext, input: ZeroKitFrameInput) {
        guard store.isActive3DMode else { return }
        let pal = ctx.palette
        let sidebarW = CGFloat(max(0, sidebarWidthSpring.value))
        let rightW = CGFloat(max(libraryWidthSpring.value, pluginsWidthSpring.value))
        let safeCanvas = CGRect(
            x: sidebarW + 30,
            y: 108,
            width: max(80, input.viewportPt.width - sidebarW - rightW - 56),
            height: max(80, input.viewportPt.height - 178)
        )

        if store.module == .world && store.worldCanvasMode == .aerial,
           let ar = store.aerialRenderer,
           ar.hasData {
            if store.aerialOptions.showLabels, let cities = store.worldSummary?.cities {
                var placed: [CGRect] = []
                let sorted = cities.sorted { ($0.kind == "capital" ? 1 : 0) > ($1.kind == "capital" ? 1 : 0) }
                let baseStem = max(0.65, min(3.0, orbitCamera.distance * 0.022))
                for city in sorted.prefix(18) {
                    let elevKm = ar.sampleElevationKm(gx: city.x, gy: city.y)
                    let wp = ar.worldPositionForGrid(gx: city.x, gy: city.y, elevKm: elevKm, exaggeration: store.aerialOptions.exaggeration)
                    let topWp = wp + SIMD3<Float>(0, baseStem * (city.kind == "capital" ? 1.45 : 1.0), 0)
                    guard let pBase = orbitCamera.project(wp, viewportPt: input.viewportPt),
                          let pTop = orbitCamera.project(topWp, viewportPt: input.viewportPt) else { continue }
                    let label = (city.kind == "capital" ? "★ " : "") + (store.language == "zh" ? (city.zh ?? city.name) : city.name)
                    let tw = min(136, ctx.measureWidth(label, role: .semibold, sizePt: 10.5)) + 14
                    let pill = CGRect(x: pTop.x - tw * 0.5, y: pTop.y - 19, width: tw, height: 19)
                    guard safeCanvas.contains(pill) else { continue }
                    if placed.contains(where: { $0.insetBy(dx: -4, dy: -3).intersects(pill) }) { continue }
                    placed.append(pill)

                    let isCap = (city.kind == "capital")
                    let pinCol: SIMD4<Float> = isCap ? SIMD4<Float>(1.0, 0.78, 0.34, 0.92) : SIMD4<Float>(0.90, 0.94, 1.0, 0.78)
                    ctx.addPolyline([pBase, CGPoint(x: pTop.x, y: pill.maxY)], widthPt: 1.0, color: pinCol, closed: false, clipPt: safeCanvas, layer: .overlay)
                    ctx.addRect(CGRect(x: pBase.x - 2.0, y: pBase.y - 2.0, width: 4.0, height: 4.0), radiusPt: 2.0, fill: pinCol, clipPt: safeCanvas, layer: .overlay)
                    ctx.addRect(pill, radiusPt: 9.5, fill: SIMD4<Float>(0.08, 0.09, 0.12, 0.80), border: pinCol, borderWidthPt: 0.7, clipPt: safeCanvas, layer: .overlay)
                    ctx.drawText(label, xPt: Float(pill.minX + 7), yPt: Float(pill.minY + 3.5), role: .semibold, sizePt: 10.5, color: SIMD4<Float>(0.96, 0.97, 0.99, 1.0), maxWidthPt: tw - 12, clipPt: pill, layer: .overlay)
                }
            }

            // Compact bottom-right Aerial 3D telemetry badge (zero collision with top-center mode pill)
            let totalMin = Int(round(store.aerialOptions.timeOfDay * 60.0)) % (24 * 60)
            let treeK = Double(ar.treeInstanceCount) / 1000.0
            let stats = String(format: "%d cities · %d bldgs · %.1fk trees · %02d:%02d", ar.cityCount, ar.miniInstanceCount, treeK, totalMin / 60, totalMin % 60)
            let cardW: CGFloat = max(236, ctx.measureWidth(stats, role: .mono, sizePt: 10.5) + 22)
            let cardH: CGFloat = 46
            let rect = CGRect(x: input.viewportPt.width - rightW - cardW - 14, y: input.viewportPt.height - cardH - 14, width: cardW, height: cardH)
            ctx.addSoftShadow(rect, radiusPt: 12, sigmaPt: 10, offsetYPt: 4, color: SIMD4(0, 0, 0, 0.28), layer: .glassChrome)
            ctx.addLiquidGlass(rect, radiusPt: 12, tint: pal.glassTint, border: pal.glassBorder, borderWidthPt: 0.7, layer: .glassChrome)
            ctx.drawText(stats, xPt: Float(rect.minX + 10), yPt: Float(rect.minY + 8), role: .mono, sizePt: 10.5, color: pal.textPrimary, clipPt: rect, layer: .glassChrome)
            ctx.drawText(store.localized("拖拽旋转 · 双指平移 · 双击飞近", "Drag Orbit · Scroll Pan · Dbl-Click Fly", "ドラッグ回転・ダブルクリック飛行"), xPt: Float(rect.minX + 10), yPt: Float(rect.minY + 26), role: .regular, sizePt: 9.5, color: pal.textSecondary, maxWidthPt: cardW - 20, clipPt: rect, layer: .glassChrome)
        } else if store.module == .world && store.worldCanvasMode == .holo,
           let hr = store.holoRenderer,
           let meta = hr.meta {
            if store.holoOptions.showLabels {
                var placed: [CGRect] = []
                for lbl in meta.labels.prefix(16) {
                    let wp = hr.worldPositionForGrid(gx: lbl.gx, gy: lbl.gy, elevKm: lbl.elevKm, exaggeration: store.holoOptions.exaggeration)
                    let topWp = wp + SIMD3<Float>(0, lbl.kind == "capital" ? 4.2 : 2.6, 0)
                    guard let pBase = orbitCamera.project(wp, viewportPt: input.viewportPt),
                          let pTop = orbitCamera.project(topWp, viewportPt: input.viewportPt),
                          safeCanvas.contains(pTop) else { continue }
                    let tw = min(130, ctx.measureWidth(lbl.name, role: .semibold, sizePt: 10.5)) + 14
                    let pill = CGRect(x: pTop.x - tw * 0.5, y: pTop.y - 19, width: tw, height: 19)
                    if placed.contains(where: { $0.insetBy(dx: -4, dy: -3).intersects(pill) }) { continue }
                    placed.append(pill)

                    let accentCol: SIMD4<Float> = (lbl.kind == "capital")
                        ? SIMD4<Float>(1.0, 0.48, 0.22, 0.92)
                        : SIMD4<Float>(0.55, 0.80, 1.0, 0.82)
                    ctx.addPolyline([pBase, CGPoint(x: pTop.x, y: pill.maxY)], widthPt: 1.0, color: accentCol, closed: false, clipPt: safeCanvas, layer: .overlay)
                    ctx.addRect(CGRect(x: pBase.x - 2.5, y: pBase.y - 2.5, width: 5, height: 5), radiusPt: 2.5, fill: accentCol, clipPt: safeCanvas, layer: .overlay)
                    ctx.addRect(pill, radiusPt: 4, fill: SIMD4<Float>(0.04, 0.08, 0.13, 0.82), border: accentCol, borderWidthPt: 0.8, clipPt: safeCanvas, layer: .overlay)
                    ctx.drawText(lbl.name, xPt: Float(pill.minX + 7), yPt: Float(pill.minY + 3.5), role: .semibold, sizePt: 10.5, color: SIMD4<Float>(0.90, 0.95, 1.0, 1.0), maxWidthPt: tw - 12, clipPt: pill, layer: .overlay)
                }
            }

            if store.holoOptions.showHUD {
                let cardW: CGFloat = 228
                let hasSel = hr.selectedMassID >= 0 && meta.masses.contains(where: { $0.id == hr.selectedMassID })
                let cardH: CGFloat = hasSel ? 114 : 92
                let rect = CGRect(x: input.viewportPt.width - rightW - cardW - 16, y: input.viewportPt.height - cardH - 16, width: cardW, height: cardH)
                ctx.addSoftShadow(rect, radiusPt: 12, sigmaPt: 10, offsetYPt: 4, color: SIMD4(0, 0, 0, 0.30), layer: .glassChrome)
                ctx.addLiquidGlass(rect, radiusPt: 12, tint: SIMD4<Float>(0.05, 0.10, 0.16, 0.72), border: pal.accent, borderWidthPt: 0.8, layer: .glassChrome)
                ctx.drawText(store.localized("HOLO // 全息地形遥测", "HOLO // TERRAIN TELEMETRY", "HOLO // 地形テレメトリ"), xPt: Float(rect.minX + 10), yPt: Float(rect.minY + 9), role: .mono, sizePt: 10, color: pal.accent, clipPt: rect, layer: .glassChrome)
                ctx.drawText(String(format: "PEAK %.2f km · MASSES %d", meta.peak, meta.massCount), xPt: Float(rect.minX + 10), yPt: Float(rect.minY + 29), role: .mono, sizePt: 11, color: SIMD4<Float>(0.88, 0.94, 1.0, 1.0), clipPt: rect, layer: .glassChrome)
                if let sel = meta.masses.first(where: { $0.id == hr.selectedMassID }) {
                    ctx.drawText(String(format: "LOCK #%d · %d cells · %.2f km", sel.id + 1, sel.cells, sel.peak), xPt: Float(rect.minX + 10), yPt: Float(rect.minY + 49), role: .mono, sizePt: 10.5, color: SIMD4<Float>(1.0, 0.56, 0.30, 1.0), clipPt: rect, layer: .glassChrome)
                }
                let hintY = rect.maxY - 22
                ctx.drawText(store.localized("左键旋转 · 双指平移 · 捏合缩放 · 单击选陆块", "Drag Orbit · Scroll Pan · Click Lock", "ドラッグ回転・クリック選択"), xPt: Float(rect.minX + 10), yPt: Float(hintY), role: .regular, sizePt: 9.5, color: SIMD4<Float>(0.68, 0.78, 0.90, 0.85), maxWidthPt: cardW - 20, clipPt: rect, layer: .glassChrome)
            }
        } else if store.module == .settlement && store.settlementCanvasMode == .town3d,
                  let tr = store.town3DRenderer,
                  let meta = tr.meta {
            if store.town3DOptions.showLabels {
                var placed: [CGRect] = []
                for lbl in meta.labels.prefix(14) {
                    let wp = tr.metersToScene(SIMD3<Float>(Float(lbl.x), 14.0, Float(lbl.z)))
                    guard let pt = orbitCamera.project(wp, viewportPt: input.viewportPt),
                          safeCanvas.contains(pt) else { continue }
                    let tw = min(130, ctx.measureWidth(lbl.name, role: .semibold, sizePt: 10.5)) + 14
                    let pill = CGRect(x: pt.x - tw * 0.5, y: pt.y - 10, width: tw, height: 20)
                    if placed.contains(where: { $0.insetBy(dx: -4, dy: -3).intersects(pill) }) { continue }
                    placed.append(pill)

                    let isLine = (store.town3DOptions.style == .line)
                    let bg = isLine ? SIMD4<Float>(0.97, 0.96, 0.94, 0.92) : SIMD4<Float>(0.10, 0.11, 0.13, 0.78)
                    let fg = isLine ? SIMD4<Float>(0.12, 0.12, 0.12, 1.0) : SIMD4<Float>(0.96, 0.97, 0.99, 1.0)
                    ctx.addRect(pill, radiusPt: 10, fill: bg, border: pal.glassBorder, borderWidthPt: 0.7, clipPt: safeCanvas, layer: .overlay)
                    ctx.drawText(lbl.name, xPt: Float(pill.minX + 7), yPt: Float(pill.minY + 4), role: .semibold, sizePt: 10.5, color: fg, maxWidthPt: tw - 12, clipPt: pill, layer: .overlay)
                }
            }

            // Compact top-right 3D telemetry badge (aligned with mode pill, zero collision with bottom timeline!)
            let cardW: CGFloat = 216
            let cardH: CGFloat = 46
            let rect = CGRect(x: input.viewportPt.width - rightW - cardW - 14, y: 66, width: cardW, height: cardH)
            let bright3D = !ctx.palette.isLight && (store.town3DOptions.style == .line || store.town3DOptions.style == .painted)
            let hudTint = bright3D ? SIMD4<Float>(0.09, 0.10, 0.12, 0.78) : pal.glassTint
            ctx.addSoftShadow(rect, radiusPt: 12, sigmaPt: 10, offsetYPt: 4, color: SIMD4(0, 0, 0, 0.25), layer: .glassChrome)
            ctx.addLiquidGlass(rect, radiusPt: 12, tint: hudTint, border: pal.glassBorder, borderWidthPt: 0.7, layer: .glassChrome)
            let totalMinT3 = Int(round(store.town3DOptions.timeOfDay * 60.0)) % (24 * 60)
            let stats = String(format: "%dk tris · %d trees · %02d:%02d", max(1, meta.tris / 1000), meta.treeCount, totalMinT3 / 60, totalMinT3 % 60)
            ctx.drawText(stats, xPt: Float(rect.minX + 10), yPt: Float(rect.minY + 8), role: .mono, sizePt: 10.5, color: pal.textPrimary, clipPt: rect, layer: .glassChrome)
            ctx.drawText(store.localized("拖拽旋转 · 双指平移 · 双击飞近", "Drag Orbit · Scroll Pan · Dbl-Click Fly", "ドラッグ回転・ダブルクリック飛行"), xPt: Float(rect.minX + 10), yPt: Float(rect.minY + 26), role: .regular, sizePt: 9.5, color: pal.textSecondary, maxWidthPt: cardW - 20, clipPt: rect, layer: .glassChrome)
        }
    }

    // MARK: - Status Toast

    internal func drawStatusToastIfNeeded(ctx: RenderContext, input: ZeroKitFrameInput) {
        let message = store.errorText ?? (store.isBusy ? store.statusText : "")
        guard !message.isEmpty else { return }
        let pal = ctx.palette
        let isError = (store.errorText != nil)
        let textW = min(380, ctx.measureWidth(message, role: .medium, sizePt: 12.5))
        let pillW = textW + 40
        let pillH: CGFloat = 34
        let sidebarW = CGFloat(max(0, sidebarWidthSpring.value))
        let centerX = sidebarW + (input.viewportPt.width - sidebarW) * 0.5
        let bottomOffset: CGFloat = lastBottomBarRect.isEmpty ? 22 : (input.viewportPt.height - lastBottomBarRect.minY + 12)
        let rect = CGRect(x: centerX - pillW * 0.5, y: input.viewportPt.height - pillH - bottomOffset, width: pillW, height: pillH)

        ctx.addSoftShadow(rect, radiusPt: 17, sigmaPt: 12, offsetYPt: 4, color: SIMD4(0, 0, 0, 0.28), layer: .overlay)
        ctx.addLiquidGlass(rect, radiusPt: 17, tint: isError ? SIMD4(pal.danger.x, pal.danger.y, pal.danger.z, 0.28) : pal.glassTint, border: isError ? pal.danger : pal.glassBorder, borderWidthPt: 0.75, layer: .overlay)
        ctx.drawSymbol(isError ? "exclamationmark.triangle.fill" : "sparkles", centerXPt: Float(rect.minX + 16), centerYPt: Float(rect.midY), pointSize: 12, role: .semibold, color: isError ? pal.danger : pal.accent, layer: .overlay)
        ctx.drawText(message, xPt: Float(rect.minX + 28), yPt: Float(rect.midY - 7), role: .medium, sizePt: 12.5, color: pal.textPrimary, maxWidthPt: textW, layer: .overlay)
    }
}

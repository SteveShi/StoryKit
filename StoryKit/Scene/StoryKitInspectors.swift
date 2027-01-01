import CoreGraphics
import Foundation
import ZeroKitCore
import ZeroKitMac
import ZeroKitUI
import simd

// MARK: - Inspector Sidebar (World 5 Tabs / Settlement 5 Tabs / Grow 2 Tabs) & Right Drawers

extension StoryKitSceneController {

    internal func drawFloatingSidebar(ctx: RenderContext, input: ZeroKitFrameInput) {
        let visW = CGFloat(max(0, sidebarWidthSpring.value))
        guard visW > 8 else { lastSidebarRect = .zero; return }

        let pal = ctx.palette
        let expandedW: CGFloat = 320
        let margin: CGFloat = 14
        let topY: CGFloat = 40
        let panelRect = CGRect(
            x: margin - (expandedW - visW),
            y: topY,
            width: expandedW,
            height: max(220, input.viewportPt.height - topY - margin)
        )
        lastSidebarRect = panelRect
        let opacity = Float(min(1.0, visW / (expandedW * 0.45)))

        ctx.addSoftShadow(panelRect, radiusPt: 18, sigmaPt: 18, offsetYPt: 8, color: SIMD4(0, 0, 0, ctx.palette.isLight ? 0.14 : 0.36), opacity: opacity, layer: .glassChrome)
        ctx.addAppleWindowMaterial(panelRect, radiusPt: 18, variant: .sidebarGlass, border: pal.glassBorder, borderWidthPt: 0.75, opacity: opacity, layer: .glassChrome)

        let padX: CGFloat = 12
        let innerW = panelRect.width - padX * 2
        let x = panelRect.minX + padX

        // Fixed Top Header inside Sidebar: Module Switcher + Active Module Tabs
        var headerY = panelRect.minY + 12
        let modBehavior = ChoiceGroupBehavior(
            groupID: "grp.module",
            items: [
                .init(id: "world", label: store.localized("世界", "World", "世界")),
                .init(id: "settlement", label: store.localized("聚落", "Town", "集落")),
                .init(id: "grow", label: store.localized("生长", "Grow", "成長")),
            ],
            selectedID: store.module.rawValue
        )
        let modSpring = controls.spring(id: "sp.module", target: Float(modBehavior.selectedIndex), reduceMotion: ctx.reduceMotion)
        ChoiceGroupAtom.draw(into: ctx, behavior: modBehavior, rectPt: CGRect(x: x, y: headerY, width: innerW, height: 30), style: .segmented, springIndex: modSpring, hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: panelRect, layer: .glassChrome, zOrder: 330)
        headerY += 36

        // Module-specific Tab Strip (matches Cartographer's 5 tabs for World & Settlement, 2 tabs for Grow)
        switch store.module {
        case .world:
            let tabBehavior = ChoiceGroupBehavior(
                groupID: "grp.wtab",
                items: [
                    .init(id: "terrain", label: store.localized("地形", "Terr", "地形")),
                    .init(id: "nature", label: store.localized("自然", "Nat", "自然")),
                    .init(id: "human", label: store.localized("人文", "Hum", "人文")),
                    .init(id: "appearance", label: store.localized("外观", "Look", "外観")),
                    .init(id: "stats", label: store.localized("统计", "Stat", "統計")),
                ],
                selectedID: store.worldTab.rawValue
            )
            let sp = controls.spring(id: "sp.wtab", target: Float(tabBehavior.selectedIndex), reduceMotion: ctx.reduceMotion)
            ChoiceGroupAtom.draw(into: ctx, behavior: tabBehavior, rectPt: CGRect(x: x, y: headerY, width: innerW, height: 28), style: .segmented, springIndex: sp, hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: panelRect, layer: .glassChrome, zOrder: 330)
            headerY += 34

        case .settlement:
            let tabBehavior = ChoiceGroupBehavior(
                groupID: "grp.stab",
                items: [
                    .init(id: "generate", label: store.localized("生成", "Gen", "生成")),
                    .init(id: "features", label: store.localized("要素", "Feat", "要素")),
                    .init(id: "style", label: store.localized("风格", "Look", "様式")),
                    .init(id: "regions", label: store.localized("区域", "Area", "区域")),
                    .init(id: "stats", label: store.localized("统计", "Stat", "統計")),
                ],
                selectedID: store.settlementTab.rawValue
            )
            let sp = controls.spring(id: "sp.stab", target: Float(tabBehavior.selectedIndex), reduceMotion: ctx.reduceMotion)
            ChoiceGroupAtom.draw(into: ctx, behavior: tabBehavior, rectPt: CGRect(x: x, y: headerY, width: innerW, height: 28), style: .segmented, springIndex: sp, hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: panelRect, layer: .glassChrome, zOrder: 330)
            headerY += 34

        case .grow:
            let tabBehavior = ChoiceGroupBehavior(
                groupID: "grp.gtab",
                items: [
                    .init(id: "inspector", label: store.localized("属性", "Inspect", "属性")),
                    .init(id: "map", label: store.localized("地图", "Map", "地図")),
                ],
                selectedID: store.growTab.rawValue
            )
            let sp = controls.spring(id: "sp.gtab", target: Float(tabBehavior.selectedIndex), reduceMotion: ctx.reduceMotion)
            ChoiceGroupAtom.draw(into: ctx, behavior: tabBehavior, rectPt: CGRect(x: x, y: headerY, width: innerW, height: 28), style: .segmented, springIndex: sp, hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: panelRect, layer: .glassChrome, zOrder: 330)
            headerY += 34
        }

        // Thin separator
        ctx.addRect(CGRect(x: x, y: headerY, width: innerW, height: 1), radiusPt: 0, fill: pal.border, clipPt: panelRect, layer: .glassChrome)
        headerY += 8

        // Scrollable Body Area
        let scrollClip = CGRect(x: panelRect.minX, y: headerY, width: panelRect.width, height: max(80, panelRect.maxY - headerY - 10))
        sidebarScrollY = max(0, min(sidebarMaxScrollY, sidebarScrollY))
        var y = headerY - sidebarScrollY

        switch store.module {
        case .world:
            y = drawWorldTabContent(ctx: ctx, input: input, x: x, startY: y, width: innerW, clipPt: scrollClip)
        case .settlement:
            y = drawSettlementTabContent(ctx: ctx, input: input, x: x, startY: y, width: innerW, clipPt: scrollClip)
        case .grow:
            y = drawGrowTabContent(ctx: ctx, input: input, x: x, startY: y, width: innerW, clipPt: scrollClip)
        }

        let contentHeight = (y + sidebarScrollY) - headerY + 20
        sidebarMaxScrollY = max(0, contentHeight - scrollClip.height)
    }

    // MARK: - 1. World 5 Tabs

    private func drawWorldTabContent(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        var y = startY
        if store.worldCanvasMode == .aerial {
            y = drawAerialControlCard(ctx: ctx, input: input, x: x, y: y, width: width, clipPt: clipPt)
            y += 6
            let pal = ctx.palette
            ctx.addRect(CGRect(x: x, y: y, width: width, height: 1), radiusPt: 0, fill: pal.border, clipPt: clipPt, layer: .glassChrome)
            y += 8
        } else if store.worldCanvasMode == .holo {
            y = drawHoloControlCard(ctx: ctx, input: input, x: x, y: y, width: width, clipPt: clipPt)
            y += 6
            let pal = ctx.palette
            ctx.addRect(CGRect(x: x, y: y, width: width, height: 1), radiusPt: 0, fill: pal.border, clipPt: clipPt, layer: .glassChrome)
            y += 8
        }
        // When in Edit Mode, pin the accent-framed Editor Card at the VERY TOP of the sidebar so the mode switch is unmistakable.
        if store.worldCanvasMode == .edit && (store.worldTab == .terrain || store.worldTab == .nature || store.worldTab == .human) {
            y = drawSharedWorldEditorSection(ctx: ctx, input: input, x: x, y: y, width: width, clipPt: clipPt)
            y += 6
            let pal = ctx.palette
            ctx.addRect(CGRect(x: x, y: y, width: width, height: 1), radiusPt: 0, fill: pal.border, clipPt: clipPt, layer: .glassChrome)
            y += 8
            y = drawSectionHeader(ctx, title: store.localized("当前页签参数", "Tab Generation Parameters", "タブ生成パラメータ"), x: x, y: y, clipPt: clipPt)
        }
        switch store.worldTab {
        case .terrain: return drawWorldTerrainTab(ctx: ctx, input: input, x: x, startY: y, width: width, clipPt: clipPt)
        case .nature: return drawWorldNatureTab(ctx: ctx, input: input, x: x, startY: y, width: width, clipPt: clipPt)
        case .human: return drawWorldHumanTab(ctx: ctx, input: input, x: x, startY: y, width: width, clipPt: clipPt)
        case .appearance: return drawWorldAppearanceTab(ctx: ctx, input: input, x: x, startY: y, width: width, clipPt: clipPt)
        case .stats: return drawWorldStatsTab(ctx: ctx, input: input, x: x, startY: y, width: width, clipPt: clipPt)
        }
    }

    /// Prominent accent-framed Editor Card pinned at the top of the sidebar in Edit Mode.
    private func drawSharedWorldEditorSection(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, y startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        let cardPad: CGFloat = 9
        let cx = x + cardPad
        let cw = width - cardPad * 2
        let hasInspector = (store.selectedEditLabelIndex != nil && store.worldSummary?.editableLabels?.contains(where: { $0.index == store.selectedEditLabelIndex }) == true)
        let cardH: CGFloat = hasInspector ? 476 : 356
        let cardRect = CGRect(x: x, y: startY, width: width, height: cardH)

        let tintFill = SIMD4<Float>(pal.accent.x, pal.accent.y, pal.accent.z, ctx.palette.isLight ? 0.08 : 0.13)
        let accentBorder = SIMD4<Float>(pal.accent.x, pal.accent.y, pal.accent.z, 0.65)
        ctx.addRect(cardRect, radiusPt: 13, fill: tintFill, border: accentBorder, borderWidthPt: 1.2, clipPt: clipPt, layer: .glassChrome)

        var y = startY + 10
        // Card Header: Accent badge + "编辑工作台" + quick Exit button
        ctx.addRect(CGRect(x: cx, y: y + 3, width: 7, height: 7), radiusPt: 3.5, fill: pal.accent, clipPt: clipPt, layer: .glassChrome)
        ctx.drawText(store.localized("实时编辑工作台", "Live Editor Studio", "リアルタイム編集"), xPt: Float(cx + 12), yPt: Float(y), role: .semibold, sizePt: 12.5, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
        ButtonAtom.draw(into: ctx, id: "grp.wmode_paper", title: store.localized("返回纸图", "Done", "紙図へ"), variant: .secondary, rectPt: CGRect(x: x + width - cardPad - 68, y: y - 4, width: 68, height: 22), isHovered: input.hoveredID == "grp.wmode_paper", isPressed: input.pressedID == "grp.wmode_paper", clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        y += 26

        // Quick 3-Row Unified Tool Palette (Select/Terrain, Climate, Continent/Place)
        let gap: CGFloat = 4
        let qW = (cw - gap * 3) / 4.0
        let toolRows: [[(String, WorldBrushTool, String)]] = [
            [
                ("grp.brush_pan", .pan, store.localized("选取", "Pick", "選択")),
                ("grp.brush_raise", .raise, store.localized("抬升", "Raise", "隆起")),
                ("grp.brush_lower", .lower, store.localized("下沉", "Lower", "沈降")),
                ("grp.brush_flatten", .flatten, store.localized("抹平", "Flat", "平坦")),
            ],
            [
                ("grp.cbrush_warm", .warm, store.localized("升温", "Warm", "昇温")),
                ("grp.cbrush_cool", .cool, store.localized("降温", "Cool", "降温")),
                ("grp.cbrush_wet", .wet, store.localized("增雨", "Wet", "増雨")),
                ("grp.cbrush_dry", .dry, store.localized("减雨", "Dry", "減雨")),
            ],
            [
                ("grp.cont_new", .continentNew, store.localized("大洲", "Cont", "大州")),
                ("grp.cont_add", .continentAdd, store.localized("划入", "Add", "追加")),
                ("grp.cont_rem", .continentRemove, store.localized("移出", "Rem", "除外")),
                ("grp.townTool_add", .placeAdd, store.localized("加城", "+Town", "+都市")),
            ],
        ]
        for row in toolRows {
            for (i, item) in row.enumerated() {
                let r = CGRect(x: cx + CGFloat(i) * (qW + gap), y: y, width: qW, height: 24)
                let isSel = (store.worldBrushTool == item.1) || (item.1 == .pan && store.worldBrushTool == .placePick)
                ButtonAtom.draw(into: ctx, id: item.0, title: item.2, variant: isSel ? .primary : .secondary, rectPt: r, isHovered: input.hoveredID == item.0, isPressed: input.pressedID == item.0, clipPt: clipPt, layer: .glassChrome, zOrder: 322)
            }
            y += 28
        }
        y += 2

        y = drawSectionHeader(ctx, title: store.localized("专题底图", "Thematic Base Layer", "主題ベース図"), x: cx, y: y, clipPt: clipPt)
        let views: [NamedOption] = [
            .init(id: "auto", name: store.localized("随画笔", "Auto", "自動")),
            .init(id: "relief", name: store.localized("地貌", "Relief", "地貌")),
            .init(id: "elevation", name: store.localized("海拔", "Elev", "標高")),
            .init(id: "temperature", name: store.localized("气温", "Temp", "気温")),
            .init(id: "rain", name: store.localized("降水", "Rain", "降水")),
            .init(id: "regions", name: store.localized("大洲", "Cont", "大州")),
            .init(id: "sketch", name: store.localized("草图", "Sketch", "草図")),
        ]
        y = drawOptionPills(ctx: ctx, input: input, prefix: "eview.", options: views, selectedID: store.editorBaseView.rawValue, cols: 4, x: cx, y: y, width: cw, clipPt: clipPt)

        y = drawSliderRow(ctx: ctx, input: input, behavior: brushSizeSlider, label: store.localized("画笔大小", "Brush Size", "ブラシサイズ"), valueText: "\(Int(brushSizeSlider.value))", x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: brushStrengthSlider, label: store.localized("画笔强度", "Brush Strength", "ブラシ強度"), valueText: String(format: "%.0f%%", (brushStrengthSlider.value / 0.8) * 100), x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "tg.editNames", label: store.localized("显示可拖拽地名", "Show Draggable Labels", "地名を表示"), isOn: store.showEditNames, x: cx, y: y, width: cw, clipPt: clipPt)

        let third = (cw - 8) / 3.0
        ButtonAtom.draw(into: ctx, id: "tb.undo", title: store.localized("撤销", "Undo", "戻す"), variant: .secondary, rectPt: CGRect(x: cx, y: y, width: third, height: 24), isHovered: input.hoveredID == "tb.undo", isPressed: input.pressedID == "tb.undo", isDisabled: store.worldEditUndoStack.isEmpty, clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        ButtonAtom.draw(into: ctx, id: "tb.redo", title: store.localized("重做", "Redo", "やり直し"), variant: .secondary, rectPt: CGRect(x: cx + third + 4, y: y, width: third, height: 24), isHovered: input.hoveredID == "tb.redo", isPressed: input.pressedID == "tb.redo", isDisabled: store.worldEditRedoStack.isEmpty, clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        ButtonAtom.draw(into: ctx, id: "btn.clearAllEdits", title: store.localized("清除全部", "Clear", "全消去"), variant: .ghost, rectPt: CGRect(x: cx + (third + 4) * 2, y: y, width: third, height: 24), isHovered: input.hoveredID == "btn.clearAllEdits", isPressed: input.pressedID == "btn.clearAllEdits", clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        y += 30

        if let selIdx = store.selectedEditLabelIndex,
           let lbl = store.worldSummary?.editableLabels?.first(where: { $0.index == selIdx }) {
            y = drawSectionHeader(ctx, title: store.localized("地点检查器 · \(lbl.zh)", "Label Inspector · \(lbl.name)", "地点編集 · \(lbl.zh)"), x: cx, y: y, clipPt: clipPt)
            y = drawRenameRow(ctx: ctx, input: input, deleteID: "btn.delEditLabel", x: cx, y: y, width: cw, clipPt: clipPt)
            let kinds: [NamedOption] = [
                .init(id: "capital", name: store.localized("首都", "Capital", "首都")),
                .init(id: "city", name: store.localized("城镇", "City", "都市")),
                .init(id: "continent", name: store.localized("大陆", "Cont", "大陸")),
                .init(id: "range", name: store.localized("山脉", "Range", "山脈")),
                .init(id: "sea", name: store.localized("海", "Sea", "海")),
                .init(id: "forest", name: store.localized("森林", "Forest", "森林")),
            ]
            y = drawOptionPills(ctx: ctx, input: input, prefix: "elkind.", options: kinds, selectedID: lbl.kind, cols: 3, x: cx, y: y, width: cw, clipPt: clipPt)
        }
        return max(y, cardRect.maxY + 4)
    }

    private func drawWorldTerrainTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        var y = startY
        y = drawSectionHeader(ctx, title: store.localized("世界来源", "World Source", "世界のソース"), x: x, y: y, clipPt: clipPt)
        let srcBehavior = ChoiceGroupBehavior(
            groupID: "grp.source",
            items: [
                .init(id: "random", label: store.localized("随机世界", "Random", "ランダム")),
                .init(id: "earth", label: store.localized("地球海陆", "Earth", "地球地形")),
                .init(id: "earthReal", label: store.localized("真实地球", "Real Earth", "実地球")),
            ],
            selectedID: store.worldSource.rawValue
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: srcBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 28), style: .segmented, springIndex: controls.spring(id: "sp.source", target: Float(srcBehavior.selectedIndex), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 36

        if store.worldSource == .random {
            y = drawSectionHeader(ctx, title: store.localized("地形风格预设", "Terrain Presets", "プリセット"), x: x, y: y, clipPt: clipPt)
            let pCols = 3; let gap: CGFloat = 5
            let pW = (width - gap * 2) / 3.0; let pH: CGFloat = 26
            for (idx, preset) in WorldPreset.all.enumerated() {
                let r = CGRect(x: x + CGFloat(idx % pCols) * (pW + gap), y: y + CGFloat(idx / pCols) * (pH + gap), width: pW, height: pH)
                ButtonAtom.draw(into: ctx, id: "preset.\(preset.id)", title: store.localized(preset.zh, preset.en, preset.ja), variant: (store.activePresetID == preset.id) ? .primary : .secondary, rectPt: r, isHovered: input.hoveredID == "preset.\(preset.id)", isPressed: input.pressedID == "preset.\(preset.id)", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            }
            y += 2 * (pH + gap) + 8
        }

        // Resolution & Globe & Terrain Variant
        y = drawSectionHeader(ctx, title: store.localized("分辨率与方案", "Resolution & Variant", "解像度・案"), x: x, y: y, clipPt: clipPt)
        let resBehavior = ChoiceGroupBehavior(
            groupID: "grp.res",
            items: [.init(id: "512", label: "512"), .init(id: "768", label: "768"), .init(id: "1024", label: "1024"), .init(id: "1536", label: "1536")],
            selectedID: String(store.worldParams.width)
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: resBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 26), style: .segmented, springIndex: controls.spring(id: "sp.res", target: Float(max(0, resBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 34

        if store.worldSource == .random {
            y = drawToggleRow(ctx: ctx, input: input, id: "tg.globe", label: store.localized("全球等距投影", "Globe Projection", "全球図"), isOn: store.worldParams.globe, x: x, y: y, width: width, clipPt: clipPt)
            y = drawStepperRow(ctx: ctx, input: input, label: store.localized("地形方案", "Terrain Variant", "地形案"), valueText: "v\(store.worldParams.terrainVariant)", decID: "btn.tvarMinus", incID: "btn.tvarPlus", x: x, y: y, width: width, clipPt: clipPt)

            y = drawSectionHeader(ctx, title: store.localized("地质参数 (7)", "Tectonics & Latitude", "地形パラメータ"), x: x, y: y, clipPt: clipPt)
            y = drawSliderRow(ctx: ctx, input: input, behavior: landRatioSlider, label: store.localized("陆地比例", "Land Ratio", "陸地率"), valueText: String(format: "%.0f%%", landRatioSlider.value * 100), x: x, y: y, width: width, clipPt: clipPt)
            y = drawSliderRow(ctx: ctx, input: input, behavior: platesSlider, label: store.localized("板块数量", "Plates", "プレート"), valueText: "\(Int(platesSlider.value))", x: x, y: y, width: width, clipPt: clipPt)
            y = drawSliderRow(ctx: ctx, input: input, behavior: mountainsSlider, label: store.localized("造山强度", "Mountains", "造山"), valueText: String(format: "%.2f×", mountainsSlider.value), x: x, y: y, width: width, clipPt: clipPt)
            y = drawSliderRow(ctx: ctx, input: input, behavior: coastRoughSlider, label: store.localized("海岸破碎", "Coast Roughness", "海岸複雑度"), valueText: String(format: "%.0f%%", coastRoughSlider.value * 100), x: x, y: y, width: width, clipPt: clipPt)
            y = drawSliderRow(ctx: ctx, input: input, behavior: erosionSlider, label: store.localized("侵蚀强度", "Erosion", "侵食"), valueText: String(format: "%.2f×", erosionSlider.value), x: x, y: y, width: width, clipPt: clipPt)
            y = drawSliderRow(ctx: ctx, input: input, behavior: latNorthSlider, label: store.localized("北缘纬度", "North Lat", "北端緯度"), valueText: "\(Int(latNorthSlider.value))°", x: x, y: y, width: width, clipPt: clipPt)
            y = drawSliderRow(ctx: ctx, input: input, behavior: latSouthSlider, label: store.localized("南缘纬度", "South Lat", "南端緯度"), valueText: "\(Int(latSouthSlider.value))°", x: x, y: y, width: width, clipPt: clipPt)

            let frozen = store.worldSummary?.hasFrozenTerrain ?? false
            ButtonAtom.draw(into: ctx, id: "btn.freeze", title: frozen ? store.localized("已定稿地形（点击解除）", "Terrain Frozen (Unfreeze)", "地形固定中（解除）") : store.localized("定稿当前地形", "Freeze Terrain", "地形を固定"), symbol: frozen ? "lock.fill" : "lock.open", variant: frozen ? .primary : .secondary, rectPt: CGRect(x: x, y: y, width: width, height: 28), isHovered: input.hoveredID == "btn.freeze", isPressed: input.pressedID == "btn.freeze", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            y += 36
        }

        // Terrain Sculpting Brush
        y = drawSectionHeader(ctx, title: store.localized("地形笔刷（实时 Metal 雕刻）", "Terrain Brush (Metal)", "地形ブラシ"), x: x, y: y, clipPt: clipPt)
        let curT = (store.worldBrushTool == .raise || store.worldBrushTool == .lower || store.worldBrushTool == .flatten) ? store.worldBrushTool.rawValue : "pan"
        let brushBehavior = ChoiceGroupBehavior(
            groupID: "grp.brush",
            items: [
                .init(id: "pan", label: store.localized("平移", "Pan", "移動")),
                .init(id: "raise", label: store.localized("抬升", "Raise", "隆起")),
                .init(id: "lower", label: store.localized("下沉", "Lower", "沈降")),
                .init(id: "flatten", label: store.localized("抹平", "Smooth", "平坦")),
            ],
            selectedID: curT
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: brushBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 28), style: .segmented, springIndex: controls.spring(id: "sp.brush", target: Float(brushBehavior.selectedIndex), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 34

        if curT != "pan" {
            y = drawSliderRow(ctx: ctx, input: input, behavior: brushSizeSlider, label: store.localized("画笔半径", "Radius", "半径"), valueText: "\(Int(brushSizeSlider.value))", x: x, y: y, width: width, clipPt: clipPt)
            y = drawSliderRow(ctx: ctx, input: input, behavior: brushStrengthSlider, label: store.localized("画笔强度", "Strength", "強度"), valueText: String(format: "%.2f", brushStrengthSlider.value), x: x, y: y, width: width, clipPt: clipPt)
        }
        if store.hasTerrainEdits {
            ButtonAtom.draw(into: ctx, id: "btn.resetBrush", title: store.localized("清除地形雕刻", "Clear Terrain Edits", "地形編集をクリア"), symbol: "arrow.uturn.backward", variant: .secondary, rectPt: CGRect(x: x, y: y, width: width, height: 26), isHovered: input.hoveredID == "btn.resetBrush", isPressed: input.pressedID == "btn.resetBrush", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            y += 34
        }

        // Sketch Planning
        y = drawSectionHeader(ctx, title: store.localized("草图规划", "Sketch Planning", "スケッチ計画"), x: x, y: y, clipPt: clipPt)
        let halfW = (width - 6) * 0.5
        ButtonAtom.draw(into: ctx, id: "btn.sketchBlank", title: store.localized("空白画布", "Blank Canvas", "白紙"), variant: .secondary, rectPt: CGRect(x: x, y: y, width: halfW, height: 26), isHovered: input.hoveredID == "btn.sketchBlank", isPressed: input.pressedID == "btn.sketchBlank", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        ButtonAtom.draw(into: ctx, id: "btn.sketchCurrent", title: store.localized("从当前提取", "From World", "現在から作成"), variant: .secondary, rectPt: CGRect(x: x + halfW + 6, y: y, width: halfW, height: 26), isHovered: input.hoveredID == "btn.sketchCurrent", isPressed: input.pressedID == "btn.sketchCurrent", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 32

        if store.worldSummary?.hasSketch == true || store.worldBrushTool == .sketchLand || store.worldBrushTool == .sketchSea || store.worldBrushTool == .sketchRidge {
            let skSel = store.worldBrushTool == .sketchSea ? "sea" : (store.worldBrushTool == .sketchRidge ? "ridge" : "land")
            let skBehavior = ChoiceGroupBehavior(
                groupID: "grp.sketch",
                items: [
                    .init(id: "land", label: store.localized("画陆地", "Land", "陸地")),
                    .init(id: "sea", label: store.localized("画海洋", "Sea", "海洋")),
                    .init(id: "ridge", label: store.localized("画山脉", "Ridge", "山脈")),
                ],
                selectedID: skSel
            )
            ChoiceGroupAtom.draw(into: ctx, behavior: skBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 26), style: .segmented, springIndex: controls.spring(id: "sp.sk", target: Float(skBehavior.selectedIndex), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            y += 32
            if store.worldBrushTool == .sketchRidge {
                y = drawSliderRow(ctx: ctx, input: input, behavior: sketchHeightSlider, label: store.localized("山脉高度", "Ridge Height", "山脈高さ"), valueText: String(format: "%.1f×", sketchHeightSlider.value), x: x, y: y, width: width, clipPt: clipPt)
                y = drawSliderRow(ctx: ctx, input: input, behavior: sketchWidthSlider, label: store.localized("山脉宽度", "Ridge Width", "山脈幅"), valueText: "\(Int(sketchWidthSlider.value)) km", x: x, y: y, width: width, clipPt: clipPt)
            }
            ButtonAtom.draw(into: ctx, id: "btn.sketchClear", title: store.localized("移除草图", "Remove Sketch", "スケッチ削除"), variant: .ghost, rectPt: CGRect(x: x, y: y, width: width, height: 26), isHovered: input.hoveredID == "btn.sketchClear", isPressed: input.pressedID == "btn.sketchClear", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            y += 32
        }
        return y
    }

    private func drawWorldNatureTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        var y = startY

        // 1. Rainfall & Temperature Sliders
        y = drawSectionHeader(ctx, title: store.localized("全球气候", "Global Climate", "気候"), x: x, y: y, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: rainfallSlider, label: store.localized("降水倍率", "Rainfall", "降水量"), valueText: String(format: "%.2f", rainfallSlider.value), x: x, y: y, width: width, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: tempSlider, label: store.localized("气温偏移", "Temperature", "気温差"), valueText: String(format: "%+.0f°", tempSlider.value), x: x, y: y, width: width, clipPt: clipPt)

        // 2. Climate Brushes (升温 / 降温 / 增雨 / 减雨)
        y = drawSectionHeader(ctx, title: store.localized("气候笔刷", "Climate Brushes", "気候ブラシ"), x: x, y: y, clipPt: clipPt)
        let cbGap: CGFloat = 5
        let cbW = (width - cbGap * 3) / 4.0
        let cBrushes: [(String, WorldBrushTool, String, String)] = [
            ("grp.cbrush_warm", .warm, store.localized("升温", "Warm", "昇温"), "sun.max"),
            ("grp.cbrush_cool", .cool, store.localized("降温", "Cool", "降温"), "snowflake"),
            ("grp.cbrush_wet", .wet, store.localized("增雨", "Wet", "増雨"), "cloud.rain"),
            ("grp.cbrush_dry", .dry, store.localized("减雨", "Dry", "減雨"), "drop.degreesign.slash"),
        ]
        for (i, item) in cBrushes.enumerated() {
            let r = CGRect(x: x + CGFloat(i) * (cbW + cbGap), y: y, width: cbW, height: 30)
            ButtonAtom.draw(into: ctx, id: item.0, title: item.2, variant: (store.worldBrushTool == item.1) ? .primary : .secondary, rectPt: r, isHovered: input.hoveredID == item.0, isPressed: input.pressedID == item.0, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        }
        y += 36
        if store.worldBrushTool == .warm || store.worldBrushTool == .cool || store.worldBrushTool == .wet || store.worldBrushTool == .dry {
            y = drawSliderRow(ctx: ctx, input: input, behavior: brushSizeSlider, label: store.localized("笔刷半径", "Radius", "半径"), valueText: "\(Int(brushSizeSlider.value))", x: x, y: y, width: width, clipPt: clipPt)
        }
        if store.worldSummary?.hasClimateEdits == true {
            ButtonAtom.draw(into: ctx, id: "btn.clearClimate", title: store.localized("清除气候笔刷编辑", "Clear Climate Edits", "気候編集をクリア"), variant: .ghost, rectPt: CGRect(x: x, y: y, width: width, height: 24), isHovered: input.hoveredID == "btn.clearClimate", isPressed: input.pressedID == "btn.clearClimate", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            y += 30
        }

        // 3. Continents (选取 / 大洲 / 划入 / 移出 + 地峡 + 自动划分 + 改名/删除)
        y = drawSectionHeader(ctx, title: store.localized("大洲", "Continents", "大州"), x: x, y: y, clipPt: clipPt)
        let contTools: [(String, WorldBrushTool, String)] = [
            ("grp.cont_pick", .continentPick, store.localized("选取", "Pick", "選択")),
            ("grp.cont_new", .continentNew, store.localized("大洲", "New", "新規")),
            ("grp.cont_add", .continentAdd, store.localized("划入", "Add", "追加")),
            ("grp.cont_rem", .continentRemove, store.localized("移出", "Remove", "除外")),
        ]
        for (i, item) in contTools.enumerated() {
            let r = CGRect(x: x + CGFloat(i) * (cbW + cbGap), y: y, width: cbW, height: 28)
            ButtonAtom.draw(into: ctx, id: item.0, title: item.2, variant: (store.worldBrushTool == item.1) ? .primary : .secondary, rectPt: r, isHovered: input.hoveredID == item.0, isPressed: input.pressedID == item.0, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        }
        y += 34
        y = drawSliderRow(ctx: ctx, input: input, behavior: continentNeckSlider, label: store.localized("地峡宽度", "Isthmus Width", "地峡幅"), valueText: "\(Int(continentNeckSlider.value))", x: x, y: y, width: width, clipPt: clipPt)
        ButtonAtom.draw(into: ctx, id: "btn.autoCont", title: store.localized("自动划分大洲", "Auto Split Continents", "大州を自動分割"), symbol: "wand.and.stars", variant: .secondary, rectPt: CGRect(x: x, y: y, width: width, height: 28), isHovered: input.hoveredID == "btn.autoCont", isPressed: input.pressedID == "btn.autoCont", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 34

        if !store.worldContinents.isEmpty {
            for c in store.worldContinents.prefix(8) {
                let isSel = (store.selectedContinentId == c.id)
                let label = "\(store.language == "zh" ? c.zh : c.name) (\(c.cells))"
                ButtonAtom.draw(into: ctx, id: "cont.sel.\(c.id)", title: label, variant: isSel ? .primary : .ghost, rectPt: CGRect(x: x, y: y, width: width, height: 24), isHovered: input.hoveredID == "cont.sel.\(c.id)", isPressed: input.pressedID == "cont.sel.\(c.id)", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
                y += 26
            }
            if store.selectedContinentId >= 0 {
                y = drawRenameRow(ctx: ctx, input: input, deleteID: "btn.delCont", x: x, y: y, width: width, clipPt: clipPt)
            }
        }

        // 4. Geographic Areas (命名 + 编辑地理区域)
        y = drawSectionHeader(ctx, title: store.localized("地理区域", "Geographic Areas", "地理区域"), x: x, y: y, clipPt: clipPt)
        y = drawOptionPills(ctx: ctx, input: input, prefix: "naming.", options: store.namingChoices.isEmpty ? (store.catalog?.namingStyles ?? []) : store.namingChoices, selectedID: store.worldParams.naming, cols: 2, x: x, y: y, width: width, clipPt: clipPt)

        let inAreas = (store.worldCanvasMode == .areas)
        ButtonAtom.draw(into: ctx, id: "btn.editAreas", title: inAreas ? store.localized("退出地理区域编辑", "Exit Area Editor", "区域編集を終了") : store.localized("编辑地理区域", "Edit Geographic Areas", "地理区域を編集"), symbol: "hexagon", variant: inAreas ? .primary : .secondary, rectPt: CGRect(x: x, y: y, width: width, height: 30), isHovered: input.hoveredID == "btn.editAreas", isPressed: input.pressedID == "btn.editAreas", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 36

        if inAreas {
            let kinds = ["continent", "ocean", "sea", "lake", "range", "basin", "desert", "forest"]
            let kW = (width - 9) / 4.0
            for (i, k) in kinds.enumerated() {
                let r = CGRect(x: x + CGFloat(i % 4) * (kW + 3), y: y + CGFloat(i / 4) * 25, width: kW, height: 22)
                ButtonAtom.draw(into: ctx, id: "akind.\(k)", title: localizedAreaKind(k), variant: (store.newAreaKind == k) ? .primary : .secondary, rectPt: r, isHovered: input.hoveredID == "akind.\(k)", isPressed: input.pressedID == "akind.\(k)", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            }
            y += 54
            let half = (width - 6) * 0.5
            ButtonAtom.draw(into: ctx, id: "btn.addArea", title: store.localized("新建区域", "Add Area", "新規区域"), symbol: "plus", variant: .secondary, rectPt: CGRect(x: x, y: y, width: half, height: 26), isHovered: input.hoveredID == "btn.addArea", isPressed: input.pressedID == "btn.addArea", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            ButtonAtom.draw(into: ctx, id: "btn.resetAreas", title: store.localized("恢复推断", "Reset Auto", "自動復元"), variant: .ghost, rectPt: CGRect(x: x + half + 6, y: y, width: half, height: 26), isHovered: input.hoveredID == "btn.resetAreas", isPressed: input.pressedID == "btn.resetAreas", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            y += 32

            if store.selectedAreaId != nil {
                y = drawRenameRow(ctx: ctx, input: input, deleteID: "btn.delArea", x: x, y: y, width: width, clipPt: clipPt)
            }
            ctx.drawText(store.localized("提示：在纸图上直接拖拽区域顶点或名称", "Drag vertices or label on map", "頂点・名称をドラッグ可能"), xPt: Float(x), yPt: Float(y), role: .regular, sizePt: 10.5, color: pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
            y += 18
            for area in store.worldAreas.prefix(16) {
                let isSel = (store.selectedAreaId == area.id)
                let title = "[\(localizedAreaKind(area.kind))] \(store.language == "zh" ? area.zh : area.name)"
                ButtonAtom.draw(into: ctx, id: "area.sel.\(area.id)", title: title, variant: isSel ? .primary : .ghost, rectPt: CGRect(x: x, y: y, width: width, height: 24), isHovered: input.hoveredID == "area.sel.\(area.id)", isPressed: input.pressedID == "area.sel.\(area.id)", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
                y += 26
            }
        }
        return y
    }

    private func drawWorldHumanTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        var y = startY

        if store.worldParams.earthReal {
            ctx.drawText(store.localized("真实地球取自观测数据，不生成人文层。", "Real Earth uses observational data without fantasy realms.", "実地球は人文層を生成しません。"), xPt: Float(x), yPt: Float(y + 4), role: .regular, sizePt: 11.5, color: pal.textSecondary, maxWidthPt: width, clipPt: clipPt, layer: .glassChrome)
            return y + 36
        }

        // Setting & Naming
        if let settingsList = store.catalog?.settings, settingsList.count > 1 {
            y = drawSectionHeader(ctx, title: store.localized("世界观设定", "World Setting", "世界観"), x: x, y: y, clipPt: clipPt)
            y = drawOptionPills(ctx: ctx, input: input, prefix: "setting.", options: settingsList, selectedID: store.worldParams.setting, cols: 2, x: x, y: y, width: width, clipPt: clipPt)
        }
        y = drawSectionHeader(ctx, title: store.localized("命名风格", "Naming Style", "命名様式"), x: x, y: y, clipPt: clipPt)
        y = drawOptionPills(ctx: ctx, input: input, prefix: "naming.", options: store.namingChoices.isEmpty ? (store.catalog?.namingStyles ?? []) : store.namingChoices, selectedID: store.worldParams.naming, cols: 2, x: x, y: y, width: width, clipPt: clipPt)

        y = drawToggleRow(ctx: ctx, input: input, id: "tg.settlements", label: store.localized("启用人文层（城镇与国家）", "Human Layer (Realms & Towns)", "人文層を有効"), isOn: store.worldParams.settlements, x: x, y: y, width: width, clipPt: clipPt)
        guard store.worldParams.settlements else { return y + 8 }

        // Human overview stats
        if let h = store.worldSummary?.human {
            let cardR = CGRect(x: x, y: y, width: width, height: 64)
            ctx.addRect(cardR, radiusPt: 10, fill: pal.surfaceSubtle, border: pal.border, borderWidthPt: 0.6, clipPt: clipPt, layer: .glassChrome)
            let cols = [
                (store.localized("城镇", "Towns", "町"), "\(h.towns)"),
                (store.localized("伯爵领", "Counties", "郡"), "\(h.counties)"),
                (store.localized("文化", "Cultures", "文化"), "\(h.cultures)"),
                (store.localized("国家", "Realms", "国家"), "\(h.realms.count)"),
            ]
            let cw = cardR.width / 4.0
            for (i, item) in cols.enumerated() {
                let cx = cardR.minX + CGFloat(i) * cw + 8
                ctx.drawText(item.1, xPt: Float(cx), yPt: Float(cardR.minY + 14), role: .semibold, sizePt: 14, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
                ctx.drawText(item.0, xPt: Float(cx), yPt: Float(cardR.minY + 38), role: .regular, sizePt: 10.5, color: pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
            }
            y += 72
        }

        y = drawStepperRow(ctx: ctx, input: input, label: store.localized("人文方案", "Human Variant", "人文案"), valueText: "v\(store.worldParams.placeVariant)", decID: "btn.pvarMinus", incID: "btn.pvarPlus", x: x, y: y, width: width, clipPt: clipPt)
        ButtonAtom.draw(into: ctx, id: "btn.viewPolitical", title: store.localized("在纸图中查看政区", "View Political Map", "政区図で表示"), symbol: "map", variant: .secondary, rectPt: CGRect(x: x, y: y, width: width, height: 28), isHovered: input.hoveredID == "btn.viewPolitical", isPressed: input.pressedID == "btn.viewPolitical", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 36

        // Town Tools (选取 / 新增城镇)
        y = drawSectionHeader(ctx, title: store.localized("城镇查找与编辑", "Town Search & Tools", "都市検索・編集"), x: x, y: y, clipPt: clipPt)
        let searchRect = CGRect(x: x, y: y, width: width, height: 28)
        let searchLayout = TextInputAtom.draw(
            into: ctx,
            id: "tf.townSearch",
            editor: townSearchEditor,
            placeholder: store.localized("查找城镇名…", "Search towns…", "都市を検索…"),
            rectPt: searchRect,
            multiline: false,
            fontSizePt: 12,
            isFocused: focusedTextFieldID == "tf.townSearch",
            isHovered: input.hoveredID == "tf.townSearch",
            clipPt: clipPt,
            layer: .glassChrome,
            zOrder: 325
        )
        textInputContexts["tf.townSearch"] = ActiveTextInputContext(id: "tf.townSearch", rectPt: searchRect, layout: searchLayout, multiline: false)
        y += 34

        let q = townSearchEditor.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty, let cities = store.worldSummary?.cities {
            let hits = cities.filter { $0.name.lowercased().contains(q) || ($0.zh?.lowercased().contains(q) ?? false) }.prefix(8)
            for c in hits {
                let cid = "city.goto.\(c.index ?? -1)"
                let tag = c.kind == "capital" ? "★ " : ""
                ButtonAtom.draw(into: ctx, id: cid, title: "\(tag)\(c.name) · \(c.realmName ?? "")", variant: .ghost, rectPt: CGRect(x: x, y: y, width: width, height: 24), isHovered: input.hoveredID == cid, isPressed: input.pressedID == cid, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
                y += 26
            }
            y += 4
        }

        let half = (width - 6) * 0.5
        ButtonAtom.draw(into: ctx, id: "grp.townTool_pick", title: store.localized("点选城镇", "Pick Town", "都市選択"), variant: (store.worldBrushTool == .placePick || store.worldBrushTool == .pan) ? .primary : .secondary, rectPt: CGRect(x: x, y: y, width: half, height: 26), isHovered: input.hoveredID == "grp.townTool_pick", isPressed: input.pressedID == "grp.townTool_pick", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        ButtonAtom.draw(into: ctx, id: "grp.townTool_add", title: store.localized("新增城镇", "Add Town", "都市追加"), symbol: "mappin.and.ellipse", variant: (store.worldBrushTool == .placeAdd) ? .primary : .secondary, rectPt: CGRect(x: x + half + 6, y: y, width: half, height: 26), isHovered: input.hoveredID == "grp.townTool_add", isPressed: input.pressedID == "grp.townTool_add", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 34

        // Realms List (click to focus camera)
        if let realms = store.worldSummary?.human?.realms, !realms.isEmpty {
            y = drawSectionHeader(ctx, title: store.localized("国家清单（点击定位）", "Realms (Click to Focus)", "国家一覧"), x: x, y: y, clipPt: clipPt)
            for r in realms.prefix(12) {
                let nm = store.language == "zh" ? r.zh : r.name
                let title = "\(nm) · \(r.roleName) (\(r.counties))"
                ButtonAtom.draw(into: ctx, id: "realm.focus.\(r.i)", title: title, variant: .ghost, rectPt: CGRect(x: x, y: y, width: width, height: 24), isHovered: input.hoveredID == "realm.focus.\(r.i)", isPressed: input.pressedID == "realm.focus.\(r.i)", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
                y += 26
            }
        }
        return y
    }

    private func drawWorldAppearanceTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        var y = startY
        y = drawSectionHeader(ctx, title: store.localized("渲染管线", "Render Pipeline", "レンダリング"), x: x, y: y, clipPt: clipPt)
        let pipeBehavior = ChoiceGroupBehavior(
            groupID: "grp.pipeline",
            items: [
                .init(id: "metalHybrid", label: store.localized("Metal GPU 晕渲", "Metal Relief", "Metal 陰影")),
                .init(id: "pureVector", label: store.localized("纯矢量纸图", "Pure Vector", "ベクター紙図")),
            ],
            selectedID: store.pipelineMode.rawValue
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: pipeBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 28), style: .segmented, springIndex: controls.spring(id: "sp.pipe", target: Float(pipeBehavior.selectedIndex), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 38

        y = drawSectionHeader(ctx, title: store.localized("纸图风格 (9)", "Atlas Styles (9)", "紙地図スタイル (9)"), x: x, y: y, clipPt: clipPt)
        let styles = store.catalog?.atlasStyles ?? []
        let cols = 3; let gap: CGFloat = 5
        let cellW = (width - gap * 2) / 3.0; let cellH: CGFloat = 30
        for (idx, style) in styles.enumerated() {
            let r = CGRect(x: x + CGFloat(idx % cols) * (cellW + gap), y: y + CGFloat(idx / cols) * (cellH + gap), width: cellW, height: cellH)
            drawStyleTile(ctx: ctx, id: "style.\(style.id)", name: style.name, paperRGB: style.paperRGB, rect: r, isSelected: store.atlasStyle == style.id, isHovered: input.hoveredID == "style.\(style.id)", isFocused: input.focusedID == "style.\(style.id)", clipPt: clipPt)
        }
        y += CGFloat(max(1, (styles.count + 2) / 3)) * (cellH + gap) + 10

        y = drawSectionHeader(ctx, title: store.localized("政区着色", "Political Overlay", "政区着色"), x: x, y: y, clipPt: clipPt)
        let polSel = store.atlasOpts.political ?? "off"
        let polBehavior = ChoiceGroupBehavior(
            groupID: "grp.pol",
            items: [
                .init(id: "off", label: store.localized("关闭", "Off", "なし")),
                .init(id: "realms", label: store.localized("国家", "Realms", "国家")),
                .init(id: "cultures", label: store.localized("文化", "Cultures", "文化")),
            ],
            selectedID: polSel
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: polBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 28), style: .segmented, springIndex: controls.spring(id: "sp.pol", target: Float(max(0, polBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 38

        y = drawSectionHeader(ctx, title: store.localized("图层与图饰", "Layers & Ornaments", "レイヤー・図飾"), x: x, y: y, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "tg.labels", label: store.localized("地名标注", "Place Labels", "地名注記"), isOn: store.atlasOpts.labels, x: x, y: y, width: width, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "tg.contours", label: store.localized("海拔等高线", "Contour Lines", "等高線"), isOn: store.atlasOpts.contours, x: x, y: y, width: width, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "tg.graticule", label: store.localized("经纬网", "Graticule", "経緯線"), isOn: store.atlasOpts.graticule, x: x, y: y, width: width, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "tg.hachures", label: store.localized("晕滃线", "Hachures", "ケバ"), isOn: store.atlasOpts.hachures, x: x, y: y, width: width, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "tg.ornaments", label: store.localized("图饰（边框/图名/指北针/比例尺）", "Ornaments & Scale", "図飾・方位・縮尺"), isOn: store.atlasOpts.ornaments, x: x, y: y, width: width, clipPt: clipPt)

        if let fonts = store.catalog?.fontPresets, !fonts.isEmpty {
            y += 6
            y = drawSectionHeader(ctx, title: store.localized("字体方案", "Font Preset", "フォント"), x: x, y: y, clipPt: clipPt)
            y = drawOptionPills(ctx: ctx, input: input, prefix: "font.", options: fonts, selectedID: store.atlasOpts.fontPreset, cols: 3, x: x, y: y, width: width, clipPt: clipPt)
        }
        return y
    }

    private func drawWorldStatsTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        var y = startY
        if let s = store.worldSummary {
            let rows: [(String, String)] = [
                (store.localized("网格 / 陆地占比", "Grid / Land", "格子 / 陸地"), "\(s.W)×\(s.H) · \(s.landPercent)%"),
                (store.localized("最高峰 / 最深处", "Peak / Trench", "最高峰 / 最深部"), String(format: "+%.2f km / %.2f km", s.maxElevationKm, s.trenchKm ?? 0)),
                (store.localized("河流 / 湖泊", "Rivers / Lakes", "河川 / 湖沼"), "\(s.riversCount) · \(s.lakesCount ?? 0)"),
                (store.localized("世界跨度", "World Span", "幅"), "\(s.spanKm ?? 0) km"),
                (store.localized("国家 / 城镇", "Realms / Towns", "国家 / 都市"), "\(s.realmsCount) · \(s.citiesCount)"),
                (store.localized("内核耗时 / 内存", "Kernel / RAM", "生成 / メモリ"), String(format: "%d ms · %.0f MB", s.elapsedMs, store.memoryMB)),
            ]
            y = drawStatCard(ctx: ctx, rows: rows, x: x, y: y, width: width, clipPt: clipPt)
        }

        // Quick Plugins Summary
        if let plugs = store.catalog?.pluginInfos, !plugs.isEmpty {
            y = drawSectionHeader(ctx, title: store.localized("已载入插件", "Loaded Plugins", "プラグイン"), x: x, y: y, clipPt: clipPt)
            for p in plugs where !p.dev {
                let rowR = CGRect(x: x, y: y, width: width, height: 30)
                ctx.addRect(rowR, radiusPt: 8, fill: pal.surfaceSubtle, border: pal.border, borderWidthPt: 0.5, clipPt: clipPt, layer: .glassChrome)
                let label = p.required ? "\(p.name) (必选)" : p.name
                ctx.drawText(label, xPt: Float(rowR.minX + 8), yPt: Float(rowR.midY - 6), role: .medium, sizePt: 11.5, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
                let btnTitle = p.enabled ? store.localized("启用", "On", "有効") : store.localized("停用", "Off", "無効")
                ButtonAtom.draw(into: ctx, id: "plug.\(p.id)", title: btnTitle, variant: p.enabled ? .primary : .secondary, rectPt: CGRect(x: rowR.maxX - 54, y: rowR.minY + 3, width: 48, height: 24), isHovered: input.hoveredID == "plug.\(p.id)", isPressed: input.pressedID == "plug.\(p.id)", isDisabled: p.required, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
                y += 34
            }
        }
        return y
    }

    // MARK: - 2. Settlement 5 Tabs

    private func drawAerialControlCard(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, y startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        let cardPad: CGFloat = 9
        let cx = x + cardPad
        let cw = width - cardPad * 2
        let cardH: CGFloat = 534
        let cardRect = CGRect(x: x, y: startY, width: width, height: cardH)
        let cardTint = SIMD4<Float>(pal.accent.x, pal.accent.y, pal.accent.z, ctx.palette.isLight ? 0.10 : 0.14)
        let cardBorder = SIMD4<Float>(pal.accent.x, pal.accent.y, pal.accent.z, ctx.palette.isLight ? 0.48 : 0.55)
        ctx.addRect(cardRect, radiusPt: 12, fill: cardTint, border: cardBorder, borderWidthPt: 1.0, clipPt: clipPt, layer: .glassChrome)
        ctx.addRect(CGRect(x: x + 1, y: startY + 10, width: 3, height: 22), radiusPt: 1.5, fill: pal.accent, clipPt: clipPt, layer: .glassChrome)

        var y = startY + 10
        ctx.drawText(store.localized("3D 世界鸟瞰沙盘", "3D World Sandbox", "3D 世界ジオラマ"), xPt: Float(cx + 4), yPt: Float(y), role: .semibold, sizePt: 12.5, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
        ButtonAtom.draw(into: ctx, id: "grp.wmode_paper", title: store.localized("返回纸图", "Paper", "紙図へ"), variant: .secondary, rectPt: CGRect(x: x + width - cardPad - 68, y: y - 4, width: 68, height: 22), isHovered: input.hoveredID == "grp.wmode_paper", isPressed: input.pressedID == "grp.wmode_paper", clipPt: clipPt, layer: .glassChrome, zOrder: 325)
        y += 26

        // 4 Quick Daylight Presets
        let qW = (cw - 12) / 4
        let presets: [(String, String, Double)] = [
            ("atime.dawn", store.localized("晨光", "Dawn", "朝"), 6.5),
            ("atime.noon", store.localized("正午", "Noon", "昼"), 13.5),
            ("atime.dusk", store.localized("黄昏", "Dusk", "夕"), 18.2),
            ("atime.night", store.localized("夜景", "Night", "夜"), 22.0),
        ]
        for (i, p) in presets.enumerated() {
            let isCur = abs(store.aerialOptions.timeOfDay - p.2) < 1.25
            ButtonAtom.draw(into: ctx, id: p.0, title: p.1, variant: isCur ? .primary : .secondary, rectPt: CGRect(x: cx + CGFloat(i) * (qW + 4), y: y, width: qW, height: 24), isHovered: input.hoveredID == p.0, isPressed: input.pressedID == p.0, clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        }
        y += 30

        y = drawSliderRow(ctx: ctx, input: input, behavior: aerialExagSlider, label: store.localized("垂直夸张", "Vertical Relief", "起伏誇張"), valueText: String(format: "%.1f×", aerialExagSlider.value), x: cx, y: y, width: cw, clipPt: clipPt)
        let totalMin = Int(round(store.aerialOptions.timeOfDay * 60.0)) % (24 * 60)
        y = drawSliderRow(ctx: ctx, input: input, behavior: aerialTimeSlider, label: store.localized("时刻 (昼夜)", "Time of Day", "時刻"), valueText: String(format: "%02d:%02d", totalMin / 60, totalMin % 60), x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: aerialSunAzSlider, label: store.localized("太阳方位", "Sun Azimuth", "太陽方位"), valueText: "\(Int(aerialSunAzSlider.value))°", x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: aerialSunElSlider, label: store.localized("太阳高度", "Sun Elevation", "太陽高度"), valueText: "\(Int(aerialSunElSlider.value))°", x: cx, y: y, width: cw, clipPt: clipPt)

        // 8 Cartographer Film Grading Looks (4x2 grid)
        ctx.drawText(store.localized("胶片观感预设", "Film Look", "フィルム調"), xPt: Float(cx), yPt: Float(y + 2), role: .semibold, sizePt: 11, color: pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
        y += 18
        let looks: [(AerialLookID, String)] = [
            (.natural, store.localized("自然色", "Natural", "自然")),
            (.neutral, store.localized("中性", "Neutral", "中性")),
            (.negative, store.localized("暖负片", "Warm", "暖調")),
            (.slide, store.localized("反转片", "Slide", "ポジ")),
            (.tungsten, store.localized("电影卷", "Cinema", "映画")),
            (.faded, store.localized("褪色", "Faded", "褪色")),
            (.mono, store.localized("黑白", "B&W", "白黒")),
            (.sepia, store.localized("棕褐", "Sepia", "セピア")),
        ]
        let lW = (cw - 12) / 4
        for (idx, item) in looks.enumerated() {
            let col = idx % 4
            let row = idx / 4
            let bid = "alook.\(item.0.rawValue)"
            let isSel = (store.aerialOptions.look == item.0)
            ButtonAtom.draw(into: ctx, id: bid, title: item.1, variant: isSel ? .primary : .secondary, rectPt: CGRect(x: cx + CGFloat(col) * (lW + 4), y: y + CGFloat(row) * 28, width: lW, height: 24), isHovered: input.hoveredID == bid, isPressed: input.pressedID == bid, clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        }
        y += 60

        y = drawToggleRow(ctx: ctx, input: input, id: "atg.clouds", label: store.localized("云层与动态云影", "Clouds & Shadows", "雲と雲影"), isOn: store.aerialOptions.clouds, x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "atg.haze", label: store.localized("空气透视薄雾", "Atmospheric Haze", "空気遠近"), isOn: store.aerialOptions.haze, x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "atg.minis", label: store.localized("微缩城镇与夜灯", "Miniature Towns", "ミニチュア都市"), isOn: store.aerialOptions.miniatures, x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "atg.stage", label: store.localized("地质剖面与展台", "Strata Plinth", "地層台座"), isOn: store.aerialOptions.stage, x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "atg.labels", label: store.localized("3D 地名标注", "3D Place Labels", "3D 地名"), isOn: store.aerialOptions.showLabels, x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "atg.dayCycle", label: store.localized("昼夜自动流转", "Auto Day Cycle", "昼夜循環"), isOn: store.aerialOptions.dayCycle, x: cx, y: y, width: cw, clipPt: clipPt)
        y += 4

        ButtonAtom.draw(into: ctx, id: "btn.reset3DCam", title: store.localized("重置视角 (R) · 双击飞近", "Reset View (R) · Dbl-Click Fly", "視点リセット (R)"), symbol: "view.3d", variant: .secondary, rectPt: CGRect(x: cx, y: y, width: cw, height: 26), isHovered: input.hoveredID == "btn.reset3DCam", isPressed: input.pressedID == "btn.reset3DCam", clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        return startY + cardH + 6
    }

    private func drawHoloControlCard(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, y startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        let cardPad: CGFloat = 9
        let cx = x + cardPad
        let cw = width - cardPad * 2
        let cardH: CGFloat = 236
        let cardRect = CGRect(x: x, y: startY, width: width, height: cardH)
        let cardTint = SIMD4<Float>(pal.accent.x, pal.accent.y, pal.accent.z, ctx.palette.isLight ? 0.10 : 0.14)
        let cardBorder = SIMD4<Float>(pal.accent.x, pal.accent.y, pal.accent.z, ctx.palette.isLight ? 0.48 : 0.55)
        ctx.addRect(cardRect, radiusPt: 12, fill: cardTint, border: cardBorder, borderWidthPt: 1.0, clipPt: clipPt, layer: .glassChrome)
        ctx.addRect(CGRect(x: x + 1, y: startY + 10, width: 3, height: 22), radiusPt: 1.5, fill: pal.accent, clipPt: clipPt, layer: .glassChrome)

        var y = startY + 10
        ctx.drawText(store.localized("3D 全息投影台", "3D Hologram Table", "3D ホログラム"), xPt: Float(cx + 4), yPt: Float(y), role: .semibold, sizePt: 12.5, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
        ButtonAtom.draw(into: ctx, id: "grp.wmode_paper", title: store.localized("返回纸图", "Paper", "紙図へ"), variant: .secondary, rectPt: CGRect(x: x + width - cardPad - 68, y: y - 4, width: 68, height: 22), isHovered: input.hoveredID == "grp.wmode_paper", isPressed: input.pressedID == "grp.wmode_paper", clipPt: clipPt, layer: .glassChrome, zOrder: 325)
        y += 26

        // 4 Cartographer Holo Palettes
        let hpalBehavior = ChoiceGroupBehavior(
            groupID: "grp.hpal",
            items: [
                .init(id: "tactical", label: store.localized("战术", "Tact", "戦術")),
                .init(id: "crimson", label: store.localized("警戒", "Alert", "警戒")),
                .init(id: "phosphor", label: store.localized("雷达", "Radar", "レーダ")),
                .init(id: "arctic", label: store.localized("极地", "Arctic", "極地")),
            ],
            selectedID: store.holoOptions.palette.rawValue
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: hpalBehavior, rectPt: CGRect(x: cx, y: y, width: cw, height: 26), style: .segmented, springIndex: controls.spring(id: "sp.hpal", target: Float(max(0, hpalBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        y += 34

        y = drawSliderRow(ctx: ctx, input: input, behavior: holoExagSlider, label: store.localized("垂直夸张", "Vertical Relief", "起伏誇張"), valueText: String(format: "%.1f×", holoExagSlider.value), x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "htg.labels", label: store.localized("3D 地名引线标注", "3D Callout Labels", "3D 注記"), isOn: store.holoOptions.showLabels, x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "htg.hud", label: store.localized("战术读数 HUD", "Tactical HUD", "戦術 HUD"), isOn: store.holoOptions.showHUD, x: cx, y: y, width: cw, clipPt: clipPt)
        y += 4

        ButtonAtom.draw(into: ctx, id: "btn.reset3DCam", title: store.localized("重置视角 (R)", "Reset Camera (R)", "視点リセット (R)"), symbol: "view.3d", variant: .secondary, rectPt: CGRect(x: cx, y: y, width: cw, height: 26), isHovered: input.hoveredID == "btn.reset3DCam", isPressed: input.pressedID == "btn.reset3DCam", clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        return startY + cardH + 6
    }

    private func drawTown3DControlCard(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, y startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        let cardPad: CGFloat = 9
        let cx = x + cardPad
        let cw = width - cardPad * 2
        let cardH: CGFloat = 392
        let cardRect = CGRect(x: x, y: startY, width: width, height: cardH)
        let cardTint = SIMD4<Float>(pal.accent.x, pal.accent.y, pal.accent.z, ctx.palette.isLight ? 0.10 : 0.14)
        let cardBorder = SIMD4<Float>(pal.accent.x, pal.accent.y, pal.accent.z, ctx.palette.isLight ? 0.48 : 0.55)
        ctx.addRect(cardRect, radiusPt: 12, fill: cardTint, border: cardBorder, borderWidthPt: 1.0, clipPt: clipPt, layer: .glassChrome)
        ctx.addRect(CGRect(x: x + 1, y: startY + 10, width: 3, height: 22), radiusPt: 1.5, fill: pal.accent, clipPt: clipPt, layer: .glassChrome)

        var y = startY + 10
        ctx.drawText(store.localized("3D 聚落沙盘控制台", "3D Town Sandbox", "3D 集落ジオラマ"), xPt: Float(cx + 4), yPt: Float(y), role: .semibold, sizePt: 12.5, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
        ButtonAtom.draw(into: ctx, id: "grp.smode_map", title: store.localized("返回 2D", "2D Map", "2D 地図"), variant: .secondary, rectPt: CGRect(x: x + width - cardPad - 64, y: y - 4, width: 64, height: 22), isHovered: input.hoveredID == "grp.smode_map", isPressed: input.pressedID == "grp.smode_map", clipPt: clipPt, layer: .glassChrome, zOrder: 325)
        y += 26

        // 3 Town3D Rendering Styles (写实 / 彩绘 / 线稿)
        let stBehavior = ChoiceGroupBehavior(
            groupID: "grp.t3style",
            items: [
                .init(id: "realistic", label: store.localized("写实", "Real", "写実")),
                .init(id: "painted", label: store.localized("彩绘", "Paint", "彩絵")),
                .init(id: "line", label: store.localized("线稿", "Line", "線画")),
            ],
            selectedID: store.town3DOptions.style.rawValue
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: stBehavior, rectPt: CGRect(x: cx, y: y, width: cw, height: 26), style: .segmented, springIndex: controls.spring(id: "sp.t3style", target: Float(max(0, stBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        y += 32

        // 4 Quick Daylight Presets
        let qW = (cw - 12) / 4
        let presets: [(String, String, Double)] = [
            ("t3time.dawn", store.localized("晨光", "Dawn", "朝"), 6.5),
            ("t3time.noon", store.localized("正午", "Noon", "昼"), 13.5),
            ("t3time.dusk", store.localized("黄昏", "Dusk", "夕"), 18.25),
            ("t3time.night", store.localized("夜景", "Night", "夜"), 22.0),
        ]
        for (i, p) in presets.enumerated() {
            let isCur = abs(store.town3DOptions.timeOfDay - p.2) < 1.25
            ButtonAtom.draw(into: ctx, id: p.0, title: p.1, variant: isCur ? .primary : .secondary, rectPt: CGRect(x: cx + CGFloat(i) * (qW + 4), y: y, width: qW, height: 24), isHovered: input.hoveredID == p.0, isPressed: input.pressedID == p.0, clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        }
        y += 30

        let totalMinT3 = Int(round(store.town3DOptions.timeOfDay * 60.0)) % (24 * 60)
        y = drawSliderRow(ctx: ctx, input: input, behavior: townTimeSlider, label: store.localized("时刻 (昼夜)", "Time of Day", "時刻"), valueText: String(format: "%02d:%02d", totalMinT3 / 60, totalMinT3 % 60), x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: townSunAzSlider, label: store.localized("太阳方位", "Sun Azimuth", "太陽方位"), valueText: "\(Int(townSunAzSlider.value))°", x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: townSunElSlider, label: store.localized("太阳高度", "Sun Elevation", "太陽高度"), valueText: "\(Int(townSunElSlider.value))°", x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: townWearSlider, label: store.localized("风化", "Weathering", "風化"), valueText: "\(Int(round(townWearSlider.value * 100)))%", x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "t3tg.haze", label: store.localized("空气透视薄雾", "Atmospheric Haze", "空気遠近"), isOn: store.town3DOptions.haze, x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "t3tg.stage", label: store.localized("沙盘底座展台", "Diorama Plinth", "ジオラマ台座"), isOn: store.town3DOptions.stage, x: cx, y: y, width: cw, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "t3tg.labels", label: store.localized("3D 地标标注", "3D Landmark Labels", "3D 地名"), isOn: store.town3DOptions.showLabels, x: cx, y: y, width: cw, clipPt: clipPt)
        y += 4

        ButtonAtom.draw(into: ctx, id: "btn.reset3DCam", title: store.localized("重置视角 (R) · 双击飞行", "Reset View (R) · Dbl-Click Fly", "視点リセット (R)"), symbol: "view.3d", variant: .secondary, rectPt: CGRect(x: cx, y: y, width: cw, height: 26), isHovered: input.hoveredID == "btn.reset3DCam", isPressed: input.pressedID == "btn.reset3DCam", clipPt: clipPt, layer: .glassChrome, zOrder: 322)
        return startY + cardH + 6
    }

    private func drawSettlementTabContent(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        var y = startY
        if store.settlementCanvasMode == .town3d {
            y = drawTown3DControlCard(ctx: ctx, input: input, x: x, y: y, width: width, clipPt: clipPt)
            y += 6
            let pal = ctx.palette
            ctx.addRect(CGRect(x: x, y: y, width: width, height: 1), radiusPt: 0, fill: pal.border, clipPt: clipPt, layer: .glassChrome)
            y += 8
        }
        switch store.settlementTab {
        case .generate: return drawSettlementGenTab(ctx: ctx, input: input, x: x, startY: y, width: width, clipPt: clipPt)
        case .features: return drawSettlementFeaturesTab(ctx: ctx, input: input, x: x, startY: y, width: width, clipPt: clipPt)
        case .style: return drawSettlementStyleTab(ctx: ctx, input: input, x: x, startY: y, width: width, clipPt: clipPt)
        case .regions: return drawSettlementRegionsTab(ctx: ctx, input: input, x: x, startY: y, width: width, clipPt: clipPt)
        case .stats: return drawSettlementStatsTab(ctx: ctx, input: input, x: x, startY: y, width: width, clipPt: clipPt)
        }
    }

    private func settlementSizeLabel(_ pop: Int) -> String {
        if pop < 150 { return store.localized("小村", "Hamlet", "小村") }
        if pop < 1200 { return store.localized("村镇", "Village", "村") }
        if pop < 6000 { return store.localized("城镇", "Town", "町") }
        if pop < 25000 { return store.localized("城市", "City", "都市") }
        return store.localized("大都会", "Metropolis", "大都市")
    }

    private func drawSettlementGenTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        var y = startY
        let popVal = Int(round(pow(10.0, Double(popLogSlider.value))))
        y = drawSectionHeader(ctx, title: store.localized("规模与文明", "Scale & Civilization", "規模と文明"), x: x, y: y, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: popLogSlider, label: store.localized("人口规模", "Population", "人口"), valueText: "\(popVal) · \(settlementSizeLabel(popVal))", x: x, y: y, width: width, clipPt: clipPt)
        y = drawCultureGrid(ctx: ctx, input: input, selected: store.settlementParams.culture, x: x, y: y, width: width, clipPt: clipPt)

        if let funcs = store.catalog?.settlementFunctions, !funcs.isEmpty {
            y = drawSectionHeader(ctx, title: store.localized("城市功效", "City Function", "機能"), x: x, y: y, clipPt: clipPt)
            y = drawOptionPills(ctx: ctx, input: input, prefix: "sfunc.", options: funcs, selectedID: store.settlementParams.function, cols: 3, x: x, y: y, width: width, clipPt: clipPt)
        }

        // Layout + Motif + Plan
        y = drawSectionHeader(ctx, title: store.localized("街网与形制", "Layout, Motif & Plan", "街網と形制"), x: x, y: y, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: regularitySlider, label: store.localized("规整度", "Regularity", "整然さ"), valueText: String(format: "%.0f%%", regularitySlider.value * 100), x: x, y: y, width: width, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: radialSlider, label: store.localized("放射度", "Radial", "放射状"), valueText: String(format: "%.0f%%", radialSlider.value * 100), x: x, y: y, width: width, clipPt: clipPt)
        y = drawSliderRow(ctx: ctx, input: input, behavior: spreadSlider, label: store.localized("副中心距离", "Spread", "副中心距離"), valueText: String(format: "%.0f%%", spreadSlider.value * 100), x: x, y: y, width: width, clipPt: clipPt)
        ButtonAtom.draw(into: ctx, id: "btn.resetLayout", title: store.localized("复位布局比例", "Reset Layout", "レイアウト初期化"), variant: .ghost, rectPt: CGRect(x: x, y: y, width: width, height: 24), isHovered: input.hoveredID == "btn.resetLayout", isPressed: input.pressedID == "btn.resetLayout", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 30

        if let motifs = store.catalog?.settlementMotifs, !motifs.isEmpty {
            y = drawOptionPills(ctx: ctx, input: input, prefix: "smotif.", options: motifs, selectedID: store.settlementParams.motif, cols: 3, x: x, y: y, width: width, clipPt: clipPt)
        }
        if let plans = store.catalog?.settlementPlansByCulture[store.settlementParams.culture], !plans.isEmpty {
            y = drawSectionHeader(ctx, title: store.localized("规划形制", "City Plan", "都市計画"), x: x, y: y, clipPt: clipPt)
            y = drawOptionPills(ctx: ctx, input: input, prefix: "splan.", options: plans, selectedID: store.settlementParams.plan, cols: 2, x: x, y: y, width: width, clipPt: clipPt)
            if store.settlementParams.plan != "organic" {
                y = drawSliderRow(ctx: ctx, input: input, behavior: planStrengthSlider, label: store.localized("规划强度", "Plan Strength", "計画強度"), valueText: String(format: "%.0f%%", planStrengthSlider.value * 100), x: x, y: y, width: width, clipPt: clipPt)
            }
        }

        // Magic & Walls
        y = drawSectionHeader(ctx, title: store.localized("奇幻与城防", "Magic & Walls", "奇幻と城壁"), x: x, y: y, clipPt: clipPt)
        let magicBehavior = ChoiceGroupBehavior(
            groupID: "grp.smagic",
            items: [
                .init(id: "0", label: store.localized("写实", "Real", "写実")),
                .init(id: "1", label: store.localized("奇幻", "Fantasy", "幻想")),
                .init(id: "2", label: store.localized("高魔", "High", "高魔")),
            ],
            selectedID: String(store.settlementParams.magic)
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: magicBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 26), style: .segmented, springIndex: controls.spring(id: "sp.smagic", target: Float(max(0, magicBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 32

        let wallsBehavior = ChoiceGroupBehavior(
            groupID: "grp.swalls",
            items: [
                .init(id: "auto", label: store.localized("自动", "Auto", "自動")),
                .init(id: "none", label: store.localized("无", "None", "なし")),
                .init(id: "palisade", label: store.localized("木栅", "Wood", "柵")),
                .init(id: "stone", label: store.localized("石墙", "Stone", "石壁")),
            ],
            selectedID: store.settlementParams.walls
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: wallsBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 26), style: .segmented, springIndex: controls.spring(id: "sp.swalls", target: Float(max(0, wallsBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 34
        if store.settlementParams.walls != "none" {
            y = drawSliderRow(ctx: ctx, input: input, behavior: wallBendSlider, label: store.localized("城墙曲折", "Wall Bend", "城壁曲折"), valueText: String(format: "%.0f%%", wallBendSlider.value * 100), x: x, y: y, width: width, clipPt: clipPt)
        }

        // Geography
        y = drawSectionHeader(ctx, title: store.localized("自然与地理", "Geography", "自然地形"), x: x, y: y, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "stg.river", label: store.localized("河流穿城", "River", "河川"), isOn: store.settlementParams.river, x: x, y: y, width: width, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "stg.coast", label: store.localized("临海港口", "Coast & Harbor", "港湾"), isOn: store.settlementParams.coast, x: x, y: y, width: width, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "stg.hills", label: store.localized("依山地形", "Hills", "丘陵"), isOn: store.settlementParams.hills, x: x, y: y, width: width, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "stg.farms", label: store.localized("城外农田", "Farmlands", "農地"), isOn: store.settlementParams.farms, x: x, y: y, width: width, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "stg.capital", label: store.localized("国都规格", "Capital City", "都城"), isOn: store.settlementParams.capital, x: x, y: y, width: width, clipPt: clipPt)
        if store.settlementParams.farms {
            y = drawSliderRow(ctx: ctx, input: input, behavior: farmlandSlider, label: store.localized("农田范围", "Farmland", "農地範囲"), valueText: String(format: "%.0f%%", farmlandSlider.value * 100), x: x, y: y, width: width, clipPt: clipPt)
        }
        y = drawSliderRow(ctx: ctx, input: input, behavior: settleReliefSlider, label: store.localized("地形起伏", "Relief", "起伏"), valueText: String(format: "%.0f%%", settleReliefSlider.value * 100), x: x, y: y, width: width, clipPt: clipPt)

        // Inherit from World City
        if let cities = store.worldSummary?.cities, !cities.isEmpty {
            y = drawSectionHeader(ctx, title: store.localized("从当前世界地点继承", "Inherit From World City", "世界の都市から継承"), x: x, y: y, clipPt: clipPt)
            for c in cities.prefix(6) {
                guard let idx = c.index else { continue }
                let label = (c.kind == "capital" ? "★ " : "") + c.name
                ButtonAtom.draw(into: ctx, id: "wcity.inherit.\(idx)", title: label, variant: .ghost, rectPt: CGRect(x: x, y: y, width: width, height: 24), isHovered: input.hoveredID == "wcity.inherit.\(idx)", isPressed: input.pressedID == "wcity.inherit.\(idx)", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
                y += 26
            }
        }
        return y
    }

    private func drawSettlementFeaturesTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        var y = startY
        let overrides = store.settlementParams.counts.count
        ButtonAtom.draw(into: ctx, id: "btn.resetFeatures", title: store.localized("全部恢复自动 (\(overrides))", "Reset All Auto (\(overrides))", "すべて自動復元 (\(overrides))"), variant: .secondary, rectPt: CGRect(x: x, y: y, width: width, height: 28), isHovered: input.hoveredID == "btn.resetFeatures", isPressed: input.pressedID == "btn.resetFeatures", isDisabled: overrides == 0, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 36

        let groups = store.catalog?.settlementFeatureGroups ?? []
        let feats = store.catalog?.settlementFeatures ?? []
        let resolved = store.settlementSummary?.resolvedCounts ?? [:]
        for gr in groups {
            let groupFeats = feats.filter { $0.group == gr.id && $0.magic <= store.settlementParams.magic }
            guard !groupFeats.isEmpty else { continue }
            y = drawSectionHeader(ctx, title: gr.name, x: x, y: y, clipPt: clipPt)
            for f in groupFeats {
                let isManual = store.settlementParams.counts[f.id] != nil
                let val = store.settlementParams.counts[f.id] ?? resolved[f.id] ?? 0
                let rowR = CGRect(x: x, y: y, width: width, height: 26)
                ctx.drawText(f.name, xPt: Float(rowR.minX + 2), yPt: Float(rowR.midY - 6), role: isManual ? .semibold : .regular, sizePt: 11.5, color: isManual ? pal.accent : pal.textPrimary, maxWidthPt: width - 118, clipPt: clipPt, layer: .glassChrome)
                ButtonAtom.draw(into: ctx, id: "sfeat.dec.\(f.id)", title: "−", variant: .secondary, rectPt: CGRect(x: rowR.maxX - 108, y: rowR.minY + 1, width: 24, height: 24), isHovered: input.hoveredID == "sfeat.dec.\(f.id)", isPressed: input.pressedID == "sfeat.dec.\(f.id)", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
                let vStr = isManual ? "\(val)" : "\(val)·"
                let vw = ctx.measureWidth(vStr, role: .mono, sizePt: 11.5)
                ctx.drawText(vStr, xPt: Float(rowR.maxX - 68 - vw * 0.5), yPt: Float(rowR.midY - 6), role: .mono, sizePt: 11.5, color: isManual ? pal.accent : pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
                ButtonAtom.draw(into: ctx, id: "sfeat.inc.\(f.id)", title: "+", variant: .secondary, rectPt: CGRect(x: rowR.maxX - 52, y: rowR.minY + 1, width: 24, height: 24), isHovered: input.hoveredID == "sfeat.inc.\(f.id)", isPressed: input.pressedID == "sfeat.inc.\(f.id)", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
                if isManual {
                    ButtonAtom.draw(into: ctx, id: "sfeat.auto.\(f.id)", title: "↺", variant: .ghost, rectPt: CGRect(x: rowR.maxX - 24, y: rowR.minY + 1, width: 24, height: 24), isHovered: input.hoveredID == "sfeat.auto.\(f.id)", isPressed: input.pressedID == "sfeat.auto.\(f.id)", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
                }
                y += 28
            }
            y += 6
        }
        return y
    }

    private func drawSettlementStyleTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        var y = startY
        y = drawSectionHeader(ctx, title: store.localized("显示视图", "View Mode", "表示切替"), x: x, y: y, clipPt: clipPt)
        let viewBehavior = ChoiceGroupBehavior(
            groupID: "grp.sview",
            items: [
                .init(id: "map", label: store.localized("纸图地图", "Map", "地図")),
                .init(id: "zoning", label: store.localized("功能区划", "Zoning", "用途地域")),
            ],
            selectedID: store.settleOpts.view
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: viewBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 28), style: .segmented, springIndex: controls.spring(id: "sp.sview", target: Float(max(0, viewBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 36

        if store.settleOpts.isZoning, let stats = store.settlementSummary?.landUseStats, !stats.isEmpty {
            y = drawSectionHeader(ctx, title: store.localized("区划图例（点击开关着色）", "Zoning Legend (Click to Toggle)", "用途凡例"), x: x, y: y, clipPt: clipPt)
            for lu in stats {
                let hidden = store.settleOpts.hidden.contains(lu.id)
                let r = CGRect(x: x, y: y, width: width, height: 24)
                let dotRGB = parseHexColor(lu.color)
                ctx.addRect(r, radiusPt: 6, fill: hidden ? pal.surfaceSubtle : SIMD4(dotRGB.x, dotRGB.y, dotRGB.z, 0.16), border: pal.border, borderWidthPt: 0.5, clipPt: clipPt, layer: .glassChrome)
                ctx.addRect(CGRect(x: r.minX + 7, y: r.midY - 5, width: 10, height: 10), radiusPt: 3, fill: SIMD4(dotRGB.x, dotRGB.y, dotRGB.z, hidden ? 0.25 : 1.0), clipPt: clipPt, layer: .glassChrome)
                ctx.drawText(lu.name, xPt: Float(r.minX + 23), yPt: Float(r.midY - 6), role: .medium, sizePt: 11.5, color: hidden ? pal.textSecondary : pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
                let pct = String(format: "%.1f%%", lu.share)
                let pw = ctx.measureWidth(pct, role: .mono, sizePt: 11)
                ctx.drawText(pct, xPt: Float(r.maxX - 8 - pw), yPt: Float(r.midY - 6), role: .mono, sizePt: 11, color: pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
                ctx.registerHit(HitRegion(id: "slu.\(lu.id)", rectPt: r, clipRectPt: clipPt, zOrder: 320, role: .button, label: lu.name, cursor: .pointingHand))
                y += 27
            }
            y += 6
        }

        y = drawSectionHeader(ctx, title: store.localized("绘图风格 (8)", "Map Themes (8)", "テーマ (8)"), x: x, y: y, clipPt: clipPt)
        y = drawSettleThemeGrid(ctx: ctx, input: input, selected: store.settleTheme, x: x, y: y, width: width, clipPt: clipPt)

        y = drawSectionHeader(ctx, title: store.localized("显示选项", "Display Options", "表示設定"), x: x, y: y, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "stg.labels", label: store.localized("地名标注", "Labels", "注記"), isOn: store.settleOpts.labels, x: x, y: y, width: width, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "stg.contours", label: store.localized("等高线", "Contours", "等高線"), isOn: store.settleOpts.contours, x: x, y: y, width: width, clipPt: clipPt)
        y = drawToggleRow(ctx: ctx, input: input, id: "stg.ornaments", label: store.localized("图饰（标题框/指北针/图例）", "Ornaments", "図飾"), isOn: store.settleOpts.ornaments, x: x, y: y, width: width, clipPt: clipPt)
        return y
    }

    private func drawSettlementRegionsTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        var y = startY
        let half = (width - 6) * 0.5
        ButtonAtom.draw(into: ctx, id: "btn.sregAdd", title: store.localized("新建区域", "Add Region", "新規区域"), symbol: "plus", variant: .primary, rectPt: CGRect(x: x, y: y, width: half, height: 28), isHovered: input.hoveredID == "btn.sregAdd", isPressed: input.pressedID == "btn.sregAdd", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        ButtonAtom.draw(into: ctx, id: "btn.sregReset", title: store.localized("恢复默认", "Reset", "初期化"), variant: .secondary, rectPt: CGRect(x: x + half + 6, y: y, width: half, height: 28), isHovered: input.hoveredID == "btn.sregReset", isPressed: input.pressedID == "btn.sregReset", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 34

        if store.selectedSettlementRegionId != nil {
            y = drawRenameRow(ctx: ctx, input: input, deleteID: "btn.sregDel", x: x, y: y, width: width, clipPt: clipPt)
        }
        ctx.drawText(store.localized("提示：在地图上拖拽顶点与中心标注可改区域边界", "Drag polygon vertices or label on map", "頂点や注記をドラッグして編集"), xPt: Float(x), yPt: Float(y), role: .regular, sizePt: 10.5, color: pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
        y += 18

        for reg in store.settlementRegions {
            let isSel = (store.selectedSettlementRegionId == reg.id)
            let nm = store.language == "zh" ? reg.zh : reg.name
            ButtonAtom.draw(into: ctx, id: "sreg.sel.\(reg.id)", title: nm, variant: isSel ? .primary : .ghost, rectPt: CGRect(x: x, y: y, width: width, height: 26), isHovered: input.hoveredID == "sreg.sel.\(reg.id)", isPressed: input.pressedID == "sreg.sel.\(reg.id)", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            y += 28
        }
        return y
    }

    private func drawSettlementStatsTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        var y = startY
        if let s = store.settlementSummary {
            let rows: [(String, String)] = [
                (store.localized("人口 / 住户", "Pop / Households", "人口 / 世帯"), "\(s.population) · \(s.households ?? 0)"),
                (store.localized("民居 / 总建筑", "Houses / Buildings", "住居 / 建物"), "\(s.houses ?? 0) · \(s.buildingsCount)"),
                (store.localized("城区 / 密度", "Area / Density", "面積 / 密度"), String(format: "%.1f ha · %.0f/ha", s.areaHa ?? 0, s.densityPerHa ?? 0)),
                (store.localized("跨度 / 道路", "Span / Roads", "幅 / 道路"), String(format: "%.2f km · %d", s.spanKm ?? 0, s.roadsCount)),
                (store.localized("城门 / 桥渡", "Gates / Crossings", "城門 / 橋"), "\(s.gatesCount ?? 0) · \(s.crossingsCount ?? 0)"),
                (store.localized("内核耗时 / 内存", "Kernel / RAM", "生成 / メモリ"), String(format: "%d ms · %.0f MB", s.elapsedMs, store.memoryMB)),
            ]
            y = drawStatCard(ctx: ctx, rows: rows, x: x, y: y, width: width, clipPt: clipPt)

            if let people = s.peopleStats, !people.isEmpty {
                y = drawSectionHeader(ctx, title: store.localized("职业与行当分布（点击展开）", "Occupations (Click to Expand)", "職業構成"), x: x, y: y, clipPt: clipPt)
                let totalPop = max(1, people.reduce(0) { $0 + $1.people })
                for gr in people {
                    let pct = Float(gr.people) / Float(totalPop)
                    let isOpen = store.expandedPeopleGroups.contains(gr.name)
                    let r = CGRect(x: x, y: y, width: width, height: 28)
                    ctx.addRect(r, radiusPt: 7, fill: pal.surfaceSubtle, border: pal.border, borderWidthPt: 0.5, clipPt: clipPt, layer: .glassChrome)
                    ctx.addRect(CGRect(x: r.minX + 2, y: r.maxY - 4, width: max(4, (r.width - 4) * CGFloat(pct)), height: 3), radiusPt: 1.5, fill: pal.accent, clipPt: clipPt, layer: .glassChrome)
                    ctx.drawText("\(isOpen ? "▾ " : "▸ ")\(gr.name)", xPt: Float(r.minX + 8), yPt: Float(r.minY + 5), role: .medium, sizePt: 11.5, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
                    let countStr = "\(gr.households)户 · \(gr.people)人"
                    let cw = ctx.measureWidth(countStr, role: .mono, sizePt: 10.5)
                    ctx.drawText(countStr, xPt: Float(r.maxX - 8 - cw), yPt: Float(r.minY + 6), role: .mono, sizePt: 10.5, color: pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
                    ctx.registerHit(HitRegion(id: "speople.\(gr.name)", rectPt: r, clipRectPt: clipPt, zOrder: 320, role: .button, label: gr.name, cursor: .pointingHand))
                    y += 31
                    if isOpen {
                        for tr in gr.trades.prefix(12) {
                            ctx.drawText("  \(tr.name)", xPt: Float(x + 8), yPt: Float(y), role: .regular, sizePt: 11, color: pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
                            let tv = "\(tr.households)户"
                            let tw = ctx.measureWidth(tv, role: .mono, sizePt: 10.5)
                            ctx.drawText(tv, xPt: Float(x + width - 8 - tw), yPt: Float(y), role: .mono, sizePt: 10.5, color: pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
                            y += 18
                        }
                    }
                }
            }
        }
        return y
    }

    // MARK: - 3. Grow 2 Tabs

    private func drawGrowTabContent(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        switch store.growTab {
        case .inspector: return drawGrowInspectorTab(ctx: ctx, input: input, x: x, startY: startY, width: width, clipPt: clipPt)
        case .map: return drawGrowMapTab(ctx: ctx, input: input, x: x, startY: startY, width: width, clipPt: clipPt)
        }
    }

    private func drawGrowInspectorTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        var y = startY

        if let s = store.growSummary {
            let pct = min(1.0, Float(s.population) / Float(max(1, s.horizon)))
            let cardR = CGRect(x: x, y: y, width: width, height: 106)
            ctx.addRect(cardR, radiusPt: 12, fill: pal.surfaceSubtle, border: pal.border, borderWidthPt: 0.6, clipPt: clipPt, layer: .glassChrome)
            let barR = CGRect(x: cardR.minX + 10, y: cardR.minY + 12, width: cardR.width - 20, height: 6)
            ctx.addRect(barR, radiusPt: 3, fill: pal.border, clipPt: clipPt, layer: .glassChrome)
            ctx.addRect(CGRect(x: barR.minX, y: barR.minY, width: max(6, barR.width * CGFloat(pct)), height: 6), radiusPt: 3, fill: pal.accent, clipPt: clipPt, layer: .glassChrome)
            let rows: [(String, String)] = [
                (store.localized("人口 / 目标", "Pop / Target", "人口 / 目標"), "\(s.population) / \(s.horizon)"),
                (store.localized("住户 / 演化步数", "Households / Ticks", "世帯 / 歩数"), "\(s.households ?? 0) · \(s.tick)"),
                (store.localized("地块 / 道路", "Lots / Roads", "区画 / 道路"), "\(s.lotsCount) · \(s.roadsCount)"),
            ]
            var ry = cardR.minY + 26
            for (k, v) in rows {
                ctx.drawText(k, xPt: Float(cardR.minX + 10), yPt: Float(ry), role: .regular, sizePt: 11.5, color: pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
                let vw = ctx.measureWidth(v, role: .mono, sizePt: 11.5)
                ctx.drawText(v, xPt: Float(cardR.maxX - 10 - vw), yPt: Float(ry), role: .mono, sizePt: 11.5, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
                ry += 23
            }
            y += 114
        }

        // Selected Lot / Road Inspector Card
        if let sel = store.growSelection, sel.kind != "none" {
            y = drawSectionHeader(ctx, title: sel.title, x: x, y: y, clipPt: clipPt)
            let rows = sel.rows.compactMap { $0.count >= 2 ? ($0[0], $0[1]) : nil }
            y = drawStatCard(ctx: ctx, rows: rows, x: x, y: y, width: width, clipPt: clipPt)
            ButtonAtom.draw(into: ctx, id: "grow.delSel", title: store.localized("拆除选中对象", "Demolish Selected", "選択対象を撤去"), symbol: "trash", variant: .secondary, rectPt: CGRect(x: x, y: y, width: width, height: 28), isHovered: input.hoveredID == "grow.delSel", isPressed: input.pressedID == "grow.delSel", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
            y += 36
        }

        // Lots by Use
        if let uses = store.growSummary?.lotsByUse, !uses.isEmpty {
            y = drawSectionHeader(ctx, title: store.localized("地块用途统计", "Lots by Use", "用途別区画"), x: x, y: y, clipPt: clipPt)
            let rows = uses.map { ($0.name, "\($0.total) (手\($0.manual))") }
            y = drawStatCard(ctx: ctx, rows: rows, x: x, y: y, width: width, clipPt: clipPt)
        }

        // Roads by Kind
        if let roads = store.growSummary?.roadsByKind, !roads.isEmpty {
            y = drawSectionHeader(ctx, title: store.localized("道路分级统计", "Roads by Kind", "道路別統計"), x: x, y: y, clipPt: clipPt)
            let rows = roads.map { ($0.name, "\($0.count)条 · \(Int($0.lengthM))m") }
            y = drawStatCard(ctx: ctx, rows: rows, x: x, y: y, width: width, clipPt: clipPt)
        }

        ButtonAtom.draw(into: ctx, id: "grow.exportJSON", title: store.localized("导出生长状态 JSON", "Export Grow State JSON", "成長状態JSON書出"), symbol: "square.and.arrow.up", variant: .secondary, rectPt: CGRect(x: x, y: y, width: width, height: 28), isHovered: input.hoveredID == "grow.exportJSON", isPressed: input.pressedID == "grow.exportJSON", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        return y + 36
    }

    private func drawGrowMapTab(ctx: RenderContext, input: ZeroKitFrameInput, x: CGFloat, startY: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        var y = startY
        y = drawSectionHeader(ctx, title: store.localized("初始地形模式", "Base Terrain", "初期地形"), x: x, y: y, clipPt: clipPt)
        let gtBehavior = ChoiceGroupBehavior(
            groupID: "grp.gterrain",
            items: [
                .init(id: "seed", label: store.localized("按种子生成", "Procedural", "シード生成")),
                .init(id: "flat", label: store.localized("空白平地", "Blank Flat", "平坦白紙")),
            ],
            selectedID: store.growParams.flat ? "flat" : "seed"
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: gtBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 28), style: .segmented, springIndex: controls.spring(id: "sp.gt", target: Float(gtBehavior.selectedIndex), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 36

        if !store.growParams.flat {
            y = drawToggleRow(ctx: ctx, input: input, id: "gtg.river", label: store.localized("河流", "River", "河川"), isOn: store.growParams.river, x: x, y: y, width: width, clipPt: clipPt)
            y = drawToggleRow(ctx: ctx, input: input, id: "gtg.coast", label: store.localized("临海", "Coast", "海岸"), isOn: store.growParams.coast, x: x, y: y, width: width, clipPt: clipPt)
            y = drawToggleRow(ctx: ctx, input: input, id: "gtg.hills", label: store.localized("丘陵", "Hills", "丘陵"), isOn: store.growParams.hills, x: x, y: y, width: width, clipPt: clipPt)
            y = drawSliderRow(ctx: ctx, input: input, behavior: growReliefSlider, label: store.localized("地形起伏", "Relief", "起伏"), valueText: String(format: "%.0f%%", growReliefSlider.value * 100), x: x, y: y, width: width, clipPt: clipPt)
        }

        y = drawSectionHeader(ctx, title: store.localized("目标人口规模", "Target Horizon", "目標規模"), x: x, y: y, clipPt: clipPt)
        let horBehavior = ChoiceGroupBehavior(
            groupID: "grp.horizon",
            items: [
                .init(id: "600", label: store.localized("小 (600)", "600", "小")),
                .init(id: "3000", label: store.localized("中 (3000)", "3000", "中")),
                .init(id: "8000", label: store.localized("大 (8000)", "8000", "大")),
            ],
            selectedID: String(store.growParams.horizon)
        )
        ChoiceGroupAtom.draw(into: ctx, behavior: horBehavior, rectPt: CGRect(x: x, y: y, width: width, height: 28), style: .segmented, springIndex: controls.spring(id: "sp.horizon", target: Float(max(0, horBehavior.selectedIndex)), reduceMotion: ctx.reduceMotion), hoveredID: input.hoveredID, focusedID: input.focusedID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        y += 38

        y = drawSectionHeader(ctx, title: store.localized("聚落文明", "Civilization", "文明"), x: x, y: y, clipPt: clipPt)
        y = drawCultureGrid(ctx: ctx, input: input, selected: store.growParams.culture, x: x, y: y, width: width, clipPt: clipPt)

        y = drawSectionHeader(ctx, title: store.localized("绘图风格", "Map Theme", "テーマ"), x: x, y: y, clipPt: clipPt)
        y = drawSettleThemeGrid(ctx: ctx, input: input, selected: store.growTheme, x: x, y: y, width: width, clipPt: clipPt)

        ButtonAtom.draw(into: ctx, id: "grow.reset", title: store.localized("重新开村 / 新建地图", "New Village Map", "新規作成"), symbol: "arrow.counterclockwise", variant: .primary, rectPt: CGRect(x: x, y: y, width: width, height: 30), isHovered: input.hoveredID == "grow.reset", isPressed: input.pressedID == "grow.reset", isDisabled: store.isBusy, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        return y + 38
    }

    // MARK: - Right Drawers (Library & Plugins)

    internal func drawLibraryDrawer(ctx: RenderContext, input: ZeroKitFrameInput) {
        let visW = CGFloat(max(0, libraryWidthSpring.value))
        guard visW > 8 else { lastLibraryRect = .zero; return }

        let pal = ctx.palette
        let expandedW: CGFloat = 280
        let margin: CGFloat = 14
        let topY: CGFloat = 68
        let panelRect = CGRect(x: input.viewportPt.width - margin - visW, y: topY, width: expandedW, height: max(200, input.viewportPt.height - topY - margin))
        lastLibraryRect = panelRect
        let opacity = Float(min(1.0, visW / (expandedW * 0.45)))

        ctx.addSoftShadow(panelRect, radiusPt: 18, sigmaPt: 18, offsetYPt: 8, color: SIMD4(0, 0, 0, ctx.palette.isLight ? 0.14 : 0.36), opacity: opacity, layer: .glassChrome)
        ctx.addAppleWindowMaterial(panelRect, radiusPt: 18, variant: .sidebarGlass, border: pal.glassBorder, borderWidthPt: 0.75, opacity: opacity, layer: .glassChrome)

        let padX: CGFloat = 14
        let innerW = panelRect.width - padX * 2
        let x = panelRect.minX + padX
        var topH = panelRect.minY + 14

        ctx.drawText(store.localized("本地世界库 (\(store.library.entries.count))", "World Library (\(store.library.entries.count))", "書庫 (\(store.library.entries.count))"), xPt: Float(x), yPt: Float(topH), role: .semibold, sizePt: 13.5, color: pal.textPrimary, clipPt: panelRect, layer: .glassChrome)
        topH += 26

        let half = (innerW - 6) * 0.5
        ButtonAtom.draw(into: ctx, id: "lib.save", title: store.localized("保存当前", "Save", "保存"), symbol: "plus.circle.fill", variant: .primary, rectPt: CGRect(x: x, y: topH, width: half, height: 30), isHovered: input.hoveredID == "lib.save", isPressed: input.pressedID == "lib.save", clipPt: panelRect, layer: .glassChrome, zOrder: 330)
        ButtonAtom.draw(into: ctx, id: "lib.import", title: store.localized("导入文件", "Import", "読込"), symbol: "square.and.arrow.down", variant: .secondary, rectPt: CGRect(x: x + half + 6, y: topH, width: half, height: 30), isHovered: input.hoveredID == "lib.import", isPressed: input.pressedID == "lib.import", clipPt: panelRect, layer: .glassChrome, zOrder: 330)
        topH += 38

        let listClip = CGRect(x: panelRect.minX, y: topH, width: panelRect.width, height: max(80, panelRect.maxY - topH - 10))
        libraryScrollY = max(0, min(libraryMaxScrollY, libraryScrollY))
        var y = topH - libraryScrollY

        if store.library.entries.isEmpty {
            ctx.drawText(store.localized("暂无已保存的地图", "No saved maps yet", "保存済みの地図はありません"), xPt: Float(x), yPt: Float(y + 10), role: .regular, sizePt: 12, color: pal.textSecondary, clipPt: listClip, layer: .glassChrome)
            libraryMaxScrollY = 0
            return
        }

        for entry in store.library.entries {
            let rowRect = CGRect(x: x, y: y, width: innerW, height: 48)
            if rowRect.maxY >= listClip.minY && rowRect.minY <= listClip.maxY {
                let loadID = "lib.load.\(entry.id)"
                let delID = "lib.del.\(entry.id)"
                ctx.addRect(rowRect, radiusPt: 10, fill: (input.hoveredID == loadID) ? pal.surfaceElevated : pal.surfaceSubtle, border: pal.border, borderWidthPt: 0.6, clipPt: listClip, layer: .glassChrome)
                ctx.drawText(entry.title, xPt: Float(rowRect.minX + 10), yPt: Float(rowRect.minY + 8), role: .semibold, sizePt: 12, color: pal.textPrimary, maxWidthPt: innerW - 42, clipPt: listClip, layer: .glassChrome)
                ctx.drawText("\(entry.module) · #\(entry.seed) · \(entry.style)", xPt: Float(rowRect.minX + 10), yPt: Float(rowRect.minY + 26), role: .mono, sizePt: 10, color: pal.textSecondary, maxWidthPt: innerW - 42, clipPt: listClip, layer: .glassChrome)
                ctx.registerHit(HitRegion(id: loadID, rectPt: CGRect(x: rowRect.minX, y: rowRect.minY, width: innerW - 32, height: rowRect.height), clipRectPt: listClip, zOrder: 330, role: .button, label: entry.title, cursor: .pointingHand))
                ButtonAtom.draw(into: ctx, id: delID, title: "", symbol: "trash", variant: .ghost, rectPt: CGRect(x: rowRect.maxX - 30, y: rowRect.midY - 13, width: 26, height: 26), isHovered: input.hoveredID == delID, isPressed: input.pressedID == delID, clipPt: listClip, layer: .glassChrome, zOrder: 335)
            }
            y += 54
        }
        libraryMaxScrollY = max(0, (y + libraryScrollY) - topH - listClip.height + 10)
    }

    internal func drawPluginsDrawer(ctx: RenderContext, input: ZeroKitFrameInput) {
        let visW = CGFloat(max(0, pluginsWidthSpring.value))
        guard visW > 8 else { lastPluginsRect = .zero; return }

        let pal = ctx.palette
        let expandedW: CGFloat = 280
        let margin: CGFloat = 14
        let topY: CGFloat = 68
        let panelRect = CGRect(x: input.viewportPt.width - margin - visW, y: topY, width: expandedW, height: max(200, input.viewportPt.height - topY - margin))
        lastPluginsRect = panelRect
        let opacity = Float(min(1.0, visW / (expandedW * 0.45)))

        ctx.addSoftShadow(panelRect, radiusPt: 18, sigmaPt: 18, offsetYPt: 8, color: SIMD4(0, 0, 0, ctx.palette.isLight ? 0.14 : 0.36), opacity: opacity, layer: .glassChrome)
        ctx.addAppleWindowMaterial(panelRect, radiusPt: 18, variant: .sidebarGlass, border: pal.glassBorder, borderWidthPt: 0.75, opacity: opacity, layer: .glassChrome)

        let padX: CGFloat = 14
        let innerW = panelRect.width - padX * 2
        let x = panelRect.minX + padX
        var y = panelRect.minY + 14
        ctx.drawText(store.localized("插件管理", "Plugins", "プラグイン"), xPt: Float(x), yPt: Float(y), role: .semibold, sizePt: 13.5, color: pal.textPrimary, clipPt: panelRect, layer: .glassChrome)
        y += 28

        for p in (store.catalog?.pluginInfos ?? []) where !p.dev {
            let r = CGRect(x: x, y: y, width: innerW, height: 58)
            ctx.addRect(r, radiusPt: 10, fill: pal.surfaceSubtle, border: pal.border, borderWidthPt: 0.6, clipPt: panelRect, layer: .glassChrome)
            ctx.drawText(p.required ? "\(p.name) 🔒" : p.name, xPt: Float(r.minX + 10), yPt: Float(r.minY + 8), role: .semibold, sizePt: 12, color: pal.textPrimary, maxWidthPt: innerW - 70, clipPt: panelRect, layer: .glassChrome)
            ctx.drawText(p.desc, xPt: Float(r.minX + 10), yPt: Float(r.minY + 26), role: .regular, sizePt: 10.5, color: pal.textSecondary, maxWidthPt: innerW - 70, clipPt: panelRect, layer: .glassChrome)
            ButtonAtom.draw(into: ctx, id: "plug.\(p.id)", title: p.enabled ? store.localized("开", "On", "ON") : store.localized("关", "Off", "OFF"), variant: p.enabled ? .primary : .secondary, rectPt: CGRect(x: r.maxX - 52, y: r.midY - 13, width: 44, height: 26), isHovered: input.hoveredID == "plug.\(p.id)", isPressed: input.pressedID == "plug.\(p.id)", isDisabled: p.required, clipPt: panelRect, layer: .glassChrome, zOrder: 330)
            y += 64
        }
    }

    // MARK: - Shared Inspector Building Blocks

    internal func drawRenameRow(ctx: RenderContext, input: ZeroKitFrameInput, deleteID: String, x: CGFloat, y: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let tfW = width - 92
        let tfR = CGRect(x: x, y: y, width: tfW, height: 26)
        let lay = TextInputAtom.draw(into: ctx, id: "tf.rename", editor: renameEditor, placeholder: store.localized("输入新名称…", "Rename…", "名称変更…"), rectPt: tfR, multiline: false, fontSizePt: 11.5, isFocused: focusedTextFieldID == "tf.rename", isHovered: input.hoveredID == "tf.rename", clipPt: clipPt, layer: .glassChrome, zOrder: 325)
        textInputContexts["tf.rename"] = ActiveTextInputContext(id: "tf.rename", rectPt: tfR, layout: lay, multiline: false)
        ButtonAtom.draw(into: ctx, id: "btn.renameApply", title: store.localized("改名", "Set", "変更"), variant: .primary, rectPt: CGRect(x: tfR.maxX + 4, y: y, width: 44, height: 26), isHovered: input.hoveredID == "btn.renameApply", isPressed: input.pressedID == "btn.renameApply", clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        ButtonAtom.draw(into: ctx, id: deleteID, title: "", symbol: "trash", variant: .secondary, rectPt: CGRect(x: x + width - 40, y: y, width: 40, height: 26), isHovered: input.hoveredID == deleteID, isPressed: input.pressedID == deleteID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        return y + 32
    }

    internal func drawStepperRow(ctx: RenderContext, input: ZeroKitFrameInput, label: String, valueText: String, decID: String, incID: String, x: CGFloat, y: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        let rowR = CGRect(x: x, y: y, width: width, height: 28)
        ctx.drawText(label, xPt: Float(rowR.minX + 2), yPt: Float(rowR.midY - 6), role: .regular, sizePt: 12, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
        ButtonAtom.draw(into: ctx, id: decID, title: "−", variant: .secondary, rectPt: CGRect(x: rowR.maxX - 88, y: rowR.minY + 2, width: 26, height: 24), isHovered: input.hoveredID == decID, isPressed: input.pressedID == decID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        let vw = ctx.measureWidth(valueText, role: .mono, sizePt: 11.5)
        ctx.drawText(valueText, xPt: Float(rowR.maxX - 45 - vw * 0.5), yPt: Float(rowR.midY - 6), role: .mono, sizePt: 11.5, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
        ButtonAtom.draw(into: ctx, id: incID, title: "+", variant: .secondary, rectPt: CGRect(x: rowR.maxX - 28, y: rowR.minY + 2, width: 26, height: 24), isHovered: input.hoveredID == incID, isPressed: input.pressedID == incID, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        return y + 32
    }

    internal func drawOptionPills(ctx: RenderContext, input: ZeroKitFrameInput, prefix: String, options: [NamedOption], selectedID: String, cols: Int, x: CGFloat, y: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        guard !options.isEmpty else { return y }
        let gap: CGFloat = 5
        let cellW = (width - gap * CGFloat(cols - 1)) / CGFloat(cols)
        let cellH: CGFloat = 25
        for (idx, opt) in options.enumerated() {
            let r = CGRect(x: x + CGFloat(idx % cols) * (cellW + gap), y: y + CGFloat(idx / cols) * (cellH + gap), width: cellW, height: cellH)
            let bid = "\(prefix)\(opt.id)"
            ButtonAtom.draw(into: ctx, id: bid, title: opt.name, variant: (selectedID == opt.id) ? .primary : .secondary, rectPt: r, isHovered: input.hoveredID == bid, isPressed: input.pressedID == bid, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        }
        let rows = max(1, (options.count + cols - 1) / cols)
        return y + CGFloat(rows) * (cellH + gap) + 6
    }

    internal func drawStatCard(ctx: RenderContext, rows: [(String, String)], x: CGFloat, y: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let pal = ctx.palette
        let cardH = CGFloat(rows.count) * 22 + 16
        let cardRect = CGRect(x: x, y: y, width: width, height: cardH)
        ctx.addRect(cardRect, radiusPt: 11, fill: pal.surfaceSubtle, border: pal.border, borderWidthPt: 0.6, clipPt: clipPt, layer: .glassChrome)
        var ry = cardRect.minY + 10
        for (k, v) in rows {
            ctx.drawText(k, xPt: Float(cardRect.minX + 10), yPt: Float(ry), role: .regular, sizePt: 11.5, color: pal.textSecondary, clipPt: clipPt, layer: .glassChrome)
            let vw = ctx.measureWidth(v, role: .mono, sizePt: 11.5)
            ctx.drawText(v, xPt: Float(cardRect.maxX - 10 - vw), yPt: Float(ry), role: .mono, sizePt: 11.5, color: pal.textPrimary, clipPt: clipPt, layer: .glassChrome)
            ry += 22
        }
        return y + cardH + 10
    }

    internal func drawCultureGrid(ctx: RenderContext, input: ZeroKitFrameInput, selected: String, x: CGFloat, y: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let cults = store.catalog?.cultures ?? []
        return drawOptionPills(ctx: ctx, input: input, prefix: "culture.", options: cults, selectedID: selected, cols: 2, x: x, y: y, width: width, clipPt: clipPt)
    }

    internal func drawSettleThemeGrid(ctx: RenderContext, input: ZeroKitFrameInput, selected: String, x: CGFloat, y: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let themes = store.catalog?.settleThemes ?? []
        let cols = 2; let gap: CGFloat = 5
        let tW = (width - gap) / 2.0; let tH: CGFloat = 28
        for (idx, th) in themes.enumerated() {
            let r = CGRect(x: x + CGFloat(idx % cols) * (tW + gap), y: y + CGFloat(idx / cols) * (tH + gap), width: tW, height: tH)
            drawStyleTile(ctx: ctx, id: "stheme.\(th.id)", name: th.name, paperRGB: th.paperRGB, rect: r, isSelected: selected == th.id, isHovered: input.hoveredID == "stheme.\(th.id)", isFocused: input.focusedID == "stheme.\(th.id)", clipPt: clipPt)
        }
        return y + CGFloat(max(1, (themes.count + 1) / 2)) * (tH + gap) + 8
    }

    internal func drawSectionHeader(_ ctx: RenderContext, title: String, x: CGFloat, y: CGFloat, clipPt: CGRect) -> CGFloat {
        ctx.drawText(title, xPt: Float(x + 2), yPt: Float(y), role: .semibold, sizePt: 11, color: ctx.palette.textSecondary, clipPt: clipPt, layer: .glassChrome)
        return y + 17
    }

    internal func drawStyleTile(ctx: RenderContext, id: String, name: String, paperRGB: SIMD3<Float>, rect: CGRect, isSelected: Bool, isHovered: Bool, isFocused: Bool, clipPt: CGRect) {
        let pal = ctx.palette
        let fill = isSelected ? SIMD4<Float>(pal.accent.x, pal.accent.y, pal.accent.z, ctx.palette.isLight ? 0.18 : 0.28) : (isHovered ? pal.surfaceElevated : pal.surfaceSubtle)
        ctx.addRect(rect, radiusPt: 9, fill: fill, border: isSelected ? pal.accent : pal.border, borderWidthPt: isSelected ? 1.4 : 0.6, clipPt: clipPt, layer: .glassChrome)
        let dotRect = CGRect(x: rect.minX + 6, y: rect.midY - 5, width: 10, height: 10)
        ctx.addRect(dotRect, radiusPt: 5, fill: SIMD4<Float>(paperRGB.x, paperRGB.y, paperRGB.z, 1.0), border: SIMD4<Float>(0, 0, 0, 0.25), borderWidthPt: 0.5, clipPt: clipPt, layer: .glassChrome)
        let textX = dotRect.maxX + 5
        ctx.drawText(name, xPt: Float(textX), yPt: Float(rect.midY - 6), role: isSelected ? .semibold : .medium, sizePt: 11, color: isSelected ? pal.textPrimary : pal.textSecondary, maxWidthPt: max(12, rect.maxX - textX - 4), clipPt: clipPt, layer: .glassChrome)
        ctx.registerHit(HitRegion(id: id, rectPt: rect, clipRectPt: clipPt, zOrder: 320, role: .radioButton, label: name, isSelected: isSelected, isFocused: isFocused, cursor: .pointingHand))
    }

    internal func drawSliderRow(ctx: RenderContext, input: ZeroKitFrameInput, behavior: SliderBehavior, label: String, valueText: String, x: CGFloat, y: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let trackRect = SliderAtom.draw(into: ctx, behavior: behavior, label: label, rectPt: CGRect(x: x, y: y, width: width, height: 34), valueText: valueText, state: controls, isFocused: input.focusedID == behavior.id, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        sliderTracks[behavior.id] = trackRect
        return y + 38
    }

    internal func drawToggleRow(ctx: RenderContext, input: ZeroKitFrameInput, id: String, label: String, isOn: Bool, x: CGFloat, y: CGFloat, width: CGFloat, clipPt: CGRect) -> CGFloat {
        let p = controls.spring(id: "sp.\(id)", target: isOn ? 1 : 0, reduceMotion: ctx.reduceMotion)
        ToggleAtom.drawSwitch(into: ctx, behavior: ToggleBehavior(id: id, isOn: isOn), label: label, rectPt: CGRect(x: x, y: y, width: width, height: 26), springProgress: p, state: controls, isFocused: input.focusedID == id, clipPt: clipPt, layer: .glassChrome, zOrder: 320)
        return y + 30
    }

    internal func localizedAreaKind(_ kind: String) -> String {
        switch kind {
        case "continent": return store.localized("大陆", "Cont", "大陸")
        case "island": return store.localized("岛屿", "Isl", "島")
        case "ocean": return store.localized("大洋", "Ocean", "大洋")
        case "sea": return store.localized("海", "Sea", "海")
        case "bay": return store.localized("湾", "Bay", "湾")
        case "lake": return store.localized("湖", "Lake", "湖")
        case "range": return store.localized("山脉", "Range", "山脈")
        case "basin": return store.localized("盆地", "Basin", "盆地")
        case "desert": return store.localized("沙漠", "Desert", "砂漠")
        case "forest": return store.localized("森林", "Forest", "森林")
        default: return kind
        }
    }

    internal func parseHexColor(_ hex: String) -> SIMD3<Float> {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard clean.count == 6, let v = UInt32(clean, radix: 16) else { return SIMD3<Float>(0.55, 0.55, 0.55) }
        return SIMD3<Float>(Float((v >> 16) & 255) / 255.0, Float((v >> 8) & 255) / 255.0, Float(v & 255) / 255.0)
    }
}

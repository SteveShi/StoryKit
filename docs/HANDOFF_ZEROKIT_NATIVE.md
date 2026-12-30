# StoryKit 原生架构（ZeroKit + Metal + Cartographer 无头内核）开发交接文档

- **当前分支**：`feat/zerokit-native`（基于 `main`；`web/cartographer` 上游 submodule 保持 0 改动；同级 `../ZeroKit` 含 2 个增量接口改动）
- **当前阶段**：**方案 A · P1.5（触摸板自然滚动 + 2D 自由漫游 + 全量 2D 功能与实时专题编辑对齐）已完成并通过验收，待进入 P2**
- **本地依赖**：同级目录 `../ZeroKit`（SwiftPM 本地包，引入 `ZeroKitCore`、`ZeroKitMac`、`ZeroKitRecipes`）
- **编译环境**：macOS 14.0+ / Swift 6.0+（`SWIFT_STRICT_CONCURRENCY: complete`）/ XcodeGen / Node + Vite 8（复用 `web/cartographer/node_modules`）

---

## 1. 架构总览

应用已彻底移除 `WKWebView`、`Vue` 与 `Three.js` 依赖，采用三层单进程原生架构：

```text
Cartographer Pure TS Kernel (1.3 MB / 165 modules IIFE, zero DOM/Three.js)
        │  Apple JavaScriptCore (独立后台 JSVirtualMachine + FTL JIT)
        │  ① 零拷贝 TypedArray 指针 (JSObjectGetTypedArrayBytesPtr) → 地形/气候/大洲场缓冲
        │  ② 紧凑二进制 DisplayList 指令流 (4 种 Opcode) → 流式光栅化
        ▼
Native Swift + Metal 渲染层 (MapMetalRenderer + VectorDisplayListRasterizer)
        │  ① ZeroKitComputeKernel (storykitTerrainReliefKernel) <1 ms 晕渲/雕刻 + 7 种编辑专题底图
        │  ② CoreGraphics + CoreText 单遍二进制流式光栅化 → 共享 MTLTexture
        │  ③ ZeroKitShaderEffect 注入 ZeroKitCanvasView.renderHooks.preGlass
        ▼
ZeroKit 1-NSView Direct-to-Metal UI (StoryKitSceneController + StoryKitPageAdapter)
        └─ 共享 6-mip Liquid Glass 模糊金字塔折射底层实时地图，真 2D 自由漫游 + NSTextInputClient，0 Hz 闲置停帧
```

---

## 2. 已落地模块与文件清单

### 2.1 无头内核打包脚本（不侵入 `web/cartographer`）
- `Scripts/kernel-entry.ts`：无头内核统一入口与精简 JSC 垫片（`performance.now`、`ImageData`、`TextDecoder`、`fetch/Response/DecompressionStream` 代理至原生 `libz`、`document.createElement('canvas')` 测宽代理至 CoreText、纯 JS Base64 编解码）。暴露 `globalThis.StoryKitKernel`（P1.5 已全量覆盖 2D 功能）：
  - 全局：`init` / `setLang` / `setFontPreset` / `getNamingChoicesJSON` / `getCatalogJSON`（9 纸图风格、8 聚落主题、5 文明、世界观、命名风格、字体方案、聚落功效/街网/形制/要素清单/区划图例、插件启停状态）
  - 世界：`prepareEarth` / `generateWorldJSON`（含 `editableLabels`、完整城市列表、人文摘要与地质统计）/ `buildWorldDisplayListBinary`（含 `hachures`/`includeFurniture` 图框装饰/`political: realms|cultures`/`areas`）/ `exportWorldSVG` / 气候笔刷（`applyClimateBrushJSON`/`clearClimateEdits`）/ 大洲（`autoContinentsJSON`/复用上游 `floodLand` 的 `applyContinentBrushJSON`/`renameContinentJSON`/`deleteContinentJSON`）/ 地理区域（`get/reset/add/update/deleteWorldAreaJSON`）/ 自定义地点（`add/rename/delete/movePlaceJSON`）/ 定稿地形（`freezeWorldTerrainJSON`）/ 草图规划（`init/paint/clearWorldSketchJSON`）/ 一键清空编辑（`clearAllWorldEditsJSON`）/ 悬停探针（`probeWorldJSON`）/ 城镇卡片与继承（`placeCardJSON`）/ 完整编辑序列化（`export/importWorldEditsJSON`）
  - 聚落：`generateSettlementJSON`（含全部生成参数、要素计数、区划统计、职业分布、默认区域）/ `initSettlementHistoryJSON` / `seekSettlementHistoryJSON` / `probeSettlementJSON` / `reset/add/update/deleteSettlementRegionJSON` / `buildSettlementDisplayListBinary`（修复 `view: 'map'|'zoning'`、`contours`、`ornaments`、`hidden`、`regions`）/ `exportSettlementSVG`
  - 生长：`initGrowJSON`（含 `flat` 空白平地与中文化用房/道路统计）/ `stepGrowJSON` / `rushGrowToHorizonJSON` / `setGrowHorizonJSON` / 手动绘制（`growAddRoadJSON`/`growPlaceAtJSON`/`growPaintTerrainJSON`/`growSelectAtJSON`/`growRemoveLotJSON`/`growRemoveRoadJSON`/`growRemoveAtJSON`）/ 快照序列化（`growExportStateJSON`/`growImportStateJSON`）/ `buildGrowDisplayListBinary` / `exportGrowSVG`
  - `releaseTransientBuffers` / `releaseCaches`
- `Scripts/build-kernel.mjs`：直接调用 `web/cartographer/node_modules` 中的 Vite 8 构建单文件 IIFE 至 `StoryKit/Resources/kernel/cartographer-kernel.js`（165 模块 / 1306.8 KB，完全 tree-shake 掉 `three` 与 `aerial/`）。

### 2.2 原生内核桥接与持久化
- `StoryKit/Models/KernelModels.swift`：全部 `Codable, Sendable` 模型，涵盖基础参数与 P1.5 全量模型（`WorldLabelModel`、`EditorBaseView`、`WorldInspectorTab`/`WorldCanvasMode`/`WorldBrushTool`、`SettlementInspectorTab`、`GrowInspectorTab`/`GrowTool`、`PluginInfoModel`、`FeatureDefModel`、`LandUseDefModel`、`WorldHumanSummary`、`WorldContinentInfo`、`WorldAreaModel`、`ProbeCardModel`、`PlaceCardModel`、`SettlementLandUseStat`/`SettlementPeopleStat`/`SettlementRegionModel`/`SettlementHistoryInfo`、`GrowUseStat`/`GrowRoadStat`/`GrowSelectionModel`/`GrowActionResult`/`ContinentBrushResult`）；`WorldFieldData` 新增 `temperature`/`precipitation` 场；`StoryKitProjectDocument` 新增 `worldEditsJSON`/`growStateJSON`/`disabledPlugins`。
- `StoryKit/Kernel/CartographerKernel.swift`：
  - 独占后台串行队列 `com.steveshi.storykit.kernel` 与单个 `JSVirtualMachine`；
  - 注入原生 CoreText 测宽（`__storykitMeasureText`）、UTF-8 解码（`__storykitDecodeUTF8`）与 `libz` gzip 解压（`__storykitLoadPublicGz`，读取 `StoryKit/Resources/earth/15m/grid.bin` 与 `features.bin`）；
  - 提供全套 P1.5 异步 Swift 桥接方法、`reconfigurePlugins(disabledIDs:language:)` 与 `extractWorldRegionsBuffer()`；
  - 每次生成/光栅化结束均在 `autoreleasepool` 外执行 `releaseTransientBuffers()` + `JSGarbageCollect` + `malloc_zone_pressure_relief(nil, 0)`。
- `StoryKit/Kernel/NativeLibraryStore.swift`：原生世界库持久化至 `~/Library/Application Support/StoryKit/Library/index.json`（替代浏览器 IndexedDB）。

### 2.3 Metal GPU 与矢量光栅化管线
- `StoryKit/Metal/VectorDisplayListRasterizer.swift`：直接消费二进制指令流（`UnsafeRawBufferPointer` + `[String]`），无 `JSONSerialization` 与中间 AST。支持完整 SVG 路径（含椭圆弧 `A`）、嵌套裁剪链、仿射矩阵、CoreText 描边/填充文字与 `CGImage` PNG 导出。
  - **二进制指令协议（小端序）**：
    - `1 = DEFINE_CLIP`：`u32 id, u32 dIdx, u8 evenOdd, i32 within, u8 hasMat, [6*f32]`
    - `2 = BEGIN_SEGMENT`：`u8 isMap, u8 isFurniture`
    - `3 = DRAW_PATH`：`u32 dIdx, f32 opacity, u8 flags(1:fill|2:evenOdd|4:stroke|8:mat), u32 fillRGBA, u32 strokeRGBA, f32 strokeW, u8 cap, u8 join, i32 clipId, u8 dashCount, [f32...], [6*f32]`
    - `4 = DRAW_TEXT`：`u32 textIdx, u32 fontIdx, f32 x, f32 y, f32 opacity, u8 align, u8 base, u8 flags(1:fill|2:stroke|4:mat), u32 fillRGBA, u32 strokeRGBA, f32 strokeW, [6*f32]`
- `StoryKit/Metal/MapMetalRenderer.swift`：
  - `storykitTerrainReliefKernel`（`ZeroKitComputeKernel`）：读取零拷贝 `elevation`/`water`/`biome`/`coastDist`/`realm`/`editDelta`/`temperature`/`precipitation`/`tempDelta`/`rainDelta`/`region` 统一内存缓冲，在 GPU 上按 9 种纸图风格实时计算 Imhof 晕渲、水深涟漪、海拔等高线、政区着色与纸纹；同时精确移植 Cartographer 编辑视图的 **7 种专题底图**（`editorThematicMode 0..6`：纸图、海拔 `ELEV_RAMP`+等高线、气温 `TEMP_RAMP`+等温线、降水 `RAIN_RAMP`、生物群系、大洲 `REGION_COLORS`、陆海草图遮罩）。
  - `storykitMapViewportFragment`（`ZeroKitShaderEffect`，挂接于 `renderHooks.preGlass`）：渲染工作室点阵底板、纸面投影、GPU 地形与矢量叠加层合成（编辑专题模式按 `hideVectorOverlay` 自动切换为纯 GPU 专题图）、以及实时笔刷预览圆环。
  - 提供 `updateLiveClimateDelta`、`updateLiveRegions` 120 Hz 实时 GPU 预览更新，以及双向坐标投影（`worldGridToScreen`、`screenPointToMapMeters`、`mapMetersToScreen`）。

### 2.4 ZeroKit 界面与宿主工程（P1.5 模块化全量 2D 交互）
- `StoryKit/Scene/StoryKitState.swift` + `StoryKit/Scene/StoryKitState+P15.swift`：中央状态管理（异步生成取消令牌、三模块切换、世界 5-Tab / 气候与大洲笔刷实时 GPU 预览 / 地理区域 / 草图 / 定稿 / 探针 / PlaceCard 进聚落 / 标注拖拽 / Undo-Redo、聚落 5-Tab / 要素计数 / 成长时间轴 / 区域编辑 / 探针、生长 2-Tab / 手绘工具 / 播放倍速 / Undo-Redo、插件重载、`.storykit` 含完整编辑持久化、`--mode world_nature|world_human|world_appearance` 无头切页钩子）。
- `StoryKit/Scene/StoryKitSceneController.swift` + `StoryKitInspectors.swift` + `StoryKitOverlays.swift` + `StoryKitPageAdapter.swift`：
  - 接入 `ZeroKitCanvasView.allowsFree2DScroll = true` 与 `handleFreeScroll`，修复 macOS 自然滚动方向并实现真 2D 双指自由平移；
  - 通过 `StoryKitPageAdapter` 接入原生 `NSTextInputClient`（CJK IME 种子输入、城镇搜索、区域/大洲/标注改名）；
  - 顶部工具栏包含世界名、显式 `种子` 标签与 `tf.seed` 输入框、种子回退/编辑撤销/重做/随机/PNG/SVG/世界库/插件/中英切换；
  - 编辑模式下侧边栏顶部渲染**强调色高亮「实时编辑工作台」置顶卡片**（统一 3 行快捷工具栏、7 种专题底图切换、笔刷大小/强度滑块、标注拖拽开关、撤销/重做/清编辑与选中标注检查器），画布侧同步叠加 **AABB 避让 + 地图框严格裁剪的可拖拽地名标注胶囊** 与底部专题色带图例条；
  - 完整对齐 Cartographer 的世界 5-Tab（地形/自然/人文/外观/统计）、聚落 5-Tab（生成/要素/风格/区域/统计）、生长 2-Tab（属性/地图）、模式胶囊（`纸图/区域/编辑`、`地图/区域` + `返回世界`）、悬停探针 HUD、PlaceCard、多边形顶点拖拽、聚落时间轴、生长手绘工具栏、可滚世界库与插件抽屉。
- `StoryKit/App/StoryKitApp.swift`、`StoryKit/Views/ContentView.swift`、`StoryKit/App/AppCommands.swift`、`StoryKit/Views/SettingsView.swift`：原生 macOS 宿主、菜单、`Settings` 实时联动与 `--agent-inspect` 入口（`WhatsNewSheetView` 保持在 Help 菜单）。
- `StoryKit/StoryKit.entitlements` & `project.yml`：开启 `com.apple.security.cs.allow-jit`（Hardened Runtime 下 JSC FTL JIT 必需）与 `libz.tbd`；排除旧 `Resources/web`、`Bridge/` 与 `StoryKitWebView.swift`（保留在仓库未删，待最终切换合并时统一清理）。

### 2.5 本地 `../ZeroKit` 增量适配
- `../ZeroKit/Sources/ZeroKitMac/ZeroKitPageController.swift`：协议、默认实现与 `ZeroKitMacSceneControllerAdapter` 新增 `handleFreeScroll(deltaX:deltaY:phase:momentumPhase:isPrecise:viewportPt:)`。
- `../ZeroKit/Sources/ZeroKitMac/ZeroKitCanvasView.swift`：新增 `public var allowsFree2DScroll: Bool = false`，开启后绕过单轴锁定并同时转发 `(dx, dy)` 至 `handleFreeScroll`。

---

## 3. 实测验收基线

Release 构建产物：`/tmp/StoryKitDerivedData/Build/Products/Release/StoryKit.app`（整包 **13 MB** = 9.2 MB 二进制 + 1.3 MB 内核（165 模块 / 1306.8 KB）+ 1.9 MB 地球 15′ 数据 + 0.5 MB 图标与资源）。

P1.5 完整合入并完成视觉自检后，无头 Metal 自动化回归覆盖 5 种视图模式（`world` / `world_nature` / `earth` / `settlement` / `grow`）及交互点击链路（`grp.wmode_edit` 切编辑工作台、`grp.cbrush_warm` 切气温专题底图），**全部通过 5/5 ZeroKit 不变量（`allPassed: true`、`failures: 0`，CPU 帧编码 `0.14–0.61 ms`）**，截图核验无截断、无重叠、编辑标注严格裁剪在地图框内。

下表保留核心渲染管线的物理内存基线（`phys_footprint`）：

| 场景 | 实测物理内存 (`phys_footprint`) | CPU 帧编码 | ZeroKit 不变量 |
| --- | ---: | ---: | :---: |
| 启动空载基线（ZeroKit + Metal UI） | **37 MB** | — | — |
| 世界地图（`--mode world`, 512×320） | **221 MB** | 0.14–0.61 ms | 5/5 通过 |
| 真实地球（`--mode earth`, 768×303, 1507 河） | **351 MB** | 0.15 ms | 5/5 通过 |
| 聚落地图（`--mode settlement`, 4000 人） | **191 MB** | 0.15 ms | 5/5 通过 |
| 村落生长（`--mode grow`, 57 步） | **202 MB** | 0.17 ms | 5/5 通过 |

---

## 4. 常用构建与验收命令

```bash
# 1. 重新打包 Cartographer 无头内核（改动 Scripts/kernel-entry.ts 或同步上游后执行）
node Scripts/build-kernel.mjs

# 2. 改动 project.yml 或增删 Swift 文件后重新生成 Xcode 工程
xcodegen generate

# 3. 编译 Release 版
xcodebuild -project StoryKit.xcodeproj -scheme StoryKit -configuration Release \
  -derivedDataPath /tmp/StoryKitDerivedData CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO build

# 4. 多模式无头 Metal 截屏 + 交互点击 + 不变量自动化验收
APP=/tmp/StoryKitDerivedData/Build/Products/Release/StoryKit.app/Contents/MacOS/StoryKit
"$APP" --agent-inspect --mode world        --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-world.png
"$APP" --agent-inspect --mode world_nature --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-world-nature.png
"$APP" --agent-inspect --mode earth        --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-earth.png
"$APP" --agent-inspect --mode settlement   --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-settlement.png
"$APP" --agent-inspect --mode grow         --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-grow.png

# 5. 实时编辑工作台 + 专题底图交互回归
"$APP" --agent-inspect --mode world --size 1280x800 --scale 2 --dark --assert-invariants \
  --actions '[{"op":"click","id":"grp.wmode_edit"},{"op":"step","frames":4}]' \
  --screenshot /tmp/storykit-edit.png
"$APP" --agent-inspect --mode world --size 1280x800 --scale 2 --dark --assert-invariants \
  --actions '[{"op":"click","id":"grp.wmode_edit"},{"op":"step","frames":3},{"op":"click","id":"grp.cbrush_warm"},{"op":"step","frames":4}]' \
  --screenshot /tmp/storykit-edit-temp.png
```

---

## 5. 已踩坑与开发约束（接力必读）

1. **Hardened Runtime 必须带 `com.apple.security.cs.allow-jit`**：缺少该 entitlement 时 `JavaScriptCore` 会退化到 LLInt 解释器，世界生成慢 ~20×。
2. **`ChoiceGroupBehavior` 的 `hitID` 格式是下划线 `_`**：例如 `groupID: "grp.module"` + `item.id: "world"` 生成的 action ID 为 `grp.module_world`（不是冒号 `:`）。
3. **Cartographer 类型与接口契约易混点**：
   - `CultureDef` 名称字段是 `name`（不是 `label`）；
   - `Realm` 面积字段是 `area`（不是 `cells`）；
   - `Settlement` 人口字段是 `stats.population`（不是顶层 `population`）；
   - `World` 城市列表在 `world.labels.filter(l => l.kind === 'city' || l.kind === 'capital')`（没有 `world.cities`）；
   - `SettleOpts` 区划视图开关为 `view: 'map' | 'zoning'`（不是 `zoning: boolean`）；
   - `PoliticalMode` 为 `'realms' | 'cultures'`（复数 `'realms'`）；
   - `gen/polity.ts` 导出的是 `realmPolity`（不是 `polityAt`）；
   - 装饰图框开关通过 `encodeDisplayListBinary` 的 `includeFurniture` 控制，切勿把带浏览器外框的 `buildAtlasChrome` 合并进 `buildAtlasVector`。
4. **ZeroKit `scrollWheel` 符号约定与 2D 自由漫游**：`ZeroKitCanvasView.scrollWheel` 已把 `NSEvent.scrollingDeltaX/Y` 取反到滚动偏移空间（`+deltaY` = 向下滚 / 内容上移）。因此 `StoryKitSceneController.handleScroll` 须按 `sidebarScrollY + deltaY`、`camera.pan(-dx, -dy)`、`deltaY < 0` 放大处理，并保持 `canvas.allowsFree2DScroll = true`。
5. **所有浮动 UI 必须登记进 `isPointInChrome(_:)`**：位于顶栏（`y <= 64`）与侧栏之外的任意可点 `HitRegion`（如模式切换胶囊 `lastModePillRect`、底部时间轴/工具栏 `lastBottomBarRect`、城镇卡片 `lastPlaceCardRect`）必须加入 `isPointInChrome(_:)`，否则 `handlePointerDown` 会把点击当作画布拖拽吞掉。
6. **原生 CJK 输入法必须通过 `StoryKitPageAdapter` 桥接**：不要回退到默认的 `ZeroKitMacSceneControllerAdapter`，否则会丢失 `NSTextInputClient` 组合输入与 `handleFreeScroll` 回调。
7. **无头 JSC 无 Web API `btoa`/`atob`**：编辑状态导出/导入的 Base64 编解码在 `Scripts/kernel-entry.ts` 中使用纯 JS `bytesToB64`/`b64ToBytes`，切勿直接调用 `btoa`。
8. **ZeroKit `AppleWindowMaterialVariant`**：只有 `.sidebarGlass` / `.windowBackground` / `.underWindowBackground` / `.menuBarProgressiveScrim`；浮动胶囊工具栏使用 `ctx.addLiquidGlass(...)`。
9. **无头模式防竞态**：`--agent-inspect` 调用 `attachMetal(..., autoBoot: false)`，避免异步 `startInitialBoot()` 与 `runHeadlessBootstrapSync(modeArg:)` 竞争。
10. **严禁修改 `web/cartographer` submodule**：所有内核适配与裁剪均在 `Scripts/kernel-entry.ts` 和 `Scripts/build-kernel.mjs` 内完成，保证后续可继续同步上游更新。

---

## 6. 下一阶段待办路线（P2 → P3 → 收尾）

### P2：Metal 原生 3D 聚落沙盘（`town3d`）+ 3D 全息视图（`holo`）
1. **内核扩展**：在 `Scripts/kernel-entry.ts` 引入 `packs/town3d`（注意仅保留纯数据套件，避免拉入 `three`）与 `render/town3d/{massing,mesh}.ts`，暴露 `buildTown3DBuffers()` 直接输出 `pos`/`nrm`/`col`/`uv`/`ids` TypedArray（零拷贝传 Swift，并在 Swift 侧做索引化与半精度压缩，将单城顶点显存降至约 1/4）。
2. **Metal 3D 渲染器**：新增 `StoryKit/Metal/Town3DMetalRenderer.swift`，在 `preGlass` Hook 内创建深度缓冲与 MSAA/单采样渲染目标（切回 2D 立即释放并标 `.volatile`），用 MSL 移植 `buildingShader.ts`、`treeShader.ts`、`ground.ts` 及 3 种画风（写实/彩绘/线稿），实现轨道相机 `CameraRig`（旋转/俯仰/缩放/双击飞行）。
3. **全息视图（`holo`）**：基于现有 `WorldFieldData` 地形场，用 Metal 3D 网格 + 全息等高线/国界发光着色器在 `preGlass` 渲染，切换成本极低。

### P3：Metal 原生 3D 世界鸟瞰沙盘（`aerial`）
1. 移植 `render/aerial/` 核心管线至 MSL：高度图位移地形网格 + 昼夜天光（`daylight.ts`）+ 软阴影（按画质控制 Shadow Map 上限 ≤2048/4096，切离 3D 立即释放）+ 大气散射/水体反射 + 实例化微缩城镇/树林（`miniatures.ts`）。
2. 仅按需实现高性价比后期（雾效、色调映射、轻量级泛光），避免无谓的 8192² 阴影图与多层 HalfFloat MRT 显存膨胀。

### 收尾与清理（合并回 `main` 前）
- 确认全部 2D/3D 功能对齐后，清理旧 WebView 遗留文件（`StoryKit/Bridge/`、`StoryKit/Views/StoryKitWebView.swift`、`StoryKit/Resources/web/`）并更新 `README.md` / `README.zh-CN.md` 与 `WhatsNewSheetView.swift`（v2.0 原生 Metal 架构说明）。
- 可按需补齐：真实地球 5′ 高清按需下载/加载、中国区域图二进制数据（`china/grid.bin` 与 `china/admin.bin`，若在本地生成 `public/china/`）。

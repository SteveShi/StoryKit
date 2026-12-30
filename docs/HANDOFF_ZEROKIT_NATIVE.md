# StoryKit 原生架构（ZeroKit + Metal + Cartographer 无头内核）开发交接文档

- **当前分支**：`feat/zerokit-native`（基于 `main`；`web/cartographer` 上游 submodule 与同级 `../ZeroKit` 均保持 0 改动）
- **当前阶段**：**方案 A · P1.5 + P2 + P3 + P3.5（动态 2D 4 层视口渲染 + 电影级原生 Metal 3D 鸟瞰/全息/聚落沙盘）已全部完成并通过视觉与不变量验收，待合并前收尾清理**
- **本地依赖**：同级目录 `../ZeroKit`（SwiftPM 本地包，已升级至 `v2.0.0+` / `d655663` 纯净上游，引入 `ZeroKitCore`、`ZeroKitMac`、`ZeroKitUI`）
- **编译环境**：macOS 14.0+ / Swift 6.0+（`SWIFT_STRICT_CONCURRENCY: complete`）/ XcodeGen / Node + Vite 8（复用 `web/cartographer/node_modules`）

---

## 1. 架构总览

应用已彻底移除 `WKWebView`、`Vue` 与 `Three.js` 依赖，采用三层单进程原生架构：

```text
Cartographer Pure TS Kernel (1.6 MB / 224 modules IIFE, zero DOM/Three.js)
        │  Apple JavaScriptCore (独立后台 JSVirtualMachine + FTL JIT)
        │  ① 零拷贝 TypedArray 指针 (JSObjectGetTypedArrayBytesPtr) → 地形/气候/大洲/全息/Town3D 网格与植被缓冲
        │  ② 紧凑二进制 DisplayList 指令流 (4 种 Opcode) → 2D 地图 & 3D 地表纹理流式光栅化
        ▼
Native Swift + Metal 渲染层 (MapMetalRenderer + AerialMetalRenderer + HoloMetalRenderer + Town3DMetalRenderer + OrbitCamera3D)
        │  ① ComputeKernel (storykitTerrainReliefKernel) <1 ms 晕渲/雕刻 + 7 种编辑专题底图
        │  ② 原生深度缓冲 Metal 3D 管线（鸟瞰 16 步高度场软阴影/云影/微缩城镇/8 胶片观感 + 全息 4 配色 + 聚落 3 画风/昼夜/14 树种实例化/水面）
        │  ③ CoreGraphics + CoreText 单遍二进制流式光栅化 → 共享 MTLTexture（含 mipmap）
        │  ④ ShaderEffect / 自定义 RenderCommandEncoder 注入 ZeroKitCanvasView.renderHooks.preGlass
        ▼
ZeroKit 1-NSView Direct-to-Metal UI (StoryKitSceneController + StoryKitPageAdapter)
        └─ 共享 6-mip Liquid Glass 模糊金字塔折射底层 2D/3D 实时地图，AppKit 2D/3D 自由漫游 + NSTextInputClient，0 Hz 闲置停帧
```

---

## 2. 已落地模块与文件清单

### 2.1 无头内核打包脚本（不侵入 `web/cartographer`）
- `Scripts/kernel-entry.ts`：无头内核统一入口与精简 JSC 垫片（`performance.now`、`ImageData`、`Path2D`、`DOMMatrix`、`TextDecoder`、`fetch/Response/DecompressionStream` 代理至原生 `libz`、`document.createElement('canvas')` 测宽代理至 CoreText、纯 JS Base64 编解码）及 `BinaryCanvas2D`（直接承接未修改的上游 `DisplayList.render` / `renderLabels` / `buildAtlasChrome` / `buildSettlementChrome` 输出紧凑二进制指令）。暴露 `globalThis.StoryKitKernel`（P1.5 + P3.5 已全量覆盖 2D 功能与动态视口渲染）：
  - 动态 2D 视口重绘（P3.5）：保留当前活跃模块的单一 `DisplayList`；`buildWorldDisplayListBinary` / `buildSettlementDisplayListBinary` / `buildGrowDisplayListBinary` 新增 `viewerMode`（实时画布仅输出无静态图框与标注的基础地图层，PNG 导出传 `viewerMode=false` 保持经典整页排版）；新增 `renderViewportDetailBinary`（视口裁剪 + `fineK` 线宽收细 + `minScale` 细节渐显）与 `renderViewportLabelsAndChromeBinary`（屏幕字号钳制 `LABEL_SHRINK`/`MIN_LABEL_PX` + 渐进次级标注 + `buildAtlasChrome`/`buildSettlementChrome` 实时动态比例尺/经纬刻度/图饰 `keepOut` 避让）。
  - 全局：`init` / `setLang` / `setFontPreset` / `getNamingChoicesJSON` / `getCatalogJSON`（9 纸图风格、8 聚落主题、5 文明、世界观、命名风格、字体方案、聚落功效/街网/形制/要素清单/区划图例、插件启停状态）
  - 世界：`prepareEarth` / `generateWorldJSON`（含 `editableLabels`、完整城市列表、人文摘要与地质统计）/ `buildWorldDisplayListBinary`（含 `hachures`/`includeFurniture` 图框装饰/`political: realms|cultures`/`areas`）/ `exportWorldSVG` / 气候笔刷（`applyClimateBrushJSON`/`clearClimateEdits`）/ 大洲（`autoContinentsJSON`/复用上游 `floodLand` 的 `applyContinentBrushJSON`/`renameContinentJSON`/`deleteContinentJSON`）/ 地理区域（`get/reset/add/update/deleteWorldAreaJSON`）/ 自定义地点（`add/rename/delete/movePlaceJSON`）/ 定稿地形（`freezeWorldTerrainJSON`）/ 草图规划（`init/paint/clearWorldSketchJSON`）/ 一键清空编辑（`clearAllWorldEditsJSON`）/ 悬停探针（`probeWorldJSON`）/ 城镇卡片与继承（`placeCardJSON`）/ 完整编辑序列化（`export/importWorldEditsJSON`）
  - 聚落：`generateSettlementJSON`（含全部生成参数、要素计数、区划统计、职业分布、默认区域）/ `initSettlementHistoryJSON` / `seekSettlementHistoryJSON` / `probeSettlementJSON` / `reset/add/update/deleteSettlementRegionJSON` / `buildSettlementDisplayListBinary`（修复 `view: 'map'|'zoning'`、`contours`、`ornaments`、`hidden`、`regions`）/ `exportSettlementSVG`
  - 生长：`initGrowJSON`（含 `flat` 空白平地与中文化用房/道路统计）/ `stepGrowJSON` / `rushGrowToHorizonJSON` / `setGrowHorizonJSON` / 手动绘制（`growAddRoadJSON`/`growPlaceAtJSON`/`growPaintTerrainJSON`/`growSelectAtJSON`/`growRemoveLotJSON`/`growRemoveRoadJSON`/`growRemoveAtJSON`）/ 快照序列化（`growExportStateJSON`/`growImportStateJSON`）/ `buildGrowDisplayListBinary` / `exportGrowSVG`
  - 3D 几何与场数据（P2/P3.5，零 `three` 依赖）：在 `ensureBoot()` 挂入 `packs/town3d`（全部文明建筑套件），新增 `buildAerialBundleJSON`（直接复用纯 TS 上游 `physicalTexturePixels(world, 2)`、`shoreRelief`、`buildMaterialMask`、`buildDetailMask`、`townKits`、`currentRivers` 与 `world.roads` 供 Metal 电影级鸟瞰管线使用）、`buildHoloFieldsJSON`（调用 `render/holo/fields.ts` 输出高程/海岸模糊/陆块 ID 缓冲与 3D 城市山峰标注）、`buildTown3DJSON`（调用 `render/town3d/massing.ts` 输出建筑体块/城防/桥/码头/地形网格/水面下标/底座边缘/14 树种实例缓冲与街区地标标注）及 `buildTown3DGroundBinary`（调用 `buildGroundVector` 供 Metal 生成带 mipmap 的 3D 地表纹理）
  - `releaseTransientBuffers` / `releaseCaches`（同时清理 `__storykitTown3D`、`__storykitHolo` 与 `__storykitAerial` 临时缓冲）
- `Scripts/build-kernel.mjs`：直接调用 `web/cartographer/node_modules` 中的 Vite 8 构建单文件 IIFE 至 `StoryKit/Resources/kernel/cartographer-kernel.js`（228 模块 / 1623.9 KB，完全 tree-shake 掉 `three`）。

### 2.2 原生内核桥接与持久化
- `StoryKit/Models/KernelModels.swift`：全部 `Codable, Sendable` 模型，涵盖基础参数与 P1.5 全量模型（`WorldLabelModel`、`EditorBaseView`、`WorldInspectorTab`/`WorldCanvasMode`/`WorldBrushTool`、`SettlementInspectorTab`、`GrowInspectorTab`/`GrowTool`、`PluginInfoModel`、`FeatureDefModel`、`LandUseDefModel`、`WorldHumanSummary`、`WorldContinentInfo`、`WorldAreaModel`、`ProbeCardModel`、`PlaceCardModel`、`SettlementLandUseStat`/`SettlementPeopleStat`/`SettlementRegionModel`/`SettlementHistoryInfo`、`GrowUseStat`/`GrowRoadStat`/`GrowSelectionModel`/`GrowActionResult`/`ContinentBrushResult`）；`WorldFieldData` 新增 `temperature`/`precipitation` 场；`StoryKitProjectDocument` 新增 `worldEditsJSON`/`growStateJSON`/`disabledPlugins`。
- `StoryKit/Kernel/CartographerKernel.swift`：
  - 独占后台串行队列 `com.steveshi.storykit.kernel` 与单个 `JSVirtualMachine`；
  - 注入原生 CoreText 测宽（`__storykitMeasureText`）、UTF-8 解码（`__storykitDecodeUTF8`）与 `libz` gzip 解压（`__storykitLoadPublicGz`，读取 `StoryKit/Resources/earth/15m/grid.bin` 与 `features.bin`）；
  - 提供全套 P1.5 异步 Swift 桥接方法、`reconfigurePlugins(disabledIDs:language:)` 与 `extractWorldRegionsBuffer()`；
  - 每次生成/光栅化结束均在 `autoreleasepool` 外执行 `releaseTransientBuffers()` + `JSGarbageCollect` + `malloc_zone_pressure_relief(nil, 0)`。
- `StoryKit/Kernel/NativeLibraryStore.swift`：原生世界库持久化至 `~/Library/Application Support/StoryKit/Library/index.json`（替代浏览器 IndexedDB）。

### 2.3 Metal GPU 与矢量光栅化管线
- `StoryKit/Metal/VectorDisplayListRasterizer.swift`：直接消费二进制指令流（`UnsafeRawBufferPointer` + `[String]`），无 `JSONSerialization` 与中间 AST。支持完整 SVG 路径（含椭圆弧 `A`）、嵌套裁剪链、仿射矩阵、CoreText 描边/填充文字与 `CGImage` PNG 导出；新增 `rasterizeViewportBinary` 支持视口级透明 BGRA8 叠加层光栅化。
  - **二进制指令协议（小端序）**：
    - `1 = DEFINE_CLIP`：`u32 id, u32 dIdx, u8 evenOdd, i32 within, u8 hasMat, [6*f32]`
    - `2 = BEGIN_SEGMENT`：`u8 isMap, u8 isFurniture`
    - `3 = DRAW_PATH`：`u32 dIdx, f32 opacity, u8 flags(1:fill|2:evenOdd|4:stroke|8:mat), u32 fillRGBA, u32 strokeRGBA, f32 strokeW, u8 cap, u8 join, i32 clipId, u8 dashCount, [f32...], [6*f32]`
    - `4 = DRAW_TEXT`：`u32 textIdx, u32 fontIdx, f32 x, f32 y, f32 opacity, u8 align, u8 base, u8 flags(1:fill|2:stroke|4:mat), u32 fillRGBA, u32 strokeRGBA, f32 strokeW, [6*f32]`
    - `5..10 = SAVE / RESTORE / SET_TRANSFORM / CLIP_PATH / CLIP_RECT / CONCAT_TRANSFORM`（供视口级 `BinaryCanvas2D` 流式复用原生 `DisplayList.render` / `renderLabels` / `chrome`）
- `StoryKit/Metal/MapMetalRenderer.swift`：
  - `storykitTerrainReliefKernel`（`ComputeKernel`）：读取零拷贝统一内存地形/气候/政区缓冲，在 GPU 上按 9 种纸图风格实时计算 Imhof 晕渲（陆地加权双线性 `biome` 平滑过渡 + 最高 4× `2048px` 纹理，4× 放大无像素方块）、水深涟漪、海拔等高线、政区着色与纸纹；同时精确移植 Cartographer 编辑视图的 **7 种专题底图**（`editorThematicMode 0..6`）。
  - `storykitMapViewportFragment`（`ShaderEffect`，挂接于 `renderHooks.preGlass`）：实现与 Cartographer `AtlasViewer` 对齐并进一步针对 120 Hz 原生 Metal 优化的 **5 层动态 2D 合成**——① `frameBox` 严格裁剪；② 底层地形 + 基础底图；③ 按世界坐标无漂移重投影的高分视口矢量细节层 `detailOverlayTexture`（对齐 Cartographer `SETTLE = 150 ms` 在 `140 ms` 停稳后烘焙，避免阻塞交互帧）；④ 独立世界坐标锁定注记层 `labelsOverlayTexture`（四周 `36 pt` 过扫 + Metal 逐帧世界坐标重投影，拖移/捏合期间 0 ms 延迟像素级紧贴海岸线与城镇，零脱节）；⑤ 紧密裁切至外纸边的实时图框层 `chromeOverlayTexture`（动态经纬刻度、比例尺、铭牌、指北针与图例）。`StoryKitState.scheduleDynamic2DRefreshIfNeeded` 采用**零睡眠单飞合并（Single-Flight Coalescing）循环**，彻底消除连续手势下的取消饥饿与停手回弹，并配合共享 `CTFont`/`CGPath` 缓存与单 `CTLine` 渲染及 `500 ms` 空闲 GC 回收。
  - 提供 `updateLiveClimateDelta`、`updateLiveRegions` 120 Hz 实时 GPU 预览更新，以及双向坐标投影（`worldGridToScreen`、`screenPointToMapMeters`、`mapMetersToScreen`）。
- `StoryKit/Metal/OrbitCamera3D.swift`：共享 120 Hz 阻尼 3D 轨道相机（Metal 右手裁剪空间 `z ∈ [0, 1]`），支持左键轨道旋转、双指/Shift 拖拽地平面平移、捏合/滚轮缩放、双击地面射线检测平滑飞近、3D→2D 屏幕标注投影与 `R`/`Cmd+0` 重置，静止自动回落 0 Hz。
- `StoryKit/Metal/AerialMetalRenderer.swift`：电影级世界 3D 鸟瞰沙盘渲染器（完整原生 Metal 移植 Cartographer `render/aerial/` 六大通道，切离即释放 `.depth32Float` 与 GPU 缓冲，进入 3D 自动释放 2D 动态叠加纹理）：
  1. **GPU Compute 地形烘焙（`aerialTerrainBakeKernel`）**：9-tap 均匀三次 B 样条 `bicubicHeight` + 4–7 层沿坡向 Clay John `erosionNoise` + 河谷下切 + 随镜头动态跟随的 `385×385` 高清近景补丁 `uPatch`（含向下裙边无接缝搭接）；
  2. **大气星空天空穹顶**：3D 方向双层 `fwidth` 抗锯齿星点与银河带（适配俯视倾角）+ 24h 日月散射循环；
  3. **PBR 侵蚀地表着色**：域扭曲 `2W×2H` 平滑物理底色（零像素方块）、`organic()` 噪声边界、逐像素顺坡侵蚀微法线、三平面层理裸岩、多尺度蜂窝树冠、沙漠沙丘、盐滩、夜光道路、地平线 AO、20 步烘焙高度场软阴影与 `512×320` 夜间暖黄城市灯火集群；
  4. **防水地质剖面底座**：海底地形严格限深不穿透底座底部，四边岩层/深海剖面 + 底部封盖；
  5. **文明微缩城镇与 3D 密林**：7 套程序化 3D 建筑/树种原型（人字顶/歇山顶/平顶/尖塔/穹顶/针叶/阔叶）、真实微缩比例（`0.062..0.11`）、都城城墙与地标、2.6 万–4.2 万棵贴合烘焙地形的实例化 3D 树木；
  6. **Beer-Lambert 光学水体与 3D 体积云**：亚像素平滑海岸线（彻底消除锯齿）、浅滩青蓝透射/珊瑚海草/动态焦散、4 层海浪波纹与岸浪白沫、极地海冰；基于深度的 `64³` 3D Worley-Perlin 体积积云光线步进（双瓣 Henyey-Greenstein 散射 + 4 步太阳自阴影 + 地表云影匹配 + 严格收束于沙盘范围）与 8 套胶片观感预设。
- `StoryKit/Metal/HoloMetalRenderer.swift`：世界 3D 全息投影台渲染器（支持 `.bgra8Unorm` 与 `.rgba16Float` 动态管线缓存与懒加载 `.depth32Float` 私有深度缓冲，切离即释放）：高密位移网格 + 卫星像素块明暗 + 等高/等深线 + 海面点阵 + 海岸辉光 + 崖壁侧发光 + 镂空投影台网格 + 线框标尺盒 + 4 套 Cartographer 官方配色（战术/警戒/雷达/极地）+ 单击/悬停陆块锁定高亮。
- `StoryKit/Metal/Town3DMetalRenderer.swift`：聚落 3D 沙盘渲染器（同样支持动态像素格式缓存与切离即释放）：程序化建筑着色（瓦/石/砖/木构/和式/金属/鎏金/门窗昼夜亮灯、与聚落时间轴 120 Hz 同步生卒显隐）、下刻地形+带 mipmap 地表贴图+木质/线稿底座展台、14 种程序化树种按种分批实例化（≤14 draw calls）、动态波纹菲涅尔水面、完整 24h 日月昼夜循环与 3 种官方画风（写实 / 彩绘水彩墨线 / 线稿排线与夜间蓝图）。

### 2.4 ZeroKit 界面与宿主工程（P1.5 模块化全量 2D 交互）
- `StoryKit/Scene/StoryKitState.swift` + `StoryKit/Scene/StoryKitState+P15.swift`：中央状态管理（异步生成取消令牌、三模块切换、世界 5-Tab / 气候与大洲笔刷实时 GPU 预览 / 地理区域 / 草图 / 定稿 / 探针 / PlaceCard 进聚落 / 标注拖拽 / Undo-Redo、聚落 5-Tab / 要素计数 / 成长时间轴 / 区域编辑 / 探针、生长 2-Tab / 手绘工具 / 播放倍速 / Undo-Redo、插件重载、`.storykit` 含完整编辑持久化、`--mode world_nature|world_human|world_appearance` 无头切页钩子）。
- `StoryKit/Scene/StoryKitSceneController.swift` + `StoryKitInspectors.swift` + `StoryKitOverlays.swift` + `StoryKitPageAdapter.swift`：
  - 在 `ContentView.swift` 宿主层通过 `NSEvent.addLocalMonitorForEvents(matching: .scrollWheel)` 接管画布双指滚轮事件，不侵入 `ZeroKit` 源码即可实现 macOS 自然滚动与真 2D 斜向自由漫游；
  - 通过 `StoryKitPageAdapter` 接入原生 `NSTextInputClient`（CJK IME 种子输入、城镇搜索、区域/大洲/标注改名）；
  - 顶部工具栏包含世界名、显式 `种子` 标签与 `tf.seed` 输入框、种子回退/编辑撤销/重做/随机/PNG/SVG/世界库/插件/中英切换；
  - 编辑模式下侧边栏顶部渲染**强调色高亮「实时编辑工作台」置顶卡片**（统一 3 行快捷工具栏、7 种专题底图切换、笔刷大小/强度滑块、标注拖拽开关、撤销/重做/清编辑与选中标注检查器），画布侧同步叠加 **AABB 避让 + 地图框严格裁剪的可拖拽地名标注胶囊** 与底部专题色带图例条；
  - 完整对齐 Cartographer 的世界 5-Tab（地形/自然/人文/外观/统计）、聚落 5-Tab（生成/要素/风格/区域/统计）、生长 2-Tab（属性/地图）、模式胶囊（`纸图/区域/编辑`、`地图/区域` + `返回世界`）、悬停探针 HUD、PlaceCard、多边形顶点拖拽、聚落时间轴、生长手绘工具栏、可滚世界库与插件抽屉。
- `StoryKit/App/StoryKitApp.swift`、`StoryKit/Views/ContentView.swift`、`StoryKit/App/AppCommands.swift`、`StoryKit/Views/SettingsView.swift`：原生 macOS 宿主、菜单、`Settings` 实时联动与 `--agent-inspect` 入口（`WhatsNewSheetView` 保持在 Help 菜单）。
- `StoryKit/StoryKit.entitlements` & `project.yml`：开启 `com.apple.security.cs.allow-jit`（Hardened Runtime 下 JSC FTL JIT 必需）与 `libz.tbd`；排除旧 `Resources/web`、`Bridge/` 与 `StoryKitWebView.swift`（保留在仓库未删，待最终切换合并时统一清理）。

---

## 3. 实测验收基线

Release 构建产物：`/tmp/StoryKitDerivedData/Build/Products/Release/StoryKit.app`（整包 **12 MB** = 8.4 MB 二进制 + 1.6 MB 内核（224 模块 / 1602.8 KB）+ 1.9 MB 地球 15′ 数据 + 0.5 MB 图标与资源）。

P1.5 + P2 + P3 全部完成并升级至 ZeroKit `v2.0.0+`（`d655663`）后，无头 Metal 自动化回归覆盖全部 2D 与 3D 场景（`world` / `settlement` / `grow` / `earth` / `aerial` 正午/黄昏/夜景/黑白 / `holo` / `town3d` 写实/彩绘/线稿/夜景），**全部通过 5/5 ZeroKit 不变量（`allPassed: true`、`failures: 0`，CPU 帧编码 `0.15–0.51 ms`）**，视觉自检全部通过。

| 场景 | 实测物理内存 (`phys_footprint`) | CPU 帧编码 | ZeroKit 不变量 |
| --- | ---: | ---: | :---: |
| 启动空载基线（ZeroKit + Metal UI） | **37 MB** | — | — |
| 世界地图（`--mode world`, 512×320） | **221 MB** | 0.15 ms | 5/5 通过 |
| 世界 3D 鸟瞰沙盘（`--mode aerial` 广角/6.5× 近景/黄昏/夜景） | **78–90 MB**（交互全会话 230–267 MB） | 0.18–0.34 ms | 5/5 通过 |
| 世界 3D 全息（`--mode holo`, 战术/警戒） | **~240 MB** | 0.15 ms | 5/5 通过 |
| 真实地球（`--mode earth`, 768×303, 1507 河） | **351 MB** | 0.17 ms | 5/5 通过 |
| 聚落地图（`--mode settlement`, 4000 人） | **191 MB** | 0.16 ms | 5/5 通过 |
| 聚落 3D 沙盘（`--mode town3d` 写实/彩绘/线稿/夜景） | **~372 MB** | 0.19–0.40 ms | 5/5 通过 |
| 村落生长（`--mode grow`, 57 步） | **202 MB** | 0.16 ms | 5/5 通过 |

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

# 6. P2 3D 全息与 3D 聚落沙盘（写实/彩绘/线稿/夜景）回归
"$APP" --agent-inspect --mode holo           --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-holo.png
"$APP" --agent-inspect --mode holo_crimson   --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-holo-crimson.png
"$APP" --agent-inspect --mode town3d         --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-town3d.png
"$APP" --agent-inspect --mode town3d_painted --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-town3d-painted.png
"$APP" --agent-inspect --mode town3d_line    --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-town3d-line.png
"$APP" --agent-inspect --mode town3d_night   --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-town3d-night.png

# 7. P3/P3.5 电影级 3D 世界鸟瞰沙盘（正午广角/6.5× 近景/黄昏/夜景）回归
"$APP" --agent-inspect --mode aerial            --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-aerial.png
"$APP" --agent-inspect --mode aerial --zoom 6.5 --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-aerial-closeup.png
"$APP" --agent-inspect --mode aerial_dusk       --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-aerial-dusk.png
"$APP" --agent-inspect --mode aerial_night      --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-aerial-night.png
# 8. P3.5 动态 2D 视口重绘 / 动态比例尺 / 经纬刻度验收（1x vs 4x 对比）
"$APP" --agent-inspect --mode world        --zoom 4.0 --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-world-4x.png
"$APP" --agent-inspect --mode world_vector --zoom 4.0 --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-world-vec-4x.png
"$APP" --agent-inspect --mode settlement   --zoom 4.0 --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-settlement-4x.png
"$APP" --agent-inspect --mode grow         --zoom 3.0 --size 1280x800 --scale 2 --dark --assert-invariants --screenshot /tmp/storykit-grow-3x.png
```

---

## 5. 已踩坑与开发约束（接力必读）

1. **Hardened Runtime 必须带 `com.apple.security.cs.allow-jit`**：缺少该 entitlement 时 `JavaScriptCore` 会退化到 LLInt 解释器，世界生成慢 ~20×。本地无证书构建务必传 `CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO`（**切勿传 `CODE_SIGNING_ALLOWED=NO`**，后者会跳过签名并丢失 `StoryKit.entitlements`）。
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
4. **ZeroKit 滚动符号约定与零侵入 2D 自由漫游**：`ContentView.swift` 中的本地 `.scrollWheel` 监听与 `ZeroKitCanvasView` 统一将 `NSEvent.scrollingDeltaX/Y` 取反到滚动偏移空间（`+deltaY` = 向下滚 / 内容上移），直接转发 `(dx, dy)` 给 `StoryKitSceneController.handleScroll` 并调用 `canvas.requestRender(immediateWake: true)`。`StoryKitSceneController.handleScroll` 须按 `sidebarScrollY + deltaY`、`camera.pan(-dx, -dy)`、`deltaY < 0` 放大处理，无需修改 `../ZeroKit`。
5. **所有浮动 UI 必须登记进 `isPointInChrome(_:)`**：位于顶栏（`y <= 64`）与侧栏之外的任意可点 `HitRegion`（如模式切换胶囊 `lastModePillRect`、底部时间轴/工具栏 `lastBottomBarRect`、城镇卡片 `lastPlaceCardRect`）必须加入 `isPointInChrome(_:)`，否则 `handlePointerDown` 会把点击当作画布拖拽吞掉。
6. **原生 CJK 输入法必须通过 `StoryKitPageAdapter` 桥接**：不要回退到默认的 `ZeroKitMacSceneControllerAdapter`，否则会丢失 `NSTextInputClient` 组合输入。
7. **无头 JSC 无 Web API `btoa`/`atob`**：编辑状态导出/导入的 Base64 编解码在 `Scripts/kernel-entry.ts` 中使用纯 JS `bytesToB64`/`b64ToBytes`，切勿直接调用 `btoa`。
8. **ZeroKit v2 API 命名与材质约定**：库模块为 `ZeroKitUI`（原 `ZeroKitRecipes` 已更名），GPU 管线类型使用 `ComputeKernel` / `ShaderEffect` / `ComputeError`，安全区类型为 `DirectionalInsets`，背景样式直接赋枚举 `ctx.backdrop.style = .solid`；`AppleWindowMaterialVariant` 仅含 `.sidebarGlass` / `.windowBackground` / `.underWindowBackground` / `.menuBarProgressiveScrim`，浮动胶囊工具栏使用 `ctx.addLiquidGlass(...)`。
9. **无头模式防竞态**：`--agent-inspect` 调用 `attachMetal(..., autoBoot: false)`，避免异步 `startInitialBoot()` 与 `runHeadlessBootstrapSync(modeArg:)` 竞争。
10. **严禁修改 `web/cartographer` submodule**：所有内核适配与裁剪均在 `Scripts/kernel-entry.ts` 和 `Scripts/build-kernel.mjs` 内完成，保证后续可继续同步上游更新。
11. **ZeroKit `preGlass` 分桶离屏纹理与 `MTLViewport` 尺寸约束**：ZeroKit 传给 `preGlass` 的 `pass.activeTargetTexture` 尺寸是向上取整的分桶纹理（常大于 `pass.viewportPx`），最终仅把左上角 `[0..pass.viewportPx]` 贴到屏幕。所有自定义 3D Metal 渲染器（`AerialMetalRenderer`、`HoloMetalRenderer`、`Town3DMetalRenderer`）必须将 `MTLViewport` 与 `MTLScissorRect` 严格设为 `pass.viewportPx`（深度缓冲仍按 `targetTex` 尺寸分配，片元采样深度时按 `in.position.xy / float2(depthTex.get_width(), depthTex.get_height())` 换算 UV），否则 3D 画面与 2D 标注投影及射线拾取会产生系统性偏移。
12. **默认 2D 纸图管线保持 `.pureVector`**：纸图与区域模式默认走 `.pureVector` 纯矢量视口 LOD 重绘，任意倍率均保持 Retina 锐利无像素方块；实时编辑模式（`editorThematicMode > 0`）与地形/气候笔刷会自动启用 120 Hz Metal GPU `terrainTexture`。

---

## 6. 下一阶段待办路线（收尾与合并回 `main`）

### 收尾与清理（合并回 `main` 前）
- 确认全部 2D/3D 功能对齐后，清理旧 WebView 遗留文件（`StoryKit/Bridge/`、`StoryKit/Views/StoryKitWebView.swift`、`StoryKit/Resources/web/`）并更新 `README.md` / `README.zh-CN.md` 与 `WhatsNewSheetView.swift`（v2.0 原生 Metal 架构说明）。
- 可按需补齐：真实地球 5′ 高清按需下载/加载、中国区域图二进制数据（`china/grid.bin` 与 `china/admin.bin`，若在本地生成 `public/china/`）。

# StoryKit

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](LICENSE)
[![Pre-release: v2.0.0-alpha.2](https://img.shields.io/badge/Pre--release-v2.0.0--alpha.2-blue.svg)](https://github.com/SteveShi/StoryKit/releases/tag/v2.0.0-alpha.2)

[English](README.md) · 简体中文

> **分支说明（`feat/zerokit-native`）**：本分支为 **StoryKit v2.0（Alpha 预览版）**，基于 **ZeroKit + 原生 Metal + 无头 JavaScriptCore** 彻底重写，已完全移除 `WKWebView`、`Vue` 与 `Three.js` 运行时开销。如需稳定版 v1.x，请访问 `main` 分支（`v1.1.0`）。

**StoryKit** 是一款基于 Swift 6、Metal、[ZeroKit](https://github.com/OskarGroth/ZeroKit) 与 [Jannchie/cartographer](https://github.com/Jannchie/cartographer) 打造的 macOS 原生虚构世界与地图生成套件。

<p align="center">
  <img src="docs/images/world-3d-zh.webp" alt="StoryKit 原生 Metal 3D 世界鸟瞰沙盘" width="94%">
</p>

## 界面预览

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/images/world-2d-zh.webp" alt="2D 纯矢量世界地图" width="100%"><br>
      <sub><b>2D 纯矢量世界地图</b> — 5 层动态 Retina 矢量渲染与实时检查器</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/images/holo-3d-zh.webp" alt="3D 战术全息投影台" width="100%"><br>
      <sub><b>3D 战术全息投影台</b> — 原生 Metal 深度缓冲投影与陆块拾取</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/images/settlement-2d-zh.webp" alt="2D 聚落规划地图" width="100%"><br>
      <sub><b>2D 聚落地图</b> — 程序化街区、城防、路网与成长时间轴</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/images/town-3d-zh.webp" alt="3D 聚落沙盘（含 v0.8.0 风化与废墟）" width="100%"><br>
      <sub><b>3D 聚落沙盘</b> — Cartographer v0.8.0 建筑风化、废墟与 24h 昼夜光照</sub>
    </td>
  </tr>
</table>

## 特性亮点

- **全原生 ZeroKit + Metal 引擎**：单进程 `1-NSView` 直出 Metal 渲染与 120 Hz Liquid Glass 液态玻璃交互，闲置自动降频至 0 Hz；内置无头 **JavaScriptCore（`FTL JIT`）** Cartographer 纯 TS 内核（约 1.6 MB，零 DOM / WebView / Three.js），Universal（`arm64 + x86_64`）DMG 整包体积缩减至 **~9.9 MB**。
- **5 层动态 2D 纯矢量视口渲染**：
  - 完整对齐 Cartographer `AtlasViewer`（覆盖**世界 / 聚落 / 生长**三大模式）：任意倍率放大均实时重绘原生 Retina 锐利矢量细节（分层设色、山影晕渲、河流湖泊、森林、海岸线与道路）。
  - 独立 120 Hz GPU 世界坐标锁定注记层（四周 `36 pt` 过扫）配合零睡眠单飞合并（Single-Flight Coalescing）刷新循环，拖移与捏合缩放期间地名紧贴海岸线零漂移，外围经纬刻度与比例尺实时跟手变化。
  - 原生 macOS 自然滚动与双指斜向 2D 自由漫游、原生 CJK 输入法（`NSTextInputClient`）、120 Hz Metal GPU 实时地形/气候/大洲/区域/草图编辑工作台（含 7 种专题底图）、本地世界库与高分 PNG（`2048–6144 px`）/ SVG 导出。
- **电影级原生 Metal 3D 沙盘**：
  - **世界 3D 鸟瞰沙盘**：完整原生 Metal 移植 Cartographer `render/aerial/` 六大通道——GPU Compute 9-tap 三次 B 样条 + Clay John 侵蚀烘焙与镜头跟随高清近景补丁（`uPatch`）、PBR 三平面层理裸岩/蜂窝树冠/沙丘/夜光道路与 20 步高度场软阴影、防水地质剖面底座、7 套程序化文明微缩建筑与 2.6 万–4.2 万棵实例化 3D 树木、Beer-Lambert 光学水体（焦散/岸浪/极地海冰）、深度感知 `64³` 3D 体积云、3D 星空穹顶与 8 套胶片观感预设。
  - **世界 3D 全息投影台 & 聚落 3D 沙盘**：原生深度缓冲 Metal 管线，支持 4 套战术全息配色与陆块拾取、聚落 3 种画风（写实/彩绘/线稿）、14 种实例化树种与成长时间轴 120 Hz 同步。
- **全新 macOS 原生设置面板（`⌘,`）与三语支持**：
  - 4 标签页 `.formStyle(.grouped)` 设置窗口（**通用 / 渲染与 3D / 导出与存储 / 引擎与诊断**），支持**跟随系统 / 浅色 / 深色**外观即时切换（同步联动 SwiftUI 窗口与 ZeroKit Metal 画布）、**简体中文 / 英语 / 日语**即时切换（全量 `Localizable.xcstrings` 驱动）、PNG 导出分辨率上限、本地世界库 Finder 直达与一键缓存回收。
- **零侵入上游同步**：`web/cartographer` 与同级 `../ZeroKit` 均保持 100% 纯净上游，所有无头适配均收口于 `Scripts/kernel-entry.ts` 与 `Scripts/build-kernel.mjs`。

## 架构概览

```text
StoryKit/
├── project.yml                                  # XcodeGen 工程定义（Swift 6、macOS 14+、allow-jit）
├── Scripts/
│   ├── kernel-entry.ts                          # 无头 JSC 内核统一入口与 BinaryCanvas2D 垫片
│   ├── build-kernel.mjs                         # Vite 8 单文件 IIFE 打包脚本（自动剔除 Three.js）
│   └── generate-pure-macos-icon.mjs             # 全出血 macOS AppIcon 生成脚本
├── web/cartographer                             # 纯净上游子模块（Jannchie/cartographer）
├── docs/
│   └── HANDOFF_ZEROKIT_NATIVE.md                # 原生架构设计与验收交接文档
└── StoryKit/
    ├── App/
    │   ├── StoryKitApp.swift                    # SwiftUI 主入口与 --agent-inspect 无头验收驱动
    │   └── AppCommands.swift                    # 原生 macOS 文件 / 导出 / 帮助菜单
    ├── Kernel/
    │   ├── CartographerKernel.swift             # 独立后台 JSC 虚拟机与零拷贝 TypedArray 桥接
    │   └── NativeLibraryStore.swift             # 本地世界与聚落库（Application Support）
    ├── Metal/
    │   ├── MapMetalRenderer.swift               # 5 层 2D 合成器 + GPU Compute 实时雕刻与专题底图
    │   ├── VectorDisplayListRasterizer.swift    # 二进制 DisplayList 流式 CoreGraphics/CoreText 光栅化
    │   ├── AerialMetalRenderer.swift            # 6 通道电影级 3D 世界鸟瞰渲染器
    │   ├── HoloMetalRenderer.swift              # 3D 战术全息投影台渲染器
    │   ├── Town3DMetalRenderer.swift            # 3D 聚落沙盘渲染器（14 树种、3 画风）
    │   └── OrbitCamera3D.swift                  # 120 Hz 阻尼 3D 轨道相机与地面射线拾取
    ├── Models/
    │   └── KernelModels.swift                   # Codable/Sendable 数据模型与 .storykit 工程格式
    ├── Scene/
    │   ├── StoryKitState.swift                  # 中央状态管理、单飞 2D 调度、导出与偏好同步
    │   ├── StoryKitState+P15.swift              # 实时编辑工具、3D 重建、插件与撤销重做
    │   ├── StoryKitSceneController.swift        # ZeroKit 1-NSView 场景控制器与交互输入
    │   ├── StoryKitInspectors.swift             # 世界 / 聚落 / 生长与 3D 检查器面板
    │   ├── StoryKitOverlays.swift               # 3D 地名引线、探针 HUD 与编辑叠加层
    │   └── StoryKitPageAdapter.swift            # NSTextInputClient 原生 CJK 输入法桥接
    ├── Views/
    │   ├── ContentView.swift                    # ZeroKitCanvasView 宿主与原生 2D 滚轮接管
    │   ├── SettingsView.swift                   # 4 标签页 macOS 原生分组设置窗口（⌘,）
    │   └── WhatsNewSheetView.swift              # 版本更新说明弹窗（位于 Help 菜单）
    └── Resources/
        ├── Localizable.xcstrings                # 三语本地化字符目录（en / zh-Hans / ja）
        ├── Assets.xcassets                      # 1024×1024 全出血 AppIcon
        ├── kernel/cartographer-kernel.js        # 打包内置的无头 Cartographer 内核
        └── earth/15m/                           # 离线内置真实地球 15′ 地形与要素数据
```

## 快速上手

### 环境要求

- macOS 14.0+（Sonoma / Sequoia）
- Xcode 16.0+（支持 Swift 6.0+）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- Node.js 20+ 与 [pnpm](https://pnpm.io/)
- 同级目录检出 [OskarGroth/ZeroKit](https://github.com/OskarGroth/ZeroKit)（路径 `../ZeroKit`）

### 编译与运行

1. **并排克隆 ZeroKit 与 StoryKit（含子模块）**：
   ```bash
   git clone https://github.com/OskarGroth/ZeroKit.git
   git clone --recurse-submodules -b feat/zerokit-native https://github.com/SteveShi/StoryKit.git
   cd StoryKit
   ```

2. **安装上游依赖并打包无头 JSC 内核**：
   ```bash
   pnpm --dir web/cartographer install
   node Scripts/build-kernel.mjs
   ```

3. **生成 Xcode 工程**：
   ```bash
   xcodegen generate
   ```

4. **构建运行**：
   在 Xcode 中打开 `StoryKit.xcodeproj` 按 `⌘R` 运行，或通过终端构建（本地无证书构建务必使用 `CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO` 以保留 `com.apple.security.cs.allow-jit` 权限开启 JSC FTL JIT）：
   ```bash
   xcodebuild -project StoryKit.xcodeproj -scheme StoryKit -configuration Release \
     -derivedDataPath /tmp/StoryKitDerivedData \
     CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO build
   ```

## 开源协议

- StoryKit 遵循 [MITNC-1.1](LICENSE) 协议。
- 上游 Cartographer 生成器算法由 Jannchie 编写，遵循 [MIT License](web/cartographer/LICENSE)。
- [ZeroKit](https://github.com/OskarGroth/ZeroKit) 由 Oskar Groth 维护，遵循其独立开源协议。

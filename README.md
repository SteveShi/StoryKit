# StoryKit

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](LICENSE)
[![Pre-release: v2.0.0-alpha.2](https://img.shields.io/badge/Pre--release-v2.0.0--alpha.2-blue.svg)](https://github.com/SteveShi/StoryKit/releases/tag/v2.0.0-alpha.2)

[简体中文](README.zh-CN.md) · English

> **Branch Note (`feat/zerokit-native`)**: This branch hosts **StoryKit v2.0 (Alpha)** — a ground-up native macOS rewrite built directly on **ZeroKit + Metal + headless JavaScriptCore** with zero `WKWebView`, `Vue`, or `Three.js` runtime overhead. For the stable v1.x WebView release, see the `main` branch (`v1.1.0`).

**StoryKit** is a native macOS application for procedural fictional world and map generation, powered by Swift 6, Metal, [ZeroKit](https://github.com/OskarGroth/ZeroKit), and [Jannchie/cartographer](https://github.com/Jannchie/cartographer).

<p align="center">
  <img src="docs/images/world-3d-en.webp" alt="StoryKit Native Metal 3D World Aerial Sandbox" width="94%">
</p>

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/images/world-2d-en.webp" alt="2D Pure-Vector World Atlas" width="100%"><br>
      <sub><b>2D Pure-Vector World Atlas</b> — 5-layer Retina vector rendering &amp; live inspector</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/images/holo-3d-en.webp" alt="3D Tactical World Hologram" width="100%"><br>
      <sub><b>3D Tactical Hologram</b> — Native Metal depth-buffered projection &amp; landmass picking</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/images/settlement-2d-en.webp" alt="2D Settlement Vector Map" width="100%"><br>
      <sub><b>2D Settlement Plan</b> — Procedural districts, fortifications, roads &amp; timeline scrubber</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/images/town-3d-en.webp" alt="3D Settlement Sandbox with Weathering" width="100%"><br>
      <sub><b>3D Settlement Sandbox</b> — Cartographer v0.8.0 age-based weathering, ruins &amp; daylight cycle</sub>
    </td>
  </tr>
</table>

## Highlights

- **100% Native ZeroKit + Metal Engine**: Single-process `1-NSView` Direct-to-Metal UI with 120 Hz Liquid Glass, 0 Hz idle power drop, and an embedded headless **JavaScriptCore (`FTL JIT`)** Cartographer kernel (~1.6 MB pure-TS bundle, zero DOM / WebView / Three.js). Universal (`arm64` + `x86_64`) DMG footprint is **~9.9 MB**.
- **Dynamic 5-Layer 2D Pure-Vector Viewport**:
  - Full `AtlasViewer` parity across **World**, **Settlement**, and **Grow** modes — zooming to any magnification re-renders razor-sharp native Retina vector details (elevation tiers, hillshade, rivers, lakes, forests, coastlines, roads).
  - Separate 120 Hz GPU world-locked label layer (`36 pt` overscan) paired with a zero-starvation single-flight coalescing loop for smooth progressive labels, live dynamic scalebars, and lat/lon graduation ticks during continuous pan & zoom.
  - Native macOS natural scrolling & simultaneous diagonal 2D trackpad panning, native CJK IME (`NSTextInputClient`), real-time 120 Hz GPU sculpting (terrain, climate, continent, area, and sketch brushes + 7 thematic views), local World Library, and high-res PNG (`2048–6144 px`) / SVG export.
- **Cinema-Grade Native Metal 3D Sandboxes**:
  - **World 3D Aerial (`3D 沙盘`)**: 6-pass native Metal port of Cartographer `render/aerial/` featuring GPU Compute 9-tap cubic B-spline + Clay John erosion terrain baking with camera-centered dynamic high-res `uPatch`, PBR stratified bedrock/forest/dune terrain with 20-step soft shadows & orbital warm city lights, watertight geological cross-section plinth, 7 procedural cultural miniature town architectures + 26k–42k instanced 3D trees, Beer-Lambert optical water with caustics/surf/sea ice, depth-aware `64³` 3D volumetric cumulus clouds, 3D starfield sky, and 8 film looks.
  - **World 3D Hologram (`全息`)** & **Settlement 3D Sandbox (`聚落 3D`)**: Depth-buffered native Metal renderers with 4 tactical hologram palettes, landmass hover/click picking, 3 town styles (Realistic / Painted Ink / Linework), 14 instanced tree species, and live growth timeline sync.
- **Native macOS Settings (`⌘,`) & Full Localization**:
  - 4-tab `.formStyle(.grouped)` Preferences window (**General**, **Rendering & 3D**, **Export & Storage**, **Engine**) with live **System / Light / Dark** appearance switching (synced across AppKit/SwiftUI and ZeroKit Metal canvas), live **Simplified Chinese / English / Japanese** switching backed by `Localizable.xcstrings`, configurable PNG export resolution, World Library Finder access, and one-click idle cache reclaim.
- **Zero-Friction Upstream Sync**: `web/cartographer` and sibling `../ZeroKit` remain 100% unmodified upstream checkouts; all headless adaptation lives in `Scripts/kernel-entry.ts` and `Scripts/build-kernel.mjs`.

## Architecture

```text
StoryKit/
├── project.yml                                  # XcodeGen project definition (Swift 6, macOS 14+, allow-jit)
├── Scripts/
│   ├── kernel-entry.ts                          # Headless JSC kernel entry & BinaryCanvas2D shim
│   ├── build-kernel.mjs                         # Vite 8 single-file IIFE bundler (tree-shakes Three.js)
│   └── generate-pure-macos-icon.mjs             # Full-bleed macOS AppIcon generator
├── web/cartographer                             # Unmodified upstream submodule (Jannchie/cartographer)
├── docs/
│   └── HANDOFF_ZEROKIT_NATIVE.md                # Native architecture & verification handoff guide
└── StoryKit/
    ├── App/
    │   ├── StoryKitApp.swift                    # SwiftUI App entry & --agent-inspect headless harness
    │   └── AppCommands.swift                    # Native macOS File / Export / Help menus
    ├── Kernel/
    │   ├── CartographerKernel.swift             # Dedicated JSC virtual machine + zero-copy TypedArray bridge
    │   └── NativeLibraryStore.swift             # Local World & Settlement Library (Application Support)
    ├── Metal/
    │   ├── MapMetalRenderer.swift               # 5-layer 2D compositor + GPU Compute live sculpting & thematic maps
    │   ├── VectorDisplayListRasterizer.swift    # Streaming binary DisplayList CoreGraphics/CoreText rasterizer
    │   ├── AerialMetalRenderer.swift            # 6-pass cinema-grade 3D World Aerial renderer
    │   ├── HoloMetalRenderer.swift              # 3D Tactical Hologram renderer
    │   ├── Town3DMetalRenderer.swift            # 3D Settlement Sandbox renderer (14 tree species, 3 styles)
    │   └── OrbitCamera3D.swift                  # 120 Hz damped 3D orbit camera & ground raycasting
    ├── Models/
    │   └── KernelModels.swift                   # Codable, Sendable data models & .storykit project schema
    ├── Scene/
    │   ├── StoryKitState.swift                  # Central store, single-flight 2D scheduler, export & settings sync
    │   ├── StoryKitState+P15.swift              # Interactive editors, 3D rebuilds, plugins & undo/redo
    │   ├── StoryKitSceneController.swift        # ZeroKit 1-NSView controller, input & camera handling
    │   ├── StoryKitInspectors.swift             # World / Settlement / Grow & 3D inspector panels
    │   ├── StoryKitOverlays.swift               # 3D pins, HUD cards, edit workbench overlays & pickers
    │   └── StoryKitPageAdapter.swift            # NSTextInputClient CJK IME bridge
    ├── Views/
    │   ├── ContentView.swift                    # ZeroKitCanvasView host & native 2D scroll monitor
    │   ├── SettingsView.swift                   # 4-tab macOS grouped Preferences panel (⌘,)
    │   └── WhatsNewSheetView.swift              # Release highlights sheet (Help menu)
    └── Resources/
        ├── Localizable.xcstrings                # Trilingual string catalog (en, zh-Hans, ja)
        ├── Assets.xcassets                      # Full-bleed 1024×1024 AppIcon
        ├── kernel/cartographer-kernel.js        # Bundled headless Cartographer kernel
        └── earth/15m/                           # Bundled offline Earth 15′ bathymetry & feature data
```

## Getting Started

### Prerequisites

- macOS 14.0+ (Sonoma / Sequoia)
- Xcode 16.0+ (Swift 6.0+)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- Node.js 20+ & [pnpm](https://pnpm.io/)
- Sibling checkout of [OskarGroth/ZeroKit](https://github.com/OskarGroth/ZeroKit) at `../ZeroKit`

### Build & Run

1. **Clone StoryKit (with submodule) and ZeroKit side-by-side**:
   ```bash
   git clone https://github.com/OskarGroth/ZeroKit.git
   git clone --recurse-submodules -b feat/zerokit-native https://github.com/SteveShi/StoryKit.git
   cd StoryKit
   ```

2. **Install upstream dependencies and bundle the headless JSC kernel**:
   ```bash
   pnpm --dir web/cartographer install
   node Scripts/build-kernel.mjs
   ```

3. **Generate the Xcode project**:
   ```bash
   xcodegen generate
   ```

4. **Build and Run**:
   Open `StoryKit.xcodeproj` in Xcode and press `⌘R`, or build via CLI (always keep ad-hoc signing enabled so `com.apple.security.cs.allow-jit` is embedded for JavaScriptCore FTL JIT):
   ```bash
   xcodebuild -project StoryKit.xcodeproj -scheme StoryKit -configuration Release \
     -derivedDataPath /tmp/StoryKitDerivedData \
     CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO build
   ```

## License

- StoryKit is licensed under [MITNC-1.1](LICENSE).
- Upstream Cartographer generator code is licensed under the [MIT License](web/cartographer/LICENSE) by Jannchie.
- [ZeroKit](https://github.com/OskarGroth/ZeroKit) is developed by Oskar Groth under its own license.

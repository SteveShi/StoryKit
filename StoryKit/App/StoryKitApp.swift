import AppKit
import SwiftUI
import ZeroKitCore
import ZeroKitMac

@main
struct StoryKitApp: App {
    @StateObject private var store: StoryKitStore
    private let sceneController: StoryKitSceneController
    @State private var showWhatsNew = false

    init() {
        // Universal headless inspection:
        // StoryKit --agent-inspect [--mode world|earth|settlement|grow] [--zoom 4.0] --screenshot /tmp/out.png
        if ZeroKitAgentInspect.shouldRun() {
            let modeArg = ZeroKitAgentInspect.argumentValue("--mode", in: CommandLine.arguments) ?? "world"
            let zoomArg = ZeroKitAgentInspect.argumentValue("--zoom", in: CommandLine.arguments).flatMap(Double.init) ?? 1.0
            let inspectStore = StoryKitStore()
            let inspectScene = StoryKitSceneController(store: inspectStore)
            _ = ZeroKitAgentInspect.runIfRequested(
                defaultSize: CGSize(width: 1280, height: 800),
                makeController: {
                    StoryKitPageAdapter(inspectScene)
                },
                configure: { canvas, _, _ in
                    inspectStore.isLightMode = canvas.isLightMode
                    inspectStore.attachMetal(device: canvas.compositor.device, canvas: canvas, autoBoot: false)
                    let backing = Double(canvas.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
                    inspectStore.runHeadlessBootstrapSync(
                        modeArg: modeArg,
                        zoomMul: zoomArg,
                        viewportPt: canvas.bounds.size,
                        scale: backing,
                        sceneController: inspectScene
                    )
                    canvas.renderHooks = CompositorRenderHooks(
                        preGlass: { pass in
                            let vpPt = CGSize(
                                width: CGFloat(pass.viewportPx.x) / CGFloat(max(1.0, pass.scale)),
                                height: CGFloat(pass.viewportPx.y) / CGFloat(max(1.0, pass.scale))
                            )
                            return inspectStore.encodePreGlass(pass: pass, sceneController: inspectScene, viewportPt: vpPt)
                        }
                    )
                }
            )
            exit(0)
        }

        let s = StoryKitStore()
        _store = StateObject(wrappedValue: s)
        sceneController = StoryKitSceneController(store: s)
    }

    private var effectiveColorScheme: ColorScheme? {
        switch store.appearanceMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView(store: store, sceneController: sceneController)
                .frame(minWidth: 960, minHeight: 640)
                .preferredColorScheme(effectiveColorScheme)
                .sheet(isPresented: $showWhatsNew) {
                    WhatsNewSheetView()
                        .environment(\.locale, store.appLocale)
                        .preferredColorScheme(effectiveColorScheme)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            AppCommands(store: store, sceneController: sceneController, showWhatsNew: $showWhatsNew)
        }

        Settings {
            SettingsView(store: store)
                .environment(\.locale, store.appLocale)
                .preferredColorScheme(effectiveColorScheme)
        }
    }
}

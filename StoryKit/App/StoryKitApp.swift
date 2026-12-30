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
        // StoryKit --agent-inspect [--mode world|earth|settlement|grow] --screenshot /tmp/out.png
        if ZeroKitAgentInspect.shouldRun() {
            let modeArg = ZeroKitAgentInspect.argumentValue("--mode", in: CommandLine.arguments) ?? "world"
            let inspectStore = StoryKitStore()
            let inspectScene = StoryKitSceneController(store: inspectStore)
            _ = ZeroKitAgentInspect.runIfRequested(
                defaultSize: CGSize(width: 1280, height: 800),
                makeController: {
                    StoryKitPageAdapter(inspectScene)
                },
                configure: { canvas, _, _ in
                    canvas.allowsFree2DScroll = true
                    inspectStore.isLightMode = canvas.isLightMode
                    inspectStore.attachMetal(device: canvas.compositor.device, canvas: canvas, autoBoot: false)
                    inspectStore.runHeadlessBootstrapSync(modeArg: modeArg)
                    canvas.renderHooks = CompositorRenderHooks(
                        preGlass: { pass in
                            guard let renderer = inspectStore.metalRenderer else { return 0 }
                            let vpPt = CGSize(
                                width: CGFloat(pass.viewportPx.x) / CGFloat(max(1.0, pass.scale)),
                                height: CGFloat(pass.viewportPx.y) / CGFloat(max(1.0, pass.scale))
                            )
                            return renderer.encodePreGlass(
                                pass: pass,
                                camera: inspectScene.camera,
                                viewportPt: vpPt,
                                isLightMode: inspectStore.isLightMode
                            )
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

    var body: some Scene {
        WindowGroup {
            ContentView(store: store, sceneController: sceneController)
                .frame(minWidth: 960, minHeight: 640)
                .sheet(isPresented: $showWhatsNew) {
                    WhatsNewSheetView()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            AppCommands(store: store, sceneController: sceneController, showWhatsNew: $showWhatsNew)
        }

        Settings {
            SettingsView(store: store)
        }
    }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ZeroKitCore
import ZeroKitMac

public struct ContentView: View {
    @ObservedObject public var store: StoryKitStore
    public let sceneController: StoryKitSceneController
    @Environment(\.colorScheme) private var colorScheme
    @State private var isTargeted = false

    public init(store: StoryKitStore, sceneController: StoryKitSceneController) {
        self.store = store
        self.sceneController = sceneController
    }

    public var body: some View {
        ZeroKitMapHostView(
            store: store,
            sceneController: sceneController,
            isLightMode: colorScheme == .light
        )
        .ignoresSafeArea()
        .onOpenURL { url in
            store.openProjectFile(at: url)
        }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    Task { @MainActor in
                        store.openProjectFile(at: url)
                    }
                }
            }
            return true
        }
    }
}

/// Hosts a single 1-`NSView` `ZeroKitCanvasView` wired with `StoryKitSceneController` and
/// `MapMetalRenderer` inside `CompositorRenderHooks.preGlass`.
@MainActor
private struct ZeroKitMapHostView: NSViewRepresentable {
    let store: StoryKitStore
    let sceneController: StoryKitSceneController
    let isLightMode: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var pageAdapter: StoryKitPageAdapter?
    }

    func makeNSView(context: Context) -> NSView {
        do {
            let canvas = try ZeroKitCanvasView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
            canvas.allowsFree2DScroll = true
            canvas.isLightMode = isLightMode
            let adapter = StoryKitPageAdapter(sceneController)
            context.coordinator.pageAdapter = adapter
            canvas.controller = adapter
            store.isLightMode = isLightMode
            store.attachMetal(device: canvas.compositor.device, canvas: canvas)

            canvas.renderHooks = CompositorRenderHooks(
                preGlass: { [weak store, weak sceneController] pass in
                    guard let store, let sceneController, let renderer = store.metalRenderer else { return 0 }
                    let vpPt = CGSize(
                        width: CGFloat(pass.viewportPx.x) / CGFloat(max(1.0, pass.scale)),
                        height: CGFloat(pass.viewportPx.y) / CGFloat(max(1.0, pass.scale))
                    )
                    return renderer.encodePreGlass(
                        pass: pass,
                        camera: sceneController.camera,
                        viewportPt: vpPt,
                        isLightMode: store.isLightMode
                    )
                }
            )
            return canvas
        } catch {
            let fallback = NSTextField(labelWithString: "Metal GPU unavailable: \(error.localizedDescription)")
            fallback.alignment = .center
            fallback.textColor = .secondaryLabelColor
            return fallback
        }
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let canvas = nsView as? ZeroKitCanvasView else { return }
        if canvas.isLightMode != isLightMode {
            canvas.isLightMode = isLightMode
            store.isLightMode = isLightMode
            canvas.requestRender()
        }
    }
}

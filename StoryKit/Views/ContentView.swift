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

    private var resolvedLightMode: Bool {
        switch store.appearanceMode {
        case "light": return true
        case "dark": return false
        default: return colorScheme == .light
        }
    }

    public var body: some View {
        ZeroKitMapHostView(
            store: store,
            sceneController: sceneController,
            isLightMode: resolvedLightMode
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
        var scrollMonitor: Any?

        func detachScrollMonitor() {
            if let monitor = scrollMonitor {
                NSEvent.removeMonitor(monitor)
                scrollMonitor = nil
            }
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detachScrollMonitor()
    }

    func makeNSView(context: Context) -> NSView {
        do {
            let canvas = try ZeroKitCanvasView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
            canvas.isLightMode = isLightMode
            let adapter = StoryKitPageAdapter(sceneController)
            context.coordinator.pageAdapter = adapter
            canvas.controller = adapter
            store.isLightMode = isLightMode
            store.attachMetal(device: canvas.compositor.device, canvas: canvas)

            // Intercept two-finger trackpad scroll at the AppKit host level so 2D map panning
            // receives simultaneous (dx, dy) without modifying upstream ZeroKit.
            context.coordinator.detachScrollMonitor()
            context.coordinator.scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak canvas, weak sceneController] event in
                guard let canvas, let sceneController,
                      let window = canvas.window, event.window === window else {
                    return event
                }
                let pt = canvas.windowPointToCanvasPt(event.locationInWindow)
                guard canvas.bounds.contains(pt) else { return event }
                sceneController.lastPointerPt = pt
                if event.phase != .mayBegin {
                    let isPrecise = event.hasPreciseScrollingDeltas
                    let dx = Float(-event.scrollingDeltaX) * (isPrecise ? 1.0 : 12.0)
                    let dy = Float(-event.scrollingDeltaY) * (isPrecise ? 1.0 : 12.0)
                    sceneController.handleScroll(
                        deltaX: dx,
                        deltaY: dy,
                        isGestureActive: event.phase == .began || event.phase == .changed,
                        isGestureEnded: event.phase == .ended || event.phase == .cancelled,
                        isMomentum: event.momentumPhase == .began || event.momentumPhase == .changed,
                        isDiscrete: !isPrecise && event.phase == [] && event.momentumPhase == [],
                        viewportPt: canvas.bounds.size
                    )
                }
                canvas.inputContext?.invalidateCharacterCoordinates()
                canvas.requestRender(immediateWake: true)
                return nil
            }

            canvas.renderHooks = CompositorRenderHooks(
                preGlass: { [weak store, weak sceneController] pass in
                    guard let store, let sceneController else { return 0 }
                    let vpPt = CGSize(
                        width: CGFloat(pass.viewportPx.x) / CGFloat(max(1.0, pass.scale)),
                        height: CGFloat(pass.viewportPx.y) / CGFloat(max(1.0, pass.scale))
                    )
                    return store.encodePreGlass(pass: pass, sceneController: sceneController, viewportPt: vpPt)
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

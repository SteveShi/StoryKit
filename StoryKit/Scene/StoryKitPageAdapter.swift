import AppKit
import CoreGraphics
import ZeroKitCore
import ZeroKitMac

/// macOS `ZeroKitPageController` bridge for `StoryKitSceneController`, unlocking:
/// - Simultaneous 2D free trackpad scroll (`handleFreeScroll`)
/// - Native macOS `NSTextInputClient` CJK IME for Seed, Town Search & Rename text inputs
@MainActor
public final class StoryKitPageAdapter: ZeroKitPageController {
    public let sceneController: StoryKitSceneController
    private var lastPointerPt: CGPoint = .zero

    public init(_ sceneController: StoryKitSceneController) {
        self.sceneController = sceneController
    }

    public func step(dt: Float, viewportPt: CGSize, now: CFTimeInterval) -> Bool {
        sceneController.step(dt: dt, viewportPt: viewportPt, now: now)
    }

    public func buildScene(
        ctx: RenderContext,
        viewportPt: CGSize,
        scale: Float,
        isLightMode: Bool,
        hoveredID: String?,
        focusedID: String?,
        pointerPt: CGPoint?
    ) {
        let insets = ZeroKitEdgeInsets(
            top: ctx.topSafeAreaPt,
            leading: ctx.leadingSafeAreaPt,
            bottom: 0,
            trailing: ctx.trailingSafeAreaPt
        )
        let input = ZeroKitFrameInput(
            viewportPt: viewportPt,
            safeArea: insets,
            scale: scale,
            isLightMode: isLightMode,
            hoveredID: hoveredID,
            focusedID: focusedID,
            pressedID: ctx.pressedElementID,
            pointerPt: pointerPt
        )
        sceneController.buildScene(ctx: ctx, input: input)
    }

    public func handleAction(id: String, pointPt: CGPoint, modifiers: KeyModifiers, clickCount: Int) {
        sceneController.handleAction(id: id, pointPt: pointPt, modifiers: modifiers, clickCount: clickCount)
    }

    public func handleHover(id: String?, pointerPt: CGPoint?) {
        if let pt = pointerPt { lastPointerPt = pt }
        sceneController.handleHover(id: id, pointerPt: pointerPt)
    }

    public func handlePointerDown(pointPt: CGPoint, clickCount: Int, modifiers: KeyModifiers) -> Bool {
        lastPointerPt = pointPt
        return sceneController.handlePointerDown(pointPt: pointPt, clickCount: clickCount, modifiers: modifiers)
    }

    public func handlePointerDrag(pointPt: CGPoint) {
        lastPointerPt = pointPt
        sceneController.handlePointerDrag(pointPt: pointPt)
    }

    public func handlePointerUp(pointPt: CGPoint) {
        lastPointerPt = pointPt
        sceneController.handlePointerUp(pointPt: pointPt, cancelled: false)
    }

    public func cancelActiveGestures() {
        sceneController.handlePointerUp(pointPt: lastPointerPt, cancelled: true)
    }

    public func handleKeyDown(_ event: KeyEvent) -> Bool {
        sceneController.handleKeyDown(event)
    }

    public func handleVerticalScroll(
        deltaY: Float,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        isPrecise: Bool,
        viewportPt: CGSize
    ) {
        sceneController.handleScroll(
            deltaX: 0,
            deltaY: deltaY,
            isGestureActive: phase == .began || phase == .changed,
            isGestureEnded: phase == .ended || phase == .cancelled,
            isMomentum: momentumPhase == .began || momentumPhase == .changed,
            isDiscrete: !isPrecise && phase == [] && momentumPhase == [],
            viewportPt: viewportPt
        )
    }

    public func handleHorizontalScroll(
        zoneID: String,
        deltaX: Float,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        isPrecise: Bool,
        viewportPt: CGSize
    ) {
        sceneController.handleScroll(
            deltaX: deltaX,
            deltaY: 0,
            isGestureActive: phase == .began || phase == .changed,
            isGestureEnded: phase == .ended || phase == .cancelled,
            isMomentum: momentumPhase == .began || momentumPhase == .changed,
            isDiscrete: !isPrecise && phase == [] && momentumPhase == [],
            viewportPt: viewportPt
        )
    }

    public func handleFreeScroll(
        deltaX: Float,
        deltaY: Float,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        isPrecise: Bool,
        viewportPt: CGSize
    ) {
        sceneController.handleScroll(
            deltaX: deltaX,
            deltaY: deltaY,
            isGestureActive: phase == .began || phase == .changed,
            isGestureEnded: phase == .ended || phase == .cancelled,
            isMomentum: momentumPhase == .began || momentumPhase == .changed,
            isDiscrete: !isPrecise && phase == [] && momentumPhase == [],
            viewportPt: viewportPt
        )
    }

    public func handlePinch(magnificationDelta: Float, phase: NSEvent.Phase, timestamp: Double) {
        sceneController.handlePinch(
            magnificationDelta: magnificationDelta,
            centerPt: lastPointerPt,
            began: phase == .began,
            ended: phase == .ended || phase == .cancelled
        )
    }

    // MARK: - Native macOS NSTextInputClient Forwarding

    public var activeTextInputContext: ActiveTextInputContext? {
        sceneController.activeTextInputContext
    }

    public func readActiveTextEditor() -> TextEditorState? {
        sceneController.readActiveTextEditor()
    }

    public func mutateActiveTextEditor(_ mutate: (inout TextEditorState) -> Void) {
        sceneController.mutateActiveTextEditor(mutate)
    }

    public func handleTextInputSubmit() {
        sceneController.handleTextInputSubmit()
    }

    public var modalMinZOrder: Int? { sceneController.modalMinZOrder }
}

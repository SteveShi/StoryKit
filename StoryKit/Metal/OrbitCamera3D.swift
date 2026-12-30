import CoreGraphics
import Foundation
import simd

/// Smooth 120 Hz damped 3D orbit camera shared by Holo (World 3D Hologram) and Town3D (Settlement 3D Sandbox).
/// Uses right-handed world space (+X east, +Y up, +Z south) and Metal clip space (Z in [0, 1]).
@MainActor
public final class OrbitCamera3D {
    // Current smoothed state
    public var target: SIMD3<Float> = .zero
    public var azimuth: Float = 0.62        // radians around +Y
    public var elevation: Float = 0.56      // radians above XZ plane
    public var distance: Float = 115.0

    // Spring/damped goals
    public var targetGoal: SIMD3<Float> = .zero
    public var azimuthGoal: Float = 0.62
    public var elevationGoal: Float = 0.56
    public var distanceGoal: Float = 115.0

    // Bounds
    public var minDistance: Float = 12.0
    public var maxDistance: Float = 260.0
    public var minElevation: Float = 0.14
    public var maxElevation: Float = 1.48
    public var panHalfExtent: SIMD2<Float> = SIMD2<Float>(70, 70)
    public var fovYRad: Float = 42.0 * .pi / 180.0
    public var nearPlane: Float = 0.4
    public var farPlane: Float = 650.0

    public init() {}

    public func reset(
        target: SIMD3<Float> = .zero,
        azimuth: Float = 0.62,
        elevation: Float = 0.56,
        distance: Float = 115.0,
        minDist: Float = 12.0,
        maxDist: Float = 260.0,
        panLimit: SIMD2<Float> = SIMD2<Float>(70, 70),
        animated: Bool = false
    ) {
        self.minDistance = minDist
        self.maxDistance = maxDist
        self.panHalfExtent = panLimit
        self.targetGoal = target
        self.azimuthGoal = azimuth
        self.elevationGoal = max(minElevation, min(maxElevation, elevation))
        self.distanceGoal = max(minDist, min(maxDist, distance))
        if !animated {
            self.target = targetGoal
            self.azimuth = azimuthGoal
            self.elevation = elevationGoal
            self.distance = distanceGoal
        }
    }

    public func orbit(deltaScreenX: Float, deltaScreenY: Float) {
        azimuthGoal -= deltaScreenX * 0.0065
        elevationGoal = max(minElevation, min(maxElevation, elevationGoal + deltaScreenY * 0.0055))
    }

    public func pan(deltaScreenX: Float, deltaScreenY: Float) {
        let scale = distance * 0.0014
        let cosA = cos(azimuth)
        let sinA = sin(azimuth)
        // Camera right = (cosA, 0, -sinA), forward on XZ = (-sinA, 0, -cosA)
        let right = SIMD3<Float>(cosA, 0, -sinA)
        let forward = SIMD3<Float>(-sinA, 0, -cosA)
        targetGoal -= right * (deltaScreenX * scale)
        targetGoal += forward * (deltaScreenY * scale)
        clampTarget()
    }

    public func zoom(factor: Float) {
        guard factor.isFinite, factor > 0.05 else { return }
        distanceGoal = max(minDistance, min(maxDistance, distanceGoal / factor))
    }

    public func flyTo(groundPoint: SIMD3<Float>, zoomFactor: Float = 0.72) {
        targetGoal = SIMD3<Float>(groundPoint.x, groundPoint.y, groundPoint.z)
        clampTarget()
        distanceGoal = max(minDistance, min(maxDistance, distanceGoal * zoomFactor))
    }

    private func clampTarget() {
        targetGoal.x = max(-panHalfExtent.x, min(panHalfExtent.x, targetGoal.x))
        targetGoal.z = max(-panHalfExtent.y, min(panHalfExtent.y, targetGoal.z))
    }

    /// Advances smooth exponential damping; returns `true` while still moving so ZeroKit drops to 0 Hz when settled.
    public func step(dt: Float) -> Bool {
        let k = min(1.0, 1.0 - exp(-max(0.001, dt) * 16.0))
        target += (targetGoal - target) * k
        azimuth += (azimuthGoal - azimuth) * k
        elevation += (elevationGoal - elevation) * k
        distance += (distanceGoal - distance) * k

        let settled =
            simd_length(targetGoal - target) < 0.005 &&
            abs(azimuthGoal - azimuth) < 0.0004 &&
            abs(elevationGoal - elevation) < 0.0004 &&
            abs(distanceGoal - distance) < 0.01
        if settled {
            target = targetGoal
            azimuth = azimuthGoal
            elevation = elevationGoal
            distance = distanceGoal
            return false
        }
        return true
    }

    public var eyePosition: SIMD3<Float> {
        let cosE = cos(elevation)
        let sinE = sin(elevation)
        let sinA = sin(azimuth)
        let cosA = cos(azimuth)
        return target + SIMD3<Float>(sinA * cosE, sinE, cosA * cosE) * distance
    }

    public func viewMatrix() -> simd_float4x4 {
        Self.lookAt(eye: eyePosition, center: target, up: SIMD3<Float>(0, 1, 0))
    }

    public func projectionMatrix(aspect: Float) -> simd_float4x4 {
        Self.perspectiveMetal(fovY: fovYRad, aspect: max(0.1, aspect), near: nearPlane, far: farPlane)
    }

    public func viewProjectionMatrix(viewportPt: CGSize) -> simd_float4x4 {
        let aspect = Float(max(1.0, viewportPt.width) / max(1.0, viewportPt.height))
        return projectionMatrix(aspect: aspect) * viewMatrix()
    }

    /// Projects a 3D world point to top-left screen coordinates in points. Returns `nil` if behind camera.
    public func project(_ worldPos: SIMD3<Float>, viewportPt: CGSize) -> CGPoint? {
        let vp = viewProjectionMatrix(viewportPt: viewportPt)
        let clip = vp * SIMD4<Float>(worldPos.x, worldPos.y, worldPos.z, 1.0)
        guard clip.w > 0.05 else { return nil }
        let ndc = SIMD3<Float>(clip.x, clip.y, clip.z) / clip.w
        guard ndc.z >= 0.0, ndc.z <= 1.0, abs(ndc.x) <= 1.15, abs(ndc.y) <= 1.15 else { return nil }
        let sx = (Double(ndc.x) * 0.5 + 0.5) * Double(viewportPt.width)
        let sy = (0.5 - Double(ndc.y) * 0.5) * Double(viewportPt.height)
        return CGPoint(x: sx, y: sy)
    }

    /// Intersects a screen-space click ray with the horizontal plane `y = planeY`.
    public func intersectGroundPlane(screenPt: CGPoint, viewportPt: CGSize, planeY: Float = 0.0) -> SIMD3<Float>? {
        guard viewportPt.width > 1, viewportPt.height > 1 else { return nil }
        let ndcX = Float(screenPt.x / viewportPt.width) * 2.0 - 1.0
        let ndcY = 1.0 - Float(screenPt.y / viewportPt.height) * 2.0
        let invVP = viewProjectionMatrix(viewportPt: viewportPt).inverse
        let nearClip = invVP * SIMD4<Float>(ndcX, ndcY, 0.0, 1.0)
        let farClip = invVP * SIMD4<Float>(ndcX, ndcY, 1.0, 1.0)
        guard abs(nearClip.w) > 1e-5, abs(farClip.w) > 1e-5 else { return nil }
        let p0 = SIMD3<Float>(nearClip.x, nearClip.y, nearClip.z) / nearClip.w
        let p1 = SIMD3<Float>(farClip.x, farClip.y, farClip.z) / farClip.w
        let dir = p1 - p0
        guard abs(dir.y) > 1e-5 else { return nil }
        let t = (planeY - p0.y) / dir.y
        guard t > 0 else { return nil }
        return p0 + dir * t
    }

    // MARK: - Matrix Helpers (Right-handed Metal clip Z in [0, 1])

    public static func lookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let f = simd_normalize(center - eye)
        let s = simd_normalize(simd_cross(f, up))
        let u = simd_cross(s, f)
        return simd_float4x4(columns: (
            SIMD4<Float>(s.x, u.x, -f.x, 0),
            SIMD4<Float>(s.y, u.y, -f.y, 0),
            SIMD4<Float>(s.z, u.z, -f.z, 0),
            SIMD4<Float>(-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)
        ))
    }

    public static func perspectiveMetal(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let yScale = 1.0 / tan(fovY * 0.5)
        let xScale = yScale / aspect
        let zRange = far - near
        let zScale = -(far) / zRange
        let wzScale = -(far * near) / zRange
        return simd_float4x4(columns: (
            SIMD4<Float>(xScale, 0, 0, 0),
            SIMD4<Float>(0, yScale, 0, 0),
            SIMD4<Float>(0, 0, zScale, -1),
            SIMD4<Float>(0, 0, wzScale, 0)
        ))
    }
}

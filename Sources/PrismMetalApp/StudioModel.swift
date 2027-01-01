import Foundation
import Observation
import PrismMetalCore

/// Everything the controls edit, and what the viewport reports back.
@MainActor @Observable
final class StudioModel {
    static let sampleLimit = 4096

    var preset = ScenePreset.cornell {
        didSet { if preset != oldValue { load() } }
    }
    private(set) var scene: PrismMetalCore.Scene
    var camera: OrbitCamera

    var maxBounces = 8.0
    var glassIOR: Float = 1.5
    var exposure: Float = 0
    var denoise = true

    /// While the camera moves, the viewport trades resolution for speed.
    var isInteracting = false

    var sampleCount = 0
    var deviceName = ""
    var errorMessage: String?
    /// Renders the viewport's accumulated image. Set by the viewport once the GPU is ready.
    @ObservationIgnored var exportImage: (() throws -> RenderImage)?

    init() {
        let scene = ScenePreset.cornell.makeScene()
        self.scene = scene
        camera = scene.camera
    }

    var traceSettings: TraceSettings { TraceSettings(maxBounces: Int(maxBounces), glassIOR: glassIOR) }
    var displaySettings: DisplaySettings { DisplaySettings(exposure: exposure, denoise: denoise) }

    private func load() {
        scene = preset.makeScene()
        camera = scene.camera
    }

    func orbit(x: Float, y: Float) {
        camera.azimuth = (camera.azimuth - x * 0.008).remainder(dividingBy: 2 * .pi)
        // The camera stays above the floor and short of the pole.
        camera.elevation = min(max(camera.elevation + y * 0.008, 0), 1.5)
    }

    /// Moves the camera towards the target and keeps the same point in focus.
    func zoom(by factor: Float) {
        let distance = min(max(camera.distance / factor, 0.4 * scene.camera.distance), 2.5 * scene.camera.distance)
        camera.focusDistance = max(camera.focusDistance + distance - camera.distance, 0.5)
        camera.distance = distance
    }

    func resetCamera() { camera = scene.camera }

    func exportPNG() -> PNGDocument? {
        guard let exportImage else { return nil }
        do {
            return PNGDocument(data: try exportImage().pngData())
        } catch {
            errorMessage = "\(error)"
            return nil
        }
    }
}

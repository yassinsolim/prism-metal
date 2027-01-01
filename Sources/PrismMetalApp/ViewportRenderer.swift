import MetalKit
import PrismMetalCore

/// Adds one sample per pixel on every frame, and starts over when anything that affects the light changes.
@MainActor
final class ViewportRenderer: NSObject, MTKViewDelegate {
    private static let maximumPixels = 1_200_000.0
    private static let maximumFramesInFlight = 2

    /// Whatever invalidates the accumulated light.
    private struct TraceKey: Equatable {
        var preset: ScenePreset
        var camera: OrbitCamera
        var settings: TraceSettings
    }

    private let model: StudioModel
    private var renderer: MetalRenderer?
    private var scene: GPUScene?
    private var accumulator: Accumulator?
    private var tracedKey: TraceKey?
    private var shownDisplay: DisplaySettings?
    private var framesInFlight = 0

    init(model: StudioModel) { self.model = model }

    func start(_ view: MTKView) async {
        guard renderer == nil else { return }
        do {
            let created = try await Task.detached { try MetalRenderer(library: .bundle(.main)) }.value
            renderer = created
            view.device = created.device
            model.deviceName = created.name
            model.exportImage = { [weak self] in
                guard let self, let accumulator = self.accumulator else { throw RenderError.image("nothing is rendered yet") }
                return try created.develop(accumulator, display: self.model.displaySettings)
            }
        } catch {
            model.errorMessage = "\(error)"
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let renderer, model.errorMessage == nil, framesInFlight < Self.maximumFramesInFlight,
              let size = renderSize(of: view) else { return }
        do {
            try prepare(renderer, size: size)
            guard let scene, let accumulator else { return }
            let isConverged = accumulator.sampleCount >= StudioModel.sampleLimit
            if isConverged, shownDisplay == model.displaySettings { return }

            let drawableSize = CGSize(width: size.width, height: size.height)
            if view.drawableSize != drawableSize { view.drawableSize = drawableSize }
            guard let drawable = view.currentDrawable, drawable.texture.width == size.width,
                  drawable.texture.height == size.height, let commands = renderer.queue.makeCommandBuffer() else { return }
            if !isConverged {
                try renderer.encodeSample(scene, camera: model.camera, settings: model.traceSettings,
                                          into: accumulator, in: commands)
            }
            try renderer.encodePresent(accumulator, display: model.displaySettings, to: drawable.texture, in: commands)
            commands.present(drawable)
            commands.addCompletedHandler { [weak self] commands in
                let failure = commands.error?.localizedDescription
                Task { @MainActor in self?.frameCompleted(failure) }
            }
            framesInFlight += 1
            commands.commit()
            shownDisplay = model.displaySettings
            model.sampleCount = accumulator.sampleCount
        } catch {
            model.errorMessage = "\(error)"
        }
    }

    private func prepare(_ renderer: MetalRenderer, size: PixelSize) throws {
        let key = TraceKey(preset: model.preset, camera: model.camera, settings: model.traceSettings)
        if scene == nil || tracedKey?.preset != key.preset { scene = try renderer.makeScene(model.scene) }
        if accumulator?.size != size {
            accumulator = try renderer.makeAccumulator(size)
        } else if tracedKey != key {
            accumulator?.reset()
        }
        tracedKey = key
    }

    private func frameCompleted(_ failure: String?) {
        framesInFlight -= 1
        if let failure { model.errorMessage = failure }
    }

    /// The view's own resolution up to a limit, and half of that while the camera moves.
    private func renderSize(of view: MTKView) -> PixelSize? {
        #if os(macOS)
        let scale = view.window?.backingScaleFactor ?? 1
        #else
        let scale = view.contentScaleFactor
        #endif
        let width = view.bounds.width * scale, height = view.bounds.height * scale
        guard width >= 1, height >= 1 else { return nil }
        let reduction = min(1, (Self.maximumPixels / (width * height)).squareRoot()) * (model.isInteracting ? 0.5 : 1)
        return PixelSize(max(Int(width * reduction), 1), max(Int(height * reduction), 1))
    }
}

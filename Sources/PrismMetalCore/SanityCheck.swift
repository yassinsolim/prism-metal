/// Checks that a renderer's output is physically plausible, independent of any reference image.
public enum SanityCheck {
    public static func run(_ renderer: Renderer) throws -> [CheckResult] {
        try cornellBox(renderer) + [furnace(renderer, "matte", .matte(.one)), furnace(renderer, "glass", .glass())]
    }

    /// Validity of the picture, and the colour that the side walls cast on the floor.
    public static func cornellBox(_ renderer: Renderer, samples: Int = 96) throws -> [CheckResult] {
        let scene = ScenePreset.cornell.makeScene(), size = PixelSize(96, 96)
        func film(bounces: Int) throws -> Film {
            try renderer.trace(scene, camera: scene.camera, settings: TraceSettings(maxBounces: bounces), size: size, samples: samples)
        }
        let full = try film(bounces: 8), direct = try film(bounces: 1)

        let invalid = full.radiance.filter { !($0.min() >= 0 && $0.max() < .infinity) }.count
        let values = full.radiance.map { luminance($0.xyz) }
        let mean = values.reduce(0, +) / Float(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count)

        // Direct light is subtracted, so only light that bounced off another surface remains.
        func bounced(_ point: SIMD3<Float>) -> SIMD3<Float> {
            guard let pixel = scene.camera.project(point, in: size) else { return .zero }
            return full.mean(aroundX: pixel.x, y: pixel.y, radius: 3) - direct.mean(aroundX: pixel.x, y: pixel.y, radius: 3)
        }
        let left = bounced(SIMD3(-0.8, 1.2, -1)), right = bounced(SIMD3(0.8, 1.2, -1))
        func ratio(_ c: SIMD3<Float>) -> Float { c.x / max(c.y, 1e-6) }
        return [
            CheckResult(name: "cornell: no NaN, infinite or negative pixels", passed: invalid == 0, detail: "\(invalid) invalid pixels"),
            CheckResult(name: "cornell: image has contrast", passed: mean > 0.05 && variance > 0.01,
                        detail: "mean luminance \(mean), variance \(variance)"),
            CheckResult(name: "cornell: walls colour the indirect light",
                        passed: left.min() > 0 && right.min() > 0 && ratio(left) > 1.3 * ratio(right),
                        detail: "red/green \(ratio(left)) by the crimson wall, \(ratio(right)) by the emerald wall"),
        ]
    }

    /// A lossless object in uniform light must be invisible: it returns exactly the light it receives.
    public static func furnace(_ renderer: Renderer, _ name: String, _ material: Material) throws -> CheckResult {
        let scene = Scene(primitives: [.sphere(center: .zero, radius: 1)], materials: [material],
                          sky: Sky(horizon: .one, zenith: .one), camera: OrbitCamera(target: .zero, distance: 3))
        let film = try renderer.trace(scene, camera: scene.camera, settings: TraceSettings(), size: PixelSize(48, 48), samples: 64)
        let center = film.mean(aroundX: 24, y: 24, radius: 12)
        let error = max(abs(center.max() - 1), abs(center.min() - 1))
        return CheckResult(name: "furnace: \(name) sphere conserves energy", passed: error < 0.01,
                           detail: "radiance \(center.x), expected 1")
    }
}

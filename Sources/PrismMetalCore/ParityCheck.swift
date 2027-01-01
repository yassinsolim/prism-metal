/// Outcome of one check.
public struct CheckResult: Sendable {
    public var name: String
    public var passed: Bool
    public var detail: String
}

extension Ray {
    /// Reproducible rays from random points around the built-in scenes in all directions.
    public static func scattered(count: Int, seed: UInt64) -> [Ray] {
        var random = PCG32(seed: seed, stream: 7)
        return (0..<count).map { _ in
            let origin = SIMD3(random.uniform() * 6 - 3, random.uniform() * 4 + 0.01, random.uniform() * 6 - 3)
            let y = random.uniform() * 2 - 1, turn = cosSinTurn(random.uniform())
            let radius = max(0, 1 - y * y).squareRoot()
            return Ray(origin: origin, direction: unit(SIMD3(radius * turn.x, y, radius * turn.y)))
        }
    }
}

#if canImport(Metal)
/// Compares the Metal kernels with the CPU reference.
public enum ParityCheck {
    /// Covers `pow` in the sRGB encoding, which the two platforms round differently. All other
    /// results must be identical bit for bit.
    static let displayTolerance: Float = 1e-5

    public static func run(_ renderer: MetalRenderer, raysPerScene: Int = 10_000) throws -> [CheckResult] {
        let presets = ScenePreset.allCases.map { (preset: $0, scene: $0.makeScene()) }
        return try [random(renderer)]
            + presets.map { try raycast(renderer, $0.scene, name: $0.preset.rawValue, count: raysPerScene) }
            + presets.flatMap { try pathTrace(renderer, $0.scene, name: $0.preset.rawValue) }
    }

    private static func random(_ renderer: MetalRenderer) throws -> CheckResult {
        let count = 4096
        let gpu = try renderer.randomDraws(count: count, sample: 11, seed: 42)
        let equal = gpu.indices.filter { i in
            var random = PCG32(pixel: UInt32(i), sample: 11, seed: 42)
            return gpu[i] == SIMD4(random.next(), random.next(), random.next(), random.next())
        }.count
        return CheckResult(name: "pcg32_parity", passed: equal == count, detail: "\(equal) of \(count) generators identical")
    }

    private static func raycast(_ renderer: MetalRenderer, _ scene: Scene, name: String, count: Int) throws -> CheckResult {
        let rays = Ray.scattered(count: count, seed: 1)
        let gpu = try renderer.cast(rays, in: scene), cpu = scene.closestHits(rays)
        var identical = 0
        for i in rays.indices {
            let hit = cpu[i]
            let normal = hit.isMiss ? .zero
                : scene.primitives[Int(hit.primitive)].normal(at: rays[i].origin + rays[i].direction * hit.t)
            if gpu[i].primitive == hit.primitive, gpu[i].t.bitPattern == hit.t.bitPattern, gpu[i].normal.xyz == normal {
                identical += 1
            }
        }
        let hits = cpu.filter { !$0.isMiss }.count
        return CheckResult(name: "bvh_raycast_parity \(name)", passed: identical == count && hits > 0,
                           detail: "\(identical) of \(count) rays identical (\(hits) hits)")
    }

    /// The scene's own view, then a variant that overrides the glass, lens and bounce limit.
    private static func pathTrace(_ renderer: MetalRenderer, _ scene: Scene, name: String) throws -> [CheckResult] {
        let size = PixelSize(61, 47), samples = 4, cpu = ReferenceTracer()
        var lens = scene.camera
        lens.apertureRadius = 0.11
        lens.focusDistance = lens.distance * 0.9
        let variants = [("", scene.camera, TraceSettings(seed: 3)),
                        (" (lens, IOR 1.9, 3 bounces)", lens, TraceSettings(maxBounces: 3, glassIOR: 1.9, seed: 9))]
        var results: [CheckResult] = []
        for (label, camera, settings) in variants {
            let expected = cpu.trace(scene, camera: camera, settings: settings, size: size, samples: samples)
            let actual = try renderer.trace(scene, camera: camera, settings: settings, size: size, samples: samples)
            results.append(compare("path_trace_accumulate \(name)\(label)", actual.radiance + actual.guides,
                                   expected.radiance + expected.guides, tolerance: 0))
            guard label.isEmpty else { continue }
            for denoise in [false, true] {
                let display = DisplaySettings(exposure: 0.5, denoise: denoise)
                results.append(compare("\(denoise ? "atrous_denoise + " : "")tonemap_present \(name)",
                                       try renderer.develop(expected, display: display).pixels,
                                       cpu.develop(expected, display: display).pixels, tolerance: displayTolerance))
            }
        }
        return results
    }

    private static func compare(_ name: String, _ actual: [SIMD4<Float>], _ expected: [SIMD4<Float>],
                                tolerance: Float) -> CheckResult {
        var largest: Float = 0
        var identical = 0
        for (a, b) in zip(actual, expected) {
            for i in 0..<4 {
                if a[i] == b[i] { identical += 1 }
                // A NaN on either side must not pass.
                let difference = abs(a[i] - b[i])
                largest = difference.isNaN ? .infinity : max(largest, difference)
            }
        }
        return CheckResult(name: name, passed: actual.count == expected.count && largest <= tolerance,
                           detail: "\(identical) of \(4 * expected.count) values identical, max error \(largest)")
    }
}
#endif

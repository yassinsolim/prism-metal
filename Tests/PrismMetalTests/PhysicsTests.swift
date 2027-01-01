import XCTest
@testable import PrismMetalCore

final class PhysicsTests: XCTestCase {
    // MARK: Random numbers

    /// The first outputs of the reference implementation's demo, pcg32_srandom(42, 54).
    func testPCG32MatchesTheReferenceImplementation() {
        var random = PCG32(seed: 42, stream: 54)
        XCTAssertEqual((0..<6).map { _ in random.next() },
                       [0xa15c02b7, 0x7b47f409, 0xba1d3330, 0x83d2f293, 0xbfa4784b, 0xcbed606e])
    }

    /// The first draw of every pixel, which is what neighbouring seeds would correlate.
    func testFirstDrawsAreUniformAcrossPixelsAndSamples() {
        let count = 64_000, bins = 64
        for pixelVaries in [true, false] {
            var histogram = [Int](repeating: 0, count: bins)
            var serial: Double = 0, previous = 0.5
            for i in 0..<count {
                var random = PCG32(pixel: pixelVaries ? UInt32(i) : 17, sample: pixelVaries ? 0 : UInt32(i), seed: 1)
                let value = Double(random.uniform())
                XCTAssertTrue(value >= 0 && value < 1)
                histogram[Int(value * Double(bins))] += 1
                serial += (value - 0.5) * (previous - 0.5)
                previous = value
            }
            let expected = Double(count / bins)
            let chiSquared = histogram.reduce(0) { $0 + pow(Double($1) - expected, 2) / expected }
            // 63 degrees of freedom: mean 63, standard deviation 11.2.
            XCTAssertLessThan(chiSquared, 120)
            XCTAssertGreaterThan(chiSquared, 25)
            XCTAssertEqual(serial / Double(count) * 12, 0, accuracy: 0.02, "neighbours are uncorrelated")
        }
    }

    // MARK: Glass

    func testSchlickReflectance() {
        XCTAssertEqual(Dielectric.reflectance(cosine: 1, eta: 1 / 1.5), 0.04, accuracy: 1e-6)
        XCTAssertEqual(Dielectric.reflectance(cosine: 1, eta: 1.5), 0.04, accuracy: 1e-6)
        XCTAssertEqual(Dielectric.reflectance(cosine: 0, eta: 1 / 1.5), 1)
        XCTAssertEqual(Dielectric.reflectance(cosine: 0.1, eta: 1), 0, "index-matched glass is invisible")

        // Against the exact Fresnel equations.
        for step in 1...20 {
            let cosine = Float(step) / 20, eta: Float = 1 / 1.5
            let transmitted = (1 - eta * eta * (1 - cosine * cosine)).squareRoot()
            let s = (eta * cosine - transmitted) / (eta * cosine + transmitted)
            let p = (cosine - eta * transmitted) / (cosine + eta * transmitted)
            XCTAssertEqual(Dielectric.reflectance(cosine: cosine, eta: eta), (s * s + p * p) / 2, accuracy: 0.05)
        }
    }

    func testSnellAndTotalInternalReflection() throws {
        let normal = SIMD3<Float>(0, 1, 0)
        func incident(_ degrees: Float) -> SIMD3<Float> { SIMD3(sin(degrees * .pi / 180), -cos(degrees * .pi / 180), 0) }

        let entering = try XCTUnwrap(Dielectric.refract(incident(30), normal: normal, eta: 1 / 1.5))
        XCTAssertEqual(entering.x, 0.5 / 1.5, accuracy: 1e-6, "sin of the refracted angle")
        XCTAssertLessThan(entering.y, 0)
        let straight = try XCTUnwrap(Dielectric.refract(incident(0), normal: normal, eta: 1.5))
        XCTAssertEqual(straight.y, -1, accuracy: 1e-6)

        // The critical angle of glass with an index of 1.5 is 41.81 degrees.
        XCTAssertNotNil(Dielectric.refract(incident(41.7), normal: normal, eta: 1.5))
        XCTAssertNil(Dielectric.refract(incident(41.9), normal: normal, eta: 1.5))
        XCTAssertEqual(Dielectric.reflectance(cosine: cos(41.9 * .pi / 180), eta: 1.5), 1)
        XCTAssertLessThan(Dielectric.reflectance(cosine: cos(40 * .pi / 180), eta: 1.5), 1)
    }

    /// Glass with inward normals would refract as if leaving on entry.
    func testGlassPrismHasOutwardNormals() {
        let gallery = ScenePreset.gallery.makeScene()
        let faces = gallery.primitives.filter {
            $0.kind == Primitive.Kind.triangle && gallery.materials[Int($0.material)].kind == Material.Kind.glass
        }
        XCTAssertEqual(faces.count, 8)
        let middle = faces.reduce(SIMD3<Float>.zero) { $0 + $1.a.xyz + ($1.b.xyz + $1.c.xyz) / 3 } / Float(faces.count)
        for face in faces {
            XCTAssertGreaterThan(dot(face.normal(at: .zero), face.a.xyz - middle), 0)
        }
    }

    // MARK: Light transport

    func testCornellBoxAndFurnace() throws {
        for result in try SanityCheck.run(ReferenceTracer()) {
            XCTAssertTrue(result.passed, "\(result.name): \(result.detail)")
        }
    }

    func testGlossySurfacesNeverCreateEnergy() {
        for roughness: Float in [0.05, 0.2, 0.5, 1] {
            for metallic: Float in [0, 1] {
                let scene = Scene(primitives: [.sphere(center: .zero, radius: 1)],
                                  materials: [.glossy(.one, metallic: metallic, roughness: roughness)],
                                  sky: Sky(horizon: .one, zenith: .one), camera: OrbitCamera(target: .zero, distance: 3))
                let film = ReferenceTracer().trace(scene, camera: scene.camera, settings: TraceSettings(),
                                                   size: PixelSize(32, 32), samples: 128)
                let center = film.mean(aroundX: 16, y: 16, radius: 8).x
                XCTAssertLessThan(center, 1.02, "roughness \(roughness), metallic \(metallic)")
                if roughness < 0.3 { XCTAssertGreaterThan(center, 0.9, "roughness \(roughness), metallic \(metallic)") }
            }
        }
    }

    /// At roughness 1, GGX with correlated masking reflects 1 - ln 2 of uniform light at normal incidence.
    func testGGXMatchesItsClosedFormAlbedo() {
        let scene = Scene(primitives: [.sphere(center: .zero, radius: 1)], materials: [.metal(.one, roughness: 1)],
                          sky: Sky(horizon: .one, zenith: .one),
                          camera: OrbitCamera(target: .zero, distance: 20, fieldOfView: 0.005))
        let film = ReferenceTracer().trace(scene, camera: scene.camera, settings: TraceSettings(), size: PixelSize(32, 32), samples: 256)
        XCTAssertEqual(film.mean(aroundX: 16, y: 16, radius: 16).x, 1 - log(Float(2)), accuracy: 0.003)
    }

    /// The irradiance under a small square light has a closed form, E = L A cos cos / d^2.
    func testDirectLightMatchesTheAnalyticValue() {
        let h: Float = 0.05, height: Float = 2
        let light = [SIMD3(-h, height, -h), SIMD3(h, height, -h), SIMD3(h, height, h), SIMD3(-h, height, h)]
        let ground = [SIMD3<Float>(-50, 0, 50), SIMD3(50, 0, 50), SIMD3(50, 0, -50), SIMD3(-50, 0, -50)]
        let scene = Scene(primitives: [
            .triangle(light[0], light[1], light[2], material: 1), .triangle(light[0], light[2], light[3], material: 1),
            .triangle(ground[0], ground[1], ground[2]), .triangle(ground[0], ground[2], ground[3]),
        ], materials: [.matte(SIMD3(repeating: 0.5)), .emissive(SIMD3(repeating: 100))],
           camera: OrbitCamera(target: .zero, elevation: 0.5, distance: 1, fieldOfView: 0.02))
        let film = ReferenceTracer().trace(scene, camera: scene.camera, settings: TraceSettings(maxBounces: 1),
                                           size: PixelSize(16, 16), samples: 64)
        let expected = 0.5 / Float.pi * 100 * (4 * h * h) / (height * height)
        XCTAssertEqual(film.mean(aroundX: 8, y: 8, radius: 8).x, expected, accuracy: expected * 0.01)
    }

    /// The same for a sphere, whose irradiance is pi L (r / d)^2 at any distance.
    func testSphereLightMatchesTheAnalyticValue() {
        let scene = Scene(primitives: [
            .sphere(center: SIMD3(0, 2, 0), radius: 0.8, material: 1),
            .triangle(SIMD3(-50, 0, 50), SIMD3(50, 0, 50), SIMD3(0, 0, -50)),
        ], materials: [.matte(SIMD3(repeating: 0.5)), .emissive(SIMD3(repeating: 3))],
           camera: OrbitCamera(target: .zero, elevation: 0.3, distance: 1, fieldOfView: 0.02))
        let film = ReferenceTracer().trace(scene, camera: scene.camera, settings: TraceSettings(maxBounces: 1),
                                           size: PixelSize(16, 16), samples: 256)
        let expected: Float = 0.5 * 3 * (0.8 / 2) * (0.8 / 2)
        XCTAssertEqual(film.mean(aroundX: 8, y: 8, radius: 8).x, expected, accuracy: expected * 0.01)
    }

    func testApertureBlursOnlyWhatIsOutOfFocus() {
        // A sharp edge between black and a light, at distance 4 from the camera.
        let edge = Scene(primitives: [.triangle(SIMD3(0, -20, 0), SIMD3(20, 0, 0), SIMD3(0, 20, 0))],
                         materials: [.emissive(.one)], camera: OrbitCamera(target: .zero, distance: 4))
        func mixedPixels(focus: Float) -> Int {
            var camera = edge.camera
            camera.apertureRadius = 0.2
            camera.focusDistance = focus
            let film = ReferenceTracer().trace(edge, camera: camera, settings: TraceSettings(), size: PixelSize(64, 64), samples: 32)
            return film.radiance.filter { $0.x > 0.05 && $0.x < 0.95 }.count
        }
        XCTAssertLessThanOrEqual(mixedPixels(focus: 4), 70)
        XCTAssertGreaterThan(mixedPixels(focus: 2), 300)
    }

    // MARK: Image

    func testDenoiserRemovesFirefliesAndKeepsFlatColour() throws {
        let scene = Scene(primitives: [.triangle(SIMD3(-50, -50, 0), SIMD3(50, -50, 0), SIMD3(0, 90, 0))],
                          materials: [.emissive(SIMD3(repeating: 0.25))], camera: OrbitCamera(target: .zero, distance: 4))
        let tracer = ReferenceTracer()
        var flat = tracer.trace(scene, camera: scene.camera, settings: TraceSettings(), size: PixelSize(16, 16), samples: 1)
        let plain = tracer.develop(flat, display: DisplaySettings())
        flat.radiance[8 * 16 + 8] = SIMD4(500, 500, 500, 1)
        let filtered = tracer.develop(flat, display: DisplaySettings(denoise: true))
        for (a, b) in zip(plain.pixels, filtered.pixels) { XCTAssertEqual(a.x, b.x, accuracy: 1e-4) }
    }

    func testDenoiserReducesNoise() {
        let scene = ScenePreset.cornell.makeScene(), size = PixelSize(64, 64), tracer = ReferenceTracer()
        func film(_ samples: Int, seed: UInt32) -> Film {
            tracer.trace(scene, camera: scene.camera, settings: TraceSettings(seed: seed), size: size, samples: samples)
        }
        let truth = tracer.develop(film(512, seed: 1), display: DisplaySettings()), noisy = film(8, seed: 2)
        func error(_ denoise: Bool) -> Float {
            let image = tracer.develop(noisy, display: DisplaySettings(denoise: denoise))
            return zip(image.pixels, truth.pixels).reduce(0) { $0 + (($1.0 - $1.1) * ($1.0 - $1.1)).sum() }
        }
        XCTAssertLessThan(error(true), 0.6 * error(false))
    }

    func testTonemapStaysInRange() {
        XCTAssertEqual(Tonemap.aces(.zero), .zero)
        XCTAssertEqual(Tonemap.aces(SIMD3(repeating: 1e6)), .one)
        XCTAssertEqual(Tonemap.encodeSRGB(1), 1, accuracy: 1e-6)
        XCTAssertEqual(Tonemap.encodeSRGB(0.21404), 0.5, accuracy: 1e-4)
    }

    func testPPMBytes() {
        let image = RenderImage(size: PixelSize(2, 1), pixels: [SIMD4(1, 0.5, 0, 1), SIMD4(0, 0, 1, 1)])
        XCTAssertEqual(image.ppmData(), Data("P6\n2 1\n255\n".utf8) + Data([255, 128, 0, 0, 0, 255]))
    }
}

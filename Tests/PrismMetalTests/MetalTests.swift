#if canImport(Metal)
import Metal
@testable import PrismMetalCore
import XCTest

/// These tests need a GPU. Set PRISM_REQUIRE_GPU=1 to fail instead of skipping without one.
final class MetalTests: XCTestCase {
    private func makeRenderer(_ library: ShaderLibrary = .source) throws -> MetalRenderer {
        if MTLCreateSystemDefaultDevice() == nil, ProcessInfo.processInfo.environment["PRISM_REQUIRE_GPU"] != "1" {
            throw XCTSkip("no Metal device")
        }
        return try MetalRenderer(library: library)
    }

    private func assertAllPass(_ results: [CheckResult]) {
        XCTAssertFalse(results.isEmpty)
        for result in results { XCTAssertTrue(result.passed, "\(result.name): \(result.detail)") }
    }

    func testRuntimeCompiledKernelsMatchTheReference() throws {
        assertAllPass(try ParityCheck.run(makeRenderer()))
    }

    func testPrecompiledKernelsMatchTheReference() throws {
        guard let path = ProcessInfo.processInfo.environment["PRISM_METALLIB"] else {
            throw XCTSkip("PRISM_METALLIB is not set")
        }
        assertAllPass(try ParityCheck.run(makeRenderer(.metallib(URL(fileURLWithPath: path)))))
    }

    func testRenderedImagesArePlausible() throws {
        assertAllPass(try SanityCheck.run(makeRenderer()))
    }

    /// The comparison itself must notice a wrong kernel: two seeds give different pictures.
    func testDifferentSeedsGiveDifferentPictures() throws {
        let renderer = try makeRenderer(), scene = ScenePreset.cornell.makeScene(), size = PixelSize(32, 32)
        let gpu = try renderer.trace(scene, camera: scene.camera, settings: TraceSettings(seed: 1), size: size, samples: 2)
        let cpu = ReferenceTracer().trace(scene, camera: scene.camera, settings: TraceSettings(seed: 2), size: size, samples: 2)
        XCTAssertNotEqual(gpu.radiance, cpu.radiance)
    }

    /// What the app does when the camera moves: the old view must leave no trace.
    func testResetDropsTheOldView() throws {
        let renderer = try makeRenderer(), scene = ScenePreset.spheres.makeScene(), size = PixelSize(40, 30)
        let gpuScene = try renderer.makeScene(scene), accumulator = try renderer.makeAccumulator(size)
        func add(_ camera: OrbitCamera, samples: Int) throws {
            let commands = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            for _ in 0..<samples {
                try renderer.encodeSample(gpuScene, camera: camera, settings: TraceSettings(), into: accumulator, in: commands)
            }
            commands.commit()
            commands.waitUntilCompleted()
            XCTAssertEqual(commands.status, .completed)
        }
        try add(scene.camera, samples: 3)
        accumulator.reset()
        var moved = scene.camera
        moved.azimuth += 1
        try add(moved, samples: 2)
        try add(moved, samples: 2)
        XCTAssertEqual(accumulator.sampleCount, 4)
        let expected = try renderer.trace(scene, camera: moved, settings: TraceSettings(), size: size, samples: 4)
        XCTAssertEqual(renderer.film(accumulator).radiance, expected.radiance)
    }

    func testMismatchedTextureIsRejected() throws {
        let renderer = try makeRenderer(), accumulator = try renderer.makeAccumulator(PixelSize(16, 16))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 8, height: 8, mipmapped: false)
        descriptor.usage = .shaderWrite
        let texture = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
        let commands = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        XCTAssertThrowsError(try renderer.encodePresent(accumulator, display: DisplaySettings(), to: texture, in: commands))
    }
}
#endif

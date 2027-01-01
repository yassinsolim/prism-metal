import XCTest
import PrismMetalCore

final class GeometryTests: XCTestCase {
    // MARK: BVH

    func testBVHFindsTheSameHitsAsBruteForce() {
        for preset in ScenePreset.allCases {
            let scene = preset.makeScene()
            let rays = Ray.scattered(count: 10_000, seed: 99)
            let hits = scene.closestHits(rays)
            XCTAssertEqual(hits, scene.closestHitsByBruteForce(rays), preset.rawValue)
            XCTAssertGreaterThan(hits.filter { !$0.isMiss }.count, 1000, preset.rawValue)
        }
    }

    /// Random triangle soup overlaps much more than the built-in scenes do.
    func testBVHFindsTheSameHitsInOverlappingTriangles() {
        var random = PCG32(seed: 5, stream: 5)
        func point(_ scale: Float) -> SIMD3<Float> {
            (SIMD3(random.uniform(), random.uniform(), random.uniform()) - 0.5) * scale
        }
        let primitives = (0..<400).map { i -> Primitive in
            let center = point(5) + SIMD3(0, 2, 0)
            return i % 5 == 0 ? .sphere(center: center, radius: 0.1 + 0.3 * random.uniform())
                : .triangle(center + point(2), center + point(2), center + point(2))
        }
        let scene = Scene(primitives: primitives, materials: [.matte(.one)], camera: OrbitCamera(target: .zero, distance: 1))
        let rays = Ray.scattered(count: 10_000, seed: 7)
        XCTAssertEqual(scene.closestHits(rays), scene.closestHitsByBruteForce(rays))
    }

    /// Axis-parallel rays have infinite slab distances, and their origins lie in the planes of the boxes.
    func testAxisParallelRaysMatchBruteForce() {
        let scene = ScenePreset.cornell.makeScene()
        var rays: [Ray] = []
        for i in -10...10 {
            for j in 0...20 {
                let a = Float(i) / 10, b = Float(j) / 10
                rays.append(Ray(origin: SIMD3(a, b, 3), direction: SIMD3(0, 0, -1)))
                rays.append(Ray(origin: SIMD3(a, 3, b - 1), direction: SIMD3(0, -1, 0)))
                rays.append(Ray(origin: SIMD3(0, b, a), direction: SIMD3(-1, 0, 0)))
            }
        }
        XCTAssertEqual(scene.closestHits(rays), scene.closestHitsByBruteForce(rays))
    }

    func testBVHStructure() {
        XCTAssertEqual(MemoryLayout<BVHNode>.stride, 32)
        for preset in ScenePreset.allCases {
            let scene = preset.makeScene()
            var seen = [Int](repeating: 0, count: scene.primitives.count)
            var pending = [(index: 0, depth: 0)]
            var deepest = 0
            while let (index, depth) = pending.popLast() {
                deepest = max(deepest, depth)
                let node = scene.nodes[index]
                if node.count > 0 {
                    for i in node.first..<(node.first + node.count) { seen[Int(i)] += 1 }
                    continue
                }
                for child in [Int(node.first), Int(node.first) + 1] {
                    XCTAssertTrue(all(scene.nodes[child].lower .>= node.lower))
                    XCTAssertTrue(all(scene.nodes[child].upper .<= node.upper))
                    pending.append((child, depth + 1))
                }
            }
            XCTAssertTrue(seen.allSatisfy { $0 == 1 }, "every primitive belongs to one leaf")
            XCTAssertLessThan(deepest, 64, "the traversal stack has 64 entries")
        }
    }

    /// Exponentially spaced spheres make the heuristic peel off one at a time, which would overflow
    /// the traversal stack without the depth limit.
    func testUnbalancedInputStaysWithinTheStack() {
        let primitives = (0..<600).map { i in
            Primitive.sphere(center: SIMD3(exp2(Float(i) * 0.1 - 30), 0, 0), radius: exp2(Float(i) * 0.1 - 33))
        }
        let nodes = BVHBuilder.build(primitives).nodes
        var deepest = 0
        var pending = [(0, 0)]
        while let (index, depth) = pending.popLast() {
            deepest = max(deepest, depth)
            guard nodes[index].count == 0 else { continue }
            pending += [(Int(nodes[index].first), depth + 1), (Int(nodes[index].first) + 1, depth + 1)]
        }
        XCTAssertLessThan(deepest, 64)
    }

    // MARK: Triangles and spheres

    private let corners = (SIMD3<Float>(0, 0, 0), SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0))

    private func hit(_ x: Float, _ y: Float, z: Float = 2, toward direction: SIMD3<Float> = SIMD3(0, 0, -1)) -> Float? {
        Intersection.triangle(corners.0, corners.1, corners.2, Ray(origin: SIMD3(x, y, z), direction: direction))
    }

    func testTriangleEdgesAndCornersAreHits() {
        for (x, y) in [(0.25, 0.25), (0, 0), (1, 0), (0, 1), (0.5, 0), (0, 0.5), (0.5, 0.5)] as [(Float, Float)] {
            XCTAssertEqual(hit(x, y), 2, "(\(x), \(y))")
        }
        for (x, y) in [(-0.001, 0.5), (0.5, -0.001), (0.501, 0.501), (1.001, 0)] as [(Float, Float)] {
            XCTAssertNil(hit(x, y), "(\(x), \(y))")
        }
    }

    func testTriangleDirectionCases() {
        XCTAssertEqual(hit(0.2, 0.2, z: -2, toward: SIMD3(0, 0, 1)), 2, "the back side counts")
        XCTAssertNil(hit(0.2, 0.2, z: -2), "the triangle is behind the ray")
        XCTAssertNil(hit(-1, 0.2, z: 0, toward: SIMD3(1, 0, 0)), "the ray lies in the triangle's plane")
    }

    func testSphereHits() {
        let forward = SIMD3<Float>(0, 0, -1)
        func sphere(_ origin: SIMD3<Float>, _ direction: SIMD3<Float>) -> Float? {
            Intersection.sphere(center: .zero, radius: 1, Ray(origin: origin, direction: direction))
        }
        XCTAssertEqual(sphere(SIMD3(0, 0, 3), forward), 2)
        XCTAssertEqual(sphere(.zero, forward), 1, "from inside, the exit")
        XCTAssertNil(sphere(SIMD3(0, 0, -3), forward), "behind")
        XCTAssertNil(sphere(SIMD3(0, 1.001, 3), forward))
    }

    // MARK: Camera

    func testProjectionMatchesTheRays() throws {
        let camera = OrbitCamera(target: SIMD3(0.5, 1, 0), azimuth: 0.7, elevation: 0.3, distance: 4)
        let size = PixelSize(200, 100)
        let center = try XCTUnwrap(camera.project(camera.target, in: size))
        XCTAssertEqual(center.x, 100, accuracy: 1)
        XCTAssertEqual(center.y, 50, accuracy: 1)
        let above = try XCTUnwrap(camera.project(camera.target + SIMD3(0, 0.3, 0), in: size))
        XCTAssertLessThan(above.y, 45)
        XCTAssertNil(camera.project(camera.position + (camera.position - camera.target), in: size))
    }
}

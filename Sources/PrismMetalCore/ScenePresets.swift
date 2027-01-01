import Foundation

/// The built-in scenes. All of them are generated in code.
public enum ScenePreset: String, CaseIterable, Identifiable, Sendable {
    case cornell
    case gallery
    case automotive
    case spheres

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cornell: return "Cornell Box"
        case .gallery: return "Obsidian & Chrome"
        case .automotive: return "Automotive Studio"
        case .spheres: return "Infinite Spheres"
        }
    }

    public func makeScene() -> Scene {
        switch self {
        case .cornell: return Self.cornellBox()
        case .gallery: return Self.obsidianGallery()
        case .automotive: return Self.automotiveStudio()
        case .spheres: return Self.infiniteSpheres()
        }
    }

    /// Interior from -1 to 1 in x and z and from 0 to 2 in y, open towards the camera.
    private static func cornellBox() -> Scene {
        var b = SceneBuilder()
        let white = b.material(.matte(Vector3(0.73, 0.71, 0.68)))
        let crimson = b.material(.matte(Vector3(0.62, 0.045, 0.05)))
        let emerald = b.material(.matte(Vector3(0.05, 0.42, 0.13)))
        let light = b.material(.emissive(Vector3(15, 11.5, 7.8)))
        let gold = b.material(.metal(Vector3(1, 0.74, 0.32), roughness: 0.3))
        let glass = b.material(.glass(ior: 1.5, tint: Vector3(0.99, 0.995, 0.99)))

        func p(_ x: Float, _ y: Float, _ z: Float) -> Vector3 { Vector3(x, y, z) }
        b.quad(p(-1, 0, 1), p(1, 0, 1), p(1, 0, -1), p(-1, 0, -1), white)
        b.quad(p(-1, 2, -1), p(1, 2, -1), p(1, 2, 1), p(-1, 2, 1), white)
        b.quad(p(-1, 0, -1), p(1, 0, -1), p(1, 2, -1), p(-1, 2, -1), white)
        b.quad(p(-1, 0, 1), p(-1, 0, -1), p(-1, 2, -1), p(-1, 2, 1), crimson)
        b.quad(p(1, 0, -1), p(1, 0, 1), p(1, 2, 1), p(1, 2, -1), emerald)
        b.slab(p(0, 1.995, 0), halfX: 0.34, halfZ: 0.28, light)
        b.box(p(-0.38, 0.401, -0.3), half: p(0.34, 0.4, 0.34), turn: 0.32, gold)
        b.sphere(p(0.42, 0.381, 0.3), 0.38, glass)
        return b.scene(camera: OrbitCamera(target: p(0, 1, 0), distance: 3.9))
    }

    private static func obsidianGallery() -> Scene {
        var b = SceneBuilder()
        let obsidian = b.material(.glossy(Vector3(0.012, 0.012, 0.016), roughness: 0.08))
        let floor = b.material(.glossy(Vector3(0.03, 0.03, 0.036), metallic: 0.25, roughness: 0.14))
        let wall = b.material(.matte(Vector3(0.16, 0.16, 0.18)))
        let chrome = b.material(.metal(Vector3(0.9, 0.91, 0.93), roughness: 0.05))
        let copper = b.material(.metal(Vector3(0.95, 0.5, 0.32), roughness: 0.28))
        let glass = b.material(.glass(ior: 1.6))
        let magenta = b.material(.emissive(Vector3(16, 1.6, 8)))
        let cyan = b.material(.emissive(Vector3(1.2, 9, 15)))
        let softbox = b.material(.emissive(Vector3(8, 7.6, 7.2)))

        b.slab(.zero, halfX: 14, halfZ: 14, floor)
        b.quad(Vector3(-14, 0, -3.4), Vector3(14, 0, -3.4), Vector3(14, 9, -3.4), Vector3(-14, 9, -3.4), wall)
        b.box(Vector3(-3, 1.75, -2.2), half: Vector3(0.05, 1.7, 0.05), magenta)
        b.box(Vector3(3, 1.75, -2.2), half: Vector3(0.05, 1.7, 0.05), cyan)
        b.slab(Vector3(0, 5, 1.2), halfX: 1.8, halfZ: 0.9, softbox)

        b.column(Vector3(-1.55, 0.001, -0.5), radius: 0.56, height: 0.9, sides: 48, copper)
        b.sphere(Vector3(-1.55, 1.402, -0.5), 0.5, chrome)
        b.box(Vector3(1.55, 0.451, -0.5), half: Vector3(0.5, 0.45, 0.5), turn: 0.5, chrome)
        b.sphere(Vector3(1.55, 1.402, -0.5), 0.5, obsidian)
        b.column(Vector3(0, 0.001, 0.3), radius: 0.62, height: 0.3, sides: 6, obsidian)
        b.column(Vector3(0, 0.302, 0.3), radius: 0.46, height: 1.35, sides: 3, turn: 0.35, glass)
        b.sphere(Vector3(-0.72, 0.181, 1.25), 0.18, copper)
        b.sphere(Vector3(0.78, 0.181, 1.2), 0.18, glass)
        return b.scene(sky: Sky(horizon: Vector3(0.012, 0.012, 0.018), zenith: Vector3(0.02, 0.02, 0.03)),
                       camera: OrbitCamera(target: Vector3(0, 0.95, 0), azimuth: 0.12, elevation: 0.14, distance: 5.9))
    }

    /// Half of the car's outline at one position along its length: sill, shoulder and deck.
    private struct Station {
        var x: Float
        var sill: SIMD2<Float>  // Half width, height.
        var shoulder: SIMD2<Float>
        var deck: SIMD2<Float>

        /// Counterclockwise seen from the front (+x).
        var ring: [Vector3] {
            [sill, shoulder, deck].map { Vector3(x, $0.y, -$0.x) } + [deck, shoulder, sill].map { Vector3(x, $0.y, $0.x) }
        }
    }

    private static func automotiveStudio() -> Scene {
        var b = SceneBuilder()
        let paint = b.material(.glossy(Vector3(0.16, 0.19, 0.25), metallic: 0.9, roughness: 0.22))
        let canopy = b.material(.glossy(Vector3(0.008, 0.009, 0.012), roughness: 0.06))
        let carbon = b.material(.glossy(Vector3(0.02, 0.02, 0.022), roughness: 0.4))
        let rubber = b.material(.matte(Vector3(0.018, 0.018, 0.02)))
        let rim = b.material(.metal(Vector3(0.75, 0.76, 0.8), roughness: 0.2))
        let floor = b.material(.glossy(Vector3(0.022, 0.023, 0.027), roughness: 0.16))
        let softbox = b.material(.emissive(Vector3(10, 10.4, 11.5)))
        let sidePanel = b.material(.emissive(Vector3(2.6, 2.3, 2)))
        let headlight = b.material(.emissive(Vector3(14, 16, 20)))
        let taillight = b.material(.emissive(Vector3(16, 0.5, 0.35)))

        b.slab(.zero, halfX: 30, halfZ: 30, floor)
        for z: Float in [-1.9, 0, 1.9] { b.slab(Vector3(-0.1, 3.9, z), halfX: 2.6, halfZ: 0.28, softbox) }
        b.quad(Vector3(-5, 1, 7.2), Vector3(-5, 3.4, 7.2), Vector3(4, 3.4, 7.2), Vector3(4, 1, 7.2), sidePanel)

        // The body tapers to a low nose at +x and ends in a cut-off tail at -x.
        b.loft([
            Station(x: -2.12, sill: SIMD2(0.72, 0.36), shoulder: SIMD2(0.86, 0.72), deck: SIMD2(0.7, 0.86)),
            Station(x: -1.5, sill: SIMD2(0.84, 0.17), shoulder: SIMD2(0.99, 0.66), deck: SIMD2(0.72, 0.87)),
            Station(x: -0.55, sill: SIMD2(0.82, 0.15), shoulder: SIMD2(0.9, 0.58), deck: SIMD2(0.66, 0.8)),
            Station(x: 0.55, sill: SIMD2(0.82, 0.15), shoulder: SIMD2(0.9, 0.57), deck: SIMD2(0.64, 0.71)),
            Station(x: 1.35, sill: SIMD2(0.82, 0.15), shoulder: SIMD2(0.98, 0.6), deck: SIMD2(0.58, 0.66)),
            Station(x: 2.0, sill: SIMD2(0.72, 0.16), shoulder: SIMD2(0.8, 0.38), deck: SIMD2(0.42, 0.43)),
            Station(x: 2.28, sill: SIMD2(0.42, 0.18), shoulder: SIMD2(0.44, 0.25), deck: SIMD2(0.26, 0.27)),
        ].map(\.ring), paint)
        b.loft([
            Station(x: -1.75, sill: SIMD2(0.5, 0.8), shoulder: SIMD2(0.48, 0.84), deck: SIMD2(0.36, 0.87)),
            Station(x: -0.65, sill: SIMD2(0.64, 0.74), shoulder: SIMD2(0.6, 0.92), deck: SIMD2(0.42, 1.12)),
            Station(x: -0.05, sill: SIMD2(0.63, 0.68), shoulder: SIMD2(0.58, 0.88), deck: SIMD2(0.4, 1.1)),
            Station(x: 1.15, sill: SIMD2(0.5, 0.6), shoulder: SIMD2(0.46, 0.64), deck: SIMD2(0.3, 0.69)),
        ].map(\.ring), canopy)

        // Splitter, diffuser and rear wing.
        b.box(Vector3(1.95, 0.12, 0), half: Vector3(0.3, 0.015, 0.76), carbon)
        b.box(Vector3(-1.95, 0.24, 0), half: Vector3(0.22, 0.05, 0.66), carbon)
        b.box(Vector3(-2.02, 1.1, 0), half: Vector3(0.17, 0.015, 0.86), carbon)
        for z: Float in [-0.55, 0.55] { b.box(Vector3(-2, 0.97, z), half: Vector3(0.08, 0.13, 0.015), carbon) }

        for x: Float in [-1.42, 1.36] {
            for side: Float in [-1, 1] {
                wheel(&b, center: Vector3(x, 0.311, side * 0.88), side: side, rubber: rubber, rim: rim)
            }
        }
        for side: Float in [-1, 1] {
            b.loft([
                [Vector3(1.9, 0.425, side * 0.72), Vector3(2.02, 0.375, side * 0.74), Vector3(2.12, 0.365, side * 0.5)],
                [Vector3(1.9, 0.445, side * 0.72), Vector3(2.02, 0.395, side * 0.74), Vector3(2.12, 0.385, side * 0.5)],
            ].map { side > 0 ? $0.reversed() : $0 }, headlight)
        }
        b.box(Vector3(-2.125, 0.74, 0), half: Vector3(0.012, 0.018, 0.74), taillight)

        return b.scene(sky: Sky(horizon: Vector3(0.075, 0.08, 0.1), zenith: Vector3(0.012, 0.013, 0.018)),
                       camera: OrbitCamera(target: Vector3(0.1, 0.5, 0), azimuth: 0.66, elevation: 0.17, distance: 8.4, fieldOfView: 0.46))
    }

    /// A tyre with a five-spoke rim, standing in the xy plane.
    private static func wheel(_ b: inout SceneBuilder, center: Vector3, side: Float, rubber: UInt32, rim: UInt32) {
        let sides = 28
        func ring(_ radius: Float, _ z: Float) -> [Vector3] {
            (0..<sides).map { i in
                let angle = 2 * Float.pi * Float(i) / Float(sides)
                return center + Vector3(cos(angle) * radius, sin(angle) * radius, z)
            }
        }
        b.loft([ring(0.29, -0.13), ring(0.31, -0.1), ring(0.31, 0.1), ring(0.29, 0.13)], rubber)
        let face = side * 0.131
        for i in 0..<5 {
            let angle = 2 * Float.pi * (Float(i) + 0.25) / 5
            let along = Vector3(cos(angle), sin(angle), 0), across = Vector3(-sin(angle), cos(angle), 0)
            let hub = center + Vector3(0, 0, face + side * 0.02), edge = center + Vector3(0, 0, face)
            b.quad(hub - across * 0.05, hub + across * 0.05,
                   edge + along * 0.23 + across * 0.032, edge + along * 0.23 - across * 0.032, rim)
        }
        let inner = ring(0.218, face), outer = ring(0.245, face + side * 0.012)
        for i in 0..<sides { b.quad(inner[i], outer[i], outer[(i + 1) % sides], inner[(i + 1) % sides], rim) }
    }

    private static func infiniteSpheres() -> Scene {
        var b = SceneBuilder()
        let ground = b.material(.glossy(Vector3(0.2, 0.19, 0.2), roughness: 0.35))
        let glass = b.material(.glass(ior: 1.5))
        let matte = [Vector3(0.75, 0.12, 0.1), Vector3(0.9, 0.55, 0.12), Vector3(0.1, 0.35, 0.6), Vector3(0.1, 0.5, 0.4),
                     Vector3(0.8, 0.78, 0.74)].map { b.material(.matte($0)) }
        let metal = [(Vector3(1, 0.76, 0.34), 0.12), (Vector3(0.92, 0.93, 0.95), 0.05), (Vector3(0.95, 0.52, 0.36), 0.25)]
            .map { b.material(.metal($0.0, roughness: $0.1)) }
        let emissive = [Vector3(9, 4.2, 1.2), Vector3(1.4, 4.5, 9), Vector3(8, 1.4, 4.5)].map { b.material(.emissive($0)) }

        b.slab(.zero, halfX: 300, halfZ: 300, ground)
        b.sphere(Vector3(0, 0.62, 0), 0.62, glass)
        b.sphere(Vector3(-1.5, 0.55, -0.9), 0.55, metal[0])
        b.sphere(Vector3(1.45, 0.5, -0.6), 0.5, matte[0])

        var random = PCG32(seed: 2027, stream: 1)
        for row in -16...3 {
            for column in -9...9 {
                let radius = 0.16 + 0.16 * random.uniform()
                let x = (Float(column) + 0.5 * (random.uniform() - 0.5)) * 1.05
                let z = (Float(row) + 0.5 * (random.uniform() - 0.5)) * 1.05
                let kind = random.uniform(), choice = random.next()
                // Keep clear of the three large spheres.
                if abs(x) < 2.3, z > -1.8, z < 1 { continue }
                let material: UInt32
                switch kind {
                case ..<0.2: material = glass
                case ..<0.5: material = metal[Int(choice % 3)]
                case ..<0.9: material = matte[Int(choice % 5)]
                default: material = emissive[Int(choice % 3)]
                }
                b.sphere(Vector3(x, radius, z), radius, material)
            }
        }
        return b.scene(sky: Sky(horizon: Vector3(0.5, 0.36, 0.34), zenith: Vector3(0.08, 0.14, 0.34)),
                       camera: OrbitCamera(target: Vector3(0, 0.55, 0), azimuth: 0.2, elevation: 0.13, distance: 5.4,
                                           fieldOfView: 0.6, apertureRadius: 0.07, focusDistance: 5))
    }
}

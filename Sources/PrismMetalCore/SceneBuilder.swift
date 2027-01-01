import Foundation

/// Collects procedural geometry. Closed shapes get outward normals, which glass needs.
struct SceneBuilder {
    private(set) var primitives: [Primitive] = []
    private(set) var materials: [Material] = []

    mutating func material(_ material: Material) -> UInt32 {
        materials.append(material)
        return UInt32(materials.count - 1)
    }

    mutating func triangle(_ a: Vector3, _ b: Vector3, _ c: Vector3, _ material: UInt32) {
        let n = cross(b - a, c - a)
        // Lofts that taper to a point produce empty triangles.
        guard dot(n, n) > 1e-14 else { return }
        primitives.append(.triangle(a, b, c, material: material))
    }

    /// Corners in counterclockwise order, seen from the side that the normal points to.
    mutating func quad(_ a: Vector3, _ b: Vector3, _ c: Vector3, _ d: Vector3, _ material: UInt32) {
        triangle(a, b, c, material)
        triangle(a, c, d, material)
    }

    mutating func sphere(_ center: Vector3, _ radius: Float, _ material: UInt32) {
        primitives.append(.sphere(center: center, radius: radius, material: material))
    }

    /// A horizontal rectangle, as used for floors and softboxes.
    mutating func slab(_ center: Vector3, halfX: Float, halfZ: Float, _ material: UInt32) {
        quad(center + Vector3(-halfX, 0, halfZ), center + Vector3(halfX, 0, halfZ),
             center + Vector3(halfX, 0, -halfZ), center + Vector3(-halfX, 0, -halfZ), material)
    }

    /// Connects cross-sections with the same number of points and closes both ends with a fan. Seen
    /// from the last section towards the first, the points run counterclockwise.
    mutating func loft(_ sections: [[Vector3]], _ material: UInt32) {
        for (near, far) in zip(sections, sections.dropFirst()) {
            for i in near.indices {
                let j = (i + 1) % near.count
                quad(near[i], near[j], far[j], far[i], material)
            }
        }
        cap(sections.last!, material)
        cap(sections.first!.reversed(), material)
    }

    private mutating func cap(_ points: [Vector3], _ material: UInt32) {
        for i in 1..<(points.count - 1) { triangle(points[0], points[i], points[i + 1], material) }
    }

    /// A box rotated about the vertical axis through its centre.
    mutating func box(_ center: Vector3, half: Vector3, turn: Float = 0, _ material: UInt32) {
        prism(center - Vector3(0, half.y, 0), outline: [
            SIMD2(-half.x, -half.z), SIMD2(-half.x, half.z), SIMD2(half.x, half.z), SIMD2(half.x, -half.z),
        ], height: 2 * half.y, turn: turn, material)
    }

    /// Extrudes an (x, z) outline upwards. The outline runs counterclockwise seen from above.
    mutating func prism(_ base: Vector3, outline: [SIMD2<Float>], height: Float, turn: Float = 0, _ material: UInt32) {
        let (s, c) = (sin(turn), cos(turn))
        let lower = outline.map { base + Vector3($0.x * c + $0.y * s, 0, $0.y * c - $0.x * s) }
        loft([lower, lower.map { $0 + Vector3(0, height, 0) }], material)
    }

    /// An upright faceted cylinder.
    mutating func column(_ base: Vector3, radius: Float, height: Float, sides: Int, turn: Float = 0, _ material: UInt32) {
        let outline = (0..<sides).map { i -> SIMD2<Float> in
            let angle = 2 * Float.pi * Float(i) / Float(sides)
            return SIMD2(sin(angle), cos(angle)) * radius
        }
        prism(base, outline: outline, height: height, turn: turn, material)
    }

    func scene(sky: Sky = .black, camera: OrbitCamera) -> Scene {
        Scene(primitives: primitives, materials: materials, sky: sky, camera: camera)
    }
}

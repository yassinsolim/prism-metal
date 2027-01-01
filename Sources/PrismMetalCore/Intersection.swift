/// A ray with a unit-length direction.
public struct Ray: Sendable {
    public var origin: SIMD3<Float>
    public var direction: SIMD3<Float>

    public init(origin: SIMD3<Float>, direction: SIMD3<Float>) {
        self.origin = origin
        self.direction = direction
    }
}

/// The nearest surface along a ray.
public struct Hit: Equatable, Sendable {
    public var t: Float
    /// Index into the scene's primitives.
    public var primitive: UInt32

    static let miss = Hit(t: Constant.far, primitive: Constant.none)
    public var isMiss: Bool { primitive == Constant.none }
}

public enum Intersection {
    /// Distance to the triangle by Möller-Trumbore, or nil for a miss. Edges count as hits, and both sides do.
    public static func triangle(_ v0: SIMD3<Float>, _ v1: SIMD3<Float>, _ v2: SIMD3<Float>, _ ray: Ray) -> Float? {
        let t = triangle(.triangle(v0, v1, v2), ray)
        return t < Constant.far ? t : nil
    }

    /// Distance to the sphere, or nil for a miss. From inside, this is the exit.
    public static func sphere(center: SIMD3<Float>, radius: Float, _ ray: Ray) -> Float? {
        let t = sphere(.sphere(center: center, radius: radius), ray)
        return t < Constant.far ? t : nil
    }

    @inline(__always) static func triangle(_ p: Primitive, _ ray: Ray) -> Float {
        let e1 = p.b.xyz, e2 = p.c.xyz
        let h = cross(ray.direction, e2)
        let determinant = dot(e1, h)
        if abs(determinant) < 1e-12 { return Constant.far }
        let inverse = 1 / determinant
        let s = ray.origin - p.a.xyz
        let u = dot(s, h) * inverse
        guard u >= 0, u <= 1 else { return Constant.far }
        let q = cross(s, e1)
        let v = dot(ray.direction, q) * inverse
        guard v >= 0, u + v <= 1 else { return Constant.far }
        let t = dot(e2, q) * inverse
        return t > 0 ? t : Constant.far
    }

    /// Measures the discriminant from the closest approach, which stays accurate for small, distant spheres.
    @inline(__always) static func sphere(_ p: Primitive, _ ray: Ray) -> Float {
        let radius = p.a.w
        let f = ray.origin - p.a.xyz
        let b = -dot(f, ray.direction)
        let nearest = f + ray.direction * b
        let discriminant = radius * radius - dot(nearest, nearest)
        if discriminant < 0 { return Constant.far }
        let root = discriminant.squareRoot()
        let q = b >= 0 ? b + root : b - root
        let c = dot(f, f) - radius * radius
        let other = q == 0 ? 0 : c / q
        let t0 = min(q, other), t1 = max(q, other)
        return t0 > 0 ? t0 : (t1 > 0 ? t1 : Constant.far)
    }

    @inline(__always) static func primitive(_ p: Primitive, _ ray: Ray) -> Float {
        p.kind == Primitive.Kind.triangle ? triangle(p, ray) : sphere(p, ray)
    }

    /// Entry distance into the box, or `Constant.far` when the ray misses it or enters beyond `limit`.
    @inline(__always) static func box(_ node: BVHNode, _ origin: Vector3, _ inverse: Vector3, _ limit: Float) -> Float {
        let t0 = (node.lower - origin) * inverse
        let t1 = (node.upper - origin) * inverse
        let entry = minimum(t0, t1), exit = maximum(t0, t1)
        let near = max(max(entry.x, entry.y), max(entry.z, 0))
        // The factor covers the rounding of the three slab distances.
        let far = min(min(exit.x, exit.y), exit.z) * 1.0000005
        return near <= far && near <= limit ? near : Constant.far
    }

    @inline(__always) static func inverse(_ d: Vector3) -> Vector3 {
        func safe(_ d: Float) -> Float { abs(d) < 1e-12 ? (d < 0 ? -1e12 : 1e12) : 1 / d }
        return Vector3(safe(d.x), safe(d.y), safe(d.z))
    }
}

/// Unsafe pointers to a scene's arrays, without bounds checks or reference counting in the inner loops.
struct SceneView {
    let nodes: UnsafePointer<BVHNode>
    let primitives: UnsafePointer<Primitive>
    let materials: UnsafePointer<Material>
    let lights: UnsafePointer<Light>?
    let lightCount: Int

    static let stackSize = 64

    /// The nearest hit. Equal distances resolve to the lower primitive index, so the result does not
    /// depend on the traversal order.
    func closestHit(_ ray: Ray) -> Hit {
        let inverse = Intersection.inverse(ray.direction)
        var best = Hit.miss
        guard Intersection.box(nodes[0], ray.origin, inverse, Constant.far) < Constant.far else { return best }
        return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: Self.stackSize) { stack in
            var depth = 0
            var current = 0
            while true {
                let node = nodes[current]
                if node.count > 0 {
                    for i in node.first..<(node.first + node.count) {
                        let t = Intersection.primitive(primitives[Int(i)], ray)
                        if t < best.t || (t == best.t && i < best.primitive && t < Constant.far) {
                            best = Hit(t: t, primitive: i)
                        }
                    }
                } else {
                    var closer = node.first, farther = node.first + 1
                    var closerT = Intersection.box(nodes[Int(closer)], ray.origin, inverse, best.t)
                    var fartherT = Intersection.box(nodes[Int(farther)], ray.origin, inverse, best.t)
                    if fartherT < closerT {
                        swap(&closer, &farther)
                        swap(&closerT, &fartherT)
                    }
                    if closerT < Constant.far {
                        if fartherT < Constant.far {
                            stack[depth] = farther
                            depth += 1
                        }
                        current = Int(closer)
                        continue
                    }
                }
                if depth == 0 { return best }
                depth -= 1
                current = Int(stack[depth])
            }
        }
    }

    /// Whether anything lies closer than `limit`.
    func isOccluded(_ ray: Ray, limit: Float) -> Bool {
        let inverse = Intersection.inverse(ray.direction)
        return withUnsafeTemporaryAllocation(of: UInt32.self, capacity: Self.stackSize) { stack in
            stack[0] = 0
            var depth = 1
            while depth > 0 {
                depth -= 1
                let node = nodes[Int(stack[depth])]
                if Intersection.box(node, ray.origin, inverse, limit) == Constant.far { continue }
                if node.count > 0 {
                    for i in node.first..<(node.first + node.count)
                    where Intersection.primitive(primitives[Int(i)], ray) < limit { return true }
                } else {
                    stack[depth] = node.first + 1
                    stack[depth + 1] = node.first
                    depth += 2
                }
            }
            return false
        }
    }
}

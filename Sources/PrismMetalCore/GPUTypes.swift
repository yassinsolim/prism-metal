// Structures shared with PathTracer.metal. Layouts must match.

/// A node of the flattened binary BVH: 32 bytes, so two siblings fill one 64-byte cache line.
public struct BVHNode: Sendable {
    var lowerX, lowerY, lowerZ: Float
    /// Leaf: first primitive. Interior: left child, with the right child next to it.
    public internal(set) var first: UInt32
    var upperX, upperY, upperZ: Float
    /// Number of primitives, 0 for interior nodes.
    public internal(set) var count: UInt32

    init(_ bounds: Bounds, first: UInt32, count: UInt32) {
        (lowerX, lowerY, lowerZ) = (bounds.lower.x, bounds.lower.y, bounds.lower.z)
        (upperX, upperY, upperZ) = (bounds.upper.x, bounds.upper.y, bounds.upper.z)
        self.first = first
        self.count = count
    }

    public var lower: SIMD3<Float> { SIMD3(lowerX, lowerY, lowerZ) }
    public var upper: SIMD3<Float> { SIMD3(upperX, upperY, upperZ) }
}

public struct Primitive: Sendable {
    enum Kind { static let triangle: UInt32 = 0, sphere: UInt32 = 1 }

    /// Triangle: first vertex, normal.x. Sphere: centre, radius.
    var a: SIMD4<Float>
    /// Triangle: first edge, normal.y.
    var b: SIMD4<Float>
    /// Triangle: second edge, normal.z.
    var c: SIMD4<Float>
    var kind: UInt32
    public internal(set) var material: UInt32
    /// Index into the scene's lights when the material emits.
    var light = Constant.none
    var reserved: UInt32 = 0

    /// The normal follows the right-hand rule over the three vertices.
    public static func triangle(_ v0: SIMD3<Float>, _ v1: SIMD3<Float>, _ v2: SIMD3<Float>,
                                material: UInt32 = 0) -> Primitive {
        let e1 = v1 - v0, e2 = v2 - v0
        let n = unit(cross(e1, e2))
        return Primitive(a: SIMD4(v0, n.x), b: SIMD4(e1, n.y), c: SIMD4(e2, n.z), kind: Kind.triangle, material: material)
    }

    public static func sphere(center: SIMD3<Float>, radius: Float, material: UInt32 = 0) -> Primitive {
        Primitive(a: SIMD4(center, radius), b: .zero, c: .zero, kind: Kind.sphere, material: material)
    }

    /// Outward unit normal at a point on the surface.
    @inline(__always) func normal(at position: SIMD3<Float>) -> SIMD3<Float> {
        kind == Kind.triangle ? SIMD3(a.w, b.w, c.w) : unit(position - a.xyz)
    }

    var area: Float {
        if kind == Kind.sphere { return 4 * Constant.pi * a.w * a.w }
        let n = cross(b.xyz, c.xyz)
        return 0.5 * dot(n, n).squareRoot()
    }

    /// Slightly enlarged, so that rounding in the slab test never hides the surface.
    var bounds: Bounds {
        var bounds: Bounds
        if kind == Kind.sphere {
            bounds = Bounds(lower: a.xyz - a.w, upper: a.xyz + a.w)
        } else {
            bounds = Bounds(lower: a.xyz, upper: a.xyz)
            bounds.add(a.xyz + b.xyz)
            bounds.add(a.xyz + c.xyz)
        }
        let largest = max(maximum(bounds.upper, -bounds.lower).max(), 1)
        bounds.lower -= largest * 1e-5
        bounds.upper += largest * 1e-5
        return bounds
    }
}

public struct Material: Sendable {
    enum Kind { static let diffuse: UInt32 = 0, glossy: UInt32 = 1, glass: UInt32 = 2, emissive: UInt32 = 3 }

    var baseRoughness: SIMD4<Float>
    var emissionMetallic: SIMD4<Float>
    var ior: Float
    var kind: UInt32
    var reserved0: UInt32 = 0
    var reserved1: UInt32 = 0

    /// Lambertian reflection.
    public static func matte(_ color: SIMD3<Float>) -> Material {
        Material(baseRoughness: SIMD4(color, 1), emissionMetallic: .zero, ior: 1, kind: Kind.diffuse)
    }

    /// GGX reflection with the usual metallic and roughness parameters. Roughness is at least 0.05,
    /// below which single-precision GGX loses accuracy.
    public static func glossy(_ color: SIMD3<Float>, metallic: Float = 0, roughness: Float) -> Material {
        Material(baseRoughness: SIMD4(color, min(max(roughness, 0.05), 1)),
                 emissionMetallic: SIMD4(0, 0, 0, min(max(metallic, 0), 1)), ior: 1.5, kind: Kind.glossy)
    }

    public static func metal(_ color: SIMD3<Float>, roughness: Float) -> Material {
        glossy(color, metallic: 1, roughness: roughness)
    }

    /// Smooth, clear dielectric. Surfaces must be closed, with outward normals.
    public static func glass(ior: Float = 1.5, tint: SIMD3<Float> = .one) -> Material {
        Material(baseRoughness: SIMD4(tint, 0), emissionMetallic: .zero, ior: ior, kind: Kind.glass)
    }

    /// An area light that emits from both sides and reflects nothing.
    public static func emissive(_ radiance: SIMD3<Float>) -> Material {
        Material(baseRoughness: .zero, emissionMetallic: SIMD4(radiance, 0), ior: 1, kind: Kind.emissive)
    }
}

public struct Light: Sendable {
    var primitive: UInt32
    var probability: Float
    var cumulative: Float
    var area: Float
}

struct TraceParameters {
    var origin: SIMD4<Float>
    var right: SIMD4<Float>
    var up: SIMD4<Float>
    var forward: SIMD4<Float>
    var lensRight: SIMD4<Float>
    var lensUp: SIMD4<Float>
    var skyHorizon: SIMD4<Float>
    var skyZenith: SIMD4<Float>
    /// Width, height, sample index, seed.
    var frame: SIMD4<UInt32>
    /// Light count, maximum bounces.
    var limits: SIMD4<UInt32>

    init(scene: Scene, camera: OrbitCamera, settings: TraceSettings, size: PixelSize, sample: Int) {
        let frame = camera.frame
        let half = camera.halfExtent(aspect: Float(size.width) / Float(size.height))
        origin = SIMD4(camera.position, max(camera.apertureRadius, 0))
        right = SIMD4(frame.right * half.x, max(camera.focusDistance, 1e-3))
        up = SIMD4(frame.up * half.y, settings.glassIOR.map { min(max($0, 1), 2.4) } ?? 0)
        forward = SIMD4(frame.forward, 0)
        lensRight = SIMD4(frame.right, 0)
        lensUp = SIMD4(frame.up, 0)
        skyHorizon = SIMD4(scene.sky.horizon, 0)
        skyZenith = SIMD4(scene.sky.zenith, 0)
        self.frame = SIMD4(UInt32(size.width), UInt32(size.height), UInt32(sample), settings.seed)
        limits = SIMD4(UInt32(scene.lights.count), UInt32(min(max(settings.maxBounces, 1), 8)), 0, 0)
    }
}

struct RayRecord {
    var origin: SIMD4<Float>
    var direction: SIMD4<Float>
}

struct HitRecord {
    var t: Float
    var primitive: UInt32
    var reserved = SIMD2<UInt32>.zero
    var normal: SIMD4<Float>
}

struct DenoiseParameters {
    /// Width, height, step.
    var frame: SIMD4<UInt32>
    var sigma: SIMD4<Float>
}

struct TonemapParameters {
    var frame: SIMD4<UInt32>
    var exposure: SIMD4<Float>
}

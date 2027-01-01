import Foundation

public struct PixelSize: Hashable, Sendable, CustomStringConvertible {
    public var width: Int
    public var height: Int

    public init(_ width: Int, _ height: Int) {
        precondition(width > 0 && height > 0, "sizes must be positive")
        self.width = width
        self.height = height
    }

    public var count: Int { width * height }
    public var description: String { "\(width)x\(height)" }
}

/// Light from outside the scene: a vertical gradient between two radiances.
public struct Sky: Sendable {
    public var horizon: SIMD3<Float>
    public var zenith: SIMD3<Float>

    public init(horizon: SIMD3<Float>, zenith: SIMD3<Float>) {
        self.horizon = horizon
        self.zenith = zenith
    }

    public static let black = Sky(horizon: .zero, zenith: .zero)

    @inline(__always) func radiance(_ direction: Vector3) -> Vector3 {
        horizon + (zenith - horizon) * max(direction.y, 0)
    }
}

/// A thin-lens camera that orbits a target. Angles are in radians.
public struct OrbitCamera: Hashable, Sendable {
    public var target: SIMD3<Float>
    /// Rotation around the vertical axis. 0 looks along -z.
    public var azimuth: Float
    /// Height above the horizon.
    public var elevation: Float
    public var distance: Float
    /// Field of view across the shorter side of the image.
    public var fieldOfView: Float
    /// Radius of the lens. 0 is a pinhole, with everything in focus.
    public var apertureRadius: Float
    /// Distance from the camera to the plane in focus.
    public var focusDistance: Float

    public init(target: SIMD3<Float>, azimuth: Float = 0, elevation: Float = 0, distance: Float,
                fieldOfView: Float = 0.7, apertureRadius: Float = 0, focusDistance: Float? = nil) {
        self.target = target
        self.azimuth = azimuth
        self.elevation = elevation
        self.distance = distance
        self.fieldOfView = fieldOfView
        self.apertureRadius = apertureRadius
        self.focusDistance = focusDistance ?? distance
    }

    public var position: SIMD3<Float> { target - frame.forward * distance }

    var frame: (right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>) {
        let (sa, ca, se, ce) = (sin(azimuth), cos(azimuth), sin(elevation), cos(elevation))
        return (SIMD3(ca, 0, -sa), SIMD3(-se * sa, ce, -se * ca), SIMD3(-ce * sa, -se, -ce * ca))
    }

    func halfExtent(aspect: Float) -> SIMD2<Float> {
        let half = tan(fieldOfView / 2)
        return aspect >= 1 ? SIMD2(half * aspect, half) : SIMD2(half, half / aspect)
    }

    /// The pixel that shows a point, or nil when the point is behind the camera or outside the image.
    public func project(_ point: SIMD3<Float>, in size: PixelSize) -> (x: Int, y: Int)? {
        let offset = point - position, frame = frame
        let depth = dot(offset, frame.forward)
        guard depth > 0 else { return nil }
        let half = halfExtent(aspect: Float(size.width) / Float(size.height))
        let x = (dot(offset, frame.right) / (depth * half.x) + 1) / 2 * Float(size.width)
        let y = (1 - dot(offset, frame.up) / (depth * half.y)) / 2 * Float(size.height)
        guard x >= 0, y >= 0, x < Float(size.width), y < Float(size.height) else { return nil }
        return (Int(x), Int(y))
    }
}

/// Everything that changes the traced light, apart from the scene and the camera.
public struct TraceSettings: Hashable, Sendable {
    /// Surface interactions per path, 1 to 8. 1 is direct light only.
    public var maxBounces: Int
    /// Replaces the index of refraction of every glass, 1 to 2.4. Nil keeps the scene's own.
    public var glassIOR: Float?
    public var seed: UInt32

    public init(maxBounces: Int = 8, glassIOR: Float? = nil, seed: UInt32 = 0) {
        self.maxBounces = maxBounces
        self.glassIOR = glassIOR
        self.seed = seed
    }
}

/// How accumulated light becomes an image.
public struct DisplaySettings: Hashable, Sendable {
    /// In stops.
    public var exposure: Float
    public var denoise: Bool

    public init(exposure: Float = 0, denoise: Bool = false) {
        self.exposure = exposure
        self.denoise = denoise
    }
}

/// Immutable geometry with its BVH, materials and lights.
public struct Scene: Sendable {
    public let nodes: [BVHNode]
    /// In BVH leaf order.
    public let primitives: [Primitive]
    public let materials: [Material]
    /// One per emitting primitive, chosen in proportion to its power.
    public let lights: [Light]
    public var sky: Sky
    /// The suggested view.
    public var camera: OrbitCamera

    public init(primitives source: [Primitive], materials: [Material], sky: Sky = .black, camera: OrbitCamera) {
        precondition(source.allSatisfy { Int($0.material) < materials.count }, "a primitive has no material")
        let (nodes, order) = BVHBuilder.build(source)
        var primitives = order.map { source[$0] }

        func power(_ p: Primitive) -> Float { p.area * luminance(materials[Int(p.material)].emissionMetallic.xyz) }
        let emitters = primitives.indices.filter {
            materials[Int(primitives[$0].material)].kind == Material.Kind.emissive && power(primitives[$0]) > 0
        }
        let total = emitters.reduce(0) { $0 + power(primitives[$1]) }
        var cumulative: Float = 0
        var lights: [Light] = []
        for i in emitters {
            let probability = power(primitives[i]) / total
            cumulative += probability
            primitives[i].light = UInt32(lights.count)
            lights.append(Light(primitive: UInt32(i), probability: probability, cumulative: cumulative, area: primitives[i].area))
        }
        self.nodes = nodes
        self.primitives = primitives
        self.materials = materials
        self.lights = lights
        self.sky = sky
        self.camera = camera
    }

    func withView<Result>(_ body: (SceneView) throws -> Result) rethrows -> Result {
        try nodes.withUnsafeBufferPointer { nodes in
            try primitives.withUnsafeBufferPointer { primitives in
                try materials.withUnsafeBufferPointer { materials in
                    try lights.withUnsafeBufferPointer { lights in
                        try body(SceneView(nodes: nodes.baseAddress!, primitives: primitives.baseAddress!,
                                           materials: materials.baseAddress!, lights: lights.baseAddress,
                                           lightCount: lights.count))
                    }
                }
            }
        }
    }

    /// The nearest hit of each ray, found through the BVH.
    public func closestHits(_ rays: [Ray]) -> [Hit] {
        withView { view in rays.map(view.closestHit) }
    }

    /// The nearest hit of each ray, found by testing every primitive.
    public func closestHitsByBruteForce(_ rays: [Ray]) -> [Hit] {
        rays.map { ray in
            var best = Hit.miss
            for (i, primitive) in primitives.enumerated() {
                let t = Intersection.primitive(primitive, ray)
                if t < best.t { best = Hit(t: t, primitive: UInt32(i)) }
            }
            return best
        }
    }
}

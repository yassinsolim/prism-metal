// Material and light sampling. Counterparts of the functions in PathTracer.metal.

@inline(__always) func cosineHemisphere(_ u1: Float, _ u2: Float) -> Vector3 {
    let radius = u1.squareRoot()
    let turn = cosSinTurn(u2)
    return Vector3(radius * turn.x, radius * turn.y, max(0, 1 - u1).squareRoot())
}

struct BSDFValue {
    /// BSDF times the cosine of the light direction.
    var value: Vector3
    var pdf: Float

    static let zero = BSDFValue(value: .zero, pdf: 0)
}

extension Material {
    var specularF0: Vector3 {
        let metallic = emissionMetallic.w
        return Vector3(repeating: 0.04 * (1 - metallic)) + baseRoughness.xyz * metallic
    }

    /// Chance of sampling the GGX lobe rather than the diffuse one.
    func specularProbability(_ nv: Float) -> Float {
        let diffuse = luminance(baseRoughness.xyz) * (1 - emissionMetallic.w)
        if diffuse <= 0 { return 1 }
        let f0 = luminance(specularF0)
        let specular = f0 + (1 - f0) * pow5(1 - nv)
        return min(max(specular / (specular + diffuse), 0.1), 0.9)
    }

    /// Lambert, or GGX with height-correlated Smith masking over a Lambert base.
    func evaluate(normal n: Vector3, view v: Vector3, light l: Vector3) -> BSDFValue {
        let nl = dot(n, l)
        if nl <= 0 { return .zero }
        let base = baseRoughness.xyz
        if kind == Kind.diffuse {
            return BSDFValue(value: base * (Constant.inversePi * nl), pdf: Constant.inversePi * nl)
        }
        let metallic = emissionMetallic.w
        let nv = max(dot(n, v), 1e-4)
        let h = unit(v + l)
        let nh = max(dot(n, h), 0)
        let vh = min(max(dot(v, h), 0), 1)
        let alpha = baseRoughness.w * baseRoughness.w
        let a2 = alpha * alpha
        let k: Float = nh * nh * (a2 - 1) + 1
        let distribution: Float = a2 / (Constant.pi * k * k)
        let rootV: Float = (nv * nv * (1 - a2) + a2).squareRoot()
        let rootL: Float = (nl * nl * (1 - a2) + a2).squareRoot()
        let visibility: Float = 0.5 / (nl * rootV + nv * rootL)
        let f0 = specularF0
        let fresnel: Vector3 = f0 + (Vector3.one - f0) * pow5(1 - vh)
        let specular: Vector3 = fresnel * (distribution * visibility)
        let diffuse: Vector3 = (Vector3.one - fresnel) * base * ((1 - metallic) * Constant.inversePi)
        let chance = specularProbability(nv)
        let specularPdf: Float = distribution * 0.5 / (nv + rootV)
        return BSDFValue(value: (specular + diffuse) * nl,
                         pdf: chance * specularPdf + (1 - chance) * (Constant.inversePi * nl))
    }

    /// A direction for the next bounce. It can point below the surface; `evaluate` then returns zero.
    func sample(normal n: Vector3, view v: Vector3, _ u0: Float, _ u1: Float, _ u2: Float) -> Vector3 {
        let basis = Basis(n)
        if kind == Kind.diffuse || u0 >= specularProbability(max(dot(n, v), 1e-4)) {
            return basis.world(cosineHemisphere(u1, u2))
        }
        // Visible GGX normals through a spherical cap (Dupuy and Benyoub, 2023).
        let alpha = baseRoughness.w * baseRoughness.w
        let local = basis.local(v)
        let stretched = unit(Vector3(local.x * alpha, local.y * alpha, max(local.z, 1e-4)))
        let z = (1 - u1) * (1 + stretched.z) - stretched.z
        let radius = max(0, 1 - z * z).squareRoot()
        let turn = cosSinTurn(u2)
        let cap = Vector3(radius * turn.x, radius * turn.y, z) + stretched
        let h = basis.world(unit(Vector3(cap.x * alpha, cap.y * alpha, max(cap.z, 1e-6))))
        return unit(h * (2 * dot(v, h)) - v)
    }
}

public enum Dielectric {
    /// Schlick reflectance of a smooth interface.
    ///
    /// - Parameters:
    ///   - cosine: of the angle between the ray and the normal on the incident side.
    ///   - eta: the incident index over the transmitted one.
    public static func reflectance(cosine: Float, eta: Float) -> Float {
        // Schlick's curve always reaches 1 at grazing angles, but an index-matched interface is invisible.
        if eta == 1 { return 0 }
        let sin2 = eta * eta * (1 - cosine * cosine)
        if sin2 >= 1 { return 1 }
        let c = eta > 1 ? (1 - sin2).squareRoot() : cosine
        let r = (eta - 1) / (eta + 1)
        let r0 = r * r
        return r0 + (1 - r0) * pow5(1 - c)
    }

    /// Snell refraction about the unit normal on the incident side, or nil for total internal reflection.
    public static func refract(_ direction: SIMD3<Float>, normal: SIMD3<Float>, eta: Float) -> SIMD3<Float>? {
        let cosine = min(abs(dot(direction, normal)), 1)
        guard eta * eta * (1 - cosine * cosine) < 1 else { return nil }
        return refract(direction, normal, cosine: cosine, eta: eta)
    }

    @inline(__always) static func refract(_ direction: Vector3, _ n: Vector3, cosine: Float, eta: Float) -> Vector3 {
        let sin2 = eta * eta * (1 - cosine * cosine)
        return unit(direction * eta + n * (eta * cosine - max(0, 1 - sin2).squareRoot()))
    }
}

struct LightSample {
    var direction = Vector3.zero
    var emission = Vector3.zero
    var distance: Float = 0
    /// Per solid angle, including the choice of light. 0 when there is no sample.
    var pdf: Float = 0
}

/// 1 - cos of the half angle that a sphere covers, without cancellation. 0 from inside.
@inline(__always) private func coneHeight(_ distance2: Float, _ radius: Float) -> Float {
    let sin2 = radius * radius / distance2
    return sin2 >= 1 ? 0 : sin2 / (1 + (1 - sin2).squareRoot())
}

@inline(__always) func powerHeuristic(_ a: Float, _ b: Float) -> Float {
    let a2 = a * a
    return a2 / (a2 + b * b)
}

extension SceneView {
    /// Needs at least one light.
    func sampleLight(from origin: Vector3, _ u0: Float, _ u1: Float, _ u2: Float) -> LightSample {
        let lights = lights!
        var index = 0
        while index + 1 < lightCount, u0 >= lights[index].cumulative { index += 1 }
        let light = lights[index]
        let p = primitives[Int(light.primitive)]
        var result = LightSample(emission: materials[Int(p.material)].emissionMetallic.xyz)
        if p.kind == Primitive.Kind.triangle {
            let root = u1.squareRoot()
            let point: Vector3 = p.a.xyz + p.b.xyz * (root * (1 - u2)) + p.c.xyz * (root * u2)
            let offset = point - origin
            let distance2 = dot(offset, offset)
            let distance = distance2.squareRoot()
            let direction = offset / distance
            let cosine = abs(dot(direction, Vector3(p.a.w, p.b.w, p.c.w)))
            if cosine < 1e-6 { return result }
            result.direction = direction
            result.distance = distance
            result.pdf = light.probability * distance2 / (cosine * light.area)
            return result
        }
        let offset = p.a.xyz - origin
        let distance2 = dot(offset, offset)
        let height = coneHeight(distance2, p.a.w)
        if height <= 0 { return result }
        let z = 1 - u1 * height
        let radius = max(0, 1 - z * z).squareRoot()
        let turn = cosSinTurn(u2)
        let basis = Basis(offset / distance2.squareRoot())
        let ray = Ray(origin: origin, direction: unit(basis.world(Vector3(radius * turn.x, radius * turn.y, z))))
        let t = Intersection.sphere(p, ray)
        if t >= Constant.far { return result }
        result.direction = ray.direction
        result.distance = t
        result.pdf = light.probability / (2 * Constant.pi * height)
        return result
    }

    /// Density with which `sampleLight` would have produced this hit.
    func lightPdf(_ p: Primitive, _ ray: Ray, _ t: Float) -> Float {
        let light = lights![Int(p.light)]
        if p.kind == Primitive.Kind.triangle {
            let cosine = abs(dot(ray.direction, Vector3(p.a.w, p.b.w, p.c.w)))
            return cosine < 1e-6 ? 0 : light.probability * (t * t) / (cosine * light.area)
        }
        let offset = p.a.xyz - ray.origin
        let height = coneHeight(dot(offset, offset), p.a.w)
        return height <= 0 ? 0 : light.probability / (2 * Constant.pi * height)
    }
}

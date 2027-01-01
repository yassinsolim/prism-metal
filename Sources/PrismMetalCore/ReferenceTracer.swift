import Dispatch

/// The CPU path tracer that defines the correct output of the Metal kernels.
public struct ReferenceTracer: Renderer {
    static let rouletteStart = 3

    public init() {}

    public var name: String { "CPU reference" }

    public func trace(_ scene: Scene, camera: OrbitCamera, settings: TraceSettings, size: PixelSize, samples: Int) -> Film {
        var film = Film(size: size)
        film.sampleCount = samples
        let passes = (0..<samples).map {
            TraceParameters(scene: scene, camera: camera, settings: settings, size: size, sample: $0)
        }
        scene.withView { view in
            film.radiance.withUnsafeMutableBufferPointer { radiance in
                film.guides.withUnsafeMutableBufferPointer { guides in
                    // Rows do not overlap, so the threads never share a pixel.
                    nonisolated(unsafe) let radiance = radiance, guides = guides, view = view
                    DispatchQueue.concurrentPerform(iterations: size.height) { y in
                        for x in 0..<size.width {
                            let index = y * size.width + x
                            for (sample, parameters) in passes.enumerated() {
                                var random = PCG32(pixel: UInt32(index), sample: UInt32(sample), seed: settings.seed)
                                let ray = parameters.cameraRay(x, y, &random)
                                let path = view.tracePath(parameters, ray, &random)
                                let color = SIMD4(path.radiance, 1)
                                if sample == 0 {
                                    radiance[index] = color
                                    guides[index] = path.guide
                                } else {
                                    let count = Float(sample + 1)
                                    let mean = radiance[index], guideMean = guides[index]
                                    radiance[index] = mean + (color - mean) / count
                                    guides[index] = guideMean + (path.guide - guideMean) / count
                                }
                            }
                        }
                    }
                }
            }
        }
        return film
    }
}

extension TraceParameters {
    func cameraRay(_ column: Int, _ row: Int, _ random: inout PCG32) -> Ray {
        let x: Float = (Float(column) + random.uniform()) / Float(frame.x) * 2 - 1
        let y: Float = 1 - (Float(row) + random.uniform()) / Float(frame.y) * 2
        let lens = random.uniform().squareRoot() * origin.w
        let turn = cosSinTurn(random.uniform())
        let direction: Vector3 = forward.xyz + right.xyz * x + up.xyz * y
        let offset: Vector3 = lensRight.xyz * (lens * turn.x) + lensUp.xyz * (lens * turn.y)
        return Ray(origin: origin.xyz + offset, direction: unit(direction * right.w - offset))
    }
}

/// Moves a point off the surface, so that the next ray does not hit it again.
@inline(__always) private func offsetPoint(_ p: Vector3, _ n: Vector3) -> Vector3 {
    let scale = max(1, max(abs(p.x), max(abs(p.y), abs(p.z))))
    return p + n * (1e-4 * scale)
}

extension SceneView {
    /// Radiance along one camera path, with the first hit's facing normal and distance.
    func tracePath(_ parameters: TraceParameters, _ cameraRay: Ray, _ random: inout PCG32)
        -> (radiance: Vector3, guide: SIMD4<Float>) {
        let maxBounces = Int(parameters.limits.y)
        let skyHorizon = parameters.skyHorizon.xyz, skyZenith = parameters.skyZenith.xyz
        let sky = Sky(horizon: skyHorizon, zenith: skyZenith)
        var ray = cameraRay
        var radiance = Vector3.zero
        var throughput = Vector3.one
        // 0 after the camera and after glass, which lights cannot be sampled through.
        var scatterPdf: Float = 0
        var guide = SIMD4<Float>.zero

        for bounce in 0...maxBounces {
            let hit = closestHit(ray)
            if hit.isMiss {
                radiance += throughput * sky.radiance(ray.direction)
                break
            }
            let primitive = primitives[Int(hit.primitive)]
            let material = materials[Int(primitive.material)]
            let position = ray.origin + ray.direction * hit.t
            let outward = primitive.normal(at: position)
            let facing = dot(ray.direction, outward)
            let normal = facing < 0 ? outward : -outward
            if bounce == 0 { guide = SIMD4(normal, hit.t) }

            if material.kind == Material.Kind.emissive {
                let weight = scatterPdf > 0 ? powerHeuristic(scatterPdf, lightPdf(primitive, ray, hit.t)) : 1
                radiance += throughput * material.emissionMetallic.xyz * weight
                break
            }
            if bounce == maxBounces { break }

            if material.kind == Material.Kind.glass {
                let ior = parameters.up.w > 0 ? parameters.up.w : material.ior
                let eta = facing < 0 ? 1 / ior : ior
                let cosine = min(abs(facing), 1)
                // Radiance scales by eta squared on entry and back on exit, so it is left out of both.
                if random.uniform() < Dielectric.reflectance(cosine: cosine, eta: eta) {
                    ray = Ray(origin: offsetPoint(position, normal), direction: unit(ray.direction + normal * (2 * cosine)))
                } else {
                    ray = Ray(origin: offsetPoint(position, -normal),
                              direction: Dielectric.refract(ray.direction, normal, cosine: cosine, eta: eta))
                    throughput *= material.baseRoughness.xyz
                }
                scatterPdf = 0
            } else {
                let view = -ray.direction
                let origin = offsetPoint(position, normal)
                if lightCount > 0 {
                    let u0 = random.uniform(), u1 = random.uniform(), u2 = random.uniform()
                    let light = sampleLight(from: origin, u0, u1, u2)
                    if light.pdf > 0 {
                        let scatter = material.evaluate(normal: normal, view: view, light: light.direction)
                        let shadow = Ray(origin: origin, direction: light.direction)
                        if scatter.pdf > 0, !isOccluded(shadow, limit: light.distance * 0.9995) {
                            let weight = powerHeuristic(light.pdf, scatter.pdf)
                            radiance += throughput * scatter.value * light.emission * (weight / light.pdf)
                        }
                    }
                }
                let u0 = random.uniform(), u1 = random.uniform(), u2 = random.uniform()
                let direction = material.sample(normal: normal, view: view, u0, u1, u2)
                let scatter = material.evaluate(normal: normal, view: view, light: direction)
                if scatter.pdf <= 0 { break }
                throughput *= scatter.value / scatter.pdf
                scatterPdf = scatter.pdf
                ray = Ray(origin: origin, direction: direction)
            }

            if bounce >= ReferenceTracer.rouletteStart {
                let survival = min(max(max(throughput.x, max(throughput.y, throughput.z)), 0.05), 0.95)
                if random.uniform() >= survival { break }
                throughput /= survival
            }
        }
        return (radiance, guide)
    }
}

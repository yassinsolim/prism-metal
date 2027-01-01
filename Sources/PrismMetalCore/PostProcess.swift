import Foundation

/// Passes of the denoiser: step 0 clamps fireflies, the others filter at growing distances.
enum Denoise {
    static let steps = [0, 1, 2, 4]

    /// Relative luminance tolerance. It shrinks with the noise, so the image converges to the unfiltered one.
    static func sigma(sampleCount: Int) -> Float { 4 / Float(max(sampleCount, 1)).squareRoot() }
}

extension ReferenceTracer {
    public func develop(_ film: Film, display: DisplaySettings) -> RenderImage {
        var colors = film.radiance
        if display.denoise {
            for step in Denoise.steps { colors = Self.denoise(colors, film: film, step: step) }
        }
        let exposure = exp2(display.exposure)
        return RenderImage(size: film.size, pixels: colors.map { color in
            let mapped = Tonemap.aces(color.xyz * exposure)
            return SIMD4(Tonemap.encodeSRGB(mapped.x), Tonemap.encodeSRGB(mapped.y), Tonemap.encodeSRGB(mapped.z), 1)
        })
    }

    static func denoise(_ source: [SIMD4<Float>], film: Film, step: Int) -> [SIMD4<Float>] {
        let width = film.size.width, height = film.size.height, reach = max(step, 1)
        let sigma = Denoise.sigma(sampleCount: film.sampleCount)
        var result = source
        for index in source.indices {
            let column = index % width, row = index / width
            let center = source[index].xyz
            let guide = film.guides[index]
            let centerLuminance = luminance(center)
            var brightest: Float = 0
            var sum = center * 0.25
            var total: Float = 0.25
            for dy in -1...1 {
                for dx in -1...1 {
                    let x = column + dx * reach, y = row + dy * reach
                    if (dx == 0 && dy == 0) || x < 0 || y < 0 || x >= width || y >= height { continue }
                    let color = source[y * width + x].xyz
                    let other = film.guides[y * width + x]
                    let value = luminance(color)
                    brightest = max(brightest, value)

                    var normal = max(dot(guide.xyz, other.xyz), 0)
                    for _ in 0..<5 { normal *= normal }
                    let depth: Float = (other.w - guide.w) / (0.02 * Float(reach) * guide.w + 1e-4)
                    let light: Float = (value - centerLuminance) / (sigma * (centerLuminance + 0.05))
                    let spatial: Float = dx == 0 || dy == 0 ? 0.125 : 0.0625
                    let weight: Float = spatial * normal / ((1 + depth * depth) * (1 + light * light))
                    sum += color * weight
                    total += weight
                }
            }
            if step == 0 {
                let scale = centerLuminance > brightest ? brightest / centerLuminance : 1
                result[index] = SIMD4(center * scale, 1)
            } else {
                result[index] = SIMD4(sum / total, 1)
            }
        }
        return result
    }
}

public enum Tonemap {
    /// Filmic curve fitted to the ACES reference rendering (Narkowicz, 2015).
    public static func aces(_ x: SIMD3<Float>) -> SIMD3<Float> {
        let numerator = x * (x * 2.51 + 0.03)
        let denominator = x * (x * 2.43 + 0.59) + 0.14
        return (numerator / denominator).clamped(lowerBound: .zero, upperBound: .one)
    }

    public static func encodeSRGB(_ c: Float) -> Float {
        c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }
}

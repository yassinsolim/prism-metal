/// Accumulated light, before tonemapping.
public struct Film: Sendable {
    public let size: PixelSize
    /// Running mean of linear radiance per pixel, row by row from the top. w is 1.
    public internal(set) var radiance: [SIMD4<Float>]
    /// Running mean of the first hit's normal (xyz) and distance (w), which guides the denoiser.
    public internal(set) var guides: [SIMD4<Float>]
    public internal(set) var sampleCount = 0

    public init(size: PixelSize) {
        self.size = size
        radiance = Array(repeating: .zero, count: size.count)
        guides = radiance
    }

    /// Mean radiance over a square of pixels around a position, clipped to the image.
    public func mean(aroundX x: Int, y: Int, radius: Int) -> SIMD3<Float> {
        var sum = SIMD3<Float>.zero
        var count: Float = 0
        for row in max(y - radius, 0)...min(y + radius, size.height - 1) {
            for column in max(x - radius, 0)...min(x + radius, size.width - 1) {
                sum += radiance[row * size.width + column].xyz
                count += 1
            }
        }
        return sum / count
    }
}

public enum RenderError: Error, CustomStringConvertible {
    case image(String)
    case metal(String)

    public var description: String {
        switch self {
        case .image(let detail): return detail
        case .metal(let detail): return "Metal: \(detail)"
        }
    }
}

/// What the CPU reference and the Metal implementation share.
public protocol Renderer {
    var name: String { get }

    /// Traces `samples` paths per pixel, numbered from 0.
    func trace(_ scene: Scene, camera: OrbitCamera, settings: TraceSettings, size: PixelSize, samples: Int) throws -> Film
    /// Denoises when asked to, then applies exposure, the filmic curve and sRGB encoding.
    func develop(_ film: Film, display: DisplaySettings) throws -> RenderImage
}

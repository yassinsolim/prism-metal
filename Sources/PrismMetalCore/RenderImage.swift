import Foundation

/// An opaque sRGB image with components from 0 to 1, row by row from the top.
public struct RenderImage: Sendable {
    public let size: PixelSize
    public internal(set) var pixels: [SIMD4<Float>]

    public init(size: PixelSize, pixels: [SIMD4<Float>]) {
        precondition(pixels.count == size.count)
        self.size = size
        self.pixels = pixels
    }

    /// Three bytes per pixel.
    public func rgb8() -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(size.count * 3)
        for pixel in pixels {
            let scaled = (pixel * 255).rounded(.toNearestOrAwayFromZero)
            bytes.append(UInt8(scaled.x))
            bytes.append(UInt8(scaled.y))
            bytes.append(UInt8(scaled.z))
        }
        return bytes
    }

    /// Binary PPM (P6).
    public func ppmData() -> Data {
        Data("P6\n\(size.width) \(size.height)\n255\n".utf8) + Data(rgb8())
    }

    /// Writes a PPM, or a PNG on Apple platforms, depending on the extension.
    public func write(to url: URL) throws {
        switch url.pathExtension.lowercased() {
        case "ppm":
            try ppmData().write(to: url)
        #if canImport(ImageIO)
        case "png":
            try pngData().write(to: url)
        #endif
        case let other:
            throw RenderError.image("cannot write '.\(other)' files")
        }
    }
}

#if canImport(ImageIO)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

extension RenderImage {
    public func pngData() throws -> Data {
        let data = NSMutableData()
        guard let provider = CGDataProvider(data: Data(rgb8()) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 24,
                                  bytesPerRow: size.width * 3, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw RenderError.image("PNG encoding is not available")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.image("PNG encoding failed") }
        return data as Data
    }
}
#endif

#if canImport(Metal)
import Foundation
import Metal
import PrismMetalShaders

/// Where the compiled kernels come from.
public enum ShaderLibrary: Sendable {
    /// Compile the bundled MSL source on this device.
    case source
    /// Load a `.metallib` built by Scripts/build-metallib.sh.
    case metallib(URL)
    /// Use the app's own default library, compiled by Xcode from the same source.
    case bundle(Bundle)
}

/// A scene in GPU memory.
public final class GPUScene: @unchecked Sendable {
    public let scene: Scene
    fileprivate let buffers: [MTLBuffer]

    fileprivate init(_ scene: Scene, device: MTLDevice) throws {
        self.scene = scene
        buffers = [
            try device.buffer(scene.nodes), try device.buffer(scene.primitives),
            try device.buffer(scene.materials), try device.buffer(scene.lights),
        ]
    }
}

/// The running mean of one view. Encode its samples in order, one view per accumulator.
public final class Accumulator: @unchecked Sendable {
    public let size: PixelSize
    /// Samples encoded since the last reset.
    public fileprivate(set) var sampleCount = 0
    fileprivate let radiance: MTLBuffer
    fileprivate let guides: MTLBuffer
    fileprivate let scratch: [MTLBuffer]

    fileprivate init(_ size: PixelSize, device: MTLDevice) throws {
        self.size = size
        let bytes = size.count * MemoryLayout<SIMD4<Float>>.stride
        radiance = try device.buffer(length: bytes, options: .storageModeShared)
        guides = try device.buffer(length: bytes, options: .storageModeShared)
        scratch = [try device.buffer(length: bytes, options: .storageModePrivate),
                   try device.buffer(length: bytes, options: .storageModePrivate)]
    }

    /// Starts over with the next sample. Call this whenever the scene, camera or trace settings change.
    public func reset() { sampleCount = 0 }
}

/// Runs the Prism kernels on a Metal device.
///
/// Interactive views use the `encode` methods with their own command buffers. The `Renderer` methods
/// wait for the GPU.
public final class MetalRenderer: Renderer, @unchecked Sendable {
    enum Kernel: String, CaseIterable {
        case raycast = "bvh_raycast_parity"
        case random = "pcg32_parity"
        case trace = "path_trace_accumulate"
        case denoise = "atrous_denoise"
        case tonemap = "tonemap_present"
    }

    public let device: MTLDevice
    public let queue: MTLCommandQueue
    public var name: String { device.name }
    private let pipelines: [Kernel: MTLComputePipelineState]

    public init(device: MTLDevice? = nil, library: ShaderLibrary = .source) throws {
        guard let device = device ?? MTLCreateSystemDefaultDevice() else { throw RenderError.metal("no device available") }
        guard let queue = device.makeCommandQueue() else { throw RenderError.metal("cannot create a command queue") }
        let compiled = try Self.load(library, device: device)
        var pipelines: [Kernel: MTLComputePipelineState] = [:]
        for kernel in Kernel.allCases {
            guard let function = compiled.makeFunction(name: kernel.rawValue) else {
                throw RenderError.metal("the library has no kernel named \(kernel.rawValue)")
            }
            pipelines[kernel] = try device.makeComputePipelineState(function: function)
        }
        self.device = device
        self.queue = queue
        self.pipelines = pipelines
    }

    private static func load(_ library: ShaderLibrary, device: MTLDevice) throws -> MTLLibrary {
        switch library {
        case .source:
            let options = MTLCompileOptions()
            options.languageVersion = .version3_0
            // Fast math may reorder and approximate, which breaks parity with the CPU reference.
            options.fastMathEnabled = false
            return try device.makeLibrary(source: ShaderSource.text(), options: options)
        case .metallib(let url):
            return try device.makeLibrary(URL: url)
        case .bundle(let bundle):
            return try device.makeDefaultLibrary(bundle: bundle)
        }
    }

    // MARK: Encoding

    public func makeScene(_ scene: Scene) throws -> GPUScene { try GPUScene(scene, device: device) }

    public func makeAccumulator(_ size: PixelSize) throws -> Accumulator { try Accumulator(size, device: device) }

    /// Adds one sample per pixel.
    public func encodeSample(_ scene: GPUScene, camera: OrbitCamera, settings: TraceSettings,
                             into accumulator: Accumulator, in commands: MTLCommandBuffer) throws {
        let parameters = TraceParameters(scene: scene.scene, camera: camera, settings: settings,
                                         size: accumulator.size, sample: accumulator.sampleCount)
        try dispatch(.trace, accumulator.size, in: commands) { encoder in
            for (i, buffer) in scene.buffers.enumerated() { encoder.setBuffer(buffer, offset: 0, index: i) }
            encoder.setValue(parameters, index: 4)
            encoder.setBuffer(accumulator.radiance, offset: 0, index: 5)
            encoder.setBuffer(accumulator.guides, offset: 0, index: 6)
        }
        accumulator.sampleCount += 1
    }

    /// Denoises when asked to and writes the tonemapped sRGB values to `texture`, which needs
    /// `.shaderWrite` usage, a format without its own sRGB encoding, and the accumulator's size.
    public func encodePresent(_ accumulator: Accumulator, display: DisplaySettings, to texture: MTLTexture,
                              in commands: MTLCommandBuffer) throws {
        let size = accumulator.size
        guard texture.width == size.width, texture.height == size.height else {
            throw RenderError.metal("the destination must be \(size), not \(texture.width)x\(texture.height)")
        }
        let frame = SIMD4(UInt32(size.width), UInt32(size.height), 0, 0)
        var source = accumulator.radiance
        if display.denoise {
            let sigma = SIMD4(Denoise.sigma(sampleCount: accumulator.sampleCount), 0, 0, 0)
            for (pass, step) in Denoise.steps.enumerated() {
                let destination = accumulator.scratch[pass % 2]
                var parameters = DenoiseParameters(frame: frame, sigma: sigma)
                parameters.frame.z = UInt32(step)
                try dispatch(.denoise, size, in: commands) { encoder in
                    encoder.setBuffer(source, offset: 0, index: 0)
                    encoder.setBuffer(accumulator.guides, offset: 0, index: 1)
                    encoder.setBuffer(destination, offset: 0, index: 2)
                    encoder.setValue(parameters, index: 3)
                }
                source = destination
            }
        }
        try dispatch(.tonemap, size, in: commands) { encoder in
            encoder.setBuffer(source, offset: 0, index: 0)
            encoder.setValue(TonemapParameters(frame: frame, exposure: SIMD4(exp2(display.exposure), 0, 0, 0)), index: 1)
            encoder.setTexture(texture, index: 0)
        }
    }

    // MARK: Renderer

    public func trace(_ scene: Scene, camera: OrbitCamera, settings: TraceSettings, size: PixelSize, samples: Int) throws -> Film {
        let scene = try makeScene(scene), accumulator = try makeAccumulator(size)
        // One short command buffer per sample, so that no submission runs into the GPU's time limit.
        for _ in 0..<samples {
            try run { try encodeSample(scene, camera: camera, settings: settings, into: accumulator, in: $0) }
        }
        return film(accumulator)
    }

    public func develop(_ film: Film, display: DisplaySettings) throws -> RenderImage {
        let accumulator = try makeAccumulator(film.size)
        accumulator.radiance.write(film.radiance)
        accumulator.guides.write(film.guides)
        accumulator.sampleCount = film.sampleCount
        return try develop(accumulator, display: display)
    }

    /// Reads the accumulated light back. All submitted samples must have completed.
    public func film(_ accumulator: Accumulator) -> Film {
        var film = Film(size: accumulator.size)
        film.radiance = accumulator.radiance.read(count: film.size.count)
        film.guides = accumulator.guides.read(count: film.size.count)
        film.sampleCount = accumulator.sampleCount
        return film
    }

    /// Renders the accumulator's current state to an image and waits for it.
    public func develop(_ accumulator: Accumulator, display: DisplaySettings) throws -> RenderImage {
        let size = accumulator.size
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: size.width,
                                                                  height: size.height, mipmapped: false)
        descriptor.usage = [.shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw RenderError.metal("cannot allocate a \(size) texture")
        }
        try run { try encodePresent(accumulator, display: display, to: texture, in: $0) }
        var pixels = [SIMD4<Float>](repeating: .zero, count: size.count)
        pixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: size.width * MemoryLayout<SIMD4<Float>>.stride,
                             from: MTLRegionMake2D(0, 0, size.width, size.height), mipmapLevel: 0)
        }
        return RenderImage(size: size, pixels: pixels)
    }

    // MARK: Parity kernels

    func cast(_ rays: [Ray], in scene: Scene) throws -> [HitRecord] {
        let scene = try makeScene(scene)
        let input = try device.buffer(rays.map { RayRecord(origin: SIMD4($0.origin, 0), direction: SIMD4($0.direction, 0)) })
        let output = try device.buffer(length: rays.count * MemoryLayout<HitRecord>.stride, options: .storageModeShared)
        try run { commands in
            try dispatch(.raycast, PixelSize(rays.count, 1), in: commands) { encoder in
                encoder.setBuffer(scene.buffers[0], offset: 0, index: 0)
                encoder.setBuffer(scene.buffers[1], offset: 0, index: 1)
                encoder.setBuffer(input, offset: 0, index: 2)
                encoder.setBuffer(output, offset: 0, index: 3)
                encoder.setValue(UInt32(rays.count), index: 4)
            }
        }
        return output.read(count: rays.count)
    }

    func randomDraws(count: Int, sample: UInt32, seed: UInt32) throws -> [SIMD4<UInt32>] {
        let output = try device.buffer(length: count * MemoryLayout<SIMD4<UInt32>>.stride, options: .storageModeShared)
        try run { commands in
            try dispatch(.random, PixelSize(count, 1), in: commands) { encoder in
                encoder.setBuffer(output, offset: 0, index: 0)
                encoder.setValue(SIMD4(UInt32(count), sample, seed, 0), index: 1)
            }
        }
        return output.read(count: count)
    }

    // MARK: Helpers

    private func dispatch(_ kernel: Kernel, _ size: PixelSize, in commands: MTLCommandBuffer,
                          _ bind: (MTLComputeCommandEncoder) -> Void) throws {
        guard let encoder = commands.makeComputeCommandEncoder() else { throw RenderError.metal("cannot create an encoder") }
        encoder.setComputePipelineState(pipelines[kernel]!)
        bind(encoder)
        // Whole threadgroups work on every GPU family; the kernels ignore threads outside the image.
        let group = size.height == 1 ? MTLSize(width: 64, height: 1, depth: 1) : MTLSize(width: 8, height: 8, depth: 1)
        encoder.dispatchThreadgroups(MTLSize(width: (size.width + group.width - 1) / group.width,
                                             height: (size.height + group.height - 1) / group.height, depth: 1),
                                     threadsPerThreadgroup: group)
        encoder.endEncoding()
    }

    private func run(_ body: (MTLCommandBuffer) throws -> Void) throws {
        guard let commands = queue.makeCommandBuffer() else { throw RenderError.metal("cannot create a command buffer") }
        try body(commands)
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else {
            throw RenderError.metal(commands.error?.localizedDescription ?? "the command buffer did not complete")
        }
    }
}

private extension MTLDevice {
    func buffer(length: Int, options: MTLResourceOptions) throws -> MTLBuffer {
        guard let buffer = makeBuffer(length: length, options: options) else {
            throw RenderError.metal("cannot allocate \(length) bytes")
        }
        return buffer
    }

    /// An empty array still gets a small buffer, because every kernel argument must be bound.
    func buffer<Element>(_ elements: [Element]) throws -> MTLBuffer {
        let buffer = try buffer(length: max(elements.count, 1) * MemoryLayout<Element>.stride, options: .storageModeShared)
        buffer.write(elements)
        return buffer
    }
}

private extension MTLBuffer {
    func write<Element>(_ elements: [Element]) {
        elements.withUnsafeBytes { bytes in
            if let source = bytes.baseAddress { contents().copyMemory(from: source, byteCount: bytes.count) }
        }
    }

    func read<Element>(count: Int) -> [Element] {
        Array(UnsafeBufferPointer(start: contents().bindMemory(to: Element.self, capacity: count), count: count))
    }
}

private extension MTLComputeCommandEncoder {
    func setValue<Value>(_ value: Value, index: Int) {
        withUnsafeBytes(of: value) { setBytes($0.baseAddress!, length: $0.count, index: index) }
    }
}
#endif

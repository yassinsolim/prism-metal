import Foundation
import PrismMetalCore
#if canImport(Metal)
import Metal
#endif

let usage = """
    Usage:
      prism-metal-cli verify [--require-gpu] [--metallib FILE]
          Compare the Metal kernels with the CPU reference and check the physics of their output.
      prism-metal-cli render --out FILE [--scene cornell|gallery|automotive|spheres]
          [--spp 64] [--width 512] [--height 512] [--bounces 8] [--seed 0]
          [--aperture R] [--focus D] [--ior N] [--exposure STOPS] [--denoise] [--cpu]
          Render a scene to a PPM or PNG file. Aperture and focus default to the scene's own.
    """

struct UsageError: Error, CustomStringConvertible {
    var description: String
}

struct Arguments {
    private var values: [String: String] = [:]
    private var flags: Set<String> = []

    init(_ arguments: [String], options: Set<String>, flags allowed: Set<String>) throws {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if allowed.contains(argument) {
                flags.insert(argument)
            } else if options.contains(argument) {
                guard let value = rest.popFirst() else { throw UsageError(description: "\(argument) needs a value") }
                values[argument] = value
            } else {
                throw UsageError(description: "unknown argument '\(argument)'")
            }
        }
    }

    func has(_ flag: String) -> Bool { flags.contains(flag) }

    subscript(option: String) -> String? { values[option] }

    func number(_ option: String, in range: ClosedRange<Float>) throws -> Float? {
        guard let text = values[option] else { return nil }
        guard let value = Float(text), range.contains(value) else {
            throw UsageError(description: "\(option) must be between \(range.lowerBound) and \(range.upperBound)")
        }
        return value
    }

    func integer(_ option: String, default fallback: Int, in range: ClosedRange<Int>) throws -> Int {
        guard let text = values[option] else { return fallback }
        guard let value = Int(text), range.contains(value) else {
            throw UsageError(description: "\(option) must be a whole number from \(range.lowerBound) to \(range.upperBound)")
        }
        return value
    }
}

func verify(_ arguments: Arguments) throws -> Bool {
    #if canImport(Metal)
    guard MTLCreateSystemDefaultDevice() != nil else {
        print("No Metal device.")
        return !arguments.has("--require-gpu")
    }
    let library: ShaderLibrary = arguments["--metallib"].map { .metallib(URL(fileURLWithPath: $0)) } ?? .source
    let renderer = try MetalRenderer(library: library)
    print("Device: \(renderer.name) (\(renderer.device.familySummary))")
    print("Kernels: \(arguments["--metallib"] ?? "MSL compiled at run time")\n")
    let results = try ParityCheck.run(renderer) + SanityCheck.run(renderer)
    for result in results {
        print("\(result.passed ? "PASS" : "FAIL")  \(result.name): \(result.detail)")
    }
    let failures = results.filter { !$0.passed }.count
    print(failures == 0 ? "\nAll \(results.count) checks passed." : "\n\(failures) of \(results.count) checks failed.")
    return failures == 0
    #else
    print("This platform has no Metal.")
    return !arguments.has("--require-gpu")
    #endif
}

func makeRenderer(cpu: Bool) throws -> Renderer {
    #if canImport(Metal)
    return cpu ? ReferenceTracer() : try MetalRenderer()
    #else
    return ReferenceTracer()
    #endif
}

func render(_ arguments: Arguments) throws {
    guard let output = arguments["--out"] else { throw UsageError(description: "render needs --out") }
    let name = arguments["--scene"] ?? ScenePreset.cornell.rawValue
    guard let preset = ScenePreset(rawValue: name) else { throw UsageError(description: "unknown scene '\(name)'") }
    let size = PixelSize(try arguments.integer("--width", default: 512, in: 1...8192),
                         try arguments.integer("--height", default: 512, in: 1...8192))
    let samples = try arguments.integer("--spp", default: 64, in: 1...65536)
    let settings = TraceSettings(maxBounces: try arguments.integer("--bounces", default: 8, in: 1...8),
                                 glassIOR: try arguments.number("--ior", in: 1...2.4),
                                 seed: UInt32(try arguments.integer("--seed", default: 0, in: 0...Int(UInt32.max))))
    let display = DisplaySettings(exposure: try arguments.number("--exposure", in: -10...10) ?? 0,
                                  denoise: arguments.has("--denoise"))
    let scene = preset.makeScene()
    var camera = scene.camera
    camera.apertureRadius = try arguments.number("--aperture", in: 0...1) ?? camera.apertureRadius
    camera.focusDistance = try arguments.number("--focus", in: 0.1...1000) ?? camera.focusDistance

    let renderer = try makeRenderer(cpu: arguments.has("--cpu"))
    let film = try renderer.trace(scene, camera: camera, settings: settings, size: size, samples: samples)
    try renderer.develop(film, display: display).write(to: URL(fileURLWithPath: output))
    print("\(preset.title), \(size), \(samples) samples per pixel, \(renderer.name): \(output)")
}

func run() throws -> Bool {
    let command = CommandLine.arguments.dropFirst().first
    let rest = Array(CommandLine.arguments.dropFirst(2))
    switch command {
    case "verify":
        return try verify(Arguments(rest, options: ["--metallib"], flags: ["--require-gpu"]))
    case "render":
        try render(Arguments(rest, options: ["--out", "--scene", "--spp", "--width", "--height", "--bounces", "--seed",
                                             "--aperture", "--focus", "--ior", "--exposure"],
                             flags: ["--denoise", "--cpu"]))
    case "help", "--help", "-h":
        print(usage)
    case let other:
        throw UsageError(description: other.map { "unknown command '\($0)'" } ?? "no command given")
    }
    return true
}

do {
    exit(try run() ? 0 : 1)
} catch let error as UsageError {
    FileHandle.standardError.write(Data("error: \(error)\n\n\(usage)\n".utf8))
    exit(2)
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}

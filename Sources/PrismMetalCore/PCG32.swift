/// The PCG-XSH-RR generator (O'Neill, 2014): 64 bits of state, 32 bits of output.
public struct PCG32: Sendable {
    private var state: UInt64 = 0
    private let increment: UInt64

    public init(seed: UInt64, stream: UInt64) {
        increment = (stream << 1) | 1
        _ = next()
        state &+= seed
        _ = next()
    }

    /// The generator of one pixel's sample. Each sample uses its own stream.
    public init(pixel: UInt32, sample: UInt32, seed: UInt32) {
        self.init(seed: Self.mix64((UInt64(seed) << 32) | UInt64(pixel)), stream: UInt64(sample))
    }

    @inline(__always) public mutating func next() -> UInt32 {
        let old = state
        state = old &* 6_364_136_223_846_793_005 &+ increment
        let shifted = UInt32(truncatingIfNeeded: ((old >> 18) ^ old) >> 27)
        let rotation = UInt32(truncatingIfNeeded: old >> 59)
        return (shifted >> rotation) | (shifted << ((32 &- rotation) & 31))
    }

    /// Uniform in [0, 1).
    @inline(__always) public mutating func uniform() -> Float { Float(next() >> 8) * 0x1p-24 }

    /// The SplitMix64 finaliser, which decorrelates neighbouring seeds.
    static func mix64(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

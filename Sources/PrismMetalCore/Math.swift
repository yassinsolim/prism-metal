// Counterparts of the maths helpers in PathTracer.metal. Keep the order of operations identical:
// the parity checks compare CPU and GPU results bit by bit.

typealias Vector3 = SIMD3<Float>

enum Constant {
    static let far: Float = 1e30
    static let pi: Float = 3.14159274
    static let inversePi: Float = 0.318309873
    static let none = UInt32.max
}

extension SIMD4 where Scalar == Float {
    @inline(__always) var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

@inline(__always) func dot(_ a: Vector3, _ b: Vector3) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }

@inline(__always) func cross(_ a: Vector3, _ b: Vector3) -> Vector3 {
    Vector3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

@inline(__always) func unit(_ v: Vector3) -> Vector3 { v / dot(v, v).squareRoot() }

@inline(__always) func minimum(_ a: Vector3, _ b: Vector3) -> Vector3 { a.replacing(with: b, where: b .< a) }

@inline(__always) func maximum(_ a: Vector3, _ b: Vector3) -> Vector3 { a.replacing(with: b, where: a .< b) }

@inline(__always) func luminance(_ c: Vector3) -> Float { dot(c, Vector3(0.2126, 0.7152, 0.0722)) }

@inline(__always) func pow5(_ x: Float) -> Float {
    let x2 = x * x
    return x2 * x2 * x
}

/// (cos, sin) of a full turn times u.
@inline(__always) func cosSinTurn(_ u: Float) -> SIMD2<Float> {
    let scaled = u * 4
    let quadrant = (scaled + 0.5).rounded(.down)
    let a = (scaled - quadrant) * 1.57079637
    let a2 = a * a
    let s3: Float = 0.00833333377 - a2 * 0.000198412701
    let s2: Float = 0.166666672 - a2 * s3
    let s: Float = a * (1 - a2 * s2)
    let c3: Float = 0.00138888892 - a2 * 0.0000248015876
    let c2: Float = 0.0416666679 - a2 * c3
    let c1: Float = 0.5 - a2 * c2
    let c: Float = 1 - a2 * c1
    switch UInt32(quadrant) & 3 {
    case 0: return SIMD2(c, s)
    case 1: return SIMD2(-s, c)
    case 2: return SIMD2(-c, -s)
    default: return SIMD2(s, -c)
    }
}

/// An orthonormal frame around a unit normal.
struct Basis {
    let x: Vector3
    let y: Vector3
    let z: Vector3

    @inline(__always) init(_ n: Vector3) {
        let s: Float = n.z >= 0 ? 1 : -1
        let a: Float = -1 / (s + n.z)
        let b: Float = n.x * n.y * a
        x = Vector3(1 + s * n.x * n.x * a, s * b, -s * n.x)
        y = Vector3(b, s + n.y * n.y * a, -n.y)
        z = n
    }

    @inline(__always) func world(_ v: Vector3) -> Vector3 { x * v.x + y * v.y + z * v.z }
    @inline(__always) func local(_ v: Vector3) -> Vector3 { Vector3(dot(v, x), dot(v, y), dot(v, z)) }
}

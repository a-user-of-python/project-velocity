// Math.swift — small shared math helpers. No UIKit/Metal dependencies so
// this file compiles into the CI host test harness unchanged.
import Foundation
import simd

public typealias Vec3 = SIMD3<Double>
public typealias Vec3f = SIMD3<Float>

@inline(__always) public func clampd(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
    return v < lo ? lo : (v > hi ? hi : v)
}
@inline(__always) public func clampf(_ v: Float, _ lo: Float, _ hi: Float) -> Float {
    return v < lo ? lo : (v > hi ? hi : v)
}
@inline(__always) public func lerpd(_ a: Double, _ b: Double, _ t: Double) -> Double {
    return a + (b - a) * t
}
@inline(__always) public func smoothstepd(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let t = clampd((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)
}
@inline(__always) public func lengthd(_ v: Vec3) -> Double {
    return (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
}
@inline(__always) public func normalizedd(_ v: Vec3) -> Vec3 {
    let l = lengthd(v)
    if l < 1e-9 { return Vec3(0, 0, -1) }
    return v / l
}
@inline(__always) public func dotd(_ a: Vec3, _ b: Vec3) -> Double {
    return a.x * b.x + a.y * b.y + a.z * b.z
}
@inline(__always) public func crossd(_ a: Vec3, _ b: Vec3) -> Vec3 {
    return Vec3(a.y * b.z - a.z * b.y,
                a.z * b.x - a.x * b.z,
                a.x * b.y - a.y * b.x)
}
public func vec3f(_ v: Vec3) -> Vec3f { return Vec3f(Float(v.x), Float(v.y), Float(v.z)) }
public func vec3d(_ v: Vec3f) -> Vec3 { return Vec3(Double(v.x), Double(v.y), Double(v.z)) }

/// Deterministic 64-bit hash (splitmix64 finalizer). Same input, same
/// output on every device and in the host tests — seeds are replayable.
@inline(__always) public func hash64(_ x0: UInt64) -> UInt64 {
    var x = x0 &+ 0x9E3779B97F4A7C15
    x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
    x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
    return x ^ (x >> 31)
}
@inline(__always) public func hash2(_ seed: UInt64, _ ix: Int64, _ iz: Int64) -> UInt64 {
    var h = seed
    h ^= UInt64(bitPattern: ix) &* 0xA24BAED4963EE407
    h = hash64(h)
    h ^= UInt64(bitPattern: iz) &* 0x9FB21C651E98DF25
    return hash64(h)
}
/// Hash to [0,1).
@inline(__always) public func hash01(_ h: UInt64) -> Double {
    return Double(h >> 11) * (1.0 / 9007199254740992.0)
}

/// Spring smoothing (Sky Bounty feel: inputs ease in, never snap).
/// Returns new value; velocity carried in `vel`.
public func smoothDamp(_ current: Double, _ target: Double,
                       _ vel: inout Double, _ omega: Double, _ dt: Double) -> Double {
    let x = omega * dt
    let exp = 1.0 / (1.0 + x + 0.48 * x * x + 0.235 * x * x * x)
    let change = current - target
    let temp = (vel + omega * change) * dt
    vel = (vel - omega * temp) * exp
    return target + (change + temp) * exp
}

/// Small deterministic RNG for gameplay (hostiles, scatter). Seeded per use.
public struct RNG {
    public var state: UInt64
    public init(seed: UInt64) { state = seed == 0 ? 0x123456789 : seed }
    public mutating func next() -> UInt64 { state = hash64(state); return state }
    public mutating func unit() -> Double { return hash01(next()) }
    public mutating func range(_ lo: Double, _ hi: Double) -> Double {
        return lo + (hi - lo) * unit()
    }
    public mutating func sign() -> Double { return unit() < 0.5 ? -1 : 1 }
}

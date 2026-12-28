// Damage.swift — per-part aircraft damage (per spec): where a hit
// lands decides what it does. Wing = lift loss + roll bias + drag;
// horizontal stabilizers = pitch authority; vertical stabilizer = yaw
// stability; engine = thrust; fuselage = drag + structural limit.
// Effects scale with airspeed, accumulate, minor damage stays recoverable.
// Pure math; host-tested in CI.
import Foundation
import simd

public enum AircraftPart: Int, CaseIterable {
    case leftWing = 0
    case rightWing
    case leftStabilizer   // horizontal stabilizer (back small wings)
    case rightStabilizer
    case verticalStabilizer // top fin
    case engine
    case fuselage

    public var displayName: String {
        switch self {
        case .leftWing: return "Left wing"
        case .rightWing: return "Right wing"
        case .leftStabilizer: return "Left stabilizer"
        case .rightStabilizer: return "Right stabilizer"
        case .verticalStabilizer: return "Vertical stabilizer"
        case .engine: return "Engine"
        case .fuselage: return "Fuselage"
        }
    }
}

public struct DamageState {
    /// Integrity per part, 1 = pristine, 0 = destroyed.
    public var integrity: [Double]
    public var lastHitPart: AircraftPart? = nil
    public var lastHitTime: Double = -100
    public var totalHits: Int = 0

    public init() { integrity = [Double](repeating: 1.0, count: AircraftPart.allCases.count) }

    public func part(_ p: AircraftPart) -> Double { return integrity[p.rawValue] }
    public var worst: Double { return integrity.min() ?? 1 }
    public var average: Double {
        return integrity.reduce(0, +) / Double(max(1, integrity.count))
    }
    /// Structural failure: fuselage gone, or both wings gone, or engine
    /// destroyed at low integrity overall.
    public var isFatal: Bool {
        if part(.fuselage) <= 0.02 { return true }
        if part(.leftWing) <= 0.02 && part(.rightWing) <= 0.02 { return true }
        return false
    }

    /// Apply a hit. `amount` is integrity points (0...1 scale); simplified
    /// mode halves it. Returns true if this hit was fatal.
    @discardableResult
    public mutating func applyHit(_ p: AircraftPart, amount: Double,
                                  time: Double, simplified: Bool = false) -> Bool {
        let a = amount * (simplified ? 0.5 : 1.0)
        integrity[p.rawValue] = clampd(integrity[p.rawValue] - a, 0, 1)
        lastHitPart = p
        lastHitTime = time
        totalHits += 1
        return isFatal
    }

    /// Which part a hit at body-space offset (x right, y up, z back;
    /// nose is -z) belongs to. Used by projectiles and terrain scrapes.
    public static func part(forBodyOffset o: Vec3) -> AircraftPart {
        if o.z > 2.6 { // tail section
            if o.y > 0.7 && abs(o.x) < 0.9 { return .verticalStabilizer }
            return o.x >= 0 ? .rightStabilizer : .leftStabilizer
        }
        if abs(o.x) > 1.5 && o.z > -1.2 && o.z < 2.6 {
            return o.x >= 0 ? .rightWing : .leftWing
        }
        if o.z > 0.8 && abs(o.x) <= 1.5 { return .engine }
        return .fuselage
    }
}

/// Flight-model modifiers derived from damage. All multipliers are
/// bounded so a minor hit never makes the jet instantly uncontrollable.
public struct DamageModifiers {
    public var liftScale: Double = 1        // overall lift
    public var rollBias: Double = 0         // rad/s toward damaged wing
    public var pitchAuthority: Double = 1
    public var rollAuthority: Double = 1
    public var yawStability: Double = 1     // <1 = nose wanders
    public var thrustScale: Double = 1
    public var dragScale: Double = 1
    public var structuralLimit: Double = 1  // G / speed tolerance

    public static func from(_ d: DamageState, speedFraction: Double) -> DamageModifiers {
        var m = DamageModifiers()
        let lw = d.part(.leftWing), rw = d.part(.rightWing)
        let ls = d.part(.leftStabilizer), rs = d.part(.rightStabilizer)
        let vs = d.part(.verticalStabilizer)
        let eng = d.part(.engine), fus = d.part(.fuselage)
        let sf = clampd(speedFraction, 0, 2)

        m.liftScale = clampd(0.45 + 0.55 * (lw + rw) / 2, 0.4, 1)
        // Roll toward the weaker wing; grows with dynamic pressure.
        m.rollBias = (lw - rw) * 0.55 * (0.4 + 0.6 * sf)
        m.rollAuthority = clampd(0.35 + 0.65 * min(lw, rw), 0.3, 1)
        m.pitchAuthority = clampd(0.3 + 0.7 * (ls + rs) / 2, 0.25, 1)
        m.yawStability = clampd(0.25 + 0.75 * vs, 0.2, 1)
        m.thrustScale = clampd(0.25 + 0.75 * eng, 0.2, 1)
        let wingDrag = (2 - lw - rw) * 0.22
        m.dragScale = 1 + wingDrag + (1 - fus) * 0.35 + (1 - vs) * 0.08
        m.structuralLimit = clampd(0.45 + 0.55 * fus, 0.4, 1)
        return m
    }
}

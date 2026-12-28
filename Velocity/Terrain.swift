// Terrain.swift — seeded procedural alpine world: value noise, ridged
// multifractal mountains, a snaking valley corridor that narrows with
// distance but always keeps a validated navigable envelope, themes.
// Pure math (Foundation + simd only) so CI host tests run this exact code.
import Foundation
import simd

public enum TerrainTheme: Int, Codable, CaseIterable {
    case alpine = 0
    case forested = 1
    case coastal = 2
    case arid = 3

    public var displayName: String {
        switch self {
        case .alpine: return "Alpine"
        case .forested: return "Forested"
        case .coastal: return "Coastal"
        case .arid: return "Arid"
        }
    }
    /// Mountain amplitude multiplier.
    public var ampScale: Double {
        switch self {
        case .alpine: return 1.0
        case .forested: return 0.72
        case .coastal: return 0.8
        case .arid: return 0.88
        }
    }
    /// Snowline height (meters). Arid effectively never snows.
    public var snowline: Double {
        switch self {
        case .alpine: return 620
        case .forested: return 780
        case .coastal: return 700
        case .arid: return 4000
        }
    }
    public var waterLevel: Double {
        switch self {
        case .coastal: return 6
        case .arid: return -26
        default: return 0
        }
    }
    public var forestDensity: Double {
        switch self {
        case .alpine: return 0.75
        case .forested: return 1.0
        case .coastal: return 0.55
        case .arid: return 0.06
        }
    }
}

public struct TerrainParams {
    public var seed: UInt64
    public var theme: TerrainTheme
    // Corridor centerline phases, derived from seed once.
    public var p1: Double; public var p2: Double; public var p3: Double
    public var a1: Double; public var a2: Double; public var a3: Double

    public init(seed: UInt64, theme: TerrainTheme) {
        self.seed = seed
        self.theme = theme
        var rng = RNG(seed: seed ^ 0xC0FFEE123456789)
        p1 = rng.range(0, 6.283185307)
        p2 = rng.range(0, 6.283185307)
        p3 = rng.range(0, 6.283185307)
        a1 = rng.range(340, 520)
        a2 = rng.range(180, 320)
        a3 = rng.range(70, 150)
    }
}

public enum Terrain {
    // MARK: noise primitives (deterministic, world-space)

    /// Smooth value noise in [-1, 1].
    public static func valueNoise(_ seed: UInt64, _ x: Double, _ z: Double) -> Double {
        let ix = Int64(floor(x)); let iz = Int64(floor(z))
        let fx = x - Double(ix); let fz = z - Double(iz)
        let ux = fx * fx * (3 - 2 * fx)
        let uz = fz * fz * (3 - 2 * fz)
        let a = hash01(hash2(seed, ix, iz)) * 2 - 1
        let b = hash01(hash2(seed, ix + 1, iz)) * 2 - 1
        let c = hash01(hash2(seed, ix, iz + 1)) * 2 - 1
        let d = hash01(hash2(seed, ix + 1, iz + 1)) * 2 - 1
        return lerpd(lerpd(a, b, ux), lerpd(c, d, ux), uz)
    }

    /// fBm in roughly [-1, 1].
    public static func fbm(_ seed: UInt64, _ x: Double, _ z: Double, _ octaves: Int) -> Double {
        var sum = 0.0; var amp = 0.5; var fx = x; var fz = z; var norm = 0.0
        for i in 0..<octaves {
            sum += amp * valueNoise(seed &+ UInt64(i) &* 0x2545F491, fx, fz)
            norm += amp
            amp *= 0.5; fx *= 2.03; fz *= 2.03
        }
        return sum / max(norm, 1e-6)
    }

    /// Ridged multifractal in [0, 1] — sharp crests like the reference peaks.
    public static func ridged(_ seed: UInt64, _ x: Double, _ z: Double, _ octaves: Int) -> Double {
        var sum = 0.0; var amp = 0.55; var fx = x; var fz = z; var norm = 0.0
        var weight = 1.0
        for i in 0..<octaves {
            var n = 1.0 - abs(valueNoise(seed &+ UInt64(i) &* 0x165667B1, fx, fz))
            n = n * n
            n *= weight
            weight = clampd(n * 1.6, 0, 1)
            sum += amp * n
            norm += amp
            amp *= 0.52; fx *= 2.11; fz *= 2.11
        }
        return clampd(sum / max(norm, 1e-6), 0, 1)
    }

    // MARK: corridor

    /// Difficulty 0...1 from distance flown down-corridor (-Z).
    public static func difficulty(_ p: TerrainParams, _ z: Double) -> Double {
        let d = max(0.0, -z)
        return clampd(d / 80000.0, 0, 1)
    }

    /// Valley centerline x at world z. Curves tighten slightly with difficulty.
    public static func centerX(_ p: TerrainParams, _ z: Double) -> Double {
        let diff = difficulty(p, z)
        let f = 1.0 + 0.45 * diff
        return p.a1 * sin(z * 0.00021 * f + p.p1)
             + p.a2 * sin(z * 0.00047 * f + p.p2)
             + p.a3 * sin(z * 0.00113 * f + p.p3)
    }

    /// Valley half-width: wide and forgiving early, narrow late, with
    /// gentle local variation. Never below the validated minimum.
    public static func halfWidth(_ p: TerrainParams, _ z: Double) -> Double {
        let diff = difficulty(p, z)
        let base = lerpd(920.0, 370.0, sqrt(diff))
        let vary = 1.0 + 0.16 * valueNoise(p.seed ^ 0xBEEF, z * 0.00035, 7.3)
        return max(330.0, base * vary)
    }

    /// Valley floor height along the centerline. Dips below water in
    /// places so lakes/rivers form in the floor, never a wall.
    public static func floorHeight(_ p: TerrainParams, _ z: Double) -> Double {
        let n = fbm(p.seed ^ 0xF100D, z * 0.00042, 3.7, 3)
        let n2 = valueNoise(p.seed ^ 0xF100E, z * 0.0016, 9.1)
        return 16.0 + 34.0 * n + 7.0 * n2
    }

    // MARK: height field

    public static func height(_ p: TerrainParams, _ x: Double, _ z: Double) -> Double {
        let cx = centerX(p, z)
        let hw = halfWidth(p, z)
        let u = abs(x - cx) / hw
        let floorH = floorHeight(p, z)

        // Domain-warped ridged mountains.
        let warp = 260.0
        let wx = x + warp * fbm(p.seed ^ 0xAA11, x * 0.00045, z * 0.00045, 3)
        let wz = z + warp * fbm(p.seed ^ 0xAA22, x * 0.00045 + 31.7, z * 0.00045 - 11.3, 3)
        let ridge = ridged(p.seed ^ 0xB1D6E, wx * 0.00062, wz * 0.00062, 5)
        let massif = 0.55 + 0.65 * (0.5 + 0.5 * fbm(p.seed ^ 0x3A55, x * 0.00016, z * 0.00016, 3))

        // Occasional lower saddles/passes so walls are not a uniform tube.
        let side: Double = x >= cx ? 17.0 : -17.0
        let saddle = 0.62 + 0.38 * (0.5 + 0.5 * valueNoise(p.seed ^ 0x5ADD1E, z * 0.00028, side))

        let wallT = smoothstepd(0.52, 2.7, u)
        let wallShape = pow(wallT, 1.55)
        let amp = 980.0 * p.theme.ampScale * massif * saddle
        var h = floorH + wallShape * amp * (0.35 + 0.85 * ridge)

        // Medium detail grows with wall height; floor stays gentle.
        let detail = fbm(p.seed ^ 0xDE7A11, x * 0.004, z * 0.004, 4)
        h += detail * (2.5 + 46.0 * wallT)
        // Fine breakup on steep ground.
        h += valueNoise(p.seed ^ 0xF12E, x * 0.02, z * 0.02) * (0.4 + 5.0 * wallT)

        // Coastal: far from corridor on +x side falls to sea.
        if p.theme == .coastal {
            let seaT = smoothstepd(2600, 5200, x - cx)
            h = lerpd(h, -34.0 + 8.0 * detail, seaT)
        }
        return h
    }

    public static func normal(_ p: TerrainParams, _ x: Double, _ z: Double,
                              _ eps: Double = 6.0) -> Vec3 {
        let hl = height(p, x - eps, z)
        let hr = height(p, x + eps, z)
        let hd = height(p, x, z - eps)
        let hu = height(p, x, z + eps)
        return normalizedd(Vec3(hl - hr, 2 * eps, hd - hu))
    }

    /// Moisture/vegetation mask 0...1 (forest placement + tint).
    public static func moisture(_ p: TerrainParams, _ x: Double, _ z: Double) -> Double {
        let n = fbm(p.seed ^ 0x30157, x * 0.0006, z * 0.0006, 3)
        return clampd(0.55 + 0.65 * n, 0, 1)
    }

    /// Conservative navigable envelope check used by tests and spawn logic:
    /// at centerline, terrain within `clearance` meters laterally must stay
    /// below `ceiling` for the section to count as fair.
    public static func sectionIsNavigable(_ p: TerrainParams, _ z: Double,
                                          clearance: Double, ceiling: Double) -> Bool {
        let cx = centerX(p, z)
        var x = cx - clearance
        while x <= cx + clearance {
            if height(p, x, z) > ceiling { return false }
            x += clearance / 4
        }
        return true
    }
}

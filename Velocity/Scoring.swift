// Scoring.swift — speed tiers, round score, skill rating with placement.
// Pure math; host-tested in CI. Rating is a solo Skill Rating (not Elo):
// normalized round performance vs an expected curve, bounded updates,
// uncertainty that shrinks with samples. Practice never rates.
import Foundation
import simd

public struct SpeedTier: Equatable {
    public var index: Int
    public var multiplier: Double   // permitted speed vs baseline
    public var unlockSeconds: Double // clean survival needed
    public static let all: [SpeedTier] = [
        SpeedTier(index: 0, multiplier: 1.00, unlockSeconds: 0),
        SpeedTier(index: 1, multiplier: 1.15, unlockSeconds: 40),
        SpeedTier(index: 2, multiplier: 1.30, unlockSeconds: 95),
        SpeedTier(index: 3, multiplier: 1.50, unlockSeconds: 165),
        SpeedTier(index: 4, multiplier: 1.75, unlockSeconds: 255),
        SpeedTier(index: 5, multiplier: 2.00, unlockSeconds: 370),
    ]
    public var label: String { return "\(Int((multiplier * 100).rounded()))%" }
}

public struct RoundScore {
    public var survivalPoints: Double = 0
    public var distancePoints: Double = 0
    public var speedPoints: Double = 0
    public var cleanPoints: Double = 0
    public var evasionPoints: Double = 0
    public var total: Double {
        return survivalPoints + distancePoints + speedPoints +
               cleanPoints + evasionPoints
    }
    public init() {}
}

public struct ScoringState {
    public var score = RoundScore()
    public var elapsed: Double = 0
    public var distance: Double = 0       // meters flown
    public var progress: Double = 0       // meters down-corridor
    public var cleanTime: Double = 0      // since last damage/scrape
    public var tierIndex: Int = 0
    public var tierJustUnlocked: Bool = false
    public var nearMissCount: Int = 0
    private var lastPosition: Vec3? = nil

    public init() {}
    public var tier: SpeedTier { return SpeedTier.all[tierIndex] }

    public mutating func reset() { self = ScoringState() }

    /// Advance scoring. `agl` = height above terrain, `inValley` = below
    /// surrounding wall tops (risk bonus, capped), `speedFraction` vs baseline.
    public mutating func update(dt: Double, position: Vec3, speed: Double,
                                speedFraction: Double, agl: Double,
                                inValley: Bool, tookDamage: Bool) {
        elapsed += dt
        if let last = lastPosition {
            distance += lengthd(position - last)
        }
        lastPosition = position
        progress = max(progress, -position.z)
        if tookDamage { cleanTime = 0 } else { cleanTime += dt }

        tierJustUnlocked = false
        let next = tierIndex + 1
        if next < SpeedTier.all.count &&
           cleanTime >= SpeedTier.all[next].unlockSeconds &&
           elapsed >= SpeedTier.all[next].unlockSeconds {
            tierIndex = next
            tierJustUnlocked = true
        }

        let mult = tier.multiplier
        score.survivalPoints += 10 * mult * dt
        score.distancePoints += speed * dt * 0.012 * mult
        // Sustained controlled speed above baseline.
        if speedFraction > 1.02 {
            score.speedPoints += (speedFraction - 1) * 26 * dt
        }
        // Clean low valley flying: rewarding but capped, no near-miss farm.
        if inValley && agl > 25 && agl < 260 && cleanTime > 8 {
            score.cleanPoints += 6 * mult * dt
        }
    }

    /// Projectile near-miss evasion bonus with diminishing returns.
    public mutating func registerNearMiss() {
        nearMissCount += 1
        let base = 90.0
        score.evasionPoints += base / (1 + Double(nearMissCount) * 0.35)
    }
}

// MARK: - Skill rating

public struct SkillRating: Codable {
    public var rating: Double = 1000
    public var uncertainty: Double = 350   // shrinks with rated rounds
    public var placementRoundsDone: Int = 0
    public var ratedRounds: Int = 0
    public var bestScore: Double = 0
    public static let placementRequired = 3

    public init() {}
    public var inPlacement: Bool {
        return placementRoundsDone < SkillRating.placementRequired
    }
    public var display: String {
        if inPlacement {
            return "Placement \(placementRoundsDone)/\(SkillRating.placementRequired)"
        }
        return "\(Int(rating.rounded()))"
    }

    /// Expected score for a pilot of this rating on a standard seed.
    /// Curve fitted so ~3 min survival at tier 2 ≈ rating 1000 performance.
    public static func expectedScore(rating: Double) -> Double {
        return 900 * exp((rating - 1000) / 650)
    }

    /// Apply a finished rated round. Returns rating delta (0 in practice,
    /// handled by caller not calling this). Bounded, explained, versioned.
    @discardableResult
    public mutating func applyRound(score: Double, seedDifficulty: Double) -> Double {
        bestScore = max(bestScore, score)
        let expected = SkillRating.expectedScore(rating: rating) *
            clampd(seedDifficulty, 0.7, 1.4)
        // Performance ratio in log space: doubling expected ≈ +1 unit.
        let perf = log(max(1, score) / max(1, expected)) / log(2)
        let k = inPlacement ? 90.0 : clampd(uncertainty / 9, 10, 38)
        var delta = clampd(perf * k, -120, 120)
        if !inPlacement { delta = clampd(delta, -40, 40) }
        rating = clampd(rating + delta, 100, 3000)
        if inPlacement { placementRoundsDone += 1 }
        ratedRounds += 1
        uncertainty = max(60, uncertainty * 0.82)
        return delta
    }
}

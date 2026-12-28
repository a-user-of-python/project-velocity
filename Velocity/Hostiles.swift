// Hostiles.swift — evasion pressure, not combat: the player has no
// weapons. Hostiles appear after an endurance threshold with warning,
// fly imperfect attack runs (reaction delay, aim error, bursts with
// gaps, occasional disengage), and fire readable tracer projectiles.
// Flares are limited countermeasures. Pure logic; host-tested in CI.
import Foundation
import simd

public enum HostilePhase {
    case approach    // closing to attack geometry
    case attackRun   // lining up, lock warning, then burst
    case reposition  // overshot / lost track, turning back
    case disengage   // leaving, will despawn
}

public struct Hostile {
    public var id: Int
    public var position: Vec3
    public var velocity: Vec3
    public var orientation: simd_quatf
    public var phase: HostilePhase = .approach
    public var phaseTime: Double = 0
    public var lockTime: Double = 0      // time spent tracking before burst
    public var burstLeft: Int = 0
    public var shotTimer: Double = 0
    public var skill: Double             // 0...1, grows with time/rating
    public var aimError: Vec3 = Vec3(0, 0, 0)
    public var rng: RNG

    public var forward: Vec3 { return vec3d(orientation.act(Vec3f(0, 0, -1))) }
    public var speed: Double { return lengthd(velocity) }
}

public struct Projectile {
    public var position: Vec3
    public var velocity: Vec3
    public var life: Double
    public var active: Bool = true
    public var passedPlayer: Bool = false
    public var closestApproach: Double = 1e9
}

public struct Flare {
    public var position: Vec3
    public var velocity: Vec3
    public var life: Double
}

public struct HostileEvents {
    public var warningStarted: Bool = false   // first hostile inbound
    public var lockWarning: Bool = false      // someone is tracking you
    public var shotsFired: Int = 0
    public var nearMisses: Int = 0
    public var hits: [(part: AircraftPart, amount: Double)] = []
    public init() {}
}

public struct HostileSystem {
    public var hostiles: [Hostile] = []
    public var projectiles: [Projectile] = []
    public var flares: [Flare] = []
    public var flareCharges: Int = 6
    public var flareCooldown: Double = 0
    public var enabled: Bool = true
    public var firstSpawnAt: Double = 90     // endurance threshold, seconds
    private var spawnTimer: Double = 0
    private var nextId: Int = 1
    private var warned: Bool = false
    public var rng: RNG

    public init(seed: UInt64) { rng = RNG(seed: seed ^ 0x405711E5) }

    public mutating func reset(seed: UInt64) {
        self = HostileSystem(seed: seed)
    }

    /// Concurrent cap grows with survival time, bounded for fairness.
    public static func maxConcurrent(elapsed: Double) -> Int {
        if elapsed < 90 { return 0 }
        if elapsed < 200 { return 1 }
        if elapsed < 340 { return 2 }
        if elapsed < 520 { return 3 }
        return 4
    }

    @discardableResult
    public mutating func deployFlare(from position: Vec3, velocity: Vec3,
                                     orientation: simd_quatf) -> Bool {
        if flareCharges <= 0 || flareCooldown > 0 { return false }
        flareCharges -= 1
        flareCooldown = 1.2
        let back = vec3d(orientation.act(Vec3f(0, -0.35, 1)))
        for i in 0..<6 {
            let spread = Vec3(rng.range(-14, 14), rng.range(-8, 2), rng.range(-6, 6))
            flares.append(Flare(position: position + back * 6,
                                velocity: velocity * 0.55 + back * 38 + spread +
                                    Vec3(0, -6 - Double(i) * 1.5, 0),
                                life: rng.range(2.2, 3.4)))
        }
        // Flares break current locks with good (not guaranteed) odds.
        for i in hostiles.indices {
            if hostiles[i].phase == .attackRun && rng.unit() < 0.78 {
                hostiles[i].phase = .reposition
                hostiles[i].phaseTime = 0
                hostiles[i].lockTime = 0
                hostiles[i].burstLeft = 0
            }
        }
        return true
    }

    public mutating func update(dt: Double, elapsed: Double,
                                player: FlightState, terrain: TerrainParams,
                                ratingFactor: Double) -> HostileEvents {
        var events = HostileEvents()
        flareCooldown = max(0, flareCooldown - dt)
        // Flares physics.
        for i in flares.indices {
            flares[i].life -= dt
            flares[i].velocity.y -= 14 * dt
            flares[i].velocity *= max(0, 1 - 0.9 * dt)
            flares[i].position += flares[i].velocity * dt
        }
        flares.removeAll { $0.life <= 0 }

        if enabled {
            let cap = HostileSystem.maxConcurrent(elapsed: elapsed)
            spawnTimer -= dt
            if elapsed >= firstSpawnAt && hostiles.count < cap && spawnTimer <= 0 {
                spawn(player: player, elapsed: elapsed, ratingFactor: ratingFactor)
                spawnTimer = rng.range(18, 30)
                if !warned { warned = true; events.warningStarted = true }
            }
        }

        // Hostile flight: steer toward a goal point with bounded turn rate,
        // terrain avoidance, imperfect tracking.
        for i in hostiles.indices {
            var h = hostiles[i]
            h.phaseTime += dt
            let toPlayer = player.position - h.position
            let dist = lengthd(toPlayer)
            var goal: Vec3
            var desiredSpeed = 235.0 + 55 * h.skill
            switch h.phase {
            case .approach:
                // Aim for a point behind/above the player.
                goal = player.position - player.forward * 650 + Vec3(0, 90, 0)
                if dist < 1150 {
                    h.phase = .attackRun; h.phaseTime = 0; h.lockTime = 0
                    h.aimError = Vec3(h.rng.range(-1, 1), h.rng.range(-1, 1),
                                      h.rng.range(-1, 1)) * (26 - 15 * h.skill)
                }
            case .attackRun:
                goal = player.position + player.velocity * (dist / 430) + h.aimError
                desiredSpeed = max(desiredSpeed, player.speed + 38)
                h.lockTime += dt
                events.lockWarning = true
                // Burst after lock-on time; flares/terrain break it (above).
                h.shotTimer -= dt
                if h.lockTime > 1.15 - 0.35 * h.skill && dist < 950 && dist > 130 {
                    if h.burstLeft == 0 && h.shotTimer <= 0 {
                        h.burstLeft = 7 + Int(h.skill * 6)
                    }
                    if h.burstLeft > 0 && h.shotTimer <= 0 {
                        fire(from: h, player: player)
                        events.shotsFired += 1
                        h.burstLeft -= 1
                        h.shotTimer = 0.11
                        if h.burstLeft == 0 { h.shotTimer = rng.range(1.6, 2.8) }
                    }
                }
                if dist < 150 || h.phaseTime > 9 {
                    h.phase = .reposition; h.phaseTime = 0; h.burstLeft = 0
                    if h.rng.unit() < 0.16 { h.phase = .disengage }
                }
            case .reposition:
                // Swing wide and come back; sometimes loses track.
                let side = (h.id % 2 == 0) ? 1.0 : -1.0
                goal = player.position + player.right * side * 900 +
                       player.forward * 500 + Vec3(0, 160, 0)
                if h.phaseTime > 6.5 || (dist > 1300 && h.phaseTime > 3) {
                    h.phase = .approach; h.phaseTime = 0
                }
            case .disengage:
                goal = h.position + h.forward * 3000 + Vec3(0, 300, 0)
            }
            // Terrain avoidance overrides goal when ground is close ahead.
            let ahead = h.position + h.forward * 420
            let groundAhead = Terrain.height(terrain, ahead.x, ahead.z)
            let groundHere = Terrain.height(terrain, h.position.x, h.position.z)
            if h.position.y < max(groundAhead, groundHere) + 130 {
                goal = h.position + h.forward * 800 +
                       Vec3(0, max(groundAhead, groundHere) + 340 - h.position.y, 0)
            }
            steer(hostile: &h, goal: goal, desiredSpeed: desiredSpeed, dt: dt)
            hostiles[i] = h
        }
        hostiles.removeAll {
            $0.phase == .disengage && $0.phaseTime > 14 ||
            lengthd($0.position - player.position) > 9000
        }

        // Projectiles: readable tracers, proximity hits mapped to parts.
        for i in projectiles.indices {
            var pr = projectiles[i]
            pr.life -= dt
            pr.position += pr.velocity * dt
            let rel = pr.position - player.position
            let d = lengthd(rel)
            pr.closestApproach = min(pr.closestApproach, d)
            if d < 7.5 && pr.active {
                pr.active = false
                // Body-space offset decides the damaged part.
                let inv = simd_inverse(player.orientation)
                let body = vec3d(inv.act(vec3f(rel)))
                let part = DamageState.part(forBodyOffset: body)
                events.hits.append((part: part, amount: 0.16))
            } else if !pr.passedPlayer && dotd(rel, pr.velocity) > 0 {
                pr.passedPlayer = true
                if pr.closestApproach < 46 && pr.closestApproach >= 7.5 {
                    events.nearMisses += 1
                }
            }
            if pr.position.y < Terrain.height(terrain, pr.position.x, pr.position.z) {
                pr.active = false
            }
            projectiles[i] = pr
        }
        projectiles.removeAll { !$0.active || $0.life <= 0 }
        return events
    }

    private mutating func spawn(player: FlightState, elapsed: Double,
                                ratingFactor: Double) {
        // Distant, visible silhouette: ahead-side, above, never on top.
        let side = rng.sign()
        let pos = player.position + player.forward * rng.range(2600, 3400) +
                  player.right * side * rng.range(700, 1300) +
                  Vec3(0, rng.range(180, 420), 0)
        let toPlayer = normalizedd(player.position - pos)
        let q = quatLooking(direction: toPlayer)
        let skill = clampd(0.25 + elapsed / 900 + ratingFactor * 0.2, 0.2, 0.92)
        hostiles.append(Hostile(
            id: nextId, position: pos, velocity: toPlayer * 250,
            orientation: q, skill: skill, rng: RNG(seed: rng.next())))
        nextId += 1
    }

    private mutating func fire(from h: Hostile, player: FlightState) {
        // Lead the player with error that shrinks as skill grows; the
        // player can always out-turn the solution.
        let dist = lengthd(player.position - h.position)
        let tof = dist / 430
        let err = (1 - h.skill) * 30 + 7
        let aim = player.position + player.velocity * tof +
            Vec3(rng.range(-err, err), rng.range(-err, err), rng.range(-err, err))
        let dir = normalizedd(aim - h.position)
        projectiles.append(Projectile(
            position: h.position + dir * 14,
            velocity: dir * 430 + h.velocity * 0.35,
            life: 4.5))
        if projectiles.count > 160 { projectiles.removeFirst(projectiles.count - 160) }
    }

    private func steer(hostile h: inout Hostile, goal: Vec3,
                       desiredSpeed: Double, dt: Double) {
        let toGoal = normalizedd(goal - h.position)
        let fwd = h.forward
        let axis = crossd(fwd, toGoal)
        let sinA = lengthd(axis)
        let cosA = clampd(dotd(fwd, toGoal), -1, 1)
        if sinA > 0.0001 {
            let ang = atan2(sinA, cosA)
            let maxTurn = (0.62 + 0.4 * h.skill) * dt
            let step = min(ang, maxTurn)
            let q = simd_quatf(angle: Float(step),
                               axis: vec3f(normalizedd(axis)))
            h.orientation = simd_normalize(q * h.orientation)
        }
        // Bank into the turn for looks.
        let right = vec3d(h.orientation.act(Vec3f(1, 0, 0)))
        let wantBank = clampd(axis.y * 1.4, -1, 1)
        let bankErr = wantBank - clampd(right.y, -1, 1)
        h.orientation = simd_normalize(
            h.orientation * simd_quatf(angle: Float(-bankErr * 1.8 * dt),
                                       axis: Vec3f(0, 0, 1)))
        let speed = h.speed + (desiredSpeed - h.speed) * min(1, 0.7 * dt)
        h.velocity = h.forward * speed + Vec3(0, -2, 0)
        h.position += h.velocity * dt
    }
}

/// Quaternion whose -Z faces `direction`, up as close to world up as possible.
public func quatLooking(direction: Vec3) -> simd_quatf {
    let f = normalizedd(direction)
    let worldUp = Vec3(0, 1, 0)
    var right = crossd(worldUp, f * -1) // right = up x back
    if lengthd(right) < 0.001 { right = Vec3(1, 0, 0) }
    right = normalizedd(right)
    let up = crossd(f * -1, right)
    let m = float3x3(columns: (vec3f(right), vec3f(up), vec3f(f * -1)))
    return simd_quatf(m)
}

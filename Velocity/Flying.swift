// Flying.swift — flight model. Feel adapted from Sky Bounty web flight
// (spring-smoothed inputs, speed-scaled authority with corner-speed peak,
// soft G cap, bank-to-turn coordination, auto-level hands-off, stall mush,
// climb/turn energy bleed) layered over a momentum velocity model with
// lift/drag/thrust/gravity, AoA and stall. Fixed-timestep, deterministic.
// Pure math; host-tested in CI.
import Foundation
import simd

public enum AssistMode: Int, Codable, CaseIterable {
    case assisted = 0   // coordination + auto-level + stall protection
    case advanced = 1   // raw rates, real stall, manual coordination
    case arcade = 2     // strongest assists, forgiving
    public var displayName: String {
        switch self {
        case .assisted: return "Assisted"
        case .advanced: return "Advanced"
        case .arcade: return "Arcade"
        }
    }
}

public struct AircraftSpec {
    public var name: String
    public var baselineMaxSpeed: Double  // m/s at 100% tier
    public var agility: Double
    public var stallSpeed: Double        // m/s
    public var thrustAccel: Double       // m/s^2 at full throttle, sea level
    public init(name: String, baselineMaxSpeed: Double, agility: Double,
                stallSpeed: Double, thrustAccel: Double) {
        self.name = name
        self.baselineMaxSpeed = baselineMaxSpeed
        self.agility = agility
        self.stallSpeed = stallSpeed
        self.thrustAccel = thrustAccel
    }
    public static let velocityOne = AircraftSpec(
        name: "Velocity One", baselineMaxSpeed: 245, agility: 1.0,
        stallSpeed: 62, thrustAccel: 26)
}

public struct FlightState {
    public var position: Vec3 = Vec3(0, 320, 0)
    public var velocity: Vec3 = Vec3(0, 0, -180)
    public var orientation: simd_quatf = simd_quatf(angle: 0, axis: Vec3f(0, 1, 0))
    public var throttle: Double = 0.72
    public var engineSpool: Double = 0.72
    public var speed: Double = 180        // airspeed magnitude
    public var aoaDegrees: Double = 0
    public var gLoad: Double = 1
    public var stalling: Bool = false
    public var stallTime: Double = 0
    // Spring-smoothed inputs (Sky Bounty feel).
    public var smoothPitch: Double = 0
    public var smoothPitchVel: Double = 0
    public var smoothRoll: Double = 0
    public var smoothRollVel: Double = 0
    public var damage = DamageState()

    public init() {}

    public var forward: Vec3 { return vec3d(orientation.act(Vec3f(0, 0, -1))) }
    public var right: Vec3 { return vec3d(orientation.act(Vec3f(1, 0, 0))) }
    public var up: Vec3 { return vec3d(orientation.act(Vec3f(0, 1, 0))) }
    public var headingDegrees: Double {
        let f = forward
        var deg = atan2(f.x, -f.z) * 180 / Double.pi
        if deg < 0 { deg += 360 }
        return deg
    }
    public var bankDegrees: Double {
        return asin(clampd(right.y, -1, 1)) * 180 / Double.pi
    }
    public var pitchDegrees: Double {
        return asin(clampd(forward.y, -1, 1)) * 180 / Double.pi
    }
}

public enum Flying {
    /// Advance one fixed step. `speedCap` is the current tier's permitted
    /// speed (baseline * tier). Returns nothing; mutates state.
    public static func step(state: inout FlightState, input: InputState,
                            spec: AircraftSpec, assist: AssistMode,
                            speedCap: Double, dt: Double) {
        let mods = DamageModifiers.from(state.damage,
                                        speedFraction: state.speed / spec.baselineMaxSpeed)
        state.throttle = clampd(state.throttle + input.throttleDelta * dt, 0, 1)
        if input.brake { state.throttle = max(0, state.throttle - dt * 1.4) }
        // Engine spool lag, slowed by engine damage.
        let spoolRate = 1.6 * mods.thrustScale + 0.25
        state.engineSpool += (state.throttle - state.engineSpool) *
            min(1, spoolRate * dt)

        // --- input shaping (Sky Bounty) ---
        var pitch = input.pitch
        var roll = input.roll
        let authorityBase = clampd(0.6 + state.speed / spec.baselineMaxSpeed * 0.55,
                                   0.6, 1.12)
        // Corner speed: authority peaks near 62% of baseline.
        let corner = 1 - 0.28 * abs(state.speed / spec.baselineMaxSpeed - 0.62)
        var authority = authorityBase * corner

        let stallAbs = spec.stallSpeed / max(0.45, mods.liftScale)
        let stalling = state.speed < stallAbs
        state.stalling = stalling
        if stalling {
            state.stallTime += dt
            switch assist {
            case .arcade:
                pitch = min(pitch, 0.1); authority *= 0.85
            case .assisted:
                authority *= 0.55
            case .advanced:
                authority *= 0.45
            }
        } else {
            state.stallTime = 0
        }

        state.smoothPitch = smoothDamp(state.smoothPitch, pitch,
                                       &state.smoothPitchVel, 8.5, dt)
        state.smoothRoll = smoothDamp(state.smoothRoll, roll,
                                      &state.smoothRollVel, 7.5, dt)

        // --- rotation rates ---
        let gCap = 1.75 - max(0, state.speed / spec.baselineMaxSpeed - 1) * 0.45
        var pitchRate = clampd(state.smoothPitch * 1.5 * spec.agility * authority *
                               mods.pitchAuthority, -gCap, gCap)
        if stalling && assist != .arcade && state.smoothPitch > 0.18 {
            // Nose drops in a held stall.
            pitchRate -= 0.85 * (1 - state.speed / max(1, stallAbs))
        }
        state.gLoad = 1 + pitchRate * state.speed / 26
        // Structural limit: damaged fuselage softens hard pulls.
        let gLimit = 9.0 * mods.structuralLimit
        if state.gLoad > gLimit && pitchRate > 0 {
            pitchRate *= gLimit / state.gLoad
            state.gLoad = gLimit
        }

        var rollRate = -state.smoothRoll * 2.35 * spec.agility * authority *
            mods.rollAuthority
        rollRate -= mods.rollBias // toward damaged wing (sign: +bias = left weak)
        if stalling && state.stallTime > 1.25 && assist == .advanced {
            rollRate += 1.5 // spin departure, advanced only
        }

        var q = state.orientation
        q = q * simd_quatf(angle: Float(pitchRate * dt), axis: Vec3f(1, 0, 0))
        q = q * simd_quatf(angle: Float(rollRate * dt), axis: Vec3f(0, 0, 1))
        // Yaw: manual rudder + coordinated bank turn.
        let rightVec = vec3d(q.act(Vec3f(1, 0, 0)))
        var yawRate = input.yaw * 0.55 * authority * mods.yawStability
        if assist != .advanced {
            yawRate += rightVec.y * 1.3 * spec.agility * authority
        } else {
            yawRate += rightVec.y * 0.55 * authority
        }
        // Yaw wander when vertical stabilizer is damaged.
        if mods.yawStability < 0.85 {
            yawRate += sin(state.position.z * 0.01) * (0.85 - mods.yawStability) * 0.35
        }
        q = simd_quatf(angle: Float(yawRate * dt), axis: Vec3f(0, 1, 0)) * q
        // Gentle auto-level hands-off (assisted/arcade).
        if assist != .advanced && abs(roll) < 0.09 && abs(state.smoothRoll) < 0.35 {
            let lvl = assist == .arcade ? 1.4 : 0.8
            q = q * simd_quatf(angle: Float(-rightVec.y * lvl * dt),
                               axis: Vec3f(0, 0, 1))
        }
        state.orientation = simd_normalize(q)

        // --- velocity dynamics: momentum + aero ---
        let fwd = state.forward
        let up = state.up
        let velDir = normalizedd(state.velocity)
        // Angle of attack between velocity and nose (pitch plane approx).
        let aoa = asin(clampd(dotd(velDir, up), -1, 1))
        state.aoaDegrees = aoa * 180 / Double.pi

        // Lift curve with stall break.
        let aoaDeg = abs(state.aoaDegrees)
        var cl = clampd(state.aoaDegrees * 0.09, -1.1, 1.35)
        if aoaDeg > 17 {
            cl *= max(0.25, 1 - (aoaDeg - 17) * 0.07)
        }
        let qDyn = 0.5 * 1.225 * state.speed * state.speed
        let liftAccel = qDyn * 0.0016 * cl * mods.liftScale
        // Drag polar + damage drag + induced drag in turns.
        let cd = 0.021 + 0.055 * cl * cl
        var dragAccel = qDyn * 0.0016 * cd * mods.dragScale
        dragAccel += abs(state.smoothRoll) * abs(pitchRate) * 2.2 // turn bleed

        var accel = Vec3(0, -9.81, 0)
        accel += up * liftAccel
        accel -= velDir * dragAccel
        // Thrust along nose, capped by tier permitted speed (soft wall:
        // thrust fades as speed approaches cap, drag still applies).
        let capFade = clampd(1 - (state.speed - speedCap * 0.92) /
                              max(1, speedCap * 0.16), 0, 1)
        let thrust = spec.thrustAccel * state.engineSpool * mods.thrustScale * capFade
        accel += fwd * thrust
        // Velocity alignment: lift turns the velocity vector toward the
        // nose; weaker when stalling or wings damaged (drift/mush).
        let alignRate = (stalling ? 0.35 : 1.5) * mods.liftScale *
            clampd(state.speed / 160, 0.3, 1.3)
        let targetVel = fwd * state.speed
        state.velocity += (targetVel - state.velocity) * min(1, alignRate * dt)
        state.velocity += accel * dt
        // Hard speed bounds keep the sim stable at extreme tiers.
        var sp = lengthd(state.velocity)
        let hardMax = spec.baselineMaxSpeed * 2.25
        if sp > hardMax {
            state.velocity *= hardMax / sp
            sp = hardMax
        }
        if sp < 8 { // never fully stop in air; nose drops, speed builds
            state.velocity += fwd * (8 - sp) * dt * 2
            sp = lengthd(state.velocity)
        }
        state.speed = sp
        state.position += state.velocity * dt
        // Soft ceiling.
        if state.position.y > 2400 {
            state.position.y = 2400
            if state.velocity.y > 0 { state.velocity.y *= 0.4 }
        }
    }
}

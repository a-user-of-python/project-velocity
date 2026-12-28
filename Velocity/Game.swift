// Game.swift — round orchestration: states, fixed-step simulation loop,
// collisions, camera, progression/profile persistence, settings.
// Rendering lives in Graphics.swift; menus/HUD in ContentView.swift.
import Foundation
import simd
#if canImport(Combine)
import Combine
#endif

public enum GamePhase {
    case menu        // attract flyover behind title
    case flying
    case paused
    case roundEnd
}

public enum CameraMode: Int, Codable, CaseIterable {
    case chase = 0
    case cockpit = 1
    public var displayName: String { return self == .chase ? "Chase" : "Cockpit" }
}

public struct GameSettings: Codable {
    public var quality: Int = 0          // 0 auto, 1 ultra, 2 high, 3 balanced
    public var fov: Double = 68
    public var hudScale: Double = 1.0
    public var reduceMotion: Bool = false
    public var assist: AssistMode = .assisted
    public var simplifiedDamage: Bool = false
    public var controls = ControlSettings()
    public var masterVolume: Double = 0.9
    public var engineVolume: Double = 0.55
    public var windVolume: Double = 0.5
    public var warningVolume: Double = 0.8
    public var debugOverlay: Bool = false
    public init() {}
}

public struct PlayerProfile: Codable {
    public var rating = SkillRating()
    public var totalDistance: Double = 0
    public var totalRounds: Int = 0
    public var xp: Double = 0
    public var selectedPaint: Int = 0
    public var selectedTheme: Int = 0
    public var tutorialDone: Bool = false
    public init() {}
    public var level: Int { return Int(sqrt(xp / 1200)) }
    public func paintUnlocked(_ p: PaintScheme) -> Bool {
        return level >= p.unlockLevel
    }
    public func themeUnlocked(_ t: TerrainTheme) -> Bool {
        switch t {
        case .alpine: return true
        case .forested: return level >= 1
        case .coastal: return level >= 3
        case .arid: return level >= 5
        }
    }
}

public struct RoundSummary {
    public var score: Double = 0
    public var breakdown = RoundScore()
    public var duration: Double = 0
    public var distance: Double = 0
    public var topTier: String = "100%"
    public var ratingDelta: Double = 0
    public var wasPractice: Bool = false
    public var cause: String = ""
    public var seed: UInt64 = 0
    public init() {}
}

#if canImport(Combine)
public final class Game: ObservableObject {
    @Published public var phase: GamePhase = .menu
#else
public final class Game {
    public var phase: GamePhase = .menu
#endif
    public var settings = GameSettings()
    public var profile = PlayerProfile()
    public var flight = FlightState()
    public var scoring = ScoringState()
    public var hostiles: HostileSystem
    public var terrainParams: TerrainParams
    public var spec = AircraftSpec.velocityOne
    public var cameraMode: CameraMode = .chase
    public var practice: Bool = false
    public var seed: UInt64 = 20261228
    public var summary = RoundSummary()
    public var banner: String? = nil
    public var bannerUntil: Double = 0
    public var lockWarning: Bool = false
    public var threatBearing: Double? = nil // radians relative to nose
    public var shake: Double = 0
    public var damageFlash: Double = 0
    public var time: Double = 0
    public var tutorialStep: Int = 0
    public let audio = AudioEngine()

    private var accumulator: Double = 0
    private var menuTime: Double = 0
    private var lastBannerKey: String = ""

    public init() {
        terrainParams = TerrainParams(seed: seed, theme: .alpine)
        hostiles = HostileSystem(seed: seed)
        loadPersisted()
        resetAttract()
    }

    // MARK: persistence
    private func loadPersisted() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: "velocity.profile.v1"),
           let p = try? JSONDecoder().decode(PlayerProfile.self, from: data) {
            profile = p
        }
        if let data = d.data(forKey: "velocity.settings.v1"),
           let s = try? JSONDecoder().decode(GameSettings.self, from: data) {
            settings = s
        }
        applyAudioSettings()
    }
    public func persist() {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(profile) {
            d.set(data, forKey: "velocity.profile.v1")
        }
        if let data = try? JSONEncoder().encode(settings) {
            d.set(data, forKey: "velocity.settings.v1")
        }
    }
    public func applyAudioSettings() {
        audio.masterVolume = Float(settings.masterVolume)
        audio.engineVolume = Float(settings.engineVolume)
        audio.windVolume = Float(settings.windVolume)
        audio.warningVolume = Float(settings.warningVolume)
    }
    public func eraseData() {
        profile = PlayerProfile()
        persist()
    }

    // MARK: round flow
    public func startRound(seed newSeed: UInt64, theme: TerrainTheme,
                           practice isPractice: Bool, hostilesEnabled: Bool = true) {
        seed = newSeed
        practice = isPractice
        terrainParams = TerrainParams(seed: seed, theme: theme)
        hostiles.reset(seed: seed)
        hostiles.enabled = hostilesEnabled
        if isPractice && !hostilesEnabled { hostiles.enabled = false }
        scoring.reset()
        flight = FlightState()
        let startZ = 0.0
        let cx = Terrain.centerX(terrainParams, startZ)
        let floorH = Terrain.floorHeight(terrainParams, startZ)
        flight.position = Vec3(cx, floorH + 330, startZ)
        flight.velocity = Vec3(0, 0, -185)
        flight.speed = 185
        flight.throttle = 0.74
        flight.engineSpool = 0.74
        // Face down-corridor.
        let aheadX = Terrain.centerX(terrainParams, startZ - 900)
        flight.orientation = quatLooking(
            direction: normalizedd(Vec3(aheadX - cx, -12, -900)))
        phase = .flying
        tutorialStep = profile.tutorialDone ? 99 : 0
        showBanner(isPractice ? "Practice — unrated" :
                   (profile.rating.inPlacement ?
                    "Placement round \(profile.rating.placementRoundsDone + 1) of 3" :
                    "Survive. Speed tiers unlock as you fly clean."))
        audio.start()
    }

    public func endRound(cause: String) {
        if phase != .flying && phase != .paused { return }
        summary = RoundSummary()
        summary.score = scoring.score.total
        summary.breakdown = scoring.score
        summary.duration = scoring.elapsed
        summary.distance = scoring.distance
        summary.topTier = scoring.tier.label
        summary.wasPractice = practice
        summary.cause = cause
        summary.seed = seed
        profile.totalDistance += scoring.distance
        profile.totalRounds += 1
        profile.xp += scoring.score.total * 0.02 + scoring.elapsed * 0.6
        if practice {
            summary.ratingDelta = 0
            profile.rating.bestScore = max(profile.rating.bestScore,
                                           scoring.score.total)
        } else {
            // Ranked seeds are normalized: difficulty factor near 1.
            summary.ratingDelta = profile.rating.applyRound(
                score: scoring.score.total, seedDifficulty: 1.0)
        }
        persist()
        phase = .roundEnd
        audio.impact()
    }

    public func resume() { if phase == .paused { phase = .flying } }
    public func pause() { if phase == .flying { phase = .paused } }
    public func quitToMenu() {
        phase = .menu
        resetAttract()
        persist()
    }

    private func resetAttract() {
        terrainParams = TerrainParams(
            seed: seed,
            theme: TerrainTheme(rawValue: profile.selectedTheme) ?? .alpine)
        flight = FlightState()
        let cx = Terrain.centerX(terrainParams, 0)
        flight.position = Vec3(cx, Terrain.floorHeight(terrainParams, 0) + 300, 400)
        flight.velocity = Vec3(0, 0, -170)
        flight.speed = 170
        flight.throttle = 0.7
        menuTime = 0
    }

    public func showBanner(_ text: String, seconds: Double = 4) {
        if text == lastBannerKey && time < bannerUntil { return }
        lastBannerKey = text
        banner = text
        bannerUntil = time + seconds
    }

    // MARK: simulation
    /// Called every rendered frame with real dt; sim runs fixed 120 Hz.
    public func update(dt realDt: Double, input: InputState) {
        time += realDt
        if banner != nil && time > bannerUntil { banner = nil }
        shake = max(0, shake - realDt * 1.8)
        damageFlash = max(0, damageFlash - realDt * 2.2)

        switch phase {
        case .menu:
            menuTime += realDt
            // Attract autopilot: follow the corridor centerline.
            var auto = InputState()
            let targetZ = flight.position.z - 1400
            let targetX = Terrain.centerX(terrainParams, targetZ)
            let targetY = Terrain.floorHeight(terrainParams, targetZ) + 300
            let toTarget = Vec3(targetX, targetY, targetZ) - flight.position
            let desired = quatLooking(direction: normalizedd(toTarget))
            flight.orientation = simd_slerp(flight.orientation, desired,
                                            Float(min(1, realDt * 0.55)))
            flight.velocity = flight.forward * 172
            flight.speed = 172
            flight.position += flight.velocity * realDt
            if flight.position.z < -26000 { resetAttract() }
            _ = auto
            audio.update(throttle: 0, speedFraction: 0, flying: false)
        case .flying:
            if input.pausePressed {
                phase = .paused
                return
            }
            if input.cameraPressed {
                cameraMode = cameraMode == .chase ? .cockpit : .chase
            }
            if input.flarePressed {
                if hostiles.deployFlare(from: flight.position,
                                        velocity: flight.velocity,
                                        orientation: flight.orientation) {
                    audio.flareWhoosh()
                }
            }
            accumulator += min(realDt, 0.1)
            let step = 1.0 / 120.0
            var steps = 0
            while accumulator >= step && steps < 14 {
                fixedStep(dt: step, input: input)
                accumulator -= step
                steps += 1
                if phase != .flying { break }
            }
            audio.update(throttle: flight.engineSpool,
                         speedFraction: flight.speed / spec.baselineMaxSpeed,
                         flying: true)
            if flight.stalling && settings.assist != .arcade {
                audio.warningBeep()
            }
            if lockWarning { audio.lockTone() }
        case .paused, .roundEnd:
            audio.update(throttle: 0, speedFraction: 0, flying: false)
        }
    }

    private func fixedStep(dt: Double, input: InputState) {
        let cap = spec.baselineMaxSpeed * scoring.tier.multiplier
        Flying.step(state: &flight, input: input, spec: spec,
                    assist: settings.assist, speedCap: cap, dt: dt)

        // Terrain collision: scrape vs crash by closing geometry.
        let groundH = Terrain.height(terrainParams,
                                     flight.position.x, flight.position.z)
        let agl = flight.position.y - groundH
        var tookDamage = false
        if agl < 3.2 {
            let sink = -flight.velocity.y
            let slopeN = Terrain.normal(terrainParams,
                                        flight.position.x, flight.position.z)
            let intoGround = -dotd(normalizedd(flight.velocity), slopeN)
            if intoGround > 0.42 || sink > 46 || flight.speed < spec.stallSpeed * 0.8 {
                flight.damage.applyHit(.fuselage, amount: 1, time: time)
                endRound(cause: "Terrain impact")
                return
            }
            // Shallow scrape: damage the low side, bounce back into air.
            let part: AircraftPart = flight.right.y > 0.25 ? .leftWing :
                (flight.right.y < -0.25 ? .rightWing : .fuselage)
            flight.damage.applyHit(part, amount: 0.10 + intoGround * 0.22,
                                   time: time,
                                   simplified: settings.simplifiedDamage)
            tookDamage = true
            damageFlash = 1
            shake = min(1, shake + 0.7)
            audio.impact()
            flight.position.y = groundH + 4.5
            flight.velocity.y = abs(flight.velocity.y) * 0.35 + 14
            flight.velocity *= 0.86
            showBanner("\(part.displayName) scraped", seconds: 2.5)
            if flight.damage.isFatal {
                endRound(cause: "\(part.displayName) destroyed")
                return
            }
        }
        // Water contact at speed is a crash; slow dip is heavy damage.
        let waterY = terrainParams.theme.waterLevel
        if flight.position.y < waterY + 1.5 && groundH < waterY {
            if flight.speed > 120 || flight.velocity.y < -18 {
                endRound(cause: "Water impact")
                return
            }
            flight.position.y = waterY + 3
            flight.velocity.y = 16
            flight.damage.applyHit(.fuselage, amount: 0.18, time: time,
                                   simplified: settings.simplifiedDamage)
            tookDamage = true
        }

        // Hostiles + projectiles.
        let ratingFactor = clampd((profile.rating.rating - 1000) / 1400, -0.3, 0.7)
        let events = hostiles.update(dt: dt, elapsed: scoring.elapsed,
                                     player: flight, terrain: terrainParams,
                                     ratingFactor: ratingFactor)
        lockWarning = events.lockWarning
        if events.warningStarted {
            showBanner("Hostile inbound — evade, flares on X", seconds: 5)
            audio.lockTone()
        }
        for _ in 0..<events.nearMisses { scoring.registerNearMiss() }
        for hit in events.hits {
            let fatal = flight.damage.applyHit(
                hit.part, amount: hit.amount, time: time,
                simplified: settings.simplifiedDamage)
            tookDamage = true
            damageFlash = 1
            shake = min(1, shake + 0.55)
            audio.impact()
            showBanner("\(hit.part.displayName) hit", seconds: 2.5)
            if fatal {
                endRound(cause: "\(hit.part.displayName) destroyed")
                return
            }
        }
        // Threat bearing for HUD arrow (nearest hostile).
        if let nearest = hostiles.hostiles.min(by: {
            lengthd($0.position - flight.position) <
            lengthd($1.position - flight.position)
        }) {
            let rel = normalizedd(nearest.position - flight.position)
            let f = flight.forward, r = flight.right
            threatBearing = atan2(dotd(rel, r), dotd(rel, f))
        } else {
            threatBearing = nil
        }

        // Scoring.
        let cx = Terrain.centerX(terrainParams, flight.position.z)
        let hw = Terrain.halfWidth(terrainParams, flight.position.z)
        let inValley = abs(flight.position.x - cx) < hw * 1.15
        scoring.update(dt: dt, position: flight.position, speed: flight.speed,
                       speedFraction: flight.speed / spec.baselineMaxSpeed,
                       agl: agl, inValley: inValley, tookDamage: tookDamage)
        if scoring.tierJustUnlocked {
            showBanner("Speed tier \(scoring.tier.label) unlocked", seconds: 3.5)
            audio.tierChime()
        }
        // Tutorial prompts.
        if tutorialStep < 4 {
            tutorialStep = min(4, Int(scoring.elapsed / 9))
            if tutorialStep >= 4 && !profile.tutorialDone {
                profile.tutorialDone = true
                persist()
            }
        }
        // Player-initiated exit handled by pause menu.
    }

    public var tutorialText: String? {
        if phase != .flying || tutorialStep >= 4 { return nil }
        switch tutorialStep {
        case 0: return "Left stick / drag: pitch and bank — bank to turn"
        case 1: return "RT / throttle: speed. Clean flight unlocks faster tiers"
        case 2: return "Stay in the valley. Low and clean scores more"
        default: return "Hostiles come later. X deploys flares. Y camera"
        }
    }

    public var agl: Double {
        return flight.position.y -
            Terrain.height(terrainParams, flight.position.x, flight.position.z)
    }

    /// Daily challenge seed (same for everyone that day, ranked-normalized).
    public static func dailySeed(date: Date = Date()) -> UInt64 {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day], from: date)
        let year: Int = c.year ?? 2026
        let month: Int = c.month ?? 1
        let day: Int = c.day ?? 1
        let stamp: Int = year * 10000 + month * 100 + day
        let v: UInt64 = UInt64(stamp)
        return hash64(v ^ UInt64(0xDA117))
    }
}

// Tests/main.swift — host test harness. CI compiles this together with
// the pure modules (Math, Terrain, Streaming, Damage, Flying, Hostiles,
// Scoring, Controls, Aircraft) using swiftc on a macOS runner and runs
// it. These are the exact shipped sources, not mirrors.
import Foundation
import simd

var failures = 0
var checks = 0
func check(_ cond: Bool, _ name: String) {
    checks += 1
    if !cond {
        failures += 1
        print("FAIL: \(name)")
    }
}
func approx(_ a: Double, _ b: Double, _ tol: Double) -> Bool {
    return abs(a - b) <= tol
}

// MARK: terrain determinism + corridor fairness sweep
for seed: UInt64 in [1, 42, 20261228, 987654321] {
    let p = TerrainParams(seed: seed, theme: .alpine)
    let h1 = Terrain.height(p, 123.4, -5678.9)
    let h2 = Terrain.height(p, 123.4, -5678.9)
    check(h1 == h2, "terrain deterministic seed \(seed)")
    // Corridor: centerline floor must stay low and gentle; width sane.
    var z = 0.0
    var maxFloor = -1e9
    var prevFloor = Terrain.floorHeight(p, 0)
    var maxSlope = 0.0
    while z > -120000 {
        let fh = Terrain.floorHeight(p, z)
        maxFloor = max(maxFloor, fh)
        maxSlope = max(maxSlope, abs(fh - prevFloor) / 500)
        prevFloor = fh
        let hw = Terrain.halfWidth(p, z)
        check(hw >= 330 && hw <= 1100, "halfWidth sane seed \(seed) z \(z)")
        // Navigable envelope: center ±35% width below floor+150.
        check(Terrain.sectionIsNavigable(p, z, clearance: hw * 0.35,
                                         ceiling: fh + 170),
              "corridor navigable seed \(seed) z \(z)")
        z -= 500
    }
    check(maxFloor < 90, "floor never walls up seed \(seed): \(maxFloor)")
    check(maxSlope < 0.25, "floor slope gentle seed \(seed): \(maxSlope)")
    // Walls actually rise (mountains exist).
    let cx = Terrain.centerX(p, -20000)
    let hw = Terrain.halfWidth(p, -20000)
    var wallMax = 0.0
    for side in [-1.0, 1.0] {
        var u = 1.0
        while u < 3.2 {
            wallMax = max(wallMax,
                          Terrain.height(p, cx + side * hw * u, -20000))
            u += 0.2
        }
    }
    check(wallMax > 420, "mountains rise seed \(seed): \(wallMax)")
    // Narrowing: late corridor narrower than early.
    check(Terrain.halfWidth(p, -90000) < Terrain.halfWidth(p, -1000),
          "corridor narrows seed \(seed)")
}
// Continuity: no cliffs in height field at flight scale.
do {
    let p = TerrainParams(seed: 7, theme: .alpine)
    var maxJump = 0.0
    var x = -3000.0
    while x < 3000 {
        let a = Terrain.height(p, x, -15000)
        let b = Terrain.height(p, x + 8, -15000)
        maxJump = max(maxJump, abs(b - a))
        x += 8
    }
    check(maxJump < 26, "height continuity maxJump \(maxJump)")
}
// Chunk generation shape + trees.
do {
    let p = TerrainParams(seed: 99, theme: .forested)
    let key = Streaming.key(forX: 0, z: -4000, far: false)
    let chunk = Streaming.generate(params: p, key: key, treeDensity: 0.9)
    check(chunk.vertices.count == 41 * 41 * 8, "near chunk vertex count")
    check(chunk.indices.count == 40 * 40 * 6, "near chunk index count")
    check(chunk.treeCount > 10, "forest scatter produced trees: \(chunk.treeCount)")
    let far = Streaming.generate(params: p,
                                 key: Streaming.key(forX: 0, z: -4000, far: true),
                                 treeDensity: 0.9)
    check(far.vertices.count == 33 * 33 * 8, "far chunk vertex count")
    check(far.treeCount == 0, "far chunk has no trees")
}

// MARK: damage model
do {
    var d = DamageState()
    let clean = DamageModifiers.from(d, speedFraction: 1)
    check(approx(clean.liftScale, 1, 0.001) && approx(clean.rollBias, 0, 0.001),
          "pristine damage modifiers neutral")
    d.applyHit(.rightWing, amount: 0.6, time: 0)
    let m = DamageModifiers.from(d, speedFraction: 1)
    check(m.rollBias > 0.1, "right wing hit rolls right (bias \(m.rollBias))")
    check(m.liftScale < 0.9 && m.dragScale > 1.05, "wing hit lift/drag")
    var d2 = DamageState()
    d2.applyHit(.engine, amount: 0.8, time: 0)
    check(DamageModifiers.from(d2, speedFraction: 1).thrustScale < 0.45,
          "engine hit cuts thrust")
    var d3 = DamageState()
    d3.applyHit(.leftStabilizer, amount: 0.9, time: 0)
    d3.applyHit(.rightStabilizer, amount: 0.9, time: 0)
    check(DamageModifiers.from(d3, speedFraction: 1).pitchAuthority < 0.45,
          "stabilizer hits dull pitch")
    var d4 = DamageState()
    d4.applyHit(.verticalStabilizer, amount: 0.9, time: 0)
    check(DamageModifiers.from(d4, speedFraction: 1).yawStability < 0.4,
          "fin hit hurts yaw stability")
    check(DamageState.part(forBodyOffset: Vec3(4, 0, 1)) == .rightWing,
          "part mapping right wing")
    check(DamageState.part(forBodyOffset: Vec3(0, 1.6, 5)) == .verticalStabilizer,
          "part mapping fin")
    check(DamageState.part(forBodyOffset: Vec3(-2, 0.3, 6)) == .leftStabilizer,
          "part mapping left stabilizer")
    check(DamageState.part(forBodyOffset: Vec3(0, 0, 2)) == .engine,
          "part mapping engine")
    // Minor hit stays recoverable.
    var d5 = DamageState()
    d5.applyHit(.leftWing, amount: 0.15, time: 0)
    let m5 = DamageModifiers.from(d5, speedFraction: 1)
    check(m5.liftScale > 0.92 && abs(m5.rollBias) < 0.12,
          "minor hit recoverable")
}

// MARK: flight model
func fly(seconds: Double, input: InputState,
         mutate: ((inout FlightState) -> Void)? = nil) -> FlightState {
    var s = FlightState()
    s.position = Vec3(0, 600, 0)
    s.velocity = Vec3(0, 0, -200)
    s.speed = 200
    s.throttle = 0.75
    s.engineSpool = 0.75
    mutate?(&s)
    let dt = 1.0 / 120
    var t = 0.0
    while t < seconds {
        Flying.step(state: &s, input: input, spec: .velocityOne,
                    assist: .assisted, speedCap: 245, dt: dt)
        t += dt
    }
    return s
}
do {
    let level = fly(seconds: 6, input: InputState())
    check(abs(level.position.y - 600) < 130,
          "level flight roughly holds altitude: \(level.position.y)")
    check(level.speed > 150 && level.speed < 290,
          "level flight speed sane: \(level.speed)")
    check(level.position.z < -900, "level flight travels: \(level.position.z)")

    var pull = InputState(); pull.pitch = 1
    let climbed = fly(seconds: 4, input: pull)
    check(climbed.position.y > 680, "pull climbs: \(climbed.position.y)")
    check(climbed.speed < level.speed + 5, "climb bleeds speed")

    var push = InputState(); push.pitch = -1
    let dove = fly(seconds: 4, input: push)
    check(dove.position.y < 520, "push dives: \(dove.position.y)")

    var bank = InputState(); bank.roll = 1
    let turned = fly(seconds: 5, input: bank)
    check(abs(turned.headingDegrees - 0) > 25 &&
          abs(turned.headingDegrees - 360) > 25,
          "bank turns heading: \(turned.headingDegrees)")

    // Stall: slow + pull = stalling flag, nose drops, no NaN.
    var stallInput = InputState(); stallInput.pitch = 1
    stallInput.throttleDelta = -1
    let stalled = fly(seconds: 6, input: stallInput) { s in
        s.velocity = Vec3(0, 0, -70); s.speed = 70; s.throttle = 0.1
    }
    check(stalled.speed.isFinite && stalled.position.y.isFinite,
          "stall sim finite")
    check(stalled.position.y < 700, "stall mushes, no sustained climb: \(stalled.position.y)")

    // Damaged right wing produces roll bias in flight.
    let damaged = fly(seconds: 3, input: InputState()) { s in
        s.damage.applyHit(.rightWing, amount: 0.7, time: 0)
    }
    check(damaged.bankDegrees < -4,
          "damaged right wing banks right: \(damaged.bankDegrees)")

    // Speed cap: tier cap fades thrust.
    var fast = FlightState()
    fast.position = Vec3(0, 800, 0)
    fast.velocity = Vec3(0, 0, -240); fast.speed = 240
    fast.throttle = 1; fast.engineSpool = 1
    var full = InputState()
    for _ in 0..<(120 * 8) {
        Flying.step(state: &fast, input: full, spec: .velocityOne,
                    assist: .assisted, speedCap: 245, dt: 1.0 / 120)
    }
    check(fast.speed < 285, "tier cap limits speed: \(fast.speed)")
    _ = full
}

// MARK: controls mapping matrix
do {
    let settings = ControlSettings()
    var raw = RawPad(); raw.leftY = -1 // pull back
    var mapped = ControlMapping.mapPad(raw, previous: RawPad(), settings: settings)
    check(mapped.pitch > 0.9, "pad pull = nose up \(mapped.pitch)")
    raw = RawPad(); raw.leftY = 1
    mapped = ControlMapping.mapPad(raw, previous: RawPad(), settings: settings)
    check(mapped.pitch < -0.9, "pad push = nose down")
    raw = RawPad(); raw.leftX = 1
    mapped = ControlMapping.mapPad(raw, previous: RawPad(), settings: settings)
    check(mapped.roll > 0.9, "pad right = bank right")
    raw = RawPad(); raw.leftX = 0.05
    mapped = ControlMapping.mapPad(raw, previous: RawPad(), settings: settings)
    check(mapped.roll == 0, "deadzone kills drift")
    raw = RawPad(); raw.rt = 0.5
    mapped = ControlMapping.mapPad(raw, previous: RawPad(), settings: settings)
    check(mapped.throttleDelta > 0.3 && !mapped.brake, "RT half throttle up")
    raw = RawPad(); raw.lt = 1
    mapped = ControlMapping.mapPad(raw, previous: RawPad(), settings: settings)
    check(mapped.throttleDelta < -0.7 && mapped.brake, "LT full = brake")
    raw = RawPad(); raw.x = true
    mapped = ControlMapping.mapPad(raw, previous: RawPad(), settings: settings)
    check(mapped.flarePressed, "X edge flare")
    let held = ControlMapping.mapPad(raw, previous: raw, settings: settings)
    check(!held.flarePressed, "X held is not an edge")
    raw = RawPad(); raw.y = true
    check(ControlMapping.mapPad(raw, previous: RawPad(),
                                settings: settings).cameraPressed, "Y camera")
    raw = RawPad(); raw.menu = true
    check(ControlMapping.mapPad(raw, previous: RawPad(),
                                settings: settings).pausePressed, "Menu pause")
    raw = RawPad(); raw.rb = true
    check(ControlMapping.mapPad(raw, previous: RawPad(),
                                settings: settings).yaw == 1, "RB yaw right")
    // Combine: centred touch must not dilute pad.
    var pad = InputState(); pad.pitch = 0.9; pad.padActive = true
    let touch = InputState()
    check(ControlMapping.combine(pad, touch).pitch == 0.9,
          "combine strongest wins")
    // Fake pad script covers every binding.
    var sawFlare = false, sawCamera = false, sawMenu = false
    var prev = RawPad()
    for step in 0..<FakePadScript.stepNames.count {
        let r = FakePadScript.rawPad(step: step)
        let m = ControlMapping.mapPad(r, previous: prev, settings: settings)
        sawFlare = sawFlare || m.flarePressed
        sawCamera = sawCamera || m.cameraPressed
        sawMenu = sawMenu || m.pausePressed
        prev = r
    }
    check(sawFlare && sawCamera && sawMenu, "fake pad script covers bindings")
}

// MARK: scoring + tiers + rating
do {
    var scoring = ScoringState()
    var pos = Vec3(0, 300, 0)
    for _ in 0..<(60 * 50) {
        pos.z -= 200.0 / 60
        scoring.update(dt: 1.0 / 60, position: pos, speed: 200,
                       speedFraction: 0.85, agl: 150, inValley: true,
                       tookDamage: false)
    }
    check(scoring.tierIndex >= 1, "tier unlocks after clean survival")
    check(scoring.score.total > 400, "score accumulates: \(scoring.score.total)")
    let before = scoring.score.evasionPoints
    scoring.registerNearMiss()
    scoring.registerNearMiss()
    check(scoring.score.evasionPoints > before, "near miss scores")
    var rating = SkillRating()
    check(rating.inPlacement, "starts in placement")
    var delta = rating.applyRound(score: 2600, seedDifficulty: 1)
    check(delta > 0, "strong round gains rating")
    _ = rating.applyRound(score: 2400, seedDifficulty: 1)
    _ = rating.applyRound(score: 2500, seedDifficulty: 1)
    check(!rating.inPlacement, "placement completes in 3 rounds")
    let r0 = rating.rating
    delta = rating.applyRound(score: 100, seedDifficulty: 1)
    check(delta < 0 && delta >= -40, "weak round bounded loss: \(delta)")
    check(rating.rating < r0, "rating fell")
    check(SpeedTier.all[5].multiplier == 2.0, "top tier 200%")
}

// MARK: hostiles
do {
    let params = TerrainParams(seed: 5, theme: .alpine)
    var player = FlightState()
    player.position = Vec3(Terrain.centerX(params, -30000), 700, -30000)
    player.velocity = Vec3(0, 0, -210)
    player.speed = 210
    var system = HostileSystem(seed: 5)
    var sawWarning = false
    var sawHostile = false
    var shots = 0
    var t = 0.0
    // Fast-forward: start at elapsed 95 so first spawn triggers.
    while t < 60 {
        player.position += player.velocity * (1.0 / 30)
        let events = system.update(dt: 1.0 / 30, elapsed: 95 + t,
                                   player: player, terrain: params,
                                   ratingFactor: 0)
        sawWarning = sawWarning || events.warningStarted
        sawHostile = sawHostile || !system.hostiles.isEmpty
        shots += events.shotsFired
        t += 1.0 / 30
    }
    check(sawWarning, "hostile warning fires")
    check(sawHostile, "hostile spawns after threshold")
    check(HostileSystem.maxConcurrent(elapsed: 60) == 0, "no hostiles early")
    check(HostileSystem.maxConcurrent(elapsed: 600) == 4, "hostile cap bounded")
    // Flares: limited charges, cooldown.
    var sys2 = HostileSystem(seed: 9)
    let deployed = sys2.deployFlare(from: player.position,
                                    velocity: player.velocity,
                                    orientation: player.orientation)
    check(deployed && sys2.flareCharges == 5 && !sys2.flares.isEmpty,
          "flare deploys and spends charge")
    check(!sys2.deployFlare(from: player.position, velocity: player.velocity,
                            orientation: player.orientation),
          "flare cooldown blocks spam")
    print("hostile sim: shots fired in 60s window = \(shots)")
}

// MARK: aircraft mesh
do {
    let mesh = AircraftMesh.build(paint: PaintScheme.all[0])
    check(mesh.vertices.count > 300, "jet mesh verts \(mesh.vertices.count)")
    check(mesh.indices.count % 3 == 0, "jet indices triangles")
    let maxIndex = mesh.indices.max() ?? 0
    check(Int(maxIndex) < mesh.vertices.count, "jet indices in range")
    var parts = Set<Int>()
    for v in mesh.vertices { parts.insert(Int(v.part)) }
    for part in AircraftPart.allCases {
        check(parts.contains(part.rawValue),
              "jet mesh has part \(part.displayName)")
    }
}

// MARK: input latching (v0.2 regression: dropped menu edges)
do {
    var events = InputEvents()
    var frame = InputState(); frame.confirmPressed = true
    events.latch(frame)
    for _ in 0..<4 { events.latch(InputState()) } // later frames overwrite
    check(events.confirm, "latched confirm survives later frames")
    let drained = events.drain()
    check(drained.confirm && events.isEmpty, "drain consumes once")
    var rep = MenuRepeater()
    check(rep.step(held: true, dt: 1.0/30), "repeater first step immediate")
    check(!rep.step(held: true, dt: 1.0/30), "repeater waits")
    var repeats = 0
    for _ in 0..<30 { if rep.step(held: true, dt: 1.0/30) { repeats += 1 } }
    check(repeats >= 2, "repeater repeats while held")
    check(rep.step(held: false, dt: 1.0/30) == false, "repeater release")
    var raw = RawPad(); raw.options = true
    let mapped = ControlMapping.mapPad(raw, previous: RawPad(),
                                       settings: ControlSettings())
    check(mapped.pausePressed, "options button pauses")
}
print("Velocity host tests: \(checks) checks, \(failures) failures")
if failures > 0 { exit(1) }

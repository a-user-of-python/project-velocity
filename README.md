# Project Velocity

Native Swift + Metal iOS procedural jet survival game. No offensive
combat: fly an endless seeded alpine valley that narrows as you survive,
unlock speed tiers that raise your permitted speed, evade hostile
aircraft with flares, and manage per-part damage that changes how the
jet handles.

## Architecture decision record (short)

- **Native Swift + Metal, one engine.** The design targets sustained
  60–120 fps with procedural terrain, instanced forest, and custom
  shading; a web view caps frame pacing and shader control. C++ was
  rejected for v0.1: Swift + simd is fast enough for the simulation
  sizes here and keeps one language across sim, UI, and rendering.
- **Modular files, one responsibility each** so bugs localize:
  `Flying.swift` (flight model), `Terrain.swift` (world generation),
  `Streaming.swift` (chunk gen + baked mountain shadows + forest),
  `Damage.swift` (per-part damage), `Hostiles.swift` (AI/projectiles/
  flares), `Scoring.swift` (tiers/score/skill rating), `Controls.swift`
  (pad/touch/fake-pad mapping), `Graphics.swift` (Metal renderer),
  `Shaders.swift` (all MSL), `Aircraft.swift` (procedural jet mesh),
  `Audio.swift` (procedural audio), `Game.swift` (round orchestration),
  `ContentView.swift` (menus/HUD/touch).
- **Pure core modules** (Math/Terrain/Streaming/Damage/Flying/Hostiles/
  Scoring/Controls/Aircraft) have no UIKit/Metal dependencies; CI
  compiles them with `Tests/main.swift` via swiftc and runs corridor
  fairness sweeps, flight/damage/control-matrix tests on every push.
- **Flight feel** adapted from Sky Bounty web flight: spring-smoothed
  inputs, speed-scaled authority with corner-speed peak, soft G cap,
  bank-to-turn coordination, auto-level, stall mush, energy bleed —
  layered over a momentum velocity model with lift/drag/AoA.
- **Visuals**: procedural world-space terrain material (grass/forest/
  rock strata/scree/snow), baked sun-visibility mountain shadowing,
  instanced pines, fresnel water with shore foam, procedural sky/clouds,
  height fog + aerial perspective, contrails, ACES tonemap, dynamic
  resolution. No textures, no assets.
- **Deterministic seeds** everywhere (splitmix hashing); ranked rounds
  use normalized difficulty, daily challenge shares one seed.

## Build

GitHub Actions (macos-15 standard runner) runs host tests, then builds
an unsigned IPA: `Velocity v0.1.ipa`. Bundle `com.user.velocity`,
iOS 26+, landscape, 120 Hz capable
(`CADisableMinimumFrameDurationOnPhone`).

Local: open `Velocity.xcodeproj` in Xcode, run on device/simulator.
Launch argument `-FakePadScript` drives a scripted controller matrix
through the real mapping path for simulator verification.

## Honest status

Host tests and CI prove logic and compilation only. Frame rate, thermals,
controller feel, and visual quality are device verdicts, not claims.


## v0.2
- Input: latched UI edge events (display-rate poll -> UI drain), sticky
  controller selection, menu hold-repeat, Options pauses.
- UI flow: title -> fade -> flying -> pause (focus nav) -> resume/quit;
  round-end focus nav; B backs out of submenus.
- Terrain: world-space material coordinates (v0.1.1 sampled
  camera-relative space, gluing detail to the camera), CC0 ambientCG
  Grass001/Rock030 packed maps (albedo+height, normal+roughness),
  triplanar two-scale sampling, height-blended rock, parallax detail
  at close range, GGX specular by roughness. See
  Velocity/Textures/LICENSE.txt.

## v0.3 — web pivot (2026-12-28)
Native SwiftUI rejected on device (crowded, models/lighting poor).
Rebuilt as Three.js web game in `web/` (modular: graphics/flying/
damage/hostiles/scoring/controls/audio/ui/main), bundled by
`web/build.py` into `Velocity/game.html`, hosted by WKWebView shell
(`WebShell.swift`, native pad + haptics bridges, edge-to-edge).
NOT published as a website. Native Swift sources remain in repo,
excluded from target. Logic tests: `node web/tests.js`.

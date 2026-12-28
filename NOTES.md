# Velocity quick-recall notes (2026-12-28 pivot)
User verdict native: SwiftUI crowded/cramped/half broken, models+lighting bad.
Pivot: Three.js web game (Sky Bounty quality bar) in WKWebView shell IPA, NOT a website.
Spec: no offensive combat; survival flight, endless seeded alpine valley narrowing
gradually, always navigable; speed tiers raise actual permitted speed 100->200%;
hostiles after endurance threshold, evade+flares only; per-part damage (wing=lift
loss+roll bias+drag, stabilizers=pitch authority, fin=yaw wander, engine=thrust,
fuselage=drag; scales w/ speed, accumulates, minor recoverable, visual matches);
score + persistent Skill Rating, 3 placement rounds, practice unrated; touch+GameSir;
cockpit+chase; clean labeled uncrowded UI menu->game->pause->menu.
Visual refs (velocity-refs/): photoreal alpine valleys, snow peaks, dense pine
forest, river/lake valley floor, chase cam, contrails, atmospheric haze, sun glare,
warm low sun, blue shadowed rock, green valley floor.
Every update: code diff +added/-removed. Modular files by area. Bundle com.user.velocity.

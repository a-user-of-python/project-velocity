// ContentView.swift — menus, HUD (chase + cockpit instruments), touch
// controls, settings, damage diagram. High contrast, low clutter,
// natural proportions. Controller menu navigation via renderer.lastInput.
import SwiftUI
import MetalKit

final class RendererHolder {
    var renderer: Renderer?
}

struct MetalView: UIViewRepresentable {
    let game: Game
    let touch: TouchInput
    let holder: RendererHolder
    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.clearColor = MTLClearColor(red: 0.45, green: 0.62, blue: 0.82, alpha: 1)
        view.preferredFramesPerSecond = 120
        view.isPaused = false
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = true
        if let renderer = Renderer(game: game, touch: touch) {
            holder.renderer = renderer
            view.delegate = renderer
        }
        return view
    }
    func updateUIView(_ uiView: MTKView, context: Context) {}
}

enum Screen {
    case title, settings, howTo, seedEntry, hangar
}

struct ContentView: View {
    @StateObject private var game = Game()
    @State private var touch = TouchInput()
    @State private var holder = RendererHolder()
    @State private var screen: Screen = .title
    @State private var tick: Int = 0
    @State private var seedText: String = ""
    @State private var menuFocus: Int = 0
    @State private var pauseFocus: Int = 0
    @State private var endFocus: Int = 0
    @State private var fade: Double = 0
    @State private var upRep = MenuRepeater()
    @State private var downRep = MenuRepeater()
    @State private var practiceHostiles: Bool = true
    @State private var stickOffset: CGSize = .zero

    private let timer = Timer.publish(every: 1.0 / 30.0, on: .main,
                                      in: .common).autoconnect()

    var body: some View {
        ZStack {
            MetalView(game: game, touch: touch, holder: holder)
                .ignoresSafeArea()
            if game.damageFlash > 0.02 {
                Color.red.opacity(game.damageFlash * 0.28)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            if let err = holder.renderer?.shaderError {
                VStack {
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(Color.red.opacity(0.85))
                    Spacer()
                }
                .allowsHitTesting(false)
            }
            Color.black.opacity(fade).ignoresSafeArea()
                .allowsHitTesting(false)
            switch game.phase {
            case .menu:
                menuLayer
            case .flying:
                hudLayer
                touchLayer
            case .paused:
                hudLayer
                pauseLayer
            case .roundEnd:
                roundEndLayer
            }
        }
        .onReceive(timer) { _ in
            tick += 1
            handleMenuPad()
        }
    }

    // MARK: controller menu navigation
    /// UI flow (player-expected): title --Fly--> fade --> flying
    /// --Menu/Esc--> pause (Resume/Restart/Settings/Quit, focus nav)
    /// --Resume--> flying; --Quit--> title. Round end: Fly again /
    /// New seed / Menu. B backs out of every submenu. All pad edges
    /// arrive latched from the renderer, so none are dropped between
    /// display-rate polling and this 30 Hz UI tick.
    private func handleMenuPad() {
        guard let renderer = holder.renderer else { return }
        let e = renderer.uiEvents.drain()
        let held = renderer.lastInput
        let up = e.up || upRep.step(held: held.menuUp ||
            held.pitch < -0.6, dt: 1.0 / 30)
        let down = e.down || downRep.step(held: held.menuDown ||
            held.pitch > 0.6, dt: 1.0 / 30)
        switch game.phase {
        case .menu:
            if screen == .title || screen == .seedEntry {
                if down { menuFocus = min(5, menuFocus + 1) }
                if up { menuFocus = max(0, menuFocus - 1) }
                if e.confirm {
                    if screen == .seedEntry { startPractice() }
                    else { activateTitleItem(menuFocus) }
                }
                if e.back && screen == .seedEntry { screen = .title }
            } else if e.back || e.confirm {
                screen = .title
            }
        case .flying:
            break // pause/camera/flare handled in sim from same input
        case .paused:
            if down { pauseFocus = min(3, pauseFocus + 1) }
            if up { pauseFocus = max(0, pauseFocus - 1) }
            if e.pause || e.back { resumeFlight() }
            else if e.confirm { activatePauseItem(pauseFocus) }
        case .roundEnd:
            if down { endFocus = min(2, endFocus + 1) }
            if up { endFocus = max(0, endFocus - 1) }
            if e.confirm { activateEndItem(endFocus) }
            if e.back { quitToTitle() }
        }
    }
    private func transition(_ action: @escaping () -> Void) {
        withAnimation(.easeIn(duration: 0.18)) { fade = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
            action()
            withAnimation(.easeOut(duration: 0.30)) { fade = 0 }
        }
    }
    private func resumeFlight() { pauseFocus = 0; game.resume() }
    private func quitToTitle() {
        transition { game.quitToMenu(); screen = .title; menuFocus = 0 }
    }
    private func activatePauseItem(_ index: Int) {
        switch index {
        case 0: resumeFlight()
        case 1:
            transition {
                game.startRound(seed: game.seed,
                                theme: game.terrainParams.theme,
                                practice: game.practice)
            }
        case 2: game.endRound(cause: "Pilot exit")
        default: quitToTitle()
        }
    }
    private func activateEndItem(_ index: Int) {
        switch index {
        case 0:
            transition {
                game.startRound(seed: game.seed,
                                theme: game.terrainParams.theme,
                                practice: game.practice)
            }
        case 1: transition { startRanked() }
        default: quitToTitle()
        }
    }
    private func activateTitleItem(_ index: Int) {
        switch index {
        case 0: startRanked()
        case 1: startDaily()
        case 2: startPractice()
        case 3: screen = .hangar
        case 4: screen = .settings
        default: screen = .howTo
        }
    }
    private func selectedTheme() -> TerrainTheme {
        return TerrainTheme(rawValue: game.profile.selectedTheme) ?? .alpine
    }
    private func startRanked() {
        let seed = UInt64.random(in: 1...UInt64.max)
        transition {
            game.startRound(seed: seed, theme: selectedTheme(),
                            practice: false)
        }
    }
    private func startDaily() {
        transition {
            game.startRound(seed: Game.dailySeed(), theme: selectedTheme(),
                            practice: false)
        }
    }
    private func startPractice() {
        let seed = UInt64(seedText) ?? UInt64.random(in: 1...999999)
        transition {
            game.startRound(seed: seed, theme: selectedTheme(),
                            practice: true,
                            hostilesEnabled: practiceHostiles)
        }
    }

    // MARK: menu
    private var menuLayer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 10) {
                Text("VELOCITY")
                    .font(.system(size: 44, weight: .black, design: .rounded))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.55), radius: 6, y: 2)
                Text("No guns. Just flight.")
                    .font(.headline)
                    .foregroundColor(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                ratingPill
                if screen == .title || screen == .seedEntry {
                    titleButtons
                } else if screen == .hangar {
                    hangarPanel
                } else if screen == .settings {
                    settingsPanel
                } else if screen == .howTo {
                    howToPanel
                }
            }
            .padding(22)
            Spacer()
        }
    }

    private var ratingPill: some View {
        HStack(spacing: 14) {
            Label(game.profile.rating.display, systemImage: "chart.line.uptrend.xyaxis")
            Label("Best \(Int(game.profile.rating.bestScore))", systemImage: "trophy")
            Label("Lv \(game.profile.level)", systemImage: "star")
            if let name = holder.renderer?.padName {
                Label(name, systemImage: "gamecontroller")
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundColor(.white)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.black.opacity(0.45))
        .clipShape(Capsule())
    }

    private func menuButton(_ title: String, _ subtitle: String,
                            _ index: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).opacity(0.8)
                }
                Spacer()
                Image(systemName: "chevron.right")
            }
            .foregroundColor(.white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(width: 340)
            .background(menuFocus == index ?
                        Color.orange.opacity(0.85) : Color.black.opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(menuFocus == index ? 0.9 : 0.18),
                        lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }

    private var titleButtons: some View {
        VStack(alignment: .leading, spacing: 8) {
            menuButton("Fly", game.profile.rating.inPlacement ?
                       "Placement round \(game.profile.rating.placementRoundsDone + 1) of 3" :
                       "Ranked survival run", 0) { startRanked() }
            menuButton("Daily Challenge", "Same seed for everyone today", 1) {
                startDaily()
            }
            menuButton("Practice", "Unrated, seed + hostiles optional", 2) {
                screen = .seedEntry
            }
            menuButton("Hangar", "Paint, terrain theme, handling", 3) {
                screen = .hangar
            }
            menuButton("Settings", "Graphics, controls, audio, access", 4) {
                screen = .settings
            }
            menuButton("How to Fly", "Controls and survival rules", 5) {
                screen = .howTo
            }
            if screen == .seedEntry {
                seedPanel
            }
        }
    }

    private var seedPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Seed (blank = random)", text: $seedText)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                Toggle("Hostiles", isOn: $practiceHostiles)
                    .foregroundColor(.white)
                    .frame(width: 140)
            }
            HStack {
                Button("Start Practice") { startPractice() }
                    .buttonStyle(.borderedProminent)
                Button("Back") { screen = .title }
                    .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(Color.black.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var hangarPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Paint").font(.headline).foregroundColor(.white)
            HStack(spacing: 8) {
                ForEach(PaintScheme.all) { paint in
                    let unlocked = game.profile.paintUnlocked(paint)
                    Button {
                        if unlocked {
                            game.profile.selectedPaint = paint.id
                            game.persist()
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Circle()
                                .fill(Color(red: Double(paint.body.0),
                                            green: Double(paint.body.1),
                                            blue: Double(paint.body.2)))
                                .frame(width: 34, height: 34)
                                .overlay(Circle().stroke(
                                    game.profile.selectedPaint == paint.id ?
                                    Color.orange : Color.white.opacity(0.4),
                                    lineWidth: 2.5))
                            Text(unlocked ? paint.name : "Lv \(paint.unlockLevel)")
                                .font(.caption2)
                                .foregroundColor(.white)
                                .frame(width: 62)
                        }
                    }
                    .buttonStyle(.plain)
                    .opacity(unlocked ? 1 : 0.45)
                }
            }
            Text("Terrain").font(.headline).foregroundColor(.white)
            HStack(spacing: 8) {
                ForEach(TerrainTheme.allCases, id: \.rawValue) { theme in
                    let unlocked = game.profile.themeUnlocked(theme)
                    Button {
                        if unlocked {
                            game.profile.selectedTheme = theme.rawValue
                            game.persist()
                            game.quitToMenu()
                        }
                    } label: {
                        Text(unlocked ? theme.displayName : "\(theme.displayName) 🔒")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(game.profile.selectedTheme == theme.rawValue ?
                                        Color.orange.opacity(0.85) :
                                        Color.black.opacity(0.5))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .opacity(unlocked ? 1 : 0.5)
                }
            }
            Text("Handling").font(.headline).foregroundColor(.white)
            Picker("Handling", selection: Binding(
                get: { game.settings.assist },
                set: { game.settings.assist = $0; game.persist() })) {
                ForEach(AssistMode.allCases, id: \.rawValue) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 340)
            Button("Back") { screen = .title }
                .buttonStyle(.borderedProminent)
        }
        .padding(14)
        .background(Color.black.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var settingsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                settingPicker("Graphics", selection: Binding(
                    get: { game.settings.quality },
                    set: { game.settings.quality = $0; game.persist() }),
                    options: ["Auto", "Ultra", "High", "Balanced"])
                settingSlider("Field of view", value: Binding(
                    get: { game.settings.fov },
                    set: { game.settings.fov = $0; game.persist() }),
                    range: 55...85)
                settingSlider("Sensitivity", value: Binding(
                    get: { game.settings.controls.sensitivity },
                    set: { game.settings.controls.sensitivity = $0; game.persist() }),
                    range: 0.5...1.6)
                settingSlider("HUD size", value: Binding(
                    get: { game.settings.hudScale },
                    set: { game.settings.hudScale = $0; game.persist() }),
                    range: 0.8...1.4)
                Toggle("Invert Y", isOn: Binding(
                    get: { game.settings.controls.invertY },
                    set: { game.settings.controls.invertY = $0; game.persist() }))
                Toggle("Reduce motion (shake off)", isOn: Binding(
                    get: { game.settings.reduceMotion },
                    set: { game.settings.reduceMotion = $0; game.persist() }))
                Toggle("Simplified damage", isOn: Binding(
                    get: { game.settings.simplifiedDamage },
                    set: { game.settings.simplifiedDamage = $0; game.persist() }))
                Toggle("Debug overlay", isOn: Binding(
                    get: { game.settings.debugOverlay },
                    set: { game.settings.debugOverlay = $0; game.persist() }))
                settingSlider("Master volume", value: Binding(
                    get: { game.settings.masterVolume },
                    set: { game.settings.masterVolume = $0
                           game.applyAudioSettings(); game.persist() }),
                    range: 0...1)
                settingSlider("Engine volume", value: Binding(
                    get: { game.settings.engineVolume },
                    set: { game.settings.engineVolume = $0
                           game.applyAudioSettings(); game.persist() }),
                    range: 0...1)
                settingSlider("Warning volume", value: Binding(
                    get: { game.settings.warningVolume },
                    set: { game.settings.warningVolume = $0
                           game.applyAudioSettings(); game.persist() }),
                    range: 0...1)
                Button("Erase saved data", role: .destructive) {
                    game.eraseData()
                }
                Button("Back") { screen = .title }
                    .buttonStyle(.borderedProminent)
            }
            .foregroundColor(.white)
            .padding(14)
            .frame(width: 380)
        }
        .frame(maxHeight: 430)
        .background(Color.black.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func settingPicker(_ title: String, selection: Binding<Int>,
                               options: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Picker(title, selection: selection) {
                ForEach(options.indices, id: \.self) { i in
                    Text(options[i]).tag(i)
                }
            }
            .pickerStyle(.segmented)
        }
    }
    private func settingSlider(_ title: String, value: Binding<Double>,
                               range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).font(.subheadline).frame(width: 140, alignment: .leading)
            Slider(value: value, in: range)
        }
    }

    private var howToPanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("How to Fly").font(.title3.bold())
            Text("You have no weapons. Survive the valley, unlock speed tiers by flying clean, and evade hostiles when they come.")
            Text("Controller: left stick pitch + bank (bank to turn) · RT/LT throttle · LB/RB yaw · X flares · Y camera · Menu pause")
            Text("Touch: left stick flies · THR +/− throttle · FLARE / CAM / PAUSE buttons")
            Text("Damage is per-part: a wing hit rolls you toward that wing, stabilizer hits dull pitch/yaw, engine hits cut thrust.")
            Text("The valley narrows the farther you go — it always stays flyable. Practice is unrated; placement takes 3 rounds.")
            Button("Back") { screen = .title }
                .buttonStyle(.borderedProminent)
        }
        .foregroundColor(.white)
        .font(.subheadline)
        .frame(width: 420, alignment: .leading)
        .padding(14)
        .background(Color.black.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    // MARK: HUD
    private var hudLayer: some View {
        let f = game.flight
        let scale = game.settings.hudScale
        return ZStack {
            // Top bar: score / tier / time.
            VStack {
                HStack(spacing: 10) {
                    hudPill("SCORE", "\(Int(game.scoring.score.total))")
                    hudPill("TIER", game.scoring.tier.label)
                    hudPill("TIME", timeString(game.scoring.elapsed))
                    if game.practice { hudPill("MODE", "PRACTICE") }
                    Spacer()
                    if let name = holder.renderer?.padName {
                        hudPill("PAD", name)
                    }
                    hudPill("FLARES", "\(game.hostiles.flareCharges)")
                }
                if let banner = game.banner {
                    Text(banner)
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Capsule())
                        .padding(.top, 6)
                }
                if game.lockWarning {
                    Text("⚠ LOCK — EVADE / FLARES (X)")
                        .font(.headline.bold())
                        .foregroundColor(.yellow)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Color.red.opacity(0.55))
                        .clipShape(Capsule())
                        .padding(.top, 4)
                }
                if f.stalling && game.settings.assist != .arcade {
                    Text("STALL")
                        .font(.headline.bold())
                        .foregroundColor(.orange)
                        .padding(.top, 4)
                }
                Spacer()
                if let tutorial = game.tutorialText {
                    Text(tutorial)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Capsule())
                        .padding(.bottom, 8)
                }
            }
            .padding(14)
            .scaleEffect(scale)

            // Instruments bottom-left / bottom-right.
            VStack {
                Spacer()
                HStack(alignment: .bottom) {
                    instrumentPanel
                    Spacer()
                    if game.cameraMode == .cockpit {
                        attitudePanel
                        Spacer()
                    }
                    damageDiagram(compact: true)
                }
                .padding(14)
            }
            .scaleEffect(scale)

            // Threat bearing arrow.
            if let bearing = game.threatBearing {
                VStack {
                    Image(systemName: "arrow.up")
                        .font(.title2.bold())
                        .foregroundColor(.red)
                        .rotationEffect(.radians(bearing))
                        .shadow(color: .black, radius: 3)
                    Spacer()
                }
                .padding(.top, 74)
            }
            if game.settings.debugOverlay, let r = holder.renderer {
                VStack {
                    Spacer()
                    HStack {
                        Text(String(format: "%.1f ms p95 %.1f · draws %d · chunks %d · scale %.2f · seed %llu",
                                    r.frameMs, r.frameP95Ms, r.drawCalls,
                                    r.chunkCount, r.renderScale, game.seed))
                            .font(.caption.monospaced())
                            .foregroundColor(.green)
                            .padding(6)
                            .background(Color.black.opacity(0.6))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Spacer()
                    }
                    .padding(.leading, 14).padding(.bottom, 120)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func hudPill(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.caption2.bold()).foregroundColor(.orange)
            Text(value).font(.subheadline.bold()).foregroundColor(.white)
        }
        .padding(.horizontal, 11).padding(.vertical, 6)
        .background(Color.black.opacity(0.5))
        .clipShape(Capsule())
    }
    private func timeString(_ t: Double) -> String {
        let m = Int(t) / 60
        let s = Int(t) % 60
        return String(format: "%d:%02d", m, s)
    }

    private var instrumentPanel: some View {
        let f = game.flight
        let knots = Int(f.speed * 1.944)
        let altFt = Int(f.position.y * 3.281)
        let aglFt = Int(max(0, game.agl) * 3.281)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(knots)").font(.title2.bold().monospacedDigit())
                    Text("KNOTS · \(game.scoring.tier.label)").font(.caption2)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(altFt)").font(.title2.bold().monospacedDigit())
                    Text("ALT FT · AGL \(aglFt)").font(.caption2)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(String(format: "%03d°", Int(f.headingDegrees)))
                        .font(.title2.bold().monospacedDigit())
                    Text("HDG · \(String(format: "%.1f", f.gLoad))G").font(.caption2)
                }
            }
            // Throttle bar.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.25))
                    Capsule().fill(Color.orange)
                        .frame(width: geo.size.width * CGFloat(f.engineSpool))
                }
            }
            .frame(width: 250, height: 7)
        }
        .foregroundColor(.white)
        .padding(12)
        .background(Color.black.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var attitudePanel: some View {
        let f = game.flight
        return ZStack {
            Circle().fill(Color(red: 0.15, green: 0.35, blue: 0.65))
                .frame(width: 92, height: 92)
            Rectangle().fill(Color(red: 0.35, green: 0.25, blue: 0.15))
                .frame(width: 92, height: 46)
                .offset(y: 23 + CGFloat(clampd(f.pitchDegrees, -30, 30)) * 0.7)
            Image(systemName: "airplane")
                .font(.title3.bold())
                .foregroundColor(.yellow)
                .rotationEffect(.degrees(-f.bankDegrees))
            Circle().stroke(Color.white.opacity(0.7), lineWidth: 2)
                .frame(width: 92, height: 92)
        }
        .frame(width: 92, height: 92)
        .clipShape(Circle())
    }

    private func damageDiagram(compact: Bool) -> some View {
        let d = game.flight.damage
        func color(_ p: AircraftPart) -> Color {
            let v = d.part(p)
            if v > 0.75 { return Color.green.opacity(0.85) }
            if v > 0.45 { return Color.yellow.opacity(0.9) }
            if v > 0.18 { return Color.orange }
            return Color.red
        }
        let w: CGFloat = compact ? 86 : 150
        return ZStack {
            // Fuselage
            Capsule().fill(color(.fuselage))
                .frame(width: w * 0.16, height: w * 0.92)
            // Wings
            HStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 3).fill(color(.leftWing))
                    .frame(width: w * 0.42, height: w * 0.13)
                RoundedRectangle(cornerRadius: 3).fill(color(.rightWing))
                    .frame(width: w * 0.42, height: w * 0.13)
            }
            .offset(y: w * 0.08)
            // Stabilizers
            HStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 2).fill(color(.leftStabilizer))
                    .frame(width: w * 0.24, height: w * 0.09)
                RoundedRectangle(cornerRadius: 2).fill(color(.rightStabilizer))
                    .frame(width: w * 0.24, height: w * 0.09)
            }
            .offset(y: w * 0.40)
            // Vertical fin + engine
            Circle().fill(color(.verticalStabilizer))
                .frame(width: w * 0.13, height: w * 0.13)
                .offset(y: w * 0.40)
            Circle().fill(color(.engine))
                .frame(width: w * 0.11, height: w * 0.11)
                .offset(y: w * 0.24)
        }
        .frame(width: w, height: w)
        .padding(8)
        .background(Color.black.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    // MARK: touch controls (hidden when pad is driving)
    private var touchLayer: some View {
        let padDriving = holder.renderer?.padActive ?? false
        return ZStack {
            if !padDriving {
                VStack {
                    Spacer()
                    HStack(alignment: .bottom) {
                        stickView
                        Spacer()
                        VStack(spacing: 10) {
                            touchButton("FLARE") {
                                touch.state.flarePressed = true
                            }
                            touchButton("CAM") {
                                touch.state.cameraPressed = true
                            }
                            HStack(spacing: 10) {
                                holdButton("THR −", delta: -0.85)
                                holdButton("THR +", delta: 0.85)
                            }
                            touchButton("PAUSE") {
                                touch.state.pausePressed = true
                            }
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.bottom, 108)
                }
            }
        }
    }

    private var stickView: some View {
        ZStack {
            Circle().fill(Color.white.opacity(0.10))
                .frame(width: 132, height: 132)
                .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1.5))
            Circle().fill(Color.white.opacity(0.35))
                .frame(width: 56, height: 56)
                .offset(stickOffset)
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let maxR: CGFloat = 52
                    var dx = value.translation.width
                    var dy = value.translation.height
                    let len = hypot(dx, dy)
                    if len > maxR { dx *= maxR / len; dy *= maxR / len }
                    stickOffset = CGSize(width: dx, height: dy)
                    touch.stickActive = true
                    touch.state.roll = Double(dx / maxR)
                    // Drag down = pull = nose up.
                    var pitch = Double(dy / maxR)
                    if game.settings.controls.invertY { pitch = -pitch }
                    touch.state.pitch = pitch
                    touch.state.anyActivity = true
                }
                .onEnded { _ in
                    stickOffset = .zero
                    touch.stickActive = false
                    touch.state.roll = 0
                    touch.state.pitch = 0
                }
        )
    }

    private func touchButton(_ title: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.bold())
                .foregroundColor(.white)
                .frame(width: 86, height: 46)
                .background(Color.black.opacity(0.5))
                .clipShape(RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13)
                    .stroke(Color.white.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
    private func holdButton(_ title: String, delta: Double) -> some View {
        Text(title)
            .font(.subheadline.bold())
            .foregroundColor(.white)
            .frame(width: 86, height: 46)
            .background(Color.black.opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13)
                .stroke(Color.white.opacity(0.3), lineWidth: 1))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in touch.state.throttleDelta = delta }
                    .onEnded { _ in touch.state.throttleDelta = 0 }
            )
    }

    // MARK: pause + round end
    private var pauseLayer: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            HStack(spacing: 26) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Paused").font(.title.bold()).foregroundColor(.white)
                    ForEach(0..<4, id: \.self) { i in
                        Button(["Resume", "Restart round", "End round",
                                "Quit to menu"][i]) {
                            pauseFocus = i; activatePauseItem(i)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(pauseFocus == i ? .orange : .gray)
                    }
                    Divider().frame(width: 220)
                    Text("Debug: test damage").font(.caption).foregroundColor(.white)
                    HStack {
                        Button("Wing") {
                            game.flight.damage.applyHit(.rightWing, amount: 0.35,
                                                        time: game.time)
                        }
                        Button("Engine") {
                            game.flight.damage.applyHit(.engine, amount: 0.35,
                                                        time: game.time)
                        }
                        Button("Fin") {
                            game.flight.damage.applyHit(.verticalStabilizer,
                                                        amount: 0.4, time: game.time)
                        }
                        Button("Repair") {
                            game.flight.damage = DamageState()
                        }
                    }
                    .buttonStyle(.bordered)
                    .font(.caption)
                }
                VStack(spacing: 8) {
                    damageDiagram(compact: false)
                    ForEach(AircraftPart.allCases, id: \.rawValue) { part in
                        HStack {
                            Text(part.displayName).font(.caption)
                            Spacer()
                            Text("\(Int(game.flight.damage.part(part) * 100))%")
                                .font(.caption.bold().monospacedDigit())
                        }
                        .foregroundColor(.white)
                        .frame(width: 190)
                    }
                }
            }
            .padding(24)
            .background(Color.black.opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 20))
        }
    }

    private var roundEndLayer: some View {
        let s = game.summary
        return ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            VStack(spacing: 12) {
                Text(s.cause.isEmpty ? "Round complete" : s.cause)
                    .font(.title.bold()).foregroundColor(.white)
                Text("\(Int(s.score)) points")
                    .font(.system(size: 36, weight: .black, design: .rounded))
                    .foregroundColor(.orange)
                VStack(spacing: 5) {
                    summaryRow("Survival", s.breakdown.survivalPoints)
                    summaryRow("Distance", s.breakdown.distancePoints)
                    summaryRow("Speed", s.breakdown.speedPoints)
                    summaryRow("Clean valley", s.breakdown.cleanPoints)
                    summaryRow("Evasion", s.breakdown.evasionPoints)
                    Divider().frame(width: 280)
                    summaryRow("Time", nil, value: timeString(s.duration))
                    summaryRow("Distance flown", nil,
                               value: String(format: "%.1f km", s.distance / 1000))
                    summaryRow("Top speed tier", nil, value: s.topTier)
                    if s.wasPractice {
                        summaryRow("Rating", nil, value: "Practice — unrated")
                    } else if game.profile.rating.inPlacement {
                        summaryRow("Rating", nil,
                                   value: game.profile.rating.display)
                    } else {
                        summaryRow("Skill Rating", nil,
                                   value: "\(game.profile.rating.display) " +
                                   "(\(s.ratingDelta >= 0 ? "+" : "")" +
                                   "\(Int(s.ratingDelta.rounded())))")
                    }
                    summaryRow("Seed", nil, value: "\(s.seed)")
                }
                .frame(width: 320)
                HStack(spacing: 12) {
                    ForEach(0..<3, id: \.self) { i in
                        Button(["Fly again", "New seed", "Menu"][i]) {
                            endFocus = i; activateEndItem(i)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(endFocus == i ? .orange : .gray)
                    }
                }
            }
            .padding(26)
            .background(Color.black.opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 22))
        }
    }
    private func summaryRow(_ label: String, _ points: Double?,
                            value: String? = nil) -> some View {
        HStack {
            Text(label).foregroundColor(.white.opacity(0.85))
            Spacer()
            Text(value ?? "\(Int(points ?? 0))")
                .font(.body.bold().monospacedDigit())
                .foregroundColor(.white)
        }
        .font(.subheadline)
    }
}

// Audio.swift — fully procedural audio: engine loop, wind loop, warning
// tones, flare whoosh, impact. No audio assets. Independent volume
// controls; warnings are mixed loud enough not to be masked.
import Foundation
import AVFoundation

public final class AudioEngine {
    private let engine = AVAudioEngine()
    private let enginePlayer = AVAudioPlayerNode()
    private let windPlayer = AVAudioPlayerNode()
    private let fxPlayer = AVAudioPlayerNode()
    private let engineRate = AVAudioUnitVarispeed()
    private var started = false

    public var masterVolume: Float = 0.9
    public var engineVolume: Float = 0.55
    public var windVolume: Float = 0.5
    public var warningVolume: Float = 0.8

    private var engineBuffer: AVAudioPCMBuffer?
    private var windBuffer: AVAudioPCMBuffer?
    private var beepBuffer: AVAudioPCMBuffer?
    private var lockBuffer: AVAudioPCMBuffer?
    private var whooshBuffer: AVAudioPCMBuffer?
    private var thudBuffer: AVAudioPCMBuffer?
    private var chimeBuffer: AVAudioPCMBuffer?
    private var lastBeep: Date = .distantPast

    public init() {}

    public func start() {
        if started { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default,
                                 options: [.mixWithOthers])
        try? session.setActive(true)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100,
                                   channels: 1)!
        engine.attach(enginePlayer)
        engine.attach(windPlayer)
        engine.attach(fxPlayer)
        engine.attach(engineRate)
        engine.connect(enginePlayer, to: engineRate, format: format)
        engine.connect(engineRate, to: engine.mainMixerNode, format: format)
        engine.connect(windPlayer, to: engine.mainMixerNode, format: format)
        engine.connect(fxPlayer, to: engine.mainMixerNode, format: format)
        makeBuffers(format: format)
        do {
            try engine.start()
            started = true
            if let b = engineBuffer {
                enginePlayer.scheduleBuffer(b, at: nil, options: .loops)
                enginePlayer.play()
            }
            if let b = windBuffer {
                windPlayer.scheduleBuffer(b, at: nil, options: .loops)
                windPlayer.play()
            }
            fxPlayer.play()
        } catch {
            started = false
        }
    }

    public func stop() {
        if !started { return }
        enginePlayer.stop(); windPlayer.stop(); fxPlayer.stop()
        engine.stop()
        started = false
    }

    /// Called per frame with flight state.
    public func update(throttle: Double, speedFraction: Double, flying: Bool) {
        if !started { return }
        engineRate.rate = Float(0.72 + throttle * 0.75)
        enginePlayer.volume = flying ? engineVolume * masterVolume *
            Float(0.45 + throttle * 0.55) : 0
        windPlayer.volume = flying ? windVolume * masterVolume *
            Float(min(1, speedFraction * speedFraction)) : 0
    }

    public func warningBeep() {
        let now = Date()
        if now.timeIntervalSince(lastBeep) < 0.42 { return }
        lastBeep = now
        play(beepBuffer, volume: warningVolume)
    }
    public func lockTone() { play(lockBuffer, volume: warningVolume) }
    public func flareWhoosh() { play(whooshBuffer, volume: 0.7) }
    public func impact() { play(thudBuffer, volume: 1.0) }
    public func tierChime() { play(chimeBuffer, volume: 0.65) }

    private func play(_ buffer: AVAudioPCMBuffer?, volume: Float) {
        if !started { return }
        guard let b = buffer else { return }
        fxPlayer.volume = volume * masterVolume
        fxPlayer.scheduleBuffer(b, at: nil, options: [])
        if !fxPlayer.isPlaying { fxPlayer.play() }
    }

    private func makeBuffer(format: AVAudioFormat, seconds: Double,
                            fill: (Int, Double) -> Float) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(44100 * seconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        guard let data = buffer.floatChannelData?[0] else { return nil }
        var rngState: UInt64 = 0xABCDEF12345
        for i in 0..<Int(frames) {
            // Cheap deterministic noise available to closures via capture
            // is awkward; fill receives index/time and does its own thing.
            _ = rngState
            data[i] = fill(i, Double(i) / 44100)
        }
        return buffer
    }

    private func makeBuffers(format: AVAudioFormat) {
        // Engine: saw harmonics + breath noise, loopable 2 s.
        var noiseState: UInt64 = 0x1234567
        func noise() -> Float {
            noiseState = hash64(noiseState)
            return Float(hash01(noiseState) * 2 - 1)
        }
        var lp: Float = 0
        engineBuffer = makeBuffer(format: format, seconds: 2) { _, t in
            let f = 55.0
            let ph = t * f
            let saw = Float(ph - floor(ph)) * 2 - 1
            let harm = sin(2 * Double.pi * f * 2 * t) * 0.35 +
                       sin(2 * Double.pi * f * 3.01 * t) * 0.18
            lp += (noise() - lp) * 0.08
            return saw * 0.16 + Float(harm) * 0.22 + lp * 0.30
        }
        // Wind: low-passed noise loop.
        var lp2: Float = 0
        windBuffer = makeBuffer(format: format, seconds: 3) { _, _ in
            lp2 += (noise() - lp2) * 0.045
            return lp2 * 1.7
        }
        beepBuffer = makeBuffer(format: format, seconds: 0.14) { _, t in
            Float(sin(2 * Double.pi * 880 * t)) * Float(exp(-t * 14)) * 0.7
        }
        lockBuffer = makeBuffer(format: format, seconds: 0.3) { _, t in
            let f = t < 0.15 ? 660.0 : 990.0
            return Float(sin(2 * Double.pi * f * t)) * 0.55
        }
        var lp3: Float = 0
        whooshBuffer = makeBuffer(format: format, seconds: 0.6) { _, t in
            lp3 += (noise() - lp3) * 0.25
            return lp3 * Float(sin(Double.pi * t / 0.6)) * 1.3
        }
        var lp4: Float = 0
        thudBuffer = makeBuffer(format: format, seconds: 0.45) { _, t in
            lp4 += (noise() - lp4) * 0.12
            let body = sin(2 * Double.pi * 52 * t) * exp(-t * 9)
            return lp4 * Float(exp(-t * 7)) * 1.2 + Float(body) * 0.8
        }
        chimeBuffer = makeBuffer(format: format, seconds: 0.5) { _, t in
            let a = sin(2 * Double.pi * 784 * t) * exp(-t * 5)
            let b = t > 0.12 ? sin(2 * Double.pi * 1175 * (t - 0.12)) *
                exp(-(t - 0.12) * 5) : 0
            return Float(a + b) * 0.45
        }
    }
}

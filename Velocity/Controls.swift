// Controls.swift — one InputState that every device feeds: GameSir /
// extended gamepad, touch stick + buttons, keyboard (simulator), and the
// -FakePadScript test tier. Mapping functions are pure and host-tested;
// the GCController poller selects an extended-gamepad profile with real
// activity (a pad can present several HID profiles at once).
import Foundation
import simd
#if canImport(GameController)
import GameController
#endif

public struct InputState {
    public var pitch: Double = 0      // -1 push (nose down) ... +1 pull (nose up)
    public var roll: Double = 0       // -1 left ... +1 right
    public var yaw: Double = 0        // -1 left ... +1 right
    public var throttleDelta: Double = 0  // per-second rate from triggers/buttons
    public var brake: Bool = false
    public var flarePressed: Bool = false   // edge
    public var cameraPressed: Bool = false  // edge
    public var pausePressed: Bool = false   // edge
    public var confirmPressed: Bool = false // edge (menus)
    public var backPressed: Bool = false    // edge (menus)
    public var menuUp: Bool = false
    public var menuDown: Bool = false
    public var menuLeft: Bool = false
    public var menuRight: Bool = false
    public var lookX: Double = 0      // right stick camera look
    public var lookY: Double = 0
    public var padActive: Bool = false
    public var anyActivity: Bool = false
    public init() {}
}

/// Raw pad snapshot, decoupled from GCController so tests can drive it.
public struct RawPad {
    public var leftX: Double = 0; public var leftY: Double = 0
    public var rightX: Double = 0; public var rightY: Double = 0
    public var lt: Double = 0; public var rt: Double = 0
    public var a: Bool = false; public var b: Bool = false
    public var x: Bool = false; public var y: Bool = false
    public var lb: Bool = false; public var rb: Bool = false
    public var dpadUp: Bool = false; public var dpadDown: Bool = false
    public var dpadLeft: Bool = false; public var dpadRight: Bool = false
    public var menu: Bool = false; public var options: Bool = false
    public init() {}
}

public struct ControlSettings: Codable {
    public var invertY: Bool = false
    public var sensitivity: Double = 1.0
    public var deadzone: Double = 0.12
    public init() {}
}

public enum ControlMapping {
    public static func applyDeadzone(_ v: Double, _ dz: Double) -> Double {
        let a = abs(v)
        if a < dz { return 0 }
        return (v < 0 ? -1 : 1) * (a - dz) / max(0.0001, 1 - dz)
    }
    /// Sky Bounty response curve: gentle near centre, full at the stops.
    public static func curve(_ v: Double, _ exponent: Double) -> Double {
        let a = abs(clampd(v, -1, 1))
        return (v < 0 ? -1 : 1) * pow(a, exponent)
    }

    /// Map a raw pad + previous raw (for edges) into InputState.
    /// Bindings: left stick fly (bank to turn), right stick look,
    /// RT/LT throttle up/down (analog), LB/RB yaw, X flare, Y camera,
    /// Menu pause, A confirm, B back, D-pad menu + throttle steps.
    public static func mapPad(_ raw: RawPad, previous: RawPad,
                              settings: ControlSettings) -> InputState {
        var s = InputState()
        let dz = settings.deadzone
        let lx = applyDeadzone(raw.leftX, dz)
        let ly = applyDeadzone(raw.leftY, dz)
        s.roll = curve(lx, 1.05) * settings.sensitivity
        // GCController leftY is up-positive; pull back (down) = nose up.
        var pitch = curve(-ly, 1.1) * settings.sensitivity
        if settings.invertY { pitch = -pitch }
        s.pitch = clampd(pitch, -1, 1)
        s.roll = clampd(s.roll, -1, 1)
        s.lookX = applyDeadzone(raw.rightX, dz)
        s.lookY = applyDeadzone(raw.rightY, dz)
        s.yaw = (raw.rb ? 1.0 : 0.0) - (raw.lb ? 1.0 : 0.0)
        s.throttleDelta = (raw.rt - raw.lt) * 0.85
        if raw.dpadUp { s.throttleDelta += 0.35 }
        if raw.dpadDown { s.throttleDelta -= 0.35 }
        s.brake = raw.lt > 0.85 && raw.rt < 0.1
        s.flarePressed = raw.x && !previous.x
        s.cameraPressed = raw.y && !previous.y
        s.pausePressed = (raw.menu && !previous.menu) || (raw.options && !previous.options)
        s.confirmPressed = raw.a && !previous.a
        s.backPressed = raw.b && !previous.b
        s.menuUp = raw.dpadUp && !previous.dpadUp || ly > 0.6 && previous.leftY <= 0.6
        s.menuDown = raw.dpadDown && !previous.dpadDown || ly < -0.6 && previous.leftY >= -0.6
        s.menuLeft = raw.dpadLeft && !previous.dpadLeft || lx < -0.6 && previous.leftX >= -0.6
        s.menuRight = raw.dpadRight && !previous.dpadRight || lx > 0.6 && previous.leftX <= 0.6
        s.padActive = true
        s.anyActivity = abs(lx) > 0.02 || abs(ly) > 0.02 || raw.a || raw.b ||
            raw.x || raw.y || raw.menu || raw.lt > 0.05 || raw.rt > 0.05 ||
            raw.lb || raw.rb || raw.dpadUp || raw.dpadDown ||
            raw.dpadLeft || raw.dpadRight
        return s
    }

    /// Combine pad + touch by strongest magnitude per axis (Sky Bounty rule:
    /// a centred device must never dilute a deflected one).
    public static func combine(_ a: InputState, _ b: InputState) -> InputState {
        func strongest(_ x: Double, _ y: Double) -> Double {
            return abs(x) >= abs(y) ? x : y
        }
        var s = a
        s.pitch = strongest(a.pitch, b.pitch)
        s.roll = strongest(a.roll, b.roll)
        s.yaw = strongest(a.yaw, b.yaw)
        s.lookX = strongest(a.lookX, b.lookX)
        s.lookY = strongest(a.lookY, b.lookY)
        s.throttleDelta = strongest(a.throttleDelta, b.throttleDelta)
        s.brake = a.brake || b.brake
        s.flarePressed = a.flarePressed || b.flarePressed
        s.cameraPressed = a.cameraPressed || b.cameraPressed
        s.pausePressed = a.pausePressed || b.pausePressed
        s.confirmPressed = a.confirmPressed || b.confirmPressed
        s.backPressed = a.backPressed || b.backPressed
        s.menuUp = a.menuUp || b.menuUp
        s.menuDown = a.menuDown || b.menuDown
        s.menuLeft = a.menuLeft || b.menuLeft
        s.menuRight = a.menuRight || b.menuRight
        s.padActive = a.padActive || b.padActive
        s.anyActivity = a.anyActivity || b.anyActivity
        return s
    }
}

#if canImport(GameController)
/// Polls physical controllers. Picks the extended-gamepad profile with
/// the most recent activity rather than controllers().first.
public final class PadPoller {
    private var previous = RawPad()
    private weak var sticky: GCController? = nil
    public private(set) var connectedName: String? = nil

    public init() {
        GCController.startWirelessControllerDiscovery(completionHandler: nil)
    }

    public func poll(settings: ControlSettings) -> InputState? {
        // Stick to one controller once chosen: re-picking by activity
        // score every frame can hop between HID profiles of the same
        // pad, resetting edge detection and eating button presses.
        if let s = sticky, s.extendedGamepad != nil,
           GCController.controllers().contains(s) {
            return read(s, settings: settings)
        }
        var best: GCController? = nil
        var bestScore = -1.0
        for c in GCController.controllers() {
            guard let pad = c.extendedGamepad else { continue }
            let lx: Double = abs(Double(pad.leftThumbstick.xAxis.value))
            let ly: Double = abs(Double(pad.leftThumbstick.yAxis.value))
            let trig: Double = Double(pad.leftTrigger.value) + Double(pad.rightTrigger.value)
            let btn: Double = (pad.buttonA.isPressed || pad.buttonB.isPressed ||
                               pad.buttonX.isPressed || pad.buttonY.isPressed) ? 2 : 0
            let score: Double = lx + ly + trig + btn
            if score > bestScore { bestScore = score; best = c }
        }
        guard let controller = best else {
            connectedName = nil; sticky = nil; previous = RawPad()
            return nil
        }
        sticky = controller
        return read(controller, settings: settings)
    }
    private func read(_ controller: GCController,
                      settings: ControlSettings) -> InputState? {
        guard let pad = controller.extendedGamepad else { return nil }
        connectedName = controller.vendorName ?? "Controller"
        var raw = RawPad()
        raw.leftX = Double(pad.leftThumbstick.xAxis.value)
        raw.leftY = Double(pad.leftThumbstick.yAxis.value)
        raw.rightX = Double(pad.rightThumbstick.xAxis.value)
        raw.rightY = Double(pad.rightThumbstick.yAxis.value)
        raw.lt = Double(pad.leftTrigger.value)
        raw.rt = Double(pad.rightTrigger.value)
        raw.a = pad.buttonA.isPressed
        raw.b = pad.buttonB.isPressed
        raw.x = pad.buttonX.isPressed
        raw.y = pad.buttonY.isPressed
        raw.lb = pad.leftShoulder.isPressed
        raw.rb = pad.rightShoulder.isPressed
        raw.dpadUp = pad.dpad.up.isPressed
        raw.dpadDown = pad.dpad.down.isPressed
        raw.dpadLeft = pad.dpad.left.isPressed
        raw.dpadRight = pad.dpad.right.isPressed
        raw.menu = pad.buttonMenu.isPressed
        raw.options = pad.buttonOptions?.isPressed ?? false
        let mapped = ControlMapping.mapPad(raw, previous: previous, settings: settings)
        previous = raw
        return mapped
    }
}
#endif

/// Scripted fake-pad tier for simulator verification (-FakePadScript).
/// Drives the identical mapping path as a real pad, one step per 0.7 s.
public enum FakePadScript {
    public static let stepNames = [
        "stick-up", "stick-down", "stick-left", "stick-right",
        "right-stick-sweep", "A", "B", "X-flare", "Y-camera",
        "LB", "RB", "LT-50", "RT-50", "LT+RT-full",
        "dpad-up", "dpad-down", "dpad-left", "dpad-right",
        "menu", "A-confirm", "B-back", "diagonal", "idle",
    ]
    public static func rawPad(step: Int) -> RawPad {
        var r = RawPad()
        switch step % stepNames.count {
        case 0: r.leftY = 1
        case 1: r.leftY = -1
        case 2: r.leftX = -1
        case 3: r.leftX = 1
        case 4: r.rightX = 0.8; r.rightY = 0.4
        case 5: r.a = true
        case 6: r.b = true
        case 7: r.x = true
        case 8: r.y = true
        case 9: r.lb = true
        case 10: r.rb = true
        case 11: r.lt = 0.5
        case 12: r.rt = 0.5
        case 13: r.lt = 1; r.rt = 1
        case 14: r.dpadUp = true
        case 15: r.dpadDown = true
        case 16: r.dpadLeft = true
        case 17: r.dpadRight = true
        case 18: r.menu = true
        case 19: r.a = true
        case 20: r.b = true
        case 21: r.leftX = 0.7; r.leftY = -0.7
        default: break
        }
        return r
    }
}


/// Latched UI edge events. Render loop polls at display rate; SwiftUI
/// consumes at its own rate. Without latching, a one-frame edge is
/// overwritten before the menu ever reads it (the v0.1.1 bug: inputs
/// "half the time" did nothing, Play appeared not to leave the menu).
public struct InputEvents {
    public var confirm = false; public var back = false
    public var pause = false; public var up = false; public var down = false
    public var left = false; public var right = false
    public init() {}
    public mutating func latch(_ s: InputState) {
        confirm = confirm || s.confirmPressed; back = back || s.backPressed
        pause = pause || s.pausePressed; up = up || s.menuUp
        down = down || s.menuDown; left = left || s.menuLeft
        right = right || s.menuRight
    }
    public mutating func drain() -> InputEvents {
        let e = self; self = InputEvents(); return e
    }
    public var isEmpty: Bool {
        return !(confirm || back || pause || up || down || left || right)
    }
}

/// Menu hold-to-repeat: first step immediate, then repeat after delay.
public struct MenuRepeater {
    private var heldFor: Double = 0
    private var wasHeld = false
    public init() {}
    public mutating func step(held: Bool, dt: Double) -> Bool {
        if !held { heldFor = 0; wasHeld = false; return false }
        if !wasHeld { wasHeld = true; heldFor = 0; return true }
        heldFor += dt
        if heldFor > 0.38 { heldFor = 0.26; return true }
        return false
    }
}

/// Shared touch state written by SwiftUI controls, read by the frame loop.
public final class TouchInput {
    public var state = InputState()
    public var stickActive: Bool = false
    public init() {}
}

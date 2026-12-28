// Aircraft.swift — procedural fictional jet mesh (fuselage sections,
// swept wings, stabilizers, twin exhausts, canopy) with per-vertex color
// + material id, plus paint schemes. Damage darkens/scars parts via a
// per-part tint computed in Graphics. Pure geometry; host-tested counts.
import Foundation
import simd

public struct JetVertex {
    public var px: Float; public var py: Float; public var pz: Float
    public var nx: Float; public var ny: Float; public var nz: Float
    public var r: Float; public var g: Float; public var b: Float
    public var material: Float // 0 painted, 1 canopy, 2 dark metal, 3 accent, 4 exhaust
    public var part: Float     // AircraftPart raw value, -1 = none
}

public struct PaintScheme: Identifiable {
    public var id: Int
    public var name: String
    public var body: (Float, Float, Float)
    public var accent: (Float, Float, Float)
    public var unlockLevel: Int
    public static let all: [PaintScheme] = [
        PaintScheme(id: 0, name: "Factory Grey",
                    body: (0.62, 0.65, 0.68), accent: (0.95, 0.38, 0.12), unlockLevel: 0),
        PaintScheme(id: 1, name: "Alpine White",
                    body: (0.88, 0.90, 0.92), accent: (0.10, 0.35, 0.75), unlockLevel: 1),
        PaintScheme(id: 2, name: "Night Ops",
                    body: (0.13, 0.14, 0.17), accent: (0.85, 0.15, 0.15), unlockLevel: 2),
        PaintScheme(id: 3, name: "Desert Tan",
                    body: (0.72, 0.60, 0.42), accent: (0.35, 0.30, 0.20), unlockLevel: 3),
        PaintScheme(id: 4, name: "Velocity Orange",
                    body: (0.92, 0.45, 0.10), accent: (0.08, 0.08, 0.10), unlockLevel: 5),
        PaintScheme(id: 5, name: "Glacier",
                    body: (0.55, 0.78, 0.88), accent: (0.95, 0.95, 0.98), unlockLevel: 7),
    ]
}

public enum AircraftMesh {
    /// Build the jet. Nose -Z, up +Y, right +X. Length ~15 m, span ~11 m.
    public static func build(paint: PaintScheme) -> (vertices: [JetVertex], indices: [UInt32]) {
        var verts: [JetVertex] = []
        var idx: [UInt32] = []

        func quad(_ a: Vec3f, _ b: Vec3f, _ c: Vec3f, _ d: Vec3f,
                  color: (Float, Float, Float), material: Float, part: AircraftPart?) {
            // a-b-c-d counter-clockwise seen from outside.
            let n = simd_normalize(simd_cross(b - a, d - a))
            let base = UInt32(verts.count)
            for p in [a, b, c, d] {
                verts.append(JetVertex(px: p.x, py: p.y, pz: p.z,
                                       nx: n.x, ny: n.y, nz: n.z,
                                       r: color.0, g: color.1, b: color.2,
                                       material: material,
                                       part: Float(part?.rawValue ?? -1)))
            }
            idx += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        func tri(_ a: Vec3f, _ b: Vec3f, _ c: Vec3f,
                 color: (Float, Float, Float), material: Float, part: AircraftPart?) {
            let n = simd_normalize(simd_cross(b - a, c - a))
            let base = UInt32(verts.count)
            for p in [a, b, c] {
                verts.append(JetVertex(px: p.x, py: p.y, pz: p.z,
                                       nx: n.x, ny: n.y, nz: n.z,
                                       r: color.0, g: color.1, b: color.2,
                                       material: material,
                                       part: Float(part?.rawValue ?? -1)))
            }
            idx += [base, base + 1, base + 2]
        }

        let body = paint.body
        let accent = paint.accent
        let dark: (Float, Float, Float) = (0.16, 0.17, 0.19)
        let canopy: (Float, Float, Float) = (0.08, 0.14, 0.22)

        // Fuselage: elliptical sections nose -> tail.
        // (z, halfWidth, halfHeight, centerY)
        let sections: [(Float, Float, Float, Float)] = [
            (-7.6, 0.02, 0.02, 0.10),
            (-6.8, 0.34, 0.40, 0.10),
            (-5.2, 0.62, 0.72, 0.16),
            (-3.4, 0.88, 0.95, 0.22),
            (-1.2, 1.05, 1.05, 0.18),
            (1.2, 1.12, 1.02, 0.10),
            (3.4, 1.05, 0.95, 0.06),
            (5.4, 0.92, 0.85, 0.08),
            (7.0, 0.78, 0.72, 0.12),
            (7.6, 0.70, 0.64, 0.14),
        ]
        let radial = 14
        func sectionPoint(_ s: (Float, Float, Float, Float), _ i: Int) -> Vec3f {
            let a = Float(i) / Float(radial) * 2 * Float.pi
            // Slightly flattened belly, rounded spine.
            let x = cos(a) * s.1
            var y = sin(a) * s.2
            if y < 0 { y *= 0.78 }
            return Vec3f(x, s.3 + y, s.0)
        }
        for si in 0..<(sections.count - 1) {
            for i in 0..<radial {
                let a = sectionPoint(sections[si], i)
                let b = sectionPoint(sections[si], i + 1)
                let c = sectionPoint(sections[si + 1], i + 1)
                let d = sectionPoint(sections[si + 1], i)
                let isCanopy = si >= 2 && si <= 3 &&
                    sin(Float(i) / Float(radial) * 2 * Float.pi) > 0.55
                let part: AircraftPart = sections[si].0 > 1.2 ? .engine : .fuselage
                quad(a, d, c, b,
                     color: isCanopy ? canopy : body,
                     material: isCanopy ? 1 : 0, part: part)
            }
        }
        // Tail cap / exhaust plate.
        let tailC = Vec3f(0, 0.14, 7.62)
        for i in 0..<radial {
            let a = sectionPoint(sections[sections.count - 1], i)
            let b = sectionPoint(sections[sections.count - 1], i + 1)
            tri(a, b, tailC, color: dark, material: 4, part: .engine)
        }
        // Twin exhaust nozzles.
        for side: Float in [-1, 1] {
            let cx = side * 0.38
            let ring: [Vec3f] = (0..<10).map { i in
                let a = Float(i) / 10 * 2 * Float.pi
                return Vec3f(cx + cos(a) * 0.30, 0.14 + sin(a) * 0.30, 7.85)
            }
            let center = Vec3f(cx, 0.14, 7.80)
            for i in 0..<10 {
                tri(ring[i], ring[(i + 1) % 10], center,
                    color: (0.05, 0.05, 0.06), material: 4, part: .engine)
            }
        }

        // Wings: swept, tapered, slight dihedral, accent tips.
        for side: Float in [-1, 1] {
            let part: AircraftPart = side > 0 ? .rightWing : .leftWing
            let rootLE = Vec3f(side * 0.7, -0.12, -0.6)
            let rootTE = Vec3f(side * 0.8, -0.12, 3.4)
            let tipLE = Vec3f(side * 5.5, 0.42, 1.9)
            let tipTE = Vec3f(side * 5.5, 0.42, 3.5)
            let t: Float = 0.09
            // Top + bottom skins.
            if side > 0 {
                quad(rootLE, tipLE, tipTE, rootTE, color: body, material: 0, part: part)
                quad(Vec3f(rootLE.x, rootLE.y - t, rootLE.z),
                     Vec3f(rootTE.x, rootTE.y - t, rootTE.z),
                     Vec3f(tipTE.x, tipTE.y - t, tipTE.z),
                     Vec3f(tipLE.x, tipLE.y - t, tipLE.z),
                     color: body, material: 0, part: part)
            } else {
                quad(tipLE, rootLE, rootTE, tipTE, color: body, material: 0, part: part)
                quad(Vec3f(rootTE.x, rootTE.y - t, rootTE.z),
                     Vec3f(rootLE.x, rootLE.y - t, rootLE.z),
                     Vec3f(tipLE.x, tipLE.y - t, tipLE.z),
                     Vec3f(tipTE.x, tipTE.y - t, tipTE.z),
                     color: body, material: 0, part: part)
            }
            // Accent tip cap.
            quad(tipLE, Vec3f(tipLE.x, tipLE.y - t, tipLE.z),
                 Vec3f(tipTE.x, tipTE.y - t, tipTE.z), tipTE,
                 color: accent, material: 3, part: part)
            // Leading edge accent stripe (thin quad near tip).
            let s0 = Vec3f(side * 4.3, 0.30, 1.28)
            let s1 = Vec3f(side * 5.5, 0.43, 1.9)
            let s2 = Vec3f(side * 5.5, 0.43, 2.35)
            let s3 = Vec3f(side * 4.3, 0.30, 1.78)
            if side > 0 {
                quad(s0, s1, s2, s3, color: accent, material: 3, part: part)
            } else {
                quad(s1, s0, s3, s2, color: accent, material: 3, part: part)
            }
            // Intake box.
            let ix0 = side * 0.95, ix1 = side * 1.45
            quad(Vec3f(ix0, -0.55, -0.4), Vec3f(ix1, -0.55, -0.4),
                 Vec3f(ix1, 0.25, -0.4), Vec3f(ix0, 0.25, -0.4),
                 color: dark, material: 2, part: .engine)
            quad(Vec3f(ix1, -0.55, -0.4), Vec3f(ix1, -0.55, 2.2),
                 Vec3f(ix1, 0.25, 2.2), Vec3f(ix1, 0.25, -0.4),
                 color: body, material: 0, part: .engine)
        }

        // Horizontal stabilizers.
        for side: Float in [-1, 1] {
            let part: AircraftPart = side > 0 ? .rightStabilizer : .leftStabilizer
            let rootLE = Vec3f(side * 0.55, 0.28, 5.2)
            let rootTE = Vec3f(side * 0.6, 0.28, 7.3)
            let tipLE = Vec3f(side * 2.9, 0.52, 6.3)
            let tipTE = Vec3f(side * 2.9, 0.52, 7.45)
            if side > 0 {
                quad(rootLE, tipLE, tipTE, rootTE, color: body, material: 0, part: part)
                quad(Vec3f(rootLE.x, rootLE.y - 0.07, rootLE.z),
                     Vec3f(rootTE.x, rootTE.y - 0.07, rootTE.z),
                     Vec3f(tipTE.x, tipTE.y - 0.07, tipTE.z),
                     Vec3f(tipLE.x, tipLE.y - 0.07, tipLE.z),
                     color: body, material: 0, part: part)
            } else {
                quad(tipLE, rootLE, rootTE, tipTE, color: body, material: 0, part: part)
                quad(Vec3f(rootTE.x, rootTE.y - 0.07, rootTE.z),
                     Vec3f(rootLE.x, rootLE.y - 0.07, rootLE.z),
                     Vec3f(tipLE.x, tipLE.y - 0.07, tipLE.z),
                     Vec3f(tipTE.x, tipTE.y - 0.07, tipTE.z),
                     color: body, material: 0, part: part)
            }
        }

        // Twin vertical stabilizers (cantled) + accent.
        for side: Float in [-1, 1] {
            let bx = side * 0.72
            let tx = side * 1.05
            let a = Vec3f(bx, 0.55, 4.6)
            let b = Vec3f(bx, 0.55, 7.2)
            let c = Vec3f(tx, 2.35, 6.9)
            let d = Vec3f(tx, 2.35, 5.7)
            if side > 0 {
                quad(a, b, c, d, color: body, material: 0, part: .verticalStabilizer)
                quad(b, a, d, c, color: body, material: 0, part: .verticalStabilizer)
            } else {
                quad(b, a, d, c, color: body, material: 0, part: .verticalStabilizer)
                quad(a, b, c, d, color: body, material: 0, part: .verticalStabilizer)
            }
            // Accent band near top.
            let a2 = Vec3f(lerpf(bx, tx, 0.72), 1.85, 5.32)
            let b2 = Vec3f(lerpf(bx, tx, 0.72), 1.85, 7.02)
            let c2 = Vec3f(tx, 2.35, 6.9)
            let d2 = Vec3f(tx, 2.35, 5.7)
            if side > 0 {
                quad(a2, b2, c2, d2, color: accent, material: 3, part: .verticalStabilizer)
            } else {
                quad(b2, a2, d2, c2, color: accent, material: 3, part: .verticalStabilizer)
            }
        }

        // Nose probe.
        tri(Vec3f(0, 0.10, -8.5), Vec3f(0.05, 0.05, -7.5), Vec3f(-0.05, 0.05, -7.5),
            color: dark, material: 2, part: .fuselage)
        return (verts, idx)
    }

    private static func lerpf(_ a: Float, _ b: Float, _ t: Float) -> Float {
        return a + (b - a) * t
    }

    /// Wingtip positions for contrails (body space).
    public static let leftWingtip = Vec3f(-5.5, 0.42, 2.7)
    public static let rightWingtip = Vec3f(5.5, 0.42, 2.7)
}

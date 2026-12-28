// Streaming.swift — endless terrain chunk generation: near + far rings,
// baked sun-visibility (mountain self-shadowing) and AO per vertex,
// deterministic forest scatter. Generation is pure and thread-safe;
// Graphics owns GPU buffers and scheduling.
import Foundation
import simd

public struct ChunkKey: Hashable {
    public var ix: Int64
    public var iz: Int64
    public var far: Bool
    public init(ix: Int64, iz: Int64, far: Bool) {
        self.ix = ix; self.iz = iz; self.far = far
    }
}

public struct ChunkData {
    public var key: ChunkKey
    public var originX: Double   // world coords of chunk min corner
    public var originZ: Double
    public var vertices: [Float] // pos3 normal3 bake2, chunk-local xz, world y
    public var indices: [UInt32]
    public var trees: [Float]    // per instance: x y z scale rot shade (world xz, y)
    public var treeCount: Int { return trees.count / 6 }
}

public enum Streaming {
    public static let nearSize: Double = 640
    public static let nearVerts: Int = 41      // 16 m spacing
    public static let farSize: Double = 2560
    public static let farVerts: Int = 33       // 80 m spacing
    public static let nearRadius: Double = 3200
    public static let farRadius: Double = 12800
    public static let treeRadius: Double = 2050

    public static func key(forX x: Double, z: Double, far: Bool) -> ChunkKey {
        let size = far ? farSize : nearSize
        return ChunkKey(ix: Int64(floor(x / size)), iz: Int64(floor(z / size)), far: far)
    }

    /// Sun direction (toward sun), shared by baking and rendering.
    public static let sunDirection = normalizedd(Vec3(-0.55, 0.62, -0.35))

    public static func generate(params: TerrainParams, key: ChunkKey,
                                treeDensity: Double) -> ChunkData {
        let size = key.far ? farSize : nearSize
        let verts = key.far ? farVerts : nearVerts
        let ox = Double(key.ix) * size
        let oz = Double(key.iz) * size
        let step = size / Double(verts - 1)

        // Height grid first (normals + bake reuse it).
        var heights = [Double](repeating: 0, count: verts * verts)
        for j in 0..<verts {
            for i in 0..<verts {
                heights[j * verts + i] = Terrain.height(
                    params, ox + Double(i) * step, oz + Double(j) * step)
            }
        }
        func hAt(_ i: Int, _ j: Int) -> Double {
            let ci = min(max(i, 0), verts - 1)
            let cj = min(max(j, 0), verts - 1)
            return heights[cj * verts + ci]
        }

        var vertices: [Float] = []
        vertices.reserveCapacity(verts * verts * 8)
        let sun = sunDirection
        let sunElevTan = sun.y / max(0.05, (sun.x * sun.x + sun.z * sun.z).squareRoot())
        let sunAzX = sun.x / max(0.05, (sun.x * sun.x + sun.z * sun.z).squareRoot())
        let sunAzZ = sun.z / max(0.05, (sun.x * sun.x + sun.z * sun.z).squareRoot())

        for j in 0..<verts {
            for i in 0..<verts {
                let wx = ox + Double(i) * step
                let wz = oz + Double(j) * step
                let h = heights[j * verts + i]
                // Normal from grid gradient.
                let dx = (hAt(i + 1, j) - hAt(i - 1, j)) / (2 * step)
                let dz = (hAt(i, j + 1) - hAt(i, j - 1)) / (2 * step)
                let n = normalizedd(Vec3(-dx, 1, -dz))
                // Baked sun visibility: march toward the sun, compare
                // horizon angle. This is what gives valleys their
                // dramatic reference-image shadowing without shadow maps.
                var sunVis = 1.0
                var dist = step * 1.5
                let maxDist = key.far ? 5200.0 : 2600.0
                while dist < maxDist {
                    let sx = wx + sunAzX * dist
                    let sz = wz + sunAzZ * dist
                    let sh = Terrain.height(params, sx, sz)
                    let horizonTan = (sh - h) / dist
                    if horizonTan > sunElevTan {
                        sunVis = 0.12
                        break
                    } else if horizonTan > sunElevTan * 0.82 {
                        sunVis = min(sunVis, 0.45)
                    }
                    dist *= 1.55
                }
                // AO from local concavity (height vs ring average).
                let ring = (hAt(i + 2, j) + hAt(i - 2, j) +
                            hAt(i, j + 2) + hAt(i, j - 2)) / 4
                let ao = clampd(0.72 + (h - ring) * 0.012, 0.45, 1.0)
                vertices.append(Float(Double(i) * step))
                vertices.append(Float(h - (key.far ? 3.0 : 0.0)))
                vertices.append(Float(Double(j) * step))
                vertices.append(Float(n.x)); vertices.append(Float(n.y))
                vertices.append(Float(n.z))
                vertices.append(Float(sunVis)); vertices.append(Float(ao))
            }
        }

        var indices: [UInt32] = []
        indices.reserveCapacity((verts - 1) * (verts - 1) * 6)
        for j in 0..<(verts - 1) {
            for i in 0..<(verts - 1) {
                let a = UInt32(j * verts + i)
                let b = a + 1
                let c = a + UInt32(verts)
                let d = c + 1
                indices += [a, c, b, b, c, d]
            }
        }

        // Forest scatter (near chunks only, deterministic per cell).
        var trees: [Float] = []
        if !key.far && treeDensity > 0.01 {
            let cell = 30.0
            let cells = Int(size / cell)
            for cj in 0..<cells {
                for ci in 0..<cells {
                    let cellX = Int64(floor((ox + Double(ci) * cell) / cell))
                    let cellZ = Int64(floor((oz + Double(cj) * cell) / cell))
                    let hsh = hash2(params.seed ^ 0x7EEE5, cellX, cellZ)
                    let r0 = hash01(hsh)
                    if r0 > treeDensity { continue }
                    let jx = (hash01(hash64(hsh ^ 0xA1)) - 0.5) * cell * 0.9
                    let jz = (hash01(hash64(hsh ^ 0xB2)) - 0.5) * cell * 0.9
                    let wx = ox + Double(ci) * cell + cell / 2 + jx
                    let wz = oz + Double(cj) * cell + cell / 2 + jz
                    let h = Terrain.height(params, wx, wz)
                    if h < params.theme.waterLevel + 1.5 { continue }
                    if h > params.theme.snowline - 140 { continue }
                    let n = Terrain.normal(params, wx, wz, 10)
                    if n.y < 0.72 { continue }
                    let moist = Terrain.moisture(params, wx, wz)
                    if hash01(hash64(hsh ^ 0xC3)) > moist * 1.15 { continue }
                    let scale = 0.75 + hash01(hash64(hsh ^ 0xD4)) * 0.85
                    let rot = hash01(hash64(hsh ^ 0xE5)) * 6.283185307
                    let shade = 0.55 + hash01(hash64(hsh ^ 0xF6)) * 0.75
                    trees += [Float(wx), Float(h - 0.4), Float(wz),
                              Float(scale), Float(rot), Float(shade)]
                    if trees.count >= 620 * 6 { break }
                }
                if trees.count >= 620 * 6 { break }
            }
        }

        return ChunkData(key: key, originX: ox, originZ: oz,
                         vertices: vertices, indices: indices, trees: trees)
    }
}

import Foundation
import ModelIO
import RealityKit
import simd

extension SiteModel {
    /// Whether this Mac can make a site out of footage.
    public static var canUseFootage: Bool { PhotogrammetrySession.isSupported }

    /// Makes a model of what stands around a building from the footage of its rings, on this Mac. Takes minutes.
    /// `progress` is given how much is done, from 0 to 1. How long is left isn't, because Apple's guess is out by minutes.
    public static func footage(_ footage: Footage, lens: Lens, around orbit: Orbit, over elevation: ElevationGrid,
                               progress: @escaping @Sendable (Double) -> Void) async throws -> SiteModel {
        let shots = footage.shots()
        guard !shots.isEmpty else { throw PlanError.terrain("None of this was taken on this flight.") }
        guard canUseFootage else { throw PlanError.terrain("This Mac can’t make a model from footage. Add LiDAR instead.") }
        let folder = FileManager.default.temporaryDirectory.appending(path: "Groundline \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let images = try await FootageExport.save(footage, shots, as: "Site", lens: lens, in: folder, longest: 1_920) { done in
            progress(Double(done) / Double(shots.count) * 0.1)
        }
        let surface = try await Surface(images.folder.appending(path: "images"), in: folder) { progress(0.1 + $0 * 0.9) }

        let frame = LocalFrame(origin: orbit.centre)
        var seen: [SIMD3<Double>] = [], real = seen
        for (name, shot) in zip(images.names, shots) {
            guard let camera = surface.cameras[name] else { continue }
            let place = frame.point(footage.course.frame.coordinate(shot.point))
            seen.append(camera)
            real.append(SIMD3(place.x, place.y, footage.course.home + shot.up))
        }
        // A surface is only right where the images match. Of a real house, all of them did. With a third left out, what came out was no use.
        guard seen.count >= 20, Double(seen.count) >= Double(shots.count) * 0.85, let fit = Similarity(from: seen, to: real) else { throw unmatched }
        let off = zip(seen, real).map { simd_length(fit($0) - $1) }.sorted()
        guard off[off.count / 2] < 1.5 else { throw unmatched }
        var bare = elevation
        bare.site = nil
        guard let site = SiteModel(surface.corners.map(fit.callAsFunction), surface.triangles, seenFrom: seen.map(fit.callAsFunction), around: orbit,
                                   flown: footage.flown ?? .now, over: { bare.ground(at: frame.coordinate($0)) }) else {
            throw PlanError.terrain("This footage doesn’t go all the way round the building.")
        }
        return site
    }

    fileprivate static let unmatched = PlanError.terrain("Too few of these images match each other to show what stands there. Add LiDAR instead.")

    /// From a surface with nothing to say what any of it is. Nil when the cameras weren't all the way round the building.
    ///
    /// Only what is inside the loop the drone flew is kept. Held against LiDAR of a real house, whole trees were missing 10 m outside it.
    /// Near its edge some up to 6 m tall still were, but close-ups don't go out that far.
    init?(_ corners: [SIMD3<Double>], _ triangles: [UInt32], seenFrom cameras: [SIMD3<Double>], around orbit: Orbit, flown: Date, over bare: (Point) -> Double?) {
        let loop = Self.hull(cameras.map { Point($0.x, $0.y) })
        guard loop.count > 2, (0..<24).allSatisfy({ Self.isInside(loop, Point(0, orbit.size).rotated(clockwise: Double($0) * 15)) }) else { return nil }
        // A little past the loop, because the next flight's outside ring won't be exactly where this one's was.
        let half = Int(((loop.map { max(abs($0.x), abs($0.y)) }.max()! + 5) / Self.cell).rounded(.up)), side = half * 2 + 1
        func point(_ k: Int) -> Point { Point(Double(k % side - half) * Self.cell, Double(k / side - half) * Self.cell) }

        var top = [Float](repeating: .nan, count: side * side)
        for start in stride(from: 0, to: triangles.count - 2, by: 3) {
            let a = corners[Int(triangles[start])], b = corners[Int(triangles[start + 1])] - a, c = corners[Int(triangles[start + 2])] - a
            // Close enough together that no cell a triangle is over is missed.
            let steps = max(1, Int((max(simd_length(b), simd_length(c), simd_length(b - c)) / (Self.cell / 4)).rounded(.up)))
            for i in 0...steps {
                for j in 0...steps - i {
                    let p = a + b * (Double(i) / Double(steps)) + c * (Double(j) / Double(steps))
                    let column = Int((p.x / Self.cell).rounded()) + half, row = Int((p.y / Self.cell).rounded()) + half
                    guard (0..<side).contains(column), (0..<side).contains(row) else { continue }
                    let k = row * side + column
                    if !(top[k] >= Float(p.z)) { top[k] = Float(p.z) }
                }
            }
        }
        for k in top.indices where !Self.isInside(loop, point(k)) { top[k] = .nan }

        guard let ground = Self.bareGround(under: top, side, over: top.indices.map { bare(point($0)).map(Float.init) ?? .nan }) else { return nil }
        self.init(source: .footage(flown), origin: orbit.centre, side: side, ground: ground, top: zip(top, ground).map { max($0, $1) },
                  isBuilding: Self.roofs(in: top, over: ground, side))
    }

    // MARK: Ground

    /// Takes away what stands up from the ground: whatever a wider and wider square can't fit under. `bare` is the plan's own ground, for
    /// the lie of the land, because a hillside otherwise looks like a roof.
    private static func bareGround(under top: [Float], _ side: Int, over bare: [Float]) -> [Float]? {
        let bare = bare.contains(where: \.isNaN) ? [Float](repeating: 0, count: bare.count) : bare
        guard var level = filled(zip(top, bare).map { $0 - $1 }, side) else { return nil }
        var isGround = top.map { !$0.isNaN }, last = 0
        for width in [1, 2, 4, 8, 16, 32, 48] where width < side {
            let under = widest(widest(level, side, width, min), side, width, max)
            // Leaves in a step up to a terrace, and a steeper lie than the plan's ground has.
            let most = last == 0 ? 0.5 : min(0.5 + 0.06 * Float(width - last) * Float(cell), 1)
            for k in level.indices where level[k] - under[k] > most { isGround[k] = false }
            (level, last) = (under, width)
        }
        guard let ground = filled(top.indices.map { isGround[$0] ? top[$0] - bare[$0] : .nan }, side) else { return nil }
        return zip(ground, bare).map { $0 + $1 }
    }

    /// The lowest or highest of everything within `out` cells of each.
    private static func widest(_ values: [Float], _ side: Int, _ out: Int, _ pick: (Float, Float) -> Float) -> [Float] {
        func along(_ values: [Float], _ step: Int, _ place: (Int) -> Int) -> [Float] {
            values.indices.map { k in
                let at = place(k), from = max(at - out, 0) - at, to = min(at + out, side - 1) - at
                return stride(from: from, through: to, by: 1).reduce(values[k]) { pick($0, values[k + $1 * step]) }
            }
        }
        return along(along(values, 1) { $0 % side }, side) { $0 / side }
    }

    // MARK: Buildings

    /// A roof has flat pieces of a few metres, which no tree does. It goes on from those over ridges and down to its edges.
    private static func roofs(in top: [Float], over ground: [Float], _ side: Int) -> [Bool] {
        guard let whole = filled(top, side) else { return top.map { _ in false } }
        /// How far a cell and the two all round it are from the best flat piece through them, in metres.
        let rough = whole.indices.map { k -> Float in
            let row = k / side, column = k % side
            var sum: Float = 0, squares = sum, x = sum, y = sum
            for up in -2...2 {
                for right in -2...2 {
                    let z = whole[min(max(row + up, 0), side - 1) * side + min(max(column + right, 0), side - 1)] - whole[k]
                    (sum, squares) = (sum + z, squares + z * z)
                    (x, y) = (x + z * Float(right), y + z * Float(up))
                }
            }
            // Fifty is the sum of the squares of the steps each way.
            return max((squares - sum * sum / 25 - (x * x + y * y) / 50) / 25, 0).squareRoot()
        }
        func isUp(_ k: Int, _ metres: Float) -> Bool { top[k] - ground[k] > metres }
        func beside(_ k: Int) -> [Int] { [k - 1, k + 1, k - side, k + side].filter { top.indices.contains($0) && abs($0 % side - k % side) < 2 } }
        func groups(_ isIn: (Int) -> Bool) -> [[Int]] {
            var isLeft = top.indices.map(isIn), groups: [[Int]] = []
            for start in top.indices where isLeft[start] {
                var group = [start], next = 0
                isLeft[start] = false
                while next < group.count {
                    for other in beside(group[next]) where isLeft[other] {
                        isLeft[other] = false
                        group.append(other)
                    }
                    next += 1
                }
                groups.append(group)
            }
            return groups
        }

        let flat = top.indices.map { isUp($0, 2) && rough[$0] < 0.06 }
        let core = top.indices.map { k in flat[k] && around(k, 1, side).allSatisfy { flat[$0] } }
        // Six square metres, the same as `Building` takes for one.
        var isRoof = top.map { _ in false }, edge: [Int] = []
        for group in groups({ k in around(k, 1, side).contains { core[$0] } }) where group.count >= 24 { edge += group }
        for k in edge { isRoof[k] = true }
        func spread(_ isAllowed: (Int) -> Bool) {
            var next: [Int] = []
            for k in edge { for other in beside(k) where !isRoof[other] && isUp(other, 1.6) && abs(top[other] - top[k]) < 0.45 && isAllowed(other) {
                isRoof[other] = true
                next.append(other)
            } }
            edge = next
        }
        // The ridge of a narrow, steep roof is only flat to one side or the other.
        let isOnPiece = top.indices.map { k in around(k, 2, side).contains { rough[$0] < 0.04 && isUp($0, 2) } }
        while !edge.isEmpty { spread { rough[$0] < 0.15 || isOnPiece[$0] } }
        // The last metre and a half, where the drop past the gutter isn't flat.
        edge = isRoof.indices.filter { isRoof[$0] }
        for _ in 0..<3 { spread { _ in true } }
        // Skylights, chimneys and what the photos couldn't match on a plain roof.
        for hole in groups({ !isRoof[$0] }) where hole.count < 16 { for k in hole { isRoof[k] = true } }
        return isRoof
    }

    // MARK: The drone's loop

    /// The smallest shape with no dents that has every point in it, anticlockwise.
    private static func hull(_ points: [Point]) -> [Point] {
        func turn(_ a: Point, _ b: Point, _ c: Point) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
        func half(_ points: [Point]) -> [Point] {
            points.reduce(into: []) { line, p in
                while line.count > 1, turn(line[line.count - 2], line[line.count - 1], p) <= 0 { line.removeLast() }
                line.append(p)
            }
        }
        let sorted = Set(points).sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        return half(sorted).dropLast() + half(sorted.reversed()).dropLast()
    }

    private static func isInside(_ loop: [Point], _ p: Point) -> Bool {
        zip(loop, loop.dropFirst() + loop.prefix(1)).allSatisfy { a, b in (b.x - a.x) * (p.y - a.y) >= (b.y - a.y) * (p.x - a.x) }
    }
}

/// What Apple's photogrammetry makes of a folder of images: a surface, and where the cameras were. East, north and up, more or less.
private struct Surface {
    private(set) var cameras: [String: SIMD3<Double>] = [:]
    private(set) var corners: [SIMD3<Double>] = []
    private(set) var triangles: [UInt32] = []

    init(_ images: URL, in folder: URL, progress: @Sendable (Double) -> Void) async throws {
        var wanted = PhotogrammetrySession.Configuration()
        // It is for things on a table by itself, and would cut out everything but the building.
        wanted.isObjectMaskingEnabled = false
        wanted.featureSensitivity = .high
        // It keeps over a gigabyte of its own and leaves it behind.
        wanted.checkpointDirectory = folder.appending(path: "work")
        try FileManager.default.createDirectory(at: folder.appending(path: "work"), withIntermediateDirectories: true)
        let session = try PhotogrammetrySession(input: images, configuration: wanted), file = folder.appending(path: "site.usdz")
        try session.process(requests: [.poses, .modelFile(url: file, detail: .reduced)])
        defer { session.cancel() }
        outputs: for try await output in session.outputs {
            try Task.checkCancellation()
            switch output {
            case .requestProgress(.modelFile, let done): progress(done)
            case .requestComplete(_, .poses(let poses)):
                for (id, pose) in poses.posesBySample {
                    if let name = poses.urlsBySample[id]?.lastPathComponent { cameras[name] = Self.eastNorthUp(pose.translation) }
                }
            case .requestError: throw SiteModel.unmatched
            case .processingComplete: break outputs
            default: break
            }
        }
        // Being cancelled can also end the outputs early.
        try Task.checkCancellation()

        for case let mesh as MDLMesh in MDLAsset(url: file).childObjects(of: MDLMesh.self) {
            guard let places = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3) else { continue }
            let first = UInt32(corners.count), turn = MDLTransform.globalTransform(with: mesh, atTime: 0)
            for k in 0..<mesh.vertexCount {
                let p = places.dataStart.advanced(by: k * places.stride).assumingMemoryBound(to: Float.self), at = turn * SIMD4(p[0], p[1], p[2], 1)
                corners.append(Self.eastNorthUp(SIMD3(at.x, at.y, at.z)))
            }
            for case let part as MDLSubmesh in mesh.submeshes ?? [] where part.geometryType == .triangles {
                let map = part.indexBuffer(asIndexType: .uInt32).map(), list = map.bytes.assumingMemoryBound(to: UInt32.self)
                triangles += (0..<part.indexCount).map { first + list[$0] }
            }
        }
    }

    private static func eastNorthUp(_ p: SIMD3<Float>) -> SIMD3<Double> { SIMD3(Double(p.x), -Double(p.z), Double(p.y)) }
}

/// Turns, scales and moves one set of places onto another as closely as it can. This is Horn's way, which also works when they are all at one height.
struct Similarity {
    private let turn: simd_quatd
    private let scale: Double
    private let from, to: SIMD3<Double>

    init?(from a: [SIMD3<Double>], to b: [SIMD3<Double>]) {
        from = a.reduce(.zero, +) / Double(a.count)
        to = b.reduce(.zero, +) / Double(b.count)
        var m = simd_double3x3(), size = 0.0
        for (a, b) in zip(a, b) {
            let p = a - from, q = b - to
            m += simd_double3x3(columns: (p * q.x, p * q.y, p * q.z))
            size += simd_length_squared(p)
        }
        guard size > 0 else { return nil }
        // m[j][i] is the sum of p's i times q's j. The turn is the longest axis of this, found by applying it again and again.
        let all = simd_double4x4(rows: [
            SIMD4(m[0][0] + m[1][1] + m[2][2], m[2][1] - m[1][2], m[0][2] - m[2][0], m[1][0] - m[0][1]),
            SIMD4(m[2][1] - m[1][2], m[0][0] - m[1][1] - m[2][2], m[1][0] + m[0][1], m[0][2] + m[2][0]),
            SIMD4(m[0][2] - m[2][0], m[1][0] + m[0][1], m[1][1] - m[0][0] - m[2][2], m[2][1] + m[1][2]),
            SIMD4(m[1][0] - m[0][1], m[0][2] + m[2][0], m[2][1] + m[1][2], m[2][2] - m[0][0] - m[1][1]),
        ])
        // Pushed up so that no axis is longer the other way.
        let push = (0..<4).map { simd_length(all[$0]) }.reduce(0, +)
        var axis = SIMD4(1.0, 0.1, 0.2, 0.3)
        for _ in 0..<2_000 { axis = simd_normalize(all * axis + push * axis) }
        turn = simd_quatd(ix: axis.y, iy: axis.z, iz: axis.w, r: axis.x)
        var along = 0.0
        for (a, b) in zip(a, b) { along += simd_dot(turn.act(a - from), b - to) }
        scale = along / size
        guard scale > 0 else { return nil }
    }

    func callAsFunction(_ p: SIMD3<Double>) -> SIMD3<Double> { turn.act(p - from) * scale + to }
}

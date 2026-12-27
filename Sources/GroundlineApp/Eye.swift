import FlightCore
import simd
import SwiftUI

/// Metres east and north of somewhere, and above sea level.
struct Spot {
    var x, y, z: Double

    static func + (a: Spot, b: Spot) -> Spot { Spot(x: a.x + b.x, y: a.y + b.y, z: a.z + b.z) }
    static func - (a: Spot, b: Spot) -> Spot { Spot(x: a.x - b.x, y: a.y - b.y, z: a.z - b.z) }
    static func * (a: Spot, k: Double) -> Spot { Spot(x: a.x * k, y: a.y * k, z: a.z * k) }
    static func • (a: Spot, b: Spot) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
    static func × (a: Spot, b: Spot) -> Spot { Spot(x: a.y * b.z - a.z * b.y, y: a.z * b.x - a.x * b.z, z: a.x * b.y - a.y * b.x) }
}

infix operator •: MultiplicationPrecedence
infix operator ×: MultiplicationPrecedence

/// Where a 3D view is seen from.
struct Eye {
    let place: Spot
    private let ahead, right, up: Spot
    /// Points for each metre, a metre away. In a parallel view, however far away.
    private let zoom: Double
    private let size: CGSize
    private let isParallel: Bool

    /// `turn` is a bearing and `dip` is down from level, both in degrees.
    init(at place: Spot, turn: Double, dip: Double, zoom: Double, in size: CGSize) {
        (ahead, right, up) = Self.ways(turn: turn, dip: dip)
        (self.place, self.zoom, self.size, isParallel) = (place, zoom, size, false)
    }

    private static let far = 100_000.0

    /// From so far away that a metre is as long everywhere, so whatever is drawn over a place stays on it. `scale` is points for each metre.
    init(over middle: Spot, scale: Double, turn: Double, dip: Double, in size: CGSize) {
        (ahead, right, up) = Self.ways(turn: turn, dip: dip)
        (place, zoom, self.size, isParallel) = (middle - ahead * Self.far, scale, size, true)
    }

    /// Far enough back to have everything `wide` out from a place, and `half` up and down from it, in view whichever way it is turned.
    init(around middle: Spot, wide: Double, half: Double, turn: Double, dip: Double, in size: CGSize) {
        let away = hypot(wide, half) / sin(15 * .pi / 180), down = dip * .pi / 180
        // The near side looks bigger than the middle.
        let tall = wide * sin(down) + half * cos(down)
        self.init(at: middle - Self.ways(turn: turn, dip: dip).ahead * away, turn: turn, dip: dip,
                  zoom: min(size.width / 2 / wide, size.height / 2 / tall) * (away - wide) * 0.92, in: size)
    }

    private static func ways(turn: Double, dip: Double) -> (ahead: Spot, right: Spot, up: Spot) {
        let turn = turn * .pi / 180, dip = dip * .pi / 180
        let ahead = Spot(x: sin(turn) * cos(dip), y: cos(turn) * cos(dip), z: -sin(dip)), right = Spot(x: cos(turn), y: -sin(turn), z: 0)
        return (ahead, right, right × ahead)
    }

    func depth(_ spot: Spot) -> Double { (spot - place) • ahead }

    /// The way back to the eye.
    var back: Spot { ahead * -1 }

    /// A parallel view for the graphics chip, for places counted from `origin`. It takes in 500 m in front of the middle and behind it.
    func matrix(from origin: Spot) -> simd_float4x4 {
        let away = origin - place, wide = 2 * zoom / size.width, tall = 2 * zoom / size.height, deep = 1.0 / 1_000
        func row(_ way: Spot, _ scale: Double, _ last: Double) -> SIMD4<Float> { SIMD4(Float(way.x * scale), Float(way.y * scale), Float(way.z * scale), Float(last)) }
        return simd_float4x4(rows: [row(right, wide, (away • right) * wide), row(up, tall, (away • up) * tall),
                                    row(ahead, deep, (away • ahead - Self.far) * deep + 0.5), SIMD4(0, 0, 0, 1)])
    }

    /// False for anything well outside the view, give or take a couple of metres.
    func mightShow(_ spot: Spot) -> Bool {
        let away = spot - place, depth = away • ahead + 2, reach = isParallel ? 1 : depth
        return depth > 0 && abs(away • right) - 2 < reach * size.width / 2 / zoom && abs(away • up) - 14 < reach * size.height / 2 / zoom
    }

    func flat(_ spot: Spot) -> CGPoint? {
        let away = spot - place, depth = away • ahead, scale = isParallel ? zoom : zoom / depth
        return depth > 0.5 ? CGPoint(x: size.width / 2 + scale * (away • right), y: size.height / 2 - scale * (away • up)) : nil
    }

    /// In a parallel view, how far over the ground something goes when it is dragged this far.
    func slide(_ way: CGSize) -> Point {
        // Nearly side on, a small drag would send it a long way.
        let across = way.width / zoom, ahead = -way.height / zoom / max(-self.ahead.z, 0.2)
        return Point(right.x * across - right.y * ahead, right.y * across + right.x * ahead)
    }

    /// And how much higher it goes.
    func rise(_ way: CGSize) -> Double { -way.height / zoom / max(up.z, 0.2) }

    func path(_ spots: [Spot], isClosed: Bool = false) -> Path {
        Path { path in
            path.addLines(spots.compactMap(flat))
            if isClosed { path.closeSubpath() }
        }
    }

    /// The corners of a flat shape, cut off where it comes past the eye.
    func corners(_ spots: [Spot]) -> [CGPoint] {
        var points: [CGPoint] = []
        for (index, a) in spots.enumerated() {
            let b = spots[(index + 1) % spots.count], here = depth(a), next = depth(b), near = 0.51
            if let point = flat(a) { points.append(point) }
            if (here > near) != (next > near), let point = flat(a + (b - a) * ((near - here) / (next - here))) { points.append(point) }
        }
        return points
    }

    /// Where a camera's picture is this far in front of it. `across` and `along` are tangents of half its view.
    static func frame(at place: Spot, bearing: Double, tilt: Double, across: Double, along: Double, far: Double) -> [Spot] {
        let (ahead, right, up) = ways(turn: bearing, dip: -tilt)
        return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { place + ahead * far + right * (far * across * $0.0) + up * (far * along * $0.1) }
    }
}

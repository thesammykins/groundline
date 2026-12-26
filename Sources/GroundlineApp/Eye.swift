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
    /// Points for each metre, a metre away.
    private let zoom: Double
    private let size: CGSize

    /// `turn` is a bearing and `dip` is down from level, both in degrees.
    init(at place: Spot, turn: Double, dip: Double, zoom: Double, in size: CGSize) {
        (ahead, right, up) = Self.ways(turn: turn, dip: dip)
        (self.place, self.zoom, self.size) = (place, zoom, size)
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

    /// False for anything well outside the view, give or take a couple of metres.
    func mightShow(_ spot: Spot) -> Bool {
        let away = spot - place, depth = away • ahead + 2
        return depth > 0 && abs(away • right) - 2 < depth * size.width / 2 / zoom && abs(away • up) - 14 < depth * size.height / 2 / zoom
    }

    func flat(_ spot: Spot) -> CGPoint? {
        let away = spot - place, depth = away • ahead
        return depth > 0.5 ? CGPoint(x: size.width / 2 + zoom * (away • right) / depth, y: size.height / 2 - zoom * (away • up) / depth) : nil
    }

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

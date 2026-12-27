import Foundation

/// The room power lines need around a plan, in metres from one place and above one level.
struct WireRoom: Sendable, Equatable {
    /// How far a drone keeps from any wire: the same as from what only footage shows.
    static let clearance = 6.0

    /// Some metres of one line.
    private struct Piece: Equatable {
        let a, b: Point
        /// The highest wire can be this high, this far above the ground, and this far to each side.
        let top, height, reach: Double
        /// How high it is at each end.
        let ends: [Double]

        /// The nearest place on the middle of the line.
        func middle(near p: Point) -> Point { p.nearest(on: a, b) }
    }
    private var pieces: [Piece] = []

    var isEmpty: Bool { pieces.isEmpty }

    init() {}

    /// `margin` is how much the ground can be out by.
    init(_ wires: [Wire], around places: [Coordinate], in frame: LocalFrame, margin: Double = 0, over ground: (Point) -> Double?) {
        let points = places.map(frame.point), room = 400.0
        guard let west = points.map(\.x).min(), let east = points.map(\.x).max(), let south = points.map(\.y).min(), let north = points.map(\.y).max() else { return }
        for wire in wires where !wire.isGone {
            let line = wire.line.path.map(frame.point)
            for (a, b) in zip(line, line.dropFirst()) {
                guard max(a.x, b.x) > west - room, min(a.x, b.x) < east + room, max(a.y, b.y) > south - room, min(a.y, b.y) < north + room else { continue }
                // As close together as the best ground heights.
                let count = max(1, Int((a.distance(to: b) / 5).rounded(.up))), spots = (0...count).map { a + (b - a) * (Double($0) / Double(count)) }, grounds = spots.map(ground)
                guard let first = grounds.firstIndex(where: { $0 != nil }), let last = grounds.lastIndex(where: { $0 != nil }), first < last else { continue }
                let tops = (first...last).map { i in
                    // Wires hang from one pole to the next, so over a gully they are far above the ground.
                    let across = grounds[first]! + (grounds[last]! - grounds[first]!) * Double(i - first) / Double(last - first)
                    return max(across, grounds[i] ?? across) + wire.height
                }
                for i in first..<last {
                    pieces.append(Piece(a: spots[i], b: spots[i + 1], top: max(tops[i - first], tops[i - first + 1]) + margin, height: wire.height, reach: wire.line.reach,
                                        ends: [tops[i - first] + margin, tops[i - first + 1] + margin]))
                }
            }
        }
    }

    /// The tops of the lines, some metres at a time.
    var tops: [(places: [Point], heights: [Double])] { pieces.map { ([$0.a, $0.b], $0.ends) } }

    private func near(_ p: Point, within metres: Double = Self.clearance, _ visit: (_ piece: Piece, _ away: Double) -> Void) {
        for piece in pieces {
            // Most are nowhere near.
            guard abs(p.x - piece.a.x) < 5 + piece.reach + metres, abs(p.y - piece.a.y) < 5 + piece.reach + metres else { continue }
            let away = max(p.distance(to: piece.a, piece.b) - piece.reach, 0)
            if away < metres { visit(piece, away) }
        }
    }

    /// The lowest a drone may be here. Nil away from any line.
    func lowest(at p: Point) -> Double? {
        var low: Double?
        near(p) { piece, away in low = max(low ?? -.infinity, piece.top + (Self.clearance * Self.clearance - away * away).squareRoot()) }
        return low
    }

    /// The top of a line right over or under a place.
    func top(at p: Point) -> Double? {
        var top: Double?
        near(p) { piece, away in if away == 0 { top = max(top ?? -.infinity, piece.top) } }
        return top
    }

    /// The nearest wire within the distance to keep: how far it is, and how tall.
    func nearest(to p: Point, up: Double) -> (away: Double, height: Double)? {
        var nearest: (away: Double, height: Double)?
        near(p) { piece, across in
            let away = hypot(across, max(up - piece.top, 0))
            if away < nearest?.away ?? Self.clearance { nearest = (away, piece.height) }
        }
        return nearest
    }

    /// The nearest wire closer than this.
    func neighbour(of p: Point, up: Double, within metres: Double) -> SiteModel.Neighbour? {
        var nearest: SiteModel.Neighbour?
        near(p, within: metres) { piece, across in
            let away = hypot(across, max(up - piece.top, 0))
            guard away < nearest?.away ?? metres else { return }
            nearest = SiteModel.Neighbour(away: away, height: piece.height, limit: Self.clearance, kind: .wire, point: p + (piece.middle(near: p) - p) * (across / max(p.distance(to: piece.a, piece.b), 0.01)),
                                          level: min(piece.top, up))
        }
        return nearest
    }

    /// How much further from a line a drone at this height has to be, and what to go away from.
    func push(_ p: Point, up: Double) -> (short: Double, from: Point)? {
        var worst: (short: Double, from: Point)?
        near(p) { piece, across in
            let over = max(up - piece.top, 0)
            guard over < Self.clearance else { return }
            let short = (Self.clearance * Self.clearance - over * over).squareRoot() - across
            if short > worst?.short ?? 0.001 { worst = (short, piece.middle(near: p)) }
        }
        return worst
    }
}

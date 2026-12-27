import Foundation

/// The room that power lines, and the trees and buildings a pilot put on the map, need around a plan. In metres from one place and above one level.
struct MarkedRoom: Sendable, Equatable {
    /// How far a drone keeps from any of them: the same as from what only footage shows.
    static let clearance = 6.0

    /// Some metres of a line, or all of something else.
    private struct Piece: Equatable {
        let kind: Obstacle
        let a, b: Point
        /// The highest it can be, how far above the ground that is, and how far it goes to each side.
        let top, height, reach: Double
        /// How high it is at each end.
        let ends: [Double]

        /// How far a place is from it, and the nearest spot on it. A building has square corners, and anything else is round.
        func nearest(to p: Point) -> (away: Double, spot: Point) {
            guard kind == .building else {
                let middle = p.nearest(on: a, b), across = p.distance(to: middle), away = max(across - reach, 0)
                return (away, p + (middle - p) * (away / max(across, 0.01)))
            }
            let length = max(a.distance(to: b), 0.01), way = (b - a) * (1 / length), side = Point(-way.y, way.x), to = p - a
            let along = min(max(to.x * way.x + to.y * way.y, 0), length), out = min(max(to.x * side.x + to.y * side.y, -reach), reach)
            let spot = a + way * along + side * out
            return (p.distance(to: spot), spot)
        }
    }
    private var pieces: [Piece] = []

    var isEmpty: Bool { pieces.isEmpty }
    var hasWires: Bool { pieces.contains { $0.kind == .wire } }

    init() {}

    /// `margin` is how much the ground can be out by.
    init(_ wires: [Wire], _ things: [Thing], around places: [Coordinate], in frame: LocalFrame, margin: Double = 0, over ground: (Point) -> Double?) {
        let points = places.map(frame.point), room = 400.0
        guard let west = points.map(\.x).min(), let east = points.map(\.x).max(), let south = points.map(\.y).min(), let north = points.map(\.y).max() else { return }
        func isNear(_ a: Point, _ b: Point) -> Bool { max(a.x, b.x) > west - room && min(a.x, b.x) < east + room && max(a.y, b.y) > south - room && min(a.y, b.y) < north + room }
        for wire in wires where !wire.isGone {
            let line = wire.line.path.map(frame.point)
            for (a, b) in zip(line, line.dropFirst()) where isNear(a, b) {
                // As close together as the best ground heights.
                let count = max(1, Int((a.distance(to: b) / 5).rounded(.up))), spots = (0...count).map { a + (b - a) * (Double($0) / Double(count)) }, grounds = spots.map(ground)
                guard let first = grounds.firstIndex(where: { $0 != nil }), let last = grounds.lastIndex(where: { $0 != nil }), first < last else { continue }
                let tops = (first...last).map { i in
                    // Wires hang from one pole to the next, so over a gully they are far above the ground.
                    let across = grounds[first]! + (grounds[last]! - grounds[first]!) * Double(i - first) / Double(last - first)
                    return max(across, grounds[i] ?? across) + wire.height
                }
                for i in first..<last {
                    pieces.append(Piece(kind: .wire, a: spots[i], b: spots[i + 1], top: max(tops[i - first], tops[i - first + 1]) + margin, height: wire.height, reach: wire.line.reach,
                                        ends: [tops[i - first] + margin, tops[i - first + 1] + margin]))
                }
            }
        }
        for thing in things {
            let a = frame.point(thing.ends[0]), b = frame.point(thing.ends[thing.ends.count - 1])
            guard isNear(a, b) else { continue }
            // It stands as high as it would on the highest ground under it.
            let grounds = [thing.outline.map(frame.point), [a, b, (a + b) * 0.5]].joined().compactMap(ground)
            guard let foot = grounds.max() else { continue }
            let top = foot + thing.height + margin
            pieces.append(Piece(kind: thing.kind == .tree ? .tree : .building, a: a, b: b, top: top, height: thing.height, reach: thing.width / 2, ends: [top, top]))
        }
    }

    /// The tops of the power lines, some metres at a time.
    var wireTops: [(places: [Point], heights: [Double])] { pieces.filter { $0.kind == .wire }.map { ([$0.a, $0.b], $0.ends) } }

    private func near(_ p: Point, within metres: Double = Self.clearance, _ visit: (_ piece: Piece, _ away: Double, _ spot: Point) -> Void) {
        for piece in pieces {
            // Most are nowhere near.
            let room = abs(piece.a.x - piece.b.x) + abs(piece.a.y - piece.b.y) + piece.reach + metres
            guard abs(p.x - piece.a.x) < room, abs(p.y - piece.a.y) < room else { continue }
            let (away, spot) = piece.nearest(to: p)
            if away < metres { visit(piece, away, spot) }
        }
    }

    /// The lowest a drone may be here, and for what. Nil away from all of them.
    func floor(at p: Point) -> (up: Double, kind: Obstacle)? {
        var low: (up: Double, kind: Obstacle)?
        near(p) { piece, away, _ in
            let up = piece.top + (Self.clearance * Self.clearance - away * away).squareRoot()
            if up > low?.up ?? -.infinity { low = (up, piece.kind) }
        }
        return low
    }
    func lowest(at p: Point) -> Double? { floor(at: p)?.up }

    /// The top of whatever is right over or under a place. Wires don't hide anything.
    func top(at p: Point, withWires: Bool = true) -> Double? {
        var top: Double?
        near(p) { piece, away, _ in if away == 0, withWires || piece.kind != .wire { top = max(top ?? -.infinity, piece.top) } }
        return top
    }

    /// The nearest thing within the distance to keep: how far it is, and how tall.
    func nearest(to p: Point, up: Double) -> (away: Double, height: Double, kind: Obstacle)? {
        var nearest: (away: Double, height: Double, kind: Obstacle)?
        near(p) { piece, across, _ in
            let away = hypot(across, max(up - piece.top, 0))
            if away < nearest?.away ?? Self.clearance { nearest = (away, piece.height, piece.kind) }
        }
        return nearest
    }

    /// The nearest thing closer than this.
    func neighbour(of p: Point, up: Double, within metres: Double) -> SiteModel.Neighbour? {
        var nearest: SiteModel.Neighbour?
        near(p, within: metres) { piece, across, spot in
            let away = hypot(across, max(up - piece.top, 0))
            guard away < nearest?.away ?? metres else { return }
            nearest = SiteModel.Neighbour(away: away, height: piece.height, limit: Self.clearance, kind: piece.kind, point: spot, level: min(piece.top, up))
        }
        return nearest
    }

    /// How much further away a drone at this height has to be, and what to go away from.
    func push(_ p: Point, up: Double) -> (short: Double, from: Point)? {
        var worst: (short: Double, from: Point)?
        near(p) { piece, across, spot in
            let over = max(up - piece.top, 0)
            guard over < Self.clearance else { return }
            let short = (Self.clearance * Self.clearance - over * over).squareRoot() - across
            if short > worst?.short ?? 0.001 { worst = (short, across > 0 ? spot : p.nearest(on: piece.a, piece.b)) }
        }
        return worst
    }
}

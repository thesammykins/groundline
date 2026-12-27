import FlightCore
import SwiftUI

/// The ground around a building and everything the survey saw on it, as one surface to draw.
struct SiteMesh {
    /// One side of the building the plan is of, going anticlockwise round it.
    struct Side {
        let a, b: Point
        let foot, eave: Double

        fileprivate func nearest(to p: Point) -> Point {
            let way = b - a, square = way.x * way.x + way.y * way.y, to = p - a
            return a + way * (square > 0 ? min(max((to.x * way.x + to.y * way.y) / square, 0), 1) : 0)
        }
    }

    /// Something to draw among the squares, so whatever stands in front of it hides it.
    enum Item {
        case line(Spot, Spot, CGColor, width: Double, isDashed: Bool)
        /// Filled, or paper with an edge.
        case dot(Spot, Double, CGColor, edge: CGColor?)
        /// A flat piece, and how dark it is.
        case face([Spot], Double)

        fileprivate var middle: Spot {
            switch self {
            case .line(let a, let b, _, _, _): (a + b) * 0.5
            case .dot(let spot, _, _, _): spot
            case .face(let corners, _): corners.reduce(Spot(x: 0, y: 0, z: 0)) { $0 + $1 * (1 / Double(corners.count)) }
            }
        }
    }

    /// Metres from this to the middle of the surface.
    let frame: LocalFrame
    let middle: Spot
    /// How far out it goes, and half of how high things on it are.
    let wide, half: Double
    /// Corners of the squares, row by row from the south-west.
    private let corner: Point
    private let step: Double
    private let side: Int
    /// Each square's corners and how dark it is, from 0 to 1. Nil past the edge.
    private let squares: [(corners: [Spot], shade: Double)?]
    /// The squares of ground the building stands on. Drawn before its walls, which would otherwise have notches where one is partly outside.
    private let floor: [(corners: [Spot], shade: Double)]
    /// The roof, by the square it is over.
    private let roof: [Int: (corners: [Spot], shade: Double)]
    /// The building's walls in pieces about as wide as a square, with a place on the outside of each.
    private let walls: [(corners: [Spot], outside: Spot, shade: Double)]

    /// Everything a survey saw. The building's own walls are drawn flat, because half a metre is too coarse for them.
    init?(_ ground: ElevationGrid, around centre: Coordinate, within metres: Double, cells: Int, building: [Side]) {
        guard let relief = ground.relief(around: centre, within: metres, cells: cells) else { return nil }
        self.init(frame: LocalFrame(origin: relief.origin), centre: centre, within: metres, corner: relief.corner, step: relief.step, side: relief.side,
                  ground: relief.ground, top: relief.top, building: building)
    }

    /// With no survey: the ground, and the circle the pilot drew at the height they gave it.
    init(_ ground: ElevationGrid, around orbit: Orbit, within metres: Double) {
        let frame = LocalFrame(origin: orbit.centre), step = 1.0, side = Int(metres / step) * 2 + 1, corner = Point(-Double(side / 2) * step, -Double(side / 2) * step)
        let low = (0..<side * side).map { ground.ground(at: frame.coordinate(Point(corner.x + Double($0 % side) * step, corner.y + Double($0 / side) * step))) ?? .nan }
        let foot = ground.ground(at: orbit.centre) ?? 0, corners = (0..<40).map { Point(orbit.size * cos(Double($0) * .pi / 20), orbit.size * sin(Double($0) * .pi / 20)) }
        let sides = zip(corners, corners.dropFirst() + corners.prefix(1)).map { a, b in
            Side(a: a, b: b, foot: min(ground.ground(at: frame.coordinate(a)) ?? foot, foot), eave: foot + orbit.height)
        }
        self.init(frame: frame, centre: orbit.centre, within: metres, corner: corner, step: step, side: side, ground: low,
                  top: low.map { _ in foot + orbit.height }, building: sides, isBare: true)
    }

    /// Everything known around some paths: what a survey saw, and the buildings in it and whatever the pilot put on the map drawn flat.
    init(_ ground: ElevationGrid, around centre: Coordinate, within metres: Double, buildings: [Footprint], trees: [Thing]) {
        let relief = ground.isSurveyed ? ground.relief(around: centre, within: metres, cells: metres > 36 ? 2 : 1) : nil
        let frame = LocalFrame(origin: relief?.origin ?? centre), step = relief?.step ?? 1, side = relief?.side ?? Int(metres) * 2 + 1
        let corner = relief?.corner ?? Point(-Double(side / 2), -Double(side / 2))
        func point(_ k: Int) -> Point { Point(corner.x + Double(k % side) * step, corner.y + Double(k / side) * step) }
        let low = relief?.ground ?? (0..<side * side).map { ground.ground(at: frame.coordinate(point($0))) ?? .nan }
        var top = relief?.top ?? low, sides: [Side] = []
        for (corners, height) in buildings.map({ ($0.corners, $0.height) }) + trees.map({ ($0.outline.reversed(), $0.height) }) {
            let around = corners.map(frame.point), feet = corners.compactMap(ground.ground(at:))
            guard around.count > 2, let foot = feet.min(), let eave = feet.max().map({ $0 + height }) else { continue }
            let shape = zip(around, around.dropFirst() + around.prefix(1)).map { Side(a: $0, b: $1, foot: foot, eave: eave) }
            sides += shape
            let west = around.map(\.x).min()!, east = around.map(\.x).max()!, south = around.map(\.y).min()!, north = around.map(\.y).max()!
            for k in top.indices {
                let p = point(k)
                guard (west...east).contains(p.x), (south...north).contains(p.y) else { continue }
                let isInside = shape.reduce(false) { ($1.a.y > p.y) != ($1.b.y > p.y) && p.x < ($1.b.x - $1.a.x) * (p.y - $1.a.y) / ($1.b.y - $1.a.y) + $1.a.x ? !$0 : $0 }
                if isInside { top[k] = max(top[k], eave) }
            }
        }
        self.init(frame: frame, centre: centre, within: metres, corner: corner, step: step, side: side, ground: low, top: top, building: sides, isBare: relief == nil)
    }

    /// `isBare` is for ground with nothing known to stand on it but the building.
    private init(frame: LocalFrame, centre: Coordinate, within metres: Double, corner: Point, step: Double, side: Int, ground: [Double], top: [Double],
                 building: [Side], isBare: Bool = false) {
        (self.frame, self.corner, self.step, self.side, wide) = (frame, corner, step, side, metres)
        let centre = frame.point(centre)
        func point(_ k: Int) -> Point { Point(corner.x + Double(k % side) * step, corner.y + Double(k / side) * step) }
        func isInside(_ p: Point) -> Bool {
            building.reduce(false) { ($1.a.y > p.y) != ($1.b.y > p.y) && p.x < ($1.b.x - $1.a.x) * (p.y - $1.a.y) / ($1.b.y - $1.a.y) + $1.a.x ? !$0 : $0 }
        }
        /// Lit from the north-west. Gone by the edge.
        func shade(_ corners: [Spot], _ base: Double, _ range: Double) -> Double {
            let across = (corners[2] - corners[0]) × (corners[3] - corners[1]), size = (across • across).squareRoot()
            let light = size > 0 ? min(max((across • Spot(x: -0.45, y: 0.45, z: 0.77)) / size, 0), 1) : 1
            let middle = corners[0] + (corners[2] - corners[0]) * 0.5, fade = min(1, (1 - hypot(middle.x - centre.x, middle.y - centre.y) / metres) / 0.3)
            return (base + range * (1 - light)) * fade * fade * (3 - 2 * fade)
        }
        let near = building.map(\.a) + building.map(\.b), low = Point((near.map(\.x).min() ?? 0) - 1.5, (near.map(\.y).min() ?? 0) - 1.5)
        let high = Point((near.map(\.x).max() ?? 0) + 1.5, (near.map(\.y).max() ?? 0) + 1.5)
        /// The wall a place is closest to, for places near enough to matter.
        func wall(_ p: Point) -> (side: Side, spot: Point, away: Double)? {
            guard !building.isEmpty, (low.x...high.x).contains(p.x), (low.y...high.y).contains(p.y) else { return nil }
            return building.map { side in let spot = side.nearest(to: p); return (side, spot, spot.distance(to: p)) }.min { $0.2 < $1.2 }
        }
        let inside = top.indices.map { k in let p = point(k); return (low.x...high.x).contains(p.x) && (low.y...high.y).contains(p.y) && isInside(p) }
        /// The middle one of these heights around a node, so one stray point isn't a spike.
        func middling(_ values: [Double], _ k: Int, where isWanted: (Int) -> Bool) -> Double {
            let near = (-1...1).flatMap { row in (-1...1).map { k + row * side + $0 } }.filter { top.indices.contains($0) && isWanted($0) && !values[$0].isNaN }.map { values[$0] }.sorted()
            return near.isEmpty ? values[k] : near[near.count / 2]
        }
        let isLow = top.indices.map { k in inside[k] || isBare || top[k] - ground[k] <= 1 || (wall(point(k))?.away ?? 9) < 1 }
        /// What is drawn there: the ground under the building and the edge of its roof, or else the highest thing.
        let heights = top.indices.map { isLow[$0] ? middling(ground, $0) { _ in true } : top[$0] }
        var roof: [Int: (corners: [Spot], shade: Double)] = [:], floor: [(corners: [Spot], shade: Double)] = []
        squares = top.indices.map { k -> (corners: [Spot], shade: Double)? in
            guard k % side < side - 1, k / side < side - 1 else { return nil }
            let around = [k, k + 1, k + side + 1, k + side], corners = around.map { Spot(x: point($0).x, y: point($0).y, z: heights[$0]) }
            guard hypot(corners[0].x + step / 2 - centre.x, corners[0].y + step / 2 - centre.y) < metres, !corners.contains(where: \.z.isNaN) else { return nil }
            if around.contains(where: { inside[$0] }) {
                let tiles = around.map { k -> Spot in
                    let wall = wall(point(k)), height = middling(top, k) { inside[$0] }
                    guard !inside[k], let wall else { return Spot(x: point(k).x, y: point(k).y, z: max(height, (wall?.away ?? 9) < 1.5 ? wall!.side.eave : height)) }
                    return Spot(x: wall.spot.x, y: wall.spot.y, z: wall.side.eave)
                }
                if !tiles.contains(where: \.z.isNaN) { roof[k] = (tiles, shade(tiles, 0.16, 0.24)) }
                floor.append((corners, shade(corners, 0.03, 0.12)))
                return nil
            }
            let isTall = around.contains { heights[$0] - ground[$0] > 1 }
            return (corners, isTall ? shade(corners, 0.08, 0.15) : shade(corners, 0.03, 0.12))
        }
        (self.roof, self.floor) = (roof, floor)
        let span = side
        walls = building.flatMap { side -> [(corners: [Spot], outside: Spot, shade: Double)] in
            let whole = [Spot(x: side.a.x, y: side.a.y, z: side.foot), Spot(x: side.b.x, y: side.b.y, z: side.foot), Spot(x: side.b.x, y: side.b.y, z: side.eave), Spot(x: side.a.x, y: side.a.y, z: side.eave)]
            let shade = shade(whole, 0.2, 0.3), way = side.b - side.a, long = way.length, count = max(1, Int((long / step).rounded(.up))), out = Point(way.y, -way.x) * (step * 0.3 / max(long, 0.01))
            return (0..<count).map { piece in
                // A little of each goes under the next, so there is no seam.
                let a = side.a + way * (Double(piece) / Double(count)), b = side.a + way * (min(Double(piece) + 1.08, Double(count)) / Double(count)), middle = (a + b) * 0.5 + out
                func foot(_ p: Point) -> Double {
                    let column = Int(((p.x - corner.x) / step).rounded()), row = Int(((p.y - corner.y) / step).rounded())
                    let k = row * span + column
                    return heights.indices.contains(k) && !heights[k].isNaN ? heights[k] : side.foot
                }
                let corners = [Spot(x: a.x, y: a.y, z: foot(a)), Spot(x: b.x, y: b.y, z: foot(b)), Spot(x: b.x, y: b.y, z: side.eave), Spot(x: a.x, y: a.y, z: side.eave)]
                return (corners, Spot(x: middle.x, y: middle.y, z: side.foot), shade)
            }
        }
        let level = ground.filter { !$0.isNaN }.sorted()
        half = 6
        middle = Spot(x: centre.x, y: centre.y, z: (level.isEmpty ? 0 : level[level.count / 2]) + 4)
    }

    /// Everything from the far side to the near one.
    func draw(_ eye: Eye, _ items: [Item], _ ink: Ink, in size: CGSize, on context: CGContext) {
        let row = (eye.place.y - corner.y) / step, column = (eye.place.x - corner.x) / step, count = side - 1
        // Going away from the eye along rows and then columns, nothing is drawn before something it hides.
        let rows = (0..<count).sorted { abs(Double($0) + 0.5 - row) > abs(Double($1) + 0.5 - row) }
        let columns = (0..<count).sorted { abs(Double($0) + 0.5 - column) > abs(Double($1) + 0.5 - column) }
        var among: [Int: [Item]] = [:], behind: [Item] = [], before: [Item] = []
        let split = eye.depth(middle)
        func add(_ item: Item, at spot: Spot) {
            let x = Int(((spot.x - corner.x) / step).rounded(.down)), y = Int(((spot.y - corner.y) / step).rounded(.down))
            if (0..<count).contains(x), (0..<count).contains(y) { among[y * side + x, default: []].append(item) } else if eye.depth(spot) > split { behind.append(item) } else { before.append(item) }
        }
        for wall in walls {
            // The ones turned away are behind the rest of the building.
            let outward = (wall.corners[1] - wall.corners[0]) × (wall.corners[2] - wall.corners[0])
            if outward • (eye.place - wall.corners[0]) > 0 { add(.face(wall.corners, wall.shade), at: wall.outside) }
        }
        for item in items { add(item, at: item.middle) }
        context.setLineJoin(.round)
        func fill(_ corners: [Spot], _ shade: Double) {
            // Most of what is around the drone is out of the picture.
            guard eye.mightShow(corners[0]) else { return }
            let points = eye.corners(corners)
            guard points.count > 2, points.contains(where: { (-20...size.width + 20).contains($0.x) }) else { return }
            context.beginPath()
            context.addLines(between: points)
            context.closePath()
            let colour = ink.shade(shade)
            context.setFillColor(colour)
            // The edge closes the hairline between squares.
            context.setStrokeColor(colour)
            context.setLineWidth(0.7)
            context.drawPath(using: .fillStroke)
        }
        func draw(_ item: Item) { if case .face(let corners, let shade) = item { fill(corners, shade) } else { self.draw(item, eye, ink, on: context) } }
        behind.forEach(draw)
        for square in floor { fill(square.corners, square.shade) }
        for y in rows {
            for x in columns {
                let k = y * side + x
                if let square = squares[k] { fill(square.corners, square.shade) }
                if let tile = roof[k] { fill(tile.corners, tile.shade) }
                among[k]?.forEach(draw)
            }
        }
        before.forEach(draw)
    }

    private func draw(_ item: Item, _ eye: Eye, _ ink: Ink, on context: CGContext) {
        switch item {
        case .line(let a, let b, let colour, let width, let isDashed):
            guard let from = eye.flat(a), let to = eye.flat(b) else { return }
            context.setStrokeColor(colour)
            context.setLineWidth(width)
            if isDashed { context.setLineDash(phase: 0, lengths: [2, 3]) }
            context.strokeLineSegments(between: [from, to])
            if isDashed { context.setLineDash(phase: 0, lengths: []) }
        case .dot(let spot, let radius, let colour, let edge):
            guard let point = eye.flat(spot) else { return }
            let circle = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(colour)
            context.fillEllipse(in: circle)
            guard let edge else { return }
            context.setStrokeColor(edge)
            context.setLineWidth(1.75)
            context.strokeEllipse(in: circle)
        case .face: break
        }
    }
}

/// The view's own colours, mixed once for each way it can look.
struct Ink {
    let paper, text, faint, accent: CGColor
    private let shades: [CGColor]

    init(_ environment: EnvironmentValues) {
        let paper = Color(nsColor: .windowBackgroundColor).resolve(in: environment), text = Color.primary.resolve(in: environment)
        // Text is a little see-through, which would show wherever two shapes overlap.
        func mixed(_ amount: Double) -> CGColor {
            let part = Float(amount) * text.opacity
            func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * part }
            return Color.Resolved(red: mix(paper.red, text.red), green: mix(paper.green, text.green), blue: mix(paper.blue, text.blue)).cgColor
        }
        (self.paper, self.text, faint, accent) = (paper.cgColor, mixed(1), mixed(0.35), Color.accentColor.resolve(in: environment).cgColor)
        shades = (0...64).map { mixed(Double($0) / 64) }
    }

    func shade(_ amount: Double) -> CGColor { shades[Int((min(max(amount, 0), 1) * 64).rounded())] }
}

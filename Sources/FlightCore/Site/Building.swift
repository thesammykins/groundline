import Foundation

/// The building in the middle of a plan, picked out of a site. In metres east and north of the site's middle, and heights in the site's own.
public struct Building: Sendable {
    public struct Wall: Sendable {
        public let a, b: Point
        /// The ground at its foot, and where the roof starts.
        public let foot, eave: Double
        public var middle: Point { (a + b) * 0.5 }
        public var length: Double { a.distance(to: b) }

        func nearest(to p: Point) -> Point {
            let way = b - a, square = way.x * way.x + way.y * way.y, to = p - a
            return a + way * (square > 0 ? min(max((to.x * way.x + to.y * way.y) / square, 0), 1) : 0)
        }
    }

    /// Anticlockwise.
    public let walls: [Wall]
    /// Its highest point.
    public let top: Double
    /// Which of the site's cells it covers.
    let cells: Set<Int>
    /// The cells around its edge.
    private let edge: [Point]

    /// Nil when there is nothing with a roof within `size` metres of a place.
    init?(at centre: Point, size: Double, in site: SiteModel) {
        let groups = Self.groups(in: site) { site.point($0).distance(to: centre) < size + 2 }
        /// How much of it is inside the circle the pilot drew.
        func inside(_ group: [Int]) -> Int { group.count { site.point($0).distance(to: centre) <= size + 1 } }
        // Six square metres is a chimney or a car.
        let big = groups.filter { $0.count >= 24 }
        guard let main = big.max(by: { inside($0) < inside($1) }), inside(main) >= 24 else { return nil }
        // A detached garage well inside the circle is part of what the pilot wants.
        let kept = big.filter { $0 == main || inside($0) * 10 >= $0.count * 8 }
        // Only one outline can be flown around, so anything else has to be close enough to join up.
        var cells = Set(main)
        for other in kept where other != main {
            let points = other.map(site.point), near = main.map(site.point)
            if points.contains(where: { p in near.contains { $0.distance(to: p) < 2 } }) { cells.formUnion(other) }
        }
        self.init(cells, in: site)
    }

    /// Every building in a site that it shows all the way round.
    static func all(in site: SiteModel) -> [Building] { groups(in: site) { _ in true }.filter { $0.count >= 24 }.compactMap { Building(Set($0), in: site) } }

    /// Cells joined to each other by roof, starting from any that are wanted. A shed or a neighbour across a gap is something else.
    private static func groups(in site: SiteModel, where isWanted: (Int) -> Bool) -> [[Int]] {
        let side = site.side
        var group = [Int32](repeating: -1, count: side * side), groups: [[Int]] = []
        for start in group.indices where site.isBuilding[start] && group[start] < 0 && isWanted(start) {
            var found: [Int] = [], next = [start]
            group[start] = Int32(groups.count)
            while let k = next.popLast() {
                found.append(k)
                for other in [k - 1, k + 1, k - side, k + side] where group.indices.contains(other) && abs(other % side - k % side) < 2 && site.isBuilding[other] && group[other] < 0 {
                    group[other] = Int32(groups.count)
                    next.append(other)
                }
            }
            groups.append(found)
        }
        return groups
    }

    private init?(_ cells: Set<Int>, in site: SiteModel) {
        let side = site.side
        let edge = cells.filter { k in [k - 1, k + 1, k - side, k + side].contains { !cells.contains($0) } }.map(site.point).sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        (self.cells, self.edge) = (cells, edge)
        top = cells.map { Double(site.top[$0]) }.filter { !$0.isNaN }.max() ?? 0

        guard let line = Self.contour(edge, cells, 0.4, site) else { return nil }
        let corners = Self.corners(of: line, within: 0.9)
        guard corners.count > 2 else { return nil }
        let roof = cells.map { (site.point($0), Double(site.top[$0])) }
        walls = zip(corners, corners.dropFirst() + corners.prefix(1)).map { a, b in
            let bare = Wall(a: a, b: b, foot: 0, eave: 0)
            // Just inside the edge of the roof, where a tree leaning over it matters less than the middle of all of them.
            let heights = roof.filter { p, z in let off = bare.nearest(to: p).distance(to: p); return off > 0.4 && off < 1.6 && !z.isNaN }.map(\.1).sorted()
            let feet = (0...4).map { site.ground(at: a + (b - a) * (Double($0) / 4)) ?? 0 }.sorted()
            let foot = feet[2]
            return Wall(a: a, b: b, foot: foot, eave: max(heights.isEmpty ? foot + 3 : heights[heights.count / 3], foot + 2))
        }
    }

    /// How far a place is from its outside, and the nearest spot on it.
    func distance(from p: Point) -> (metres: Double, spot: Point) {
        var best = (metres: Double.infinity, spot: p)
        for spot in edge { let away = spot.distance(to: p); if away < best.metres { best = (away, spot) } }
        return (max(best.metres - SiteModel.cell / 2, 0), best.spot)
    }

    /// A closed line all the way round it at some distance, anticlockwise and about 25 cm from one point to the next.
    func line(_ metres: Double, in site: SiteModel) -> [Point]? { Self.contour(edge, cells, metres, site) }

    /// Follows where the distance from the edge is `metres`, cell by cell.
    private static func contour(_ edge: [Point], _ cells: Set<Int>, _ metres: Double, _ site: SiteModel) -> [Point]? {
        let cell = SiteModel.cell, room = metres + 1.5, side = site.side, wanted = metres + cell / 2
        let low = site.column(edge.map(\.x).min()! - room), high = site.column(edge.map(\.x).max()! + room)
        let bottom = site.column(edge.map(\.y).min()! - room), top = site.column(edge.map(\.y).max()! + room)
        // The line has to be somewhere the survey has seen.
        guard low >= 0, bottom >= 0, high < side, top < side else { return nil }
        let columns = high - low + 1, rows = top - bottom + 1
        let off = (0..<columns * rows).map { k -> Double in
            let at = (bottom + k / columns) * side + low + k % columns, p = site.point(at)
            guard !cells.contains(at) else { return -wanted }
            return (edge.reduce(Double.infinity) { min($0, ($1.x - p.x) * ($1.x - p.x) + ($1.y - p.y) * ($1.y - p.y)) }).squareRoot() - wanted
        }
        // One step of the line crosses each square of four cells, or two where it nearly touches itself.
        struct Side: Hashable { let from, to: Int }
        func cross(_ side: Side) -> Point {
            let t = off[side.from] / (off[side.from] - off[side.to])
            func p(_ k: Int) -> Point { site.point((bottom + k / columns) * site.side + low + k % columns) }
            return p(side.from) + (p(side.to) - p(side.from)) * t
        }
        var next: [Side: Side] = [:]
        for row in 0..<rows - 1 {
            for column in 0..<columns - 1 {
                let k = row * columns + column, ring = [k, k + 1, k + columns + 1, k + columns]
                // Going round the square anticlockwise, the line comes in where it goes from inside to outside, and leaves where it goes back.
                let sides = (0..<4).map { (ring[$0], ring[($0 + 1) % 4]) }
                let outs = sides.filter { off[$0.0] < 0 && off[$0.1] >= 0 }, ins = sides.filter { off[$0.0] >= 0 && off[$0.1] < 0 }
                for (a, b) in zip(outs, outs.count > 1 ? Array(ins.dropFirst() + ins.prefix(1)) : ins) {
                    next[Side(from: min(a.0, a.1), to: max(a.0, a.1))] = Side(from: min(b.0, b.1), to: max(b.0, b.1))
                }
            }
        }
        var lines: [[Point]] = []
        while let start = next.keys.min(by: { ($0.from, $0.to) < ($1.from, $1.to) }) {
            var line: [Point] = [], at = start
            while let to = next.removeValue(forKey: at) {
                line.append(cross(at))
                at = to
            }
            lines.append(line)
        }
        // The outside, not the way round a courtyard.
        guard var line = lines.max(by: { length($0) < length($1) }), line.count > 8 else { return nil }
        if area(line) < 0 { line.reverse() }
        return even(line, every: 0.25)
    }

    static func length(_ line: [Point]) -> Double { zip(line, line.dropFirst() + line.prefix(1)).reduce(0) { $0 + $1.0.distance(to: $1.1) } }
    private static func area(_ line: [Point]) -> Double { zip(line, line.dropFirst() + line.prefix(1)).reduce(0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y } / 2 }

    /// The same closed line with points spread evenly along it.
    static func even(_ line: [Point], every step: Double) -> [Point] {
        let whole = length(line), count = max(3, Int((whole / step).rounded())), gap = whole / Double(count)
        var result: [Point] = [], walked = 0.0
        for (a, b) in zip(line, line.dropFirst() + line.prefix(1)) {
            let way = a.distance(to: b)
            while result.count < count, Double(result.count) * gap < walked + way { result.append(a + (b - a) * ((Double(result.count) * gap - walked) / way)) }
            walked += way
        }
        return result
    }

    /// Where a closed line really turns, leaving out wobbles smaller than `metres`.
    private static func corners(of line: [Point], within metres: Double) -> [Point] {
        func off(_ p: Point, _ a: Point, _ b: Point) -> Double { Wall(a: a, b: b, foot: 0, eave: 0).nearest(to: p).distance(to: p) }
        func split(_ low: Int, _ high: Int) -> [Int] {
            guard high - low > 1, let worst = (low + 1..<high).max(by: { off(line[$0 % line.count], line[low % line.count], line[high % line.count]) < off(line[$1 % line.count], line[low % line.count], line[high % line.count]) }),
                  off(line[worst % line.count], line[low % line.count], line[high % line.count]) > metres else { return [] }
            return split(low, worst) + [worst] + split(worst, high)
        }
        // Start from the two points furthest from each other, which are corners of anything.
        let first = line.indices.max { line[$0].distance(to: line[0]) < line[$1].distance(to: line[0]) }!
        let second = line.indices.max { line[$0].distance(to: line[first]) < line[$1].distance(to: line[first]) }!
        let low = min(first, second), high = max(first, second)
        var corners = ([low] + split(low, high) + [high] + split(high, low + line.count)).map { line[$0 % line.count] }
        // A step in a wall too short to look at by itself goes with the one beside it.
        while corners.count > 4, let short = corners.indices.min(by: { corners[$0].distance(to: corners[($0 + 1) % corners.count]) < corners[$1].distance(to: corners[($1 + 1) % corners.count]) }),
              corners[short].distance(to: corners[(short + 1) % corners.count]) < 1.5 {
            let next = (short + 1) % corners.count
            corners[short] = (corners[short] + corners[next]) * 0.5
            corners.remove(at: next)
        }
        return corners
    }
}

extension SiteModel {
    /// The middle of a cell, in metres from the middle of the site.
    func point(_ cell: Int) -> Point { Point(Double(cell % side - side / 2) * Self.cell, Double(cell / side - side / 2) * Self.cell) }

    /// Which column or row a distance from the middle is in.
    func column(_ metres: Double) -> Int { Int((metres / Self.cell).rounded()) + side / 2 }

    func cell(at p: Point) -> Int? {
        let column = column(p.x), row = self.column(p.y)
        return (0..<side).contains(column) && (0..<side).contains(row) ? row * side + column : nil
    }

    public func ground(at p: Point) -> Double? { cell(at: p).map { Double(ground[$0]) } }

    /// Whether the survey saw anything within 3 m of a place, even bare ground.
    func isKnown(at p: Point) -> Bool { cell(at: p).flatMap(height(of:)) != nil }

    /// Whether anything stands in a cell, or nobody knows because the survey missed it.
    func isTall(_ cell: Int) -> Bool { !(Double(top[cell] - ground[cell]) <= Self.low) }

    /// Whether nothing stands this close to a place, as far as the survey saw.
    func isOpen(at p: Point, _ metres: Double) -> Bool {
        guard isKnown(at: p) else { return false }
        var isOpen = true
        near(p, metres) { cell, _ in if isTall(cell) { isOpen = false } }
        return isOpen
    }

    /// Calls `body` with each cell this close to a place.
    func near(_ p: Point, _ metres: Double, _ body: (_ cell: Int, _ away: Double) -> Void) {
        let cells = 0..<side
        for row in cells.clamped(to: column(p.y - metres)..<column(p.y + metres) + 1) {
            for column in cells.clamped(to: self.column(p.x - metres)..<self.column(p.x + metres) + 1) {
                let away = max(hypot(Double(column - side / 2) * Self.cell - p.x, Double(row - side / 2) * Self.cell - p.y) - Self.cell / 2, 0)
                if away <= metres { body(row * side + column, away) }
            }
        }
    }
}

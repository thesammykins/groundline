import Foundation

/// The zones near a plan, laid out in metres so a route can be held against them.
public struct ZoneCheck: Sendable {
    /// A zone's shape around a place, for asking whether points are in it.
    struct Shape: Sendable {
        private let frame: LocalFrame
        private let lines: [(a: Point, b: Point)]
        private let metres: Double
        private let areas: [[(a: Point, b: Point)]]

        /// With a `site`, only good for points inside it, but then a long coastline costs little.
        init(_ shape: Zone.Shape, in frame: LocalFrame, site: (low: Point, high: Point)? = nil) {
            self.frame = frame
            switch shape {
            case .around(let lines, let metres):
                self.lines = lines.map { line in (frame.point(line[0]), frame.point(line[line.count - 1])) }
                self.metres = metres
                areas = []
            case .areas(let areas):
                lines = []
                metres = 0
                self.areas = areas.map { rings in
                    rings.flatMap { ring in
                        let points = ring.map(frame.point)
                        return zip(points, points.dropFirst() + points.prefix(1)).filter { a, b in
                            // `contains` looks east from a point, so nothing else can be crossed.
                            guard let site else { return true }
                            return max(a.x, b.x) >= site.low.x && max(a.y, b.y) >= site.low.y && min(a.y, b.y) <= site.high.y
                        }.map { (a: $0, b: $1) }
                    }
                }
            }
        }

        func contains(_ place: Coordinate) -> Bool { contains(frame.point(place)) }

        func contains(_ p: Point) -> Bool {
            lines.contains { a, b in
                let along = b - a, length = along.x * along.x + along.y * along.y
                let share = length == 0 ? 0 : min(max(((p.x - a.x) * along.x + (p.y - a.y) * along.y) / length, 0), 1)
                return p.distance(to: a + along * share) <= metres
            } || areas.contains { edges in
                // Every edge crossed on the way out swaps inside and outside, so holes come out right.
                var isInside = false
                for (a, b) in edges where (a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { isInside.toggle() }
                return isInside
            }
        }
    }

    private struct Entry {
        let zone: Zone
        /// Nil when nothing stops this plan there.
        let limit: Double?
        let shape: Shape
    }

    private let entries: [Entry]
    private let frame: LocalFrame
    private let margin: Double

    public init(_ plan: FlightPlan, _ map: ZoneMap?, over elevation: ElevationGrid) {
        frame = LocalFrame(origin: plan.takeOff)
        margin = elevation.source.margin
        let places = [plan.takeOff] + plan.places, points = places.map(frame.point), room = 1_000.0
        let low = Point(points.map(\.x).min()! - room, points.map(\.y).min()! - room), high = Point(points.map(\.x).max()! + room, points.map(\.y).max()! + room)
        entries = (map?.zones(within: room, of: places) ?? []).map { [frame] in
            Entry(zone: $0, limit: $0.limit(for: plan), shape: Shape($0.shape, in: frame, site: (low, high)))
        }
    }

    private func isClosed(_ entry: Entry, _ p: Point, aboveGround: Double, ground: Double) -> Bool {
        guard let limit = entry.limit, aboveGround > max(limit - margin, 0) + 0.05 else { return false }
        return isIn(entry, p, height: ground + aboveGround)
    }

    /// `height` is above the sea, as a restricted area's floor is.
    private func isIn(_ entry: Entry, _ p: Point, height: Double) -> Bool { height > entry.zone.floor - margin && entry.shape.contains(p) }

    /// Whether a drone this far above the ground here is somewhere it can't be.
    public func isClosed(_ place: Coordinate, aboveGround: Double, ground: Double) -> Bool {
        !entries.isEmpty && entries.contains { isClosed($0, frame.point(place), aboveGround: aboveGround, ground: ground) }
    }

    /// Whether somewhere is in one of these zones, or closer than this to it. `ids` is nil for every zone this plan can't enter at all.
    func isNear(_ place: Coordinate, _ metres: Double, to ids: Set<Zone.ID>? = nil) -> Bool {
        let p = frame.point(place), wanted = entries.filter { ids?.contains($0.zone.id) ?? ($0.limit == 0 && $0.zone.floor == 0) }
        guard !wanted.isEmpty else { return false }
        return ([p] + (0..<(metres > 0 ? 8 : 0)).map { p + Point(0, metres).rotated(clockwise: Double($0) * 45) }).contains { p in wanted.contains { $0.shape.contains(p) } }
    }

    /// How high above the ground a drone may be here, and the zone that says so when it is less than the ceiling.
    /// Zones it can't be in at all don't count.
    func limit(at p: Point, under ceiling: Double) -> (metres: Double, zone: Zone?) {
        entries.reduce((ceiling, nil)) { lowest, entry in
            guard let limit = entry.limit, limit > 0, limit < lowest.metres, entry.shape.contains(p) else { return lowest }
            return (limit, entry.zone)
        }
    }

    /// The straight line home that goes furthest over a limit, and the lowest any of them gets above the ground, with Return Height
    /// set once for all the flights.
    func waysHome(of flights: [Flight], over elevation: ElevationGrid, under ceiling: Double) -> (worst: WayHome?, lowest: Double) {
        guard let home = elevation.ground(at: frame.origin) else { return (nil, .infinity) }
        let returnHeight = flights.map(\.check.returnHeight).max() ?? 0
        var worst: WayHome?, lowest = Double.infinity
        for waypoint in flights.flatMap(\.waypoints) {
            // DJI flies home at the set height, or at the current height when that is greater.
            let from = frame.point(waypoint.place), height = max(returnHeight, waypoint.height) + home, steps = max(1, Int(from.length / 5))
            for step in 0...steps {
                let p = from * (Double(step) / Double(steps))
                guard let ground = elevation.ground(at: frame.coordinate(p)) else { continue }
                let limit = limit(at: p, under: ceiling)
                lowest = min(lowest, height - ground)
                if height - ground - limit.metres > worst?.over ?? -.infinity {
                    worst = WayHome(start: waypoint.place, aboveGround: height - ground, limit: limit.metres, zone: limit.zone)
                }
            }
        }
        return (worst, lowest)
    }

    /// What a flight goes into that it can't, the strictest first, and every zone it passes through at all.
    func hold(_ flight: Flight, over elevation: ElevationGrid) -> (issues: [FlightIssue], zones: Set<Zone.ID>) {
        guard !entries.isEmpty, let home = elevation.ground(at: frame.origin) else { return ([], []) }
        var broken = Array(repeating: 0, count: entries.count), zones: Set<Zone.ID> = [], samples = 0
        for (from, to) in zip(flight.waypoints, flight.waypoints.dropFirst()) {
            let a = frame.point(from.place), b = frame.point(to.place), steps = max(1, Int((a.distance(to: b) / 2).rounded(.up)))
            for step in 0...steps {
                let t = Double(step) / Double(steps), p = a + (b - a) * t
                guard let ground = elevation.ground(at: frame.coordinate(p)) else { continue }
                samples += 1
                let aboveGround = from.height + (to.height - from.height) * t + home - ground
                for (index, entry) in entries.enumerated() {
                    if isClosed(entry, p, aboveGround: aboveGround, ground: ground) {
                        broken[index] += 1
                        zones.insert(entry.zone.id)
                    } else if !zones.contains(entry.zone.id), isIn(entry, p, height: ground + aboveGround) {
                        zones.insert(entry.zone.id)
                    }
                }
            }
        }
        let issues = entries.indices.filter { broken[$0] > 0 }.map { (entry: entries[$0], isWhole: Double(broken[$0]) > Double(samples) * 0.98) }
            .sorted { ($0.entry.limit!, $0.isWhole ? 0 : 1) < ($1.entry.limit!, $1.isWhole ? 0 : 1) }
        return (issues.map { .inZone($0.entry.zone, limit: $0.entry.limit!, isWhole: $0.isWhole) }, zones)
    }
}

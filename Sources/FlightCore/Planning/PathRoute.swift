import Foundation

/// Paths the pilot lays out around whatever is there, flown one after another. Each has its own distance, height, speed and aim.
public struct PathRoute: Sendable, Codable, Equatable {
    public var paths: [Path]
    public var lens: Lens.ID
    public var capture: Capture

    public init(paths: [Path], lens: Lens.ID, capture: Capture = .video) {
        self.paths = paths
        self.lens = lens
        self.capture = capture
    }

    public struct Path: Sendable, Codable, Equatable {
        public enum Kind: String, Sendable, Codable {
            case buildings, wall, ring, points
        }

        /// Where the camera looks.
        public enum Aim: Sendable, Codable, Equatable {
            /// Straight in at the nearest wall of its buildings.
            case walls
            case spot(Target)
            /// The way the drone is going.
            case ahead
        }

        public let kind: Kind
        /// From what it goes round or along, in metres. Points are each where they were put.
        public var out: Double
        /// Above the ground below it, in metres.
        public var up: Double
        /// In metres a second.
        public var speed: Double
        public var aim: Aim
        public internal(set) var spots: [Spot]
        /// What it goes round, or for the others the ones it can look at. Along a wall it is only that wall.
        public var buildings: [Footprint]

        public var isClosed: Bool { kind == .buildings || kind == .ring }

        public static let outs = 3.0...90, ups = 5.0...60, speeds = 1.0...8
    }

    /// Something to look at.
    public struct Target: Sendable, Codable, Equatable {
        public var place: Coordinate
        /// Above the ground there, in metres.
        public var height: Double

        public init(place: Coordinate, height: Double) {
            self.place = place
            self.height = height
        }
    }

    /// Somewhere the drone goes through.
    public struct Spot: Sendable, Codable, Equatable {
        /// The part of what the path goes round that this is out from.
        fileprivate var base: Coordinate
        /// Which way out. Nil for a point that is out from nothing.
        fileprivate var bearing: Double?
        /// How far the pilot moved it, in metres.
        fileprivate var east = 0.0, north = 0.0
        /// How much higher than the path it is, in metres.
        public fileprivate(set) var rise = 0.0
        /// What it looks at, when that isn't what the path does.
        public fileprivate(set) var aim: Target?

        fileprivate init(_ base: Coordinate, _ bearing: Double?) { (self.base, self.bearing) = (base, bearing) }
    }

    /// Keeps a damaged or hand-written file from being planned.
    var isValid: Bool {
        !paths.isEmpty && paths.count <= 40 && paths.allSatisfy { path in
            path.spots.count > 1 && path.spots.count <= FlightCheck.waypointLimit && (0...Path.outs.upperBound).contains(path.out) && Path.ups.contains(path.up) && Path.speeds.contains(path.speed)
                && path.buildings.allSatisfy { $0.corners.count > 1 } && (path.aim != .walls || !path.buildings.isEmpty)
        }
    }
}

/// A building from above.
public struct Footprint: Sendable, Codable, Equatable {
    /// Anticlockwise.
    public let corners: [Coordinate]
    /// From the ground to where its roof starts, in metres.
    public let height: Double

    /// Half way up its walls, or a person's height on a low one.
    var aim: Double { max(height / 2, 1.5) }

    /// How far a place is from it, and the nearest spot on its edge. Nothing inside it.
    public func nearest(to place: Coordinate) -> (away: Double, spot: Coordinate) {
        let frame = LocalFrame(origin: place), here = Point(0, 0), points = corners.map(frame.point)
        let spots = sides(points).map { here.nearest(on: $0, $1) }, spot = spots.min { $0.length < $1.length } ?? here
        return (contains(place) ? 0 : spot.length, frame.coordinate(spot))
    }

    public func contains(_ place: Coordinate) -> Bool {
        let points = corners.map(LocalFrame(origin: place).point)
        return points.count > 2 && sides(points).reduce(false) { inside, side in
            let (a, b) = side
            return (a.y > 0) != (b.y > 0) && a.x - (b.x - a.x) * a.y / (b.y - a.y) > 0 ? !inside : inside
        }
    }

    private func sides(_ points: [Point]) -> [(Point, Point)] { points.count > 2 ? Array(zip(points, points.dropFirst() + points.prefix(1))) : Array(zip(points, points.dropFirst())) }
}

// MARK: New ones

extension PathRoute.Path {
    private init(_ kind: Kind, out: Double, up: Double, speed: Double, aim: Aim, spots: [PathRoute.Spot], buildings: [Footprint]) {
        (self.kind, self.out, self.up, self.speed, self.aim, self.spots, self.buildings) = (kind, out, up, speed, aim, spots, buildings)
    }

    /// Round some buildings, all of them at once. Nil without any.
    public static func round(_ buildings: [Footprint]) -> PathRoute.Path? {
        guard let first = buildings.first?.corners.first else { return nil }
        let frame = LocalFrame(origin: first), hull = hull(of: buildings.flatMap(\.corners).map(frame.point))
        guard hull.count > 2 else { return nil }
        var spots: [PathRoute.Spot] = []
        for (index, corner) in hull.enumerated() {
            let last = hull[(index + hull.count - 1) % hull.count], next = hull[(index + 1) % hull.count]
            func out(_ a: Point, _ b: Point) -> Point { let way = (b - a) * (1 / max(a.distance(to: b), 0.01)); return Point(way.y, -way.x) }
            let before = out(last, corner), after = out(corner, next)
            // Round a sharp corner in two, one straight out from each wall.
            let ways = before.x * after.x + before.y * after.y < 0.64 ? [before, after] : [before + after]
            spots += ways.map { PathRoute.Spot(frame.coordinate(corner), Point(0, 0).bearing(to: $0)) }
            if corner.distance(to: next) > 18 { spots.append(PathRoute.Spot(frame.coordinate((corner + next) * 0.5), Point(0, 0).bearing(to: after))) }
        }
        return PathRoute.Path(.buildings, out: 12, up: 10, speed: 3, aim: .walls, spots: spots, buildings: buildings)
    }

    /// Along one wall of a building, from the outside.
    public static func along(_ wall: Int, of building: Footprint) -> PathRoute.Path? {
        guard building.corners.indices.contains(wall), building.corners.count > 2 else { return nil }
        let frame = LocalFrame(origin: building.corners[wall]), a = Point(0, 0), b = frame.point(building.corners[(wall + 1) % building.corners.count]), length = b.length
        guard length > 1 else { return nil }
        let way = b * (1 / length), out = Point(0, 0).bearing(to: Point(way.y, -way.x)), past = 5.0
        let places = [a - way * past] + (length > 14 ? [b * 0.5] : []) + [b + way * past]
        return PathRoute.Path(.wall, out: 8, up: 5, speed: 2, aim: .walls, spots: places.map { PathRoute.Spot(frame.coordinate($0), out) },
                              buildings: [Footprint(corners: [frame.coordinate(a), frame.coordinate(b)], height: building.height)])
    }

    public static func ring(around place: Coordinate, near buildings: [Footprint]) -> PathRoute.Path {
        PathRoute.Path(.ring, out: 14, up: 14, speed: 3, aim: .spot(.init(place: place, height: 1.5)), spots: (0..<12).map { PathRoute.Spot(place, Double($0) * 30) }, buildings: buildings)
    }

    /// Nil with fewer than two.
    public static func points(_ places: [Coordinate], near buildings: [Footprint]) -> PathRoute.Path? {
        var kept: [Coordinate] = []
        // DJI Fly may refuse two waypoints in the same place.
        for place in places where kept.last.map({ LocalFrame(origin: $0).point(place).length > 1 }) != false { kept.append(place) }
        guard kept.count > 1 else { return nil }
        return PathRoute.Path(.points, out: 0, up: 8, speed: 2, aim: buildings.isEmpty ? .ahead : .walls, spots: kept.map { PathRoute.Spot($0, nil) }, buildings: buildings)
    }

    /// The corners of the smallest shape without a dent that has them all inside, anticlockwise.
    static func hull(of points: [Point]) -> [Point] {
        let sorted = Set(points).sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        func half(_ points: [Point]) -> [Point] {
            var line: [Point] = []
            for p in points {
                while line.count > 1, case let (a, b) = (line[line.count - 2], line[line.count - 1]), (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) <= 1e-6 { line.removeLast() }
                line.append(p)
            }
            return line.dropLast()
        }
        return half(sorted) + half(sorted.reversed())
    }
}

// MARK: Changing them

extension PathRoute.Path {
    public func place(of spot: Int) -> Coordinate {
        let frame = LocalFrame(origin: spots[spot].base), way = spots[spot].bearing.map { Point(0, out).rotated(clockwise: $0) } ?? Point(0, 0)
        return frame.coordinate(way + Point(spots[spot].east, spots[spot].north))
    }

    /// The way through all its points, for one that isn't flown yet.
    public var line: [Coordinate] {
        let frame = LocalFrame(origin: place(of: 0))
        var points = spots.indices.map { frame.point(place(of: $0)) }
        if isClosed { points = [points[points.count - 1]] + points + points.prefix(2) }
        return (isClosed ? 1..<points.count - 2 : 0..<points.count - 1).flatMap { FlownCurve.points(points, from: $0, every: 1) }.map(frame.coordinate)
    }

    /// Which way is out from what it goes round, between a point and the next. Nil when that is out from nothing.
    public func outward(after spot: Int) -> Point? {
        let ways = [spot, (spot + 1) % spots.count].compactMap { spots[$0].bearing }.map { Point(0, 1).rotated(clockwise: $0) }, way = ways.reduce(Point(0, 0), +)
        return way.length > 0.01 ? way * (1 / way.length) : nil
    }

    /// Above the ground below it, in metres.
    public func up(of spot: Int) -> Double { max(up + spots[spot].rise, Self.ups.lowerBound) }

    public mutating func move(_ spot: Int, to place: Coordinate) {
        let way = LocalFrame(origin: self.place(of: spot)).point(place)
        (spots[spot].east, spots[spot].north) = (spots[spot].east + way.x, spots[spot].north + way.y)
    }

    /// Moves all of it, with what it looks at when that is a spot of its own.
    public mutating func move(east: Double, north: Double) {
        for index in spots.indices { (spots[index].east, spots[index].north) = (spots[index].east + east, spots[index].north + north) }
        if kind == .ring, case .spot(var target) = aim {
            target.place = LocalFrame(origin: target.place).coordinate(Point(east, north))
            aim = .spot(target)
        }
    }

    public mutating func setUp(_ metres: Double, of spot: Int) { spots[spot].rise = min(max(metres, Self.ups.lowerBound), 120) - up }

    /// Nil has it look where the path does.
    public mutating func setAim(_ aim: PathRoute.Target?, of spot: Int) { spots[spot].aim = aim }

    /// Has every point look where the path does.
    public mutating func setAim(_ aim: Aim) {
        self.aim = aim
        for index in spots.indices { spots[index].aim = nil }
    }

    /// Adds a point somewhere after another, which then moves in and out with its neighbours.
    public mutating func add(after spot: Int, at place: Coordinate, up: Double) {
        let next = (spot + 1) % spots.count
        var new = PathRoute.Spot(place, nil)
        if let a = spots[spot].bearing, let b = spots[next].bearing {
            let way = Point(0, 1).rotated(clockwise: a) + Point(0, 1).rotated(clockwise: b), bearing = way.length > 0.01 ? Point(0, 0).bearing(to: way) : a
            new = PathRoute.Spot(LocalFrame(origin: place).coordinate(Point(0, -out).rotated(clockwise: bearing)), bearing)
        }
        new.rise = up - self.up
        spots.insert(new, at: spot + 1)
    }

    public mutating func remove(_ spot: Int) { if spots.count > 2 { spots.remove(at: spot) } }

    /// Where a point looks from this high, the ground being level. Nil for one that looks ahead.
    public func target(from place: Coordinate, of spot: Int? = nil) -> PathRoute.Target? {
        if let spot, let own = spots[spot].aim { return own }
        switch aim {
        case .spot(let target): return target
        case .ahead: return nil
        case .walls:
            // Going round several, the gaps between them are walls too.
            if kind == .buildings, buildings.count > 1 {
                let frame = LocalFrame(origin: place), hull = Self.hull(of: buildings.flatMap(\.corners).map(frame.point))
                let whole = Footprint(corners: hull.map(frame.coordinate), height: buildings.map(\.height).min() ?? 0)
                return PathRoute.Target(place: whole.nearest(to: place).spot, height: whole.aim)
            }
            return buildings.map { (near: $0.nearest(to: place), aim: $0.aim) }.min { $0.near.away < $1.near.away }.map { PathRoute.Target(place: $0.near.spot, height: $0.aim) }
        }
    }

    /// What it goes round or along: "2 Buildings" or "South Wall".
    public var name: String {
        switch kind {
        case .buildings: return buildings.count == 1 ? "Building" : "\(buildings.count) Buildings"
        case .ring: return "Ring"
        case .points: return "Points"
        case .wall:
            let sides = ["North", "North-east", "East", "South-east", "South", "South-west", "West", "North-west"]
            return spots.first?.bearing.map { sides[Int(($0 / 45).rounded()) % 8] + " Wall" } ?? "Wall"
        }
    }
}

// MARK: Flying them

extension PathRoute {
    /// Tilts a camera can take, whatever it looks at. Any higher and it would mostly see sky.
    private static let tilts = -90.0...20
    /// How much of a photo the next one sees again.
    private static let overlap = 0.8

    /// One chunk for each path, from wherever in it is nearest the end of the last.
    func stations(camera: Camera, site: Site) throws(PlanError) -> [[Station]] {
        guard isValid else { throw .invalid("These paths have a distance, height or speed that Groundline cannot fly") }
        var chunks: [[Station]] = [], last = Point(0, 0)
        for (index, path) in paths.enumerated() {
            var order = Array(path.spots.indices)
            let points = order.map { site.frame.point(path.place(of: $0)) }
            if path.isClosed {
                let first = order.min { points[$0].distance(to: last) < points[$1].distance(to: last) }!
                order = Array(order[first...] + order[...first])
            } else if points[points.count - 1].distance(to: last) < points[0].distance(to: last) { order.reverse() }

            let hasOwnAims = path.spots.contains { $0.aim != nil }
            var stations: [Station] = []
            for (k, spot) in order.enumerated() {
                let point = points[spot], up = path.up(of: spot)
                guard let rise = site.rise(point) else { throw .terrain("A path leaves the ground data") }
                var station = Station(point: point, aboveGround: up, tilt: -atan2(4, 20) * 180 / .pi, facing: .path, stops: false, speed: path.speed, pass: index, isLevel: true, isHeld: true, spot: spot)
                if let target = path.target(from: site.frame.coordinate(point), of: spot) {
                    let at = site.frame.point(target.place), reach = max(point.distance(to: at), 0.5)
                    guard let ground = site.rise(at) else { throw .terrain("A path looks at somewhere outside the ground data") }
                    station.reach = reach
                    station.tilt = min(max(-atan2(rise + up - ground - target.height, reach) * 180 / .pi, Self.tilts.lowerBound), Self.tilts.upperBound)
                    // A spot stays in the middle all the way between two points. Anything else turns a little at a time.
                    station.facing = if case .spot = path.aim, !hasOwnAims { .place(target.place, height: ground + target.height) } else { .bearing(point.bearing(to: at)) }
                } else if hasOwnAims {
                    let near = order[k + 1 < order.count ? k + 1 : k - 1]
                    station.facing = .bearing(k + 1 < order.count ? point.bearing(to: points[near]) : points[near].bearing(to: point))
                }
                stations.append(station)
            }
            // The timer and the recording run by themselves.
            if capture == .photos { stations = Self.photographed(stations, path, camera: camera, site: site) }
            chunks.append(stations)
            last = stations[stations.count - 1].point
        }
        return chunks
    }

    /// The same with a photo at every point, and more between them wherever they are further apart than a photo sees.
    private static func photographed(_ stations: [Station], _ path: Path, camera: Camera, site: Site) -> [Station] {
        let route = stations.map { SIMD3($0.point.x, $0.point.y, site.up($0)) }
        var result: [Station] = []
        for i in stations.indices {
            var here = stations[i]
            here.action = .photo
            result.append(here)
            guard i + 1 < stations.count else { break }
            let next = stations[i + 1], distance = [here, next].map { ($0.reach ?? 20) / cos($0.tilt * .pi / 180) }.min()!
            let curve = FlownCurve.points(route, from: i, every: 0.25), length = zip(curve, curve.dropFirst()).reduce(0) { let way = $1.1 - $1.0; return $0 + (way * way).sum().squareRoot() }
            let gap = max(2 * camera.across * distance * (1 - overlap), camera.pace * Site.slowest), count = max(1, Int((length / gap).rounded(.up)))
            for step in 1..<max(count, 1) {
                let t = Double(step) / Double(count), at = curve[min(Int(t * Double(curve.count - 1)), curve.count - 1)], point = Point(at.x, at.y)
                var new = here
                (new.point, new.up) = (point, at.z)
                new.aboveGround = at.z - (site.rise(point) ?? 0)
                new.tilt = here.tilt + (next.tilt - here.tilt) * t
                if case .bearing(let a) = here.facing, case .bearing(let b) = next.facing {
                    let turn = (b - a + 540).truncatingRemainder(dividingBy: 360) - 180
                    new.facing = .bearing((a + turn * t + 360).truncatingRemainder(dividingBy: 360))
                }
                result.append(new)
            }
        }
        return result
    }
}

extension Site {
    /// Between two paths, in metres a second.
    private static let joinSpeed = 5.0

    /// One path after another, going over whatever is between them.
    func joined(_ paths: ArraySlice<[Station]>) -> [Station] {
        var route = paths.first ?? []
        for path in paths.dropFirst() {
            guard let from = route.last, let to = path.first else { continue }
            route[route.count - 1].speed = Self.joinSpeed
            route += way(from: from, before: route.dropLast().last, to: to, after: path.dropFirst().first)
            route += path
        }
        return route
    }

    /// What it takes to get from the end of one path to the start of the next. Nothing when the straight way is clear.
    private func way(from a: Station, before: Station?, to b: Station, after: Station?) -> [Station] {
        let length = a.point.distance(to: b.point)
        // Half of a path that was too long for one flight.
        guard length > 0.5 else { return [] }
        func place(_ station: Station) -> SIMD3<Double> { SIMD3(station.point.x, station.point.y, up(station)) }
        func lift(_ stations: [Station]) -> Double {
            guard let obstacles else { return 0 }
            let all = [before, a].compactMap(\.self) + stations + [b, after].compactMap(\.self), route = all.map(place), first = before == nil ? 0 : 1
            return (first...first + stations.count).flatMap { i -> [SIMD3<Double>] in
                let steps = max(1, Int(all[i].point.distance(to: all[i + 1].point) * 2)), way = route[i + 1] - route[i]
                return (0...steps).map { route[i] + way * (Double($0) / Double(steps)) } + FlownCurve.points(route, from: i, every: 0.5)
            }.compactMap { obstacles.nearest(to: Point($0.x, $0.y), up: $0.z)?.lift }.max() ?? 0
        }
        let isKnown = elevation.isSurveyed
        // Without a survey nobody knows what stands on a long way.
        if isKnown || length < 10, lift([]) < 0.05 { return [] }
        let ends = [clearSide(of: a), clearSide(of: b)], count = max(1, Int(length / 2))
        let rises = (0...count).compactMap { rise(ends[0] + (ends[1] - ends[0]) * (Double($0) / Double(count))) }
        var top = max(up(a), up(b), (rises.max() ?? 0) + (isKnown ? CloseUps.overGround : heights.lowerBound))
        if let obstacles { top = max(top, (0...count).compactMap { obstacles.lowest(at: ends[0] + (ends[1] - ends[0]) * (Double($0) / Double(count))) }.max() ?? top) }
        func over() -> [Station] {
            zip(ends, [a, b]).map { point, station in
                Station(point: point, aboveGround: top - (rise(point) ?? 0), up: top, tilt: station.tilt, facing: b.facing, stops: false, speed: Self.joinSpeed, isLevel: true, isJoin: true)
            }
        }
        var best = (short: lift(over()), top: top)
        for _ in 0..<8 where best.short > 0.05 {
            top = best.top + best.short + 0.1
            let short = lift(over())
            // A path that starts or ends too close to something stays that way however high the drone goes between them.
            guard short < best.short - 0.01 else { break }
            best = (short, top)
        }
        top = best.top
        return over()
    }

    /// Where to go up from a path or come down to it, a little to one side: the way with the most room.
    func clearSide(of station: Station) -> Point {
        let sides = (0..<8).map { station.point + Point(0, Self.beside).rotated(clockwise: Double($0) * 45) }.filter { $0.length > 0.5 }
        guard let obstacles else { return sides[0] }
        func low(_ side: Point) -> Double { (0...4).compactMap { obstacles.lowest(at: station.point + (side - station.point) * (Double($0) / 4)) }.max() ?? -.infinity }
        return sides.min { low($0) < low($1) }!
    }
}

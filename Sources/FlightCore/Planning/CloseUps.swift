import Foundation

/// Photos from close to a building's walls and then along the edges of its roof, as well as the rings around it.
/// Only flown where a `SiteModel` says what stands nearby.
public struct CloseUps: Sendable, Equatable {
    /// From the walls, in metres.
    public var distance: Double
    /// How much higher to fly all the way round, in metres. Enough of it clears the trees without climbing over each.
    public var higher: Double
    /// Points moved, added or taken out by hand, in the order they are flown where more than one was added in the same place.
    public internal(set) var edits: [PointEdit]
    /// How far the pilot moved the overhead picture to line it up, in metres east and north. Nil lines it up by its roofs.
    public var photoShift: SIMD2<Double>?
    /// The middles of walls to leave out, because another survey can number them differently.
    public var leftOut: [Coordinate]

    public static let distances = 5.0...12
    /// The same for a drone beside this. A roof can stick out 0.6 m past the walls, and it has to keep clear of that too.
    public static func distances(_ aircraft: Aircraft, beside site: SiteModel) -> ClosedRange<Double> {
        (aircraft.clearance(from: site).metres + 0.6 - 0.001).rounded(.up)...distances.upperBound
    }
    public static let highers = 0.0...20

    public init(distance: Double = 8, higher: Double = 0, edits: [PointEdit] = [], leftOut: [Coordinate] = []) {
        (self.distance, self.higher, self.edits, self.leftOut) = (distance, higher, edits, leftOut)
    }

    /// Keeps a damaged or hand-written file from being planned.
    var isValid: Bool { Self.distances.contains(distance) && Self.highers.contains(higher) && edits.allSatisfy(\.isValid) }
}

/// Once around a building, or as much of it as is not left out.
public struct CloseUpPass: Sendable {
    public enum Kind: Sendable, Codable, Hashable {
        /// A tall building needs more than one, from the lowest up.
        case walls(row: Int)
        case roof
    }

    /// Somewhere the drone takes a photo, or flies past a wall that is left out.
    public struct Spot: Sendable {
        /// Metres from the middle of the site.
        public internal(set) var point: Point
        /// These three are above the survey's own zero. `lowest` is as low as what stands nearby allows.
        public internal(set) var height, lowest: Double
        public internal(set) var ground: Double
        /// The wall it faces.
        public let wall: Int
        public internal(set) var bearing: Double
        public internal(set) var tilt: Double
        public internal(set) var takesPhoto: Bool
        /// Higher than asked for, to clear something.
        public internal(set) var isRaised = false
        /// Height of what the middle of its photo shows, and how far away that is on the level.
        let aim: Double
        var reach: Double
        /// Whether this is where the pass started, flown again to close the circle.
        var isClosing = false
        /// Where it was before the pilot changed anything.
        var original: (point: Point, aboveGround: Double)?
        /// The planned points it is between, or that it is one of. The pilot can have taken either out.
        var leg: (from: Point, to: Point)?
        public internal(set) var isAdded = false
        /// Which of the edits changed it.
        var edit: Int?
        /// Changed by hand, or next to one that was taken out, so only the pilot moves it.
        var isHeld = false

        /// Whether the pilot changed anything about it, or added it.
        public var isChanged: Bool { edit != nil }
        /// Where the plan had it, or where the pilot added it, and how high above the ground.
        public var planned: (point: Point, aboveGround: Double) { original ?? (point, aboveGround) }
        /// Metres above the ground below it, and the least it may be.
        public var aboveGround: Double { height - ground }
        public var lowestAboveGround: Double { lowest - ground }
    }

    public let kind: Kind
    public internal(set) var spots: [Spot]
}

extension Orbit {
    /// The close-ups this asks for. Says why when there can't be any.
    func closeUpRoute(_ wanted: CloseUps, from takeOff: Coordinate, over elevation: ElevationGrid, aircraft: Aircraft, camera: Camera) throws(PlanError) -> CloseUpRoute {
        guard let model = elevation.site else { throw .terrain("Close-ups need footage of the rings or LiDAR, to know what stands around the building") }
        let frame = LocalFrame(origin: model.origin)
        guard elevation.isSurveyed else {
            throw .terrain(model.isFootage && model.isKnown(at: frame.point(takeOff)) ? "These rings go further out than the footage does. Use the rings it was taken on, or add LiDAR."
                : "The \(model.name) doesn’t reach everywhere this plan goes. Take off closer to the building.")
        }
        guard let building = Building(at: frame.point(centre), size: size, in: model) else {
            throw .terrain(model.isFootage || model.isBuilding.contains(true) ? "The \(model.name) shows no building inside this circle. Move the circle onto it." : "This LiDAR doesn’t say what is a building. Get a newer survey.")
        }
        return try wanted.route(around: building, in: model, from: frame.point(takeOff), keeping: aircraft.clearance(from: model), camera: camera, capture: capture)
    }
}

extension CloseUpRoute {
    /// One chunk for each pass. They are numbered on from the rings.
    func stations(_ wanted: CloseUps, numberedFrom first: Int, camera: Camera, capture: Capture, site: Site) -> [[Station]] {
        let speed = PassShape.speed(capture, spacing: wanted.spacing(camera), pixel: camera.pixel(from: wanted.distance), camera: camera)
        return passes.enumerated().map { index, pass in
            var stations = pass.spots.map { spot in
                Station(point: site.frame.point(frame.coordinate(spot.point)), aboveGround: spot.height - spot.ground, up: spot.height - home, tilt: spot.tilt,
                        facing: .bearing(spot.bearing), action: capture == .photos && spot.takesPhoto ? .photo : nil, stops: false, speed: speed,
                        pass: first + index, isLevel: true, isClose: true, isHeld: spot.isHeld, reach: spot.reach)
            }
            // Two photos the pilot put closer together than the slowest flying allows need a wait between them.
            let photos = stations.indices.filter { stations[$0].action == .photo }
            for (a, b) in zip(photos, photos.dropFirst()) {
                let length = (a..<b).reduce(0) { $0 + stations[$1].point.distance(to: stations[$1 + 1].point) }
                if length < camera.pace * Site.slowest - 0.05 { stations[a].stops = true }
            }
            return stations
        }
    }

    /// Takes on the heights it ended up with in these flights, and where they are too close to something.
    mutating func settle(as flights: [Flight]) {
        var places = passes.indices.flatMap { pass in passes[pass].spots.indices.map { (pass, $0) } }[...], next = 0
        tight = []
        for flight in flights {
            var spots: [Int: Int] = [:]
            for (index, waypoint) in flight.waypoints.enumerated() where waypoint.isClose {
                guard let (pass, i) = places.popFirst() else { break }
                (passes[pass].spots[i].height, passes[pass].spots[i].tilt) = (waypoint.height + home, waypoint.tilt)
                spots[index] = next
                next += 1
            }
            for near in flight.check.tooClose where spots[near.waypoint] != nil || spots[near.waypoint + 1] != nil {
                tight.append(Tight(from: spots[near.waypoint], to: spots[near.waypoint + 1], away: near.away, height: near.height, limit: near.limit,
                                   kind: near.kind, point: frame.point(near.place), needed: near.needed + home))
            }
        }
    }
}

/// All the close-ups of a building, one pass after another.
public struct CloseUpRoute: Sendable {
    public let building: Building
    public internal(set) var passes: [CloseUpPass]
    /// The middle of the site, which places are measured from.
    public let frame: LocalFrame
    /// The ground at take-off, above the survey's own zero.
    public let home: Double
    /// From the walls, in metres.
    let distance: Double
    /// Which of the building's walls the pilot left out.
    public let leftOut: Set<Int>
    /// Whether what stands around it is known from footage, which has no wires in it.
    public let isFromFootage: Bool
    /// Tangents of half of what the camera sees each way, and what one of its pixels covers of a wall, in metres.
    public let across, along, pixel: Double
    /// Where it comes closer to something than it should.
    public private(set) var tight: [Tight] = []

    /// Somewhere between two spots, counted along all the passes. One of them is nil on the way there or back.
    public struct Tight: Sendable {
        public let from, to: Int?
        /// How far it is from something, how tall that is, and how far the drone should keep from it.
        public let away, height, limit: Double
        public let kind: Obstacle
        /// Where, and how high above the survey's own zero the drone would have to be there.
        public let point: Point
        let needed: Double
    }

    public var photos: Int { passes.reduce(0) { $0 + $1.spots.count(where: \.takesPhoto) } }

    /// How many times it has to rise to clear something.
    public var climbs: Int {
        passes.reduce(0) { count, pass in
            let raised = pass.spots.map(\.isRaised), isLoop = pass.spots[0].point.distance(to: pass.spots[raised.count - 1].point) < 5
            // One that goes on past where the pass starts is still one.
            return count + raised.indices.count { raised[$0] && !($0 > 0 ? raised[$0 - 1] : isLoop && raised[raised.count - 1]) }
        }
    }
}

extension CloseUps {
    /// Leaves a wall out, or puts it back.
    public mutating func toggle(wall: Int, in route: CloseUpRoute) {
        leftOut.removeAll { Self.wall(at: route.frame.point($0), of: route.building) == wall }
        if !route.leftOut.contains(wall) { leftOut.append(route.frame.coordinate(route.building.walls[wall].middle)) }
    }

    private static func wall(at place: Point, of building: Building) -> Int {
        building.walls.indices.min { building.walls[$0].middle.distance(to: place) < building.walls[$1].middle.distance(to: place) }!
    }
}

extension CloseUps {
    /// Metres to keep above bare ground.
    static let overGround = 5.0
    /// The steepest way up to clear something, in metres for each metre along.
    static let slope = 0.45
    /// How much of a photo the next one sees again.
    private static let overlap = 0.8

    /// The walls from the lowest row up, then the roof's edges. `takeOff` is in the site's own metres.
    func route(around building: Building, in site: SiteModel, from takeOff: Point, keeping clearance: Clearance, camera: Camera, capture: Capture) throws(PlanError) -> CloseUpRoute {
        guard isValid else { throw .invalid("These close-ups have a distance or height that Groundline cannot fly") }
        guard let home = site.ground(at: takeOff) else { throw .terrain("The \(site.name) doesn’t reach take-off. Take off closer to the building.") }
        let frame = LocalFrame(origin: site.origin), walls = building.walls
        let out = Set(leftOut.map { Self.wall(at: frame.point($0), of: building) })

        let tallest = walls.map { $0.eave - $0.foot }.max() ?? 0
        let rows = max(1, Int((tallest / (2 * camera.along * distance)).rounded(.up)))
        var passes: [CloseUpPass] = []
        for row in 0..<rows {
            func aim(_ wall: Building.Wall) -> Double { wall.foot + (wall.eave - wall.foot) * (Double(row) + 0.5) / Double(rows) }
            passes += try pass(.walls(row: row), around: building, in: site, out: distance, leaving: out, from: takeOff, keeping: clearance, camera: camera, capture: capture,
                               base: { max($0.foot + Self.overGround, aim($0)) }, aim: { (aim($0), 0) })
        }
        // As far from the edge of the roof as the walls are from the drone, and looking down at 45 degrees.
        let part = distance * 0.5.squareRoot()
        passes += try pass(.roof, around: building, in: site, out: part, leaving: out, from: takeOff, keeping: clearance, camera: camera, capture: capture,
                           base: { $0.eave + part }, aim: { ($0.eave + 0.8, 1.6) })
        // With a stretch left out, each pass goes back the way the last one came, so the drone never crosses the building.
        for index in passes.indices.dropFirst() {
            if let last = passes[index - 1].spots.last, let start = passes[index].spots.first, let end = passes[index].spots.last,
               last.point.distance(to: end.point) < last.point.distance(to: start.point) - distance { passes[index].spots.reverse() }
        }
        try settle(&passes, beside: building, in: site, keeping: clearance)
        return CloseUpRoute(building: building, passes: passes, frame: frame, home: home, distance: distance, leftOut: out, isFromFootage: site.isFootage,
                            across: camera.across, along: camera.along, pixel: camera.pixel(from: distance))
    }

    /// One pass at the height it would fly with nothing in the way. Empty when every wall it goes past is left out.
    /// `aim` is the height of what the middle of a photo shows, and how far inside the wall that is.
    private func pass(_ kind: CloseUpPass.Kind, around building: Building, in site: SiteModel, out: Double, leaving leftOut: Set<Int>, from takeOff: Point,
                      keeping clearance: Clearance, camera: Camera, capture: Capture, base: (Building.Wall) -> Double, aim: (Building.Wall) -> (height: Double, inside: Double)) throws(PlanError) -> [CloseUpPass] {
        guard let line = building.line(out, in: site) else { throw .terrain("The \(site.name) doesn’t reach far enough around this building") }
        let length = Building.length(line), gap = max(spacing(camera), camera.pace * Site.slowest)
        let count = min(max(Int((length / gap).rounded()), 12), line.count)
        let points = (0..<count).map { line[$0 * line.count / count] }
        let faced = points.map { p in
            building.walls.indices.min { building.walls[$0].nearest(to: p).distance(to: p) < building.walls[$1].nearest(to: p).distance(to: p) }!
        }
        let takes = faced.map { !leftOut.contains($0) }
        guard takes.contains(true) else { return [] }

        // Starts near take-off where the drone can come straight down, or after the longest way past walls that are left out, which is not flown at all.
        var start = 0, cost = Double.infinity, skipped = 0
        for i in 0..<count {
            let way = points[i] - building.walls[faced[i]].nearest(to: points[i]), away = points[i] + way * (Site.beside / max(way.length, 0.01))
            let down = Self.need(from: points[i], to: away, beside: building, in: site, keeping: clearance) - base(building.walls[faced[i]])
            let total = points[i].distance(to: takeOff) + max(down, 0) * 10
            if total < cost { (start, cost) = (i, total) }
        }
        for i in 0..<count where takes[i] {
            let before = (1..<count).first { takes[(i - $0 + count) % count] } ?? count
            if before - 1 > skipped { (start, skipped) = (i, before - 1) }
        }

        // Turned a little at a time where the nearest wall changes.
        let toward = zip(points, faced).map { p, wall in building.walls[wall].nearest(to: p) - p }
        // Without photos to close the circle, the last spot has to.
        let flown = count - skipped + (skipped == 0 && capture != .photos ? 1 : 0)
        let spots = (0..<flown).map { k in
            let i = (start + k) % count, wall = building.walls[faced[i]], (height, inside) = aim(wall)
            let facing = (-2...2).reduce(Point(0, 0)) { sum, k in
                let way = toward[(i + k + count) % count]
                return sum + way * (1 / max(way.length, 0.01))
            }
            return CloseUpPass.Spot(point: points[i], height: base(wall) + higher, lowest: 0, ground: site.ground(at: points[i]) ?? 0, wall: faced[i],
                                    bearing: Point(0, 0).bearing(to: facing), tilt: 0, takesPhoto: takes[i], aim: height, reach: toward[i].length + inside, isClosing: k == count)
        }
        return [CloseUpPass(kind: kind, spots: spots)]
    }

    /// Lifts the passes clear of everything.
    private func settle(_ passes: inout [CloseUpPass], beside building: Building, in site: SiteModel, keeping clearance: Clearance) throws(PlanError) {
        func need(_ a: Point, _ b: Point) -> Double { Self.need(from: a, to: b, beside: building, in: site, keeping: clearance) }
        // Both ends of the way from one spot to the next have to clear everything on it.
        for index in passes.indices {
            let spots = passes[index].spots
            // It can come down to where a pass starts and leave from where one ends.
            let ends = [spots[0], spots[spots.count - 1]], besides = ends.map { $0.point + Point(0, -Site.beside).rotated(clockwise: $0.bearing) }
            var needs = zip(ends, besides).map { need($0.point, $1) }
            let last = index > 0 ? passes[index - 1].spots.last?.point : nil, next = index + 1 < passes.count ? passes[index + 1].spots[0].point : nil
            if let last { needs[0] = max(needs[0], need(last, spots[0].point)) }
            if let next { needs[1] = max(needs[1], need(spots[spots.count - 1].point, next)) }
            let route = [last ?? besides[0]] + spots.map(\.point) + [next ?? besides[1]]
            let legs = [needs[0]] + spots.indices.dropLast().map { i in
                max(need(spots[i].point, spots[i + 1].point),
                    FlownCurve.points(route, from: i + 1, every: 0.25).map { site.lowest(at: $0, beside: building, keeping: clearance) }.max()!)
            } + [needs[1]]
            for i in spots.indices { passes[index].spots[i].lowest = max(legs[i], legs[i + 1]) }
        }
        guard passes.allSatisfy({ $0.spots.allSatisfy(\.lowest.isFinite) }) else {
            throw .terrain(site.isFootage ? "The footage doesn’t show everything this far from the walls. Fly closer to them, or add LiDAR."
                : "The LiDAR has a hole beside this building, so Groundline can’t tell what stands there")
        }
        for index in passes.indices {
            var spots = passes[index].spots
            let steps = zip(spots, spots.dropFirst()).map { $0.point.distance(to: $1.point) }
            // Nothing asked for goes lower than what stands there allows, and easing up to that only ever adds height.
            for i in spots.indices where spots[i].lowest > spots[i].height {
                spots[i].isRaised = spots[i].lowest > spots[i].height + 0.3
                spots[i].height = spots[i].lowest
            }
            for i in steps.indices { spots[i + 1].height = max(spots[i + 1].height, spots[i].height - steps[i] * Self.slope) }
            for i in steps.indices.reversed() { spots[i].height = max(spots[i].height, spots[i + 1].height - steps[i] * Self.slope) }
            for i in spots.indices { spots[i].tilt = -atan2(spots[i].height - spots[i].aim, spots[i].reach) * 180 / .pi }
            passes[index].spots = spots
        }
    }

    /// From one photo to the next, in metres.
    func spacing(_ camera: Camera) -> Double { 2 * camera.across * distance * (1 - Self.overlap) }

    /// The height that clears everything on the straight way between two places.
    private static func need(from a: Point, to b: Point, beside building: Building, in site: SiteModel, keeping clearance: Clearance) -> Double {
        let steps = max(1, Int((a.distance(to: b) / 0.25).rounded(.up)))
        return (0...steps).map { site.lowest(at: a + (b - a) * (Double($0) / Double(steps)), beside: building, keeping: clearance) }.max()!
    }
}

extension SiteModel {
    /// The lowest a drone may be here, or infinity when nobody knows what stands there.
    ///
    /// A plan goes right over anything but the building it is for. A point set by hand may pass beside it as well.
    public func lowest(at p: Point, beside building: Building?, keeping clearance: Clearance, byHand: Bool = false) -> Double {
        var low = (ground(at: p) ?? .infinity) + CloseUps.overGround
        near(p, clearance.furthest) { cell, away in
            guard let top = height(of: cell) else { return low = .infinity }
            let isBeside = building?.cells.contains(cell) == true, limit = isBeside ? clearance.metres : limit(cell, clearance)
            guard away <= limit else { return }
            if isBeside || byHand && isTall(cell) {
                // The roof is what the photos are of, so this goes by how far away it is, not only how far below.
                low = max(low, top + (limit * limit - away * away).squareRoot())
            } else {
                low = max(low, isTall(cell) ? top + limit : Double(ground[cell]) + CloseUps.overGround)
            }
        }
        return max(low, marked.lowest(at: p) ?? low)
    }

    /// How far to keep from what is in a cell. Buildings don't grow.
    func limit(_ cell: Int, _ clearance: Clearance) -> Double { isBuilding[cell] ? clearance.metres : clearance.fromPlants }

    /// The highest thing in a cell. One the survey missed is as high as anything within 3 m of it, and nil when it missed all of that too.
    func height(of cell: Int) -> Double? {
        guard top[cell].isNaN else { return Double(top[cell]) }
        return Self.around(cell, 6, side).map { top[$0] }.filter { !$0.isNaN }.max().map(Double.init)
    }
}

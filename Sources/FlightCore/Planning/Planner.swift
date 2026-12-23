import Foundation

public enum Planner {
    /// Works a plan out over the ground. The result can still have blocking issues, so an
    /// editor can show them; `MissionFile` refuses to write one that does.
    public static func mission(for plan: FlightPlan, over elevation: ElevationGrid) throws(PlanError) -> Mission {
        let (aircraft, camera) = try plan.camera()
        guard plan.limits.ceiling <= 120, plan.limits.clearance >= 5, plan.limits.clearance < plan.limits.ceiling else {
            throw .invalid("The ceiling can be at most 120 m, and the clearance at least 5 m")
        }
        let site = Site(plan: plan, elevation: elevation)
        guard site.home != nil else { throw .terrain("There is no ground height at the take-off point") }

        var chunks: [[Station]]
        var pixel: Double?, bearing: Double?
        switch plan.route {
        case .survey(let survey):
            let lines = try SurveyLines(survey, camera: camera, site: site)
            chunks = lines.chunks
            pixel = camera.pixel(from: survey.height)
            bearing = lines.bearing
        case .orbit(let orbit):
            chunks = try Self.rings(orbit, site: site)
        case .points(let route):
            chunks = [try Self.stations(route, camera: camera, site: site)]
        }

        func fly(_ chunks: ArraySlice<[Station]>) -> Flight {
            var stations = Array(chunks.joined())
            if case .points(let route) = plan.route, !route.followsGround {
                stations = site.goingAndComing(stations)
            } else {
                stations = site.followingGround(site.goingAndComing(stations))
            }
            let waypoints = site.waypoints(stations)
            return Flight(waypoints: waypoints, check: FlightCheck(
                waypoints, takeOff: plan.takeOff, elevation: elevation, limits: plan.limits,
                plannedMinutes: aircraft.plannedMinutes))
        }
        func fits(_ flight: Flight) -> Bool {
            flight.waypoints.count <= FlightCheck.waypointLimit && flight.check.minutes <= aircraft.plannedMinutes
        }

        // Fill each battery with whole lines, so flights join along a line's side overlap.
        var flights: [Flight] = []
        var start = 0
        while start < chunks.count {
            var end = start + 1
            var flight = fly(chunks[start..<end])
            while end < chunks.count {
                let longer = fly(chunks[start...end])
                guard fits(longer) else { break }
                flight = longer
                end += 1
            }
            if !fits(flight), end == start + 1, chunks[start].count >= 8, plan.route.canSplit {
                let half = chunks[start].count / 2
                chunks.replaceSubrange(start...start, with: [Array(chunks[start][..<half]), Array(chunks[start][half...])])
                continue
            }
            flights.append(flight)
            start = end
            guard flights.count <= 40 else { throw .invalid("This needs more than 40 flights. Fly higher or map a smaller area.") }
        }
        return Mission(flights: flights, elevation: elevation.source, pixel: pixel, bearing: bearing)
    }

    /// A photo every 10 degrees.
    private static func rings(_ orbit: Orbit, site: Site) throws(PlanError) -> [[Station]] {
        guard (5...300).contains(orbit.radius), !orbit.heights.isEmpty else {
            throw .invalid("An orbit needs a radius from 5 to 300 m and at least one height")
        }
        let centre = site.frame.point(orbit.centre)
        guard let base = site.rise(centre) else { throw .terrain("There is no ground height at the centre of the orbit") }
        let facing = Facing.place(orbit.centre, height: base + orbit.aim)
        // Start each ring on the side nearest take-off.
        let start = centre.bearing(to: Point(0, 0))
        var rings: [[Station]] = []
        for height in orbit.heights {
            var ring: [Station] = []
            for step in 0..<36 {
                let point = centre + Point(0, orbit.radius).rotated(clockwise: start + Double(step) * 10)
                guard let rise = site.rise(point) else { throw .terrain("The orbit leaves the ground data") }
                let tilt = -atan2(height - orbit.aim, orbit.radius) * 180 / .pi
                ring.append(Station(point: point, aboveGround: base + height - rise, tilt: tilt, facing: facing,
                                    photo: true, stops: false, speed: 3, level: true))
            }
            rings.append(ring)
        }
        return rings
    }

    private static func stations(_ route: PointRoute, camera: Camera, site: Site) throws(PlanError) -> [Station] {
        guard !route.stops.isEmpty else { throw .invalid("Add at least one point") }
        var stations: [Station] = []
        for stop in route.stops {
            let point = site.frame.point(stop.place)
            guard let rise = site.rise(point) else { throw .terrain("A point is outside the ground data") }
            let aboveGround = switch stop.height {
            case .aboveGround(let height): height
            case .aboveTakeOff(let height): height - rise
            }
            let station = Station(point: point, aboveGround: aboveGround, tilt: stop.tilt, facing: stop.facing,
                                  photo: stop.photo, stops: true, speed: 5, level: false)
            if let overlap = route.overlap, let last = stations.last {
                guard (0.3...0.95).contains(overlap) else { throw .invalid("Overlap must be between 30% and 95%") }
                stations += site.photos(from: last, to: station, camera: camera, overlap: overlap)
            }
            stations.append(station)
        }
        return stations
    }
}

private extension Route {
    var canSplit: Bool {
        if case .points = self { false } else { true }
    }
}

/// Somewhere the drone goes, before heights are tied to take-off.
struct Station {
    var point: Point
    var aboveGround: Double
    var tilt: Double
    var facing: Facing
    var photo: Bool
    var stops: Bool
    var speed: Double
    /// Part of a level ring: the legs between are straight, not ground-following.
    var level: Bool
}

struct Site {
    let frame: LocalFrame
    let elevation: ElevationGrid
    let limits: Limits
    let home: Double?

    /// How far a straight leg may stray from its height above ground before a point is added.
    static let tolerance = 3.0
    static let transitSpeed = 10.0

    init(plan: FlightPlan, elevation: ElevationGrid) {
        frame = LocalFrame(origin: plan.takeOff)
        self.elevation = elevation
        limits = plan.limits
        home = elevation.ground(at: plan.takeOff)
    }

    /// Heights above ground that keep a following leg inside the limits.
    var heights: ClosedRange<Double> {
        let low = limits.clearance + Self.tolerance
        return low...max(low, limits.ceiling - elevation.source.margin - Self.tolerance)
    }

    /// Height of the ground above the take-off point.
    func rise(_ p: Point) -> Double? {
        guard let home, let ground = elevation.ground(at: frame.coordinate(p)) else { return nil }
        return ground - home
    }

    /// Starts and ends above the take-off point, so the climb out and the trip back follow
    /// the ground too. Left to itself DJI Fly climbs straight up to the first point's height,
    /// which on a hillside can be far above the ceiling.
    func goingAndComing(_ stations: [Station]) -> [Station] {
        guard let first = stations.first, let last = stations.last else { return [] }
        func above(_ station: Station) -> Station {
            Station(point: Point(0, 0), aboveGround: min(max(station.aboveGround, heights.lowerBound), heights.upperBound),
                    tilt: station.tilt, facing: .path, photo: false, stops: true, speed: Self.transitSpeed, level: false)
        }
        var route = [above(first)]
        // Settle the camera before the first photo: a tilt and a photo at one waypoint blur
        // together in DJI Fly and the photo comes out at the wrong angle.
        if first.point.length > 5 { route.append(contentsOf: stations) } else { route += stations.dropFirst(first.photo ? 0 : 1) }
        route.append(above(last))
        return route
    }

    func followingGround(_ stations: [Station]) -> [Station] {
        guard var last = stations.first else { return [] }
        var route = [last]
        for next in stations.dropFirst() {
            if !(last.level && next.level) { route += pointsBetween(last, next) }
            route.append(next)
            last = next
        }
        return route
    }

    /// The fewest points that keep the leg within tolerance of its height above ground:
    /// add the worst spot, then look again on each side of it.
    private func pointsBetween(_ a: Station, _ b: Station) -> [Station] {
        let length = a.point.distance(to: b.point)
        let steps = Int((length / 2).rounded(.up))
        guard steps >= 2 else { return [] }
        var wanted: [Double] = []
        for step in 0...steps {
            let t = Double(step) / Double(steps)
            guard let rise = rise(a.point + (b.point - a.point) * t) else { return [] }  // FlightCheck reports the gap.
            wanted.append(rise + a.aboveGround + (b.aboveGround - a.aboveGround) * t)
        }
        var kept: [Int] = []
        func split(_ low: Int, _ high: Int) {
            guard high - low >= 2 else { return }
            var worst = (offset: Self.tolerance, at: -1)
            for i in (low + 1)..<high {
                let straight = wanted[low] + (wanted[high] - wanted[low]) * Double(i - low) / Double(high - low)
                let offset = abs(wanted[i] - straight)
                if offset > worst.offset { worst = (offset, i) }
            }
            guard worst.at > 0 else { return }
            split(low, worst.at)
            kept.append(worst.at)
            split(worst.at, high)
        }
        split(0, steps)
        return kept.map { i in
            let t = Double(i) / Double(steps)
            return Station(point: a.point + (b.point - a.point) * t,
                           aboveGround: a.aboveGround + (b.aboveGround - a.aboveGround) * t,
                           tilt: b.tilt, facing: b.facing, photo: false, stops: false,
                           speed: a.photo && b.photo ? min(a.speed, b.speed) : Self.transitSpeed, level: false)
        }
    }

    /// Photos between two stops, spaced to hold the overlap on the ground as it is.
    func photos(from a: Station, to b: Station, camera: Camera, overlap: Double) -> [Station] {
        let length = a.point.distance(to: b.point)
        guard length > 1 else { return [] }
        let along = (b.point - a.point) * (1 / length)
        var result: [Station] = []
        var at = 0.0
        while true {
            let t = at / length
            let height = a.aboveGround + (b.aboveGround - a.aboveGround) * t
            let step = spacing(at: a.point + along * at, towards: along, height: height, reach: camera.along, overlap: overlap)
            at += step
            guard at < length - step * 0.3 else { return result }
            result.append(Station(point: a.point + along * at,
                                  aboveGround: a.aboveGround + (b.aboveGround - a.aboveGround) * at / length,
                                  tilt: b.tilt, facing: b.facing, photo: true, stops: false,
                                  speed: min(5, step / camera.mode.interval), level: false))
        }
    }

    /// Distance to the next photo or line that keeps `overlap` on the actual ground. Uphill,
    /// photos cover less ground, so this gives less than the flat-ground answer.
    func spacing(at p: Point, towards direction: Point, height: Double, reach: Double, overlap: Double) -> Double {
        let flat = 2 * reach * height * (1 - overlap)
        guard let rise = rise(p) else { return flat }

        /// How far the photo's edge lands from the point below the drone.
        func edge(from q: Point, rise: Double, _ sign: Double) -> Double {
            var distance = reach * height
            for _ in 0..<12 {
                let ground = self.rise(q + direction * (sign * distance)) ?? rise
                let next = min(max(reach * (rise + height - ground), 0), 3 * reach * height)
                distance = (distance + next) / 2
            }
            return distance
        }
        let ahead = edge(from: p, rise: rise, 1)
        let width = ahead + edge(from: p, rise: rise, -1)
        var low = flat * 0.25, high = flat * 1.25
        for _ in 0..<12 {
            let middle = (low + high) / 2
            let q = p + direction * middle
            let shared = ahead + edge(from: q, rise: self.rise(q) ?? rise, -1) - middle
            if shared / width >= overlap { low = middle } else { high = middle }
        }
        return low
    }

    func waypoints(_ stations: [Station]) -> [Waypoint] {
        stations.enumerated().map { index, station in
            // Slow a steep leg to what the drone can climb.
            var speed = station.speed
            let height = (rise(station.point) ?? 0) + station.aboveGround
            if index + 1 < stations.count {
                let next = stations[index + 1]
                let climb = abs((rise(next.point) ?? 0) + next.aboveGround - height)
                if climb > 0.5 {
                    speed = min(speed, FlightCheck.climbRate * station.point.distance(to: next.point) / climb)
                }
            }
            return Waypoint(place: frame.coordinate(station.point), height: height, aboveGround: station.aboveGround,
                            speed: max(speed, 0.5), tilt: station.tilt, facing: station.facing,
                            photo: station.photo, stops: station.stops)
        }
    }
}

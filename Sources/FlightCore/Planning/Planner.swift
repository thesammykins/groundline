import Foundation

public enum Planner {
    /// Works a plan out over the ground. The result can still have blocking issues, so an
    /// editor can show them; `MissionFile` refuses to write one that does. Without `zones`, nothing says where drones can't go.
    public static func mission(for plan: FlightPlan, over elevation: ElevationGrid, avoiding zones: ZoneMap?) throws(PlanError) -> Mission {
        let (aircraft, camera) = try plan.camera()
        guard plan.limits.ceiling <= 120, plan.limits.clearance >= 5, plan.limits.clearance < plan.limits.ceiling else {
            throw .invalid("The ceiling can be at most 120 m, and the clearance at least 5 m")
        }
        let elevation = elevation.fitted(to: plan), site = Site(plan: plan, elevation: elevation, aircraft: aircraft), limits = plan.tripLimits
        guard site.home != nil else { throw .terrain("There is no ground height at the take-off point") }

        var chunks: [[Station]]
        var survey: SurveyShape?, isTimedSurvey = false, closeUps: CloseUpRoute?, closeUpProblem: PlanError?
        let passes = plan.passes
        switch plan.route {
        case .survey(let wanted):
            let lines = try SurveyLines(wanted, camera: camera, site: site)
            chunks = lines.chunks
            survey = lines.shape
            isTimedSurvey = wanted.isTimed
        case .orbit(let orbit):
            chunks = try orbit.stations(camera: camera, site: site)
            if var wanted = orbit.closeUps {
                if let site = elevation.site { wanted.distance = max(wanted.distance, CloseUps.distances(aircraft, beside: site).lowerBound) }
                do throws(PlanError) {
                    var route = try orbit.closeUpRoute(wanted, from: plan.takeOff, over: elevation, aircraft: aircraft, camera: camera)
                    if !wanted.edits.isEmpty, let model = elevation.site {
                        // By themselves first, so what the pilot didn't touch flies as it did before they changed the rest.
                        var untouched = route.stations(wanted, numberedFrom: passes.count, camera: camera, capture: orbit.capture, site: site)
                        route.settle(as: try fill(&untouched))
                        route = route.edited(wanted, in: model, keeping: aircraft.clearance(from: model), camera: camera, capture: orbit.capture)
                    }
                    closeUps = route
                    chunks += route.stations(wanted, numberedFrom: passes.count, camera: camera, capture: orbit.capture, site: site)
                } catch { closeUpProblem = error }
            }
        case .tower(let tower):
            chunks = try tower.stations(camera: camera, site: site)
        case .facade(let facade):
            chunks = try facade.stations(camera: camera, site: site)
        case .points(let route):
            chunks = [try Self.stations(route, camera: camera, site: site)]
        case .paths(let route):
            chunks = try route.stations(camera: camera, site: site)
        }

        func fly(_ chunks: ArraySlice<[Station]>) -> Flight {
            var stations = isTimedSurvey ? chunks.flatMap(Self.timedLine) : Array(chunks.joined())
            var photos: Int? = stations.count { $0.action == .photo }
            if case .paths = plan.route { stations = site.joined(chunks) }
            if let capture = plan.route.capture {
                let last = stations.count - 1
                (stations[0].stops, stations[last].stops) = (true, true)
                switch capture {
                case .photos: break
                case .timed: photos = chunks.indices.reduce(0) { $0 + (passes.indices.contains($1) ? passes[$1].photos : chunks[$1].count) }
                case .video:
                    photos = nil
                    (stations[0].action, stations[last].action) = (.startVideo, .stopVideo)
                }
            }
            if case .points(let route) = plan.route, !route.followsGround {
                stations = site.overMarked(site.goingAndComing(stations))
            } else {
                stations = site.clearOnCurve(site.overMarked(site.followingGround(site.goingAndComing(stations))))
            }
            // On a timed survey the photos so far only mark where lines start and end.
            let lineEnds = isTimedSurvey ? stations.indices.filter { stations[$0].action == .photo && stations[$0].stops } : []
            if isTimedSurvey { for i in stations.indices { stations[i].action = nil } }
            let waypoints = site.waypoints(stations, every: camera.pace)
            let timed = site.timed(waypoints, lineEnds: lineEnds, every: camera.mode.interval)
            if isTimedSurvey { photos = timed.count }
            if case .paths(let route) = plan.route, route.capture == .timed {
                photos = Int(site.secondsOnPaths(waypoints) / camera.mode.interval) + 1
            }
            return Flight(waypoints: waypoints, check: FlightCheck(
                waypoints, takeOff: plan.takeOff, elevation: elevation, obstacles: site.obstacles, limits: limits,
                plannedMinutes: aircraft.plannedMinutes, needsSite: plan.route.isPaths), photos: photos, timed: timed)
        }
        func fits(_ flight: Flight) -> Bool {
            flight.waypoints.count <= FlightCheck.waypointLimit && flight.check.minutes <= aircraft.plannedMinutes
        }

        /// Fills each flight with whole lines, so flights join along a line's side overlap.
        func fill(_ chunks: inout [[Station]]) throws(PlanError) -> [Flight] {
            var flights: [Flight] = []
            var start = 0
            while start < chunks.count {
                var end = start + 1
                var flight = fly(chunks[start..<end])
                // Close-ups get flights of their own, so they can be flown again by themselves.
                while end < chunks.count, chunks[end][0].isClose == chunks[start][0].isClose {
                    let longer = fly(chunks[start...end])
                    guard fits(longer) else { break }
                    flight = longer
                    end += 1
                }
                if !fits(flight), end == start + 1, chunks[start].count >= 8, plan.route.canSplit || chunks[start][0].isClose {
                    let half = chunks[start].count / 2
                    chunks.replaceSubrange(start...start, with: [Array(chunks[start][..<half]), Array(chunks[start][half...])])
                    continue
                }
                flights.append(flight)
                start = end
                guard flights.count <= 40 else {
                    throw .invalid("This needs more than 40 flights. "
                        + (plan.route.subject == nil ? "Fly higher or map a smaller area." : "Use less detail or less overlap."))
                }
            }
            return flights
        }
        var flights = try fill(&chunks)
        closeUps?.settle(as: flights)
        let check = ZoneCheck(plan, zones, over: elevation)
        var entered: Set<Zone.ID> = []
        for index in flights.indices {
            let held = check.hold(flights[index], over: elevation)
            flights[index].check.block(held.issues)
            entered.formUnion(held.zones)
        }
        let home = check.waysHome(of: flights, over: elevation, under: plan.limits.ceiling)
        return Mission(flights: flights, batteries: share(flights, lasting: aircraft.plannedMinutes), elevation: elevation.source,
                       camera: Self.settings(plan, camera, chunks), survey: survey, zones: entered,
                       wayHome: home.worst, lowestWayHome: home.lowest, closeUps: closeUps, closeUpProblem: closeUpProblem)
    }

    /// What was flown for a plan whose site has been added, as far as footage can tell, the least of it first. The site lowers the rings, so ones
    /// flown before it was added were higher. Close-ups are flown after the rings, by themselves, or not yet.
    static func flown(_ plan: FlightPlan, _ mission: Mission, over elevation: ElevationGrid) -> [Mission] {
        guard case .orbit(var orbit) = plan.route, elevation.site != nil, let aircraft = Aircraft.all.first(where: { $0.id == plan.aircraftID }) else { return [mission] }
        var bare = plan, ground = elevation
        orbit.closeUps = nil
        (bare.route, ground.site) = (.orbit(orbit), nil)
        let rings = mission.flights.filter { !$0.isClose }, closeUps = mission.flights.filter(\.isClose)
        let before = (try? Planner.mission(for: bare, over: ground, avoiding: nil))?.flights ?? rings
        return [rings, before, closeUps, rings + closeUps, before + closeUps].filter { !$0.isEmpty }.map { flights in
            var flown = mission
            (flown.flights, flown.batteries) = (flights, share(flights, lasting: aircraft.plannedMinutes))
            return flown
        }
    }

    /// Between two flights on one battery, in minutes. The drone waits on the ground, switched on, while the pilot opens the next mission.
    private static let turnaround = 1.0

    /// Puts flights on the same battery while they fit, keeping their order.
    private static func share(_ flights: [Flight], lasting planned: Double) -> [Range<Int>] {
        var batteries: [Range<Int>] = [], used = 0.0
        for (index, flight) in flights.enumerated() {
            let longer = used + turnaround + flight.check.minutes
            if let last = batteries.last, longer <= planned {
                batteries[batteries.count - 1] = last.lowerBound..<index + 1
                used = longer
            } else {
                batteries.append(index..<index + 1)
                used = flight.check.minutes
            }
        }
        return batteries
    }

    /// What a line keeps when the timer takes its photos: both ends, and where a road bends.
    private static func timedLine(_ line: [Station]) -> [Station] {
        line.indices.filter { $0 == 0 || $0 == line.count - 1 || line[$0].isBend }.map { index in
            var station = line[index]
            station.stops = !station.isBend || index == 0 || index == line.count - 1
            return station
        }
    }

    private static func settings(_ plan: FlightPlan, _ camera: Camera, _ chunks: [[Station]]) -> CameraSettings {
        let shutters: [Int], capture: Capture
        if let subject = plan.route.subject {
            let passes = plan.passes
            shutters = passes.map { Camera.shutter(at: $0.speed, pixel: $0.pixel) } + chunks.dropFirst(passes.count).compactMap { chunk in
                (subject as? Orbit)?.closeUps.map { Camera.shutter(at: chunk[0].speed, pixel: camera.pixel(from: $0.distance)) }
            }
            capture = subject.capture
        } else if case .paths(let route) = plan.route {
            shutters = chunks.joined().map { Camera.shutter(at: $0.speed, pixel: camera.pixel(from: ($0.reach ?? 20) / cos($0.tilt * .pi / 180))) }
            capture = route.capture
        } else {
            shutters = chunks.joined().filter { $0.action == .photo && !$0.stops }
                .map { Camera.shutter(at: $0.speed, pixel: camera.pixel(from: $0.aboveGround)) }
            capture = if case .survey(let survey) = plan.route, survey.isTimed { .timed } else { .photos }
        }
        return CameraSettings(lens: camera.lens, photo: camera.mode, capture: capture, shutter: shutters.max())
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
                                  action: stop.photo ? .photo : nil, stops: true, speed: 5, isHeld: true)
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
    var isPaths: Bool { if case .paths = self { true } else { false } }

    /// Half a line or row still joins up with the rest, but half a ring leaves a gap.
    var canSplit: Bool {
        switch self {
        case .survey, .facade, .paths: true
        case .orbit, .tower, .points: false
        }
    }
}

/// Somewhere the drone goes, before heights are tied to take-off.
struct Station {
    var point: Point
    var aboveGround: Double
    /// Above take-off, where it was worked out from what stands around it. Nil goes by the ground below.
    var up: Double?
    var tilt: Double
    var facing: Facing
    var action: CameraAction?
    var stops: Bool
    var speed: Double
    /// Where a road bends, which its lines need a waypoint for.
    var isBend = false
    /// The ring or row this is part of.
    var pass: Int?
    /// Which of the cross's two lines this is part of.
    var cross: Int?
    /// Where a pass keeps its own height: the legs between are straight, not ground-following.
    var isLevel = false
    /// Close to a building, at a height worked out from what stands around it.
    var isClose = false
    /// Where the pilot put it, so only they move it.
    var isHeld = false
    /// The point of a path that this is at, or was at last.
    var spot: Int?
    /// On the way from one path to the next.
    var isJoin = false
    /// What it is higher than it would be to clear: a power line, or something the pilot put on the map.
    var over: Obstacle?
    /// How far ahead of the drone the middle of the photo is, over the ground. Nil when it faces a place.
    var reach: Double?

    /// Rather than on the way there or back.
    var isOnRoute: Bool { action == .photo || pass != nil }
    /// Whether its height was decided before power lines and what the pilot put on the map come into it.
    var isSettled: Bool { isHeld || isClose }
}

struct Site {
    let frame: LocalFrame
    let elevation: ElevationGrid
    let limits: Limits
    let home: Double?
    /// What stands around a building with rings around it, and what is on the map around anything. Other routes keep above the clearance for the rest,
    /// or go by what the pilot sees.
    let obstacles: Obstacles?

    /// How far a straight leg may stray from its height above ground before a point is added.
    static let tolerance = 3.0
    static let transitSpeed = 10.0
    static let slowest = 0.5
    /// How far to one side of a pass's end the drone comes down to it. DJI Fly may refuse two
    /// waypoints in exactly the same place.
    static let beside = 2.0
    /// The most a curve sags below its two waypoints.
    private static let sag = 3.0

    init(plan: FlightPlan, elevation: ElevationGrid, aircraft: Aircraft) {
        frame = LocalFrame(origin: plan.takeOff)
        self.elevation = elevation
        limits = plan.tripLimits
        home = elevation.ground(at: plan.takeOff)
        obstacles = Obstacles(elevation, takeOff: plan.takeOff, for: aircraft)
    }

    var heights: ClosedRange<Double> { limits.heights(over: elevation.source) }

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
            var height = min(max(station.aboveGround, heights.lowerBound), heights.upperBound)
            if station.pass != nil, station.point.length < 0.5, abs(height - station.aboveGround) < 0.5 { height += height + 1 > heights.upperBound ? -1 : 1 }
            return Station(point: Point(0, 0), aboveGround: height, tilt: station.tilt, facing: .path, stops: true, speed: Self.transitSpeed)
        }
        /// Passes start lower than the trip to them, so fly there first and then come down, on
        /// the side away from the subject.
        func beside(_ station: Station) -> [Station] {
            let trip = station.point.length
            guard station.pass != nil, station.aboveGround < heights.lowerBound, trip > Self.beside else { return [] }
            let away = if case .bearing(let bearing) = station.facing { Point(0, -1).rotated(clockwise: bearing) } else { station.point * (-1 / trip) }
            let point = station.spot == nil ? station.point + away * Self.beside : clearSide(of: station)
            // Take-off can be just there already.
            guard point.length > 0.5 else { return [] }
            return [Station(point: point, aboveGround: heights.lowerBound, tilt: station.tilt,
                            facing: station.facing, stops: true, speed: Self.transitSpeed)]
        }
        /// A waypoint's speed is for the way to the next one, so the last photo's would last all the way home. Speed up just past it.
        func leaving(_ station: Station) -> [Station] {
            let trip = station.point.length
            guard station.speed < Self.transitSpeed, trip > Self.beside * 2 else { return [] }
            return [Station(point: station.point * (1 - Self.beside / trip), aboveGround: station.aboveGround, tilt: station.tilt,
                            facing: .path, stops: false, speed: Self.transitSpeed)]
        }
        var route = [above(first)] + beside(first)
        // Settle the camera before the first photo: a tilt and a photo at one waypoint blur
        // together in DJI Fly and the photo comes out at the wrong angle.
        let isAlreadyThere = first.point.length <= 5 && first.action == nil && first.pass == nil
        route += stations.dropFirst(isAlreadyThere ? 1 : 0)
        let rising = beside(last)
        route += rising.isEmpty ? leaving(last) : rising
        route.append(above(last))
        return route
    }

    func followingGround(_ stations: [Station]) -> [Station] {
        guard var last = stations.first else { return [] }
        var route = [last]
        for next in stations.dropFirst() {
            if !(last.isLevel && next.isLevel) { route += pointsBetween(last, next) }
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
        return kept.map { between(a, b, Double($0) / Double(steps)) }
    }

    /// Part of the way from one to the next, at a height above the ground between theirs.
    private func between(_ a: Station, _ b: Station, _ t: Double) -> Station {
        Station(point: a.point + (b.point - a.point) * t,
                aboveGround: a.aboveGround + (b.aboveGround - a.aboveGround) * t,
                tilt: b.tilt, facing: b.facing, stops: false,
                speed: a.isOnRoute && b.isOnRoute ? min(a.speed, b.speed) : Self.transitSpeed,
                pass: a.pass == nil ? nil : b.pass, cross: a.cross == b.cross ? b.cross : nil)
    }

    /// The same, higher where it would come too close to a power line, or to something the pilot put on the map. Close-ups are clear of them already, and a point placed by hand
    /// stays where it is: `FlightCheck` says when that is too low.
    func overMarked(_ stations: [Station]) -> [Station] {
        guard let obstacles, obstacles.hasMarked, var last = stations.first else { return stations }
        // A long way only climbs beside what it is for.
        var route = [last]
        for next in stations.dropFirst() {
            let length = last.point.distance(to: next.point), from = up(last), to = up(next)
            if length > 25, !(last.isClose && next.isClose) {
                let lifts = (0...Int(length)).map { step in
                    let t = Double(step) / length
                    return obstacles.liftOverMarked(at: last.point + (next.point - last.point) * t, up: from + (to - from) * t)
                }
                if let first = lifts.firstIndex(where: { $0 > 0 }), let end = lifts.lastIndex(where: { $0 > 0 }) {
                    let ramp = lifts.max()! / CloseUps.slope + 2
                    var at = 0.0
                    for place in [Double(first) - ramp, Double(first) - 2, Double(end) + 2, Double(end) + ramp] where place > at + 4 && place < length - 4 {
                        at = place
                        var new = between(last, next, place / length)
                        guard let rise = rise(new.point) else { continue }  // FlightCheck reports the gap.
                        new.aboveGround = from + (to - from) * place / length - rise
                        route.append(new)
                    }
                }
            }
            route.append(next)
            last = next
        }
        // Lifting one leg bends the next, so this takes a few goes.
        for _ in 0..<10 {
            let places = route.map { SIMD3($0.point.x, $0.point.y, up($0)) }
            var lifts = Array(repeating: 0.0, count: route.count), whys = [Obstacle?](repeating: nil, count: route.count)
            for i in route.indices.dropLast() where !(route[i].isClose && route[i + 1].isClose) {
                let a = places[i], b = places[i + 1], steps = max(1, Int(route[i].point.distance(to: route[i + 1].point).rounded(.up)))
                let way = (0...steps).map { a + (b - a) * (Double($0) / Double(steps)) } + FlownCurve.points(places, from: i, every: 0.5)
                let low = way.map { (point: Point($0.x, $0.y), up: $0.z, lift: obstacles.liftOverMarked(at: Point($0.x, $0.y), up: $0.z)) }.filter { $0.lift > 0.01 }
                guard let worst = low.max(by: { $0.lift < $1.lift }), let clear = low.map({ $0.up + $0.lift }).max() else { continue }
                let lift = worst.lift, why = obstacles.over(at: worst.point, up: worst.up)
                // Four waypoints shape each leg. With one that stays where it is, going higher than this wouldn't help.
                let isStuck = route[max(i - 1, 0)...min(i + 2, route.count - 1)].contains(where: \.isSettled)
                for j in [i, i + 1] where !route[j].isSettled {
                    let new = isStuck ? min(lift, clear + Self.sag - places[j].z) : lift
                    if new > lifts[j] { (lifts[j], whys[j]) = (new, why) }
                }
            }
            guard lifts.contains(where: { $0 > 0 }) else { break }
            // Along a ring, row or line it climbs gently. Coming down to one can be steep.
            func ease(_ i: Int, from j: Int) {
                guard route[i].isOnRoute, route[j].isOnRoute, !route[i].isSettled else { return }
                let new = lifts[j] - route[i].point.distance(to: route[j].point) * CloseUps.slope
                if new > lifts[i] { (lifts[i], whys[i]) = (new, whys[j]) }
            }
            for i in route.indices.dropFirst() { ease(i, from: i - 1) }
            for i in route.indices.dropLast().reversed() { ease(i, from: i + 1) }
            for i in route.indices where lifts[i] > 0 {
                route[i] = raised(route[i], by: lifts[i] + 0.02)
                route[i].over = whys[i] ?? route[i].over
            }
        }
        return route
    }

    /// Above take-off.
    func up(_ station: Station) -> Double { station.up ?? (rise(station.point) ?? 0) + station.aboveGround }

    /// The same waypoint higher up, with the camera still on the same thing.
    func raised(_ station: Station, by metres: Double) -> Station {
        let reach = if case .place(let place, _) = station.facing { station.point.distance(to: frame.point(place)) } else { station.reach }
        var station = station
        if let reach { station.tilt = -atan2(metres - reach * tan(station.tilt * .pi / 180), reach) * 180 / .pi }
        station.aboveGround += metres
        if let up = station.up { station.up = up + metres }
        station.isLevel = true
        return station
    }

    /// The same, with rings and close-ups a little higher where the drone's curve sags too close to something. After coming down to a ring it
    /// goes on sinking for a moment, even with both waypoints high enough.
    func clearOnCurve(_ stations: [Station]) -> [Station] {
        guard let obstacles else { return stations }
        var stations = stations
        // Lifting one leg bends the next, so this takes a few goes. Anything a sag doesn't explain is for `FlightCheck` to report.
        for _ in 0..<10 {
            let route = stations.map { SIMD3($0.point.x, $0.point.y, up($0)) }
            var lifts = Array(repeating: 0.0, count: route.count)
            for i in route.indices.dropLast() where stations[i].pass != nil || stations[i + 1].pass != nil {
                // Four waypoints shape each leg. Around one the pilot moved, they decide.
                if stations[max(i - 1, 0)...min(i + 2, stations.count - 1)].contains(where: \.isHeld) { continue }
                // Close-ups only looked at the way to the point beside them, and something on the map can be on the way from take-off.
                let steps = obstacles.hasMarked && stations[i].isClose != stations[i + 1].isClose ? Int(stations[i].point.distance(to: stations[i + 1].point).rounded(.up)) * 2 : 0
                let straight = (0..<steps).map { route[i] + (route[i + 1] - route[i]) * (Double($0) / Double(steps)) }
                let lift = (straight + FlownCurve.points(route, from: i, every: 0.5)).compactMap { obstacles.nearest(to: Point($0.x, $0.y), up: $0.z)?.lift }.max() ?? 0
                guard lift > 0.01, lift < Self.sag else { continue }
                for j in [i, i + 1] where stations[j].pass != nil { lifts[j] = max(lifts[j], lift) }
            }
            guard lifts.contains(where: { $0 > 0 }) else { break }
            for i in lifts.indices where lifts[i] > 0 { stations[i] = raised(stations[i], by: lifts[i]) }
        }
        return stations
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
                                  tilt: b.tilt, facing: b.facing, action: .photo, stops: false,
                                  speed: min(5, step / camera.pace)))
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

    /// `pace` is how many seconds each photo needs before the next.
    func waypoints(_ stations: [Station], every pace: Double) -> [Waypoint] {
        // The drone eases from one waypoint's speed to the next, so both ends of the way between two photos have to be slow enough.
        var fastest = Array(repeating: Double.infinity, count: stations.count)
        let photos = stations.indices.filter { stations[$0].action == .photo }
        for (a, b) in zip(photos, photos.dropFirst()) {
            let length = (a..<b).reduce(0) { $0 + stations[$1].point.distance(to: stations[$1 + 1].point) }
            // Rounded down, because the file holds one decimal.
            for i in a...b { fastest[i] = min(fastest[i], (length / pace * 10 + 0.05).rounded(.down) / 10) }
        }
        return stations.enumerated().map { index, station in
            // Slow a steep leg to what the drone can climb.
            var speed = min(station.speed, fastest[index])
            let height = up(station)
            if index + 1 < stations.count {
                let next = stations[index + 1]
                let climb = abs(up(next) - height)
                if climb > 0.5 {
                    speed = min(speed, FlightCheck.climbRate * max(station.point.distance(to: next.point) / climb, 1))
                }
            }
            return Waypoint(place: frame.coordinate(station.point), height: height, aboveGround: station.aboveGround,
                            speed: max(speed, Self.slowest), tilt: station.tilt, facing: station.facing,
                            action: station.action, stops: station.stops, pass: station.pass, cross: station.cross, isClose: station.isClose,
                            over: station.over, spot: station.spot, isJoin: station.isJoin)
        }
    }

    /// From the start of the first path to the end of the last.
    func secondsOnPaths(_ waypoints: [Waypoint]) -> Double {
        zip(waypoints, waypoints.dropFirst()).reduce(0) { total, way in
            let (a, b) = way
            guard a.pass != nil || a.isJoin, b.pass != nil || b.isJoin else { return total }
            return total + FlightCheck.seconds(from: a, to: b, over: frame.point(a.place).distance(to: frame.point(b.place)))
        }
    }

    /// Where the camera's timer fires from the start of the first line to the end of the last.
    /// `lineEnds` are where each line starts and ends, in turn.
    func timed(_ waypoints: [Waypoint], lineEnds: [Int], every interval: Double) -> [TimedPhoto] {
        guard let first = lineEnds.first, let last = lineEnds.last else { return [] }
        var photos: [TimedPhoto] = [], clock = 0.0, isInTurn = true
        for index in first..<last {
            if lineEnds.contains(index) { isInTurn.toggle() }
            let a = waypoints[index], b = waypoints[index + 1], from = frame.point(a.place), to = frame.point(b.place)
            let start = clock, flying = FlightCheck.seconds(from: a, to: b, over: from.distance(to: to))
            clock += flying
            while Double(photos.count) * interval <= clock {
                let t = (Double(photos.count) * interval - start) / flying
                photos.append(TimedPhoto(place: frame.coordinate(from + (to - from) * t), isInTurn: isInTurn, isOnCross: a.isOnCross(to: b)))
            }
            if b.stops {
                clock += FlightCheck.stop
                while Double(photos.count) * interval <= clock { photos.append(TimedPhoto(place: b.place, isInTurn: true, isOnCross: false)) }
            }
        }
        return photos
    }
}

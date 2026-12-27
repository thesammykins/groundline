import FlightCore
import MapKit

/// One flight sampled every couple of metres, for drawing on the map and in the profile.
struct FlightPath: Sendable {
    struct Sample: Sendable {
        /// Metres flown so far.
        let along: Double
        let ground: Double
        /// In the same datum as `ground`.
        let height: Double
        let place: MKMapPoint
        /// The top of a power line, or of something the pilot put on the map, right over or under it, in the same datum.
        let marked: Double?
        /// The top of whatever is known to stand there, that or anything else.
        let top: Double?
        /// Over the ceiling, under the clearance or too close to something.
        let isOutside: Bool
        /// Somewhere the drone can't go.
        let isInZone: Bool
        /// The ring, row or path this is part of.
        let pass: Int?
        /// The points of a path this is between, in the order it is drawn, and how far it is from the first, from 0 to 1.
        let spots: (after: Int, share: Double)?
        /// Higher than it would be, to clear something on the map.
        let isClimbing: Bool
        /// Where the camera looks, in degrees: a bearing, and the tilt.
        let bearing, tilt: Double
        /// On one of a map's two cross lines.
        let isOnCross: Bool

        var aboveGround: Double { height - ground }
        var isWrong: Bool { isOutside || isInZone }
    }

    struct Mark: Sendable {
        let along: Double
        let ground: Double
        let height: Double
        let place: MKMapPoint
        let kind: Kind
        let isOnCross: Bool

        enum Kind: Sendable, Equatable {
            case photo
            /// Added to keep a leg at its height above the ground.
            case added
            /// Placed by hand; the index in the route's stops.
            case stop(Int)
            /// A point of a path.
            case spot(Int, of: Int)
        }
    }

    let samples: [Sample]
    let marks: [Mark]
    /// Where the camera's timer takes photos.
    let timed: [(place: MKMapPoint, isOnCross: Bool, isInZone: Bool)]
    /// Ground height at take-off.
    let home: Double
    /// Places in a survey to show what a photo covers, in metres flown: on one of the lines, and on the cross.
    let examples: [Double]

    var length: Double { samples.last?.along ?? 0 }

    init?(_ flight: Flight, plan: FlightPlan, ground: ElevationGrid, zones: ZoneCheck) {
        guard let home = ground.ground(at: plan.takeOff) else { return nil }
        let frame = LocalFrame(origin: plan.takeOff)
        let ceiling = plan.limits.ceiling - ground.source.margin + 0.05
        var stops: [Coordinate] = []
        if case .points(let route) = plan.route { stops = route.stops.map(\.place) }
        var drawn: [PathRoute.Path] = []
        if case .paths(let route) = plan.route { drawn = route.paths }

        var samples: [Sample] = [], marks: [Mark] = [], lineEnds: [Double] = [], crossEnds: [Double] = []
        var along = 0.0, nextStop = 0
        for (index, waypoint) in flight.waypoints.enumerated() {
            let here = frame.point(waypoint.place)
            if let below = ground.ground(at: waypoint.place), index > 0, index < flight.waypoints.count - 1 {
                var kind = waypoint.action == .photo ? Mark.Kind.photo : .added
                // The planner keeps stops in order and adds its own points between them.
                if let match = stops.indices.dropFirst(nextStop).first(where: {
                    let stop = frame.point(stops[$0])
                    return hypot(stop.x - here.x, stop.y - here.y) < 0.01
                }), waypoint.stops {
                    kind = .stop(match)
                    nextStop = match + 1
                }
                if let spot = waypoint.spot, let pass = waypoint.pass, flight.waypoints[index - 1].spot != spot || flight.waypoints[index - 1].pass != pass { kind = .spot(spot, of: pass) }
                marks.append(Mark(along: along, ground: below, height: waypoint.height + home, place: MKMapPoint(waypoint.place), kind: kind,
                                  isOnCross: waypoint.cross != nil))
                if waypoint.stops { if waypoint.cross == nil { lineEnds.append(along) } else { crossEnds.append(along) } }
            }
            guard index + 1 < flight.waypoints.count else { break }
            let next = flight.waypoints[index + 1], there = frame.point(next.place)
            // Points placed by hand can be far enough apart for the curve the drone flies to show.
            var way: [(point: Point, height: Double, along: Double)] = []
            if drawn.isEmpty {
                let length = hypot(there.x - here.x, there.y - here.y), steps = max(1, Int((length / 2).rounded(.up)))
                way = (0...steps).map { step in
                    let t = Double(step) / Double(steps)
                    return (Point(here.x + (there.x - here.x) * t, here.y + (there.y - here.y) * t), waypoint.height + (next.height - waypoint.height) * t, length * t)
                }
            } else {
                for (place, height) in flight.way(after: index) {
                    let point = frame.point(place)
                    way.append((point, height, way.last.map { $0.along + $0.point.distance(to: point) } ?? 0))
                }
            }
            let length = way[way.count - 1].along, lowest = plan.tripLimits.lowest(from: waypoint, to: next, over: ground.source) - 0.05
            let isTooClose = flight.check.isTooClose(after: index), pass = waypoint.pass == next.pass ? next.pass : nil
            let spots = pass.flatMap { pass in drawn.indices.contains(pass) ? Self.spots(after: index, in: flight.waypoints, of: drawn[pass], frame) : nil }
            for step in (index == 0 ? 0 : 1)..<way.count {
                let (point, up, far) = way[step], t = length > 0 ? far / length : 1
                let place = frame.coordinate(point), last = way[max(step - 1, 0)].point, ahead = way[max(step, 1)].point - (step > 0 ? last : way[0].point)
                guard let below = ground.ground(at: place) else { continue }
                let height = up + home
                let bearing = switch next.facing {
                case .place(let target, _): Self.bearing(frame.point(target) - point)
                case .path: Self.bearing(ahead)
                case .bearing(let end): if case .bearing(let start) = waypoint.facing { start + remainder(end - start, 360) * t } else { end }
                }
                samples.append(Sample(along: along + far, ground: below, height: height, place: MKMapPoint(place), marked: ground.marked(at: place, for: plan),
                                      top: ground.top(at: place, for: plan), isOutside: height - below > ceiling || height - below < lowest || isTooClose,
                                      isInZone: zones.isClosed(place, aboveGround: height - below, ground: below),
                                      pass: pass, spots: spots.map { spots in (spots.after, spots.from + (spots.to - spots.from) * t) },
                                      isClimbing: waypoint.over != nil && next.over != nil, bearing: bearing, tilt: waypoint.tilt + (next.tilt - waypoint.tilt) * t,
                                      isOnCross: waypoint.isOnCross(to: next)))
            }
            along += length
        }
        guard samples.count > 1 else { return nil }
        self.samples = samples
        self.marks = marks
        self.home = home
        let aboveGround = if case .survey(let survey) = plan.route { survey.height } else { 0.0 }
        timed = flight.timed.map { photo in
            (MKMapPoint(photo.place), photo.isOnCross, zones.isClosed(photo.place, aboveGround: aboveGround, ground: ground.ground(at: photo.place) ?? 0))
        }
        // Away from the middle of the area, where the two would cover each other and the cross's handle.
        func example(_ ends: [Double], line: Int, _ share: Double) -> Double? {
            line * 2 + 1 < ends.count ? ends[line * 2] + (ends[line * 2 + 1] - ends[line * 2]) * share : nil
        }
        examples = [example(lineEnds, line: lineEnds.count * 3 / 16, 0.25), example(crossEnds, line: 0, 0.75)].compactMap(\.self)
    }

    private static func bearing(_ way: Point) -> Double { atan2(way.x, way.y) * 180 / .pi }

    /// The points of a path that a waypoint and the next are between, in the order they are in it, and how far along from one to the other each of the two is.
    private static func spots(after index: Int, in waypoints: [Waypoint], of path: PathRoute.Path, _ frame: LocalFrame) -> (after: Int, from: Double, to: Double)? {
        guard let first = waypoints[index].spot, let end = waypoints.indices.dropFirst(index + 1).first(where: { waypoints[$0].spot != first && waypoints[$0].spot != nil }),
              let second = waypoints[end].spot, waypoints[end].pass == waypoints[index].pass, path.spots.indices.contains(first), path.spots.indices.contains(second) else { return nil }
        let count = path.spots.count, isForward = second == first + 1 || path.isClosed && second == (first + 1) % count
        let a = frame.point(path.place(of: first)), b = frame.point(path.place(of: second)), whole = max(a.distance(to: b), 0.01)
        let shares = [index, index + 1].map { min(max(a.distance(to: frame.point(waypoints[$0].place)) / whole, 0), 1) }
        return isForward ? (first, shares[0], shares[1]) : (second, 1 - shares[0], 1 - shares[1])
    }

    /// Corners of the ground a survey's photo covers from somewhere along the flight, taking the
    /// ground there as level.
    func footprint(at along: Double, _ survey: Survey, _ shape: SurveyShape) -> [MKMapPoint]? {
        guard let index = samples.indices.dropFirst().first(where: { samples[$0].along >= along }) else { return nil }
        let here = samples[index], last = samples[index - 1].place
        let ahead = (x: here.place.x - last.x, y: here.place.y - last.y), length = hypot(ahead.x, ahead.y)
        guard length > 0 else { return nil }
        let scale = MKMapPointsPerMeterAtLatitude(here.place.coordinate.latitude) / length
        let down = -(here.isOnCross ? Survey.crossTilt : survey.tilt) * .pi / 180
        let across = shape.coversAcross / 2 / survey.height, up = shape.coversAlong / 2 / survey.height
        return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { x, y in
            let reach = here.aboveGround / (sin(down) - y * up * cos(down)) * scale
            let forward = (cos(down) + y * up * sin(down)) * reach, side = x * across * reach
            return MKMapPoint(x: here.place.x + forward * ahead.x - side * ahead.y, y: here.place.y + forward * ahead.y + side * ahead.x)
        }
    }

    func sample(at along: Double) -> Sample {
        var low = 0, high = samples.count - 1
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].along < along { low = middle + 1 } else { high = middle }
        }
        return samples[low]
    }

    func mark(forStop index: Int) -> Mark? { marks.first { $0.kind == .stop(index) } }
    func mark(forSpot spot: Int, of path: Int) -> Mark? { marks.first { $0.kind == .spot(spot, of: path) } }
}

extension MKMapPoint {
    init(_ c: Coordinate) { self.init(CLLocationCoordinate2D(c)) }
}

extension CLLocationCoordinate2D {
    init(_ c: Coordinate) { self.init(latitude: c.latitude, longitude: c.longitude) }
}

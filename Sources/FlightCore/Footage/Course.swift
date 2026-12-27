import Foundation

/// A plan's flights as the drone flies them, cut into the rings, rows, lines or paths that take the photos. Leaves out the trips there and back.
public struct Course: Sendable {
    /// One ring, row or line, or a whole route of points.
    public struct Leg: Sendable {
        /// From 1, the way the plan numbers them.
        public let number: Int
        /// What close-ups are of. Nil for the plan's own rings, rows and lines.
        public let closeUp: CloseUpPass.Kind?
        public let flight: Int
        /// Metres along the course.
        public let along: ClosedRange<Double>
        /// How many photos the plan takes on it.
        public let photos: Int
        /// Where each of them goes, in metres along the course. Empty when the camera's timer decides that, and for video.
        public let planned: [Double]
        /// Enough video frames for a model or a splat.
        public let frames: Int
        /// How much of the leg a video frame sees, in metres. Nil for a ring, which goes by the angle instead.
        public let covers: Double?

        public var length: Double { along.upperBound - along.lowerBound }
    }

    public struct Node: Sendable {
        public let point: Point
        /// Above take-off.
        public let up: Double
        public let tilt: Double
        /// Which way the camera faces.
        public let bearing: Double
        public let along: Double
        /// From the start of the first leg, as planned.
        public let seconds: Double
        /// Nil between legs, up to where one starts.
        public let leg: Int?
    }

    /// About a metre apart.
    public let nodes: [Node]
    public let legs: [Leg]
    /// "ring", "row", "line", "path" or "route".
    public let noun: String
    /// The flights it is made of.
    public let mission: Mission
    /// Metres from take-off.
    public let frame: LocalFrame
    /// Ground height at take-off, above sea level.
    public let home: Double
    /// Each flight's nodes.
    let flights: [Range<Int>]

    public init(_ plan: FlightPlan, _ mission: Mission, over ground: ElevationGrid) {
        let frame = LocalFrame(origin: plan.takeOff), passes = plan.passes, closeUps = mission.closeUps?.passes ?? []
        let spacing = (plan.route.subject as? Orbit)?.closeUps.flatMap { wanted in (try? plan.camera().1).map(wanted.spacing) }
        let noun: String, middle: Point?
        switch plan.route {
        case .orbit(let orbit): (noun, middle) = ("ring", frame.point(orbit.centre))
        case .tower(let tower): (noun, middle) = ("ring", frame.point(tower.centre))
        case .facade: (noun, middle) = ("row", nil)
        case .survey: (noun, middle) = ("line", nil)
        case .points: (noun, middle) = ("route", nil)
        case .paths: (noun, middle) = ("path", nil)
        }

        var nodes: [Node] = [], flights: [Range<Int>] = [], legs: [Leg] = []
        var along = 0.0, seconds = 0.0
        for (index, flight) in mission.flights.enumerated() {
            let waypoints = flight.waypoints, keys = Self.legs(of: waypoints, on: plan.route, frame: frame)
            guard let first = keys.firstIndex(where: { $0 != nil }), let last = keys.lastIndex(where: { $0 != nil }) else { continue }
            let start = nodes.count, begun = seconds
            var photos: [Double] = [], ended = seconds
            /// The leg being flown: what the plan calls it, and where it started.
            var open: (key: Int, along: Double, seconds: Double, height: Double)?
            func close() {
                guard let leg = open, along > leg.along else { return }
                let length = along - leg.along, planned = photos.filter { $0 >= leg.along - 0.01 && $0 <= along + 0.01 }
                let count: Int, frames: Int, covers: Double?
                let close = closeUps.indices.contains(leg.key - passes.count) && plan.route.subject != nil ? closeUps[leg.key - passes.count] : nil
                if let close, let spacing {
                    count = planned.isEmpty ? close.spots.count : planned.count
                    // A video frame every time a photo would be taken.
                    covers = spacing * 5
                } else if passes.indices.contains(leg.key), plan.route.subject != nil {
                    // A row split over two flights shares its photos.
                    let whole = mission.flights.reduce(0) { $0 + Self.length(of: leg.key, in: $1, frame) }
                    let share = noun == "row" ? min(1, length / max(whole, 1)) : 1
                    count = planned.isEmpty ? max(1, Int((Double(passes[leg.key].photos) * share).rounded())) : planned.count
                    covers = noun == "ring" ? nil : passes[leg.key].coversAcross
                } else if case .survey = plan.route {
                    let interval = mission.camera.photo.interval
                    count = planned.isEmpty ? Int((ended - begun) / interval) - Int(((leg.seconds - begun) / interval).rounded(.up)) + 1 : planned.count
                    // A video frame is as wide as a photo but not as tall.
                    covers = (mission.survey?.coversAcross ?? 0) * 9 / 16
                } else {
                    let isTimed = planned.isEmpty && plan.route.capture == .timed
                    count = isTimed ? Int((ended - leg.seconds) / mission.camera.photo.interval) + 1 : planned.count
                    covers = (try? plan.camera().1).map { 2 * $0.across * leg.height * 9 / 16 }
                }
                // Every frame sees four fifths of what the last one did.
                frames = covers.map { max(2, Int((length / max($0 * 0.2, 0.5)).rounded(.up))) } ?? count
                legs.append(Leg(number: plan.route.capture == nil ? legs.count + 1 : leg.key + 1, closeUp: close?.kind, flight: index, along: leg.along...along,
                                photos: max(count, 0), planned: planned, frames: frames, covers: covers))
            }
            for i in first...last {
                let a = waypoints[i], b = waypoints[i + 1], from = frame.point(a.place), to = frame.point(b.place), key = keys[i]
                if a.action == .photo { photos.append(along) }
                if open?.key != key {
                    close()
                    open = key.map { ($0, along, seconds, a.aboveGround) }
                }
                // What the pilot placed themselves is seldom far enough apart to be flown straight, or even enough to be an arc.
                let bent: [SIMD3<Double>]? = if case .paths = plan.route, key != nil {
                    FlownCurve.points(waypoints.map { let point = frame.point($0.place); return SIMD3(point.x, point.y, $0.height) }, from: i, every: 1)
                } else { nil }
                let path = if let bent { bent.map { Point($0.x, $0.y) } }
                    else if let middle, key != nil, !a.isClose { Self.arc(from, to, around: middle) } else { Self.line(from, to) }
                let flying = FlightCheck.seconds(from: a, to: b, over: from.distance(to: to))
                for step in 0..<path.count {
                    let t = path.count > 1 ? Double(step) / Double(path.count - 1) : 0
                    // The last leg ended here.
                    if step == 0, i > first { continue }
                    let point = path[step], up = bent?[step].z ?? a.height + (b.height - a.height) * t
                    if let previous = nodes.last, nodes.count > start { along += hypot(previous.point.distance(to: point), up - previous.up) }
                    let bearing = if case .bearing(let start) = a.facing, case .bearing(let end) = b.facing {
                        // It turns a little at a time, the short way round.
                        (start + ((end - start + 540).truncatingRemainder(dividingBy: 360) - 180) * t + 360).truncatingRemainder(dividingBy: 360)
                    } else { switch b.facing {
                    case .bearing(let bearing): bearing
                    case .place(let place, _): point.bearing(to: frame.point(place))
                    case .path: from.bearing(to: to)
                    } }
                    nodes.append(Node(point: point, up: up, tilt: a.tilt + (b.tilt - a.tilt) * t, bearing: bearing, along: along,
                                      seconds: seconds + flying * t, leg: key == nil || step == 0 ? nil : legs.count))
                }
                seconds += flying
                ended = seconds
                if i == last, b.action == .photo { photos.append(along) }
                if b.stops { seconds += FlightCheck.stop }
            }
            close()
            flights.append(start..<nodes.count)
            along += 1
            seconds += 10
        }
        (self.nodes, self.legs, self.noun, self.mission, self.frame, self.flights) = (nodes, legs, noun, mission, frame, flights)
        home = ground.ground(at: plan.takeOff) ?? 0
    }

    /// Whether a place along the course is within a second or two of a flight's start.
    func starts(_ flight: Int, at along: Double) -> Bool { along - nodes[flights[flight].lowerBound].along < 10 }
    func ends(_ flight: Int, at along: Double) -> Bool { nodes[flights[flight].upperBound - 1].along - along < 10 }

    /// Which ring, row or line the drone is on from each waypoint to the next.
    private static func legs(of waypoints: [Waypoint], on route: Route, frame: LocalFrame) -> [Int?] {
        let ways = zip(waypoints, waypoints.dropFirst())
        switch route {
        case .orbit, .tower, .facade, .paths: return ways.map { $0.pass != nil && $0.pass == $1.pass ? $0.pass : nil }
        case .survey:
            // The drone stops at both ends of every line, and nowhere else on the way.
            var line = 0, isOn = false
            return waypoints.indices.dropLast().map { index in
                if index > 0, waypoints[index].stops {
                    isOn.toggle()
                    if isOn { line += 1 }
                }
                return isOn ? line : nil
            }
        case .points(let points):
            // The planner's own points above take-off come before the first stop and after the last.
            guard let end = points.stops.last.map({ frame.point($0.place) }),
                  let last = waypoints.indices.dropLast().last(where: { frame.point(waypoints[$0].place).distance(to: end) < 0.5 }) else { return [] }
            return waypoints.indices.dropLast().map { $0 >= 1 && $0 < last || last <= 1 && $0 == 0 ? 0 : nil }
        }
    }

    private static func length(of pass: Int, in flight: Flight, _ frame: LocalFrame) -> Double {
        zip(flight.waypoints, flight.waypoints.dropFirst()).reduce(0) { total, way in
            way.0.pass == pass && way.1.pass == pass ? total + frame.point(way.0.place).distance(to: frame.point(way.1.place)) : total
        }
    }

    private static func line(_ a: Point, _ b: Point) -> [Point] {
        let steps = max(1, Int(a.distance(to: b).rounded(.up)))
        return (0...steps).map { a + (b - a) * (Double($0) / Double(steps)) }
    }

    /// DJI Fly turns a ring's corners into a circle. A Mini 5 Pro flew within 20 cm of this, on rings with a waypoint every 30°.
    private static func arc(_ a: Point, _ b: Point, around middle: Point) -> [Point] {
        let from = middle.bearing(to: a), turn = (middle.bearing(to: b) - from + 540).truncatingRemainder(dividingBy: 360) - 180
        let near = middle.distance(to: a), far = middle.distance(to: b)
        let steps = max(1, Int((abs(turn) * .pi / 180 * max(near, far)).rounded(.up)))
        return (0...steps).map { step in
            let t = Double(step) / Double(steps)
            return middle + Point(0, near + (far - near) * t).rotated(clockwise: from + turn * t)
        }
    }

    // MARK: Places along it

    /// The course at some distance along it.
    public func node(at along: Double) -> Node { between(along, \.along) }
    /// The course at some time after the first leg starts, as planned.
    public func node(after seconds: Double) -> Node { between(seconds, \.seconds) }

    private func between(_ value: Double, _ key: KeyPath<Node, Double>) -> Node {
        var low = 0, high = nodes.count - 1
        while low < high {
            let middle = (low + high) / 2
            if nodes[middle][keyPath: key] < value { low = middle + 1 } else { high = middle }
        }
        let b = nodes[low], a = nodes[max(low - 1, 0)], gap = b[keyPath: key] - a[keyPath: key]
        let t = gap > 0 ? min(max((value - a[keyPath: key]) / gap, 0), 1) : 1
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        return Node(point: a.point + (b.point - a.point) * t, up: mix(a.up, b.up), tilt: mix(a.tilt, b.tilt), bearing: b.bearing,
                    along: mix(a.along, b.along), seconds: mix(a.seconds, b.seconds), leg: b.leg)
    }

    /// "Ring 3".
    public func name(of leg: Int) -> String {
        if let closeUp = legs[leg].closeUp { return closeUp == .roof ? "Roof edges" : "Walls" }
        return noun == "route" ? "Route" : "\(noun.capitalized) \(legs[leg].number)"
    }
}

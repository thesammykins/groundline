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
        /// Over the ceiling or under the clearance.
        let isOutside: Bool
        /// The orbit's ring this is part of.
        let ring: Int?

        var aboveGround: Double { height - ground }
    }

    struct Mark: Sendable {
        let along: Double
        let ground: Double
        let height: Double
        let place: MKMapPoint
        let kind: Kind

        enum Kind: Sendable, Equatable {
            case photo
            /// Added to keep a leg at its height above the ground.
            case added
            /// Placed by hand; the index in the route's stops.
            case stop(Int)
        }
    }

    let samples: [Sample]
    let marks: [Mark]
    /// Ground height at take-off.
    let home: Double

    var length: Double { samples.last?.along ?? 0 }

    init?(_ flight: Flight, plan: FlightPlan, ground: ElevationGrid) {
        guard let home = ground.ground(at: plan.takeOff) else { return nil }
        let frame = LocalFrame(origin: plan.takeOff)
        let ceiling = plan.limits.ceiling - ground.source.margin + 0.05
        var stops: [Coordinate] = []
        if case .points(let route) = plan.route { stops = route.stops.map(\.place) }

        var samples: [Sample] = [], marks: [Mark] = []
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
                marks.append(Mark(along: along, ground: below, height: waypoint.height + home, place: MKMapPoint(waypoint.place), kind: kind))
            }
            guard index + 1 < flight.waypoints.count else { break }
            let next = flight.waypoints[index + 1], there = frame.point(next.place)
            let length = hypot(there.x - here.x, there.y - here.y)
            let steps = max(1, Int((length / 2).rounded(.up)))
            let lowest = plan.tripLimits.lowest(from: waypoint, to: next, over: ground.source) - 0.05
            for step in (index == 0 ? 0 : 1)...steps {
                let t = Double(step) / Double(steps)
                let place = frame.coordinate(Point(here.x + (there.x - here.x) * t, here.y + (there.y - here.y) * t))
                guard let below = ground.ground(at: place) else { continue }
                let height = waypoint.height + (next.height - waypoint.height) * t + home
                samples.append(Sample(along: along + length * t, ground: below, height: height, place: MKMapPoint(place),
                                      isOutside: height - below > ceiling || height - below < lowest,
                                      ring: waypoint.ring == next.ring ? next.ring : nil))
            }
            along += length
        }
        guard samples.count > 1 else { return nil }
        self.samples = samples
        self.marks = marks
        self.home = home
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
}

extension MKMapPoint {
    init(_ c: Coordinate) { self.init(CLLocationCoordinate2D(c)) }
}

extension CLLocationCoordinate2D {
    init(_ c: Coordinate) { self.init(latitude: c.latitude, longitude: c.longitude) }
}

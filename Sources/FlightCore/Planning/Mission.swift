import Foundation

/// A plan worked out over real ground, ready to check and write.
public struct Mission: Sendable {
    public internal(set) var flights: [Flight]
    /// Which flights each battery flies, in order. Flights often end at the most waypoints one can have, long before the battery does.
    public internal(set) var batteries: [Range<Int>]
    public let elevation: ElevationSource
    public let camera: CameraSettings
    /// Nil for routes other than surveys.
    public let survey: SurveyShape?
    /// Every zone a flight passes through, whether or not that stops it.
    public let zones: Set<Zone.ID>
    /// The straight line home that goes furthest over a height limit, or comes closest to one.
    public let wayHome: WayHome?
    /// The least any straight line home has below it. The clearance, unless the whole flight is higher.
    public let lowestWayHome: Double
    /// Nil unless the plan has them.
    public let closeUps: CloseUpRoute?
    /// Why the close-ups the plan asks for aren't in it.
    public let closeUpProblem: PlanError?

    public var isReady: Bool { closeUpProblem == nil && flights.allSatisfy { $0.check.blocking.isEmpty } }
    /// The flying time of all the flights together.
    public var minutes: Double { flights.reduce(0) { $0 + $1.check.minutes } }

    /// What tells a flight from the others, here and in DJI Fly. B1a and B1b share the first battery, and B2 has the second to itself.
    /// Nil for a plan with one flight.
    public func label(of flight: Int) -> String? {
        guard flights.count > 1, let battery = batteries.firstIndex(where: { $0.contains(flight) }) else { return nil }
        let place = UInt8(flight - batteries[battery].lowerBound)
        return "B\(battery + 1)" + (batteries[battery].count > 1 ? String(UnicodeScalar(UInt8(ascii: "a") + place)) : "")
    }

    /// The zone that stops this mission and leaves it the least room, on which flights, and whether they are all in it all the way.
    public var closedZone: (zone: Zone, limit: Double, isWhole: Bool, flights: [Int])? {
        func find(_ flight: Flight) -> [(zone: Zone, limit: Double, isWhole: Bool)] {
            flight.check.blocking.compactMap { if case .inZone(let zone, let limit, let isWhole) = $0 { (zone, limit, isWhole) } else { nil } }
        }
        guard let first = flights.flatMap(find).min(by: { $0.limit < $1.limit }) else { return nil }
        let found = flights.indices.compactMap { index in find(flights[index]).first { $0.zone.id == first.zone.id }.map { (index, $0.isWhole) } }
        return (first.zone, first.limit, found.count == flights.count && found.allSatisfy(\.1), found.map(\.0))
    }

    /// Where the drone climbs to clear something on the map.
    public struct Climbs: Sendable {
        public let over: Obstacle
        /// How many times it does.
        public let places: Int
        /// The rings or rows that do, in order.
        public let passes: [Int]
        /// The highest it goes for that, above the ground.
        public let top: Double
    }

    /// For each kind of thing on the map that makes it climb.
    public var climbs: [Climbs] {
        [Obstacle.tree, .building, .wire].compactMap { kind -> Climbs? in
            let over = flights.flatMap(\.waypoints).filter { $0.over == kind }
            let places = flights.reduce(0) { count, flight in count + zip([nil] + flight.waypoints.map(\.over), flight.waypoints.map(\.over)).count { $0 != kind && $1 == kind } }
            return over.map(\.aboveGround).max().map { Climbs(over: kind, places: places, passes: Set(over.compactMap(\.pass)).sorted(), top: $0) }
        }
    }

    /// Height to set for Return to Home in DJI Fly, high enough for every flight.
    public var returnHeight: Double { flights.map(\.check.returnHeight).max() ?? 0 }

    /// Max Altitude to set in DJI Fly, with room for the route and for Return to Home.
    public var maxAltitude: Double {
        (max(flights.map(\.check.highestAboveTakeOff).max() ?? 0, returnHeight) + 10).rounded(.up)
    }
}

/// One of the straight lines Return to Home can fly.
public struct WayHome: Sendable {
    /// Where on the route it starts.
    public let start: Coordinate
    public let aboveGround: Double
    public let limit: Double
    /// The zone that sets the limit. Nil for the ceiling.
    public let zone: Zone?

    public var isOver: Bool { over > 0 }
    var over: Double { aboveGround - limit }
}

/// What to set in DJI Fly by hand. No mission file seen so far holds any of it.
public struct CameraSettings: Sendable {
    public let lens: Lens
    public let photo: PhotoMode
    public let capture: Capture
    /// The slowest that keeps photos sharp, as the 400 in 1/400 s. Nil when the drone stops for each one.
    public let shutter: Int?
}

/// One mission in DJI Fly: takes off, flies, comes back over the take-off point and lands.
public struct Flight: Sendable {
    public let waypoints: [Waypoint]
    public internal(set) var check: FlightCheck
    /// Photos taken by the mission or by the camera's timer. Nil for video.
    public let photos: Int?
    /// Where the timer takes a timed survey's photos.
    public let timed: [TimedPhoto]

    /// Whether this is a flight of close-ups, which never share one with rings.
    public var isClose: Bool { waypoints.contains(where: \.isClose) }

    /// The curve the drone really flies from a waypoint to the next, a couple of metres at a time, and how high above take-off that is.
    public func way(after waypoint: Int) -> [(place: Coordinate, height: Double)] {
        let first = max(waypoint - 1, 0), near = waypoints[first...min(waypoint + 2, waypoints.count - 1)], frame = LocalFrame(origin: waypoints[waypoint].place)
        let route = near.map { let p = frame.point($0.place); return SIMD3(p.x, p.y, $0.height) }
        return FlownCurve.points(route, from: waypoint - first, every: 2).map { (frame.coordinate(Point($0.x, $0.y)), $0.z) }
    }

    /// How many of the photos are on a map's cross, with the camera tilted.
    public var photosOnCross: Int {
        waypoints.count { $0.action == .photo && $0.cross != nil } + timed.count(where: \.isOnCross)
    }
}

public struct TimedPhoto: Sendable {
    public let place: Coordinate
    /// The timer cannot be stopped between lines, so it also fires in the turns.
    public let isInTurn: Bool
    public let isOnCross: Bool
}

public struct Waypoint: Sendable {
    public let place: Coordinate
    /// Above take-off, in metres. This is the only height DJI Fly understands.
    public let height: Double
    /// Above the ground directly below.
    public let aboveGround: Double
    public let speed: Double
    public let tilt: Double
    public let facing: Facing
    public let action: CameraAction?
    /// Comes to rest here rather than flying through.
    public let stops: Bool
    /// The ring or row this is part of.
    public let pass: Int?
    /// Which of a map's two cross lines this is part of.
    public let cross: Int?
    /// Close to a building, at a height worked out from what stands around it.
    public let isClose: Bool
    /// What it is higher than it would be to clear: a power line, or something the pilot put on the map.
    public let over: Obstacle?
    /// The point of a path that this is at, or was at last.
    public let spot: Int?
    /// On the way from one path to the next.
    public let isJoin: Bool

    /// Whether the leg to the next waypoint is on one of the cross's lines, not in the turn between them.
    public func isOnCross(to next: Waypoint) -> Bool { cross != nil && cross == next.cross }
}

private extension Zone {
    func warning(limit: Double, isWhole: Bool) -> String {
        let flight = isWhole ? "This flight is" : "Part of this flight is"
        return switch kind {
        case .airport where limit > 0: "Within 5.5 km of \(name), this drone must stay under \(Int(limit)) m."
        case .airport: "\(flight) in the no-fly zone around \(name)."
        case .approach where limit > 0: "Where planes come in to \(name), drones must stay under \(Int(limit)) m."
        case .approach: "\(flight) where planes come in to \(name)."
        case .restricted where isAlwaysInUse: "\(flight) in the \(name) restricted area. Drones can’t enter without approval."
        case .restricted: "\(flight) in the \(name) restricted area. Drones can’t enter while it’s in use."
        case .park: "\(flight) over \(name). Drones need a permit there."
        case .helipad: "\(flight) near the \(name) helipad."
        }
    }
}

/// DJI Fly does one of these at a waypoint, never two.
public enum CameraAction: Sendable {
    case photo
    case startVideo
    case stopVideo
}

public enum FlightIssue: Error, Sendable, Equatable {
    case aboveCeiling(Double, limit: Double, waypoint: Int)
    case belowClearance(Double, limit: Double, waypoint: Int)
    /// How far from something, what it is and how tall.
    case tooClose(Double, to: Obstacle, Double, limit: Double, waypoint: Int)
    case belowTakeOff(Double, waypoint: Int)
    /// How tall whatever stands there is.
    case takeOffCovered(Double)
    /// A power line, or something the pilot put on the map.
    case takeOffBeside(Obstacle)
    case beyondDJILimit(Double)
    case noGroundData(waypoint: Int)
    /// Goes past the edge of a site, so nobody knows what stands there. Whether the site came from footage.
    case beyondSite(isFootage: Bool)
    case tooManyWaypoints(Int)
    case tooLong(minutes: Double, limit: Double)
    /// `limit` is how high above the ground the drone may still fly there.
    case inZone(Zone, limit: Double, isWhole: Bool)

    public var message: String {
        guard let waypoint else { return summary }
        return "\(summary) This is at waypoint \(waypoint + 1)."
    }

    private var waypoint: Int? {
        switch self {
        case .aboveCeiling(_, _, let at), .belowClearance(_, _, let at), .tooClose(_, _, _, _, let at), .belowTakeOff(_, let at), .noGroundData(let at): at
        case .takeOffCovered, .takeOffBeside, .beyondSite, .beyondDJILimit, .tooManyWaypoints, .tooLong, .inZone: nil
        }
    }

    /// What is wrong, without the waypoint. Waypoints include ones the planner added, so their
    /// numbers mean nothing next to points placed by hand.
    public var summary: String {
        func m(_ value: Double) -> String { "\(Int(value.rounded())) m" }
        func tenths(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(1)))) m" }
        // Heights round away from the limit they break, so 118.3 m never reads as the 118 m allowed.
        return switch self {
        case .aboveCeiling(let height, let limit, _):
            "Reaches \(m(height.rounded(.up))) above the ground. The limit here is \(m(limit))."
        case .belowClearance(let height, let limit, _):
            "Drops to \(m(height.rounded(.down))) above the ground. The least here is \(m(limit))."
        case .tooClose(let away, let kind, let height, let limit, _):
            "Comes within \(tenths(away)) of \(kind.name(height)). Keep \(tenths(limit)) away."
        case .belowTakeOff:
            "The drone can’t fly below where it takes off, and this route does. Take off from lower ground."
        case .takeOffCovered(let height):
            "Something \(m(height)) tall stands where the drone takes off. Take off from open ground."
        case .takeOffBeside(let kind):
            "\(kind.name(0).prefix(1).uppercased() + kind.name(0).dropFirst()) is too close to where the drone takes off. Take off further away from it."
        case .beyondDJILimit(let height):
            "Climbs \(m(height)) above take-off. DJI drones stop at 500 m."
        case .noGroundData:
            "Part of the route has no ground heights."
        case .beyondSite(let isFootage):
            "This goes further than the \(isFootage ? "footage" : "LiDAR") does, so Groundline can’t tell what stands there. Keep the paths and take-off closer in."
        case .tooManyWaypoints(let count):
            "Needs \(count) waypoints. Flights stop at \(FlightCheck.waypointLimit), because longer ones have frozen controllers."
        case .tooLong(let minutes, let limit):
            "Takes \(Int(minutes.rounded(.up))) minutes. Plan for \(Int(limit)) on one battery."
        case .inZone(let zone, let limit, let isWhole):
            zone.warning(limit: limit, isWhole: isWhole)
        }
    }
}

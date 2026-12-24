import Foundation

/// A plan worked out over real ground, ready to check and write.
public struct Mission: Sendable {
    public let flights: [Flight]
    public let elevation: ElevationSource
    public let camera: CameraSettings
    /// Nil for routes other than surveys.
    public let survey: SurveyShape?

    public var isReady: Bool { flights.allSatisfy { $0.check.blocking.isEmpty } }

    /// Height to set for Return to Home in DJI Fly, high enough for every flight.
    public var returnHeight: Double { flights.map(\.check.returnHeight).max() ?? 0 }

    /// How high above the ground Return to Home gets with that one setting. A flight that would
    /// have managed with a lower one gets higher than its own check says.
    public var returnAboveGround: Double { highestReturn?.aboveGround ?? 0 }

    /// The straight line home that gets highest above the ground: where it starts, and how high.
    public var highestReturn: (start: Coordinate, aboveGround: Double)? {
        let height = returnHeight
        return flights.flatMap { flight in
            [(flight.check.returnStart, flight.check.returnAboveGround), (flight.check.lowestReturnStart, height - flight.check.lowestOnReturn)]
        }.compactMap { start, aboveGround in start.map { ($0, aboveGround) } }.max { $0.1 < $1.1 }
    }

    /// Max Altitude to set in DJI Fly, with room for the route and for Return to Home.
    public var maxAltitude: Double {
        (max(flights.map(\.check.highestAboveTakeOff).max() ?? 0, returnHeight) + 10).rounded(.up)
    }
}

/// What to set in DJI Fly by hand. No mission file seen so far holds any of it.
public struct CameraSettings: Sendable {
    public let lens: Lens
    public let photo: PhotoMode
    public let capture: Capture
    /// The slowest that keeps photos sharp, as the 400 in 1/400 s. Nil when the drone stops for each one.
    public let shutter: Int?
}

/// One battery: takes off, flies, comes back over the take-off point and lands.
public struct Flight: Sendable {
    public let waypoints: [Waypoint]
    public let check: FlightCheck
    /// Photos taken by the mission or by the camera's timer. Nil for video.
    public let photos: Int?
    /// Where the timer takes a timed survey's photos.
    public let timed: [TimedPhoto]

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

    /// Whether the leg to the next waypoint is on one of the cross's lines, not in the turn between them.
    public func isOnCross(to next: Waypoint) -> Bool { cross != nil && cross == next.cross }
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
    case belowTakeOff(Double, waypoint: Int)
    case beyondDJILimit(Double)
    case noGroundData(waypoint: Int)
    case tooManyWaypoints(Int)
    case tooLong(minutes: Double, limit: Double)

    public var message: String {
        guard let waypoint else { return summary }
        return "\(summary) This is at waypoint \(waypoint + 1)."
    }

    private var waypoint: Int? {
        switch self {
        case .aboveCeiling(_, _, let at), .belowClearance(_, _, let at), .belowTakeOff(_, let at), .noGroundData(let at): at
        case .beyondDJILimit, .tooManyWaypoints, .tooLong: nil
        }
    }

    /// What is wrong, without the waypoint. Waypoints include ones the planner added, so their
    /// numbers mean nothing next to points placed by hand.
    public var summary: String {
        func m(_ value: Double) -> String { "\(Int(value.rounded())) m" }
        // Heights round away from the limit they break, so 118.3 m never reads as the 118 m allowed.
        return switch self {
        case .aboveCeiling(let height, let limit, _):
            "Reaches \(m(height.rounded(.up))) above the ground. The limit here is \(m(limit))."
        case .belowClearance(let height, let limit, _):
            "Drops to \(m(height.rounded(.down))) above the ground. The least here is \(m(limit))."
        case .belowTakeOff:
            "The drone can’t fly below where it takes off, and this route does. Take off from lower ground."
        case .beyondDJILimit(let height):
            "Climbs \(m(height)) above take-off. DJI drones stop at 500 m."
        case .noGroundData:
            "Part of the route has no ground heights."
        case .tooManyWaypoints(let count):
            "Needs \(count) waypoints. Flights stop at \(FlightCheck.waypointLimit), because longer ones have frozen controllers."
        case .tooLong(let minutes, let limit):
            "Takes \(Int(minutes.rounded(.up))) minutes. Plan for \(Int(limit)) on one battery."
        }
    }
}

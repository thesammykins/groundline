import Foundation

/// A plan worked out over real ground, ready to check and write.
public struct Mission: Sendable {
    public let flights: [Flight]
    public let elevation: ElevationSource
    /// Ground covered by one pixel, in metres. Nil for orbits, where it varies with distance.
    public let pixel: Double?
    /// Compass bearing the survey lines ended up on.
    public let bearing: Double?

    public var isReady: Bool { flights.allSatisfy { $0.check.blocking.isEmpty } }
}

/// One battery: takes off, flies, comes back over the take-off point and lands.
public struct Flight: Sendable {
    public let waypoints: [Waypoint]
    public let check: FlightCheck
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
    public let photo: Bool
    /// Comes to rest here rather than flying through.
    public let stops: Bool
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
        func m(_ value: Double) -> String { "\(Int(value.rounded())) m" }
        return switch self {
        case .aboveCeiling(let height, let limit, let at):
            "Reaches \(m(height)) above the ground after point \(at + 1). The most this ground data allows is \(m(limit))."
        case .belowClearance(let height, let limit, let at):
            "Drops to \(m(height)) above the ground after point \(at + 1). Your clearance is \(m(limit))."
        case .belowTakeOff(let height, let at):
            "Point \(at + 1) is \(m(height)) relative to take-off. DJI Fly needs at least 2 m, so take off from lower ground."
        case .beyondDJILimit(let height):
            "Climbs \(m(height)) above take-off. DJI drones stop at 500 m."
        case .noGroundData(let at):
            "There are no ground heights after point \(at + 1)."
        case .tooManyWaypoints(let count):
            "Needs \(count) waypoints. DJI Fly holds 200."
        case .tooLong(let minutes, let limit):
            "Takes \(Int(minutes.rounded(.up))) minutes. Plan for \(Int(limit)) on one battery."
        }
    }
}

import Foundation

/// Flies the finished waypoints over the ground, a metre at a time, without reusing anything
/// the planner worked out on the way.
public struct FlightCheck: Sendable {
    public private(set) var highestAboveGround = -Double.infinity
    public private(set) var lowestAboveGround = Double.infinity
    public private(set) var highestAboveTakeOff = -Double.infinity
    public private(set) var furthestFromTakeOff = 0.0
    public private(set) var distance = 0.0
    public private(set) var minutes = 0.0
    public private(set) var photos = 0
    /// Any of these stops the flight from being written.
    public private(set) var blocking: [FlightIssue] = []

    /// Height to set for Return to Home in DJI Fly. It clears the ground on the straight line
    /// home from everywhere on the route.
    public private(set) var returnHeight = 0.0
    /// How high above the ground that straight line gets. Only a lost signal, a low battery
    /// or the pilot starts it; the route itself flies back over the ground.
    public private(set) var returnAboveGround = 0.0
    /// The lowest ground on any straight line home, relative to take-off.
    private(set) var lowestOnReturn = 0.0

    static let climbRate = 3.0
    /// DJI Fly holds 200, but pilots report the RC 2 freezing on missions of 100 to 200.
    static let waypointLimit = 150

    init(_ waypoints: [Waypoint], takeOff: Coordinate, elevation: ElevationGrid, limits: Limits, plannedMinutes: Double) {
        let frame = LocalFrame(origin: takeOff)
        guard let home = elevation.ground(at: takeOff), let first = waypoints.first, let last = waypoints.last else {
            blocking = [.noGroundData(waypoint: 0)]
            return
        }
        let ceiling = limits.ceiling - elevation.source.margin
        var highest: (Double, Int)?, lowest: (Double, Int)?, missing: Int?

        func record(_ aboveGround: Double, _ index: Int) {
            if aboveGround > highestAboveGround { highestAboveGround = aboveGround; highest = (aboveGround, index) }
            if aboveGround < lowestAboveGround { lowestAboveGround = aboveGround; lowest = (aboveGround, index) }
        }

        var seconds = first.height / Self.climbRate + last.height / Self.climbRate
        for (index, waypoint) in waypoints.enumerated() {
            let here = frame.point(waypoint.place)
            highestAboveTakeOff = max(highestAboveTakeOff, waypoint.height)
            furthestFromTakeOff = max(furthestFromTakeOff, here.length)
            if waypoint.photo { photos += 1 }
            if waypoint.stops { seconds += 3 }
            guard index + 1 < waypoints.count else {
                if let ground = elevation.ground(at: waypoint.place) {
                    record(waypoint.height + home - ground, index)
                } else { missing = missing ?? index }
                break
            }
            let next = waypoints[index + 1]
            let there = frame.point(next.place)
            let length = here.distance(to: there)
            let steps = max(1, Int(length.rounded(.up)))
            for step in 0...steps {
                let t = Double(step) / Double(steps)
                guard let ground = elevation.ground(at: frame.coordinate(here + (there - here) * t)) else {
                    missing = missing ?? index
                    continue
                }
                record(waypoint.height + (next.height - waypoint.height) * t + home - ground, index)
            }
            distance += hypot(length, next.height - waypoint.height)
            seconds += max(length / waypoint.speed, abs(next.height - waypoint.height) / Self.climbRate)
        }
        minutes = seconds / 60

        for waypoint in waypoints {
            let from = frame.point(waypoint.place)
            let steps = max(1, Int(from.length / 5))
            for step in 0...steps {
                let place = frame.coordinate(from * (Double(step) / Double(steps)))
                if let ground = elevation.ground(at: place) {
                    returnHeight = max(returnHeight, ground - home + limits.clearance)
                    lowestOnReturn = min(lowestOnReturn, ground - home)
                }
            }
        }
        returnHeight = returnHeight.rounded(.up)
        for waypoint in waypoints {
            // DJI flies home at the set height, or at the current height when that is greater.
            let height = max(returnHeight, waypoint.height)
            let from = frame.point(waypoint.place)
            let steps = max(1, Int(from.length / 5))
            for step in 0...steps {
                let place = frame.coordinate(from * (Double(step) / Double(steps)))
                if let ground = elevation.ground(at: place) {
                    returnAboveGround = max(returnAboveGround, height + home - ground)
                }
            }
        }

        if let missing { blocking.append(.noGroundData(waypoint: missing)) }
        if let (height, at) = highest, height > ceiling + 0.05 {
            blocking.append(.aboveCeiling(height, limit: ceiling, waypoint: at))
        }
        if let (height, at) = lowest, height < limits.clearance - 0.05 {
            blocking.append(.belowClearance(height, limit: limits.clearance, waypoint: at))
        }
        if let (at, low) = waypoints.enumerated().min(by: { $0.element.height < $1.element.height }), low.height < 2 {
            blocking.append(.belowTakeOff(low.height, waypoint: at))
        }
        if highestAboveTakeOff > 500 { blocking.append(.beyondDJILimit(highestAboveTakeOff)) }
        if waypoints.count > Self.waypointLimit { blocking.append(.tooManyWaypoints(waypoints.count)) }
        if minutes > plannedMinutes { blocking.append(.tooLong(minutes: minutes, limit: plannedMinutes)) }
    }
}

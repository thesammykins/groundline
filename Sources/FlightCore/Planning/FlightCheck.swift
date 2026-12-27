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
    /// Any of these stops the flight from being written.
    public private(set) var blocking: [FlightIssue] = []

    /// Where a leg comes closer to something than it should, at its worst.
    struct TooClose: Sendable {
        let away, height, limit: Double
        let kind: Obstacle
        /// The waypoint the leg starts at.
        let waypoint: Int
        /// Where, and how high above take-off it would be clear.
        let place: Coordinate
        let needed: Double
    }
    private(set) var tooClose: [TooClose] = []

    /// Whether the leg after a waypoint comes too close to something.
    public func isTooClose(after waypoint: Int) -> Bool { tooClose.contains { $0.waypoint == waypoint } }

    /// Height to set for Return to Home in DJI Fly. It clears the ground on the straight line
    /// home from everywhere on the route.
    public private(set) var returnHeight = 0.0
    /// How high above the ground that straight line gets. Only a lost signal, a low battery
    /// or the pilot starts it; the route itself flies back over the ground.
    public private(set) var returnAboveGround = 0.0

    static let climbRate = 3.0
    /// Coming to rest at a waypoint and setting off again, in seconds.
    static let stop = 3.0

    static func seconds(from a: Waypoint, to b: Waypoint, over length: Double) -> Double {
        max(length / a.speed, abs(b.height - a.height) / climbRate)
    }
    /// DJI Fly holds 200, but pilots report the RC 2 freezing on missions of 100 to 200.
    static let waypointLimit = 150

    init(_ waypoints: [Waypoint], takeOff: Coordinate, elevation: ElevationGrid, obstacles: Obstacles?, limits: Limits, plannedMinutes: Double, needsSite: Bool = false) {
        let frame = LocalFrame(origin: takeOff)
        guard let home = elevation.ground(at: takeOff), let first = waypoints.first, let last = waypoints.last else {
            blocking = [.noGroundData(waypoint: 0)]
            return
        }
        let ceiling = limits.ceiling - elevation.source.margin
        var highest: (Double, Int)?, missing: Int?
        var lowest: (height: Double, limit: Double, at: Int)?, closest: (near: Obstacles.Near, point: Point, up: Double)?

        func record(_ aboveGround: Double, _ index: Int, limit: Double) {
            if aboveGround > highestAboveGround { highestAboveGround = aboveGround; highest = (aboveGround, index) }
            lowestAboveGround = min(lowestAboveGround, aboveGround)
            if aboveGround - limit < lowest.map({ $0.height - $0.limit }) ?? .infinity { lowest = (aboveGround, limit, index) }
        }

        func pass(_ point: Point, up: Double) {
            if let near = obstacles?.nearest(to: point, up: up), near.short > closest?.near.short ?? 0 { closest = (near, point, up) }
        }
        let route: [SIMD3<Double>] = obstacles == nil ? [] : waypoints.map { let p = frame.point($0.place); return SIMD3(p.x, p.y, $0.height) }

        var seconds = first.height / Self.climbRate + last.height / Self.climbRate
        for (index, waypoint) in waypoints.enumerated() {
            let here = frame.point(waypoint.place)
            highestAboveTakeOff = max(highestAboveTakeOff, waypoint.height)
            furthestFromTakeOff = max(furthestFromTakeOff, here.length)
            if waypoint.stops { seconds += Self.stop }
            guard index + 1 < waypoints.count else {
                if let ground = elevation.ground(at: waypoint.place) {
                    record(waypoint.height + home - ground, index, limit: limits.clearance)
                } else { missing = missing ?? index }
                break
            }
            let next = waypoints[index + 1]
            let there = frame.point(next.place)
            let length = here.distance(to: there)
            let steps = max(1, Int((waypoint.isClose || next.isClose ? length * 2 : length).rounded(.up)))
            let limit = limits.lowest(from: waypoint, to: next, over: elevation.source)
            for step in 0...steps {
                let t = Double(step) / Double(steps)
                let point = here + (there - here) * t, up = waypoint.height + (next.height - waypoint.height) * t
                pass(point, up: up)
                guard let ground = elevation.ground(at: frame.coordinate(point)) else {
                    missing = missing ?? index
                    continue
                }
                record(up + home - ground, index, limit: limit)
            }
            // It has to be clear on the curve the drone flies as well as on the straight line.
            if !route.isEmpty { for p in FlownCurve.points(route, from: index, every: 0.5) { pass(Point(p.x, p.y), up: p.z) } }
            if let (near, point, up) = closest, near.short > 0.1 {
                tooClose.append(TooClose(away: near.away, height: near.height, limit: near.limit, kind: near.kind, waypoint: index,
                                         place: frame.coordinate(point), needed: up + near.lift))
            }
            closest = nil
            distance += hypot(length, next.height - waypoint.height)
            seconds += Self.seconds(from: waypoint, to: next, over: length)
        }
        minutes = seconds / 60

        for waypoint in waypoints {
            let from = frame.point(waypoint.place)
            // A power line or a tree is narrow enough to fall between places further apart.
            let steps = max(1, Int(from.length / (obstacles?.hasMarked == true ? 1 : 5)))
            for step in 0...steps {
                let place = frame.coordinate(from * (Double(step) / Double(steps)))
                if let ground = elevation.ground(at: place) { returnHeight = max(returnHeight, ground - home + limits.clearance) }
                if let clear = obstacles?.lowest(at: from * (Double(step) / Double(steps))) { returnHeight = max(returnHeight, clear) }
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
                if let ground = elevation.ground(at: place) { returnAboveGround = max(returnAboveGround, height + home - ground) }
            }
        }

        // First, because every other height is measured from there.
        if let height = obstacles?.overTakeOff { blocking.append(.takeOffCovered(height)) }
        if let kind = obstacles?.besideTakeOff { blocking.append(.takeOffBeside(kind)) }
        if let missing { blocking.append(.noGroundData(waypoint: missing)) }
        if needsSite, !elevation.isSurveyed, let site = elevation.site { blocking.append(.beyondSite(isFootage: site.isFootage)) }
        if let (height, at) = highest, height > ceiling + 0.05 {
            blocking.append(.aboveCeiling(height, limit: ceiling, waypoint: at))
        }
        if let lowest, lowest.height < lowest.limit - 0.05 {
            blocking.append(.belowClearance(lowest.height, limit: lowest.limit, waypoint: lowest.at))
        }
        if let worst = tooClose.max(by: { $0.limit - $0.away < $1.limit - $1.away }) {
            blocking.append(.tooClose(worst.away, to: worst.kind, worst.height, limit: worst.limit, waypoint: worst.waypoint))
        }
        if let (at, low) = waypoints.enumerated().min(by: { $0.element.height < $1.element.height }), low.height < 2 {
            blocking.append(.belowTakeOff(low.height, waypoint: at))
        }
        if highestAboveTakeOff > 500 { blocking.append(.beyondDJILimit(highestAboveTakeOff)) }
        if waypoints.count > Self.waypointLimit { blocking.append(.tooManyWaypoints(waypoints.count)) }
        if minutes > plannedMinutes { blocking.append(.tooLong(minutes: minutes, limit: plannedMinutes)) }
    }

    mutating func block(_ issues: [FlightIssue]) { blocking = issues + blocking }
}

import Foundation

/// What stands around a plan, by where it is and how high it is from take-off.
struct Obstacles: Sendable {
    private let site: SiteModel
    /// From take-off to the middle of the site.
    private let shift: Point
    /// The ground at take-off, above the survey's own zero.
    private let home: Double
    /// How far the drone keeps from all of it.
    private let clearance: Clearance

    /// Nil without a survey that reaches everywhere the plan goes.
    init?(_ elevation: ElevationGrid, takeOff: Coordinate, for aircraft: Aircraft) {
        guard elevation.isSurveyed, let site = elevation.site else { return nil }
        let takeOff = LocalFrame(origin: site.origin).point(takeOff)
        guard let home = site.ground(at: takeOff) else { return nil }
        (self.site, shift, self.home, clearance) = (site, takeOff, home, aircraft.clearance(from: site))
    }

    /// How tall what stands over take-off is. Nil on open ground, which is also the only place the survey is sure of the ground's height.
    var overTakeOff: Double? {
        var tallest: Double?
        site.near(shift, 1) { cell, _ in
            if site.isTall(cell), let top = site.height(of: cell) { tallest = max(tallest ?? 0, top - Double(site.ground[cell])) }
        }
        return tallest
    }

    /// The lowest a drone may be here. Nil where the survey says nothing.
    func lowest(at p: Point) -> Double? {
        let low = site.lowest(at: p + shift, beside: nil, keeping: clearance) - home
        return low.isFinite ? low : nil
    }

    /// Something closer than a drone should get to it.
    struct Near {
        var away: Double
        /// How tall it is, and how far the drone should keep from it.
        let height, limit: Double
        let isBuilding: Bool
        /// How much higher the drone would have to be.
        let lift: Double

        var short: Double { limit - away }
    }

    /// What the drone is too close to by the most, if anything.
    func nearest(to p: Point, up: Double) -> Near? {
        var worst: Near?
        site.near(p + shift, clearance.furthest) { cell, across in
            guard site.isTall(cell), let top = site.height(of: cell) else { return }
            let limit = site.limit(cell, clearance), over = up + home - top
            let near = Near(away: hypot(across, max(over, 0)), height: top - Double(site.ground[cell]), limit: limit, isBuilding: site.isBuilding[cell],
                            lift: max(limit * limit - across * across, 0).squareRoot() - over)
            if near.short > worst?.short ?? 0 { worst = near }
        }
        return worst
    }
}

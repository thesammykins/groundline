import Foundation

/// What stands around a plan, by where it is and how high it is from take-off.
struct Obstacles: Sendable {
    private let site: SiteModel
    /// From take-off to the middle of the site.
    private let shift: Point
    /// The ground at take-off, above the survey's own zero.
    private let home: Double

    /// Nil without a survey that reaches everywhere the plan goes.
    init?(_ elevation: ElevationGrid, takeOff: Coordinate) {
        guard elevation.isSurveyed, let site = elevation.site else { return nil }
        let takeOff = LocalFrame(origin: site.origin).point(takeOff)
        guard let home = site.ground(at: takeOff) else { return nil }
        (self.site, shift, self.home) = (site, takeOff, home)
    }

    /// Metres to keep from all of it.
    var clearance: Double { site.clearance }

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
        let low = site.lowest(at: p + shift, beside: nil) - home
        return low.isFinite ? low : nil
    }

    /// The closest thing there is, when anything is closer than a drone should get, and how tall it is.
    func nearest(to p: Point, up: Double) -> (away: Double, height: Double)? {
        var best: (away: Double, height: Double)?
        site.near(p + shift, clearance) { cell, across in
            guard site.isTall(cell), let top = site.height(of: cell) else { return }
            let away = hypot(across, max(up + home - top, 0))
            if away < best?.away ?? clearance { best = (away, top - Double(site.ground[cell])) }
        }
        return best
    }
}

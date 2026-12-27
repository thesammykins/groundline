import Foundation

extension SiteModel {
    /// Every building it shows all the way round. Takes a moment, so keep what it gives.
    public var footprints: [Footprint] {
        let frame = LocalFrame(origin: origin)
        return Building.all(in: self).map { building in
            let heights = building.walls.map { $0.eave - $0.foot }.sorted()
            return Footprint(corners: building.walls.map { frame.coordinate($0.a) }, height: heights[heights.count / 2])
        }
    }
}

extension Thing {
    /// Nil for a tree.
    public var footprint: Footprint? { kind == .building ? Footprint(corners: outline.reversed(), height: height) : nil }
}

/// How well a flight sees one wall of a building.
public struct WallView: Sendable, Equatable {
    public let a, b: Coordinate
    /// What one pixel covers on it at best, in metres, for each stretch from one end to the other. Nil where fewer than three pictures see it.
    public let pixels: [Double?]

    /// Fine enough that getting any closer adds little.
    public static let fine = 0.01
}

extension Course {
    /// How well its legs see the walls of these buildings.
    public func views(of buildings: [Footprint], with plan: FlightPlan, over ground: ElevationGrid) -> [WallView] {
        guard let (_, camera) = try? plan.camera() else { return [] }
        let site = ground.isSurveyed ? ground.site : nil, siteFrame = site.map { LocalFrame(origin: $0.origin) }
        let shift = siteFrame.map { $0.point(frame.origin) } ?? Point(0, 0), below = site?.ground(at: shift) ?? 0
        /// The top of whatever stands at a place, above take-off.
        func top(_ p: Point) -> Double {
            let marked = (site?.marked ?? ground.marked).top(at: p + shift, withWires: false).map { $0 - (site == nil ? home : below) }
            let seen = site?.height(at: p + shift).map { $0 - below }
            return max(marked ?? -.infinity, seen ?? -.infinity)
        }
        // A picture every three metres is about what a video needs.
        let eyes = nodes.enumerated().filter { $0.element.leg != nil && $0.offset % 3 == 0 }.map(\.element)
        let half = atan(camera.across), tall = atan(camera.along)
        return buildings.flatMap { building in
            let corners = building.corners.map(frame.point)
            return zip(corners, corners.dropFirst() + corners.prefix(1)).map { a, b in
                let length = max(a.distance(to: b), 0.01), way = (b - a) * (1 / length), out = Point(way.y, -way.x), count = max(2, Int((length / 1.5).rounded()))
                let pixels = (0..<count).map { k -> Double? in
                    let p = a + (b - a) * ((Double(k) + 0.5) / Double(count)), up = (ground.ground(at: frame.coordinate(p)) ?? home) - home + building.aim
                    var best = Double.infinity, seen = 0
                    for eye in eyes {
                        let to = eye.point - p, away = to.length, over = eye.up - up, distance = hypot(away, over)
                        // Square enough on to be any use, and in the picture.
                        guard to.x * out.x + to.y * out.y > 0.42 * away, over < 1.2 * away, seen < 3 || camera.pixel(from: distance) < best else { continue }
                        let turn = abs(remainder(eye.bearing - eye.point.bearing(to: p), 360)) * .pi / 180, pitch = abs(-atan2(over, away) - eye.tilt * .pi / 180)
                        guard turn < half, pitch < tall else { continue }
                        // Nothing in the way, starting clear of the wall itself.
                        let steps = Int(away / 0.7)
                        guard steps < 2 || !(1..<steps).contains(where: { step in let t = Double(step) / Double(steps); return top(p + to * t) > up + over * t + 0.1 }) else { continue }
                        seen += 1
                        best = min(best, camera.pixel(from: distance))
                    }
                    return seen > 2 ? best : nil
                }
                return WallView(a: frame.coordinate(a), b: frame.coordinate(b), pixels: pixels)
            }
        }
    }
}

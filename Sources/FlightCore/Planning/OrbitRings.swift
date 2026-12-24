import Foundation

extension Orbit {
    /// The camera looks at half the subject's height.
    public var aim: Double { height / 2 }

    /// 5 m clear of a ball around the whole subject.
    public var nearest: Double { hypot(size, height / 2) + 5 }

    /// Wider than the app offers, to keep a damaged or hand-written file from being planned.
    var isValid: Bool {
        (1...50).contains(size) && (1...60).contains(height) && (0.001...0.1).contains(detail) && (12...120).contains(photosPerRing)
            && (1...10).contains(rings.count) && rings.allSatisfy { (-85 ... -5).contains($0.tilt) && (1...5).contains($0.spread) }
    }

    func shapes(camera: Camera, ceiling: Double) -> [PassShape] {
        let near = max(nearest, detail / camera.pixel(from: 1))
        return rings.map { ring in
            let distance = near * ring.spread
            var up = -ring.tilt * .pi / 180
            // A long lens would put a wide ring over the ceiling, so it looks along the ground more.
            if ring.spread > 1 { up = min(up, asin(min(max((ceiling - 20 - aim) / distance, 0), 1))) }
            let out = distance * cos(up)
            return .ring(tilt: -up * 180 / .pi, out: out, reach: out, height: aim + distance * sin(up), photos: photosPerRing,
                         camera: camera, capture: capture)
        }
    }

    func stations(camera: Camera, site: Site) throws(PlanError) -> [[Station]] {
        guard isValid else { throw .invalid("This orbit has a size, height, ring or detail that Groundline cannot fly") }
        return try site.rings(shapes(camera: camera, ceiling: site.limits.ceiling), around: centre, capture: capture)
    }
}

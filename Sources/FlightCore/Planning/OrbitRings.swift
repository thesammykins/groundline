import Foundation

/// Where one ring of an orbit flies over flat ground, and what its camera sees.
public struct RingShape: Sendable {
    public let tilt: Double
    /// From the middle of the subject, in metres.
    public let distance: Double
    public let radius: Double
    /// Above the ground at the centre.
    public let height: Double
    /// What one pixel covers at that distance, in metres.
    public let pixel: Double
    /// What a photo or video frame covers at that distance, in metres.
    public let coversAcross: Double
    public let coversAlong: Double
    /// Fewer than asked for on a small ring, where the drone cannot fly slowly enough to take them all.
    public let photos: Int
    public let speed: Double
}

public extension FlightPlan {
    /// The rings of an orbit, in order. Empty for other routes, and for an orbit that cannot be flown.
    var rings: [RingShape] {
        guard case .orbit(let orbit) = route, orbit.isValid, let (_, camera) = try? self.camera() else { return [] }
        return orbit.shapes(camera: camera, ceiling: limits.ceiling)
    }
}

extension Orbit {
    /// The camera looks at half the subject's height.
    public var aim: Double { height / 2 }

    /// Closest the camera gets to the middle: 5 m clear of a ball around the whole subject.
    public var nearest: Double { hypot(size, height / 2) + 5 }

    /// Wider than the app offers, to keep a damaged or hand-written file from being planned.
    var isValid: Bool {
        (1...50).contains(size) && (1...60).contains(height) && (0.001...0.1).contains(detail) && (12...120).contains(photosPerRing)
            && (1...10).contains(rings.count) && rings.allSatisfy { (-85 ... -5).contains($0.tilt) && (1...5).contains($0.spread) }
    }

    /// Points around a ring that takes no photos of its own.
    static let sparseSteps = 12

    fileprivate func shapes(camera: Camera, ceiling: Double) -> [RingShape] {
        let near = max(nearest, detail / camera.pixel(from: 1))
        return rings.map { ring in
            let distance = near * ring.spread
            var up = -ring.tilt * .pi / 180
            // A long lens would put a wide ring over the ceiling, so it looks along the ground more.
            if ring.spread > 1 { up = min(up, asin(min(max((ceiling - 20 - aim) / distance, 0), 1))) }
            let radius = distance * cos(up), pixel = camera.pixel(from: distance), length = 2 * .pi * radius
            let photos = min(photosPerRing, max(3, Int(length / camera.mode.interval / Site.slowest)))
            let speed = switch capture {
            case .photos, .timed: min(8, length / Double(photos) / camera.mode.interval)
            case .video: min(4, 0.5 * pixel * 500)  // Under half a pixel of movement at 1/500 s.
            }
            return RingShape(tilt: -up * 180 / .pi, distance: distance, radius: radius, height: aim + distance * sin(up), pixel: pixel,
                             coversAcross: 2 * camera.across * distance, coversAlong: 2 * camera.along * distance,
                             photos: photos, speed: (speed * 10).rounded(.down) / 10)  // The file holds one decimal.
        }
    }

    /// One chunk for each ring, starting on the side nearest take-off. A ring bends up or down
    /// wherever a slope would put it outside the limits, and tilts the camera to match.
    func stations(camera: Camera, site: Site) throws(PlanError) -> [[Station]] {
        guard isValid else { throw .invalid("This orbit has a size, height, ring or detail that Groundline cannot fly") }
        let middle = site.frame.point(centre)
        guard let base = site.rise(middle) else { throw .terrain("There is no ground height at the centre of the orbit") }
        let facing = Facing.place(centre, height: base + aim)
        let heights = site.limits.ringHeights(over: site.elevation.source)
        let start = middle.bearing(to: Point(0, 0))
        var chunks: [[Station]] = []
        for (index, shape) in shapes(camera: camera, ceiling: site.limits.ceiling).enumerated() {
            let steps = capture == .photos ? shape.photos : Self.sparseSteps
            var ring: [Station] = []
            // Without photos to close the circle, the last point has to.
            for step in 0..<(capture == .photos ? steps : steps + 1) {
                let point = middle + Point(0, shape.radius).rotated(clockwise: start + Double(step) * 360 / Double(steps))
                guard let rise = site.rise(point) else { throw .terrain("The orbit leaves the ground data") }
                let level = base + shape.height - rise
                // A ring too high even over flat ground is a mistake to show, not one to hide by bending it.
                let aboveGround = shape.height > heights.upperBound ? level : min(max(level, heights.lowerBound), heights.upperBound)
                let tilt = -atan2(shape.height + aboveGround - level - aim, shape.radius) * 180 / .pi
                ring.append(Station(point: point, aboveGround: aboveGround, tilt: tilt, facing: facing,
                                    action: capture == .photos ? .photo : nil, stops: false, speed: shape.speed,
                                    ring: index, isLevel: aboveGround == level))
            }
            chunks.append(ring)
        }
        return chunks
    }
}

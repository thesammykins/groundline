import Foundation

/// One ring around a subject or one row past it, over flat ground, and what its camera sees.
public struct PassShape: Sendable {
    public enum Kind: Sendable, Equatable {
        case ring
        /// A tower's highest ring, which looks down on its top.
        case top
        case row(Facade.Look)
    }

    public let kind: Kind
    public let tilt: Double
    /// From the middle of the subject, or from the wall, in metres.
    public let out: Double
    /// Level distance to what the middle of its photos shows.
    public let reach: Double
    /// Above the ground at the middle of the subject.
    public let height: Double
    /// What one pixel covers on the subject, in metres.
    public let pixel: Double
    /// What a photo or video frame covers on the subject, in metres.
    public let coversAcross: Double
    public let coversAlong: Double
    public let photos: Int
    public let speed: Double

    /// Straight to what the middle of its photos shows.
    public var distance: Double { reach / cos(tilt * .pi / 180) }
    /// Height of what the middle of its photos shows.
    public var aim: Double { height + reach * tan(tilt * .pi / 180) }
    /// Half of what the camera sees from the bottom of a photo to the top, in degrees.
    public var halfView: Double { atan(coversAlong / 2 / distance) * 180 / .pi }
    /// The lowest part of the subject in its photos, above the ground at the middle.
    public var lowestSeen: Double { height + reach * tan(max(tilt - halfView, -89) * .pi / 180) }
    /// How much of a photo is above the horizon, from 0 to 1.
    public var sky: Double {
        let half = tan(halfView * .pi / 180)
        return max(0, (half + tan(tilt * .pi / 180)) / 2 / half)
    }

    /// `spacing` is from one photo to the next.
    init(_ kind: Kind, tilt: Double, out: Double, reach: Double, height: Double, photos: Int, spacing: Double, camera: Camera,
         capture: Capture) {
        let distance = reach / cos(tilt * .pi / 180), pixel = camera.pixel(from: distance)
        self.kind = kind
        self.tilt = tilt
        self.out = out
        self.reach = reach
        self.height = height
        self.pixel = pixel
        coversAcross = 2 * camera.across * distance
        coversAlong = 2 * camera.along * distance
        self.photos = photos
        speed = Self.speed(capture, spacing: spacing, pixel: pixel, camera: camera)
    }

    static func speed(_ capture: Capture, spacing: Double, pixel: Double, camera: Camera) -> Double {
        let speed = switch capture {
        case .photos, .timed: min(8, spacing / camera.pace)
        case .video: min(4, 0.5 * pixel * 500)  // Under half a pixel of movement at 1/500 s.
        }
        // The file holds one decimal, and rounding down keeps photos far enough apart in time. Up to
        // 0.005 m/s over is close enough not to lose a whole step.
        return (speed * 10 + 0.05).rounded(.down) / 10
    }

    /// A small ring gets fewer photos than asked for, because the drone cannot fly slowly enough to take them all.
    static func ring(_ kind: Kind = .ring, tilt: Double, out: Double, reach: Double, height: Double, photos: Int, camera: Camera,
                     capture: Capture) -> PassShape {
        let length = 2 * .pi * out, photos = min(photos, max(3, Int(length / camera.pace / Site.slowest)))
        return PassShape(kind, tilt: tilt, out: out, reach: reach, height: height, photos: photos, spacing: length / Double(photos),
                         camera: camera, capture: capture)
    }

    /// Heights that see a subject from as low as allowed up to its top, at most `gap` apart.
    static func heights(from lowest: Double, to top: Double, reach: Double, tilt: Double, gap: Double) -> [Double] {
        let above = -reach * tan(tilt * .pi / 180), low = max(lowest, above), high = max(low, top + above)
        let steps = Int(((high - low) / gap - 0.05).rounded(.up))
        return steps < 1 ? [low] : (0...steps).map { low + (high - low) * Double($0) / Double(steps) }
    }
}

public extension FlightPlan {
    /// The rings or rows around a subject, in order. Empty for other routes, and for a subject
    /// that cannot be flown around.
    var passes: [PassShape] {
        guard let (_, camera) = try? camera() else { return [] }
        return switch route {
        case .orbit(let orbit) where orbit.isValid: orbit.shapes(camera: camera, ceiling: limits.ceiling)
        case .tower(let tower) where tower.isValid: tower.shapes(camera: camera, ceiling: limits.ceiling)
        case .facade(let facade) where facade.isValid: facade.shapes(camera: camera)
        default: []
        }
    }
}

extension Site {
    /// Points around a ring that takes no photos of its own.
    private static let sparseSteps = 12

    /// One chunk for each ring, starting on the side nearest take-off.
    func rings(_ shapes: [PassShape], around centre: Coordinate, capture: Capture) throws(PlanError) -> [[Station]] {
        let middle = frame.point(centre), start = middle.bearing(to: Point(0, 0))
        guard let base = rise(middle) else { throw .terrain("There is no ground height at the middle of the rings") }
        var chunks: [[Station]] = []
        for (index, shape) in shapes.enumerated() {
            let steps = capture == .photos ? shape.photos : Self.sparseSteps
            // Without photos to close the circle, the last point has to.
            let points = (0..<(capture == .photos ? steps : steps + 1)).map {
                middle + Point(0, shape.out).rotated(clockwise: start + Double($0) * 360 / Double(steps))
            }
            let facing = Facing.place(centre, height: base + shape.height + shape.out * tan(shape.tilt * .pi / 180))
            chunks.append(try pass(shape, index, through: points, after: chunks.last?.last, base: base, facing: facing, capture: capture))
        }
        return chunks
    }

    /// A pass bends up or down wherever a slope would put it outside the limits, and tilts the
    /// camera to stay on the same part of the subject.
    func pass(_ shape: PassShape, _ index: Int, through points: [Point], after previous: Station?, base: Double, facing: Facing,
              capture: Capture) throws(PlanError) -> [Station] {
        let heights = limits.passHeights(over: elevation.source)
        var stations: [Station] = []
        for point in points {
            guard let rise = rise(point) else { throw .terrain("The flight leaves the ground data") }
            let level = base + shape.height - rise
            // A pass too high even over flat ground is a mistake to show, not one to hide by bending it.
            var aboveGround = shape.height > heights.upperBound ? level : min(max(level, heights.lowerBound), heights.upperBound)
            // DJI Fly may refuse two waypoints in the same place, where the pass before ends and this one starts.
            if stations.isEmpty, let previous, (previous.point - point).length < 1, abs(previous.aboveGround - aboveGround) < 1 {
                aboveGround = previous.aboveGround + (previous.aboveGround + 1 > heights.upperBound ? -1 : 1)
            }
            let tilt = -atan2(shape.height + aboveGround - level - shape.aim, shape.reach) * 180 / .pi
            stations.append(Station(point: point, aboveGround: aboveGround, tilt: tilt, facing: facing,
                                    action: capture == .photos ? .photo : nil, stops: false, speed: shape.speed,
                                    pass: index, isLevel: aboveGround == level))
        }
        return stations
    }
}

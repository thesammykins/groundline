import Foundation

extension Facade.Look {
    /// How far the camera turns from facing the wall, clockwise, in degrees.
    public var turn: Double {
        switch self {
        case .straight, .down: 0
        case .left: -30
        case .right: 30
        }
    }
}

extension Facade {
    /// 5 m from the wall.
    public var nearest: Double { 5 }

    private var frame: LocalFrame { LocalFrame(origin: left) }
    /// In metres.
    public var length: Double { frame.point(right).length }
    /// Compass bearing from the drone to the wall.
    public var facing: Double { (Point(0, 0).bearing(to: frame.point(right)) + 270).truncatingRemainder(dividingBy: 360) }

    /// Somewhere this many metres along the wall from its left end, and this many out from it on the drone's side.
    public func place(along: Double, out: Double) -> Coordinate {
        frame.coordinate(Point(along, -out).rotated(clockwise: facing))
    }

    /// The other way round: metres along the wall and out from it.
    public func position(of place: Coordinate) -> (along: Double, out: Double) {
        let point = frame.point(place).rotated(clockwise: -facing)
        return (point.x, -point.y)
    }

    /// Wider than the app offers, to keep a damaged or hand-written file from being planned.
    var isValid: Bool {
        (1...300).contains(length) && (1...95).contains(height) && (1...max(height, 20)).contains(lowest) && (0.001...0.1).contains(detail)
            && !looks.isEmpty && (-75 ... -1).contains(downTilt) && (0.3...0.95).contains(overlapAlong) && (0.3...0.95).contains(overlapBetween)
    }

    private func reach(_ camera: Camera) -> Double { max(nearest, detail / camera.pixel(from: 1)) }

    /// Photos along a row, which starts and ends one photo past the wall so its ends are seen
    /// as often as its middle. They are no closer than the drone can fly slowly enough to take.
    private func photos(_ camera: Camera) -> (count: Int, past: Double, spacing: Double) {
        let past = max(2 * camera.across * reach(camera) * (1 - overlapAlong), camera.mode.interval * Site.slowest)
        let steps = max(2, Int(((length + 2 * past) / past - 0.05).rounded(.up)))
        return (steps + 1, past, (length + 2 * past) / Double(steps))
    }

    func shapes(camera: Camera) -> [PassShape] {
        let reach = reach(camera), photos = photos(camera), gap = 2 * camera.along * reach * (1 - overlapBetween)
        return Look.allCases.filter(looks.contains).flatMap { look in
            let tilt = look == .down ? downTilt : 0
            return PassShape.heights(from: lowest, to: height, reach: reach, tilt: tilt, gap: gap).map {
                PassShape(.row(look), tilt: tilt, out: reach, reach: reach, height: $0, photos: photos.count, spacing: photos.spacing,
                          camera: camera, capture: capture)
            }
        }
    }

    /// One chunk for each row, every other one flown backwards.
    func stations(camera: Camera, site: Site) throws(PlanError) -> [[Station]] {
        guard isValid else { throw .invalid("This wall has a length, height, tilt or detail that Groundline cannot fly") }
        guard let base = site.rise(site.frame.point(place(along: length / 2, out: 0))) else {
            throw .terrain("There is no ground height at the middle of the wall")
        }
        let photos = photos(camera)
        var chunks: [[Station]] = []
        for (index, shape) in shapes(camera: camera).enumerated() {
            guard case .row(let look) = shape.kind else { continue }
            // Turned to one side, the camera has to stand further to the other to see the same wall.
            let shift = -shape.out * tan(look.turn * .pi / 180) - photos.past
            let points = (0..<photos.count).map { site.frame.point(place(along: shift + Double($0) * photos.spacing, out: shape.out)) }
            let facing = Facing.bearing((facing + look.turn + 360).truncatingRemainder(dividingBy: 360))
            var row = try site.pass(shape, index, through: index.isMultiple(of: 2) ? points : points.reversed(), after: chunks.last?.last,
                                    base: base, facing: facing, capture: capture)
            (row[0].stops, row[row.count - 1].stops) = (true, true)
            if capture != .photos {
                // A level row only needs its ends.
                let isLevel = row.allSatisfy(\.isLevel), last = row.count - 1
                row = row.indices.filter { $0 == 0 || $0 == last || !isLevel && $0.isMultiple(of: 3) }.map { row[$0] }
            }
            chunks.append(row)
        }
        return chunks
    }
}

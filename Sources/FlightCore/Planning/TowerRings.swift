import Foundation

extension Tower {
    /// 5 m from the outside.
    public var nearest: Double { 5 / cos(tilt * .pi / 180) }

    /// Wider than the app offers, to keep a damaged or hand-written file from being planned.
    var isValid: Bool {
        (0.1...40).contains(size) && (1...130).contains(height) && (1...max(height, 20)).contains(lowest) && (0.001...0.1).contains(detail)
            && (-75...0).contains(tilt) && (12...120).contains(photosPerRing) && (0.3...0.95).contains(overlap)
    }

    /// Detail is measured along the middle of a photo, so tilting the camera brings the rings closer.
    func shapes(camera: Camera, ceiling: Double) -> [PassShape] {
        let distance = max(nearest, detail / camera.pixel(from: 1)), reach = distance * cos(tilt * .pi / 180), out = size + reach
        let gap = 2 * camera.along * distance * (1 - overlap)
        let heights = PassShape.heights(from: lowest, to: height, reach: reach, tilt: tilt, gap: gap)
        var rings = heights.map {
            PassShape.ring(tilt: tilt, out: out, reach: reach, height: $0, photos: photosPerRing, camera: camera, capture: capture)
        }
        // Looks down from about 45 degrees with the top a little above the middle of its photos. It stays low enough
        // for the least exact ground heights.
        let highest = heights[heights.count - 1], top = min(max(height + out * 0.9, highest + gap * 0.6), ceiling - 16)
        if hasTopRing, top > highest + 3 {
            let tilt = -min(85, (atan2(top - height, out) + atan(camera.along) * 0.8) * 180 / .pi)
            rings.append(.ring(.top, tilt: tilt, out: out, reach: out, height: top, photos: photosPerRing, camera: camera, capture: capture))
        }
        return rings
    }

    func stations(camera: Camera, site: Site) throws(PlanError) -> [[Station]] {
        guard isValid else { throw .invalid("This tower has a size, height, tilt or detail that Groundline cannot fly") }
        return try site.rings(shapes(camera: camera, ceiling: site.limits.ceiling), around: centre, capture: capture)
    }
}

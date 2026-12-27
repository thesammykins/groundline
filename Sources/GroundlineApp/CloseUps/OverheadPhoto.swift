import AppKit
import FlightCore
import MapKit

/// Apple's picture of a site from straight above, and where on the ground each part of it is.
struct OverheadPhoto {
    let image: CGImage
    private let area: MKMapRect

    /// Nil without a connection.
    @MainActor static func take(of place: Coordinate, within metres: Double) async -> OverheadPhoto? {
        let middle = MKMapPoint(place), reach = metres * MKMapPointsPerMeterAtLatitude(place.latitude)
        let area = MKMapRect(x: middle.x - reach, y: middle.y - reach, width: reach * 2, height: reach * 2)
        // As fine as it comes, with nothing around it.
        let side = (metres * 2 / 0.25).rounded()
        guard let picture = await MissionPicture.satellite(area, size: CGSize(width: side, height: side)), let image = picture.image.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(plain) else { return nil }
        return OverheadPhoto(image: image, area: picture.area)
    }

    /// With 8 bits a channel. On some displays Apple's has 16, which Metal's texture loader can't read.
    private static func plain(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// Where a place is in it, across and then down, from 0 to 1. Counted from metres east and north of `origin`, then nothing, then 1.
    ///
    /// The map stretches a little with every metre north, but over a site that is less than a millimetre.
    func place(from origin: Point, in frame: LocalFrame) -> (across: SIMD4<Float>, down: SIMD4<Float>) {
        let (across, down) = spread(from: origin, in: frame)
        func four(_ way: SIMD3<Double>) -> SIMD4<Float> { SIMD4(Float(way.x), Float(way.y), Float(way.z), 0) }
        return (four(across), four(down))
    }

    private func spread(from origin: Point, in frame: LocalFrame) -> (across: SIMD3<Double>, down: SIMD3<Double>) {
        func at(_ x: Double, _ y: Double) -> SIMD2<Double> {
            let point = MKMapPoint(frame.coordinate(Point(origin.x + x, origin.y + y)))
            return SIMD2((point.x - area.minX) / area.width, (point.y - area.minY) / area.height)
        }
        let here = at(0, 0), east = (at(50, 0) - at(-50, 0)) / 100, north = (at(0, 50) - at(0, -50)) / 100
        return (SIMD3(east.x, north.x, here.x), SIMD3(east.y, north.y, here.y))
    }

    /// How light it is everywhere, for matching it to a site.
    func picture(in frame: LocalFrame) -> OverheadPicture? {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height)
        let isDrawn = bytes.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        let (across, down) = spread(from: Point(0, 0), in: frame)
        return OverheadPicture(width: width, height: height, light: bytes.map(Float.init), column: across * Double(width), row: down * Double(height))
    }
}

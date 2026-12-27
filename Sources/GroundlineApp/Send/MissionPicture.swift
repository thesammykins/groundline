import AppKit
import FlightCore
import MapKit

/// The picture DJI Fly shows beside a mission in its list: this flight's route over the satellite map, among the others.
@MainActor enum MissionPicture {
    /// The size DJI Fly makes them.
    private static let size = CGSize(width: 1200, height: 900)

    static func make(of mission: Mission, shown: Int) async -> Data {
        let routes = mission.flights.map { $0.waypoints.map { MKMapPoint($0.place) } }
        let area = area(around: MKMapRect(around: routes.joined().map(\.coordinate)))
        let map = await satellite(area, size: size)

        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let frame = CGRect(origin: .zero, size: size), scale = size.width / area.width
        // Without a connection there is no map to put it on.
        NSColor(white: 0.16, alpha: 1).setFill()
        frame.fill()
        if let map {
            // What came can take in more than was asked for.
            map.image.draw(in: CGRect(x: (map.area.minX - area.minX) * scale, y: size.height - (map.area.maxY - area.minY) * scale, width: map.area.width * scale, height: map.area.height * scale))
        }

        func draw(_ route: [MKMapPoint], _ colour: NSColor, _ width: Double) {
            let line = NSBezierPath()
            line.lineJoinStyle = .round
            line.lineCapStyle = .round
            for point in route {
                let place = CGPoint(x: (point.x - area.minX) * scale, y: size.height - (point.y - area.minY) * scale)
                if line.isEmpty { line.move(to: place) } else { line.line(to: place) }
            }
            for (colour, width) in [(NSColor.black.withAlphaComponent(0.4), width + 8), (colour, width)] {
                colour.setStroke()
                line.lineWidth = width
                line.stroke()
            }
        }
        for index in routes.indices where index != shown { draw(routes[index], .white.withAlphaComponent(0.55), 6) }
        draw(routes[shown], .systemGreen, 13)

        if let name = mission.label(of: shown) {
            // Top right, because DJI Fly's sync cloud covers the left. The list shows this at 265 pixels wide, less a strip off the top.
            let label = NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 190, weight: .semibold), .foregroundColor: NSColor.white])
            let text = label.size(), box = CGRect(x: size.width - text.width - 90, y: size.height - 270, width: text.width + 50, height: 200)
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: box, xRadius: 36, yRadius: 36).fill()
            label.draw(at: CGPoint(x: box.midX - text.width / 2, y: box.midY - text.height / 2))
        }
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
    }

    /// A little more than the flights cover, in the picture's shape.
    private static func area(around flights: MKMapRect) -> MKMapRect {
        let least = 120 * MKMapPointsPerMeterAtLatitude(MKMapPoint(x: flights.midX, y: flights.midY).coordinate.latitude)
        let width = max(flights.width, flights.height * size.width / size.height, least) * 1.4, height = width * size.height / size.width
        return MKMapRect(x: flights.midX - width / 2, y: flights.midY - height / 2, width: width, height: height)
    }

    /// Apple's picture of an area from straight above, and the area it really shows: it is never finer than about 25 cm a point, so a small one
    /// comes with more around it. Nil without a connection.
    static func satellite(_ area: MKMapRect, size: CGSize) async -> (image: NSImage, area: MKMapRect)? {
        let options = MKMapSnapshotter.Options()
        options.mapRect = area
        options.size = size
        options.preferredConfiguration = MKImageryMapConfiguration()
        let snapshotter = MKMapSnapshotter(options: options)
        let answer = Answer()
        return await withCheckedContinuation { waiting in
            answer.waiting = waiting
            snapshotter.start { snapshot, _ in
                MainActor.assumeIsolated {
                    guard let snapshot else { return answer.give(nil) }
                    // Points in it count up from the bottom.
                    let corners = [MKMapPoint(x: area.minX, y: area.maxY), MKMapPoint(x: area.maxX, y: area.minY)], places = corners.map { snapshot.point(for: $0.coordinate) }
                    let across = area.width / (places[1].x - places[0].x), up = area.height / (places[1].y - places[0].y)
                    answer.give((snapshot.image, MKMapRect(x: area.minX - places[0].x * across, y: area.maxY + places[0].y * up - size.height * up,
                                                           width: size.width * across, height: size.height * up)))
                }
            }
            // A poor connection shouldn't hold up the flight.
            Task {
                try? await Task.sleep(for: .seconds(8))
                answer.give(nil)
            }
        }
    }

    /// Whichever comes first, the map or giving up on it.
    @MainActor private final class Answer {
        var waiting: CheckedContinuation<(image: NSImage, area: MKMapRect)?, Never>?
        func give(_ picture: sending (image: NSImage, area: MKMapRect)?) {
            waiting?.resume(returning: picture)
            waiting = nil
        }
    }
}

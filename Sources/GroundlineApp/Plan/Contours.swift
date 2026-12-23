import FlightCore
import MapKit

/// 10 m contour lines of the ground the plan is worked out over, so the map shows the same
/// hill the heights come from.
struct Contours: Sendable {
    private static let interval: Float = 10
    /// Cells along each side of a patch.
    private static let patch = 48

    /// Both ends of every piece of line, grouped by patch of ground so a map tile only has to
    /// draw what is near it.
    let patches: [[MKMapPoint]]
    let bounds: MKMapRect

    init(_ grid: ElevationGrid) {
        let columns = grid.columns, rows = grid.rows
        // LiDAR shows every bump, which turns contours into scribble.
        let heights = grid.source == .lidar5m ? Self.smoothed(Self.smoothed(grid.heights, columns, rows), columns, rows) : grid.heights

        let corner = MKMapPoint(CLLocationCoordinate2D(latitude: grid.north, longitude: grid.west))
        let nextColumn = MKMapPoint(CLLocationCoordinate2D(latitude: grid.north, longitude: grid.west + grid.cellLongitude))
        let width = nextColumn.x - corner.x
        let rowY = (0..<rows).map {
            MKMapPoint(CLLocationCoordinate2D(latitude: grid.north - Double($0) * grid.cellLatitude, longitude: grid.west)).y
        }
        bounds = MKMapRect(x: corner.x, y: corner.y, width: width * Double(columns - 1), height: rowY[rows - 1] - corner.y)

        var patches: [[MKMapPoint]] = []
        for top in stride(from: 0, to: rows - 1, by: Self.patch) {
            for left in stride(from: 0, to: columns - 1, by: Self.patch) {
                var ends: [MKMapPoint] = []
                for j in top..<min(top + Self.patch, rows - 1) {
                    for i in left..<min(left + Self.patch, columns - 1) {
                        let k = j * columns + i
                        let nw = heights[k], ne = heights[k + 1], sw = heights[k + columns], se = heights[k + columns + 1]
                        let low = min(nw, ne, sw, se), high = max(nw, ne, sw, se)
                        guard low.isFinite, high.isFinite else { continue }
                        var level = (low / Self.interval).rounded(.up) * Self.interval
                        while level < high {
                            // Where the line crosses each side of the cell, going round it.
                            var crossings: [MKMapPoint] = []
                            func cross(_ a: Float, _ b: Float, _ place: (Double) -> (Double, Double)) {
                                guard (a < level) != (b < level) else { return }
                                let (x, y) = place(Double((level - a) / (b - a)))
                                crossings.append(MKMapPoint(x: corner.x + (Double(i) + x) * width, y: rowY[j] + (rowY[j + 1] - rowY[j]) * y))
                            }
                            cross(nw, ne) { ($0, 0) }
                            cross(ne, se) { (1, $0) }
                            cross(sw, se) { ($0, 1) }
                            cross(nw, sw) { (0, $0) }
                            ends += crossings.prefix(crossings.count & ~1)
                            level += Self.interval
                        }
                    }
                }
                if !ends.isEmpty { patches.append(ends) }
            }
        }
        self.patches = patches
    }

    /// The average of the 5 by 5 cells around each one.
    private static func smoothed(_ heights: [Float], _ columns: Int, _ rows: Int) -> [Float] {
        guard columns > 4, rows > 4 else { return heights }
        var result = heights
        for j in 2..<(rows - 2) {
            for i in 2..<(columns - 2) {
                var total: Float = 0
                for q in -2...2 { for p in -2...2 { total += heights[(j + q) * columns + i + p] } }
                result[j * columns + i] = total / 25
            }
        }
        return result
    }
}

final class ContourOverlay: NSObject, MKOverlay {
    let contours: Contours
    let boundingMapRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(_ contours: Contours) {
        self.contours = contours
        boundingMapRect = contours.bounds
        coordinate = MKMapPoint(x: contours.bounds.midX, y: contours.bounds.midY).coordinate
    }
}

final class ContourRenderer: MKOverlayRenderer {
    private var patches: [(box: CGRect, lines: CGPath)] = []

    init(_ overlay: ContourOverlay) {
        super.init(overlay: overlay)
        patches = overlay.contours.patches.map { ends in
            let lines = CGMutablePath()
            for k in stride(from: 0, to: ends.count - 1, by: 2) {
                lines.move(to: point(for: ends[k]))
                lines.addLine(to: point(for: ends[k + 1]))
            }
            return (lines.boundingBoxOfPath, lines)
        }
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        let tile = rect(for: mapRect)
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.4))
        context.setLineWidth(1 / zoomScale)
        for patch in patches where patch.box.insetBy(dx: -2 / zoomScale, dy: -2 / zoomScale).intersects(tile) {
            context.addPath(patch.lines)
            context.strokePath()
        }
    }
}

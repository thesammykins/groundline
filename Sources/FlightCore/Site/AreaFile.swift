import Foundation

/// The square around a plan as GeoJSON in WGS84, which is how ELVIS is told which LiDAR to send.
///
/// ELVIS also takes a zipped shapefile, but not the loose files inside one, which is what is left once a browser or the Finder unzips it. It
/// says there is no area in a lone feature or geometry, so this has to be a collection.
public enum AreaFile {
    public static func data(around middle: Coordinate, reach: Double) -> Data {
        let frame = LocalFrame(origin: middle)
        // Anticlockwise, and back to where it started.
        let ring = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1), (-1, -1)].map { x, y in
            let corner = frame.coordinate(Point(x * reach, y * reach))
            return "[\(corner.longitude),\(corner.latitude)]"
        }
        return Data(#"{"type":"FeatureCollection","features":[{"type":"Feature","properties":{},"geometry":{"type":"Polygon","coordinates":[[\#(ring.joined(separator: ","))]]}}]}"#.utf8)
    }
}

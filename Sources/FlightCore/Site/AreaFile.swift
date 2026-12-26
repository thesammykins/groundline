import Foundation

/// The square around a plan as a zipped shapefile in WGS84, which is how ELVIS is told which LiDAR to send.
public enum AreaFile {
    public static func data(around middle: Coordinate, reach: Double, at date: Date = .now) -> Data {
        let frame = LocalFrame(origin: middle), low = frame.coordinate(Point(-reach, -reach)), high = frame.coordinate(Point(reach, reach))
        let (west, south, east, north) = (low.longitude, low.latitude, high.longitude, high.latitude)
        func doubles(_ values: [Double]) -> Data { values.reduce(into: Data()) { $0.append(little: $1.bitPattern) } }
        func big(_ values: [Int32]) -> Data { values.reduce(into: Data()) { $0.append(little: $1.bigEndian) } }
        func little(_ values: [Int32]) -> Data { values.reduce(into: Data()) { $0.append(little: $1) } }

        let box = doubles([west, south, east, north])
        // Clockwise, and back to where it started.
        let ring = [(west, south), (west, north), (east, north), (east, south), (west, south)]
        let polygon = little([5]) + box + little([1, Int32(ring.count), 0]) + doubles(ring.flatMap { [$0.0, $0.1] })
        /// Sizes in both are in pairs of bytes.
        func head(_ size: Int) -> Data { big([9994, 0, 0, 0, 0, 0, Int32(size / 2)]) + little([1000, 5]) + box + doubles([0, 0, 0, 0]) }
        let shapes = head(100 + 8 + polygon.count) + big([1, Int32(polygon.count / 2)]) + polygon
        let index = head(100 + 8) + big([50, Int32(polygon.count / 2)])

        // One row with one column of text, because a shapefile has to have a table.
        let name = "groundline", day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        func padded(_ text: String, _ length: Int, _ byte: UInt8) -> Data { Data(text.utf8) + Data(repeating: byte, count: length - text.utf8.count) }
        var table = Data([3, UInt8(day.year! - 1900), UInt8(day.month!), UInt8(day.day!)]) + little([1])
        table.append(little: UInt16(65))
        table.append(little: UInt16(41))
        table += Data(count: 20) + padded("name", 11, 0) + Data("C".utf8) + Data(count: 4) + Data([40]) + Data(count: 15) + Data("\r ".utf8) + padded(name, 40, 0x20) + Data([0x1A])
        let system = #"GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",SPHEROID["WGS_1984",6378137.0,298.257223563]],PRIMEM["Greenwich",0.0],UNIT["Degree",0.0174532925199433]]"#
        return Zip.archive([("\(name).shp", shapes), ("\(name).shx", index), ("\(name).dbf", table), ("\(name).prj", Data(system.utf8)), ("\(name).cpg", Data("UTF-8".utf8))], at: date)
    }
}

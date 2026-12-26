import Foundation
import ImageIO

/// A photo from a DJI drone and where it was taken.
public struct Photo: Sendable {
    public let url: URL
    public let taken: Date
    let place: Coordinate
    /// Above take-off, in metres.
    let up: Double
    /// The camera's: -90 is straight down.
    let tilt: Double?
    /// Above sea level, as the drone wrote it.
    let altitude: Double?

    /// Nil when the photo has no position, or none above take-off.
    public init?(_ url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              let latitude = gps[kCGImagePropertyGPSLatitude] as? Double, let longitude = gps[kCGImagePropertyGPSLongitude] as? Double,
              let place = try? Coordinate(latitude: gps[kCGImagePropertyGPSLatitudeRef] as? String == "S" ? -latitude : latitude,
                                          longitude: gps[kCGImagePropertyGPSLongitudeRef] as? String == "W" ? -longitude : longitude),
              let file = try? FileHandle(forReadingFrom: url), let start = try? file.read(upToCount: 400_000),
              let up = Self.number("RelativeAltitude", in: start),
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let taken = (exif[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(Self.date) else { return nil }
        self.url = url
        self.taken = taken + ((exif[kCGImagePropertyExifSubsecTimeOriginal] as? String).flatMap { Double("0." + $0) } ?? 0)
        self.place = place
        self.up = up
        tilt = Self.number("GimbalPitchDegree", in: start)
        altitude = (gps[kCGImagePropertyGPSAltitude] as? Double).map { gps[kCGImagePropertyGPSAltitudeRef] as? Int == 1 ? -$0 : $0 }
    }

    /// EXIF only has the height above sea level, and a drone can be tens of metres out there. The one the mission flies by is in
    /// DJI's own XMP near the start of the file, as `drone-dji:RelativeAltitude="+20.10"` or between tags. Lightroom saves it as
    /// `drone-dji_1_:RelativeAltitude`.
    private static func number(_ name: String, in start: Data) -> Double? {
        guard let name = start.range(of: Data(":\(name)".utf8)) else { return nil }
        let value = start[name.upperBound...].prefix(24).drop { !"+-0123456789".utf8.contains($0) }.prefix { "+-.0123456789".utf8.contains($0) }
        return Double(String(decoding: value, as: UTF8.self))
    }

    private static func date(_ text: String) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return format.date(from: text)
    }
}

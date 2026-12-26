import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// One folder of images for a splat or a model, with the place each was taken in its EXIF and in `positions.csv`.
public struct FootageExport: Sendable {
    public let folder: URL
    /// What each image is called, in the order they were asked for.
    let names: [String]
    public let bytes: Int
    public var images: Int { names.count }

    public enum Problem: LocalizedError {
        case noRoom(Int)
        case missing(String)
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .noRoom(let bytes): "There isn’t enough room on this Mac. This needs about \(bytes.formatted(.byteCount(style: .file)))."
            case .missing(let name): "Groundline can’t find \(name). Put the card back in, or connect the disk it is on."
            case .unreadable(let name): "Groundline can’t get an image out of \(name)."
            }
        }
    }

    /// Makes `name` inside `parent`, or "name 2" when there is one already. Leaves nothing behind when it fails or is cancelled.
    /// `longest` makes the images smaller, in pixels along the longer side. `progress` is given how many images are done.
    public static func save(_ footage: Footage, _ shots: [Footage.Shot], as name: String, lens: Lens, in parent: URL, longest: Int? = nil,
                            progress: @escaping @Sendable (Int) -> Void) async throws -> FootageExport {
        let files = footage.files, manager = FileManager.default
        for index in Set(shots.map(\.file)) where !manager.isReadableFile(atPath: files[index].url.path) {
            throw Problem.missing(files[index].url.lastPathComponent)
        }
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        // A 4K frame is about 3 MB. Photos stay as they are.
        let size = shots.reduce(0) { $0 + ($1.at != nil ? 4_000_000 : (try? files[$1.file].url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        if let room = try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           room < size + 200_000_000 { throw Problem.noRoom(size) }

        let folder = free(name, in: parent)
        do {
            let (names, bytes) = try await write(footage, shots, lens: lens, longest: longest, to: folder, progress: progress)
            return FootageExport(folder: folder, names: names, bytes: bytes)
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }

    private static func write(_ footage: Footage, _ shots: [Footage.Shot], lens: Lens, longest: Int?, to folder: URL,
                              progress: @Sendable (Int) -> Void) async throws -> (names: [String], bytes: Int) {
        let images = folder.appending(path: "images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        // Metres above sea level come from the ground at take-off, because a drone can be tens of metres out.
        var table = ["image,latitude,longitude,altitude,height_above_takeoff,\(footage.course.noun),source,source_seconds"], names: [String] = [], bytes = 0
        var generators: [Int: AVAssetImageGenerator] = [:], used: Set<String> = []
        for (index, shot) in shots.enumerated() {
            try Task.checkCancellation()
            let file = footage.files[shot.file], source = file.url.lastPathComponent, place = footage.course.frame.coordinate(shot.point)
            var altitude = footage.course.home + shot.up, image: URL
            if let at = shot.at {
                image = images.appending(path: String(format: "%04d.jpg", index + 1))
                let generator = generators[shot.file] ?? {
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file.url))
                    generator.appliesPreferredTrackTransform = true
                    if let longest { generator.maximumSize = CGSize(width: longest, height: longest) }
                    (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
                    return generator
                }()
                generators[shot.file] = generator
                guard let frame = try? await generator.image(at: CMTime(seconds: at, preferredTimescale: 90_000)).image else {
                    try Task.checkCancellation()
                    throw Problem.unreadable(source)
                }
                try write(frame, to: image, place: place, altitude: altitude, taken: file.taken.map { $0 + at }, lens: lens)
            } else {
                // Two cards can both have a DJI_0001.
                let name = used.contains(source) ? "\(file.url.deletingPathExtension().lastPathComponent)-\(index + 1).\(file.url.pathExtension)" : source
                used.insert(name)
                image = images.appending(path: name)
                if let longest {
                    guard let small = small(file.url, longest) else { throw Problem.unreadable(source) }
                    try write(small, to: image, place: place, altitude: altitude, taken: file.taken, lens: lens)
                } else {
                    try FileManager.default.copyItem(at: file.url, to: image)
                    altitude = Photo(file.url)?.altitude ?? altitude
                }
            }
            names.append(image.lastPathComponent)
            bytes += (try? image.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            table.append([image.lastPathComponent, String(format: "%.8f", place.latitude), String(format: "%.8f", place.longitude), String(format: "%.2f", altitude),
                          String(format: "%.2f", shot.up), shot.leg.map { "\(footage.course.legs[$0].number)" } ?? "", quoted(source),
                          shot.at.map { String(format: "%.3f", $0) } ?? ""].joined(separator: ","))
            progress(index + 1)
        }
        try Data((table.joined(separator: "\r\n") + "\r\n").utf8).write(to: folder.appending(path: "positions.csv"))
        return (names, bytes)
    }

    private static func small(_ photo: URL, _ longest: Int) -> CGImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longest] as [CFString: Any]
        return CGImageSourceCreateWithURL(photo as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
    }

    private static func write(_ frame: CGImage, to url: URL, place: Coordinate, altitude: Double, taken: Date?, lens: Lens) throws {
        var gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: abs(place.latitude), kCGImagePropertyGPSLatitudeRef: place.latitude < 0 ? "S" : "N",
            kCGImagePropertyGPSLongitude: abs(place.longitude), kCGImagePropertyGPSLongitudeRef: place.longitude < 0 ? "W" : "E",
            kCGImagePropertyGPSAltitude: abs(altitude), kCGImagePropertyGPSAltitudeRef: altitude < 0 ? 1 : 0,
        ]
        // Apps that work out the camera start from this.
        var exif: [CFString: Any] = [kCGImagePropertyExifFocalLenIn35mmFilm: lens.id]
        if let taken {
            func text(_ format: String, _ zone: TimeZone) -> String {
                let formatter = DateFormatter()
                (formatter.locale, formatter.timeZone, formatter.dateFormat) = (Locale(identifier: "en_US_POSIX"), zone, format)
                return formatter.string(from: taken)
            }
            exif[kCGImagePropertyExifDateTimeOriginal] = text("yyyy:MM:dd HH:mm:ss", .current)
            exif[kCGImagePropertyExifSubsecTimeOriginal] = text("SSS", .current)
            gps[kCGImagePropertyGPSDateStamp] = text("yyyy:MM:dd", .gmt)
            gps[kCGImagePropertyGPSTimeStamp] = text("HH:mm:ss", .gmt)
        }
        let properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95, kCGImagePropertyGPSDictionary: gps, kCGImagePropertyExifDictionary: exif]
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, frame, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func quoted(_ text: String) -> String {
        text.contains { ",\"\n".contains($0) } ? "\"\(text.replacing("\"", with: "\"\""))\"" : text
    }

    private static func free(_ name: String, in parent: URL) -> URL {
        let name = name.replacing("/", with: "-").replacing(":", with: "-").trimmingCharacters(in: .whitespaces)
        let plain = parent.appending(path: name.isEmpty || name.hasPrefix(".") ? "Groundline" : name)
        var number = 1, url = plain
        while FileManager.default.fileExists(atPath: url.path) {
            number += 1
            url = plain.deletingLastPathComponent().appending(path: "\(plain.lastPathComponent) \(number)")
        }
        return url
    }
}

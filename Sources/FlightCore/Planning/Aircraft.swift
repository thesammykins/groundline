import Foundation

/// A DJI drone that can fly DJI Fly waypoint missions, from its published specifications.
public struct Aircraft: Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    /// Widest first.
    public let lenses: [Lens]
    /// Longest published flight time, in minutes, on the standard battery.
    public let flightMinutes: Double
    /// From its middle to the tip of a propeller, in metres: half of DJI's unfolded size corner to corner, and half a propeller where DJI leaves those out.
    let radius: Double
    /// 250 g or less with the standard battery, which CASA has easier rules for.
    public var isLight = false

    public var wide: Lens { lenses[0] }

    /// Time to plan for one battery, take-off to landing. DJI quotes 21 typical minutes
    /// against a 36 minute maximum for the Mini 5 Pro; every drone gets that ratio.
    public var plannedMinutes: Double { flightMinutes * 21 / 36 }

    public static let all: [Aircraft] = [
        .init(id: "mini4pro", name: "Mini 4 Pro", lenses: [
            .init(24, view: 82.1, zoom: 1, [.init(12, 4032, 3024, every: 2), .init(48, 8064, 6048, every: 5)]),
        ], flightMinutes: 34, radius: 0.24, isLight: true),
        .init(id: "mini5pro", name: "Mini 5 Pro", lenses: [
            .init(24, view: 84, zoom: 1, [.init(12, 4096, 3072, every: 2), .init(50, 8192, 6144, every: 5)]),
        ], flightMinutes: 36, radius: 0.24, isLight: true),
        .init(id: "air3", name: "Air 3", lenses: [
            .init(24, view: 82, zoom: 1, [.init(12, 4032, 3024, every: 2), .init(48, 8064, 6048, every: 5)]),
            .init(70, view: 35, zoom: 3, [.init(12, 4032, 3024, every: 2)]),
        ], flightMinutes: 46, radius: 0.32),
        .init(id: "air3s", name: "Air 3S", lenses: [
            .init(24, view: 84, zoom: 1, [.init(12, 4096, 3072, every: 2), .init(50, 8192, 6144, every: 5)]),
            .init(70, view: 35, zoom: 3, [.init(12, 4032, 3024, every: 2)]),
        ], flightMinutes: 45, radius: 0.32),
        .init(id: "mavic3pro", name: "Mavic 3 Pro", lenses: [
            .init(24, view: 84, zoom: 1, [.init(20, 5280, 3956, every: 2)]),
            .init(70, view: 35, zoom: 3, [.init(12, 4032, 3024, every: 2)]),
            .init(166, view: 15, zoom: 7, [.init(12, 4000, 3000, every: 2)]),
        ], flightMinutes: 43, radius: 0.35),
        .init(id: "mavic4pro", name: "Mavic 4 Pro", lenses: [
            .init(28, view: 72, zoom: 1, [.init(25, 6144, 4096, every: 2), .init(100, 12288, 8192, every: 10)]),
            .init(70, view: 35, zoom: 2.5, [.init(12, 4032, 3024, every: 2)]),
            .init(168, view: 15, zoom: 6, [.init(12, 4096, 3072, every: 2)]),
        ], flightMinutes: 51, radius: 0.39),
    ]
}

public struct Lens: Sendable, Identifiable, Hashable {
    /// Focal length on a 35 mm camera, in millimetres, which is how DJI names its lenses.
    public let id: Int
    /// Diagonal field of view, in degrees.
    public let fieldOfView: Double
    /// The zoom DJI Fly shows for this lens.
    public let zoom: Double
    /// Everyday size first.
    public let photoModes: [PhotoMode]

    init(_ id: Int, view: Double, zoom: Double, _ photoModes: [PhotoMode]) {
        self.id = id
        self.fieldOfView = view
        self.zoom = zoom
        self.photoModes = photoModes
    }
}

public struct PhotoMode: Sendable, Hashable {
    public let megapixels: Int
    public let width: Int
    public let height: Int
    /// Shortest interval DJI publishes for timed shots at this size, in seconds.
    public let interval: Double

    init(_ megapixels: Int, _ width: Int, _ height: Int, every interval: Double) {
        self.megapixels = megapixels
        self.width = width
        self.height = height
        self.interval = interval
    }
}

struct Camera {
    let lens: Lens
    let mode: PhotoMode
    /// Tangents of half the field of view across and along the direction of flight.
    let across: Double
    private(set) var along: Double
    /// Pixels across the photo or the video frame.
    private(set) var width: Int
    /// Seconds from one photo to the next.
    let pace: Double

    /// How much longer than `PhotoMode.interval` a photo gets when it has a waypoint of its own. Pilots report that one asked for too
    /// soon is skipped without a warning. A Mini 5 Pro flew up to 11% faster than planned, and is reported to take 3% longer to save 50 MP.
    private static let spare = 1.15

    init(_ lens: Lens, _ mode: PhotoMode, isTimed: Bool) {
        let w = Double(mode.width), h = Double(mode.height)
        let diagonal = tan(lens.fieldOfView / 2 * .pi / 180)
        self.lens = lens
        self.mode = mode
        across = diagonal * w / hypot(w, h)
        along = diagonal * h / hypot(w, h)
        width = mode.width
        pace = isTimed ? mode.interval : mode.interval * Self.spare
    }

    /// 4K video. DJI does not publish how it crops the sensor, so this assumes the full width.
    init(filming lens: Lens) {
        self.init(lens, lens.photoModes[0], isTimed: true)
        along = across * 9 / 16
        width = 3840
    }

    /// What one pixel covers on a surface facing the camera, in metres.
    func pixel(from distance: Double) -> Double { 2 * across * distance / Double(width) }

    /// The slowest standard shutter speed that keeps movement under half a pixel, as the 400 in 1/400 s.
    static func shutter(at speed: Double, pixel: Double) -> Int {
        let speeds = [250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000]
        return speeds.first { Double($0) >= speed / (0.5 * pixel) - 1 } ?? speeds[speeds.count - 1]
    }
}

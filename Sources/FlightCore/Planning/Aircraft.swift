import Foundation

/// The mapping camera of a DJI drone that can fly DJI Fly waypoint missions, from its
/// published specifications.
public struct Aircraft: Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    /// Diagonal field of view of the wide camera, in degrees.
    public let fieldOfView: Double
    /// Longest published flight time, in minutes, on the standard battery.
    public let flightMinutes: Double
    public let photoModes: [PhotoMode]

    /// Time to plan for one battery, take-off to landing. DJI quotes 21 typical minutes
    /// against a 36 minute maximum for the Mini 5 Pro; every drone gets that ratio.
    public var plannedMinutes: Double { flightMinutes * 21 / 36 }

    public static let all: [Aircraft] = [
        .init(id: "mini4pro", name: "Mini 4 Pro", fieldOfView: 82.1, flightMinutes: 34,
              photoModes: [.init(12, 4032, 3024, every: 2), .init(48, 8064, 6048, every: 5)]),
        .init(id: "mini5pro", name: "Mini 5 Pro", fieldOfView: 84, flightMinutes: 36,
              photoModes: [.init(12, 4096, 3072, every: 2), .init(50, 8192, 6144, every: 5)]),
        .init(id: "air3", name: "Air 3", fieldOfView: 82, flightMinutes: 46,
              photoModes: [.init(12, 4032, 3024, every: 2), .init(48, 8064, 6048, every: 5)]),
        .init(id: "air3s", name: "Air 3S", fieldOfView: 84, flightMinutes: 45,
              photoModes: [.init(12, 4096, 3072, every: 2), .init(50, 8192, 6144, every: 5)]),
        .init(id: "mavic3pro", name: "Mavic 3 Pro", fieldOfView: 84, flightMinutes: 43,
              photoModes: [.init(20, 5280, 3956, every: 2)]),
        .init(id: "mavic4pro", name: "Mavic 4 Pro", fieldOfView: 72, flightMinutes: 51,
              photoModes: [.init(25, 6144, 4096, every: 2), .init(100, 12288, 8192, every: 10)]),
    ]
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
    /// Tangents of half the field of view across and along the direction of flight.
    let across: Double
    let along: Double
    let mode: PhotoMode

    init(_ aircraft: Aircraft, _ mode: PhotoMode) {
        let w = Double(mode.width), h = Double(mode.height)
        let diagonal = tan(aircraft.fieldOfView / 2 * .pi / 180)
        across = diagonal * w / hypot(w, h)
        along = diagonal * h / hypot(w, h)
        self.mode = mode
    }

    /// Ground covered by one pixel looking straight down, in metres.
    func pixel(from height: Double) -> Double { 2 * across * height / Double(mode.width) }
}

import Foundation

/// What an agent can be told about a flight whose footage has been added. Everything in it is in metres from take-off, and
/// the only things that say where on Earth that is are `takeOff`, `name` and each file's `path`.
public struct FlightRecord: Sendable, Codable {
    public struct Spot: Sendable, Codable {
        public let east: Double
        public let north: Double
        /// Above take-off.
        public let up: Double
    }

    public struct Leg: Sendable, Codable {
        public struct Clip: Sendable, Codable {
            public let file: String
            /// Seconds into the clip.
            public let from: Double
            public let to: Double
        }

        public let number: Int
        /// "walls" or "roof edges" for close-ups, which are numbered on from the rings.
        public let closeUp: String?
        /// The camera's tilt halfway along: -90 is straight down.
        public let tilt: Double
        public let starts: Spot
        public let clips: [Clip]
        public let photosPlanned: Int
        public let photosTaken: Int
        public let missing: [Missing]
        public let images: [Image]
    }

    /// Photos that should have been there, or part of a leg nobody filmed.
    public struct Missing: Sendable, Codable {
        /// How many photos, for a flight that took photos.
        public let photos: Int?
        public let from: Spot
        public let to: Spot
    }

    /// One of the images Groundline would export.
    public struct Image: Sendable, Codable {
        public let file: String
        /// Seconds into the clip. Nil for a photo.
        public let at: Double?
        public let spot: Spot
    }

    public let name: String
    /// "House", as the app calls it.
    public let kind: String
    /// What its legs are: "ring", "row", "line" or "route".
    public let noun: String
    public let flown: Date
    public let takeOff: Coordinate
    /// The lens the plan is for, in millimetres on a 35 mm camera.
    public let lens: Int
    public let isVideo: Bool
    public let legs: [Leg]
    /// Where each file is on this Mac, by name.
    public let paths: [String: String]

    public init?(_ footage: Footage, of plan: FlightPlan, kind: String, lens: Lens) {
        guard !footage.isEmpty, let flown = footage.flown else { return nil }
        let course = footage.course, shots = footage.shots()
        func spot(_ point: Point, _ up: Double) -> Spot { Spot(east: (point.x * 100).rounded() / 100, north: (point.y * 100).rounded() / 100, up: (up * 100).rounded() / 100) }
        func spot(at along: Double) -> Spot { let node = course.node(at: along); return spot(node.point, node.up) }
        func name(_ file: Int) -> String { footage.files[file].url.lastPathComponent }
        self.name = plan.name
        self.kind = kind
        noun = course.noun
        self.flown = flown
        takeOff = plan.takeOff
        self.lens = lens.id
        isVideo = footage.isVideo
        legs = course.legs.indices.map { index in
            let leg = course.legs[index], here = shots.filter { $0.leg == index }
            return Leg(number: leg.number, closeUp: leg.closeUp == nil ? nil : course.name(of: index).lowercased(), tilt: course.node(at: (leg.along.lowerBound + leg.along.upperBound) / 2).tilt.rounded(), starts: footage.first(of: index).map { spot($0.point, $0.up) } ?? spot(at: leg.along.lowerBound),
                       clips: footage.clips(of: index).map { .init(file: name($0.file), from: ($0.from * 10).rounded() / 10, to: ($0.to * 10).rounded() / 10) },
                       photosPlanned: leg.photos, photosTaken: footage.isVideo ? 0 : here.count,
                       missing: footage.gaps.filter { $0.leg == index }.map {
                           Missing(photos: $0.photos, from: spot(at: $0.places.first ?? $0.along.lowerBound), to: spot(at: $0.places.last ?? $0.along.upperBound))
                       },
                       images: here.map { Image(file: name($0.file), at: $0.at.map { ($0 * 1000).rounded() / 1000 }, spot: spot($0.point, $0.up)) })
        }
        paths = Dictionary(footage.files.filter { if case .used = $0.fit { true } else { false } }.map { ($0.url.lastPathComponent, $0.url.path) }, uniquingKeysWith: { first, _ in first })
    }

    private static let folder = URL.applicationSupportDirectory.appending(path: "Groundline/Flights")

    private var images: Int { legs.reduce(0) { $0 + $1.images.count } }

    /// Keeps one for each time a plan was flown. Adding the same footage again replaces it, unless less of it fits now.
    public func save() throws {
        // How much of it fits can change when the first of it was taken. A card is used again, so the same names on another day are something else.
        let same = Self.saved().filter { _, last in
            abs(last.flown.timeIntervalSince(flown)) < 1 || abs(last.flown.timeIntervalSince(flown)) < 86_400 && !Set(last.paths.values).isDisjoint(with: paths.values)
        }
        guard !same.contains(where: { $0.record.images > images }) else { return }
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        for (file, _) in same { try FileManager.default.removeItem(at: file) }
        try JSONEncoder().encode(self).write(to: Self.folder.appending(path: "\(Int(flown.timeIntervalSince1970)).json"), options: .atomic)
    }

    private static func saved() -> [(file: URL, record: FlightRecord)] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .compactMap { file in (try? JSONDecoder().decode(FlightRecord.self, from: Data(contentsOf: file))).map { (file, $0) } }
    }

    /// Every flight kept, the newest first.
    public static func all() -> [FlightRecord] { saved().map(\.record).sorted { $0.flown > $1.flown } }
}

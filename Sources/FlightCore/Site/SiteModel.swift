import Foundation

/// What stands on the ground around a plan: the highest thing over every half metre, which ground heights leave out.
public struct SiteModel: Sendable, Equatable {
    public enum Source: Sendable, Codable, Equatable {
        /// A government survey, and when it was flown if the file says.
        case lidar(Date?)
        /// A model made from the plan's own footage.
        case footage(Date)
    }

    public let source: Source
    /// The middle of it.
    public let origin: Coordinate
    /// Cells on each side of a square. Row by row from the south-west.
    public let side: Int
    /// Above the survey's own zero, so only ever used as differences from the ground at take-off.
    let ground: [Float], top: [Float]
    /// Where the survey says there is a building.
    let isBuilding: [Bool]
    /// Whether the survey left out which map grid it is on. A wrong guess puts everything 1.8 m to one side.
    public internal(set) var isGridGuessed = false
    /// Power lines around the plan it is used for, and what the pilot put on the map. They aren't saved with it.
    var marked = MarkedRoom()
    /// The tops of the power lines, in metres from the middle of the site and above the survey's own zero.
    public var wireTops: [(places: [Point], heights: [Double])] { marked.wireTops }

    /// In metres.
    public static let cell = 0.5

    /// Whether it was made from footage, rather than a survey.
    public var isFootage: Bool { if case .footage = source { true } else { false } }
    /// What the pilot calls it.
    var name: String { isFootage ? "footage" : "LiDAR" }

    /// From the middle to an edge, in metres.
    public var reach: Double { Double(side - 1) / 2 * Self.cell }

    /// Something this low counts as ground: grass, a fence or a garden bed is under anything the drone would do.
    static let low = 1.0

    /// Heights are kept to the centimetre, the same as in a saved plan, so opening one again never changes a flight.
    init(source: Source, origin: Coordinate, side: Int, ground: [Float], top: [Float], isBuilding: [Bool]) {
        let base = Self.base(of: ground)
        func kept(_ heights: [Float]) -> [Float] { heights.map { $0.isNaN ? .nan : base + Float(Self.centimetres($0, over: base)) / 100 } }
        (self.source, self.origin, self.side, self.ground, self.top, self.isBuilding) = (source, origin, side, kept(ground), kept(top), isBuilding)
    }

    /// The whole metre that heights are counted from.
    private static func base(of ground: [Float]) -> Float { (((ground.min() ?? 0) * 100).rounded() / 100).rounded(.down) }
    private static func centimetres(_ height: Float, over base: Float) -> UInt16 { UInt16(min(max((height - base) * 100, 0), 65_534).rounded()) }

    /// From points within `reach` metres of a place.
    init?(_ points: [PointCloud.Point], around origin: Coordinate, reach: Double, surveyed: Date?) {
        let side = Int((reach / Self.cell).rounded(.up)) * 2 + 1, middle = Double(side / 2)
        var ground = [Float](repeating: .nan, count: side * side), top = ground, second = ground
        var kinds = [(building: Int32, plant: Int32)](repeating: (0, 0), count: side * side)
        for point in points {
            let column = Int((Double(point.x) / Self.cell + middle).rounded()), row = Int((Double(point.y) / Self.cell + middle).rounded())
            guard (0..<side).contains(column), (0..<side).contains(row) else { continue }
            let k = row * side + column
            if point.kind == .ground { if !(ground[k] <= point.z) { ground[k] = point.z } }
            if point.kind == .building { kinds[k].building += 1 } else if point.kind == .plant { kinds[k].plant += 1 }
            if !(top[k] >= point.z) { (second[k], top[k]) = (top[k], point.z) } else if !(second[k] >= point.z) { second[k] = point.z }
        }
        guard let ground = Self.filled(ground, side) else { return nil }
        // A bird or a stray reflection is one point with nothing near it. A wire has more of itself on both sides.
        let seen = top
        for k in top.indices where top[k] - ground[k] > 3 {
            let near = Self.around(k, 3, side).contains { $0 != k && abs(seen[$0] - top[k]) < 2.5 }
            if !near { top[k] = second[k].isNaN ? ground[k] : second[k] }
        }
        var isBuilding = kinds.map { $0.building > 0 && $0.building >= $0.plant }
        // Half a metre can fall between points. It is as high as what is next to it, to be safe.
        for _ in 0..<4 {
            let last = top, was = isBuilding
            for k in top.indices where last[k].isNaN {
                let near = Self.around(k, 1, side).filter { !last[$0].isNaN }
                guard near.count > 2 else { continue }
                top[k] = near.map { last[$0] }.max()!
                isBuilding[k] = near.count { was[$0] } * 2 > near.count
            }
        }
        self.init(source: .lidar(surveyed), origin: origin, side: side, ground: ground, top: zip(top, ground).map { max($0, $1) }, isBuilding: isBuilding)
    }

    /// The cells in a square around one, with it.
    static func around(_ k: Int, _ out: Int, _ side: Int) -> [Int] {
        let row = k / side, column = k % side
        return (max(row - out, 0)...min(row + out, side - 1)).flatMap { row in (max(column - out, 0)...min(column + out, side - 1)).map { row * side + $0 } }
    }

    /// Ground under roofs and trees, from the ground around them: spread in from the edges, then smoothed. Nil without any.
    static func filled(_ heights: [Float], _ side: Int) -> [Float]? {
        let known = heights.filter { !$0.isNaN }
        guard !known.isEmpty else { return nil }
        // Halves the grid until every cell has something in it, then fills each finer one from the last.
        guard known.count < heights.count else { return heights }
        guard side > 2 else { return heights.map { $0.isNaN ? known.reduce(0, +) / Float(known.count) : $0 } }
        let half = (side + 1) / 2
        var sum = [Float](repeating: 0, count: half * half), count = sum
        for k in heights.indices where !heights[k].isNaN {
            let to = k / side / 2 * half + k % side / 2
            (sum[to], count[to]) = (sum[to] + heights[k], count[to] + 1)
        }
        guard let coarse = filled(zip(sum, count).map { $1 > 0 ? $0 / $1 : .nan }, half) else { return nil }
        return heights.indices.map { k in
            guard heights[k].isNaN else { return heights[k] }
            // A coarse cell's middle is half a fine cell past its first one.
            let x = max((Double(k % side) - 0.5) / 2, 0), y = max((Double(k / side) - 0.5) / 2, 0)
            let i = min(Int(x), max(half - 2, 0)), j = min(Int(y), max(half - 2, 0)), fx = Float(min(x - Double(i), 1)), fy = Float(min(y - Double(j), 1))
            let right = min(i + 1, half - 1), up = min(j + 1, half - 1)
            return (coarse[j * half + i] * (1 - fx) + coarse[j * half + right] * fx) * (1 - fy) + (coarse[up * half + i] * (1 - fx) + coarse[up * half + right] * fx) * fy
        }
    }
}

// MARK: Drawing it

/// The highest thing over each square of part of a site, for drawing. In metres from the site's middle, and row by row from the south-west.
public struct Relief: Sendable {
    public let origin: Coordinate
    /// The middle of the first square, how wide each one is, and how many there are each way.
    public let corner: Point
    public let step: Double
    public let side: Int
    public let ground, top: [Double]
    public let isBuilding: [Bool]

    public func point(_ row: Int, _ column: Int) -> Point { Point(corner.x + Double(column) * step, corner.y + Double(row) * step) }
}

extension SiteModel {
    /// Everything within `metres` each way of a place, with `cells` of the survey's own to each square.
    func relief(around place: Coordinate, within metres: Double, cells: Int, lift: Double) -> Relief {
        let middle = LocalFrame(origin: origin).point(place), side = Int(metres / Self.cell) / cells * 2 + 1
        let first = (column(middle.x) - side / 2 * cells, column(middle.y) - side / 2 * cells)
        var ground: [Double] = [], top = ground, isBuilding: [Bool] = []
        for row in 0..<side {
            for column in 0..<side {
                var tops: [Double] = [], grounds: [Double] = [], roofs = 0
                for up in 0..<cells {
                    for right in 0..<cells {
                        let x = first.0 + column * cells + right, y = first.1 + row * cells + up
                        guard (0..<self.side).contains(x), (0..<self.side).contains(y) else { continue }
                        let cell = y * self.side + x
                        grounds.append(Double(self.ground[cell]))
                        tops.append(height(of: cell) ?? Double(self.ground[cell]))
                        if self.isBuilding[cell] { roofs += 1 }
                    }
                }
                ground.append(grounds.isEmpty ? .nan : grounds.reduce(0, +) / Double(grounds.count) + lift)
                top.append((tops.max() ?? .nan) + lift)
                isBuilding.append(roofs * 2 > cells * cells)
            }
        }
        let shift = Double(cells - 1) / 2 * Self.cell
        return Relief(origin: origin, corner: Point(Double(first.0 - self.side / 2) * Self.cell + shift, Double(first.1 - self.side / 2) * Self.cell + shift),
                      step: Double(cells) * Self.cell, side: side, ground: ground, top: top, isBuilding: isBuilding)
    }

    /// The highest thing right below a place, above the survey's own zero.
    public func height(at p: Point) -> Double? { cell(at: p).flatMap(height(of:)) }
}

// MARK: Reading a survey

extension SiteModel {
    /// Reads the part of a survey around a plan, from LAS or LAZ files, folders of them, or the ZIP file a government site sends.
    /// `progress` goes from 0 to 1. The tiles that aren't near are never read.
    public static func lidar(_ places: [URL], around middle: Coordinate, reach: Double, on date: Date = .now,
                             progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> SiteModel {
        let work = Task.detached(priority: .userInitiated) {
            var search = Search(middle: middle, reach: reach, date: date, progress: progress)
            let files = places.flatMap { place -> [URL] in
                guard (try? place.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [place] }
                let inside = FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                return (inside?.allObjects as? [URL] ?? []).sorted { $0.path < $1.path }
            }
            for (index, file) in files.enumerated() {
                search.span = (Double(index) / Double(files.count), Double(index + 1) / Double(files.count))
                guard Search.isWanted(file.lastPathComponent) else { search.skipped.insert(file.pathExtension.lowercased()); continue }
                try search.read(try Data(contentsOf: file, options: .alwaysMapped), named: file.lastPathComponent)
            }
            return try search.model()
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private struct Search {
        struct Tile {
            var points: [PointCloud.Point]
            let surveyed: Date?
            var isGridGuessed: Bool
        }

        let middle: Coordinate, reach: Double, date: Date
        let progress: @Sendable (Double) -> Void
        /// The part of the whole job that what is being read now is.
        var span = (from: 0.0, to: 1.0)
        var found: [Tile] = []
        var isElsewhere = false
        var skipped: Set<String> = []

        static func isWanted(_ name: String) -> Bool { ["las", "laz", "zip"].contains(name.split(separator: ".").last?.lowercased() ?? "") }

        mutating func read(_ data: Data, named name: String) throws {
            try Task.checkCancellation()
            guard name.lowercased().hasSuffix(".zip") else { return try read(PointCloud(data, name: name)) }
            guard let archive = Archive(data) else { throw PlanError.terrain("\(name) hasn’t finished downloading, or is damaged") }
            let wanted = archive.entries.filter { Self.isWanted($0.name) }, whole = span
            skipped.formUnion(archive.entries.filter { !Self.isWanted($0.name) }.compactMap { $0.name.split(separator: ".").last?.lowercased() })
            let total = Double(max(wanted.reduce(0) { $0 + $1.size }, 1))
            var done = 0.0
            for entry in wanted {
                try Task.checkCancellation()
                let from = whole.from + (whole.to - whole.from) * done / total
                done += Double(entry.size)
                span = (from, whole.from + (whole.to - whole.from) * done / total)
                let title = String(entry.name.split(separator: "/").last ?? "")
                // Most tiles in a survey are nowhere near, and the first part of one says where it is.
                if !title.lowercased().hasSuffix(".zip") {
                    guard let head = archive.contents(of: entry, first: PointCloud.head) else { throw damaged(title) }
                    guard try PointCloud(head, name: title).reaches(middle, within: reach, on: date) else {
                        isElsewhere = true
                        progress(span.to)
                        continue
                    }
                }
                guard let contents = archive.contents(of: entry) else { throw damaged(title) }
                try read(contents, named: title)
                progress(span.to)
            }
        }

        private func damaged(_ name: String) -> PlanError { .terrain("\(name) is damaged. Download it again.") }

        private mutating func read(_ cloud: PointCloud) throws {
            guard cloud.reaches(middle, within: reach, on: date) else { return isElsewhere = true }
            let span = span, progress = progress
            let found = try cloud.points(around: middle, within: reach, on: date) { progress(span.from + (span.to - span.from) * $0) }
            if !found.points.isEmpty { self.found.append(Tile(points: found.points, surveyed: found.surveyed, isGridGuessed: cloud.isGridGuessed)) }
        }

        /// The newest survey that covers what any of them do. Trees grow, so an older one is no use beside it.
        private var newest: Tile {
            let sorted = found.sorted { $0.surveyed ?? .distantPast > $1.surveyed ?? .distantPast }
            var surveys: [Tile] = []
            for tile in sorted {
                // One survey can take a few weeks.
                if let last = surveys.last.map({ $0.surveyed ?? .distantPast }), last.timeIntervalSince(tile.surveyed ?? .distantPast) < 100 * 86_400 {
                    surveys[surveys.count - 1].points += tile.points
                    if tile.isGridGuessed { surveys[surveys.count - 1].isGridGuessed = true }
                } else { surveys.append(tile) }
            }
            func squares(_ points: [PointCloud.Point]) -> Int { Set(points.map { SIMD2(Int32($0.x / 5), Int32($0.y / 5)) }).count }
            let covered = surveys.map { squares($0.points) }, most = covered.max() ?? 0
            return surveys[covered.firstIndex { $0 * 100 >= most * 97 } ?? 0]
        }

        func model() throws -> SiteModel {
            try Task.checkCancellation()
            guard !found.isEmpty else {
                if isElsewhere { throw PlanError.terrain("That LiDAR is for somewhere else. It doesn’t reach this plan.") }
                throw PlanError.terrain(skipped.isDisjoint(with: ["tif", "tiff", "asc", "xyz"]) ? "There is no LiDAR in there. Add the file ELVIS sent."
                    : "That is a height map of bare ground. On ELVIS, tick Point Clouds.")
            }
            let newest = newest
            guard var model = SiteModel(newest.points, around: middle, reach: reach, surveyed: newest.surveyed) else {
                throw PlanError.terrain("That LiDAR doesn’t say which points are ground, so Groundline can’t tell how high anything is")
            }
            model.isGridGuessed = newest.isGridGuessed
            return model
        }
    }
}

// MARK: Saving

extension SiteModel: Codable {
    private enum CodingKeys: CodingKey { case source, origin, side, heights, isGridGuessed }

    /// Heights go in as centimetres above the lowest, which packs to under a megabyte.
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(source, forKey: .source)
        try values.encode(origin, forKey: .origin)
        try values.encode(side, forKey: .side)
        if isGridGuessed { try values.encode(true, forKey: .isGridGuessed) }
        let base = Self.base(of: ground)
        var data = Data()
        data.append(little: base.bitPattern)
        for heights in [ground, top] {
            // Differences along a row are small, so they pack better.
            var last: UInt16 = 0
            for height in heights {
                let now = height.isNaN ? UInt16.max : Self.centimetres(height, over: base)
                data.append(little: now &- last)
                last = now
            }
        }
        data.append(contentsOf: isBuilding.map { $0 ? 1 : 0 })
        try values.encode((data as NSData).compressed(using: .zlib) as Data, forKey: .heights)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let side = try values.decode(Int.self, forKey: .side), count = side * side
        let damaged = DecodingError.dataCorruptedError(forKey: .heights, in: values, debugDescription: "This is not a site")
        guard (3...4_001).contains(side), side % 2 == 1 else { throw damaged }
        let data = try (try values.decode(Data.self, forKey: .heights) as NSData).decompressed(using: .zlib) as Data, bytes = [UInt8](data)
        guard bytes.count == 4 + count * 5, let base = ByteReader(data).uint32(0).map(Float.init(bitPattern:)), (-200...3_000).contains(base) else { throw damaged }
        func heights(from start: Int) -> [Float] {
            var last: UInt16 = 0
            return (0..<count).map { k in
                last = last &+ (UInt16(bytes[start + k * 2]) | UInt16(bytes[start + k * 2 + 1]) << 8)
                return last == .max ? .nan : base + Float(last) / 100
            }
        }
        let ground = heights(from: 4), top = heights(from: 4 + count * 2)
        guard !ground.contains(where: \.isNaN) else { throw damaged }
        self.init(source: try values.decode(Source.self, forKey: .source), origin: try values.decode(Coordinate.self, forKey: .origin), side: side,
                  ground: ground, top: top, isBuilding: bytes[(4 + count * 4)...].map { $0 == 1 })
        isGridGuessed = try values.decodeIfPresent(Bool.self, forKey: .isGridGuessed) ?? false
    }
}

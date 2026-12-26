import Dispatch
import Foundation
import LazPerf
import Synchronization

/// One LAS or LAZ file, which is how aerial LiDAR is handed out.
struct PointCloud {
    struct Point {
        /// Metres from the middle of the area asked for.
        let x, y: Float
        /// Above the survey's zero, which is close to sea level.
        let z: Float
        let kind: Kind
    }

    /// What a point hit, from the classes the American Society for Photogrammetry fixed for LAS files.
    enum Kind: UInt8 {
        case ground, plant, building, other

        /// Nil for noise, which isn't anything.
        init?(code: UInt8) {
            switch code {
            case 2, 8: self = .ground
            case 3, 4, 5: self = .plant
            case 6: self = .building
            case 7, 18: return nil
            default: self = .other
            }
        }
    }

    let grid: MapGrid
    /// Whether that came from the file's name, because the file itself doesn't say.
    let isGridGuessed: Bool
    /// West, south, east and north, in the file's own coordinates.
    let bounds: (west: Double, south: Double, east: Double, north: Double)
    private let data: Data
    private let start: Int, count: Int, format: Int, record: Int, extra: Int
    private let scale: (x: Double, y: Double, z: Double), offset: (x: Double, y: Double, z: Double)
    /// When the file was written, for surveys that don't say when they were flown.
    private let written: Date?
    /// Points in a compressed chunk. Nil when nothing is compressed.
    private let chunk: UInt32?
    private let hasDates: Bool

    /// How much of a file has everything `init` needs, unless its notes about itself are very long.
    static let head = 65_536

    /// `data` can be only the head, to see where a file is before reading all of it. `name` is for files that don't say which coordinates they use.
    init(_ data: Data, name: String) throws(PlanError) {
        let bytes = Bytes(data)
        guard data.starts(with: Data("LASF".utf8)), let minor: UInt8 = bytes[25], let header: UInt16 = bytes[94], let start: UInt32 = bytes[96],
              let notes: UInt32 = bytes[100], let code: UInt8 = bytes[104], let record: UInt16 = bytes[105], let few: UInt32 = bytes[107],
              let flags: UInt16 = bytes[6], data.count >= 227 else { throw Self.damaged(name) }
        let format = Int(code & 0x3F), isPacked = code & 0x80 != 0
        guard let size = [20, 28, 26, 34, 57, 63, 30, 36, 38, 59, 67].dropFirst(format).first, record >= size else { throw Self.damaged(name) }
        let many: UInt64? = minor >= 4 ? bytes[247] : nil
        func three(_ at: Int) throws(PlanError) -> (x: Double, y: Double, z: Double) {
            guard let x: Double = bytes[at], let y: Double = bytes[at + 8], let z: Double = bytes[at + 16], x.isFinite, y.isFinite, z.isFinite else { throw Self.damaged(name) }
            return (x, y, z)
        }
        (scale, offset) = (try three(131), try three(155))
        guard let east: Double = bytes[179], let west: Double = bytes[187], let north: Double = bytes[195], let south: Double = bytes[203],
              west <= east, south <= north else { throw Self.damaged(name) }

        var grid: MapGrid?, chunk: UInt32?, at = Int(header)
        for _ in 0..<min(notes, 1_000) {
            guard let user = bytes.text(at + 2, 16), let id: UInt16 = bytes[at + 18], let length: UInt16 = bytes[at + 20] else { break }
            let body = at + 54
            switch (user, id) {
            case ("LASF_Projection", 34735): grid = grid ?? Self.grid(keys: bytes, at: body, length: Int(length))
            case ("LASF_Projection", 34737), ("LASF_Projection", 2112): grid = bytes.text(body, Int(length)).flatMap(MapGrid.init(name:)) ?? grid
            case ("laszip encoded", 22204): chunk = bytes[body + 12]
            default: break
            }
            at = body + Int(length)
        }
        if grid == nil, minor >= 4, let far: UInt64 = bytes[235], let more: UInt32 = bytes[243], far < UInt64(data.count) {
            at = Int(far)
            for _ in 0..<min(more, 1_000) {
                guard let user = bytes.text(at + 2, 16), let id: UInt16 = bytes[at + 18], let length: UInt64 = bytes[at + 20], length < UInt64(data.count) else { break }
                if user == "LASF_Projection", id == 2112 { grid = bytes.text(at + 60, Int(length)).flatMap(MapGrid.init(name:)) }
                at += 60 + Int(length)
            }
        }
        let day: UInt16 = bytes[90] ?? 0, year = Int(bytes[92] as UInt16? ?? 0)
        written = (1990...2100).contains(year) ? Calendar(identifier: .gregorian).date(from: DateComponents(year: year, day: max(Int(day), 1))) : nil
        guard !isPacked || chunk != nil && [0, 1, 2, 3, 6, 7, 8].contains(format) else {
            throw .terrain("\(name) is compressed in a way Groundline can’t read")
        }
        isGridGuessed = grid == nil
        guard let grid = grid ?? Self.grid(named: name, near: (west, south), in: year) else { throw .terrain("\(name) doesn’t say which map coordinates it uses") }
        self.grid = grid
        bounds = (west, south, east, north)
        self.data = data
        (self.start, count, self.format, self.record, extra) = (Int(start), Int(clamping: many.flatMap { $0 > 0 ? $0 : nil } ?? UInt64(few)), format, Int(record), Int(record) - size)
        self.chunk = isPacked ? chunk : nil
        hasDates = flags & 1 == 1 && [1, 3, 4, 5, 6, 7, 8, 9, 10].contains(format)
    }

    private static func damaged(_ name: String) -> PlanError { .terrain("\(name) is damaged. Download it again.") }

    private static func grid(keys bytes: Bytes, at start: Int, length: Int) -> MapGrid? {
        for key in stride(from: start + 8, to: start + length - 7, by: 8) {
            // The code itself, for a projected or then a geographic system.
            guard let id: UInt16 = bytes[key], [3072, 2048].contains(id), let place: UInt16 = bytes[key + 2], place == 0, let code: UInt16 = bytes[key + 6] else { continue }
            if let grid = MapGrid(code: Int(code)) { return grid }
        }
        return nil
    }

    /// State surveys put the zone in the file's name, and often the year. They went over to GDA2020 during 2020.
    private static func grid(named name: String, near corner: (x: Double, y: Double), in written: Int) -> MapGrid? {
        guard (100_000...900_000).contains(corner.x), (4_500_000...9_500_000).contains(corner.y),
              let zone = name.firstMatch(of: /[zZ](?:one)?_?([45]\d)/).flatMap({ Int($0.1) }) ?? name.firstMatch(of: /_([45]\d)_/).flatMap({ Int($0.1) }) else { return nil }
        let year = name.firstMatch(of: /(?:19|20)\d\d/).flatMap { Int($0.0) } ?? written
        return MapGrid(datum: year > 2020 || name.uppercased().contains("GDA2020") ? .gda2020 : .gda94, zone: zone)
    }

    /// Whether any of the file could be in a square this far each way from a place.
    func reaches(_ middle: Coordinate, within metres: Double, on date: Date) -> Bool {
        let box = box(around: middle, metres, on: date)
        return box.west <= bounds.east && box.east >= bounds.west && box.south <= bounds.north && box.north >= bounds.south
    }

    private func box(around middle: Coordinate, _ metres: Double, on date: Date) -> (west: Double, south: Double, east: Double, north: Double) {
        let frame = LocalFrame(origin: middle)
        let corners = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { grid.point(frame.coordinate(FlightCore.Point($0.0 * metres, $0.1 * metres)), on: date) }
        return (corners.map(\.x).min()!, corners.map(\.y).min()!, corners.map(\.x).max()!, corners.map(\.y).max()!)
    }

    /// Every point in a square this far each way from a place, and when they were surveyed, as near as the file says.
    func points(around middle: Coordinate, within metres: Double, on date: Date, progress: @Sendable (Double) -> Void = { _ in }) throws -> (points: [Point], surveyed: Date?) {
        let box = box(around: middle, metres, on: date), frame = LocalFrame(origin: middle), centre = grid.point(middle, on: date)
        // Over a few hundred metres, going from the survey's grid to metres from the middle is a turn and a stretch, to within a millimetre.
        let step = grid.zone == nil ? 1e-3 : 100.0
        guard let right = grid.coordinate(x: centre.x + step, y: centre.y, on: date), let up = grid.coordinate(x: centre.x, y: centre.y + step, on: date) else {
            throw PlanError.terrain("This survey is somewhere else")
        }
        let across = frame.point(right) * (1 / step), along = frame.point(up) * (1 / step)

        let chunks: [(offset: Int, end: Int, points: Int)]
        if let chunk {
            var table = [laz_chunk](repeating: laz_chunk(), count: chunk == .max ? 100_000 : count / Int(max(chunk, 1)) + 2)
            let found = data.withUnsafeBytes { bytes in
                laz_chunks(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, UInt64(start), chunk, UInt64(count), &table, table.count)
            }
            guard found >= 0, found <= table.count else { throw PlanError.terrain("This LiDAR file is damaged. Download it again.") }
            chunks = (0..<found).map { (Int(table[$0].offset), $0 + 1 < found ? Int(table[$0 + 1].offset) : data.count, Int(table[$0].points)) }
        } else {
            guard start + count * record <= data.count else { throw PlanError.terrain("This LiDAR file is damaged. Download it again.") }
            chunks = stride(from: 0, to: count, by: 50_000).map { (start + $0 * record, start + min($0 + 50_000, count) * record, min(50_000, count - $0)) }
        }

        let isNew = format >= 6, clock = [1: 20, 3: 20, 4: 20, 5: 20][format] ?? 22
        let result = Mutex<(points: [Point], times: [Double], done: Int, isDamaged: Bool)>(([], [], 0, false))
        let isCancelled = Mutex(false)
        withUnsafeCurrentTask { task in
            data.withUnsafeBytes { (file: UnsafeRawBufferPointer) in
                nonisolated(unsafe) let file = file, task = task
                DispatchQueue.concurrentPerform(iterations: chunks.count) { index in
                    if task?.isCancelled == true { return isCancelled.withLock { $0 = true } }
                    let chunk = chunks[index]
                    var found: [Point] = [], time: Double?
                    func read(_ records: UnsafeRawBufferPointer) {
                        for i in 0..<chunk.points {
                            let at = i * record
                            let x = Double(records.loadUnaligned(fromByteOffset: at, as: Int32.self)) * scale.x + offset.x
                            let y = Double(records.loadUnaligned(fromByteOffset: at + 4, as: Int32.self)) * scale.y + offset.y
                            guard x >= box.west, x <= box.east, y >= box.south, y <= box.north else { continue }
                            let code = isNew ? records[at + 16] : records[at + 15] & 0x1F, isWithheld = isNew ? records[at + 15] & 4 != 0 : records[at + 15] & 0x80 != 0
                            guard !isWithheld, let kind = Kind(code: code) else { continue }
                            let z = Double(records.loadUnaligned(fromByteOffset: at + 8, as: Int32.self)) * scale.z + offset.z
                            let place = across * (x - centre.x) + along * (y - centre.y)
                            found.append(Point(x: Float(place.x), y: Float(place.y), z: Float(z), kind: kind))
                            if hasDates, time == nil { time = records.loadUnaligned(fromByteOffset: at + clock, as: Double.self) }
                        }
                    }
                    var isDamaged = false
                    if self.chunk == nil { read(UnsafeRawBufferPointer(rebasing: file[chunk.offset..<chunk.end])) } else {
                        let records = UnsafeMutableRawBufferPointer.allocate(byteCount: max(chunk.points * record, 1), alignment: 8)
                        defer { records.deallocate() }
                        isDamaged = laz_unpack(file.baseAddress! + chunk.offset, chunk.end - chunk.offset, Int32(format), Int32(extra), UInt32(chunk.points), record, records.baseAddress!) == 0
                        if !isDamaged { read(UnsafeRawBufferPointer(records)) }
                    }
                    let done = result.withLock { all in
                        all.points += found
                        if let time { all.times.append(time) }
                        all.isDamaged = all.isDamaged || isDamaged
                        all.done += 1
                        return all.done
                    }
                    progress(Double(done) / Double(chunks.count))
                }
            }
        }
        if isCancelled.withLock({ $0 }) { throw CancellationError() }
        let all = result.withLock { $0 }
        guard !all.isDamaged else { throw PlanError.terrain("This LiDAR file is damaged. Download it again.") }
        // Seconds since GPS time began in 1980, less a billion.
        let times = all.times.sorted(), middleTime = times.isEmpty ? nil : times[times.count / 2]
        return (all.points, middleTime.map { Date(timeIntervalSince1970: 315_964_800 + 1_000_000_000 + $0) } ?? written)
    }
}

/// Little-endian numbers at places in a file that can be far bigger than memory.
struct Bytes {
    private let data: Data
    init(_ data: Data) { self.data = data }
    var count: Int { data.count }

    subscript<Value: BitwiseCopyable>(_ at: Int) -> Value? {
        guard at >= 0, at <= data.count - MemoryLayout<Value>.size else { return nil }
        return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: Value.self) }
    }

    /// Up to the first zero.
    func text(_ at: Int, _ length: Int) -> String? {
        guard at >= 0, length >= 0, at <= data.count - length else { return nil }
        let from = data.startIndex + at
        return String(decoding: data[from..<from + length].prefix { $0 != 0 }, as: UTF8.self)
    }
}

import Foundation

/// A video from a DJI drone, and where the drone was for each of its frames. DJI keeps that in a track of its own, called
/// `djmd`, with one protobuf message for each frame. Players skip it.
public struct Clip: Sendable {
    public let url: URL
    public let started: Date
    /// In seconds.
    public let duration: Double
    private let messages: [(at: Double, offset: UInt64, size: Int)]

    struct Position: Sendable {
        /// Seconds into the clip.
        let at: Double
        let place: Coordinate
        /// Above take-off, in metres.
        let up: Double
        /// The camera's: -90 is straight down. Nil when the drone doesn't say.
        let tilt: Double?
    }

    /// Nil when the file has no positions, such as one from another camera.
    public init?(_ url: URL) {
        guard let file = try? FileHandle(forReadingFrom: url), let movie = Self.movie(in: file),
              let header = movie.box("mvhd", in: movie.all) else { return nil }
        defer { try? file.close() }
        for track in movie.boxes("trak", in: movie.all) {
            guard let media = movie.box("mdia", in: track), let clock = movie.box("mdhd", in: media),
                  let table = movie.box("minf", in: media).flatMap({ movie.box("stbl", in: $0) }),
                  let kind = movie.box("stsd", in: table), movie.name(kind.lowerBound + 12) == "djmd" else { continue }
            let isLong = movie.bytes[clock.lowerBound] == 1
            guard let ticks = movie.uint32(clock.lowerBound + (isLong ? 20 : 12)), ticks > 0,
                  let messages = movie.samples(table, ticks: Double(ticks)), let last = messages.last else { return nil }
            self.url = url
            self.messages = messages
            duration = last.at + (messages.count > 1 ? last.at / Double(messages.count - 1) : 0)
            // Seconds from 1904, in UTC.
            let made = movie.bytes[header.lowerBound] == 1 ? movie.uint64(header.lowerBound + 4) : movie.uint32(header.lowerBound + 4).map(UInt64.init)
            started = Date(timeIntervalSince1970: Double(made ?? 0) - 2_082_844_800)
            return
        }
        return nil
    }

    /// Positions about this many seconds apart. Frames from before the drone had a fix are left out.
    func positions(every seconds: Double) throws -> [Position] {
        let file = try FileHandle(forReadingFrom: url), step = max(1, Int((seconds * Double(messages.count) / duration).rounded()))
        defer { try? file.close() }
        return try stride(from: 0, to: messages.count, by: step).compactMap { index in
            let message = messages[index]
            try file.seek(toOffset: message.offset)
            guard let bytes = try file.read(upToCount: message.size), bytes.count == message.size else { throw CocoaError(.fileReadCorruptFile) }
            return Self.position([UInt8](bytes)[...], at: message.at)
        }
    }

    /// Every drone in `Aircraft` keeps these in the same fields. Checked on a Mini 5 Pro's clips; the others are from ExifTool's tables.
    private static func position(_ message: ArraySlice<UInt8>, at: Double) -> Position? {
        guard let state = field(3, 3, in: message), let spot = field(4, 1, in: state),
              var latitude = number(Double.self, field(2, in: spot)), var longitude = number(Double.self, field(3, in: spot)),
              latitude != 0 || longitude != 0 else { return nil }
        // Older drones write radians. Nowhere in Australia is within 3.2° of Greenwich.
        if abs(longitude) <= .pi { (latitude, longitude) = (latitude * 180 / .pi, longitude * 180 / .pi) }
        guard let place = try? Coordinate(latitude: latitude, longitude: longitude) else { return nil }
        // Protobuf leaves out a zero, so there is no height on the ground and no tilt when the camera is level.
        let tilt = field(3, 4, 3, in: message).map { gimbal in field(1, in: gimbal).map(whole) ?? 0 }
        return Position(at: at, place: place, up: Double(number(Float.self, field(5, 1, in: state)) ?? 0) / 1000, tilt: tilt.map { Double($0) / 10 })
    }

    private static func whole(_ bytes: ArraySlice<UInt8>) -> Int {
        Int(truncatingIfNeeded: bytes.reversed().reduce(UInt64(0)) { $0 << 7 | UInt64($1 & 0x7f) })
    }

    private static func number<T>(_: T.Type, _ bytes: ArraySlice<UInt8>?) -> T? {
        guard let bytes, bytes.count == MemoryLayout<T>.size else { return nil }
        return bytes.withUnsafeBytes { $0.loadUnaligned(as: T.self) }
    }

    /// A field inside messages inside a protobuf message.
    private static func field(_ path: Int..., in message: ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
        path.reduce(message) { message, number in message.flatMap { find(number, in: $0) } }
    }

    private static func find(_ wanted: Int, in message: ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
        var at = message.startIndex
        func varint() -> Int? {
            var value: UInt64 = 0
            for shift in stride(from: 0, to: 64, by: 7) {
                guard at < message.endIndex else { return nil }
                value |= UInt64(message[at] & 0x7f) << UInt64(shift)
                at += 1
                if message[at - 1] < 0x80 { return Int(truncatingIfNeeded: value) }
            }
            return nil
        }
        while at < message.endIndex {
            guard let key = varint() else { return nil }
            let start: Int
            switch key & 7 {
            case 0:
                start = at
                guard varint() != nil else { return nil }
            case 1: (start, at) = (at, at + 8)
            case 5: (start, at) = (at, at + 4)
            case 2:
                guard let length = varint(), (0...message.count).contains(length) else { return nil }
                (start, at) = (at, at + length)
            default: return nil
            }
            guard at <= message.endIndex else { return nil }
            if key >> 3 == wanted { return message[start..<at] }
        }
        return nil
    }

    /// The box that says where everything in the file is. DJI writes it after the video.
    private static func movie(in file: FileHandle) -> Boxes? {
        var at: UInt64 = 0
        while (try? file.seek(toOffset: at)) != nil, let head = try? file.read(upToCount: 16), head.count >= 8 {
            let boxes = Boxes(bytes: [UInt8](head))
            var size = UInt64(boxes.uint32(0)!), start: UInt64 = 8
            if size == 1 { (size, start) = (boxes.uint64(8) ?? 0, 16) }
            guard size >= start else { return nil }
            if boxes.name(4) == "moov" {
                guard size < 200_000_000, (try? file.seek(toOffset: at + start)) != nil,
                      let body = try? file.read(upToCount: Int(size - start)), body.count == Int(size - start) else { return nil }
                return Boxes(bytes: [UInt8](body))
            }
            let next = at &+ size
            guard next > at else { return nil }
            at = next
        }
        return nil
    }
}

/// An MP4's boxes, which hold more boxes. Numbers in them are big-endian.
private struct Boxes {
    let bytes: [UInt8]

    var all: Range<Int> { bytes.indices }

    func uint32(_ at: Int) -> UInt32? {
        guard at >= 0, at + 4 <= bytes.count else { return nil }
        return bytes[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    func uint64(_ at: Int) -> UInt64? {
        guard let high = uint32(at), let low = uint32(at + 4) else { return nil }
        return UInt64(high) << 32 | UInt64(low)
    }

    func name(_ at: Int) -> String? {
        guard at >= 0, at + 4 <= bytes.count else { return nil }
        return String(decoding: bytes[at..<at + 4], as: UTF8.self)
    }

    /// What is inside each box of this kind.
    func boxes(_ wanted: String, in range: Range<Int>) -> [Range<Int>] {
        var found: [Range<Int>] = [], at = range.lowerBound
        while at + 8 <= range.upperBound, let short = uint32(at) {
            var size = Int(short), start = at + 8
            if size == 1, let long = uint64(at + 8), long < bytes.count { (size, start) = (Int(long), at + 16) }
            guard size >= start - at, at + size <= range.upperBound else { break }
            if name(at + 4) == wanted { found.append(start..<at + size) }
            at += size
        }
        return found
    }

    func box(_ wanted: String, in range: Range<Int>) -> Range<Int>? { boxes(wanted, in: range).first.flatMap { $0.count >= 8 ? $0 : nil } }

    /// When each of a track's samples starts and where it is in the file.
    func samples(_ table: Range<Int>, ticks: Double) -> [(at: Double, offset: UInt64, size: Int)]? {
        guard let sizes = box("stsz", in: table), let times = box("stts", in: table), let runs = box("stsc", in: table),
              let same = uint32(sizes.lowerBound + 4), let count = uint32(sizes.lowerBound + 8).map(Int.init), count > 0, count < 10_000_000,
              let timeCount = uint32(times.lowerBound + 4), let runCount = uint32(runs.lowerBound + 4).map(Int.init), runCount > 0 else { return nil }
        let isLong = box("stco", in: table) == nil
        guard let chunks = box(isLong ? "co64" : "stco", in: table), let chunkCount = uint32(chunks.lowerBound + 4).map(Int.init) else { return nil }

        var starts: [Double] = [], clock = 0
        for entry in 0..<Int(timeCount) {
            guard let number = uint32(times.lowerBound + 8 + entry * 8), let length = uint32(times.lowerBound + 12 + entry * 8) else { return nil }
            for _ in 0..<number where starts.count < count {
                starts.append(Double(clock) / ticks)
                clock += Int(length)
            }
        }
        guard starts.count == count else { return nil }

        var samples: [(at: Double, offset: UInt64, size: Int)] = [], run = 0
        for chunk in 0..<chunkCount {
            // Each run says how many samples its chunks hold, up to the chunk where the next run starts.
            if run + 1 < runCount, let next = uint32(runs.lowerBound + 8 + (run + 1) * 12), Int(next) <= chunk + 1 { run += 1 }
            guard let held = uint32(runs.lowerBound + 12 + run * 12),
                  var offset = isLong ? uint64(chunks.lowerBound + 8 + chunk * 8) : uint32(chunks.lowerBound + 8 + chunk * 4).map(UInt64.init) else { return nil }
            for _ in 0..<held where samples.count < count {
                guard let size = same > 0 ? same : uint32(sizes.lowerBound + 12 + samples.count * 4) else { return nil }
                samples.append((starts[samples.count], offset, Int(size)))
                offset += UInt64(size)
            }
        }
        return samples.count == count ? samples : nil
    }
}

import Foundation

/// Reads the one kind of GeoTIFF the elevation service returns: little-endian, uncompressed,
/// single-band 32-bit float, in strips or tiles. Anything else is refused.
struct GeoTIFF {
    let width: Int
    let height: Int
    let west: Double
    let north: Double
    let cellWidth: Double
    let cellHeight: Double
    let samples: [Float]

    /// Nowhere in Australia is outside this range.
    static let heights: ClosedRange<Float> = -100...2_500

    private enum Tag: UInt16 {
        case width = 256, height = 257, bits = 258, compression = 259, stripOffsets = 273, samplesPerPixel = 277
        case rowsPerStrip = 278, stripByteCounts = 279, tileWidth = 322, tileHeight = 323, tileOffsets = 324
        case tileByteCounts = 325, sampleFormat = 339, pixelScale = 33550, tiePoint = 33922
    }

    init(_ data: Data) throws(PlanError) {
        let reader = ByteReader(data)
        guard data.starts(with: [0x49, 0x49, 42, 0]), let directory = reader.uint32(4),
              let count = reader.uint16(Int(directory)) else {
            throw .terrain("The elevation service returned something other than a height map")
        }

        var fields: [Tag: [Double]] = [:]
        for index in 0..<Int(count) {
            let entry = Int(directory) + 2 + index * 12
            guard let id = reader.uint16(entry), let type = reader.uint16(entry + 2),
                  let length = reader.uint32(entry + 4) else { throw Self.damaged }
            guard let tag = Tag(rawValue: id) else { continue }
            let size = switch type { case 1, 2: 1; case 3: 2; case 4: 4; case 12: 8; default: 0 }
            guard size > 0, length <= 1_000_000 else { throw Self.damaged }
            var at = entry + 8
            if size * Int(length) > 4 {
                guard let pointer = reader.uint32(entry + 8) else { throw Self.damaged }
                at = Int(pointer)
            }
            var values: [Double] = []
            for i in 0..<Int(length) {
                let value: Double? = switch type {
                case 3: reader.uint16(at + i * 2).map(Double.init)
                case 4: reader.uint32(at + i * 4).map(Double.init)
                case 12: reader.double(at + i * 8)
                default: reader.uint8(at + i).map(Double.init)
                }
                guard let value else { throw Self.damaged }
                values.append(value)
            }
            fields[tag] = values
        }

        func whole(_ tag: Tag) -> Int? { fields[tag]?.first.map { Int($0) } }
        guard let width = whole(.width), let height = whole(.height),
              (2...10_000).contains(width), (2...10_000).contains(height),
              whole(.bits) == 32, whole(.sampleFormat) == 3, whole(.compression) ?? 1 == 1,
              whole(.samplesPerPixel) ?? 1 == 1,
              let scale = fields[.pixelScale], scale.count >= 2, scale[0] > 0, scale[1] > 0,
              let tie = fields[.tiePoint], tie.count >= 6, tie[0] == 0, tie[1] == 0 else {
            throw .terrain("The elevation service returned a height map in an unexpected format")
        }

        let blockWidth = whole(.tileWidth) ?? width
        let blockHeight = whole(.tileHeight) ?? min(whole(.rowsPerStrip) ?? height, height)
        let offsets = fields[.tileOffsets] ?? fields[.stripOffsets] ?? []
        let lengths = fields[.tileByteCounts] ?? fields[.stripByteCounts] ?? []
        guard blockWidth > 0, blockHeight > 0 else { throw Self.damaged }
        let across = (width + blockWidth - 1) / blockWidth
        let down = (height + blockHeight - 1) / blockHeight
        guard offsets.count == across * down, lengths.count == offsets.count else { throw Self.damaged }

        // The service leaves out blocks that are entirely zero.
        var samples = [Float](repeating: 0, count: width * height)
        for block in offsets.indices where lengths[block] > 0 {
            let left = block % across * blockWidth, top = block / across * blockHeight
            for row in 0..<min(blockHeight, height - top) {
                for column in 0..<min(blockWidth, width - left) {
                    let at = Int(offsets[block]) + (row * blockWidth + column) * 4
                    guard let bits = reader.uint32(at) else { throw Self.damaged }
                    let value = Float(bitPattern: bits)
                    samples[(top + row) * width + left + column] = Self.heights.contains(value) ? value : .nan
                }
            }
        }

        self.width = width
        self.height = height
        west = tie[3]
        north = tie[4]
        cellWidth = scale[0]
        cellHeight = scale[1]
        self.samples = samples
    }

    private static var damaged: PlanError { .terrain("The height map arrived damaged") }
}

/// Bounds-checked little-endian reads.
struct ByteReader {
    private let bytes: [UInt8]
    init(_ data: Data) { bytes = [UInt8](data) }

    var count: Int { bytes.count }
    func uint8(_ at: Int) -> UInt8? { bytes.indices.contains(at) ? bytes[at] : nil }
    func uint16(_ at: Int) -> UInt16? { integer(at, 2).map { UInt16($0) } }
    func uint32(_ at: Int) -> UInt32? { integer(at, 4).map { UInt32($0) } }
    func double(_ at: Int) -> Double? { integer(at, 8).map(Double.init(bitPattern:)) }
    func slice(_ at: Int, _ length: Int) -> Data? {
        guard at >= 0, length >= 0, at + length <= bytes.count else { return nil }
        return Data(bytes[at..<at + length])
    }
    func ascii(_ at: Int, _ length: Int) -> String? {
        slice(at, length).map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces) }
    }

    private func integer(_ at: Int, _ size: Int) -> UInt64? {
        guard at >= 0, at + size <= bytes.count else { return nil }
        return (0..<size).reduce(0) { $0 | UInt64(bytes[at + $1]) << (8 * UInt64($1)) }
    }
}

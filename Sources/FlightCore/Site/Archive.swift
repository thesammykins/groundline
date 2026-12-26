import Compression
import Foundation

/// A ZIP file too big to hold in memory, such as a survey that comes as several gigabytes of tiles.
struct Archive {
    struct Entry {
        let name: String
        let size: Int
        fileprivate let method: UInt16
        fileprivate let packed: Int
        fileprivate let header: Int
    }

    let entries: [Entry]
    private let data: Data

    /// Nil when this isn't a ZIP file. One that stops part way has lost the list at its end.
    init?(_ data: Data) {
        let bytes = Bytes(data)
        guard bytes.count >= 22, data.starts(with: [0x50, 0x4B]) || data.starts(with: [0, 0]),
              let end = (max(0, bytes.count - 65_557)...bytes.count - 22).last(where: { (bytes[$0] as UInt32?) == 0x0605_4b50 }),
              var count = (bytes[end + 10] as UInt16?).map(UInt64.init), var at = (bytes[end + 16] as UInt32?).map(UInt64.init) else { return nil }
        // Past 4 GB or 65,535 files, the real numbers are in another record.
        if count == 0xFFFF || at == 0xFFFF_FFFF, let marker: UInt32 = bytes[end - 20], marker == 0x0706_4b50, let far: UInt64 = bytes[end - 12],
           let place = Int(exactly: far), let more: UInt64 = bytes[place + 32], let start: UInt64 = bytes[place + 48] { (count, at) = (more, start) }
        guard count <= 1_000_000, var place = Int(exactly: at) else { return nil }
        var entries: [Entry] = []
        for _ in 0..<count {
            guard let mark: UInt32 = bytes[place], mark == 0x0201_4b50, let method: UInt16 = bytes[place + 10], var packed = (bytes[place + 20] as UInt32?).map(UInt64.init),
                  var size = (bytes[place + 24] as UInt32?).map(UInt64.init), let name: UInt16 = bytes[place + 28], let extra: UInt16 = bytes[place + 30],
                  let comment: UInt16 = bytes[place + 32], var header = (bytes[place + 42] as UInt32?).map(UInt64.init), let title = bytes.text(place + 46, Int(name)) else { return nil }
            var field = place + 46 + Int(name)
            let last = field + Int(extra)
            while field + 4 <= last, let id: UInt16 = bytes[field], let length: UInt16 = bytes[field + 2] {
                if id == 1 {
                    var next = field + 4
                    for number in [\Wide.size, \.packed, \.header] {
                        var wide = Wide(size: size, packed: packed, header: header)
                        guard wide[keyPath: number] == 0xFFFF_FFFF, let value: UInt64 = bytes[next] else { continue }
                        wide[keyPath: number] = value
                        (size, packed, header) = (wide.size, wide.packed, wide.header)
                        next += 8
                    }
                }
                field += 4 + Int(length)
            }
            if let size = Int(exactly: size), let packed = Int(exactly: packed), let header = Int(exactly: header), !title.hasSuffix("/") {
                entries.append(Entry(name: title, size: size, method: method, packed: packed, header: header))
            }
            place = last + Int(comment)
        }
        (self.entries, self.data) = (entries, data)
    }

    private struct Wide { var size, packed, header: UInt64 }

    /// What is in an entry, or only the first part of it. Nil when it is damaged or packed some other way.
    func contents(of entry: Entry, first limit: Int = .max) -> Data? {
        let bytes = Bytes(data)
        guard let mark: UInt32 = bytes[entry.header], mark == 0x0403_4b50, let name: UInt16 = bytes[entry.header + 26], let extra: UInt16 = bytes[entry.header + 28] else { return nil }
        let start = entry.header + 30 + Int(name) + Int(extra), wanted = min(entry.size, limit)
        guard entry.packed >= 0, start <= data.count - entry.packed else { return nil }
        let packed = data[(data.startIndex + start)..<(data.startIndex + start + entry.packed)]
        switch entry.method {
        case 0: return entry.size == entry.packed ? packed.prefix(wanted) : nil
        case 8: return Self.inflated(packed, to: wanted)
        default: return nil
        }
    }

    private static func inflated(_ packed: Data, to size: Int) -> Data? {
        guard size > 0, size < 8_000_000_000 else { return size == 0 ? Data() : nil }
        var stream = compression_stream(dst_ptr: UnsafeMutablePointer(bitPattern: 1)!, dst_size: 0, src_ptr: UnsafePointer(bitPattern: 1)!, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(&stream) }
        var out = Data(count: size)
        let isWhole = out.withUnsafeMutableBytes { out in
            packed.withUnsafeBytes { packed in
                (stream.dst_ptr, stream.dst_size) = (out.bindMemory(to: UInt8.self).baseAddress!, size)
                (stream.src_ptr, stream.src_size) = (packed.bindMemory(to: UInt8.self).baseAddress!, packed.count)
                while stream.dst_size > 0 {
                    let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    if status == COMPRESSION_STATUS_END { break }
                    guard status == COMPRESSION_STATUS_OK else { return false }
                }
                return stream.dst_size == 0
            }
        }
        return isWhole ? out : nil
    }
}

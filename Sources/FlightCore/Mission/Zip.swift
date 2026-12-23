import Foundation

/// Just enough ZIP for a KMZ: writes stored entries, reads stored and deflated ones.
enum Zip {
    static func archive(_ files: [(name: String, data: Data)], at date: Date) -> Data {
        var body = Data(), directory = Data()
        let t = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let time = UInt16(t.hour! << 11 | t.minute! << 5 | t.second! / 2)
        let day = UInt16(max(0, t.year! - 1980) << 9 | t.month! << 5 | t.day!)
        for file in files {
            let offset = UInt32(body.count)
            var entry = Data()
            entry.append(little: UInt16(20))  // version
            entry.append(little: UInt16(0))   // flags
            entry.append(little: UInt16(0))   // stored
            entry.append(little: time)
            entry.append(little: day)
            entry.append(little: crc32(file.data))
            entry.append(little: UInt32(file.data.count))
            entry.append(little: UInt32(file.data.count))
            entry.append(little: UInt16(file.name.utf8.count))
            entry.append(little: UInt16(0))   // extra field
            body.append(little: UInt32(0x0403_4b50))
            body += entry + Data(file.name.utf8) + file.data
            directory.append(little: UInt32(0x0201_4b50))
            directory.append(little: UInt16(20))
            directory += entry
            directory += Data(count: 10)      // comment, disk, attributes
            directory.append(little: offset)
            directory += Data(file.name.utf8)
        }
        var end = Data()
        end.append(little: UInt32(0x0605_4b50))
        end.append(little: UInt32(0))
        end.append(little: UInt16(files.count))
        end.append(little: UInt16(files.count))
        end.append(little: UInt32(directory.count))
        end.append(little: UInt32(body.count))
        end.append(little: UInt16(0))
        return body + directory + end
    }

    static func contents(of name: String, in archive: Data) throws(PlanError) -> Data? {
        let damaged = PlanError.mission("The mission file is damaged")
        let bytes = ByteReader(archive)
        guard bytes.count >= 22, let end = (max(0, bytes.count - 65_557)...bytes.count - 22).last(where: { bytes.uint32($0) == 0x0605_4b50 }),
              let count = bytes.uint16(end + 10), let directory = bytes.uint32(end + 16) else { throw damaged }
        var at = Int(directory)
        for _ in 0..<count {
            guard bytes.uint32(at) == 0x0201_4b50, let method = bytes.uint16(at + 10), let crc = bytes.uint32(at + 16),
                  let packed = bytes.uint32(at + 20), let size = bytes.uint32(at + 24), let nameLength = bytes.uint16(at + 28),
                  let extra = bytes.uint16(at + 30), let comment = bytes.uint16(at + 32), let local = bytes.uint32(at + 42) else { throw damaged }
            if bytes.ascii(at + 46, Int(nameLength)) == name {
                guard size <= 20_000_000, let localName = bytes.uint16(Int(local) + 26), let localExtra = bytes.uint16(Int(local) + 28),
                      let stored = bytes.slice(Int(local) + 30 + Int(localName) + Int(localExtra), Int(packed)) else { throw damaged }
                let data: Data? = switch method {
                case 0: stored
                case 8: (try? (stored as NSData).decompressed(using: .zlib)) as Data?
                default: nil
                }
                guard let data, data.count == size, crc32(data) == crc else { throw damaged }
                return data
            }
            at += 46 + Int(nameLength) + Int(extra) + Int(comment)
        }
        return nil
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { c, _ in c & 1 == 1 ? c >> 1 ^ 0xEDB8_8320 : c >> 1 }
        }
    }
}

extension Data {
    mutating func append<T: FixedWidthInteger>(little value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

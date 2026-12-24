import Foundation

enum Download {
    static func data(_ address: String) async throws -> Data {
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 20)
        // The airspace store and saved plans do the keeping.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PlanError.airspace("\(request.url!.host()!) is not answering") }
        return data
    }
}

struct GeoJSON<Properties: Decodable>: Decodable {
    struct Feature: Decodable {
        let properties: Properties
        let geometry: Geometry
    }

    struct Geometry: Decodable {
        /// Each an outline and then any holes in it.
        let areas: [[[Coordinate]]]

        private enum CodingKeys: CodingKey { case type, coordinates }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let isOne = try values.decode(String.self, forKey: .type) == "Polygon"
            let found = try isOne ? [values.decode([[[Double]]].self, forKey: .coordinates)] : values.decode([[[[Double]]]].self, forKey: .coordinates)
            areas = try found.map { try $0.map { try $0.map { place in
                guard place.count >= 2 else { throw PlanError.airspace("A zone has a corner without a place") }
                return try Coordinate(latitude: place[1], longitude: place[0]).rounded
            } } }
        }
    }

    let features: [Feature]
}

/// Rows of a file from OurAirports. They cover the world, so only lines holding one of a few
/// pieces of text are read.
struct CSV: Sequence, IteratorProtocol {
    struct Row {
        fileprivate let columns: [String: Int]
        fileprivate let values: [String]

        subscript(name: String) -> String { columns[name].map { values[$0] } ?? "" }

        func place(_ latitude: String, _ longitude: String) -> Coordinate? {
            guard let latitude = Double(self[latitude]), let longitude = Double(self[longitude]) else { return nil }
            return try? Coordinate(latitude: latitude, longitude: longitude).rounded
        }
    }

    private let data: Data
    private let columns: [String: Int]
    private let wanted: [Data]
    /// The end of the last line read.
    private var end: Data.Index

    init(_ data: Data, keeping wanted: [String]) {
        self.data = data
        self.wanted = wanted.map { Data($0.utf8) }
        end = data.firstIndex(of: UInt8(ascii: "\n")) ?? data.endIndex
        columns = Dictionary(Self.values(data[..<end]).enumerated().map { ($0.element, $0.offset) }) { first, _ in first }
    }

    mutating func next() -> Row? {
        while end < data.endIndex {
            let start = data.index(after: end)
            end = data[start...].firstIndex(of: UInt8(ascii: "\n")) ?? data.endIndex
            let line = data[start..<end]
            guard wanted.contains(where: { line.range(of: $0) != nil }) else { continue }
            let values = Self.values(line)
            if values.count == columns.count { return Row(columns: columns, values: values) }
        }
        return nil
    }

    private static func values(_ line: Data) -> [String] {
        var values: [String] = [], value: [UInt8] = [], isQuoted = false
        for byte in line where byte != UInt8(ascii: "\r") {
            if byte == UInt8(ascii: "\"") {
                // Two quotes inside quotes are one real one.
                if !isQuoted, !value.isEmpty { value.append(byte) }
                isQuoted.toggle()
            } else if byte == UInt8(ascii: ","), !isQuoted {
                values.append(String(decoding: value, as: UTF8.self))
                value = []
            } else {
                value.append(byte)
            }
        }
        return values + [String(decoding: value, as: UTF8.self)]
    }
}

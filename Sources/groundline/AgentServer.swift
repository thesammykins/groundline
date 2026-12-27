import FlightCore
import Foundation

/// Answers an agent's questions about flown plans over the Model Context Protocol, on standard input and output. It only ever
/// reads, and asks the app's settings before every answer, so turning one off works at once.
enum AgentServer {
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    static func run() {
        while let line = readLine() {
            guard !line.allSatisfy(\.isWhitespace) else { continue }
            guard let message = try? JSONDecoder().decode(JSON.self, from: Data(line.utf8)) else {
                send(["jsonrpc": "2.0", "id": .null, "error": ["code": -32700, "message": "That isn’t JSON"]])
                continue
            }
            // Notifications have no ID and get no answer.
            guard let id = message["id"], let method = message["method"]?.text else { continue }
            do {
                send(["jsonrpc": "2.0", "id": id, "result": try answer(method, message["params"] ?? [:])])
            } catch {
                send(["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(error.code)), "message": .text(error.message)]])
            }
        }
    }

    private struct Refusal: Error {
        let code: Int
        let message: String
    }

    private static func answer(_ method: String, _ parameters: JSON) throws(Refusal) -> JSON {
        switch method {
        case "initialize":
            let asked = parameters["protocolVersion"]?.text ?? ""
            return ["protocolVersion": .text(versions.contains(asked) ? asked : versions[0]), "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "groundline", "title": "Groundline", "version": "1.0"],
                    "instructions": """
                        Flights Groundline planned and has matched to their clips and photos. Start with list_flights. Heights are above take-off, \
                        in metres. Groundline can't change anything or export for you: take frames out of the clips yourself.
                        """]
        case "ping": return [:]
        case "tools/list": return ["tools": .list(Tool.allCases.map(\.description))]
        case "tools/call":
            guard let tool = parameters["name"]?.text.flatMap(Tool.init) else { throw Refusal(code: -32602, message: "There is no such tool") }
            let result: JSON, failed: Bool
            do { (result, failed) = (try use(tool, parameters["arguments"] ?? [:]), false) } catch { (result, failed) = (["error": .text(error.message)], true) }
            return ["content": [["type": "text", "text": .text(result.encoded)]], "isError": .flag(failed)]
        default: throw Refusal(code: -32601, message: "Groundline doesn’t know \(method)")
        }
    }

    private static func send(_ message: JSON) {
        FileHandle.standardOutput.write(Data((message.encoded + "\n").utf8))
    }

    // MARK: Tools

    private enum Tool: String, CaseIterable {
        case list = "list_flights"
        case find = "find_footage"
        case check = "check_photos"
        case pick = "pick_frames"

        var description: JSON {
            let (title, text) = switch self {
            case .list: ("List flights", "Lists every flight that has footage, newest first: what it captured, when, and its clips or how many photos.")
            case .find: ("Find footage", "Says which clip shows each ring, row, line or path of a flight, from which second to which, with the camera's tilt and lens and where the drone starts.")
            case .check: ("Check for missing photos", "Compares a flight's photos, or its video, with what the plan asked for, and says where anything is missing.")
            case .pick: ("Pick frames", "Picks images for a Gaussian splat or a 3D model: frames spread evenly along each ring, row, line or path, as seconds into each clip, or the photos. Each comes with where the drone was.")
            }
            let flight: JSON = ["type": "string", "description": "A flight's name from list_flights. The newest if left out."]
            let number: JSON = ["type": "integer", "minimum": 1, "description": "Only this ring, row, line or path. Close-ups are numbered on from the last one."]
            return ["name": .text(rawValue), "title": .text(title), "description": .text(text), "annotations": ["readOnlyHint": true, "openWorldHint": false],
                    "inputSchema": ["type": "object", "properties": self == .list ? [:] : self == .check ? ["flight": flight] : ["flight": flight, "number": number]]]
        }
    }

    private static func use(_ tool: Tool, _ arguments: JSON) throws(Refusal) -> JSON {
        guard setting("agentsRead") else { throw Refusal(code: 0, message: "Turn on Let Agents Read Flights in Groundline’s settings.") }
        let isLocated = setting("agentsSeeLocations"), records = FlightRecord.all(), names = names(of: records, isLocated: isLocated)
        if tool == .list {
            return ["flights": .list(zip(records, names).map { record, name in
                var flight: [String: JSON] = ["flight": .text(name), "captured": .text(record.kind), "flown": .text(record.flown.formatted(.iso8601.year().month().day()))]
                if record.noun != "route" { flight[record.noun + "s"] = .number(Double(record.legs.count { $0.closeUp == nil })) }
                let closeUps = record.legs.filter { !$0.images.isEmpty }.compactMap(\.closeUp)
                if !closeUps.isEmpty { flight["closeUps"] = .list(closeUps.map(JSON.text)) }
                if record.isVideo { flight["clips"] = .list(Set(record.legs.flatMap(\.clips).map(\.file)).sorted().map(JSON.text)) } else {
                    flight["photos"] = .number(Double(record.legs.reduce(0) { $0 + $1.photosTaken }))
                }
                return .object(flight)
            })]
        }
        guard !records.isEmpty else { throw Refusal(code: 0, message: "No flight has footage yet. Open its plan in Groundline and press Add Footage.") }
        var index = 0
        if let wanted = arguments["flight"]?.text {
            guard let found = names.firstIndex(where: { $0.localizedCaseInsensitiveCompare(wanted) == .orderedSame }) else {
                throw Refusal(code: 0, message: "There is no flight with that name. The flights are \(names.formatted(.list(type: .and))).")
            }
            index = found
        }
        let record = records[index], frame = LocalFrame(origin: record.takeOff)
        var legs = record.legs
        if let number = arguments["number"]?.number, record.noun != "route" {
            legs = legs.filter { Double($0.number) == number }
            let closeUps = record.legs.count { $0.closeUp != nil }, counts = [(record.legs.count - closeUps, record.noun), (closeUps, "close-up")]
            guard !legs.isEmpty else {
                throw Refusal(code: 0, message: "This flight has \(counts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: " and ")).")
            }
        }

        /// Where something is, as metres from take-off or as a place on the map.
        func spot(_ spot: FlightRecord.Spot) -> [String: JSON] {
            guard isLocated else { return ["east": .number(spot.east), "north": .number(spot.north), "up": .number(spot.up)] }
            let place = frame.coordinate(Point(spot.east, spot.north))
            return ["latitude": .number((place.latitude * 1e7).rounded() / 1e7), "longitude": .number((place.longitude * 1e7).rounded() / 1e7), "up": .number(spot.up)]
        }
        func numbered(_ leg: FlightRecord.Leg, _ more: [String: JSON]) -> JSON {
            var more = more
            if record.noun != "route" { more[leg.closeUp == nil ? record.noun : "number"] = .number(Double(leg.number)) }
            more["closeUp"] = leg.closeUp.map(JSON.text)
            return .object(more)
        }
        var answer: [String: JSON] = ["flight": .text(names[index])]
        switch tool {
        case .list: break
        case .find:
            answer["found"] = .list(legs.map { leg in
                var found: [String: JSON] = ["camera": ["tilt": .number(leg.tilt), "lens": .number(Double(record.lens))], "starts": .object(spot(leg.starts))]
                if record.isVideo {
                    found["clips"] = .list(leg.clips.map { ["clip": .text($0.file), "from": .number($0.from), "to": .number($0.to)] })
                } else { found["photos"] = .list(leg.images.map { .text($0.file) }) }
                return numbered(leg, found)
            })
        case .check:
            if !record.isVideo {
                answer["planned"] = .number(Double(legs.reduce(0) { $0 + $1.photosPlanned }))
                answer["taken"] = .number(Double(legs.reduce(0) { $0 + $1.photosTaken }))
            }
            answer["missing"] = .list(legs.flatMap { leg in
                leg.missing.map { gap in
                    var missing: [String: JSON] = ["from": .object(spot(gap.from)), "to": .object(spot(gap.to))]
                    if let photos = gap.photos { missing["photos"] = .number(Double(photos)) }
                    return numbered(leg, missing)
                }
            })
        case .pick:
            answer["images"] = .list(legs.flatMap { leg in
                leg.images.map { image in
                    var picked = spot(image.spot)
                    picked[image.at == nil ? "photo" : "clip"] = .text(image.file)
                    if let at = image.at { picked["at"] = .number(at) }
                    return numbered(leg, picked)
                }
            })
        }
        // A folder can be named after an address too.
        if isLocated {
            let files = Set(legs.flatMap { $0.clips.map(\.file) + $0.images.map(\.file) })
            let folders = Set(record.paths.filter { files.contains($0.key) }.values.map { URL(filePath: $0).deletingLastPathComponent().path })
            answer["folders"] = .list(folders.sorted().map(JSON.text))
        }
        return .object(answer)
    }

    /// A plan is named after its address, so without locations a flight goes by what it captured and when.
    private static func names(of records: [FlightRecord], isLocated: Bool) -> [String] {
        let year = Calendar.current.component(.year, from: .now)
        let dates = records.map { record in
            let style = Date.FormatStyle(locale: Locale(identifier: "en_AU")).day().month(.wide)
            return record.flown.formatted(Calendar.current.component(.year, from: record.flown) == year ? style : style.year())
        }
        var names = isLocated ? records.map(\.name) : zip(records, dates).map { "\($0.kind), \($1)" }
        if isLocated {
            let once = names
            names = zip(names, dates).map { name, date in once.count { $0 == name } > 1 ? "\(name), \(date)" : name }
        }
        // The oldest of any that are still the same keeps the plain name.
        return names.indices.map { index in
            let older = names[(index + 1)...].count { $0 == names[index] }
            return older > 0 ? "\(names[index]), number \(older + 1)" : names[index]
        }
    }

    private static func setting(_ key: String) -> Bool {
        let app = "au.sammykins.groundline" as CFString
        CFPreferencesAppSynchronize(app)
        return CFPreferencesGetAppBooleanValue(key as CFString, app, nil)
    }
}

/// Any JSON, so that a caller's own IDs go back exactly as they came.
private enum JSON: Codable, Sendable {
    case null, flag(Bool), number(Double), text(String), list([JSON]), object([String: JSON])

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let flag = try? value.decode(Bool.self) { self = .flag(flag) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else if let text = try? value.decode(String.self) { self = .text(text) }
        else if let list = try? value.decode([JSON].self) { self = .list(list) }
        else { self = .object(try value.decode([String: JSON].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .flag(let flag): try value.encode(flag)
        case .number(let number): if let whole = Int(exactly: number) { try value.encode(whole) } else { try value.encode(number) }
        case .text(let text): try value.encode(text)
        case .list(let list): try value.encode(list)
        case .object(let object): try value.encode(object)
        }
    }

    subscript(key: String) -> JSON? { if case .object(let object) = self { object[key] } else { nil } }
    var text: String? { if case .text(let text) = self { text } else { nil } }
    var number: Double? { if case .number(let number) = self { number } else { nil } }

    var encoded: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(self)) ?? Data("null".utf8), as: UTF8.self)
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral text: String) { self = .text(text) }
    init(integerLiteral number: Int) { self = .number(Double(number)) }
    init(booleanLiteral flag: Bool) { self = .flag(flag) }
    init(arrayLiteral list: JSON...) { self = .list(list) }
    init(dictionaryLiteral object: (String, JSON)...) { self = .object(Dictionary(object) { $1 }) }
}

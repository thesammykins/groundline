import AppKit
import FlightCore
import MapKit

/// A zone as the map draws it: one outline in map points from the zone's own origin, so moving
/// or zooming the map only has to scale it.
struct ZoneArt {
    let zone: Zone
    let origin: MKMapPoint
    private let path: CGPath

    init?(_ zone: Zone) {
        let outlines = switch zone.shape {
        case .around(let lines, _): lines
        case .areas(let areas): areas.flatMap(\.self)
        }
        guard let first = outlines.first?.first else { return nil }
        let origin = MKMapPoint(first)
        func at(_ place: Coordinate) -> CGPoint {
            let point = MKMapPoint(place)
            return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        }
        func outline(_ rings: [[Coordinate]]) -> CGPath {
            let path = CGMutablePath()
            for ring in rings {
                path.addLines(between: ring.map(at))
                path.closeSubpath()
            }
            return path
        }
        self.zone = zone
        self.origin = origin
        switch zone.shape {
        case .around(let lines, let metres):
            let reach = metres * MKMapPointsPerMeterAtLatitude(first.latitude)
            path = lines.map { line -> CGPath in
                guard line.count > 1 else {
                    let middle = at(line[0])
                    return CGPath(ellipseIn: CGRect(x: middle.x, y: middle.y, width: 0, height: 0).insetBy(dx: -reach, dy: -reach), transform: nil)
                }
                let centre = CGMutablePath()
                centre.addLines(between: line.map(at))
                return centre.copy(strokingWithWidth: reach * 2, lineCap: .round, lineJoin: .round, miterLimit: 1)
            }.reduce(CGMutablePath()) { $0.union($1) }
        // An approach is made of pieces that overlap. A park's only sit side by side, and there can be hundreds.
        case .areas(let areas) where zone.kind == .approach: path = areas.map(outline).reduce(CGMutablePath()) { $0.union($1) }
        case .areas(let areas): path = outline(areas.flatMap(\.self))
        }
    }

    /// The outline in a view that shows `origin` at a point and is this many points to a map point.
    func outline(at place: CGPoint, scale: Double) -> CGPath? {
        var transform = CGAffineTransform(translationX: place.x, y: place.y).scaledBy(x: scale, y: scale)
        return path.copy(using: &transform)
    }

    /// What is written in it.
    func label(for plan: FlightPlan) -> [String] {
        switch zone.kind {
        case .airport: [zone.name, zone.lowLimit(for: plan).map { "Under \(metres($0))" } ?? "No-fly zone"]
        case .approach: [zone.name, zone.openBelow > 0 ? "Flight path, under \(metres(zone.openBelow))" : "Flight path"]
        case .restricted: [zone.name, "Restricted area \(zone.id)"]
        case .park: [zone.name]
        case .helipad: ["1.4 km from the", "\(zone.name) helipad"]
        }
    }
}

extension Zone {
    /// What this plan's drone may fly under near an airport. Nil when it can't fly there at all, or needs no limit.
    func lowLimit(for plan: FlightPlan) -> Double? {
        guard kind == .airport, let limit = limit(for: plan), limit > 0 else { return nil }
        return limit
    }

    /// What the pilot says to go in anyway.
    var approvalTitle: String {
        switch kind {
        case .restricted where !isAlwaysInUse: "It’s Not in Use When I Fly"
        case .park: "I Have a Permit"
        default: "I Have Approval"
        }
    }

    /// What the pilot has said.
    var approval: String {
        switch kind {
        case .airport, .helipad: "You have approval for \(name)’s no-fly zone."
        case .approach: "You have approval for \(name)’s flight path."
        case .restricted where isAlwaysInUse: "You have approval for the \(name) restricted area."
        case .restricted: "You checked that the \(name) restricted area won’t be in use."
        case .park: "You have a permit for \(name)."
        }
    }

    /// Airservices Australia's list of when restricted areas are in use.
    static let times = URL(string: "https://www.airservicesaustralia.com/naips/Fua")!
}

extension WayHome {
    /// Rounded up, so a little over a limit doesn't read as the limit.
    var height: String { metres(aboveGround.rounded(.up)) }

    /// The limit it is held to, and where that comes from.
    var rule: String {
        let limit = metres(limit).replacing(" ", with: "\u{A0}")  // Keeps the "m" on the number's line.
        guard let zone else { return "The limit is \(limit)." }
        return "The limit \(zone.kind == .approach ? "where planes come in to" : "near") \(zone.name) is \(limit)."
    }
}

extension [Zone] {
    /// The edges of these airports' own grounds. A Mini can't cross them at any height, and the airspace map doesn't have them.
    var boundaries: String { count == 1 ? "\(self[0].name)’s boundary" : "the boundaries of \(map(\.name).formatted(.list(type: .and)))" }
}

extension ZoneMap {
    /// Airservices Australia changes the official airspace about twice a year.
    var isOld: Bool { months > 6 }
    /// Whether asking again now would get the same map.
    var isFresh: Bool { fetched > .now - 86_400 }

    private var months: Int { Calendar.current.dateComponents([.month], from: drawn, to: .now).month ?? 0 }

    /// "7 months" or "2 years".
    var age: String { months < 24 ? months == 12 ? "a year" : count(months, "month") : count(months / 12, "year") }

    /// "August’s", or with the year once that could be taken for this one.
    var month: String { drawn.formatted(months < 11 ? .dateTime.month(.wide) : .dateTime.month(.wide).year()) + "’s" }
}

extension Fix {
    var title: String {
        switch kind {
        case .takeOff: "Move Take-off"
        case .towerHeight: "Lower the Top"
        case .stayUnder(let limit, _, _): "Stay Under \(metres(limit))"
        case .clearance(let clearance, _, _): "Lower Clearance to \(metres(clearance))"
        case .clear: "Clear It"
        case .keepOut(.park): "Keep Out of the Park"
        case .keepOut(.restricted): "Keep Out of the Area"
        case .keepOut: "Keep Out of the Zone"
        }
    }

    /// What flying lower takes, because it can be much more.
    var cost: String? {
        switch kind {
        case .stayUnder(let limit, let minutes, let batteries): "Under \(metres(limit)), it takes \(duration(minutes)) and \(count(batteries, "battery", "batteries"))."
        case .clearance(let clearance, let minutes, let batteries): "With \(metres(clearance)), it takes \(duration(minutes)) and \(count(batteries, "battery", "batteries"))."
        case .takeOff, .towerHeight, .clear, .keepOut: nil
        }
    }
}

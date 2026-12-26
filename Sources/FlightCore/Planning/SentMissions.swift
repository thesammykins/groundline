import Foundation

/// The missions a plan's flights went into on a controller. Sending the plan again updates those.
public struct SentMissions: Sendable, Codable, Equatable {
    /// What the pilot called them, before "B1".
    public private(set) var name: String
    /// One for each flight, in order. Stays as long as it ever was, so a plan that got shorter still knows what it left behind.
    public private(set) var ids: [Controller.Slot.ID?] = []
    /// What DJI Fly calls each of them. Nil in files from before flights could share a battery.
    private var titles: [String]?

    public init(name: String) { self.name = name }

    public subscript(flight: Int) -> Controller.Slot.ID? { ids.indices.contains(flight) ? ids[flight] : nil }

    /// What DJI Fly calls the mission a flight went into, which isn't what the flight is called now if the plan has changed since.
    public func title(of flight: Int) -> String {
        if let titles, titles.indices.contains(flight) { return titles[flight] }
        return Self.title(name, ids.count > 1 ? "B\(flight + 1)" : nil)
    }

    public static func title(_ name: String, _ label: String?) -> String { label.map { "\(name) \($0)" } ?? name }

    public mutating func put(_ flight: Int, in id: Controller.Slot.ID, named name: String, _ label: String?) {
        // The others keep the names they went in with.
        var titles = ids.indices.map(title(of:))
        while ids.count <= flight {
            ids.append(nil)
            titles.append("")
        }
        // A mission can move from one flight to another, and then only the new one made it.
        for other in ids.indices where ids[other] == id { ids[other] = nil }
        (ids[flight], titles[flight]) = (id, Self.title(name, label))
        (self.name, self.titles) = (name, titles)
    }
}

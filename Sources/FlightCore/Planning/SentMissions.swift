import Foundation

/// The missions a plan's flights went into on a controller. Sending the plan again updates those.
public struct SentMissions: Sendable, Codable, Equatable {
    /// What the pilot called them, before "B1".
    public var name: String
    /// One for each battery, in order. Stays as long as it ever was, so a plan that got shorter still knows what it left behind.
    public var ids: [Controller.Slot.ID?]

    public init(name: String, ids: [Controller.Slot.ID?] = []) {
        self.name = name
        self.ids = ids
    }

    public subscript(flight: Int) -> Controller.Slot.ID? {
        get { ids.indices.contains(flight) ? ids[flight] : nil }
        set {
            while ids.count <= flight { ids.append(nil) }
            ids[flight] = newValue
        }
    }

    /// What DJI Fly calls one of them. Batteries only need telling apart when there are several.
    public func name(of flight: Int, among count: Int) -> String { count > 1 ? "\(name) B\(flight + 1)" : name }
}

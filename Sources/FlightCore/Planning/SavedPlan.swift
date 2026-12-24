import Foundation

/// A plan as it is saved: with the ground it was worked out over, so it opens without a connection.
/// The ground sits beside the plan's own keys, so files with and without it open in any version.
public struct SavedPlan: Sendable, Codable {
    /// Nil until a place has been picked.
    public let plan: FlightPlan?
    /// Nil until the heights have come, and in files from before they were kept.
    public let ground: ElevationGrid?

    private enum CodingKeys: CodingKey { case ground }

    public init(plan: FlightPlan?, ground: ElevationGrid?) {
        self.plan = plan
        self.ground = ground
    }

    public init(from decoder: any Decoder) throws {
        plan = try FlightPlan?(from: decoder)
        // Damaged heights are asked for again. They should not keep a plan from opening.
        ground = plan == nil ? nil : try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(ElevationGrid.self, forKey: .ground)
    }

    public func encode(to encoder: any Encoder) throws {
        try plan.encode(to: encoder)
        guard plan != nil else { return }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(ground, forKey: .ground)
    }
}

import Foundation

/// A plan as it is saved: with the ground it was worked out over and the zones near it, so it opens
/// without a connection, and with the missions it was sent as. They sit beside the plan's own keys, so files with and without them open in any version.
public struct SavedPlan: Sendable, Codable {
    /// Nil until a place has been picked.
    public let plan: FlightPlan?
    /// Nil until the heights have come, and in files from before they were kept.
    public let ground: ElevationGrid?
    /// Nil until the zones have been looked up, and in files from before they were.
    public let zones: ZoneMap?
    /// Nil until a flight has been added to a controller.
    public let sent: SentMissions?

    private enum CodingKeys: CodingKey { case ground, zones, sent }

    public init(plan: FlightPlan?, ground: ElevationGrid?, zones: ZoneMap?, sent: SentMissions?) {
        self.plan = plan
        self.ground = ground
        self.zones = zones
        self.sent = sent
    }

    public init(from decoder: any Decoder) throws {
        plan = try FlightPlan?(from: decoder)
        // Damaged heights or zones are asked for again. They should not keep a plan from opening.
        let values = plan == nil ? nil : try? decoder.container(keyedBy: CodingKeys.self)
        ground = try? values?.decodeIfPresent(ElevationGrid.self, forKey: .ground)
        zones = try? values?.decodeIfPresent(ZoneMap.self, forKey: .zones)
        sent = try? values?.decodeIfPresent(SentMissions.self, forKey: .sent)
    }

    public func encode(to encoder: any Encoder) throws {
        try plan.encode(to: encoder)
        guard plan != nil else { return }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(ground, forKey: .ground)
        try values.encodeIfPresent(zones, forKey: .zones)
        try values.encodeIfPresent(sent, forKey: .sent)
    }
}

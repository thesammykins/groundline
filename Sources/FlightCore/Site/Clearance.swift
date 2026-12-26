import Foundation

/// How far a drone keeps from what a site shows. With something that far away all the way round, about 1 flight in 100 would touch it.
/// Beside one wall it is about 1 in 800.
public struct Clearance: Sendable, Equatable {
    /// From buildings, in metres, and from anything that was there the day footage was taken.
    public let metres: Double
    /// From anything else in a survey, which may have grown since.
    public let fromPlants: Double

    /// The most it keeps from anything.
    var furthest: Double { max(metres, fromPlants) }
}

/// Each is how far out something is on all but 1 flight in 100, in metres.
private enum Spread {
    /// Where the satellites put it. DJI only publishes how still a drone hovers, which is the same for all of these, and none of them corrects
    /// its position. So this goes by an ordinary receiver, which is right to 1.5 m half the time. In one study a Mini 3 was 2.2 to 2.7 m out
    /// and an Air 2S 2.0 to 2.4 m. A Mini 5 Pro was about 1.3 m out over a real house.
    static let position = 1.5 * (log(0.01) / log(0.5)).squareRoot()
    /// From the curve between its waypoints, by its own reckoning. Measured on one Mini 5 Pro flight, and no other drone has been.
    static let path = 0.6
    /// Sideways, in a government survey.
    static let survey = 0.25
    /// Of a model made from footage, against LiDAR of the same house.
    static let model = 0.4
    /// What a tree's edge gained in a year, between two surveys of one place. Upwards some gained 0.4 m, which this covers because it adds in full.
    static let growth = 0.3
}

extension Aircraft {
    public func clearance(from site: SiteModel, on date: Date = .now) -> Clearance {
        // Errors seldom all point the same way, so they add as squares. The drone's own size always counts.
        func reach(_ errors: Double...) -> Double { errors.reduce(0) { $0 + $1 * $1 }.squareRoot() + radius }
        func up(_ metres: Double) -> Double { (metres * 10 - 0.001).rounded(.up) / 10 }
        switch site.source {
        case .footage:
            // Footage is as far out as the drone was that day too. It also misses thin branches, so this never goes under 6 m.
            let metres = max(up(reach(Spread.position, Spread.position, Spread.path, Spread.model)), 6)
            return Clearance(metres: metres, fromPlants: metres)
        case .lidar(let surveyed):
            let metres = reach(Spread.position, Spread.path, Spread.survey)
            // Without a date it could be any age, so it counts as five years old.
            let years = surveyed.map { max(date.timeIntervalSince($0) / (365.25 * 86_400), 0) } ?? 5
            return Clearance(metres: up(metres), fromPlants: up(metres + years * Spread.growth))
        }
    }
}

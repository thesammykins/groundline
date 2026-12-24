import Foundation

/// Parks and reserves where an agency's own rules keep drones out, from the government's
/// Collaborative Australian Protected Areas Database.
enum Parks {
    /// Who runs the parks that need a permit for a drone. Queensland allows drones up to 2 kg and
    /// Western Australia needs no approval, so theirs are left out.
    private static let agencies = [
        "SA_DEW", "VIC_DEECA", "NRE_TAS", "ACT_EPSDD", "NSW_DCCEEW", "NT_PWCNT",
        "DCCEEW",  // The Commonwealth's own, such as Kakadu and Booderee.
    ]

    /// South Australia's rule names these.
    private static let southAustralian: Set = [
        "National Park", "Conservation Park", "Game Reserve", "Recreation Park", "Regional Reserve", "Wilderness Protection Area",
    ]

    /// Drawn over parks, which have a record of their own, and over state forest, which Victoria leaves open.
    private static let overlays = ["Heritage River", "Natural Catchment Area", "Remote and Natural Area", "Wilderness Zone"]

    /// The only ones the Northern Territory leaves open: Schedule 1 of its Drones in Parks Policy.
    private static let openInTerritory: Set = [
        "Alice Springs Telegraph Station Historical Reserve", "Anna's Reservoir Conservation Reserve", "Arltunga Historical Reserve",
        "Blackmore River Conservation Reserve", "Bullwaddy Conservation Reserve", "Butterfly Gorge Nature Park",
        "Connells Lagoon Conservation Reserve", "Cutta Cutta Caves Nature Park", "Daly River (Mt Nancar) Conservation Area",
        "Henbury Meteorites Conservation Reserve", "Howard Springs Hunting Reserve", "Illamurta Springs Conservation Reserve",
        "Keep River National Park", "Limmen National Park", "Manton Dam Recreation Area", "Owen Springs Reserve",
    ]

    static func zones(in box: Box) async throws -> [Zone] {
        struct Properties: Decodable { let NAME: String, TYPE: String, AUTHORITY: String }
        var url = URLComponents(string: "https://gis.environment.gov.au/gispubmap/rest/services/ogc_services/CAPAD/FeatureServer/0/query")!
        url.queryItems = [
            .init(name: "where", value: "AUTHORITY IN (\(agencies.map { "'\($0)'" }.joined(separator: ","))) AND GOVERNANCE<>'P' AND TYPE NOT LIKE 'NRS Addition%'"),
            .init(name: "geometry", value: "\(box.west),\(box.south),\(box.east),\(box.north)"),
            .init(name: "geometryType", value: "esriGeometryEnvelope"), .init(name: "spatialRel", value: "esriSpatialRelIntersects"),
            .init(name: "inSR", value: "4326"), .init(name: "outSR", value: "4326"),
            .init(name: "outFields", value: "NAME,TYPE,AUTHORITY"), .init(name: "geometryPrecision", value: "6"),
            // Two metres, far finer than most of these were drawn.
            .init(name: "maxAllowableOffset", value: "0.00002"), .init(name: "f", value: "geojson"),
        ]
        let found = try await JSONDecoder().decode(GeoJSON<Properties>.self, from: Download.data(url.string!)).features
        // Far enough that the map looks right around a plan.
        let kept = box.grown(by: 10_000)
        // One park can be several records.
        var parks: [String: [[[Coordinate]]]] = [:]
        for park in found {
            let name = name(park.properties.NAME, park.properties.TYPE)
            if overlays.contains(where: park.properties.TYPE.hasPrefix) { continue }
            if park.properties.AUTHORITY == "SA_DEW", !southAustralian.contains(park.properties.TYPE) { continue }
            if park.properties.AUTHORITY == "NT_PWCNT", openInTerritory.contains(name) { continue }
            // A park can go on for hundreds of kilometres, and a plan keeps its zones.
            parks[name, default: []] += park.geometry.areas.map { $0.filter { Box(around: $0, by: 0).intersects(kept) }.map(kept.trimmed) }.filter { !$0.isEmpty }
        }
        return parks.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }.map { Zone(id: $0.key, kind: .park, name: $0.key, shape: .areas($0.value)) }
    }

    private static func name(_ name: String, _ type: String) -> String {
        // Victoria shortens the type in the name, as in "Rocky Point B.R."
        if let short = name.firstMatch(of: /\ [A-Z]{1,2}(?:\.[A-Z]{1,2})*\.R\.?$/) { return name[..<short.range.lowerBound] + " Reserve" }
        let isWhole = [" Park", " Reserve", " Area"].contains(where: name.hasSuffix) || ["Other", "Proposed", "National Parks Act"].contains(where: type.hasPrefix)
        return isWhole ? name : "\(name) \(type.replacing(/CCA Zone \d+ | \(Commonwealth\)/, with: ""))"
    }
}

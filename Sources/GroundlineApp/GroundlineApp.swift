import FlightCore
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

@main
struct GroundlineApp: App {
    init() {
        // Start on a new plan rather than a file picker.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
    }

    var body: some Scene {
        DocumentGroup(newDocument: PlanDocument()) { file in
            PlannerView(document: file.$document)
        }
        .defaultSize(width: 1120, height: 780)
        Settings { SettingsView() }
    }
}

struct PlanDocument: FileDocument {
    static let readableContentTypes = [UTType(exportedAs: "au.sammykins.groundline.plan", conformingTo: .json)]

    /// Nil until a place has been picked.
    var plan: FlightPlan?
    let site: SavedSite

    init() { site = SavedSite(ground: nil, zones: nil, sent: nil) }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        let saved = try JSONDecoder().decode(SavedPlan.self, from: data)
        (plan, site) = (saved.plan, SavedSite(ground: saved.ground, zones: saved.zones, sent: saved.sent))
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(SavedPlan(plan: plan, ground: site.ground, zones: site.zones, sent: site.sent)))
    }
}

/// The last ground heights and zones a document got, and the missions it was sent as. Shared by every version of its plan,
/// because ones that come in later are not something to undo.
final class SavedSite: Sendable {
    private let latest: Mutex<(ground: ElevationGrid?, zones: ZoneMap?, sent: SentMissions?)>

    init(ground: ElevationGrid?, zones: ZoneMap?, sent: SentMissions?) { latest = Mutex((ground, zones, sent)) }

    var ground: ElevationGrid? {
        get { latest.withLock { $0.ground } }
        set { latest.withLock { $0.ground = newValue } }
    }

    var zones: ZoneMap? {
        get { latest.withLock { $0.zones } }
        set { latest.withLock { $0.zones = newValue } }
    }

    var sent: SentMissions? {
        get { latest.withLock { $0.sent } }
        set { latest.withLock { $0.sent = newValue } }
    }
}

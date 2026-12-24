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
    }
}

struct PlanDocument: FileDocument {
    static let readableContentTypes = [UTType(exportedAs: "au.sammykins.groundline.plan", conformingTo: .json)]

    /// Nil until a place has been picked.
    var plan: FlightPlan?
    let ground: SavedGround

    init() { ground = SavedGround(nil) }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        let saved = try JSONDecoder().decode(SavedPlan.self, from: data)
        (plan, ground) = (saved.plan, SavedGround(saved.ground))
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(SavedPlan(plan: plan, ground: ground.grid)))
    }
}

/// The last ground heights a document got. Shared by every version of its plan, because heights
/// that come in later are not something to undo.
final class SavedGround: Sendable {
    private let latest: Mutex<ElevationGrid?>

    init(_ grid: ElevationGrid?) { latest = Mutex(grid) }

    var grid: ElevationGrid? {
        get { latest.withLock { $0 } }
        set { latest.withLock { $0 = newValue } }
    }
}

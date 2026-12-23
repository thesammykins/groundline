import FlightCore
import SwiftUI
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

    init() {}

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        plan = try JSONDecoder().decode(FlightPlan?.self, from: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(plan))
    }
}

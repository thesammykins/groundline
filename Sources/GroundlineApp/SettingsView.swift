import SwiftUI

struct SettingsView: View {
    /// Adding missions, and changing their names and pictures, takes access DJI never meant anyone to have.
    static let addsMissions = "addsMissions"
    static let guide = URL(string: "https://github.com/thesammykins/groundline/blob/main/docs/RC2-SETUP.md")!

    @AppStorage(addsMissions) private var isOn = false
    /// `groundline mcp` reads these two before every answer.
    @AppStorage("agentsRead") private var agentsRead = false
    @AppStorage("agentsSeeLocations") private var agentsSeeLocations = false

    /// What an agent runs to ask about flights.
    private static var command: String {
        let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/groundline").path(percentEncoded: false)
        return (helper.contains(" ") ? "\"\(helper)\"" : helper) + " mcp"
    }

    var body: some View {
        Form {
            Section("Agents") {
                Toggle("Let Agents Read Flights", isOn: $agentsRead)
                Toggle("Include Locations", isOn: $agentsSeeLocations).disabled(!agentsRead)
                if agentsRead {
                    Button("Copy Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.command, forType: .string)
                    }
                }
            }
            Section("Experimental") {
                Toggle("Add new missions to an RC 2", isOn: $isOn)
                Link("Read This First", destination: Self.guide)
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
        .fixedSize()
    }
}

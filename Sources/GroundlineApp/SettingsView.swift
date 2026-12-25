import SwiftUI

struct SettingsView: View {
    /// Adding missions, and changing their names and pictures, takes access DJI never meant anyone to have.
    static let addsMissions = "addsMissions"
    static let guide = URL(string: "https://github.com/thesammykins/groundline/blob/main/docs/RC2-SETUP.md")!

    @AppStorage(addsMissions) private var isOn = false

    var body: some View {
        Form {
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

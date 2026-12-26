import FlightCore
import SwiftUI

/// Plays the flight, picks another, and reads out the place under the pointer.
struct FlightBar: View {
    let editor: PlanEditor

    var body: some View {
        HStack(spacing: 12) {
            Button(editor.isPlaying ? "Stop" : "Play") { editor.isPlaying ? editor.stop() : editor.play() }
                .disabled(editor.path == nil)
            if editor.paths.count > 1 { flights }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .trailing) { reading }
        .frame(height: 24)
        .font(.callout)
        .padding(EdgeInsets(top: 6, leading: 12, bottom: 10, trailing: 12))
    }

    /// A button for each flight, or arrows once those would leave no room for the reading, which comes and goes.
    private var flights: some View {
        HStack(spacing: 6) {
            Text("Flight").foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                Picker("Flight", selection: Binding(get: { editor.flight }, set: { editor.showFlight($0) })) {
                    ForEach(editor.paths.indices, id: \.self) { Text(name(of: $0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.trailing, 420)
                HStack(spacing: 6) {
                    Button("Previous Flight", systemImage: "chevron.left") { editor.showFlight(editor.flight - 1) }.disabled(editor.flight == 0)
                    Text("\(name(of: editor.flight)), \(editor.flight + 1) of \(editor.paths.count)").monospacedDigit().frame(minWidth: 88)
                    Button("Next Flight", systemImage: "chevron.right") { editor.showFlight(editor.flight + 1) }
                        .disabled(editor.flight == editor.paths.count - 1)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
        }
    }

    private func name(of flight: Int) -> String { editor.mission?.label(of: flight) ?? "\(flight + 1)" }

    @ViewBuilder private var reading: some View {
        if let path = editor.path, let plan = editor.plan, let cursor = editor.cursor {
            let here = path.sample(at: cursor)
            HStack(spacing: 14) {
                Text("\(metres(here.aboveGround)) above the ground").foregroundStyle(here.isOutside ? .red : .primary)
                Text("\(metres(here.height - path.home)) above take-off")
                if case .survey(let survey) = plan.route {
                    let tilt = here.isOnCross ? Survey.crossTilt : survey.tilt
                    Text(tilt == -90 ? "camera straight down" : "camera \(Int(-tilt))° down")
                }
            }
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }
}

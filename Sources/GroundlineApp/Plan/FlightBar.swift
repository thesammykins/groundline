import FlightCore
import SwiftUI

/// Plays the flight, picks a battery, and reads out the place under the pointer.
struct FlightBar: View {
    let editor: PlanEditor

    var body: some View {
        HStack(spacing: 12) {
            Button(editor.isPlaying ? "Stop" : "Play") { editor.isPlaying ? editor.stop() : editor.play() }
                .disabled(editor.path == nil)
            if editor.paths.count > 1 { batteries }
            Spacer()
            reading
        }
        .frame(height: 24)
        .font(.callout)
        .padding(EdgeInsets(top: 6, leading: 12, bottom: 10, trailing: 12))
    }

    /// A button for each battery, or arrows once there are too many to fit.
    @ViewBuilder private var batteries: some View {
        HStack(spacing: 6) {
            Text("Battery").foregroundStyle(.secondary)
            if editor.paths.count < 9 {
                Picker("Battery", selection: Binding(get: { editor.flight }, set: { editor.showFlight($0) })) {
                    ForEach(editor.paths.indices, id: \.self) { Text("\($0 + 1)").tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            } else {
                Button("Previous Battery", systemImage: "chevron.left") { editor.showFlight(editor.flight - 1) }.disabled(editor.flight == 0)
                Text("\(editor.flight + 1) of \(editor.paths.count)").monospacedDigit().frame(minWidth: 56)
                Button("Next Battery", systemImage: "chevron.right") { editor.showFlight(editor.flight + 1) }
                    .disabled(editor.flight == editor.paths.count - 1)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }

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

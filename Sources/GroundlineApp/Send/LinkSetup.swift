import FlightCore
import SwiftUI

/// Putting Groundline Link on an RC 2. It happens once, and the flights go by themselves as soon as the pilot has opened it there.
struct LinkSetup: View {
    let model: SendModel

    var body: some View {
        if let shown = model.linkStep {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(SendModel.LinkStep.allCases.enumerated()), id: \.element) { index, step in
                    let isDone = step == .copy && shown != .copy
                    Button { model.linkStep = step } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)").monospacedDigit().frame(width: 16)
                                .opacity(isDone ? 0 : 1)
                                .overlay { if isDone { Image(systemName: "checkmark").accessibilityLabel("Done") } }
                            Text(words(for: step, isDone)).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(step == shown ? .primary : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(.primary.opacity(step == shown ? 0.06 : 0), in: .rect(cornerRadius: 7))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(step == .copy || shown == .copy)
                }
            }
            .padding(.horizontal, -8)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Groundline needs a small app on this RC 2 before it can add missions. You install it once.")
                Text("After that, any computer you plug this RC 2 into can change anything on it, without asking. Only plug it into your own.")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func words(for step: SendModel.LinkStep, _ isDone: Bool) -> String {
        switch step {
        case .copy: isDone ? "Groundline Link is on the RC 2" : "Copying Groundline Link to the RC 2"
        case .find: "On the RC 2, open Settings, Storage, Music & audio, Audio files"
        case .menu: "Tap the three lines at the top left, then Downloads"
        case .install: "Tap \(LinkApp.fileName), then Continue, Install and Open"
        }
    }
}

/// The controller's screen at one step, with the place to tap marked. Clicking it goes on to the next step.
struct LinkPicture: View {
    let model: SendModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.linkStep {
            case nil:
                Text("Groundline Link isn’t on this RC 2.").frame(maxWidth: .infinity)
            case .copy:
                HStack {
                    Text(LinkApp.fileName)
                    Spacer()
                    ProgressView().controlSize(.mini)
                }
            case .find:
                small("Settings, Storage, Music & audio")
                Button { model.linkStep = .menu } label: { spot("Audio files") }.buttonStyle(.plain)
            case .menu:
                Image(systemName: "line.3.horizontal").accessibilityHidden(true)
                Button { model.linkStep = .install } label: { spot("Downloads") }.buttonStyle(.plain)
            case .install:
                small("Downloads")
                spot(LinkApp.fileName)
                small("Tap Continue, Install, then Open.")
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func small(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }

    /// Where to tap on the real controller.
    private func spot(_ text: String) -> some View {
        Text(text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.tint.opacity(0.2), in: .rect(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.tint, lineWidth: 1.5) }
            .contentShape(.rect)
    }
}

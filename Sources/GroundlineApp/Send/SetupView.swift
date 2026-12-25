import FlightCore
import SwiftUI
import UniformTypeIdentifiers

/// What the pilot does before the controller takes new missions. The sheet moves on by itself once the controller has.
struct SetupSteps: View {
    let model: SendModel
    @State private var isChoosing = false

    var body: some View {
        let steps = model.steps
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(steps.enumerated()), id: \.element) { index, step in
                let isShown = step == model.step
                Button { model.step = step } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)").monospacedDigit().frame(width: 16)
                            .opacity(isDone(step) ? 0 : 1)
                            .overlay { if isDone(step) { Image(systemName: "checkmark").accessibilityLabel("Done") } }
                        Text(step.words).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(isShown ? .primary : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(.primary.opacity(isShown ? 0.06 : 0), in: .rect(cornerRadius: 7))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if step == .copy, isShown, model.copying == nil {
                    HStack {
                        Link("Get the Files", destination: SettingsView.guide)
                        Button("Choose Files") { isChoosing = true }
                    }
                    .buttonStyle(.bordered)
                    .padding(.leading, 34)
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(.horizontal, -8)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { chosen in
            if let files = try? chosen.get() { model.take(files) }
        }
    }

    private func isDone(_ step: SendModel.SetupStep) -> Bool {
        if case .off(.notCopied, _) = model.access { return false }
        return step == .copy
    }
}

private extension SendModel.SetupStep {
    var words: String {
        switch self {
        case .copy: "Drop the two files on the controller"
        case .debugging: "Turn on USB debugging in Developer options"
        case .install: "Open Settings, Storage, Audio, Download, then install the assistant"
        case .open: "Open 开发助手 and tap SHELL命令测试. Leave its other buttons alone."
        case .type: "Clear the box, type \(ControllerSetup.command), then tap 发送"
        }
    }
}

/// The controller's screen at one step, with the place to tap marked. Clicking it goes on to the next step.
struct SetupPicture: View {
    let model: SendModel
    @State private var isOver = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.step {
            case .copy: files
            case .debugging:
                small("Developer options")
                spot { HStack { Text("USB debugging"); Spacer(); Image(systemName: "switch.2") } }
                small("Not there? Tap Build number in About seven times.")
            case .install:
                small("Settings, Storage, Audio, Download")
                spot { Text(ControllerSetup.downloads[0].name) }
                small("Tap Install, then Open.")
            case .open:
                small("开发助手")
                assistant
            case .type:
                small("SHELL命令测试")
                HStack(spacing: 8) {
                    Text(ControllerSetup.command).monospaced().padding(.vertical, 5)
                        .overlay(alignment: .bottom) { Rectangle().fill(.tertiary).frame(height: 1) }
                    Spacer(minLength: 0)
                    spot { Text("发送") }.fixedSize()
                }
                Text("Ready. Go back to the Mac.").foregroundStyle(.green).opacity(0.6)
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.tint.opacity(isOver ? 0.12 : 0))
        .contentShape(.rect)
        .dropDestination(for: URL.self) { files, _ in
            guard model.step == .copy else { return false }
            model.take(files)
            return true
        } isTargeted: { isOver = $0 && model.step == .copy }
    }

    @ViewBuilder private var files: some View {
        if model.copying == nil, model.downloads.isEmpty {
            Text("Drop both files here.").frame(maxWidth: .infinity)
        } else {
            let names = ControllerSetup.downloads.map(\.name), current = model.copying.flatMap(names.firstIndex)
            ForEach(names.indices, id: \.self) { index in
                HStack {
                    Text(names[index])
                    Spacer()
                    if let current, index == current { ProgressView().controlSize(.mini) } else if current.map({ index < $0 }) ?? (model.downloads[names[index]] != nil) {
                        Image(systemName: "checkmark").foregroundStyle(.secondary)
                    }
                }
                .frame(height: 24)
            }
        }
    }

    /// The assistant's first page: rows of factory tools that run off the right of the screen, with one to tap.
    private var assistant: some View {
        let scale = 0.23, widths = [[281.0, 341, 291, 272, 272, 281], [226, 284, 457, 273, 201, 201], [201, 201, 221, 281, 200, 272]]
        return Color.clear.frame(height: 81).overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(widths.indices, id: \.self) { row in
                    HStack(spacing: 5) {
                        ForEach(widths[row].indices, id: \.self) { column in
                            if row == 1, column == 2 {
                                Button(action: goOn) {
                                    Text("SHELL命令测试").font(.caption).lineLimit(1).fixedSize()
                                        .frame(width: widths[row][column] * scale, height: 23).marked()
                                }
                                .buttonStyle(.plain)
                            } else {
                                RoundedRectangle(cornerRadius: 3).fill(.primary.opacity(0.07)).frame(width: widths[row][column] * scale, height: 23)
                            }
                        }
                    }
                }
            }
            .fixedSize()
        }
        .clipped()
    }

    private func goOn() {
        if let next = model.steps.firstIndex(of: model.step).map({ $0 + 1 }), model.steps.indices.contains(next) { model.step = model.steps[next] }
    }

    private func small(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }

    private func spot(@ViewBuilder _ label: () -> some View) -> some View {
        Button(action: goOn) { label().frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 6).marked() }
            .buttonStyle(.plain)
    }
}

private extension View {
    /// Where to tap on the real controller.
    func marked() -> some View {
        background(.tint.opacity(0.2), in: .rect(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.tint, lineWidth: 1.5) }
            .contentShape(.rect)
    }
}

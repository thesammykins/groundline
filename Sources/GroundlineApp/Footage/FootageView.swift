import FlightCore
import SwiftUI

/// A flown plan's clips and photos, each where the drone was when it was taken.
struct FootageView: View {
    let model: FootageModel
    let width: Double

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                FlightScene(model: model)
                HStack(spacing: 10) {
                    Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause" : "play") { model.isPlaying ? model.stop() : model.play() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .imageScale(.large)
                        .frame(width: 28, height: 28)
                        .help(model.isPlaying ? "Pause" : "Play")
                    FootageTimeline(model: model)
                }
                .padding(EdgeInsets(top: 4, leading: 12, bottom: 14, trailing: 16))
                .disabled(model.footage?.isEmpty != false)
            }
            VStack(alignment: .leading, spacing: 14) { side }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(16)
                .frame(width: width)
        }
        .font(.callout)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var side: some View {
        switch model.step {
        case .reading(let done):
            Text("Matching footage to the plan")
            ProgressView(value: done)
        case .looking: looking
        case .saving(let done):
            Text("Saving \(done.formatted()) of \(count(model.shots.count, model.noun))").monospacedDigit()
            ProgressView(value: Double(done), total: Double(max(model.shots.count, 1)))
            Spacer(minLength: 0)
            wide(Button { model.back() } label: { filling("Cancel") })
        case .saved(let export): saved(export)
        }
    }

    // MARK: Looking

    @ViewBuilder private var looking: some View {
        let isEmpty = model.footage?.isEmpty != false
        if !isEmpty { preview }
        ScrollView {
            VStack(spacing: 6) {
                ForEach(model.rows) { row in
                    HStack(spacing: 10) {
                        Text(row.title).truncationMode(.middle).foregroundStyle(row.isUsed ? .primary : .secondary).help(row.title)
                        Spacer(minLength: 0)
                        Text(row.note).foregroundStyle(.secondary).layoutPriority(1)
                    }
                    .lineLimit(1)
                    .monospacedDigit()
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: .infinity)
        VStack(alignment: .leading, spacing: 12) {
            if isEmpty {
                Text(model.rows.isEmpty ? "There are no clips or photos there." : "None of this was taken on this flight.").fixedSize(horizontal: false, vertical: true)
                wide(Button { addMore() } label: { filling("Add Footage") }.buttonStyle(.borderedProminent))
            } else {
                if model.footage?.isVideo == true { frames }
                if let warning = model.warning {
                    Text(warning).foregroundStyle(Color.orange.mix(with: .primary, by: 0.35)).fixedSize(horizontal: false, vertical: true)
                }
                if let problem = model.problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                wide(Button { model.export() } label: { filling("Export") }.buttonStyle(.borderedProminent))
            }
        }
    }

    private func addMore() {
        Task {
            let places = await FootageModel.choose()
            if !places.isEmpty { model.add(places) }
        }
    }

    private var preview: some View {
        let shot = model.shot, isMissing = model.isMissing, isVideo = model.footage?.isVideo == true, node = model.node
        return VStack(spacing: 5) {
            Color.primary.opacity(0.06)
                .aspectRatio(isVideo ? 16 / 9 : 4 / 3, contentMode: .fit)
                .overlay {
                    if isMissing { Text(isVideo ? "No video here" : "No photo here").foregroundStyle(.secondary) } else if let picture = model.picture {
                        Image(decorative: picture, scale: 1).resizable().scaledToFill()
                    }
                }
                .clipShape(.rect(cornerRadius: 6))
            HStack(spacing: 8) {
                Text("\(node.leg.map(model.course.name) ?? "Between \(model.course.noun)s"), \(metres(height)) up")
                Spacer(minLength: 0)
                if let shot, !isMissing { Text(shot.at.map(clock) ?? "Photo \((model.shots.firstIndex(of: shot) ?? 0) + 1)") }
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }

    /// Above the ground, where the image was taken or else where one should have been.
    private var height: Double {
        let node = model.node, shot = model.isMissing ? nil : model.shot
        let place = model.course.frame.coordinate(shot?.point ?? node.point)
        return (shot?.up ?? node.up) + model.course.home - (model.ground.ground(at: place) ?? model.course.home)
    }

    private var frames: some View {
        VStack(spacing: 4) {
            HStack {
                Text("Frames").foregroundStyle(.secondary)
                Spacer()
                Text(model.shots.count.formatted()).monospacedDigit()
            }
            // From every 24° of a ring to every 4°.
            Slider(value: Binding(get: { model.share }, set: { model.share = ($0 * 15).rounded() / 15 }), in: 1 / 3...2) { Text("Frames") }
                .labelsHidden()
                .controlSize(.small)
        }
    }

    // MARK: Saved

    @ViewBuilder private func saved(_ export: FootageExport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            line("folder", export.folder.lastPathComponent)
            line("folder", "images", count(export.images, "image")).padding(.leading, 24)
            line("doc", "positions.csv", count(export.images, "row")).padding(.leading, 24)
        }
        Text("\(export.bytes.formatted(.byteCount(style: .file))) in Movies").font(.caption).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        VStack(spacing: 8) {
            wide(Button { NSWorkspace.shared.activateFileViewerSelecting([export.folder]) } label: { filling("Show in Finder") }.buttonStyle(.borderedProminent))
            wide(Button { model.back() } label: { filling("Back") })
        }
    }

    private func line(_ symbol: String, _ name: String, _ note: String = "") -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).frame(width: 16)
            Text(name).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(note).foregroundStyle(.secondary).monospacedDigit().layoutPriority(1)
        }
        .lineLimit(1)
    }

    private func filling(_ title: String) -> some View { Text(title).frame(maxWidth: .infinity) }
    private func wide(_ button: some View) -> some View { button.controlSize(.large) }
}

/// "3:07".
func clock(_ seconds: Double) -> String { "\(Int(seconds) / 60):\((Int(seconds) % 60).formatted(.number.precision(.integerLength(2))))" }

/// The whole flight from first ring, row or line to last, with a mark for every image.
private struct FootageTimeline: View {
    let model: FootageModel
    @FocusState private var isFocused: Bool

    var body: some View {
        GeometryReader { space in
            Canvas { context, size in draw(size, in: context) }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { model.seek($0.location.x / space.size.width * model.length) })
        }
        .frame(height: 44)
        .focusable()
        .focused($isFocused)
        .onMoveCommand { direction in
            if direction == .left { model.seek(model.time - model.length / 100) } else if direction == .right { model.seek(model.time + model.length / 100) }
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { model.time }, set: { model.seek($0) }), in: 0...model.length) { Text("Time in the flight") }
                .accessibilityValue("\(model.node.leg.map(model.course.name) ?? "Between \(model.course.noun)s")\(model.isMissing ? ", nothing here" : "")")
        }
    }

    private func draw(_ size: CGSize, in context: GraphicsContext) {
        let course = model.course, top = 20.0, height = 16.0
        func x(_ seconds: Double) -> Double { seconds / model.length * size.width }
        func x(along: Double) -> Double { x(course.node(at: along).seconds) }
        let widths = course.legs.map { x(along: $0.along.upperBound) - x(along: $0.along.lowerBound) }
        let isNamed = course.noun != "route" && widths.allSatisfy { $0 > 44 }
        var free = 0.0
        for (index, leg) in course.legs.enumerated() {
            let left = x(along: leg.along.lowerBound), block = CGRect(x: left, y: top, width: max(widths[index], 1), height: height)
            context.fill(Path(block), with: .color(.primary.opacity(0.07)))
            guard course.noun != "route", left >= free else { continue }
            let label = context.resolve(Text(isNamed ? course.name(of: index) : "\(leg.number)").font(.system(size: 11)).foregroundStyle(.secondary))
            let width = label.measure(in: size).width
            guard left + width <= size.width else { continue }
            context.draw(label, at: CGPoint(x: left, y: 8), anchor: .leading)
            free = left + width + 8
        }
        guard let footage = model.footage, !footage.isEmpty else { return }
        let amber = Color.orange
        for gap in footage.gaps {
            let left = x(along: gap.along.lowerBound), right = x(along: gap.along.upperBound)
            if gap.places.isEmpty {
                context.stroke(Path(CGRect(x: left + 0.75, y: top + 0.75, width: max(right - left - 1.5, 1), height: height - 1.5)), with: .color(amber),
                               style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            } else {
                for place in gap.places { context.fill(Path(CGRect(x: x(along: place) - 0.75, y: top, width: 1.5, height: height)), with: .color(amber)) }
            }
        }
        for shot in model.shots { context.fill(Path(CGRect(x: x(shot.seconds) - 0.5, y: top + 3, width: 1, height: height - 6)), with: .color(.accentColor)) }
        context.fill(Path(CGRect(x: min(max(x(model.time) - 1, 0), size.width - 2), y: top - 5, width: 2, height: height + 10)), with: .color(.primary))
    }
}

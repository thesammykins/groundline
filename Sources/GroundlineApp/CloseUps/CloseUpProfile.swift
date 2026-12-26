import FlightCore
import SwiftUI

/// How high the drone flies the whole way round, over what the survey saw below it. Pull the line up or down to set a height by hand.
struct CloseUpProfile: View {
    let model: CloseUpModel
    let site: SiteModel
    @State private var drag: Drag?
    @State private var isOnLine = false
    @FocusState private var isFocused: Bool

    private struct Drag {
        /// What is being pulled, or nil while the playhead follows the pointer.
        let node: CloseUpModel.Node?
        /// Held, because the scale fits itself to the heights.
        let top: Double
        var moved = false
    }

    private static let head = 18.0

    var body: some View {
        let nodes = model.nodes, length = max(nodes.last?.along ?? 1, 1)
        GeometryReader { space in
            let top = drag?.top ?? Self.top(of: nodes)
            Canvas { context, size in draw(nodes, length, top, size, in: context) }
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let along = value.location.x / space.size.width * length
                    if drag == nil {
                        isFocused = true
                        let start = value.startLocation, node = model.node(at: start.x / space.size.width * length)
                        let isClose = node.map { abs(y($0.spot.aboveGround, top, space.size) - start.y) < 11 } ?? false
                        drag = Drag(node: isClose ? node : nil, top: top)
                        model.seek(isClose ? node!.along : along)
                    }
                    guard let node = drag?.node else { return model.seek(along) }
                    guard abs(value.translation.height) > 2 || drag?.moved == true else { return }
                    drag?.moved = true
                    model.setHeight(height(value.location.y, top, space.size), at: node)
                }.onEnded { _ in
                    if drag?.moved == true { model.editor.commit() }
                    drag = nil
                })
                .onContinuousHover { phase in
                    guard case .active(let point) = phase, let node = model.node(at: point.x / space.size.width * length) else { return isOnLine = false }
                    isOnLine = abs(y(node.spot.aboveGround, top, space.size) - point.y) < 11
                }
                .pointerStyle(drag?.node != nil || drag == nil && isOnLine ? .rowResize : .default)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onMoveCommand { direction in
            guard let node = model.node(at: model.at) else { return }
            switch direction {
            case .left, .right:
                let index = (nodes.firstIndex { $0.along == node.along } ?? 0) + (direction == .left ? -1 : 1)
                if nodes.indices.contains(index) { model.seek(nodes[index].along) }
            case .up, .down:
                model.setHeight(node.spot.aboveGround.rounded() + (direction == .up ? 1 : -1), at: node)
                model.editor.commit()
            @unknown default: break
            }
        }
        .onDeleteCommand {
            guard let node = model.node(at: model.at), node.spot.isSet else { return }
            model.setHeight(nil, at: node)
            model.editor.commit()
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { model.at }, set: { model.seek($0) }), in: 0...length) { Text("Place in the close-ups") }
        }
    }

    private static func top(of nodes: [CloseUpModel.Node]) -> Double { max(nodes.map(\.spot.aboveGround).max() ?? 0, 10) * 1.2 }
    private func y(_ height: Double, _ top: Double, _ size: CGSize) -> Double { size.height - height / top * (size.height - Self.head) }
    private func height(_ y: Double, _ top: Double, _ size: CGSize) -> Double { (size.height - y) / (size.height - Self.head) * top }

    private func draw(_ nodes: [CloseUpModel.Node], _ length: Double, _ top: Double, _ size: CGSize, in context: GraphicsContext) {
        func x(_ along: Double) -> Double { along / length * size.width }
        for (index, pass) in (model.route?.passes ?? []).enumerated() {
            let here = nodes.filter { $0.pass == index }
            guard let first = here.first, let last = here.last else { continue }
            let points = here.map { ($0, x($0.along)) }
            func area(_ height: (CloseUpModel.Node) -> Double) -> Path {
                Path { path in
                    path.addLines([CGPoint(x: x(first.along), y: size.height)] + points.map { CGPoint(x: $1, y: y(height($0), top, size)) } + [CGPoint(x: x(last.along), y: size.height)])
                    path.closeSubpath()
                }
            }
            // As low as it may go, and what is right below it.
            context.fill(area { $0.spot.lowestAboveGround }, with: .color(.primary.opacity(0.06)))
            context.fill(area { max((site.height(at: $0.spot.point) ?? $0.spot.ground) - $0.spot.ground, 0) }, with: .color(.primary.opacity(0.18)))
            let line = Path { $0.addLines(points.map { CGPoint(x: $1, y: y($0.spot.aboveGround, top, size)) }) }
            context.stroke(line, with: .color(.accentColor), lineWidth: 1.5)
            for (node, x) in points where node.spot.isSet {
                let dot = Path(ellipseIn: CGRect(x: x - 4, y: y(node.spot.aboveGround, top, size) - 4, width: 8, height: 8))
                context.fill(dot, with: .color(Color(nsColor: .windowBackgroundColor)))
                context.stroke(dot, with: .color(.accentColor), lineWidth: 1.75)
            }
            context.draw(Text(pass.kind == .roof ? "Roof edges" : "Walls").font(.system(size: 11)).foregroundStyle(.secondary), at: CGPoint(x: x(first.along), y: 6), anchor: .leading)
        }
        guard let node = model.node(at: model.at) else { return }
        let at = min(max(x(model.at), 1), size.width - 1)
        context.fill(Path(CGRect(x: at - 0.75, y: Self.head - 4, width: 1.5, height: size.height - Self.head + 4)), with: .color(.primary))
        guard drag?.node != nil else { return }
        let label = context.resolve(Text(metres(node.spot.aboveGround)).font(.system(size: 11)).monospacedDigit()), isLate = at > size.width - 44
        context.draw(label, at: CGPoint(x: at + (isLate ? -8 : 8), y: max(y(node.spot.aboveGround, top, size) - 10, 8)), anchor: isLate ? .trailing : .leading)
    }
}

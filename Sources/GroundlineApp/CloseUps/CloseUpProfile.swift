import FlightCore
import SwiftUI

/// How high the drone flies the whole way round, over what the survey saw below it. Pull a point up or down to set its height.
struct CloseUpProfile: View {
    let model: CloseUpModel
    let site: SiteModel
    @State private var drag: Drag?
    @State private var isOnLine = false
    @FocusState private var isFocused: Bool

    private struct Drag {
        /// Whether a point is being pulled, or the playhead follows the pointer.
        let isPoint: Bool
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
                        let start = value.startLocation, node = nearest(start.x / space.size.width * length, nodes)
                        let isClose = node.map { abs(y(nodes[$0].spot.aboveGround, top, space.size) - start.y) < 11 } ?? false
                        drag = Drag(isPoint: isClose, top: top)
                        if isClose { model.choose(node) } else { model.seek(along) }
                    }
                    guard drag?.isPoint == true else { return model.seek(along) }
                    guard abs(value.translation.height) > 2 || drag?.moved == true else { return }
                    drag?.moved = true
                    if model.take(), let start = model.held?.start { model.raise(to: start.height - value.translation.height / (space.size.height - Self.head) * top) }
                }.onEnded { _ in
                    model.letGo()
                    drag = nil
                })
                .onContinuousHover { phase in
                    guard case .active(let point) = phase, let node = model.node(at: point.x / space.size.width * length) else { return isOnLine = false }
                    isOnLine = abs(y(node.spot.aboveGround, top, space.size) - point.y) < 11
                }
                .pointerStyle(drag?.isPoint == true || drag == nil && isOnLine ? .rowResize : .default)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onMoveCommand { direction in
            switch direction {
            case .left, .right:
                if model.chosen == nil { model.choose(nearest(model.at, nodes)) } else { model.chooseNext(direction == .left ? -1 : 1) }
            case .up, .down: model.nudge(Point(0, 0), up: direction == .up ? 0.5 : -0.5)
            @unknown default: break
            }
        }
        .onDeleteCommand { model.remove() }
        .onExitCommand { model.choose(nil) }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { model.at }, set: { model.seek($0) }), in: 0...length) { Text("Place in the close-ups") }
        }
    }

    private static func top(of nodes: [CloseUpModel.Node]) -> Double { max(nodes.map(\.spot.aboveGround).max() ?? 0, 10) * 1.2 }
    private func y(_ height: Double, _ top: Double, _ size: CGSize) -> Double { size.height - height / top * (size.height - Self.head) }
    private func nearest(_ along: Double, _ nodes: [CloseUpModel.Node]) -> Int? { nodes.indices.min { abs(nodes[$0].along - along) < abs(nodes[$1].along - along) } }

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
            // Where it is too close to something.
            for near in model.route?.tight ?? [] {
                guard let from = near.from, let to = near.to, nodes.indices.contains(to), nodes[from].pass == index, nodes[to].pass == index else { continue }
                let ends = [nodes[from], nodes[to]].map { CGPoint(x: x($0.along), y: y($0.spot.aboveGround, top, size)) }
                context.stroke(Path { $0.addLines(ends) }, with: .color(.orange), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            }
            for (node, x) in points where node.spot.isChanged {
                let dot = Path(ellipseIn: CGRect(x: x - 3, y: y(node.spot.aboveGround, top, size) - 3, width: 6, height: 6))
                context.fill(dot, with: .color(.accentColor))
            }
            context.draw(Text(pass.kind == .roof ? "Roof edges" : "Walls").font(.system(size: 11)).foregroundStyle(.secondary), at: CGPoint(x: x(first.along), y: 6), anchor: .leading)
        }
        if let chosen = model.chosen, nodes.indices.contains(chosen) {
            let node = nodes[chosen], ground = node.spot.ground, height = model.held.map { $0.spot == chosen ? $0.height - ground : node.spot.aboveGround } ?? node.spot.aboveGround
            let place = CGPoint(x: min(max(x(node.along), 6), size.width - 6), y: y(height, top, size)), dot = Path(ellipseIn: CGRect(x: place.x - 5.5, y: place.y - 5.5, width: 11, height: 11))
            context.fill(dot, with: .color(Color(nsColor: .windowBackgroundColor)))
            context.stroke(dot, with: .color(.accentColor), lineWidth: 2.5)
            guard drag?.isPoint == true else { return }
            let label = context.resolve(Text(tenths(height)).font(.system(size: 11)).monospacedDigit()), isLate = place.x > size.width - 56
            context.draw(label, at: CGPoint(x: place.x + (isLate ? -12 : 12), y: max(place.y - 10, 8)), anchor: isLate ? .trailing : .leading)
            return
        }
        let at = min(max(x(model.at), 1), size.width - 1)
        context.fill(Path(CGRect(x: at - 0.75, y: Self.head - 4, width: 1.5, height: size.height - Self.head + 4)), with: .color(.primary))
    }
}

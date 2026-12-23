import SwiftUI

/// A DJI RC 2 with something on its screen. The cable drops away when it is unplugged.
struct ControllerArt<Screen: View>: View {
    let isPluggedIn: Bool
    @ViewBuilder let screen: Screen

    private let glass = CGRect(x: 209, y: 236, width: 656, height: 369)

    var body: some View {
        GeometryReader { space in
            let scale = space.size.width / ControllerOutline.size.width
            ZStack(alignment: .topLeading) {
                screen
                    .frame(width: glass.width * scale, height: glass.height * scale)
                    .background(.primary.opacity(isPluggedIn ? 0 : 0.05))
                    .clipShape(.rect(cornerRadius: 25 * scale))
                    .offset(x: glass.minX * scale, y: glass.minY * scale)
                ControllerOutline(part: .body).stroke(.secondary, style: line).allowsHitTesting(false)
                ControllerOutline(part: .cable).stroke(.secondary, style: line)
                    .offset(y: isPluggedIn ? 0 : 44 * scale)
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(ControllerOutline.size, contentMode: .fit)
        .animation(.easeOut(duration: 0.22), value: isPluggedIn)
    }

    private var line: StrokeStyle { StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round) }
}

private struct ControllerOutline: Shape {
    enum Part { case body, cable }

    static let size = CGSize(width: 1070, height: 920)
    let part: Part

    func path(in rect: CGRect) -> Path {
        let scale = rect.width / Self.size.width
        return (part == .body ? controller : cable).applying(CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: -90, y: -260))
    }

    private var controller: Path {
        Path { p in
            for x in [325.0, 795] {  // antennas
                p.move(to: CGPoint(x: x, y: 430))
                p.addLine(to: CGPoint(x: x, y: 405))
                p.addQuadCurve(to: CGPoint(x: x + 23, y: 382), control: CGPoint(x: x, y: 382))
                p.addLine(to: CGPoint(x: x + 111, y: 382))
                p.addQuadCurve(to: CGPoint(x: x + 134, y: 405), control: CGPoint(x: x + 134, y: 382))
                p.addLine(to: CGPoint(x: x + 134, y: 430))
                p.move(to: CGPoint(x: x + 24, y: 382))
                p.addLine(to: CGPoint(x: x + 24, y: 310))
                p.addQuadCurve(to: CGPoint(x: x + 62, y: 272), control: CGPoint(x: x + 24, y: 272))
                p.addLine(to: CGPoint(x: x + 72, y: 272))
                p.addQuadCurve(to: CGPoint(x: x + 110, y: 310), control: CGPoint(x: x + 110, y: 272))
                p.addLine(to: CGPoint(x: x + 110, y: 382))
            }
            p.addRoundedRect(in: CGRect(x: 110, y: 430, width: 1034, height: 502), cornerSize: CGSize(width: 150, height: 150))
            p.addRoundedRect(in: CGRect(x: 299, y: 496, width: 656, height: 369), cornerSize: CGSize(width: 25, height: 25))
            for x in [212.0, 1042] {  // thumbsticks
                p.move(to: CGPoint(x: x - 29, y: 634))
                p.addCurve(to: CGPoint(x: x - 61, y: 692), control1: CGPoint(x: x - 51, y: 649), control2: CGPoint(x: x - 63, y: 670))
                p.addCurve(to: CGPoint(x: x, y: 745), control1: CGPoint(x: x - 58, y: 724), control2: CGPoint(x: x - 33, y: 745))
                p.addCurve(to: CGPoint(x: x + 61, y: 692), control1: CGPoint(x: x + 33, y: 745), control2: CGPoint(x: x + 58, y: 724))
                p.addCurve(to: CGPoint(x: x + 29, y: 634), control1: CGPoint(x: x + 63, y: 670), control2: CGPoint(x: x + 51, y: 649))
                p.move(to: CGPoint(x: x - 15, y: 636))
                p.addLine(to: CGPoint(x: x - 15, y: 666))
                p.addQuadCurve(to: CGPoint(x: x, y: 681), control: CGPoint(x: x - 15, y: 681))
                p.addQuadCurve(to: CGPoint(x: x + 15, y: 666), control: CGPoint(x: x + 15, y: 681))
                p.addLine(to: CGPoint(x: x + 15, y: 636))
                p.addEllipse(in: CGRect(x: x - 30, y: 580, width: 60, height: 60))
            }
        }
    }

    private var cable: Path {
        Path { p in
            p.move(to: CGPoint(x: 584, y: 932))
            p.addLine(to: CGPoint(x: 584, y: 980))
            p.addQuadCurve(to: CGPoint(x: 603, y: 999), control: CGPoint(x: 584, y: 999))
            p.addLine(to: CGPoint(x: 651, y: 999))
            p.addQuadCurve(to: CGPoint(x: 670, y: 980), control: CGPoint(x: 670, y: 999))
            p.addLine(to: CGPoint(x: 670, y: 932))
            p.move(to: CGPoint(x: 627, y: 999))
            p.addLine(to: CGPoint(x: 627, y: 1017))
            p.addCurve(to: CGPoint(x: 384, y: 1132), control1: CGPoint(x: 627, y: 1117), control2: CGPoint(x: 511, y: 1132))
            p.addLine(to: CGPoint(x: 235, y: 1132))
            p.addRoundedRect(in: CGRect(x: 147, y: 1097, width: 88, height: 70), cornerSize: CGSize(width: 19, height: 19))
            p.move(to: CGPoint(x: 147, y: 1110))
            p.addLine(to: CGPoint(x: 115, y: 1110))
            p.addQuadCurve(to: CGPoint(x: 103, y: 1122), control: CGPoint(x: 103, y: 1110))
            p.addLine(to: CGPoint(x: 103, y: 1142))
            p.addQuadCurve(to: CGPoint(x: 115, y: 1154), control: CGPoint(x: 103, y: 1154))
            p.addLine(to: CGPoint(x: 147, y: 1154))
        }
    }
}

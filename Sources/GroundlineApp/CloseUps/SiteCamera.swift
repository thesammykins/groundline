import AppKit
import FlightCore
import Observation

/// Where a site is looked at from, and how much of its photo shows.
@MainActor @Observable
final class SiteCamera {
    enum Angle: Hashable { case turned, above }
    enum Skin: Hashable { case survey, both, photo }

    /// A bearing, and down from level, in degrees.
    private(set) var turn: Double
    private(set) var dip = 34.0
    /// Points for each metre. Nil until there is a view to fit it to.
    private(set) var scale: Double?
    /// What is in the middle of the view.
    private(set) var middle: Spot
    private(set) var angle = Angle.turned
    private(set) var skin = Skin.both
    /// How much of the photo shows, and of the survey's edges over it.
    private(set) var photo = 1.0
    private(set) var edges = 1.0
    /// Whether the photo is being lined up with the survey.
    private(set) var isLining = false

    @ObservationIgnored private var last: (turn: Double, dip: Double, scale: Double, middle: Spot)?
    @ObservationIgnored private var moving: Task<Void, Never>?
    @ObservationIgnored private var fading: Task<Void, Never>?

    init(turn: Double, middle: Spot) { (self.turn, self.middle) = (turn, middle) }

    func eye(in size: CGSize) -> Eye { Eye(over: middle, scale: scale ?? 8, turn: turn, dip: dip, in: size) }

    /// Shows everything this far out from the middle.
    func fit(_ out: Double, in size: CGSize) {
        guard scale == nil, size.width > 0, size.height > 0 else { return }
        scale = Self.scale(out, dip: dip, in: size)
    }

    private static func scale(_ out: Double, dip: Double, in size: CGSize) -> Double {
        min(size.width / (2 * out), size.height / (2 * out * sin(dip * .pi / 180) + 8))
    }

    // MARK: By hand

    func turn(to turn: Double, dip: Double) {
        moving?.cancel()
        (self.turn, self.dip) = (turn, min(max(dip, 8), 84))
    }

    func pan(to middle: Spot) {
        moving?.cancel()
        self.middle = middle
    }

    func zoom(to scale: Double) {
        moving?.cancel()
        self.scale = Self.fitting(scale)
    }

    private static func fitting(_ scale: Double) -> Double { min(max(scale, 2), 80) }

    /// Goes closer, towards the chosen point if there is one, or back out.
    func zoom(by times: Double, towards spot: Spot?) {
        let from = scale ?? 8, to = Self.fitting(from * times), start = middle, end = times > 1 ? spot.map { start + ($0 - start) * 0.45 } ?? start : start
        move(for: .milliseconds(180)) { [self] t in (scale, middle) = (from + (to - from) * t, start + (end - start) * t) }
    }

    // MARK: From button to button

    /// Goes to straight above, over everywhere the drone goes, or back to where it was looking from.
    func look(_ new: Angle, over spots: [Spot], in size: CGSize) {
        guard new != angle else { return }
        angle = new
        let from = (turn: turn.truncatingRemainder(dividingBy: 360), dip: dip, scale: scale ?? 8, middle: middle)
        var to = last ?? from
        if new == .above {
            last = from
            to = (turn: 0, dip: 90, scale: from.scale, middle: middle)
            if let west = spots.map(\.x).min(), let east = spots.map(\.x).max(), let south = spots.map(\.y).min(), let north = spots.map(\.y).max() {
                to.scale = Self.fitting(min(size.width / (east - west + 10), size.height / (north - south + 10)))
                to.middle = Spot(x: (west + east) / 2, y: (south + north) / 2, z: middle.z)
            }
        }
        let way = remainder(to.turn - from.turn, 360)
        move(for: .milliseconds(380)) { [self] t in
            (turn, dip, scale, middle) = (from.turn + way * t, from.dip + (to.dip - from.dip) * t, from.scale + (to.scale - from.scale) * t, from.middle + (to.middle - from.middle) * t)
        }
    }

    func show(_ new: Skin) {
        skin = new
        let from = (photo, edges), to = (new == .survey ? 0.0 : 1, new == .both ? 1.0 : 0)
        fading?.cancel()
        fading = Self.animate(for: .milliseconds(220)) { [self] t in (photo, edges) = (from.0 + (to.0 - from.0) * t, from.1 + (to.1 - from.1) * t) }
    }

    func setLining(_ isLining: Bool, over spots: [Spot], in size: CGSize) {
        self.isLining = isLining
        if isLining { look(.above, over: spots, in: size) }
        // Only the outlines matter then, so the photo has to be there under them.
        show(.both)
    }

    /// Brings a place back into view when it is outside it, or under the edge.
    func reveal(_ spot: Spot, in size: CGSize) {
        let eye = eye(in: size)
        guard let point = eye.flat(spot) else { return }
        let x = point.x - min(max(point.x, 50), max(size.width - 60, 50)), y = point.y - min(max(point.y, dip < 75 ? 70 : 40), max(size.height - 46, 70))
        guard x != 0 || y != 0 else { return }
        let way = eye.slide(CGSize(width: x, height: y)), from = middle
        move(for: .milliseconds(220)) { [self] t in middle = from + Spot(x: way.x * t, y: way.y * t, z: 0) }
    }

    private func move(for length: Duration, _ step: @escaping @MainActor (Double) -> Void) {
        moving?.cancel()
        moving = Self.animate(for: length, step)
    }

    /// Calls `step` with 0 to 1, slowing down at the end, or only 1 when motion is turned down.
    private static func animate(for length: Duration, _ step: @escaping @MainActor (Double) -> Void) -> Task<Void, Never>? {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            step(1)
            return nil
        }
        return Task {
            let start = ContinuousClock.now
            while !Task.isCancelled {
                let t = min((ContinuousClock.now - start) / length, 1)
                step(1 - pow(1 - t, 3))
                guard t < 1 else { return }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }
}

import Foundation

/// The way a drone goes between waypoints, which is on a smooth curve through all of them. On a real flight 99% of the way was within 0.6 m of
/// this one where waypoints were up to 18 m apart, and up to 2.3 m from the straight lines.
enum FlownCurve {
    /// Places along the way from one waypoint to the next, both of them included.
    static func points(_ route: [SIMD3<Double>], from i: Int, every step: Double) -> [SIMD3<Double>] {
        func length(_ way: SIMD3<Double>) -> Double { (way * way).sum().squareRoot() }
        let a = route[i], b = route[i + 1], steps = max(1, Int((length(b - a) / step).rounded(.up)))
        let before = i > 0 ? route[i - 1] : a * 2 - b, after = i + 2 < route.count ? route[i + 2] : b * 2 - a
        // A centripetal Catmull-Rom curve. Its corners don't overshoot, however uneven the waypoints are.
        let t1 = max(length(a - before), 1e-4).squareRoot(), t2 = t1 + max(length(b - a), 1e-4).squareRoot(), t3 = t2 + max(length(after - b), 1e-4).squareRoot()
        func mix(_ p: SIMD3<Double>, _ q: SIMD3<Double>, _ from: Double, _ to: Double, _ t: Double) -> SIMD3<Double> { (p * (to - t) + q * (t - from)) / (to - from) }
        return (0...steps).map { k in
            let t = t1 + (t2 - t1) * Double(k) / Double(steps)
            let first = mix(before, a, 0, t1, t), middle = mix(a, b, t1, t2, t), last = mix(b, after, t2, t3, t)
            return mix(mix(first, middle, 0, t2, t), mix(middle, last, t1, t3, t), t1, t2, t)
        }
    }

    /// The same over the ground, for a route whose heights aren't settled yet.
    static func points(_ route: [Point], from i: Int, every step: Double) -> [Point] {
        points(route.map { SIMD3($0.x, $0.y, 0) }, from: i, every: step).map { Point($0.x, $0.y) }
    }
}

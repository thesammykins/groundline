import Foundation

/// A picture of a site from straight above, as how light each pixel is.
public struct OverheadPicture: Sendable {
    let width, height: Int
    /// Row by row from the top.
    let light: [Float]
    /// Which column and row a place is in, from its metres east and north of the site's middle and then 1.
    let column, row: SIMD3<Double>

    public init(width: Int, height: Int, light: [Float], column: SIMD3<Double>, row: SIMD3<Double>) {
        (self.width, self.height, self.light, self.column, self.row) = (width, height, light, column, row)
    }

    fileprivate func light(at p: Point) -> Float {
        let place = SIMD3(p.x, p.y, 1), x = (column * place).sum() - 0.5, y = (row * place).sum() - 0.5
        let i = Int(x.rounded(.down)), j = Int(y.rounded(.down)), fx = Float(x - Double(i)), fy = Float(y - Double(j))
        func at(_ i: Int, _ j: Int) -> Float { light[min(max(j, 0), height - 1) * width + min(max(i, 0), width - 1)] }
        return (at(i, j) * (1 - fx) + at(i + 1, j) * fx) * (1 - fy) + (at(i, j + 1) * (1 - fx) + at(i + 1, j + 1) * fx) * fy
    }
}

extension SiteModel {
    /// How far to move a picture so its roofs lie on this site's, in metres east and north. Nil when too few of them clearly match.
    ///
    /// Maps are often a metre out, and by a different amount in each place. Every building is matched by itself, by sliding the edges in the picture
    /// over the edges of its roof, and the middle one of their answers counts, so a tree over one roof doesn't.
    public func shift(of picture: OverheadPicture) -> SIMD2<Double>? {
        let found = matches(of: picture)
        guard found.count >= 3 else { return nil }
        func middling(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let middle = SIMD2(middling(found.map(\.x)), middling(found.map(\.y)))
        // They have to agree. Roofs lean a little each way in a picture from a plane, but not by this much.
        let near = found.count { let off = $0 - middle; return hypot(off.x, off.y) < 1 }
        return near >= 3 && near * 2 > found.count ? middle * -1 : nil
    }

    /// How far each building in a picture is from its roof here.
    func matches(of picture: OverheadPicture) -> [SIMD2<Double>] {
        // Quarter metres, so each of the survey's cells is four of these.
        let step = Self.cell / 2, reach = Int(5 / step), side = side * 2
        func isRoof(_ row: Int, _ column: Int) -> Bool {
            let near = Self.around(row * self.side + column, 1, self.side)
            return near.count { isBuilding[$0] } * 2 > near.count
        }
        let roofs = (0..<self.side * self.side).map { isRoof($0 / self.side, $0 % self.side) }
        func point(_ row: Int, _ column: Int) -> Point {
            Point((Double(column) + 0.5) * step - Double(side) / 2 * step, (Double(row) + 0.5) * step - Double(side) / 2 * step)
        }
        // A square with only the edge of a roof in it is all roof to the survey, so the outermost quarter metre counts half.
        func isIn(_ row: Int, _ column: Int) -> Bool { (0..<side).contains(row) && (0..<side).contains(column) && roofs[row / 2 * self.side + column / 2] }
        let outline = Edges(side: side) { row, column in
            guard isIn(row, column) else { return 0 }
            return isIn(row - 1, column) && isIn(row + 1, column) && isIn(row, column - 1) && isIn(row, column + 1) ? 1 : 0.5
        }
        var seen = Edges(side: side) { row, column in picture.light(at: point(row, column)) }
        // The far side of a shadow is often a stronger edge than the roof beside it, and would pull the match over by the length of the shadow.
        // With strong and weak edges made nearly alike, only the place where every side of the roof has one wins.
        seen.level(like: outline)

        return Self.groups(roofs, self.side).compactMap { cells -> SIMD2<Double>? in
            // A shed is too small to be sure of.
            guard Double(cells.count) * Self.cell * Self.cell >= 60, !Task.isCancelled else { return nil }
            let rows = cells.map { $0 / self.side * 2 }, columns = cells.map { $0 % self.side * 2 }, room = Int(3 / step)
            let box = (rows: max(rows.min()! - room, reach)..<min(rows.max()! + 2 + room, side - reach), columns: max(columns.min()! - room, reach)..<min(columns.max()! + 2 + room, side - reach))
            guard box.rows.count > room * 2 + 8, box.columns.count > room * 2 + 8 else { return nil }
            return Self.slide(outline, over: seen, in: box, reach: reach).map { $0 * step }
        }
    }

    /// How far the picture's edges are from an outline's, in steps right and up, when one place fits clearly better than the rest.
    private static func slide(_ outline: Edges, over seen: Edges, in box: (rows: Range<Int>, columns: Range<Int>), reach: Int) -> SIMD2<Double>? {
        let wide = reach * 2 + 1
        func size(_ edges: Edges, _ up: Int, _ right: Int) -> Float {
            var sum: Float = 0
            for row in box.rows { for column in box.columns { let v = edges[row + up, column + right]; sum += (v * v).sum() } }
            return max(sum, 1e-6).squareRoot()
        }
        let wanted = size(outline, 0, 0)
        var fits = [Float](repeating: 0, count: wide * wide)
        for up in -reach...reach {
            for right in -reach...reach {
                var sum: Float = 0
                for row in box.rows { for column in box.columns { sum += (outline[row, column] * seen[row + up, column + right]).sum() } }
                fits[(up + reach) * wide + right + reach] = sum / (wanted * size(seen, up, right))
            }
        }
        let best = fits.indices.max { fits[$0] < fits[$1] }!, row = best / wide, column = best % wide
        let other = fits.indices.filter { max(abs($0 / wide - row), abs($0 % wide - column)) > 6 }.map { fits[$0] }.max() ?? 0
        // At the very edge the best may be further out still.
        guard fits[best] > 0.2, fits[best] - other > 0.03, (1..<wide - 1).contains(row), (1..<wide - 1).contains(column) else { return nil }
        func between(_ before: Float, _ after: Float) -> Double {
            let bend = before + after - 2 * fits[best]
            return bend < 0 ? Double(0.5 * (before - after) / bend) : 0
        }
        return SIMD2(Double(column - reach) + between(fits[best - 1], fits[best + 1]), Double(row - reach) + between(fits[best - wide], fits[best + wide]))
    }

    /// Cells that touch, together.
    private static func groups(_ wanted: [Bool], _ side: Int) -> [[Int]] {
        var isLeft = wanted, groups: [[Int]] = []
        for start in wanted.indices where isLeft[start] {
            var group = [start], next = 0
            isLeft[start] = false
            while next < group.count {
                for k in around(group[next], 1, side) where isLeft[k] {
                    isLeft[k] = false
                    group.append(k)
                }
                next += 1
            }
            groups.append(group)
        }
        return groups
    }

    /// Which way the edges in a picture run, and how strong they are.
    private struct Edges {
        let side: Int
        /// At twice their angle, so that light to dark and dark to light are the same edge.
        private(set) var values: [SIMD2<Float>]

        init(side: Int, _ value: (Int, Int) -> Float) {
            self.side = side
            let weights: [Float] = (-3...3).map { exp(-Float($0 * $0) / 2) }, total = weights.reduce(0, +)
            func smoothed(_ values: [Float], _ step: (Int, Int)) -> [Float] {
                values.indices.map { k in
                    let row = k / side, column = k % side
                    return (-3...3).reduce(Float(0)) { sum, i in
                        sum + weights[i + 3] * values[min(max(row + i * step.0, 0), side - 1) * side + min(max(column + i * step.1, 0), side - 1)]
                    } / total
                }
            }
            let smooth = smoothed(smoothed((0..<side * side).map { value($0 / side, $0 % side) }, (0, 1)), (1, 0))
            values = smooth.indices.map { k in
                let row = k / side, column = k % side
                let right = smooth[row * side + min(column + 1, side - 1)] - smooth[row * side + max(column - 1, 0)]
                let up = smooth[min(row + 1, side - 1) * side + column] - smooth[max(row - 1, 0) * side + column]
                let size = (right * right + up * up).squareRoot()
                return size > 1e-6 ? SIMD2(right * right - up * up, 2 * right * up) / size : .zero
            }
        }

        subscript(row: Int, column: Int) -> SIMD2<Float> { values[row * side + column] }

        private static func size(_ v: SIMD2<Float>) -> Float { (v * v).sum().squareRoot() }

        /// Makes strong edges and middling ones nearly alike. What is middling is taken from where `outline` has edges.
        mutating func level(like outline: Edges) {
            let near = values.indices.filter { outline.values[$0] != .zero }.map { Self.size(values[$0]) }.sorted()
            guard !near.isEmpty else { return }
            let half = max(near[near.count / 2] * 0.5, 1e-3)
            values = values.map { $0 / (Self.size($0) + half) }
        }
    }
}

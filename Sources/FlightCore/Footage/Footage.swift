import Foundation

/// What came back from a flight, held against the plan by where the drone was. Clips and photos say so themselves, so the
/// drone's clock and the files' names don't matter.
public struct Footage: Sendable {
    public let course: Course
    /// In the order they were taken.
    public let files: [File]
    public let isVideo: Bool
    public let gaps: [Gap]
    /// The photos taken on the route, in order. Empty for video, whose images depend on how many are wanted.
    private let photos: [Shot]

    public struct File: Sendable {
        public enum Fit: Sendable, Equatable {
            /// Taken on this plan's route, and the legs it shows. None for a photo from between them.
            case used(legs: [Int])
            /// Shows what better files already do, so nothing comes from it.
            case spare
            case otherFlight
            case noPosition
        }

        public let url: URL
        public let isVideo: Bool
        public let taken: Date?
        public let fit: Fit
        /// Where a clip was while on the route, about five times a second.
        fileprivate var track: [Fix] = []
    }

    /// One image, or one that should have been there.
    public struct Shot: Sendable, Equatable {
        /// Metres along the course.
        public let along: Double
        /// When the plan has the drone there, in seconds.
        public let seconds: Double
        public let leg: Int?
        /// Its place in `files`.
        public let file: Int
        /// Seconds into the clip. Nil for a photo.
        public let at: Double?
        /// Where the drone says it was, in metres from take-off.
        public let point: Point
        public let up: Double
    }

    /// Part of a leg with no images.
    public struct Gap: Sendable, Equatable {
        public let leg: Int
        public let along: ClosedRange<Double>
        /// How many photos are missing. Nil for video.
        public let photos: Int?
        /// Where the mission should have taken them.
        public let places: [Double]
    }

    fileprivate struct Fix {
        let at: Double
        /// Nil away from the route.
        let along: Double?
        let point: Point
        let up: Double
        let tilt: Double?
    }

    /// Furthest from the route that still counts as on it, in metres. A Mini 5 Pro stayed within 30 cm.
    private static let near = 3.0
    /// Longest a clip can be away from the route without it being a gap, in seconds.
    private static let pause = 1.5

    /// What the files say, before any of it is held against a course.
    private struct Card {
        var clips: [(clip: Clip, positions: [Clip.Position])] = [], photos: [Photo] = [], unplaced: [File] = []
        /// Every fifth of a second, for the clips that turned out to be part of a course.
        var fine: [Int: [Clip.Position]] = [:]
    }

    /// Holds files against a plan, the way it was flown when they were taken. `progress` goes from 0 to 1. Throws only when cancelled.
    public init(_ urls: [URL], of plan: FlightPlan, _ mission: Mission, over ground: ElevationGrid, progress: @Sendable (Double) -> Void = { _ in }) async throws {
        var card = Card()
        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            let isVideo = Self.videos.contains(url.pathExtension.lowercased())
            if isVideo, let clip = Clip(url), let positions = try? clip.positions(every: 1), !positions.isEmpty {
                card.clips.append((clip, positions))
            } else if !isVideo, let photo = Photo(url) { card.photos.append(photo) } else {
                card.unplaced.append(File(url: url, isVideo: isVideo, taken: nil, fit: .noPosition))
            }
            progress(Double(index + 1) / Double(urls.count))
        }
        card.clips.sort { $0.clip.started < $1.clip.started }
        card.photos.sort { ($0.taken, $0.url.lastPathComponent) < ($1.taken, $1.url.lastPathComponent) }
        // Nothing it doesn't show counts as missing unless something else from the same flights is there.
        var best: (footage: Footage, images: Int)?
        for flown in Planner.flown(plan, mission, over: ground) {
            let footage = try Footage(&card, on: Course(plan, flown, over: ground)), images = footage.shots().count
            if images > best?.images ?? -1 { best = (footage, images) }
        }
        // With nothing from this plan, it is held against all of it as it is now.
        self = if let best, best.images > 0 { best.footage } else { try Footage(&card, on: Course(plan, mission, over: ground)) }
    }

    private init(_ card: inout Card, on course: Course) throws {
        var clips = card.clips.map { (clip: $0.clip, coarse: Self.fixes($0.positions, course), flights: ClosedRange<Int>?.none) }
        let photos = card.photos, unplaced = card.unplaced
        var flown: Set<Int> = []
        for index in clips.indices {
            try Task.checkCancellation()
            var trace = clips[index].coarse
            guard let (flight, found) = Self.flight(of: trace, on: course, among: course.flights.indices, after: flown, where: { Self.isFlown($0, $1, on: course) }) else { continue }
            var flights = flight...flight
            trace = found
            // The drone may have flown as one what the plan now has as more, if it was changed from Timed to Photos since. Then it went from
            // the end of one straight to the start of the next. A trip there or home can pass over other flights' lines.
            while let last = trace.lastIndex(where: { $0.along != nil }), last + 1 < trace.count, course.ends(flights.upperBound, at: trace[last].along!),
                  let (next, rest) = Self.flight(of: Array(trace[(last + 1)...]), on: course, among: flights.upperBound + 1..<course.flights.count, after: flown, where: { Self.isFlown($0, $1, on: course) }),
                  course.starts(next, at: rest.first { $0.along != nil }!.along!) {
                trace.replaceSubrange((last + 1)..., with: rest)
                flights = flights.lowerBound...next
            }
            while let first = trace.firstIndex(where: { $0.along != nil }), first > 0, course.starts(flights.lowerBound, at: trace[first].along!),
                  let (before, rest) = Self.flight(of: Array(trace[..<first]), on: course, among: 0..<flights.lowerBound, after: flown, where: { Self.isFlown($0, $1, on: course) }),
                  course.ends(before, at: rest.last { $0.along != nil }!.along!) {
                trace.replaceSubrange(..<first, with: rest)
                flights = before...flights.upperBound
            }
            (clips[index].flights, clips[index].coarse) = (flights, trace)
            flown.formUnion(flights)
        }

        // Every fifth of a second for the clips that are part of this, which are big files on a slow card.
        var tracks: [Int: [Fix]] = [:]
        for index in clips.indices {
            guard let flights = clips[index].flights, let positions = card.fine[index] ?? (try? clips[index].clip.positions(every: 0.2)) else { continue }
            card.fine[index] = positions
            let nodes = course.nodes[course.flights[flights.lowerBound].lowerBound..<course.flights[flights.upperBound].upperBound]
            tracks[index] = Self.refine(Self.fixes(positions, course), from: clips[index].coarse, along: nodes)
        }
        // The ones that show the most first, then any that add to them.
        var covered: [ClosedRange<Double>] = [], used: Set<Int> = []
        for (index, runs) in tracks.mapValues(Self.runs).sorted(by: { Self.length($0.value) > Self.length($1.value) }) {
            let new = runs.reduce(0) { $0 + Self.uncovered($1, by: covered).reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
            guard new > Self.length(runs) / 4 else { continue }
            used.insert(index)
            covered = Self.joined(covered + runs)
        }
        var files = clips.indices.map { index in
            let clip = clips[index]
            guard clip.flights != nil else { return File(url: clip.clip.url, isVideo: true, taken: clip.clip.started, fit: .otherFlight) }
            guard used.contains(index), let track = tracks[index] else { return File(url: clip.clip.url, isVideo: true, taken: clip.clip.started, fit: .spare) }
            let runs = Self.runs(track)
            // Touching the end of a leg on the way to the next is not showing it.
            let legs = course.legs.indices.filter { leg in
                let range = course.legs[leg].along
                return runs.contains { min($0.upperBound, range.upperBound) - max($0.lowerBound, range.lowerBound) > min(2, course.legs[leg].length / 4) }
            }
            return File(url: clip.clip.url, isVideo: true, taken: clip.clip.started, fit: .used(legs: legs),
                        track: track.filter { $0.along != nil })
        }

        let (shots, fits) = Self.place(photos, on: course)
        let count = files.count
        files += zip(photos, fits).map { File(url: $0.url, isVideo: false, taken: $0.taken, fit: $1) } + unplaced
        let taken = shots.map { Shot(along: $0.along, seconds: $0.seconds, leg: $0.leg, file: $0.file + count, at: nil, point: $0.point, up: $0.up) }

        // A plan can be flown for photos and again for video. Whichever shows more of it.
        let whole = course.legs.reduce(0) { $0 + $1.length }, planned = course.legs.reduce(0) { $0 + $1.photos }
        let filmed = course.legs.reduce(0) { total, leg in total + leg.length - Self.uncovered(leg.along, by: covered).reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
        isVideo = taken.isEmpty || filmed / max(whole, 1) > Double(taken.count) / Double(max(planned, 1))
        gaps = isVideo ? Self.gaps(in: course, filmed: covered) : Self.gaps(in: course, taken)
        self.course = course
        self.photos = isVideo ? [] : taken
        self.files = files
    }

    private static let videos: Set<String> = ["mp4", "mov"], images: Set<String> = ["jpg", "jpeg"]

    /// Every clip and photo among some files and folders, and in folders inside those.
    public static func files(in places: [URL]) -> [URL] {
        places.flatMap { place -> [URL] in
            guard (try? place.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [place] }
            let inside = FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            return (inside?.allObjects as? [URL] ?? []).sorted { $0.path < $1.path }
        }
        .filter { videos.union(images).contains($0.pathExtension.lowercased()) }
    }

    /// Whether anything here is from this plan.
    public var isEmpty: Bool { isVideo ? !files.contains { !$0.track.isEmpty } : photos.isEmpty }

    /// When the first of it was taken.
    public var flown: Date? { files.filter { if case .used = $0.fit { $0.isVideo == isVideo } else { false } }.compactMap(\.taken).min() }

    // MARK: Images

    /// The images to export: every photo, or video frames spread evenly along each leg. By distance, because the drone waits
    /// between rings and slows for corners. `share` is how many frames, against the plan's own number.
    public func shots(_ share: Double = 1) -> [Shot] {
        guard isVideo else { return photos }
        return course.legs.indices.flatMap { index in
            let leg = course.legs[index], count = frames(on: index, share)
            return (0..<count).compactMap { shot(at: leg.along.lowerBound + (Double($0) + 0.5) / Double(count) * leg.length) }
        }
    }

    public func frames(on leg: Int, _ share: Double) -> Int { max(1, Int((Double(course.legs[leg].frames) * share).rounded())) }

    /// What was filmed this far along the course, or the nearest photo.
    public func shot(at along: Double) -> Shot? {
        guard isVideo else {
            return photos.min { abs($0.along - along) < abs($1.along - along) }
        }
        for (index, file) in files.enumerated() {
            let track = file.track
            var low = 0, high = track.count
            while low < high {
                let middle = (low + high) / 2
                if track[middle].along! < along { low = middle + 1 } else { high = middle }
            }
            guard low < track.count, track[low].along == along || low > 0 && track[low].at - track[low - 1].at <= Self.pause else { continue }
            let b = track[low], a = track[max(low - 1, 0)], way = b.along! - a.along!, node = course.node(at: along)
            let t = way > 0 ? (along - a.along!) / way : 1
            return Shot(along: along, seconds: node.seconds, leg: node.leg, file: index, at: a.at + (b.at - a.at) * t,
                        point: a.point + (b.point - a.point) * t, up: a.up + (b.up - a.up) * t)
        }
        return nil
    }

    /// The first of a leg that was filmed, or the first photo on it.
    public func first(of leg: Int) -> Shot? {
        let range = course.legs[leg].along
        guard isVideo else { return photos.first { $0.leg == leg } }
        return files.compactMap { $0.track.first { range.contains($0.along!) }?.along }.min().flatMap(shot(at:))
    }

    /// The clips that show a leg, and from when to when in each.
    public func clips(of leg: Int) -> [(file: Int, from: Double, to: Double)] {
        let range = course.legs[leg].along
        return files.indices.compactMap { index in
            guard case .used(let legs) = files[index].fit, legs.contains(leg) else { return nil }
            let track = files[index].track.filter { range.contains($0.along!) }
            guard let first = track.first, let last = track.last else { return nil }
            // The drone waits at some ends, which shows nothing new.
            return (index, track.last { $0.along! <= first.along! + 0.5 }!.at, track.first { $0.along! >= last.along! - 0.5 }!.at)
        }
    }

    // MARK: Following the route

    private static func fixes(_ positions: [Clip.Position], _ course: Course) -> [Fix] {
        positions.map { Fix(at: $0.at, along: nil, point: course.frame.point($0.place), up: $0.up, tilt: $0.tilt) }
    }

    /// The flight that something was taken on. Rows that look different ways can share their places, and be on different flights. Then the
    /// camera's tilt tells them apart, or else it is the next one the pilot hasn't flown yet.
    private static func flight(of seen: [Fix], on course: Course, among flights: Range<Int>, after flown: Set<Int>,
                               where isFlown: (_ flight: Int, _ trace: [Fix]) -> Bool) -> (Int, [Fix])? {
        let found = flights.map { ($0, follow(seen, along: course.nodes[course.flights[$0]])) }.filter { isFlown($0.0, $0.1) }
        /// How much of it is on the route, and how far out the tilt is there.
        let fits = found.map { _, trace in
            let on = trace.filter { $0.along != nil }, tilts = on.compactMap { fix in fix.tilt.map { abs($0 - course.node(at: fix.along!).tilt) } }
            return (count: on.count, tilt: tilts.isEmpty ? 0 : tilts.reduce(0, +) / Double(tilts.count))
        }
        guard let most = fits.map(\.count).max() else { return nil }
        let close = found.indices.filter { fits[$0].count * 10 >= most * 9 }, least = close.map { fits[$0].tilt }.min()!
        let same = close.filter { fits[$0].tilt <= least + 3 }
        return found[same.first { !flown.contains(found[$0].0) } ?? same[0]]
    }

    /// Finds the way through the route that stays closest to what was seen without ever going back. Rings can be 2 m apart and rows
    /// can lie on top of each other, so the nearest place on the route isn't always the right one.
    private static func follow(_ seen: [Fix], along nodes: ArraySlice<Course.Node>) -> [Fix] {
        guard !seen.isEmpty, !nodes.isEmpty else { return [] }
        let nodes = Array(nodes), far = 10.0
        func isClose(_ fix: Fix) -> Bool { nodes.contains { abs($0.up - fix.up) <= near && $0.point.distance(to: fix.point) <= near } }
        // Most clips on a card are from somewhere else.
        guard stride(from: 0, to: seen.count, by: max(1, seen.count / 200)).contains(where: { isClose(seen[$0]) }) else { return seen }

        var cost = [Double](repeating: 0, count: nodes.count), from: [[Int32]] = []
        for (index, fix) in seen.enumerated() {
            // DJI's drones top out around 25 m/s. Nodes are never more than a metre apart along a leg.
            let reach = index == 0 ? 0 : Int(min((fix.at - seen[index - 1].at) * 25, 1e6)) + 2
            var best = [Double](repeating: 0, count: nodes.count), origin = [Int32](repeating: 0, count: nodes.count)
            /// Places the drone could have come from, the cheapest first. The latest wins a tie, so nothing moves without a reason.
            var queue: [Int] = [], head = 0
            for j in nodes.indices {
                while queue.count > head, cost[queue[queue.count - 1]] >= cost[j] { queue.removeLast() }
                queue.append(j)
                while queue[head] < j - reach { head += 1 }
                let off = min(hypot(nodes[j].point.distance(to: fix.point), nodes[j].up - fix.up), far)
                // Ten degrees counts for a metre, as far as 3 m.
                let turned = fix.tilt.map { min(abs($0 - nodes[j].tilt) / 10, 3) } ?? 0
                best[j] = (index == 0 ? 0 : cost[queue[head]]) + off * off + turned * turned
                origin[j] = Int32(queue[head])
            }
            cost = best
            from.append(origin)
        }
        var place = cost.indices.min { cost[$0] < cost[$1] }!, result: [Fix] = []
        for index in seen.indices.reversed() {
            result.append(fit(seen[index], to: nodes, in: place...place))
            if index > 0 { place = Int(from[index][place]) }
        }
        return result.reversed()
    }

    /// The nearest place on the route among a few nodes and the ways to their neighbours.
    private static func fit(_ fix: Fix, to nodes: [Course.Node], in range: ClosedRange<Int>) -> Fix {
        var best = (off: Double.infinity, along: 0.0)
        for j in max(range.lowerBound, 1)...max(min(range.upperBound + 1, nodes.count - 1), 1) where nodes.count > 1 {
            let a = nodes[j - 1], b = nodes[j], way = b.point - a.point, rise = b.up - a.up
            let square = way.x * way.x + way.y * way.y + rise * rise, to = fix.point - a.point
            let t = square > 0 ? min(max((to.x * way.x + to.y * way.y + (fix.up - a.up) * rise) / square, 0), 1) : 0
            let off = hypot((a.point + way * t).distance(to: fix.point), a.up + rise * t - fix.up)
            if off < best.off { best = (off, a.along + (b.along - a.along) * t) }
        }
        return Fix(at: fix.at, along: best.off <= near ? best.along : nil, point: fix.point, up: fix.up, tilt: fix.tilt)
    }

    /// Fits every position between the coarse ones that `follow` has placed.
    private static func refine(_ fine: [Fix], from coarse: [Fix], along nodes: ArraySlice<Course.Node>) -> [Fix] {
        let nodes = Array(nodes)
        func index(_ along: Double) -> Int { nodes.firstIndex { $0.along >= along } ?? nodes.count - 1 }
        let places = coarse.map { $0.along.map(index) }
        var next = 0, last = -Double.infinity
        return fine.map { fix in
            while next < coarse.count, coarse[next].at < fix.at { next += 1 }
            let before = next > 0 ? places[next - 1] : nil, after = next < coarse.count ? places[next] : nil
            guard let low = before ?? after, let high = after ?? before else { return fix }
            let fitted = fit(fix, to: nodes, in: max(low - 2, 0)...max(high + 1, low))
            // Hovering drifts a little, but the course only goes forward.
            guard let along = fitted.along else { return fix }
            last = max(last, along)
            return Fix(at: fix.at, along: last, point: fix.point, up: fix.up, tilt: fix.tilt)
        }
    }

    /// Unbroken stretches of the course that were followed.
    private static func runs(_ track: [Fix]) -> [ClosedRange<Double>] {
        var runs: [ClosedRange<Double>] = [], open: ClosedRange<Double>?, seen = 0.0
        for fix in track {
            guard let along = fix.along else { continue }
            if let last = open, fix.at - seen <= pause { open = last.lowerBound...max(along, last.upperBound) } else {
                if let open { runs.append(open) }
                open = along...along
            }
            seen = fix.at
        }
        return runs + (open.map { [$0] } ?? [])
    }

    /// Whether a clip was filmed on this flight, not just near it.
    private static func isFlown(_ flight: Int, _ track: [Fix], on course: Course) -> Bool {
        let longest = runs(track).map { $0.upperBound - $0.lowerBound }.max() ?? 0, nodes = course.flights[flight]
        // A flight past one wall can be shorter than that.
        let enough = min(30, (course.nodes[nodes.upperBound - 1].along - course.nodes[nodes.lowerBound].along) * 0.75)
        return longest >= max(enough, 5) || longest >= 5 && track.count(where: { $0.along != nil }) * 2 >= track.count
    }

    private static func length(_ track: [Fix]) -> Double { length(runs(track)) }
    private static func length(_ runs: [ClosedRange<Double>]) -> Double { runs.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

    private static func joined(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        ranges.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { joined, range in
            if let last = joined.last, range.lowerBound <= last.upperBound {
                joined[joined.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else { joined.append(range) }
        }
    }

    /// The parts of a range that none of the others touch.
    private static func uncovered(_ range: ClosedRange<Double>, by covered: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var left: [ClosedRange<Double>] = [], at = range.lowerBound
        for other in covered where other.upperBound > at && other.lowerBound < range.upperBound {
            if other.lowerBound > at { left.append(at...other.lowerBound) }
            at = other.upperBound
        }
        if at < range.upperBound { left.append(at...range.upperBound) }
        return left
    }

    // MARK: Photos

    /// Finds the flight each run of photos is from. Two runs of the same flight are both used only when the second adds to the first, as
    /// it does after a battery swap part way.
    private static func place(_ photos: [Photo], on course: Course) -> (shots: [Shot], fits: [File.Fit]) {
        var fits = [File.Fit](repeating: .otherFlight, count: photos.count), shots: [Shot] = []
        var found: [(flight: Int, placed: [(photo: Int, along: Double)])] = [], flown: Set<Int> = []
        // Five minutes is longer than the way from any photo to the next.
        var runs = photos.indices.reduce(into: [[Int]]()) { runs, index in
            if index > 0, photos[index].taken.timeIntervalSince(photos[index - 1].taken) < 300 { runs[runs.count - 1].append(index) } else { runs.append([index]) }
        }
        while !runs.isEmpty {
            let run = runs.removeFirst(), start = photos[run[0]].taken
            let seen = run.map { Fix(at: photos[$0].taken.timeIntervalSince(start), along: nil, point: course.frame.point(photos[$0].place), up: photos[$0].up, tilt: photos[$0].tilt) }
            guard let (flight, trace) = flight(of: seen, on: course, among: course.flights.indices, after: flown, where: { $1.count { $0.along != nil } >= min(3, course.legs.map(\.photos).max() ?? 3) }) else { continue }
            let placed = trace.indices.compactMap { index in trace[index].along.map { (photo: run[index], along: $0) } }
            found.append((flight, placed))
            flown.insert(flight)
            // Two flights can follow each other closely, so what is left may be from the next one.
            let left = trace.indices.filter { trace[$0].along == nil }.map { run[$0] }
            if !left.isEmpty { runs.insert(left, at: 0) }
        }
        found.sort { $0.placed.count > $1.placed.count }
        var used: [Int: [Double]] = [:]
        for (flight, placed) in found {
            let there = used[flight] ?? []
            let gap = course.legs.filter { $0.flight == flight }.map { $0.length / Double(max($0.photos, 1)) }.min() ?? 1
            let new = placed.count { photo in !there.contains { abs($0 - photo.along) < gap / 2 } }
            for (photo, _) in placed { fits[photo] = .spare }
            guard new * 2 > placed.count else { continue }
            used[flight] = there + placed.map(\.along)
            for (photo, along) in placed {
                let leg = leg(near: along, in: course, on: flight), taken = photos[photo]
                fits[photo] = .used(legs: leg.map { [$0] } ?? [])
                shots.append(Shot(along: along, seconds: course.node(at: along).seconds, leg: leg, file: photo, at: nil,
                                  point: course.frame.point(taken.place), up: taken.up))
            }
        }
        return (shots.sorted { $0.along < $1.along }, fits)
    }

    /// A photo comes a moment after its waypoint, so the last on a ring or row can be on the way to the next one.
    private static func leg(near along: Double, in course: Course, on flight: Int) -> Int? {
        func find(_ late: (Course.Leg) -> Double) -> Int? {
            course.legs.lastIndex { $0.flight == flight && along >= $0.along.lowerBound && along <= $0.along.upperBound + late($0) }
        }
        return find { _ in 0 } ?? find { max(3, $0.length / Double(max($0.photos, 1)) / 2) }
    }

    private static func gaps(in course: Course, _ shots: [Shot]) -> [Gap] {
        course.legs.enumerated().flatMap { index, leg -> [Gap] in
            let taken = shots.filter { $0.leg == index }.map(\.along)
            guard leg.photos > 0 else { return [] }
            guard !taken.isEmpty else { return [Gap(leg: index, along: leg.along, photos: leg.photos, places: leg.planned)] }
            let spacing = leg.length / Double(leg.photos)
            guard !leg.planned.isEmpty else {
                // The timer goes off where it likes, so a gap is a longer way between two photos than there should be.
                let ends = [leg.along.lowerBound - spacing / 2] + taken + [leg.along.upperBound + spacing / 2]
                return zip(ends, ends.dropFirst()).compactMap { a, b in
                    let missing = Int(((b - a) / spacing).rounded()) - 1
                    return missing > 0 ? Gap(leg: index, along: max(a, leg.along.lowerBound)...min(b, leg.along.upperBound), photos: missing, places: []) : nil
                }
            }
            // Photos can come a little late and each look like the next one, but they are all there.
            guard taken.count < leg.planned.count else { return [] }
            let had = Set(taken.map { along in leg.planned.indices.min { abs(leg.planned[$0] - along) < abs(leg.planned[$1] - along) }! })
            var runs: [ClosedRange<Int>] = []
            for lost in leg.planned.indices where !had.contains(lost) {
                if let last = runs.last, last.upperBound == lost - 1 { runs[runs.count - 1] = last.lowerBound...lost } else { runs.append(lost...lost) }
            }
            return runs.map { run in
                let from = max(leg.planned[run.lowerBound] - spacing / 2, leg.along.lowerBound)
                return Gap(leg: index, along: from...max(from, min(leg.planned[run.upperBound] + spacing / 2, leg.along.upperBound)), photos: run.count,
                           places: Array(leg.planned[run]))
            }
        }
    }

    private static func gaps(in course: Course, filmed: [ClosedRange<Double>]) -> [Gap] {
        course.legs.enumerated().flatMap { index, leg in
            uncovered(leg.along, by: filmed)
                .filter { $0.upperBound - $0.lowerBound > max(1.5 * leg.length / Double(leg.frames), 1) }
                .map { Gap(leg: index, along: $0, photos: nil, places: []) }
        }
    }
}

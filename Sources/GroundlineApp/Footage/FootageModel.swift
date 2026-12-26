import AppKit
import AVFoundation
import FlightCore
import Observation

/// One plan's footage: finding where it belongs, looking through it, and exporting it.
@MainActor @Observable
final class FootageModel {
    enum Step {
        case reading(Double)
        case looking
        case saving(Int)
        case saved(FootageExport)
    }

    let plan: FlightPlan
    let mission: Mission
    /// The plan as it was flown, once there is footage to tell.
    private(set) var course: Course
    let ground: ElevationGrid

    private(set) var step = Step.reading(0)
    private(set) var footage: Footage?
    /// What Export saves.
    private(set) var shots: [Footage.Shot] = []
    private(set) var problem: String?
    /// The clip's frame or the photo at the playhead, and what it is of.
    private(set) var picture: CGImage?
    private(set) var isPlaying = false

    /// The playhead, in seconds after the first ring, row or line starts, as planned.
    var time = 0.0 { didSet { loadPicture() } }
    /// How many frames to take from video, against the number the plan would.
    var share = 1.0 { didSet { shots = footage?.shots(share) ?? [] } }

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var player: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var assets: [Int: AVURLAsset] = [:]

    init(_ plan: FlightPlan, _ mission: Mission, over ground: ElevationGrid) {
        (self.plan, self.mission, self.ground) = (plan, mission, ground)
        course = Course(plan, mission, over: ground)
    }

    var length: Double { course.nodes.last?.seconds ?? 1 }
    var node: Course.Node { course.node(after: time) }
    /// What was taken at the playhead, or the photo nearest to it.
    var shot: Footage.Shot? { footage?.shot(at: node.along) }
    var isMissing: Bool {
        guard let footage else { return false }
        return footage.isVideo ? shot == nil : footage.gaps.contains { $0.along.contains(node.along) }
    }
    var noun: String { footage?.isVideo == false ? "photo" : "frame" }

    // MARK: Adding

    /// Asks for a card, a folder or files. Starts at the drone's card when there is one in the Mac.
    static func choose() async -> [URL] {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.allowsMultipleSelection) = (true, true, true)
        panel.allowedContentTypes = [.movie, .jpeg]
        panel.prompt = "Add"
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? []
        if let card = volumes.map({ $0.appending(path: "DCIM") }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) { panel.directoryURL = card }
        return await panel.begin() == .OK ? panel.urls : []
    }

    func add(_ places: [URL]) {
        stop()
        (footage, shots, picture, problem, assets) = (nil, [], nil, nil, [:])
        step = .reading(0)
        work?.cancel()
        work = Task {
            do {
                let found = try await Footage(Footage.files(in: places), of: plan, mission, over: ground) { done in
                    Task { @MainActor in if case .reading(let last) = self.step, done > last { self.step = .reading(done) } }
                }
                try Task.checkCancellation()
                (footage, course) = (found, found.course)
                shots = found.shots(share)
                step = .looking
                time = shots.first?.seconds ?? 0
                try? FlightRecord(found, of: plan, kind: plan.mode.rawValue, lens: mission.camera.lens)?.save()
            } catch {}
        }
    }

    // MARK: Looking

    func play() {
        guard !isPlaying else { return }
        isPlaying = true
        let start = time > length * 0.99 ? 0 : time, began = ContinuousClock.now
        player = Task {
            // The whole of it in 20 seconds.
            while !Task.isCancelled, time < length {
                let gone = began.duration(to: .now) / .seconds(1)
                time = min(length, start + gone * length / 20)
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { isPlaying = false }
        }
    }

    func stop() {
        player?.cancel()
        isPlaying = false
    }

    func seek(_ time: Double) {
        stop()
        self.time = min(max(time, 0), length)
    }

    /// Loads the newest one asked for, and skips any that went by in the meantime.
    private func loadPicture() {
        guard loading == nil else { return }
        loading = Task {
            var last: Footage.Shot?
            while let shot, shot != last, let footage {
                let url = footage.files[shot.file].url
                if let at = shot.at {
                    let asset = assets[shot.file] ?? AVURLAsset(url: url)
                    assets[shot.file] = asset
                    if let image = await Self.frame(of: asset, at: at) { picture = image }
                } else if let image = await Self.thumbnail(url) { picture = image }
                last = shot
            }
            loading = nil
        }
    }

    private nonisolated static func frame(of asset: AVURLAsset, at seconds: Double) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset), near = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (near, near)
        return try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 90_000)).image
    }

    private nonisolated static func thumbnail(_ url: URL) async -> CGImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 720] as [CFString: Any]
        return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
    }

    // MARK: Exporting

    func export() {
        guard let footage else { return }
        stop()
        problem = nil
        step = .saving(0)
        let shots = shots, name = plan.name, lens = mission.camera.lens
        work = Task {
            do {
                let export = try await FootageExport.save(footage, shots, as: name, lens: lens, in: .moviesDirectory) { done in
                    Task { @MainActor in if case .saving(let last) = self.step, done > last { self.step = .saving(done) } }
                }
                step = .saved(export)
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
                step = .looking
            }
        }
    }

    func back() {
        if case .saving = step { work?.cancel() } else { step = .looking }
    }

    func close() {
        stop()
        work?.cancel()
    }
}

// MARK: What it says

extension FootageModel {
    struct Row: Identifiable {
        let id: Int
        let title: String
        let note: String
        let isUsed: Bool
    }

    /// Every file, or a count of them once there are too many to read.
    var rows: [Row] {
        guard let footage else { return [] }
        var rows: [(String, String, Bool)] = []
        if footage.isVideo {
            for file in footage.files { if case .used(let legs) = file.fit, file.isVideo { rows.append((file.url.lastPathComponent, names(of: legs).capitalizedFirst, true)) } }
        } else {
            for flight in course.mission.flights.indices {
                let legs = course.legs.indices.filter { course.legs[$0].flight == flight }
                let taken = footage.shots().count { $0.leg.map(legs.contains) == true }, planned = legs.reduce(0) { $0 + course.legs[$1].photos }
                let title = course.mission.label(of: flight).map { "\($0), \(names(of: legs))" } ?? names(of: legs).capitalizedFirst
                rows.append((title, taken < planned ? "\(taken) of \(planned)" : count(taken, "photo"), true))
            }
        }
        func others(_ note: String, _ isOther: (Footage.File) -> Bool) {
            for isVideo in [true, false] {
                let files = footage.files.filter { $0.isVideo == isVideo && isOther($0) }
                if files.count > 2 { rows.append((count(files.count, isVideo ? "clip" : "photo"), note, false)) } else {
                    rows += files.map { ($0.url.lastPathComponent, note, false) }
                }
            }
        }
        // Clips of a flight that has better photos, or the other way round.
        others("Already covered") { if case .used = $0.fit { $0.isVideo != footage.isVideo } else { $0.fit == .spare } }
        others("Another flight") { $0.fit == .otherFlight }
        others("No position") { $0.fit == .noPosition }
        return rows.enumerated().map { Row(id: $0.offset, title: $0.element.0, note: $0.element.1, isUsed: $0.element.2) }
    }

    /// "rings 1 to 5".
    private func names(of legs: [Int]) -> String {
        guard course.noun != "route", !legs.isEmpty else { return course.noun == "route" ? "route" : "between \(course.noun)s" }
        let numbers = Set(legs.filter { course.legs[$0].closeUp == nil }.map { course.legs[$0].number }).sorted()
        // A pass split over two flights is still one.
        var closeUps: [String] = []
        for name in legs.filter({ course.legs[$0].closeUp != nil }).map({ course.name(of: $0).lowercased() }) where !closeUps.contains(name) { closeUps.append(name) }
        let rings = numbers.isEmpty ? [] : [numbered(numbers)]
        return (rings + closeUps).formatted(.list(type: .and))
    }

    private func numbered(_ numbers: [Int]) -> String {
        guard numbers.count > 1 else { return "\(course.noun) \(numbers[0])" }
        var runs: [ClosedRange<Int>] = []
        for number in numbers {
            if let last = runs.last, last.upperBound == number - 1 { runs[runs.count - 1] = last.lowerBound...number } else { runs.append(number...number) }
        }
        let parts = runs.flatMap { $0.count > 2 ? ["\($0.lowerBound) to \($0.upperBound)"] : $0.map(String.init) }
        return "\(course.noun)s \(parts.formatted(.list(type: .and)))"
    }

    /// What would leave a hole in a splat or a model.
    var warning: String? {
        guard let footage, !footage.isEmpty else { return nil }
        let texts = [footage.isVideo ? filmGap(footage) : photoGap(footage), footage.isVideo ? spread : nil].compactMap(\.self)
        return texts.isEmpty ? nil : texts.joined(separator: " ")
    }

    private func filmGap(_ footage: Footage) -> String? {
        let gaps = footage.gaps, whole = gaps.filter { $0.along == course.legs[$0.leg].along }.map(\.leg)
        guard let worst = gaps.filter({ !whole.contains($0.leg) }).max(by: { part($0) < part($1) }) else {
            return whole.isEmpty ? nil : "\(names(of: whole).capitalizedFirst) \(isMany(whole) ? "aren’t" : "isn’t") in the video."
        }
        let leg = course.legs[worst.leg], name = spoken(worst.leg), missing = "\(amount(part(worst))) of \(noun(worst.leg)) \(isMany([worst.leg]) ? "are" : "is") missing"
        let isStart = worst.along.lowerBound == leg.along.lowerBound, isEnd = worst.along.upperBound == leg.along.upperBound
        // Everything before a late start is missing too, and everything after an early end.
        let isLate = isStart && !footage.clips(of: worst.leg).isEmpty && footage.clips(of: worst.leg).contains { $0.from < 1 }
        var text = if isLate { "The video starts partway \(way) \(name), so \(missing)." } else if isEnd { "The video stops partway \(way) \(name), so \(missing)." } else { "\(missing.capitalizedFirst.replacingOccurrences(of: noun(worst.leg), with: name))." }
        if !whole.isEmpty { text += " \(names(of: whole).capitalizedFirst) \(isMany(whole) ? "aren’t" : "isn’t") in it at all." }
        return text
    }

    private func photoGap(_ footage: Footage) -> String? {
        let gaps = footage.gaps
        guard let worst = gaps.max(by: { $0.photos! < $1.photos! }), let photos = worst.photos else { return nil }
        let all = gaps.reduce(0) { $0 + $1.photos! }, name = spoken(worst.leg), it = isMany([worst.leg]) ? "them" : "it"
        if photos == course.legs[worst.leg].photos, gaps.count > 1 || photos > 1 {
            let whole = gaps.filter { $0.photos == course.legs[$0.leg].photos }.map(\.leg)
            let rest = all - whole.reduce(0) { $0 + course.legs[$1].photos }
            return "\(names(of: whole).capitalizedFirst) \(isMany(whole) ? "have" : "has") no photos." + (rest > 0 ? " \(count(rest, "more photo")) \(rest == 1 ? "is" : "are") missing." : "")
        }
        if photos == 1 { return "\(count(all, "photo")) \(all == 1 ? "is" : "are") missing\(all == 1 ? " on \(name)" : ", all apart from each other")." }
        let size = worst.along.upperBound - worst.along.lowerBound, leg = course.legs[worst.leg]
        let about = course.noun == "ring" && leg.closeUp == nil ? "\(Int((size / leg.length * 360).rounded()))°" : metres(size)
        return all == photos ? "\(name.capitalizedFirst) \(isMany([worst.leg]) ? "are" : "is") missing \(photos) photos in a row, about \(about) of \(it)."
            : "\(all) photos are missing, \(photos) of them in a row on \(name), about \(about) of \(it)."
    }

    /// Frames too far apart for a splat to join up.
    private var spread: String? {
        if course.noun == "ring" {
            let apart = course.legs.indices.filter { course.legs[$0].closeUp == nil }.map { 360 / Double(footage?.frames(on: $0, share) ?? 1) }.max() ?? 0
            if apart > 15 { return "The frames are \(Int(apart.rounded()))° apart, and more than about 10° can leave holes in a splat." }
        }
        let shared = course.legs.indices.filter { course.noun != "ring" || course.legs[$0].closeUp != nil }.compactMap { index in
            course.legs[index].covers.map { 1 - course.legs[index].length / Double(footage?.frames(on: index, share) ?? 1) / max($0, 0.1) }
        }.min() ?? 1
        return shared < 0.6 ? "The frames share \(max(0, shared).formatted(.percent.precision(.fractionLength(0)))) of what they show, and less than about 60% can leave holes in a splat." : nil
    }

    private var way: String { course.noun == "ring" ? "round" : "along" }
    private func noun(_ leg: Int) -> String { course.noun == "route" ? "it" : course.legs[leg].closeUp == nil ? "that \(course.noun)" : "them" }
    /// "ring 3" or "the walls".
    private func spoken(_ leg: Int) -> String { (course.legs[leg].closeUp == nil ? "" : "the ") + course.name(of: leg).lowercased() }
    /// Whether what these are called takes "are". Walls and roof edges do by themselves.
    private func isMany(_ legs: [Int]) -> Bool { legs.count > 1 || legs.contains { course.legs[$0].closeUp != nil } }
    private func part(_ gap: Footage.Gap) -> Double { (gap.along.upperBound - gap.along.lowerBound) / course.legs[gap.leg].length }

    private func amount(_ part: Double) -> String {
        switch part {
        case 0.9...: "most"
        case 0.55..<0.9: "more than half"
        case 0.45..<0.55: "about half"
        case 0.29..<0.45: "about a third"
        case 0.2..<0.29: "about a quarter"
        default: "a small part"
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

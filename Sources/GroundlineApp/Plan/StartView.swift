import FlightCore
import MapKit
import SwiftUI

/// A new plan: where to fly, then what to capture there.
struct StartView: View {
    let editor: PlanEditor
    let camera: MapCamera
    /// What the map was last sent to.
    @Binding var place: String?
    @Binding var isSearching: Bool
    @AppStorage("aircraft") private var aircraftID = "mini5pro"

    var body: some View {
        VStack {
            if isSearching {
                PlaceSearch { name, middle in
                    let frame = LocalFrame(origin: middle)
                    camera.go(to: MKMapRect(around: [Point(-500, -500), Point(500, 500)].map { CLLocationCoordinate2D(frame.coordinate($0)) }))
                    (place, isSearching) = (name, false)
                }
                .padding(.top, 48)
            }
            Spacer()
            if camera.width < 10_000 {
                VStack(spacing: 10) {
                    Text("What are you capturing?").font(.title2)
                    SubjectPicker(size: .start) { mode in
                        editor.start(mode, at: camera.centre, size: camera.width,
                                     aircraft: Aircraft.all.first { $0.id == aircraftID } ?? Aircraft.all[0], name: place)
                    }
                }
                .padding(EdgeInsets(top: 14, leading: 10, bottom: 10, trailing: 10))
                .background(.background, in: .rect(cornerRadius: 16))
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            }
        }
        .padding(24)
    }
}

/// Finds a place in Australia by name or coordinates, and offers the plans last worked on.
private struct PlaceSearch: View {
    let go: (String, Coordinate) -> Void
    @State private var text = ""
    @State private var chosen = 0
    @State private var problem: String?
    @State private var finder = PlaceFinder()
    @State private var recents: [Recent] = []
    @FocusState private var isFocused: Bool
    @Environment(\.openDocument) private var openDocument
    @Environment(\.dismiss) private var dismiss

    private struct Recent {
        let url: URL
        let mode: PlanEditor.Mode?
    }

    private enum Row {
        case recent(Recent)
        case coordinates(Coordinate)
        case found(MKLocalSearchCompletion)
    }

    private var rows: [Row] {
        if text.isEmpty { return recents.map(Row.recent) }
        if let place = coordinates { return [.coordinates(place)] }
        return finder.found.map(Row.found)
    }

    var body: some View {
        // Read once. SwiftUI can draw a row again after the list has got shorter, before it takes the row away.
        let rows = rows
        VStack(spacing: 8) {
            TextField("Where are you flying?", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .padding(.horizontal, 14)
                .frame(height: 42)
                .background(.background, in: .rect(cornerRadius: 11))
                .focused($isFocused)
                .onSubmit(submit)
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
            if problem != nil || !rows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if let problem { Text(problem).padding(.horizontal, 10).padding(.vertical, 7) }
                    ForEach(rows.indices, id: \.self) { index in
                        Button { open(rows[index]) } label: { label(rows[index], isChosen: index == chosen) }
                            .buttonStyle(.plain)
                            .onHover { if $0 { chosen = index } }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
                .background(.background, in: .rect(cornerRadius: 11))
            }
        }
        .frame(width: 360)
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .onAppear {
            isFocused = true
            recents = NSDocumentController.shared.recentDocumentURLs.prefix(4).compactMap(Self.recent)
        }
        .onChange(of: text) {
            (chosen, problem) = (0, nil)
            finder.look(for: coordinates == nil ? text : "")
        }
    }

    private func label(_ row: Row, isChosen: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                if case .recent(let recent) = row, let mode = recent.mode {
                    SubjectIcon(mode: mode).stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                } else {
                    Image(systemName: "mappin.and.ellipse")
                }
            }
            .frame(width: 18, height: 18)
            .foregroundStyle(.secondary)
            switch row {
            case .recent(let recent): Text(recent.url.deletingPathExtension().lastPathComponent)
            case .coordinates(let place): Text(Self.name(of: place))
            case .found(let found):
                Text(found.title).layoutPriority(1)
                Text(found.subtitle).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(.primary.opacity(isChosen ? 0.08 : 0), in: .rect(cornerRadius: 7))
        .contentShape(.rect)
    }

    private func move(_ by: Int) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        chosen = min(max(chosen + by, 0), rows.count - 1)
        return .handled
    }

    private var coordinates: Coordinate? {
        let numbers = text.replacing("−", with: "-").split { $0 == "," || $0 == " " }.map { Double($0) }
        guard numbers.count == 2, let latitude = numbers[0], let longitude = numbers[1] else { return nil }
        return try? Coordinate(latitude: latitude, longitude: longitude)
    }

    private static func name(of place: Coordinate) -> String {
        [place.latitude, place.longitude].map { $0.formatted(.number.precision(.fractionLength(4))).replacing("-", with: "−") }.joined(separator: ", ")
    }

    private static func recent(_ url: URL) -> Recent? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let plan = (try? JSONDecoder().decode(FlightPlan?.self, from: data)) ?? nil
        return Recent(url: url, mode: plan?.mode)
    }

    // MARK: Opening

    private func submit() {
        if rows.indices.contains(chosen) { open(rows[chosen]) } else if !text.isEmpty {
            // Asked for before there were any suggestions.
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            request.region = PlaceFinder.australia
            find(request, name: nil)
        }
    }

    private func open(_ row: Row) {
        switch row {
        case .recent(let recent):
            Task {
                do {
                    try await openDocument(at: recent.url)
                    dismiss()
                } catch { problem = "“\(recent.url.lastPathComponent)” can’t be opened." }
            }
        case .coordinates(let place): go(Self.name(of: place), place)
        case .found(let found): find(MKLocalSearch.Request(completion: found), name: found.title)
        }
    }

    private func find(_ request: MKLocalSearch.Request, name: String?) {
        MKLocalSearch(request: request).start { response, _ in
            let found = response?.mapItems.first, place = found?.placemark.coordinate, title = name ?? found?.name
            MainActor.assumeIsolated {
                if let place, let title, let middle = try? Coordinate(latitude: place.latitude, longitude: place.longitude) {
                    go(title, middle)
                } else {
                    problem = "No place found for “\(text)”"
                }
            }
        }
    }
}

/// Suggests places while a name is being typed.
@MainActor @Observable
private final class PlaceFinder: NSObject, MKLocalSearchCompleterDelegate {
    static let australia = MKCoordinateRegion(center: .init(latitude: -27, longitude: 133), span: .init(latitudeDelta: 36, longitudeDelta: 44))

    private(set) var found: [MKLocalSearchCompletion] = []
    @ObservationIgnored private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.region = Self.australia
        completer.regionPriority = .required
        completer.resultTypes = [.address, .pointOfInterest]
        completer.delegate = self
    }

    func look(for text: String) {
        if text.isEmpty {
            completer.cancel()
            found = []
        } else {
            completer.queryFragment = text
        }
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated { found = Array(self.completer.results.prefix(5)) }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: any Error) {
        MainActor.assumeIsolated { found = [] }
    }
}

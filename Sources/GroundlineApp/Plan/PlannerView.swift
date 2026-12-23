import FlightCore
import MapKit
import SwiftUI

/// A plan's window: the map, its settings and the flight from the side.
struct PlannerView: View {
    @Binding var document: PlanDocument
    @State private var editor = PlanEditor()
    @State private var camera = MapCamera()
    @State private var isSending = false
    /// How far out the widest ring was when the map last moved to show it.
    @State private var shownReach = 0.0

    private static let settingsWidth = 256.0

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { space in
                HStack(spacing: 0) {
                    // Rings are set from the side, so that view gets more room than the map.
                    FlightMap(editor: editor, camera: camera)
                        .frame(width: editor.mode == .orbit ? (space.size.width - Self.settingsWidth) * 0.4 : nil)
                        .overlay { if editor.plan == nil { PlacePicker(editor: editor, camera: camera) } }
                    if editor.mode == .orbit { RingView(editor: editor) }
                    if editor.plan != nil { PlanSettings(editor: editor).frame(width: Self.settingsWidth) }
                }
            }
            if editor.plan != nil, editor.mode != .orbit { ProfileView(editor: editor).padding(.top, 10) }
        }
        .frame(minWidth: 820, minHeight: 640)
        .toolbar {
            if editor.plan != nil {
                ToolbarItem(placement: .principal) {
                    Picker("Route", selection: Binding(get: { editor.mode }, set: { $0.map(editor.setMode) })) {
                        ForEach(PlanEditor.Mode.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Send to Controller") { isSending = true }.disabled(!editor.isReady)
                }
            }
        }
        .sheet(isPresented: $isSending) {
            if let mission = editor.mission, let plan = editor.plan { SendView(mission: mission, plan: plan) }
        }
        .onAppear {
            editor.onCommit = { document.plan = $0 }
            editor.show(document.plan)
        }
        .onChange(of: document.plan) {
            editor.show(document.plan)
            // Once the map has the size this mode gives it.
            Task { showRings() }
        }
    }

    /// Keeps an orbit in view when a lens or a distance changes how far out it goes.
    private func showRings() {
        let reach = editor.rings.map(\.radius).max() ?? 0
        guard let plan = editor.plan, abs(reach - shownReach) > shownReach * 0.1 else { return }
        shownReach = reach
        if reach > 0 { camera.go(to: MKMapRect(around: ([plan.takeOff] + plan.places).map(CLLocationCoordinate2D.init))) }
    }
}

/// Finds the site for a new plan.
private struct PlacePicker: View {
    let editor: PlanEditor
    let camera: MapCamera
    @AppStorage("aircraft") private var aircraftID = "mini5pro"
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 8) {
            TextField("Place or coordinates", text: $text)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .frame(width: 320)
                .onSubmit(search)
            if let problem {
                Text(problem).padding(.horizontal, 10).padding(.vertical, 4).background(.regularMaterial, in: .rect(cornerRadius: 6))
            }
            Spacer()
            if camera.width < 10_000 {
                Button("Plan Here") {
                    editor.start(at: camera.centre, size: camera.width, aircraft: Aircraft.all.first { $0.id == aircraftID } ?? Aircraft.all[0])
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(20)
    }

    private func search() {
        problem = nil
        let numbers = text.replacing("−", with: "-").split { $0 == "," || $0 == " " }.map { Double($0) }
        if numbers.count == 2, let latitude = numbers[0], let longitude = numbers[1],
           let place = try? Coordinate(latitude: latitude, longitude: longitude) {
            go(to: place)
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.region = MKCoordinateRegion(center: .init(latitude: -27, longitude: 133), span: .init(latitudeDelta: 36, longitudeDelta: 44))
        MKLocalSearch(request: request).start { response, _ in
            let found = response?.mapItems.first?.placemark.coordinate
            MainActor.assumeIsolated {
                if let found, let place = try? Coordinate(latitude: found.latitude, longitude: found.longitude) {
                    go(to: place)
                } else {
                    problem = "No place found for “\(text)”"
                }
            }
        }
    }

    private func go(to place: Coordinate) {
        let frame = LocalFrame(origin: place)
        camera.go(to: MKMapRect(around: [Point(-500, -500), Point(500, 500)].map { CLLocationCoordinate2D(frame.coordinate($0)) }))
    }
}

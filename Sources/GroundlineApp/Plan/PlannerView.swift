import FlightCore
import MapKit
import SwiftUI

/// A plan's window: the map, its settings and the flight from the side.
struct PlannerView: View {
    @Binding var document: PlanDocument
    @State private var editor = PlanEditor()
    @State private var camera = MapCamera()
    @State private var isSending = false
    /// What the map last moved to show.
    @State private var shown: Extent?

    /// How far out a subject's widest ring or row is, and which way a wall's drone faces.
    private struct Extent {
        let mode: PlanEditor.Mode?
        let out: Double
        let facing: Double
    }

    private static let settingsWidth = 256.0

    var body: some View {
        let isFromSide = editor.plan?.route.subject != nil
        VStack(spacing: 0) {
            GeometryReader { space in
                HStack(spacing: 0) {
                    // Rings and rows are set from the side, so that view gets more room than the map.
                    FlightMap(editor: editor, camera: camera)
                        .frame(width: isFromSide ? (space.size.width - Self.settingsWidth) * 0.4 : nil)
                        .overlay { if editor.plan == nil { PlacePicker(editor: editor, camera: camera) } }
                    if isFromSide { SideView(editor: editor) }
                    if editor.plan != nil { PlanSettings(editor: editor).frame(width: Self.settingsWidth) }
                }
            }
            if editor.plan != nil, !isFromSide { ProfileView(editor: editor).padding(.top, 10) }
        }
        .frame(minWidth: 900, minHeight: 640)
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
            shown = extent
        }
        .onChange(of: document.plan) {
            editor.show(document.plan)
            // Once the map has the size this mode gives it.
            Task { showPasses() }
        }
    }

    private var extent: Extent {
        var facing = 0.0
        if case .facade(let facade) = editor.plan?.route { facing = facade.facing }
        return Extent(mode: editor.mode, out: editor.passes.map(\.out).max() ?? 0, facing: facing)
    }

    /// Keeps rings and rows in view when a lens or a distance changes how far out they go, or a
    /// wall gets its drone on the other side.
    private func showPasses() {
        guard let plan = editor.plan else { return }
        let new = extent
        if let shown, shown.mode == new.mode, abs(new.out - shown.out) <= shown.out * 0.1, cos((new.facing - shown.facing) * .pi / 180) > 0 { return }
        shown = new
        if new.out > 0 { camera.go(to: MKMapRect(around: ([plan.takeOff] + plan.places).map(CLLocationCoordinate2D.init))) }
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

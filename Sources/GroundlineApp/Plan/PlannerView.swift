import FlightCore
import MapKit
import SwiftUI

/// A plan's window: the map, its settings and the flight from the side.
struct PlannerView: View {
    @Binding var document: PlanDocument
    @State private var editor = PlanEditor()
    @State private var camera = MapCamera()
    @State private var sending: Sending?
    /// What came back from the flight, while the pilot is looking at it.
    @State private var footage: FootageModel?
    /// A building's close-ups, while the pilot is setting them or a model for them is being made.
    @State private var closeUps: CloseUpModel?
    @State private var isSettingCloseUps = false
    /// Where a new plan's map was sent, until the plan keeps the name.
    @State private var place: String?
    @State private var isSearching = true
    @State private var canUndo = false
    @State private var canRedo = false
    /// What the map last moved to show.
    @State private var shown: Extent?
    /// How much of the room the map has beside the side view.
    @AppStorage("mapShare") private var mapShare = 0.5
    @Environment(\.newDocument) private var newDocument
    @Environment(\.undoManager) private var undoManager

    /// How the send sheet opens.
    enum Sending: Identifiable {
        case byItself, choosing
        var id: Self { self }
    }

    /// How far out a subject's widest ring or row is, and which way a wall's drone faces.
    private struct Extent {
        let mode: PlanEditor.Mode?
        let out: Double
        let facing: Double
    }

    static let settingsWidth = 256.0

    var body: some View {
        let isFromSide = editor.plan?.route.subject != nil, isPlanned = editor.plan != nil, isCovered = footage != nil || isSettingCloseUps
        GeometryReader { space in
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        FlightMap(editor: editor, camera: camera)
                            .frame(width: isFromSide ? (space.size.width - Self.settingsWidth) * mapShare : nil)
                            .overlay(alignment: .bottomLeading) { if editor.zoneMap != nil { credit } }
                            .overlay(alignment: .topTrailing) { if isPlanned { add } }
                            .overlay { if !isPlanned { StartView(editor: editor, camera: camera, place: $place, isSearching: $isSearching) } }
                        if isFromSide {
                            edge(of: space.size.width - Self.settingsWidth)
                            SideView(editor: editor)
                        }
                    }
                    .coordinateSpace(.named("Views"))
                    if isPlanned, !isFromSide { ProfileView(editor: editor).frame(height: 150).padding(.top, 10) }
                    if isPlanned { FlightBar(editor: editor) }
                }
                if isPlanned { PlanSettings(editor: editor, send: send, addFootage: addFootage, showCloseUps: showCloseUps, closeUps: closeUps, addLiDAR: addLiDAR).frame(width: Self.settingsWidth) }
            }
        }
        .accessibilityHidden(isCovered)
        .overlay {
            if let footage { FootageView(model: footage, width: Self.settingsWidth) } else if isSettingCloseUps, let closeUps {
                CloseUpView(model: closeUps, width: Self.settingsWidth, done: hideCloseUps)
            }
        }
        .frame(minWidth: 900, minHeight: 640)
        .toolbar {
            if isCovered {
                ToolbarItem(placement: .navigation) {
                    Button("Back to Plan", systemImage: "chevron.left") { footage == nil ? hideCloseUps() : closeFootage() }.help("Back to Plan")
                }
            } else if isPlanned || !isSearching {
                ToolbarItem(placement: .navigation) {
                    Button("Find a Place", systemImage: "magnifyingglass", action: findPlace).help("Find a Place")
                }
            }
            if isPlanned, !isCovered {
                ToolbarItem(placement: .principal) {
                    SubjectPicker(size: .toolbar, selection: editor.mode, pick: editor.setMode)
                }
            }
            if isPlanned, footage == nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("Undo") { undoManager?.undo() }.disabled(!canUndo)
                }
                // Points are tried out one way and then another.
                if isSettingCloseUps {
                    ToolbarItem(placement: .primaryAction) { Button("Redo") { undoManager?.redo() }.disabled(!canRedo) }
                }
            }
        }
        .sheet(item: $sending) { sending in
            if let mission = editor.mission, let plan = editor.plan {
                SendView(mission: mission, plan: plan, zones: editor.zones.filter { mission.zones.contains($0.id) }, sent: document.site.sent,
                         goesByItself: sending == .byItself) {
                    document.site.sent = $0
                    saveSite()
                }
            }
        }
        .onAppear {
            editor.onCommit = { plan in
                if document.plan == nil { nameDocument(plan) }
                document.plan = plan
            }
            editor.onSite = saveSite
            editor.show(document)
            shown = extent
        }
        .onChange(of: document.plan) {
            editor.show(document)
            // Once the map has the size this mode gives it.
            Task { showPasses() }
        }
        .onChange(of: ObjectIdentifier(document.site)) { editor.show(document) }
        .onChange(of: document.plan?.takeOff) { _, takeOff in
            if let takeOff, !camera.shows(takeOff) { showPlan() }
        }
        .onReceive(Self.undoChanges) { _ in (canUndo, canRedo) = (undoManager?.canUndo ?? false, undoManager?.canRedo ?? false) }
        .onChange(of: editor.mode) {
            hideCloseUps()
            closeUps?.close()
            closeUps = nil
        }
        .onDisappear {
            footage?.close()
            closeUps?.close()
        }
    }

    /// What can be put on the map.
    private var add: some View {
        Menu("Add") {
            if editor.mode == .paths {
                Button("Round Buildings") { editor.add(.round) }.disabled(editor.buildings.isEmpty)
                Button("Along a Wall") { editor.add(.wall) }.disabled(editor.buildings.isEmpty)
                Button("Ring") { editor.add(.ring) }
                Button("Point by Point") { editor.add(.points) }
                Divider()
            }
            Button("Tree") { editor.add(.tree) }
            Button("Building") { editor.add(.building) }
            Button("Power Line") { editor.add(.wire) }
        }
        .fixedSize()
        .disabled(editor.adding != nil)
        // In the dark a button lets the map through.
        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 6))
        .padding(10)
    }

    /// Between the map and the side view. Dragging it gives one of them more room, and a double click makes them the same.
    private func edge(of width: Double) -> some View {
        func set(_ share: Double) { mapShare = min(max(share, 0.25), 0.75) }
        return Color.clear
            .frame(width: 7)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .onTapGesture(count: 2) { mapShare = 0.5 }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("Views")).onChanged { set($0.location.x / max(width, 1)) })
            .accessibilityElement()
            .accessibilityLabel("Width of the map")
            .accessibilityValue(mapShare.formatted(.percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { set(mapShare + ($0 == .increment ? 0.05 : -0.05)) }
    }

    /// Two licences ask for a name and a link wherever what they cover is shown. The rest are in About Groundline.
    private var credit: some View {
        HStack(spacing: 8) {
            Link("OpenAIP", destination: URL(string: "https://www.openaip.net")!)
            if editor.zoneMap?.power != nil { Link("© OpenStreetMap", destination: URL(string: "https://www.openstreetmap.org/copyright")!) }
        }
            .font(.system(size: 10))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.8), radius: 1.5)
            .padding(EdgeInsets(top: 0, leading: 102, bottom: 7, trailing: 0))
    }

    private static let undoChanges = NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup)
        .merge(with: NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange),
               NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange))
        .receive(on: RunLoop.main)

    /// Until it is saved, and for the name it is saved under, a plan goes by its place.
    private func nameDocument(_ plan: FlightPlan) {
        guard plan.name != FlightPlan.unnamed, let document = NSDocumentController.shared.currentDocument else { return }
        document.displayName = plan.name
        document.windowControllers.forEach { $0.synchronizeWindowTitleWithDocumentName() }
    }

    /// Has the document saved again for heights, zones or missions that came after its plan, without a step to undo.
    private func saveSite() {
        guard let document = NSDocumentController.shared.documents.first(where: { $0.undoManager === undoManager }) else { return }
        // A locked plan that was only opened should not ask about changes nobody made.
        if let file = document.fileURL, !FileManager.default.isWritableFile(atPath: file.path) { return }
        document.updateChangeCount(.changeDone)
    }

    /// A plan stays where it was made, so somewhere else is a new one.
    private func findPlace() {
        if editor.plan == nil { isSearching = true } else { newDocument(PlanDocument()) }
    }

    private func send(_ how: Sending) {
        Task {
            await editor.settle()
            if editor.isReady { sending = how }
        }
    }

    private func addFootage() {
        Task {
            await editor.settle()
            guard let plan = editor.plan, let mission = editor.mission, let ground = editor.ground else { return }
            let places = await FootageModel.choose()
            guard !places.isEmpty else { return }
            editor.stop()
            let model = FootageModel(plan, mission, over: ground)
            model.add(places)
            footage = model
        }
    }

    private func showCloseUps() {
        editor.stop()
        // One that made a model, or couldn't, while the pilot was at the plan still has that to say.
        if closeUps?.step == nil, closeUps?.problem == nil { closeUps = CloseUpModel(editor) }
        isSettingCloseUps = true
    }

    /// For a custom flight's paths, which are set right here.
    private func addLiDAR(_ start: (CloseUpModel) -> Void) {
        let model = closeUps ?? CloseUpModel(editor)
        closeUps = model
        start(model)
    }

    private func hideCloseUps() {
        closeUps?.leave()
        isSettingCloseUps = false
    }

    private func closeFootage() {
        footage?.close()
        footage = nil
    }

    private var extent: Extent {
        var facing = 0.0
        if case .facade(let facade) = editor.plan?.route { facing = facade.facing }
        return Extent(mode: editor.mode, out: editor.passes.map(\.out).max() ?? 0, facing: facing)
    }

    /// Follows a change of subject, and keeps rings and rows in view when a lens or a distance
    /// changes how far out they go, or a wall gets its drone on the other side.
    private func showPasses() {
        let new = extent
        if let shown, shown.mode == new.mode, abs(new.out - shown.out) <= shown.out * 0.1, cos((new.facing - shown.facing) * .pi / 180) > 0 { return }
        shown = new
        showPlan()
    }

    private func showPlan() {
        guard let plan = editor.plan else { return }
        camera.go(to: MKMapRect(around: ([plan.takeOff] + plan.places).map(CLLocationCoordinate2D.init)))
    }
}

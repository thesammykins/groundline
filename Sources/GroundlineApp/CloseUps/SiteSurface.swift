import FlightCore
import MetalKit
import SwiftUI

/// The squares a survey is made of, ready to draw. Low ground runs on from one to the next, and anything taller stands up as a block of its own.
/// The overhead photo goes on the same squares, so the two can only be apart by as much as the photo itself is.
struct SiteShape: Sendable {
    fileprivate let id = UUID()
    /// Metres from this to the middle of the surface.
    let frame: LocalFrame
    let relief: Relief
    /// How far out it goes, in metres.
    let wide: Double
    /// What places in `corners` are counted from, so they keep to the millimetre.
    let origin: Spot
    /// How high things reach up from the ground, square by square. Wires don't.
    private let cover: [Double]
    private let highest: Double
    /// Place and how dark the survey is there, then the middle of the square it belongs to, how dark a photo is there, and what it is.
    fileprivate let corners: [(SIMD4<Float>, SIMD4<Float>)]
    /// The two ends of every edge something stands more than a metre above. Branches inside a tree are left out.
    fileprivate let edges: [(SIMD4<Float>, SIMD4<Float>)]

    private enum Part: Float { case top, wall, side }

    /// Something this much above the ground stands up.
    private static let tall = 1.0

    init?(_ ground: ElevationGrid, around centre: Coordinate, within metres: Double) {
        guard let relief = ground.relief(around: centre, within: metres, cells: 1) else { return nil }
        let side = relief.side, step = relief.step, frame = LocalFrame(origin: relief.origin), middle = frame.point(centre)
        var isTall = relief.top.indices.map { relief.top[$0] - relief.ground[$0] > Self.tall }, cover = relief.top
        /// Wires, which have nothing under them: high up, and never two squares wide.
        let isWire = relief.top.indices.map { k in
            let row = k / side, column = k % side
            guard isTall[k], !relief.isBuilding[k], relief.top[k] - relief.ground[k] > 3 else { return false }
            return !(max(row - 1, 0)...min(row, side - 2)).contains { y in
                (max(column - 1, 0)...min(column, side - 2)).contains { x in isTall[y * side + x] && isTall[y * side + x + 1] && isTall[(y + 1) * side + x] && isTall[(y + 1) * side + x + 1] }
            }
        }
        for k in isWire.indices where isWire[k] { (isTall[k], cover[k]) = (false, relief.ground[k]) }
        /// Whether it is a gap between branches, or somewhere else with something tall most of the way round.
        func isGap(_ column: Int, _ row: Int) -> Bool {
            var count = 0
            for y in max(row - 1, 0)...min(row + 1, side - 1) { for x in max(column - 1, 0)...min(column + 1, side - 1) where isTall[y * side + x] { count += 1 } }
            return count > 5
        }
        /// Ground where four squares meet, from the ones that are low.
        func level(_ column: Int, _ row: Int) -> Double {
            var sum = 0.0, count = 0.0
            for y in max(row - 1, 0)...min(row, side - 1) {
                for x in max(column - 1, 0)...min(column, side - 1) where !isTall[y * side + x] && !relief.ground[y * side + x].isNaN {
                    sum += cover[y * side + x]
                    count += 1
                }
            }
            return sum / count
        }
        let known = relief.ground.filter { !$0.isNaN }.sorted()
        guard !known.isEmpty else { return nil }
        let origin = Spot(x: middle.x, y: middle.y, z: known[known.count / 2])
        var corners: [(SIMD4<Float>, SIMD4<Float>)] = [], edges = corners
        corners.reserveCapacity(side * side * 8)
        func at(_ x: Double, _ y: Double, _ z: Double, _ last: Double = 0) -> SIMD4<Float> { SIMD4(Float(x - origin.x), Float(y - origin.y), Float(z - origin.z), Float(last)) }

        /// Each side of a square: the way to the next one, its two ends, and how dark it is with light from the north-west.
        let sides = [(0, -1, (0, 0), (1, 0), 0.22), (1, 0, (1, 0), (1, 1), 0.28), (0, 1, (1, 1), (0, 1), 0.16), (-1, 0, (0, 1), (0, 0), 0.19)]
        for row in 0..<side {
            for column in 0..<side {
                let k = row * side + column, bottom = relief.ground[k], top = relief.top[k]
                guard !bottom.isNaN, !top.isNaN else { continue }
                let p = relief.point(row, column), x = p.x - step / 2, y = p.y - step / 2, height = min(top - bottom, 16)
                func quad(_ spots: [(x: Double, y: Double, z: Double)], _ shade: Double, _ dark: Double, _ part: Part) {
                    let rest = SIMD4(Float(p.x - origin.x), Float(p.y - origin.y), Float(dark), part.rawValue)
                    for i in [0, 1, 2, 0, 2, 3] { corners.append((at(spots[i].x, spots[i].y, spots[i].z, shade), rest)) }
                }
                func corner(_ c: (Int, Int), _ z: Double) -> (x: Double, y: Double, z: Double) { (x + Double(c.0) * step, y + Double(c.1) * step, z) }
                let square = [(0, 0), (1, 0), (1, 1), (0, 1)]
                if !isTall[k] {
                    let z = square.map { level(column + $0.0, row + $0.1) }
                    // Slopes away from the light are a little darker.
                    let east = (z[1] + z[2] - z[0] - z[3]) / 2 / step, north = (z[2] + z[3] - z[0] - z[1]) / 2 / step
                    let light = (0.45 * east - 0.45 * north + 0.77) / (1 + east * east + north * north).squareRoot()
                    quad(zip(square, z).map(corner), 0.045 + max(0.77 - light, 0) * 0.3, 0, .top)
                    if !isWire[k] { continue }
                }
                quad(square.map { corner($0, top) }, 0.05 + height * 0.021, 0, .top)
                for (right, up, a, b, dark) in sides {
                    let inside = (0..<side).contains(column + right) && (0..<side).contains(row + up), next = (row + up) * side + column + right
                    let isKnown = inside && !relief.ground[next].isNaN && !relief.top[next].isNaN
                    if isWire[k], inside, isWire[next] { continue }
                    let low = isWire[k] ? (top - 0.2, top - 0.2) : !isKnown ? (bottom, bottom) : isTall[next] ? (relief.top[next], relief.top[next]) : (level(column + a.0, row + a.1), level(column + b.0, row + b.1))
                    guard top > min(low.0, low.1) + 0.02 else { continue }
                    let isWall = relief.isBuilding[k] && top - max(low.0, low.1) > 1.6
                    quad([corner(a, low.0), corner(b, low.1), corner(b, top), corner(a, top)], dark + height * 0.012, dark, isWall ? .wall : .side)
                    if isKnown, isWire[k] || top - max(low.0, low.1) >= 1, relief.isBuilding[k] || !isTall[next] && !isGap(column + right, row + up) {
                        let from = corner(a, top), to = corner(b, top)
                        edges.append((at(from.x, from.y, from.z), at(to.x, to.y, to.z)))
                    }
                }
            }
        }
        (self.frame, self.relief, self.origin, self.corners, self.edges, self.cover, wide) = (frame, relief, origin, corners, edges, cover, metres)
        highest = cover.filter { !$0.isNaN }.max() ?? 0
    }

    /// How high things reach up from the ground in the square a place is in.
    private func cover(at p: Point) -> Double? {
        let column = Int(((p.x - relief.corner.x) / relief.step).rounded()), row = Int(((p.y - relief.corner.y) / relief.step).rounded())
        guard (0..<relief.side).contains(column), (0..<relief.side).contains(row) else { return nil }
        let top = cover[row * relief.side + column]
        return top.isNaN ? nil : top
    }

    /// Whether something stands between a place in the air and the eye.
    func hides(_ spot: Spot, from eye: Eye) -> Bool {
        let way = eye.back
        guard way.z < 0.999 else { return false }
        var far = 0.8
        while far < 90 {
            let here = spot + way * far
            if here.z > highest { return false }
            if let top = cover(at: Point(here.x, here.y)), top > here.z + 0.1 { return true }
            far += 0.4
        }
        return false
    }

}

/// How the two of them are shown.
struct SiteLook: Equatable {
    /// How much of the photo there is over the survey, and of the survey's edges over the photo, from 0 to 1.
    var photo = 1.0, edges = 1.0
    /// How far the photo is moved, in metres east and north.
    var shift = SIMD2(0.0, 0.0)
}

/// Draws a `SiteShape` on the graphics chip, where a hundred thousand squares can turn with the pointer.
struct SiteSurface: NSViewRepresentable {
    let shape: SiteShape
    let photo: OverheadPhoto?
    let look: SiteLook
    let eye: Eye
    let ink: Ink

    func makeCoordinator() -> Painter { Painter() }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        view.delegate = context.coordinator
        (view.colorPixelFormat, view.depthStencilPixelFormat, view.sampleCount) = (.bgra8Unorm, .depth32Float, 4)
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // Only when something changes, and in the same frame as the route drawn over it.
        (view.isPaused, view.enableSetNeedsDisplay, view.presentsWithTransaction) = (true, true, true)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator.scene = self
        view.needsDisplay = true
    }

    @MainActor final class Painter: NSObject, MTKViewDelegate {
        fileprivate let device = MTLCreateSystemDefaultDevice()
        fileprivate var scene: SiteSurface?
        private lazy var queue = device?.makeCommandQueue()
        private lazy var pipelines = makePipelines()
        private lazy var depths = [true, false].map { writes in
            let depth = MTLDepthStencilDescriptor()
            (depth.depthCompareFunction, depth.isDepthWriteEnabled) = (.lessEqual, writes)
            return device?.makeDepthStencilState(descriptor: depth)
        }
        /// What is on the chip, and which shape and photo that was.
        private var corners: MTLBuffer?, edges: MTLBuffer?, texture: MTLTexture?
        private var shape: UUID?, picture: CGImage?

        /// The same as `Look` in the shaders.
        private struct Look {
            var eye: simd_float4x4
            var paper, text: SIMD4<Float>
            /// From metres to the photo, each way.
            var across, down: SIMD4<Float>
            /// How much photo, how much of the edges, and the view's size.
            var amounts: SIMD4<Float>
            /// The edges' colour and how wide they are.
            var line: SIMD4<Float>
            var width: SIMD4<Float>
        }

        private func makePipelines() -> (surface: MTLRenderPipelineState, edges: MTLRenderPipelineState)? {
            guard let device, let library = try? device.makeLibrary(source: Self.shaders, options: nil) else { return nil }
            func pipeline(_ name: String) -> MTLRenderPipelineState? {
                let wanted = MTLRenderPipelineDescriptor()
                (wanted.vertexFunction, wanted.fragmentFunction) = (library.makeFunction(name: name), library.makeFunction(name: name + "Colour"))
                (wanted.rasterSampleCount, wanted.depthAttachmentPixelFormat) = (4, .depth32Float)
                let colour = wanted.colorAttachments[0]!
                (colour.pixelFormat, colour.isBlendingEnabled) = (.bgra8Unorm, true)
                (colour.sourceRGBBlendFactor, colour.destinationRGBBlendFactor, colour.sourceAlphaBlendFactor, colour.destinationAlphaBlendFactor) = (.sourceAlpha, .oneMinusSourceAlpha, .one, .oneMinusSourceAlpha)
                return try? device.makeRenderPipelineState(descriptor: wanted)
            }
            guard let surface = pipeline("surface"), let edges = pipeline("edge") else { return nil }
            return (surface, edges)
        }

        private func load(_ scene: SiteSurface) {
            guard let device else { return }
            if shape != scene.shape.id {
                shape = scene.shape.id
                corners = scene.shape.corners.withUnsafeBytes { $0.isEmpty ? nil : device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
                edges = scene.shape.edges.withUnsafeBytes { $0.isEmpty ? nil : device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
            }
            if picture !== scene.photo?.image {
                picture = scene.photo?.image
                texture = picture.flatMap { try? MTKTextureLoader(device: device).newTexture(cgImage: $0, options: [.SRGB: false, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.topLeft]) }
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let scene, view.drawableSize.width > 0 else { return }
            load(scene)
            guard let pipelines, let corners, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable, let work = queue?.makeCommandBuffer() else { return }
            let paper = scene.ink.paper.parts, middle = scene.shape.origin, shift = scene.look.shift, hasPhoto = texture != nil
            pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(paper.x), green: Double(paper.y), blue: Double(paper.z), alpha: 1)
            guard let encoder = work.makeRenderCommandEncoder(descriptor: pass) else { return }
            let to = scene.photo.map { $0.place(from: Point(middle.x - shift.x, middle.y - shift.y), in: scene.shape.frame) }
            var look = Look(eye: scene.eye.matrix(from: middle), paper: paper, text: scene.ink.text.parts, across: to?.across ?? .zero, down: to?.down ?? .zero,
                            amounts: SIMD4(hasPhoto ? Float(scene.look.photo) : 0, hasPhoto ? Float(scene.look.edges) : 0, Float(view.bounds.width), Float(view.bounds.height)),
                            line: .zero, width: .zero)
            func send() {
                encoder.setVertexBytes(&look, length: MemoryLayout<Look>.stride, index: 1)
                encoder.setFragmentBytes(&look, length: MemoryLayout<Look>.stride, index: 1)
            }
            encoder.setRenderPipelineState(pipelines.surface)
            encoder.setDepthStencilState(depths[0])
            encoder.setVertexBuffer(corners, offset: 0, index: 0)
            encoder.setFragmentTexture(texture ?? blank, index: 0)
            send()
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: scene.shape.corners.count)
            if let edges, look.amounts.y > 0 {
                encoder.setRenderPipelineState(pipelines.edges)
                encoder.setDepthStencilState(depths[1])
                encoder.setVertexBuffer(edges, offset: 0, index: 0)
                for (colour, width) in [(SIMD4<Float>(0, 0, 0, 0.5), Float(3)), (SIMD4(1, 0.88, 0.3, 1), 1.4)] {
                    (look.line, look.width.x) = (colour, width)
                    send()
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: scene.shape.edges.count)
                }
            }
            encoder.endEncoding()
            work.commit()
            work.waitUntilScheduled()
            drawable.present()
        }

        /// Something to sample while there is no photo.
        private lazy var blank: MTLTexture? = device?.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false))

        private static let shaders = """
        #include <metal_stdlib>
        using namespace metal;
        struct Look { float4x4 eye; float4 paper, text, across, down, amounts, line, width; };
        struct Corner { float4 place, rest; };
        struct Seen { float4 at [[position]]; float2 place; float shade; float2 middle [[flat]]; float dark [[flat]]; float part [[flat]]; };

        vertex Seen surface(uint i [[vertex_id]], constant Corner *corners [[buffer(0)]], constant Look &look [[buffer(1)]]) {
            Corner c = corners[i];
            return { look.eye * float4(c.place.xyz, 1), c.place.xy, c.place.w, c.rest.xy, c.rest.z, c.rest.w };
        }
        fragment float4 surfaceColour(Seen in [[stage_in]], constant Look &look [[buffer(1)]], texture2d<float> photo [[texture(0)]]) {
            constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
            float3 survey = mix(look.paper.rgb, look.text.rgb, in.shade);
            // Upright sides aren't in a picture from above, so they take the colour of what is on top of them. A house's walls are plain.
            float3 p = float3(in.part < 0.5 ? in.place : in.middle, 1);
            float3 seen = photo.sample(smooth, float2(dot(look.across.xyz, p), dot(look.down.xyz, p))).rgb;
            if (in.part > 1.5) seen *= 0.92 - in.dark * 1.3;
            else if (in.part > 0.5) seen = float3(0.8, 0.78, 0.74) * (1.12 - in.dark * 1.4);
            return float4(mix(survey, seen, look.amounts.x), 1);
        }

        struct Edge { float4 a, b; };
        struct Drawn { float4 at [[position]]; };
        vertex Drawn edge(uint i [[vertex_id]], uint n [[instance_id]], constant Edge *edges [[buffer(0)]], constant Look &look [[buffer(1)]]) {
            float4 a = look.eye * float4(edges[n].a.xyz, 1), b = look.eye * float4(edges[n].b.xyz, 1);
            float2 half_ = look.amounts.zw / 2, way = (b.xy - a.xy) * half_;
            float size = length(way);
            way = size > 1e-4 ? way / size : float2(1, 0);
            float2 out = float2(-way.y, way.x) * look.width.x / 2;
            bool isEnd = i == 1 || i == 2 || i == 4, isLeft = i == 2 || i == 4 || i == 5;
            float4 p = isEnd ? b : a;
            // A little long, so corners meet, and a little nearer than the square it is the edge of.
            p.xy += (way * (isEnd ? 1 : -1) * look.width.x / 3 + (isLeft ? out : -out)) / half_;
            p.z -= 0.0004;
            return { p };
        }
        fragment float4 edgeColour(Drawn in [[stage_in]], constant Look &look [[buffer(1)]]) { return float4(look.line.rgb, look.line.a * look.amounts.y); }
        """
    }
}

private extension CGColor {
    var parts: SIMD4<Float> {
        let colour = converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        return SIMD4(Float(colour[0]), Float(colour[1]), Float(colour[2]), 1)
    }
}

#if canImport(UIKit) && canImport(MetalKit)
import MetalKit
import SlopcoderCore
import SwiftUI
import UIKit

// The scene viewport: draws what the modelling engine made, in Metal.
//
// What is on stage, where the camera is, what a drag does and what a tap hits
// are `SceneStage`'s, in the core, where they are tested. This file is only
// the pixels: it reads the stage and draws it.
//
// The lighting is the engine's software rasterizer's, term for term, as the
// web viewport's fragment shader is (`viewport.mjs`, `SceneRenderer.Shade`), so
// what a person sees here and what the agent was shown in a render agree: one
// light riding up and to the left of the camera, a fill from the right, a
// sky/ground ambient, and faces seen from behind tinted magenta.
//
// The shaders are compiled from source when first needed: there is no Metal
// compiler off a Mac, and this app is built on Linux.
//
// Nothing here animates. A frame is drawn when the stage says something
// changed and otherwise the view costs nothing.

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Frame {
    float4x4 viewProjection;
    float4 key;
    float4 fill;
    float4 toEye;
};

struct MeshObject {
    float4x4 model;
    float4 normal0;
    float4 normal1;
    float4 normal2;
    float4 albedo;   // rgb, and gloss in a
    float4 emission; // rgb, and selected (0 or 1) in a
    float4 mode;     // x: 0 lit, 1 clay, 2 wireframe (clay under edges), 3 normals
};

struct LineObject {
    float4x4 model;
    float4 color;
};

struct MeshIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
};

struct MeshOut {
    float4 position [[position]];
    float3 normal;
};

struct LineIn {
    float3 position [[attribute(0)]];
};

struct LineOut {
    float4 position [[position]];
};

static float3 to_srgb(float3 c) {
    return mix(c * 12.92, 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, step(float3(0.0031308), c));
}

vertex MeshOut mesh_vertex(MeshIn in [[stage_in]],
                           constant Frame &frame [[buffer(2)]],
                           constant MeshObject &object [[buffer(3)]]) {
    MeshOut out;
    float3x3 normalMatrix = float3x3(object.normal0.xyz, object.normal1.xyz, object.normal2.xyz);
    out.normal = normalMatrix * in.normal;
    out.position = frame.viewProjection * object.model * float4(in.position, 1.0);
    return out;
}

fragment float4 mesh_fragment(MeshOut in [[stage_in]],
                              bool front [[front_facing]],
                              constant Frame &frame [[buffer(0)]],
                              constant MeshObject &object [[buffer(1)]]) {
    int mode = int(object.mode.x);
    float3 normal = normalize(in.normal);
    if (!front) normal = -normal;
    if (mode == 3) return float4(normal * 0.5 + 0.5, 1.0);

    float3 key = frame.key.xyz;
    float3 fill = frame.fill.xyz;
    float gloss = object.albedo.a;
    float hemisphere = 0.20 + 0.22 * (normal.z * 0.5 + 0.5);
    float diffuse = hemisphere + 0.78 * max(0.0, dot(normal, key)) + 0.16 * max(0.0, dot(normal, fill));
    float specular = gloss * gloss * 0.35 * pow(max(0.0, dot(normal, normalize(key + frame.toEye.xyz))), 40.0);
    float3 color = object.albedo.rgb * diffuse + float3(specular) + object.emission.rgb;
    if (!front) color = mix(color, float3(0.85, 0.10, 0.45) * (0.35 + 0.65 * diffuse), 0.75);
    color = mix(color, float3(0.18, 0.50, 1.0) * (0.45 + 0.55 * diffuse), object.emission.a * 0.40);
    return float4(to_srgb(clamp(color, 0.0, 1.0)), 1.0);
}

vertex LineOut line_vertex(LineIn in [[stage_in]],
                           constant Frame &frame [[buffer(2)]],
                           constant LineObject &object [[buffer(3)]]) {
    LineOut out;
    out.position = frame.viewProjection * object.model * float4(in.position, 1.0);
    return out;
}

fragment float4 line_fragment(LineOut in [[stage_in]], constant LineObject &object [[buffer(1)]]) {
    return float4(to_srgb(object.color.rgb), 1.0);
}
"""

/// The device, the compiled shaders and the pipelines: made once, shared by
/// every viewport. Nil where Metal is missing or the shaders will not compile,
/// and a viewport then shows its fallback.
@MainActor
final class SceneMetal {
    static let shared = SceneMetal()

    static let colorFormat = MTLPixelFormat.bgra8Unorm
    static let depthFormat = MTLPixelFormat.depth32Float
    static let samples = 4

    let device: MTLDevice
    let queue: MTLCommandQueue
    let mesh: MTLRenderPipelineState
    let line: MTLRenderPipelineState
    let depth: MTLDepthStencilState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              device.supportsTextureSampleCount(SceneMetal.samples),
              let queue = device.makeCommandQueue()
        else { return nil }
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: shaderSource, options: nil)
        } catch {
            // Nothing has compiled these shaders but the device in hand, so a
            // mistake in them shows up here and nowhere earlier. Say what it was.
            #if DEBUG
            print("Scene viewport shaders did not compile: \(error)")
            #endif
            return nil
        }

        func pipeline(_ vertex: String, _ fragment: String, attributes: Int) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.colorAttachments[0].pixelFormat = SceneMetal.colorFormat
            descriptor.depthAttachmentPixelFormat = SceneMetal.depthFormat
            descriptor.rasterSampleCount = SceneMetal.samples
            // One tightly packed buffer per attribute, as the geometry blob is laid out.
            let layout = MTLVertexDescriptor()
            for index in 0..<attributes {
                layout.attributes[index].format = .float3
                layout.attributes[index].offset = 0
                layout.attributes[index].bufferIndex = index
                layout.layouts[index].stride = 12
            }
            descriptor.vertexDescriptor = layout
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }

        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .lessEqual
        depthDescriptor.isDepthWriteEnabled = true

        guard let mesh = pipeline("mesh_vertex", "mesh_fragment", attributes: 2),
              let line = pipeline("line_vertex", "line_fragment", attributes: 1),
              let depth = device.makeDepthStencilState(descriptor: depthDescriptor)
        else { return nil }

        self.device = device
        self.queue = queue
        self.mesh = mesh
        self.line = line
        self.depth = depth
    }

    func buffer(_ floats: [Float]) -> MTLBuffer? {
        guard !floats.isEmpty else { return nil }
        return floats.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    }

    func buffer(_ indices: [UInt32]) -> MTLBuffer? {
        guard !indices.isEmpty else { return nil }
        return indices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    }
}

/// Draws one stage into one view.
@MainActor
final class SceneRenderer: NSObject, MTKViewDelegate {
    private struct Mesh {
        let positions: MTLBuffer
        let normals: MTLBuffer
        let indices: MTLBuffer
        let indexCount: Int
        let edges: MTLBuffer?
        let edgePoints: Int
    }

    private struct Lines {
        let points: MTLBuffer
        let count: Int
        /// Linear RGB; nil takes the theme's grid colour.
        let color: [Float]?
    }

    private let metal: SceneMetal
    private let stage: SceneStage
    private var meshes: [String: Mesh] = [:]
    private var meshesVersion = -1
    private var grid: [Lines] = []
    private var gridVersion = -1

    init(metal: SceneMetal, stage: SceneStage) {
        self.metal = metal
        self.stage = stage
    }

    /// The GPU holds exactly the geometry the stage does.
    private func sync() {
        if meshesVersion != stage.geometryVersion {
            meshesVersion = stage.geometryVersion
            meshes = meshes.filter { stage.geometry[$0.key] != nil }
            for (hash, geometry) in stage.geometry where meshes[hash] == nil {
                guard let positions = metal.buffer(geometry.positions),
                      let normals = metal.buffer(geometry.normals),
                      let indices = metal.buffer(geometry.indices)
                else { continue }
                meshes[hash] = Mesh(
                    positions: positions, normals: normals, indices: indices, indexCount: geometry.indexCount,
                    edges: metal.buffer(geometry.edges), edgePoints: geometry.edgePointCount
                )
            }
        }
        if gridVersion != stage.gridVersion {
            gridVersion = stage.gridVersion
            let parts = [(stage.grid.lines, nil as [Float]?)] + stage.grid.axes.map { ($0.points, $0.color as [Float]?) }
            grid = parts.compactMap { points, color in
                metal.buffer(points).map { Lines(points: $0, count: points.count / 3, color: color) }
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard view.drawableSize.width >= 1, view.drawableSize.height >= 1,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commands = metal.queue.makeCommandBuffer()
        else { return }
        sync()

        let dark = view.traitCollection.userInterfaceStyle == .dark
        // The clear colour is written as it is, so it is given already in sRGB.
        let ground = SceneStyle.background(dark: dark).map { Double(SceneStyle.encode($0)) }
        pass.colorAttachments[0].clearColor = MTLClearColor(red: ground[0], green: ground[1], blue: ground[2], alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }

        let (basis, viewProjection) = stage.viewProjection(depth: .zeroToOne)
        let light = SceneLight(basis)
        func four(_ v: Vec3) -> [Float] { [Float(v.x), Float(v.y), Float(v.z), 0] }
        let frame = viewProjection.floats + four(light.key) + four(light.fill) + four(light.toEye)

        encoder.setDepthStencilState(metal.depth)
        encoder.setCullMode(.none)
        encoder.setVertexBytes(frame, length: frame.count * 4, index: 2)
        encoder.setFragmentBytes(frame, length: frame.count * 4, index: 0)

        // Surfaces are pushed back a hair so lines drawn on them win the depth test.
        encoder.setRenderPipelineState(metal.mesh)
        encoder.setDepthBias(1, slopeScale: 1, clamp: 0)
        let shading = stage.shading
        for object in stage.objects {
            guard let hash = object.geometry, let mesh = meshes[hash] else { continue }
            let lit = shading == .lit
            let albedo = lit ? object.albedo ?? SceneStyle.clay : SceneStyle.clay
            let emission = lit ? object.emission : [0, 0, 0]
            let gloss: Float = lit && object.albedo != nil ? object.gloss : 0.25
            let n = object.normalMatrix
            let uniforms: [Float] = object.matrix.floats
                + [n[0], n[1], n[2], 0, n[3], n[4], n[5], 0, n[6], n[7], n[8], 0]
                + [albedo[0], albedo[1], albedo[2], gloss]
                + [emission[0], emission[1], emission[2], object.name == stage.selected ? 1 : 0]
                + [Float(shading.rawValue), 0, 0, 0]
            encoder.setVertexBytes(uniforms, length: uniforms.count * 4, index: 3)
            encoder.setFragmentBytes(uniforms, length: uniforms.count * 4, index: 1)
            // A mirroring transform reverses which way triangles wind on screen.
            encoder.setFrontFacing(object.mirrored ? .clockwise : .counterClockwise)
            encoder.setVertexBuffer(mesh.positions, offset: 0, index: 0)
            encoder.setVertexBuffer(mesh.normals, offset: 0, index: 1)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32, indexBuffer: mesh.indices, indexBufferOffset: 0)
        }
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0)

        encoder.setRenderPipelineState(metal.line)
        func lines(_ points: MTLBuffer, count: Int, model: [Float], color: [Float]) {
            let uniforms = model + [color[0], color[1], color[2], 1]
            encoder.setVertexBytes(uniforms, length: uniforms.count * 4, index: 3)
            encoder.setFragmentBytes(uniforms, length: uniforms.count * 4, index: 1)
            encoder.setVertexBuffer(points, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: count)
        }

        if shading == .wireframe || stage.selected != nil {
            for object in stage.objects {
                let picked = object.name == stage.selected
                guard shading == .wireframe || picked,
                      let hash = object.geometry, let mesh = meshes[hash], let edges = mesh.edges
                else { continue }
                lines(edges, count: mesh.edgePoints, model: object.matrix.floats, color: picked ? SceneStyle.selectedEdge : SceneStyle.edge)
            }
        }

        if stage.showsGrid {
            let identity = Mat4.identity.floats
            for part in grid {
                lines(part.points, count: part.count, model: identity, color: part.color ?? SceneStyle.grid(dark: dark))
            }
        }

        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }
}

/// The view the stage is drawn into. It tells the stage its size, and asks for
/// a frame when the appearance changes under it.
final class SceneCanvas: MTKView {
    var onLayout: ((CGSize) -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        // Never more than two pixels a point: the web viewport's cap, and
        // enough that a one-pixel line is still a line.
        let scale = min(window?.screen.scale ?? traitCollection.displayScale, 2)
        if scale > 0, contentScaleFactor != scale { contentScaleFactor = scale }
        onLayout?(bounds.size)
    }
}

private struct SceneCanvasView: UIViewRepresentable {
    let metal: SceneMetal
    let stage: SceneStage
    let interactive: Bool
    let label: String
    let onPick: ((String?) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(renderer: SceneRenderer(metal: metal, stage: stage), stage: stage)
    }

    func makeUIView(context: Context) -> SceneCanvas {
        let view = SceneCanvas(frame: .zero, device: metal.device)
        view.colorPixelFormat = SceneMetal.colorFormat
        view.depthStencilPixelFormat = SceneMetal.depthFormat
        view.sampleCount = SceneMetal.samples
        view.clearDepth = 1
        // Drawn on demand, not sixty times a second.
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = context.coordinator.renderer
        view.isOpaque = true
        view.isUserInteractionEnabled = interactive
        view.isAccessibilityElement = true
        view.accessibilityTraits = .image

        let stage = self.stage
        view.onLayout = { [weak view] size in
            stage.resize(width: size.width, height: size.height)
            view?.setNeedsDisplay()
        }
        stage.onChange = { [weak view] in view?.setNeedsDisplay() }
        view.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: SceneCanvas, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
        if interactive { context.coordinator.attach(to: view) }
        return view
    }

    func updateUIView(_ view: SceneCanvas, context: Context) {
        context.coordinator.onPick = onPick
        view.accessibilityLabel = label
        if interactive {
            view.accessibilityHint = "Drag to orbit, pinch to zoom, drag with two fingers to pan, double tap to frame the scene, tap an object to select it."
        }
    }

    static func dismantleUIView(_ view: SceneCanvas, coordinator: Coordinator) {
        // The stage outlives the view. What it calls holds the view weakly, so
        // it is left alone: a newer view of the same stage may already own it.
        view.onLayout = nil
        view.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let renderer: SceneRenderer
        let stage: SceneStage
        var onPick: ((String?) -> Void)?
        private weak var pinch: UIPinchGestureRecognizer?
        private weak var slide: UIPanGestureRecognizer?

        init(renderer: SceneRenderer, stage: SceneStage) {
            self.renderer = renderer
            self.stage = stage
        }

        func attach(to view: UIView) {
            let orbit = UIPanGestureRecognizer(target: self, action: #selector(orbited(_:)))
            orbit.maximumNumberOfTouches = 1
            let slide = UIPanGestureRecognizer(target: self, action: #selector(slid(_:)))
            slide.minimumNumberOfTouches = 2
            slide.maximumNumberOfTouches = 2
            slide.delegate = self
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
            pinch.delegate = self
            let frame = UITapGestureRecognizer(target: self, action: #selector(framed(_:)))
            frame.numberOfTapsRequired = 2
            let pick = UITapGestureRecognizer(target: self, action: #selector(picked(_:)))
            pick.require(toFail: frame)
            for recognizer in [orbit, slide, pinch, frame, pick] { view.addGestureRecognizer(recognizer) }
            self.pinch = pinch
            self.slide = slide
        }

        @objc func orbited(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .changed else { return }
            let moved = recognizer.translation(in: recognizer.view)
            recognizer.setTranslation(.zero, in: recognizer.view)
            stage.orbit(dx: moved.x, dy: moved.y)
        }

        @objc func slid(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .changed else { return }
            let moved = recognizer.translation(in: recognizer.view)
            recognizer.setTranslation(.zero, in: recognizer.view)
            stage.pan(dx: moved.x, dy: moved.y)
        }

        @objc func pinched(_ recognizer: UIPinchGestureRecognizer) {
            guard recognizer.state == .changed else { return }
            stage.zoom(scale: recognizer.scale)
            recognizer.scale = 1
        }

        @objc func framed(_ recognizer: UITapGestureRecognizer) {
            stage.frame()
        }

        @objc func picked(_ recognizer: UITapGestureRecognizer) {
            let point = recognizer.location(in: recognizer.view)
            let name = stage.pick(x: point.x, y: point.y)
            stage.select(name)
            onPick?(name)
        }

        /// Two fingers zoom by their spread and pan by their shared motion, at once.
        func gestureRecognizer(_ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith second: UIGestureRecognizer) -> Bool {
            (first === pinch && second === slide) || (first === slide && second === pinch)
        }
    }
}

/// A 3D scene, drawn. Give it a stage; it draws that, and redraws when the
/// stage changes. The camera is the person's: orbit with a drag, zoom with a
/// pinch, pan with two fingers, double-tap to put everything back in frame, tap
/// to pick an object.
///
/// The view sets no size: size it, and the drawing fills it. Where Metal is
/// missing, `fallback` is shown instead — a thumbnail, usually.
struct SceneViewport<Fallback: View>: View {
    let stage: SceneStage
    var interactive = true
    var label = "3D view of the scene"
    var onPick: ((String?) -> Void)?
    @ViewBuilder var fallback: () -> Fallback

    var body: some View {
        if let metal = SceneMetal.shared {
            SceneCanvasView(metal: metal, stage: stage, interactive: interactive, label: label, onPick: onPick)
        } else {
            fallback()
        }
    }
}

/// The engine's own small picture of a revision: owner-only, so fetched with
/// the device's key. Immutable, so kept once loaded.
struct SceneThumbnail: View {
    let sceneId: String
    let revision: Int
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Palette.muted.opacity(0.5)
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                KubaiIcon("cube", size: 16).foregroundStyle(Palette.mutedForeground.opacity(0.6))
            }
        }
        .accessibilityHidden(true)
        .task(id: "\(sceneId)/\(revision)") {
            image = nil
            guard let seam = model.seam else { return }
            let source = MediaSource(uri: seam.sceneThumbnailUrl(sceneId, revision: revision), authed: true)
            // No thumbnail is not worth a word: the placeholder stays.
            image = try? await ImageLoader.shared.image(source, headers: seam.authHeaders)
        }
    }
}
#endif

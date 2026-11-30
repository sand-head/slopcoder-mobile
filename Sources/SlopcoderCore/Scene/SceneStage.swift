// What a viewport is showing, apart from the pixels: the objects and the
// geometry they name, the camera, the shading, the selection. A port of the
// `Viewport` class in the web's `viewport.mjs` with the GPU taken out, so
// everything it decides — what to fetch, when a load is stale, where a drag
// moves the camera, what a tap hits — is tested without one. The app's Metal
// renderer reads this and draws it.
//
// Nothing here animates. `onChange` fires when a frame would differ from the
// last one — the scene, the camera, the size — and otherwise a viewport costs
// nothing.

import Foundation

/// Fetches one geometry blob by scene and hash. Nil: the server has none.
public typealias SceneBlobFetch = @Sendable (_ sceneId: String, _ hash: String) async throws -> Data?

@MainActor
public final class SceneStage {
    /// What a load came to.
    public struct Loaded: Equatable, Sendable {
        public var objects: Int
        /// Geometry that could not be fetched or was not well-formed.
        public var missing: Int
        /// A newer load started while this one was fetching: it owns the scene now.
        public var superseded: Bool
    }

    public private(set) var objects: [SceneDrawObject] = []
    /// Parsed geometry by hash: exactly what the objects on stage name.
    public private(set) var geometry: [String: SceneGeometry] = [:]
    /// Bumped whenever `geometry` gains or loses an entry.
    public private(set) var geometryVersion = 0
    public private(set) var bounds = SceneBounds.unit
    public private(set) var grid = SceneGrid(around: .unit)
    /// Bumped whenever `grid` is rebuilt.
    public private(set) var gridVersion = 0
    public private(set) var camera = SceneCamera()
    public private(set) var selected: String?
    public private(set) var shading = SceneShading.lit
    public private(set) var showsGrid = true
    /// The view's size in points; zero until the view has been laid out.
    public private(set) var size: (width: Double, height: Double) = (0, 0)

    /// Called when the next frame would differ from the last.
    public var onChange: (() -> Void)?

    private let fetch: SceneBlobFetch
    private var loading: [String: Task<SceneGeometry?, Never>] = [:]
    private var loadToken = 0
    private var framed = false
    private var frameRequested = false

    public init(fetch: @escaping SceneBlobFetch) {
        self.fetch = fetch
    }

    // MARK: loading

    /// Show a scene: `manifest` is the engine's snapshot manifest, and geometry
    /// is fetched by hash. Geometry already held is kept, so stepping between
    /// revisions that share objects fetches only what changed. The camera stays
    /// where it is unless nothing was framed yet.
    @discardableResult
    public func load(manifest: String?, sceneId: String) async -> Loaded {
        let list = SceneDrawList.parse(manifest)
        loadToken += 1
        let token = loadToken
        let wanted = list.wanted

        // Every fetch starts before any is waited for; a hash another load is
        // already fetching is waited for rather than asked for twice.
        var pending: [(hash: String, key: String, task: Task<SceneGeometry?, Never>)] = []
        for hash in wanted where geometry[hash] == nil {
            let key = "\(sceneId)/\(hash)"
            if let running = loading[key] {
                pending.append((hash, key, running))
                continue
            }
            let fetch = self.fetch
            let task = Task.detached(priority: .userInitiated) { () -> SceneGeometry? in
                guard let data = try? await fetch(sceneId, hash) else { return nil }
                return try? SceneGeometry(data)
            }
            loading[key] = task
            pending.append((hash, key, task))
        }
        var missing = 0
        var arrived: [String: SceneGeometry] = [:]
        for item in pending {
            if let parsed = await item.task.value { arrived[item.hash] = parsed } else { missing += 1 }
            loading[item.key] = nil
        }
        if token != loadToken { return Loaded(objects: 0, missing: missing, superseded: true) }

        var next = geometry.filter { wanted.contains($0.key) }
        for (hash, parsed) in arrived { next[hash] = parsed }
        if Set(next.keys) != Set(geometry.keys) {
            geometry = next
            geometryVersion += 1
        }

        objects = list.objects
        bounds = list.bounds
        grid = SceneGrid(around: bounds)
        gridVersion += 1
        if let selected, !objects.contains(where: { $0.name == selected }) { self.selected = nil }
        if !framed || frameRequested { frame() }
        changed()
        return Loaded(objects: objects.count, missing: missing, superseded: false)
    }

    /// The scene is about to be replaced by another: put the next one in frame.
    public func frameOnNextLoad() {
        frameRequested = true
    }

    // MARK: camera

    /// How far from the target anything drawn can be: the grid reaches past the
    /// subject, and the depth range has to hold it.
    public var sceneRadius: Double {
        max(bounds.sphere.radius, SceneBounds(min: grid.min, max: grid.max).sphere.radius)
    }

    private var aspect: Double { size.width > 0 && size.height > 0 ? size.width / size.height : 1 }

    /// Put the whole scene in frame, keeping the viewing direction.
    public func frame() {
        camera.frame(bounds, aspect: aspect)
        // A view not yet laid out has no shape to frame for; it frames again when it has one.
        framed = !bounds.empty && size.width > 0
        frameRequested = size.width <= 0 && !bounds.empty
        changed()
    }

    /// Snap to a named view: parallel, or perspective for the three-quarter one.
    public func setView(_ view: SceneView) {
        camera.snap(to: view)
        frame()
    }

    public func resize(width: Double, height: Double) {
        guard width != size.width || height != size.height else { return }
        size = (width, height)
        if frameRequested, width > 0, height > 0 { frame() }
        changed()
    }

    public func orbit(dx: Double, dy: Double) {
        camera.orbit(dx: dx, dy: dy)
        changed()
    }

    public func pan(dx: Double, dy: Double) {
        camera.pan(dx: dx, dy: dy, viewHeight: size.height)
        changed()
    }

    public func zoom(scale: Double) {
        camera.zoom(scale: scale)
        changed()
    }

    // MARK: display

    public func setShading(_ shading: SceneShading) {
        guard shading != self.shading else { return }
        self.shading = shading
        changed()
    }

    public func setGrid(_ on: Bool) {
        guard on != showsGrid else { return }
        showsGrid = on
        changed()
    }

    /// Highlight one object by name; nil clears.
    public func select(_ name: String?) {
        let next = name.flatMap { $0.isEmpty ? nil : $0 }
        guard next != selected else { return }
        selected = next
        changed()
    }

    /// The view and projection for the current frame.
    public func viewProjection(depth: ClipDepth) -> (basis: OrbitBasis, matrix: Mat4) {
        camera.viewProjection(aspect: aspect, sceneRadius: sceneRadius, depth: depth)
    }

    // MARK: picking

    /// The name of the object under a point of the view (points, from the top
    /// left), or nil. The nearest surface wins, whichever way it faces.
    public func pick(x: Double, y: Double) -> String? {
        guard size.width > 0, size.height > 0 else { return nil }
        let ray = camera.ray(x: x, y: y, width: size.width, height: size.height)
        var nearest = Double.infinity
        var hit: String?
        for object in objects {
            guard let hash = object.geometry, let mesh = geometry[hash], let inverse = object.matrix.affineInverse else { continue }
            // Into the object's own space, direction unnormalised: `t` then
            // measures the same world distance for every object.
            let origin = inverse.transformPoint(ray.origin)
            let direction = inverse.transformDirection(ray.direction)
            if let t = ScenePicking.nearest(origin: origin, direction: direction, in: mesh, closerThan: nearest) {
                nearest = t
                hit = object.name
            }
        }
        return hit
    }

    private func changed() {
        onChange?()
    }
}

public enum ScenePicking {
    /// How far along the ray its first triangle of `mesh` is, if nearer than `limit`.
    public static func nearest(origin: Vec3, direction: Vec3, in mesh: SceneGeometry, closerThan limit: Double) -> Double? {
        guard hitsBox(origin: origin, direction: direction, mesh: mesh, limit: limit) else { return nil }
        var best = limit
        var found = false
        let p = mesh.positions
        var i = 0
        while i + 2 < mesh.indices.count {
            let a = Int(mesh.indices[i]) * 3, b = Int(mesh.indices[i + 1]) * 3, c = Int(mesh.indices[i + 2]) * 3
            i += 3
            let v0 = Vec3(Double(p[a]), Double(p[a + 1]), Double(p[a + 2]))
            let e1 = Vec3(Double(p[b]), Double(p[b + 1]), Double(p[b + 2])) - v0
            let e2 = Vec3(Double(p[c]), Double(p[c + 1]), Double(p[c + 2])) - v0
            // Möller–Trumbore, both faces.
            let h = SceneMath.cross(direction, e2)
            let det = SceneMath.dot(e1, h)
            if abs(det) < 1e-18 { continue }
            let inv = 1 / det
            let s = origin - v0
            let u = SceneMath.dot(s, h) * inv
            if u < 0 || u > 1 { continue }
            let q = SceneMath.cross(s, e1)
            let v = SceneMath.dot(direction, q) * inv
            if v < 0 || u + v > 1 { continue }
            let t = SceneMath.dot(e2, q) * inv
            if t > 0, t < best {
                best = t
                found = true
            }
        }
        return found ? best : nil
    }

    /// Whether the ray passes through the mesh's own bounds at all, before any triangle is tried.
    private static func hitsBox(origin: Vec3, direction: Vec3, mesh: SceneGeometry, limit: Double) -> Bool {
        var tMin = 0.0, tMax = limit
        for axis in 0..<3 {
            // A hair of slack: a flat mesh has a box with no thickness.
            let lo = Double(mesh.boundsMin[axis]) - 1e-6, hi = Double(mesh.boundsMax[axis]) + 1e-6
            let o = origin[axis], d = direction[axis]
            if abs(d) < 1e-18 {
                if o < lo || o > hi { return false }
                continue
            }
            var t0 = (lo - o) / d, t1 = (hi - o) / d
            if t0 > t1 { swap(&t0, &t1) }
            tMin = max(tMin, t0)
            tMax = min(tMax, t1)
            if tMin > tMax { return false }
        }
        return true
    }
}

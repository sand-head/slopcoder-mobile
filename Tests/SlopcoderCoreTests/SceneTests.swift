// 3D scenes: the geometry format, the camera's arithmetic, the manifest's two
// readings, what a tap hits, and the Studio's behaviour against a server.
//
// The first half replays the web's own tests of `viewport-core.mjs`
// (`tests/SlopCoder.Modeling.Tests/viewport-core.test.mjs`) and of
// `SceneManifest.cs`, against the same bytes: `Fixtures/scene/box.sgeo` is the
// file the engine's own test pins its geometry format to, and
// `scene-desk.manifest.recorded.json` with its three blobs is what the engine
// wrote for the scene `SceneManifestTests` builds.

import Foundation
import Testing
@testable import SlopcoderCore

private func close(_ actual: Double, _ expected: Double, _ tolerance: Double = 1e-5, _ location: SourceLocation = #_sourceLocation) {
    #expect(abs(actual - expected) <= tolerance, "\(actual) is not within \(tolerance) of \(expected)", sourceLocation: location)
}

private func close(_ actual: Vec3, _ expected: [Double], _ tolerance: Double = 1e-5, _ location: SourceLocation = #_sourceLocation) {
    for (index, value) in expected.enumerated() { close(actual[index], value, tolerance, location) }
}

private let deskHashes = (
    top: "6adf78f9df88379fdcc97d54afe21780d57ffc19baf8579c36dced7aca05dfbf",
    leg: "1b3dbf359d5ec89b52736c80c14ccf2b0aa62b7958563363bc88743522dddee8",
    floor: "9912d78317a990fed910c5d0dc520bcd0f34fcd2954ea18a38a4e2db4330b99b"
)

private func deskManifest() throws -> String {
    String(decoding: try fixture("scene/scene-desk.manifest.recorded.json"), as: UTF8.self)
}

@Suite struct SceneGeometryTests {
    func box() throws -> Data { try fixture("scene/box.sgeo") }

    @Test func readsTheBytesTheEngineWrites() throws {
        let box = try SceneGeometry(try box())
        // Six flat faces: each keeps its own four corners, and splits into two triangles.
        #expect(box.vertexCount == 24)
        #expect(box.indexCount == 36)
        #expect(box.edgePointCount == 24)
        #expect(box.boundsMin == [-1, -2, -3])
        #expect(box.boundsMax == [1, 2, 3])
        #expect(box.positions.count == 72)
        #expect(box.normals.count == 72)
        #expect(box.edges.count == 72)
        // Every normal is a unit axis, and every corner is a corner of the box.
        for i in 0..<24 {
            let n = Vec3(Double(box.normals[i * 3]), Double(box.normals[i * 3 + 1]), Double(box.normals[i * 3 + 2]))
            close(SceneMath.length(n), 1)
            #expect(abs(box.positions[i * 3]) == 1)
            #expect(abs(box.positions[i * 3 + 2]) == 3)
        }
    }

    @Test func readsASliceAsWellAsAWholeBuffer() throws {
        let whole = try box()
        let padded = Data([9, 9, 9]) + whole
        #expect(try SceneGeometry(padded.dropFirst(3)) == SceneGeometry(whole))
    }

    @Test func refusesAnythingThatIsNotAWellFormedBlobOfTheSizeItDeclares() throws {
        let good = try box()
        func message(_ data: Data) -> String? {
            do { _ = try SceneGeometry(data); return nil } catch { return (error as? SceneGeometryError)?.message }
        }
        func writing(_ value: UInt32, at offset: Int) -> Data {
            var copy = good
            withUnsafeBytes(of: value.littleEndian) { copy.replaceSubrange(offset..<offset + 4, with: $0) }
            return copy
        }

        #expect(message(Data(count: 10)) == "not a geometry blob")
        #expect(message(good.dropLast(4)) == "geometry blob is the wrong size")
        var magic = good
        magic[0] = 0x58
        #expect(message(magic) == "not a geometry blob")
        var version = good
        version[4] = 2
        #expect(message(version) == "not a geometry blob")

        // A header claiming more vertices than the file holds.
        #expect(message(writing(1 << 30, at: 8)) == "geometry blob is the wrong size")
        #expect(message(writing(UInt32(bitPattern: -3), at: 12)) == "geometry blob declares impossible sizes")
        // Indices that are not whole triangles.
        #expect(message(writing(35, at: 12)) == "geometry blob declares impossible sizes")
        // An index past the vertex list would read whatever follows it on the GPU.
        #expect(message(writing(999, at: SceneGeometry.headerSize + 24 * 24)) == "geometry blob has an index out of range")
    }

    @Test func aHashIsSixtyFourLowercaseHexDigitsAndNothingElse() {
        #expect(SceneGeometry.isHash(deskHashes.top))
        #expect(!SceneGeometry.isHash(deskHashes.top.uppercased()))
        #expect(!SceneGeometry.isHash(String(deskHashes.top.dropLast())))
        #expect(!SceneGeometry.isHash("../" + deskHashes.top.dropFirst(3)))
        #expect(!SceneGeometry.isHash(""))
    }

    /// The stub's box is laid out as the engine's is: the same counts, and
    /// faces that wind counter-clockwise seen from outside.
    @Test func theStubsBoxIsAWellFormedBlobThatFacesOutward() throws {
        let mesh = try SceneGeometry(StubScene.box(2, 4, 6))
        let engine = try SceneGeometry(try box())
        #expect(mesh.vertexCount == engine.vertexCount && mesh.indexCount == engine.indexCount && mesh.edgePointCount == engine.edgePointCount)
        #expect(mesh.boundsMin == engine.boundsMin)
        #expect(mesh.boundsMax == engine.boundsMax)
        func point(_ index: UInt32) -> Vec3 {
            let i = Int(index) * 3
            return Vec3(Double(mesh.positions[i]), Double(mesh.positions[i + 1]), Double(mesh.positions[i + 2]))
        }
        for triangle in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = point(mesh.indices[triangle]), b = point(mesh.indices[triangle + 1]), c = point(mesh.indices[triangle + 2])
            let facing = SceneMath.cross(b - a, c - a)
            let i = Int(mesh.indices[triangle]) * 3
            let normal = Vec3(Double(mesh.normals[i]), Double(mesh.normals[i + 1]), Double(mesh.normals[i + 2]))
            #expect(SceneMath.dot(facing, normal) > 0)
            // And outward: the face's centre is on its normal's side of the origin.
            #expect(SceneMath.dot((a + b + c) / 3, normal) > 0)
        }
        // Every edge joins two corners along one axis.
        for edge in stride(from: 0, to: mesh.edges.count, by: 6) {
            let differing = (0..<3).filter { mesh.edges[edge + $0] != mesh.edges[edge + 3 + $0] }
            #expect(differing.count == 1)
        }
    }
}

@Suite struct SceneCameraTests {
    func basis(_ view: SceneView, target: Vec3 = Vec3(0, 0, 0), distance: Double = 5) -> OrbitBasis {
        OrbitBasis(target: target, distance: distance, azimuth: view.azimuth, elevation: view.elevation)
    }

    @Test func theNamedViewsAreTheEngines() {
        let front = basis(.front)
        close(front.eye, [0, -5, 0])
        close(front.right, [1, 0, 0])
        close(front.up, [0, 0, 1])

        let right = basis(.right)
        close(right.eye, [5, 0, 0])
        close(right.right, [0, 1, 0])

        // Straight down is as well defined as anything else: X right, Y up.
        let top = basis(.top)
        close(top.eye, [0, 0, 5])
        close(top.right, [1, 0, 0])
        close(top.up, [0, 1, 0])

        let bottom = basis(.bottom)
        close(bottom.right, [1, 0, 0])
        close(bottom.up, [0, -1, 0])

        // The three-quarter view is from the engine's direction, (1, -1.25, 0.8).
        let direction = SceneMath.normalize(Vec3(1, -1.25, 0.8))
        close(basis(.iso, distance: 1).eye, [direction.x, direction.y, direction.z])
        #expect(SceneView.allCases.filter { !$0.orthographic } == [.iso])
    }

    @Test(arguments: [ClipDepth.minusOneToOne, .zeroToOne])
    func whatTheCameraLooksAtLandsInTheMiddleOfTheFrame(depth: ClipDepth) {
        let target = Vec3(1, 2, 3)
        let basis = self.basis(.iso, target: target, distance: 4)
        let projections = [
            SceneProjection.perspective(fovY: SceneProjection.fovY, aspect: 1.5, near: 0.1, far: 100, depth: depth),
            SceneProjection.orthographic(halfWidth: 3, halfHeight: 2, near: 0.1, far: 100, depth: depth),
        ]
        for projection in projections {
            let viewProjection = projection * basis.viewMatrix
            let centre = viewProjection.transformPoint(target)
            close(centre.x, 0)
            close(centre.y, 0)
            // Right is right and up is up.
            let toRight = viewProjection.transformPoint(target + basis.right)
            #expect(toRight.x > 0.05 && abs(toRight.y) < 1e-5)
            let above = viewProjection.transformPoint(target + basis.up)
            #expect(above.y > 0.05 && abs(above.x) < 1e-5)
            // Nearer the eye is nearer in depth.
            #expect(viewProjection.transformPoint(target + basis.back).z < centre.z)
        }
    }

    /// Metal clips depth to 0…1 where WebGL clips to -1…1: the near plane must
    /// land on 0 and the far on 1, or half the scene is cut away.
    @Test func theDepthRangeIsTheOneAskedFor() {
        let eye = OrbitBasis(target: Vec3(0, 0, 0), distance: 10, azimuth: 0, elevation: 0)
        func depths(_ projection: Mat4) -> (near: Double, far: Double) {
            let matrix = projection * eye.viewMatrix
            // The eye is at x = 10 looking down -X: 2 in front of it, and 50.
            return (matrix.transformPoint(Vec3(8, 0, 0)).z, matrix.transformPoint(Vec3(-40, 0, 0)).z)
        }
        for (depth, expected) in [(ClipDepth.minusOneToOne, -1.0), (.zeroToOne, 0.0)] {
            let perspective = depths(SceneProjection.perspective(fovY: 1, aspect: 1, near: 2, far: 50, depth: depth))
            close(perspective.near, expected)
            close(perspective.far, 1)
            let parallel = depths(SceneProjection.orthographic(halfWidth: 1, halfHeight: 1, near: 2, far: 50, depth: depth))
            close(parallel.near, expected)
            close(parallel.far, 1)
        }
    }

    @Test func aFramedSphereStaysInsideTheFrameFromAnyDirection() {
        let (center, radius) = SceneBounds(min: Vec3(-0.6, -0.35, 0), max: Vec3(0.6, 0.35, 0.95)).sphere
        // A wide canvas, a squarer one, and a phone held upright.
        for aspect in [16.0 / 9, 4.0 / 3, 0.5] {
            let distance = SceneCamera.frameDistance(radius: radius, aspect: aspect)
            for (azimuth, elevation) in [(0.0, 0.0), (45, 30), (-120, 80), (200, -60)] {
                let basis = OrbitBasis(target: center, distance: distance, azimuth: azimuth, elevation: elevation)
                let matrix = SceneProjection.perspective(fovY: SceneProjection.fovY, aspect: aspect, near: 0.01, far: 100) * basis.viewMatrix
                for axis in [basis.right, basis.up] {
                    for sign in [-1.0, 1.0] {
                        let edge = matrix.transformPoint(center + axis * (radius * sign))
                        #expect(abs(edge.x) <= 1 && abs(edge.y) <= 1, "sphere leaves the frame at aspect \(aspect)")
                    }
                }
            }
        }
    }

    @Test func normalsGoThroughTheInverseTransposeAndAMirrorIsNoticed() {
        let identity = Mat4([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 5, 6, 7, 1]).normalMatrix
        #expect(identity.matrix == [1, 0, 0, 0, 1, 0, 0, 0, 1] as [Double])
        #expect(identity.determinant == 1)

        // Stretch X by 4: a normal that leaned toward +X must lean less, not more.
        let stretched = Mat4([4, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]).normalMatrix.matrix
        for (actual, expected) in zip(stretched, [0.25, 0, 0, 0, 1, 0, 0, 0, 1] as [Double]) { close(actual, expected) }

        // A quarter turn about Z is its own inverse transpose.
        let turned = Mat4([0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]).normalMatrix.matrix
        for (actual, expected) in zip(turned, [0, 1, 0, -1, 0, 0, 0, 0, 1] as [Double]) { close(actual, expected) }

        #expect(Mat4([-1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]).normalMatrix.determinant < 0)
    }

    @Test func anAffineInverseUndoesItsMatrix() throws {
        // Turned a quarter about Z, stretched, sheared a little, and moved.
        let matrix = Mat4([0, 2, 0, 0, -3, 0.5, 0, 0, 0.25, 0, 4, 0, 5, -6, 7, 1])
        let inverse = try #require(matrix.affineInverse)
        for point in [Vec3(0, 0, 0), Vec3(1, 2, 3), Vec3(-4, 0.5, 9)] {
            let back = inverse.transformPoint(matrix.transformPoint(point))
            close(back, [point.x, point.y, point.z], 1e-9)
        }
        let product = (inverse * matrix).m
        for (actual, expected) in zip(product, Mat4.identity.m) { close(actual, expected, 1e-9) }
        // A matrix that flattens space has no inverse to pick through.
        #expect(Mat4([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]).affineInverse == nil)
    }

    @Test func gridSpacingIsTheEnginesIncludingOnItsRoundingBoundaries() {
        func step(_ max: Vec3, from min: Vec3 = Vec3(0, 0, 0)) -> Double { SceneGrid(around: SceneBounds(min: min, max: max)).step }
        // extent / 8 → 1, 2 or 5 times a power of ten. The same cases the engine's test pins.
        close(step(Vec3(0.9, 0.45, 0.225)), 0.1, 1e-6)
        close(step(Vec3(0.31, 0.155, 0.0775)), 0.05, 1e-6)
        close(step(Vec3(47, 23.5, 11.75)), 5, 1e-6)
        close(step(Vec3(0.004, 0.002, 0.001)), 0.0005, 1e-7)
        // A 1.2 m table: 0.15 is exactly on the boundary in single precision, where the engine says 20 cm.
        close(step(Vec3(0.6, 0.35, 0.95), from: Vec3(-0.6, -0.35, 0)), 0.2, 1e-6)
        close(SceneGrid.niceNumber(0.15), 0.2, 1e-6)
    }

    @Test func theGridLiesOnTheGroundLeavesRoomForTheAxesAndDrawsThemThroughTheOrigin() {
        let grid = SceneGrid(around: SceneBounds(min: Vec3(-0.6, -0.35, 0), max: Vec3(0.6, 0.35, 0.95)))
        #expect(grid.lines.count % 6 == 0)
        #expect(!grid.lines.isEmpty)
        for i in stride(from: 2, to: grid.lines.count, by: 3) { #expect(grid.lines[i] == 0) }
        // No grid line where an axis goes.
        for i in stride(from: 0, to: grid.lines.count, by: 6) {
            let alongY = grid.lines[i] == grid.lines[i + 3]
            #expect(abs(alongY ? grid.lines[i] : grid.lines[i + 1]) > 1e-6)
        }
        #expect(grid.axes.count == 3)
        #expect(Array(grid.axes[2].points.prefix(5)) == [0, 0, 0, 0, 0])
        #expect(grid.axes[2].points[5] >= 0.95)

        // A scene far from the origin gets a grid and no axes.
        #expect(SceneGrid(around: SceneBounds(min: Vec3(100, 100, 0), max: Vec3(101, 101, 1))).axes.isEmpty)
        // A box nobody could have meant gets no lines rather than a million.
        #expect(SceneGrid(around: SceneBounds(min: Vec3(-1e30, 0, 0), max: Vec3(1e30, 1e-9, 0))).lines.count <= 6 * 2 * 4097)
    }

    @Test func lengthsReadTheWayTheEngineLabelsThem() {
        #expect(SceneGrid.formatLength(0.2) == "20 cm")
        #expect(SceneGrid.formatLength(0.005) == "5 mm")
        #expect(SceneGrid.formatLength(2) == "2 m")
        #expect(SceneGrid.formatLength(0.125) == "12.5 cm")
    }

    @Test func aDragOrbitsAndLeavesAParallelViewForPerspective() {
        var camera = SceneCamera()
        camera.snap(to: .front)
        #expect(camera.orthographic)
        camera.orbit(dx: 10, dy: -20)
        #expect(!camera.orthographic)
        close(camera.azimuth, -94)
        close(camera.elevation, -8)
        // Never over the pole: the picture would flip.
        camera.orbit(dx: 0, dy: 10_000)
        #expect(camera.elevation == 89.5)
        camera.orbit(dx: 0, dy: -100_000)
        #expect(camera.elevation == -89.5)
    }

    @Test func aPanMovesWhatIsUnderTheFingerWithIt() {
        var camera = SceneCamera()
        camera.snap(to: .front)
        camera.target = Vec3(0, 0, 0)
        camera.distance = 10
        let visible = 2 * 10 * tan(SceneProjection.fovY / 2)
        // Dragging a full view height down moves the subject down a full view: the target goes up.
        camera.pan(dx: 0, dy: 400, viewHeight: 400)
        close(camera.target, [0, 0, visible])
        camera.pan(dx: 400, dy: 0, viewHeight: 400)
        close(camera.target, [-visible, 0, visible])
    }

    @Test func aPinchComesCloserAndNonsenseIsIgnored() {
        var camera = SceneCamera()
        camera.distance = 8
        camera.zoom(scale: 2)
        #expect(camera.distance == 4)
        camera.zoom(scale: 0)
        camera.zoom(scale: .nan)
        camera.zoom(scale: -1)
        #expect(camera.distance == 4)
    }

    @Test func theLightRidesWithTheCamera() {
        let front = OrbitBasis(target: Vec3(0, 0, 0), distance: 1, azimuth: SceneView.front.azimuth, elevation: 0)
        let light = SceneLight(front)
        close(SceneMath.length(light.key), 1)
        close(SceneMath.length(light.fill), 1)
        // Seen from the front, the key is up, to the left and toward the viewer; the fill from the right.
        #expect(light.key.z > 0 && light.key.x < 0 && light.key.y < 0)
        #expect(light.fill.x > 0 && light.fill.z < 0)
        close(light.toEye, [0, -1, 0])
    }

    /// A ray through a point on screen passes through whatever projects there.
    @Test func aRayThroughAPointPassesThroughWhatIsDrawnThere() {
        for view in [SceneView.iso, .front, .top] {
            var camera = SceneCamera()
            camera.snap(to: view)
            camera.target = Vec3(0.2, -0.1, 0.4)
            camera.distance = 3
            let (width, height) = (300.0, 500.0)
            let matrix = camera.viewProjection(aspect: width / height, sceneRadius: 1, depth: .zeroToOne).matrix
            for point in [Vec3(0.2, -0.1, 0.4), Vec3(0.5, 0.3, 0.1), Vec3(-0.2, 0, 0.9)] {
                let clip = matrix.transformPoint(point)
                let ray = camera.ray(x: (clip.x + 1) / 2 * width, y: (1 - clip.y) / 2 * height, width: width, height: height)
                let toPoint = point - ray.origin
                let along = SceneMath.dot(toPoint, ray.direction)
                #expect(along > 0)
                close(SceneMath.length(toPoint - ray.direction * along), 0, 1e-6)
            }
        }
    }
}

@Suite struct SceneManifestTests {
    @Test func theEnginesManifestReadsBackAsNamesSizesMaterialsAndProblems() throws {
        let info = SceneManifestInfo.parse(try deskManifest())

        #expect(info.name == "desk")
        #expect(info.revision == 4)
        #expect(info.objects.count == 4)
        let top = info.objects[0]
        #expect(top.name == "top" && top.parent == nil && top.visible && top.hasGeometry)
        #expect(SceneManifestInfo.dimensions(top.size) == "0.6 × 1.2 × 0.04 m") // turned a quarter: width and depth swap
        #expect(SceneManifestInfo.triple(top.position) == "(0, 0, 0.75)")
        #expect(SceneManifestInfo.triple(top.rotationEuler) == "(0, 0, 90)")
        #expect(top.materialName == "oak")
        #expect(top.materialHex == "#b08a5a")
        #expect(top.metallic == 0.1 && top.roughness == 0.6)
        #expect(top.vertices == 8 && top.faces == 6 && top.triangles == 12)
        #expect(top.problems.isEmpty)

        #expect(info.objects[1].parent == "top")
        #expect(info.objects[1].materialName == nil)
        #expect(!info.objects[2].hasGeometry)
        #expect(!info.objects[3].visible)
        #expect(info.objects[3].problems.contains { $0.contains("open edge") })
        #expect(info.flagged.map(\.name) == ["floor"])
        #expect(info.size != nil)
        #expect(SceneManifestInfo.dimensions(info.size) == "0.6 × 1.2 × 0.77 m")
    }

    @Test(arguments: [nil, "", "not json", "[1, 2, 3]", #"{"objects": "none"}"#] as [String?])
    func anythingThatIsNotAManifestIsAnEmptySceneNotACrash(json: String?) {
        let info = SceneManifestInfo.parse(json)
        #expect(info.objects.isEmpty)
        #expect(info.size == nil)
        #expect(SceneManifestInfo.dimensions(info.size) == "—")
        let list = SceneDrawList.parse(json)
        #expect(list.objects.isEmpty)
        #expect(list.bounds.empty)
    }

    static let hostile = """
        {
          "name": 7, "revision": "three", "boundsMin": [0, 0], "boundsMax": [1, 1, "x"],
          "objects": [
            { "name": "ok", "size": [1, 2, 3], "position": [1, 2], "triangles": 1e99,
              "material": { "name": "m", "baseColor": [2, -1, 0.5, 1], "roughness": "matte" },
              "problems": ["real", 5, null, ""] },
            { "size": [1, 2, 3] },
            "a string",
            { "name": "", "geometry": "x" },
            { "name": "nan", "center": [1, 2, 1e400] }
          ]
        }
        """

    @Test func fieldsOfTheWrongTypeAreDroppedOneAtATime() {
        let info = SceneManifestInfo.parse(SceneManifestTests.hostile)

        #expect(info.name == "" && info.revision == 0)
        #expect(info.size == nil)
        // Only the objects with a name survive; each keeps what was usable.
        #expect(info.objects.map(\.name) == ["ok", "nan"])
        let ok = info.objects[0]
        #expect(ok.size == [1, 2, 3])
        #expect(ok.position == [0, 0, 0])
        #expect(ok.triangles == 0)
        #expect(ok.materialHex == "#ff00bc") // out-of-range channels are clamped, not trusted
        #expect(ok.roughness == 0)
        #expect(ok.problems == ["real"])
        #expect(info.objects[1].center == nil)
    }

    @Test(arguments: [(Float(0.30000001), "0.3"), (-0.00001, "0"), (1234.5, "1234.5"), (-0.5, "-0.5"), (0.05, "0.05"), (12, "12"), (-0.0, "0")])
    func lengthsAreRoundedForReadingAndNeverSayMinusZero(value: Float, expected: String) {
        #expect(SceneManifestInfo.metres(value) == expected)
    }

    @Test func countsAreGroupedAndPlural() {
        #expect(SceneManifestInfo.count(0) == "0")
        #expect(SceneManifestInfo.count(999) == "999")
        #expect(SceneManifestInfo.count(1204) == "1,204")
        #expect(SceneManifestInfo.count(1_234_567) == "1,234,567")
        #expect(SceneManifestInfo.contents(objects: 1, triangles: 12) == "1 object · 12 tris")
        #expect(SceneManifestInfo.contents(objects: 5, triangles: 60_000) == "5 objects · 60,000 tris")
    }

    @Test func theTreePutsParentsBeforeTheirChildrenAndSurvivesALoop() throws {
        let rows = SceneManifestInfo.parse(try deskManifest()).tree
        #expect(rows.map(\.object.name) == ["top", "leg", "pivot", "floor"])
        #expect(rows.map(\.depth) == [0, 1, 0, 0])

        // A parent that is not in the scene is a root; a loop is not walked for ever.
        let odd = SceneManifestInfo.parse(#"{"objects":[{"name":"a","parent":"gone"},{"name":"b","parent":"c"},{"name":"c","parent":"b"},{"name":"d","parent":"a"}]}"#)
        #expect(odd.tree.map(\.object.name) == ["a", "d"])
    }

    @Test func theDrawListIsWhatTheViewportNeedsAndNothingItShouldNotFetch() throws {
        let list = SceneDrawList.parse(try deskManifest())
        #expect(list.objects.map(\.name) == ["top", "leg", "pivot", "floor"])
        #expect(list.objects.map(\.index) == [0, 1, 2, 3])
        // The empty has no geometry and the hidden floor's is not fetched.
        #expect(list.objects.map(\.geometry) == [deskHashes.top, deskHashes.leg, nil, nil])
        #expect(list.wanted == [deskHashes.top, deskHashes.leg])
        #expect(!list.bounds.empty)
        close(list.bounds.max, [0.3, 0.6, 0.77], 1e-6)

        let top = list.objects[0]
        #expect(top.albedo?.count == 3)
        close(Double(top.gloss), 0.4, 1e-6)
        #expect(!top.mirrored)
        close(top.matrix.transformPoint(Vec3(0, 0, 0)), [0, 0, 0.75])
        // No material: the default grey, with the default gloss.
        #expect(list.objects[1].albedo == nil)
        #expect(list.objects[1].gloss == 0.25)
        #expect(list.objects[1].emission == [0, 0, 0])
    }

    @Test func aDrawListTrustsNothingAboutAManifest() {
        let hostile = SceneDrawList.parse(SceneManifestTests.hostile)
        // Every object is kept so indices stay the manifest's; none names fetchable geometry.
        #expect(hostile.objects.count == 4)
        #expect(hostile.wanted.isEmpty)
        #expect(hostile.bounds.empty)
        #expect(hostile.objects[0].matrix == .identity)
        #expect(hostile.objects[0].albedo == [2, -1, 0.5])

        let mirrored = SceneDrawList.parse(#"{"objects":[{"name":"m","matrix":[-1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1],"geometry":"../../etc/passwd"},{"name":"short","matrix":[1,2,3]}]}"#)
        #expect(mirrored.objects[0].mirrored)
        #expect(mirrored.objects[0].geometry == nil)
        #expect(mirrored.objects[1].matrix == .identity)
    }

    @Test func theClearColourIsEncodedAndTheModesAreTheShaders() {
        close(Double(SceneStyle.encode(0)), 0)
        close(Double(SceneStyle.encode(1)), 1, 1e-6)
        close(Double(SceneStyle.encode(0.2140411)), 0.5, 1e-4)
        #expect(SceneShading.allCases.map(\.rawValue) == [0, 1, 2, 3])
        #expect(SceneShading.allCases.map(\.label) == ["lit", "clay", "wireframe", "normals"])
    }
}

/// Serves the recorded desk's geometry, and counts what was asked for.
private final class BlobShelf: Sendable {
    private let asked = Locked<[String]>([])
    private let broken: Set<String>

    init(broken: Set<String> = []) { self.broken = broken }

    var requests: [String] { asked.withLock { $0 } }

    var fetch: SceneBlobFetch {
        { [self] sceneId, hash in
            asked.withLock { $0.append("\(sceneId)/\(hash)") }
            if broken.contains(hash) { return Data("not geometry".utf8) }
            return try? fixture("scene/\(hash).sgeo")
        }
    }
}

@MainActor
@Suite struct SceneStageTests {
    @Test func loadingFetchesOnlyWhatIsDrawnAndFramesTheScene() async throws {
        let shelf = BlobShelf()
        let stage = SceneStage(fetch: shelf.fetch)
        var changes = 0
        stage.onChange = { changes += 1 }
        stage.resize(width: 300, height: 400)

        let loaded = await stage.load(manifest: try deskManifest(), sceneId: "s1")

        #expect(loaded == SceneStage.Loaded(objects: 4, missing: 0, superseded: false))
        #expect(Set(shelf.requests) == ["s1/\(deskHashes.top)", "s1/\(deskHashes.leg)"])
        #expect(Set(stage.geometry.keys) == [deskHashes.top, deskHashes.leg])
        #expect(stage.geometryVersion == 1)
        #expect(changes > 0)
        // The camera looks at the middle of the desk, from far enough to see all of it.
        close(stage.camera.target, [0, 0, 0.385], 1e-6)
        let matrix = stage.viewProjection(depth: .zeroToOne).matrix
        for corner in [stage.bounds.min, stage.bounds.max] {
            let clip = matrix.transformPoint(corner)
            #expect(abs(clip.x) <= 1 && abs(clip.y) <= 1 && clip.z >= 0 && clip.z <= 1)
        }
        // The grid reaches past the subject, and the depth range holds it too.
        for corner in [stage.grid.min, stage.grid.max] {
            let depth = matrix.transformPoint(corner).z
            #expect(depth >= 0 && depth <= 1)
        }
    }

    @Test func steppingBetweenRevisionsKeepsSharedGeometryAndTheCamera() async throws {
        let shelf = BlobShelf()
        let stage = SceneStage(fetch: shelf.fetch)
        stage.resize(width: 300, height: 400)
        await stage.load(manifest: try deskManifest(), sceneId: "s1")
        stage.orbit(dx: 40, dy: 10)
        let camera = stage.camera

        // An earlier revision: only the top.
        let earlier = #"{"boundsMin":[-0.3,-0.6,0.73],"boundsMax":[0.3,0.6,0.77],"objects":[{"name":"top","geometry":"\#(deskHashes.top)"}]}"#
        await stage.load(manifest: earlier, sceneId: "s1")

        #expect(shelf.requests.count == 2) // nothing fetched again
        #expect(Set(stage.geometry.keys) == [deskHashes.top]) // and what is no longer drawn is let go
        #expect(stage.geometryVersion == 2)
        #expect(stage.camera == camera)

        // Unless the scene itself is another one.
        stage.frameOnNextLoad()
        await stage.load(manifest: earlier, sceneId: "s1")
        close(stage.camera.target, [0, 0, 0.75], 1e-6)
        #expect(stage.geometryVersion == 2)
    }

    @Test func geometryThatIsMissingOrMalformedIsNotDrawnAndIsCounted() async throws {
        let shelf = BlobShelf(broken: [deskHashes.leg])
        let stage = SceneStage(fetch: shelf.fetch)
        let loaded = await stage.load(manifest: try deskManifest(), sceneId: "s1")
        #expect(loaded.missing == 1)
        #expect(Set(stage.geometry.keys) == [deskHashes.top])
        #expect(stage.objects.count == 4)
    }

    @Test func aNewerLoadOwnsTheScene() async throws {
        // The first load is held at its fetch until the second has come and
        // gone, so which is newer is not left to the scheduler.
        let (asked, askedSignal) = AsyncStream<Void>.makeStream()
        let (release, releaseSignal) = AsyncStream<Void>.makeStream()
        let gate = Locked(false)
        let stage = SceneStage(fetch: { _, hash in
            askedSignal.yield()
            if !gate.withLock({ $0 }) { for await _ in release { break } }
            return try? fixture("scene/\(hash).sgeo")
        })
        let manifest = try deskManifest()
        let first = Task { await stage.load(manifest: manifest, sceneId: "s1") }
        for await _ in asked { break }

        let second = await stage.load(manifest: #"{"objects":[{"name":"only"}]}"#, sceneId: "s1")
        gate.withLock { $0 = true }
        releaseSignal.finish()

        #expect(!second.superseded)
        #expect(await first.value.superseded)
        #expect(stage.objects.map(\.name) == ["only"])
        #expect(stage.geometry.isEmpty)
    }

    @Test func aViewNotYetLaidOutFramesOnceItHasAShape() async throws {
        let stage = SceneStage(fetch: BlobShelf().fetch)
        await stage.load(manifest: try deskManifest(), sceneId: "s1")
        let square = stage.camera.distance
        // A phone held upright is narrow: the camera has to stand further back.
        stage.resize(width: 200, height: 600)
        #expect(stage.camera.distance > square)
        let framed = stage.camera
        // Turning the phone afterwards does not move a camera the person may have placed.
        stage.resize(width: 600, height: 200)
        #expect(stage.camera == framed)
    }

    @Test func aTapPicksTheNearestSurfaceUnderIt() async throws {
        let stage = SceneStage(fetch: BlobShelf().fetch)
        stage.resize(width: 400, height: 400)
        await stage.load(manifest: try deskManifest(), sceneId: "s1")

        func screen(_ point: Vec3) -> (x: Double, y: Double) {
            let clip = stage.viewProjection(depth: .zeroToOne).matrix.transformPoint(point)
            return ((clip.x + 1) / 2 * 400, (1 - clip.y) / 2 * 400)
        }

        for view in [SceneView.iso, .top, .front] {
            stage.setView(view)
            // From above and from the three-quarter view the desk top's middle is the top.
            if view != .front {
                let top = screen(Vec3(0, 0, 0.77))
                #expect(stage.pick(x: top.x, y: top.y) == "top")
            }
        }
        // From the front the leg stands in view below the top; beside it there is nothing.
        stage.setView(.front)
        let leg = screen(Vec3(-0.2, 0.5, 0.3))
        #expect(stage.pick(x: leg.x, y: leg.y) == "leg")
        let beside = screen(Vec3(0.2, 0.5, 0.3))
        #expect(stage.pick(x: beside.x, y: beside.y) == nil)
        // The hidden floor is under all of it and is never hit.
        stage.setView(.bottom)
        let under = screen(Vec3(0.25, 0, 0))
        #expect(stage.pick(x: under.x, y: under.y) == "top")
        #expect(stage.pick(x: 1, y: 1) == nil)
    }

    @Test func selectionShadingAndTheGridAskForAFrameOnlyWhenTheyChange() async throws {
        let stage = SceneStage(fetch: BlobShelf().fetch)
        await stage.load(manifest: try deskManifest(), sceneId: "s1")
        var changes = 0
        stage.onChange = { changes += 1 }

        stage.select("leg")
        stage.select("leg")
        stage.setShading(.clay)
        stage.setShading(.clay)
        stage.setGrid(false)
        stage.setGrid(false)
        #expect(changes == 3)
        #expect(stage.selected == "leg" && stage.shading == .clay && !stage.showsGrid)

        stage.select("")
        #expect(stage.selected == nil)
        // An object that is no longer in the scene cannot stay selected.
        stage.select("leg")
        await stage.load(manifest: #"{"objects":[{"name":"top"}]}"#, sceneId: "s1")
        #expect(stage.selected == nil)
    }
}

@MainActor
@Suite struct StudioModelTests {
    let server = StubServer()

    func seam() -> Seam { Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server) }

    func model(session: String = StubWorld.idleId, sceneId: String? = nil, path: String? = nil) -> StudioModel {
        let seam = seam()
        return StudioModel(sessionId: session, sceneId: sceneId, scenePath: path, seam: { seam })
    }

    @Test func opensOnTheNewestRevisionAndDrawsIt() async {
        let model = model()
        #expect(model.loading)
        await model.refresh()
        await model.staged()

        #expect(!model.loading)
        #expect(model.scene?.name == "table")
        #expect(model.revisions.map(\.number) == [1, 2])
        #expect(model.revision == 2 && model.atHead && model.following)
        #expect(model.info.objects.map(\.name) == ["top", "leg_1", "leg_2", "leg_3", "leg_4"])
        #expect(model.info.tree.map(\.depth) == [0, 1, 1, 1, 1])
        #expect(model.detail?.script?.contains("Mesh.Box") == true)
        // Five objects, two shapes: the legs share one blob, fetched once.
        #expect(model.stage.objects.count == 5)
        #expect(Set(model.stage.geometry.keys) == [StubScene.topHash, StubScene.legHash])
        #expect(server.exchanges.filter { $0.path.contains("/blobs/") }.count == 2)
        #expect(server.exchanges.allSatisfy { $0.status == 200 })
    }

    @Test func aSessionWithNoScenesSaysSoRatherThanLoadingForEver() async {
        let model = model(session: StubWorld.runningId)
        await model.refresh()
        #expect(!model.loading)
        #expect(model.scene == nil && model.scenes.isEmpty)
    }

    @Test func choosingARevisionStopsFollowingAndFollowingComesBack() async {
        let model = model()
        await model.refresh()

        await model.show(revision: 1)
        await model.staged()
        #expect(model.revision == 1 && !model.atHead && !model.following)
        #expect(model.info.objects.map(\.name) == ["top"])
        #expect(model.detail?.script == nil)
        #expect(Set(model.stage.geometry.keys) == [StubScene.topHash])

        // A poll must not drag an older revision someone is reading back to the head.
        await model.refresh()
        #expect(model.revision == 1)

        await model.follow()
        #expect(model.revision == 2 && model.following)
        // Choosing the head is following it.
        await model.show(revision: 1)
        await model.show(revision: 2)
        #expect(model.following)
    }

    @Test func selectionReachesTheViewportAndDoesNotOutliveItsObject() async {
        let model = model()
        await model.refresh()
        await model.staged()

        model.select("leg_3")
        #expect(model.selectedObject?.parent == "top")
        #expect(model.stage.selected == "leg_3")
        model.toggle("leg_3")
        #expect(model.selected == nil && model.stage.selected == nil)

        model.toggle("leg_2")
        await model.show(revision: 1) // before the legs existed
        #expect(model.selected == nil)
    }

    @Test func aRestoreThatCannotHappenSaysWhyAndChangesNothing() async {
        let model = model()
        await model.refresh()
        await model.show(revision: 1)

        await model.restore()

        #expect(model.error == "The stub server has no modelling engine to restore with.")
        #expect(!model.restoring)
        #expect(model.revision == 1 && !model.following)
        model.dismissError()
        #expect(model.error == nil)
    }

    /// A scripted server: the scene moves on, and a restore lands.
    func scripted(head: Locked<Int>, restore: @escaping @Sendable () -> (Int, String)) -> RoutedTransport {
        RoutedTransport { request in
            let path = request.url
            func summary(_ id: String, _ name: String, _ scenePath: String) -> String {
                #"{"id":"\#(id)","sessionId":"s","path":"\#(scenePath)","name":"\#(name)","headRevision":\#(head.withLock { $0 }),"objects":1,"triangles":12,"updatedAt":"2026-11-27T09:00:00Z"}"#
            }
            if path.hasSuffix("/scenes/session/s") {
                return (200, "[\(summary("aaaa", "table", "models/table.slopmodel")),\(summary("bbbb", "lamp", "models/lamp.slopmodel"))]")
            }
            if path.hasSuffix("/restore") { return restore() }
            if path.hasSuffix("/revisions") {
                let rows = (1...head.withLock { $0 }).map { #"{"number":\#($0),"author":"agent","kind":"exec","summary":"step \#($0)","objects":1,"triangles":12,"createdAt":"2026-11-27T09:00:00Z"}"# }
                return (200, "[\(rows.joined(separator: ","))]")
            }
            if let number = path.split(separator: "/").last.flatMap({ Int($0) }), path.contains("/revisions/") {
                let scene = path.contains("/bbbb/") ? "lamp" : "table"
                let manifest = #"{\"name\":\"\#(scene)\",\"revision\":\#(number),\"objects\":[{\"name\":\"part\#(number)\"}]}"#
                return (200, #"{"revision":{"number":\#(number),"author":"agent","kind":"exec","summary":"","objects":1,"triangles":12,"createdAt":""},"manifestJson":"\#(manifest)","script":null}"#)
            }
            return (404, "")
        }
    }

    func scriptedModel(_ transport: RoutedTransport, sceneId: String? = nil, path: String? = nil) -> StudioModel {
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        return StudioModel(sessionId: "s", sceneId: sceneId, scenePath: path, seam: { seam })
    }

    @Test func whileFollowingItMovesToEachNewRevisionAndOtherwiseStaysPut() async {
        let head = Locked(2)
        let model = scriptedModel(scripted(head: head) { (404, "") })
        await model.refresh()
        #expect(model.revision == 2)

        head.withLock { $0 = 3 }
        await model.refresh()
        #expect(model.revision == 3 && model.revisions.count == 3)
        #expect(model.info.objects.map(\.name) == ["part3"])

        await model.show(revision: 2)
        head.withLock { $0 = 4 }
        await model.refresh()
        // Not dragged along, but the timeline knows there is more, and the head is known not to be this.
        #expect(model.revision == 2 && model.revisions.count == 4 && !model.atHead)
    }

    @Test func aRestoreBecomesANewHeadAndIsFollowed() async {
        let head = Locked(3)
        let transport = scripted(head: head) {
            head.withLock { $0 = 4 }
            return (200, #"{"revision":4,"error":null}"#)
        }
        let model = scriptedModel(transport)
        await model.refresh()
        await model.show(revision: 1)

        await model.restore()

        #expect(model.error == nil)
        #expect(model.revision == 4 && model.atHead && model.following)
        #expect(model.revisions.count == 4)
        let restore = transport.calls.first { $0.url.hasSuffix("/restore") }
        #expect(restore?.method == "POST")
        #expect(restore?.url == "https://s/api/seam/scenes/aaaa/revisions/1/restore")
        #expect(restore?.headers[clientHeader] == "1")
    }

    @Test func aSceneThatIsGoneOrAServerThatDoesNotAnswerIsSaidPlainly() async {
        let head = Locked(2)
        let gone = scriptedModel(scripted(head: head) { (404, "") })
        await gone.refresh()
        await gone.show(revision: 1)
        await gone.restore()
        #expect(gone.error == "That scene no longer exists.")

        let silent = scriptedModel(scripted(head: head) { (-1, "") })
        await silent.refresh()
        await silent.show(revision: 1)
        await silent.restore()
        #expect(silent.error == "The server did not answer.")
        #expect(!silent.restoring)
    }

    @Test func opensOnTheSceneAskedForByIdOrByThePathACardKnows() async {
        let head = Locked(1)
        let byId = scriptedModel(scripted(head: head) { (404, "") }, sceneId: "BBBB")
        await byId.refresh()
        #expect(byId.scene?.name == "lamp")

        // The agent typed the path without its extension, and with a trailing slash.
        let byPath = scriptedModel(scripted(head: head) { (404, "") }, path: " models/lamp/ ")
        await byPath.refresh()
        #expect(byPath.scene?.name == "lamp")

        let unknown = scriptedModel(scripted(head: head) { (404, "") }, path: "models/chair")
        await unknown.refresh()
        #expect(unknown.scene?.name == "table")
    }

    @Test func pickingAnotherSceneShowsItsHeadAndKeepsToIt() async {
        let head = Locked(2)
        let model = scriptedModel(scripted(head: head) { (404, "") })
        await model.refresh()
        await model.show(revision: 1)
        model.select("part1")

        await model.pickScene("bbbb")

        #expect(model.scene?.name == "lamp")
        #expect(model.revision == 2 && model.following && model.selected == nil)
        #expect(model.info.name == "lamp")
        // The next poll does not go back to the first scene in the list.
        await model.refresh()
        #expect(model.scene?.name == "lamp")
    }

    @Test func aServerThatStopsAnsweringLeavesWhatIsOnScreen() async {
        let head = Locked(2)
        let transport = scripted(head: head) { (404, "") }
        let model = scriptedModel(transport)
        await model.refresh()
        transport.route { _ in (-1, "") }

        await model.refresh()
        await model.show(revision: 1)

        #expect(model.scene?.name == "table")
        #expect(model.revision == 2)
        #expect(model.info.objects.map(\.name) == ["part2"])
    }

    @Test func scenePathsMatchWithOrWithoutTheExtension() {
        #expect(sameScenePath("models/table.slopmodel", "models/table"))
        #expect(sameScenePath("models/table.slopmodel", "models/table.slopmodel/"))
        #expect(sameScenePath("models/table", "models/table.slopmodel"))
        #expect(!sameScenePath("models/table.slopmodel", "models/Table"))
        #expect(!sameScenePath("models/table.slopmodel", "table"))
    }
}

@MainActor
@Suite struct ScenePanelModelTests {
    @Test func showsTheNewestRevisionOfTheFirstSceneAndFetchesItOnce() async {
        let server = StubServer()
        let seam = Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server)
        let panel = ScenePanelModel(sessionId: StubWorld.idleId, seam: { seam })

        await panel.refresh()
        await panel.staged()
        #expect(panel.current?.name == "table")
        #expect(panel.stage.objects.count == 5)

        // Nothing moved: the next poll reads the list and nothing else.
        let before = server.exchanges.count
        await panel.refresh()
        #expect(server.exchanges.count == before + 1)
    }

    @Test func aSessionWithoutScenesShowsNothing() async {
        let server = StubServer()
        let seam = Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server)
        let panel = ScenePanelModel(sessionId: StubWorld.runningId, seam: { seam })
        await panel.refresh()
        #expect(panel.current == nil)
    }
}

@Suite struct SceneSeamTests {
    func seam(_ transport: FakeTransport) -> Seam { Seam(baseUrl: "https://s/", apiKey: "slop_k", transport: transport) }

    @Test func readsScenesOffTheSeamsOwnPaths() async throws {
        let transport = FakeTransport(
            .json(200, #"[{"id":"sc","sessionId":"se","path":"models/table.slopmodel","name":"table","headRevision":3,"objects":5,"triangles":60,"updatedAt":"2026-11-27T09:00:00.1234567+00:00"}]"#),
            .json(200, #"[{"number":1,"author":"user","kind":"revert","summary":"Restored revision 1","objects":1,"triangles":12,"createdAt":"2026-11-27T09:00:00Z"}]"#),
            .json(200, #"{"revision":{"number":3,"author":"agent","kind":"exec","summary":"","objects":5,"triangles":60,"createdAt":""},"manifestJson":"{}","script":"var a = 1;"}"#)
        )
        let seam = seam(transport)

        let scenes = try await seam.scenes("se")
        #expect(scenes == [SceneSummary(id: "sc", sessionId: "se", path: "models/table.slopmodel", name: "table", headRevision: 3, objects: 5, triangles: 60, updatedAt: "2026-11-27T09:00:00.1234567+00:00")])
        #expect(transport.url(0) == "https://s/api/seam/scenes/session/se")

        let revisions = try await seam.sceneRevisions("sc")
        #expect(revisions.first?.kind == "revert" && revisions.first?.author == "user")
        #expect(transport.url(1) == "https://s/api/seam/scenes/sc/revisions")

        let detail = try await seam.sceneRevision("sc", 3)
        #expect(detail?.script == "var a = 1;" && detail?.manifestJson == "{}")
        #expect(transport.url(2) == "https://s/api/seam/scenes/sc/revisions/3")
    }

    /// A server from before modelling has none of these routes.
    @Test func anOlderServerHasNoScenesRatherThanAnError() async throws {
        let seam = seam(FakeTransport(.json(404)))
        #expect(try await seam.scenes("se").isEmpty)
        #expect(try await seam.sceneRevisions("sc").isEmpty)
        #expect(try await seam.sceneRevision("sc", 1) == nil)
        #expect(try await seam.restoreSceneRevision("sc", 1) == nil)
    }

    @Test func buildsTheOwnerOnlyBinaryRoutes() {
        let seam = seam(FakeTransport())
        #expect(seam.sceneBlobUrl("sc", hash: "ab12") == "https://s/scenes/sc/blobs/ab12")
        #expect(seam.sceneThumbnailUrl("sc", revision: 7) == "https://s/scenes/sc/revisions/7/thumbnail.png")
        // Nothing a manifest says can leave the route it is put in.
        #expect(seam.sceneBlobUrl("sc", hash: "../x?y") == "https://s/scenes/sc/blobs/..%2Fx%3Fy")
    }
}

@MainActor
@Suite struct StudioRouteTests {
    let session = "0199aa00-0000-7000-8000-000000000001"
    let scene = "0199aa00-0000-7000-8000-0000000000c1"

    @Test func theWebsStudioLinksOpenTheStudioOverItsSession() {
        #expect(resolveLink("/session/\(session)/studio", baseUrl: nil) == .studio(sessionId: session, sceneId: nil, path: nil))
        #expect(resolveLink("session/\(session)/studio?scene=\(scene.uppercased())", baseUrl: nil) == .studio(sessionId: session, sceneId: scene, path: nil))
        #expect(
            resolveLink("https://slop.example.com/session/\(session)/studio?path=models%2Ftable", baseUrl: "https://slop.example.com")
                == .studio(sessionId: session, sceneId: nil, path: "models/table")
        )
        // A scene id that is not an id is ignored, not passed on.
        #expect(resolveLink("/session/\(session)/studio?scene=1%20or%201", baseUrl: nil) == .studio(sessionId: session, sceneId: nil, path: nil))
        #expect(resolveLink("/session/\(session)", baseUrl: nil) == .session(id: session))

        let router = Router()
        router.tab = .settings
        #expect(router.open(.studio(sessionId: session, sceneId: scene, path: nil)))
        #expect(router.tab == .sessions)
        #expect(router.sessions == [.session(id: session), .studio(sessionId: session, sceneId: scene, path: nil)])
    }

    @Test func theDeepLinkOpensTheStudioToo() throws {
        let router = Router()
        #expect(router.open(url: try #require(URL(string: "slopcoder://session/\(session)/studio?path=models%2Ftable"))))
        #expect(router.sessions == [.session(id: session), .studio(sessionId: session, sceneId: nil, path: "models/table")])
        #expect(router.open(url: try #require(URL(string: "slopcoder://session/\(session)"))))
        #expect(router.sessions == [.session(id: session)])
    }

    @Test func aCardKnowsWhichSessionItIsIn() {
        let router = Router()
        #expect(router.currentSessionId == nil)
        router.push(.session(id: "parent"))
        #expect(router.currentSessionId == "parent")
        // A sub-session opened over its parent is the session the card is in.
        router.push(.session(id: "child"))
        router.push(.reviews(sessionId: "child"))
        #expect(router.currentSessionId == "child")
        router.tab = .artifacts
        #expect(router.currentSessionId == nil)
    }
}

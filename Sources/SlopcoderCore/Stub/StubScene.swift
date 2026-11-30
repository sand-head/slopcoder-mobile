// The stub's one 3D scene: a table, modelled in two revisions (the top, then
// the legs), in the idle session. Enough for the Studio to have something to
// draw, step through and select, with no modelling engine anywhere.

import Foundation

enum StubScene {
    static let id = "0199aa00-0000-7000-8000-0000000000c1"
    static let path = "models/table.slopmodel"
    static let topHash = String(repeating: "a1", count: 32)
    static let legHash = String(repeating: "b2", count: 32)

    static var summary: SceneSummary {
        SceneSummary(
            id: id, sessionId: StubWorld.idleId, path: path, name: "table",
            headRevision: 2, objects: 5, triangles: 60, updatedAt: StubWorld.morning
        )
    }

    static let revisions = [
        SceneRevisionSummary(number: 1, author: "agent", kind: "create", summary: "Added top", objects: 1, triangles: 12, createdAt: StubWorld.morning),
        SceneRevisionSummary(number: 2, author: "agent", kind: "exec", summary: "Added four legs", objects: 5, triangles: 60, createdAt: StubWorld.morning),
    ]

    static let script = """
        foreach (var (x, y) in new[] { (0.55, 0.3), (-0.55, 0.3), (0.55, -0.3), (-0.55, -0.3) })
            Scene.Add(Mesh.Box(0.05, 0.05, 0.71), $"leg_{x}_{y}").MoveTo(x, y, 0.355);
        """

    static func detail(_ number: Int) -> SceneRevisionDetail? {
        guard let revision = revisions.first(where: { $0.number == number }) else { return nil }
        return SceneRevisionDetail(revision: revision, manifestJson: manifest(number).serialized(), script: number == 2 ? script : nil)
    }

    static func blob(_ hash: String) -> Data? {
        switch hash {
        case topHash: return box(1.2, 0.7, 0.04)
        case legHash: return box(0.05, 0.05, 0.71)
        default: return nil
        }
    }

    private static func manifest(_ number: Int) -> JSONValue {
        func object(_ name: String, _ hash: String, at p: [Double], size: [Double], parent: String? = nil, material: JSONValue? = nil) -> JSONValue {
            var fields: [(String, JSONValue)] = [
                ("name", .string(name)),
                ("matrix", [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, .number(p[0]), .number(p[1]), .number(p[2]), 1]),
                ("geometry", .string(hash)), ("visible", true),
                ("triangles", 12), ("faces", 6), ("vertices", 8),
                ("size", .array(size.map(JSONValue.number))), ("center", .array(p.map(JSONValue.number))),
                ("position", .array(p.map(JSONValue.number))), ("rotationEuler", [0, 0, 0]), ("scale", [1, 1, 1]),
            ]
            if let parent { fields.append(("parent", .string(parent))) }
            if let material { fields.append(("material", material)) }
            return .object(JSONObject(fields))
        }
        let oak: JSONValue = ["name": "oak", "baseColor": [0.4341537, 0.25415218, 0.10224175, 1], "metallic": 0, "roughness": 0.6, "emission": [0, 0, 0]]
        var objects = [object("top", topHash, at: [0, 0, 0.73], size: [1.2, 0.7, 0.04], material: oak)]
        if number >= 2 {
            for (index, (x, y)) in [(0.55, 0.3), (-0.55, 0.3), (0.55, -0.3), (-0.55, -0.3)].enumerated() {
                objects.append(object("leg_\(index + 1)", legHash, at: [x, y, 0.355], size: [0.05, 0.05, 0.71], parent: "top"))
            }
        }
        return [
            "version": 1, "name": "table", "revision": .number(Double(number)),
            "boundsMin": number >= 2 ? [-0.6, -0.35, 0] : [-0.6, -0.35, 0.71], "boundsMax": [0.6, 0.35, 0.75],
            "triangles": number >= 2 ? 60 : 12, "objects": .array(objects),
        ]
    }

    /// A box centred on its own origin, as the engine's `GeometryBlob` lays one
    /// out: six flat faces with four corners each, wound counter-clockwise seen
    /// from outside, and the twelve edges.
    static func box(_ width: Double, _ depth: Double, _ height: Double) -> Data {
        let h = [Float(width / 2), Float(depth / 2), Float(height / 2)]
        // Each face: its normal, and the two axes that span it (u × v = normal).
        let faces: [(n: [Float], u: [Float], v: [Float])] = [
            ([1, 0, 0], [0, 1, 0], [0, 0, 1]), ([-1, 0, 0], [0, 0, 1], [0, 1, 0]),
            ([0, 1, 0], [0, 0, 1], [1, 0, 0]), ([0, -1, 0], [1, 0, 0], [0, 0, 1]),
            ([0, 0, 1], [1, 0, 0], [0, 1, 0]), ([0, 0, -1], [0, 1, 0], [1, 0, 0]),
        ]
        var positions: [Float] = [], normals: [Float] = [], edges: [Float] = []
        var indices: [UInt32] = []
        for (index, face) in faces.enumerated() {
            for (su, sv) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                for axis in 0..<3 { positions.append((face.n[axis] + face.u[axis] * su + face.v[axis] * sv) * h[axis]) }
                normals += face.n
            }
            let base = UInt32(index * 4)
            indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        for axis in 0..<3 {
            let a = (axis + 1) % 3, b = (axis + 2) % 3
            for (sa, sb) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] as [(Float, Float)] {
                for end in [-1, 1] as [Float] {
                    var point: [Float] = [0, 0, 0]
                    point[axis] = end * h[axis]
                    point[a] = sa * h[a]
                    point[b] = sb * h[b]
                    edges += point
                }
            }
        }

        var data = Data("SGEO".utf8)
        func put(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: [1, 0, 0, 0]) // version, flags
        put(24)
        put(UInt32(indices.count))
        put(UInt32(edges.count / 3))
        put(0)
        for value in [-h[0], -h[1], -h[2], h[0], h[1], h[2]] + positions + normals { put(value.bitPattern) }
        for index in indices { put(index) }
        for value in edges { put(value.bitPattern) }
        return data
    }
}

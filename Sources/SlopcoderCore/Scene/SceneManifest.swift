// Reading a scene manifest: the modelling engine's viewer snapshot
// (`SceneSnapshot` in SlopCoder.Modeling), as JSON.
//
// Two readings of the same text. `SceneManifestInfo` is what the outliner and
// the inspector say (a port of the web's `SceneManifest.cs`); `SceneDrawList`
// is what the viewport draws (the object half of `viewport.mjs`'s `load`).
//
// The manifest was written by a process that runs agent scripts, so nothing in
// it is assumed to be the type it should be: a field of the wrong shape is
// dropped on its own, and text that is not a manifest is an empty scene.

import Foundation

/// One object of a scene, as the outliner and the inspector show it.
public struct SceneObjectInfo: Equatable, Sendable, Identifiable {
    public var name: String
    public var parent: String?
    public var visible: Bool
    public var hasGeometry: Bool
    public var triangles: Int
    public var faces: Int
    public var vertices: Int
    /// World-space size and centre; nil for an empty.
    public var size: [Float]?
    public var center: [Float]?
    public var position: [Float]
    public var rotationEuler: [Float]
    public var scale: [Float]
    public var materialName: String?
    /// The base colour as sRGB hex, `#rrggbb`.
    public var materialHex: String?
    public var metallic: Float
    public var roughness: Float
    /// What validation found wrong with the mesh.
    public var problems: [String]

    public var id: String { name }
}

/// An object and how deep it sits under its parents.
public struct SceneTreeRow: Equatable, Sendable, Identifiable {
    public var object: SceneObjectInfo
    public var depth: Int
    public var id: String { object.name }
}

public struct SceneManifestInfo: Equatable, Sendable {
    public var name: String
    public var revision: Int
    public var boundsMin: [Float]?
    public var boundsMax: [Float]?
    public var triangles: Int
    public var objects: [SceneObjectInfo]

    public static let empty = SceneManifestInfo(name: "", revision: 0, boundsMin: nil, boundsMax: nil, triangles: 0, objects: [])

    /// The scene's overall size, or nil when it is empty.
    public var size: [Float]? {
        guard let lo = boundsMin, let hi = boundsMax else { return nil }
        return [hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]]
    }

    /// The objects validation found something wrong with.
    public var flagged: [SceneObjectInfo] { objects.filter { !$0.problems.isEmpty } }

    public static func parse(_ json: String?) -> SceneManifestInfo {
        guard let json, case .object(let root)? = JSONValue.parse(json) else { return empty }
        var objects: [SceneObjectInfo] = []
        for item in root["objects"]?.array ?? [] {
            guard case .object(let object) = item, let name = object["name"]?.string, !name.isEmpty else { continue }
            let material = object["material"]?.object
            objects.append(SceneObjectInfo(
                name: name,
                parent: object["parent"]?.string,
                visible: object["visible"]?.bool != false,
                hasGeometry: !(object["geometry"]?.string ?? "").isEmpty,
                triangles: int32(object["triangles"]), faces: int32(object["faces"]), vertices: int32(object["vertices"]),
                size: floats(object["size"], 3), center: floats(object["center"], 3),
                position: floats(object["position"], 3) ?? [0, 0, 0],
                rotationEuler: floats(object["rotationEuler"], 3) ?? [0, 0, 0],
                scale: floats(object["scale"], 3) ?? [1, 1, 1],
                materialName: material?["name"]?.string,
                materialHex: floats(material?["baseColor"], 4).map(hex),
                metallic: number(material?["metallic"]),
                roughness: number(material?["roughness"]),
                problems: (object["problems"]?.array ?? []).compactMap { $0.string }.filter { !$0.isEmpty }
            ))
        }
        return SceneManifestInfo(
            name: root["name"]?.string ?? "", revision: int32(root["revision"]),
            boundsMin: floats(root["boundsMin"], 3), boundsMax: floats(root["boundsMax"], 3),
            triangles: int32(root["triangles"]), objects: objects
        )
    }

    /// The objects as a tree, parents before their children, with each one's depth.
    public var tree: [SceneTreeRow] {
        let names = Set(objects.map(\.name))
        var children: [String: [SceneObjectInfo]] = [:]
        for object in objects {
            if let parent = object.parent, names.contains(parent) { children[parent, default: []].append(object) }
        }
        var seen = Set<String>()
        var rows: [SceneTreeRow] = []
        func walk(_ node: SceneObjectInfo, _ depth: Int) {
            // A manifest is data from elsewhere: a parent loop must not hang the screen.
            guard depth <= 32, seen.insert(node.name).inserted else { return }
            rows.append(SceneTreeRow(object: node, depth: depth))
            for child in children[node.name] ?? [] { walk(child, depth + 1) }
        }
        for root in objects where root.parent == nil || !names.contains(root.parent ?? "") { walk(root, 0) }
        return rows
    }

    // MARK: reading

    static func int32(_ value: JSONValue?) -> Int {
        guard let number = value?.double, number.isFinite, number == number.rounded(), abs(number) <= 2_147_483_647 else { return 0 }
        return Int(number)
    }

    static func single(_ value: JSONValue?) -> Float? {
        guard let number = value?.double else { return nil }
        let narrowed = Float(number)
        return narrowed.isFinite ? narrowed : nil
    }

    static func number(_ value: JSONValue?) -> Float { single(value) ?? 0 }

    /// Exactly `count` finite numbers, or nothing.
    static func floats(_ value: JSONValue?, _ count: Int) -> [Float]? {
        guard let items = value?.array, items.count == count else { return nil }
        var out: [Float] = []
        for item in items {
            guard let number = single(item) else { return nil }
            out.append(number)
        }
        return out
    }

    /// A linear colour as the sRGB hex a swatch and a person both want.
    static func hex(_ linear: [Float]) -> String {
        func channel(_ value: Float) -> String {
            let v = min(max(value, 0), 1)
            let srgb = v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055
            let byte = Int((min(max(srgb, 0), 1) * 255).rounded(.toNearestOrEven))
            return (byte < 16 ? "0" : "") + String(byte, radix: 16)
        }
        return "#\(channel(linear[0]))\(channel(linear[1]))\(channel(linear[2]))"
    }

    // MARK: wording

    /// "1.2 × 0.7 × 0.75 m".
    public static func dimensions(_ size: [Float]?) -> String {
        guard let size, size.count == 3 else { return "—" }
        return "\(metres(size[0])) × \(metres(size[1])) × \(metres(size[2])) m"
    }

    /// "(0.55, -0.3, 0.355)".
    public static func triple(_ values: [Float]?) -> String {
        guard let values, values.count == 3 else { return "—" }
        return "(\(metres(values[0])), \(metres(values[1])), \(metres(values[2])))"
    }

    /// A number to four places at most, and never "-0".
    public static func metres(_ value: Float) -> String {
        guard value.isFinite else { return "—" }
        let rounded = (Double(value) * 10000).rounded(.toNearestOrEven) / 10000
        if abs(rounded) >= 1e15 { return String(rounded) }
        let negative = rounded < 0
        let scaled = Int((abs(rounded) * 10000).rounded())
        var fraction = String(scaled % 10000)
        fraction = String(repeating: "0", count: 4 - fraction.count) + fraction
        while fraction.hasSuffix("0") { fraction.removeLast() }
        let text = "\(scaled / 10000)" + (fraction.isEmpty ? "" : ".\(fraction)")
        return negative && text != "0" ? "-\(text)" : text
    }

    /// "1,234": a count the way the inspector writes it.
    public static func count(_ value: Int) -> String {
        let digits = String(abs(value))
        var out = ""
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { out.append(",") }
            out.append(digit)
        }
        return value < 0 ? "-\(out)" : out
    }

    /// "3 objects · 1,204 tris".
    public static func contents(objects: Int, triangles: Int) -> String {
        "\(count(objects)) object\(objects == 1 ? "" : "s") · \(count(triangles)) tris"
    }
}

/// One object as the viewport draws it.
public struct SceneDrawObject: Equatable, Sendable {
    /// Its place in the manifest.
    public var index: Int
    public var name: String
    /// The hash of its geometry; nil for an empty, a hidden object, or a name that is not a hash.
    public var geometry: String?
    public var matrix: Mat4
    /// The inverse transpose of the matrix's upper 3×3, nine numbers.
    public var normalMatrix: [Float]
    /// The transform mirrors, which reverses which way triangles wind on screen.
    public var mirrored: Bool
    /// Linear RGB; nil where there is no material and the default grey shows.
    public var albedo: [Float]?
    public var emission: [Float]
    public var gloss: Float
}

public struct SceneDrawList: Equatable, Sendable {
    public var objects: [SceneDrawObject]
    public var bounds: SceneBounds

    public static let empty = SceneDrawList(objects: [], bounds: .unit)

    /// The geometry the visible objects need, each hash once.
    public var wanted: Set<String> { Set(objects.compactMap(\.geometry)) }

    public static func parse(_ json: String?) -> SceneDrawList {
        guard let json, case .object(let root)? = JSONValue.parse(json) else { return empty }
        var objects: [SceneDrawObject] = []
        for (index, item) in (root["objects"]?.array ?? []).enumerated() {
            guard case .object(let object) = item else { continue }
            let matrix = doubles(object["matrix"], 16).map(Mat4.init) ?? .identity
            let normal = matrix.normalMatrix
            let material = object["material"]?.object
            let hash = object["geometry"]?.string
            objects.append(SceneDrawObject(
                index: index,
                name: object["name"]?.string ?? "",
                geometry: object["visible"]?.bool == false ? nil : hash.flatMap { SceneGeometry.isHash($0) ? $0 : nil },
                matrix: matrix,
                normalMatrix: normal.matrix.map { Float($0) },
                mirrored: normal.determinant < 0,
                albedo: components(material?["baseColor"]),
                emission: components(material?["emission"]) ?? [0, 0, 0],
                gloss: material == nil ? 0.25 : 1 - SceneManifestInfo.number(material?["roughness"])
            ))
        }
        var bounds = SceneBounds.unit
        if let lo = SceneManifestInfo.floats(root["boundsMin"], 3), let hi = SceneManifestInfo.floats(root["boundsMax"], 3) {
            bounds = SceneBounds(
                min: Vec3(Double(lo[0]), Double(lo[1]), Double(lo[2])),
                max: Vec3(Double(hi[0]), Double(hi[1]), Double(hi[2]))
            )
        }
        return SceneDrawList(objects: objects, bounds: bounds)
    }

    private static func doubles(_ value: JSONValue?, _ count: Int) -> [Double]? {
        guard let items = value?.array, items.count == count else { return nil }
        var out: [Double] = []
        for item in items {
            guard let number = item.double, Float(number).isFinite else { return nil }
            out.append(number)
        }
        return out
    }

    /// The first three of at least three finite numbers.
    private static func components(_ value: JSONValue?) -> [Float]? {
        guard let items = value?.array, items.count >= 3 else { return nil }
        var out: [Float] = []
        for item in items.prefix(3) {
            guard let number = SceneManifestInfo.single(item) else { return nil }
            out.append(number)
        }
        return out
    }
}

/// The viewport's colours. Linear RGB, as the shaders take them.
public enum SceneStyle {
    public static let clay: [Float] = [0.55, 0.55, 0.56]
    public static let selectedEdge: [Float] = [0.05, 0.30, 0.95]
    public static let edge: [Float] = [0.02, 0.02, 0.03]

    public static func background(dark: Bool) -> [Float] { dark ? [0.075, 0.078, 0.09] : [0.90, 0.91, 0.93] }
    public static func grid(dark: Bool) -> [Float] { dark ? [0.24, 0.25, 0.28] : [0.62, 0.64, 0.67] }

    /// Linear to sRGB, for the one colour the shaders do not write: the clear colour.
    public static func encode(_ linear: Float) -> Float {
        linear <= 0.0031308 ? linear * 12.92 : 1.055 * powf(linear, 1 / 2.4) - 0.055
    }
}

/// How surfaces are shaded. The raw values are the shader's mode numbers.
public enum SceneShading: Int, CaseIterable, Sendable {
    case lit = 0, clay = 1, wireframe = 2, normals = 3

    public var label: String {
        switch self {
        case .lit: return "lit"
        case .clay: return "clay"
        case .wireframe: return "wireframe"
        case .normals: return "normals"
        }
    }
}

// One object's geometry, as the modelling engine writes it (`SGEO`,
// `GeometryBlob` in SlopCoder.Modeling), ported from `viewport-core.mjs`.
//
// Little-endian, every section 4-byte aligned:
//
//     "SGEO" u16 version u16 flags  i32 vertexCount  i32 indexCount  i32 edgePointCount
//     f32[3] boundsMin  f32[3] boundsMax                                   (48 bytes so far)
//     f32[3] × vertexCount     positions
//     f32[3] × vertexCount     normals
//     u32    × indexCount      triangle indices
//     f32[3] × edgePointCount  polygon-edge segments, two points each
//
// The bytes came out of a process that runs agent-written scripts, so nothing
// about them is taken on trust: a blob is exactly the size it declares and no
// index points past its vertices, or it is not drawn.

import Foundation

public struct SceneGeometryError: Error, Equatable, Sendable, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct SceneGeometry: Equatable, Sendable {
    /// Bytes before the first array.
    public static let headerSize = 48

    public let vertexCount: Int
    public let indexCount: Int
    public let edgePointCount: Int
    /// x, y, z per vertex.
    public let positions: [Float]
    public let normals: [Float]
    public let indices: [UInt32]
    /// Two points per polygon edge, x, y, z each.
    public let edges: [Float]
    public let boundsMin: [Float]
    public let boundsMax: [Float]

    /// How much memory the arrays hold, for a cache to count.
    public var byteCount: Int { vertexCount * 24 + indexCount * 4 + edgePointCount * 12 }

    public init(_ data: Data) throws {
        // Rebased, so offsets are from zero whatever slice was handed in.
        let bytes = [UInt8](data)
        guard bytes.count >= SceneGeometry.headerSize,
              bytes[0] == 0x53, bytes[1] == 0x47, bytes[2] == 0x45, bytes[3] == 0x4f, // "SGEO"
              bytes[4] == 1, bytes[5] == 0
        else { throw SceneGeometryError("not a geometry blob") }

        func int32(_ offset: Int) -> Int {
            let raw = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
                | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
            return Int(Int32(bitPattern: raw))
        }
        func float(_ offset: Int) -> Float {
            Float(bitPattern: UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
                | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24)
        }

        let vertices = int32(8), indexTotal = int32(12), edgePoints = int32(16)
        guard vertices >= 0, indexTotal >= 0, edgePoints >= 0, indexTotal % 3 == 0 else {
            throw SceneGeometryError("geometry blob declares impossible sizes")
        }
        // Three counts below 2^31 cannot overflow a 64-bit sum.
        let expected = SceneGeometry.headerSize + vertices * 24 + indexTotal * 4 + edgePoints * 12
        guard expected == bytes.count else { throw SceneGeometryError("geometry blob is the wrong size") }

        var offset = SceneGeometry.headerSize
        func floats(_ count: Int) -> [Float] {
            var out = [Float](repeating: 0, count: count)
            for i in 0..<count { out[i] = float(offset + i * 4) }
            offset += count * 4
            return out
        }
        let readPositions = floats(vertices * 3)
        let readNormals = floats(vertices * 3)
        var readIndices = [UInt32](repeating: 0, count: indexTotal)
        for i in 0..<indexTotal {
            let at = offset + i * 4
            let index = UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
            // An index past the vertex list would read whatever follows it in GPU memory.
            guard index < UInt32(vertices) else { throw SceneGeometryError("geometry blob has an index out of range") }
            readIndices[i] = index
        }
        offset += indexTotal * 4
        let readEdges = floats(edgePoints * 3)

        vertexCount = vertices
        indexCount = indexTotal
        edgePointCount = edgePoints
        positions = readPositions
        normals = readNormals
        indices = readIndices
        edges = readEdges
        boundsMin = [float(24), float(28), float(32)]
        boundsMax = [float(36), float(40), float(44)]
    }

    /// Whether `hash` is what a geometry blob is named by: 64 lowercase hex
    /// digits. It becomes a file name in a URL, so anything else is not fetched.
    public static func isHash(_ hash: String) -> Bool {
        hash.utf8.count == 64 && hash.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

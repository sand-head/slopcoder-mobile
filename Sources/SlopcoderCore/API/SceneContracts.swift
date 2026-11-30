// 3D scenes on the wire, ported from `SlopCoder.Contracts/ISceneApi.cs`.
//
// Geometry and pictures are not here: they are binary, named by content, and
// served by plain owner-only routes (`Seam.sceneBlobUrl`,
// `Seam.sceneThumbnailUrl`, `Seam.sceneRenderUrl`).

import Foundation

/// A 3D scene a session's agents have been modelling, as a card.
public struct SceneSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var sessionId: String
    /// The scene document's path in the session's workspace.
    public var path: String
    public var name: String
    /// The newest revision the server holds.
    public var headRevision: Int
    public var objects: Int
    public var triangles: Int
    public var updatedAt: String

    public init(
        id: String = "", sessionId: String = "", path: String = "", name: String = "",
        headRevision: Int = 0, objects: Int = 0, triangles: Int = 0, updatedAt: String = ""
    ) {
        self.id = id
        self.sessionId = sessionId
        self.path = path
        self.name = name
        self.headRevision = headRevision
        self.objects = objects
        self.triangles = triangles
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(.id) ?? ""
        sessionId = c.lenient(.sessionId) ?? ""
        path = c.lenient(.path) ?? ""
        name = c.lenient(.name) ?? ""
        headRevision = c.lenient(.headRevision) ?? 0
        objects = c.lenient(.objects) ?? 0
        triangles = c.lenient(.triangles) ?? 0
        updatedAt = c.lenient(.updatedAt) ?? ""
    }
}

/// One revision on a scene's timeline.
public struct SceneRevisionSummary: Codable, Hashable, Sendable, Identifiable {
    public var number: Int
    /// A sub-session's id, "agent", or "user".
    public var author: String
    /// "create", "exec" or "revert".
    public var kind: String
    public var summary: String
    public var objects: Int
    public var triangles: Int
    public var createdAt: String

    public var id: Int { number }

    public init(
        number: Int = 0, author: String = "", kind: String = "", summary: String = "",
        objects: Int = 0, triangles: Int = 0, createdAt: String = ""
    ) {
        self.number = number
        self.author = author
        self.kind = kind
        self.summary = summary
        self.objects = objects
        self.triangles = triangles
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = c.lenient(.number) ?? 0
        author = c.lenient(.author) ?? ""
        kind = c.lenient(.kind) ?? ""
        summary = c.lenient(.summary) ?? ""
        objects = c.lenient(.objects) ?? 0
        triangles = c.lenient(.triangles) ?? 0
        createdAt = c.lenient(.createdAt) ?? ""
    }
}

/// A revision ready to draw: the viewer manifest (objects, world transforms,
/// materials, and the hashes of the geometry to fetch) and the script that
/// produced it, when one did.
public struct SceneRevisionDetail: Codable, Hashable, Sendable {
    public var revision: SceneRevisionSummary
    public var manifestJson: String
    public var script: String?

    public init(revision: SceneRevisionSummary = SceneRevisionSummary(), manifestJson: String = "", script: String? = nil) {
        self.revision = revision
        self.manifestJson = manifestJson
        self.script = script
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = c.lenient(.revision) ?? SceneRevisionSummary()
        manifestJson = c.lenient(.manifestJson) ?? ""
        script = c.lenient(.script)
    }
}

/// Restoring can fail for reasons the person can act on, so they travel as data.
public struct SceneRestoreResult: Codable, Hashable, Sendable {
    public var revision: Int?
    public var error: String?

    public init(revision: Int? = nil, error: String? = nil) {
        self.revision = revision
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = c.lenient(.revision)
        error = c.lenient(.error)
    }
}

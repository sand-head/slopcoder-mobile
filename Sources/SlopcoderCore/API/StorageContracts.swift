// The Storage page's wire types: what slopcoder's data takes up on the server,
// and who the caller is.
//
// `GET /api/seam/admin/storage` answers a `StorageReport` to an admin, 403 to
// anyone else and 404 on a server from before it. `GET /api/seam/me` answers a
// `CurrentUser`, 404 on an older server. Neither has an enum. Every field is
// lenient, as in `UsageContracts.swift`: a field a newer server renames or an
// older one never sent becomes its default, never a failed page.
//
// Hand-ported from `src/SlopCoder.Contracts/IStorageApi.cs`; `docs/storage.md`
// in the slopcoder repo says how each figure is measured.
//
// Sizes are bytes, a C# `long`. `Int` is 64 bits on every platform this
// builds for, so they are held as `Int`.

import Foundation

/// One measurement of everything slopcoder keeps on disk.
public struct StorageReport: Codable, Hashable, Sendable {
    /// When the figures were measured (ISO 8601). Nil when nothing has been yet.
    /// `disk` is not part of the measurement: the server reads it afresh on every
    /// request, so it is current even while the first measurement runs.
    public var measuredAt: String?
    /// A measurement is running; the figures are the previous one's, if any.
    public var measuring: Bool
    public var totalBytes: Int
    /// The filesystem the data lives on, when the server could read it.
    public var disk: StorageDisk?
    /// The parts, in the server's order. The first is the shared workspaces.
    public var categories: [StorageCategory]
    /// Why `disk` is nil, in words for an admin (a setting to make, say). Nil otherwise.
    public var diskProblem: String?

    public init(
        measuredAt: String? = nil, measuring: Bool = false, totalBytes: Int = 0,
        disk: StorageDisk? = nil, categories: [StorageCategory] = [], diskProblem: String? = nil
    ) {
        self.measuredAt = measuredAt
        self.measuring = measuring
        self.totalBytes = totalBytes
        self.disk = disk
        self.categories = categories
        self.diskProblem = diskProblem
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        measuredAt = c.lenient(.measuredAt).flatMap { (text: String) in text.isEmpty ? nil : text }
        measuring = c.lenient(.measuring) ?? false
        totalBytes = max(0, c.lenient(.totalBytes) ?? 0)
        disk = c.lenient(.disk)
        categories = c.lenient(.categories) ?? []
        diskProblem = c.lenient(.diskProblem).flatMap { (text: String) in text.isEmpty ? nil : text }
    }
}

public struct StorageDisk: Codable, Hashable, Sendable {
    public var label: String
    public var totalBytes: Int
    public var freeBytes: Int

    public init(label: String = "", totalBytes: Int = 0, freeBytes: Int = 0) {
        self.label = label
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = c.lenient(.label) ?? ""
        totalBytes = max(0, c.lenient(.totalBytes) ?? 0)
        freeBytes = max(0, c.lenient(.freeBytes) ?? 0)
    }

    /// Whatever is not free, slopcoder's or not. Never negative, never more than the disk.
    public var usedBytes: Int { max(0, totalBytes - min(freeBytes, totalBytes)) }
}

/// One kind of thing slopcoder keeps: the shared workspaces, session
/// workspaces, the database, caches — whatever the server measures.
public struct StorageCategory: Codable, Hashable, Sendable {
    public var key: String
    public var label: String
    public var description: String?
    public var bytes: Int
    /// The size is an estimate (a measurement that was cut short, a sample).
    public var approximate: Bool
    /// Why this part could not be measured, or measured fully, in words.
    public var problem: String?
    /// The largest things inside, biggest first.
    public var items: [StorageItem]

    /// The one category the page gives pride of place: each owner's shared home.
    public static let sharedWorkspacesKey = "shared-workspaces"

    public init(
        key: String = "", label: String = "", description: String? = nil, bytes: Int = 0,
        approximate: Bool = false, problem: String? = nil, items: [StorageItem] = []
    ) {
        self.key = key
        self.label = label
        self.description = description
        self.bytes = bytes
        self.approximate = approximate
        self.problem = problem
        self.items = items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lenient(.key) ?? ""
        label = c.lenient(.label) ?? ""
        description = c.lenient(.description).flatMap { (text: String) in text.isEmpty ? nil : text }
        bytes = max(0, c.lenient(.bytes) ?? 0)
        approximate = c.lenient(.approximate) ?? false
        problem = c.lenient(.problem).flatMap { (text: String) in text.isEmpty ? nil : text }
        items = c.lenient(.items) ?? []
    }

    public var isSharedWorkspaces: Bool { key == StorageCategory.sharedWorkspacesKey }
}

public struct StorageItem: Codable, Hashable, Sendable {
    public var label: String
    public var detail: String?
    public var bytes: Int
    /// Present on an item that can be browsed (`GET …/admin/storage/tree?root=`):
    /// opaque, only ever sent back as it came.
    public var rootId: String?

    public init(label: String = "", detail: String? = nil, bytes: Int = 0, rootId: String? = nil) {
        self.label = label
        self.detail = detail
        self.bytes = bytes
        self.rootId = rootId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = c.lenient(.label) ?? ""
        detail = c.lenient(.detail).flatMap { (text: String) in text.isEmpty ? nil : text }
        bytes = max(0, c.lenient(.bytes) ?? 0)
        rootId = c.lenient(.rootId).flatMap { (text: String) in text.isEmpty ? nil : text }
    }
}

// MARK: - browsing a workspace

/// One directory of a browsable root, as `GET /api/seam/admin/storage/tree` answers.
public struct StorageTree: Codable, Hashable, Sendable {
    public var rootId: String
    public var rootLabel: String
    /// Relative to the root, `/`-separated; empty for the top.
    public var path: String
    /// When the root was scanned: the same for every path under it.
    public var measuredAt: String?
    /// A scan is running; `node` is the previous scan's, or nil on the first.
    public var measuring: Bool
    public var problem: String?
    /// The directory at `path`, with two levels of descendants.
    public var node: StorageNode?

    public init(
        rootId: String = "", rootLabel: String = "", path: String = "", measuredAt: String? = nil,
        measuring: Bool = false, problem: String? = nil, node: StorageNode? = nil
    ) {
        self.rootId = rootId
        self.rootLabel = rootLabel
        self.path = path
        self.measuredAt = measuredAt
        self.measuring = measuring
        self.problem = problem
        self.node = node
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rootId = c.lenient(.rootId) ?? ""
        rootLabel = c.lenient(.rootLabel) ?? ""
        path = c.lenient(.path) ?? ""
        measuredAt = c.lenient(.measuredAt).flatMap { (text: String) in text.isEmpty ? nil : text }
        measuring = c.lenient(.measuring) ?? false
        problem = c.lenient(.problem).flatMap { (text: String) in text.isEmpty ? nil : text }
        node = c.lenient(.node)
    }
}

/// What a node is. A string on the wire; one this build has not heard of
/// survives as itself, and cannot be opened.
public struct StorageNodeKind: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let directory = StorageNodeKind(rawValue: "dir")
    public static let file = StorageNodeKind(rawValue: "file")
    /// A symbolic link: listed, never followed.
    public static let link = StorageNodeKind(rawValue: "link")
    /// The server's fold of a directory's smaller children into one.
    public static let other = StorageNodeKind(rawValue: "other")

    public init(from decoder: Decoder) throws {
        rawValue = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

public struct StorageNode: Codable, Hashable, Sendable {
    public var name: String
    public var kind: StorageNodeKind
    public var bytes: Int
    public var files: Int
    /// Biggest first. Nil: not expanded in this answer (ask with its path);
    /// empty: an empty directory.
    public var children: [StorageNode]?

    public init(name: String = "", kind: StorageNodeKind = .file, bytes: Int = 0, files: Int = 0, children: [StorageNode]? = nil) {
        self.name = name
        self.kind = kind
        self.bytes = bytes
        self.files = files
        self.children = children
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(.name) ?? ""
        kind = c.lenient(.kind) ?? StorageNodeKind(rawValue: "")
        bytes = max(0, c.lenient(.bytes) ?? 0)
        files = max(0, c.lenient(.files) ?? 0)
        children = c.lenient(.children)
    }

    public var isDirectory: Bool { kind == .directory }
}

/// Who the device key belongs to.
public struct CurrentUser: Codable, Hashable, Sendable {
    public var userName: String
    public var displayName: String
    public var isAdmin: Bool

    public init(userName: String = "", displayName: String = "", isAdmin: Bool = false) {
        self.userName = userName
        self.displayName = displayName
        self.isAdmin = isAdmin
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userName = c.lenient(.userName) ?? ""
        displayName = c.lenient(.displayName) ?? ""
        // Absent is not an admin: the row stays hidden rather than leading to a refusal.
        isAdmin = c.lenient(.isAdmin) ?? false
    }
}

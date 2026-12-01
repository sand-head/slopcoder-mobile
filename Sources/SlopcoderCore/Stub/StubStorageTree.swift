// The stub's browsable workspaces: the stub owner's shared home and the idle
// session's workspace, four levels deep, with a symbolic link, a fold of
// smaller items, an empty folder and one whose contents the scan did not keep,
// so stub mode can open one, drill down and come back. As on the server
// (`docs/storage.md` in slopcoder): the first ask for a root answers
// "scanning" with nothing, and the next finds it scanned; an answer is the
// folder asked for and two levels under it; a malformed path is a 400 with the
// server's sentence, and one not in the scan a 404.

import Foundation

extension StubWorld {
    public static let homeRoot = "home:0199aa000000700080000000000000ff"
    public static let sessionRoot = "ws:0199aa00000070008000000000000001"
    static let scannedAt = "2026-11-27T08:50:00Z"

    private static let mib = 1024 * 1024

    private static func file(_ name: String, _ bytes: Int) -> StorageNode {
        StorageNode(name: name, kind: .file, bytes: bytes, files: 1)
    }

    private static func dir(_ name: String, _ children: [StorageNode]) -> StorageNode {
        let sorted = children.sorted { $0.bytes > $1.bytes }
        return StorageNode(
            name: name, kind: .directory, bytes: sorted.reduce(0) { $0 + $1.bytes },
            files: sorted.reduce(0) { $0 + $1.files }, children: sorted
        )
    }

    /// The whole of each root, before it is cut to two levels for an answer.
    static func fullTree(_ root: String) -> (label: String, node: StorageNode)? {
        switch root {
        case homeRoot:
            return ("stub's shared workspace", dir("", [
                dir("projects", [
                    dir("slopcoder", [
                        dir(".build", [
                            dir("debug", [file("SlopcoderPackageTests.xctest", 1_900 * mib), file("Slopcoder.swiftmodule", 140 * mib)]),
                            dir("release", []),
                        ]),
                        dir("Sources", [file("SessionModel.swift", 1 * mib / 8), file("Router.swift", 1 * mib / 16)]),
                        StorageNode(name: "latest", kind: .link, bytes: 0, files: 0),
                    ]),
                    dir("scratch", []),
                ]),
                dir(".cache", [
                    dir("pip", [file("wheel-cache.db", 610 * mib), file("http-v2.db", 220 * mib)]),
                    StorageNode(name: "412 smaller items", kind: .other, bytes: 96 * mib, files: 412),
                ]),
                file("big-dump.tar", 3_400 * mib),
                // Past the scan's node budget: its size, not its contents.
                StorageNode(name: "archive", kind: .directory, bytes: 800 * mib, files: 4_000, children: nil),
                file("notes.md", 12_000),
                file("line\nbreak\u{202E}txt.exe", 4_096),
            ]))
        case sessionRoot:
            return ("Fix the flaky upload test", dir("", [
                dir("slopcoder", [
                    dir(".git", [dir("objects", [file("pack-1.pack", 700 * mib)]), file("index", 2 * mib)]),
                    dir("Tests", [dir("UploadTests", [file("Fixture.bin", 300 * mib)])]),
                    StorageNode(name: "57 smaller items", kind: .other, bytes: 24 * mib, files: 57),
                ]),
            ]))
        default:
            return nil
        }
    }

    /// `node` and two levels under it; anything deeper is left for another ask.
    static func cut(_ node: StorageNode, levels: Int) -> StorageNode {
        var out = node
        if levels == 0 {
            if node.isDirectory { out.children = nil }
        } else {
            out.children = node.children.map { $0.map { cut($0, levels: levels - 1) } }
        }
        return out
    }

    static let notKept = "This folder's contents were not kept: the scan reached its limit of 100,000 entries."

    /// Why the server would refuse `path` (its `StoragePath.Parse`), or nil.
    public static func storagePathRefusal(_ path: String) -> String? {
        if path.isEmpty { return nil }
        if path.utf16.count > StoragePath.maxLength { return "The path is too long." }
        if path.unicodeScalars.contains("\u{0}") { return "The path contains a NUL character." }
        if path.hasPrefix("/") { return "The path must be relative to the root." }
        for segment in path.split(separator: "/", omittingEmptySubsequences: false) {
            if segment.isEmpty { return "The path has an empty segment." }
            if segment == "." || segment == ".." { return "The path may not contain . or .. segments." }
        }
        return nil
    }

    /// The answer for `path` under `root`, or nil when there is no such folder.
    public static func storageTree(root: String, path: String, measuring: Bool) -> StorageTree? {
        guard let (label, whole) = fullTree(root) else { return nil }
        if measuring { return StorageTree(rootId: root, rootLabel: label, path: path, measuring: true) }
        var node = whole
        for name in StoragePath(wire: path).segments {
            guard let next = node.children?.first(where: { $0.name == name && $0.isDirectory }) else { return nil }
            node = next
        }
        let shown = cut(node, levels: 2)
        return StorageTree(
            rootId: root, rootLabel: label, path: path, measuredAt: scannedAt,
            problem: shown.isDirectory && shown.children == nil ? notKept : nil, node: shown
        )
    }
}

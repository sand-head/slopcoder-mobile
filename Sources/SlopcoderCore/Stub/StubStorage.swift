// The stub's Storage page: a signed-in admin and a small, believable server —
// three owners' shared homes, session workspaces, the database, caches — so
// the row shows and the page fills in stub mode. It behaves as the server does
// (`docs/storage.md` in slopcoder): the first read ever answers at once with
// nothing measured, the disk already read, and a measurement started; the
// next read finds it done. A refresh answers the previous figures, measuring,
// and the read after it finds that done too — no clock involved.

import Foundation

extension StubWorld {
    public static let me = CurrentUser(userName: "stub", displayName: "Stub Person", isAdmin: true)

    private static let gib = 1024 * 1024 * 1024
    private static let mib = 1024 * 1024

    /// The disk, read live by the server on every request.
    public static let disk = StorageDisk(label: "Docker data (/var/lib/docker)", totalBytes: 500 * gib, freeBytes: 312 * gib)

    /// What the first read ever answers: a measurement just started, and the disk.
    public static let firstStorage = StorageReport(measuring: true, disk: disk)

    public static func storage(measuring: Bool) -> StorageReport {
        let shared = StorageCategory(
            key: StorageCategory.sharedWorkspacesKey, label: "Shared workspaces",
            description: "Each owner's home, shared by all of their sessions.",
            bytes: 14 * gib + 310 * mib,
            items: [
                StorageItem(label: "stub", detail: "Stub Person", bytes: 9 * gib + 120 * mib, rootId: StubWorld.homeRoot),
                StorageItem(label: "ada", detail: "Ada", bytes: 4 * gib + 40 * mib),
                StorageItem(label: "grace", detail: "Grace", bytes: 1 * gib + 150 * mib),
            ]
        )
        let categories = [
            shared,
            StorageCategory(
                key: "session-workspaces", label: "Session workspaces",
                description: "Checkouts and scratch space of sessions that still exist.",
                bytes: 6 * gib + 700 * mib,
                items: [
                    StorageItem(label: StubWorld.idleTitle, detail: "slopcoder", bytes: 2 * gib + 300 * mib, rootId: StubWorld.sessionRoot),
                    StorageItem(label: StubWorld.runningTitle, detail: "slopcoder", bytes: 1 * gib + 800 * mib),
                ]
            ),
            StorageCategory(
                key: "database", label: "Database", description: "Transcripts, routines, settings.",
                bytes: 820 * mib
            ),
            StorageCategory(
                key: "artifacts", label: "Artifacts", description: "What the agent published.",
                bytes: 240 * mib, items: [StorageItem(label: StubWorld.artifact.title, bytes: 2 * mib)]
            ),
            StorageCategory(
                key: "caches", label: "Package caches", description: "Shared by the sandboxes.",
                bytes: 3 * gib, approximate: true,
                problem: "One cache directory could not be read, so this is an estimate."
            ),
            // A part that could not be measured at all: nothing, and why.
            StorageCategory(
                key: "review-cache", label: "Code review cache",
                description: "Git objects fetched for code reviews; disposable.",
                problem: "Could not be measured: Access to the path '/tmp/slopcoder-review-cache' is denied."
            ),
        ]
        return StorageReport(
            measuredAt: "2026-11-27T08:55:00Z",
            measuring: measuring,
            totalBytes: categories.reduce(0) { $0 + $1.bytes },
            disk: disk,
            categories: categories,
            diskProblem: nil
        )
    }
}

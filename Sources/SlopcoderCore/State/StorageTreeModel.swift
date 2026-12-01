// One directory of a browsable workspace, for the storage browser: the
// server's answer for it, the scan it waits on, and what is selected.
//
// The server scans a root once and keeps it; the first ask for a root starts
// the scan and answers at once with nothing. So, as on the Storage page, the
// screen polls — every few seconds, only while it is on screen (`watch()` runs
// in a task SwiftUI cancels when it goes) — until `measuring` is false. A
// rescan answers the old listing meanwhile. Every directory under a root is a
// screen of its own with a model of its own: Back is the screen under it, as
// it was left.

import Foundation
import Observation

@MainActor
@Observable
public final class StorageTreeModel {
    public enum Phase: Equatable, Sendable {
        case loading
        case notAdmin
        /// 404 at the top: the root is not on the server (a deleted session), or never was browsable.
        case gone
        /// 404 below the top: the folder is not in the scan the server holds —
        /// deleted since, folded into smaller items, or gone in a rescan.
        case notInScan
        /// 400: the server refused the path, in its own words.
        case refused(String)
        /// The server kept this folder's size but not its contents (a scan at its limit).
        case notKept(String)
        /// The first scan of the root is running; nothing to show yet.
        case scanningFirst
        /// A rescan is running over the previous listing.
        case rescanning
        case scanned
        /// The scan ran into something; part of the listing is there.
        case partial(String)
        /// The scan ran into something, and there is nothing to show.
        case problem(String)
        /// Nothing to show, and why.
        case failed(String)
        /// A directory with nothing in it.
        case empty
    }

    public let rootId: String
    public let path: StoragePath
    public private(set) var tree: StorageTree?
    public private(set) var notAdmin = false
    public private(set) var gone = false
    public private(set) var missing = false
    public private(set) var refusal: String?
    public private(set) var trouble: String?
    public private(set) var loading = false
    public private(set) var refreshing = false
    /// The child selected in the map or the list, by its index among the node's children.
    public var selected: Int?

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var generation = 0

    public init(
        seam: @escaping @MainActor () -> Seam?, rootId: String, path: StoragePath,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.seam = seam
        self.rootId = rootId
        self.path = path
        self.sleep = sleep
    }

    public var node: StorageNode? { tree?.node }

    public var phase: Phase {
        if notAdmin { return .notAdmin }
        if gone { return .gone }
        if missing { return .notInScan }
        if let refusal { return .refused(refusal) }
        guard let tree else {
            if let trouble, !loading { return .failed(trouble) }
            return .loading
        }
        guard let node = tree.node else {
            if tree.measuring { return .scanningFirst }
            if let problem = tree.problem { return .problem(problem) }
            return trouble.map { .failed($0) } ?? .problem("The server sent nothing for this folder.")
        }
        if tree.measuring { return .rescanning }
        // Unexpanded at the top of an answer: the scan kept its size and not what is in it.
        guard let children = node.children else {
            return .notKept(tree.problem ?? "The server did not keep what is in this folder.")
        }
        if let problem = tree.problem { return .partial(problem) }
        if children.isEmpty { return .empty }
        return .scanned
    }

    /// Whether the screen should keep asking: a scan is running.
    public var polls: Bool { !notAdmin && !gone && !missing && refusal == nil && tree?.measuring == true }

    /// The children as the list and the map show them: biggest first, as sent.
    public var children: [StorageNode] { node?.children ?? [] }

    /// Where a child opens, or nil for one that does not.
    public func destination(_ index: Int) -> StoragePath? {
        guard children.indices.contains(index), StorageTreeWords.opens(children[index]) else { return nil }
        return path.appending(children[index].name)
    }

    public func load() async {
        loading = true
        defer { loading = false }
        await fetch(refresh: false)
    }

    /// Asks the server to scan the root again; the old listing stays meanwhile.
    public func rescan() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        await fetch(refresh: true)
    }

    public func watch() async {
        var attempt = 0
        while polls, !Task.isCancelled {
            do { try await sleep(StorageModel.pollDelay(attempt: attempt)) } catch { return }
            if Task.isCancelled { return }
            await fetch(refresh: false)
            attempt += 1
        }
    }

    private func fetch(refresh: Bool) async {
        guard let seam = seam() else { return }
        generation += 1
        let mine = generation
        do {
            let answer = try await seam.storageTree(root: rootId, path: path.wire, refresh: refresh)
            guard mine == generation else { return }
            trouble = nil
            switch answer {
            case .tree(var tree):
                // The server forgets a scan an hour after it was last asked
                // for, and starts again: a listing already on screen stays,
                // as the previous figures do in a rescan.
                if tree.node == nil, tree.measuring, let shown = self.tree, shown.node != nil {
                    tree.node = shown.node
                    tree.measuredAt = shown.measuredAt
                }
                // A new listing may have other children: keep the selection only if it still points at one.
                if let selected, !(tree.node?.children?.indices.contains(selected) ?? false) { self.selected = nil }
                self.tree = tree
                notAdmin = false
                gone = false
                missing = false
                refusal = nil
            case .notAdmin: notAdmin = true
            case .missing:
                // Only the top of a root says the workspace is gone; below it,
                // this folder is not in the scan, and the way out is up.
                if path.isRoot { gone = true } else { missing = true }
            case .refused(let reason): refusal = reason
            }
        } catch {
            guard mine == generation, !(error is CancellationError) else { return }
            trouble = error is OfflineError ? "Could not reach slopcoder." : describe(error)
        }
    }
}

extension StorageTreeModel.Phase {
    /// The sentence for a phase; nil where the listing speaks for itself.
    public var sentence: String? {
        switch self {
        case .loading, .scanned, .rescanning: return nil
        case .notAdmin: return "Browsing storage is for admins."
        case .gone: return "This workspace is no longer on the server."
        case .notInScan:
            return "This folder is not in the latest scan: it may have been deleted or folded into smaller items since. Go up a level, or scan the workspace again from its top."
        case .refused(let reason): return reason
        case .notKept(let problem): return problem
        case .scanningFirst:
            // Scans queue on the server (two at a time), so nothing here promises progress.
            return "Waiting for the server to scan this workspace. A large one can take a while, and other scans may be ahead of it; the page checks again by itself."
        case .partial(let problem): return "Part of this folder could not be scanned. \(problem)"
        case .problem(let problem): return "This folder could not be scanned. \(problem)"
        case .failed(let message): return message
        case .empty: return "This folder is empty."
        }
    }

    public var icon: String {
        switch self {
        case .notAdmin: return "lock"
        case .gone, .notInScan: return "circle-x"
        case .refused, .notKept: return "triangle-alert"
        case .partial, .problem, .failed: return "triangle-alert"
        case .empty: return "folder"
        default: return "hard-drive"
        }
    }
}

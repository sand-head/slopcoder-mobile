// The Studio: a session's 3D scenes, to look at rather than to read about.
// What the screen shows and does, ported from the web's `SessionStudio.razor`.
//
// It follows the newest revision while `following` is on, so a person can
// watch a modeller work. Choosing a revision stops following and shows that
// one. Nothing here edits a scene except `restore`, which goes through the
// engine and comes back as a new revision.
//
// The server is polled rather than listened to: the list is a few small rows
// from the database and marks no activity, so a phone left on this screen
// neither wakes a sandbox nor pins one. One look at the server and the things
// a tap does are serialized, so a poll landing mid-restore cannot put an older
// revision back on screen.

import Foundation
import Observation

/// "models/table" and "models/table.slopmodel" are the same scene.
public func sameScenePath(_ stored: String, _ asked: String) -> Bool {
    let suffix = ".slopmodel"
    func bare(_ path: String) -> String { path.hasSuffix(suffix) ? String(path.dropLast(suffix.count)) : path }
    var trimmed = asked.trimmingCharacters(in: .whitespacesAndNewlines)
    while trimmed.hasSuffix("/") { trimmed.removeLast() }
    return bare(stored) == bare(trimmed)
}

/// Fetches geometry with whatever key the app is signed in with at the time.
@MainActor
func sceneBlobFetch(_ seam: @escaping @MainActor () -> Seam?) -> SceneBlobFetch {
    { sceneId, hash in
        guard let seam = await seam() else { return nil }
        return try await seam.fetchBytes(seam.sceneBlobUrl(sceneId, hash: hash))
    }
}

@MainActor
@Observable
public final class StudioModel {
    public let sessionId: String

    public private(set) var scenes: [SceneSummary] = []
    /// The scene on screen.
    public private(set) var scene: SceneSummary?
    /// The scene's timeline, oldest first.
    public private(set) var revisions: [SceneRevisionSummary] = []
    /// The revision on screen: who made it, and the script behind it.
    public private(set) var detail: SceneRevisionDetail?
    public private(set) var info = SceneManifestInfo.empty
    /// The number of the revision on screen.
    public private(set) var revision = 0
    public private(set) var selected: String?
    /// Showing the newest revision, and moving to each newer one as it is made.
    public private(set) var following = true
    /// Nothing has been heard from the server yet.
    public private(set) var loading = true
    public private(set) var restoring = false
    /// Why the last restore did not happen.
    public private(set) var error: String?

    /// What the viewport draws.
    @ObservationIgnored public let stage: SceneStage

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let wantedSceneId: String?
    @ObservationIgnored private let wantedPath: String?
    @ObservationIgnored private var manifest: String?
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var staging: Task<Void, Never>?

    /// `sceneId` opens a scene by id (from the session's panel); `scenePath`
    /// by workspace path (from a transcript card, which only knows what the
    /// agent typed). With neither, the first scene.
    public init(sessionId: String, sceneId: String? = nil, scenePath: String? = nil, seam: @escaping @MainActor () -> Seam?) {
        self.sessionId = sessionId
        self.seam = seam
        wantedSceneId = sceneId.flatMap { $0.isEmpty ? nil : $0.lowercased() }
        wantedPath = scenePath.flatMap { $0.isEmpty ? nil : $0 }
        stage = SceneStage(fetch: sceneBlobFetch(seam))
    }

    public var selectedObject: SceneObjectInfo? {
        guard let selected else { return nil }
        return info.objects.first { $0.name == selected }
    }

    /// The revision on screen is the newest.
    public var atHead: Bool { scene.map { revision == $0.headRevision } ?? true }

    // MARK: polling

    /// Look now, then every `interval`, for as long as the surrounding task lives.
    public func run(every interval: Duration = .seconds(2)) async {
        await refresh()
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            if Task.isCancelled { return }
            await refresh()
        }
    }

    /// One look at the server: which scenes there are, and whether the one on
    /// screen has moved.
    public func refresh() async {
        await serialized { await self.look() }
    }

    private func look() async {
        guard let seam = seam() else { return }
        let list: [SceneSummary]
        do {
            list = try await seam.scenes(sessionId)
        } catch {
            return // transient; the next tick retries
        }
        loading = false

        let before = scene
        if list != scenes { scenes = list }
        let next = list.first { $0.id.lowercased() == (before?.id.lowercased() ?? wantedSceneId) }
            ?? wantedPath.flatMap { path in list.first { sameScenePath($0.path, path) } }
            ?? list.first
        if next != scene { scene = next }
        guard let next else { return }

        let another = before?.id != next.id
        let moved = another || before?.headRevision != next.headRevision
        if moved || revisions.isEmpty { await readRevisions(seam, next.id) }
        if another || (following && revision != next.headRevision) || manifest == nil {
            await show(seam, following || another ? next.headRevision : revision)
        }
    }

    private func readRevisions(_ seam: Seam, _ sceneId: String) async {
        // Keep what is on screen when the server does not answer.
        if let list = try? await seam.sceneRevisions(sceneId), list != revisions { revisions = list }
    }

    private func show(_ seam: Seam, _ number: Int) async {
        guard let scene else { return }
        guard let detail = try? await seam.sceneRevision(scene.id, number) else { return }
        self.detail = detail
        info = SceneManifestInfo.parse(detail.manifestJson)
        revision = number
        if let selected, !info.objects.contains(where: { $0.name == selected }) { self.selected = nil }
        guard detail.manifestJson != manifest || stageScene != scene.id else { return }
        manifest = detail.manifestJson
        stageScene = scene.id
        let stage = self.stage, text = detail.manifestJson, id = scene.id
        staging = Task { await stage.load(manifest: text, sceneId: id) }
    }

    @ObservationIgnored private var stageScene: String?

    /// Waits for the viewport to hold what was last shown. For tests, and for
    /// anything that must not read the stage early.
    public func staged() async {
        await staging?.value
    }

    // MARK: what a tap does

    /// Show one revision. Any but the newest stops following.
    public func show(revision number: Int) async {
        await serialized {
            guard let seam = self.seam() else { return }
            self.error = nil
            self.following = self.scene.map { number == $0.headRevision } ?? false
            await self.show(seam, number)
        }
    }

    /// Back to the newest revision, and to following.
    public func follow() async {
        await serialized {
            guard let seam = self.seam() else { return }
            self.error = nil
            self.following = true
            if let scene = self.scene { await self.show(seam, scene.headRevision) }
        }
    }

    /// Stop following without leaving the revision on screen.
    public func pause() {
        following = false
    }

    public func pickScene(_ id: String) async {
        guard let picked = scenes.first(where: { $0.id == id }), picked.id != scene?.id else { return }
        await serialized {
            guard let seam = self.seam() else { return }
            self.scene = picked
            self.selected = nil
            self.stage.select(nil)
            self.following = true
            self.error = nil
            self.revisions = []
            // Another subject entirely: put it in frame.
            self.stage.frameOnNextLoad()
            await self.readRevisions(seam, picked.id)
            await self.show(seam, picked.headRevision)
        }
    }

    /// Make the revision on screen the head again, as a new revision authored by the user.
    public func restore() async {
        guard scene != nil, !restoring else { return }
        restoring = true
        error = nil
        await serialized {
            defer { self.restoring = false }
            guard let seam = self.seam(), let scene = self.scene else { return }
            do {
                guard let result = try await seam.restoreSceneRevision(scene.id, self.revision) else {
                    self.error = "That scene no longer exists."
                    return
                }
                if let problem = result.error, !problem.isEmpty {
                    self.error = problem
                    return
                }
                // The restored scene is a new head; go and look at it.
                self.following = true
                if let list = try? await seam.scenes(self.sessionId) {
                    self.scenes = list
                    self.scene = list.first { $0.id == scene.id } ?? scene
                }
                await self.readRevisions(seam, scene.id)
                await self.show(seam, result.revision ?? self.scene?.headRevision ?? self.revision)
            } catch {
                self.error = "The server did not answer."
            }
        }
    }

    /// Select an object, from the outliner or from a tap in the viewport. Nil clears.
    public func select(_ name: String?) {
        selected = name.flatMap { $0.isEmpty ? nil : $0 }
        stage.select(selected)
    }

    /// Selecting what is already selected lets go of it, as a second tap on an outliner row does.
    public func toggle(_ name: String) {
        select(name == selected ? nil : name)
    }

    public func dismissError() {
        error = nil
    }

    // MARK: one thing at a time

    private func serialized(_ work: @escaping @MainActor () async -> Void) async {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            await work()
        }
        tail = task
        await task.value
    }
}

/// The session panel's window onto what is being modelled: the newest revision
/// of one scene, live. A port of the web's `ScenePanel.razor`.
@MainActor
@Observable
public final class ScenePanelModel {
    public let sessionId: String
    public private(set) var scenes: [SceneSummary] = []
    public private(set) var pickedId: String?

    @ObservationIgnored public let stage: SceneStage
    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private var shown: (scene: String, revision: Int)?
    @ObservationIgnored private var staging: Task<Void, Never>?

    public init(sessionId: String, seam: @escaping @MainActor () -> Seam?) {
        self.sessionId = sessionId
        self.seam = seam
        stage = SceneStage(fetch: sceneBlobFetch(seam))
    }

    /// The scene shown: the one picked, else the first.
    public var current: SceneSummary? {
        scenes.first { $0.id == pickedId } ?? scenes.first
    }

    public func run(every interval: Duration = .seconds(3)) async {
        await refresh()
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            if Task.isCancelled { return }
            await refresh()
        }
    }

    public func refresh() async {
        guard let seam = seam(), let list = try? await seam.scenes(sessionId) else { return }
        if list != scenes { scenes = list }
        guard let scene = current else { return }
        if let shown, shown.scene == scene.id, shown.revision == scene.headRevision { return }
        guard let detail = try? await seam.sceneRevision(scene.id, scene.headRevision) else { return }
        if let shown, shown.scene != scene.id { stage.frameOnNextLoad() }
        shown = (scene.id, scene.headRevision)
        let stage = self.stage
        staging = Task { await stage.load(manifest: detail.manifestJson, sceneId: scene.id) }
    }

    public func pick(_ id: String) async {
        pickedId = id
        await refresh()
    }

    public func staged() async {
        await staging?.value
    }
}

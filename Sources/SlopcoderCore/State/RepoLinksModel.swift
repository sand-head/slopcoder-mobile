// Repo links in the app: the offers a session makes to link a mirror
// (`RepoLinkOffers`), the Connections page's list of confirmed links
// (`RepoLinksList`), and one commit's CI across a repository and its links
// (`LinkedCiModel`). Ports of the web's `RepoLinkBanner.razor` and
// `RepoLinksRows.razor`; the web has no linked-CI view, so the last is the
// app's own. Words in `RepoLinkWords`.

import Foundation
import Observation

/// Counterparts of a session's repositories on the user's other git
/// connections, offered to link. Nothing is linked until the person says so;
/// "Never" records a dismissal so the pair is not offered again, "Not now"
/// only hides it while this model lives (the session screen's lifetime).
@MainActor
@Observable
public final class RepoLinkOffers {
    public struct Offer: Identifiable, Hashable, Sendable {
        /// The session directory it was found for; nil for a session's only
        /// repository or a client session's root.
        public var repo: String?
        public var suggestion: RepoLinkSuggestion
        public var id: String { "\(suggestion.codeRepoUrl)\n\(suggestion.peerRepoUrl)" }

        public init(repo: String?, suggestion: RepoLinkSuggestion) {
            self.repo = repo
            self.suggestion = suggestion
        }

        public var text: String { RepoLinkWords.offer(suggestion, repo: repo) }
        public var canLink: Bool { suggestion.connectionAvailable }
        /// "Never" too needs a connection to the peer: the server decides a
        /// dismissal the way it decides a link (`RepoLinkService.DecideAsync`)
        /// and refuses one for a host none of yours serves. Only "Not now" then.
        public var canDismiss: Bool { suggestion.connectionAvailable }
    }

    /// At most this many repositories are asked about, as on the web.
    public nonisolated static let maxRepos = 8

    public let sessionId: String
    public private(set) var offers: [Offer] = []
    /// What limited the searches, each sentence once.
    public private(set) var notes: [String] = []
    /// Notes from an answer without a code repository (`codeRepoUrl` ""): the
    /// directory isn't one of the session's attached repositories, and the note
    /// says so. Shown on their own, with nothing to do.
    public private(set) var unattachedNotes: [String] = []
    public private(set) var busy = false
    /// The server's refusal of the last decision, or why it failed.
    public private(set) var error: String?
    /// What the last link did, to show once.
    public var notice: String?

    @ObservationIgnored private var hidden: Set<String> = []
    @ObservationIgnored private var loadedFor: String?
    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let feedback: Feedback

    public init(sessionId: String, seam: @escaping @MainActor () -> Seam?, feedback: Feedback = .silent) {
        self.sessionId = sessionId
        self.seam = seam
        self.feedback = feedback
    }

    /// The offers still showing.
    public var visible: [Offer] { offers.filter { !hidden.contains($0.id) } }

    /// The quiet lines: what limited the search, while there is an offer to
    /// explain, and always a directory that isn't attached.
    public var shownNotes: [String] {
        let limits = visible.isEmpty ? [] : notes
        return limits + unattachedNotes.filter { !limits.contains($0) }
    }

    /// What a session's repositories are, as the suggestions route takes them:
    /// a client session's root is the one nil; otherwise each attached directory.
    public nonisolated static func repos(of state: SessionState) -> [String?] {
        state.clientWorkspace != nil ? [nil] : state.repoNames.map { Optional($0) }
    }

    /// Ask about each repository, once per set of repositories. A failed look is
    /// a nicety missed, not an error to show.
    public func load(repos: [String?]) async {
        let wanted = Array(repos.prefix(Self.maxRepos))
        let key = wanted.map { $0 ?? "\u{0}" }.joined(separator: "\n")
        guard key != loadedFor, let seam = seam() else { return }
        loadedFor = key
        var found: [Offer] = []
        var said: [String] = []
        var unattached: [String] = []
        for repo in wanted {
            do {
                guard let answer = try await seam.repoLinkSuggestions(sessionId, repo: repo) else { continue }
                if answer.codeRepoUrl.isEmpty {
                    // Nothing to link from: the note, and no actions.
                    for note in answer.notes where !note.isEmpty && !unattached.contains(note) { unattached.append(note) }
                    continue
                }
                for suggestion in answer.suggestions where !found.contains(where: { $0.id == Offer(repo: repo, suggestion: suggestion).id }) {
                    found.append(Offer(repo: repo, suggestion: suggestion))
                }
                for note in answer.notes where !note.isEmpty && !said.contains(note) { said.append(note) }
            } catch {
                if isCancellation(error) { loadedFor = nil; return }
            }
        }
        offers = found
        notes = said
        unattachedNotes = unattached
    }

    /// Link it. True when linked.
    @discardableResult
    public func link(_ offer: Offer) async -> Bool {
        guard offer.canLink else { return false }
        let s = offer.suggestion
        return await decide(offer) {
            try await $0.confirmRepoLink(ConfirmRepoLinkRequest(codeRepoUrl: s.codeRepoUrl, peerRepoUrl: s.peerRepoUrl, source: s.source))
        } done: {
            self.notice = RepoLinkWords.linked(s)
        }
    }

    /// Hide it until the session is opened again.
    public func notNow(_ offer: Offer) {
        feedback.select()
        hidden.insert(offer.id)
        if visible.isEmpty { error = nil }
    }

    /// Don't offer it again.
    @discardableResult
    public func never(_ offer: Offer) async -> Bool {
        guard offer.canDismiss else { return false }
        let s = offer.suggestion
        return await decide(offer) {
            try await $0.dismissRepoLink(DismissRepoLinkRequest(codeRepoUrl: s.codeRepoUrl, peerRepoUrl: s.peerRepoUrl))
        } done: {}
    }

    private func decide(_ offer: Offer, _ call: (Seam) async throws -> RepoLinkResult, done: () -> Void) async -> Bool {
        guard !busy, let seam = seam() else { return false }
        busy = true
        error = nil
        notice = nil
        defer { busy = false }
        do {
            let result = try await call(seam)
            if let refusal = result.error {
                feedback.error()
                error = refusal
                return false
            }
            offers.removeAll { $0.id == offer.id }
            feedback.success()
            done()
            return true
        } catch {
            if isCancellation(error) { return false }
            feedback.error()
            self.error = describe(error)
            return false
        }
    }
}

/// The confirmed links, as a git connector's page (Connections on an older server) manages them.
@MainActor
@Observable
public final class RepoLinksList {
    public private(set) var links: [RepoLinkSummary]?
    public private(set) var busy = false
    public private(set) var error: String?
    public var notice: String?

    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let feedback: Feedback

    public init(seam: @escaping @MainActor () -> Seam?, feedback: Feedback = .silent) {
        self.seam = seam
        self.feedback = feedback
    }

    public func load() async {
        guard let seam = seam() else { return }
        do {
            links = try await seam.repoLinks()
        } catch {
            if isCancellation(error) { return }
            self.error = describe(error)
        }
    }

    public func setCounts(_ link: RepoLinkSummary, _ counts: RepoLinkCiCounts) async {
        guard counts != link.ciCounts else { return }
        await update(link, UpdateRepoLinkRequest(ciCounts: counts))
    }

    public func setWriteBack(_ link: RepoLinkSummary, _ on: Bool) async {
        guard on != link.writeBack else { return }
        // The switch is disabled while unavailable; turning it off always goes.
        if on, let reason = RepoLinkWords.writeBackUnavailable(link) {
            feedback.error()
            error = reason
            return
        }
        await update(link, UpdateRepoLinkRequest(writeBack: on))
    }

    private func update(_ link: RepoLinkSummary, _ request: UpdateRepoLinkRequest) async {
        guard !busy, let seam = seam() else { return }
        busy = true
        error = nil
        notice = nil
        defer { busy = false }
        do {
            guard let result = try await seam.updateRepoLink(link.id, request) else {
                feedback.error()
                error = RepoLinkWords.linkGone
                await load()
                return
            }
            if let refusal = result.error {
                feedback.error()
                error = refusal
                await load()
                return
            }
            if let updated = result.link, let index = links?.firstIndex(where: { $0.id == link.id }) {
                links?[index] = updated
            }
            feedback.success()
        } catch {
            if isCancellation(error) { return }
            feedback.error()
            self.error = describe(error)
        }
    }

    /// Unlink it (the page asks first). True when it went, or was already gone.
    @discardableResult
    public func unlink(_ link: RepoLinkSummary) async -> Bool {
        guard !busy, let seam = seam() else { return false }
        busy = true
        error = nil
        notice = nil
        defer { busy = false }
        do {
            let found = try await seam.deleteRepoLink(link.id)
            links?.removeAll { $0.id == link.id }
            feedback.success()
            notice = found ? RepoLinkWords.unlinked(link) : RepoLinkWords.linkGone
            return true
        } catch {
            if isCancellation(error) { return false }
            feedback.error()
            self.error = describe(error)
            return false
        }
    }
}

/// One commit's CI across a session repository and its linked mirrors: the
/// code host's default-branch head, as the server reads it without a SHA.
@MainActor
@Observable
public final class LinkedCiModel {
    public let sessionId: String
    /// The session directory; nil for a session's only repository.
    public let repo: String?
    public private(set) var status: LinkedCiStatus?
    public private(set) var loading = false
    public private(set) var error: String?

    @ObservationIgnored private let seam: @MainActor () -> Seam?

    public init(sessionId: String, repo: String?, seam: @escaping @MainActor () -> Seam?) {
        self.sessionId = sessionId
        self.repo = repo
        self.seam = seam
    }

    public nonisolated static let notFound = "That repository's CI can't be read: the session or repository isn't there, or this server can't link repositories."

    public func load(sha: String? = nil) async {
        guard !loading, let seam = seam() else { return }
        loading = true
        defer { loading = false }
        do {
            if let found = try await seam.linkedCi(sessionId, repo: repo, sha: sha) {
                status = found
                error = nil
            } else {
                status = nil
                error = Self.notFound
            }
        } catch {
            if isCancellation(error) { return }
            self.error = describe(error)
        }
    }
}

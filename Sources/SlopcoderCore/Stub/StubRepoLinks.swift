// The stub's repo links: the server's own output for the real pair
// (`Tests/SlopcoderCoreTests/Fixtures/repo-links.json`, a copy of the slopcoder
// repo's `tests/fixtures/repo-links.json`) written out as values, plus enough
// around it for every screen to have something to do in stub mode.
//
// - Two confirmed links: the fixture's (git.sand.town → github.com, counting the
//   mirror only, writing back), and a Tangled one whose connection needs a new
//   sign-in, so the Connections page shows a `problem` and a write-back switch
//   that can't be turned on.
// - Two suggestions for either stub session's repository: the fixture's
//   (gitlab.com, no connection, with its note) and one the stub's GitHub
//   account serves, so "Link for CI" has something to link.
// - A directory the session hasn't attached (`unattachedDirectory`) answers as the server does: no code
//   repository, and a note saying so.
// - The fixture's four `LinkedCiStatus` samples and `noCiOnTheCodeHost` (a plain
//   git code host with no CI of its own). Without a SHA the idle session reads
//   `allGreenOnTheMirrorCountedOnly` and the running one `mirrorBehind`; a SHA
//   from `linkedCiShas` picks any of them. A plain git host (`git.internal`) is
//   never confirmed as a counterpart (`plainGitPeerRefusal`).
//
// Decisions follow `RepoLinkService` with its sentences, as far as a stub can:
// which hosts a connection of yours serves is the fixed `repoLinkServedHosts`,
// where the server asks each connection whether it recognises the URL.

import Foundation

extension StubWorld {
    public static let repoLinkId = "019ad000-0000-7000-8000-000000000001"
    public static let troubledRepoLinkId = "019ad000-0000-7000-8000-000000000002"
    public static let linkedCodeRepo = "https://git.sand.town/sand_head/slopcoder-mobile"
    /// The fixture's sha; the `allGreenOnTheMirrorCountedOnly` sample's in `linkedCiShas`.
    public static let linkedSha = "efe5f7dd81905391990e8cb3b6738a2a14b929b7"

    /// The hosts the stub's connections serve, for deciding a link.
    public static let repoLinkServedHosts: Set<String> = ["git.sand.town", "github.com", "git.internal"]
    /// Of those, the plain git hosts (the registered `registeredPlainGit`): never a
    /// link's counterpart, and no commit statuses to write back to.
    public static let repoLinkPlainGitHosts: Set<String> = ["git.internal"]

    /// `RepoLinkService.PlainGitPeerRefusal`.
    public static func plainGitPeerRefusal(_ host: String) -> String {
        "\(host) is a plain git remote with no CI, so it can't be the linked mirror whose CI is read. "
            + "Link it the other way round: the plain git repository as the code host, a repository with CI as its counterpart."
    }

    public static let repoLinks: [RepoLinkSummary] = [
        RepoLinkSummary(
            id: repoLinkId, codeRepoUrl: linkedCodeRepo, codeHost: "git.sand.town",
            peerRepoUrl: "https://github.com/sand-head/slopcoder-mobile", peerHost: "github.com",
            kind: .mirror, source: .forgeDeclared, ciCounts: .peerOnly, writeBack: true, writeBackAvailable: true,
            confirmedAt: "2026-12-02T10:00:00+00:00", problem: nil
        ),
        RepoLinkSummary(
            id: troubledRepoLinkId, codeRepoUrl: "https://tangled.org/sand.bsky.social/notes", codeHost: "tangled.org",
            peerRepoUrl: "https://github.com/sand-head/notes", peerHost: "github.com",
            kind: .mirror, source: .gitRemote, ciCounts: .both, writeBack: false, writeBackAvailable: false,
            confirmedAt: "2026-12-01T16:30:00+00:00",
            problem: "The connection for tangled.org is gone or needs a new sign-in."
        ),
    ]

    public static let repoLinkSuggestions: [RepoLinkSuggestion] = [
        RepoLinkSuggestion(
            codeRepoUrl: linkedCodeRepo, peerRepoUrl: "https://gitlab.com/sand-head/slopcoder-mobile", peerHost: "gitlab.com",
            source: .gitRemote, connectionAvailable: false,
            note: "Connect gitlab.com under Settings › Connections to link it."
        ),
        RepoLinkSuggestion(
            codeRepoUrl: linkedCodeRepo, peerRepoUrl: "https://github.com/stub-person/slopcoder-mobile", peerHost: "github.com",
            source: .gitRemote, connectionAvailable: true, note: nil
        ),
    ]

    public static let repoLinkNotes = [
        "Forgejo lists a repository's push mirrors only to its administrators; only the checkout's remotes were looked at.",
    ]

    /// `RepoLinkService.UpdateAsync`'s refusal of a counting word it doesn't know.
    public static let repoLinkCountsRefusal = "ciCounts must be both, peerOnly or codeHostOnly."

    // MARK: decisions

    /// The links, and the pairs said "never" to.
    public struct RepoLinkBook: Sendable, Equatable {
        public var links: [RepoLinkSummary] = StubWorld.repoLinks
        public var dismissed: Set<String> = []
        public var made = 0

        public init() {}

        static func pair(_ code: String, _ peer: String) -> String { "\(canonical(code))\n\(canonical(peer))" }

        /// The suggestions still undecided.
        public var suggestions: RepoLinkSuggestions {
            let decided = Set(links.map { Self.pair($0.codeRepoUrl, $0.peerRepoUrl) }).union(dismissed)
            return RepoLinkSuggestions(
                codeRepoUrl: StubWorld.linkedCodeRepo,
                suggestions: StubWorld.repoLinkSuggestions.filter { !decided.contains(Self.pair($0.codeRepoUrl, $0.peerRepoUrl)) },
                notes: StubWorld.repoLinkNotes
            )
        }

        public func list(repo: String?) -> [RepoLinkSummary] {
            guard let repo else { return links }
            return links.filter { canonical($0.codeRepoUrl) == canonical(repo) }
        }

        /// `ConfirmAsync` (`confirm`) or `DismissAsync`, with the server's refusals.
        /// `source` is read and ignored, as the server now does.
        public mutating func decide(code: String, peer: String, source: String?, confirm: Bool, at: String) -> RepoLinkResult {
            guard let codeHost = host(code) else {
                return RepoLinkResult(error: "The repository's address is not an https or ssh repository URL.")
            }
            guard let peerHost = host(peer) else {
                return RepoLinkResult(error: "The counterpart's address is not an https or ssh repository URL.")
            }
            guard StubWorld.repoLinkServedHosts.contains(codeHost) else {
                return RepoLinkResult(error: "No connection of yours serves \(codeHost).")
            }
            guard StubWorld.repoLinkServedHosts.contains(peerHost) else {
                return RepoLinkResult(error: "No connection of yours serves \(peerHost); add one under Settings › Connections first.")
            }
            if canonical(code) == canonical(peer) { return RepoLinkResult(error: "A repository cannot be linked to itself.") }
            // Dismissing one is still allowed; confirming one never.
            if confirm, StubWorld.repoLinkPlainGitHosts.contains(peerHost) {
                return RepoLinkResult(error: StubWorld.plainGitPeerRefusal(peerHost))
            }
            let key = Self.pair(code, peer)
            let existing = links.firstIndex { Self.pair($0.codeRepoUrl, $0.peerRepoUrl) == key }
            guard confirm else {
                if let existing { links.remove(at: existing) }
                dismissed.insert(key)
                return RepoLinkResult()
            }
            dismissed.remove(key)
            if let existing {
                links[existing].confirmedAt = at
                return RepoLinkResult(link: links[existing])
            }
            made += 1
            let link = RepoLinkSummary(
                id: String(format: "019ad000-0000-7000-8000-%012d", 100 + made),
                codeRepoUrl: canonical(code), codeHost: codeHost, peerRepoUrl: canonical(peer), peerHost: peerHost,
                kind: .mirror, source: StubWorld.repoLinkSource(code: code, peer: peer),
                ciCounts: .both, writeBack: false, writeBackAvailable: codeHost != "tangled.org" && !StubWorld.repoLinkPlainGitHosts.contains(codeHost), confirmedAt: at
            )
            links.append(link)
            return RepoLinkResult(link: link)
        }

        /// `UpdateAsync`: nil for no such link. `ciCounts` as it came on the wire.
        public mutating func update(_ id: String, ciCounts: String?, writeBack: Bool?) -> RepoLinkResult? {
            var counts: RepoLinkCiCounts?
            if let ciCounts {
                counts = RepoLinkCiCounts(rawValue: ciCounts)
                if counts?.isKnown != true { return RepoLinkResult(error: StubWorld.repoLinkCountsRefusal) }
            }
            guard let index = links.firstIndex(where: { $0.id == id }) else { return nil }
            if writeBack == true, !links[index].writeBack {
                if let problem = links[index].problem { return RepoLinkResult(error: problem) }
                if !links[index].writeBackAvailable {
                    return RepoLinkResult(error: "\(links[index].codeHost) does not take commit statuses, so there is nothing to write back to.")
                }
            }
            if let counts { links[index].ciCounts = counts }
            if let writeBack { links[index].writeBack = writeBack }
            return RepoLinkResult(link: links[index])
        }

        public mutating func delete(_ id: String) -> Bool {
            guard let index = links.firstIndex(where: { $0.id == id }) else { return false }
            links.remove(at: index)
            return true
        }
    }

    /// How a pair was found, as the server decides it (the request's `source` is
    /// ignored): the stub's own suggestion for it, else by hand.
    static func repoLinkSource(code: String, peer: String) -> RepoLinkSource {
        repoLinkSuggestions.first { canonical($0.codeRepoUrl) == canonical(code) && canonical($0.peerRepoUrl) == canonical(peer) }?.source ?? .manual
    }

    /// Trimmed of a trailing slash and `.git`, as a stand-in for the server's canonical form.
    static func canonical(_ url: String) -> String {
        var text = url.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix(".git") { text.removeLast(4) }
        return text
    }

    /// The host of an https URL; nil for anything else.
    static func host(_ url: String) -> String? {
        guard let parsed = URLComponents(string: canonical(url)), parsed.scheme == "https",
              let host = parsed.host, !host.isEmpty, parsed.path.split(separator: "/").count >= 2 else { return nil }
        return host.lowercased()
    }

    // MARK: linked CI

    public enum LinkedCiSample: String, CaseIterable, Sendable {
        case allGreenOnTheMirrorCountedOnly, mirrorBehind, bothCountedOneFails, mirrorUnreachable
        /// Not the fixture's: a plain git code host (`noCi`, never counted) whose
        /// linked GitHub mirror passes, so the verdict is the mirror's.
        case noCiOnTheCodeHost
    }

    /// `PlainGitForge.NoCiDetail`.
    public static let plainGitNoCiDetail = "It is a plain git remote, with no CI of its own."

    /// The SHA that picks each sample.
    public static let linkedCiShas: [LinkedCiSample: String] = [
        .allGreenOnTheMirrorCountedOnly: linkedSha,
        .mirrorBehind: "be41d0000000000000000000000000000000000b",
        .bothCountedOneFails: "fa11ed0000000000000000000000000000000000",
        .mirrorUnreachable: "0ff11e0000000000000000000000000000000000",
        .noCiOnTheCodeHost: "00c1000000000000000000000000000000000000",
    ]

    /// What `GET …/repo-links/ci` answers: nil for a SHA that picks none.
    public static func linkedCi(session: String, sha: String?) -> LinkedCiStatus? {
        let sample: LinkedCiSample
        if let sha {
            guard let found = linkedCiShas.first(where: { $0.value == sha.lowercased() })?.key else { return nil }
            sample = found
        } else {
            sample = session == runningId ? .mirrorBehind : .allGreenOnTheMirrorCountedOnly
        }
        return linkedCi(sample)
    }

    /// A directory in either stub session's workspace that is not an attached repository.
    public static let unattachedDirectory = "scratch"

    /// `RepoLinkSuggester`'s answer for a directory the session hasn't attached.
    public static func unattachedSuggestions(_ directory: String?) -> RepoLinkSuggestions {
        let what = directory.map { $0.isEmpty ? "The workspace root" : "\"\($0)\"" } ?? "The workspace root"
        return RepoLinkSuggestions(codeRepoUrl: "", suggestions: [], notes: [
            "\(what) is not one of the session's attached repositories, so no links are suggested for it.",
        ])
    }

    /// A sample exactly as the fixture has it (`noCiOnTheCodeHost` excepted: the
    /// fixture predates it, so it is written from `LinkedCiService`).
    public static func linkedCi(_ sample: LinkedCiSample) -> LinkedCiStatus {
        let codeRun = { (result: LinkedCiRunResult) in
            LinkedCiRun(
                id: "1038", number: "171", pipeline: "ci.yml", trigger: "push", state: .completed, result: result,
                webUrl: "https://git.sand.town/sand_head/slopcoder-mobile/actions/runs/171"
            )
        }
        let peerRun = { (result: LinkedCiRunResult) in
            LinkedCiRun(
                id: "46770266177", number: "138", pipeline: "ci", trigger: "push", state: .completed, result: result,
                webUrl: "https://github.com/sand-head/slopcoder-mobile/actions/runs/46770266177"
            )
        }
        let code = { (counted: Bool, answer: LinkedCiAnswer, run: LinkedCiRunResult) in
            LinkedCiHost(
                host: "git.sand.town", repo: "sand_head/slopcoder-mobile", role: .codeHost, counted: counted,
                state: .read, answer: answer, runs: [codeRun(run)]
            )
        }
        let peer = { (state: LinkedCiHostState, answer: LinkedCiAnswer, detail: String?, runs: [LinkedCiRun], mirror: LinkedMirrorInfo?) in
            LinkedCiHost(
                host: "github.com", repo: "sand-head/slopcoder-mobile", role: .peer, counted: true,
                state: state, answer: answer, detail: detail, runs: runs, mirror: mirror
            )
        }
        let hosts: [LinkedCiHost]
        let verdict: LinkedCiAnswer
        switch sample {
        case .allGreenOnTheMirrorCountedOnly:
            verdict = .passing
            hosts = [code(false, .failing, .failure), peer(.read, .passing, nil, [peerRun(.success)], nil)]
        case .mirrorBehind:
            verdict = .incomplete
            hosts = [
                code(true, .passing, .success),
                peer(
                    .notMirrored, .notMirrored, "github.com has no commit \(linkedSha) yet.", [],
                    LinkedMirrorInfo(lastSyncedAt: "2026-12-02T08:00:00+00:00", lastError: nil, interval: "8h0m0s", syncOnCommit: true)
                ),
            ]
        case .bothCountedOneFails:
            verdict = .failing
            hosts = [code(true, .passing, .success), peer(.read, .failing, nil, [peerRun(.failure)], nil)]
        case .mirrorUnreachable:
            verdict = .incomplete
            hosts = [
                code(true, .passing, .success),
                peer(.unavailable, .unavailable, "Couldn't reach GitHub: connection refused (scripted)", [], nil),
            ]
        case .noCiOnTheCodeHost:
            verdict = .passing
            hosts = [
                LinkedCiHost(
                    host: "git.internal", repo: "sand/slopcoder-mobile", role: .codeHost, counted: false,
                    state: .noCi, answer: .noCi, detail: plainGitNoCiDetail
                ),
                peer(.read, .passing, nil, [peerRun(.success)], nil),
            ]
        }
        return LinkedCiStatus(repo: "slopcoder-mobile", sha: linkedSha, verdict: verdict, hosts: hosts, writeBack: nil)
    }
}

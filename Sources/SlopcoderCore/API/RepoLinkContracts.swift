// Linked repositories: one repository whose code is on one git connection and
// whose CI (and deployments) run on a mirror on another, joined by commit SHA.
// Hand-ported from `src/SlopCoder.Contracts/IRepoLinksApi.cs`; behaviour in the
// slopcoder repo's `docs/repo-links.md`, exact server output in
// `Tests/SlopcoderCoreTests/Fixtures/repo-links.json` (a byte-for-byte copy of
// that repo's `tests/fixtures/repo-links.json`).
//
// Unlike the rest of the seam, every enumerated field here is a lowercase-camel
// **string** on the wire. Each is a struct over its raw string, so a word a
// newer server adds is kept as it came and reads as unknown (`isKnown` false)
// instead of failing the decode; `RepoLinkWords` never shows an unknown answer
// as a pass.

import Foundation

/// A string-backed wire word (repo links, git sign-in descriptors): known members
/// are constants, anything else is kept.
public protocol WireWord: RawRepresentable, Codable, Hashable, Sendable where RawValue == String {
    init(rawValue: String)
    static var allKnown: [Self] { get }
}

extension WireWord {
    public var isKnown: Bool { Self.allKnown.contains(self) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self.init(rawValue: (try? c.decode(String.self)) ?? "")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// `kind`: only `mirror` so far.
public struct RepoLinkKind: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let mirror = RepoLinkKind(rawValue: "mirror")
    public static let allKnown: [RepoLinkKind] = [.mirror]
}

/// How the counterpart was found. The server reads anything else as `manual`.
public struct RepoLinkSource: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    /// The code host's push mirrors (Forgejo `push_mirrors`).
    public static let forgeDeclared = RepoLinkSource(rawValue: "forgeDeclared")
    /// Another remote of the session's checkout.
    public static let gitRemote = RepoLinkSource(rawValue: "gitRemote")
    public static let manual = RepoLinkSource(rawValue: "manual")
    public static let allKnown: [RepoLinkSource] = [.forgeDeclared, .gitRemote, .manual]
}

/// Which hosts count toward a commit's combined verdict.
public struct RepoLinkCiCounts: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let both = RepoLinkCiCounts(rawValue: "both")
    public static let peerOnly = RepoLinkCiCounts(rawValue: "peerOnly")
    public static let codeHostOnly = RepoLinkCiCounts(rawValue: "codeHostOnly")
    public static let allKnown: [RepoLinkCiCounts] = [.both, .peerOnly, .codeHostOnly]
}

/// A host's answer, and the combined verdict (which takes the first five only).
public struct LinkedCiAnswer: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let failing = LinkedCiAnswer(rawValue: "failing")
    public static let waitingForApproval = LinkedCiAnswer(rawValue: "waitingForApproval")
    public static let incomplete = LinkedCiAnswer(rawValue: "incomplete")
    public static let passing = LinkedCiAnswer(rawValue: "passing")
    public static let noneRan = LinkedCiAnswer(rawValue: "noneRan")
    /// A host's answer only: the peer has no such commit yet.
    public static let notMirrored = LinkedCiAnswer(rawValue: "notMirrored")
    /// A host's answer only: it could not be read.
    public static let unavailable = LinkedCiAnswer(rawValue: "unavailable")
    /// A host's answer only: a code host that serves no CI of its own (a plain
    /// git remote, a Tangled repository without a spindle). Never counted.
    public static let noCi = LinkedCiAnswer(rawValue: "noCi")
    public static let allKnown: [LinkedCiAnswer] = [
        .failing, .waitingForApproval, .incomplete, .passing, .noneRan, .notMirrored, .unavailable, .noCi,
    ]
}

public struct LinkedCiRole: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let codeHost = LinkedCiRole(rawValue: "codeHost")
    public static let peer = LinkedCiRole(rawValue: "peer")
    public static let allKnown: [LinkedCiRole] = [.codeHost, .peer]
}

/// Whether a host could be read for the commit.
public struct LinkedCiHostState: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let read = LinkedCiHostState(rawValue: "read")
    public static let notMirrored = LinkedCiHostState(rawValue: "notMirrored")
    public static let unavailable = LinkedCiHostState(rawValue: "unavailable")
    /// The code host serves no CI of its own; `detail` says why.
    public static let noCi = LinkedCiHostState(rawValue: "noCi")
    public static let allKnown: [LinkedCiHostState] = [.read, .notMirrored, .unavailable, .noCi]
}

public struct LinkedCiRunState: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let queued = LinkedCiRunState(rawValue: "queued")
    public static let waiting = LinkedCiRunState(rawValue: "waiting")
    public static let running = LinkedCiRunState(rawValue: "running")
    public static let finalizing = LinkedCiRunState(rawValue: "finalizing")
    public static let completed = LinkedCiRunState(rawValue: "completed")
    public static let allKnown: [LinkedCiRunState] = [.queued, .waiting, .running, .finalizing, .completed]
}

public struct LinkedCiRunResult: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let success = LinkedCiRunResult(rawValue: "success")
    public static let failure = LinkedCiRunResult(rawValue: "failure")
    public static let error = LinkedCiRunResult(rawValue: "error")
    public static let cancelled = LinkedCiRunResult(rawValue: "cancelled")
    public static let skipped = LinkedCiRunResult(rawValue: "skipped")
    public static let timedOut = LinkedCiRunResult(rawValue: "timedOut")
    public static let neutral = LinkedCiRunResult(rawValue: "neutral")
    public static let allKnown: [LinkedCiRunResult] = [.success, .failure, .error, .cancelled, .skipped, .timedOut, .neutral]
}

// MARK: - links

/// A confirmed link, as its owner manages it (`RepoLinkSummary`).
public struct RepoLinkSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// The repository sessions work in, canonical.
    public var codeRepoUrl: String
    public var codeHost: String
    /// Its counterpart, canonical.
    public var peerRepoUrl: String
    public var peerHost: String
    public var kind: RepoLinkKind
    public var source: RepoLinkSource
    public var ciCounts: RepoLinkCiCounts
    public var writeBack: Bool
    /// Whether the code host takes commit statuses at all; write-back cannot be turned on otherwise.
    public var writeBackAvailable: Bool
    public var confirmedAt: String?
    /// Why the link cannot be used right now; nil when it can.
    public var problem: String?

    public init(
        id: String = "", codeRepoUrl: String = "", codeHost: String = "", peerRepoUrl: String = "", peerHost: String = "",
        kind: RepoLinkKind = .mirror, source: RepoLinkSource = .manual, ciCounts: RepoLinkCiCounts = .both,
        writeBack: Bool = false, writeBackAvailable: Bool = false, confirmedAt: String? = nil, problem: String? = nil
    ) {
        self.id = id
        self.codeRepoUrl = codeRepoUrl
        self.codeHost = codeHost
        self.peerRepoUrl = peerRepoUrl
        self.peerHost = peerHost
        self.kind = kind
        self.source = source
        self.ciCounts = ciCounts
        self.writeBack = writeBack
        self.writeBackAvailable = writeBackAvailable
        self.confirmedAt = confirmedAt
        self.problem = problem
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(.id) ?? ""
        codeRepoUrl = c.lenient(.codeRepoUrl) ?? ""
        codeHost = c.lenient(.codeHost) ?? ""
        peerRepoUrl = c.lenient(.peerRepoUrl) ?? ""
        peerHost = c.lenient(.peerHost) ?? ""
        kind = c.lenient(.kind) ?? RepoLinkKind(rawValue: "")
        source = c.lenient(.source) ?? RepoLinkSource(rawValue: "")
        ciCounts = c.lenient(.ciCounts) ?? RepoLinkCiCounts(rawValue: "")
        writeBack = c.lenient(.writeBack) ?? false
        writeBackAvailable = c.lenient(.writeBackAvailable) ?? false
        confirmedAt = c.lenient(.confirmedAt)
        problem = c.lenient(.problem)
    }
}

/// A counterpart found but not yet confirmed or dismissed. Never stored.
public struct RepoLinkSuggestion: Codable, Hashable, Sendable {
    public var codeRepoUrl: String
    public var peerRepoUrl: String
    public var peerHost: String
    public var source: RepoLinkSource
    /// Whether the user has a connection that serves the peer; without one it cannot be confirmed.
    public var connectionAvailable: Bool
    /// What to show beside it ("Connect gitlab.com under Settings › Connections to link it.").
    public var note: String?

    public init(
        codeRepoUrl: String = "", peerRepoUrl: String = "", peerHost: String = "", source: RepoLinkSource = .manual,
        connectionAvailable: Bool = false, note: String? = nil
    ) {
        self.codeRepoUrl = codeRepoUrl
        self.peerRepoUrl = peerRepoUrl
        self.peerHost = peerHost
        self.source = source
        self.connectionAvailable = connectionAvailable
        self.note = note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codeRepoUrl = c.lenient(.codeRepoUrl) ?? ""
        peerRepoUrl = c.lenient(.peerRepoUrl) ?? ""
        peerHost = c.lenient(.peerHost) ?? ""
        source = c.lenient(.source) ?? RepoLinkSource(rawValue: "")
        connectionAvailable = c.lenient(.connectionAvailable) ?? false
        note = c.lenient(.note)
    }
}

public struct RepoLinkSuggestions: Codable, Hashable, Sendable {
    public var codeRepoUrl: String
    public var suggestions: [RepoLinkSuggestion]
    /// What limited the search, as sentences.
    public var notes: [String]

    public init(codeRepoUrl: String = "", suggestions: [RepoLinkSuggestion] = [], notes: [String] = []) {
        self.codeRepoUrl = codeRepoUrl
        self.suggestions = suggestions
        self.notes = notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        codeRepoUrl = c.lenient(.codeRepoUrl) ?? ""
        suggestions = c.lenient(.suggestions) ?? []
        notes = c.lenient(.notes) ?? []
    }
}

/// Confirm (or re-confirm after a dismissal) a link. `source` is still accepted
/// but ignored: the server decides how the pair was found. The app sends the
/// suggestion's, as the web does.
public struct ConfirmRepoLinkRequest: Codable, Hashable, Sendable {
    public var codeRepoUrl: String
    public var peerRepoUrl: String
    public var source: RepoLinkSource

    public init(codeRepoUrl: String, peerRepoUrl: String, source: RepoLinkSource) {
        self.codeRepoUrl = codeRepoUrl
        self.peerRepoUrl = peerRepoUrl
        self.source = source
    }
}

/// "Never": the pair is not suggested again. Undone by confirming it.
public struct DismissRepoLinkRequest: Codable, Hashable, Sendable {
    public var codeRepoUrl: String
    public var peerRepoUrl: String

    public init(codeRepoUrl: String, peerRepoUrl: String) {
        self.codeRepoUrl = codeRepoUrl
        self.peerRepoUrl = peerRepoUrl
    }
}

/// Change a confirmed link; a nil field is left out of the body and so left as it is.
public struct UpdateRepoLinkRequest: Codable, Hashable, Sendable {
    public var ciCounts: RepoLinkCiCounts?
    public var writeBack: Bool?

    public init(ciCounts: RepoLinkCiCounts? = nil, writeBack: Bool? = nil) {
        self.ciCounts = ciCounts
        self.writeBack = writeBack
    }
}

/// A link after a change, or why the change was refused (then nothing changed).
public struct RepoLinkResult: Codable, Hashable, Sendable {
    public var link: RepoLinkSummary?
    public var error: String?

    public init(link: RepoLinkSummary? = nil, error: String? = nil) {
        self.link = link
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        link = c.lenient(.link)
        error = c.lenient(.error)
    }
}

// MARK: - linked CI

/// One commit's CI across a session repository and its confirmed links.
public struct LinkedCiStatus: Codable, Hashable, Sendable {
    /// The session repository's directory name.
    public var repo: String
    public var sha: String
    /// The one answer over the counted hosts.
    public var verdict: LinkedCiAnswer
    /// The code host first, then each peer; every host is listed whether it counts or not.
    public var hosts: [LinkedCiHost]
    /// What write-back did this time, as a sentence; nil when it is off.
    public var writeBack: String?

    public init(repo: String = "", sha: String = "", verdict: LinkedCiAnswer = .noneRan, hosts: [LinkedCiHost] = [], writeBack: String? = nil) {
        self.repo = repo
        self.sha = sha
        self.verdict = verdict
        self.hosts = hosts
        self.writeBack = writeBack
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repo = c.lenient(.repo) ?? ""
        sha = c.lenient(.sha) ?? ""
        verdict = c.lenient(.verdict) ?? LinkedCiAnswer(rawValue: "")
        hosts = c.lenient(.hosts) ?? []
        writeBack = c.lenient(.writeBack)
    }
}

public struct LinkedCiHost: Codable, Hashable, Sendable {
    public var host: String
    public var repo: String
    public var role: LinkedCiRole
    public var counted: Bool
    public var state: LinkedCiHostState
    public var answer: LinkedCiAnswer
    /// Why the host could not be read, or has no such commit; nil when read.
    public var detail: String?
    public var runs: [LinkedCiRun]
    public var statuses: [LinkedCiCheck]
    public var checks: [LinkedCiCheck]
    public var deployments: [LinkedDeployment]
    /// What the code host says about its push mirror to this peer (peers only).
    public var mirror: LinkedMirrorInfo?

    public init(
        host: String = "", repo: String = "", role: LinkedCiRole = .codeHost, counted: Bool = true,
        state: LinkedCiHostState = .read, answer: LinkedCiAnswer = .noneRan, detail: String? = nil,
        runs: [LinkedCiRun] = [], statuses: [LinkedCiCheck] = [], checks: [LinkedCiCheck] = [],
        deployments: [LinkedDeployment] = [], mirror: LinkedMirrorInfo? = nil
    ) {
        self.host = host
        self.repo = repo
        self.role = role
        self.counted = counted
        self.state = state
        self.answer = answer
        self.detail = detail
        self.runs = runs
        self.statuses = statuses
        self.checks = checks
        self.deployments = deployments
        self.mirror = mirror
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = c.lenient(.host) ?? ""
        repo = c.lenient(.repo) ?? ""
        role = c.lenient(.role) ?? LinkedCiRole(rawValue: "")
        counted = c.lenient(.counted) ?? false
        state = c.lenient(.state) ?? LinkedCiHostState(rawValue: "")
        answer = c.lenient(.answer) ?? LinkedCiAnswer(rawValue: "")
        detail = c.lenient(.detail)
        runs = c.lenient(.runs) ?? []
        statuses = c.lenient(.statuses) ?? []
        checks = c.lenient(.checks) ?? []
        deployments = c.lenient(.deployments) ?? []
        mirror = c.lenient(.mirror)
    }
}

public struct LinkedCiRun: Codable, Hashable, Sendable {
    /// The run id `get_ci_logs` takes with this host.
    public var id: String
    public var number: String?
    public var pipeline: String
    public var trigger: String
    public var state: LinkedCiRunState
    /// Nil until completed.
    public var result: LinkedCiRunResult?
    public var webUrl: String?

    public init(
        id: String = "", number: String? = nil, pipeline: String = "", trigger: String = "",
        state: LinkedCiRunState = .completed, result: LinkedCiRunResult? = nil, webUrl: String? = nil
    ) {
        self.id = id
        self.number = number
        self.pipeline = pipeline
        self.trigger = trigger
        self.state = state
        self.result = result
        self.webUrl = webUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(.id) ?? ""
        number = c.lenient(.number)
        pipeline = c.lenient(.pipeline) ?? ""
        trigger = c.lenient(.trigger) ?? ""
        state = c.lenient(.state) ?? LinkedCiRunState(rawValue: "")
        result = c.lenient(.result)
        webUrl = c.lenient(.webUrl)
    }
}

/// A commit status or a check run that no listed run already stands for.
/// `state` is the forge's own word (a status's state, a check's conclusion or status).
public struct LinkedCiCheck: Codable, Hashable, Sendable {
    public var name: String
    public var state: String
    public var description: String?
    public var webUrl: String?

    public init(name: String = "", state: String = "", description: String? = nil, webUrl: String? = nil) {
        self.name = name
        self.state = state
        self.description = description
        self.webUrl = webUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(.name) ?? ""
        state = c.lenient(.state) ?? ""
        description = c.lenient(.description)
        webUrl = c.lenient(.webUrl)
    }
}

/// A deployment of the commit, derived from the CI host on each read.
public struct LinkedDeployment: Codable, Hashable, Sendable {
    public var environment: String
    public var state: String?
    public var environmentUrl: String?
    public var logUrl: String?
    public var at: String?

    public init(environment: String = "", state: String? = nil, environmentUrl: String? = nil, logUrl: String? = nil, at: String? = nil) {
        self.environment = environment
        self.state = state
        self.environmentUrl = environmentUrl
        self.logUrl = logUrl
        self.at = at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        environment = c.lenient(.environment) ?? ""
        state = c.lenient(.state)
        environmentUrl = c.lenient(.environmentUrl)
        logUrl = c.lenient(.logUrl)
        at = c.lenient(.at)
    }
}

public struct LinkedMirrorInfo: Codable, Hashable, Sendable {
    public var lastSyncedAt: String?
    public var lastError: String?
    /// Go's duration words, as Forgejo gives them ("8h0m0s").
    public var interval: String?
    public var syncOnCommit: Bool?

    public init(lastSyncedAt: String? = nil, lastError: String? = nil, interval: String? = nil, syncOnCommit: Bool? = nil) {
        self.lastSyncedAt = lastSyncedAt
        self.lastError = lastError
        self.interval = interval
        self.syncOnCommit = syncOnCommit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastSyncedAt = c.lenient(.lastSyncedAt)
        lastError = c.lenient(.lastError)
        interval = c.lenient(.interval)
        syncOnCommit = c.lenient(.syncOnCommit)
    }
}

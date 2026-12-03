// How each kind of git service signs in (`GET /api/seam/git/kinds`,
// `GitKindSignIn` in `src/SlopCoder.Contracts/IGitApi.cs`), and what a forge
// can do (`GitCapabilityNames` there). The token form is built from these
// descriptors rather than from per-kind code, so a kind the server adds needs
// little more here than its name.
//
// `instance` and `methods` are strings on the wire; a word this build doesn't
// know is kept and read as unknown. A server from before the route answers 404,
// and the app then uses `GitKindSignIn.fallback`: today's GitHub and Forgejo.

import Foundation

/// Whether the token form asks for an instance URL.
public struct GitKindInstance: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    /// Never asked; it is `defaultInstance`.
    public static let fixed = GitKindInstance(rawValue: "fixed")
    /// Asked; empty means `defaultInstance`.
    public static let optional = GitKindInstance(rawValue: "optional")
    /// Asked, and must be typed.
    public static let required = GitKindInstance(rawValue: "required")
    public static let allKnown: [GitKindInstance] = [.fixed, .optional, .required]
}

/// Whether the token form asks for a username sent with the token (a plain git host).
public struct GitKindUsername: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    /// Never: the service says whose token it is. Also what an older server's absence means.
    public static let none = GitKindUsername(rawValue: "none")
    public static let optional = GitKindUsername(rawValue: "optional")
    public static let required = GitKindUsername(rawValue: "required")
    public static let allKnown: [GitKindUsername] = [.none, .optional, .required]
}

/// One way a kind signs in.
public struct GitSignInMethod: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    /// `POST /git/connections/token`: the token form.
    public static let token = GitSignInMethod(rawValue: "token")
    /// The browser sign-in through a registered app, which lands on a cookie session: on the web.
    public static let oAuth = GitSignInMethod(rawValue: "oauth")
    /// Tangled's `POST /git/connections/tangled`: its own form.
    public static let appPassword = GitSignInMethod(rawValue: "appPassword")
    /// Tangled's browser sign-in: on the web.
    public static let atprotoOAuth = GitSignInMethod(rawValue: "atprotoOAuth")
    public static let allKnown: [GitSignInMethod] = [.token, .oAuth, .appPassword, .atprotoOAuth]
}

/// How one kind of git service is connected on this server.
public struct GitKindSignIn: Codable, Hashable, Sendable {
    public var kind: GitServiceKind
    /// What to call it: "GitLab".
    public var label: String
    public var instance: GitKindInstance
    /// The instance an empty URL means, or the fixed one; nil when one must be typed.
    public var defaultInstance: String?
    public var methods: [GitSignInMethod]
    /// One sentence on what the token needs; nil without `token`.
    public var tokenHint: String?
    /// What this kind of forge can do (`GitCapability`), the same for every connection to it.
    public var capabilities: [String]
    /// Whether a username goes with the token; `none` when the server didn't say.
    public var username: GitKindUsername

    public init(
        kind: GitServiceKind, label: String, instance: GitKindInstance, defaultInstance: String? = nil,
        methods: [GitSignInMethod] = [.token], tokenHint: String? = nil, capabilities: [String] = [],
        username: GitKindUsername = .none
    ) {
        self.username = username
        self.kind = kind
        self.label = label
        self.instance = instance
        self.defaultInstance = defaultInstance
        self.methods = methods
        self.tokenHint = tokenHint
        self.capabilities = capabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = c.lenient(.kind) ?? GitServiceKind(rawValue: -1)
        label = c.lenient(.label) ?? ""
        instance = c.lenient(.instance) ?? GitKindInstance(rawValue: "")
        defaultInstance = c.lenient(.defaultInstance)
        // Element by element: one odd entry costs only itself.
        methods = (c.lenient(.methods) as [JSONValue]?)?.compactMap { $0.string.map(GitSignInMethod.init(rawValue:)) } ?? []
        tokenHint = c.lenient(.tokenHint)
        capabilities = (c.lenient(.capabilities) as [JSONValue]?)?.compactMap(\.string) ?? []
        username = c.lenient(.username) ?? .none
    }

    /// Whether the form asks for a username: a word this build doesn't know
    /// asks, without insisting (the server says if it must be there).
    public var usernameMode: GitKindUsername {
        username.isKnown ? username : .optional
    }

    /// The name to show: the server's label, else this build's, else the number.
    public var name: String {
        if !label.jsTrim.isEmpty { return label }
        return kind.label ?? "Git service \(kind.rawValue)"
    }

    public var signsInWithToken: Bool { methods.contains(.token) }

    /// Whether a browser sign-in exists for it (only where an app is registered, for `oauth`).
    public var signsInOnTheWeb: Bool { methods.contains(.oAuth) || methods.contains(.atprotoOAuth) }

    /// How the form treats the instance. A word this build doesn't know asks
    /// for one: optional when an empty one has a meaning, required otherwise.
    public var instanceMode: GitKindInstance {
        if instance.isKnown { return instance }
        return defaultInstance?.jsTrim.isEmpty == false ? .optional : .required
    }

    /// What a server from before `/git/kinds` connects with a token: GitHub and
    /// a Forgejo, as the form had them hard-coded. Its words are the web form's then.
    public static let fallback: [GitKindSignIn] = [
        GitKindSignIn(
            kind: .gitHub, label: "GitHub", instance: .fixed, defaultInstance: "https://github.com", methods: [.token, .oAuth],
            tokenHint: "A classic token needs repo (and workflow to push changes to workflow files). A fine-grained token needs contents, pull requests and issues (read and write), and metadata (read), on the repositories you'll use.",
            capabilities: GitCapabilities.byKind[.gitHub] ?? []
        ),
        GitKindSignIn(
            kind: .forgejo, label: "Forgejo", instance: .required, methods: [.token, .oAuth],
            tokenHint: "Create one under Settings → Applications on the instance, with read and write on repository and issue, and read on user.",
            capabilities: GitCapabilities.byKind[.forgejo] ?? []
        ),
    ]
}

/// The stable capability names (`GitCapabilityNames`): never renamed or reused, only added.
public enum GitCapability {
    public static let repoSearch = "repos.search"
    public static let privateRepos = "repos.private"
    public static let mirrors = "repos.mirrors"
    public static let mirrorSync = "repos.mirrorSync"
    public static let readFileAtRef = "repos.readFileAtRef"
    public static let changeRequests = "changes"
    public static let changeRounds = "changes.rounds"
    public static let draftChanges = "changes.drafts"
    public static let lineComments = "changes.lineComments"
    public static let multiLineComments = "changes.multiLineComments"
    public static let threadedReplies = "changes.threadedReplies"
    public static let reviewVerdicts = "changes.reviewVerdicts"
    public static let pendingReviews = "changes.pendingReviews"
    public static let applicableSuggestions = "changes.applicableSuggestions"
    public static let patchTextInFileList = "changes.patchTextInFileList"
    public static let issues = "issues"
    public static let statusesRead = "statuses.read"
    public static let statusesWrite = "statuses.write"
    public static let statusWriteCreatesCi = "statuses.writeCreatesCi"
    public static let ciRuns = "ci.runs"
    public static let ciJobs = "ci.jobs"
    public static let ciLogs = "ci.logs"
    public static let ciControl = "ci.control"
    public static let ciDispatch = "ci.dispatch"
    public static let deployments = "deployments"

    /// Every name, in the server's flag order.
    public static let all = [
        repoSearch, privateRepos, mirrors, readFileAtRef, mirrorSync, changeRequests, changeRounds, draftChanges,
        lineComments, multiLineComments, threadedReplies, reviewVerdicts, pendingReviews, applicableSuggestions,
        patchTextInFileList, issues, statusesRead, statusesWrite, statusWriteCreatesCi, ciRuns, ciJobs, ciLogs,
        ciControl, ciDispatch, deployments,
    ]
}

/// What a connection's forge can do: the server's list when it sent one, else
/// what this build knows of the kind (the server's own tables when this was
/// written), else nothing — an unknown kind offers nothing it can't vouch for.
public enum GitCapabilities {
    public static func of(_ connection: GitConnectionSummary) -> Set<String> {
        Set(connection.capabilities ?? byKind[connection.kind] ?? [])
    }

    public static func can(_ connection: GitConnectionSummary, _ capability: String) -> Bool {
        of(connection).contains(capability)
    }

    /// The fallback for a server that sends no capabilities: `RestDialect.GitHub`,
    /// `RestDialect.Forgejo`, `TangledForge.Capabilities`,
    /// `GitLabForge.StaticCapabilities`, Azure DevOps' (docs/forges.md) and
    /// `PlainGitForge` (none) in the slopcoder repo, as names.
    public static let byKind: [GitServiceKind: [String]] = {
        typealias C = GitCapability
        return [
            .gitHub: [
                C.repoSearch, C.privateRepos, C.readFileAtRef, C.changeRequests, C.draftChanges, C.lineComments,
                C.multiLineComments, C.threadedReplies, C.reviewVerdicts, C.pendingReviews, C.applicableSuggestions,
                C.patchTextInFileList, C.issues, C.statusesRead, C.statusesWrite, C.ciRuns, C.ciJobs, C.ciLogs,
                C.ciControl, C.ciDispatch, C.deployments,
            ],
            .forgejo: [
                C.repoSearch, C.privateRepos, C.mirrors, C.readFileAtRef, C.mirrorSync, C.changeRequests, C.draftChanges,
                C.lineComments, C.reviewVerdicts, C.pendingReviews, C.issues, C.statusesRead, C.statusesWrite,
                C.ciRuns, C.ciJobs, C.ciLogs, C.ciControl, C.ciDispatch,
            ],
            .tangled: [
                C.readFileAtRef, C.changeRequests, C.changeRounds, C.threadedReplies, C.issues, C.statusesRead,
                C.ciRuns, C.ciJobs, C.ciLogs,
            ],
            .gitLab: [
                C.repoSearch, C.privateRepos, C.mirrors, C.mirrorSync, C.changeRequests, C.draftChanges,
                C.lineComments, C.reviewVerdicts, C.pendingReviews, C.applicableSuggestions, C.issues,
                C.statusesRead, C.statusesWrite, C.statusWriteCreatesCi, C.ciRuns, C.ciJobs, C.ciLogs, C.ciControl,
                C.ciDispatch, C.deployments,
            ],
            .azureDevOps: [
                C.repoSearch, C.privateRepos, C.changeRequests, C.draftChanges, C.lineComments, C.multiLineComments,
                C.statusesRead, C.statusesWrite, C.ciRuns, C.ciJobs, C.ciLogs, C.ciControl, C.ciDispatch,
            ],
            .git: [],
        ]
    }()
}

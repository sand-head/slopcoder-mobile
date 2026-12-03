// The Connectors page (connectors phase 6): one page for git sign-ins,
// messaging channels and MCP servers. Hand-ported from
// `src/SlopCoder.Contracts/IConnectorsApi.cs`; behaviour in the slopcoder
// repo's `docs/connectors-page.md`; the exact wire in
// `Tests/SlopcoderCoreTests/Fixtures/connectors/` (a byte-for-byte copy of that
// repo's `tests/fixtures/connectors/`).
//
// Every enumerated field is a lowercase-camel **string** (`WireWord`): a word a
// newer server adds is kept as it came and reads as unknown. The unknown-value
// rule (`ConnectorWords` applies it): an unknown family draws a generic row; an
// unknown capability, sign-in method or action is skipped; an unknown health
// state, attention kind or OAuth error shows its message; an unknown severity is
// a warning; an unknown tool kind, permission, behaviour or scope is "Other" and
// read-only; an unknown routine decision is "Not allowed" and goes back as it came.
//
// Null means unchanged in every update request; the encoder omits nil, which
// the server reads the same way. Secrets (tokens, passwords, MCP secret values,
// the OAuth verifier) go in requests only, and every request carrying one has a
// `description` that leaves it out.

import Foundation

// MARK: - words

/// `family`: what a connector row is.
public struct ConnectorFamily: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let git = ConnectorFamily(rawValue: "git")
    public static let channel = ConnectorFamily(rawValue: "channel")
    public static let mcp = ConnectorFamily(rawValue: "mcp")
    public static let allKnown: [ConnectorFamily] = [.git, .channel, .mcp]
}

/// A capability chip's key.
public struct ConnectorCapabilityKey: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    /// Phase 7: shown muted, never clickable, until then.
    public static let content = ConnectorCapabilityKey(rawValue: "content")
    public static let tools = ConnectorCapabilityKey(rawValue: "tools")
    public static let workspaceSources = ConnectorCapabilityKey(rawValue: "workspaceSources")
    public static let messaging = ConnectorCapabilityKey(rawValue: "messaging")
    public static let events = ConnectorCapabilityKey(rawValue: "events")
    public static let guidance = ConnectorCapabilityKey(rawValue: "guidance")
    public static let allKnown: [ConnectorCapabilityKey] = [.content, .tools, .workspaceSources, .messaging, .events, .guidance]
}

/// How a definition signs in.
public struct ConnectorSignInMethodKind: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let oAuth = ConnectorSignInMethodKind(rawValue: "oauth")
    public static let atprotoOAuth = ConnectorSignInMethodKind(rawValue: "atprotoOAuth")
    public static let token = ConnectorSignInMethodKind(rawValue: "token")
    public static let appPassword = ConnectorSignInMethodKind(rawValue: "appPassword")
    public static let channelForm = ConnectorSignInMethodKind(rawValue: "channelForm")
    public static let mcpUrl = ConnectorSignInMethodKind(rawValue: "mcpUrl")
    public static let stdio = ConnectorSignInMethodKind(rawValue: "stdio")
    public static let allKnown: [ConnectorSignInMethodKind] = [.oAuth, .atprotoOAuth, .token, .appPassword, .channelForm, .mcpUrl, .stdio]

    /// A browser sign-in: through `connectors/oauth/start`.
    public var isBrowser: Bool { self == .oAuth || self == .atprotoOAuth }
}

/// Whether a form asks for an instance URL or a username.
public struct ConnectorFieldMode: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let none = ConnectorFieldMode(rawValue: "none")
    public static let fixed = ConnectorFieldMode(rawValue: "fixed")
    public static let optional = ConnectorFieldMode(rawValue: "optional")
    public static let required = ConnectorFieldMode(rawValue: "required")
    public static let allKnown: [ConnectorFieldMode] = [.none, .fixed, .optional, .required]
}

/// What a connected account holds.
public struct ConnectorCredential: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let oAuth = ConnectorCredential(rawValue: "oauth")
    public static let token = ConnectorCredential(rawValue: "token")
    public static let appPassword = ConnectorCredential(rawValue: "appPassword")
    public static let secret = ConnectorCredential(rawValue: "secret")
    public static let none = ConnectorCredential(rawValue: "none")
    public static let allKnown: [ConnectorCredential] = [.oAuth, .token, .appPassword, .secret, .none]
}

public struct ConnectorHealthState: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let ok = ConnectorHealthState(rawValue: "ok")
    public static let unchecked = ConnectorHealthState(rawValue: "unchecked")
    public static let stdio = ConnectorHealthState(rawValue: "stdio")
    public static let listening = ConnectorHealthState(rawValue: "listening")
    public static let needsSignIn = ConnectorHealthState(rawValue: "needsSignIn")
    public static let noRenewal = ConnectorHealthState(rawValue: "noRenewal")
    public static let error = ConnectorHealthState(rawValue: "error")
    public static let off = ConnectorHealthState(rawValue: "off")
    public static let allKnown: [ConnectorHealthState] = [.ok, .unchecked, .stdio, .listening, .needsSignIn, .noRenewal, .error, .off]
}

/// How loudly to show a health line or an attention item. Unknown is a warning.
public struct ConnectorSeverity: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let info = ConnectorSeverity(rawValue: "info")
    public static let warning = ConnectorSeverity(rawValue: "warning")
    public static let error = ConnectorSeverity(rawValue: "error")
    public static let allKnown: [ConnectorSeverity] = [.info, .warning, .error]

    /// What to draw it as: a word this build doesn't know is a warning.
    public var shown: ConnectorSeverity { isKnown ? self : .warning }
}

public struct ConnectorAttentionKind: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let needsSignIn = ConnectorAttentionKind(rawValue: "needsSignIn")
    public static let noRenewal = ConnectorAttentionKind(rawValue: "noRenewal")
    public static let newTools = ConnectorAttentionKind(rawValue: "newTools")
    /// A published connector's admin suggests a preset; info, action `applyPreset`.
    public static let suggestedPreset = ConnectorAttentionKind(rawValue: "suggestedPreset")
    public static let routineBlocked = ConnectorAttentionKind(rawValue: "routineBlocked")
    public static let unverifiedSecret = ConnectorAttentionKind(rawValue: "unverifiedSecret")
    public static let readOnlyCredential = ConnectorAttentionKind(rawValue: "readOnlyCredential")
    public static let notPaired = ConnectorAttentionKind(rawValue: "notPaired")
    public static let error = ConnectorAttentionKind(rawValue: "error")
    public static let allKnown: [ConnectorAttentionKind] = [
        .needsSignIn, .noRenewal, .newTools, .routineBlocked, .unverifiedSecret, .readOnlyCredential, .notPaired, .error,
    ]
}

/// The button an attention item offers. An unknown one is skipped.
public struct ConnectorAction: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let reconnect = ConnectorAction(rawValue: "reconnect")
    public static let reviewTools = ConnectorAction(rawValue: "reviewTools")
    /// Apply `ConnectorDetail.suggestedPreset` through the preset route.
    public static let applyPreset = ConnectorAction(rawValue: "applyPreset")
    public static let replaceToken = ConnectorAction(rawValue: "replaceToken")
    public static let openRoutine = ConnectorAction(rawValue: "openRoutine")
    public static let pair = ConnectorAction(rawValue: "pair")
    public static let test = ConnectorAction(rawValue: "test")
    public static let allKnown: [ConnectorAction] = [.reconnect, .reviewTools, .replaceToken, .openRoutine, .pair, .test]
}

public struct ConnectorToolKind: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let read = ConnectorToolKind(rawValue: "read")
    public static let write = ConnectorToolKind(rawValue: "write")
    /// Only in an update: drop the owner's kind, back to the server's.
    public static let server = ConnectorToolKind(rawValue: "server")
    public static let allKnown: [ConnectorToolKind] = [.read, .write, .server]
}

public struct ConnectorKindSource: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let server = ConnectorKindSource(rawValue: "server")
    public static let owner = ConnectorKindSource(rawValue: "owner")
    public static let builtin = ConnectorKindSource(rawValue: "builtin")
    public static let allKnown: [ConnectorKindSource] = [.server, .owner, .builtin]
}

public struct ConnectorToolPermission: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let automatic = ConnectorToolPermission(rawValue: "automatic")
    public static let allow = ConnectorToolPermission(rawValue: "allow")
    public static let ask = ConnectorToolPermission(rawValue: "ask")
    public static let never = ConnectorToolPermission(rawValue: "never")
    public static let allKnown: [ConnectorToolPermission] = [.automatic, .allow, .ask, .never]
}

public struct ConnectorPermissionScope: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let connector = ConnectorPermissionScope(rawValue: "connector")
    /// One rule per tool name, for every connector (built-in tools).
    public static let global = ConnectorPermissionScope(rawValue: "global")
    public static let allKnown: [ConnectorPermissionScope] = [.connector, .global]
}

public struct ConnectorToolBehaviour: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let asksInDangerous = ConnectorToolBehaviour(rawValue: "asksInDangerous")
    public static let screened = ConnectorToolBehaviour(rawValue: "screened")
    public static let unscreened = ConnectorToolBehaviour(rawValue: "unscreened")
    public static let runsUnasked = ConnectorToolBehaviour(rawValue: "runsUnasked")
    public static let asksEveryTime = ConnectorToolBehaviour(rawValue: "asksEveryTime")
    public static let never = ConnectorToolBehaviour(rawValue: "never")
    public static let allKnown: [ConnectorToolBehaviour] = [.asksInDangerous, .screened, .unscreened, .runsUnasked, .asksEveryTime, .never]
}

public struct ConnectorToolPreset: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let askBeforeChanges = ConnectorToolPreset(rawValue: "askBeforeChanges")
    public static let allowReadsAskChanges = ConnectorToolPreset(rawValue: "allowReadsAskChanges")
    public static let readOnly = ConnectorToolPreset(rawValue: "readOnly")
    public static let reset = ConnectorToolPreset(rawValue: "reset")
    public static let allKnown: [ConnectorToolPreset] = [.askBeforeChanges, .allowReadsAskChanges, .readOnly, .reset]
}

/// A routine's decision on one tool. Unknown reads as "Not allowed" and is sent back as it came.
public struct RoutineToolDecision: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let allow = RoutineToolDecision(rawValue: "allow")
    public static let never = RoutineToolDecision(rawValue: "never")
    public static let allKnown: [RoutineToolDecision] = [.allow, .never]
}

public struct RoutineGrantAuthor: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let person = RoutineGrantAuthor(rawValue: "person")
    public static let agent = RoutineGrantAuthor(rawValue: "agent")
    public static let allKnown: [RoutineGrantAuthor] = [.person, .agent]
}

public struct ConnectorOAuthChannel: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let web = ConnectorOAuthChannel(rawValue: "web")
    public static let app = ConnectorOAuthChannel(rawValue: "app")
    public static let allKnown: [ConnectorOAuthChannel] = [.web, .app]
}

/// Where a sign-in stands. Unknown counts as pending until the flow expires.
public struct ConnectorOAuthState: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let pending = ConnectorOAuthState(rawValue: "pending")
    public static let awaitingApp = ConnectorOAuthState(rawValue: "awaitingApp")
    public static let done = ConnectorOAuthState(rawValue: "done")
    public static let failed = ConnectorOAuthState(rawValue: "failed")
    public static let allKnown: [ConnectorOAuthState] = [.pending, .awaitingApp, .done, .failed]
}

/// The fixed list of sign-in errors (`ConnectorOAuthErrors`).
public struct ConnectorOAuthError: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let unsupported = ConnectorOAuthError(rawValue: "unsupported")
    public static let noClient = ConnectorOAuthError(rawValue: "noClient")
    public static let invalidTarget = ConnectorOAuthError(rawValue: "invalidTarget")
    public static let signInNotRequired = ConnectorOAuthError(rawValue: "signInNotRequired")
    public static let denied = ConnectorOAuthError(rawValue: "denied")
    public static let providerError = ConnectorOAuthError(rawValue: "providerError")
    public static let network = ConnectorOAuthError(rawValue: "network")
    public static let expired = ConnectorOAuthError(rawValue: "expired")
    public static let ticketUsed = ConnectorOAuthError(rawValue: "ticketUsed")
    public static let stateMismatch = ConnectorOAuthError(rawValue: "stateMismatch")
    public static let wrongUser = ConnectorOAuthError(rawValue: "wrongUser")
    public static let verifierMismatch = ConnectorOAuthError(rawValue: "verifierMismatch")
    public static let alreadyCompleted = ConnectorOAuthError(rawValue: "alreadyCompleted")
    public static let unknownFlow = ConnectorOAuthError(rawValue: "unknownFlow")
    public static let accountMismatch = ConnectorOAuthError(rawValue: "accountMismatch")
    public static let allKnown: [ConnectorOAuthError] = [
        .unsupported, .noClient, .invalidTarget, .signInNotRequired, .denied, .providerError, .network, .expired,
        .ticketUsed, .stateMismatch, .wrongUser, .verifierMismatch, .alreadyCompleted, .unknownFlow, .accountMismatch,
    ]
}

public struct ConnectorMcpTransport: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let http = ConnectorMcpTransport(rawValue: "http")
    public static let stdio = ConnectorMcpTransport(rawValue: "stdio")
    public static let allKnown: [ConnectorMcpTransport] = [.http, .stdio]
}

extension KeyedDecodingContainer {
    /// A list decoded element by element: one entry this build can't read
    /// costs only itself. Absent or not a list is empty.
    func each<T: Decodable>(_ key: Key) -> [T] {
        ((try? decodeIfPresent([JSONValue].self, forKey: key)) ?? nil)?.compactMap { $0.decoded(T.self) } ?? []
    }

    /// A list of strings, skipping anything else; nil when absent or null.
    func strings(_ key: Key) -> [String]? {
        ((try? decodeIfPresent([JSONValue].self, forKey: key)) ?? nil)?.compactMap(\.string)
    }
}

// MARK: - the directory

/// One thing that can be connected: a built-in definition, an admin-published connector, or the custom MCP entry.
public struct ConnectorDirectoryEntry: Codable, Hashable, Sendable, Identifiable {
    /// The definition key (`github`, `telegram`, `mcp`); a published connector's is `mcp`.
    public var key: String
    public var family: ConnectorFamily
    /// The old wire enum (`GitServiceKind` or `ChannelKind`, by `family`); nil for MCP.
    public var legacyKind: Int?
    public var label: String
    public var description: String
    public var capabilities: [ConnectorCapabilityKey]
    public var signIn: ConnectorSignIn
    public var publishedId: String?

    /// Two entries share `mcp`; a published one is told apart by its id.
    public var id: String { publishedId.map { "published:\($0)" } ?? key }

    public init(
        key: String = "", family: ConnectorFamily = .mcp, legacyKind: Int? = nil, label: String = "", description: String = "",
        capabilities: [ConnectorCapabilityKey] = [], signIn: ConnectorSignIn = ConnectorSignIn(), publishedId: String? = nil
    ) {
        self.key = key
        self.family = family
        self.legacyKind = legacyKind
        self.label = label
        self.description = description
        self.capabilities = capabilities
        self.signIn = signIn
        self.publishedId = publishedId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lenient(.key) ?? ""
        family = c.lenient(.family) ?? ConnectorFamily(rawValue: "")
        legacyKind = c.lenient(.legacyKind)
        label = c.lenient(.label) ?? ""
        description = c.lenient(.description) ?? ""
        capabilities = c.each(.capabilities)
        signIn = c.lenient(.signIn) ?? ConnectorSignIn()
        publishedId = c.lenient(.publishedId)
    }
}

/// How a definition signs in.
public struct ConnectorSignIn: Codable, Hashable, Sendable {
    public var methods: [ConnectorSignInMethod]
    /// `fixed`, `optional`, `required` (or `none` for channels and MCP).
    public var instance: ConnectorFieldMode
    public var defaultInstance: String?
    /// Instances with a registered sign-in app, each a choice.
    public var instances: [ConnectorInstance]
    public var tokenHint: String?
    /// `none`, `optional`, `required`.
    public var username: ConnectorFieldMode

    public init(
        methods: [ConnectorSignInMethod] = [], instance: ConnectorFieldMode = .none, defaultInstance: String? = nil,
        instances: [ConnectorInstance] = [], tokenHint: String? = nil, username: ConnectorFieldMode = .none
    ) {
        self.methods = methods
        self.instance = instance
        self.defaultInstance = defaultInstance
        self.instances = instances
        self.tokenHint = tokenHint
        self.username = username
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        methods = c.each(.methods)
        instance = c.lenient(.instance) ?? ConnectorFieldMode(rawValue: "")
        defaultInstance = c.lenient(.defaultInstance)
        instances = c.each(.instances)
        tokenHint = c.lenient(.tokenHint)
        username = c.lenient(.username) ?? .none
    }
}

public struct ConnectorSignInMethod: Codable, Hashable, Sendable {
    public var method: ConnectorSignInMethodKind
    public var available: Bool
    /// Why it can't be used here; nil when it can.
    public var unavailable: String?

    public init(method: ConnectorSignInMethodKind, available: Bool = true, unavailable: String? = nil) {
        self.method = method
        self.available = available
        self.unavailable = unavailable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        method = c.lenient(.method) ?? ConnectorSignInMethodKind(rawValue: "")
        available = c.lenient(.available) ?? false
        unavailable = c.lenient(.unavailable)
    }
}

/// An instance a browser sign-in can go to.
public struct ConnectorInstance: Codable, Hashable, Sendable {
    public var clientRegistrationId: String?
    public var baseUrl: String
    public var label: String

    public init(clientRegistrationId: String? = nil, baseUrl: String = "", label: String = "") {
        self.clientRegistrationId = clientRegistrationId
        self.baseUrl = baseUrl
        self.label = label
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientRegistrationId = c.lenient(.clientRegistrationId)
        baseUrl = c.lenient(.baseUrl) ?? ""
        label = c.lenient(.label) ?? ""
    }
}

/// What a per-session (or per-routine) switch means for a connector
/// (`ConnectorSessionSwitches`). No switch for `none` or a word this build doesn't know.
public struct ConnectorSessionSwitch: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    /// It lends a session's agent tools: on/off and per-tool choices apply.
    public static let tools = ConnectorSessionSwitch(rawValue: "tools")
    /// Nothing in a session depends on it (channels): no switch, no grant.
    public static let none = ConnectorSessionSwitch(rawValue: "none")
    public static let allKnown: [ConnectorSessionSwitch] = [.tools, .none]

    /// Whether to offer the switch (and a routine grant).
    public var offersSwitch: Bool { self == .tools }
}

// MARK: - the list

/// One connected account, as the list and every header show it.
public struct ConnectorSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var definitionKey: String
    public var family: ConnectorFamily
    public var legacyKind: Int?
    public var displayName: String
    /// Whose account: "@alice", "bot @slopbot", "mcp.example.com".
    public var accountName: String?
    public var baseUrl: String?
    public var enabled: Bool
    public var onByDefault: Bool
    public var credential: ConnectorCredential
    public var capabilities: [ConnectorCapabilityState]
    public var health: ConnectorHealth
    public var attention: [ConnectorAttention]
    public var toolNamespace: String?
    public var publishedId: String?
    public var createdAt: String
    /// Whether a session or routine switch changes anything for it.
    public var sessionSwitch: ConnectorSessionSwitch

    public init(
        id: String = "", definitionKey: String = "", family: ConnectorFamily = .mcp, legacyKind: Int? = nil,
        displayName: String = "", accountName: String? = nil, baseUrl: String? = nil, enabled: Bool = true,
        onByDefault: Bool = true, credential: ConnectorCredential = .none, capabilities: [ConnectorCapabilityState] = [],
        health: ConnectorHealth = ConnectorHealth(), attention: [ConnectorAttention] = [], toolNamespace: String? = nil,
        publishedId: String? = nil, createdAt: String = "", sessionSwitch: ConnectorSessionSwitch = .tools
    ) {
        self.sessionSwitch = sessionSwitch
        self.id = id
        self.definitionKey = definitionKey
        self.family = family
        self.legacyKind = legacyKind
        self.displayName = displayName
        self.accountName = accountName
        self.baseUrl = baseUrl
        self.enabled = enabled
        self.onByDefault = onByDefault
        self.credential = credential
        self.capabilities = capabilities
        self.health = health
        self.attention = attention
        self.toolNamespace = toolNamespace
        self.publishedId = publishedId
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(.id) ?? ""
        definitionKey = c.lenient(.definitionKey) ?? ""
        family = c.lenient(.family) ?? ConnectorFamily(rawValue: "")
        legacyKind = c.lenient(.legacyKind)
        displayName = c.lenient(.displayName) ?? ""
        accountName = c.lenient(.accountName)
        baseUrl = c.lenient(.baseUrl)
        enabled = c.lenient(.enabled) ?? false
        onByDefault = c.lenient(.onByDefault) ?? false
        credential = c.lenient(.credential) ?? ConnectorCredential(rawValue: "")
        capabilities = c.each(.capabilities)
        health = c.lenient(.health) ?? ConnectorHealth()
        attention = c.each(.attention)
        toolNamespace = c.lenient(.toolNamespace)
        publishedId = c.lenient(.publishedId)
        createdAt = c.lenient(.createdAt) ?? ""
        // Absent (an answer from before the field) means the contract's default.
        sessionSwitch = c.lenient(.sessionSwitch) ?? .tools
    }
}

/// One capability chip.
public struct ConnectorCapabilityState: Codable, Hashable, Sendable {
    public var key: ConnectorCapabilityKey
    /// False for one that arrives in a later phase: muted, never a link.
    public var available: Bool
    public var count: Int?
    public var summary: String

    public init(key: ConnectorCapabilityKey, available: Bool = true, count: Int? = nil, summary: String = "") {
        self.key = key
        self.available = available
        self.count = count
        self.summary = summary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lenient(.key) ?? ConnectorCapabilityKey(rawValue: "")
        available = c.lenient(.available) ?? false
        count = c.lenient(.count)
        summary = c.lenient(.summary) ?? ""
    }
}

public struct ConnectorHealth: Codable, Hashable, Sendable {
    public var state: ConnectorHealthState
    public var severity: ConnectorSeverity
    /// The line to show, always present.
    public var message: String
    public var checkedAt: String?
    public var needsReconnectAt: String?

    public init(
        state: ConnectorHealthState = .unchecked, severity: ConnectorSeverity = .info, message: String = "",
        checkedAt: String? = nil, needsReconnectAt: String? = nil
    ) {
        self.state = state
        self.severity = severity
        self.message = message
        self.checkedAt = checkedAt
        self.needsReconnectAt = needsReconnectAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = c.lenient(.state) ?? ConnectorHealthState(rawValue: "")
        severity = c.lenient(.severity) ?? ConnectorSeverity(rawValue: "")
        message = c.lenient(.message) ?? ""
        checkedAt = c.lenient(.checkedAt)
        needsReconnectAt = c.lenient(.needsReconnectAt)
    }
}

public struct ConnectorAttention: Codable, Hashable, Sendable {
    public var kind: ConnectorAttentionKind
    /// An info item is listed on the connector, not under "Needs attention".
    public var severity: ConnectorSeverity
    public var message: String
    /// Nil for no button.
    public var action: ConnectorAction?
    public var routineId: String?

    public init(
        kind: ConnectorAttentionKind, severity: ConnectorSeverity = .warning, message: String = "",
        action: ConnectorAction? = nil, routineId: String? = nil
    ) {
        self.kind = kind
        self.severity = severity
        self.message = message
        self.action = action
        self.routineId = routineId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = c.lenient(.kind) ?? ConnectorAttentionKind(rawValue: "")
        severity = c.lenient(.severity) ?? ConnectorSeverity(rawValue: "")
        message = c.lenient(.message) ?? ""
        action = c.lenient(.action)
        routineId = c.lenient(.routineId)
    }
}

// MARK: - one connector

/// Everything the detail page shows.
public struct ConnectorDetail: Codable, Hashable, Sendable {
    public var connector: ConnectorSummary
    public var tools: [ConnectorTool]
    public var prompts: [ConnectorPrompt]
    /// MCP resources the server lists (Content, phase 7).
    public var resourceCount: Int?
    public var settings: ConnectorSettings
    /// Routines holding a grant on it.
    public var usedBy: [ConnectorUsedBy]
    /// A published connector's admin's suggestion, while it stands: never applied
    /// unasked. Apply it with the preset route, or drop it (`dismissSuggestedPreset`).
    public var suggestedPreset: ConnectorToolPreset?

    public init(
        connector: ConnectorSummary = ConnectorSummary(), tools: [ConnectorTool] = [], prompts: [ConnectorPrompt] = [],
        resourceCount: Int? = nil, settings: ConnectorSettings = ConnectorSettings(), usedBy: [ConnectorUsedBy] = [],
        suggestedPreset: ConnectorToolPreset? = nil
    ) {
        self.suggestedPreset = suggestedPreset
        self.connector = connector
        self.tools = tools
        self.prompts = prompts
        self.resourceCount = resourceCount
        self.settings = settings
        self.usedBy = usedBy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connector = c.lenient(.connector) ?? ConnectorSummary()
        tools = c.each(.tools)
        prompts = c.each(.prompts)
        resourceCount = c.lenient(.resourceCount)
        settings = c.lenient(.settings) ?? ConnectorSettings()
        usedBy = c.each(.usedBy)
        suggestedPreset = c.lenient(.suggestedPreset)
    }
}

/// One tool and the owner's settings for it.
public struct ConnectorTool: Codable, Hashable, Sendable, Identifiable {
    /// The tool's own name; the URL key for updates.
    public var name: String
    public var title: String?
    public var description: String
    public var hints: ConnectorToolHints
    public var kind: ConnectorToolKind
    public var kindSource: ConnectorKindSource
    public var permission: ConnectorToolPermission
    public var permissionScope: ConnectorPermissionScope
    public var behaviour: ConnectorToolBehaviour
    public var onByDefault: Bool
    public var firstSeenAt: String
    /// First seen since the owner last reviewed this connector's tools.
    public var new: Bool
    /// The server no longer lists it; kept so grants that name it still read.
    public var removed: Bool

    public var id: String { name }

    public init(
        name: String = "", title: String? = nil, description: String = "", hints: ConnectorToolHints = ConnectorToolHints(),
        kind: ConnectorToolKind = .write, kindSource: ConnectorKindSource = .server,
        permission: ConnectorToolPermission = .automatic, permissionScope: ConnectorPermissionScope = .connector,
        behaviour: ConnectorToolBehaviour = .asksInDangerous, onByDefault: Bool = true, firstSeenAt: String = "",
        new: Bool = false, removed: Bool = false
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.hints = hints
        self.kind = kind
        self.kindSource = kindSource
        self.permission = permission
        self.permissionScope = permissionScope
        self.behaviour = behaviour
        self.onByDefault = onByDefault
        self.firstSeenAt = firstSeenAt
        self.new = new
        self.removed = removed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(.name) ?? ""
        title = c.lenient(.title)
        description = c.lenient(.description) ?? ""
        hints = c.lenient(.hints) ?? ConnectorToolHints()
        kind = c.lenient(.kind) ?? ConnectorToolKind(rawValue: "")
        kindSource = c.lenient(.kindSource) ?? ConnectorKindSource(rawValue: "")
        permission = c.lenient(.permission) ?? ConnectorToolPermission(rawValue: "")
        permissionScope = c.lenient(.permissionScope) ?? ConnectorPermissionScope(rawValue: "")
        behaviour = c.lenient(.behaviour) ?? ConnectorToolBehaviour(rawValue: "")
        onByDefault = c.lenient(.onByDefault) ?? false
        firstSeenAt = c.lenient(.firstSeenAt) ?? ""
        new = c.lenient(.new) ?? false
        removed = c.lenient(.removed) ?? false
    }
}

/// The server's annotations, verbatim; nil where it said nothing. Untrusted.
public struct ConnectorToolHints: Codable, Hashable, Sendable {
    public var readOnly: Bool?
    public var destructive: Bool?
    public var idempotent: Bool?
    public var openWorld: Bool?

    public init(readOnly: Bool? = nil, destructive: Bool? = nil, idempotent: Bool? = nil, openWorld: Bool? = nil) {
        self.readOnly = readOnly
        self.destructive = destructive
        self.idempotent = idempotent
        self.openWorld = openWorld
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        readOnly = c.lenient(.readOnly)
        destructive = c.lenient(.destructive)
        idempotent = c.lenient(.idempotent)
        openWorld = c.lenient(.openWorld)
    }
}

/// An MCP prompt, offered as a slash command.
public struct ConnectorPrompt: Codable, Hashable, Sendable {
    public var name: String
    /// How to type it: `/docs:summarize`.
    public var command: String
    public var title: String?
    public var description: String?
    public var arguments: [ConnectorPromptArgument]

    public init(name: String = "", command: String = "", title: String? = nil, description: String? = nil, arguments: [ConnectorPromptArgument] = []) {
        self.name = name
        self.command = command
        self.title = title
        self.description = description
        self.arguments = arguments
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(.name) ?? ""
        command = c.lenient(.command) ?? ""
        title = c.lenient(.title)
        description = c.lenient(.description)
        arguments = c.each(.arguments)
    }
}

public struct ConnectorPromptArgument: Codable, Hashable, Sendable {
    public var name: String
    public var required: Bool
    public var description: String?

    public init(name: String = "", required: Bool = false, description: String? = nil) {
        self.name = name
        self.required = required
        self.description = description
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(.name) ?? ""
        required = c.lenient(.required) ?? false
        description = c.lenient(.description)
    }
}

/// The family's own settings; exactly one is set.
public struct ConnectorSettings: Codable, Hashable, Sendable {
    public var git: GitConnectorSettings?
    public var channel: ChannelConnectorSettings?
    public var mcp: McpConnectorSettings?

    public init(git: GitConnectorSettings? = nil, channel: ChannelConnectorSettings? = nil, mcp: McpConnectorSettings? = nil) {
        self.git = git
        self.channel = channel
        self.mcp = mcp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        git = c.lenient(.git)
        channel = c.lenient(.channel)
        mcp = c.lenient(.mcp)
    }
}

public struct GitConnectorSettings: Codable, Hashable, Sendable {
    /// What this forge can do (`GitCapability`).
    public var forgeCapabilities: [String]
    /// Confirmed repo links this connector serves.
    public var repoLinks: Int

    public init(forgeCapabilities: [String] = [], repoLinks: Int = 0) {
        self.forgeCapabilities = forgeCapabilities
        self.repoLinks = repoLinks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        forgeCapabilities = c.strings(.forgeCapabilities) ?? []
        repoLinks = c.lenient(.repoLinks) ?? 0
    }
}

public struct ChannelConnectorSettings: Codable, Hashable, Sendable {
    public var hasSecret: Bool
    /// The channel's non-secret settings JSON, as `ChannelSummary.settings`.
    public var settings: String
    public var pairedPeers: [String]
    public var pendingPairings: [PendingPairing]
    public var mainSessionId: String?
    public var lastSeenAt: String?

    public init(
        hasSecret: Bool = false, settings: String = "{}", pairedPeers: [String] = [], pendingPairings: [PendingPairing] = [],
        mainSessionId: String? = nil, lastSeenAt: String? = nil
    ) {
        self.hasSecret = hasSecret
        self.settings = settings
        self.pairedPeers = pairedPeers
        self.pendingPairings = pendingPairings
        self.mainSessionId = mainSessionId
        self.lastSeenAt = lastSeenAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hasSecret = c.lenient(.hasSecret) ?? false
        settings = c.lenient(.settings) ?? "{}"
        pairedPeers = c.strings(.pairedPeers) ?? []
        pendingPairings = c.each(.pendingPairings)
        mainSessionId = c.lenient(.mainSessionId)
        lastSeenAt = c.lenient(.lastSeenAt)
    }
}

public struct McpConnectorSettings: Codable, Hashable, Sendable {
    public var transport: ConnectorMcpTransport
    public var url: String?
    public var command: String?
    public var args: [String]
    public var allowPrivateNetwork: Bool
    /// The header (HTTP) or environment (stdio) names it sends; never their values.
    public var secretNames: [String]
    public var showSurfaces: Bool

    public init(
        transport: ConnectorMcpTransport = .http, url: String? = nil, command: String? = nil, args: [String] = [],
        allowPrivateNetwork: Bool = false, secretNames: [String] = [], showSurfaces: Bool = true
    ) {
        self.transport = transport
        self.url = url
        self.command = command
        self.args = args
        self.allowPrivateNetwork = allowPrivateNetwork
        self.secretNames = secretNames
        self.showSurfaces = showSurfaces
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transport = c.lenient(.transport) ?? ConnectorMcpTransport(rawValue: "")
        url = c.lenient(.url)
        command = c.lenient(.command)
        args = c.strings(.args) ?? []
        allowPrivateNetwork = c.lenient(.allowPrivateNetwork) ?? false
        secretNames = c.strings(.secretNames) ?? []
        showSurfaces = c.lenient(.showSurfaces) ?? false
    }
}

public struct ConnectorUsedBy: Codable, Hashable, Sendable {
    public var routineId: String
    public var name: String

    public init(routineId: String = "", name: String = "") {
        self.routineId = routineId
        self.name = name
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        routineId = c.lenient(.routineId) ?? ""
        name = c.lenient(.name) ?? ""
    }
}

// MARK: - writes

/// Connect something that needs no browser: a pasted token, an app password, a
/// channel, a custom MCP server.
public struct CreateConnectorRequest: Codable, Hashable, Sendable, CustomStringConvertible {
    public var definitionKey: String
    public var displayName: String?
    public var publishedId: String?
    public var instance: String?
    public var token: String?
    public var username: String?
    public var handle: String?
    public var appPassword: String?
    public var channel: ChannelConnectorDraft?
    public var mcp: McpConnectorDraft?

    public init(
        definitionKey: String, displayName: String? = nil, publishedId: String? = nil, instance: String? = nil,
        token: String? = nil, username: String? = nil, handle: String? = nil, appPassword: String? = nil,
        channel: ChannelConnectorDraft? = nil, mcp: McpConnectorDraft? = nil
    ) {
        self.definitionKey = definitionKey
        self.displayName = displayName
        self.publishedId = publishedId
        self.instance = instance
        self.token = token
        self.username = username
        self.handle = handle
        self.appPassword = appPassword
        self.channel = channel
        self.mcp = mcp
    }

    /// Never the token or password.
    public var description: String {
        "CreateConnectorRequest { definitionKey = \(definitionKey), displayName = \(displayName ?? "nil"), instance = \(instance ?? "nil") }"
    }
}

/// A channel's settings; `secret` nil leaves it unchanged on an update.
public struct ChannelConnectorDraft: Codable, Hashable, Sendable, CustomStringConvertible {
    public var secret: String?
    public var settings: String?
    /// Remove the stored (optional) secret. Sent only when true, and never with `secret`.
    public var clearSecret: Bool?

    public init(secret: String? = nil, settings: String? = nil, clearSecret: Bool = false) {
        self.secret = secret
        self.settings = settings
        self.clearSecret = clearSecret && secret == nil ? true : nil
    }

    public var description: String { "ChannelConnectorDraft { settings = \(settings ?? "nil") }" }
}

/// A custom MCP server; `secrets` nil unchanged, empty removes them all.
public struct McpConnectorDraft: Codable, Hashable, Sendable, CustomStringConvertible {
    public var transport: ConnectorMcpTransport?
    public var url: String?
    public var command: String?
    public var args: [String]?
    /// Replaces every stored entry (empty removes them all); nil unchanged.
    public var secrets: [String: String]?
    public var allowPrivateNetwork: Bool?
    /// Names to remove, keeping the rest. Never sent with `secrets`.
    public var removeSecrets: [String]?

    public init(
        transport: ConnectorMcpTransport? = nil, url: String? = nil, command: String? = nil, args: [String]? = nil,
        secrets: [String: String]? = nil, allowPrivateNetwork: Bool? = nil, removeSecrets: [String]? = nil
    ) {
        self.removeSecrets = secrets == nil && removeSecrets?.isEmpty == false ? removeSecrets : nil
        self.transport = transport
        self.url = url
        self.command = command
        self.args = args
        self.secrets = secrets
        self.allowPrivateNetwork = allowPrivateNetwork
    }

    public var description: String {
        "McpConnectorDraft { transport = \(transport?.rawValue ?? "nil"), url = \(url ?? "nil"), command = \(command ?? "nil") }"
    }
}

/// `signInRequired`: MCP answered asking for sign-in; nothing was saved.
public struct CreateConnectorResult: Codable, Hashable, Sendable {
    public var id: String?
    public var error: String?
    public var signInRequired: Bool

    public init(id: String? = nil, error: String? = nil, signInRequired: Bool = false) {
        self.id = id
        self.error = error
        self.signInRequired = signInRequired
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(.id)
        error = c.lenient(.error)
        signInRequired = c.lenient(.signInRequired) ?? false
    }
}

/// Edit a connector. Every nil field is left as it is.
public struct UpdateConnectorRequest: Codable, Hashable, Sendable, CustomStringConvertible {
    public var displayName: String?
    public var token: String?
    public var appPassword: String?
    public var channel: ChannelConnectorDraft?
    public var mcp: McpConnectorDraft?

    public init(
        displayName: String? = nil, token: String? = nil, appPassword: String? = nil,
        channel: ChannelConnectorDraft? = nil, mcp: McpConnectorDraft? = nil
    ) {
        self.displayName = displayName
        self.token = token
        self.appPassword = appPassword
        self.channel = channel
        self.mcp = mcp
    }

    public var description: String { "UpdateConnectorRequest { displayName = \(displayName ?? "nil") }" }
}

/// The switches. Every nil field is left as it is.
public struct PatchConnectorRequest: Codable, Hashable, Sendable {
    public var enabled: Bool?
    public var onByDefault: Bool?
    public var showSurfaces: Bool?
    /// True drops `ConnectorDetail.suggestedPreset` without applying it.
    public var dismissSuggestedPreset: Bool?

    public init(enabled: Bool? = nil, onByDefault: Bool? = nil, showSurfaces: Bool? = nil, dismissSuggestedPreset: Bool? = nil) {
        self.enabled = enabled
        self.onByDefault = onByDefault
        self.showSurfaces = showSurfaces
        self.dismissSuggestedPreset = dismissSuggestedPreset
    }
}

/// Nil `error` on success.
public struct ConnectorWriteResult: Codable, Hashable, Sendable {
    public var error: String?

    public init(error: String? = nil) { self.error = error }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        error = c.lenient(.error)
    }
}

public struct ConnectorTestResult: Codable, Hashable, Sendable {
    public var health: ConnectorHealth
    public var toolCount: Int?

    public init(health: ConnectorHealth = ConnectorHealth(), toolCount: Int? = nil) {
        self.health = health
        self.toolCount = toolCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        health = c.lenient(.health) ?? ConnectorHealth()
        toolCount = c.lenient(.toolCount)
    }
}

/// One tool's settings. Every nil field is left as it is.
public struct UpdateConnectorToolRequest: Codable, Hashable, Sendable {
    public var permission: ConnectorToolPermission?
    /// read, write, or server (drop the owner's kind).
    public var kind: ConnectorToolKind?
    public var onByDefault: Bool?

    public init(permission: ConnectorToolPermission? = nil, kind: ConnectorToolKind? = nil, onByDefault: Bool? = nil) {
        self.permission = permission
        self.kind = kind
        self.onByDefault = onByDefault
    }
}

public struct ApplyConnectorPresetRequest: Codable, Hashable, Sendable {
    public var preset: ConnectorToolPreset

    public init(preset: ConnectorToolPreset) { self.preset = preset }
}

// MARK: - browser sign-in

/// Start a browser sign-in (new connector or reconnect).
public struct StartConnectorOAuthRequest: Codable, Hashable, Sendable {
    public var definitionKey: String
    public var channel: ConnectorOAuthChannel
    public var clientRegistrationId: String?
    public var instance: String?
    public var mcpUrl: String?
    public var handle: String?
    /// Reconnect this connector instead of creating one.
    public var connectorId: String?
    public var publishedId: String?
    /// The app only: base64url SHA-256 of a verifier only the app holds. Not a secret.
    public var appChallenge: String?
    /// For `mcpUrl` only: the same private-network opt-in as creating a custom MCP
    /// connector (default off); the server ignores it for published connectors and reconnects.
    public var allowPrivateNetwork: Bool

    public init(
        definitionKey: String, channel: ConnectorOAuthChannel = .app, clientRegistrationId: String? = nil,
        instance: String? = nil, mcpUrl: String? = nil, handle: String? = nil, connectorId: String? = nil,
        publishedId: String? = nil, appChallenge: String? = nil, allowPrivateNetwork: Bool = false
    ) {
        self.allowPrivateNetwork = allowPrivateNetwork && mcpUrl != nil
        self.definitionKey = definitionKey
        self.channel = channel
        self.clientRegistrationId = clientRegistrationId
        self.instance = instance
        self.mcpUrl = mcpUrl
        self.handle = handle
        self.connectorId = connectorId
        self.publishedId = publishedId
        self.appChallenge = appChallenge
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        definitionKey = c.lenient(.definitionKey) ?? ""
        channel = c.lenient(.channel) ?? .app
        clientRegistrationId = c.lenient(.clientRegistrationId)
        instance = c.lenient(.instance)
        mcpUrl = c.lenient(.mcpUrl)
        handle = c.lenient(.handle)
        connectorId = c.lenient(.connectorId)
        publishedId = c.lenient(.publishedId)
        appChallenge = c.lenient(.appChallenge)
        allowPrivateNetwork = c.lenient(.allowPrivateNetwork) ?? false
    }
}

public struct StartConnectorOAuthResult: Codable, Hashable, Sendable {
    public var flowId: String?
    /// App: open it in an `ASWebAuthenticationSession`; it holds a two-minute single-use ticket.
    public var beginUrl: String?
    public var expiresAt: String?
    public var error: ConnectorOAuthError?
    public var message: String?

    public init(flowId: String? = nil, beginUrl: String? = nil, expiresAt: String? = nil, error: ConnectorOAuthError? = nil, message: String? = nil) {
        self.flowId = flowId
        self.beginUrl = beginUrl
        self.expiresAt = expiresAt
        self.error = error
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        flowId = c.lenient(.flowId)
        beginUrl = c.lenient(.beginUrl)
        expiresAt = c.lenient(.expiresAt)
        error = c.lenient(.error)
        message = c.lenient(.message)
    }
}

/// The app finishes a flow it started, with the verifier behind its challenge.
public struct CompleteConnectorOAuthRequest: Codable, Hashable, Sendable, CustomStringConvertible {
    public var flowId: String
    public var appVerifier: String

    public init(flowId: String, appVerifier: String) {
        self.flowId = flowId
        self.appVerifier = appVerifier
    }

    /// Never the verifier.
    public var description: String { "CompleteConnectorOAuthRequest { flowId = \(flowId) }" }
}

public struct CompleteConnectorOAuthResult: Codable, Hashable, Sendable {
    public var connectorId: String?
    public var accountName: String?
    public var error: ConnectorOAuthError?
    public var message: String?

    public init(connectorId: String? = nil, accountName: String? = nil, error: ConnectorOAuthError? = nil, message: String? = nil) {
        self.connectorId = connectorId
        self.accountName = accountName
        self.error = error
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectorId = c.lenient(.connectorId)
        accountName = c.lenient(.accountName)
        error = c.lenient(.error)
        message = c.lenient(.message)
    }
}

public struct ConnectorOAuthStatus: Codable, Hashable, Sendable {
    public var flowId: String
    public var state: ConnectorOAuthState
    public var connectorId: String?
    public var error: ConnectorOAuthError?
    public var message: String?

    public init(flowId: String = "", state: ConnectorOAuthState = .pending, connectorId: String? = nil, error: ConnectorOAuthError? = nil, message: String? = nil) {
        self.flowId = flowId
        self.state = state
        self.connectorId = connectorId
        self.error = error
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        flowId = c.lenient(.flowId) ?? ""
        state = c.lenient(.state) ?? ConnectorOAuthState(rawValue: "")
        connectorId = c.lenient(.connectorId)
        error = c.lenient(.error)
        message = c.lenient(.message)
    }
}

// MARK: - sessions

/// A session's connectors, for its info sheet.
public struct SessionConnectors: Codable, Hashable, Sendable {
    public var connectors: [SessionConnector]
    /// How many connector tools are on in the session.
    public var toolsOn: Int
    /// Above this many, warn that tool definitions cost every request.
    public var toolsWarnAbove: Int
    /// A session from before per-session switches: every enabled connector is on.
    public var legacy: Bool

    public init(connectors: [SessionConnector] = [], toolsOn: Int = 0, toolsWarnAbove: Int = 40, legacy: Bool = false) {
        self.connectors = connectors
        self.toolsOn = toolsOn
        self.toolsWarnAbove = toolsWarnAbove
        self.legacy = legacy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectors = c.each(.connectors)
        toolsOn = c.lenient(.toolsOn) ?? 0
        toolsWarnAbove = c.lenient(.toolsWarnAbove) ?? 40
        legacy = c.lenient(.legacy) ?? false
    }
}

public struct SessionConnector: Codable, Hashable, Sendable, Identifiable {
    public var connectorId: String
    public var definitionKey: String
    public var displayName: String
    public var on: Bool
    /// Tools of this connector turned off in the session.
    public var toolsOff: [String]
    /// On, but not in the pinned tool list: usable after Refresh tools (`/refresh`).
    public var toolsPending: [String]
    public var health: ConnectorHealth
    public var sessionSwitch: ConnectorSessionSwitch

    public var id: String { connectorId }

    public init(
        connectorId: String = "", definitionKey: String = "", displayName: String = "", on: Bool = false,
        toolsOff: [String] = [], toolsPending: [String] = [], health: ConnectorHealth = ConnectorHealth(),
        sessionSwitch: ConnectorSessionSwitch = .tools
    ) {
        self.sessionSwitch = sessionSwitch
        self.connectorId = connectorId
        self.definitionKey = definitionKey
        self.displayName = displayName
        self.on = on
        self.toolsOff = toolsOff
        self.toolsPending = toolsPending
        self.health = health
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectorId = c.lenient(.connectorId) ?? ""
        definitionKey = c.lenient(.definitionKey) ?? ""
        displayName = c.lenient(.displayName) ?? ""
        on = c.lenient(.on) ?? false
        toolsOff = c.strings(.toolsOff) ?? []
        toolsPending = c.strings(.toolsPending) ?? []
        health = c.lenient(.health) ?? ConnectorHealth()
        sessionSwitch = c.lenient(.sessionSwitch) ?? .tools
    }
}

/// Change one connector in a session. Nil unchanged; an empty `toolsOff` turns every tool back on.
public struct UpdateSessionConnectorRequest: Codable, Hashable, Sendable {
    public var on: Bool?
    public var toolsOff: [String]?

    public init(on: Bool? = nil, toolsOff: [String]? = nil) {
        self.on = on
        self.toolsOff = toolsOff
    }
}

/// A connector chosen when creating a session (`CreateSessionRequest.connectors`).
public struct SessionConnectorChoice: Codable, Hashable, Sendable {
    public var id: String
    public var toolsOff: [String]?

    public init(id: String, toolsOff: [String]? = nil) {
        self.id = id
        self.toolsOff = toolsOff
    }
}

// MARK: - routines

/// A routine's grant on one connector (`AutomationDraft.connectorGrants`).
public struct RoutineConnectorGrant: Codable, Hashable, Sendable, Identifiable {
    public var connectorId: String
    /// Every tool, by its own name, to its decision. A tool missing from the map is not allowed.
    public var tools: [String: RoutineToolDecision]
    /// Set by the server, ignored on input.
    public var grantedBy: RoutineGrantAuthor?
    /// Made without the person deciding it (migrated, or the agent's): a
    /// "Review" badge. Set by the server, ignored on input; saving clears it.
    public var needsReview: Bool

    public var id: String { connectorId }

    public init(
        connectorId: String, tools: [String: RoutineToolDecision] = [:], grantedBy: RoutineGrantAuthor? = nil,
        needsReview: Bool = false
    ) {
        self.needsReview = needsReview
        self.connectorId = connectorId
        self.tools = tools
        self.grantedBy = grantedBy
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectorId = c.lenient(.connectorId) ?? ""
        let map: JSONValue? = c.lenient(.tools)
        var tools: [String: RoutineToolDecision] = [:]
        for (name, value) in map?.object?.entries ?? [] {
            if let word = value.string { tools[name] = RoutineToolDecision(rawValue: word) }
        }
        self.tools = tools
        grantedBy = c.lenient(.grantedBy)
        needsReview = c.lenient(.needsReview) ?? false
    }
}

public struct RoutineConnectorCheckRequest: Codable, Hashable, Sendable {
    public var grants: [RoutineConnectorGrant]

    public init(grants: [RoutineConnectorGrant]) { self.grants = grants }
}

/// Whether a routine's grants let it run.
public struct RoutineConnectorCheck: Codable, Hashable, Sendable {
    /// Every granted connector is healthy and every tool decided.
    public var ready: Bool
    public var connectors: [RoutineConnectorCheckItem]

    public init(ready: Bool = false, connectors: [RoutineConnectorCheckItem] = []) {
        self.ready = ready
        self.connectors = connectors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ready = c.lenient(.ready) ?? false
        connectors = c.each(.connectors)
    }
}

public struct RoutineConnectorCheckItem: Codable, Hashable, Sendable, Identifiable {
    public var connectorId: String
    public var displayName: String
    public var health: ConnectorHealth
    /// Tools the grant decides nothing about; saving is refused while any remain.
    public var unresolved: [String]
    /// Tools the grant names that the server no longer lists.
    public var removed: [String]
    /// Why the routine can't use it as it stands; nil when it can.
    public var problem: String?
    /// The stored grant on it awaits the person's review; never blocks `ready`.
    public var needsReview: Bool

    public var id: String { connectorId }

    public init(
        connectorId: String = "", displayName: String = "", health: ConnectorHealth = ConnectorHealth(),
        unresolved: [String] = [], removed: [String] = [], problem: String? = nil, needsReview: Bool = false
    ) {
        self.needsReview = needsReview
        self.connectorId = connectorId
        self.displayName = displayName
        self.health = health
        self.unresolved = unresolved
        self.removed = removed
        self.problem = problem
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectorId = c.lenient(.connectorId) ?? ""
        displayName = c.lenient(.displayName) ?? ""
        health = c.lenient(.health) ?? ConnectorHealth()
        unresolved = c.strings(.unresolved) ?? []
        removed = c.strings(.removed) ?? []
        problem = c.lenient(.problem)
        needsReview = c.lenient(.needsReview) ?? false
    }
}

// MARK: - slash commands

/// Which connector a slash command comes from (`SlashCommandInfo.source`).
public struct SlashCommandSource: Codable, Hashable, Sendable {
    public var connectorId: String
    public var connectorName: String

    public init(connectorId: String = "", connectorName: String = "") {
        self.connectorId = connectorId
        self.connectorName = connectorName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectorId = c.lenient(.connectorId) ?? ""
        connectorName = c.lenient(.connectorName) ?? ""
    }
}

// MARK: - routes

/// `ConnectorRoutes`, relative to `/api/seam` unless they start with `/`.
public enum ConnectorRoutes {
    /// Where an app flow returns: `slopcoder://connectors/oauth?flow={id}[&error={code}]`.
    public static let appReturn = "slopcoder://connectors/oauth"
    /// The callback scheme `ASWebAuthenticationSession` waits for.
    public static let callbackScheme = "slopcoder"
    /// Every image on a connector's surface, exactly
    /// `/api/seam/sessions/{sessionGuid}/surface-images/{imageId}`, `imageId`
    /// `[A-Za-z0-9_-]{1,128}`: 32 hex digits for a kept image, `p-<base64url(host)>`
    /// for one the server couldn't fetch.
    public static let surfaceImagePrefix = "/api/seam/sessions/"
    public static let surfaceImageSegment = "surface-images"
}

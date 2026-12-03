// The stub's Connectors page: seeded from the server repo's fixtures
// (tests/fixtures/connectors/, embedded in `StubConnectorFixtures`), and
// changed by writes the way the contract says the server would, so every
// state the page draws is reachable in the app's stub mode and in tests.
//
// Sign-in stand-ins (the stub has no providers). `oauth/start` refuses:
//   - Azure DevOps → `unsupported`; Forgejo without a registered instance → `noClient`;
//   - an MCP URL on a private address (10.*, 192.168.*, 127.*, localhost) without
//     `allowPrivateNetwork` → `invalidTarget`, in the egress guard's words;
//   - an MCP URL whose host starts with `open.` → `signInNotRequired`.
// The page (`StubWebAuthenticator`) comes back with `?error=<code>` when the
// target (URL, instance or handle) names one of `denied`, `providerError`,
// `network`, `ticketUsed`, `stateMismatch`; is closed by the person for
// `cancel`; and never comes back for `slow` (the app's timeout). `complete`
// checks the verifier against the challenge for real (`verifierMismatch`),
// answers `alreadyCompleted` the second time and `unknownFlow` for an id it
// never issued, `wrongUser` / `expired` when the target names them, and
// `accountMismatch` for a reconnect of the Forgejo connector.

import Foundation

struct StubConnectorBook: Sendable {
    var connectors: [ConnectorSummary]
    var directory: [ConnectorDirectoryEntry]
    var details: [String: ConnectorDetail]
    /// Per session id; a session without one is a legacy session.
    var sessions: [String: SessionConnectors]
    /// Per routine id.
    var grants: [String: [RoutineConnectorGrant]]
    var flows: [String: Flow] = [:]
    var tests: [String: ConnectorTestResult] = [:]
    var made = 0

    struct Flow: Sendable {
        var request: StartConnectorOAuthRequest
        var challenge: String
        var state: ConnectorOAuthState = .pending
        var error: ConnectorOAuthError?
        var message: String?
        var connectorId: String?
    }

    static let fixtures = StubConnectorFixtures.files

    static func fixture(_ name: String) -> JSONValue { JSONValue.parse(fixtures[name] ?? "") ?? .null }

    /// The four forge tools every git connector lends (detail-git.json).
    /// `ConnectorTurnPolicy.ForgeTools`: every git connector lends these, and a
    /// routine grant must decide each.
    static let forgeToolNames = [
        "list_issues", "get_issue", "create_issue", "update_issue", "add_issue_comment", "list_pull_requests", "get_pull_request",
        "get_pull_request_diff", "get_pull_request_ci_status", "get_ci_status", "get_ci_logs", "create_pull_request",
        "add_pull_request_round", "sync_repo_mirror", "dispatch_ci_workflow",
    ]

    static var forgeTools: [ConnectorTool] { fixture("detail-git")["detail"]["tools"].arrayValue.compactMap { $0.decoded() } }
    static var forgeCapabilities: [String] {
        fixture("detail-git")["detail"]["settings"]["git"]["forgeCapabilities"].arrayValue.compactMap(\.string)
    }

    static let pairingCode = "482913"

    init(routineId: String, sessionId: String, runningSessionId: String) {
        connectors = Self.fixture("list")["connectors"].arrayValue.compactMap { $0.decoded() }
        // "Open routine" opens the stub's one routine.
        for i in connectors.indices {
            for j in connectors[i].attention.indices where connectors[i].attention[j].routineId != nil {
                connectors[i].attention[j].routineId = routineId
            }
        }
        directory = Self.fixture("directory")["directory"].arrayValue.compactMap { $0.decoded() }
        directory += Self.publishedStandIns
        details = [:]
        for name in ["detail-mcp", "detail-git", "detail-channel"] {
            if var detail: ConnectorDetail = Self.fixture(name)["detail"].decoded() {
                for j in detail.connector.attention.indices where detail.connector.attention[j].routineId != nil {
                    detail.connector.attention[j].routineId = routineId
                }
                details[detail.connector.id] = detail
            }
        }
        // The published connector, with its admin's suggestion standing.
        if let published: ConnectorDetail = Self.fixture("detail-mcp")["published"].decoded() {
            details[published.connector.id] = published
        }
        // The channel fixture asks to be paired with a code the stub accepts.
        let session: SessionConnectors? = Self.fixture("session")["connectors"].decoded()
        sessions = [:]
        if let session { sessions[sessionId] = session }
        grants = [routineId: Self.fixture("routine")["grants"].arrayValue.compactMap { $0.decoded() }]
        // The running session is legacy-like: every connector on and more tools than is wise.
        sessions[runningSessionId] = SessionConnectors(
            connectors: connectors.filter { $0.enabled && $0.sessionSwitch.offersSwitch && $0.family != .channel }.map {
                SessionConnector(connectorId: $0.id, definitionKey: $0.definitionKey, displayName: $0.displayName, on: true, health: $0.health)
            },
            toolsOn: 46, toolsWarnAbove: 40, legacy: true
        )
    }

    // MARK: reads

    func detail(_ id: String) -> ConnectorDetail? {
        guard let summary = connectors.first(where: { $0.id == id }) else { return nil }
        var detail = details[id] ?? Self.synthesized(summary)
        detail.connector = summary
        detail.usedBy = grants.compactMap { routine, held in
            held.contains { $0.connectorId == id } ? ConnectorUsedBy(routineId: routine, name: StubWorld.routine.name) : nil
        }
        return detail
    }

    /// Published connectors beside the fixture's (which asks for sign-in), so the
    /// other two probe answers are reachable: one that needs none, one that didn't answer.
    static let publishedStandIns: [ConnectorDirectoryEntry] = [
        ConnectorDirectoryEntry(
            key: "mcp", family: .mcp, label: "Team wiki", description: "Read the team wiki. Published by your admin.",
            capabilities: [.tools], signIn: ConnectorSignIn(methods: [ConnectorSignInMethod(method: .mcpUrl)], instance: .fixed,
                                                           defaultInstance: "https://open.wiki.example.com/mcp"),
            publishedId: "019ad100-0000-7000-8000-000000000021"
        ),
        ConnectorDirectoryEntry(
            key: "mcp", family: .mcp, label: "Status board", description: "Incidents and on-call. Published by your admin.",
            capabilities: [.tools], signIn: ConnectorSignIn(
                methods: [ConnectorSignInMethod(method: .mcpUrl), ConnectorSignInMethod(method: .oAuth)], instance: .fixed,
                defaultInstance: "https://status.example.com/mcp"
            ),
            publishedId: "019ad100-0000-7000-8000-000000000022"
        ),
    ]

    /// An HTTP MCP connector is listed as soon as it's added (on create, sign-in or test):
    /// the stub lists the fixture's catalog for it.
    static var listedCatalog: [ConnectorTool] {
        (fixture("detail-mcp")["detail"]["tools"].arrayValue.compactMap { $0.decoded() } as [ConnectorTool])
            .filter { !$0.removed }.map { tool in
                var tool = tool
                tool.new = false
                return tool
            }
    }

    static func synthesized(_ summary: ConnectorSummary) -> ConnectorDetail {
        var settings = ConnectorSettings()
        var tools: [ConnectorTool] = []
        switch summary.family {
        case .git:
            settings.git = GitConnectorSettings(forgeCapabilities: forgeCapabilities, repoLinks: 0)
            tools = forgeTools
        case .channel:
            settings.channel = ChannelConnectorSettings(hasSecret: true, settings: "{}")
        default:
            let stdio = summary.health.state == .stdio
            settings.mcp = McpConnectorSettings(
                transport: stdio ? .stdio : .http, url: stdio ? nil : summary.baseUrl,
                command: stdio ? "npx" : nil, args: stdio ? ["-y", "@example/files-mcp"] : []
            )
        }
        return ConnectorDetail(connector: summary, tools: tools, settings: settings)
    }

    // MARK: writes

    mutating func nextId() -> String {
        made += 1
        return String(format: "019ad100-0000-7000-8000-%012d", 900 + made)
    }

    mutating func create(_ body: JSONValue?) -> CreateConnectorResult {
        let key = body?["definitionKey"].string ?? ""
        let publishedId = body?["publishedId"].string
        guard let entry = directory.first(where: { $0.key == key && $0.publishedId == publishedId }) else {
            return CreateConnectorResult(error: publishedId != nil
                ? "That published connector is no longer offered." : "That kind of connector can't be connected here.")
        }
        let made = createUnnamed(entry, body)
        // A git connector is renamed after it is made, so a refused name still leaves it made.
        if let id = made.id, let name = body?["displayName"].string, !name.jsTrim.isEmpty, entry.family == .git,
           let refused = rename(id, name) {
            return CreateConnectorResult(id: id, error: refused)
        }
        return made
    }

    /// `ServerConnectorsApi.RenameAsync`: within the connector's family.
    mutating func rename(_ id: String, _ displayName: String) -> String? {
        let name = displayName.jsTrim
        if name.isEmpty { return "Give it a name." }
        if name.count > 200 { return "Names are at most 200 characters." }
        guard let family = connectors.first(where: { $0.id == id })?.family else { return nil }
        if connectors.contains(where: { $0.family == family && $0.displayName == name && $0.id != id }) {
            return "You already have a connector named \"\(name)\"."
        }
        _ = change(id) { $0.displayName = name }
        return nil
    }

    /// The egress guard's refusal (`McpEgressGuard.Refusal`), which the probe passes on.
    static func privateRefusal(_ host: String) -> String {
        "'\(host)' resolves to a private or internal address. If this MCP server lives on your own "
            + "network, turn on \"Allow private network\" for it on the Connectors page."
    }

    private mutating func createUnnamed(_ entry: ConnectorDirectoryEntry, _ body: JSONValue?) -> CreateConnectorResult {
        switch entry.family {
        case .git:
            if entry.key == "tangled" {
                if body?["handle"].string?.jsTrim.isEmpty != false || body?["appPassword"].string?.isEmpty != false {
                    return CreateConnectorResult(error: "Enter your handle and an app password.")
                }
            }
            let token = body?["token"].string ?? body?["appPassword"].string ?? ""
            if token.isEmpty {
                return CreateConnectorResult(error: entry.signIn.methods.contains { $0.method == .oAuth && $0.available }
                    ? "Paste a token, or sign in in a browser." : "Paste a token.")
            }
            if token.contains("refused") {
                return Self.fixture("detail-git")["refused"].decoded() ?? CreateConnectorResult(error: "That token was refused.")
            }
            let instance = body?["instance"].string?.jsTrim
            if entry.signIn.instance == .required, instance?.isEmpty != false {
                return CreateConnectorResult(error: "\(entry.label) needs the address of its server.")
            }
            let host = instance.flatMap { URL(string: $0)?.host } ?? entry.signIn.defaultInstance.flatMap { URL(string: $0)?.host }
            let account = body?["handle"].string ?? body?["username"].string.map { "\($0)" } ?? "@stub"
            return add(entry, name: host ?? entry.label, account: account, baseUrl: instance ?? entry.signIn.defaultInstance,
                       credential: body?["appPassword"].string != nil ? .appPassword : .token)
        case .channel:
            let name = body?["displayName"].string?.jsTrim
            return add(entry, name: name?.isEmpty == false ? name! : entry.label, account: nil, baseUrl: nil, credential: .secret)
        default:
            let url = (body?["mcp"]["url"].string ?? entry.signIn.defaultInstance)?.jsTrim
            let transport = entry.publishedId == nil ? body?["mcp"]["transport"].string : nil
            if let transport, transport != "http", transport != "stdio" { return CreateConnectorResult(error: "Choose a transport: http or stdio.") }
            if transport != "stdio" {
                guard let url, let host = URL(string: url)?.host else { return CreateConnectorResult(error: "Enter the MCP server's http(s) URL.") }
                if Self.isPrivate(host), body?["mcp"]["allowPrivateNetwork"].bool != true { return CreateConnectorResult(error: Self.privateRefusal(host)) }
                // Every MCP server but an `open.` one asks for sign-in.
                if !host.hasPrefix("open.") { return CreateConnectorResult(signInRequired: true) }
            }
            let command = body?["mcp"]["command"].string?.jsTrim ?? ""
            return add(entry, name: entry.publishedId != nil ? entry.label : transport == "stdio" ? command : URL(string: url ?? "")?.host ?? "",
                       account: nil, baseUrl: url, credential: .none, stdio: transport == "stdio")
        }
    }

    @discardableResult
    mutating func add(
        _ entry: ConnectorDirectoryEntry, name: String, account: String?, baseUrl: String?, credential: ConnectorCredential,
        stdio: Bool = false
    ) -> CreateConnectorResult {
        let id = nextId()
        let health = stdio
            ? ConnectorHealth(state: .stdio, severity: .info, message: "Runs inside each session's sandbox")
            : entry.family == .channel
                ? ConnectorHealth(state: .listening, severity: .info, message: "Listening · just set up")
                : ConnectorHealth(state: .ok, severity: .info, message: "Working · checked just now", checkedAt: StubWorld.later)
        let summary = ConnectorSummary(
            id: id, definitionKey: entry.key, family: entry.family, legacyKind: entry.legacyKind, displayName: name,
            accountName: account, baseUrl: baseUrl, enabled: true, onByDefault: true, credential: credential,
            capabilities: entry.capabilities.map { ConnectorCapabilityState(key: $0, available: $0 != .content && $0 != .events) },
            health: health, toolNamespace: entry.family == .mcp ? name.lowercased().filter { $0.isLetter || $0.isNumber } : nil,
            publishedId: entry.publishedId, createdAt: StubWorld.later,
            sessionSwitch: entry.family == .channel ? .none : .tools
        )
        connectors.append(summary)
        if entry.family == .mcp, !stdio {
            var detail = Self.synthesized(summary)
            detail.tools = Self.listedCatalog
            details[id] = detail
        }
        return CreateConnectorResult(id: id)
    }

    static func isPrivate(_ host: String) -> Bool {
        let host = host.lowercased()
        return host == "localhost" || host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("127.")
    }

    mutating func change(_ id: String, _ edit: (inout ConnectorSummary) -> Void) -> Bool {
        guard let index = connectors.firstIndex(where: { $0.id == id }) else { return false }
        edit(&connectors[index])
        return true
    }

    /// `ServerConnectorsApi.UpdateAsync`: each family takes its own settings only.
    mutating func update(_ id: String, _ body: JSONValue?) -> ConnectorWriteResult? {
        guard let summary = connectors.first(where: { $0.id == id }) else { return nil }
        let other = "Those settings belong to another kind of connector."
        let token = body?["token"].string
        let password = body?["appPassword"].string
        let channel = body?["channel"].object.map { _ in body!["channel"] }
        let mcp = body?["mcp"].object.map { _ in body!["mcp"] }
        switch summary.family {
        case .git:
            if channel != nil || mcp != nil { return ConnectorWriteResult(error: other) }
            if let token, !token.isEmpty {
                if summary.credential != .token {
                    return ConnectorWriteResult(error: "This connector signs in through a browser; reconnect it instead of pasting a token.")
                }
                if token.contains("refused") { return Self.fixture("detail-git")["refused"].decoded() ?? ConnectorWriteResult(error: "That token was refused.") }
                if token.contains("other") { return ConnectorWriteResult(error: "That token is for a different account; add it as a new connector instead.") }
            }
            if let password, !password.isEmpty {
                if summary.definitionKey != "tangled" { return ConnectorWriteResult(error: "Only a Tangled connector signs in with an app password.") }
                if password.contains("refused") { return ConnectorWriteResult(error: "The sign-in failed.") }
            }
            if token?.isEmpty == false || password?.isEmpty == false { signedInAgain(id) }
        case .channel:
            if mcp != nil || token != nil || password != nil { return ConnectorWriteResult(error: other) }
            if channel?["clearSecret"].bool == true {
                if channel?["secret"].string != nil { return ConnectorWriteResult(error: "Either replace the secret or clear it, not both.") }
                if summary.definitionKey != "ntfy" {
                    let name = directory.first { $0.key == summary.definitionKey }?.label ?? summary.definitionKey
                    return ConnectorWriteResult(error: "A \(name) channel needs its secret; replace it instead.")
                }
            }
            if var detail = detail(id), detail.settings.channel != nil {
                if let settings = channel?["settings"].string { detail.settings.channel?.settings = settings }
                if channel?["clearSecret"].bool == true { detail.settings.channel?.hasSecret = false }
                if channel?["secret"].string != nil { detail.settings.channel?.hasSecret = true }
                details[id] = detail
            }
        default:
            if channel != nil || token != nil || password != nil { return ConnectorWriteResult(error: other) }
            guard let mcp else { break }
            if mcp["secrets"].object != nil, mcp["removeSecrets"].array != nil {
                return ConnectorWriteResult(error: "Either replace the secrets or remove some of them, not both.")
            }
            if let transport = mcp["transport"].string, transport != "http", transport != "stdio" {
                return ConnectorWriteResult(error: "Choose a transport: http or stdio.")
            }
            guard var detail = detail(id) else { break }
            if summary.credential == .oAuth, let url = mcp["url"].string, url != detail.settings.mcp?.url {
                return ConnectorWriteResult(error: "This connector is signed in to its server; add a new connector for another URL.")
            }
            if let url = mcp["url"].string { detail.settings.mcp?.url = url }
            if let names = mcp["secrets"].object?.keys { detail.settings.mcp?.secretNames = Array(names).sorted() }
            if let remove = mcp["removeSecrets"].array?.compactMap(\.string) {
                detail.settings.mcp?.secretNames.removeAll { remove.contains($0) }
            }
            if let allow = mcp["allowPrivateNetwork"].bool { detail.settings.mcp?.allowPrivateNetwork = allow }
            details[id] = detail
        }
        if let name = body?["displayName"].string, let refused = rename(id, name) { return ConnectorWriteResult(error: refused) }
        return ConnectorWriteResult()
    }

    mutating func signedInAgain(_ id: String) {
        _ = change(id) { summary in
            summary.health = ConnectorHealth(state: .ok, severity: .info, message: "Working · checked just now", checkedAt: StubWorld.later)
            summary.attention.removeAll { $0.severity.shown != .info }
        }
    }

    mutating func patch(_ id: String, _ body: JSONValue?) -> ConnectorWriteResult? {
        guard let summary = connectors.first(where: { $0.id == id }) else { return nil }
        if body?["showSurfaces"].bool != nil, summary.family != .mcp {
            return ConnectorWriteResult(error: "Only an MCP connector shows interactive results.")
        }
        let found = change(id) { summary in
            if let on = body?["enabled"].bool {
                summary.enabled = on
                summary.health = on
                    ? ConnectorHealth(state: .unchecked, severity: .info, message: "Not used yet")
                    : ConnectorHealth(state: .off, severity: .info, message: "Off — no session or routine can use it.")
            }
            if let on = body?["onByDefault"].bool { summary.onByDefault = on }
        }
        guard found else { return nil }
        if body?["dismissSuggestedPreset"].bool == true { dropSuggestion(id) }
        if let on = body?["showSurfaces"].bool, var detail = detail(id), detail.settings.mcp != nil {
            detail.settings.mcp?.showSurfaces = on
            details[id] = detail
        }
        return ConnectorWriteResult()
    }

    mutating func delete(_ id: String) -> Bool {
        let before = connectors.count
        connectors.removeAll { $0.id == id }
        details[id] = nil
        for key in sessions.keys { sessions[key]?.connectors.removeAll { $0.connectorId == id } }
        for key in grants.keys { grants[key]?.removeAll { $0.connectorId == id } }
        return connectors.count < before
    }

    /// Within the window the last answer; the stub's window never ends.
    mutating func test(_ id: String) -> ConnectorTestResult? {
        guard let summary = connectors.first(where: { $0.id == id }) else { return nil }
        if let last = tests[id] { return last }
        let result: ConnectorTestResult
        if id == "019ad100-0000-7000-8000-000000000008" {
            result = Self.fixture("detail-mcp")["test"].decoded() ?? ConnectorTestResult()
        } else {
            let count = detail(id)?.tools.filter { !$0.removed }.count
            result = ConnectorTestResult(health: summary.health, toolCount: summary.family == .mcp ? count : nil)
        }
        tests[id] = result
        return result
    }

    static func behaviour(_ kind: ConnectorToolKind, _ source: ConnectorKindSource, _ permission: ConnectorToolPermission) -> ConnectorToolBehaviour {
        switch permission {
        case .allow: return .runsUnasked
        case .ask: return .asksEveryTime
        case .never: return .never
        default: return kind == .read ? (source == .owner ? .unscreened : .screened) : .asksInDangerous
        }
    }

    /// The kind the server's hints give.
    static func serverKind(_ tool: ConnectorTool) -> ConnectorToolKind { tool.hints.readOnly == true ? .read : .write }

    mutating func setTool(_ id: String, _ name: String, _ body: JSONValue?) -> ConnectorWriteResult? {
        // `ConnectorToolCatalog.UpdateToolAsync`, its checks in its order.
        guard var detail = detail(id) else { return nil }
        let connector = detail.connector
        if connector.family == .channel { return ConnectorWriteResult(error: "A channel has no tools.") }
        let permissionWord = body?["permission"].string
        if let word = permissionWord, !ConnectorToolPermission(rawValue: word).isKnown {
            return ConnectorWriteResult(error: "Unknown permission '\(word)'.")
        }
        if connector.family == .git {
            if !Self.forgeToolNames.contains(name) { return ConnectorWriteResult(error: "\(connector.displayName) has no tool '\(name)'.") }
            if body?["kind"].string != nil {
                return ConnectorWriteResult(error: "A built-in tool's kind is slopcoder's own and cannot be changed.")
            }
            if body?["onByDefault"].bool != nil { return ConnectorWriteResult(error: "A built-in tool is on wherever its connector is.") }
        }
        if let word = body?["kind"].string, ![ConnectorToolKind.read, .write, .server].contains(ConnectorToolKind(rawValue: word)) {
            return ConnectorWriteResult(error: "Unknown kind '\(word)'.")
        }
        guard let index = detail.tools.firstIndex(where: { $0.name == name }) else {
            return ConnectorWriteResult(error: "\(connector.displayName) has not listed a tool '\(name)'.")
        }
        var tool = detail.tools[index]
        if let word = permissionWord { tool.permission = ConnectorToolPermission(rawValue: word) }
        if let word = body?["kind"].string {
            switch ConnectorToolKind(rawValue: word) {
            case .server:
                tool.kind = Self.serverKind(tool)
                tool.kindSource = .server
            case .read, .write:
                tool.kind = ConnectorToolKind(rawValue: word)
                tool.kindSource = .owner
            default:
                break
            }
        }
        if let on = body?["onByDefault"].bool { tool.onByDefault = on }
        tool.behaviour = Self.behaviour(tool.kind, tool.kindSource, tool.permission)
        detail.tools[index] = tool
        // Changing any tool's setting is the owner looking: every "new" badge of this connector clears.
        for i in detail.tools.indices { detail.tools[i].new = false }
        // A built-in's permission is one rule for its name, on every git connector.
        if tool.permissionScope == .global {
            for (key, var other) in details where other.connector.family == .git {
                for i in other.tools.indices where other.tools[i].name == name { other.tools[i] = tool }
                details[key] = other
            }
        }
        details[id] = detail
        dropSuggestion(id)
        clearNewTools(id)
        return ConnectorWriteResult()
    }

    mutating func preset(_ id: String, _ body: JSONValue?) -> ConnectorWriteResult? {
        guard var detail = detail(id) else { return nil }
        if detail.connector.family != .mcp { return ConnectorWriteResult(error: "Presets apply to an MCP connector's tools.") }
        let word = body?["preset"].string ?? ""
        let preset = ConnectorToolPreset(rawValue: word)
        guard preset.isKnown else { return ConnectorWriteResult(error: "Unknown preset '\(word)'.") }
        for index in detail.tools.indices where !detail.tools[index].removed && detail.tools[index].kindSource != .builtin {
            var tool = detail.tools[index]
            switch preset {
            case .askBeforeChanges:
                tool.permission = tool.kind == .write ? .ask : .automatic
            case .allowReadsAskChanges:
                if tool.kind == .read {
                    tool.kindSource = .owner
                    tool.permission = .allow
                } else {
                    tool.permission = .ask
                }
            case .readOnly:
                tool.permission = tool.kind == .write ? .never : .automatic
            default:
                tool.permission = .automatic
                tool.kind = Self.serverKind(tool)
                tool.kindSource = .server
            }
            tool.behaviour = Self.behaviour(tool.kind, tool.kindSource, tool.permission)
            tool.new = false
            detail.tools[index] = tool
        }
        for i in detail.tools.indices { detail.tools[i].new = false }
        details[id] = detail
        dropSuggestion(id)
        clearNewTools(id)
        return ConnectorWriteResult()
    }

    /// The admin's suggestion goes away: applied, another preset chosen, a tool changed, or dismissed.
    mutating func dropSuggestion(_ id: String) {
        if details[id]?.suggestedPreset != nil { details[id]?.suggestedPreset = nil }
        _ = change(id) { $0.attention.removeAll { $0.kind == .suggestedPreset } }
    }

    /// `tools/reviewed`: every "new" badge on the connector clears; no permission changes.
    mutating func markReviewed(_ id: String) -> ConnectorWriteResult? {
        guard var detail = detail(id) else { return nil }
        for i in detail.tools.indices { detail.tools[i].new = false }
        details[id] = detail
        clearNewTools(id)
        return ConnectorWriteResult()
    }

    /// Deciding about tools answers the "new tools" item.
    mutating func clearNewTools(_ id: String) {
        guard details[id]?.tools.contains(where: \.new) != true else { return }
        _ = change(id) { $0.attention.removeAll { $0.kind == .newTools } }
    }

    mutating func pair(_ id: String, _ code: String) -> ConnectorWriteResult? {
        guard var detail = detail(id) else { return nil }
        guard detail.settings.channel != nil else { return ConnectorWriteResult(error: "Only a channel pairs.") }
        guard let pending = detail.settings.channel?.pendingPairings.first(where: { $0.code == code.jsTrim }) else {
            return Self.fixture("detail-channel")["pairRefused"].decoded() ?? ConnectorWriteResult(error: "That code is not pending.")
        }
        detail.settings.channel?.pendingPairings.removeAll { $0.code == pending.code }
        detail.settings.channel?.pairedPeers.append(pending.peerId)
        details[id] = detail
        return ConnectorWriteResult()
    }

    mutating func unpair(_ id: String, _ peer: String) -> ConnectorWriteResult? {
        guard var detail = detail(id) else { return nil }
        guard detail.settings.channel != nil else { return ConnectorWriteResult(error: "Only a channel pairs.") }
        detail.settings.channel?.pairedPeers.removeAll { $0 == peer }
        details[id] = detail
        return ConnectorWriteResult()
    }

    // MARK: sign-in

    static let codeWords: [ConnectorOAuthError] = [.denied, .providerError, .network, .ticketUsed, .stateMismatch]

    /// The words in a target that choose a stand-in.
    static func words(_ request: StartConnectorOAuthRequest) -> String {
        [request.mcpUrl, request.instance, request.handle].compactMap { $0?.lowercased() }.joined(separator: " ")
    }

    mutating func start(_ body: JSONValue?, base: String) -> StartConnectorOAuthResult {
        guard let request: StartConnectorOAuthRequest = body?.decoded() else { return StartConnectorOAuthResult(error: .invalidTarget) }
        let refusal = { (name: String) -> StartConnectorOAuthResult in
            Self.fixture("oauth")[name].decoded() ?? StartConnectorOAuthResult(error: .invalidTarget)
        }
        // `ConnectorOAuthFlows.StartAsync`: the channel and the app's challenge first, then the target.
        if request.channel != .web, request.channel != .app {
            return StartConnectorOAuthResult(error: .invalidTarget, message: "Sign-in starts from the web or the app.")
        }
        if request.channel == .app, !Self.isChallenge(request.appChallenge) {
            return StartConnectorOAuthResult(error: .invalidTarget, message: "The app's challenge must be the base64url SHA-256 of its verifier.")
        }
        if let reconnect = request.connectorId {
            guard let connector = connectors.first(where: { $0.id == reconnect }), connector.definitionKey == request.definitionKey,
                  connector.family != .channel
            else { return StartConnectorOAuthResult(error: .invalidTarget, message: "There is no such connector to reconnect.") }
        }
        if request.definitionKey == "azure-devops" { return refusal("startUnsupported") }
        if request.definitionKey == "forgejo", request.clientRegistrationId == nil, request.connectorId == nil { return refusal("startNoClient") }
        if let url = request.mcpUrl, let host = URL(string: url)?.host {
            if Self.isPrivate(host), !request.allowPrivateNetwork || request.publishedId != nil {
                return StartConnectorOAuthResult(error: .invalidTarget, message: Self.privateRefusal(host))
            }
            if host.hasPrefix("open.") { return refusal("startSignInNotRequired") }
        }
        guard request.channel == .app, let challenge = request.appChallenge else {
            return StartConnectorOAuthResult(error: .invalidTarget, message: "The stub only hands sign-ins to the app.")
        }
        let flowId = nextId()
        flows[flowId] = Flow(request: request, challenge: challenge)
        return StartConnectorOAuthResult(
            flowId: flowId, beginUrl: "\(base)connect/begin?ticket=stub-\(flowId)", expiresAt: "2026-12-02T10:02:00+00:00"
        )
    }

    /// 43 base64url characters: a SHA-256.
    static func isChallenge(_ text: String?) -> Bool {
        guard let text, text.count == 43 else { return false }
        return text.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" }
    }

    /// What the page does: the callback URL, nil for a closed page, or `.slow` for one that never returns.
    enum Browse: Equatable { case returned(URL), closed, slow }

    mutating func browse(_ url: URL) -> Browse {
        guard let ticket = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "ticket" })?.value,
              ticket.hasPrefix("stub-"), var flow = flows[String(ticket.dropFirst(5))]
        else { return .closed }
        let flowId = String(ticket.dropFirst(5))
        let words = Self.words(flow.request)
        if words.contains("cancel") { return .closed }
        if words.contains("slow") { return .slow }
        var target = "\(ConnectorRoutes.appReturn)?flow=\(flowId)"
        if let code = Self.codeWords.first(where: { words.contains($0.rawValue.lowercased()) }) {
            let status = ["denied": "statusDenied", "providerError": "statusProviderError", "network": "statusNetwork",
                          "ticketUsed": "statusTicketUsed", "stateMismatch": "statusStateMismatch"][code.rawValue] ?? ""
            flow.state = .failed
            flow.error = code
            flow.message = Self.fixture("oauth")[status]["message"].string
            target += "&error=\(code.rawValue)"
        } else {
            flow.state = .awaitingApp
        }
        flows[flowId] = flow
        return URL(string: target).map(Browse.returned) ?? .closed
    }

    func status(_ flowId: String) -> ConnectorOAuthStatus? {
        guard let flow = flows[flowId] else { return nil }
        return ConnectorOAuthStatus(flowId: flowId, state: flow.state, connectorId: flow.connectorId, error: flow.error, message: flow.message)
    }

    mutating func complete(_ body: JSONValue?) -> CompleteConnectorOAuthResult {
        let fixture = { (name: String) -> CompleteConnectorOAuthResult in
            Self.fixture("oauth")[name].decoded() ?? CompleteConnectorOAuthResult(error: .unknownFlow)
        }
        let flowId = body?["flowId"].string ?? ""
        // `ConnectorOAuthFlows.CompleteAsync`, its checks in its order.
        guard var flow = flows[flowId] else { return fixture("completeUnknownFlow") }
        let words = Self.words(flow.request)
        // Another user's flow answers as one that doesn't exist.
        if words.contains("wronguser") { return fixture("completeUnknownFlow") }
        if flow.state == .done { return fixture("completeAlreadyCompleted") }
        if flow.state == .failed { return CompleteConnectorOAuthResult(error: flow.error ?? .providerError, message: flow.message) }
        if words.contains("expired") {
            let expired = fixture("completeExpired")
            flow.state = .failed
            flow.error = .expired
            flow.message = expired.message ?? ConnectorWords.oAuthWords(.expired)
            flows[flowId] = flow
            return expired
        }
        guard Pkce.challenge(for: body?["appVerifier"].string ?? "") == flow.challenge else { return fixture("completeVerifierMismatch") }
        guard flow.state == .awaitingApp else {
            return CompleteConnectorOAuthResult(error: .unknownFlow, message: "This sign-in hasn't come back from the provider yet.")
        }
        let request = flow.request
        let id: String
        if let existing = request.connectorId {
            if existing == "019ad100-0000-7000-8000-000000000003" {
                // Finishing failed: the flow says so from now on.
                let mismatch = fixture("completeAccountMismatch")
                flow.state = .failed
                flow.error = mismatch.error
                flow.message = mismatch.message
                flows[flowId] = flow
                return mismatch
            }
            guard change(existing, {
                $0.health = ConnectorHealth(state: .ok, severity: .info, message: "Working · checked just now", checkedAt: StubWorld.later)
                $0.attention.removeAll { $0.severity.shown != .info }
            }) else { return fixture("completeUnknownFlow") }
            id = existing
        } else {
            guard let entry = directory.first(where: { $0.key == request.definitionKey && $0.publishedId == request.publishedId }) else {
                return fixture("completeUnknownFlow")
            }
            let url = request.mcpUrl ?? request.instance ?? entry.signIn.defaultInstance
            let name = entry.family == .mcp && entry.publishedId == nil ? URL(string: url ?? "")?.host ?? entry.label : entry.label
            id = add(entry, name: name, account: request.handle ?? "@alice", baseUrl: url, credential: .oAuth).id ?? ""
        }
        flow.state = .done
        flow.connectorId = id
        flows[flowId] = flow
        return CompleteConnectorOAuthResult(connectorId: id, accountName: connectors.first { $0.id == id }?.accountName ?? "@alice")
    }

    // MARK: sessions and routines

    mutating func setSession(_ sessionId: String, _ connectorId: String, _ body: JSONValue?) -> ConnectorWriteResult? {
        guard var state = sessions[sessionId], let summary = connectors.first(where: { $0.id == connectorId }) else { return nil }
        if summary.family == .channel { return ConnectorWriteResult(error: "A channel puts nothing in a session, so it has no switch.") }
        if state.legacy {
            // The first switch turned writes rows for all of them.
            state.legacy = false
        }
        var row = state.connectors.first { $0.connectorId == connectorId }
            ?? SessionConnector(connectorId: connectorId, definitionKey: summary.definitionKey, displayName: summary.displayName, health: summary.health)
        let tools = (detail(connectorId)?.tools ?? []).filter { !$0.removed }.map(\.name)
        if let on = body?["on"].bool {
            // Turned on mid-session: not in the pinned list until Refresh tools.
            if on, !row.on { row.toolsPending = tools.filter { !row.toolsOff.contains($0) } }
            if !on { row.toolsPending = [] }
            row.on = on
        }
        if let off = body?["toolsOff"].array {
            let names = off.compactMap(\.string)
            let turnedOn = row.toolsOff.filter { !names.contains($0) }
            row.toolsOff = names
            row.toolsPending = Array(Set(row.toolsPending + turnedOn).subtracting(names)).sorted()
        }
        if let index = state.connectors.firstIndex(where: { $0.connectorId == connectorId }) {
            state.connectors[index] = row
        } else {
            state.connectors.append(row)
        }
        sessions[sessionId] = state
        return ConnectorWriteResult()
    }

    /// `/refresh`: every pending tool is pinned now.
    mutating func refresh(_ sessionId: String) {
        guard var state = sessions[sessionId] else { return }
        for index in state.connectors.indices { state.connectors[index].toolsPending = [] }
        sessions[sessionId] = state
    }

    /// The server's check (`RoutineGrantStore.CheckAsync` and `ServerConnectorsApi`):
    /// `unresolved` never depends on health (git: the forge tools the grant leaves
    /// open; MCP: its last-known catalog); `problem` is the first of not the owner's,
    /// turned off, undecided tools, the health problem.
    func check(_ grants: [RoutineConnectorGrant]) -> RoutineConnectorCheck {
        var seen: Set<String> = []
        let items = grants.filter { seen.insert($0.connectorId).inserted }.map { grant -> RoutineConnectorCheckItem in
            guard let detail = detail(grant.connectorId), detail.connector.family == .git || detail.connector.family == .mcp else {
                return RoutineConnectorCheckItem(
                    connectorId: grant.connectorId, displayName: "Unknown connector",
                    health: ConnectorHealth(state: .error, severity: .error, message: "That connector no longer exists."),
                    unresolved: [], removed: [], problem: "That connector no longer exists.", needsReview: grant.needsReview
                )
            }
            let connector = detail.connector
            let listed = connector.family == .git ? Self.forgeToolNames : detail.tools.filter { !$0.removed }.map(\.name)
            let unresolved = listed.filter { grant.tools[$0] == nil }
            let removed = grant.tools.keys.filter { !listed.contains($0) }.sorted()
            let name = connector.displayName
            let problem: String? =
                !connector.enabled ? "\(name) is turned off."
                : !unresolved.isEmpty ? "\(unresolved.count) tool\(unresolved.count == 1 ? "" : "s") of \(name) \(unresolved.count == 1 ? "is" : "are") undecided."
                : Self.healthProblem(name, connector.health)
            return RoutineConnectorCheckItem(
                connectorId: grant.connectorId, displayName: name, health: connector.health,
                unresolved: unresolved, removed: removed, problem: problem, needsReview: grant.needsReview
            )
        }
        return RoutineConnectorCheck(ready: items.allSatisfy { $0.problem == nil }, connectors: items)
    }

    static func healthProblem(_ name: String, _ health: ConnectorHealth) -> String? {
        switch health.state {
        case .needsSignIn: return "\(name) needs reconnecting."
        case .off: return "\(name) is turned off."
        case .error: return "\(name)'s last attempt failed: test it, or fix it, first."
        default: return nil
        }
    }

    /// A person's routine save with grants (`RoutineGrantStore.ReplaceAsync`):
    /// refused for a connector twice, one not theirs, or undecided tools; health isn't judged.
    mutating func saveGrants(_ routineId: String, _ value: JSONValue) -> String? {
        let sent = value.arrayValue.compactMap { $0.decoded(RoutineConnectorGrant.self) }
        var seen: Set<String> = []
        if let twice = sent.first(where: { !seen.insert($0.connectorId).inserted }) {
            return "Connector \(twice.connectorId) is granted twice."
        }
        if let missing = sent.first(where: { grant in
            detail(grant.connectorId).map { $0.connector.family != .git && $0.connector.family != .mcp } ?? true
        }) {
            return "Connector \(missing.connectorId) is not one of yours, or has no tools to grant."
        }
        let items = check(sent).connectors
        if let undecided = items.first(where: { !$0.unresolved.isEmpty }) {
            let count = undecided.unresolved.count
            return "Decide \(count) tool\(count == 1 ? "" : "s") in \(undecided.displayName) before saving."
        }
        grants[routineId] = sent.map {
            RoutineConnectorGrant(connectorId: $0.connectorId, tools: $0.tools, grantedBy: .person, needsReview: false)
        }
        return nil
    }
}

/// The stub's sign-in page: asks the stub what the page would come back with.
public struct StubWebAuthenticator: WebAuthenticator {
    let server: StubServer

    public init(server: StubServer) { self.server = server }

    @MainActor public func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        switch server.browse(url) {
        case .returned(let back): return back
        case .closed: throw WebAuthenticationCancelled()
        case .slow:
            // Never comes back: only the caller's timeout (or cancel) ends it.
            while true { try await Task.sleep(for: .seconds(3600)) }
        }
    }
}
